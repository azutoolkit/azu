require "joobq/pro"
require "uuid"
require "../auth/access"
require "../request_context"
require "../job_store"
require "../clock"
require "../instrumentation"
require "./actor"
require "./context"
require "./approval"
require "./status"
require "./snapshot"
require "./memo"

module Azu
  # Durable runs: work of several steps that survives restarts, retries its steps, and can wait for a person's
  # decision. A run is a JoobQ workflow (`require "joobq/pro"`, JoobQ 0.9 and later): its history is kept in Redis,
  # and any worker process picks it up where it was. azu adds who started it (`Actor`), the `approval` step, the
  # step's context (`Runs.current`) and the rules for who may read, cancel and decide a run.
  #
  # ```
  # Deploy = Azu::Runs.define "deploy", timeout: 1.day do
  #   step :build, BuildActivity, retry: retry_policy(attempts: 3)
  #   approval :ship, timeout: 4.hours
  #   step :release, ReleaseActivity, input: {approved_by: output(:ship, :by)}
  # end
  #
  # id = Azu::Runs.start("deploy", {sha: sha}, principal: current_user)
  # Azu::Runs.approve(id, "ship", principal: reviewer)
  # ```
  module Runs
    # A call that is not allowed: an agent deciding an approval, an approver who does not satisfy the step's `by:`,
    # a step that is not waiting. The message says why.
    class Refused < Exception
    end

    # No run by that id that the principal may see.
    class NotFound < Exception
      def initialize(id : String)
        super("no run #{id}")
      end
    end

    class Configuration
      # Asked before every step of a run with the actor that started it; false stops the run (non-retryable). Use
      # it to stop the work of an agent or a person whose access was revoked since. Nil (the default) allows all.
      property actor_check : Proc(Actor, Bool)? = nil
      # Asked when a principal reads, lists or cancels a run it did not start (and whose starter does not act for
      # it): true lets it, for an operator or an administrator. Nil (the default) lets no one.
      property visible : Proc(Auth::Principal, Actor?, Bool)? = nil
      # Gives a step that acts for its caller (an MCP task's tool call) the principal to act as, from the run's
      # actor and the snapshot taken when the work was handed over; nil stops the run (non-retryable). Nil (the
      # default) rebuilds the principal from the snapshot (`Snapshot#principal`). Set it to load the caller again
      # from your own records: an application principal class, or an agent revoked since.
      property principal : Proc(Actor, Snapshot, Auth::Principal?)? = nil
    end

    class_getter config : Configuration = Configuration.new

    def self.configure(&) : Nil
      yield config
    end

    @@blueprints = [] of JoobQPro::Workflows::Blueprint
    @@lock = Mutex.new
    @@client : JoobQPro::Workflows::Client? = nil
    @@store : JoobQPro::Workflows::Store? = nil

    # Declares a run with JoobQ's workflow DSL (`step`, `wait_for`, `timer`, `child`, `parallel`, `query`, ...) plus
    # `approval`. Every activity of it runs inside `Runs.current`'s context. Returns the blueprint; a worker from
    # `Runs.worker` runs it, and `Runs.start` starts it from any process.
    def self.define(name : String, version : Int32 = 1, timeout : Time::Span? = nil, &) : JoobQPro::Workflows::Blueprint
      builder = JoobQPro::Workflows::WorkflowBuilder.new(name, version, timeout)
      with builder yield
      blueprint = builder.finish
      bindings = blueprint.bindings.map do |binding|
        JoobQPro::Workflows::ActivityBinding.new(binding.name, binding.type_name, wrap(binding.handler))
      end
      wrapped = JoobQPro::Workflows::Blueprint.new(blueprint.definition, bindings)
      @@lock.synchronize do
        @@blueprints.reject! { |known| known.definition.name == name }
        @@blueprints << wrapped
        @@client.try(&.register(wrapped))
      end
      wrapped
    end

    # Every run declared with `define` in this process.
    def self.blueprints : Array(JoobQPro::Workflows::Blueprint)
      @@lock.synchronize { @@blueprints.dup }
    end

    # The workflow store runs are kept in (JoobQ's Redis).
    def self.store : JoobQPro::Workflows::Store
      @@lock.synchronize { @@store ||= JoobQPro::Workflows::Store.new }
    end

    # Replaces the store (and the client built on it): for a namespace of its own, or a Redis of a test.
    def self.store=(store : JoobQPro::Workflows::Store) : Nil
      @@lock.synchronize do
        @@store = store
        @@client = nil
      end
    end

    # The client every `Runs` call goes through, with the declared runs registered and azu's attributes known.
    def self.client : JoobQPro::Workflows::Client
      existing = @@lock.synchronize { @@client }
      return existing if existing

      client = JoobQPro::Workflows::Client.new(store)
      Actor::ATTRIBUTES.each { |name, type| JoobQPro::Workflows.register_attribute(name, type, store) }
      blueprints.each { |blueprint| client.register(blueprint) }
      @@lock.synchronize { @@client ||= client }
    end

    # A worker that runs the declared runs (orchestrators and activities); call `start` on it in the worker
    # process, and `stop` before it exits. Options are `JoobQPro::Workflows::Worker`'s.
    def self.worker(**options) : JoobQPro::Workflows::Worker
      client # registers the attributes and the definitions
      worker = JoobQPro::Workflows::Worker.new(**options.merge(store: store))
      blueprints.each { |blueprint| worker.register(blueprint) }
      JoobQPro::Workflows::Runtime.store = store if store.scope.default?
      worker
    end

    # Starts the run `name` for `principal` and returns its id. Starting an id that exists already does nothing
    # (pass your own `id` to make a start idempotent).
    def self.start(name : String, input = nil, *, principal : Auth::Principal, id : String? = nil) : String
      start(name, input, actor: Actor.of(principal), id: id)
    end

    # Starts the run `name` for `actor`: for work the application starts itself (`Actor.new("system")`).
    def self.start(name : String, input = nil, *, actor : Actor, id : String? = nil) : String
      client.start(name, input, id: id || UUID.random.to_s, search_attributes: actor.attributes)
    end

    # Sends a person's decision to the `approval` step `step` of run `id`. Raises `Refused` for an agent (an agent
    # never approves), for a principal the step's `by:` does not accept, and when the step is not waiting;
    # `NotFound` when there is no such run.
    def self.approve(id : String, step : String, *, principal : Auth::Principal, approve : Bool = true,
                     note : String? = nil) : Decision
      raise Refused.new("an agent cannot decide an approval: a person does") if principal.agent?
      state = state(id) || raise NotFound.new(id)
      gate = gate?(state.name, step) || raise Refused.new("#{state.name} has no approval step #{step}")
      if (by = gate.by) && !by.satisfied_by?(principal)
        raise Refused.new("#{principal.id} may not decide #{step} of #{state.name}")
      end
      unless state.steps[step]?.try(&.status.waiting?)
        raise Refused.new("#{step} of run #{id} is not waiting for a decision")
      end
      decision = Decision.new(approve, principal.id, note)
      raise Refused.new("run #{id} has already finished") unless client.signal(id, gate.signal, decision)
      decision
    end

    # What run `id` is doing, if `principal` may see it: it started it, it is the person the agent that started it
    # acts for, or `config.visible` lets it.
    def self.status(id : String, *, principal : Auth::Principal) : Status?
      state = state(id) || return
      Status.of(state) if visible?(principal, Actor.from(state.search_attributes))
    end

    # The runs `principal` may see, newest first, among the `scan` most recent (of `status`, when given).
    def self.list(*, principal : Auth::Principal, status : JoobQPro::Workflows::WorkflowStatus? = nil,
                  limit : Int32 = 50, scan : Int32 = 500) : Array(Status)
      client.list(status, 0, scan).compact_map do |state|
        actor = Actor.from(state.search_attributes) || next
        Status.of(state) if visible?(principal, actor)
      end.first(limit)
    end

    # Cancels run `id` (steps not started never run; completed steps with a compensation are undone). False when
    # it had already finished; `NotFound` when `principal` may not see it.
    def self.cancel(id : String, *, principal : Auth::Principal, reason : String? = nil) : Bool
      status(id, principal: principal) || raise NotFound.new(id)
      client.cancel(id, reason || "cancelled by #{principal.id}")
    end

    # Waits up to `timeout` for run `id` to finish and answers its status (whatever it is then).
    def self.wait(id : String, *, principal : Auth::Principal, timeout : Time::Span = 30.seconds) : Status
      deadline = Time.instant + timeout
      loop do
        current = status(id, principal: principal) || raise NotFound.new(id)
        return current if current.done? || Time.instant >= deadline
        sleep 50.milliseconds
      end
    end

    # The output of run `id` once it completed (nil before, or when it ended otherwise).
    def self.output(id : String, *, principal : Auth::Principal) : JSON::Any?
      state = state(id) || return
      return unless visible?(principal, Actor.from(state.search_attributes))
      state.output if state.status.completed?
    end

    def self.visible?(principal : Auth::Principal, actor : Actor?) : Bool
      return true if actor.try(&.owned_by?(principal))
      config.visible.try(&.call(principal, actor)) || false
    end

    # The principal a step acts as for `actor`, from `snapshot` (see `Configuration#principal`); nil when the
    # application refuses it.
    def self.principal_for(actor : Actor, snapshot : Snapshot) : Auth::Principal?
      if hook = config.principal
        hook.call(actor, snapshot)
      else
        snapshot.principal
      end
    end

    # :nodoc:
    def self.actor_of(id : String) : Actor?
      state(id).try { |found| Actor.from(found.search_attributes) }
    end

    # :nodoc: The run's stored state, with no check of who asks: for code that decides that itself (MCP tasks).
    def self.state(id : String) : JoobQPro::Workflows::State?
      return unless JoobQPro::Workflows::Definition.valid_id?(id)
      store.load(id).try(&.first)
    end

    # How many runs the development tools are shown.
    FEED = 50

    # The newest runs for the development tools (`Instrumentation.runs`), whoever started them: a development
    # dashboard is the operator's. An unreachable Redis gives none rather than failing the dashboard.
    def self.feed(limit : Int32 = FEED) : Array(Instrumentation::RunRow)
      client.list(nil, 0, limit).map do |state|
        status = Status.of(state)
        Instrumentation::RunRow.new(status.id, status.name, status.status, status.actor.try(&.id),
          status.actor.try(&.agent?) || false, status.waiting.try(&.step), status.error, state.started_at)
      end
    rescue IO::Error | ::Redis::Error
      [] of Instrumentation::RunRow
    end

    # The declared runs for the development catalog: their steps, and the runs they start as children.
    def self.catalog : Array(Instrumentation::CatalogEntry)
      blueprints.map do |blueprint|
        definition = blueprint.definition
        approvals = definition.steps.compact_map { |step| step.id if step.signal == "approval-#{step.id}" }
        steps = definition.steps.compact_map do |step|
          next if approvals.any? { |approval| step.id == decision_step(approval) }
          next "#{step.id} (a person decides)" if approvals.includes?(step.id)
          step.kind.activity? ? step.id : "#{step.id} (#{step.kind.to_s.underscore.gsub('_', ' ')})"
        end
        children = definition.steps.compact_map(&.workflow).uniq!.map { |name| {"runs", name} }
        Instrumentation::CatalogEntry.new(definition.name, {"version" => definition.version.to_s, "steps" => steps.join(", ")}, children)
      end
    end
  end

  Instrumentation.catalog("runs") { Runs.catalog }

  Instrumentation.runs = -> { Runs.feed }
end
