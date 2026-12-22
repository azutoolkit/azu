module Azu
  module HTTP2
    # What HTTP/2 clients of an app are allowed (`config.http2`). It is the `HTTP2::Server::Config` of the http2 shard,
    # whose defaults are kept (100 streams at once per connection, 16 KiB of headers, a minute of idleness, flood
    # budgets), plus the switches below.
    #
    # ```
    # module MyApp
    #   include Azu
    #
    #   configure do |config|
    #     config.http2.max_concurrent_streams = 250
    #     config.http2.idle_timeout = 2.minutes
    #   end
    # end
    # ```
    class Configuration < ::HTTP2::Server::Config
      # `HTTP2_ENABLED=false` keeps a build that requires `azu/http2` on HTTP/1.1.
      property? enabled : Bool = ENV.fetch("HTTP2_ENABLED", "true").strip.downcase != "false"

      # Whether clients may speak HTTP/2 without TLS, starting with the connection preface ("prior knowledge", h2c).
      # Browsers never do; a reverse proxy that speaks HTTP/2 to its backends does. `HTTP2_CLEARTEXT=true`.
      property? cleartext : Bool = ENV.fetch("HTTP2_CLEARTEXT", "false").strip.downcase == "true"

      def initialize
        super
        {% if ::HTTP2::Server::Config.has_method?(:min_transfer_rate) %}
          # the pace HTTP/1.1 clients must keep (`limits.min_body_rate`), here for responses too
          self.min_transfer_rate = ServerLimitsConfiguration.integer("SERVER_MIN_BODY_RATE", min_transfer_rate)
        {% end %}
        self.max_concurrent_streams = ServerLimitsConfiguration.integer("HTTP2_MAX_CONCURRENT_STREAMS", max_concurrent_streams)
      end
    end
  end
end
