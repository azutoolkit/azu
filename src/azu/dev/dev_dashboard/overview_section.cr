require "./data_provider"

module Azu
  module Components
    module Dashboard
      # "Overview" tab: health strip, the four headline KPIs and the latest
      # failures and slowest endpoints beside the runtime. Every figure comes from DashboardDataProvider; whatever
      # cannot be measured renders the explicit "n/a" state instead of a guess.
      module OverviewSection
        private abstract def provider : DashboardDataProvider
        private abstract def bar(percent : Float64, status : Status) : Nil

        private def render_overview : Nil
          render_setup(provider.monitoring) unless provider.monitoring.recording?
          render_attention
          div class: "azd-grid azd-kpis" do
            render_traffic_kpi
            render_latency_kpi
            render_failures_kpi
            render_queries_kpi
          end
          div class: "azd-overview" do
            div do
              render_failures_card
              render_slowest_endpoints
            end
            div do
              render_runtime_card
              render_cache_summary
              render_components_summary
            end
          end
        end

        MONITORING_COMMAND = "PERFORMANCE_MONITORING=true crystal run src/server.cr"
        MOUNT_SNIPPET      = <<-CRYSTAL
          if monitor = Azu::CONFIG.performance_monitor
            handlers.unshift monitor
          end
          handlers.unshift Azu::Handler::DevDashboard.new
          CRYSTAL
        SHARED_SNIPPET = <<-CRYSTAL
          handlers.unshift monitor # the Azu::Handler::PerformanceMonitor of yours
          handlers.unshift Azu::Handler::DevDashboard.new(metrics: monitor.metrics)
          CRYSTAL

        # Why the request panels are empty, and what fills them.
        private def render_setup(monitoring : Dev::DashboardSnapshot::Monitoring) : Nil
          card "Requests are not recorded", "alert" do
            case monitoring
            when .off?
              paragraph "Request monitoring is off. Start the app with it on:"
              code_block MONITORING_COMMAND, "command"
              paragraph "The monitor must also be in the handler chain, behind the dashboard:"
              code_block MOUNT_SNIPPET, "handler setup"
            when .not_mounted?
              paragraph "Request monitoring is on, but the monitor is not in the handler chain. Put it behind the dashboard:"
              code_block MOUNT_SNIPPET, "handler setup"
            else
              paragraph "The monitor in the handler chain is not the one this dashboard reads. Give the dashboard its metrics:"
              code_block SHARED_SNIPPET, "handler setup"
            end
            paragraph "Errors, queries, routes and configuration are shown either way.", class: "azd-muted"
          end
        end

        private def render_attention : Nil
          insights = provider.insights
          section class: "azd-card azd-attention" do
            render_health_ring
            div class: "azd-attention-body" do
              h3 attention_title(insights.size)
              if insights.empty?
                paragraph provider.measured? ? "No errors, slow responses or query problems in the recorded traffic." : "The score appears with the first recorded request."
              else
                ul class: "azd-insights" do
                  insights.first(5).each { |insight| render_insight(insight) }
                end
              end
            end
          end
        end

        private def attention_title(count : Int32) : String
          return "#{count} #{count == 1 ? "item needs" : "items need"} attention" if count > 0
          provider.measured? ? "All systems nominal" : "Nothing measured yet"
        end

        private def render_health_ring : Nil
          unless provider.measured?
            raw %(<svg class="azd-ring" viewBox="0 0 64 64" role="img" aria-label="Health score not available">) +
                %(<circle class="azd-ring-track" cx="32" cy="32" r="26"/><text x="32" y="37" text-anchor="middle">n/a</text></svg>)
            return
          end

          score = provider.health_score
          status = Status.floor(score.to_f, 90.0, 70.0)
          circumference = 2 * Math::PI * 26
          raw %(<svg class="azd-ring #{status.css}" viewBox="0 0 64 64" role="img" aria-label="Health score #{score} out of 100">) +
              %(<circle class="azd-ring-track" cx="32" cy="32" r="26"/>) +
              %(<circle class="azd-ring-value" cx="32" cy="32" r="26" stroke-dasharray="#{circumference.round(1)}" stroke-dashoffset="#{(circumference * (1 - score / 100.0)).round(1)}"/>) +
              %(<text x="32" y="37" text-anchor="middle">#{score}</text></svg>)
        end

        private def render_insight(insight : DashboardDataProvider::Insight) : Nil
          li class: "azd-insight" do
            badge insight.status, insight.status.severity
            div do
              strong insight.message
              span insight.detail, class: "azd-muted"
            end
            button "View", type: "button", class: "azd-link", data_action: "tab", data_tab: insight.tab, aria_label: "View #{insight.message}"
          end
        end

        private def render_traffic_kpi : Nil
          kpi "Traffic", "logs", opens: {"requests", ""} do
            if provider.measured?
              kpi_value Format.number(provider.requests_last_minute), "req/min", caption: "#{Format.number(provider.stats.total_requests)} recorded"
              sparkline provider.traffic_series, "Requests over time"
            else
              kpi_value nil, caption: "No requests recorded yet"
            end
          end
        end

        private def render_latency_kpi : Nil
          latency = provider.latency
          status = latency.try { |stats| Status.latency(stats.p99) }
          wording = status.try(&.pick("Fast", "Slow", "Spike")) || ""
          slow = provider.requests.any?(&.processing_time.>=(Dev::TraceStore::SLOW_MS))
          kpi("Latency", "tracing", status, wording, opens: {"requests", slow ? "slow" : ""}) do
            if latency
              div class: "azd-kpi-pair" do
                kpi_value(*Format.ms_parts(latency.p50), caption: "p50")
                kpi_value(*Format.ms_parts(latency.p95), caption: "p95")
              end
              paragraph "p99 #{Format.ms(latency.p99)}", class: "azd-kpi-sub"
              sparkline provider.latency_series, "Latency of the newest requests"
            else
              kpi_value nil, caption: "No requests recorded yet"
            end
          end
        end

        # The server's failures apart from the requests it refused, which may well be right.
        private def render_failures_kpi : Nil
          failed = provider.failures
          status = failed[:server] > 0 ? Status::Bad : zero_is_good(failed[:client], Status::Warn)
          opens = {"requests", status.pick("", "4xx", "5xx")}
          kpi "Failed requests", "alert", provider.measured? ? status : nil, status.pick("Clear", "Refused", "Failing"), opens: opens do
            if provider.measured?
              div class: "azd-kpi-pair" do
                kpi_value Format.number(failed[:server]), caption: "5xx, failed"
                kpi_value Format.number(failed[:client]), caption: "4xx, refused"
              end
            else
              kpi_value nil, caption: "No requests recorded yet"
            end
          end
        end

        private def render_queries_kpi : Nil
          db = provider.database_stats
          status = db.n_plus_one > 0 ? Status::Bad : zero_is_good(db.slow, Status::Warn)
          opens = {"database", status.pick("", "slow", "n1")}
          kpi "Queries", "database", db.active ? status : nil, status.pick("Clear", "Slow", "N+1"), opens: opens do
            if db.active
              div class: "azd-kpi-pair" do
                kpi_value db.n_plus_one.to_s, caption: "N+1 patterns"
                kpi_value db.slow.to_s, caption: "slow queries"
              end
              paragraph "#{Format.number(db.queries)} recorded, #{Format.ms(db.avg_ms)} on average", class: "azd-kpi-sub"
            else
              kpi_value nil, caption: "Queries are not recorded"
            end
          end
        end

        private def render_failures_card : Nil
          errors = provider.recent_errors
          open_logs = -> { button "Open logs", type: "button", class: "azd-link", data_action: "tab", data_tab: "logs"; nil }
          card "Latest failures", "alert", provider.measured? ? "#{Format.percent(provider.stats.error_rate)} of all requests" : nil, open_logs do
            if !provider.measured?
              empty_state "n/a", "No requests recorded yet.", "alert"
            elsif errors.empty?
              empty_state "No recent errors", "The newest #{DashboardDataProvider::ERROR_WINDOW} requests all succeeded."
            else
              data_table "Latest failed requests", ["Request", "Result", "Duration", "At"], numbers: ["Duration"] do
                errors.first(6).each { |error| render_error_row(error) }
              end
            end
          end
        end

        private def render_error_row(error : PerformanceMetrics::RequestMetric) : Nil
          tr do
            td do
              div class: "azd-trace-label" do
                verb_chip error.method
                span(class: "azd-mono azd-trunc") { trace_link provider.trace_url(error.request_id), error.path }
              end
            end
            td { badge Status.http(error.status_code), error.status_code.to_s }
            td Format.ms(error.processing_time), class: "azd-num"
            td error.timestamp.to_local.to_s("%H:%M:%S"), class: "azd-mono azd-muted"
          end
        end

        private def render_slowest_endpoints : Nil
          endpoints = provider.endpoint_stats(6)
          return if endpoints.empty?
          slowest = {endpoints.max_of(&.avg), 0.001}.max
          card "Slowest endpoints", "routes", meta: "average time" do
            ul class: "azd-bars azd-trace" do
              endpoints.each do |endpoint|
                li do
                  span class: "azd-bar-label" do
                    span endpoint.name, class: "azd-trunc", title: endpoint.name
                  end
                  bar endpoint.avg * 100.0 / slowest, Status.latency(endpoint.avg)
                  span Format.ms(endpoint.avg), class: "azd-bar-value"
                end
              end
            end
          end
        end

        private def render_cache_summary : Nil
          cache = provider.cache_stats
          card "Cache", "cache" do
            if cache.gets.zero?
              empty_state "n/a", "No cache reads recorded yet.", "cache"
            else
              status = Status.floor(cache.hit_rate, 80.0, 50.0)
              meter cache.hit_rate, status, "Cache hit rate"
              facts do
                fact("Hit rate") { badge status, Format.percent(cache.hit_rate) }
                fact "Operations", Format.number(cache.total)
                fact "Average time", Format.ms(cache.avg_ms)
              end
            end
          end
        end

        private def render_components_summary : Nil
          components = provider.component_stats
          return if components.mounts.zero?
          card "Components", "components" do
            facts do
              fact "Active", components.active.to_s
              fact "Mounts / unmounts", "#{components.mounts} / #{components.unmounts}"
              fact "Refreshes", components.refreshes.to_s
              fact "Average age", "#{components.avg_age.round(1)}s"
            end
          end
        end

        private def render_runtime_card : Nil
          runtime = provider.runtime
          card "Runtime", "config" do
            facts do
              fact "Uptime", Format.uptime(provider.uptime)
              fact "Started", "#{provider.start_time.to_s("%b %-d, %H:%M:%S")} UTC"
              fact("Memory (RSS)") { render_memory }
              fact "GC heap", Format.megabytes(runtime.heap)
              fact "Routes", provider.routes.size.to_s
              fact "Crystal", runtime.crystal
              fact "Environment", runtime.environment
              fact "Process ID", runtime.pid.to_s
            end
            sparkline provider.memory_series, "GC heap samples"
          end
        end

        private def render_memory : Nil
          if provider.memory_leak_suspected?
            badge Status::Warn, "Possible leak"
            text " "
          end
          text provider.rss_bytes.try { |bytes| Format.megabytes(bytes) } || "unavailable on this OS"
        end
      end
    end
  end
end
