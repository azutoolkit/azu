require "../box_report"
require "./document"
require "./traces_section"

module Azu
  module Components
    module Dashboard
      # A page of its own for one box of the architecture map, at `<dashboard>/catalog/box?name=services/Orders`: what
      # `Dev::BoxReport` says of it. The map's drawer shows the same.
      class BoxPage
        include Markup
        include Widgets
        include TracesSection
        include Document

        getter path : String

        def self.path(dashboard : String, box : String) : String
          "#{dashboard}/catalog/box?#{URI::Params.encode({name: box})}"
        end

        # *name* is what was asked for, *report* nil when there is no such box. A page for somebody on another machine
        # (*remote*) has no tool.
        def initialize(@report : Dev::BoxReport?, @name : String, @path : String, @remote : Bool = false)
        end

        def render : String
          report = @report
          document(report.try(&.name) || "No such box", "azd-box-page", {"catalog", "Back to the map"}) do
            report ? render_report(report) : render_missing
          end
        end

        private def render_missing : Nil
          empty_state "The map has no box of this name",
            "It was #{@name.empty? ? "not named" : @name}. What the app was only seen using is forgotten when it restarts, or when the metrics are cleared.", "pipeline"
        end

        private def render_report(report : Dev::BoxReport) : Nil
          render_head(report)
          render_findings(report)
          render_numbers(report)
          render_neighbours(report)
          render_routes(report) unless report.routes.empty?
          report.table.try { |table| render_table(table, report) }
          render_models(report) unless report.models.empty?
          render_facts(report) unless report.facts.empty?
          render_previews(report) unless report.previews.empty? || @remote
          render_operations(report) unless report.operations.empty?
          render_failures(report) unless report.failures.empty?
          render_traces(report)
          paragraph "Numbers are of this process since it started, or since the metrics were cleared, and of what the dashboard still keeps. " \
                    "They say how the app does #{@remote ? "in this one instance" : "here, not in production"}.", class: "azd-canvas-legend"
        end

        private def part(title : String, meta : String? = nil, &block : ->) : Nil
          section class: "azd-box-part" do
            h3 do
              text title
              span meta, class: "azd-count" if meta
            end
            block.call
          end
        end

        private def render_head(report : Dev::BoxReport) : Nil
          div class: "azd-box-title", data_kind: report.section do
            span(class: "azd-map-icon") { icon CatalogSection::MAP_ICONS[report.section]? || "panel" }
            div do
              span report.section.rchop('s'), class: "azd-lane-kind"
              h2 report.name, tabindex: "-1"
            end
          end
          div class: "azd-map-buttons" do
            if report.table
              button "Show in the diagram", type: "button", class: "azd-btn", data_action: "catalog-table", data_table: report.name
              button "Browse the rows", type: "button", class: "azd-btn", data_action: "browse-table", data_table: report.name if !@remote && QueryStore.instance.playground_available?
            end
            button "Copy as Markdown", type: "button", class: "azd-btn", data_action: "copy", data_copy: report.to_markdown, aria_label: "Copy the report as Markdown"
          end
        end

        LEVELS = {Dev::BoxReport::Level::Bad => {Status::Bad, "Failing"}, Dev::BoxReport::Level::Warn => {Status::Warn, "Check"}, Dev::BoxReport::Level::Info => {Status::Idle, "Note"}}

        private def render_findings(report : Dev::BoxReport) : Nil
          part "Needs attention", report.findings.empty? ? nil : report.findings.size.to_s do
            if report.findings.empty?
              paragraph checked(report), class: "azd-muted"
            else
              ul class: "azd-findings" do
                report.findings.each do |finding|
                  status, word = LEVELS[finding.level]
                  li do
                    badge status, word
                    span finding.text
                    finding.link.try { |link| evidence(link) }
                  end
                end
              end
            end
          end
        end

        private def evidence(link : String) : Nil
          if link.starts_with?('#')
            a "Look", href: "#{path}#{link}", class: "azd-link"
          else
            a "Look", href: "#{path}/#{link}", class: "azd-link", data_action: link.starts_with?("traces/") ? "trace" : nil
          end
        end

        CHECKS = {
          "services" => "failed and slow requests, errors, repeated and slow statements, and access rules",
          "tables"   => "failed, slow and repeated statements, the primary key, and foreign keys without an index",
        }

        private def checked(report : Dev::BoxReport) : String
          return "Nothing is counted for a #{report.section.rchop('s')}." unless numbers = report.numbers
          checks = CHECKS[report.section]? || "failures, and calls above #{Dev::BoxReport::SLOW_MS.to_i} ms"
          "Nothing found#{" yet: it was not used since the app started" if numbers.calls.zero?}. Looked at: #{checks}."
        end

        private def render_numbers(report : Dev::BoxReport) : Nil
          return unless counted = report.counted
          part "Numbers", counted do
            if numbers = report.numbers
              numbers.calls.zero? ? paragraph("None since the app started.", class: "azd-muted") : number_tiles(numbers)
            else
              paragraph "Not recorded: the app runs without the performance monitor (PERFORMANCE_MONITORING=true).", class: "azd-muted"
            end
          end
        end

        private def number_tiles(numbers : Dev::BoxReport::Numbers) : Nil
          div class: "azd-box-numbers" do
            number "Calls", Format.number(numbers.calls)
            number "Failed", numbers.failed.zero? ? "0" : "#{Format.number(numbers.failed)} (#{Format.percent(numbers.failure_rate)})", numbers.failed.zero? ? Status::Good : Status::Bad
            number "Refused", Format.number(numbers.refused) if numbers.refused > 0
            {"p50" => numbers.p50, "p95" => numbers.p95, "p99" => numbers.p99}.each { |name, time| duration name, time }
            duration "Slowest", numbers.slowest unless numbers.p95
          end
          paragraph "Percentiles are shown from #{Dev::BoxReport::ENOUGH} calls on.", class: "azd-canvas-legend" unless numbers.p95
        end

        private def duration(name : String, time : Float64?) : Nil
          number name, Format.ms(time), time >= Dev::BoxReport::SLOW_MS ? Status::Warn : Status::Idle if time
        end

        private def number(name : String, value : String, status : Status = Status::Idle) : Nil
          div class: "azd-box-number #{status.css}" do
            span name
            strong value
          end
        end

        private def render_neighbours(report : Dev::BoxReport) : Nil
          reached = report.used_by.size + report.reaches.size
          part "What a change reaches", reached.to_s do
            if report.used_by.empty?
              paragraph "Nothing is known to use it. What was not called since the app started is not known.", class: "azd-muted"
            else
              h4 "Directly"
              box_links report.used_by
            end
            unless report.reaches.empty?
              h4 "Through others"
              box_links report.reaches
            end
          end
          return if report.uses.empty?
          part("What it uses", report.uses.size.to_s) { box_links report.uses }
        end

        private def box_links(links : Array(Dev::BoxReport::Link)) : Nil
          ul class: "azd-box-list" do
            links.each do |link|
              li do
                box_link link.name
                about = [link.through.try { |box| "through #{box.partition('/')[2]}" }, link.note, link.seen ? "seen" : "declared"].compact
                small about.join(", ")
              end
            end
          end
        end

        private def box_link(name : String) : Nil
          section, _, title = name.partition('/')
          a href: BoxPage.path(path, name), class: "azd-map-link", data_action: "box-open", data_box: name do
            span section.rchop('s'), class: "azd-lane-kind"
            code title
          end
        end

        # ---------- a service ----------

        private def render_routes(report : Dev::BoxReport) : Nil
          part "Endpoints", report.routes.size.to_s do
            div(class: "azd-box-routes") { report.routes.each { |route| render_route(route) } }
          end
        end

        private def render_route(route : Dev::BoxReport::Route) : Nil
          endpoint = route.endpoint
          details class: "azd-entry", data_fold: endpoint.id do
            summary do
              verb_chip endpoint.method
              code class: "azd-path" { render_path(endpoint.path) }
              span route_state(route), class: "azd-handler"
            end
            div class: "azd-entry-body" do
              endpoint.summary.try { |summary| paragraph summary }
              facts { route_facts(route) }
              render_fields(endpoint) unless endpoint.fields.empty?
              if !@remote && Widgets::VERBS.includes?(endpoint.method)
                button "Try it in the REST client", type: "button", class: "azd-btn", data_action: "rest-try", data_verb: endpoint.method, data_path: endpoint.path
              end
            end
          end
        end

        private def route_state(route : Dev::BoxReport::Route) : String
          return route.endpoint.access unless numbers = route.numbers
          return "not called yet" if numbers.calls.zero?
          time = numbers.p95.try { |value| "p95 #{Format.ms(value)}" } || "up to #{Format.ms(numbers.slowest || 0.0)}"
          ["#{Format.number(numbers.calls)} call#{"s" unless numbers.calls == 1}", ("#{numbers.failed} failed" if numbers.failed > 0), time].compact.join(", ")
        end

        private def route_facts(route : Dev::BoxReport::Route) : Nil
          endpoint = route.endpoint
          fact("Handler") { code endpoint.handler }
          route.source.try { |source| fact("Code") { place source, route.editor_url } }
          fact "Who may call it", endpoint.access
          fact "Answers", endpoint.response || "not described: its response is not JSON::Serializable" unless endpoint.method == "WS"
          endpoint.tool.try { |tool| fact "Tool for agents", tool }
          uses = route.uses
          fact "Seen using", uses ? uses.empty? ? "nothing" : uses.map(&.sub("s/", " ")).join(", ") : "not called yet"
        end

        # A line of the code, as a link when the app knows the editor.
        private def place(source : String, url : String?) : Nil
          url ? a(source, href: url, class: "azd-link azd-mono", title: "Open in your editor") : code(source)
        end

        private def render_fields(endpoint : Dev::Catalog::Endpoint) : Nil
          data_table "Fields of #{endpoint.id}", ["Field", "Type", "Required", "Rules"] do
            endpoint.fields.each do |field|
              tr do
                td field.name, class: "azd-mono"
                td field.type, class: "azd-mono"
                td field.required ? "yes" : ""
                td field.rules || "", class: "azd-mono azd-wrap"
              end
            end
          end
        end

        # ---------- a table ----------

        private def render_table(table : DatabaseAdapter::Table, report : Dev::BoxReport) : Nil
          part "Columns", table.columns.size.to_s do
            data_table "Columns of #{table.name}", ["Column", "Type", "Null", "Key"] do
              table.columns.each do |column|
                tr do
                  td column.name, class: "azd-mono"
                  td column.type, class: "azd-mono"
                  td column.null ? "yes" : ""
                  td column_key(table, column), class: "azd-mono azd-wrap"
                end
              end
            end
            facts do
              table.indexes.each { |index| fact(index.unique ? "Unique index" : "Index") { code index.columns.join(", ") } }
              report.referrers.each { |key| fact("Referred to by") { code "#{key.table}.#{key.columns.join(", ")}" } }
            end
          end
        end

        private def column_key(table : DatabaseAdapter::Table, column : DatabaseAdapter::Column) : String
          marks = [] of String
          marks << "primary" if column.primary
          marks << "unique" if column.unique && !column.primary
          table.references.each do |key|
            key.columns.index(column.name).try { |index| marks << "refers to #{key.table}.#{key.references[index]?}" }
          end
          marks.join(", ")
        end

        private def render_models(report : Dev::BoxReport) : Nil
          part "Models", report.models.size.to_s do
            facts do
              report.models.each do |model|
                fact("Class") { code model.name }
                fact "Scopes", model.scopes.join(", ") unless model.scopes.empty?
                model.relations.each { |relation| fact(relation.kind) { code [relation.name, relation.model].compact.join(": ") } }
              end
            end
          end
        end

        # ---------- all kinds ----------

        private def render_facts(report : Dev::BoxReport) : Nil
          part "Details" do
            facts { report.facts.each { |name, value| fact name.capitalize, value } }
          end
        end

        private def render_previews(report : Dev::BoxReport) : Nil
          part "Previews", report.previews.size.to_s do
            ul class: "azd-box-list" do
              report.previews.each { |name| li { a name, href: Dev::MailPreviewPage.path(path, name), class: "azd-link azd-mono" } }
            end
          end
        end

        OPERATIONS = {"hosts" => "Requests it got", "stores" => "Commands"}

        private def render_operations(report : Dev::BoxReport) : Nil
          part OPERATIONS[report.section]? || "Statements", "the costliest first" do
            report.operations.each { |operation| render_operation(operation) }
            paragraph "#{report.more_operations} more are not shown.", class: "azd-muted" if report.more_operations > 0
          end
        end

        private def render_operation(operation : Dev::BoxReport::Operation) : Nil
          div class: "azd-box-operation" do
            div do
              badge Status::Bad, "#{operation.failed} failed" if operation.failed > 0
              badge Status::Idle, "writes" if operation.writes
              span "#{Format.number(operation.count)} time#{"s" unless operation.count == 1}, #{Format.ms(operation.total)} in all, up to #{Format.ms(operation.slowest)}", class: "azd-muted"
            end
            code operation.text, class: "azd-wrap"
            operation.callers.each do |caller|
              frame = ExceptionPage::Frame.parse(caller)
              div(class: "azd-box-caller") { place frame.location, frame.editor_url }
            end
          end
        end

        private def render_failures(report : Dev::BoxReport) : Nil
          part "Errors", report.failures.size.to_s do
            data_table "Errors of #{report.name}", ["Exception", "Where", "Seen", ""], numbers: ["Seen"] do
              report.failures.each do |failure|
                tr do
                  td do
                    div class: "azd-err" do
                      span failure.exception, class: "azd-err-class"
                      span failure.message, class: "azd-err-msg", title: failure.message
                    end
                  end
                  td failure.location || "n/a", class: "azd-mono azd-wrap"
                  td Format.number(failure.count), class: "azd-num"
                  td { failure.link.try { |link| a "Open", href: "#{path}/#{link}", class: "azd-link", aria_label: "Open the exception page of #{failure.exception}" } }
                end
              end
            end
          end
        end

        private def render_traces(report : Dev::BoxReport) : Nil
          part "Recent requests and jobs", report.traces.empty? ? nil : "the newest, then the slowest" do
            if !Dev::Traces.enabled?
              paragraph "Traces are off: config.traces.enabled is false.", class: "azd-muted"
            elsif report.traces.empty?
              paragraph "None of the kept ones used it.", class: "azd-muted"
            else
              data_table "Requests and jobs of #{report.name}", ["Request or job", "Result", "Duration", "What it did", "At", ""], numbers: ["Duration"] do
                report.traces.each { |trace| render_trace_row(trace) }
              end
            end
          end
        end
      end
    end

    alias BoxPage = Dashboard::BoxPage
  end
end
