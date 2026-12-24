# The checks at the level of the library, against the provider `config.ai` names. Run by live/check.sh.
require "../src/azu"
require "../src/azu/ai"
require "../src/azu/ai/assistant"
require "./report"

# Sees Claude's replies before azu reads them: which blocks they had, and what was billed and cached.
module Azu::AI::Anthropic
  record Seen, blocks : Array(String), usage : JSON::Any? do
    def tokens(name : String) : Int64
      usage.try(&.[name]?).try(&.as_i64?) || 0_i64
    end
  end
  class_getter seen = [] of Seen

  def self.read(doc : JSON::Any, request : Request) : Reply
    seen << Seen.new(doc["content"].as_a.map(&.["type"].as_s), doc["usage"]?)
    previous_def
  end
end

struct Triage
  include Azu::Request

  @[Azu::Doc("1 is cosmetic, 4 is an outage")]
  getter severity : Int32
  getter summary : String
  getter component : String?

  validate severity, gte: 1, lte: 4
  validate summary, presence: true, size: 1..280
end

struct NoteRequest
  include Azu::Request

  @[Azu::Doc("What to write down")]
  getter text : String

  validate text, presence: true, size: 1..500
end

struct RoomRequest
  include Azu::Request

  @[Azu::Doc("The room")]
  getter room : String

  validate room, presence: true
end

struct Saved
  include Azu::Response

  def initialize(@text : String)
  end

  def render
    {done: @text}.to_json
  end
end

module Ran
  class_getter list = [] of String
end

struct WriteNote
  include Azu::Endpoint(NoteRequest, Saved)
  mcp_tool "notes.write", description: "Writes down one note."

  def call : Saved
    content_type "application/json"
    Ran.list << "write #{note_request.text}"
    Saved.new(note_request.text)
  end
end

struct SendNote
  include Azu::Endpoint(NoteRequest, Saved)
  mcp_tool "notes.send", description: "Sends one note to the person's colleague.", confirm: true

  def call : Saved
    content_type "application/json"
    Ran.list << "send #{note_request.text}"
    Saved.new(note_request.text)
  end
end

struct BookRoom
  include Azu::Endpoint(RoomRequest, Saved)
  mcp_tool "rooms.book", description: "Books a meeting room for today."

  def call : Saved
    content_type "application/json"
    room = room_request.room
    unless room.matches?(/\AF\d+\/R\d+\z/)
      raise Azu::Response::Error.new("Unknown room", HTTP::Status::BAD_REQUEST, ["write floor 2, room 7 as F2/R7"])
    end
    Ran.list << "book #{room}"
    Saved.new(room)
  end
end

APP = Azu::App.new
APP.config.auth.enabled = true
APP.config.auth.default_access = Azu::Access.authenticated
APP.routes do
  post "/notes", WriteNote
  post "/notes/send", SendNote
  post "/rooms", BookRoom
end
ADA    = Azu::Auth::Identity.new("ada")
CLAUDE = Azu::AI.config.provider.anthropic?

# Long enough for the provider to cache it (Claude: from 512 tokens on).
HOUSE_RULES = "You help a person with notes and rooms. Use the tools for what they ask, and answer in one or two sentences.\n" +
              (1..60).map { |n| "House rule #{n}: a note about project #{n} belongs to team #{(n * 7) % 11}, and its owner reads it on day #{(n * 3) % 28 + 1} of the month." }.join("\n")

alias Assistant = Azu::AI::Assistant

def assistant(tools = ["notes.write", "notes.send"], **options) : Assistant
  Ran.list.clear
  Assistant.new(**options, for: ADA, app: APP, tools: tools)
end

def outcomes(turn : Assistant::Turn) : String
  turn.calls.map { |call| "#{call.tool} #{call.outcome.to_s.downcase}" }.join(", ")
end

# What the provider itself says about a refused key, with the key cut out: azu's message leaves it out on purpose.
def provider_words : String
  config = Azu::AI.config
  key = config.api_key.try(&.reveal) || ""
  headers = HTTP::Headers{"content-type" => "application/json"}
  CLAUDE ? (headers["x-api-key"] = key; headers["anthropic-version"] = Azu::AI::Anthropic::VERSION) : (headers["authorization"] = "Bearer #{key}")
  body = {model: config.model, max_tokens: 16, messages: [{role: "user", content: "hi"}]}.to_json
  reply = HTTP::Client.post(config.endpoint, headers: headers, body: body)
  text = "HTTP #{reply.status_code}: #{reply.body[0, 400]}"
  key.empty? ? text : text.gsub(key, "[key]")
