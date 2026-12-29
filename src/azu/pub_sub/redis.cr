require "redis"
require "./backend"
require "./subscribers"

module Azu
  module PubSub
    # Redis backend: broadcasts reach every node, so Spark views and channels stay in sync
    # across processes.
    #
    # Nothing connects until the first `subscribe` or `broadcast`. One dedicated connection (not taken from
    # the pool) listens on `PSUBSCRIBE <prefix>*`, reconnecting with bounded, jittered backoff, and fans messages
    # out to the local subscribers; publishes go through the shared `Azu::Redis::Client` pool.
    #
    # A link that died without closing (a dropped NAT entry, a firewall) would leave the listener reading for
    # ever. So the backend publishes a heartbeat every `HEARTBEAT` on a channel of its own prefix: a heartbeat
    # that was published and never came back replaces the listener connection. While the listener is away
    # `subscribe` waits for the new subscription, as it does for the first.
    #
    # Built from a URL it acquires the shared client for it (so the cache and presence on the same Redis share
    # its pool); pass a *client* to choose one yourself. A client you pass is yours to close.
    class Redis < Backend
      DEFAULT_PREFIX = "azu:pubsub:"
      MAX_BACKOFF    = 15.seconds
      # Upper bound for connecting and for each publish, so a hung Redis cannot hold a broadcaster
      # indefinitely.
      PUBLISH_TIMEOUT = 5.seconds
      # Pooled connections for publishing when built from a URL: publishes are short, so a few are plenty.
      POOL_SIZE = 2
      # How long the very first `subscribe` waits for Redis to confirm the pattern subscription.
      LISTEN_TIMEOUT = 2.seconds
      # How often the listener's link is checked; a zero span turns the check off.
      HEARTBEAT = 15.seconds
      # The topic of the heartbeat. Subscribers never receive it.
      HEARTBEAT_TOPIC = "\u001fheartbeat"

      # `PUBSUB_REDIS_URL`, then `REDIS_URL`, then localhost.
      def self.default_url : String
        Azu::Redis::Config.url_from_env("PUBSUB_REDIS_URL")
      end

      def initialize(url : String = Redis.default_url, prefix : String = DEFAULT_PREFIX, listen_timeout : Time::Span = LISTEN_TIMEOUT,
                     heartbeat : Time::Span = HEARTBEAT)
        config = Azu::Redis::Config.new(url: url, pool_size: POOL_SIZE, connect_timeout: PUBLISH_TIMEOUT, command_timeout: PUBLISH_TIMEOUT)
        initialize(Azu::Redis.acquire(config), prefix, true, listen_timeout, heartbeat)
      end

      def initialize(@client : Azu::Redis::Client, @prefix : String = DEFAULT_PREFIX, @owned : Bool = false, @listen_timeout : Time::Span = LISTEN_TIMEOUT,
                     @heartbeat : Time::Span = HEARTBEAT)
        # The listener the last heartbeat was published for, and the one that was still waiting for Redis to
        # confirm its subscription at the last tick
        @probed = nil.as(::Redis?)
        @unconfirmed = nil.as(::Redis?)
        @heard = false
        @replaced = 0
        @subscribers = Subscribers.new
        @mutex = Mutex.new
        @listener = nil.as(::Redis?)
        @done = ::Channel(Nil).new
        @listening = false
        @gave_up = false
        @confirmed = ::Channel(Nil).new
        # Reconnections in a row since Redis last confirmed the subscription: what the backoff grows with
        @attempt = 0
      end

      def subscribe(topic : String, &handler : Message ->) : Subscription
        subscription = Subscription.new(topic, self, &handler)
        @subscribers.add(subscription)
        ensure_listening
        await_confirmation
        subscription
      end

      def unsubscribe(subscription : Subscription) : Nil
        @subscribers.remove(subscription)
      end

      # A dead connection is discarded and the publish retried on a fresh one, as `Azu::Redis::Config#retry`
      # allows; a failure past that surfaces.
      def broadcast(topic : String, payload : String) : Nil
        @client.run("publish", retry: true) { |redis| redis.publish(channel_for(topic), payload) }
      end

      # :nodoc: how many times the heartbeat replaced a listener connection that had gone silent.
      def listeners_replaced : Int32
        @mutex.synchronize { @replaced }
      end

      def shutdown : Nil
        return if @done.closed?
        @done.close
        confirm_listening
        listener = @mutex.synchronize { @listener.tap { @listener = nil } }
        listener.try { |connection| @client.release(connection) }
        @subscribers.clear
        @client.close if @owned
      end

      # Until Redis has confirmed the pattern subscription a broadcast would be lost, so `subscribe` returns only
      # after the confirmation (every subscriber, including ones that subscribe at the same moment as the first;
      # once confirmed the wait is instant). If it does not come within the listen timeout, a warning is logged and
      # later subscribers stop waiting until it does, so a Redis that is down costs one wait, not one per subscriber.
      private def await_confirmation : Nil
        return if @done.closed? || @mutex.synchronize { @gave_up }
        select
        when @confirmed.receive?
        when timeout(@listen_timeout)
          give_up
        end
      end

      private def give_up : Nil
        first = @mutex.synchronize { !@gave_up && !@confirmed.closed? && (@gave_up = true) }
        Log.for("Azu::PubSub").warn { "Redis did not confirm the subscription within #{@listen_timeout.total_seconds}s; broadcasts made now may be lost" } if first
      end

      private def confirm_listening : Nil
        @mutex.synchronize do
          @gave_up = false
          @attempt = 0
          @confirmed.close unless @confirmed.closed?
        end
      end

      private def ensure_listening : Nil
        @mutex.synchronize do
          return if @listening || @done.closed?
          @listening = true
          spawn(name: "azu-pubsub-redis") { listen }
          spawn(name: "azu-pubsub-redis-heartbeat") { watch_link } if @heartbeat.positive?
        end
      end

      # Runs until `shutdown`: a dropped connection is retried with exponential backoff, which starts over once Redis
      # has confirmed the subscription (a dropped connection raises, so `listen_once` returning is no sign of health).
      private def listen : Nil
        policy = Azu::Redis::Retry.forever(max: MAX_BACKOFF)
        until @done.closed?
          begin
            listen_once
          rescue ex
            Log.for("Azu::PubSub").warn(exception: ex) { "Redis listener lost, retrying" } unless @done.closed?
          end
          attempt = @mutex.synchronize { @attempt.tap { @attempt += 1 } }
          break unless wait(policy.delay(attempt))
        end
      end

      private def listen_once : Nil
        listener = @client.dedicated(name: "pubsub-listener")
        @mutex.synchronize { @listener = listener }
        begin
          return if @done.closed?
          listener.psubscribe("#{@prefix}*") do |subscription|
            subscription.psubscribe { |_pattern, _count| confirm_listening }
            subscription.pmessage { |_pattern, channel, payload| dispatch(channel, payload) }
          end
        ensure
          forget_listener(listener)
          @client.release(listener)
        end
      end

      # The subscription is gone with its connection: until the next one is confirmed, `subscribe` waits again.
      private def forget_listener(listener : ::Redis) : Nil
        @mutex.synchronize do
          @listener = nil if @listener == listener
          @probed = nil if @probed == listener
          @unconfirmed = nil if @unconfirmed == listener
          @confirmed = ::Channel(Nil).new if @confirmed.closed? && !@done.closed?
        end
      end

      private def dispatch(channel : String, payload : String) : Nil
        @mutex.synchronize { @heard = true }
        topic = channel.lchop(@prefix)
        @subscribers.dispatch(Message.new(topic, payload)) unless topic == HEARTBEAT_TOPIC
      end

      # Runs until `shutdown`. Anything the listener received since the last heartbeat proves the link; a
      # heartbeat Redis accepted and the listener never saw means the link is dead, and closing the connection
      # makes `listen` open a new one.
      private def watch_link : Nil
        while wait(@heartbeat)
          silent = @mutex.synchronize do
            lost = silent_listener
            @probed = nil
            @heard = false
            @replaced += 1 if lost
            lost
          end
          if silent
            Log.for("Azu::PubSub").warn { "Redis listener heard nothing for #{@heartbeat.total_seconds}s, reconnecting" }
            silent.close rescue nil
          end
          probe
        end
      end

      # The caller holds @mutex. The listener to replace: the one a heartbeat was published for and that heard
      # nothing since (not one that took its place meanwhile), or one whose subscription Redis has not confirmed
      # for a whole interval, which a heartbeat cannot reach.
      private def silent_listener : ::Redis?
        listener = @listener
        waiting = listener && !@confirmed.closed? ? listener : nil
        stuck = waiting && waiting == @unconfirmed
        @unconfirmed = stuck ? nil : waiting
        return listener if stuck
        listener if listener && listener == @probed && !@heard
      end

      private def probe : Nil
        return unless listener = @mutex.synchronize { @confirmed.closed? ? @listener : nil }
        @client.run("publish", retry: false) { |redis| redis.publish(channel_for(HEARTBEAT_TOPIC), "") }
        @mutex.synchronize { @probed = listener if @listener == listener && @confirmed.closed? }
      rescue ex
        Log.for("Azu::PubSub").debug(exception: ex) { "Redis heartbeat not published" }
      end

      # false once the backend is shut down.
      private def wait(span : Time::Span) : Bool
        select
        when @done.receive?
          false
        when timeout(span)
          true
        end
      end

      private def channel_for(topic : String) : String
        "#{@prefix}#{topic}"
      end
    end
  end
end
