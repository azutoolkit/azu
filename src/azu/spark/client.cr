require "digest/sha256"
require "http/server"
require "../script_asset"

module Azu
  module Spark
    # The browser half of Spark. The script ships inside the shard (embedded at compile time),
    # is served by the application itself and is never loaded from a CDN, so the version in the
    # browser always matches the protocol version of the server.
    module Client
      SOURCE = {{ read_file("#{__DIR__}/client/azu_spark.js") }}

      # Content hash, used as cache buster: the URL changes exactly when the script does.
      VERSION = Digest::SHA256.hexdigest(SOURCE)[0, 12]

      ETAG = %("#{VERSION}")

      # Serves the script, as `ScriptAsset` does.
      class Asset < ScriptAsset
        def initialize
          super(SOURCE, VERSION)
        end
      end
    end
  end
end
