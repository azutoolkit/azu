require "../spec_helper"
require "../../src/azu/testing/testing"

module ChannelMessagesSpec
  struct Say
    include Azu::Request

    getter text : String
    getter loud : Bool = false

    validate text, presence: true, message: "must be present"
  end

  struct Join
    include Azu::Request

    getter room : String = "lobby"
  end

  class Chat < Azu::Channel
    include Azu::Channel::Messages

    message "say", Say
    message "room.join", Join
    message "leave", Join, to: :left

    def on_say(message : Say)
      reply "said", {text: message.loud ? message.text.upcase : message.text}
    end

    def on_room_join(message : Join)
      push "joined", {room: message.room}
      reply "ok"
    end

    def left(message : Join)
      reply "left", {room: message.room}
    end

    def on_connect
    end

    def on_binary(binary : Bytes)
    end

    def on_ping(message : String)
    end

    def on_pong(message : String)
    end

    def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
    end
  end

  struct Numbers
    include Azu::Request

    getter big : UInt64 = 0_u64
    getter small : Float32 = 0_f32
    getter zone : Time::Location? = nil
  end

  # Messages declared in an abstract base, and more in each subclass.
  abstract class Base < Azu::Channel
    include Azu::Channel::Messages

    message "say", Say
    message "numbers", Numbers

    def on_say(message : Say)
      reply "said", {by: self.class.name.split("::").last}
    end

    def on_numbers(message : Numbers)
      reply "numbers", {big: message.big}
    end

    def on_connect
    end

    def on_binary(binary : Bytes)
    end

    def on_ping(message : String)
    end

    def on_pong(message : String)
    end

    def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
    end
  end

  class Alpha < Base
    message "alpha", Join
    message "ping", Join, to: :typed_ping

    def on_alpha(message : Join)
      push "alpha", nil, ref: 5
    end

    def typed_ping(message : Join)
      reply "pong"
    end
  end

  class Beta < Base
    message "beta", Join

    def on_beta(message : Join)
      reply "beta"
    end

    message "later", Join

    # Answers after the handler has returned, and after the next frame was handled.
    def on_later(message : Join)
      ref = message_ref
      spawn do
        sleep 30.milliseconds
        reply_to ref, "later"
      end
    end
  end

  class Plain < Base
  end

  class Lenient < Azu::Channel
    include Azu::Channel::Messages

    message "say", Say

    def on_say(message : Say)
      reply "said"
    end

    def on_unknown(type : String, payload : String) : Nil
      push "ignored", {type: type, payload: JSON.parse(payload)}
    end

    def on_connect
    end

    def on_binary(binary : Bytes)
    end

    def on_ping(message : String)
    end

    def on_pong(message : String)
    end

    def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
    end
  end

  def self.connect(path : String = "/chat") : Azu::Testing::WebSocket
    app = Azu::App.new
    app.config.env = Azu::Environment::Test
    app.routes do
      ws "/chat", Chat
      ws "/lenient", Lenient
      ws "/alpha", Alpha
      ws "/beta", Beta
      ws "/plain", Plain
    end
    Azu::Testing::Client.new(app).connect(path)
  end

  def self.ask(socket : Azu::Testing::WebSocket, frame) : JSON::Any
    socket.send(frame.is_a?(String) ? frame : frame.to_json)
    JSON.parse(socket.receive)
  end
end

private def messages_compile_error(body : String) : String?
  path = File.join(Dir.tempdir, "azu_messages_compile_#{Random::Secure.hex(6)}.cr")
  library = Path[File.expand_path("../../src/azu", __DIR__)].relative_to(Dir.tempdir).to_s
  library = "./#{library}" unless library.starts_with?('.')
  File.write(path, <<-CR)
    require "#{library}"

    struct Note
      include Azu::Request
      getter text : String
    end

    class Notes < Azu::Channel
      include Azu::Channel::Messages
      #{body}

      def on_connect
      end

      def on_binary(binary : Bytes)
      end

      def on_ping(message : String)
      end

      def on_pong(message : String)
      end

      def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
      end
    end

    Notes.new(HTTP::WebSocket.new(IO::Memory.new)).on_message("{}")
    CR
  output = IO::Memory.new
  status = Process.run("crystal", ["build", "--no-codegen", "--no-color", path], output: output, error: output)
  status.success? ? nil : output.to_s
