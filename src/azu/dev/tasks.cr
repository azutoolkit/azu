require "json"
require "../../azu"

module Azu
  module Dev
    # The older name of `task` in the app's module (`Azu::AppTasks`), for a program that has no such module: defines
    # the task on `App.default`.
    def self.task(name : String, description : String = "", &block : AppTask::Run ->) : Nil
      App.default.tasks.define(name, description, &block)
    end

    # One run of a task from the dashboard: its output and how it ended.
    class TaskRun < IO
      # Output past this many bytes is dropped.
      MAX_OUTPUT = 262_144

      getter id : String
      getter task : String
      getter started_at : Time
      # "running", "done" or "failed".
      getter state : String = "running"
      # Class and message of the exception that ended a failed run.
      getter error : String?

      @duration : Time::Span?
      @started : Time::Instant

      def initialize(@id : String, @task : String)
        @started_at = Clock.now
        @started = Clock.instant
        @output = IO::Memory.new
        @truncated = false
        @mutex = Mutex.new
        @ended = ::Channel(Nil).new
      end

      # Returns once the run has ended.
      def wait : Nil
        @ended.receive?
      end

      def running? : Bool
        @state == "running"
      end

      def failed? : Bool
        @state == "failed"
      end

      # How long the run took, or has been running.
      def duration : Time::Span
        @duration || Clock.instant - @started
      end

      def write(slice : Bytes) : Nil
        @mutex.synchronize do
          room = MAX_OUTPUT - @output.bytesize
          @truncated = true if slice.size > room
          @output.write(slice[0, Math.min(slice.size, room)])
        end
      end

      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("A task's output is write only")
      end

      def output : String
        @mutex.synchronize { @output.to_s.scrub }
      end

      def truncated? : Bool
        @truncated
      end

      # :nodoc:
      def finish(error : Exception? = nil) : Nil
        @duration = Clock.instant - @started
        @error = error.try { |failure| "#{failure.class}: #{failure.message}" }
        @state = error ? "failed" : "done"
        @ended.close
      end

      def to_json(json : JSON::Builder) : Nil
        state = @state # before the output, so a finished run is never sent without its last lines
        {id: id, task: task, state: state, error: error, output: output, truncated: truncated?,
         duration_ms: duration.total_milliseconds, started_at: started_at.to_rfc3339}.to_json(json)
      end
    end

    # The latest runs of the app's tasks (`App#tasks`) the dashboard started.
    class Tasks
      MAX_RUNS = 20

      class Running < Exception
      end

      class_getter instance : Tasks = Tasks.new

      def initialize
        @runs = Deque(TaskRun).new
        @mutex = Mutex.new
      end

      # The tasks of the app being served.
      def definitions : Array(AppTask)
        app.tasks.all
      end

      # Newest first.
      def runs : Array(TaskRun)
        @mutex.synchronize { @runs.to_a.reverse! }
      end

      def run(id : String) : TaskRun?
        @mutex.synchronize { @runs.find { |run| run.id == id } }
      end

      # Starts the task in a fiber of its own, under the configuration of the app being served. One run of a task at a
      # time. Its SQL is tagged with the task in the Database tab. Raises `AppTasks::Unknown` and `AppTasks::Misused`.
      def start(name : String, arguments : Array(String) = [] of String) : TaskRun
        app = self.app
        app.tasks.check(name, arguments)
        run = @mutex.synchronize do
          raise Running.new("#{name} is still running") if @runs.any? { |kept| kept.running? && kept.task == name }
          TaskRun.new(Random::Secure.hex(8), name).tap { |started| keep(started) }
        end
        config = Azu.current_config
        spawn(name: "azu-task #{name}") { Azu.with_scope(app, config) { perform(app.tasks, run, arguments, config) } }
        run
      end

      private def app : App
        Azu.current_app || App.default
      end

      private def perform(tasks : AppTasks, run : TaskRun, arguments : Array(String), config : Configuration) : Nil
        RequestContext.with("task_#{run.id}", "TASK", run.task, "Task #{run.task}") { tasks.run(run.task, arguments, run) }
        run.finish
      rescue ex
        run.finish(ex)
        config.log.error(exception: ex) { "Task #{run.task} failed" }
      end

      # Forgets the oldest finished runs over the limit; a running one is always kept.
      private def keep(run : TaskRun) : Nil
        @runs << run
        while @runs.size > MAX_RUNS && (oldest = @runs.index { |kept| !kept.running? })
          @runs.delete_at(oldest)
        end
      end
    end
  end
end
