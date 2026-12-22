require "azu"
require "azu/dev"

module MyApp
  include Azu

  configure do |config|
    config.performance_enabled = true # what PERFORMANCE_MONITORING=true sets
  end
end

monitor = MyApp.config.performance_monitor.not_nil! # the one shared monitor
dashboard = Azu::Handler::DevDashboard.new           # shows monitor.metrics
dashboard.metrics.same?(monitor.metrics)             # => true
