module Azu
  module HTTP3
    # What HTTP/3 clients of an app are allowed (`config.http3`). It is the `HTTP3::Config` of the http3 shard, whose
    # defaults are kept (100 requests at once per connection, 16 KiB of headers, 30 seconds of idleness, flood
    # budgets), plus the switches below.
    #
    # ```
    # module MyApp
    #   include Azu
    #
    #   configure do |config|
    #     config.http3.enabled = true
    #     config.http3.quic.max_streams_bidi = 250_u64
    #   end
    # end
    # ```
    class Configuration < ::HTTP3::Config
      # HTTP/3 is experimental: off unless `HTTP3_ENABLED=true` or `config.http3.enabled = true`.
      property? enabled : Bool = ENV.fetch("HTTP3_ENABLED", "false").strip.downcase == "true"

      # The UDP port, when it is not the port of the TCP listener (`HTTP3_PORT`).
      property port : Int32? = ENV["HTTP3_PORT"]?.try(&.to_i?)

      # The port clients are told to use (`Alt-Svc`), when a proxy or a port mapping makes it differ from the one
      # bound (`HTTP3_ADVERTISED_PORT`).
      property advertised_port : Int32? = ENV["HTTP3_ADVERTISED_PORT"]?.try(&.to_i?)

      # How long a client may remember that this origin speaks HTTP/3 (the `ma` of `Alt-Svc`).
      property alt_svc_max_age : Time::Span = 1.day

      # When clients must prove their address before the server keeps anything for them (a Retry packet, one more
      # round trip): `:never`, `:under_load` (the default) or `:always`.
      property retry : ::QUIC::Server::Retry = ::QUIC::Server::Retry::UnderLoad

      # QUIC connections served at once.
      property max_connections : Int32 = ServerLimitsConfiguration.integer("HTTP3_MAX_CONNECTIONS", 10_000)

      # Keys the address validation tokens and the stateless resets (`HTTP3_SECRET`). Give every instance behind
      # one address the same, so that a client whose packets reach another instance, or a restarted one, is told
      # at once that its connection is gone. Random when unset.
      property secret : String? = ENV["HTTP3_SECRET"]?.presence

      def initialize
        super
        {% if ::HTTP3::Config.has_method?(:min_transfer_rate) %}
          # the pace HTTP/1.1 clients must keep (`limits.min_body_rate`), here for responses too
          self.min_transfer_rate = ServerLimitsConfiguration.integer("SERVER_MIN_BODY_RATE", min_transfer_rate)
        {% end %}
      end

      # :nodoc:
      def secret_bytes : Bytes
        secret.try(&.to_slice) || Random::Secure.random_bytes(32)
      end
    end
  end
end
