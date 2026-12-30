require "../trace"

module Azu
  module Components
    module Dashboard
      # "Requests" tab: the kept requests and jobs, to narrow by how they went. Each opens its waterfall, in the drawer
      # beside the list or, without the script, on a page of its own (`TracePage`).
      module TracesSection
        abstract def path : String

        private def render_traces : Nil
          traces = Dev::Traces.enabled? ? Dev::TraceStore.instance.traces : [] of Dev::Trace
          card "Requests and jobs", "logs", meta: traces.empty? ? nil : "the newest #{Dev::TraceStore::MAX_TRACES}, and slow or failed ones longer" do
            if !Dev::Traces.enabled?
              empty_state "Traces are off", "config.traces.enabled is false. The Logs tab still lists the requests, without what they did.", "logs"
            elsif traces.empty?
              empty_state "No traces recorded yet",
                "Each request the PerformanceMonitor handler sees is kept here with its queries, cache reads, mail and calls.", "logs"
            else
              flag_list "requests", "Which requests to show", traces.size, trace_flag_counts(traces) do
                data_table "Requests and jobs, newest first", ["Request or job", "Result", "Duration", "What it did", "At", ""], numbers: ["Duration"] do
                  traces.each { |trace| render_trace_row(trace) }
                end
              end
            end
          end
        end

        TRACE_FLAGS = {"5xx" => "5xx", "4xx" => "4xx", "slow" => "Slow", "n1" => "N+1", "job" => "Jobs"}

        private def trace_flag_counts(traces : Array(Dev::Trace)) : Hash(String, {String, Int32})
          counts = traces.flat_map { |trace| trace_flags(trace) }.tally
          TRACE_FLAGS.map { |flag, name| {flag, {name, counts.fetch(flag, 0)}} }.to_h
        end

        private def trace_flags(trace : Dev::Trace) : Array(String)
          flags = [] of String
          flags << "#{trace.status.try(&.//(100))}xx" if trace.status
          flags << "slow" if trace.slow?
          flags << "n1" if trace.spans.any?(&.repeated?)
          flags << "job" if trace.kind.job?
          flags
        end

        private def render_trace_row(trace : Dev::Trace) : Nil
          tr class: "azd-trace-row", data_filter: "#{trace.name} #{trace.endpoint} #{trace.request_id} #{trace.error}", data_flags: trace_flags(trace).join(' ') do
            td { trace_label trace.method, trace.kind.job? ? trace.name : trace.path }
            td { trace_result(trace) }
            td Format.ms(trace.duration || 0.0), class: trace.slow? ? "azd-num is-slow" : "azd-num"
            td do
              text trace_summary(trace)
              if trace.spans.any?(&.repeated?)
                text " "
                badge Status::Warn, "N+1"
              end
            end
            td trace.at.to_local.to_s("%H:%M:%S"), class: "azd-mono azd-muted"
            td { a "Open", href: "#{path}/traces/#{trace.id}", class: "azd-link", data_action: "trace", aria_label: "Open the trace of #{trace.name}" }
          end
        end

        private def trace_label(verb : String, name : String) : Nil
          div class: "azd-trace-label" do
            verb_chip verb
            span name, class: "azd-mono azd-trunc", title: name
          end
        end

        private def trace_result(trace : Dev::Trace) : Nil
          if code = trace.status
            badge Status.http(code), code.to_s
          else
            badge trace.failed? ? Status::Bad : Status::Good, trace.failed? ? "failed" : "completed"
          end
        end

        private def trace_summary(trace : Dev::Trace) : String
          return "nothing recorded" if trace.spans.empty?
          trace.totals.map { |source, count, _| "#{count} #{SOURCE_LABELS[source]}" }.join(", ")
        end

        SOURCE_LABELS = {
          Dev::Trace::Source::Sql         => "SQL",
          Dev::Trace::Source::Transaction => "transaction",
          Dev::Trace::Source::Cache       => "cache",
          Dev::Trace::Source::Redis       => "Redis",
          Dev::Trace::Source::Component   => "component",
          Dev::Trace::Source::Mail        => "mail",
          Dev::Trace::Source::Storage     => "storage",
          Dev::Trace::Source::Model       => "model",
          Dev::Trace::Source::Http        => "HTTP",
        }
      end

      # A page of its own for one trace, at `<dashboard>/traces/<id>`: its operations drawn over time.
      class TracePage
        include Markup
        include Widgets
        include TracesSection

        getter path : String

        def initialize(@trace : Dev::Trace?, @path : String)
        end

        def render : String
          @view = IO::Memory.new
          trace = @trace
          raw "<!DOCTYPE html>"
          html lang: "en" do
            head do
              meta charset: "utf-8"
              meta name: "viewport", content: "width=device-width, initial-scale=1"
              meta name: "color-scheme", content: "dark light"
              title trace.try(&.name) || "Trace not kept"
              link rel: "icon", href: "data:,"
              style { raw DevDashboardComponent::STYLES }
            end
            body class: "azd" do
              script { raw DevDashboardComponent::THEME_BOOT }
              raw DevDashboardComponent::ICONS
              header class: "azd-top" do
                a href: "#{@path}#requests", class: "azd-brand" do
                  icon "gem"
                  text "Azu"
                  span "Dev", class: "azd-brand-tag"
                end
              end
              # The dashboard's drawer shows what is in here, without the link back.
              main class: "azd-main azd-trace-page" do
                a "Back to the requests", href: "#{@path}#requests", class: "azd-link azd-trace-back"
                trace ? render_page(trace) : render_missing
              end
            end
          end
          @view.to_s
        end

        private def render_missing : Nil
          card "Trace", "tracing" do
            empty_state "This trace is no longer kept",
              "The dashboard keeps the newest #{Dev::TraceStore::MAX_TRACES}, and the newest #{Dev::TraceStore::MAX_NOTABLE} that were slow or failed.", "tracing"
          end
        end

        private def render_page(trace : Dev::Trace) : Nil
          h1 trace.name, class: "azd-trace-title"
          card trace.kind.job? ? "Job" : "Request", "clock", meta: trace.at.to_local.to_s("%Y-%m-%d %H:%M:%S") do
            render_facts(trace)
          end
          card "Waterfall", "tracing", meta: "#{trace.spans.size} operation#{"s" unless trace.spans.size == 1} in #{Format.ms(trace.duration || 0.0)}" do
            render_waterfall(trace)
          end
          render_related(trace)
          trace.payload.try { |payload| render_payload(payload) }
        end

        private def render_facts(trace : Dev::Trace) : Nil
          facts do
            fact("Result") { trace_result(trace) }
            fact "Duration", Format.ms(trace.duration || 0.0)
            trace.endpoint.try { |endpoint| fact trace.kind.job? ? "Class" : "Endpoint", endpoint }
            fact "Queue", trace.path if trace.kind.job?
            trace.request_id.try { |id| fact "Request id", id }
            trace.error.try { |error| fact "Error", error }
            trace.totals.each do |source, count, elapsed|
              fact SOURCE_LABELS[source], "#{count}, #{Format.ms(elapsed)}"
            end
          end
        end

        private def render_waterfall(trace : Dev::Trace) : Nil
          if trace.spans.empty?
            return empty_state("Nothing recorded",
              "No query, cache read, mail, model call or outgoing request was reported while this ran. " \
              "Work in a fiber the app started itself is only here when it runs in Azu::RequestContext.with.", "tracing")
          end

          render_repeated(trace)
          total = {trace.span_end, 0.001}.max
          ol class: "azd-waterfall" do
            trace.spans.each { |span| li { render_span(span, total) } }
          end
          paragraph "#{Format.number(trace.dropped)} more operations are not shown: a trace keeps #{Dev::Trace::MAX_SPANS}." if trace.dropped > 0
        end

        private def render_repeated(trace : Dev::Trace) : Nil
          repeated = trace.spans.select(&.repeated?)
          return if repeated.empty?
          repeated.group_by(&.pattern).each_value do |spans|
            paragraph class: "azd-trace-warning" do
              badge Status::Warn, "N+1"
              text " #{spans.first.name} ran #{spans.size} times with only its values changing: load the rows in one query."
            end
          end
        end

        private def render_span(operation : Dev::Trace::Span, total : Float64) : Nil
          source = SOURCE_LABELS[operation.source]
          detail = operation.detail
          details do
            summary do
              tag("span", class: "azd-bar-label", style: "padding-left: #{operation.depth.clamp(0, 6) * 14}px") do
                span source, class: "azd-lane-kind"
                span operation.name, class: "azd-trunc", title: operation.name
              end
              tag("span", class: "azd-lane", aria_hidden: "true") do
                left = (operation.start * 100.0 / total).clamp(0.0, 99.5)
                width = (operation.duration * 100.0 / total).clamp(0.0, 100.0 - left)
                tag("span", class: "azd-lane-bar #{span_status(operation).css}", style: "left: #{left.round(2)}%; width: #{width.round(2)}%") { }
              end
              span Format.ms(operation.duration), class: "azd-bar-value"
            end
            div class: "azd-lane-detail" do
              paragraph "Started #{Format.ms(operation.start)} in, took #{Format.ms(operation.duration)}."
              operation.error.try { |error| paragraph error, class: "azd-lane-error" }
              code_block detail, source if detail
            end
          end
        end

        private def span_status(operation : Dev::Trace::Span) : Status
          return Status::Bad if operation.error
          operation.repeated? ? Status::Warn : Status::Idle
        end

        # The jobs a request enqueued, or the request behind a job.
        private def render_related(trace : Dev::Trace) : Nil
          return unless id = trace.request_id
          related = Dev::TraceStore.instance.traces.select { |other| other.request_id == id && other.id != trace.id }.reverse!
          jobs = trace.kind.request? ? JobStore.instance.for_request(id) : [] of JobMetric
          traced = related.compact_map(&.job_id)
          waiting = jobs.reject { |job| traced.includes?(job.id) }
          return if related.empty? && waiting.empty?

          card "Same request", "pipeline", meta: id do
            data_table "What else this request did", ["Request or job", "Result", "Duration", "What it did", "At", ""], numbers: ["Duration"] do
              related.each { |other| render_trace_row(other) }
              waiting.each do |job|
                tr do
                  td { trace_label "JOB", job.job_class || job.queue }
                  td job.state
                  td job.duration_ms.try { |elapsed| Format.ms(elapsed) } || "n/a", class: "azd-num"
                  td "not traced: it did not run in this process, or has not started"
                  td ""
                  td ""
                end
              end
            end
          end
        end

        private def render_payload(payload : Dev::Trace::Payload) : Nil
          card "What was sent", "send", meta: "credentials replaced" do
            code_block payload.headers.map { |name, value| "#{name}: #{value}" }.join('\n'), "headers"
            render_body "request body", payload.request, payload.request_omitted
          end
          card "What was answered", "send", meta: "credentials replaced" do
            render_body "response body", payload.response, payload.response_omitted
          end
        end

        private def render_body(label : String, body : String?, omitted : String?) : Nil
          if body
            code_block body, label
          else
            paragraph omitted ? "The #{label} is not kept: #{omitted}." : "There was no #{label}."
          end
        end
      end
    end

    alias TracePage = Dashboard::TracePage
  end
end
