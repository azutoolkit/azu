require "../../spec_helper"
require "file_utils"
require "http/client"

# The request log of a server with several threads.
module LoggerThreadsSpec
  LINE = /127\.0\.0\.1 ⤑ GET Path: (\/\S*) Endpoint: \S+ Status: \d+ Latency: [\d.]+(?:e-\d+)?(?:ms|µs)/

  # Notes which thread it is called on. Its entries are read once the app has stopped.
  class Recorder < Log::Backend
    getter entries = [] of Log::Entry
    getter threads = Set(String).new

    def initialize
      super(Log::DispatchMode::Direct)
      @lock = Mutex.new
    end

    def write(entry : Log::Entry) : Nil
      @lock.synchronize do
        @entries << entry
        @threads << Thread.current.name.to_s
      end
    end
  end

  struct Ok
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      context.response << "ok"
      context
    end
  end

  class Tag
    include HTTP::Handler

    def call(context : HTTP::Server::Context)
      Log.with_context(tag: context.request.path) { call_next(context) }
    end
  end

  # Serves on 4 threads and asks for /ok/<client>/<number>, each client on a connection of its own.
  def self.serve(log : Log, clients : Int32 = 8, requests : Int32 = 25) : Nil
    app = Azu::App.new
    app.config.host = "127.0.0.1"
    app.config.port = 0
    app.config.threads = 4
    app.config.log = log
    app.router.get "/ok/:client/:number", Ok.new
    stopped = ::Channel(Nil).new
    spawn do
      app.start([Tag.new] of HTTP::Handler + app.default_handlers, signals: false, teardown: false)
    ensure
      stopped.close
    end
    wait_until { app.address }.should be_true
    port = app.address.not_nil!.port
    failed = 0
    done = WaitGroup.new(clients)
    clients.times do |client|
      spawn do
        HTTP::Client.new("127.0.0.1", port) do |http|
          requests.times { |number| failed += 1 unless http.get("/ok/#{client}/#{number}").body == "ok" }
        end
      ensure
        done.done
      end
    end
    done.wait
    app.stop(5.seconds)
    stopped.receive?
    failed.should eq(0)
  end

  def self.paths(entries : Array(Log::Entry)) : Array(String)
    entries.compact_map { |entry| entry.message.match(LINE).try(&.[1]) }
  end

  PROGRAM = <<-CR
    require "azu"

    struct Ok
      include Azu::Routable

      def call(context : HTTP::Server::Context)
        exit if context.request.path == "/exit"
        context.response << "ok"
        context
      end
    end

    app = Azu::App.default
    app.config.host = "127.0.0.1"
    app.config.port = 0
    app.config.threads = 4
    app.router.get "/ok/:client/:number", Ok.new
    app.router.get "/exit", Ok.new
    spawn do
      until address = app.address
        sleep 5.milliseconds
      end
      puts "PORT \#{address.port}"
      STDOUT.flush
    end
    app.start
    CR

  # The program built once, for the specs that need a process to end.
  class_getter program : String do
    directory = File.tempname("azu-logger-threads")
    Dir.mkdir_p(directory)
    at_exit { FileUtils.rm_rf(directory) }
    File.write(File.join(directory, "main.cr"), PROGRAM)
    root = Path[__DIR__, "../../.."].expand
    search_path = [root / "src", root / "lib", `crystal env CRYSTAL_PATH`.strip].join(':')
    error = IO::Memory.new
    built = Process.run("crystal", ["build", "--no-color", "-o", File.join(directory, "main"), File.join(directory, "main.cr")],
      env: {"CRYSTAL_PATH" => search_path}, error: error)
    raise "the child program does not build:\n#{error}" unless built.success?
    File.join(directory, "main")
  end

  # Runs the program, asks it for pages until it is gone, and gives the paths it answered and all it wrote.
  # The block ends it, given the process and its port, while the requests are running.
  def self.answered_until(&stop : Process, Int32 ->) : {Array(String), String}
    output = File.tempfile("azu-logger-threads", ".log")
    process = Process.new(program, env: {"CRYSTAL_ENV" => "production"}, output: output, error: output)
    announced = nil
    wait_until(10.seconds) { announced = File.read(output.path)[/^PORT (\d+)$/m, 1]? }.should be_true
    port = announced.not_nil!.to_i
    answered = Array.new(12) { [] of String }
    done = WaitGroup.new(answered.size)
    answered.each_with_index do |paths, client|
      spawn do
        http = HTTP::Client.new("127.0.0.1", port)
        http.read_timeout = 10.seconds
        (0..).each do |number|
          path = "/ok/#{client}/#{number}"
          break unless http.get(path).status_code == 200
          paths << path
        end
      rescue IO::Error
        # the program has ended
      ensure
        done.done
      end
    end
    wait_until(20.seconds) { answered.sum(&.size) > 2000 }.should be_true
    stop.call(process, port)
    done.wait
    spawn do
      sleep 40.seconds # longer than the program waits for its requests
      process.signal(:kill) unless process.terminated?
    end
    process.wait.normal_exit?.should be_true
    {answered.flatten, File.read(output.path)}
  ensure
    output.try(&.delete)
  end

  # Those of requests answered after `Log` has closed, while the program ends, are on STDERR, and say so.
  WHOLE = /\A\S+ +INFO(?: -)? Azu: #{LINE}(?: \(not logged: Channel is closed\))?\z/

  # Where Linux may stop a write: at a page of the file, when the process ends while another of its threads writes.
  PAGE = 4096

  # The lines of *output*. A last write the end of the program cut short is taken out: what another thread wrote behind
  # it is a line of its own. The request of that write got no answer, since its line is written first; `check` would miss
  # the line otherwise.
  def self.lines(output : String) : Array(String)
    start = 0
    output.lines(chomp: false).flat_map do |line|
      from, start = start, start + line.bytesize
      text = line.chomp
      next [text] if !text.includes?("⤑ GET") || text.matches?(WHOLE)
      cut = (from // PAGE + 1) * PAGE - from
      # cut, it lacks its line end
      next [] of String if cut == line.bytesize && text == line
      rest = line.byte_slice?(cut, line.bytesize - cut).try(&.chomp)
      rest && rest.matches?(WHOLE) ? [rest] : [text]
    end
  end

  def self.check(answered : Array(String), output : String) : Nil
    lines = lines(output)
    requests = lines.select(&.includes?("⤑ GET"))
    # nothing around or inside a line that is not its own
    requests.reject(&.matches?(WHOLE)).should be_empty
    lines.select(&.includes?("Unhandled exception")).should be_empty
    logged = requests.compact_map(&.match(LINE).try(&.[1])).tally
    answered.reject { |path| logged[path]? == 1 }.should be_empty
    logged.select { |_, times| times > 1 }.should be_empty
  end
end

{% unless flag?(:preview_mt) || flag?(:without_mt) %}
  describe Azu::Handler::Logger do
    describe "with several threads" do
      it "never makes the thread that serves a request hand the line to the backend" do
        backend = LoggerThreadsSpec::Recorder.new
        LoggerThreadsSpec.serve(Log.new("spec", backend, :info))
        LoggerThreadsSpec.paths(backend.entries).size.should eq(200)
        # those of the server are called azu-http-<n>
        backend.threads.select(&.starts_with?("azu-http")).should be_empty
      end

      it "writes each request once, before the app has stopped, and those of a connection in order" do
        backend = LoggerThreadsSpec::Recorder.new
        LoggerThreadsSpec.serve(Log.new("spec", backend, :info), clients: 6, requests: 40)
        paths = LoggerThreadsSpec.paths(backend.entries)
        6.times do |client|
          paths.select(&.starts_with?("/ok/#{client}/")).should eq(Array.new(40) { |number| "/ok/#{client}/#{number}" })
        end
        paths.size.should eq(240)
      end

      it "keeps the level, the source and the context of the request" do
        backend = LoggerThreadsSpec::Recorder.new
        LoggerThreadsSpec.serve(Log.new("quiet", backend, :warn), clients: 2, requests: 2)
        # the app itself warns when it runs in a container
        backend.entries.select(&.message.includes?("⤑ ")).should be_empty

        LoggerThreadsSpec.serve(Log.new("loud", backend, :info), clients: 4, requests: 5)
        entries = backend.entries.select(&.message.matches?(LoggerThreadsSpec::LINE))
        entries.size.should eq(20)
        entries.each do |entry|
          entry.source.should eq("loud")
          entry.severity.should eq(Log::Severity::Info)
          entry.message.should contain("Path: #{entry.context[:tag]} ")
        end
      end

      it "does not mix the colors of lines written at the same time" do
        enabled = Colorize.enabled?
        Colorize.enabled = true
        backend = LoggerThreadsSpec::Recorder.new
        LoggerThreadsSpec.serve(Log.new("spec", backend, :info), clients: 8, requests: 200)
        lines = backend.entries.select(&.message.includes?("⤑ ")).reject(&.message.includes?("Server started"))
        lines.size.should eq(1600)
        wrong = lines.reject(&.message.matches?(/\A\e\[32;4m127\.0\.0\.1\e\[39;24m ⤑ \e\[33mGET\e\[39m Path: \e\[94m\/\S+\e\[39m Endpoint: \e\[35m\S+\e\[39m Status: \e\[32m200\e\[39m Latency: \e\[32m[\d.]+(?:ms|µs)\e\[39m\z/))
        wrong.map(&.message).should be_empty
      ensure
        Colorize.enabled = enabled unless enabled.nil?
      end

      it "takes only a write that the end of the program cut at a page for a cut one" do
        line = ->(number : Int32) { "2026-12-30T19:24:53Z INFO Azu: 127.0.0.1 ⤑ GET Path: /ok/1/#{number} Endpoint: unknown Status: 200 Latency: 38.5µs (not logged: Channel is closed)" }
        before = "x" * (LoggerThreadsSpec::PAGE - 101) + "\n"
        cut = line.call(1).byte_slice(0, 100)
        LoggerThreadsSpec.lines(before + cut).should eq([before.chomp])
        LoggerThreadsSpec.lines(before + cut + line.call(2) + "\n").last.should eq(line.call(2))
        # anywhere else, or with something in it that is no line, it is an error
        ["y" + before + cut, before + cut + "stray\n", before + line.call(1).byte_slice(0, 99) + "\n"].each do |output|
          LoggerThreadsSpec.lines(output).count { |text| text.includes?("⤑ GET") && !text.matches?(LoggerThreadsSpec::WHOLE) }.should eq(1)
        end
        expect_raises(Spec::AssertionFailed) { LoggerThreadsSpec.check(["/ok/1/1"], before + cut) }
      end

      it "loses and mixes no line when the server is told to stop under load" do
        next pending!("crystal is not installed") unless Process.find_executable("crystal")
        answered, output = LoggerThreadsSpec.answered_until { |process, _| process.terminate }
        LoggerThreadsSpec.check(answered, output)
      end

      it "loses and mixes no line when a request ends the program" do
        next pending!("crystal is not installed") unless Process.find_executable("crystal")
        answered, output = LoggerThreadsSpec.answered_until do |_, port|
          HTTP::Client.get("http://127.0.0.1:#{port}/exit") rescue nil
        end
        LoggerThreadsSpec.check(answered, output)
      end
    end
  end
{% end %}
