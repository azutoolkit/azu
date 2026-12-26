require "json"
require "../../azu"

module Azu
  module Dev
    # Defines a task the dashboard's Task Runner tab offers. The block runs in a fiber of the app when someone presses
    # Run; what it writes to `task` (an `IO`) is shown as it comes. Raises `ArgumentError` for a name already taken.
    #
    # ```
    # Azu::Dev.task "users:seed", "Create ten demo users" do |task|
    #   10.times { |i| User.create!(name: "User #{i}"); task.puts "created #{i}" }
    # end
    # ```
    def self.task(name : String, description : String = "", &block : TaskRun ->) : Nil
      Tasks.instance.define(name, description, &block)
    end

    # One run of a task, and the `IO` its block writes to.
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
      end

      def to_json(json : JSON::Builder) : Nil
        state = @state # before the output, so a finished run is never sent without its last lines
        {id: id, task: task, state: state, error: error, output: output, truncated: truncated?,
         duration_ms: duration.total_milliseconds, started_at: started_at.to_rfc3339}.to_json(json)
      end
    end

    # The tasks defined with `Azu::Dev.task`, and their latest runs.
    class Tasks
      MAX_RUNS = 20

      record Definition, name : String, description : String, block : Proc(TaskRun, Nil)

      class Unknown < Exception
      end

      class Running < Exception
      end

      class_getter instance : Tasks = Tasks.new

      def initialize
        @definitions = {} of String => Definition
        @runs = Deque(TaskRun).new
        @mutex = Mutex.new
      end

      def define(name : String, description : String = "", &block : TaskRun ->) : Nil
        raise ArgumentError.new("A task needs a name") if name.blank?
        @mutex.synchronize do
          raise ArgumentError.new("The task #{name.inspect} is already defined") if @definitions.has_key?(name)
          @definitions[name] = Definition.new(name, description, block)
        end
      end

      def definitions : Array(Definition)
        @mutex.synchronize { @definitions.values }
      end

      # Newest first.
      def runs : Array(TaskRun)
        @mutex.synchronize { @runs.to_a.reverse! }
      end

      def run(id : String) : TaskRun?
        @mutex.synchronize { @runs.find { |run| run.id == id } }
      end

      # Starts the task in a fiber of its own, under the configuration of the app being served. One run of a task at a
      # time. Its SQL is tagged with the task in the Database tab.
      def start(name : String) : TaskRun
        definition, run = @mutex.synchronize do
          found = @definitions[name]? || raise Unknown.new("No task is named #{name.inspect}")
          raise Running.new("#{name} is still running") if @runs.any? { |run| run.running? && run.task == name }
          started = TaskRun.new(Random::Secure.hex(8), name)
          keep(started)
          {found, started}
        end
        config = Azu.current_config
        spawn(name: "azu-task #{name}") { Azu.with_config(config) { perform(definition, run, config) } }
        run
      end

      private def perform(definition : Definition, run : TaskRun, config : Configuration) : Nil
        RequestContext.with("task_#{run.id}", "TASK", definition.name, "Task #{definition.name}") { definition.block.call(run) }
        run.finish
      rescue ex
        run.finish(ex)
        config.log.error(exception: ex) { "Task #{definition.name} failed" }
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