ensure
  File.delete(path) if path && File.exists?(path)
end

describe Azu::Channel::Messages do
  it "reads a frame as its contract and hands it to the handler, with the ref on the reply" do
    socket = ChannelMessagesSpec.connect
    answer = ChannelMessagesSpec.ask(socket, {type: "say", payload: {text: "hi", loud: true}, ref: 7})
    answer.should eq JSON.parse(%({"type":"said","payload":{"text":"HI"},"ref":7}))
  end

  it "routes each type to its own handler, a type with a dot to on_<type with _>" do
    socket = ChannelMessagesSpec.connect
    socket.send({type: "room.join", payload: {room: "crystal"}, ref: "a"}.to_json)
    JSON.parse(socket.receive).should eq JSON.parse(%({"type":"joined","payload":{"room":"crystal"}}))
    JSON.parse(socket.receive).should eq JSON.parse(%({"type":"ok","ref":"a"}))
  end

  it "sends a type to the handler named with to:" do
    ChannelMessagesSpec.ask(ChannelMessagesSpec.connect, {type: "leave"})["type"].should eq "left"
  end

  it "reads a frame without a payload as the contract's defaults" do
    socket = ChannelMessagesSpec.connect
    socket.send(%({"type":"room.join"}))
    JSON.parse(socket.receive)["payload"]["room"].should eq "lobby"
  end

  it "refuses what is not a JSON object with a type as malformed" do
    socket = ChannelMessagesSpec.connect
    ["not json", "[1]", "{}", %({"type": 5}), %("say")].each do |frame|
      ChannelMessagesSpec.ask(socket, frame)["code"].should eq "malformed"
    end
  end

  it "refuses a type nobody declared as unknown_type, with the ref" do
    answer = ChannelMessagesSpec.ask(ChannelMessagesSpec.connect, {type: "shout", ref: 3})
    answer["type"].should eq "error"
    answer["code"].should eq "unknown_type"
    answer["ref"].should eq 3
  end

  it "refuses a payload that is not the contract as invalid_payload" do
    socket = ChannelMessagesSpec.connect
    ChannelMessagesSpec.ask(socket, {type: "say", payload: {loud: true}})["code"].should eq "invalid_payload"
    ChannelMessagesSpec.ask(socket, {type: "say", payload: {text: 5}})["code"].should eq "invalid_payload"
    ChannelMessagesSpec.ask(socket, {type: "say", payload: [1]})["code"].should eq "invalid_payload"
  end

  it "refuses a contract whose validation fails, with the messages by field" do
    answer = ChannelMessagesSpec.ask(ChannelMessagesSpec.connect, {type: "say", payload: {text: ""}, ref: 1})
    answer["code"].should eq "validation_failed"
    answer["errors"].should eq JSON.parse(%({"text":["must be present"]}))
    answer["ref"].should eq 1
  end

  it "keeps the connection open after a refusal" do
    socket = ChannelMessagesSpec.connect
    ChannelMessagesSpec.ask(socket, "nope")["code"].should eq "malformed"
    ChannelMessagesSpec.ask(socket, {type: "say", payload: {text: "still here"}})["payload"]["text"].should eq "still here"
    socket.closed?.should be_false
  end

  it "echoes a ref only when it is a string or a number, and never keeps one for the next frame" do
    socket = ChannelMessagesSpec.connect
    ChannelMessagesSpec.ask(socket, {type: "say", payload: {text: "a"}, ref: {deep: [1, 2]}}).as_h.has_key?("ref").should be_false
    ChannelMessagesSpec.ask(socket, {type: "say", payload: {text: "a"}, ref: 9})["ref"].should eq 9
    ChannelMessagesSpec.ask(socket, {type: "say", payload: {text: "a"}}).as_h.has_key?("ref").should be_false
  end

  it "lets a channel take unknown types itself" do
    answer = ChannelMessagesSpec.ask(ChannelMessagesSpec.connect("/lenient"), {type: "other", payload: {a: 1}})
    answer.should eq JSON.parse(%({"type":"ignored","payload":{"type":"other","payload":{"a":1}}}))
  end

  it "builds the text of a typed frame for a broadcast" do
    Azu::Channel::Messages.frame("said", {text: "x"}).should eq %({"type":"said","payload":{"text":"x"}})
    Azu::Channel::Messages.frame("ok").should eq %({"type":"ok"})
  end

  it "reads a payload of null as no payload" do
    ChannelMessagesSpec.ask(ChannelMessagesSpec.connect, %({"type":"room.join","payload":null}))["type"].should eq "joined"
  end

  it "refuses a frame with something after the object as malformed" do
    ChannelMessagesSpec.ask(ChannelMessagesSpec.connect, %({"type":"leave"} {"type":"leave"}))["code"].should eq "malformed"
  end

  it "hands the contract the payload as it was sent: a number keeps every digit" do
    socket = ChannelMessagesSpec.connect("/plain")
    socket.send %({"type":"numbers","payload":{"big":18446744073709551615}})
    socket.receive.should eq %({"type":"numbers","payload":{"big":18446744073709551615}})
  end

  it "answers invalid_payload, and stays open, whatever reading the payload raises" do
    socket = ChannelMessagesSpec.connect("/plain")
    [%({"small":1e39}), %({"zone":"Nowhere/Land"}), %({"big":-1}), %([[[1]]])].each do |payload|
      ChannelMessagesSpec.ask(socket, %({"type":"numbers","payload":#{payload}}))["code"].should eq "invalid_payload"
    end
    nested = "#{"[" * 150}#{"]" * 150}" # deeper than the standard library copies
    ChannelMessagesSpec.ask(socket, %({"type":"numbers","payload":#{nested}}))["code"].should eq "malformed"
    ChannelMessagesSpec.ask(socket, %({"type":"numbers"}))["type"].should eq "numbers"
  end

  it "answers a parent's messages and its own in each subclass, and not a sibling's" do
    alpha = ChannelMessagesSpec.connect("/alpha")
    ChannelMessagesSpec.ask(alpha, {type: "say", payload: {text: "x"}})["payload"]["by"].should eq "Alpha"
    ChannelMessagesSpec.ask(alpha, {type: "alpha"}).should eq JSON.parse(%({"type":"alpha","ref":5}))
    ChannelMessagesSpec.ask(alpha, {type: "beta"})["code"].should eq "unknown_type"

    beta = ChannelMessagesSpec.connect("/beta")
    ChannelMessagesSpec.ask(beta, {type: "beta", ref: "b"}).should eq JSON.parse(%({"type":"beta","ref":"b"}))
    ChannelMessagesSpec.ask(beta, {type: "say", payload: {text: "x"}})["payload"]["by"].should eq "Beta"
    ChannelMessagesSpec.ask(beta, {type: "alpha"})["code"].should eq "unknown_type"

    plain = ChannelMessagesSpec.connect("/plain")
    ChannelMessagesSpec.ask(plain, {type: "say", payload: {text: "x"}})["payload"]["by"].should eq "Plain"
    ChannelMessagesSpec.ask(plain, {type: "alpha"})["code"].should eq "unknown_type"
  end

  it "answers a kept ref with reply_to after other frames were handled" do
    socket = ChannelMessagesSpec.connect("/beta")
    socket.send({type: "later", ref: "first"}.to_json)
    ChannelMessagesSpec.ask(socket, {type: "beta", ref: "second"})["ref"].should eq "second"
    JSON.parse(socket.receive).should eq JSON.parse(%({"type":"later","ref":"first"}))
  end

  it "takes a type named after a channel callback with to:, next to the callback" do
    ChannelMessagesSpec.ask(ChannelMessagesSpec.connect("/alpha"), {type: "ping"})["type"].should eq "pong"
  end

  it "does not compile a message without its handler, with a handler of another type, or a reserved one" do
    pending!("needs the crystal compiler on PATH") unless Process.find_executable("crystal")
    messages_compile_error(%(message "note", Note\ndef on_note(message : Note)\nend)).should be_nil
    messages_compile_error(%(message "note", Note)).not_nil!.should contain "undefined method 'on_note'"
    messages_compile_error(%(message "note", Note\ndef on_note(message : String)\nend)).not_nil!.should contain "expected argument #1 to 'Notes#on_note' to be String, not Note"
    messages_compile_error(%(message "ping", Note)).not_nil!.should contain "name its handler with to:"
    messages_compile_error(%(message "message", Note)).not_nil!.should contain "name its handler with to:"
  end
end
