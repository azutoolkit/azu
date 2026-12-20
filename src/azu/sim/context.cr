module Azu
  module Sim
    # What a scenario (and a `setup` block) is given: clients, concurrency, time and seeded choices.
    class Context
      getter world : World

      def initialize(@world : World)
      end

      def seed : UInt64
        @world.seed
      end

      # A client of the simulated network, with its own cookies.
      def client(app : App = App.default, handlers : Array(HTTP::Handler) = Testing::Client.default_handlers, **options) : Client
        Client.new(@world, app, handlers, **options)
      end

      # *count* clients; the block prepares each (log in, default headers).
      def clients(count : Int32, app : App = App.default, & : Client, Int32 ->) : Array(Client)
        Array.new(count) do |index|
          client = client(app)
          yield client, index
          client
        end
      end

      def clients(count : Int32, app : App = App.default) : Array(Client)
        clients(count, app) { }
      end

      # Runs the block once per item (*times* times each), every item in its own task, and waits for all of
      # them. A request the simulated network lost (`NetworkError`) ends that turn, not the task.
      def concurrently(items : Enumerable(T), times : Int32 = 1, &block : T, Int32 ->) : Nil forall T
        list = items.to_a
        done = ::Channel(Nil).new(list.size)
        list.each_with_index do |item, index|
          spawn(name: "flow #{index}") do
            times.times do |turn|
              block.call(item, turn)
            rescue NetworkError
            end
          ensure
            done.send(nil)
          end
        end
        list.size.times { done.receive }
      end

      def concurrently(count : Int32, &block : Int32 ->) : Nil
        concurrently(0...count) { |index, _| block.call(index) }
      end

      # Lets *span* of virtual time pass: timers, scheduled jobs and expiries inside it happen in order.
      def advance(span : ::Time::Span) : Nil
        sleep(span)
      end

      # A named scheduling point, for code under test that has none of its own between two steps.
      def point(name : String) : Nil
        @world.point("point", name)
      end

      def rand(range)
        @world.scenario_random.rand(range)
      end

      def rand : Float64
        @world.scenario_random.rand
      end

      # One element, chosen by the seed.
      def pick(items : Indexable(T)) : T forall T
        raise ArgumentError.new("nothing to pick from") if items.empty?
        items[@world.scenario_random.rand(items.size)]
      end

      # True with probability *probability*.
      def chance(probability : Float64) : Bool
        @world.scenario_random.rand < probability
      end

      # Adds a line to the trace.
      def note(text : String) : Nil
        @world.event("note", text)
      end
    end
  end
end
