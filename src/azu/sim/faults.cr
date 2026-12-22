module Azu
  module Sim
    # Which faults a universe injects, and how often. A fault is drawn from its own random stream, so
    # switching one on does not change the ids and tokens the app generates.
    class Faults
      KINDS = {
        "network"       => "delay a request or response, or lose one of them",
        "duplicate"     => "deliver a request or a job twice",
        "db-deadlock"   => "fail a statement inside a transaction as a deadlock victim",
        "db-disconnect" => "fail a statement as a lost connection",
        "clock-skew"    => "step the wall clock forwards or backwards (the monotonic clock keeps going)",
        "job-crash"     => "kill a job while it runs (it is retried)",
      }

      class Unknown < ArgumentError
      end

      getter kinds : Set(String)
      # The chance of each enabled fault at each place it can happen.
      property rate : Float64

      def initialize(kinds : Enumerable(String) = [] of String, @rate : Float64 = 0.05)
        @kinds = kinds.to_set
        unknown = @kinds.reject { |kind| KINDS.has_key?(kind) }
        raise Unknown.new("unknown fault #{unknown.join(", ")}; known: #{KINDS.keys.join(", ")}") unless unknown.empty?
        raise ArgumentError.new("fault rate must be between 0 and 1, got #{@rate}") unless 0.0 <= @rate <= 1.0
      end

      def self.all(rate : Float64 = 0.05) : Faults
        new(KINDS.keys, rate)
      end

      def self.parse(list : String, rate : Float64 = 0.05) : Faults
        new(list.split(',').map(&.strip).reject(&.empty?), rate)
      end

      def enabled?(kind : String) : Bool
        @kinds.includes?(kind)
      end

      def active? : Bool
        !@kinds.empty?
      end

      def to_s(io : IO) : Nil
        io << @kinds.to_a.sort!.join(',')
      end
    end
  end
end
