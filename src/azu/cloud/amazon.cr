require "digest/sha256"
require "./http"
require "./sigv4"

module Azu
  module Cloud
    # :nodoc:
    # Small answers of Amazon, read whole.
    class Amazon
      EMPTY = Digest::SHA256.hexdigest("")

      class TooLarge < Exception
      end

      def initialize
        @http = Http.new(connect_timeout: 5.seconds, silence: 10.seconds, deadline: 60.seconds)
      end

      # The status and the body, a redirect like any other. Raises `Unavailable` or `Untrusted`, and `TooLarge` past *limit*.
      def get(uri : URI, limit : Int64, headers : HTTP::Headers = HTTP::Headers.new) : {Int32, Bytes}
        @http.exec("GET", uri, headers) do |response|
          content = IO::Memory.new
          response.body_io?.try { |body| IO.copy(body, content, limit + 1) }
          raise TooLarge.new("The answer of #{uri.host} is too large") if content.size > limit
          {response.status_code, content.to_slice}
        end
      end

      # An object of a bucket. The bucket is part of the host, unless a dot in it would not match the certificate.
      def object(bucket : String, key : String, region : String, limit : Int64) : {Int32, Bytes}
        path = key.split('/').join('/') { |segment| Signer.encode(segment) }
        dotted = bucket.includes?('.')
        uri = URI.parse(dotted ? "https://s3.#{region}.amazonaws.com/#{bucket}/#{path}" : "https://#{bucket}.s3.#{region}.amazonaws.com/#{path}")
        headers = SigV4.new(Credentials.from_env, region, "s3").sign("GET", uri, HTTP::Headers.new, EMPTY)
        get(uri, limit, headers)
      end
    end
  end
end
