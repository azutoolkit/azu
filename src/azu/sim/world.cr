module Azu
  module Sim
    # Raised inside a task when its universe ends, so the fiber unwinds (transactions roll back, locks are released).
    class Halt < Exception
      def initialize
        super("the simulated universe ended")
      end
    end

    # Why a universe stopped being green.
    record Failure, status : String, name : String, message : String, at_us : Int64, event : Int32

    # One universe: a virtual clock, random streams and a scheduler, all derived from one seed.
    #
    # Every fiber spawned while the world runs is a task. One task runs at a time and hands control back at a
    # scheduling point (`point`, `sleep`, a simulated request, a SQL statement); the world then picks who goes
    # next with its seeded generator. When nobody can run, time jumps to the next timer. Real time never passes.
    class World
      # Where the wall clock of every universe starts.
      EPOCH = ::Time.utc(2026, 1, 1)
      # Seconds from year 1 to `EPOCH`, as `Time` counts them.
      private EPOCH_SECONDS = (EPOCH - ::Time.utc(1, 1, 1)).total_seconds.to_i64
      # The monotonic clock starts above zero, like a machine that has been up for a while.
      private MONOTONIC_START = 3_600_i64 * 1_000_000_000
      private HALT_LIMIT      = 1_000

      # :nodoc:
      class Task
        getter id : Int32
        getter name : String
        property! fiber : Fiber
        property origin : Int32?
        property? done = false
        property? halted = false
        property? faulted = false
        property halts = 0
        property atomic = 0
        # The last unhandled exception a handler reported in this task (what a 500 hides from the client).
        property exception : String?

        def initialize(@id, @name)
        end
      end

      private record Timer, at : Int64, id : UInt64, action : Proc(Nil)

      getter seed : UInt64
      getter trace = Trace.new
      getter faults : Faults
      getter failure : Failure?
      # What the app's tasks draw from through `Random::Secure` and `UUID.random`.
      getter random : ::Random::PCG32
      # What the app's tasks draw from through `rand`, `Random.rand`, `shuffle` and `sample`: the thread's default
      # generator, which a fiber outside the universe keeps.
      getter default_random : ::Random::PCG32
      # What scenarios draw from (`Context#rand`, `#pick`).
      getter scenario_random : ::Random::PCG32
      property max_events : Int32 = 2_000_000
      # Called by the simulator after every step (the invariants).
      property on_step : Proc(Nil)?
      # Called once the scenario has finished and nothing is ready (the `eventually` checks).
      property on_quiescent : Proc(Nil)?
      # Fibers that could not be unwound when the universe ended (blocked on something the world does not own).
      getter leaked = 0
      # How many backends of the database wait for a lock another task holds (`azu/sim/postgres` sets it). Lets
      # the world tell a statement that waits for a parked task from one that is still on its way.
      property lock_probe : Proc(Int32)?
      # How long, in real time, the world waits for the outside (a statement, a subprocess) before it gives up.
      property external_limit : ::Time::Span = 60.seconds
      # Real time spent waiting for the outside. Not part of the trace: it is the only thing that varies.
      getter external_ns = 0_i64

      @driver : Fiber?
      @now_ns = 0_i64
      @skew_ns = 0_i64
      @ready = [] of Task
      @parked = Set(Task).new
      @timers = [] of Timer
      @tasks = {} of Fiber => Task
      @next_task = 0
      @next_timer = 0_u64
      @next_request = 0
      @live = 0
      @stopping = false
      @checked_at = -1
      # Tasks waiting on the outside world right now (`#external`), and those of them that wait for a lock.
      @in_window = Set(Task).new
      @lock_waiting = Set(Task).new
      @abandoned = false

      def initialize(@seed : UInt64, @faults : Faults = Faults.new)
        @scheduler_random = ::Random::PCG32.new(@seed, 1_u64)
        @random = ::Random::PCG32.new(@seed, 2_u64)
        @scenario_random = ::Random::PCG32.new(@seed, 3_u64)
        @fault_random = ::Random::PCG32.new(@seed, 4_u64)
        @network_random = ::Random::PCG32.new(@seed, 5_u64)
        @default_random = ::Random::PCG32.new(@seed, 7_u64)
        @simulator = Task.new(0, "simulator")
      end

      # Virtual time since the universe began.
      def elapsed : ::Time::Span
        ::Time::Span.new(nanoseconds: @now_ns)
      end

      def now_us : Int64
        @now_ns // 1_000
      end

      # :nodoc:
      def monotonic_nanoseconds : Int64
        MONOTONIC_START + @now_ns
      end

      # :nodoc:
      #
      # Seconds since year 1 and the nanoseconds of the second, as `Time.new` takes them.
      def wall_clock : {Int64, Int32}
        offset = @now_ns + @skew_ns
        {EPOCH_SECONDS + offset.fdiv(1_000_000_000).floor.to_i64, (offset % 1_000_000_000).to_i32}
      end

      # Whether the calling fiber is the simulator itself (invariants and hooks run there).
      def driver? : Bool
        Fiber.current.same?(@driver)
      end

      def failed? : Bool
        !@failure.nil?
      end

      # Runs *scenario* as the first task and drives the universe until it has finished and nothing else is
      # ready, a failure is recorded, or nothing can run any more.
      def run(&scenario : World ->) : Nil
        raise ArgumentError.new("a simulated universe is already running") if Sim.world?
        @driver = Fiber.current
        Sim.world = self
        begin
          root = current_spawn("scenario") { scenario.call(self) }
          drive(root)
          on_quiescent.try(&.call) unless failed?
        ensure
          halt_all
          Sim.world = nil
          @driver = nil
        end
      end

      # Records an event in the calling task and returns its position in the trace.
      def event(kind : String, detail : String = "", *, cause : Int32? = nil, request_id : String? = nil) : Int32
        return -1 if @stopping # the timeline ends where the universe did
        task = current_task
        request_id ||= RequestContext.current?.try(&.request_id) unless task.id == 0
        @trace.add(now_us, task.id, kind, detail, cause, request_id)
      end

      # A scheduling point: the calling task stops here and the world decides who runs next.
      def point(kind : String, detail : String = "", *, record : Bool = true) : Nil
        return if passthrough?
        event(kind, detail) if record
        task = current_task
        @ready << task
        park(task)
      end

      # A scheduling point that takes virtual time, like a statement or a call to another service: the calling
      # task continues between *least* and *most* later, and whatever is due in between runs first. Work that
      # takes time is what makes two requests overlap.
      def work(kind : String, detail : String, least : ::Time::Span = 50.microseconds, most : ::Time::Span = 2.milliseconds) : Nil
        return if passthrough?
        event(kind, detail)
        sleep(::Time::Span.new(nanoseconds: @network_random.rand(least.total_nanoseconds.to_i64..most.total_nanoseconds.to_i64)))
      end

      # :nodoc:
      def sleep(span : ::Time::Span) : Nil
        check_halt
        return if passthrough?
        task = current_task
        fiber = Fiber.current
        timer(span) { fiber.enqueue }
        park(task)
      end

      # :nodoc:
      #
      # `Fiber.yield`: lets what is already runnable go first, without a seeded choice.
      def yield_now : Nil
        Fiber.current.enqueue
        Fiber.suspend
      end

      # Calls *action* in the simulator once *span* of virtual time has passed; returns an id for `cancel_timer`.
      def timer(span : ::Time::Span, &action : ->) : UInt64
        id = (@next_timer += 1)
        at = @now_ns + {span.total_nanoseconds.to_i64, 0_i64}.max
        timer = Timer.new(at, id, action)
        index = @timers.bsearch_index { |other| {other.at, other.id} > {at, id} } || @timers.size
        @timers.insert(index, timer)
        id
      end

      def cancel_timer(id : UInt64) : Nil
        @timers.reject! { |timer| timer.id == id }
      end

      # Runs the block as a wait on the outside world: a read from a socket or a pipe, a subprocess. While any task
      # is inside one, no other task runs and virtual time stands still; the simulator waits in real time. What
      # the universe does next depends only on what the outside answered, so it still replays.
      #
      # A wait that the lock probe shows is blocked on another task's lock is the exception: that task counts
      # as parked, the others go on, and once its lock is granted it becomes ready like any parked task.
      def external(&)
        fiber = Fiber.current
        return yield if fiber.same?(@driver)
        task = @tasks[fiber]? || return yield
        @in_window << task
        started = ::Crystal::System::Time.instant
        begin
          yield
        ensure
          @in_window.delete(task)
          @external_ns += (::Crystal::System::Time.instant - started).total_nanoseconds.to_i64
          if @lock_waiting.delete(task) && !@stopping
            @trace.add(now_us, task.id, "lock.granted", "")
            @ready << task
            park(task)
          end
        end
      end

      # :nodoc:
      #
      # Whether *fiber* belongs to this universe (the simulator or one of its tasks).
      def owns?(fiber : Fiber) : Bool
        fiber.same?(@driver) || @tasks.has_key?(fiber)
      end

      # Runs the block without scheduling points: `point` and `sleep` return at once. For setup and for checks.
      def atomic(&)
        task = current_task
        task.atomic += 1
        begin
          yield
        ensure
          task.atomic -= 1
        end
      end

      # Raises `Halt` in a task whose universe has ended. Scheduling points inside `ensure` blocks (a ROLLBACK)
      # pass through instead, so the task can clean up; anything that would wait or start new work stops here.
      def check_halt : Nil
        return unless @stopping
        return if driver?
        task = current_task
        task.halts += 1
        loop { Fiber.suspend } if task.halts > HALT_LIMIT # a task that rescues everything and loops
        raise Halt.new
      end

      # Draws whether fault *kind* happens here. When it does, the fault is recorded and the calling task is
      # marked, so a server error it causes is not reported as a bug of the app.
      def inject?(kind : String, detail : String = "") : Bool
        return false unless @faults.enabled?(kind)
        return false if @stopping || current_task.atomic > 0
        return false unless @fault_random.rand < @faults.rate
        current_task.faulted = true
        event("fault", detail.empty? ? kind : "#{kind}: #{detail}")
        true
      end

      # :nodoc:
      #
      # An unhandled exception the app reported (`Instrumentation.on_exception`), kept for the request's verdict.
      def exception_seen(text : String) : Nil
        return if @stopping
        current_task.exception = text
        event("exception", text)
      end

      # A random span up to *max*, from the fault stream (how long a lost request takes to time out, ...).
      def fault_span(max : ::Time::Span) : ::Time::Span
        ::Time::Span.new(nanoseconds: @fault_random.rand(max.total_nanoseconds.to_i64.clamp(1_i64..)))
      end

      # The time a simulated network hop takes.
      def latency : ::Time::Span
        ::Time::Span.new(nanoseconds: @network_random.rand(1_000_000_i64..50_000_000_i64))
      end

      def next_request_id : String
        "sim-#{@seed.to_s(16)}-#{@next_request += 1}"
      end

      # Stops the universe as failed. The first failure is the one reported.
      def fail(status : String, name : String, message : String) : Nil
        return if @failure
        return if @stopping
        seq = @trace.add(now_us, current_task.id, "failure", "#{status} #{name}: #{message}")
        @failure = Failure.new(status, name, message, now_us, seq)
      end

      # :nodoc:
      def current_task : Task
        fiber = Fiber.current
        return @simulator if fiber.same?(@driver)
        @tasks[fiber] ||= begin
          # A fiber made without `spawn`
          @next_task += 1
          task = Task.new(@next_task, fiber.name || "fiber")
          task.fiber = fiber
          task
        end
      end

      # :nodoc:
      #
      # What the patched `::spawn` calls.
      def spawned(name : String?, block : ->) : Fiber
        current_spawn(name || "fiber", &block).fiber
      end

      # Runs the universe on from where the scenario left it, until *condition* holds or *span* of virtual time
      # has passed. Returns whether the condition held. Only the simulator calls it (from `on_quiescent`).
      def advance_until(span : ::Time::Span, &condition : -> Bool) : Bool
        deadline = @now_ns + span.total_nanoseconds.to_i64
        loop do
          settle
          return false unless step_checks
          return true if atomic { condition.call }
          if !@ready.empty?
            resume_one
          elsif (timer = @timers.first?) && timer.at <= deadline
            fire_timer
          else
            @now_ns = deadline
            return atomic { condition.call }
          end
        end
      end

      private def drive(root : Task) : Nil
        loop do
          settle
          break unless step_checks
          if !@ready.empty?
            resume_one
          elsif root.done?
            break
          elsif !@timers.empty?
            fire_timer
          elsif !@lock_waiting.empty?
            break unless await_lock_release
          else
            blocked = @tasks.values.reject(&.done?).map { |task| "#{task.id} #{task.name}" }
            fail("DEADLOCK", "Azu::Sim::Deadlock", "no task can run and no timer is pending; waiting: #{blocked.join(", ")}")
            break
          end
        end
      end

      # False when the universe must stop.
      private def step_checks : Bool
        return false if failed?
        if @trace.size > @max_events
          fail("EVENT_LIMIT", "Azu::Sim::EventLimit", "more than #{@max_events} events; the scenario may never finish (--max-events)")
          return false
        end
        skew_clock
        if @trace.size != @checked_at
          @checked_at = @trace.size
          atomic { on_step.try(&.call) }
        end
        !failed?
      end

      private def skew_clock : Nil
        return unless @faults.enabled?("clock-skew")
        return unless @fault_random.rand < @faults.rate / 10
        step = @fault_random.rand(-5_000_i64..5_000_i64) * 1_000_000
        @skew_ns += step
        @trace.add(now_us, 0, "fault", "clock-skew: wall clock stepped #{step // 1_000_000} ms")
      end

      private def resume_one : Nil
        # Sorted, so the order in which the outside woke tasks up does not matter.
        @ready.sort_by!(&.id)
        task = @ready.delete_at(@scheduler_random.rand(@ready.size))
        task.fiber?.try(&.enqueue)
      end

      # Fires one of the timers that are due first; time moves to it.
      private def fire_timer : Nil
        at = @timers.first.at
        same = @timers.count { |timer| timer.at == at }
        timer = @timers.delete_at(same == 1 ? 0 : @scheduler_random.rand(same))
        @now_ns = at if at > @now_ns
        timer.action.call
      end

      # Lets every runnable fiber run until all of them wait for something. The simulator goes to the back of
      # the run queue; when it comes back and nobody was enqueued behind it, the queue is empty.
      #
      # A task inside `#external` is not waiting for the world: it is waited for, in real time.
      private def settle : Nil
        waited = nil
        loop do
          before = Sim.enqueues
          Fiber.current.enqueue
          Fiber.suspend
          next unless Sim.enqueues == before &+ 1
          break if @in_window.empty? || @abandoned
          started = waited ||= ::Crystal::System::Time.instant
          spent = ::Crystal::System::Time.instant - started
          if (@in_window - @lock_waiting).empty?
            break if still_waiting_for_locks?
          elsif spent >= 1.millisecond
            break if only_lock_waits?
          end
          break if outside_too_slow?(spent)
          Sim.real_sleep(spent < 1.millisecond ? 20.microseconds : 200.microseconds)
        end
      end

      # Whether every open wait on the outside is a statement blocked on a lock: asks the probe, and marks them.
      # False when anything ran while the probe was out (`#moment`).
      private def only_lock_waits? : Bool
        return true if (@in_window - @lock_waiting).empty?
        probe = lock_probe || return false
        mark = moment
        return false if probe.call < @in_window.size
        return false unless moment == mark
        (@in_window - @lock_waiting).to_a.sort_by!(&.id).each do |task|
          @lock_waiting << task
          @trace.add(now_us, task.id, "lock.wait", "waits for a lock another task holds") unless @stopping
        end
        true
      end

      # Whether the statements parked on a lock all still wait for it. The server grants a lock before the
      # holder's COMMIT returns, so a waiter it was granted to is about to return: the world waits for it rather
      # than run another task first, which real timing alone would decide.
      private def still_waiting_for_locks? : Bool
        probe = lock_probe || return true
        mark = moment
        probe.call >= @in_window.size && moment == mark
      end

      # What a probe's answer is checked against. The probe is a round trip to the server, and while the driver
      # waits for it other fibers run: a statement's reply arrives, its task leaves the window and wakes another
      # one. An answer read across such a change says nothing about the world as it is now, so `settle` looks
      # again rather than call it quiet.
      private def moment : {UInt64, Int32}
        {Sim.enqueues, @in_window.size}
      end

      private def outside_too_slow?(spent : ::Time::Span) : Bool
        return false if spent < external_limit
        names = @in_window.map { |task| "#{task.id} #{task.name}" }.sort!.join(", ")
        fail("EXTERNAL_TIMEOUT", "Azu::Sim::ExternalTimeout", "waited #{external_limit} of real time for the outside world; waiting: #{names}")
        @abandoned = true
      end

      # Nothing can run and nothing is due, but statements wait for locks: only the database can move now (it
      # picks a deadlock victim after its `deadlock_timeout`). False when it did not within `external_limit`.
      private def await_lock_release : Bool
        started = ::Crystal::System::Time.instant
        waiting = @lock_waiting.size
        loop do
          Sim.real_sleep(1.millisecond)
          settle
          return true if !@ready.empty? || @lock_waiting.size != waiting
          spent = ::Crystal::System::Time.instant - started
          next if spent < external_limit
          names = @lock_waiting.map { |task| "#{task.id} #{task.name}" }.sort!.join(", ")
          fail("DEADLOCK", "Azu::Sim::Deadlock", "statements wait for locks and nothing else can run; waiting: #{names}")
          return false
        end
      end

      private def passthrough? : Bool
        return true if driver? || current_task.atomic > 0
        return false unless @stopping
        # The universe is ending: nothing parks any more, so `ensure` blocks run through.
        task = current_task
        task.halts += 1
        loop { Fiber.suspend } if task.halts > HALT_LIMIT # a task that rescues everything and loops
        true
      end

      private def park(task : Task) : Nil
        @parked << task
        Fiber.suspend
        @parked.delete(task)
        raise Halt.new if task.halted?
      end

      private def current_spawn(name : String, &block : ->) : Task
        @next_task += 1
        task = Task.new(@next_task, name)
        task.origin = @trace.add(now_us, current_task.id, "task.spawn", "#{task.id} #{name}") unless @stopping
        @live += 1
        fiber = Fiber.new(name) { run_task(task, block) }
        task.fiber = fiber
        @tasks[fiber] = task
        fiber.enqueue
        task
      end

      private def run_task(task : Task, block : ->) : Nil
        block.call
      rescue Halt
      rescue ex
        unless @stopping
          @trace.add(now_us, task.id, "task.error", "#{ex.class}: #{ex.message}")
          fail("UNHANDLED_EXCEPTION", ex.class.name, "#{ex.message} (task #{task.id} #{task.name})#{frame(ex)}")
        end
      ensure
        task.done = true
        @live -= 1
        task.fiber?.try { |fiber| @tasks.delete(fiber) }
      end

      # The first frame of the app, for the report.
      private def frame(ex : Exception) : String
        line = ex.backtrace?.try(&.find { |frame| !frame.includes?("/crystal/src/") && !frame.includes?("src/azu/sim/") })
        line ? " at #{line}" : ""
      end

      private def halt_all : Nil
        @stopping = true
        @ready.clear
        @timers.clear
        3.times do
          break if @parked.empty?
          @parked.to_a.each do |task|
            task.halted = true
            task.fiber?.try(&.enqueue)
            settle
          end
        end
        settle
        @leaked = @live
      end
    end
  end
end
