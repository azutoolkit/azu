require "./object_store"

module Azu
  module Storage
    abstract class Service
      # Amazon S3 and what speaks its protocol: Cloudflare R2, MinIO.
      #
      # `STORAGE_URL=s3://bucket?region=eu-west-1`, with the key in `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`
      # (`AWS_SESSION_TOKEN` for a temporary one). *region* defaults to `AWS_REGION`; *endpoint* is for the others.
      class S3 < ObjectStore
        def initialize(bucket : String, region : String, credentials : Cloud::Credentials, endpoint : String? = nil)
          raise ArgumentError.new("The region is not valid: eu-west-1, or auto") unless region.matches?(/\A[a-z0-9-]+\z/)
          super(bucket, S3.base(bucket, region, endpoint), Cloud::SigV4.new(credentials, region, "s3"))
        end

        def self.from_url(url : URI) : S3
          params = url.query_params
          unknown = params.map(&.first).uniq! - %w[region endpoint]
          raise ArgumentError.new("s3: takes region and endpoint, not #{unknown.join(", ")}") unless unknown.empty?
          region = params["region"]? || Env.fetch?("AWS_REGION").presence || raise ArgumentError.new("s3: needs a region: s3://bucket?region=eu-west-1")
          new(url.host.to_s, region, Cloud::Credentials.from_env, params["endpoint"]?)
        end

        # :nodoc:
        # A bucket is part of Amazon's host name, unless a dot in it would not match the certificate; elsewhere it is part of
        # the path.
        def self.base(bucket : String, region : String, endpoint : String?) : URI
          return URI.parse("#{endpoint.rchop('/')}/#{bucket}") if endpoint
          bucket.includes?('.') ? URI.parse("https://s3.#{region}.amazonaws.com/#{bucket}") : URI.parse("https://#{bucket}.s3.#{region}.amazonaws.com")
        end

        # A browser sets `Content-Length` itself and lets nobody else.
        protected def length_headers(length : Int64) : {HTTP::Headers, HTTP::Headers}
          {HTTP::Headers.new, HTTP::Headers{"Content-Length" => length.to_s}}
        end
      end

      register("s3") { |url| S3.from_url(url).as(Service) }
    end
  end
end
