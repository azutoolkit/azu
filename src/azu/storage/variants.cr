# Smaller copies of images: `require "azu/storage/variants"` after `azu/storage/cql`. Needs vips or ImageMagick.
#
#   user.avatar.variant(resize_to_limit: {200, 200}, format: :webp).redirect_path
require "file_utils"
require "./cql"
require "./transformer"

module Azu
  module Storage
    class Configuration
      # What makes the variants: without one of yours, the program that is installed.
      property transformer : Transformer { Transformer.detect(command) }
      # An image with more pixels, or a larger file, gets no variants. A small file can have very many pixels.
      property max_image_pixels : Int64 = 50_000_000_i64
      property max_image_bytes : Int64 = 100_i64 * 1024 * 1024
    end

    # An image made from the image of a blob. It is made when it is first asked for, and kept.
    class Variant
      # How many bytes tell what an image is.
      private HEAD = 12

      getter blob : Blob
      getter variation : Variation

      def initialize(@blob : Blob, @variation : Variation)
      end

      # The blob of the variant, which is made now unless it is there. Raises `Transformer::Unprocessable` for a file that
      # is no image, and `Command::Busy` when too many are being made.
      def processed : Blob
        processed? || Storage.config.command.slot { processed? || keep }
      end

      # The blob of the variant, if it was made.
      def processed? : Blob?
        VariantRecord.where(blob_id: blob.id!, variation_digest: variation.digest).first.try(&.image.blob?)
      end

      # A path of this app that makes the variant if need be, and goes on to where it is. As `Blob#redirect_path`.
      def redirect_path(disposition : String = "inline", expires_in : Time::Span? = nil) : String
        Storage.signed_path("/variant", RedirectServer::Variants::KIND, claims(disposition), expires_in)
      end

      # A path of this app that makes the variant if need be, and gives the image itself. As `Blob#proxy_path`.
      def proxy_path(disposition : String = "inline", expires_in : Time::Span? = nil) : String
        Storage.signed_path("/variant/proxy", ProxyServer::Variants::KIND, claims(disposition), expires_in)
      end

      private def claims(disposition : String) : Claims
        Claims.new(blob.id!, disposition, variation)
      end

      # Of two that make the same one, the later finds the row of the other, and its own image goes.
      private def keep : Blob
        made = make
        begin
          Attachment.change do
            record = VariantRecord.new(blob.id!, variation.digest)
            record.save!
            record.image.attach(made)
          end
          made
        rescue ex
          discard(made)
          raise ex unless ex.is_a?(::CQL::RecordNotUnique) || ex.is_a?(::CQL::InvalidForeignKey)
          processed? || raise NotFound.new("The image was deleted")
        end
      end

      private def discard(made : Blob) : Nil
        made.purge
      rescue ex
        Log.warn { "A variant that was not attached is kept: #{ex.class.name}" }
      end

      private def make : Blob
        config = Storage.config
        raise Transformer::Unprocessable.new("The file is too large") if blob.byte_size > config.max_image_bytes
        type = image_type
        format = variation.format || Variation::Format.for(type)
        within_directory do |directory|
          source, target = File.join(directory, "source"), File.join(directory, "target.#{format.extension}")
          File.open(source, "w", perm: 0o600) { |file| blob.download { |chunk| file.write(chunk) } }
          width, height = config.transformer.size(source, type)
          raise Transformer::Unprocessable.new("The image has too many pixels") if width.to_i64 * height > config.max_image_pixels
          config.transformer.transform(source, type, target, format, variation)
          File.open(target) { |file| Blob.upload!(file, "#{Path[blob.filename].stem}.#{format.extension}", format.content_type) }
        end
      end

      # By its first bytes, before the rest is fetched.
      private def image_type : ImageType
        head = IO::Memory.new
        blob.download(0_i64..Math.min(blob.byte_size, HEAD).to_i64 - 1) { |chunk| head.write(chunk) } if blob.byte_size > 0
        ImageType.of?(head.to_slice) || raise Transformer::Unprocessable.new("The file is no image that variants can be made of")
      end

      private def within_directory(& : String -> Blob) : Blob
        directory = File.tempname("azu-variant")
        Dir.mkdir(directory, 0o700)
        begin
          yield directory
        ensure
          FileUtils.rm_rf(directory)
        end
      end

      # :nodoc:
      record Claims, id : Int64, disposition : String, variation : Variation do
        include JSON::Serializable
      end

      # :nodoc:
      # Finds the variant of an address in place of a blob.
      module Serving
        protected def find(claims : JSON::Any) : Blob
          wanted = Claims.from_json(claims.to_json)
          blob = Blob.find?(wanted.id) || raise NotFound.new("There is no such blob")
          Variant.new(blob, wanted.variation).processed
        rescue ex : Transformer::Unprocessable
          raise Response::ValidationError.new(ex.message.to_s, code: "unprocessable_image")
        rescue ex : Command::Busy
          raise Response::ServiceUnavailable.new(ex.message.to_s, retry_after: 5)
        end
      end
    end

    class Blob
      # An image made from this one, see `Variation`. Nothing is made yet.
      def variant(*, resize_to_limit : {Int32, Int32}? = nil, resize_to_fill : {Int32, Int32}? = nil, format : Variation::Format? = nil, quality : Int32? = nil) : Variant
        variant(Variation.new(resize_to_limit: resize_to_limit, resize_to_fill: resize_to_fill, format: format, quality: quality))
      end

      def variant(variation : Variation) : Variant
        Variant.new(self, variation)
      end
    end

    class One
      # As `Blob#variant`.
      def variant(*, resize_to_limit : {Int32, Int32}? = nil, resize_to_fill : {Int32, Int32}? = nil, format : Variation::Format? = nil, quality : Int32? = nil) : Variant
        blob.variant(resize_to_limit: resize_to_limit, resize_to_fill: resize_to_fill, format: format, quality: quality)
      end

      def variant(variation : Variation) : Variant
        blob.variant(variation)
      end
    end

    # :nodoc:
    class RedirectServer
      class Variants < RedirectServer
        include Variant::Serving
        KIND = "storage-variant-redirect"

        protected def kind : String
          KIND
        end
      end
    end

    # :nodoc:
    class ProxyServer
      class Variants < ProxyServer
        include Variant::Serving
        KIND = "storage-variant-proxy"

        protected def kind : String
          KIND
        end
      end
    end

    ROUTES << {"/variant", RedirectServer::Variants.new.as(HTTP::Handler)}
    ROUTES << {"/variant/proxy", ProxyServer::Variants.new.as(HTTP::Handler)}
  end
end
