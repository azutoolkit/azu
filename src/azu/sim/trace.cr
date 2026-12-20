require "json"
require "digest/sha256"

module Azu
  module Sim
    # One thing that happened in a universe.
    struct Event
      include JSON::Serializable

      # Position in the trace, from 0.
      getter seq : Int32
      # Virtual microseconds since the universe began.
      getter at_us : Int64
      # The task (fiber) it happened in; 0 is the simulator itself.
      getter task : Int32
      # `http.request`, `http.response`, `sql`, `job.enqueued`, `fault`, `task.spawn`, `clock.advance`, ...
      getter kind : String
      getter detail : String
      # The event that started this task (`task.spawn`) or that this one answers, when there is one.
      @[JSON::Field(emit_null: false)]
      getter cause : Int32?
      @[JSON::Field(emit_null: false)]
      getter request_id : String?

      def initialize(@seq, @at_us, @task, @kind, @detail, @cause = nil, @request_id = nil)
      end

      def to_s(io : IO) : Nil
        io << at_us << ' ' << task << ' ' << kind << ' ' << detail
      end
    end

    # The timeline of one universe, in the order things happened.
    class Trace
      getter events = [] of Event

      def add(at_us : Int64, task : Int32, kind : String, detail : String, cause : Int32? = nil, request_id : String? = nil) : Int32
        seq = @events.size
        @events << Event.new(seq, at_us, task, kind, detail, cause, request_id)
        seq
      end

      def size : Int32
        @events.size
      end

      # Identifies the timeline: two runs of one seed must have the same digest.
      def digest : String
        hash = Digest::SHA256.new
        @events.each do |event|
          hash.update(event.to_s)
          hash.update("\n")
        end
        hash.final.hexstring
      end

      # The first position where the two timelines differ, nil when they are the same.
      def first_difference(other : Trace) : Int32?
        size = {@events.size, other.events.size}.min
        size.times { |index| return index unless @events[index].to_s == other.events[index].to_s }
        @events.size == other.events.size ? nil : size
      end

      def to_json(json : JSON::Builder) : Nil
        @events.to_json(json)
      end
    end
  end
end
