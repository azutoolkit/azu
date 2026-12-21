module Azu
  module Verify
    # The checks on the durable runs of `Azu::Runs.define` (azu/runs). A run's definition is plain data (its steps,
    # what each waits on, its timeouts and compensations), so these read it and run nothing. Without azu/runs
    # loaded they find nothing.
    module Workflows
      # What the checks find in every run this process declared.
      def self.findings : Array(Finding)
        {% if Azu.has_constant?("Runs") %}
          findings(Azu::Runs.blueprints.map(&.definition))
        {% else %}
          [] of Finding
        {% end %}
      end

      # Defined once the whole program is read (`macro finished`), so `azu/runs` may be required after `azu/verify`.
      macro finished
      {% if Azu.has_constant?("Runs") %}
        # What the checks find in `definitions`.
        def self.findings(definitions : Array(JoobQPro::Workflows::Definition)) : Array(Finding)
          found = [] of Finding
          definitions.each do |definition|
            found.concat(endless(definition))
            found.concat(waits(definition))
            found.concat(compensation(definition))
          end
          found.concat(recursion(definitions))
          found
        end

        # `runs.ends`: a run that starts itself again with no condition and no limit never ends.
        def self.endless(definition : JoobQPro::Workflows::Definition) : Array(Finding)
          policy = definition.continue_as_new || return [] of Finding
          return [] of Finding if policy.condition || policy.max_runs
          [Finding.of("runs.ends", definition.name,
            "continue_as_new has no `only_if` and no `max_runs`: every run starts the next, and the chain never ends")]
        end

        # `runs.ends`: runs that start each other as child workflows, unconditionally, in a cycle.
        def self.recursion(definitions : Array(JoobQPro::Workflows::Definition)) : Array(Finding)
          children = definitions.to_h do |definition|
            names = definition.steps.compact_map { |step| step.workflow if step.kind.child_workflow? && step.condition.nil? }
            {definition.name, names}
          end
          found = [] of Finding
          children.each_key do |name|
            path = cycle(name, children)
            next unless path
            found << Finding.of("runs.ends", name,
              "starts itself through child workflows (#{path.join(" -> ")}), with no condition on the way: it never ends")
          end
          found
        end

        # A path from `start` back to `start`, or nil.
        private def self.cycle(start : String, children : Hash(String, Array(String))) : Array(String)?
          stack = [{start, [start]}]
          seen = Set(String).new
          while entry = stack.pop?
            name, path = entry
            (children[name]? || [] of String).each do |child|
              return path + [child] if child == start
              stack << {child, path + [child]} if seen.add?(child)
            end
          end
        end

        # `runs.waits`: a step that waits for a signal (`wait_for`, `approval`) with no timeout, in a run with none,
        # can wait for ever.
        def self.waits(definition : JoobQPro::Workflows::Definition) : Array(Finding)
          return [] of Finding if definition.timeout_ms
          definition.steps.compact_map do |step|
            next unless step.kind.signal? && step.timeout_ms.nil?
            next if step.scope.try { |id| definition.scope(id).timeout_ms }
            what = Azu::Runs.gate?(definition.name, step.id) ? "approval :#{step.id} waits for a decision" : "wait_for :#{step.id} waits for its signal"
            Finding.of("runs.waits", "#{definition.name}/#{step.id}",
              "#{what} with no timeout, and the run has none: give the step `timeout:` or the run a timeout")
          end
        end

        # `runs.compensation`: once a run undoes some steps when it fails, a step with effects that runs before a
        # later step (which can fail) and has no `compensate` is left done. Steps azu adds (an approval's decision)
        # are not counted.
        def self.compensation(definition : JoobQPro::Workflows::Definition) : Array(Finding)
          steps = definition.steps
          return [] of Finding unless steps.any?(&.compensate)
          steps.compact_map do |step|
            next unless step.kind.activity? && step.compensate.nil?
            next if decision?(definition, step)
            later = later(steps, step.id)
            next if later.empty?
            undone = later.select(&.compensate).map(&.id)
            because = undone.empty? ? "" : " (#{undone.join(", ")} would be)"
            Finding.of("runs.compensation", "#{definition.name}/#{step.id}",
              "has no `compensate`, and #{later.first.id} runs after it: when a later step fails, what #{step.id} did is not undone#{because}")
          end
        end

        private def self.decision?(definition : JoobQPro::Workflows::Definition, step : JoobQPro::Workflows::Step) : Bool
          suffix = Azu::Runs.decision_step("")
          step.id.ends_with?(suffix) && !Azu::Runs.gate?(definition.name, step.id.rchop(suffix)).nil?
        end

        # The steps that depend on `id`, directly or not, in definition order.
        private def self.later(steps : Array(JoobQPro::Workflows::Step), id : String) : Array(JoobQPro::Workflows::Step)
          reached = Set{id}
          steps.select do |step|
            next false if step.id == id
            if step.depends_on.any? { |dependency| reached.includes?(dependency) }
              reached << step.id
              true
            else
              false
            end
          end
        end
      {% end %}
      end
    end
  end
end
