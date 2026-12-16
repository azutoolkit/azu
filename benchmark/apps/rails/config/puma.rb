# Rails' generated config/puma.rb, with the benchmark's environment variable names.
threads_count = ENV.fetch("RAILS_MAX_THREADS", 3)
threads threads_count, threads_count

bind "tcp://#{ENV.fetch("HOST", "127.0.0.1")}:#{ENV.fetch("PORT", 3000)}"

# One process serves unless more are asked for (the generated file: single mode unless WEB_CONCURRENCY is set).
workers ENV["BENCH_WORKERS"].to_i if ENV["BENCH_WORKERS"].to_i > 1
