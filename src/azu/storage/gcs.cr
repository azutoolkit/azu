require "../cloud/goog4"
require "./object_store"

module Azu
  module Storage
    abstract class Service
      # Google Cloud Storage, through its XML API: `STORAGE_URL=gcs://bucket`, with a service account's key in the file
      # `GOOGLE_APPLICATION_CREDENTIALS` names, or its JSON in `GOOGLE_CREDENTIALS`.
      class GCS < ObjectStore
        def initialize(bucket : String, account : Cloud::GoogleAccount, endpoint : String = "https://storage.googleapis.com")
          super(bucket, URI.parse("#{endpoint.rchop('/')}/#{bucket}"), Cloud::Goog4.new(account))
        end

        def self.from_url(url : URI) : GCS
          raise ArgumentError.new("gcs: takes a bucket and nothing else: gcs://bucket") if url.query.presence || url.path.presence
          new(url.host.to_s, Cloud::GoogleAccount.from_env)
        end

        protected def length_headers(length : Int64) : {HTTP::Headers, HTTP::Headers}
          {HTTP::Headers{"X-Goog-Content-Length-Range" => "#{length},#{length}"}, HTTP::Headers.new}
        end
      end

      register("gcs") { |url| GCS.from_url(url).as(Service) }
    end
  end
end
