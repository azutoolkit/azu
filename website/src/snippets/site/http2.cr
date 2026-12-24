require "azu"
require "azu/http2" # the http2 shard, ~> 0.2.0

module MyApp
  include Azu
end

# SSL_CERT and SSL_KEY in the environment: a client that offers h2 gets HTTP/2,
# any other gets HTTP/1.1, on the same port and through the same endpoints.
MyApp.start
