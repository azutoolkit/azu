require "uuid/json"
require "../../spec_helper"
require "../../../src/azu/ai/testing"

module AISpec
  struct Triage
    include Azu::Request
    getter severity : Int32
    getter summary : String
    validate severity, gte: 1, lte: 4
    validate summary, presence: true
  end

  struct Appointment
    include Azu::Request
    getter at : Time
    getter id : UUID?
  end

  # Answers the replies it was given, in order.
  class Script < Azu::AI::Client
    getter requests = [] of Azu::AI::Request

    def initialize(*replies : Azu::AI::Reply)
      @replies = Array(Azu::AI::Reply).new
      replies.each { |reply| @replies << reply }
    end

    def ask(request : Azu::AI::Request) : Azu::AI::Reply
      @requests << request
      @replies.shift
    end
  end
end

private def reply(text : String, stop = Azu::AI::Stop::Finished) : Azu::AI::Reply
  Azu::AI::Reply.new(Azu::AI::Answer.new(text, "claude-opus-5-6", 10_i64, 4_i64), stop)
end

private def script(*replies) : AISpec::Script
  client = AISpec::Script.new(*replies)
  Azu::AI.config.client = client
  client
end

private def with_llm_events(&) : Array(Azu::Instrumentation::LLMEvent)
  events = [] of Azu::Instrumentation::LLMEvent
  active = true
  Azu::Instrumentation.on_llm(-> { active }) { |event| events << event }
  yield events
  events
ensure
  active = false
end

private def with_env(values : Hash(String, String?), &)
  before = values.keys.to_h { |name| {name, ENV[name]?} }
  values.each { |name, value| ENV[name] = value }
  yield
ensure
  before.try &.each { |name, value| ENV[name] = value }
end

private GOOD = %({"severity": 2, "summary": "Card refused"})

