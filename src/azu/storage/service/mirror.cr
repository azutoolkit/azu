module Azu
  module Storage
    abstract class Service
      # One service that answers, and others that get a copy: for a second provider, or to move from one to another. Every
      # question goes to the *primary*, and a file is kept once the primary has it.
      #
      # The copies are made by `later`, right away unless it is replaced (with a job, for example). A copy that fails is
      # logged and does not undo the upload; `sync` makes it again.
      class Mirror < Service
        getter primary : Service
        getter mirrors : Array(Service)
        # Called with the key and the content type after each upload and deletion; has to see to it that `sync` runs.
        property later : Proc(String, String?, Nil)?

        def initialize(@primary : Service, mirrors : Enumerable(Service))
          @mirrors = mirrors.map(&.as(Service)).to_a
          raise ArgumentError.new("A mirror needs a service to copy to") if @mirrors.empty?
        end

        def upload(key : String, io : IO, checksum : String? = nil, content_type : String? = nil) : Nil
          @primary.upload(key, io, checksum, content_type)
          changed(key, content_type)
        end

        def download(key : String, range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil
          @primary.download(key, range, &block)
        end

        def delete(key : String) : Nil
          @primary.delete(key)
          changed(key, nil)
        end

        def exist?(key : String) : Bool
          @primary.exist?(key)
        end

        def url(key : String, expires_in : Time::Span, filename : String, disposition : String = "inline", content_type : String? = nil) : String
          @primary.url(key, expires_in, filename, disposition, content_type)
        end

        # The browser sends the file to the primary. The mirrors get it when it is attached; call `sync` to have it before.
        def url_for_direct_upload(key : String, expires_in : Time::Span, content_type : String, content_length : Int64, checksum : String) : DirectUpload
          @primary.url_for_direct_upload(key, expires_in, content_type, content_length, checksum)
        end

        # :nodoc:
        def received(key : String, content_type : String?) : Nil
          changed(key, content_type)
        end

        def durable? : Bool
          @primary.durable?
        end

        # Makes the mirrors have what the primary has: a copy of the file, or no file. Can be called again at any time. Every
        # mirror is tried before the first failure is raised.
        def sync(key : String, content_type : String? = nil) : Nil
          failures = @primary.exist?(key) ? copy(key, content_type) : remove(key)
          failures.first?.try { |failure| raise failure }
        end

        private def changed(key : String, content_type : String?) : Nil
          if later = @later
            later.call(key, content_type)
          else
            sync(key, content_type)
          end
        rescue ex : Error
          Log.error { "A mirror of the #{@primary.name} service is behind: #{ex.message}" }
        end

        # Through a file: the primary gives chunks, and a mirror wants something to read from.
        private def copy(key : String, content_type : String?) : Array(Error)
          failures = [] of Error
          File.tempfile("azu-mirror") do |file|
            @primary.download(key) { |chunk| file.write(chunk) }
            file.flush
            failures = each_mirror do |mirror|
              file.rewind
              mirror.upload(key, file, nil, content_type)
            end
          end.delete
          # Deleted while it was copied: that deletion may have passed the mirrors before the copy came.
          @primary.exist?(key) ? failures : remove(key)
        rescue NotFound
          remove(key)
        end

        private def remove(key : String) : Array(Error)
          each_mirror(&.delete(key))
        end

        private def each_mirror(& : Service ->) : Array(Error)
          @mirrors.compact_map do |mirror|
            yield mirror
            nil
          rescue ex : Error
            ex
          end
        end
      end
    end
  end
end
