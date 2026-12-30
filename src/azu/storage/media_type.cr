require "./storage"

module Azu
  module Storage
    # What a document, a video or a sound is by its first bytes, whatever its name says. A playlist is none of them: it
    # can make a program read other files and addresses.
    enum MediaType
      Pdf
      # MP4, M4A and QuickTime
      Mp4
      # WebM too
      Matroska
      Mp3
      Ogg
      Wav
      Flac

      # Of the first 12 bytes. Ask `ImageType.of?` first: HEIC and AVIF look like MP4.
      def self.of?(head : Bytes) : MediaType?
        return if head.size < 4
        case String.new(head[0, 4])
        when "%PDF"             then return Pdf
        when "OggS"             then return Ogg
        when "fLaC"             then return Flac
        when "\x1A\x45\xDF\xA3" then return Matroska
        end
        sound?(head) || (Mp4 if head.size >= 8 && String.new(head[4, 4]).in?("ftyp", "moov", "mdat", "wide"))
      end

      private def self.sound?(head : Bytes) : MediaType?
        return Wav if head.size >= 12 && String.new(head[0, 4]) == "RIFF" && String.new(head[8, 4]) == "WAVE"
        # A tag, or the 11 bits a frame of layer III starts with
        Mp3 if String.new(head[0, 3]) == "ID3" || (head[0] == 0xFF && head[1] & 0xE6 == 0xE2)
      end

      # The name FFmpeg has for it; nil for what it is not asked about.
      def demuxer : String?
        case self
        in .pdf?                                   then nil
        in .mp4?                                   then "mov"
        in .matroska?, .mp3?, .ogg?, .wav?, .flac? then to_s.downcase
        end
      end

      def video? : Bool
        mp4? || matroska?
      end
    end
  end
end