describe Azu::AI do
  after_each { Azu::AI.unfake }

  it "asks and gives the answer, with what the call sets instead of the configuration" do
    model = Azu::AI.fake { |request| "Echo: #{request.prompt}" }
    answer = Azu::AI.ask("Hello", system: "Be short", model: "claude-haiku-5-5", effort: "low", max_tokens: 99)
    answer.text.should eq "Echo: Hello"
    request = model.requests.first
    {request.system, request.model, request.effort, request.max_tokens}.should eq({"Be short", "claude-haiku-5-5", "low", 99})
    request.schema.should be_nil
    Azu::AI.ask("Hello")
    model.requests.last.model.should eq "claude-opus-5-6"
  end

  it "asks nothing while specs run and no fake is installed" do
    expect_raises(Azu::AI::NotConfigured, /Azu::AI.fake/) { Azu::AI.ask("Hello") }
  end

  it "refuses a conversation that cannot be sent" do
    Azu::AI.fake { "never" }
    expect_raises(ArgumentError, /end with a message of the user/) { Azu::AI.ask([Azu::AI::Message.assistant("Hi")]) }
    expect_raises(ArgumentError, /end with a message of the user/) { Azu::AI.ask([] of Azu::AI::Message) }
    expect_raises(ArgumentError, /no text/) { Azu::AI.ask(" ") }
    expect_raises(ArgumentError, /positive/) { Azu::AI.ask("a", max_tokens: 0) }
  end

  describe "a typed answer" do
    it "is held to the contract's schema and passed its rules" do
      model = Azu::AI.fake { GOOD }
      triage = Azu::AI.ask(AISpec::Triage, "My card is refused")
      triage.severity.should eq 2
      model.requests.size.should eq 1
      model.requests.first.schema.not_nil!["additionalProperties"].should be_false
      model.requests.first.schema_name.should eq "AISpec_Triage"
    end

    it "is sent back once with what was wrong" do
      client = script(reply(%({"severity": 9, "summary": "x"})), reply(GOOD))
      events = with_llm_events { Azu::AI.ask(AISpec::Triage, "My card is refused").severity.should eq 2 }
      turns = client.requests.last.messages
      turns.map(&.role.to_s).should eq %w[User Assistant User]
      turns[1].text.should contain %("severity": 9)
      turns[2].text.should contain "- severity: "
      # Both attempts are paid for, so both are counted.
      events.map(&.tokens_in).should eq [10, 10]
      events.map(&.outcome).should eq %w[ok ok]
    end

    it "corrects a date or an id that cannot be read" do
      good = %({"at": "2026-01-02T03:04:05Z", "id": null})
      [%({"at": "next tuesday"}), %({"at": "2026-01-02T03:04:05Z", "id": "seven"})].each do |bad|
        client = script(reply(bad), reply(good))
        Azu::AI.ask(AISpec::Appointment, "When?").at.day.should eq 2
        client.requests.size.should eq 2
      end
    end

    it "raises with the problems when the second answer is wrong too" do
      client = script(reply("not json"), reply(%({"severity": 9, "summary": "x"})))
      invalid = expect_raises(Azu::Structured::Invalid) { Azu::AI.ask(AISpec::Triage, "x") }
      invalid.problems.map(&.field).should eq ["severity"]
      client.requests.size.should eq 2
    end

    it "asks once more when the model could not follow the schema" do
      client = script(reply("", Azu::AI::Stop::SchemaFailed), reply(GOOD))
      Azu::AI.ask(AISpec::Triage, "x").severity.should eq 2
      client.requests.last.messages.size.should eq 1

      script(reply("", Azu::AI::Stop::SchemaFailed), reply("", Azu::AI::Stop::SchemaFailed))
      expect_raises(Azu::AI::SchemaFailed) { Azu::AI.ask(AISpec::Triage, "x") }
    end
  end

  it "looks at why the model stopped before what it wrote, and counts the tokens either way" do
    {Azu::AI::Stop::Declined => Azu::AI::Declined, Azu::AI::Stop::CutOff => Azu::AI::CutOff,
     Azu::AI::Stop::Other => Azu::AI::Unusable, Azu::AI::Stop::Finished => Azu::AI::Unusable}.each do |stop, error|
      script(reply(stop.finished? ? " " : "half an answ", stop))
      events = with_llm_events do
        begin
          Azu::AI.ask("secret prompt")
          fail "expected #{error}"
        rescue ex : Azu::AI::Error
          ex.class.should eq error
          ex.message.to_s.should_not contain "secret prompt"
        end
      end
      events.map { |event| {event.outcome, event.error, event.tokens_in, event.tokens_out} }.should eq [{"error", error.name, 10, 4}]
    end
  end

  it "digests the whole question: another system prompt or schema is another one" do
    Azu::AI.fake { GOOD }
    events = with_llm_events do
      Azu::AI.ask("x")
      Azu::AI.ask("x", system: "y")
      Azu::AI.ask(AISpec::Triage, "x")
      Azu::AI.ask("x")
    end
    digests = events.map(&.prompt_sha256)
    digests.uniq.size.should eq 3
    digests.first.should eq digests.last
  end

  describe Azu::AI::Configuration do
    it "never shows the key" do
      config = Azu::AI::Configuration.new
      config.api_key = "sk-very-secret"
      shown = {config.inspect, config.pretty_inspect, config.api_key.to_s, config.api_key.to_json, "#{config.api_key}"}
      shown.each(&.should_not(contain("sk-very-secret")))
      config.api_key.not_nil!.reveal.should eq "sk-very-secret"
      bad = expect_raises(Azu::AI::NotConfigured) { config.api_key = "sk-very\nsecret" }
      bad.message.to_s.should_not contain "secret"
    end

    it "reads the environment, also what was set after the configuration was made" do
      before = Azu::AI::Configuration.new
      with_env({"AI_PROVIDER" => "custom", "AI_URL" => "http://localhost:11434/v1/", "AI_MODEL" => "llama", "AI_API_KEY" => nil} of String => String?) do
        config = before
        config.endpoint.to_s.should eq "http://localhost:11434/v1/chat/completions"
        config.model.should eq "llama"
        config.api_key.should be_nil
      end
      with_env({"AI_PROVIDER" => "nobody"} of String => String?) do
        expect_raises(Azu::AI::NotConfigured, /anthropic, openai, gemini, grok, custom/) { Azu::AI::Configuration.new.provider }
      end
    end

    it "sends a prompt to a fixed address, or to a server named in the configuration over TLS" do
      config = Azu::AI::Configuration.new
      config.provider = Azu::AI::Provider::Anthropic
      config.endpoint.to_s.should eq "https://api.anthropic.com/v1/messages"
      config.url = "https://elsewhere.example"
      expect_raises(Azu::AI::NotConfigured, /AI_PROVIDER=custom/) { config.endpoint }

      config.provider = Azu::AI::Provider::Custom
      config.endpoint.to_s.should eq "https://elsewhere.example/chat/completions"
      ["http://models.internal/v1", "ftp://localhost", "localhost:11434", "https://user:pw@host/v1", "https://:pw@host/v1", "https://host/v1?key=a", ""].each do |url|
        config.url = url
        expect_raises(Azu::AI::NotConfigured) { config.endpoint }
      end
      ["http://127.0.0.1:1/v1", "http://[::1]:1/v1"].each do |url|
        config.url = url
        config.endpoint.path.should eq "/v1/chat/completions"
      end
    end

    it "stops a strict boot without a key or a model, and only that" do
      with_env({"AI_API_KEY" => nil, "AI_MODEL" => nil, "AI_PROVIDER" => nil, "AI_URL" => nil} of String => String?) do
        config = Azu::AI::Configuration.new
        config.check_boot!(false)
        expect_raises(Azu::Configuration::BootError, /AI_API_KEY/) { config.check_boot!(true) }
        config.api_key = "sk-a"
        config.check_boot!(true)
        config.provider = Azu::AI::Provider::OpenAI
        expect_raises(Azu::Configuration::BootError, /AI_MODEL/) { config.check_boot!(true) }
      end
    end
  end
end
