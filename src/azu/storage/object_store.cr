require "digest/md5"
require "digest/sha256"
require "html"
require "../cloud/sigv4"
require "./storage"

module Azu
  module Storage
    abstract class Service
      # What Amazon S3 and Google Cloud Storage have in common: the same requests, signed by a `Cloud::Signer`.
      #
      # An upload holds one part (`part_size`) in memory. What fits in one is a single request; a longer file is sent in
      # parts and appears when the last one is there. A part is sent again when the provider is busy or cannot be reached.
      abstract class ObjectStore < Service
        MIN_PART  = 5 * 1024 * 1024
        MAX_PARTS = 10_000
        ATTEMPTS  =      3

        getter bucket : String
        # How much is sent in one request; with it the longest file, which is 10,000 parts.
        getter part_size : Int32 = 8 * 1024 * 1024
        # How long a request may stand still.
        property silence : Time::Span = 30.seconds
        # The wait before the second attempt; it doubles.
        property backoff : Time::Span = 200.milliseconds

        def initialize(@bucket : String, @base : URI, @signer : Cloud::Signer)
          raise ArgumentError.new("The name of the bucket is not valid") unless @bucket.matches?(/\A[a-z0-9][a-z0-9._-]{1,220}\z/)
          raise ArgumentError.new("The endpoint starts with https:// or http://") unless @base.scheme.in?("https", "http") && @base.host.presence
          raise ArgumentError.new("The endpoint has no user, query or fragment") if @base.user || @base.password || @base.query || @base.fragment
        end

        def part_size=(size : Int32) : Int32
          raise ArgumentError.new("A part has at least 5 MiB") if size < MIN_PART
          @part_size = size
        end

        # The headers that bind a direct upload to its length, those the browser has to send and those it adds itself.
        protected abstract def length_headers(length : Int64) : {HTTP::Headers, HTTP::Headers}

        def upload(key : String, io : IO, checksum : String? = nil, content_type : String? = nil) : Nil
          address = address(key)
          observe("upload") { put(address, io, checksum, content_type) }
        end

        private def put(address : URI, io : IO, checksum : String?, content_type : String?) : Int64
          headers = HTTP::Headers{"Content-Type" => content_type || "application/octet-stream"}
          digest = Digest::MD5.new
          part = IO::Memory.new
          if fill(part, io, digest) < @part_size
            verify!(Base64.strict_encode(digest.final), checksum)
            send("PUT", address, headers, part.to_slice, &.status_code)
            part.bytesize.to_i64
          else
            upload_parts(address, headers, part, io, digest, checksum)
          end
        end

        def download(key : String, range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil
          range.try { |bytes| check_range!(bytes) }
          address = address(key)
          observe_download(block) { |counted| give(address, range, counted) }
        end

        private def give(address : URI, range : Range(Int64, Int64)?, block : Bytes ->) : Nil
          headers = HTTP::Headers.new
          range.try { |bytes| headers["Range"] = "bytes=#{bytes.begin}-#{bytes.end}" }
          failure = nil
          started = false
          send("GET", address, headers, again: -> { !started }) do |response|
            started = true
            raise ServiceError.new("The #{name} service did not give the range") if range && response.status_code != 206
            each_chunk(response) do |chunk|
              block.call(chunk)
            rescue ex
              failure = ex
              raise ex
            end
          end
        rescue ex : ServiceError
          # What the block raised is the caller's, also when it looks like a broken connection.
          raise failure || ex
        end

        def delete(key : String) : Nil
          address = address(key)
          observe("delete") do
            send("DELETE", address, &.status_code)
            nil
          rescue NotFound
            # Google says so; Amazon does not.
            nil
          end
        end

        def exist?(key : String) : Bool
          send("HEAD", address(key), &.status_code)
          true
        rescue NotFound
          false
        end

        def url(key : String, expires_in : Time::Span, filename : String, disposition : String = "inline", content_type : String? = nil) : String
          params = [{"response-content-disposition", Storage.content_disposition(disposition, filename)}]
          params << {"response-content-type", content_type} if content_type
          @signer.presign("GET", address(key, Cloud::Signer.canonical_query(params)), expires_in).to_s
        end

        def url_for_direct_upload(key : String, expires_in : Time::Span, content_type : String, content_length : Int64, checksum : String) : DirectUpload
          raise ArgumentError.new("The length of a file is not negative") if content_length < 0
          headers = HTTP::Headers{"Content-Type" => content_type, "Content-MD5" => checksum}
          sent, implied = length_headers(content_length)
          headers.merge!(sent)
          signed = headers.dup.merge!(implied)
          url = @signer.presign("PUT", address(key), expires_in, signed)
          DirectUpload.new(url.to_s, headers.to_h.transform_values(&.as(Array(String) | String)).transform_values { |value| value.is_a?(Array) ? value.first : value })
        end

        private def upload_parts(address : URI, headers : HTTP::Headers, part : IO::Memory, io : IO, digest : Digest::MD5, checksum : String?) : Int64
          id = start(address, headers)
          begin
            tags = [] of String
            size = 0_i64
            while part.bytesize > 0
              raise ServiceError.new("The file has more than #{MAX_PARTS} parts: raise part_size") if tags.size == MAX_PARTS
              tags << send_part(address, id, tags.size + 1, part.to_slice)
              size += part.bytesize
              full = part.bytesize == @part_size
              part.clear
              fill(part, io, digest) if full
            end
            verify!(Base64.strict_encode(digest.final), checksum)
            complete(address, id, tags)
            size
          rescue ex
            abandon(address, id)
            raise ex
          end
        end

        private def start(address : URI, headers : HTTP::Headers) : String
          send("POST", with_query(address, "uploads="), headers, Bytes.empty) do |response|
            element(answer(response), "UploadId") || raise ServiceError.new("The #{name} service did not start the upload")
          end
        end

        private def send_part(address : URI, id : String, number : Int32, content : Bytes) : String
          query = Cloud::Signer.canonical_query([{"partNumber", number.to_s}, {"uploadId", id}])
          send("PUT", with_query(address, query), HTTP::Headers.new, content) do |response|
            response.headers["ETag"]? || raise ServiceError.new("The #{name} service did not confirm a part")
          end
        end

        # An error can come with the status 200: the service answers before it is done.
        private def complete(address : URI, id : String, tags : Array(String)) : Nil
          body = String.build do |xml|
            xml << "<CompleteMultipartUpload>"
            tags.each_with_index(1) { |tag, number| xml << "<Part><PartNumber>" << number << "</PartNumber><ETag>" << HTML.escape(tag) << "</ETag></Part>" }
            xml << "</CompleteMultipartUpload>"
          end
          query = Cloud::Signer.canonical_query([{"uploadId", id}])
          send("POST", with_query(address, query), HTTP::Headers{"Content-Type" => "application/xml"}, body.to_slice, again: -> { false }) do |response|
            text = answer(response)
            raise ServiceError.new("The #{name} service did not complete the upload#{code(text)}", retry: true) unless text.includes?("CompleteMultipartUploadResult")
          end
        end

        # Parts that nobody completes cost money until they are deleted.
        private def abandon(address : URI, id : String) : Nil
          send("DELETE", with_query(address, Cloud::Signer.canonical_query([{"uploadId", id}])), &.status_code)
        rescue ex : Error
          Log.warn { "The #{name} service keeps the parts of an upload that failed: #{ex.message}" }
        end

        private def fill(part : IO::Memory, io : IO, digest : Digest::MD5) : Int32
          IO.copy(io, part, @part_size)
          digest.update(part.to_slice)
          part.bytesize
        end

        # One signed request, sent again while *again* allows it. The block gets an answer with a good status.
        private def send(method : String, uri : URI, headers : HTTP::Headers = HTTP::Headers.new, body : Bytes? = nil, again : -> Bool = -> { true }, & : HTTP::Client::Response -> T) : T forall T
          attempt = 0
          loop do
            attempt += 1
            begin
              return request(method, uri, headers.dup, body) { |response| yield response }
            rescue ex : ServiceError
              raise ex unless ex.retry? && attempt < ATTEMPTS && again.call
              sleep @backoff * (2 ** (attempt - 1))
            end
          end
        end

        private def request(method : String, uri : URI, headers : HTTP::Headers, body : Bytes?, & : HTTP::Client::Response -> T) : T forall T
          if body
            headers["Content-Length"] = body.size.to_s
            headers["Content-MD5"] = Storage.checksum(body) unless body.empty? && method == "POST"
          end
          @signer.sign(method, uri, headers, Digest::SHA256.hexdigest(body || Bytes.empty))
          Cloud::Http.new(silence: @silence).exec(method, uri, headers, body) do |response|
            refuse(response) unless response.success?
            yield response
          end
        rescue ex : Cloud::Unavailable
          raise ServiceError.new("The #{name} service: #{ex.message}", retry: true, cause: ex)
        rescue ex : Cloud::Untrusted
          raise ServiceError.new("The #{name} service: #{ex.message}", cause: ex)
        end

        private def refuse(response : HTTP::Client::Response) : NoReturn
          status = response.status_code
          code = code(answer(response))
          missing! if status == 404 && !code.includes?("NoSuchBucket")
          reason = status.in?(401, 403) ? "did not accept the key, or the key may not do this" : "refused"
          passing = status.in?(408, 429) || status >= 500
          reason = "is busy, or had an error of its own" if passing
          raise ServiceError.new("The #{name} service #{reason} (#{status}#{code})", retry: passing)
        end

        # A connection that ends early must not pass for the end of the file.
        private def each_chunk(response : HTTP::Client::Response, & : Bytes ->) : Nil
          return unless io = response.body_io?
          expected = response.headers["Content-Length"]?.try(&.to_i64?)
          received = 0_i64
          buffer = Bytes.new(CHUNK)
          while (count = io.read(buffer)) > 0
            received += count
            yield buffer[0, count]
          end
          raise ServiceError.new("The #{name} service broke off", retry: true) if expected && received != expected
        end

        MAX_ANSWER = 64 * 1024

        private def answer(response : HTTP::Client::Response) : String
          response.body_io?.try { |io| IO::Sized.new(io, MAX_ANSWER).gets_to_end.scrub } || ""
        end

        private def code(text : String) : String
          code = element(text, "Code")
          code && code.matches?(/\A\w{1,64}\z/) ? ", #{code}" : ""
        end

        private def element(xml : String, name : String) : String?
          xml.match(/<#{name}>([^<]+)<\/#{name}>/).try { |match| HTML.unescape(match[1]) }
        end

        # A key has only characters that stand for themselves in an address.
        private def address(key : String, query : String? = nil) : URI
          Storage.check_key!(key)
          uri = @base.dup
          uri.path = "#{@base.path.rchop('/')}/#{key}"
          uri.query = query
          uri
        end

        private def with_query(uri : URI, query : String) : URI
          uri = uri.dup
          uri.query = query
          uri
        end
      end
    end
  end
end
