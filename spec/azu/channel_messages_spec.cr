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

  it "does not compile a message without its handler, with a handler of another type, or declared twice" do
    pending!("needs the crystal compiler on PATH") unless Process.find_executable("crystal")
    messages_compile_error(%(message "note", Note\ndef on_note(message : Note)\nend)).should be_nil
    messages_compile_error(%(message "note", Note)).not_nil!.should contain "undefined method 'on_note'"
    messages_compile_error(%(message "note", Note\ndef on_note(message : String)\nend)).not_nil!.should contain "on_note"
    messages_compile_error(%(message "note", Note\nmessage "note", Note\ndef on_note(message : Note)\nend)).not_nil!.should contain "declared twice"
  end
end
