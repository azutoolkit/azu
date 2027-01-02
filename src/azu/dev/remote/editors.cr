require "../tasks"
require "../../instrumentation"

module Azu
  module Dev
    module Remote
      # A change that is not made. Its message is shown to the person.
      class NotChanged < Exception
        # What the client can tell apart; the message is for people.
        getter code : String

        def initialize(message : String, @code : String = "not_possible")
          super(message)
        end
      end

      # One kind of change that edit mode offers. It turns what the page asks for into a `Plan`, which makes nothing yet.
      abstract class Editor
        # What would happen. *facts* hold **everything** the change depends on, as a label and a value: a person reads them, and
        # nothing else, before they sign. *record* is what the audit log keeps, so it has no value that is not for a log.
        # *work* starts it, and raises `NotChanged` when it is not what the facts said any more.
        record Plan, title : String, facts : Array({String, String}), record : String, work : Proc(TaskRun)

        # Raises `NotChanged` for what cannot be done.
        abstract def plan(input : Hash(String, JSON::Any)) : Plan

        protected def text(input : Hash(String, JSON::Any), name : String) : String
          input[name]?.try(&.as_s?) || raise NotChanged.new("#{name} is missing")
        end
      end

      # Runs a task that says it may run in production: `task "x", remote: true`.
      class TaskEditor < Editor
        def plan(input : Hash(String, JSON::Any)) : Plan
          name = text(input, "name")
          tasks = (Azu.current_app || App.default).tasks
          task = tasks[name]?
          raise NotChanged.new("No task #{name.inspect} may run from here: it needs `remote: true`") unless task && task.remote?
          arguments = input["arguments"]?.try(&.as_a?).try(&.compact_map(&.as_s?)) || [] of String
          given = read(task, arguments)
          tasks.check(name, arguments)
          facts = [{"Task", name}, {"What it does", task.description.presence || "(the app does not say)"}]
          before = tasks.before(task)
          facts << {"Runs first", before.join(", ")} unless before.empty?
          given.each { |argument, value| facts << {argument, value} }
          left = task.arguments - given.keys
          facts << {"Arguments left out", left.join(", ")} unless left.empty?
          Plan.new("Run the task #{name}", facts, ([name] + arguments).join(' '), -> { start(name, arguments) })
        rescue ex : AppTasks::Misused | AppTasks::Unknown
          raise NotChanged.new(ex.message.to_s)
        end

        private def read(task : AppTask, arguments : Array(String)) : Hash(String, String)
          arguments.to_h do |argument|
            name, equals, value = argument.partition('=')
            raise NotChanged.new("#{task.name} has no argument #{name.inspect}") if equals.empty? || !task.arguments.includes?(name)
            {name, value}
          end
        end

        private def start(name : String, arguments : Array(String)) : TaskRun
          Tasks.instance.start(name, arguments)
        rescue ex : Tasks::Running
          raise NotChanged.new(ex.message.to_s)
        end
      end

      # Switches a feature flag for everyone, as `Azu::Features.enable` does.
      class FlagEditor < Editor
        WORDS = {"on" => "on for everyone", "off" => "off for everyone", "reset" => "what its definition says"}

        def plan(input : Hash(String, JSON::Any)) : Plan
          name, to = text(input, "name"), text(input, "to")
          becomes = WORDS[to]? || raise NotChanged.new("A flag is switched on, off or reset")
          control = Instrumentation.feature_control || raise NotChanged.new("The app does not load azu/features")
          raise NotChanged.new("The flags are kept in the memory of one process: give them a store that every process reads (config.features.store)") unless control.shared?
          flag = flag(control, name)
          raise NotChanged.new("FEATURE_#{name.upcase} decides #{name}: change that variable") if flag.source == "environment"
          Plan.new("Switch the flag #{name} #{to == "reset" ? "back to its definition" : to}", facts(flag, to, becomes), "#{name} #{to}", -> { switch(control, flag, to) })
        end

        private def facts(flag : Instrumentation::FeatureFlag, to : String, becomes : String) : Array({String, String})
          facts = [{"Flag", flag.name}, {"What it does", flag.description || "(the app does not say)"}, {"Now", state(flag)}, {"Becomes", becomes}]
          facts << {to == "reset" ? "Are forgotten" : "Stay as they are", "#{flag.scoped} switches for single accounts"} if flag.scoped > 0
          facts
        end

        # As it is now, also when another process switched it a moment ago.
        private def flag(control : Instrumentation::FeatureControl, name : String) : Instrumentation::FeatureFlag
          control.refresh(name)
          Instrumentation.feature_flags.try(&.call.find { |flag| flag.name == name }) || raise NotChanged.new("No feature is named #{name.inspect}")
        end

        private def state(flag : Instrumentation::FeatureFlag) : String
          rollout = flag.percentage.try { |percentage| ", for #{percentage}% of the accounts" } if flag.source == "rollout"
          "#{flag.active ? "on" : "off"}#{rollout}, decided by its #{flag.source}"
        end

        private def switch(control : Instrumentation::FeatureControl, shown : Instrumentation::FeatureFlag, to : String) : TaskRun
          raise NotChanged.new("#{shown.name} changed since you were asked: look at it again") unless flag(control, shown.name) == shown
          run = TaskRun.new(Random::Secure.hex(8), "flag #{shown.name}")
          control.switch(shown.name, to == "reset" ? nil : to == "on")
          run.puts "#{shown.name} is now #{state(flag(control, shown.name))}. Other processes follow within moments."
          run.finish
          run
        end
      end
    end
  end
end
