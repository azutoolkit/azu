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

      # Forgets a remembered state of *name*: the next `get` asks where it is kept. A store that remembers nothing has nothing to do.
      def refresh(name : String) : Nil
      end

      # Replaces the state of *name* (an empty one when there is none) with what the block makes of it. The block can
      # run more than once, and must not use the store itself. This default reads and then writes, so of two concurrent switches one can be lost: a store
      # that several fibers or nodes write overrides it with a step that cannot be interrupted, as the stores here do.
      def update(name : String, & : State -> State) : Nil
        put(name, yield(get(name) || State.new))
      end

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

        def update(name : String, & : State -> State) : Nil
          @lock.synchronize { @states[name] = yield(@states[name]? || State.new) }
        end
      end

      # One Redis hash (`azu:features`) every node reads. A flag is asked for from Redis at most once per
      # *ttl*; in between, and while Redis cannot be reached, the last answer is used, so a switch made on
      # one node reaches the others within *ttl*.
      class Redis < Store
        DEFAULT_KEY = "azu:features"
        TIMEOUT     = 2.seconds
        # How often `update` starts over when other nodes keep changing the same flag.
        UPDATE_ATTEMPTS = 50

        # Writes ARGV[4] to the field ARGV[1] if it still holds ARGV[3], or is still missing when ARGV[2] is "0".
        SWAP_SCRIPT = <<-LUA
          local current = redis.call('HGET', KEYS[1], ARGV[1])
          if ARGV[2] == '0' then
            if current then return 0 end
          elseif current ~= ARGV[3] then
            return 0
          end
          redis.call('HSET', KEYS[1], ARGV[1], ARGV[4])
          return 1
          LUA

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

        # The last known state stays, for when Redis cannot be reached.
        def refresh(name : String) : Nil
          @lock.synchronize { @cache[name]?.try { |cached| @cache[name] = {Time::UNIX_EPOCH, cached[1]} } }
        end

        def put(name : String, state : State) : Nil
          @client.run("features", retry: true, &.hset(@key, name, state.to_json))
          remember(name, state)
        end

        def delete(name : String) : Nil
          @client.run("features", retry: true, &.hdel(@key, name))
          remember(name, nil)
        end

        # Reads the state from Redis, not the cache, and writes only if no other node changed it since; otherwise it
        # starts over from the new one, so switches made at the same time all count.
        def update(name : String, & : State -> State) : Nil
          UPDATE_ATTEMPTS.times do
            stored = read(name)
            state = yield(parse(stored) || State.new)
            arguments = [name, stored ? "1" : "0", stored || "", state.to_json]
            swapped = @client.run("features", retry: true, &.eval(SWAP_SCRIPT, [@key], arguments))
            if swapped == 1
              remember(name, state)
              return
            end
          end
          raise ::Redis::Error.new("Feature #{name} kept changing on other nodes: not switched")
        end

        private def fetch(name : String) : State?
          parse(read(name))
        end

        private def read(name : String) : String?
          @client.run("features", retry: true, &.hget(@key, name))
        end

        private def parse(json : String?) : State?
          State.from_json(json) if json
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