rescue ex
  "no answer: #{ex.class}"
end

# The report is on STDOUT alone.
Log.setup(:warn, Log::IOBackend.new(STDERR))

begin
  puts "provider #{Azu::AI.config.provider}, model #{Azu::AI.config.model}, at #{Azu::AI.config.endpoint.host}"

  Live.check("the provider answers a question", tries: 3) do |t|
    answer = begin
      Azu::AI.ask("Reply with the single word: ready")
    rescue ex : Azu::AI::Rejected
      raise Live::Stop.new("the key was refused. The provider said: #{provider_words}")
    rescue ex : Azu::AI::Unavailable | Azu::AI::NotConfigured
      raise Live::Stop.new("#{ex.class}: #{ex.message}")
    end
    t.must "tokens are counted", answer.tokens_in > 0 && answer.tokens_out > 0, {answer.tokens_in, answer.tokens_out}
    t.must "the answer names its model", !answer.model.empty?
    t.hope "it says ready", answer.text.downcase.includes?("ready"), answer.text
    t.note "answered by #{answer.model}"
  end

  Live.check("a typed answer keeps its contract", tries: 3) do |t|
    triage = Azu::AI.ask(Triage, "Triage this report: checkout has failed for every customer since 9:00, nobody can pay.")
    t.must "severity is within the rules", triage.severity.in?(1..4), triage.severity
    t.hope "an outage is severity 4", triage.severity == 4, triage.severity
    t.note triage.summary
  end

  Live.check("a streamed answer comes in pieces") do |t|
    pieces = [] of String
    answer = Azu::AI.stream("Write two short paragraphs about rivers.") { |text| pieces << text }
    t.must "more than one piece", pieces.size > 1, pieces.size
    t.must "the pieces are the answer", pieces.join == answer.text
    t.must "tokens are counted", answer.tokens_in > 0 && answer.tokens_out > 0, {answer.tokens_in, answer.tokens_out}
    t.note "#{pieces.size} pieces, #{answer.tokens_out} tokens out"
  end

  Live.check("a stream can be stopped") do |t|
    handle = Azu::AI::Handle.new
    pieces = 0
    stopped = false
    started = Time.instant
    begin
      Azu::AI.stream("Count from one to two thousand, one number per line, without leaving any out.", handle: handle) do |_|
        pieces += 1
        spawn { handle.stop } if pieces == 2
        Fiber.yield
      end
    rescue Azu::AI::Stopped
      stopped = true
    end
    t.must "Stopped is raised", stopped
    t.note "stopped after #{pieces} pieces and #{(Time.instant - started).total_seconds.round(1)} s"
    first = Azu::AI.stream("Count to one hundred, one number per line.") { |text| break text }
    t.must "leaving the block ends it", first.is_a?(String)
  end

  Live.check("two tools in one step", tries: 3) do |t|
    Azu::AI::Anthropic.seen.clear
    turn = assistant.ask("Write down two separate notes, 'buy milk' and 'call Bo'. They do not depend on each other: make both calls at once.")
    t.must "it finishes", turn.finished?, turn.state
    t.must "every call that ran is told", turn.calls.count(&.ok?) == Ran.list.size, {outcomes(turn), Ran.list}
    t.hope "both notes are written once", Ran.list.sort == ["write buy milk", "write call Bo"], Ran.list
    together = Azu::AI::Anthropic.seen.any? { |reply| reply.blocks.count("tool_use") > 1 }
    CLAUDE ? t.hope("both calls came in one step", together) : t.note("whether they came in one step is seen with Claude only")
  end

  Live.check("a refused argument is corrected", tries: 3) do |t|
    turn = assistant(["rooms.book"]).ask("Book room 12 on floor 3.")
    t.must "it finishes", turn.finished?, turn.state
    t.must "what ran is what was asked for", Ran.list.in?([] of String, ["book F3/R12"]), Ran.list
    t.hope "first refused, then right", turn.calls.first?.try(&.outcome.failed?) == true && turn.calls.last?.try(&.ok?) == true, outcomes(turn)
    t.note "#{outcomes(turn)}; arguments #{turn.calls.map(&.arguments.to_json).join(" then ")}"
  end

  Live.check("a limit stops it, and resume goes on", tries: 3) do |t|
    helper = assistant(limits: Assistant::Limits.new(steps: 1))
    turn = helper.ask("Write down the note 'water the plants', then tell me it is done.")
    unless turn.calls.empty?
      t.must "it stops at the limit of steps", turn.limited? && turn.limit == "steps", {turn.state, turn.limit}
      turn = helper.resume
      t.must "resume finishes", turn.finished?, turn.state
    end
    t.hope "the note is written once", Ran.list == ["write water the plants"], Ran.list
  end

  Live.check("a stored conversation goes on, over six turns with thinking", tries: 2) do |t|
    Azu::AI::Anthropic.seen.clear
    helper = assistant(["notes.write", "notes.send", "rooms.book"], system: HOUSE_RULES, effort: "high")
    # Stored and read back before every turn, as an app does between two requests. Claude refuses a history that changed.
    go = ->(question : String) do
      helper = Assistant.from_json(helper.to_json, for: ADA, app: APP)
      helper.ask(question)
    end
    turns = [] of Assistant::Turn
    turns << go.call("Three teams share 47 notes. Team A has twice as many as team B, and team C has five fewer than team B. Work out how many each has, and write the three numbers down as one note.")
    turns << go.call("Which project numbers from 1 to 20 have an owner who reads on an even day? Write how many there are as a note.")
    turn = go.call("Send my colleague a note that says 'numbers are ready'.")
    t.hope "sending waits for the person", turn.waiting?, turn.state
    if question = turn.question
      t.must "nothing was sent before the yes", Ran.list.none?(&.starts_with?("send")), Ran.list
      helper = Assistant.from_json(helper.to_json, for: ADA, app: APP)
      turn = helper.decide(question, approve: true)
      t.hope "it was sent once", Ran.list.count(&.starts_with?("send")) == 1, Ran.list
    end
    turns << turn
    turn = go.call("Send another one that says 'forget it'.")
    if question = turn.question
      sent = Ran.list.count(&.starts_with?("send"))
      helper = Assistant.from_json(helper.to_json, for: ADA, app: APP)
      turn = helper.decide(question, approve: false)
      t.must "a no sends nothing", Ran.list.count(&.starts_with?("send")) == sent, Ran.list
    end
    turns << turn
    turns << go.call("Book room 7 on floor 2.")
    turns << go.call("What was the very first thing I asked you, in one sentence?")
    t.must "every turn ends", turns.all?(&.finished?), turns.map(&.state)
    t.hope "it remembers the first question", turns.last.text.downcase.matches?(/team|note/), turns.last.text
    if CLAUDE
      seen = Azu::AI::Anthropic.seen
      thought = seen.count(&.blocks.includes?("thinking"))
      t.note "#{seen.size} requests, #{thought} replies with thinking, #{seen.sum(&.tokens("cache_read_input_tokens"))} tokens read from the cache"
      t.hope "some replies had thinking, or the riskiest point was not reached", thought > 0
      t.hope "from the second request on the cache is read", seen[1..].any? { |reply| reply.tokens("cache_read_input_tokens") > 0 }, seen.map(&.usage)
    else
      t.note "thinking blocks and the cache are checked with Claude only"
    end
  end

  Live.check("a wrong key is refused, and is not in the message") do |t|
    raise Live::Skipped.new("a server of your own may take any key") if Azu::AI.config.provider.custom?
    wrong = "sk-ant-api03-this-key-is-made-up"
    config = Azu::AI.config
    config.api_key = wrong
    error = begin
      Azu::AI.ask("hi")
      nil
    rescue ex : Azu::AI::Error
      ex
    ensure
      # nil: read AI_API_KEY again.
      config.api_key = nil
    end
    t.must "it raises Rejected", error.is_a?(Azu::AI::Rejected), error.class
    t.must "the message does not hold the key", !error.to_s.includes?(wrong) && !error.inspect.includes?(wrong)
  end
rescue ex : Live::Stop
  puts "STOPPED, nothing below this was checked: #{ex.message}"
  exit 2
end

if CLAUDE
  seen = Azu::AI::Anthropic.seen
  puts "(tokens of the last conversation: #{seen.sum(&.tokens("input_tokens"))} new, #{seen.sum(&.tokens("output_tokens"))} out)"
end
Live.finish("library")
