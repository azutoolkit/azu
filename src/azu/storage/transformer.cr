require "json"
require "digest/sha256"
require "./storage"
require "./command"

module Azu
  module Storage
    # What a file is by its first bytes, whatever its name says. The images a `Transformer` is given are one of these.
    enum ImageType
      Jpeg
      Png
      Gif
      Webp
      Heic
      Avif

      def self.of?(head : Bytes) : ImageType?
        return Jpeg if at?(head, 0, "\xFF\xD8\xFF")
        return Png if at?(head, 0, "\x89PNG\r\n\x1A\n")
        return Gif if at?(head, 0, "GIF87a") || at?(head, 0, "GIF89a")
        return Webp if at?(head, 0, "RIFF") && at?(head, 8, "WEBP")
        of_brand?(String.new(head[8, 4])) if at?(head, 4, "ftyp") && head.size >= 12
      end

      private def self.of_brand?(brand : String) : ImageType?
        case brand
        when "avif", "avis"                                                 then Avif
        when "heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1" then Heic
        end
      end

      private def self.at?(head : Bytes, offset : Int32, signature : String) : Bool
        head.size >= offset + signature.bytesize && head[offset, signature.bytesize] == signature.to_slice
      end
    end

    # What a variant is made like: a size, a format, or both.
    struct Variation
      include JSON::Serializable

      enum Format
        Jpeg
        Png
        Webp

        def extension : String
          jpeg? ? "jpg" : to_s.downcase
        end

        def content_type : String
          "image/#{to_s.downcase}"
        end

        # The format of a variant that names none: the image's own, or one that every browser shows.
        def self.for(type : ImageType) : Format
          case type
          in .jpeg?, .heic?, .avif? then Jpeg
          in .png?, .gif?           then Png
          in .webp?                 then Webp
          end
        end
      end

      # The longest side a variant can have.
      MAX_SIDE = 10_000

      # Width and height.
      getter size : {Int32, Int32}?
      # Whether the image is cut to the `size`, and made larger for it; else it fits inside.
      getter? fill : Bool
      getter format : Format?
      getter quality : Int32?

      # *resize_to_limit*: fits inside this width and height, and is never made larger. *resize_to_fill*: has exactly this
      # width and height, and what is too much is cut off around the middle. *quality*, 1 to 100, is for JPEG and WebP.
      def initialize(*, resize_to_limit : {Int32, Int32}? = nil, resize_to_fill : {Int32, Int32}? = nil, @format : Format? = nil, @quality : Int32? = nil)
        raise ArgumentError.new("Give resize_to_limit or resize_to_fill, not both") if resize_to_limit && resize_to_fill
        @size = resize_to_fill || resize_to_limit
        @fill = !resize_to_fill.nil?
        raise ArgumentError.new("A variant needs a size, a format or a quality") unless @size || @format || @quality
        @size.try { |size| raise ArgumentError.new("Width and height are 1 to #{MAX_SIDE}") unless size.all?(1..MAX_SIDE) }
        @quality.try { |quality| raise ArgumentError.new("quality is 1 to 100") unless quality.in?(1..100) }
      end

      # The same for the same variation, and for no other.
      def digest : String
        Digest::SHA256.hexdigest(to_json)
      end
    end

    TOOLS << Tool.new("images", "libvips-tools or imagemagick", ["vips", "magick", "convert"])

    # Makes images from images. Set your own with `config.storage.transformer`; without one it is the program that is
    # installed, `vips` or ImageMagick.
    abstract class Transformer
      # The file is no image of a known type, or one that cannot be processed.
      class Unprocessable < Error
      end

      # Width and height of the image in the file *source*, without decoding it.
      abstract def size(source : String, type : ImageType) : {Int32, Int32}

      # As `size`, but with the orientation of a photo: as wide and high as it is shown.
      def shown_size(source : String, type : ImageType) : {Int32, Int32}
        width, height = size(source, type)
        sideways?(source, type) ? {height, width} : {width, height}
      end

      # Whether the image says that it has to be turned by a quarter.
      protected def sideways?(source : String, type : ImageType) : Bool
        false
      end

      # Writes the image in *source* to the file *target* as *variation* says, in *format*: upright, only its first frame,
      # and without its metadata, which can say where a photo was taken.
      abstract def transform(source : String, type : ImageType, target : String, format : Variation::Format, variation : Variation) : Nil

      # The one for what is installed. Raises `Command::Missing`.
      def self.detect(command : Command) : Transformer
        return Vips.new(command) if Process.find_executable("vips") && Process.find_executable("vipsheader")
        return ImageMagick.new(command) if Process.find_executable("magick")
        return ImageMagick.new(command, "convert", ["identify"]) if Process.find_executable("convert") && Process.find_executable("identify")
        raise Command::Missing.new("Variants need a program for images: install vips (libvips-tools on Debian and Ubuntu) or ImageMagick")
      end

      # :nodoc:
      # One that has a program do it.
      abstract class Program < Transformer
        def initialize(@command : Command)
        end

        private def run(program : String, arguments : Array(String), source : String, environment = {} of String => String) : String
          @command.run(program, arguments, File.dirname(source), environment)
        rescue ex : Command::Failed
          raise Unprocessable.new(ex.message, ex)
        end

        private def parse_size(said : String, pattern : Regex) : {Int32, Int32}
          found = said.match(pattern)
          width, height = found.try(&.[1].to_i?), found.try(&.[2].to_i?)
          raise Unprocessable.new("The size of the image cannot be read") unless width && height
          {width, height}
        end
      end

      # libvips' own program: fast, and small in memory.
      class Vips < Program
        # Loaders that libvips itself does not trust with files from strangers stay off, with 8.13 and later.
        ENVIRONMENT = {"VIPS_BLOCK_UNTRUSTED" => "1", "VIPS_CONCURRENCY" => "2"}
        # "No size": only ever made smaller.
        ANY = 10_000_000

        def size(source : String, type : ImageType) : {Int32, Int32}
          parse_size(run("vipsheader", [source], source, ENVIRONMENT), /: (\d{1,9})x(\d{1,9}) /)
        end

        protected def sideways?(source : String, type : ImageType) : Bool
          run("vipsheader", ["-f", "orientation", source], source, ENVIRONMENT).strip.in?("5", "6", "7", "8")
        rescue Unprocessable # it says nothing about it
          false
        end

        def transform(source : String, type : ImageType, target : String, format : Variation::Format, variation : Variation) : Nil
          width, height = variation.size || {ANY, ANY}
          options = ["strip"]
          options << "Q=#{variation.quality}" if variation.quality && !format.png?
          options << "background=255" if format.jpeg?
          arguments = ["thumbnail", source, "#{target}[#{options.join(',')}]", width.to_s, "--height", height.to_s, "--export-profile", "srgb"]
          arguments.concat(variation.fill? ? ["--size", "both", "--crop", "centre"] : ["--size", "down"])
          run("vips", arguments, source, ENVIRONMENT)
        end
      end

      # ImageMagick 7 (`magick`), or 6 (`convert` and `identify`).
      class ImageMagick < Program
        LIMITS = %w[-limit memory 256MiB -limit map 512MiB -limit disk 1GiB -limit thread 2]

        def initialize(command : Command, @convert : String = "magick", @identify : Array(String) = ["magick", "identify"])
          super(command)
        end

        def size(source : String, type : ImageType) : {Int32, Int32}
          parse_size(identify("%w %h\n", source, type), /\A(\d{1,9}) (\d{1,9})$/)
        end

        protected def sideways?(source : String, type : ImageType) : Bool
          identify("%[orientation]", source, type).strip.in?("LeftTop", "RightTop", "RightBottom", "LeftBottom")
        end

        private def identify(format : String, source : String, type : ImageType) : String
          run(@identify.first, @identify[1..] + ["-ping", "-format", format, input(source, type)], source)
        end

        def transform(source : String, type : ImageType, target : String, format : Variation::Format, variation : Variation) : Nil
          arguments = LIMITS + [input(source, type), "-auto-orient"]
          if size = variation.size
            box = size.join('x')
            arguments.concat(variation.fill? ? ["-resize", "#{box}^", "-gravity", "center", "-crop", "#{box}+0+0", "+repage"] : ["-resize", "#{box}>"])
          end
          arguments.concat(%w[-background white -alpha remove]) if format.jpeg?
          arguments << "-strip"
          arguments.concat(["-quality", variation.quality.to_s]) if variation.quality && !format.png?
          run(@convert, arguments << "#{format.to_s.downcase}:#{target}", source)
        end

        # With its type in front, ImageMagick does not guess; only the first frame.
        private def input(source : String, type : ImageType) : String
          "#{type.to_s.downcase}:#{source}[0]"
        end
      end
    end

    class Configuration
      # What makes the variants: without one of yours, the program that is installed.
      property transformer : Transformer { Transformer.detect(command) }
      # An image with more pixels, or a larger file, gets no variants. A small file can have very many pixels.
      property max_image_pixels : Int64 = 50_000_000_i64
      property max_image_bytes : Int64 = 100_i64 * 1024 * 1024
    end
  end
end
