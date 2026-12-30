# What a kept file is, in its metadata: `require "azu/storage/analysis"` after `azu/storage/cql`. Images need vips or
# ImageMagick, videos and sounds FFmpeg's `ffprobe`, PDFs Poppler's `pdfinfo`.
require "./cql"
require "./cql/local_copy"
require "./analyzer"
require "./previewer"

module Azu
  module Storage
    TOOLS << Tool.new("pages of PDFs", "poppler-utils", ["pdfinfo"])
    TOOLS << Tool.new("size and duration of videos and sounds", "ffmpeg", ["ffprobe"])

    class Blob
      # Reads the file and adds to `metadata` what it finds: `width` and `height` of an image or a video as it is shown,
      # `duration` in seconds, `pages` of a PDF, and always `analyzed`. The rest of the metadata stays.
      #
      # A file it cannot read is analyzed too, and has nothing but that. Raises `Command::Busy` when too many programs run,
      # and `Command::Missing` when the one for this file is not installed.
      def analyze : self
        remember(Storage.config.command.slot { findings }.merge({"analyzed" => JSON::Any.new(true)}))
        self
      end

      def analyzed? : Bool
        metadata.as_h?.try(&.["analyzed"]?) == true
      end

      private def findings : Hash(String, JSON::Any)
        config = Storage.config
        analyzer = Analyzer.new(config.command, -> { config.transformer })
        head = LocalCopy.head(self)
        if image = ImageType.of?(head)
          return measured { |source| analyzer.image(source, image) } if byte_size <= config.max_image_bytes
        elsif media = MediaType.of?(head)
          return measured { |source| analyzer.media(source, media) } if byte_size <= config.max_preview_bytes
        end
        {} of String => JSON::Any
      end

      private def measured(& : String -> Hash(String, JSON::Any)) : Hash(String, JSON::Any)
        found = {} of String => JSON::Any
        LocalCopy.open(self) do |source|
          Storage.observe("analyze", service_name) do
            found = yield source
            byte_size
          end
        end
        found
      rescue Transformer::Unprocessable | Command::Failed | JSON::ParseException # the file cannot be read
        {} of String => JSON::Any
      end

      # Adds to what the row has by now, which another process may have changed.
      private def remember(found : Hash(String, JSON::Any)) : Nil
        Attachment.change do |schema|
          rows = self.class.where(id: id!)
          rows = rows.lock if schema.dialect.supports_row_locks?
          row = rows.first || raise NotFound.new("The file was deleted")
          kept = row.metadata.as_h? || raise Storage::Error.new("The metadata of the file is no object, and nothing can be added to it")
          self.metadata = JSON::Any.new(kept.merge(found))
          self.class.where(id: id!).update_all(metadata: metadata)
        end
      end
    end
  end
end
