require "./flight_recorder"
require "../joobq/joobq"

module Azu
  module FlightRecorder
    # Records each job a worker starts: its class, queue and scrubbed payload. Add it to JoobQ's middlewares:
    #
    # ```
    # require "azu/flight_recorder/joobq"
    #
    # JoobQ.config.middlewares << Azu::FlightRecorder::JobMiddleware.new
    # ```
    class JobMiddleware
      include ::JoobQ::Middleware

      def initialize(@recorder : Recorder = FlightRecorder.recorder)
      end

      def matches?(job : ::JoobQ::Job, queue : ::JoobQ::BaseQueue) : Bool
        @recorder.enabled?
      end

      def call(job : ::JoobQ::Job, queue : ::JoobQ::BaseQueue, worker_id : String, next_middleware : ->) : Nil
        body = JSON.build { |json| scrub(JSON.parse(job.to_json), json) }
        @recorder.record Input.new("job", Clock.now, job.class.name, queue.name, body: body, request_id: RequestContext.current_id)
        next_middleware.call
      end

      private def scrub(value : JSON::Any, json : JSON::Builder) : Nil
        if object = value.as_h?
          json.object do
            object.each do |name, inner|
              json.field(name) { name.matches?(Env::SENSITIVE) ? json.string(Env::REDACTED) : scrub(inner, json) }
            end
          end
        elsif array = value.as_a?
          json.array { array.each { |inner| scrub(inner, json) } }
        else
          value.to_json(json)
        end
      end
    end
  end
end
