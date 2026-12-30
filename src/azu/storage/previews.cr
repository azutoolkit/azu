# Images of PDFs and videos: `require "azu/storage/previews"`, and `variant` takes them like photos. Needs Poppler's
# `pdftoppm` for PDFs and `ffmpeg` for videos.
require "./variants"
require "./ffmpeg"

module Azu
  module Storage
    TOOLS << Tool.new("images of PDFs", "poppler-utils", ["pdftoppm"])
    TOOLS << Tool.new("images of videos", "ffmpeg", ["ffmpeg"])

    abstract class Previewer
      # The first page of a PDF, with Poppler.
      class Poppler < Previewer
        # The longer side of the image, whatever size the page says it has.
        SIDE = 2000

        def initialize(@command : Command)
        end

        def accepts?(head : Bytes) : Bool
          MediaType.of?(head) == MediaType::Pdf
        end

        def preview(source : String, target : String) : Nil
          @command.run("pdftoppm", ["-png", "-singlefile", "-f", "1", "-l", "1", "-scale-to", SIDE.to_s, source, target], File.dirname(source))
          File.rename("#{target}.png", target)
        rescue Command::Failed | File::NotFoundError
          raise Transformer::Unprocessable.new("The PDF cannot be shown")
        end
      end

      # A frame of a video, one second after its start, with FFmpeg.
      class FFmpeg < Previewer
        include Storage::FFmpeg

        def initialize(@command : Command)
        end

        def accepts?(head : Bytes) : Bool
          MediaType.of?(head).try(&.video?) || false
        end

        def preview(source : String, target : String) : Nil
          type = File.open(source) { |file| MediaType.of?(LocalCopy.head(file)) } || raise Transformer::Unprocessable.new("The file is no video")
          frame(type, source, target, "0") unless later_frame?(type, source, target)
          raise Transformer::Unprocessable.new("The video has no picture") unless File.exists?(target)
        rescue Command::Failed
          raise Transformer::Unprocessable.new("The video cannot be shown")
        end

        # False when the video is shorter than that: up to version 6 FFmpeg then writes nothing, a later one fails.
        private def later_frame?(type : MediaType, source : String, target : String) : Bool
          frame(type, source, target, "1")
          File.exists?(target)
        rescue ex : Command::Failed
          raise ex if ex.is_a?(Command::TimedOut)
          false
        end

        private def frame(type : MediaType, source : String, target : String, second : String) : Nil
          pixels = Storage.config.max_image_pixels.clamp(1, Int32::MAX).to_s
          @command.run("ffmpeg", ["-nostdin", "-threads", "2", "-max_pixels", pixels, "-ss", second] + input(type, source) +
                                 ["-map", "0:v:0", "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "3", "-f", "image2", "-update", "1", "file:#{target}"], File.dirname(source))
        end
      end

      DEFAULTS << ->(command : Command) { Poppler.new(command).as(Previewer) }
      DEFAULTS << ->(command : Command) { FFmpeg.new(command).as(Previewer) }
    end
  end
end
