require "levenshtein"

module Azu
  # A task of an app: work a person starts by name, from the terminal or the dev dashboard. Defined with `task` in the
  # app's module or on an `Azu::App`; see `AppTasks`.
  class AppTask
    # Letters, digits, `_`, `-` and `.`, in parts joined by colons: `users:seed`.
    NAME = /\A[A-Za-z0-9_.-]+(:[A-Za-z0-9_.-]+)*\z/

    getter name : String
    getter description : String
    # The names of the arguments the task takes, in the order they are given.
    getter arguments : Array(String)
    # The tasks that run before this one.
    getter needs : Array(String)
    # Whether a person may run it in production from the remote dashboard (`azu/dev/remote`, in edit mode). They see its
    # arguments and what it prints, and the audit log keeps the arguments: no secret belongs in either.
    getter? remote : Bool
    # :nodoc:
    getter block : Run ->

    def initialize(@name : String, @description : String, @arguments : Array(String), @needs : Array(String), @block : Run ->, @remote : Bool = false)
    end

    # What a task's block gets: the `IO` its output goes to, its arguments, and a way to run another task.
    #
    # ```
    # task "users:seed", "Create demo users", args: ["count"] do |task|
    #   count = task["count"]?.try(&.to_i) || 10
    #   count.times { |i| task.puts "created #{User.create!(name: "User #{i}").name}" }
    # end
    # ```
    class Run < IO
      # :nodoc:
      def initialize(@task : AppTask, @given : Hash(String, String), @output : IO, @tasks : AppTasks, @done : Set(String))
      end

      def name : String
        @task.name
      end

      # The argument *name*, or nil when it was not given. Raises `ArgumentError` for one the task does not declare.
      def []?(name : String) : String?
        raise ArgumentError.new("The task #{@task.name} has no argument #{name.inspect}") unless @task.arguments.includes?(name)
        @given[name]?
      end

      # The argument *name*; raises `AppTasks::Misused` when it was not given.
      def [](name : String) : String
        self[name]? || raise AppTasks::Misused.new("The task #{@task.name} needs its argument #{name}")
      end

      # Runs another task now, with its output in this one's. A task that ran already in this run does not run again.
      def invoke(name : String, arguments : Array(String) = [] of String) : Nil
        @tasks.perform(name, arguments, @output, @done)
      end

      def write(slice : Bytes) : Nil
        @output.write(slice)
      end

      def flush : Nil
        @output.flush
      end

      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("A task's output is write only")
      end
    end
  end

  # The tasks of an app (`App#tasks`), like Ruby's rake tasks but compiled with the app: a task can use every model
  # and service, and a typo is a compile error.
  #
  # ```
  # # src/tasks/users.cr
  # module MyApp
  #   task "users:seed", "Create demo users", args: ["count"], needs: ["db:check"] do |task|
  #     task.puts "creating #{task["count"]? || 10} users"
  #   end
  # end
  #
  # # src/tasks.cr
  # require "./my_app"
  # exit Azu::AppTasks.main(ARGV)
  # ```
  #
  # `crystal run src/tasks.cr -- users:seed 5` runs it, `crystal run src/tasks.cr` lists them all. With `azu/dev` the
  # dashboard's Task Runner tab offers them too.
  class AppTasks
    # No task has this name.
    class Unknown < Exception
    end

    # The task was called the wrong way: an argument is missing or not known, or tasks need each other in a circle.
    class Misused < Exception
    end

    def initialize
      @tasks = {} of String => AppTask
      @mutex = Mutex.new
    end

    # Defines a task. Raises `ArgumentError` for a name that is taken or not a name.
    def define(name : String, description : String = "", args : Enumerable(String) = [] of String,
               needs : Enumerable(String) = [] of String, remote : Bool = false, &block : AppTask::Run ->) : Nil
      raise ArgumentError.new("A task needs a name of letters, digits, _, - and ., like users:seed (got #{name.inspect})") unless name.matches?(AppTask::NAME)
      task = AppTask.new(name, description, args.to_a, needs.to_a, block, remote)
      @mutex.synchronize do
        raise ArgumentError.new("The task #{name.inspect} is already defined") if @tasks.has_key?(name)
        @tasks[name] = task
      end
    end

    # Every task, by name.
    def all : Array(AppTask)
      @mutex.synchronize { @tasks.values }.sort_by!(&.name)
    end

    def []?(name : String) : AppTask?
      @mutex.synchronize { @tasks[name]? }
    end

    def [](name : String) : AppTask
      self[name]? || raise Unknown.new(unknown(name))
    end

    # :nodoc:
    #
    # The names of the tasks that run before *task*, in their order.
    def before(task : AppTask, found : Array(String) = [] of String, waiting : Array(String) = [] of String) : Array(String)
      waiting += [task.name]
      task.needs.each do |name|
        next if found.includes?(name)
        raise Misused.new("These tasks need each other: #{(waiting + [name]).join(" -> ")}") if waiting.includes?(name)
        before(self[name], found, waiting)
        found << name
      end
      found
    end

    # Runs the task *name*, after the tasks it needs, and writes what they print to *output*. *arguments* are taken in
    # the order the task names them, or as `name=value`. What the block raises is raised here.
    def run(name : String, arguments : Array(String) = [] of String, output : IO = STDOUT) : Nil
      perform(name, arguments, output, Set(String).new)
    end

    # :nodoc:
    def perform(name : String, arguments : Array(String), output : IO, done : Set(String), waiting : Array(String) = [] of String) : Nil
      task = self[name]
      given = read_arguments(task, arguments)
      raise Misused.new("These tasks need each other: #{(waiting + [name]).join(" -> ")}") if waiting.includes?(name)
      return if done.includes?(name)
      task.needs.each { |needed| perform(needed, [] of String, output, done, waiting + [name]) }
      done << name
      task.block.call(AppTask::Run.new(task, given, output, self, done))
    end

    # Checks a call without running anything: raises `Unknown` or `Misused`.
    def check(name : String, arguments : Array(String) = [] of String) : AppTask
      self[name].tap { |task| read_arguments(task, arguments) }
    end

    private def read_arguments(task : AppTask, arguments : Array(String)) : Hash(String, String)
      given = {} of String => String
      places = task.arguments.dup
      arguments.each do |argument|
        key, separator, value = argument.partition('=')
        named = !separator.empty? && task.arguments.includes?(key)
        name = named ? key : places.find { |place| !given.has_key?(place) }
        raise Misused.new("#{task.name} takes #{task.arguments.empty? ? "no arguments" : task.arguments.join(", ")} (got #{argument.inspect})") unless name
        raise Misused.new("#{task.name} got its argument #{name} twice") if given.has_key?(name)
        given[name] = named ? value : argument
      end
      given
    end

    private def unknown(name : String) : String
      close = Levenshtein.find(name, all.map(&.name))
      "No task is named #{name.inspect}#{close ? ", did you mean #{close}?" : ""}"
    end

    # The program of `src/tasks.cr`: runs the task named first in *args* with the rest as its arguments; without one,
    # or with `--list`, lists the tasks (`--json` for a program). Answers the exit code: 0, 1 when the task raised,
    # 2 when the call was wrong.
    def self.main(args : Array(String), app : App = App.default, output : IO = STDOUT, errors : IO = STDERR) : Int32
      name = args.first?
      return list(app.tasks, output, json: args.includes?("--json")) if name.nil? || name.in?("--list", "--json", "-T")
      Azu.with_scope(app, app.config) do
        RequestContext.with("task_#{Random::Secure.hex(8)}", "TASK", name, "Task #{name}") { app.tasks.run(name, args[1..], output) }
      end
      0
    rescue ex : Unknown | Misused
      errors.puts ex.message
      2
    rescue ex
      errors.puts "#{name} failed: #{ex.inspect_with_backtrace}"
      1
    end

    private def self.list(tasks : AppTasks, output : IO, json : Bool) : Int32
      if json
        rows = tasks.all.map { |task| {name: task.name, description: task.description, arguments: task.arguments, needs: task.needs} }
        output.puts({v: 1, tasks: rows}.to_json)
        return 0
      end
      calls = tasks.all.map { |task| {([task.name] + task.arguments.map { |argument| "[#{argument}]" }).join(' '), task.description} }
      output.puts "No tasks: define one in src/tasks/" if calls.empty?
      width = calls.max_of?(&.first.size) || 0
      calls.each { |call, description| output.puts "#{call.ljust(width)}  #{description}".rstrip }
      0
    end
  end
end
