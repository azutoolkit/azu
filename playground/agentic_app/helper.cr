require "../../src/azu/ai/assistant"
require "./expenses"

# The helper on the app's own page: a person says in plain words what they want, and a model uses the same tools as
# the agents outside, for that person.
module Expenses
  HELPER_TOOLS  = ["expenses_submit", "expenses_get", "expenses_withdraw"]
  HELPER_SYSTEM = "You help a person with their expenses. File one with expenses_submit when they name an amount and what " \
                  "it was for; ask when one is missing. A person with the approver role decides, never you. Answer in one or two sentences."

  # The conversation of each person. It stays on the server: whoever can change it decides what is called. (In memory, as
  # everything in this example; a real app keeps it in its database.)
  class Desk
    @saved = {} of String => String
    @busy = Set(String).new
    @lock = Mutex.new

    # Goes on with the person's conversation, or begins one, and keeps what came of it, an error included: the tools that
    # ran by then did run. One question at a time per person.
    def with(principal : Azu::Auth::Principal, context : HTTP::Server::Context, app : Azu::App, & : Azu::AI::Assistant -> Azu::AI::Assistant::Turn) : Azu::AI::Assistant::Turn
      raise Azu::Response::Error.new("The helper is still busy", HTTP::Status::CONFLICT, ["wait for its answer"]) unless @lock.synchronize { @busy.add?(principal.id) }
      begin
        helper = open(principal, context, app)
        begin
          yield helper
        ensure
          @lock.synchronize { @saved[principal.id] = helper.to_json }
        end
      ensure
        @lock.synchronize { @busy.delete(principal.id) }
      end
    end

    private def open(principal : Azu::Auth::Principal, context : HTTP::Server::Context, app : Azu::App) : Azu::AI::Assistant
      if saved = @lock.synchronize { @saved[principal.id]? }
        return Azu::AI::Assistant.from_json(saved, for: principal, context: context, app: app, id: "helper")
      end
      # Withdrawing cannot be taken back, so the person is asked first.
      Azu::AI::Assistant.new(for: principal, context: context, app: app, id: "helper", tools: HELPER_TOOLS,
        confirm: ["expenses_withdraw"], system: HELPER_SYSTEM)
    end
  end

  struct HelpRequest
    include Azu::Request

    getter text : String = ""

    validate text, presence: true, size: 1..2_000
  end

  # The person's answer to the calls that wait, under the `question` the helper gave.
  struct HelpDecisionRequest
    include Azu::Request

    getter question : String = ""
    getter approve : Bool = false

    validate question, presence: true
  end

  struct HelpView
    include Azu::Response

    def initialize(@turn : Azu::AI::Assistant::Turn)
    end

    # What the page shows: the answer, what was done, and what waits for the person with its exact arguments.
    def render
      {
        text:     @turn.text,
        state:    @turn.state.to_s.downcase,
        calls:    @turn.calls.map { |call| {tool: call.title, outcome: call.outcome.to_s.downcase} },
        question: @turn.question,
        pending:  @turn.pending.map { |call| {tool: call.title, arguments: call.arguments} },
      }.to_json
    end
  end

  # What the two endpoints share.
  module Helping
    private def help(& : Azu::AI::Assistant -> Azu::AI::Assistant::Turn) : HelpView
      content_type "application/json"
      HelpView.new(Expenses.desk.with(principal!, context, Expenses.helper_app) { |helper| yield helper })
    rescue ex : Azu::AI::Refused
      raise Azu::Response::Error.new("Cannot go on", HTTP::Status::CONFLICT, [ex.message.to_s])
    rescue ex : Azu::AI::Error
      # What the provider said is for the log, not for the page.
      Log.for("expenses").warn { "The helper failed: #{ex.class.name}" }
      raise Azu::Response::Error.new("The helper cannot answer now", HTTP::Status::SERVICE_UNAVAILABLE, [] of String)
    end
  end

  struct HelpEndpoint
    include Azu::Endpoint(HelpRequest, HelpView)
    include Helping

    post "/helper"
    humans_only!

    def call : HelpView
      help(&.ask(help_request.text))
    end
  end

  struct HelpDecisionEndpoint
    include Azu::Endpoint(HelpDecisionRequest, HelpView)
    include Helping

    post "/helper/decision"
    humans_only!

    def call : HelpView
      help(&.decide(help_decision_request.question, approve: help_decision_request.approve))
    end
  end

  class_getter desk : Desk = Desk.new
  # The app whose tools the helper uses: `Expenses.app` sets it.
  class_property! helper_app : Azu::App
end
