require "log/spec"
require "../../spec_helper"
require "../../../src/azu/ai/assistant"
require "../../../src/azu/ai/testing"

module AssistantSpec
  class_getter ran = [] of String

  struct Note
    include Azu::Response
    include JSON::Serializable
    getter text : String
    getter by : String

    def initialize(@text : String, @by : String)
      AssistantSpec.ran << text
    end

    def render
      to_json
    end
  end

  struct NoteRequest
    include Azu::Request
    @[Azu::Doc("What to write down")]
    getter text : String = ""
    getter copies : Int32 = 1
    validate text, presence: true, size: 1..100_000
    validate copies, gte: 1, lte: 3
  end

  struct WriteEndpoint
    include Azu::Endpoint(NoteRequest, Note)
    require_delegation "notes:write"
    mcp_tool "notes.write", title: "Write a note", description: "Writes a note"

    def call : Note
      content_type "application/json"
      agent = principal!.as(Azu::Auth::Agent)
      Note.new(note_request.text, "#{agent.id} for #{agent.delegator.try(&.id)}, second factor #{agent.mfa_verified?}")
    end
  end

  struct SendEndpoint
    include Azu::Endpoint(NoteRequest, Note)
    mcp_tool "notes_send", confirm: true

    def call : Note
      content_type "application/json"
      Note.new("sent #{note_request.text}", principal!.id)
    end
  end

  struct SecretEndpoint
    include Azu::Endpoint(Azu::BareRequest, Note)
    require_mfa!
    mcp_tool "notes_secret"

    def call : Note
      Note.new("secret", principal!.id)
    end
  end

  # What the page of one person says; nobody else's.
  struct ReadEndpoint
    include Azu::Endpoint(NoteRequest, Note)
    mcp_tool "notes_read"

    def call : Note
      content_type "application/json"
      owner = principal!.as?(Azu::Auth::Agent).try(&.delegator).try(&.id)
      raise Azu::Response::NotFound.new("/notes") unless params.path["owner"]? == owner
      Note.new("the note of #{owner}", principal!.id)
    end
  end

  struct ApproveEndpoint
    include Azu::Endpoint(Azu::BareRequest, Note)
    humans_only!
    mcp_tool "notes_approve"

    def call : Note
      Note.new("approved", principal!.id)
    end
  end

  class_getter app : Azu::App do
    app = Azu::App.new
    app.config.auth.enabled = true
    app.routes do
      post "/notes", WriteEndpoint, public: false
      post "/notes/send", SendEndpoint, public: false
      get "/notes/secret", SecretEndpoint, public: false
      get "/notes/of/:owner", ReadEndpoint, public: false
      post "/notes/approve", ApproveEndpoint, public: false
    end
    app
  end

  ADA = Azu::Auth::Identity.new("ada", permissions: ["notes:write"], mfa_verified: true)
  BOB = Azu::Auth::Identity.new("bob")
  ALL = %w[notes.write notes_send notes_secret notes_read]

  # A token with fewer scopes than the person has permissions.
  class Narrow < Azu::Auth::Identity
    def scopes : Enumerable(String)
      ["other"]
    end
  end

  # A provider that answers its replies in order and keeps the bodies it was sent.
  class Provider
    getter bodies = [] of JSON::Any

    def initialize(@replies : Array(String))
      @server = HTTP::Server.new do |context|
        @bodies << JSON.parse(context.request.body.not_nil!)
        context.response.content_type = "application/json"
        context.response.print @replies.shift
      end
      @address = @server.bind_tcp("127.0.0.1", 0)
      spawn { @server.listen }
    end

    def install(provider : Azu::AI::Provider) : Nil
      config = Azu::AI::Configuration.new
      config.provider = provider
      config.api_key = "sk-hidden"
      config.model = "m-1"
      Azu::AI.config.client = Azu::AI::Http.new(config, URI.parse("http://127.0.0.1:#{@address.port}/v1"))
    end

    def close : Nil
      Azu::AI.config.client = nil
      @server.close
    end
  end
end

private def helper(person = AssistantSpec::ADA, tools = AssistantSpec::ALL, **options) : Azu::AI::Assistant
  Azu::AI::Assistant.new(**options, for: person, tools: tools, app: AssistantSpec.app)
end

private def restored(json : String, person = AssistantSpec::ADA, **options) : Azu::AI::Assistant
  Azu::AI::Assistant.from_json(json, **options, for: person, app: AssistantSpec.app)
end

