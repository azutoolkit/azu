require "http/server/handler"
require "../exception_page"
require "./box_report"
require "./catalog"
require "./dev_dashboard_component"
require "./error_store"
require "./trace"

module Azu
  module Handler
    # The pages of the dashboard that only show something: one error, one trace, the lists as JSON, the script that draws
    # the flowcharts. `DevDashboard` serves them in development, `Dev::Remote::Server` to whoever was let in to a
    # deployment. Each decides who may ask, in `page_refused?`.
    module DashboardPages
      # Where the dashboard is, `/dev-dashboard`.
      abstract def path : String
      abstract def errors : ErrorStore

      # Whether the request was answered with why it may not read the page.
      private abstract def page_refused?(context : HTTP::Server::Context, json : Bool) : Bool

      # Mermaid (MIT, `dev_dashboard/vendor/`), which draws the Routes tab's pipeline flowchart. Served from here
      # so the dashboard still makes no request outside the app; the browser keeps it for a day.
      MERMAID = {{ read_file("#{__DIR__}/dev_dashboard/vendor/mermaid.min.js") }}

      private def respond_script(context : HTTP::Server::Context, script : String) : Nil
        context.response.content_type = "text/javascript; charset=utf-8"
        context.response.headers["Cache-Control"] = "private, max-age=86400"
        context.response.print(script)
      end

      # One kept error: its exception page (the report as it was recorded), or its report as JSON for `<id>.json` or
      # an `Accept: application/json` client. An id no longer kept answers 404.
      private def render_error(context : HTTP::Server::Context, id : String, remote : Bool = false) : Nil
        json = id.ends_with?(".json") || context.request.headers["Accept"]?.try(&.includes?("application/json")) || false
        return if page_refused?(context, json)

        report = @errors.report(id.rchop(".json"))
        unless report
          return respond_json(context, 404, {error: "This error is no longer kept: the dashboard keeps the latest #{ErrorStore::MAX_REPORTS}"}) if json
          context.response.status_code = 404
          context.response.content_type = "text/html; charset=utf-8"
          context.response.print(ExceptionPage::Missing.new(@path, ErrorStore::MAX_REPORTS).render)
          return
        end

        if json
          context.response.content_type = "application/json"
          context.response.print(report.to_json)
        else
          context.response.content_type = "text/html; charset=utf-8"
          context.response.print(ExceptionPage.new(report, @errors.occurrence(report), remote).render)
        end
      end

      # A trace's own page, or the same as JSON (`<id>.json`).
      private def render_trace(context : HTTP::Server::Context, id : String) : Nil
        json = id.ends_with?(".json")
        return if page_refused?(context, json)

        trace = Dev::TraceStore.instance.find(id.rchop(".json"))
        context.response.status_code = 404 unless trace
        if !json
          context.response.content_type = "text/html; charset=utf-8"
          context.response.print(Components::TracePage.new(trace, @path).render)
        elsif trace
          respond_json(context, 200, trace)
        else
          respond_json(context, 404, {error: "This trace is no longer kept"})
        end
      end

      # The kept traces, newest first, without their operations.
      private def respond_traces(context : HTTP::Server::Context) : Nil
        return if page_refused?(context, json: true)
        respond_json(context, 200, {v: 1, enabled: Dev::Traces.enabled?, traces: Dev::TraceStore.instance.traces.map(&.summary)})
      end

      # Everything known about one box of the architecture map, `?name=services/Orders`. A page for somebody on another
      # machine (*remote*) has no tool.
      private def respond_box(context : HTTP::Server::Context, stores : Dev::BoxReport::Stores, json : Bool, remote : Bool = false) : Nil
        return if page_refused?(context, json)
        name = context.request.query_params["name"]? || ""
        report = Dev::BoxReport.find(name, stores)
        context.response.status_code = 404 unless report
        if !json
          respond_html(context, Components::BoxPage.new(report, name, @path, remote).render)
        elsif report
          respond_json(context, 200, report)
        else
          respond_json(context, 404, {error: "The architecture map has no box of this name"})
        end
      end

      # What the app is made of, as `Dev::Catalog` describes it.
      private def respond_catalog(context : HTTP::Server::Context) : Nil
        return if page_refused?(context, json: true)
        respond_json(context, 200, Dev::Catalog.new)
      end

      private def respond_errors(context : HTTP::Server::Context) : Nil
        return if page_refused?(context, json: true)
        respond_json(context, 200, @errors.groups.map { |group| group_json(group) })
      end

      private def group_json(group : ErrorStore::Group)
        {
          fingerprint: group.fingerprint, class: group.exception_class, message: group.message, location: group.location,
          route: group.route, request: group.request_line, status: group.status, count: group.count,
          first_seen: group.first_seen.to_rfc3339, last_seen: group.last_seen.to_rfc3339, latest_id: group.latest_id,
          url: group.latest_id.try { |id| "#{@path}/errors/#{id}" },
        }
      end

      private def respond_html(context : HTTP::Server::Context, html : String) : Nil
        context.response.content_type = "text/html; charset=utf-8"
        context.response.print(html)
      end

      private def respond_text(context : HTTP::Server::Context, status : Int32, message : String) : Nil
        context.response.status_code = status
        context.response.content_type = "text/plain; charset=utf-8"
        context.response.print(message)
      end

      private def respond_json(context : HTTP::Server::Context, status : Int32, payload) : Nil
        context.response.status_code = status
        context.response.content_type = "application/json"
        context.response.print(payload.to_json)
      end
    end
  end
end
