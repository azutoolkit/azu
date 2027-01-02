# The dev dashboard of a deployed app, for the people on its list, for a while. **Read-only**, unless `REMOTE_DASHBOARD_EDIT`
# names what may be changed: each change is then signed by a person, and recorded before it is made.
#
# Opt in with `require "azu/dev/remote"` after `require "azu"`, record who looked (`config.on_audit`), and start the process
# with `REMOTE_DASHBOARD_PEOPLE` (a name and a public SSH key for each). With `REMOTE_DASHBOARD_APPROVERS` too, or approvers
# in `config.remote_dashboard.signed`, somebody else has to approve each visit. `App#start` then also listens on a private address (127.0.0.1:7070), on a thread of its
# own, and `azu connect` reaches it over SSH, a VPN or a port-forward.
#
# Without either nothing listens and nothing is collected. `Handler::DevDashboard` still serves in development only.
require "../dev"
require "./configuration"
require "./sessions"
require "./changes"
require "./server"

module Azu
  module Dev
    module Remote
      LOG = ::Log.for("azu.dashboard")

      # Threads are never given back, so every listener of the process shares one.
      @@thread : FiberThread?
      @@lock = Mutex.new

      # Drawing a page takes tens of milliseconds, which the requests of the app must not wait for.
      def self.thread : FiberThread
        @@lock.synchronize { @@thread ||= FiberThread.start("azu-dashboard") }
      end

      # What does not answer in this time is not waited for: nobody could look, or stop looking.
      AUDIT_TIMEOUT = 5.seconds

      # Runs the block where the app's own requests run, and raises what it raises.
      def self.on_first_thread(timeout : Time::Span = AUDIT_TIMEOUT, &block : ->) : Nil
        done = ::Channel(Exception?).new(1)
        FiberThread.default.spawn(name: "azu-dashboard-audit") do
          block.call
          done.send(nil)
        rescue ex
          done.send(ex)
        end
        select
        when error = done.receive
          raise error if error
        when timeout(timeout)
          raise IO::TimeoutError.new("It took longer than #{timeout}")
        end
      end

      # The listener of one app.
      class Listener
        SWEEP = 5.seconds

        getter server : Server
        getter address : Socket::IPAddress
        @stopped = ::Channel(Nil).new

        def initialize(@app : App)
          settings = @app.config.remote_dashboard
          @server = Server.new(@app)
          handlers = [HTTP::CompressHandler.new, @server] of HTTP::Handler
          @http = HTTP::Server.new(handlers)
          @address = bind(settings)
          ExceptionPage.dashboard_path = @server.path
          Azu.with_scope(@app, @app.config) { Observation.enable }
        end

        def listen : Nil
          Remote.thread.spawn(name: "azu-dashboard") do
            @http.listen
          rescue ex
            LOG.error(exception: ex) { "The remote dashboard stopped" }
          end
          Remote.thread.spawn(name: "azu-dashboard-sweep") { sweep }
          LOG.warn { "Remote dashboard on #{@address} as #{@app.config.remote_dashboard.url}, instance #{@server.instance}#{". Whoever is on its list comes in without an approval" if @app.config.remote_dashboard.approvals.try(&.kind) == "none"}" }
        end

        def close(reason : String) : Nil
          return if @stopped.closed?
          @stopped.close
          @server.closed = true
          closed = ::Channel(Nil).new(1)
          # the sockets belong to that thread
          Remote.thread.spawn(name: "azu-dashboard-close") do
            @http.close unless @http.closed?
          ensure
            closed.send(nil)
          end
          closed.receive
          Azu.with_scope(@app, @app.config) do
            @server.sessions.end_all(reason)
            Observation.disable
          end
        end

        private def bind(settings : Configuration) : Socket::IPAddress
          host = settings.host == "localhost" ? "127.0.0.1" : settings.host
          if tls = settings.tls_context
            Azu.bind_tls(@http, host, settings.port, tls, false, false, @app.config.limits)
          else
            ServerLimits.bind_tcp(@http, @app.config.limits, host, settings.port, false)
          end
        end

        # Ends the sessions that are over although nobody asks, so that nothing more is collected.
        private def sweep : Nil
          loop do
            select
            when @stopped.receive?
              break
            when timeout(SWEEP)
              Azu.with_scope(@app, @app.config) do
                @app.config.remote_dashboard.enabled? ? @server.sessions.sweep : @server.sessions.end_all("disabled")
              end
            end
          end
        end
      end
    end
  end

  class Configuration
    # The dashboard for people on other machines. See `Azu::Dev::Remote::Configuration`.
    property remote_dashboard : Dev::Remote::Configuration = Dev::Remote::Configuration.new

    def check_boot : Nil
      previous_def
      return unless remote_dashboard.enabled?
      problem = env.development? ? "it is for a deployed app; in development mount Handler::DevDashboard" : remote_dashboard.problem
      problem ||= "register `config.on_audit`: the app must record who looks" if @audit_callbacks.empty?
      raise BootError.new("The remote dashboard cannot start: #{problem}. Or turn it off (REMOTE_DASHBOARD_ENABLED=false)") if problem
    end
  end

  class App
    # The private listener of a started app; nil when the remote dashboard is off.
    getter remote_dashboard : Dev::Remote::Listener?

    # Requests are only timed by a monitor in the chain. It does nothing until a session starts.
    def chain(handlers : Array(HTTP::Handler) = [] of HTTP::Handler) : Array(HTTP::Handler)
      # an id that a visitor made up is shown beside the request
      @config.hygiene.strict_request_id = true if @config.remote_dashboard.enabled?
      return previous_def(handlers) if !@config.remote_dashboard.enabled? || handlers.any?(Handler::PerformanceMonitor)
      monitor = @config.performance_monitor || Handler::PerformanceMonitor.new(log: @config.log)
      @config.performance_monitor = monitor
      with_monitor = handlers.dup
      # after the request id, which the traces are found by
      with_monitor.insert((handlers.index(Handler::RequestId) || -1) + 1, monitor)
      @config.handlers = with_monitor if @config.handlers == handlers # the dashboard says from them whether requests are recorded
      previous_def(with_monitor)
    end

    private def bind(http : HTTP::Server) : Nil
      previous_def(http)
      return unless @config.remote_dashboard.enabled?
      listener = Dev::Remote::Listener.new(self)
      @remote_dashboard = listener
      listener.listen
    end

    private def bring_up(http : HTTP::Server, handlers : Array(HTTP::Handler)) : Nil
      previous_def(http, handlers)
    rescue ex
      close_remote_dashboard("stopped")
      @config.performance_monitor.try(&.next=(nil)) # so that `start` can be called again
      raise ex
    end

    # First, so that nobody keeps a page of an app that is going away.
    protected def close_server : Nil
      close_remote_dashboard("stopped")
      previous_def
    end

    private def close_remote_dashboard(reason : String) : Nil
      listener = @remote_dashboard || return
      @remote_dashboard = nil
      listener.close(reason)
    end
  end
end
