require "http/server/handler"

class Fiber
  # :nodoc:
  # The jobs `Azu::Jobs.enqueue_later` holds for the request this fiber serves.
  property azu_held_jobs : Array(::Azu::Jobs::HeldJob)?
end

module Azu
  module Jobs
    # Holds the jobs passed to `Azu::Jobs.enqueue_later` while a request is served, and enqueues them when the
    # response is a success (a status below 400). A request that raises or answers with an error enqueues none.
    #
    # Mount it outside (before) `Azu::CQL::Middleware` so the jobs are enqueued after the request's transaction
    # has committed, and inside (after) `Azu::Handler::Rescuer`.
    #
    # A job is enqueued after the endpoint returned. When the queue cannot be reached then, the response is not
    # changed: the failure is logged as an error and the other jobs are still tried.
    class Handler
      include HTTP::Handler

      def call(context : HTTP::Server::Context)
        fiber = Fiber.current
        outer = fiber.azu_held_jobs
        held = fiber.azu_held_jobs = [] of HeldJob
        begin
          call_next(context)
        ensure
          fiber.azu_held_jobs = outer
        end
        release(held, context.response.status_code)
      end

      private def release(held : Array(HeldJob), status : Int32) : Nil
        return if held.empty?
        if status >= 400
          Log.debug { "#{held.size} held job(s) dropped: the response is #{status}" }
          return
        end

        held.each do |work|
          work.enqueue
        rescue ex
          Log.error(exception: ex) { "held job #{work.job.class.name} #{work.job.jid} was not enqueued" }
        end
      end
    end
  end
end
