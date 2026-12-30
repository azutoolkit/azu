require "digest/md5"
require "file_utils"

module Azu
  module Storage
    abstract class Service
      # A directory: `STORAGE_URL=disk:storage`. `ab12...` is the file `ab/12/ab12...`, so that no directory grows with
      # the number of files. Only the owner can read them, and nothing serves the directory: keep it outside `public`.
      class Disk < Service
        include Local

        getter root : String

        def initialize(root : String | Path)
          raise ArgumentError.new("disk: needs a directory, for example disk:storage") if root.to_s.blank?
          @root = File.expand_path(root)
        end

        # Written beside the others first and renamed when it is complete and its checksum is right.
        def upload(key : String, io : IO, checksum : String? = nil, content_type : String? = nil) : Nil
          target = path_for(key)
          observe("upload") { put(target, io, checksum) }
        end

        private def put(target : String, io : IO, checksum : String?) : Int64
          draft = File.join(directory(File.join(@root, "tmp")), Random::Secure.hex(16))
          begin
            digest = write(draft, io)
            size = File.size(draft).to_i64
            verify!(digest, checksum)
            directory(File.dirname(target))
            File.rename(draft, target)
            size
          ensure
            File.delete?(draft)
          end
        end

        def download(key : String, range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil
          range.try { |bytes| check_range!(bytes) }
          observe_download(block) { |counted| give(key, range, counted) }
        end

        private def give(key : String, range : Range(Int64, Int64)?, block : Bytes ->) : Nil
          open(key) do |file|
            left = file.size
            if range
              raise ArgumentError.new("The range is not within the file") if range.end >= left
              file.seek(range.begin)
              left = range.end - range.begin + 1
            end
            buffer = Bytes.new(Math.min(left, CHUNK))
            while left > 0
              count = file.read(buffer[0, Math.min(left, buffer.size)])
              raise ServiceError.new("The file became shorter while it was read") if count == 0
              left -= count
              block.call(buffer[0, count])
            end
          end
        end

        def delete(key : String) : Nil
          path = path_for(key)
          observe("delete") do
            File.delete?(path)
            nil
          end
        end

        def exist?(key : String) : Bool
          File.file?(path_for(key))
        end

        def size(key : String) : Int64
          open(key, &.size.to_i64)
        end

        # Where the file of *key* is, whether there is one or not.
        def path_for(key : String) : String
          Storage.check_key!(key)
          # Neither `+` nor `_` as a directory's padding can come from two keys at once: the whole key is the name.
          file = key.gsub('/', '+')
          shard = file.gsub(/[.+]/, '_').ljust(4, '_')
          File.join(@root, shard[0, 2], shard[2, 2], file)
        end

        private def open(key : String, & : File -> T) : T forall T
          file = begin
            File.new(path_for(key))
          rescue File::NotFoundError
            missing!
          end
          begin
            yield file
          ensure
            file.close
          end
        end

        private def write(path : String, io : IO) : String
          digest = Digest::MD5.new
          buffer = Bytes.new(CHUNK)
          File.open(path, "w", perm: 0o600) do |file|
            while (count = io.read(buffer)) > 0
              digest.update(buffer[0, count])
              file.write(buffer[0, count])
            end
            file.fsync
          end
          Base64.strict_encode(digest.final)
        end

        private def directory(path : String) : String
          Dir.mkdir_p(path, 0o700)
          path
        end
      end
    end
  end
end
