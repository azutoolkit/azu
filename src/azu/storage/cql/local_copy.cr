require "file_utils"

module Azu
  module Storage
    # :nodoc:
    # The file of a blob on this machine, for a program that reads it.
    module LocalCopy
      # How many bytes tell what a file is.
      HEAD = 12

      def self.head(blob : Blob) : Bytes
        return Bytes.empty if blob.byte_size <= 0
        head = IO::Memory.new
        blob.download(0_i64..Math.min(blob.byte_size, HEAD).to_i64 - 1) { |chunk| head.write(chunk) }
        head.to_slice
      end

      def self.head(file : IO) : Bytes
        head = Bytes.new(HEAD)
        head[0, file.read_fully?(head) || file.pos.to_i]
      end

      # Yields the path of the copy, alone in a directory that is deleted afterwards.
      def self.open(blob : Blob, & : String -> T) : T forall T
        directory = File.tempname("azu-storage")
        Dir.mkdir(directory, 0o700)
        begin
          source = File.join(directory, "source")
          File.open(source, "w", perm: 0o600) { |file| blob.download { |chunk| file.write(chunk) } }
          yield source
        ensure
          FileUtils.rm_rf(directory)
        end
      end
    end
  end
end
