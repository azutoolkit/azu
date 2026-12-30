require "digest/sha256"
require "file_utils"
require "json"
require "../../azu"
require "./problem"

module Azu
  module Dev
    # Runs a CQL snippet for the dashboard's CQL Runner tab. Crystal has no eval, so each run compiles a small program
    # (the app's models and the snippet), runs it and reads the JSON it leaves: seconds, not milliseconds. The program
    # is a process of its own, so it never sees the app's memory, and a crash in it does not reach the app.
    #
    # The snippet runs in a transaction of the attached schema that is rolled back unless `commit` is given.
    module CQLRunner
      COMPILE_TIMEOUT = 120.seconds
      RUN_TIMEOUT     = 30.seconds
      # Milliseconds as a rule; the first call after a boot reads the compiler from the disk.
      SYNTAX_TIMEOUT = 10.seconds
      MAX_OUTPUT     = 1_000_000

      # Lines of the snippet are reported under this file name.
      SNIPPET = "cql"

      # The half that runs in the child: loaded by the generated program only.
      PROGRAM = File.join(__DIR__, "cql_runner", "program.cr")

      # Variables that connect the app to the process that started it, which the child must not answer to.
      DROPPED_ENV = {"AZU_TELEMETRY_SOCKET" => nil, "AZU_NATIVE_SOCKET" => nil} of String => String?

      # What a run is for: its result, or the database's plan for each statement it sent. The two explain modes run the
      # snippet as well and never commit.
      enum Mode
        Run
        Explain
        ExplainAnalyze
      end

      class Unavailable < Exception
      end

      class Busy < Exception
        def initialize
          super("Another CQL run is still in progress")
        end
      end

      # `config.cql_runner`
      class Settings
        property? enabled : Bool = ENV.fetch("AZU_CQL_RUNNER", "true") == "true"
        # The files that configure CQL and define the schema and the models, relative to the directory the app runs
        # in, in the order they load; a path may end in `*` or `**`. Never the file that starts the server.
        property requires : Array(String) = ["src/initializers/cql_config.cr", "src/db/schema.cr", "src/models/**"]
      end

      # What a run answers. `stage` is where it stopped: "compile", "run" or "done"; `result` is the child's own
      # report (`CQLProgram`), `problem` the compiler's error and its place in the snippet.
      record Outcome, stage : String, error : String?, line : Int32?, result : JSON::Any?, output : String,
        compile_ms : Float64, run_ms : Float64, problem : Problem? = nil do
        include JSON::Serializable
      end

      # What a check answers: nothing was run. `types` is whether the compiler looked at names and types too.
      record Verdict, valid : Bool, types : Bool, problem : Problem?, ms : Float64 do
        include JSON::Serializable
      end

      private record Finished, status : Process::Status?, output : String, error : String, ms : Float64

      @@running = Atomic(Bool).new(false)

      # Why the runner cannot be offered, or nil when it can.
      def self.unavailable(config : Configuration = Azu.current_config) : String?
        settings = config.cql_runner
        return "It is switched off (config.cql_runner.enabled, AZU_CQL_RUNNER)" unless settings.enabled?
        return "No database is attached: call Azu::CQL.attach { AppDB } in an initializer" unless QueryStore.instance.adapter
        return "The crystal compiler is not on the PATH of the app" unless Process.find_executable("crystal")
        return "Azu's source is not on this machine, and each run compiles against it" unless File.exists?(PROGRAM)
        if missing = settings.requires.find { |path| !path.ends_with?('*') && !File.exists?(source(path)) }
          return "#{missing} does not exist in #{Dir.current}: set config.cql_runner.requires to the files that define your schema and models"
        end
        "config.cql_runner.requires is empty" if settings.requires.empty?
      end

      # Raises `Unavailable`, or `Busy` while another run is in progress.
      def self.run(code : String, commit : Bool = false, config : Configuration = Azu.current_config,
                   compile_timeout : Time::Span = COMPILE_TIMEOUT, run_timeout : Time::Span = RUN_TIMEOUT, mode : Mode = Mode::Run) : Outcome
        env = {"AZU_CQL_COMMIT" => (commit && mode.run?).to_s, "AZU_CQL_MODE" => mode.to_s.underscore} of String => String?
        alone(config) { |directory| execute(directory, code, env, config.cql_runner, compile_timeout, run_timeout) }
      end

      # Whether the snippet can be read, which the formatter says without compiling: fast enough to ask while it is
      # written, and also during a run. Nil when there was no answer in time.
      def self.syntax(code : String, config : Configuration = Azu.current_config, timeout : Time::Span = SYNTAX_TIMEOUT) : Verdict?
        unavailable(config).try { |reason| raise Unavailable.new(reason) }
        # It fails for code that is not formatted too, but then without a word on the syntax.
        read = capture("crystal", ["tool", "format", "--check", "--no-color", "-"], timeout, input: code)
        return unless read.status
        found = read.error.match(/syntax error in 'STDIN:(\d+):(\d+)': (.+)/m)
        problem = Problem.at(found[3].strip, code, found[1].to_i, found[2].to_i) if found
        Verdict.new(problem.nil?, false, problem, read.ms)
      end

      # Compiles the program of a run up to its types, and runs nothing. Raises as `run` does.
      def self.check(code : String, config : Configuration = Azu.current_config, timeout : Time::Span = COMPILE_TIMEOUT) : Verdict
        alone(config) do |directory|
          compiled, problem = compile(directory, code, config.cql_runner, ["--no-codegen"], timeout)
          Verdict.new(problem.nil?, true, problem, compiled.ms)
        end
      end

      # One compiler at a time.
      private def self.alone(config : Configuration, &)
        unavailable(config).try { |reason| raise Unavailable.new(reason) }
        raise Busy.new if @@running.swap(true)
        begin
          within_workspace { |directory| yield directory }
        ensure
          @@running.set(false)
        end
      end

      # The program: the app's files, then the snippet with its own line numbers.
      def self.program(code : String, directory : String, requires : Array(String)) : String
        files = [PROGRAM] + requires.select { |path| present?(path) }.map { |path| source(path) }
        String.build do |io|
          files.each { |file| io << "require " << Path[file].relative_to(directory).to_posix.to_s.inspect << '\n' }
          io << "Azu::Dev::CQLProgram.run do\n"
          io << "#<loc:" << SNIPPET.inspect << ",1,1>" << code << '\n'
          io << "#<loc:\"program\",1,1>end\n"
        end
      end

      private def self.execute(directory : String, code : String, env : Hash(String, String?), settings : Settings, compile_timeout : Time::Span, run_timeout : Time::Span) : Outcome
        binary, report = File.join(directory, "snippet"), File.join(directory, "report.json")
        remove(binary, report)
        compiled, problem = compile(directory, code, settings, ["--no-debug", "-o", binary], compile_timeout)
        return Outcome.new("compile", problem.error, problem.line, nil, "", compiled.ms, 0.0, problem) if problem

        ran = capture(binary, [] of String, run_timeout, env.merge({"AZU_CQL_REPORT" => report} of String => String?))
        result = JSON.parse(File.read(report)) if ran.status.try(&.success?) && File.exists?(report)
        return Outcome.new("done", nil, nil, result, ran.output, compiled.ms, ran.ms) if result
        Outcome.new("run", crash(ran, run_timeout), nil, nil, ran.output, compiled.ms, ran.ms)
      ensure
        remove(binary, report) if binary && report
      end

      private def self.compile(directory : String, code : String, settings : Settings, options : Array(String), timeout : Time::Span) : {Finished, Problem?}
        source = File.join(directory, "snippet.cr")
        remove(source)
        File.write(source, program(code, directory, settings.requires), perm: 0o600)
        compiled = capture("crystal", ["build", "--no-color", "--format", "json"] + options + [source], timeout)
        problem = if compiled.status.nil?
                    Problem.new("Compiling took more than #{timeout.total_seconds.to_i} seconds")
                  elsif !compiled.status.try(&.success?)
                    compile_error(compiled.error, code)
                  end
        {compiled, problem}
      ensure
        remove(source) if source
      end

      private def self.crash(ran : Finished, timeout : Time::Span) : String
        return "The snippet ran for more than #{timeout.total_seconds.to_i} seconds and was stopped; nothing was committed" unless ran.status
        ran.error.presence || "The program ended without a result"
      end

      private def self.remove(*files : String) : Nil
        files.each { |file| File.delete?(file) }
      end

      # The compiler's own message and its place in the snippet. Its report lists frames, the innermost last: an error
      # inside a method of a library is about the call in the snippet that led there.
      private def self.compile_error(text : String, code : String) : Problem
        frames = JSON.parse(text).as_a
        message = frames.last["message"].as_s
        frame = frames.reverse.find { |candidate| candidate["file"]?.try(&.as_s?) == SNIPPET }
        line, column = frame.try(&.["line"]?).try(&.as_i?), frame.try(&.["column"]?).try(&.as_i?)
        return Problem.new(message) unless line && column && line > 0 && column > 0
        size = frame.try(&.["size"]?).try(&.as_i?) || 0
        # What is offered goes in the place of what is underlined, so only for the name the message is about.
        suggestion = message.match(/Did you mean '([A-Za-z_][\w:]*[?!]?)'/).try(&.[1]) if frame == frames.last && size > 0
        Problem.at(message, code, line, column, {size, 1}.max, suggestion)
      rescue
        Problem.new(text.presence || "The compiler failed without a message")
      end

      # A directory of the user's own, one per app. It stays the same between runs because the compiler caches its
      # work by path, which makes every run after the first several times faster. The lock keeps two processes of one
      # app apart.
      private def self.within_workspace(&)
        base = ENV["XDG_CACHE_HOME"]?.presence || Path.home.join(".cache").to_s
        directory = File.join(File.expand_path(base), "azu", "cql-runner", Digest::SHA256.hexdigest(Dir.current)[0, 16])
        Dir.mkdir_p(directory, 0o700)
        File.open(File.join(directory, "lock"), "w", perm: 0o600) do |lock|
          begin
            lock.flock_exclusive(blocking: false)
          rescue IO::Error
            raise Busy.new
          end
          yield directory
        end
      end

      private def self.source(path : String) : String
        File.expand_path(path)
      end

      # A glob whose directory is not there would fail the compilation: an app without models yet has none.
      private def self.present?(path : String) : Bool
        !path.ends_with?('*') || Dir.exists?(File.dirname(source(path)))
      end

      # Runs a command and stops it at the timeout (`status` is nil then).
      private def self.capture(command : String, arguments : Array(String), timeout : Time::Span, env : Process::Env = {} of String => String?, input : String? = nil) : Finished
        started = Time.instant
        process = Process.new(command, arguments, env: DROPPED_ENV.merge(env || {} of String => String?),
          input: input ? IO::Memory.new(input) : Process::Redirect::Close,
          output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
        output, error = drain(process.output), drain(process.error)
        ended = ::Channel(Process::Status).new(1)
        spawn(name: "azu-cql-runner") { ended.send(process.wait) }

        status = select
        when finished = ended.receive
          finished
        when timeout(timeout)
          process.terminate(graceful: false) rescue nil
          # A linker the compiler started may still hold the other ends.
          process.output.close
          process.error.close
          nil
        end
        Finished.new(status, output.receive, error.receive, (Time.instant - started).total_milliseconds)
      end

      # Reads a pipe to its end, keeping the first `MAX_OUTPUT` bytes: a child that writes more is not held up.
      private def self.drain(pipe : IO) : ::Channel(String)
        read = ::Channel(String).new(1)
        spawn(name: "azu-cql-runner") do
          kept = IO::Memory.new
          buffer = Bytes.new(8192)
          begin
            while (count = pipe.read(buffer)) > 0
              kept.write(buffer[0, Math.min(count, MAX_OUTPUT - kept.bytesize)])
            end
          rescue IO::Error # closed at the timeout
          end
          read.send(kept.to_s.scrub)
        end
        read
      end
    end
  end
end
