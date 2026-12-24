# MCP tasks on azu/runs: `require "azu/mcp/tasks"` (after `azu/mcp`; needs joobq ~> 0.9 and Redis).
#
# A tool declared `mcp_tool task: true` can then be called as a task (MCP 2025-11-25): the call is answered at once
# with a task, a worker (`Azu::Runs.worker`) makes it as a durable run, and the agent reads it with `tasks/get` and
# `tasks/result`. A client of protocol 2026-07-28 that declares the tasks extension is given a task for such a tool
# without asking for one, and `tasks/get` brings the result. See docs/reference/api/mcp.md.
require "base64"
require "./mcp"
require "../runs/runs"

module Azu::MCP
  module Tasks
    # The run every task is.
    RUN = "azu-mcp-call"
    # The approval step a `confirm: true` tool's task waits at.
    CONFIRM = "confirm"
    # How long a task waits for a person's decision before it fails.
    APPROVAL_TIMEOUT = 1.day
    # The `_meta` key of the message `tasks/result` answers.
    RELATED = "io.modelcontextprotocol/related-task"
    # The most tasks `tasks/list` gives in one page.
    PAGE = 50

    @@app : App? = nil

    # The app whose router a task's call goes to: the one an `MCP::Handler` serves, `App.default` otherwise (a
    # worker process that serves no requests).
    def self.app : App
      @@app || App.default
    end

    def self.app=(app : App) : App
      @@app = app
    end

    # Who may decide a `confirm: true` tool's task (any person by default; an agent never does).
    def self.approve_by=(requirement : Access::Requirement?) : Nil
      Runs.gate(RUN, CONFIRM, requirement)
    end

    # What the run is given: the call, who made it (a snapshot, never a token) and the request's host.
    struct Call
      include JSON::Serializable

      getter tool : String
      getter arguments : Hash(String, JSON::Any)
      getter? confirm : Bool
      getter caller : Runs::Snapshot
      getter host : String

      def initialize(@tool, @arguments, @confirm, @caller, @host)
      end
    end

    # The run's one activity: the call, as `caller` (rebuilt by `Runs.principal_for`), through the app's router. The
    # output is the `CallToolResult`, a tool error included: `tasks/result` answers it as the call would have.
    class Invoke
      def perform(input : Call, context : JoobQPro::Workflows::ActivityContext) : JSON::Any
        run = Runs.current
        actor = run.actor || raise JoobQPro::Workflows::NonRetryableError.new("the task has no caller")
        principal = Runs.principal_for(actor, input.caller)
        unless principal
          raise JoobQPro::Workflows::NonRetryableError.new("#{actor.id} may no longer act: the task stops")
        end
        tool = Tasks.catalog[input.tool]? ||
               raise JoobQPro::Workflows::NonRetryableError.new("this app has no tool #{input.tool}")
        headers = HTTP::Headers{"Host" => input.host, "X-Request-ID" => run.request_id}
        result = Invocation.call(Tasks.app, tool, input.arguments, principal: principal, headers: headers)
        JSON.parse(OpenAPI.encode(result))
      end
    end

    @@catalog : Catalog? = nil
    @@catalog_app : App? = nil
    @@catalog_lock = Mutex.new

    # The tools of `app`, built once.
    def self.catalog : Catalog
      @@catalog_lock.synchronize do
        current = app
        catalog = @@catalog
        return catalog if catalog && @@catalog_app.same?(current)
        @@catalog_app = current
        @@catalog = Catalog.new(current)
      end
    end

    Runs.define RUN do
      approval CONFIRM, timeout: APPROVAL_TIMEOUT, only_if: input(:confirm)
      step :call, Invoke
    end

    # `MCP.tasks` once `azu/mcp/tasks` is required.
    class Backend < TaskBackend
      def attach(app : App) : Nil
        Tasks.app = app
      end

      def start(tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context,
                settings : TaskSettings) : OpenAPI::Map
        OpenAPI::Map{"task" => Tasks.task(start_run(tool, arguments, context), settings)}
      end

      def extension? : Bool
        true
      end

      def start_extension(tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context,
                          settings : TaskSettings) : OpenAPI::Map
        task = Tasks.extension_task(start_run(tool, arguments, context), settings)
        task["resultType"] = "task"
        task
      end

      private def start_run(tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context) : JoobQPro::Workflows::State
        principal = context.principal? ||
                    raise TaskError.new(Server::INVALID_REQUEST, "A task belongs to its caller: sign in to call #{tool.name} as one")
        host = context.request.headers["Host"]? || "localhost"
        call = Call.new(tool.name, arguments, tool.confirm?, Runs::Snapshot.of(principal), host)
        id = Runs.start(RUN, call, principal: principal)
        Runs.state(id) || raise TaskError.new(Server::INTERNAL_ERROR, "The task could not be started")
      end

      def handle(method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context,
                 settings : TaskSettings) : OpenAPI::Map
        # Tasks belong to their caller: without one there is no task to read (and none was started).
        principal = signed_in(context)
        return list(principal, params["cursor"]?.try(&.as_s?), settings) if method == "tasks/list"

        state = named(method, params, principal)
        case method
        when "tasks/get"    then Tasks.task(state, settings)
        when "tasks/result" then result(state, settings)
        else                     cancel(state, principal, settings)
        end
      end

      # A task here never asks its client for anything (a person decides in the app), so `tasks/update` has nothing to
      # take in and is acknowledged. So is a cancel that comes too late.
      def handle_extension(method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context,
                           settings : TaskSettings) : OpenAPI::Map
        principal = signed_in(context)
        state = named(method, params, principal)
        case method
        when "tasks/get" then return Tasks.extension_task(state, settings, outcome: true)
        when "tasks/update"
          unless params["inputResponses"]?.try(&.as_h?)
            raise TaskError.new(Server::INVALID_PARAMS, "tasks/update needs inputResponses, an object")
          end
        else
          Runs.client.cancel(state.workflow_id, "cancelled by #{principal.id}") unless Tasks.terminal?(state)
        end
        OpenAPI::Map.new
      end

      private def signed_in(context : HTTP::Server::Context) : Auth::Principal
        context.principal? || raise TaskError.new(Server::INVALID_PARAMS, "No task: sign in to read your tasks")
      end

      private def named(method : String, params : Hash(String, JSON::Any), principal : Auth::Principal) : JoobQPro::Workflows::State
        id = params["taskId"]?.try(&.as_s?) || raise TaskError.new(Server::INVALID_PARAMS, "#{method} needs taskId")
        owned(id, principal)
      end

      # The task `id` when `principal` made the call: an unknown id and another caller's task are answered alike.
      private def owned(id : String, principal : Auth::Principal) : JoobQPro::Workflows::State
        state = Runs.state(id)
        actor = state.try { |found| Runs::Actor.from(found.search_attributes) }
        unless state && state.name == RUN && actor && actor.id == principal.id
          raise TaskError.new(Server::INVALID_PARAMS, "No task #{id}")
        end
        state
      end

      private def result(state : JoobQPro::Workflows::State, settings : TaskSettings) : OpenAPI::Map
        id = state.workflow_id
        deadline = Time.instant + settings.wait
        until Tasks.terminal?(state) || Time.instant >= deadline
          sleep 50.milliseconds
          state = Runs.state(id) || raise TaskError.new(Server::INVALID_PARAMS, "No task #{id}")
        end
        unless Tasks.terminal?(state)
          raise TaskError.new(Server::INTERNAL_ERROR, "Task #{id} is still working: poll tasks/get and ask again")
        end
        payload = Tasks.payload(state)
        payload["_meta"] = OpenAPI::Map{RELATED => OpenAPI::Map{"taskId" => id}}
        payload
      end

      private def cancel(state : JoobQPro::Workflows::State, principal : Auth::Principal, settings : TaskSettings) : OpenAPI::Map
        id = state.workflow_id
        raise TaskError.new(Server::INVALID_PARAMS, "Task #{id} has already finished") if Tasks.terminal?(state)
        Runs.client.cancel(id, "cancelled by #{principal.id}")
        task = Tasks.task(Runs.state(id) || state, settings)
        task["status"] = "cancelled"
        task
      end

      private def list(principal : Auth::Principal, cursor : String?, settings : TaskSettings) : OpenAPI::Map
        offset = cursor ? Tasks.offset(cursor) : 0
        filter = JoobQPro::Workflows::Filter.new.workflow(RUN).eq(Runs::Actor::ACTOR, principal.id)
        states = Runs.client.list(filter, offset, PAGE + 1)
        tasks = states.first(PAGE).map { |state| Tasks.task(state, settings).as(OpenAPI::Value) }
        result = OpenAPI::Map{"tasks" => tasks}
        result["nextCursor"] = Base64.urlsafe_encode((offset + PAGE).to_s) if states.size > PAGE
        result
      end
    end

    # Whether the task can change no more: completed, failed or cancelled (a cancel asked for counts at once).
    def self.terminal?(state : JoobQPro::Workflows::State) : Bool
      state.closed? || state.cancel_requested
    end

    # The MCP `Task` a run is.
    def self.task(state : JoobQPro::Workflows::State, settings : TaskSettings) : OpenAPI::Map
      status, message = status_of(state)
      created = state.started_at || Clock.now.to_unix_ms
      task = OpenAPI::Map{
        "taskId"        => state.workflow_id,
        "status"        => status,
        "createdAt"     => iso(created),
        "lastUpdatedAt" => iso(updated_at(state) || created),
        "ttl"           => nil,
        "pollInterval"  => settings.poll_interval.total_milliseconds.to_i64,
      }
      message.try { |text| task["statusMessage"] = text }
      task
    end

    # The task as the extension of protocol 2026-07-28 writes it. With `outcome`, a finished task brings its result: a
    # call that ran is `completed` even when the tool answered an error, and one that never ran is `failed`.
    def self.extension_task(state : JoobQPro::Workflows::State, settings : TaskSettings, outcome : Bool = false) : OpenAPI::Map
      task = task(state, settings)
      task["ttlMs"] = task.delete("ttl")
      task["pollIntervalMs"] = task.delete("pollInterval")
      ran = state.status.completed? && !state.cancel_requested
      task["status"] = "completed" if ran
      return task unless outcome
      if ran
        task["result"] = payload(state)
      elsif task["status"] == "failed"
        message = task["statusMessage"]? || "the task failed"
        task["error"] = OpenAPI::Map{"code" => Server::INTERNAL_ERROR.to_i64, "message" => message}
      end
      task
    end

    # The task's status and the words that go with it.
    def self.status_of(state : JoobQPro::Workflows::State) : {String, String?}
      return {"cancelled", "cancelled"} if state.cancel_requested || state.status.cancelled? || state.status.terminated?
      case state.status
      when .completed?
        error = tool_error(state)
        error ? {"failed", error} : {"completed", nil}
      when .pending?, .running?
        waiting = state.steps[CONFIRM]?.try(&.status.waiting?)
        {"working", waiting ? "waiting for a person's approval" : nil}
      else
        {"failed", Runs::Status.of(state).error || state.status.to_s.underscore}
      end
    end

    # What `tasks/result` answers for a finished task: the tool's `CallToolResult`, or one with `isError` that
    # says why the call never ran (declined, no answer in time, cancelled, the caller may no longer act).
    def self.payload(state : JoobQPro::Workflows::State) : OpenAPI::Map
      if state.status.completed? && !state.cancel_requested && (output = state.steps["call"]?.try(&.output))
        value = MCP.value(output)
        return value if value.is_a?(OpenAPI::Map)
      end
      _, message = status_of(state)
      Result.error("The task did not complete: #{message || state.status.to_s.underscore}")
    end

    # The first text of the call's result when the tool answered an error.
    private def self.tool_error(state : JoobQPro::Workflows::State) : String?
      output = state.steps["call"]?.try(&.output) || return
      return unless output["isError"]?.try(&.as_bool?)
      text = output["content"]?.try(&.as_a?).try(&.first?).try(&.["text"]?).try(&.as_s?)
      (text || "the tool answered an error")[0, 500]
    end

    private def self.updated_at(state : JoobQPro::Workflows::State) : Int64?
      times = state.steps.values.flat_map { |step| [step.scheduled_at, step.started_at, step.closed_at] }.compact
      [state.closed_at, times.max?].compact.max?
    end

    private def self.iso(ms : Int64) : String
      Time.unix_ms(ms).to_rfc3339(fraction_digits: 3)
    end

    # :nodoc:
    def self.offset(cursor : String) : Int32
      Base64.decode_string(cursor).to_i.tap { |value| raise ArgumentError.new if value < 0 }
    rescue ArgumentError | Base64::Error
      raise TaskError.new(Server::INVALID_PARAMS, "Unknown cursor")
    end
  end

  self.tasks = Tasks::Backend.new
end
