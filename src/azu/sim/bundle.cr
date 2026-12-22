require "../flight_recorder/flight_recorder"

module Azu
  module Sim
    # :nodoc:
    class_property bundle_client : Proc(Context, FlightRecorder::Input, Client)?
    # :nodoc:
    #
    # Set by `azu/sim/joobq`: enqueues a recorded job (queue, payload).
    class_property job_replayer : Proc(String, String, Nil)?
    # :nodoc:
    #
    # What a report adds to its replay command (`--replay-bundle FILE`).
    class_property repro_options : String = ""

    # Chooses the client that sends a recorded request when a Replay Bundle is replayed. A bundle has no
    # cookies or tokens (the Flight Recorder removes them), so this is where a recorded request gets its
    # identity back: log the client in as a seeded user, by `input.principal` when the recorder names one.
    #
    # ```
    # Azu::Sim.replay_client do |sim, input|
    #   sim.client(MyApp::APP).tap { |client| client.login_with { |session| session["user_id"] = input.principal || "1" } }
    # end
    # ```
    def self.replay_client(&block : Context, FlightRecorder::Input -> Client) : Nil
      @@bundle_client = block
    end

    # Replays the inputs of a Replay Bundle at their recorded times.
    module BundleReplay
      # Headers the recording carries that the replayed request must build itself.
      SKIPPED = {"host", "content-length", "cookie", "connection", "transfer-encoding"}

      # The scenario that sends every input of *bundle*, each at its recorded offset moved by up to *jitter*
      # either way (drawn from the seed), so that many seeds try the orders the inputs could have arrived in.
      def self.scenario(bundle : FlightRecorder::Bundle, jitter : ::Time::Span = ::Time::Span.zero) : Scenario
        Scenario.new("replay-bundle", ->(sim : Context) do
          done = ::Channel(Nil).new(bundle.inputs.size)
          bundle.inputs.each_with_index do |input, index|
            offset = offset_of(sim, input, jitter)
            spawn(name: "input #{index} #{input.method} #{input.target}") do
              sleep offset
              send(sim, input)
            rescue NetworkError
            ensure
              done.send(nil)
            end
          end
          bundle.inputs.size.times { done.receive }
          nil
        end)
      end

      private def self.offset_of(sim : Context, input : FlightRecorder::Input, jitter : ::Time::Span) : ::Time::Span
        offset = input.offset_ms.milliseconds
        return offset if jitter.zero?
        limit = jitter.total_milliseconds.to_i64
        {offset + sim.rand(-limit..limit).milliseconds, ::Time::Span.zero}.max
      end

      private def self.send(sim : Context, input : FlightRecorder::Input) : Nil
        if input.kind == "job"
          replayer = Sim.job_replayer
          body = input.body
          return sim.note("skipped job #{input.method}: require azu/sim/joobq to replay jobs") unless replayer && body
          return replayer.call(input.target, body)
        end
        client = Sim.bundle_client.try(&.call(sim, input)) || sim.client
        headers = HTTP::Headers.new
        input.headers.each do |name, value|
          next if SKIPPED.includes?(name.downcase) || value.includes?(Env::REDACTED)
          headers[name] = value
        end
        input.request_id.try { |id| headers["X-Request-ID"] = id }
        client.request(input.method, input.target, headers: headers, body: input.body)
      end
    end
  end
end
