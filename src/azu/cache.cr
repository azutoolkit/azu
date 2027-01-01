require "json"
require "digest/sha256"
require "redis"

require "./instrumentation"

module Azu
  # Core caching module for the Azu framework
  # Provides Rails-like caching functionality with multiple store implementations
  #
  # Usage:
  # ```
  # # Basic usage
  # Azu.cache.get("key")                          # => String?
  # Azu.cache.set("key", "value", ttl: 5.minutes) # => Bool
  #
  # # Block syntax (Rails-like)
  # result = Azu.cache.fetch("expensive_key", ttl: 1.hour) do
  #   expensive_operation()
  # end
  # ```
  module Cache
    # Base cache store interface
    abstract class Store
      abstract def get(key : String) : String?
      abstract def set(key : String, value : String, ttl : Time::Span? = nil) : Bool
      abstract def delete(key : String) : Bool
      abstract def exists?(key : String) : Bool
      abstract def clear : Bool
      abstract def size : Int32

      # Removes the keys that start with *prefix*. A store that holds nothing but this cache's entries removes
      # everything; a shared store (Redis) removes only the matching keys.
      abstract def clear_prefix(prefix : String) : Bool

      # Overloaded get method with block and TTL support
      # @deprecated Use `fetch` instead for Rails-like cache-aside pattern.
      #   The `get` method with a block is deprecated and will be removed in a future version.
      #   Replace: cache.get("key", ttl: 1.hour) { compute_value }
      #   With:    cache.fetch("key", ttl: 1.hour) { compute_value }
      @[Deprecated("Use `fetch` instead for cache-aside pattern with block")]
      def get(key : String, ttl : Time::Span? = nil, & : -> String) : String
        fetch(key, ttl) { yield }
      end

      # Rails-like fetch method with block support (preferred method)
      def fetch(key : String, ttl : Time::Span? = nil, & : -> String) : String
        if cached = get(key)
          cached
        else
          value = yield
          set(key, value, ttl)
          value
        end
      end

      # Multi-get support
      def get_multi(keys : Array(String)) : Hash(String, String?)
        result = Hash(String, String?).new
        keys.each do |key|
          result[key] = get(key)
        end
        result
      end

      # Multi-set support
      def set_multi(values : Hash(String, String), ttl : Time::Span? = nil) : Bool
        values.all? { |key, value| set(key, value, ttl) }
      end

      # Increment counter (for stores that support it)
      # WARNING: Base implementation is NOT thread-safe for concurrent access
      # MemoryStore and RedisStore override with atomic implementations
      def increment(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        current = get(key)
        if current
          new_value = current.to_i + amount
          set(key, new_value.to_s, ttl)
          new_value
        else
          set(key, amount.to_s, ttl)
          amount
        end
      end

      # Decrement counter
      # WARNING: Base implementation is NOT thread-safe for concurrent access
      # MemoryStore and RedisStore override with atomic implementations
      def decrement(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        increment(key, -amount, ttl)
      end
    end

    # Memory-based cache store with LRU eviction
    class MemoryStore < Store
      # Expiry is a monotonic instant, so a wall-clock step (NTP, DST, manual change) never shortens or stretches a TTL.
      private struct CacheEntry
        getter value : String
        getter expires_at : Time::Instant?
        getter access_count : Int32

        def initialize(@value : String, ttl : Time::Span? = nil)
          @expires_at = ttl ? Clock.instant + ttl : nil
          @access_count = 1
        end

        def initialize(@value : String, @expires_at : Time::Instant?, @access_count : Int32)
        end

        def expired? : Bool
          return false unless expires_at = @expires_at
          Clock.instant > expires_at
        end

        def accessed : CacheEntry
          CacheEntry.new(@value, @expires_at, @access_count + 1)
        end
      end

      DEFAULT_MAX_SIZE = 1000
      DEFAULT_TTL      = Time::Span.new(hours: 1)

      @cache : Hash(String, CacheEntry)
      @access_order : Array(String)
      @mutex : Mutex
      @max_size : Int32
      @default_ttl : Time::Span?
      @cleanup_interval : Time::Span
      @cleanup_fiber : Fiber?
      @cleanup_stop = ::Channel(Nil).new
      @hits : Int64 = 0
      @misses : Int64 = 0

      def initialize(@max_size : Int32 = DEFAULT_MAX_SIZE, @default_ttl : Time::Span? = DEFAULT_TTL, cleanup_interval : Time::Span = 5.minutes)
        @cache = Hash(String, CacheEntry).new
        @access_order = Array(String).new
        @mutex = Mutex.new
        @cleanup_interval = cleanup_interval
        start_cleanup_task
      end

      def get(key : String) : String?
        @mutex.synchronize do
          entry = @cache[key]?
          unless entry
            @misses += 1
            return
          end

          if entry.expired?
            @cache.delete(key)
            @access_order.delete(key)
            @misses += 1
            return
          end

          @hits += 1
          # Update access order for LRU
          @access_order.delete(key)
          @access_order << key
          @cache[key] = entry.accessed

          entry.value
        end
      end

      def set(key : String, value : String, ttl : Time::Span? = nil) : Bool
        @mutex.synchronize do
          store(key, CacheEntry.new(value, ttl || @default_ttl))
          true
        end
      end

      def delete(key : String) : Bool
        @mutex.synchronize do
          if @cache.delete(key)
            @access_order.delete(key)
            true
          else
            false
          end
        end
      end

      def exists?(key : String) : Bool
        @mutex.synchronize do
          entry = @cache[key]?
          return false unless entry
          return false if entry.expired?
          true
        end
      end

      # The store holds only this cache's entries, so a prefix clear empties it.
      def clear_prefix(prefix : String) : Bool
        clear
      end

      def clear : Bool
        @mutex.synchronize do
          @cache.clear
          @access_order.clear
          true
        end
      end

      def size : Int32
        @mutex.synchronize do
          cleanup_expired
          @cache.size
        end
      end

      # Memory store specific methods
      def stats : Hash(String, Int32 | Float64)
        @mutex.synchronize do
          cleanup_expired
          {
            "size"            => @cache.size,
            "max_size"        => @max_size,
            "hit_rate"        => calculate_hit_rate,
            "memory_usage_mb" => calculate_memory_usage,
          }
        end
      end

      # Puts `entry` as the most recently used one, evicting the least recently used when a new key
      # would exceed `max_size`. Callers hold the mutex.
      private def store(key : String, entry : CacheEntry) : Nil
        if @cache.has_key?(key)
          @access_order.delete(key)
        elsif @cache.size >= @max_size
          evict_lru
        end

        @cache[key] = entry
        @access_order << key
      end

      private def evict_lru
        return if @access_order.empty?

        lru_key = @access_order.shift
        @cache.delete(lru_key)
      end

      private def cleanup_expired
        expired_keys = [] of String
        @cache.each do |key, entry|
          expired_keys << key if entry.expired?
        end

        expired_keys.each do |key|
          @cache.delete(key)
          @access_order.delete(key)
        end
      end

      private def calculate_hit_rate : Float64
        lookups = @hits + @misses
        lookups.zero? ? 0.0 : @hits.to_f / lookups * 100.0
      end

      private def calculate_memory_usage : Float64
        # Rough estimate of memory usage in MB
        total_size = @cache.sum { |key, entry| key.bytesize + entry.value.bytesize }
        total_size.to_f / (1024 * 1024)
      end

      # Override increment with atomic implementation
      def increment(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        @mutex.synchronize do
          entry = @cache[key]?
          if entry && !entry.expired?
            # The expiry is set when the counter is created, not on every hit
            new_value = entry.value.to_i + amount
            store(key, CacheEntry.new(new_value.to_s, entry.expires_at, entry.access_count + 1))
            new_value
          else
            store(key, CacheEntry.new(amount.to_s, ttl || @default_ttl))
            amount
          end
        end
      end

      # Override decrement with atomic implementation
      def decrement(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        increment(key, -amount, ttl)
      end

      # Start background cleanup task. It sweeps under the mutex, like every other reader and writer of the tables, and
      # ends when `stop_cleanup_task` closes `@cleanup_stop`.
      private def start_cleanup_task
        stop = @cleanup_stop
        @cleanup_fiber = spawn(name: "cache-cleanup") do
          loop do
            select
            when stop.receive?
              break
            when timeout(@cleanup_interval)
              sweep_expired
            end
          end
        end
      end

      private def sweep_expired : Nil
        @mutex.synchronize { cleanup_expired }
      rescue ex
        Log.for("Azu::Cache::MemoryStore").error(exception: ex) { "Cache cleanup task failed" }
      end

      # Stops the cleanup task (for testing or shutdown): its fiber ends at once and lets go of the store. Entries
      # still expire when they are read.
      def stop_cleanup_task : Nil
        @cleanup_stop.close
      end

      # :nodoc:
      #
      # The cleanup fiber has ended (or never started).
      def cleanup_task_stopped? : Bool
        fiber = @cleanup_fiber
        fiber.nil? || fiber.dead?
      end
    end

    # Redis-based cache store on the shared `Azu::Redis::Client` pool.
    #
    # Built from a URL it acquires the shared client for it with `timeout` as the pool wait and connect timeout
    # and `operation_timeout` as the bound on every command; pass a *client* to choose the pool yourself (and
    # share it with PubSub and Presence). A command that outlasts its bound answers like any failure (`nil`,
    # `false`, `0`) and its connection is discarded.
    class RedisStore < Store
      @redis : Azu::Redis::Client
      @default_ttl : Time::Span?
      @database : Int32

      def initialize(redis_url : String, pool_size : Int32 = 5, timeout : Time::Span = 5.seconds, @default_ttl : Time::Span? = nil, operation_timeout : Time::Span = 2.seconds)
        config = Azu::Redis::Config.new(url: redis_url, pool_size: pool_size, checkout_timeout: timeout,
          connect_timeout: timeout, command_timeout: operation_timeout, name: "cache")
        @redis = Azu::Redis.acquire(config)
        @owned = true
        @database = database_of(redis_url)
      end

      def initialize(@redis : Azu::Redis::Client, @default_ttl : Time::Span? = nil)
        @owned = false
        @database = database_of(@redis.config.url)
      end

      def get(key : String) : String?
        @redis.run("get", retry: true, &.get(key))
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) do
          "Redis GET operation failed for key '#{key}' - #{classify_redis_error(ex)}"
        end
        nil
      end

      def set(key : String, value : String, ttl : Time::Span? = nil) : Bool
        ttl = ttl || @default_ttl
        if ttl
          @redis.run("psetex", retry: true, &.psetex(key, milliseconds(ttl), value))
        else
          @redis.run("set", retry: true, &.set(key, value))
        end
        true
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) do
          "Redis SET operation failed for key '#{key}' - #{classify_redis_error(ex)}"
        end
        false
      end

      def delete(key : String) : Bool
        result = @redis.run("del", retry: true, &.del(key))
        (result || 0) > 0
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to delete key: #{key}" }
        false
      end

      def exists?(key : String) : Bool
        result = @redis.run("exists", retry: true, &.exists(key))
        (result || 0) > 0
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to check existence of key: #{key}" }
        false
      end

      def clear : Bool
        @redis.run("flushdb", retry: true, &.flushdb)
        true
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to clear cache" }
        false
      end

      def size : Int32
        keyspace = @redis.run("info", retry: true, &.info("keyspace"))["db#{@database}"]?
        keyspace && keyspace =~ /keys=(\d+)/ ? $1.to_i : 0
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to get cache size" }
        0
      end

      SCAN_BATCH = 500

      # Deletes the keys that start with *prefix* (SCAN, then UNLINK in batches) and leaves every other key of the
      # database alone, which `clear` (FLUSHDB) does not.
      #
      # It walks the whole keyspace (SCAN COUNT 500), so it costs O(keys in the database), not O(cache entries).
      # It is not atomic: it answers `false` when Redis fails part way, with some keys already removed. It needs
      # Redis 4.0 (UNLINK) and a single node: Redis Cluster is not supported (SCAN visits one node and UNLINK of
      # keys in different slots fails with CROSSSLOT).
      def clear_prefix(prefix : String) : Bool
        pattern = "#{prefix.gsub(/[\\*?\[\]]/) { |char| "\\#{char}" }}*"
        cursor = "0"
        loop do
          cursor, keys = scan(cursor, pattern)
          @redis.run("unlink", retry: true, &.command(["UNLINK"] + keys)) unless keys.empty?
          break if cursor == "0"
        end
        true
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to clear keys with prefix: #{prefix}" }
        false
      end

      private def scan(cursor : String, pattern : String) : {String, Array(String)}
        reply = @redis.run("scan", retry: true, &.command(["SCAN", cursor, "MATCH", pattern, "COUNT", SCAN_BATCH.to_s])).as(Array)
        {reply[0].as(String), reply[1].as(Array).map(&.as(String))}
      end

      # INCRBY that gives the key `ttl` only when it has none, in one atomic step: the expiry belongs
      # to the counter's creation and is not renewed by later hits (EXPIRE ... NX needs Redis 7).
      INCREMENT_SCRIPT = <<-LUA
        local value = redis.call('INCRBY', KEYS[1], ARGV[1])
        local ttl = tonumber(ARGV[2])
        if ttl > 0 and redis.call('PTTL', KEYS[1]) == -1 then
          redis.call('PEXPIRE', KEYS[1], ttl)
        end
        return value
        LUA

      # Not retried on a lost connection: the increment may already have been applied.
      def increment(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        lifetime = ttl ? milliseconds(ttl) : 0_i64
        @redis.run("incrby", &.eval(INCREMENT_SCRIPT, [key], [amount.to_s, lifetime.to_s])).as(Int).to_i
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to increment key: #{key}" }
        nil
      end

      def decrement(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        increment(key, -amount, ttl)
      end

      # A TTL as Redis takes it, in whole milliseconds (`PSETEX`, `PEXPIRE`): 250 ms is 250 ms, not `SETEX 0`, which
      # Redis refuses. A TTL of zero or less is the shortest there is, 1 ms: the entry is gone at once.
      private def milliseconds(ttl : Time::Span) : Int64
        Math.max(ttl.total_milliseconds.ceil.to_i64, 1_i64)
      end

      # Override multi-get for Redis native support
      def get_multi(keys : Array(String)) : Hash(String, String?)
        return Hash(String, String?).new if keys.empty?

        values = @redis.run("mget", retry: true, &.mget(keys))
        return Hash(String, String?).new unless values

        result = Hash(String, String?).new
        keys.each_with_index do |key, index|
          result[key] = values[index]?.as(String?)
        end
        result
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to get multiple keys" }
        # Fallback to individual gets
        super(keys)
      end

      # Override multi-set for Redis native support
      def set_multi(values : Hash(String, String), ttl : Time::Span? = nil) : Bool
        return true if values.empty?

        # Use Redis pipeline for better performance
        @redis.pipelined("mset", retry: true) do |pipeline|
          values.each do |key, value|
            if ttl
              pipeline.psetex(key, milliseconds(ttl), value)
            else
              pipeline.set(key, value)
            end
          end
        end
        true
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Failed to set multiple keys" }
        # Fallback to individual sets
        super(values, ttl)
      end

      # Redis-specific methods
      def ping : String?
        @redis.run("ping", retry: true, &.ping)
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Redis ping failed" }
        nil
      end

      def info : Hash(String, String)?
        @redis.run("info", retry: true, &.info)
      rescue ex
        Log.for("Azu::Cache::RedisStore").error(exception: ex) { "Redis info failed" }
        nil
      end

      # Gives the pool back when this store acquired it; a client passed in stays open.
      def close : Nil
        @redis.close if @owned
      end

      # Classify Redis errors for better error messages
      private def classify_redis_error(ex : Exception) : String
        case ex.message
        when /Connection refused/
          "Connection refused - Redis server may be down"
        when /timeout|timed out/i
          "Operation timeout - Redis server may be overloaded"
        when /NOAUTH/
          "Authentication required - check Redis password"
        when /WRONGTYPE/
          "Data type mismatch - key exists with different type"
        when /BUSY/
          "Redis is busy - server may be loading data"
        when /OOM/
          "Out of memory - Redis memory limit exceeded"
        else
          "Unknown Redis error: #{ex.message}"
        end
      end

      private def database_of(url : String) : Int32
        URI.parse(url).path.lstrip('/').to_i? || 0
      end
    end

    # Null store for disabled caching
    class NullStore < Store
      def get(key : String) : String?
        nil
      end

      def set(key : String, value : String, ttl : Time::Span? = nil) : Bool
        false
      end

      def delete(key : String) : Bool
        false
      end

      def exists?(key : String) : Bool
        false
      end

      def clear_prefix(prefix : String) : Bool
        true
      end

      def clear : Bool
        true
      end

      def size : Int32
        0
      end
    end

    # Cache configuration
    class Configuration
      property? enabled : Bool = true
      property store : String = "memory"
      property max_size : Int32 = 1000
      property default_ttl : Int32 = 3600 # 1 hour in seconds
      property key_prefix : String = "azu"
      property? compress : Bool = false
      property? serialize : Bool = true

      # Redis-specific configuration
      # There is no default: `store = "redis"` without a URL (or a `redis_client`) raises when the cache is built, so a
      # cache never lands on a Redis nobody chose.
      property redis_url : String? = nil
      property redis_pool_size : Int32 = 5
      property redis_timeout : Int32 = 5
      property redis_operation_timeout : Int32 = 2 # Operation-level timeout in seconds
      # Share an existing client (and its pool) with PubSub and Presence instead of building one from `redis_url`.
      property redis_client : Azu::Redis::Client? = nil

      # Connection retry configuration
      property cache_connection_retries : Int32 = 3
      property cache_connection_retry_delay : Int32 = 1 # Delay between retries in seconds

      # Memory store cleanup configuration
      property cache_cleanup_interval : Int32 = 300 # Cleanup interval in seconds

      # File cache configuration
      property file_cache_path : String = "./tmp/cache"
      property file_cache_permissions : Int32 = 0o755

      def initialize
        load_from_env
      end

      private def load_from_env
        @enabled = ENV.fetch("CACHE_ENABLED", "true").downcase == "true"
        @store = ENV.fetch("CACHE_STORE", "memory").downcase
        @max_size = ENV.fetch("CACHE_MAX_SIZE", "1000").to_i
        @default_ttl = ENV.fetch("CACHE_DEFAULT_TTL", "3600").to_i
        @key_prefix = ENV.fetch("CACHE_KEY_PREFIX", "azu")
        @compress = ENV.fetch("CACHE_COMPRESS", "false").downcase == "true"
        @serialize = ENV.fetch("CACHE_SERIALIZE", "true").downcase == "true"
        # Not `REDIS_URL`, which often names the Redis of sessions or a job queue.
        @redis_url = ENV["CACHE_REDIS_URL"]?.presence
        @redis_pool_size = ENV.fetch("CACHE_REDIS_POOL_SIZE", "5").to_i
        @redis_timeout = ENV.fetch("CACHE_REDIS_TIMEOUT", "5").to_i
        @redis_operation_timeout = ENV.fetch("CACHE_REDIS_OPERATION_TIMEOUT", "2").to_i
        @cache_connection_retries = ENV.fetch("CACHE_CONNECTION_RETRIES", "3").to_i
        @cache_connection_retry_delay = ENV.fetch("CACHE_CONNECTION_RETRY_DELAY", "1").to_i
        @cache_cleanup_interval = ENV.fetch("CACHE_CLEANUP_INTERVAL", "300").to_i
        @file_cache_path = ENV.fetch("CACHE_FILE_PATH", "./tmp/cache")
        @file_cache_permissions = ENV.fetch("CACHE_FILE_PERMISSIONS", "755").to_i(8)
      end

      # Raises when `store = "redis"` has nowhere to connect: no URL and no client. `Azu::Configuration#prepare`
      # (so `start`) calls it, and the manager does too.
      def validate! : Nil
        return unless enabled?
        # Every entry without a TTL of its own would be stored already expired (memory) or refused (Redis)
        raise ArgumentError.new("default_ttl (CACHE_DEFAULT_TTL) is #{@default_ttl}: it must be at least 1 second") if @default_ttl < 1
        return unless @store == "redis" && @redis_client.nil? && @redis_url.nil?
        raise ArgumentError.new("store \"redis\" needs CACHE_REDIS_URL, cache_config.redis_url or cache_config.redis_client: the cache has no default Redis")
      end

      def ttl_span : Time::Span
        Time::Span.new(seconds: @default_ttl)
      end

      def redis_timeout_span : Time::Span
        Time::Span.new(seconds: @redis_timeout)
      end

      def redis_operation_timeout_span : Time::Span
        Time::Span.new(seconds: @redis_operation_timeout)
      end

      def cache_cleanup_interval_span : Time::Span
        Time::Span.new(seconds: @cache_cleanup_interval)
      end
    end

    # Main cache interface
    class Manager
      getter store : Store
      getter config : Configuration

      # Stampede protection: the fetches in progress by key, and the one each waiting fiber waits for
      @flights = Hash(String, Flight).new
      @waiting = Hash(Fiber, Flight).new
      @flights_mutex = Mutex.new

      def initialize(@config : Configuration = Configuration.new)
        @store = create_store
      end

      def get(key : String) : String?
        return unless @config.enabled?

        instrumented("get", key) { @store.get(prefixed_key(key)) }
      end

      # Overloaded get method with block and TTL support (Rails-like)
      def get(key : String, ttl : Time::Span? = nil, & : -> String) : String
        return yield unless @config.enabled?

        shared, flight = join_flight(key)
        return shared if shared

        begin
          prefixed = prefixed_key(key)
          value = instrumented("get", key) { @store.get(prefixed) }.try { |cached| deserialize_value(cached) }
          unless value
            value = yield
            ttl = ttl || @config.ttl_span
            serialized_value = serialize_value(value)
            instrumented("set", key, serialized_value.bytesize, ttl) { @store.set(prefixed, serialized_value, ttl) }
          end
          flight.try(&.value = value)
          value
        ensure
          land(key, flight) if flight
        end
      end

      def set(key : String, value : String, ttl : Time::Span? = nil) : Bool
        return false unless @config.enabled?

        ttl = ttl || @config.ttl_span
        serialized_value = serialize_value(value)
        instrumented("set", key, serialized_value.bytesize, ttl) { @store.set(prefixed_key(key), serialized_value, ttl) }
      ensure
        forget_flight(key)
      end

      def fetch(key : String, ttl : Time::Span? = nil, & : -> String) : String
        get(key, ttl) { yield }
      end

      def delete(key : String) : Bool
        return false unless @config.enabled?

        instrumented("delete", key) { @store.delete(prefixed_key(key)) }
      ensure
        forget_flight(key)
      end

      def exists?(key : String) : Bool
        return false unless @config.enabled?

        instrumented("exists", key) { @store.exists?(prefixed_key(key)) }
      end

      # Removes this cache's entries (the keys under `key_prefix`). On Redis the other keys of the database are
      # left alone; `all: true` empties the whole store instead (FLUSHDB on Redis).
      def clear(all : Bool = false) : Bool
        return false unless @config.enabled?

        Instrumentation.cache("all", "clear", @config.store) do
          all ? @store.clear : @store.clear_prefix("#{@config.key_prefix}:")
        end
      ensure
        @flights_mutex.synchronize { @flights.clear }
      end

      def size : Int32
        return 0 unless @config.enabled?
        @store.size
      end

      # Multi-key operations
      def get_multi(keys : Array(String)) : Hash(String, String?)
        return Hash(String, String?).new unless @config.enabled?

        prefixed_keys = keys.map { |key| prefixed_key(key) }
        result = @store.get_multi(prefixed_keys)

        # Convert back to original keys
        original_result = Hash(String, String?).new
        keys.each_with_index do |key, index|
          original_result[key] = result[prefixed_keys[index]]?
        end
        original_result
      end

      def set_multi(values : Hash(String, String), ttl : Time::Span? = nil) : Bool
        return false unless @config.enabled?

        prefixed_values = Hash(String, String).new
        values.each do |key, value|
          prefixed_values[prefixed_key(key)] = serialize_value(value)
        end

        ttl = ttl || @config.ttl_span
        @store.set_multi(prefixed_values, ttl)
      ensure
        values.each_key { |key| forget_flight(key) }
      end

      # Counter operations
      def increment(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        return unless @config.enabled?
        ttl = ttl || @config.ttl_span

        instrumented("increment", key, nil, ttl) { @store.increment(prefixed_key(key), amount, ttl) }
      ensure
        forget_flight(key)
      end

      def decrement(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
        return unless @config.enabled?
        ttl = ttl || @config.ttl_span

        instrumented("decrement", key, nil, ttl) { @store.decrement(prefixed_key(key), amount, ttl) }
      ensure
        forget_flight(key)
      end

      # Utility methods
      def stats : Hash(String, Int32 | Float64 | String)
        base_stats = Hash(String, Int32 | Float64 | String).new
        base_stats["enabled"] = @config.enabled? ? 1 : 0
        base_stats["store_type"] = @config.store
        base_stats["size"] = size

        if @store.is_a?(MemoryStore)
          memory_stats = @store.as(MemoryStore).stats
          memory_stats.each do |key, value|
            base_stats[key] = value
          end
        end

        base_stats
      end

      # Redis-specific methods (only available when using Redis store)
      def ping : String?
        return unless @config.enabled? && @store.is_a?(RedisStore)
        @store.as(RedisStore).ping
      end

      def redis_info : Hash(String, String)?
        return unless @config.enabled? && @store.is_a?(RedisStore)
        @store.as(RedisStore).info
      end

      # One `fetch` in progress: the fiber that runs it, and its value once it has one.
      private class Flight
        getter owner : Fiber
        property value : String?
        # Closed when the fetch is over; made by the first fiber that waits, as most fetches have none
        property landed : ::Channel(Nil)?

        def initialize(@owner : Fiber)
        end
      end

      # Stampede protection: one fiber fetches a key at a time, and the ones that ask for it meanwhile wait and share its
      # value. Returns that value, or the flight this fiber has to run (`land` ends it); when the one it waited for
      # raised, the next fiber takes over. Both are nil for a fiber that must not wait: the fetch it would wait for is
      # its own, or waits for one of its own (`fetch("a") { fetch("b") }` beside `fetch("b") { fetch("a") }`), and none
      # of them would ever end. That one computes the value beside the other.
      private def join_flight(key : String) : {String?, Flight?}
        fiber = Fiber.current
        loop do
          flight, landed = @flights_mutex.synchronize do
            unless current = @flights[key]?
              return {nil, @flights[key] = Flight.new(fiber)}
            end
            return {nil, nil} if waits_for?(current, fiber)
            @waiting[fiber] = current
            {current, current.landed ||= ::Channel(Nil).new}
          end

          begin
            landed.receive?
          ensure
            @flights_mutex.synchronize { @waiting.delete(fiber) }
          end
          flight.value.try { |value| return {value, nil} }
        end
      end

      # Whether *flight* is run by *fiber*, or by one that waits, through any number of others, for a flight of *fiber*.
      # Every wait is checked before it starts, so the chain has an end.
      private def waits_for?(flight : Flight?, fiber : Fiber) : Bool
        while flight
          return true if flight.owner == fiber
          flight = @waiting[flight.owner]?
        end
        false
      end

      private def land(key : String, flight : Flight) : Nil
        @flights_mutex.synchronize do
          @flights.delete(key) if @flights[key]?.same?(flight)
          flight.landed.try(&.close)
        end
      end

      # After a key was written or deleted: a `fetch` that starts now must not share the value of one that began before.
      private def forget_flight(key : String) : Nil
        @flights_mutex.synchronize { @flights.delete(key) }
      end

      # :nodoc:
      def flights_in_progress : Int32
        @flights_mutex.synchronize { @flights.size }
      end

      private def create_store : Store
        # If caching is disabled, always return a NullStore
        return NullStore.new unless @config.enabled?

        @config.validate!
        case @config.store
        when "memory"
          MemoryStore.new(@config.max_size, @config.ttl_span, @config.cache_cleanup_interval_span)
        when "redis"
          client = @config.redis_client
          url = @config.redis_url
          if client
            RedisStore.new(client, @config.ttl_span)
          elsif url
            RedisStore.new(url, @config.redis_pool_size, @config.redis_timeout_span, @config.ttl_span, @config.redis_operation_timeout_span)
          else
            raise ArgumentError.new("unreachable: validate! rejects a Redis cache without a URL")
          end
        when "null"
          NullStore.new
        else
          raise ArgumentError.new("Unsupported cache store: #{@config.store}")
        end
      end

      private def instrumented(operation : String, key : String, value_size : Int32? = nil, ttl : Time::Span? = nil, &)
        Instrumentation.cache(key, operation, @config.store, key.bytesize, value_size, ttl) { yield }
      end

      private def prefixed_key(key : String) : String
        "#{@config.key_prefix}:#{key}"
      end

      private def serialize_value(value : String) : String
        # For now, just return the value as-is
        # Future: implement compression, JSON serialization, etc.
        value
      end

      private def deserialize_value(value : String) : String
        # For now, just return the value as-is
        # Future: implement decompression, JSON deserialization, etc.
        value
      end
    end
  end
end
