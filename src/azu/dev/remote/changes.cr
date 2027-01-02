require "json"
require "../../redaction"
require "./editors"
require "./sessions"

module Azu
  module Dev
    module Remote
      # Something a person in edit mode asked for, from the question until it is done.
      #
      # *document* says all of it, and is what has to be signed, to the letter: which deployment, instance, session and person it
      # is for, and until when. It is kept here, so a signature is good for this change only, and for one time.
      class Change
        NAMESPACE = "azu-dashboard-change"

        enum State
          # Nobody signed it yet.
          Waiting
          # It was signed, and is being recorded or runs.
          Running
          Done
          Failed
          # The person said no.
          Withdrawn
          # Nobody signed it in time, or the person asked for something else.
          Expired
        end

        getter id : String
        getter kind : String
        getter plan : Editor::Plan
        getter session : String
        property ends_at : Time
        getter document : String
        property state : State = State::Waiting
        property run : TaskRun?
        # Why it was not made, in a sentence for the person.
        property problem : String?

        def initialize(@id, @kind, @plan, @session, @ends_at, @document)
        end

        def waiting? : Bool
          state.waiting? && Clock.now < ends_at
        end

        # As the page and the client follow it.
        def to_json(json : JSON::Builder) : Nil
          run = @run
          json.object do
            json.field "id", id
            json.field "title", plan.title
            json.field "state", (state.waiting? && !waiting? ? State::Expired : state).to_s.downcase
            json.field "message", problem
            json.field "output", run.try(&.output) || ""
            json.field "truncated", run.try(&.truncated?) || false
            json.field "duration_ms", run.try(&.duration.total_milliseconds)
          end
        end
      end

      # The work of a change on the thread of the app's own requests. It begins once, or never: whoever stopped waiting for a busy
      # app knows that it will not happen later.
      # :nodoc:
      class Start
        private enum At
          Waiting
          Begun
          GivenUp
        end

        @at = At::Waiting
        @lock = Mutex.new
        @done = ::Channel(Nil).new
        @run : TaskRun?
        @problem : Exception?

        def initialize(@work : Proc(TaskRun))
        end

        def call : Nil
          return unless move(At::Begun)
          begin
            @run = @work.call
          rescue ex
            @problem = ex
          ensure
            @done.close
          end
        end

        # What was begun. Raises `NotChanged` when it did not begin *within* this time, and what the work raised.
        def wait(within : Time::Span) : TaskRun
          select
          when @done.receive?
          when timeout(within)
            raise NotChanged.new("The app was too busy to begin this, so it was not made", "timeout") if move(At::GivenUp)
            @done.receive?
          end
          @problem.try { |problem| raise problem }
          @run || raise "The change has no end"
        end

        private def move(to : At) : Bool
          @lock.synchronize do
            return false unless @at.waiting?
            @at = to
            true
          end
        end
      end

      # The changes of one instance. Nothing here decides who may ask for one: `Server` lets in only a session in edit mode.
      class Changes
        # How long a person has to read and sign what they asked for themselves, and how long when somebody else has to.
        OWN      = 2.minutes
        ANOTHERS = 15.minutes
        # How long a signature waits for the change to be done, before it is told that it runs.
        PATIENCE = 2.seconds
        KEPT     = 20
        # A person has to read it all.
        MAX_TEXT = 20_000

        EDITORS = {"tasks" => TaskEditor.new, "flags" => FlagEditor.new} of String => Editor
        # What `REMOTE_DASHBOARD_EDIT` may name.
        KINDS = EDITORS.keys

        @kept = Deque(Change).new
        @lock = Mutex.new

        def initialize(@app : App, @instance : String, @environment : String, @approvals : Approvals, @sessions : Sessions)
        end

        private def settings : Configuration
          @app.config.remote_dashboard
        end

        # What would happen, for the person to sign. It takes the place of what the session asked before and did not sign.
        def prepare(session : Session, text : String) : Change
          input = JSON.parse(text).as_h? || raise NotChanged.new("Say what to change")
          kind = input["kind"]?.try(&.as_s?) || ""
          editor = EDITORS[kind]? if settings.edit.includes?(kind)
          raise NotChanged.new("This app does not let #{kind.inspect} be changed from here (REMOTE_DASHBOARD_EDIT)") unless editor
          plan = app { editor.plan(input) }
          check(plan)
          change = build(session, kind, plan)
          @lock.synchronize do
            @kept.each { |other| other.state = Change::State::Expired if other.session == session.id && other.state.waiting? }
            @kept << change
            while @kept.size > KEPT && (oldest = @kept.index { |other| !other.state.running? })
              @kept.delete_at(oldest)
            end
          end
          change
        rescue JSON::ParseException
          raise NotChanged.new("Say what to change")
        end

        def find(session : Session, id : String) : Change?
          @lock.synchronize { @kept.find { |change| change.id == id && change.session == session.id } }
        end

        def withdraw(change : Change) : Nil
          @lock.synchronize { change.state = Change::State::Withdrawn if change.state.waiting? }
        end

        # Makes the change when *signature* is good for it: one time, and only after the app wrote down that it will be made.
        # Waits a moment for the end, which is written down too; what is raised here was not made.
        def make(session : Session, change : Change, signature : String) : Nil
          signer = @approvals.signer_of(change.document, signature, session.grant) ||
                   raise NotChanged.new("This is not signed by somebody who may decide it", "not_signed")
          claim(session, change)
          write_down(session, change, signer)
          start = Start.new(change.plan.work)
          FiberThread.default.spawn(name: "azu-dashboard-change") { Azu.with_scope(@app, @app.config) { start.call } }
          ended = ::Channel(NotChanged?).new(1)
          Remote.thread.spawn(name: "azu-dashboard-change-end") { ended.send(follow(session, change, signer, start)) }
          select
          when problem = ended.receive
            raise problem if problem
          when timeout(PATIENCE)
          end
        end

        private def write_down(session : Session, change : Change, signer : Signer) : Nil
          record(session, change, "dashboard.change", signer, Instrumentation::AuditOutcome::Pending)
        rescue ex : Unrecorded
          change.problem, change.state = "The app could not write this change to its audit log, so it was not made", Change::State::Failed
          raise ex
        end

        # Waits for the end, however long it takes, and writes it down. Answers why the change was not made, when it was not.
        private def follow(session : Session, change : Change, signer : Signer, start : Start) : NotChanged?
          change.run = run = start.wait(Remote::AUDIT_TIMEOUT)
          run.wait
          finish(session, change, signer, run)
          nil
        rescue ex : NotChanged
          fail(session, change, signer, ex.message.to_s, ex.code)
          ex
        rescue ex
          LOG.error(exception: ex) { "Change #{change.id} failed" }
          fail(session, change, signer, "It failed (#{ex.class.name}); the app's log says why", ex.class.name)
          nil
        end

        # One at a time, so that nobody decides on facts that another change is about to alter.
        private def claim(session : Session, change : Change) : Nil
          @lock.synchronize do
            raise NotChanged.new("Your session has ended", "over") unless @sessions.open?(session)
            raise NotChanged.new("This was decided already, or its time is over: ask for it again", "over") unless change.waiting?
            if other = @kept.find(&.state.running?)
              raise NotChanged.new("#{other.plan.title} is still going on", "busy")
            end
            change.state = Change::State::Running
          end
        end

        private def finish(session : Session, change : Change, signer : Signer, run : TaskRun) : Nil
          failure = run.error
          return succeed(session, change, signer) unless failure
          fail(session, change, signer, Redaction.text(failure), failure.partition(": ")[0])
        end

        private def succeed(session : Session, change : Change, signer : Signer) : Nil
          change.state = Change::State::Done
          result(session, change, signer, Instrumentation::AuditOutcome::Succeeded)
        end

        private def fail(session : Session, change : Change, signer : Signer?, problem : String, code : String) : Nil
          change.problem, change.state = problem, Change::State::Failed
          result(session, change, signer, Instrumentation::AuditOutcome::Failed, code) if signer
        end

        # The change is made by now: that its end cannot be written is for the log.
        private def result(session : Session, change : Change, signer : Signer, outcome : Instrumentation::AuditOutcome, code : String? = nil) : Nil
          session.page = nil # it may show what changed
          record(session, change, "dashboard.change_result", signer, outcome, code)
        rescue Unrecorded
          LOG.error { "The end of change #{change.id} could not be written to the audit log" }
        end

        private def record(session : Session, change : Change, action : String, signer : Signer, outcome : Instrumentation::AuditOutcome, code : String? = nil) : Nil
          @sessions.record_change(session, action, outcome, code, {"change" => change.id, "kind" => change.kind, "what" => change.plan.record,
                                                                   "signed_by" => signer.name, "signed_key" => signer.key})
        end

        private def check(plan : Editor::Plan) : Nil
          texts = plan.facts.flat_map { |fact| [fact[0], fact[1]] } << plan.title
          return if texts.all?(&.valid_encoding?) && texts.sum(&.size) <= MAX_TEXT
          raise NotChanged.new("This is too long, or not text, for a person to read before it is signed")
        end

        private def build(session : Session, kind : String, plan : Editor::Plan) : Change
          grant, now, id = session.grant, Clock.now, Random::Secure.hex(16)
          ends_at = {now + (@approvals.kind == "none" ? OWN : ANOTHERS), grant.ends_at}.min
          document = {v: 1, url: settings.url, app: settings.app_name, environment: @environment, instance: @instance, person: grant.person,
                      key: grant.details["person_key"]?, session: session.id, jkt: grant.jkt, id: id, kind: kind, title: plan.title,
                      facts: plan.facts.map { |fact| [fact[0], fact[1]] }, reason: grant.details["reason"]?, ticket: grant.details["ticket"]?,
                      asked_at: now.to_unix, ends_at: ends_at.to_unix}.to_json
          Change.new(id, kind, plan, session.id, ends_at, document)
        end

        # Runs the block where the app's own requests run, as one of them.
        private def app(&block : -> T) : T forall T
          answer = nil.as(T?)
          Remote.on_first_thread { Azu.with_scope(@app, @app.config) { answer = block.call } }
          answer.as(T)
        end
      end
    end
  end
end
