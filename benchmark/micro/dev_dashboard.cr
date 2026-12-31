# What one page of the dev dashboard costs with every store full, and what that does to the requests served meanwhile.
# A process with one thread serves nothing else while it renders, so the time of a page is the longest a request waits.
# `KEPT=1000` renders with fewer requests, cache and component events kept; `THREAD=1` renders on a thread of its own.
#
#   crystal build --release benchmark/micro/dev_dashboard.cr -o /tmp/dev_dashboard && /tmp/dev_dashboard
require "../../src/azu"
require "../../src/azu/dev/dev"

ENV["CRYSTAL_ENV"] = "development"
Azu::CONFIG.env = Azu::Environment::Development

METRICS = Azu::PerformanceMetrics.new
ROUTES  = 40
# As many as `PerformanceMetrics` keeps of each kind.
KEPT = (ENV["KEPT"]? || 10_000).to_i

def percentile(values : Array(Float64), at : Float64) : Float64
  sorted = values.sort
  sorted[((at * sorted.size).ceil.to_i - 1).clamp(0, sorted.size - 1)]
end

def fill : Nil
  random = Random.new(1)
  KEPT.times do |i|
    route = random.rand(ROUTES)
    METRICS.record_request("App::Resource#{route}::ShowEndpoint", "GET", "/resource#{route}/#{i}?page=#{i % 7}", random.rand * 80,
      1_000_000_i64, 1_010_000_i64, i % 50 == 0 ? 500 : 200, "request-#{i}")
    METRICS.record_cache("key-#{i % 500}", "get", "memory", random.rand, i.even?, 12, 300)
    METRICS.record_component("component-#{i % 300}", "Counter", "refresh", random.rand, 1_i64, 2_i64)
  end
  Azu::QueryStore::MAX_QUERIES.times do |i|
    table = "table#{i % 30}"
    Azu::QueryStore.instance.record_query("SELECT id, name, created_at FROM #{table} WHERE id = $1 AND state = $2 ORDER BY created_at LIMIT 20",
      [] of String, random.rand * 45, 20_i64, nil, "src/models/#{table}.cr:12", nil, "request-#{i // 10}", "Resource#{i % ROUTES}", "GET", "/resource#{i % ROUTES}", 1_u64)
  end
  Azu::ErrorStore::MAX_REPORTS.times do |i|
    raise "failure #{i % 25}"
  rescue error
    Azu::ErrorStore.instance.record(Azu::ExceptionPage::Report.build(error))
  end
  Azu::JobStore::MAX_JOBS.times { |i| Azu::JobStore.instance.record("job-#{i}", "default", i % 9 == 0 ? "failed" : "completed", "SendMail", "request-#{i}", 12.0) }
  store = Azu::Dev::TraceStore.instance
  Azu::Dev::TraceStore::MAX_TRACES.times do |i|
    trace = store.open { |id| Azu::Dev::Trace.new(id, :request, "GET", "/resource#{i}", "Resource", "request-#{i}") }
    100.times { |n| store.push(trace, Azu::Dev::Trace::Span.new(:sql, "SELECT table#{n % 30}", n.to_f, 0.8, "SELECT 1", nil, "SELECT ?", "SELECT ?")) }
    store.close(trace, 100.0 + i * 3)
  end
end

def page : Int32
  Azu::Components::DevDashboardComponent.new(METRICS, Azu::CONFIG.log).render.bytesize
end

# Whether pages are rendered on a thread of their own while requests are measured.
THREAD = ENV["THREAD"]? == "1"

def on_a_thread(&block : ->) : Nil
  done = Channel(Nil).new
  Fiber::ExecutionContext::Isolated.new("page") do
    block.call
  ensure
    done.send nil
  end
  done.receive
end

# Answers the times of small requests, sent one after the other by *clients*, while a page is rendered every *every*.
def requests(seconds : Int32, every : Time::Span?) : Array(Float64)
  server = HTTP::Server.new { |context| context.response.print "ok" }
  address = server.bind_unused_port
  spawn { server.listen }
  stop = false
  if every
    spawn do
      until stop
        sleep every
        break if stop
        THREAD ? on_a_thread { page } : page
      end
    end
  end
  # A process of its own, or the renders would stop the clock of the client too.
  output = `#{Process.executable_path} client #{address.port} #{seconds}`
  stop = true
  server.close
  output.lines.map(&.to_f)
end

if ARGV[0]? == "client"
  port, seconds = ARGV[1].to_i, ARGV[2].to_i
  times = [] of Float64
  done = Channel(Nil).new
  8.times do |n|
    spawn do
      client = HTTP::Client.new("127.0.0.1", port)
      finish = Time.instant + seconds.seconds
      due = Time.instant + n.milliseconds
      # From when a request was due, not from when it was sent: waiting for the one before it counts.
      while due < finish
        wait = due - Time.instant
        sleep wait if wait.positive?
        client.get("/")
        times << (Time.instant - due).total_milliseconds
        due += 8.milliseconds
      end
      done.send nil
    end
  end
  8.times { done.receive }
  times.each { |time| puts time }
  exit
end

{% unless flag?(:release) %}
  STDERR.puts "Build it with --release: these times mean nothing"
{% end %}

fill
3.times { page }
size = 0
renders = Array.new(40) { started = Time.instant; size = page; (Time.instant - started).total_milliseconds }
before = GC.stats.total_bytes
page
puts "page: #{size // 1024} KiB, #{(GC.stats.total_bytes - before) // 1_048_576} MiB allocated"
puts "render: median #{percentile(renders, 0.5).round(1)} ms, slowest #{renders.max.round(1)} ms"
snapshots = Array.new(20) { started = Time.instant; Azu::Dev::DashboardSnapshot.new(METRICS, METRICS.start_time, Azu::CONFIG.log).telemetry(Azu::CONFIG).to_json; (Time.instant - started).total_milliseconds }
puts "JSON snapshot: median #{percentile(snapshots, 0.5).round(1)} ms"
{"no pages" => nil, "a page every 2 s" => 2.seconds, "no pages again" => nil}.each do |label, every|
  times = requests(12, every)
  puts "#{label}: #{times.size} requests, p50 #{percentile(times, 0.5).round(2)} ms, p99 #{percentile(times, 0.99).round(2)} ms, p99.9 #{percentile(times, 0.999).round(2)} ms, slowest #{times.max.round(1)} ms"
end
