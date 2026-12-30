module Azu
  module Dev
    # What this process was seen doing since it started: which endpoint, job or run used which table, job, mailer, host,
    # model or cache. The architecture map draws it beside what the application declares. Filled from the traces when each
    # one ends, and kept after the trace itself is gone.
    class Seen
      # A section of the catalog and the name of an entry in it.
      alias Node = {String, String}

      # Lines kept: past it new ones are dropped, so addresses that differ each time cannot grow it.
      MAX = 2000

      class_getter instance : Seen = Seen.new

      def initialize(@capacity : Int32 = MAX)
        @lines = Hash(Node, Set(Node)).new
        @size = 0
        @mutex = Mutex.new
      end

      # *from* ran, and used *targets*.
      def record(from : Node, targets : Enumerable(Node)) : Nil
        @mutex.synchronize do
          return if @size >= @capacity && !@lines.has_key?(from)
          known = @lines[from] ||= begin
            @size += 1
            Set(Node).new
          end
          targets.each { |node| @size += 1 if @size < @capacity && known.add?(node) }
        end
      end

      def ran?(from : Node) : Bool
        @mutex.synchronize { @lines.has_key?(from) }
      end

      # Everything that ran, with what it used.
      def lines : Hash(Node, Array(Node))
        @mutex.synchronize { @lines.transform_values(&.to_a) }
      end

      def full? : Bool
        @mutex.synchronize { @size >= @capacity }
      end

      def clear : Nil
        @mutex.synchronize do
          @lines.clear
          @size = 0
        end
      end
    end
  end
end
