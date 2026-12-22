module Azu
  module Features
    # What was switched at runtime for one flag.
    struct State
      include JSON::Serializable

      getter enabled : Bool?
      getter percentage : Int32?
      getter scopes : Hash(String, Bool)

      def initialize(@enabled : Bool? = nil, @percentage : Int32? = nil, @scopes : Hash(String, Bool) = {} of String => Bool)
      end

      def switched(enabled : Bool, scope : String?) : State
        return State.new(enabled, nil, scopes) unless scope
        State.new(@enabled, percentage, scopes.merge({scope => enabled}))
      end

      def rolled_out(percentage : Int32) : State
        State.new(nil, percentage, scopes)
      end
    end

    # Where runtime switches are kept.
    abstract class Store
      abstract def get(name : String) : State?
      abstract def put(name : String, state : State) : Nil
      abstract def delete(name : String) : Nil

      # This process only: switches are lost on restart and not seen by other nodes.
      class Memory < Store
        @states = {} of String => State
        @lock = Mutex.new

        def get(name : String) : State?
          @lock.synchronize { @states[name]? }
        end

        def put(name : String, state : State) : Nil
          @lock.synchronize { @states[name] = state }
        end

        def delete(name : String) : Nil
          @lock.synchronize { @states.delete(name) }
        end
      end

      # One Redis hash (`azu:features`) every node reads. A flag is asked for from Redis at most once per
      # *ttl*; in between, and while Redis cannot be reached, the last answer is used, so a switch made on
      # one node reaches the others within *ttl*.
      class Redis < Store
        DEFAULT_KEY = "azu:features"
        TIMEOUT     = 2.seconds

        @cache = {} of String => {Time, State?}
        @lock = Mutex.new

        def self.default_url : String
          Azu::Redis::Config.url_from_env("FEATURES_REDIS_URL")
        end

        def initialize(url : String = Redis.default_url, key : String = DEFAULT_KEY, ttl : Time::Span = 5.seconds)
          config = Azu::Redis::Config.new(url: url, pool_size: 2, connect_timeout: TIMEOUT, command_timeout: TIMEOUT)
          initialize(Azu::Redis.acquire(config), key, ttl)
        end

        def initialize(@client : Azu::Redis::Client, @key : String = DEFAULT_KEY, @ttl : Time::Span = 5.seconds)
        end

        def get(name : String) : State?
          cached = @lock.synchronize { @cache[name]? }
          return cached[1] if cached && cached[0] > Clock.now
          remember(name, fetch(name))
        rescue ex : ::Redis::Error | IO::Error
          Log.for("azu.features").warn { "Feature #{name} could not be read from Redis (#{ex.class.name}): using #{cached ? "the last known state" : "its definition"}" }
          remember(name, cached.try(&.[1]))
        end

        def put(name : String, state : State) : Nil
          @client.run("features", retry: true, &.hset(@key, name, state.to_json))
          remember(name, state)
        end

        def delete(name : String) : Nil
          @client.run("features", retry: true, &.hdel(@key, name))
          remember(name, nil)
        end

        private def fetch(name : String) : State?
          @client.run("features", retry: true, &.hget(@key, name)).try { |json| State.from_json(json) }
        rescue JSON::ParseException
          nil
        end

        private def remember(name : String, state : State?) : State?
          @lock.synchronize { @cache[name] = {Clock.now + @ttl, state} }
          state
        end
      end
    end
  end
end
