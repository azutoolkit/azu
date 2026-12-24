require "../../spec_helper"
require "file_utils"
require "../../../src/azu/ai/testing"
require "../../../src/azu/testing/testing"

private CLAUDE = [
  %({"type":"message_start","message":{"model":"claude-opus-5-6","content":[],"usage":{"input_tokens":12,"output_tokens":1}}}),
  %({"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}),
  %({"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hidden"}}),
  %({"type":"ping"}),
  %({"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}),
  %({"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Héllo"}}),
  %({"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"\\n\\n"}}),
  %({"type":"brand_new","x":[1]}),
  %({"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":" you\\n"}}),
  %({"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":7}}),
  %({"type":"message_stop"}),
]

private CHAT = [
  %({"model":"gpt-x","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}],"usage":null}),
  %({"model":"gpt-x","choices":[{"index":0,"delta":{"content":"Héllo"},"finish_reason":null}]}),
  %({"model":"gpt-x","choices":[{"index":0,"delta":{"content":"\\n\\n"},"finish_reason":null}]}),
  %({"model":"gpt-x","choices":[{"index":0,"delta":{"content":" you\\n"},"finish_reason":null}]}),
  %({"model":"gpt-x","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}),
  %({"model":"gpt-x","choices":[],"usage":{"prompt_tokens":12,"completion_tokens":7}}),
  "[DONE]",
]

private def wire(events : Array(String)) : String
  events.join { |data| "event: x\ndata: #{data}\n\n" }
end

private def request(model = "claude-opus-5-6") : Azu::AI::Request
  Azu::AI::Request.new(model, [Azu::AI::Message.user("Hi")])
end

private def config(provider = Azu::AI::Provider::Anthropic, **times) : Azu::AI::Configuration
  config = Azu::AI::Configuration.new
  config.provider = provider
  config.api_key = "sk-secret"
  config.retries = 0
  config.deadline = times[:deadline]? || 5.seconds
  config.stream_deadline = times[:stream_deadline]? || 10.seconds
  config
end

# A provider that is driven by hand, a connection at a time: the block gets the socket after the request was read.
private def provider(tls : OpenSSL::SSL::Context::Server? = nil, host = "127.0.0.1", &talk : IO, Int32 ->)
  server = TCPServer.new(host, 0)
  spawn do
    turn = 0
    while socket = server.accept?
      turn += 1
      begin
        io = tls ? OpenSSL::SSL::Socket::Server.new(socket, tls, sync_close: true) : socket
        next unless asked = HTTP::Request.from_io(io).as?(HTTP::Request)
        asked.body.try(&.gets_to_end)
        talk.call(io, turn)
      rescue IO::Error | OpenSSL::Error
      ensure
        socket.close rescue nil
      end
    end
  end
  {server, URI.parse("#{tls ? "https" : "http"}://#{host == "::1" ? "[::1]" : "localhost"}:#{server.local_address.port}/v1/test")}
end

private def head(io : IO, status = "200 OK", type = "text/event-stream") : Nil
  io << "HTTP/1.1 " << status << "\r\nContent-Type: " << type << "\r\nConnection: close\r\n\r\n"
  io.flush
end

private def say(io : IO, events : Array(String)) : Nil
  io << wire(events)
  io.flush
end

# Whether the other side goes away within a second.
private def gone?(io : IO) : Bool
  io.as(TCPSocket).read_timeout = 1.second
  io.read_byte.nil?
rescue IO::TimeoutError
  false
rescue IO::Error
  true
end

private def ipv6? : Bool
  TCPServer.open("::1", 0) { true }
rescue IO::Error
  false
end

private def eventually(within = 2.seconds, & : -> Bool) : Bool
  limit = Time.instant + within
  until yield
    return false if Time.instant > limit
    sleep 5.milliseconds
  end
  true
end

private def listening(events : Array(Azu::Instrumentation::LLMEvent), &)
  on = true
  Azu::Instrumentation.on_llm { |event| events << event if on }
  yield
ensure
  on = false
end

# Gives a byte at a time from *cut* on, as a slow connection does.
private class Drip < IO
  def initialize(text : String, @cut : Int32)
    @io = IO::Memory.new(text)
  end

  def read(slice : Bytes) : Int32
    @io.read(slice[0, Math.min(slice.size, @io.pos < @cut ? @cut - @io.pos : 1)])
  end

  def write(slice : Bytes) : Nil
  end
end

describe Azu::AI::Reader do
  {"Claude's" => CLAUDE, "Chat Completions'" => CHAT}.each do |name, events|
    it "reads #{name} events, however they are cut" do
      text = wire(events)
      {text, text.gsub("\n", "\r\n")}.each do |sent|
        (0..sent.bytesize).each do |cut|
          reader = events.same?(CLAUDE) ? Azu::AI::Anthropic::Reader.new("asked") : Azu::AI::ChatCompletions::Reader.new("asked")
          source = Azu::AI::ServerEvents.new(Drip.new(sent, cut))
          pieces = [] of String
          while data = source.next?
            reader.take(data).try { |piece| pieces << piece }
          end
          pieces.should eq ["Héllo", "\n\n", " you\n"]
          reader.ended?.should be_true
          answer = reader.reply.answer
          {answer.text, answer.tokens_in, answer.tokens_out}.should eq({"Héllo\n\n you\n", 12, 7})
          answer.model.should eq(events.same?(CLAUDE) ? "claude-opus-5-6" : "gpt-x")
        end
      end
    end
  end

  it "says why the model stopped" do
    {"end_turn" => "Finished", "stop_sequence" => "Finished", "max_tokens" => "CutOff", "model_context_window_exceeded" => "CutOff",
     "refusal" => "Declined", "pause_turn" => "Other"}.each do |reason, stop|
      reader = Azu::AI::Anthropic::Reader.new("m")
      reader.take(%({"type":"message_delta","delta":{"stop_reason":"#{reason}"},"usage":{"output_tokens":7}}))
      reader.reply.stop.to_s.should eq stop
    end
    {"stop" => "Finished", "length" => "CutOff", "content_filter" => "Declined", "tool_calls" => "ToolUse"}.each do |reason, stop|
      reader = Azu::AI::ChatCompletions::Reader.new("m")
      reader.take(%({"choices":[{"delta":{},"finish_reason":"#{reason}"}]}))
      reader.reply.stop.to_s.should eq stop
    end
    refused = Azu::AI::ChatCompletions::Reader.new("m")
    refused.take(%({"choices":[{"delta":{"refusal":"I can't"}}]})).should be_nil
    refused.take(%({"choices":[{"delta":{},"finish_reason":"stop"}]}))
    refused.reply.stop.declined?.should be_true
  end

  it "names the model that went on after a fallback, and keeps what was written" do
    reader = Azu::AI::Anthropic::Reader.new("m")
    reader.take(CLAUDE[0])
    reader.take(%({"type":"content_block_delta","delta":{"type":"text_delta","text":"One"}}))
    reader.take(%({"type":"content_block_start","content_block":{"type":"fallback","from":{"model":"a"},"to":{"model":"claude-opus-4-8"}}}))
    reader.take(%({"type":"content_block_delta","delta":{"type":"text_delta","text":" two"}}))
    reader.take(CLAUDE[-2])
    {reader.reply.answer.model, reader.reply.answer.text[0, 7]}.should eq({"claude-opus-4-8", "One two"})
  end

  it "takes a stream that never said why it stopped as broken off" do
    reader = Azu::AI::Anthropic::Reader.new("m")
    CLAUDE[0..8].each { |event| reader.take(event) }
    expect_raises(Azu::AI::Unavailable, /broke off/) { reader.reply }
  end

  it "refuses a line without an end" do
    expect_raises(Azu::AI::Unusable, /too long/) { Azu::AI::ServerEvents.new(IO::Memory.new("data: " + "x" * (2 * 1024 * 1024))).next? }
  end
end

describe "Azu::AI::Http#stream" do
  it "asks for a stream" do
    body = JSON.parse(Azu::AI::Anthropic.body(request, true, stream: true))
    body["stream"].should eq true
    JSON.parse(Azu::AI::Anthropic.body(request, true)).as_h.has_key?("stream").should be_false
    chat = JSON.parse(Azu::AI::ChatCompletions.body(request, Azu::AI::Provider::OpenAI, stream: true))
    {chat["stream"], chat["stream_options"]}.should eq({true, {"include_usage" => true}})
  end

  it "gives each piece as it arrives" do
    said = ::Channel(Nil).new
    server, uri = provider do |io, _|
      head(io)
      say(io, CLAUDE[0..5])
      said.receive # goes on only after the first piece was given
      say(io, CLAUDE[6..])
    end
    pieces = [] of String
    reply = Azu::AI::Http.new(config, uri).stream(request, Azu::AI::Handle.new) do |text|
      said.send(nil) if pieces.empty?
      pieces << text
    end
    pieces.should eq ["Héllo", "\n\n", " you\n"]
    {reply.answer.text, reply.stop.finished?}.should eq({"Héllo\n\n you\n", true})
  ensure
    server.try(&.close)
  end

  it "takes a whole answer from a server that knows no streams" do
    server, uri = provider do |io, _|
      head(io, type: "application/json")
      io << %({"model":"m","choices":[{"message":{"content":"All of it"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":4}})
    end
    pieces = [] of String
    handle = Azu::AI::Handle.new
    Azu::AI::Http.new(config(Azu::AI::Provider::Grok), uri).stream(request, handle) { |text| pieces << text }
    pieces.should eq ["All of it"]
    {handle.tokens_in, handle.tokens_out}.should eq({3, 4})
  ensure
    server.try(&.close)
  end

  it "tries again before the first piece, also after an error event, and never after it" do
    overloaded = %({"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}})
    turns = 0
    server, uri = provider do |io, turn|
      turns = turn
      case turn
      when 1 then head(io, "529 Busy", "application/json")
      when 2 then head(io); say(io, [CLAUDE[0], overloaded])
      when 3 then head(io); say(io, CLAUDE)
      else        head(io); say(io, CLAUDE[0..5] + [overloaded])
      end
    end
    patient = config
    patient.retries = 2
    with_fake_clock do
      Azu::AI::Http.new(patient, uri).stream(request, Azu::AI::Handle.new) { }.answer.text.should eq "Héllo\n\n you\n"
      turns.should eq 3
      pieces = [] of String
      expect_raises(Azu::AI::Unavailable, /error of its own/) { Azu::AI::Http.new(patient, uri).stream(request, Azu::AI::Handle.new) { |text| pieces << text } }
      {pieces, turns}.should eq({["Héllo"], 4})
    end
  ensure
    server.try(&.close)
  end

  it "says what went wrong without the key" do
    server, uri = provider do |io, turn|
      case turn
      when 1 then head(io, "401 No", "application/json"); io << "{}"
      when 2 then head(io); say(io, [%({"error":{"type":"invalid_request_error","message":"no sk-secret here"}})])
      when 3 then head(io); say(io, [%({"type":"content_block_delta"})])
      when 4 then head(io); say(io, ["not json"])
      else        head(io); say(io, CLAUDE[0..5])
      end
    end
    http = Azu::AI::Http.new(config, uri)
    ask = -> { http.stream(request, Azu::AI::Handle.new) { } }
    expect_raises(Azu::AI::Rejected) { ask.call }
    expect_raises(Azu::AI::Unusable, "ended the answer with an error: no #{Azu::AI::Key::HIDDEN} here") { ask.call }
    expect_raises(Azu::AI::Unusable, /could not be read/) { ask.call }
    expect_raises(Azu::AI::Unusable, /could not be read/) { ask.call }
    expect_raises(Azu::AI::Unavailable, /broke off/) { ask.call }
  ensure
    server.try(&.close)
  end

  it "takes a server that hangs up without an answer, or talks something else, as unavailable" do
    server, uri = provider { |io, turn| io << "SSH-2.0\r\n\r\n" if turn > 1 }
    http = Azu::AI::Http.new(config, uri)
    2.times { expect_raises(Azu::AI::Unavailable, /could not be reached, or broke off/) { http.ask(request) } }
  ensure
    server.try(&.close)
  end

  it "stops while it waits to ask again" do
    turns = 0
    server, uri = provider { |io, turn| turns = turn; head(io, "529 Busy\r\nRetry-After: 20", "application/json") }
    patient = config(deadline: 60.seconds, stream_deadline: 60.seconds)
    patient.retries = 2
    handle = Azu::AI::Handle.new
    spawn { eventually { turns == 1 }; handle.stop }
    started = Time.instant
    expect_raises(Azu::AI::Stopped) { Azu::AI::Http.new(patient, uri).stream(request, handle) { } }
    (Time.instant - started).should be < 2.seconds
    turns.should eq 1
  ensure
    server.try(&.close)
  end

  it "lets what the block raises pass, and closes the connection" do
    closed = ::Channel(Bool).new(2)
    server, uri = provider { |io, _| head(io); say(io, CLAUDE[0..5]); closed.send(gone?(io)) }
    http = Azu::AI::Http.new(config, uri)
    expect_raises(IO::Error, "the reader left") { http.stream(request, Azu::AI::Handle.new) { raise IO::Error.new("the reader left") } }
    closed.receive.should be_true
    http.stream(request, Azu::AI::Handle.new) { break }
    closed.receive.should be_true
  ensure
    server.try(&.close)
  end

  it "stops at once while the model is still thinking" do
    closed = ::Channel(Bool).new(1)
    thinking = ::Channel(Nil).new
    server, uri = provider { |io, _| head(io); say(io, CLAUDE[0..3]); thinking.send(nil); closed.send(gone?(io)) }
    handle = Azu::AI::Handle.new
    spawn { thinking.receive; sleep 20.milliseconds; handle.stop }
    started = Time.instant
    expect_raises(Azu::AI::Stopped) { Azu::AI::Http.new(config, uri).stream(request, handle) { } }
    (Time.instant - started).should be < 1.second
    closed.receive.should be_true
    handle.tokens_in.should eq 12
    expect_raises(Azu::AI::Stopped) { Azu::AI::Http.new(config, uri).stream(request, handle) { } }
  ensure
    server.try(&.close)
  end

  it "ends a silence, and a stream that never comes to an end" do
    server, uri = provider do |io, turn|
      head(io)
      say(io, CLAUDE[0..5])
      turn == 1 ? sleep(1.second) : 100.times { say(io, [CLAUDE[3]]); sleep 10.milliseconds }
    end
    expect_raises(Azu::AI::Unavailable, /did not answer in time/) { Azu::AI::Http.new(config(deadline: 100.milliseconds), uri).stream(request, Azu::AI::Handle.new) { } }
    started = Time.instant
    expect_raises(Azu::AI::Unavailable, /did not answer in time/) { Azu::AI::Http.new(config(stream_deadline: 150.milliseconds), uri).stream(request, Azu::AI::Handle.new) { } }
    (Time.instant - started).should be < 800.milliseconds
  ensure
    server.try(&.close)
  end

  it "holds `ask` to its deadline when the headers trickle" do
    server, uri = provider { |io, _| io << "HTTP/1.1 200 OK\r\n"; 100.times { |i| io << "X-#{i}: 1\r\n"; io.flush; sleep 10.milliseconds } }
    started = Time.instant
    expect_raises(Azu::AI::Unavailable, /did not answer in time/) { Azu::AI::Http.new(config(deadline: 150.milliseconds), uri).ask(request) }
    (Time.instant - started).should be < 800.milliseconds
  ensure
    server.try(&.close)
  end

  it "asks over TLS only a server whose certificate is valid for its name" do
    next pending!("openssl is not installed") unless Process.find_executable("openssl")
    dir = File.tempname("azu-ai-tls")
    Dir.mkdir_p(dir)
    make = ->(name : String, names : String) do
      Process.run("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=#{name}", "-addext", "subjectAltName=#{names}",
                              "-keyout", "#{dir}/#{name}.key", "-out", "#{dir}/#{name}.crt"]).success?.should be_true
      context = OpenSSL::SSL::Context::Server.new
      context.private_key = "#{dir}/#{name}.key"
      context.certificate_chain = "#{dir}/#{name}.crt"
      context
    end
    trusted = ENV["SSL_CERT_FILE"]?
    good, good_uri = provider(make.call("localhost", "DNS:localhost")) { |io, _| head(io); say(io, CLAUDE) }
    other, other_uri = provider(make.call("elsewhere.test", "DNS:elsewhere.test")) { |io, _| head(io); say(io, CLAUDE) }

    expect_raises(Azu::AI::Unavailable, /could not be reached/) { Azu::AI::Http.new(config, good_uri).ask(request) }
    ENV["SSL_CERT_FILE"] = "#{dir}/localhost.crt"
    Azu::AI::Http.new(config, good_uri).stream(request, Azu::AI::Handle.new) { }.answer.text.should eq "Héllo\n\n you\n"
    if ipv6?
      six, six_uri = provider(make.call("six", "IP:::1"), "::1") { |io, _| head(io); say(io, CLAUDE) }
      ENV["SSL_CERT_FILE"] = "#{dir}/six.crt"
      Azu::AI::Http.new(config, six_uri).stream(request, Azu::AI::Handle.new) { }.stop.finished?.should be_true
      six.close
    end
    ENV["SSL_CERT_FILE"] = "#{dir}/elsewhere.test.crt"
    expect_raises(Azu::AI::Unavailable, /could not be reached/) { Azu::AI::Http.new(config, other_uri).ask(request) }
  ensure
    ENV["SSL_CERT_FILE"] = trusted
    good.try(&.close)
    other.try(&.close)
    FileUtils.rm_rf(dir) if dir
  end
end

describe "Azu::AI.stream" do
  after_each { Azu::AI.unfake }

  it "gives the pieces and the whole answer, and counts the call once" do
    events = [] of Azu::Instrumentation::LLMEvent
    fake = Azu::AI.fake { Azu::AI::Answer.new("One two  three\n", "m", 5, 6) }
    pieces = [] of String
    listening(events) do
      Azu::AI.stream("Count", system: "Short") { |text| pieces << text }.text.should eq "One two  three\n"
    end
    pieces.should eq ["One ", "two  ", "three\n"]
    fake.requests.first.system.should eq "Short"
    events.map { |event| {event.outcome, event.tokens_in, event.tokens_out} }.should eq [{"ok", 5, 6}]
  end

  it "reports a call the block left, or the handle stopped, as stopped" do
    events = [] of Azu::Instrumentation::LLMEvent
    Azu::AI.fake { Azu::AI::Answer.new("One two three", "m", 5, 6) }
    listening(events) do
      Azu::AI.stream("Count") { |text| break text }.should eq "One "
      handle = Azu::AI::Handle.new
      expect_raises(Azu::AI::Stopped) { Azu::AI.stream("Count", handle: handle) { handle.stop } }
    end
    events.map { |event| {event.outcome, event.error, event.tokens_in} }.should eq [{"stopped", nil, 5}, {"stopped", nil, 5}]
  end

  it "raises why the model stopped after what it wrote" do
    Azu::AI.fake { Azu::AI::Reply.new(Azu::AI::Answer.new("I will"), Azu::AI::Stop::Declined) }
    text = ""
    expect_raises(Azu::AI::Declined) { Azu::AI.stream("Do") { |piece| text += piece } }
    text.should eq "I will"
  end

  it "works with a client that only asks, and asks nobody without one" do
    Azu::AI.config.client = StreamSpec::Whole.new
    pieces = [] of String
    Azu::AI.stream("Hi") { |text| pieces << text }
    pieces.should eq ["all at once"]
    Azu::AI.unfake
    expect_raises(Azu::AI::NotConfigured) { Azu::AI.stream("Hi") { } }
  end
end

module StreamSpec
  class Whole < Azu::AI::Client
    def ask(request : Azu::AI::Request) : Azu::AI::Reply
      Azu::AI::Reply.new(Azu::AI::Answer.new("all at once"))
    end
  end

  # Writes a word, then thinks until it is stopped.
  class Thinker < Azu::AI::Client
    getter handles = [] of Azu::AI::Handle

    def ask(request : Azu::AI::Request) : Azu::AI::Reply
      raise "not here"
    end

    def stream(request : Azu::AI::Request, handle : Azu::AI::Handle, & : String ->) : Azu::AI::Reply
      @handles << handle
      yield "#{request.prompt}..."
      until handle.stopped?
        sleep 2.milliseconds
      end
      handle.check
      raise "stopped above"
    end
  end

  struct Ask
    include Azu::Request
    getter question : String
  end

  struct AskEndpoint
    include Azu::Endpoint(Ask, Azu::Response::EventStream)
    get "/ai-stream-spec"

    def call : Azu::Response::EventStream
      Azu::AI.events(ask.question, heartbeat: 20.milliseconds)
    end
  end

  class Page < Azu::Spark::Component
    state answer : String = ""
    state now : String = "idle"

    event def ask(question : String) : Nil
      Azu::AI.stream(socket, question)
    end

    def handle_info(message : Azu::PubSub::Message, socket : Azu::Spark::Socket) : Nil
      Azu::AI::Progress.from?(message).try do |progress|
        self.answer = progress.text
        self.now = progress.reason || progress.state.to_s
      end
    end

    def render
      span answer, id: "answer"
      span now, id: "now"
    end
  end
end

describe "Azu::AI.events" do
  after_each { Azu::AI.unfake }

  it "sends the pieces, then `done`, under the id of the request" do
    Azu::AI.fake { "One\r\ntwo" }
    events = [] of Azu::Instrumentation::LLMEvent
    listening(events) do
      Azu::Testing::Client.open do |app|
        app.request_id = "req-stream-1"
        body = app.get("/ai-stream-spec", params: {question: "Hi"}).body
        body.should contain "id: 1\nevent: start\n"
        body.should contain %(event: text\ndata: {"text":"One\\r\\n"}\n\n)
        body.should contain %(event: text\ndata: {"text":"two"}\n\n)
        body.should end_with "event: done\ndata: {}\n\n"
      end
    end
    events.map(&.request_id).should eq ["req-stream-1"]
  end

  it "tells the page a word about an error, and nothing of the provider's" do
    Azu::AI.fake { raise Azu::AI::Unusable.new("Claude said: secret detail") }
    Azu::Testing::Client.open do |app|
      body = app.get("/ai-stream-spec", params: {question: "Hi"}).body
      body.should contain %(event: failed\ndata: {"reason":"failed","message":"The answer could not be written."})
      body.should_not contain "secret"
      body.should_not contain "event: done"
      Azu::AI.fake { Azu::AI::Reply.new(Azu::AI::Answer.new("I will"), Azu::AI::Stop::Declined) }
      app.get("/ai-stream-spec", params: {question: "Hi"}).body.should contain %("reason":"declined")
    end
  end

  it "asks nothing for a browser that connects again by itself" do
    fake = Azu::AI.fake { "One" }
    Azu::Testing::Client.open do |app|
      app.get("/ai-stream-spec", params: {question: "Hi"}, headers: {"Last-Event-ID" => "1"}).body.should contain %("reason":"interrupted")
    end
    fake.requests.should be_empty
  end

  {1, 3}.each do |threads|
    it "stops the call when the reader leaves (#{threads} server threads)" do
      thinker = Azu::AI.config.client = StreamSpec::Thinker.new
      server = Azu::ThreadedServer.new(Azu::App.default.dispatcher(Azu::Testing::Client.default_handlers), threads).as(HTTP::Server)
      address = server.bind_tcp("127.0.0.1", 0)
      spawn { server.listen }
      reader = TCPSocket.new("127.0.0.1", address.port)
      reader << "GET /ai-stream-spec?question=Hi HTTP/1.1\r\nHost: x\r\n\r\n"
      reader.flush
      while line = reader.gets
        break if line.includes?("Hi...")
      end
      thinker.handles.first.stopped?.should be_false
      reader.close
      eventually { thinker.handles.first.stopped? }.should be_true
    ensure
      server.try(&.close)
    end
  end
end

private def shows(view, text : String) : Nil
  eventually { view.settle.html.includes?(text) }.should be_true
end

describe "Azu::AI.stream to a Spark component" do
  after_each { Azu::AI.unfake }

  it "sends the whole text so far and how it ended" do
    Azu::AI.fake { "One two" }
    Azu::Spark::Testing.mount(StreamSpec::Page) do |view|
      view.trigger("ask", question: "Hi")
      shows(view, "Done")
      view.html.should contain "One two"
      Azu::AI.fake { raise Azu::AI::Unavailable.new("secret detail") }
      view.trigger("ask", question: "Hi")
      shows(view, "busy")
      view.html.should_not contain "secret"
    end
  end

  it "stops the answer when another question is asked and when the component is gone" do
    thinker = StreamSpec::Thinker.new
    Azu::AI.config.client = thinker
    Azu::Spark::Testing.mount(StreamSpec::Page) do |view|
      view.trigger("ask", question: "First")
      shows(view, "First...")
      view.html.should contain "Writing"
      view.trigger("ask", question: "Second")
      shows(view, "Second...")
      thinker.handles.map(&.stopped?).should eq [true, false]
    end
    thinker.handles.map(&.stopped?).should eq [true, true]
  end

  it "knows its own messages only" do
    Azu::AI::Progress.from?(Azu::PubSub::Message.new("chat", %({"text":"x","state":"done"}))).should be_nil
    Azu::AI::Progress.from?(Azu::PubSub::Message.new(Azu::AI::Progress::TOPIC, "junk")).should be_nil
  end
end
