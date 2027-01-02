require "http/server"
require "http/server/handlers/compress_handler"
require "../dashboard_pages"
require "./content_policy"
require "./dpop_proof"
require "./sessions"
require "./changes"

module Azu
  module Dev
    module Remote
      # Answers on the private listener: who may look (`Grant`), whether they said they started (`Session`), and only the
      # pages on `#show`'s list, which show and never change. Anything else is a 404. Only a session in edit mode reaches
      # `Changes`, and there nothing happens before a person signed it.
      #
      #     GET    /.well-known/azu-dashboard   which deployment and instance this is; for everyone who reaches the listener
      #     POST   /session                     starts a session
      #     DELETE /session                     ends it
      #     GET    /dev-dashboard...            the dashboard
      #     POST   /dev-dashboard/changes       asks for a change, and answers the document to sign
      #     GET    /dev-dashboard/changes/<id>  how it goes; DELETE takes it back
      #     POST   /dev-dashboard/changes/<id>/signature   makes it; the body is the signature
      #     POST   /revocations                 takes an approval back; the body is what an approver signed
      class Server
        include HTTP::Handler
        include Handler::DashboardPages

        WELL_KNOWN = "/.well-known/azu-dashboard"
        MAX_TOKEN  = 8192
        MAX_CHANGE = 64 * 1024
        # Refused proofs and approvals name this scheme.
        CHALLENGE = %(DPoP realm="azu-dashboard", error="%s", algs="EdDSA")

        getter path : String = Handler::DevDashboard::DEFAULT_PATH
        getter errors : ErrorStore = ErrorStore.instance
        getter sessions : Sessions
        getter changes : Changes
        # This process: a proof is signed for one instance, so another one refuses it.
        getter instance : String

        # The listener stopped; a connection that is still open gets nothing more.
        property? closed : Bool = false

        @drawing = Mutex.new

        def initialize(@app : App)
          @config = @app.config
          @settings = @config.remote_dashboard
          @instance = "#{System.hostname.gsub(/[^A-Za-z0-9-]/, "-")[0, 40]}-#{Random::Secure.hex(4)}"
          @sessions = Sessions.new(@config)
          @approvals = @settings.approvals || raise ArgumentError.new("Nobody decides who may look (config.remote_dashboard.signed)")
          @proofs = Proofs.new("#{@settings.url}/#{@instance}")
          @changes = Changes.new(@app, @instance, @config.env.to_s.downcase, @approvals, @sessions)
        end

        def call(context : HTTP::Server::Context) : Nil
          headers = context.response.headers
          headers["Cache-Control"] = "no-store"
          headers["X-Content-Type-Options"] = "nosniff"
          headers["Referrer-Policy"] = "no-referrer"
          headers["Content-Security-Policy"] = ContentPolicy::HEADER
          return refuse(context, 404, "off", "The remote dashboard is off") if closed? || !@settings.enabled?
          return introduce(context) if context.request.path == WELL_KNOWN && context.request.method == "GET"
          return take_back(context) if context.request.path == "/revocations" && context.request.method == "POST"

          if grant = granted(context)
            Azu.with_scope(@app, @config) { route(context, grant) }
          end
        rescue ex
          LOG.error(exception: ex) { "The remote dashboard failed to answer" }
          # the message may have a value of the app's
          refuse(context, 500, "failed", "The dashboard could not be drawn; the app's log says why")
        end

        def forget : Nil
          @approvals.forget
        end

        private def introduce(context : HTTP::Server::Context) : Nil
          respond_json(context, 200, {v: @approvals.version, url: @settings.url, app: @settings.app_name, instance: @instance, path: @path,
                                      time: Clock.now.to_unix, approval: @approvals.kind, hints: @approvals.hints, edit: @settings.edit})
        end

        # The signature says who it is from, so no token is needed.
        private def take_back(context : HTTP::Server::Context) : Nil
          text = body(context, MAX_TOKEN)
          unless who = @approvals.revoke(text)
            return refuse(context, 403, "not_revoked", "This is not signed by somebody who may approve for #{@settings.url}")
          end
          Azu.with_scope(@app, @config) { @sessions.recheck { |grant| still?(grant) } }
          LOG.warn { "An approval of the remote dashboard was taken back by #{who}" }
          context.response.status_code = 204
        end

        private def still?(grant : Grant) : Bool
          !@approvals.grant(grant.token).nil?
        rescue Unavailable
          false
        end

        # The approval the request comes with, or nil after it was refused.
        private def granted(context : HTTP::Server::Context) : Grant?
          token = context.request.headers["Authorization"]?.try(&.lchop?("DPoP "))
          return unauthorized(context, "invalid_token") unless token && 0 < token.bytesize <= MAX_TOKEN

          # first what costs nothing: an OAuth server is not asked for whoever can reach this port
          proof = @proofs.read(context.request, token)
          grant = @approvals.grant(token)
          unless grant && grant.observe?
            @sessions.revoke(token)
            return unauthorized(context, "invalid_token")
          end
          @proofs.use(proof, grant.jkt)
          grant
        rescue ex : Proofs::Refused
          LOG.info { "A proof was refused: #{ex.message}" }
          unauthorized(context, "invalid_dpop_proof")
        rescue ex : Unavailable
          LOG.warn { ex.message }
          refuse(context, 503, "approval_unavailable", "Whether this approval still stands could not be found out")
        end

        private def unauthorized(context : HTTP::Server::Context, code : String) : Nil
          context.response.headers["WWW-Authenticate"] = CHALLENGE % code
          refuse(context, 401, code, "This needs an approval for #{@settings.url}, and a proof for this instance")
        end

        private def refuse(context : HTTP::Server::Context, status : Int32, code : String, message : String) : Nil
          respond_json(context, status, {error: code, message: message})
        end

        private def route(context : HTTP::Server::Context, grant : Grant) : Nil
          if context.request.path == "/session"
            return case context.request.method
            when "POST"   then start(context, grant)
            when "DELETE" then finish(context, grant)
            else               refuse(context, 405, "method", "POST or DELETE")
            end
          end
          change = context.request.path.lchop?("#{@path}/changes")
          return refuse(context, 404, "not_found", "The remote dashboard has no such page") unless change || context.request.method == "GET" && listed?(context.request.path)
          return refuse(context, 409, "no_session", "Start a session first: POST /session") unless session = @sessions.find(grant)
          return edit(context, session, change) if change

          session.seen = Clock.instant
          # one page at a time, whoever asks
          drawn(context) { @drawing.synchronize { show(context, session) } }
        end

        private def edit(context : HTTP::Server::Context, session : Session, path : String) : Nil
          return refuse(context, 403, "read_only", "This session only looks: run azu connect --edit") unless session.grant.edit?
          session.seen = Clock.instant
          return decide(context, session, path) unless context.request.method == "POST" && path.empty?
          change = @changes.prepare(session, body(context, MAX_CHANGE))
          respond_json(context, 201, {id: change.id, title: change.plan.title, document: change.document})
        rescue ex : NotChanged
          refuse(context, ex.code == "not_signed" ? 403 : 409, ex.code, ex.message.to_s)
        rescue ex : Unrecorded
          LOG.error { "No change was made: #{ex.message}" }
          refuse(context, 503, "audit_failed", "The app could not write this change to its audit log, so it was not made")
        end

        private def decide(context : HTTP::Server::Context, session : Session, path : String) : Nil
          sent = body(context, MAX_TOKEN) # before anything is looked up: it can take its time
          id, _, rest = path.lchop('/').partition('/')
          change = @changes.find(session, id) || return refuse(context, 404, "no_change", "This session asked for no such change")
          case {context.request.method, rest}
          when {"GET", ""}           then nil
          when {"DELETE", ""}        then @changes.withdraw(change)
          when {"POST", "signature"} then @changes.make(session, change, sent)
          else                            return refuse(context, 404, "not_found", "The remote dashboard has no such page")
          end
          respond_json(context, 200, change)
        end

        private def body(context : HTTP::Server::Context, limit : Int32) : String
          context.request.body.try { |body| IO::Sized.new(body, limit).gets_to_end } || ""
        end

        # Answers with what the block wrote once it is done, so that nobody waits for how fast this viewer reads.
        private def drawn(context : HTTP::Server::Context, & : ->) : Nil
          socket = context.response.output
          page = IO::Memory.new
          context.response.output = page
          begin
            yield
          ensure
            context.response.output = socket
          end
          context.response.write(page.to_slice)
        end

        private def start(context : HTTP::Server::Context, grant : Grant) : Nil
          return refuse(context, 403, "edit_off", "This app lets nothing be changed from here (REMOTE_DASHBOARD_EDIT)") if grant.edit? && @settings.edit.empty?
          session = @sessions.open(grant, context.request.remote_address.to_s)
          respond_json(context, 201, {session: session.id, app: @settings.app_name, environment: environment, instance: @instance,
                                      path: @path, person: grant.person, scopes: grant.scopes, ends_at: grant.ends_at.to_rfc3339})
        rescue ex : Unrecorded
          LOG.error { "No dashboard session was started: #{ex.message}" }
          refuse(context, 503, "audit_failed", "The app could not write this session to its audit log, so it did not start")
        rescue ex : Busy
          refuse(context, 409, "busy", ex.message.to_s)
        end

        private def finish(context : HTTP::Server::Context, grant : Grant) : Nil
          @sessions.find(grant).try { |session| @sessions.end(session, "left") }
          context.response.status_code = 204
        end

        private def listed?(path : String) : Bool
          return true if path.in?(@path, "#{@path}/errors.json", "#{@path}/traces.json", "#{@path}/catalog.json", "#{@path}/catalog/box", "#{@path}/catalog/box.json",
                           "#{@path}/mermaid.js")
          path.starts_with?("#{@path}/errors/") || path.starts_with?("#{@path}/traces/")
        end

        private def show(context : HTTP::Server::Context, session : Session) : Nil
          case asked = context.request.path
          when @path                       then respond_html(context, page(session))
          when "#{@path}/errors.json"      then respond_errors(context)
          when "#{@path}/traces.json"      then respond_traces(context)
          when "#{@path}/catalog.json"     then respond_catalog(context)
          when "#{@path}/catalog/box"      then respond_box(context, Dev::BoxReport::Stores.new(metrics), json: false, remote: true)
          when "#{@path}/catalog/box.json" then respond_box(context, Dev::BoxReport::Stores.new(metrics), json: true)
          when "#{@path}/mermaid.js"       then respond_script(context, MERMAID)
          else
            id = asked.lchop?("#{@path}/errors/")
            id ? render_error(context, id, remote: true) : render_trace(context, asked.lchop("#{@path}/traces/"))
          end
        end

        private def page(session : Session) : String
          if (kept = session.page) && Clock.instant - kept[1] < @settings.page_ttl
            return kept[0]
          end
          view = RemoteView.new(@settings.app_name, environment, @instance, session.grant.person, session.grant.ends_at,
            session.grant.edit? ? @settings.edit : [] of String)
          metrics = self.metrics
          html = Components::DevDashboardComponent.new(metrics, @config.log, metrics.start_time, @path, @errors, JobStore.instance, remote: view).render
          session.page = {html, Clock.instant}
          html
        end

        private def metrics : PerformanceMetrics
          @config.performance_monitor.try(&.metrics) || PerformanceMetrics.new
        end

        private def environment : String
          @config.env.to_s.downcase
        end

        # Who may ask was decided before a page is drawn.
        private def page_refused?(context : HTTP::Server::Context, json : Bool) : Bool
          false
        end
      end
    end
  end
end
