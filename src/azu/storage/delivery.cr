require "../byte_range"

module Azu
  module Storage
    # :nodoc:
    # Sends one kept file as the answer to a request: whole, a range of it, or its headers only.
    struct Delivery
      def initialize(@service : Service, @key : String, @size : Int64, @filename : String, @content_type : String,
                     @disposition : String, @cache_control : String, @etag : String? = nil)
      end

      def call(context : HTTP::Server::Context) : Nil
        describe(context.response.headers)
        return context.response.status = :not_modified if current?(context.request)

        context.response.content_type = @content_type
        range = requested_range(context.request)
        return refuse(context.response) if range && !range.satisfiable?

        context.response.content_length = range.try(&.length) || @size
        if range
          context.response.status = :partial_content
          context.response.headers["Content-Range"] = "bytes #{range.first}-#{range.last}/#{@size}"
        end
        send(context, range) unless context.request.method == "HEAD"
      end

      private def describe(headers : HTTP::Headers) : Nil
        headers["Content-Disposition"] = Storage.content_disposition(Storage.safe_disposition(@disposition, @content_type), @filename)
        headers["X-Content-Type-Options"] = "nosniff"
        headers["Accept-Ranges"] = "bytes"
        headers["Cache-Control"] = @cache_control
        @etag.try { |etag| headers["ETag"] = etag }
      end

      private def current?(request : HTTP::Request) : Bool
        return false unless (etag = @etag) && (given = request.headers["If-None-Match"]?)
        given.split(',').any?(&.strip.lchop("W/").in?(etag, "*"))
      end

      # A client that goes on with a file it has a part of names that file's version in `If-Range`; when it is another
      # one by now it gets the whole.
      private def requested_range(request : HTTP::Request) : ByteRange?
        return unless request.method == "GET" && (header = request.headers["Range"]?)
        return if (version = request.headers["If-Range"]?) && version != @etag
        ByteRange.parse(header, @size)
      end

      private def refuse(response : HTTP::Server::Response) : Nil
        response.status = :range_not_satisfiable
        response.headers["Content-Range"] = "bytes */#{@size}"
        response.content_length = 0
      end

      private def send(context : HTTP::Server::Context, range : ByteRange?) : Nil
        @service.download(@key, range.try { |bytes| bytes.first..bytes.last }) { |chunk| context.response.write(chunk) }
      rescue HTTP::Server::ClientError
        # Who asked is gone.
      rescue ex : Storage::Error
        # Once the headers are out nothing else can tell the client: the body ends short of its length
        context.response.abort if context.response.@wrote_headers
        raise ex
      end
    end
  end
end
