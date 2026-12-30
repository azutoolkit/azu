module Azu
  module Storage
    abstract class Service
      # Keeps files in the process, for specs: the default in the test environment.
      class Memory < Service
        include Local

        @files = {} of String => Bytes
        @lock = Mutex.new

        def upload(key : String, io : IO, checksum : String? = nil, content_type : String? = nil) : Nil
          Storage.check_key!(key)
          observe("upload") do
            content = io.getb_to_end
            verify!(Storage.checksum(content), checksum)
            @lock.synchronize { @files[key] = content }
            content.size.to_i64
          end
        end

        def download(key : String, range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil
          Storage.check_key!(key)
          observe_download(block) { |counted| give(key, range, counted) }
        end

        private def give(key : String, range : Range(Int64, Int64)?, block : Bytes ->) : Nil
          content = @lock.synchronize { @files[key]? } || missing!
          if range
            check_range!(range)
            raise ArgumentError.new("The range is not within the file") if range.end >= content.size
            content = content[range.begin..range.end]
          end
          offset = 0
          while offset < content.size
            size = Math.min(CHUNK, content.size - offset)
            block.call(content[offset, size])
            offset += size
          end
        end

        def delete(key : String) : Nil
          Storage.check_key!(key)
          observe("delete") do
            @lock.synchronize { @files.delete(key) }
            nil
          end
        end

        def exist?(key : String) : Bool
          Storage.check_key!(key)
          @lock.synchronize { @files.has_key?(key) }
        end

        def size(key : String) : Int64
          Storage.check_key!(key)
          @lock.synchronize { @files[key]?.try(&.size.to_i64) } || missing!
        end

        # The keys it has, for what a spec wants to know about them.
        def keys : Array(String)
          @lock.synchronize { @files.keys }
        end

        def clear : Nil
          @lock.synchronize { @files.clear }
        end

        def durable? : Bool
          false
        end
      end
    end
  end
end
