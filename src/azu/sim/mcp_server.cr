module Azu
  module Sim
    # The simulator as MCP tools for a coding agent, over stdin and stdout (`bin/app_sim --mcp`):
    #
    # ```text
    # claude mcp add azu-sim -- ./bin/app_sim --mcp
    # ```
    #
    # * `sim_run` runs seeds and answers with the report of `--json`: green, or the first failing seed.
    # * `sim_replay` runs one seed again and answers with its timeline, a page at a time, optionally only some
    #   kinds of event or one task.
    # * `sim_list` names the scenarios, invariants and faults.
    #
    # Universes run inside this process (it is the `-Dazu_sim` build), one call at a time. The transport is
    # MCP's stdio one: a JSON-RPC message per line.
    class MCPServer
      PROTOCOL = "2025-06-18"

      TOOLS = [
        {
          name:        "sim_run",
          title:       "Run simulated universes",
          description: "Runs the app's scenarios in many seeded universes with fault injection and checks its invariants after every step. Answers OK, or the first failing seed with the invariant and the command that replays it.",
          inputSchema: {
            type:       "object",
            properties: {
              seeds:      {type: "integer", minimum: 1, description: "Universes per scenario (default 100)"},
              seed:       {type: "string", description: "First seed, decimal or 0x hex (default: random)"},
              scenario:   {type: "string", description: "Only this scenario (default: all)"},
              faults:     {type: "array", items: {type: "string", enum: Faults::KINDS.keys}, description: "Faults to inject"},
              chaos:      {type: "boolean", description: "Inject every kind of fault"},
              fault_rate: {type: "number", minimum: 0, maximum: 1, description: "Chance of an enabled fault where it can happen (default 0.05)"},
            },
          },
          annotations: {readOnlyHint: true, openWorldHint: false},
        },
        {
          name:        "sim_replay",
          title:       "Replay one universe",
          description: "Runs one seed again (with the faults it was found with) and answers with its report and timeline: every request, SQL statement, job transition and fault, with virtual microseconds and the task it happened in. The same seed gives the same timeline every time.",
          inputSchema: {
            type:       "object",
            required:   ["seed"],
            properties: {
              seed:       {type: "string", description: "The seed, decimal or 0x hex"},
              scenario:   {type: "string", description: "The scenario (needed when there are several)"},
              faults:     {type: "array", items: {type: "string", enum: Faults::KINDS.keys}},
              chaos:      {type: "boolean"},
              fault_rate: {type: "number", minimum: 0, maximum: 1},
              offset:     {type: "integer", description: "First event to return; a negative number counts from the end (default -200: the events that led to the failure)"},
              limit:      {type: "integer", minimum: 1, maximum: 2000, description: "Events to return (default 200)"},
              kinds:      {type: "array", items: {type: "string"}, description: "Only these kinds of event (sql, http.request, job.started, fault, ...)"},
              task:       {type: "integer", description: "Only the events of this task"},
            },
          },
          annotations: {readOnlyHint: true, openWorldHint: false},
        },
        {
          name:        "sim_list",
          title:       "List scenarios, invariants and faults",
          description: "What this simulation binary defines: its scenarios, invariants, and the faults it can inject.",
          inputSchema: {type: "object", properties: {} of String => String},
          annotations: {readOnlyHint: true, openWorldHint: false},
        },
      ]

      private class Problem < Exception
      end

      def initialize(@input : IO = STDIN, @output : IO = STDOUT)
      end

      # Serves until the input ends. Returns the exit code.
      def run : Int32
        ::Log.setup { } # stdout carries the protocol and nothing else
        @input.each_line do |line|
          next if line.blank?
          reply = handle(line)
          next unless reply
          @output.puts reply
          @output.flush
        end
        0
      end

      # One message in; the response, or nil for a notification.
      def handle(line : String) : String?
        message = JSON.parse(line).as_h? || return failure(nil, -32600, "Not a JSON-RPC 2.0 request")
        method = message["method"]?.try(&.as_s?) || return failure(message["id"]?, -32600, "Not a JSON-RPC 2.0 request")
        return unless message.has_key?("id")
        id = message["id"]
        params = message["params"]?.try(&.as_h?) || {} of String => JSON::Any
        case method
        when "initialize"
          success(id) do |json|
            json.object do
              json.field "protocolVersion", PROTOCOL
              json.field "capabilities", {tools: {listChanged: false}}
              json.field "serverInfo", {name: "azu-sim", version: Azu::VERSION}
              json.field "instructions", "Deterministic simulation of this Azu app. Run sim_run after a change; when it reports a seed, call sim_replay with that seed to read the timeline, fix the code, rebuild the binary and replay the same seed until it is OK."
            end
          end
        when "ping"       then success(id) { |json| json.object { } }
        when "tools/list" then success(id) { |json| json.object { json.field "tools", TOOLS } }
        when "tools/call" then call(id, params)
        else                   failure(id, -32601, "Method not found: #{method}")
        end
      rescue JSON::ParseException
        failure(nil, -32700, "Parse error")
      end

      private def call(id : JSON::Any, params : Hash(String, JSON::Any)) : String
        arguments = params["arguments"]?.try(&.as_h?) || {} of String => JSON::Any
        document = case params["name"]?.try(&.as_s?)
                   when "sim_run"    then sim_run(arguments)
                   when "sim_replay" then sim_replay(arguments)
                   when "sim_list"   then sim_list
                   else                   return failure(id, -32602, "Unknown tool: #{params["name"]?}")
                   end
        result(id, document, error: false)
      rescue ex : Problem | Faults::Unknown
        result(id, {error: ex.message}.to_json, error: true)
      end

      private def sim_run(arguments : Hash(String, JSON::Any)) : String
        seeds = arguments["seeds"]?.try(&.as_i?) || 100
        raise Problem.new("seeds must be a positive number") unless seeds > 0
        base = arguments["seed"]?.try { |value| seed(value) } || Sim.real_random_seed
        runner(arguments).explore(scenarios(arguments), seeds, base).to_json
      end

      private def sim_replay(arguments : Hash(String, JSON::Any)) : String
        seed = seed(arguments["seed"]? || raise Problem.new("seed is required"))
        found = scenarios(arguments)
        raise Problem.new("name the scenario: #{found.map(&.name).join(", ")}") if found.size > 1
        runner = runner(arguments)
        result = runner.run(found.first, seed)
        result = runner.verified(found.first, result) unless result.ok?

        events = result.trace.events
        arguments["kinds"]?.try(&.as_a?).try { |kinds| names = kinds.compact_map(&.as_s?); events = events.select { |event| names.includes?(event.kind) } }
        arguments["task"]?.try(&.as_i?).try { |task| events = events.select { |event| event.task == task } }
        limit = (arguments["limit"]?.try(&.as_i?) || 200).clamp(1, 2000)
        offset = arguments["offset"]?.try(&.as_i?) || -limit
        offset = {events.size + offset, 0}.max if offset < 0
        page = events[offset, limit]? || [] of Event

        JSON.build do |json|
          json.object do
            json.field "report" { result.to_json(json) }
            json.field "matching_events", events.size
            json.field "offset", offset
            json.field "events", page
          end
        end
      end

      private def sim_list : String
        {scenarios: Sim.scenarios.map(&.name), invariants: Sim.invariants.map(&.name), eventually: Sim.eventuals.map(&.name), faults: Faults::KINDS}.to_json
      end

      private def runner(arguments : Hash(String, JSON::Any)) : Runner
        rate = arguments["fault_rate"]?.try { |value| value.as_f? || value.as_i?.try(&.to_f) } || 0.05
        kinds = arguments["faults"]?.try(&.as_a?).try(&.compact_map(&.as_s?)) || [] of String
        Runner.new(arguments["chaos"]?.try(&.as_bool?) ? Faults.all(rate) : Faults.new(kinds, rate))
      rescue ex : ArgumentError
        raise Problem.new(ex.message)
      end

      private def scenarios(arguments : Hash(String, JSON::Any)) : Array(Scenario)
        raise Problem.new("this binary defines no scenario") if Sim.scenarios.empty?
        return Sim.scenarios unless name = arguments["scenario"]?.try(&.as_s?)
        found = Sim.scenarios.select { |scenario| scenario.name == name }
        raise Problem.new("no scenario named #{name.inspect}; there are: #{Sim.scenarios.map(&.name).join(", ")}") if found.empty?
        found
      end

      private def seed(value : JSON::Any) : UInt64
        text = value.as_s? || value.as_i64?.try(&.to_s) || ""
        Sim.parse_seed(text) || raise Problem.new("seed must be a number or 0x hex, not #{value.to_json}")
      end

      # A tool result: the document as text, and as structured content for clients that read it.
      private def result(id : JSON::Any, document : String, error : Bool) : String
        success(id) do |json|
          json.object do
            json.field "content", [{type: "text", text: document}]
            json.field "structuredContent" { json.raw document }
            json.field "isError", error
          end
        end
      end

      private def success(id : JSON::Any, & : JSON::Builder ->) : String
        JSON.build do |json|
          json.object do
            json.field "jsonrpc", "2.0"
            json.field "id", id
            json.field "result" { yield json }
          end
        end
      end

      private def failure(id : JSON::Any?, code : Int32, message : String) : String
        {jsonrpc: "2.0", id: id, error: {code: code, message: message}}.to_json
      end
    end
  end
end