# Gives the replies one after another.
private def script(*replies) : Azu::AI::Fake
  left = [] of String | Azu::AI::Reply
  replies.each { |reply| left << reply }
  Azu::AI.fake { left.shift }
end

private def use(tool : String, arguments = {text: "milk"}) : Azu::AI::Reply
  Azu::AI.use(tool, arguments)
end

private def results(model : Azu::AI::Fake) : Array(Azu::AI::ToolResult)
  model.requests.last.messages.last.results
end

describe Azu::AI::Assistant do
  before_each { AssistantSpec.ran.clear }
  after_each { Azu::AI.unfake }

  describe "who it is to the endpoints" do
    it "is an agent for the person, with what the person may do" do
      model = script(use("notes_write"), "Written.")
      turn = helper.ask("Write down milk")
      {turn.finished?, turn.text}.should eq({true, "Written."})
      call = turn.calls.first
      {call.tool, call.title, call.outcome.to_s}.should eq({"notes.write", "Write a note", "Ok"})
      JSON.parse(call.result.to_s)["by"].should eq "assistant for ada, second factor false"
      results(model).first.error.should be_false
    end

    it "has the scopes of the person's token, and none of its claims of a second factor" do
      claims = {"amr" => JSON.parse(%(["otp"])), "team" => JSON::Any.new("x")}
      person = AssistantSpec::Narrow.new("ada", permissions: ["notes:write"], claims: claims)
      seen = nil
      app = Azu::App.new
      app.config.auth.enabled = true
      app.router.before_dispatch { |context, _route| seen = context.principal }
      app.routes { post "/notes", AssistantSpec::WriteEndpoint, public: false }
      script(use("notes_write"), "No.")
      Azu::AI::Assistant.new(for: person, tools: ["notes.write"], app: app).ask("Write").calls.first.outcome.failed?.should be_true
      agent = seen.not_nil!
      {agent.permissions.to_a, agent.claims.keys}.should eq({[] of String, ["team"]})
    end

    it "may do no more than the person" do
      model = script(use("notes_write"), "I may not.")
      turn = helper(AssistantSpec::BOB).ask("Write down milk")
      turn.calls.first.outcome.failed?.should be_true
      {results(model).first.error, AssistantSpec.ran}.should eq({true, [] of String})
    end

    it "is refused where a second factor is asked, and sees no other person's record" do
      script(use("notes_secret", {} of String => String).and_use("notes_read", {owner: "bob", text: "x"})
        .and_use("notes_read", {owner: "ada", text: "x"}), "No.")
      turn = helper.ask("Read everything")
      turn.calls.map(&.outcome.to_s).should eq %w[Failed Failed Ok]
      AssistantSpec.ran.should eq ["the note of ada"]
    end

    it "is offered no tool that is for people only, and none it was not told to take" do
      expect_raises(ArgumentError, /no tool "notes_approve"/) { helper(tools: ["notes_approve"]) }
      expect_raises(ArgumentError, /Name the tools/) { helper(tools: [] of String) }
      expect_raises(ArgumentError, /not among the tools/) { helper(tools: ["notes_read"], confirm: ["notes_send"]) }

      model = script(use("notes_read", {owner: "ada", text: "x"}).and_use("made_up"), "No.")
      turn = helper(tools: ["notes.write"]).ask("Read mine")
      model.requests.first.tools.map(&.name).should eq ["notes_write"]
      turn.calls.map(&.outcome.to_s).should eq %w[Failed Failed]
      results(model).map(&.text).should eq ["There is no tool notes_read", "There is no tool made_up"]
      AssistantSpec.ran.should be_empty
    end

    it "acts for a signed-in person only" do
      agent = Azu::Auth::Agent.new("a-1", delegator: AssistantSpec::ADA)
      expect_raises(Azu::AI::Refused, /not for an agent/) { helper(agent) }
      expect_raises(Azu::AI::Refused, /enrolling/) { helper(Azu::Auth::Identity.new("new", enrolment_pending: true)) }

      signed_in = true
      person = Azu::Auth::Identity.new("ada", permissions: ["notes:write"], validator: ->(_context : HTTP::Server::Context) { signed_in })
      script(use("notes_write"), use("notes_write"), "Done")
      assistant = helper(person)
      expect_raises(Azu::AI::Refused, /no longer valid/) { assistant.ask("Write twice") { signed_in = false } }
      AssistantSpec.ran.size.should eq 1
    end
  end

  it "tells the model what was wrong with a call, so it can correct it" do
    broken = Azu::AI::Reply.new(Azu::AI::Answer.new(""), Azu::AI::Stop::ToolUse, [Azu::AI::ToolCall.new("c", "notes_write", nil)])
    model = script(use("notes_write", {text: "milk", copies: 9}), use("notes_write", {text: "milk", colour: "red"}), broken, use("notes_write"), "Ok")
    helper.ask("Write").calls.map(&.outcome.to_s).should eq %w[Failed Failed Failed Ok]
    said = model.requests.last.messages.flat_map(&.results).map(&.text)
    said[0].should contain "copies"
    said[1].should contain "colour"
    said[2].should contain "must be a JSON object"
    AssistantSpec.ran.should eq ["milk"]
  end

  it "goes on with the conversation, and tells the block of each call before it runs" do
    model = script(use("notes_write"), "Done.", "Milk.")
    seen = [] of {String, Int32}
    assistant = helper(system: "Be brief")
    assistant.ask("Write") { |call| seen << {call.tool, AssistantSpec.ran.size} }
    seen.should eq [{"notes.write", 0}]
    turn = assistant.ask("What did I write?")
    {turn.text, turn.calls.size}.should eq({"Milk.", 0})
    model.requests.last.messages.map(&.role.to_s).should eq %w[User Assistant User Assistant User]
    model.requests.map(&.system).uniq!.should eq ["Be brief"]
    assistant.resume.text.should eq "Milk."
    model.requests.size.should eq 3
  end

  it "takes no words after the tools as done, but not an empty answer" do
    script(use("notes_write"), "", "Next")
    assistant = helper
    assistant.ask("Write").finished?.should be_true
    assistant.ask("And?").text.should eq "Next"
    script("")
    expect_raises(Azu::AI::Unusable, /without any text/) { helper.ask("Hi") }
  end

  it "runs nothing of an answer that was not finished, and can go on after it" do
    {Azu::AI::Stop::CutOff => Azu::AI::CutOff, Azu::AI::Stop::Declined => Azu::AI::Declined,
     Azu::AI::Stop::SchemaFailed => Azu::AI::SchemaFailed, Azu::AI::Stop::Other => Azu::AI::Unusable}.each do |stop, error|
      call = use("notes_write")
      script(use("notes_write", {text: "first"}), Azu::AI::Reply.new(call.answer, stop, call.calls), "Done")
      AssistantSpec.ran.clear
      assistant = helper
      raised = expect_raises(Azu::AI::Error) { assistant.ask("Write") }
      raised.class.should eq error
      AssistantSpec.ran.should eq ["first"]
      assistant.calls.map(&.outcome.to_s).should eq ["Ok"]
      restored(assistant.to_json).resume.text.should eq "Done"
      AssistantSpec.ran.should eq ["first"]
    end
  end

  it "leaves the conversation whole when the block is left" do
    model = script(use("notes_write").and_use("notes_read", {owner: "ada", text: "x"}), "Fine.")
    assistant = helper
    assistant.ask("Write") { |call| break if call.tool == "notes_read" }
    AssistantSpec.ran.should eq ["milk"]
    assistant.ask("Never mind").text.should eq "Fine."
    AssistantSpec.ran.should eq ["milk"]
    model.requests.last.messages[-2].results.map(&.error).should eq [false, true]
  end

  describe "a call a person must allow" do
    it "waits, also stored, and runs exactly what was shown" do
      model = script(use("notes_send").and_use("notes_write", {text: "milk"}), "Sent.")
      assistant = helper
      turn = assistant.ask("Write and send")
      {turn.waiting?, turn.calls.map(&.outcome.to_s)}.should eq({true, %w[Open Ok]})
      turn.pending.map { |call| {call.tool, call.arguments} }.should eq [{"notes_send", {"text" => JSON::Any.new("milk")}}]
      AssistantSpec.ran.should eq ["milk"]
      model.requests.size.should eq 1

      later = restored(assistant.to_json)
      later.resume.question.should eq turn.question
      turn = later.decide(turn.question.not_nil!, approve: true)
      {turn.text, turn.calls.map(&.outcome.to_s)}.should eq({"Sent.", %w[Ok Ok]})
      AssistantSpec.ran.should eq ["milk", "sent milk"]
      results(model).map(&.id).should eq model.requests.last.messages[1].calls.map(&.id)
    end

    it "tells the model of a no, and takes another question as one" do
      model = script(use("notes_send"), "Not sent.", use("notes_send"), "All right.")
      assistant = helper
      turn = assistant.decide(assistant.ask("Send").question.not_nil!, approve: false)
      {turn.text, turn.calls.first.outcome.to_s, results(model).first.error}.should eq({"Not sent.", "Declined", true})
      old = assistant.ask("Send").question.not_nil!
      assistant.ask("Something else").text.should eq "All right."
      expect_raises(Azu::AI::Refused, /Nothing waits/) { assistant.decide(old, approve: true) }
      AssistantSpec.ran.should be_empty
    end

    it "is what the app says, too" do
      script(use("notes_write"), "Done")
      helper(confirm: ["notes.write"]).ask("Write").waiting?.should be_true
      AssistantSpec.ran.should be_empty
    end

    it "is decided once, in time, by the same person, for the question that waits" do
      script(use("notes_send"), "Sent.", "Sent.")
      assistant = helper
      question = assistant.ask("Send").question.not_nil!
      stored = assistant.to_json
      expect_raises(Azu::AI::Refused, /another person/) { restored(stored, AssistantSpec::BOB) }
      expect_raises(Azu::AI::Refused, /not for an agent/) { restored(stored, Azu::Auth::Agent.new("ada", delegator: AssistantSpec::ADA)) }
      expect_raises(Azu::AI::Refused, /Nothing waits/) { restored(stored).decide("another", approve: true) }
      with_fake_clock do |clock|
        clock.advance(25.hours)
        expect_raises(Azu::AI::Refused, /too late/) { restored(stored).decide(question, approve: true) }
      end
      AssistantSpec.ran.should be_empty
      restored(stored).decide(question, approve: true)
      expect_raises(Azu::AI::Refused, /decided already/) { restored(stored).decide(question, approve: true) }
      AssistantSpec.ran.should eq ["sent milk"]
    end

    it "goes on only with the provider the conversation began with" do
      script(use("notes_send"))
      assistant = helper
      assistant.ask("Send")
      Azu::AI.config.provider = Azu::AI::Provider::OpenAI
      expect_raises(Azu::AI::Refused, /began with Anthropic/) { restored(assistant.to_json) }
    ensure
      Azu::AI.config.provider = nil
    end
  end

  describe "its limits" do
    it "ends a question that goes on and on, and goes on when asked to" do
      model = Azu::AI.fake { use("notes_write") }
      assistant = helper(limits: Azu::AI::Assistant::Limits.new(steps: 3))
      turn = assistant.ask("Write")
      {turn.limited?, turn.limit, turn.calls.size, model.requests.size}.should eq({true, "steps", 3, 3})
      script("Done")
      assistant.resume.text.should eq "Done"
    end

    it "counts tokens, calls and time" do
      Azu::AI.fake { Azu::AI::Reply.new(Azu::AI::Answer.new("", "m", 60_i64, 50_i64), Azu::AI::Stop::ToolUse, use("notes_write").calls) }
      turn = helper(limits: Azu::AI::Assistant::Limits.new(tokens: 200_i64)).ask("Write")
      {turn.limit, turn.tokens_in, turn.tokens_out}.should eq({"tokens", 120, 100})

      AssistantSpec.ran.clear
      script(use("notes_write").and_use("notes_write", {text: "milk"}).and_use("notes_write", {text: "milk"}), "Done")
      assistant = helper(limits: Azu::AI::Assistant::Limits.new(calls: 2))
      assistant.ask("Write").limit.should eq "calls"
      AssistantSpec.ran.size.should eq 2
      assistant.resume.text.should eq "Done"
      AssistantSpec.ran.size.should eq 3

      with_fake_clock do |clock|
        script(use("notes_write").and_use("notes_write", {text: "milk"}))
        helper.ask("Write") { clock.advance(11.minutes) }.limit.should eq "time"
      end
    end

    it "cuts a long result and says so" do
      model = script(use("notes_write", {text: "é" * 90}), "Done")
      helper(limits: Azu::AI::Assistant::Limits.new(result_size: 20)).ask("Write")
      results(model).first.text.should match /\A.{20}\n\[Cut off here: these are the first 20 of \d+ characters\.\]\z/m
    end
  end

  it "logs the tool and the outcome, and nothing that was said" do
    Log.capture("azu.ai") do |logs|
      script(use("notes_write", {text: "private words"}).and_use("private_name"), "Done")
      helper.ask("private question")
      logs.check(:info, "An assistant called notes.write: ok")
      logs.check(:info, "An assistant called an unknown tool: failed")
      logs.entry.message.should_not contain "private"
    end
  end

  describe "over the wire" do
    claude = [
      {type: "thinking", thinking: "", signature: "sig=="}.to_json,
      %({"type":"text","text":"Writing."}),
      %({"type":"tool_use","id":"toolu_1","name":"notes_write","input":{"text":"b","copies":1}}),
      %({"type":"tool_use","id":"toolu_2","name":"notes_send","input":{"text":"c"}}),
    ]

    it "speaks Claude's format, and sends back unchanged what the model wrote" do
      provider = AssistantSpec::Provider.new([
        %({"model":"m-1","content":[#{claude.join(",")}],"stop_reason":"tool_use","usage":{"input_tokens":5,"cache_read_input_tokens":100,"cache_creation_input_tokens":20,"output_tokens":7}}),
        %({"model":"m-1","content":[{"type":"text","text":"Done."}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}),
        %({"model":"m-1","content":[{"type":"text","text":"Yes."}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}),
      ])
      provider.install(Azu::AI::Provider::Anthropic)
      assistant = helper
      turn = assistant.ask("Go")
      {turn.text, turn.tokens_in, turn.tokens_out}.should eq({"Writing.", 125, 7})
      assistant = restored(assistant.to_json)
      assistant.decide(turn.question.not_nil!, approve: false).text.should eq "Done."
      assistant = restored(assistant.to_json)
      assistant.ask("Sure?").text.should eq "Yes."

      first, second, third = provider.bodies
      tool = first["tools"][0]
      {tool["name"], tool["description"], tool["input_schema"]["type"], first["cache_control"]["type"]}.should eq({"notes_write", "Writes a note", "object", "ephemeral"})
      second["messages"][1]["content"].to_json.should eq "[#{claude.join(",")}]"
      given = second["messages"][2]["content"].as_a
      given.map { |result| {result["type"], result["tool_use_id"], result["is_error"]?} }.should eq [{"tool_result", "toolu_1", nil}, {"tool_result", "toolu_2", true}]
      # Only ever added to.
      {"system", "tools", "model"}.each { |field| third[field]?.to_json.should eq first[field]?.to_json }
      third["messages"].as_a.first(3).to_json.should eq second["messages"].to_json
    ensure
      provider.try(&.close)
    end

    it "speaks Chat Completions, whatever a server says beside its tools" do
      message = %({"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"notes_write","arguments":"{\\"text\\": \\"b\\"}"},"extra_content":{"google":{"thought_signature":"x"}}},{"id":"c2","type":"function","function":{"name":"notes_write","arguments":"{\\"text\\": "}}]})
      {"tool_calls", "stop"}.each do |reason|
        AssistantSpec.ran.clear
        provider = AssistantSpec::Provider.new([
          %({"model":"m-1","choices":[{"message":#{message},"finish_reason":"#{reason}"}],"usage":{"prompt_tokens":5,"completion_tokens":7}}),
          %({"model":"m-1","choices":[{"message":{"role":"assistant","content":"Done."},"finish_reason":"stop"}]}),
        ])
        provider.install(Azu::AI::Provider::OpenAI)
        helper.ask("Go").text.should eq "Done."
        AssistantSpec.ran.should eq ["b"]
        first, second = provider.bodies
        first["tools"][0]["function"]["parameters"]["type"].should eq "object"
        second["messages"][1].to_json.should eq message
        second["messages"][2]["tool_call_id"].should eq "c1"
        second["messages"][3]["content"].as_s.should start_with "Error: "
      ensure
        provider.try(&.close)
      end
    end

    it "sends back after a fallback what the second model can go on from, and runs only its tools" do
      doc = JSON.parse(%({"content":[{"type":"thinking","thinking":"","signature":"a"},{"type":"text","text":"One"},{"type":"tool_use","id":"t1","name":"x","input":{}},
        {"type":"fallback","from":{"model":"a"},"to":{"model":"b"}},{"type":"thinking","thinking":"","signature":"b"},{"type":"tool_use","id":"t2","name":"y","input":{}}],"stop_reason":"tool_use"}))
      reply = Azu::AI::Anthropic.read(doc, Azu::AI::Request.new("m", [Azu::AI::Message.user("Hi")]))
      reply.calls.map(&.id).should eq ["t2"]
      reply.raw.not_nil!.as_a.map(&.["type"].as_s).should eq %w[text fallback thinking tool_use]
    end
  end
end
