require "http/server/handler"
require "./performance_metrics"
require "./performance_reporter"
require "./development_tools"
require "../cache"
require "../handler/csrf"
require "./dev_dashboard_component"
require "./error_store"
require "./local_request"
require "./tasks"
require "./settings"
require "./flags"
require "./sign_in"
require "./example"
require "./mail_preview_page"
require "./panel"
require "./cql_runner"
require "./sql_box"
require "./box_report"

module Azu
  module Handler
    # Development Dashboard HTTP handler for displaying live runtime insights
    # Provides comprehensive metrics for developers during development phase
    #
    # It serves only in the development environment: in any other environment (judged on every request, by the
    # configuration of the app serving it) it hands the request to the next handler as if it were not in the chain, and
    # building one logs a warning (judged by the configuration current at construction, which is the global one
    # unless built inside `Azu.with_config`). There is no opt-in for production. Its SQL editor's path is exempt from
    # CSRF checks in every environment; the exemption is inert while the dashboard passes requests on.
    #
    # Usage:
    # ```
    # MyApp.start [ # a module that includes Azu
    #   Azu::Handler::DevDashboard.new,
    #   # other handlers
    # ] of HTTP::Handler
    # ```
    class DevDashboard
      include HTTP::Handler

      DEFAULT_PATH = "/dev-dashboard"

      getter path : String
      getter metrics : PerformanceMetrics
      getter queries : QueryStore
      getter errors : ErrorStore
      getter jobs : JobStore
      getter log : ::Log

      @start_time : Time

      def initialize(@path = DEFAULT_PATH, metrics : PerformanceMetrics? = nil, @log : ::Log = Azu::CONFIG.log,
                     @queries : QueryStore = QueryStore.instance, @errors : ErrorStore = ErrorStore.instance,
                     @jobs : JobStore = JobStore.instance)
        monitored = metrics || Azu::CONFIG.performance_monitor.try(&.metrics)
        @metrics = monitored || PerformanceMetrics.new
        @start_time = @metrics.start_time
        # Exception pages link to the errors kept here.
        ExceptionPage.dashboard_path = @path
        # Guarded by `run_playground` itself, and sent without a token by dashboard.js. Registered whatever the
        # environment: the handler is built before the app that will serve it is known, and the exemption only matters
        # if the dashboard serves, which `call` allows in development only.
        CSRF.exempt("#{@path}/sql")
        # Guarded by `Dev::LocalRequest`, the same way.
        CSRF.exempt("#{@path}/data")
        CSRF.exempt("#{@path}/cql")
        CSRF.exempt("#{@path}/tasks/run")
        CSRF.exempt("#{@path}/panels/run")
        CSRF.exempt("#{@path}/settings")
        CSRF.exempt("#{@path}/features")
        CSRF.exempt("#{@path}/mailbox/receive")
        CSRF.exempt("#{@path}/mailbox/again")
        if !serving?
          @log.warn { "Handler::DevDashboard was built in the #{Azu.current_config.env.to_s.downcase} environment: it only serves in development and passes every request on" }
        elsif monitored.nil?
          @log.warn { "Handler::DevDashboard has no performance monitor, so its request panels stay empty: set PERFORMANCE_MONITORING=true and mount Azu::CONFIG.performance_monitor, or pass metrics:" }
        end
      end

      def call(context : HTTP::Server::Context)
        return call_next(context) unless serving?

        path = context.request.path
        case path
        when @path                       then render_dashboard(context)
        when "#{@path}/sql"              then run_playground(context)
        when "#{@path}/data"             then browse_data(context)
        when "#{@path}/mermaid.js"       then respond_script(context, MERMAID)
        when "#{@path}/cql"              then run_cql(context)
        when "#{@path}/csrf.json"        then respond_csrf(context)
        when "#{@path}/tasks/run"        then run_task(context)
        when "#{@path}/mail/preview"     then render_mail_preview(context)
        when "#{@path}/mailbox/mail"     then render_inbound_mail(context)
        when "#{@path}/mailbox/receive"  then receive_mail(context)
        when "#{@path}/mailbox/again"    then run_mail_again(context)
        when "#{@path}/panels/run"       then run_panel(context)
        when "#{@path}/settings"         then change_setting(context)
        when "#{@path}/features"         then change_feature(context)
        when "#{@path}/errors.json"      then respond_errors(context)
        when "#{@path}/catalog.json"     then respond_catalog(context)
        when "#{@path}/catalog/box"      then respond_box(context, json: false)
        when "#{@path}/catalog/box.json" then respond_box(context, json: true)
        when "#{@path}/example.json"     then respond_example(context)
        when "#{@path}/traces.json"      then respond_traces(context)
        else
          if id = path.lchop?("#{@path}/errors/")
            render_error(context, id)
          elsif id = path.lchop?("#{@path}/traces/")
            render_trace(context, id)
          elsif id = path.lchop?("#{@path}/tasks/runs/")
            respond_task_run(context, id)
          else
            refusal = Dev::SignIn.apply(context)
            refusal ? respond_json(context, 403, {error: refusal}) : call_next(context)
          end
        end
      rescue ex : Exception
        @log.error(exception: ex) { "Failed to render development dashboard" }
        context.response.status_code = 500
        context.response.content_type = "text/plain"
        context.response.print("Dashboard Error: #{ex.message}")
      end

      # Mermaid (MIT, `dev_dashboard/vendor/`), which draws the Routes tab's pipeline flowchart. Served from here
      # so the dashboard still makes no request outside the app; the browser keeps it for a day.
      MERMAID = {{ read_file("#{__DIR__}/dev_dashboard/vendor/mermaid.min.js") }}

      private def respond_script(context : HTTP::Server::Context, script : String) : Nil
        context.response.content_type = "text/javascript; charset=utf-8"
        context.response.headers["Cache-Control"] = "private, max-age=86400"
        context.response.print(script)
      end

      # The dashboard shows request data, SQL and configuration: development only, whatever the handler list says.
      private def serving? : Bool
        Azu.current_config.env.development?
      end

      # Answers a page asked for under a name that could be another site's (`Dev::LocalRequest.host_refusal`).
      private def page_refused?(context : HTTP::Server::Context, json : Bool) : Bool
        return false unless refusal = Dev::LocalRequest.host_refusal(context.request)
        if json
          respond_json(context, 403, {error: refusal})
        else
          context.response.status_code = 403
          context.response.content_type = "text/plain; charset=utf-8"
          context.response.print(refusal)
        end
        true
      end

      private def render_dashboard(context : HTTP::Server::Context)
        return if page_refused?(context, json: false)

        # Handle clear metrics request
        if context.request.query_params["clear"]? == "true"
          @metrics.clear
          @queries.clear
          @errors.clear
          @jobs.clear
          Dev::MailStore.instance.clear
          Dev::StorageStore.instance.clear
          Dev::MailboxStore.instance.clear
          Dev::TraceStore.instance.clear
          Dev::Seen.instance.clear
          @log.info { "Development dashboard metrics cleared" }
          context.response.status_code = 302
          context.response.headers["Location"] = @path
          return
        end

        # Render dashboard using the component
        dashboard_component = Azu::Components::DevDashboardComponent.new(@metrics, @log, @start_time, @path, @errors, @jobs)
        html_content = dashboard_component.render

        context.response.content_type = "text/html; charset=utf-8"
        context.response.print(html_content)
      end

      # One kept error: its exception page (the report as it was recorded), or its report as JSON for `<id>.json` or
      # an `Accept: application/json` client. An id no longer kept answers 404.
      private def render_error(context : HTTP::Server::Context, id : String) : Nil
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
          context.response.print(ExceptionPage.new(report, @errors.occurrence(report)).render)
        end
      end

      # A preview of `azu/mail`, built anew; `part=body` is its HTML body alone, which the page frames. A preview that
      # raises is answered with the exception page, like an endpoint of the app.
      private def render_mail_preview(context : HTTP::Server::Context) : Nil
        return if page_refused?(context, json: false)
        params = context.request.query_params
        name, part = params["name"]?, params["part"]?
        preview = Instrumentation.mail_previews.try(&.call.find { |candidate| candidate.name == name })
        return respond_text(context, 404, "No mail preview has this name") unless name && preview

        begin
          content = preview.build.call
        rescue ex
          context.response.status_code = 500
          return respond_html(context, ExceptionPage.redacted(context, ex).render)
        end

        if part == "body"
          context.response.headers["Content-Security-Policy"] = Dev::MailPreviewPage::BODY_POLICY
          return respond_html(context, content.html.to_s)
        end
        respond_html(context, Dev::MailPreviewPage.new(@path, name, content, content.html.nil? || part == "text").render)
      end

      # A mail others sent, for a browser on this machine only; `part=body` is its HTML alone, which the page frames.
      private def render_inbound_mail(context : HTTP::Server::Context) : Nil
        if refusal = Dev::LocalRequest.reader_refusal(context.request)
          return respond_text(context, 403, refusal)
        end
        params = context.request.query_params
        id, part = params["id"]?.try(&.to_i64?), params["part"]?
        content = id.try { |key| Instrumentation.inbound_mail_tools.try(&.open.call(key)) }
        return respond_text(context, 404, "No inbound mail has this id") unless id && content

        context.response.headers["Cache-Control"] = "no-store"
        context.response.headers["Referrer-Policy"] = "no-referrer"
        if part == "body"
          context.response.headers["Content-Security-Policy"] = Dev::InboundMailPage::BODY_POLICY
          return respond_html(context, content.html.to_s)
        end
        respond_html(context, Dev::InboundMailPage.new(@path, id, content, content.html.nil? || part == "text").render)
      end

      MAIL_MAX_BODY = 1_000_000

      # Keeps a mail written in the Mailbox tab, and has its mailbox process it.
      private def receive_mail(context : HTTP::Server::Context) : Nil
        return unless input = local_input(context, MAIL_MAX_BODY)
        from, to, subject, text, raw = {"from", "to", "subject", "text", "raw"}.map { |name| input[name]?.try(&.as_s?) || "" }
        draft = Instrumentation::InboundMailDraft.new(from, to, subject, text, raw)
        conduct(context, &.receive.call(draft))
      end

      private def run_mail_again(context : HTTP::Server::Context) : Nil
        return unless input = local_input(context)
        id = input["id"]?.try { |value| value.as_i64? || value.as_s?.try(&.to_i64?) }
        conduct(context) { |tools| id.try { |key| tools.again.call(key) } }
      end

      # Answers with what came of it. What went wrong is for the person who asked: it can be the mail's, and is not logged.
      private def conduct(context : HTTP::Server::Context, & : Instrumentation::InboundMailTools -> Instrumentation::InboundMailRun?) : Nil
        return respond_json(context, 404, {error: "Inbound mail is not loaded: call Azu::Mailbox.bind with your schema"}) unless tools = Instrumentation.inbound_mail_tools
        return respond_json(context, 404, {error: "No inbound mail has this id"}) unless run = yield tools
        respond_json(context, 200, {id: run.id, message: run.message, error: run.error, page: Dev::InboundMailPage.path(@path, run.id)})
      rescue ex : ArgumentError
        respond_json(context, 422, {error: ex.message})
      rescue ex
        respond_json(context, 500, {error: "#{ex.class.name}: #{ex.message}"})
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

      # Everything known about one box of the architecture map, `?name=services/Orders`.
      private def respond_box(context : HTTP::Server::Context, json : Bool) : Nil
        return if page_refused?(context, json)
        name = context.request.query_params["name"]? || ""
        report = Dev::BoxReport.find(name, Dev::BoxReport::Stores.new(@metrics, queries: @queries, errors: @errors, jobs: @jobs))
        context.response.status_code = 404 unless report
        if !json
          respond_html(context, Components::BoxPage.new(report, name, @path).render)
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

      PLAYGROUND_ROW_LIMIT = Dev::SQLBox::ROW_LIMIT
      PLAYGROUND_MAX_BODY  = 10_000_i64

      # The SQL editor (`Dev::SQLBox`): development env, loopback clients and `Host` only, same-origin POST, a single
      # SELECT/WITH/EXPLAIN statement that is always rolled back. The mode `validate` runs nothing.
      private def run_playground(context : HTTP::Server::Context) : Nil
        return unless adapter = database_for(context)
        body = context.request.body.try { |io| IO::Sized.new(io, PLAYGROUND_MAX_BODY).gets_to_end } || ""
        input = JSON.parse(body)
        sql = input["sql"]?.try(&.as_s?) || ""
        mode = input["mode"]?.try(&.as_s?) || "run"
        return respond_json(context, 400, {error: "The mode is #{Dev::SQLBox::MODES.join(", ")}"}) unless Dev::SQLBox::MODES.includes?(mode)

        box = Dev::SQLBox.new(adapter)
        mode == "validate" ? respond_verdict(context, box, sql) : respond_json(context, 200, box.run(sql, mode))
      rescue ex : Dev::SQLBox::Failed
        respond_json(context, 422, ex.problem)
      rescue ex : Dev::SQLBox::Refused
        respond_json(context, 400, ex.problem)
      rescue JSON::ParseException
        respond_json(context, 400, {error: "Invalid JSON body"})
      end

      # A statement that is wrong is a good answer here, so its status is 200 too.
      private def respond_verdict(context : HTTP::Server::Context, box : Dev::SQLBox, sql : String) : Nil
        respond_json(context, 200, box.validate(sql))
      rescue ex : Dev::SQLBox::Refused
        respond_json(context, 200, {valid: false, problem: ex.problem})
      end

      # One page of a table's rows (`Dev::DataBrowser`).
      private def browse_data(context : HTTP::Server::Context) : Nil
        return unless adapter = database_for(context)
        return unless input = local_input(context)
        respond_json(context, 200, Dev::DataBrowser.new(adapter).page(Dev::DataBrowser::Query.from_json(input.to_json)))
      rescue ex : Dev::DataBrowser::Refused
        respond_json(context, 422, {error: ex.message})
      rescue JSON::ParseException
        respond_json(context, 400, {error: "Name a table, and its filters as {column, op, value}"})
      rescue ex
        respond_json(context, 422, {error: Azu.current_config.show_database_params? ? (ex.message || ex.class.name) : QueryAnalysis.safe_error(ex)})
      end

      # The database, or nil after the request was answered with why it may not be read.
      private def database_for(context : HTTP::Server::Context) : DatabaseAdapter?
        adapter = @queries.adapter
        unless adapter && playground_allowed?(context)
          respond_json(context, 404, {error: "SQL playground is not available"})
          return
        end
        unless context.request.method == "POST"
          respond_json(context, 405, {error: "POST required"})
          return
        end
        adapter unless refused?(context)
      end

      # Checks a CQL snippet, or compiles and runs it (`Dev::CQLRunner`).
      private def run_cql(context : HTTP::Server::Context) : Nil
        return unless input = local_input(context)
        code = input["code"]?.try(&.as_s?) || ""
        return respond_json(context, 400, {error: "Write a CQL expression first"}) if code.blank?

        case input["mode"]?.try(&.as_s?)
        when "validate" then return respond_json(context, 200, Dev::CQLRunner.syntax(code))
        when "check"    then return respond_json(context, 200, Dev::CQLRunner.check(code))
        end
        mode = input["mode"]? ? Dev::CQLRunner::Mode.parse?(input["mode"].as_s? || "") : Dev::CQLRunner::Mode::Run
        return respond_json(context, 400, {error: "The mode is run, explain, explain_analyze, check or validate"}) unless mode

        result = Dev::CQLRunner.run(code, commit: input["commit"]?.try(&.as_bool?) || false, mode: mode)
        respond_json(context, 200, result)
      rescue ex : Dev::CQLRunner::Busy
        respond_json(context, 409, {error: ex.message})
      rescue ex : Dev::CQLRunner::Unavailable
        respond_json(context, 404, {error: ex.message})
      end

      private def run_task(context : HTTP::Server::Context) : Nil
        return unless input = local_input(context)
        arguments = input["arguments"]?.try(&.as_a?).try(&.compact_map(&.as_s?)) || [] of String
        respond_json(context, 202, Dev::Tasks.instance.start(input["name"]?.try(&.as_s?) || "", arguments))
      rescue ex : AppTasks::Unknown
        respond_json(context, 404, {error: ex.message})
      rescue ex : AppTasks::Misused
        respond_json(context, 422, {error: ex.message})
      rescue ex : Dev::Tasks::Running
        respond_json(context, 409, {error: ex.message})
      end

      # Shows one setting, or saves another value for it (`Dev::Settings`). Kept by nobody on the way.
      private def change_setting(context : HTTP::Server::Context) : Nil
        context.response.headers["Cache-Control"] = "no-store"
        return unless input = local_input(context)
        settings = Dev::Settings.new
        name = input["name"]?.try(&.as_s?) || ""
        case input["action"]?.try(&.as_s?)
        when "show"     then respond_json(context, 200, {secret: settings.reveal(name)})
        when "save"     then respond_json(context, 200, {message: saved_words(name, settings.save(name, input["secret"]?.try(&.as_s?) || ""))})
        when "generate" then respond_json(context, 200, {message: saved_words(name, settings.generate(name))})
        else                 respond_json(context, 400, {error: "The action is show, save or generate"})
        end
      rescue ex : Dev::Settings::Refused | Env::ParseError
        respond_json(context, 422, {error: ex.message})
      end

      private def saved_words(name : String, file : String) : String
        "#{name} is saved in #{file}. Restart the app to use it (azu dev does that by itself)."
      end

      # What the REST client fills in for the route `?method=&path=`.
      private def respond_example(context : HTTP::Server::Context) : Nil
        return if page_refused?(context, json: true)
        query = context.request.query_params
        example = Dev::Example.for(query["method"]? || "", query["path"]? || "")
        example ? respond_json(context, 200, example) : respond_json(context, 404, {error: "The app has no such route"})
      end

      private def change_feature(context : HTTP::Server::Context) : Nil
        return unless input = local_input(context)
        name = input["name"]?.try(&.as_s?) || ""
        message = case action = input["action"]?.try(&.as_s?) || ""
                  when "create"             then create_feature(name, input)
                  when "on", "off", "reset" then switch_feature(name, action)
                  end
        return respond_json(context, 200, {message: message}) if message
        respond_json(context, 400, {error: "The action is create, on, off or reset"})
      rescue ex : Dev::Flags::Refused
        respond_json(context, 422, {error: ex.message})
      end

      private def create_feature(name : String, input : JSON::Any) : String
        Dev::Flags.new.create(name, default: input["default"]?.try(&.as_bool?) || false,
          percentage: input["percentage"]?.try(&.as_i?), description: input["description"]?.try(&.as_s?))
      end

      private def switch_feature(name : String, action : String) : String
        control = Instrumentation.feature_control
        known = Instrumentation.feature_flags.try(&.call.any? { |flag| flag.name == name })
        raise Dev::Flags::Refused.new("No feature is named #{name.inspect}") unless control && known
        control.switch(name, action == "reset" ? nil : action == "on")
        action == "reset" ? "#{name} follows its definition again" : "#{name} is #{action} for everyone"
      end

      # What a button of an added panel asks for (`Dev::Panel#perform`).
      private def run_panel(context : HTTP::Server::Context) : Nil
        return unless input = local_input(context)
        panel, action, value = {"panel", "action", "value"}.map { |key| input[key]?.try(&.as_s?) || "" }
        respond_json(context, 200, {message: Dev::Panels.instance[panel].build.perform(action, value)})
      rescue ex : Dev::Panel::Refused
        respond_json(context, 422, {error: ex.message})
      end

      private def respond_task_run(context : HTTP::Server::Context, id : String) : Nil
        return if refused?(context)
        if run = Dev::Tasks.instance.run(id)
          respond_json(context, 200, run)
        else
          respond_json(context, 404, {error: "This run is no longer kept"})
        end
      end

      # A CSRF token for the REST client, asked for right before a request: a page opened in between may have replaced
      # the token cookie. Another origin cannot read the answer, nor one that took this app's address (`page_refused?`).
      private def respond_csrf(context : HTTP::Server::Context) : Nil
        return if page_refused?(context, json: true)
        token = CSRF.token(context) if CSRF.in_use?
        context.response.headers["Cache-Control"] = "no-store"
        respond_json(context, 200, {header: CSRF.in_use? ? CSRF.header_name : nil, token: token})
      end

      TOOL_MAX_BODY = 100_000

      # The JSON object a tool posted, or nil after the request was answered with why not.
      private def local_input(context : HTTP::Server::Context, max : Int32 = TOOL_MAX_BODY) : JSON::Any?
        return if refused?(context)
        unless context.request.method == "POST"
          respond_json(context, 405, {error: "POST required"})
          return
        end
        body = context.request.body.try { |io| IO::Sized.new(io, max.to_i64 + 1).gets_to_end } || ""
        if body.bytesize > max
          respond_json(context, 413, {error: "At most #{max} bytes"})
          return
        end
        input = JSON.parse(body)
        return input if input.as_h?
        respond_json(context, 400, {error: "Invalid JSON body"})
        nil
      rescue JSON::ParseException
        respond_json(context, 400, {error: "Invalid JSON body"})
        nil
      end

      private def refused?(context : HTTP::Server::Context) : Bool
        return false unless refusal = Dev::LocalRequest.refusal(context.request)
        respond_json(context, 403, {error: refusal})
        true
      end

      private def playground_allowed?(context : HTTP::Server::Context) : Bool
        return false unless Azu.current_config.database.playground? && serving?
        address = context.request.remote_address
        address.is_a?(Socket::IPAddress) && address.loopback?
      end

      private def respond_json(context : HTTP::Server::Context, status : Int32, payload) : Nil
        context.response.status_code = status
        context.response.content_type = "application/json"
        context.response.print(payload.to_json)
      end
    end
  end
end
