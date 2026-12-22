module Azu
  module Sim
    # What a simulated client sees when the network lost its request or the answer.
    class NetworkError < Exception
    end

    # A `Testing::Client` whose requests travel through the simulated network: each one is a scheduling
    # point with a latency, shows up in the trace, and can be delayed, lost or delivered twice.
    class Client < Testing::Client
      TIMEOUT = 30.seconds

      getter world : World

      def initialize(@world : World, app : App = App.default, handlers : Array(HTTP::Handler) = Testing::Client.default_handlers,
                     follow_redirects : Bool = false)
        super(app, handlers, follow_redirects: follow_redirects)
      end

      private def exchange(method : String, target : String, headers : HTTP::Headers, body : String?) : Testing::Response
        world = @world
        return deliver(method, target, headers, body) unless Sim.world?.same?(world)

        world.check_halt
        headers = headers.dup
        id = headers["X-Request-ID"]? || (headers["X-Request-ID"] = world.next_request_id)
        label = "#{method} #{target}"
        task = world.current_task
        task.faulted = false
        task.exception = nil
        origin = world.event("http.request", label, request_id: id)
        world.sleep(world.latency)
        lose(world, "request lost: #{label}")
        if world.inject?("duplicate", "request delivered twice: #{label}")
          copy = headers.dup
          spawn(name: "duplicate #{label}") { deliver(method, target, copy, body) }
        end

        response = deliver(method, target, headers, body)
        world.sleep(world.latency)
        world.event("http.response", "#{response.status_code} #{label}", cause: origin, request_id: id)
        server_error(world, label, response) if response.status_code >= 500 && !task.faulted?
        lose(world, "response lost: #{label}")
        response
      end

      private def deliver(method : String, target : String, headers : HTTP::Headers, body : String?) : Testing::Response
        context, io = context_for(method, target, headers, body)
        read(context, io, method, serve(context))
      end

      private def lose(world : World, detail : String) : Nil
        return unless world.inject?("network", detail)
        world.sleep(TIMEOUT)
        raise NetworkError.new(detail)
      end

      private def server_error(world : World, label : String, response : Testing::Response) : Nil
        return if Sim.allow_server_errors?
        reason = world.current_task.exception || response.error.try { |ex| "#{ex.class}: #{ex.message}" } || response.body[0, 300]
        world.fail("INVARIANT_VIOLATION", "Azu::Sim::NoServerErrors", "#{label} answered #{response.status_code} with no injected fault to explain it: #{reason}")
      end
    end
  end
end
