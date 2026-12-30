require "json"
require "./command"
require "./media_type"

module Azu
  module Storage
    # :nodoc:
    # How FFmpeg's programs are given a file from a stranger: as the type its bytes say, and with no way to open another
    # file or an address.
    module FFmpeg
      private def input(type : MediaType, source : String) : Array(String)
        demuxer = type.demuxer || raise ArgumentError.new("Not for FFmpeg")
        ["-v", "error", "-protocol_whitelist", "file", "-format_whitelist", demuxer, "-f", demuxer, "-i", "file:#{source}"]
      end
    end
  end
end
