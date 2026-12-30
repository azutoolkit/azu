require "./command"

module Azu
  module Storage
    # Makes an image of a file that is none, for its variants. `require "azu/storage/previews"` brings those for PDFs and
    # videos; one of yours goes first with `config.storage.previewers.unshift(mine)`.
    abstract class Previewer
      # :nodoc:
      DEFAULTS = [] of Command -> Previewer

      # Whether it can do this file, by its first 12 bytes.
      abstract def accepts?(head : Bytes) : Bool

      # Writes a JPEG, PNG or WebP of the file *source* to *target*. Both are in a directory of their own, which is deleted
      # afterwards. Raises `Transformer::Unprocessable` for a file it cannot read.
      abstract def preview(source : String, target : String) : Nil
    end

    class Configuration
      # The first that accepts a file makes the image for its variants.
      property previewers : Array(Previewer) { Previewer::DEFAULTS.map(&.call(command)) }
      # A larger document, video or sound is neither shown nor analyzed.
      property max_preview_bytes : Int64 = 500_i64 * 1024 * 1024
    end
  end
end
