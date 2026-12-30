require "./ffmpeg"
require "./transformer"

module Azu
  module Storage
    # :nodoc:
    # Reads what a file is: its size, how long it plays, how many pages it has. Text inside a file, such as a title, stays
    # there.
    class Analyzer
      include FFmpeg

      # :nodoc:
      class Probe
        include JSON::Serializable

        getter streams : Array(Stream) = [] of Stream
        getter format : Format?

        class Format
          include JSON::Serializable
          getter duration : String?
        end

        class Stream
          include JSON::Serializable
          getter codec_type : String?
          getter width : Int64?
          getter height : Int64?
          getter disposition : Hash(String, Int64) = {} of String => Int64
          getter side_data_list : Array(SideData) = [] of SideData

          # Not the cover of an album.
          def video? : Bool
            codec_type == "video" && disposition["attached_pic"]? != 1
          end

          # As it is shown: phones record sideways, and say so.
          def size : {Int64, Int64}?
            return unless (width = self.width) && (height = self.height)
            sideways = side_data_list.compact_map(&.rotation).first?.try { |rotation| rotation.round.to_i % 180 != 0 }
            sideways ? {height, width} : {width, height}
          end
        end

        class SideData
          include JSON::Serializable
          getter rotation : Float64?
        end
      end

      ENTRIES = "format=duration:stream=codec_type,width,height:stream_side_data=rotation:stream_disposition=attached_pic"

      def initialize(@command : Command, @transformer : -> Transformer)
      end

      def image(source : String, type : ImageType) : Hash(String, JSON::Any)
        size(@transformer.call.shown_size(source, type))
      rescue Transformer::Unprocessable
        nothing
      end

      def media(source : String, type : MediaType) : Hash(String, JSON::Any)
        type.pdf? ? document(source) : recording(source, type)
      rescue Command::Failed | JSON::ParseException
        nothing
      end

      private def document(source : String) : Hash(String, JSON::Any)
        pages = @command.run("pdfinfo", [source], File.dirname(source)).match(/^Pages:\s+(\d{1,9})$/m)
        pages ? {"pages" => JSON::Any.new(pages[1].to_i64)} : nothing
      end

      private def recording(source : String, type : MediaType) : Hash(String, JSON::Any)
        probe = Probe.from_json(@command.run("ffprobe", ["-show_entries", ENTRIES, "-of", "json"] + input(type, source), File.dirname(source)))
        found = probe.streams.find(&.video?).try(&.size).try { |size| size(size) } || nothing
        seconds = probe.format.try(&.duration).try(&.to_f?)
        found["duration"] = JSON::Any.new(seconds.round(3)) if seconds && seconds.finite? && seconds >= 0
        found
      end

      private def size(size : Tuple) : Hash(String, JSON::Any)
        {"width" => JSON::Any.new(size[0].to_i64), "height" => JSON::Any.new(size[1].to_i64)}
      end

      private def nothing : Hash(String, JSON::Any)
        {} of String => JSON::Any
      end
    end
  end
end
