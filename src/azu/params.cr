require "http"
require "json"

module Azu
  class Params(Request)
    CONTENT_TYPE     = "Content-Type"
    URL_ENCODED_FORM = "application/x-www-form-urlencoded"
    MULTIPART_FORM   = "multipart/form-data"
    APPLICATION_JSON = "application/json"

    getter path : Hash(String, String)

    @query : HTTP::Params?
    @body : {HTTP::Params, Hash(String, Multipart::File), String?}?

    # A query string and a body with a Content-Type are read now, so one that cannot be read is refused here (400,
    # 413) and the body belongs to the parameters from this point, as it always did. A request with neither has
    # nothing to refuse and nothing to consume: its (empty) query and form are built when they are first asked for,
    # so an endpoint that only reads a path parameter builds neither.
    def initialize(@request : HTTP::Request)
      @path = @request.path_params
      @path.each_value { |value| Text.check(value) }
      query if @request.query.presence
      body if Body.format?(@request)
    end

    def query : HTTP::Params
      @query ||= Form.query(@request)
    end

    def form : HTTP::Params
      body[0]
    end

    def files : Hash(String, Multipart::File)
      body[1]
    end

    def json : String?
      body[2]
    end

    private def body : {HTTP::Params, Hash(String, Multipart::File), String?}
      @body ||= Body.parse(@request)
    end

    # Deletes the temp files of the uploads: the endpoint does it when the request is done, so nothing outlives it.
    def cleanup_files : Nil
      @body.try(&.[1].each_value(&.cleanup))
    end

    # A parameter is looked up in the path, then the query string, then the body: what the URL addresses cannot be
    # changed by a body field of the same name (`POST /users/5` with `id=1` is user 5).
    def [](key)
      self[key]? || raise KeyError.new("Missing parameter: #{key}")
    end

    def []?(key)
      path[key]? || query[key]? || form_value(key)
    end

    # The first of several values, but the last one of a multipart form.
    private def form_value(key) : String?
      Body.multipart?(@request) ? form.fetch_all(key).last? : form[key]?
    end

    def fetch_all(key)
      return [path[key]] if path.has_key? key
      return query.fetch_all(key) if query.has_key? key
      form.fetch_all(key)
    end

    def each(&)
      to_h.each do |k, v|
        yield k, v
      end
    end

    def to_h
      hash = Hash(String, String).new
      hash.merge! form.to_h
      hash.merge! query.to_h
      hash.merge! path
      hash
    end

    # The merged parameters as a URL-encoded query string: a key comes from the path, then the query string, then the
    # body. A repeated key (`tags=a&tags=b`) keeps all its values where the contract declares a list, and the last one
    # otherwise (a checkbox sent after its hidden field).
    def to_query : String
      HTTP::Params.build do |merged|
        form.to_h.each { |key, last| add_values(merged, form, key, last) unless query.has_key?(key) || path.has_key?(key) }
        query.to_h.each { |key, last| add_values(merged, query, key, last) unless path.has_key?(key) }
        path.each { |key, value| merged.add(key, value) }
      end
    end

    private def add_values(merged : URI::Params::Builder, source : HTTP::Params, key : String, last : String) : Nil
      values = source.fetch_all(key)
      if values.size > 1 && ListFields.list?(Request, key.split('[').map(&.rchop(']')))
        values.each { |value| merged.add(key, value) }
      else
        merged.add(key, last)
      end
    end

    # :nodoc:
    # Which form keys `URI::Params::Serializable` reads as lists.
    module ListFields
      # Whether *path*, the names in a key (`["order", "tags", ""]` for `order[tags][]`), leads to an Array property of
      # *type*, through the contracts nested in it.
      def self.list?(type : T.class, path : Array(String)) : Bool forall T
        {% begin %}
          name = path.first?
          {% for ivar in T.instance_vars %}
            {% kinds = ivar.type.union_types.reject { |kind| kind == Nil } %}
            {% if kinds.any? { |kind| kind.name(generic_args: false).stringify == "Array" } %}
              return path.size == 1 || (path.size == 2 && path[1].empty?) if name == {{ ivar.name.stringify }}
            {% elsif kinds.size == 1 && kinds.first < ::URI::Params::Serializable %}
              return list?({{ kinds.first }}, path[1..]) if name == {{ ivar.name.stringify }}
            {% end %}
          {% end %}
          false
        {% end %}
      end
    end

    # Builds the typed request with the standard library's `from_json` and
    # `URI::Params::Serializable.from_www_form`. Input that cannot become a `Request`
    # is the client's mistake, so it is answered with 400 rather than a server error
    # (or 422 / configured status when `c.hygiene.require_json_object` is enabled).
    def typed_request : Request
      hygiene = Azu.current_config.hygiene
      if hygiene.require_json_object?
        return typed_request_with_json_hygiene(hygiene)
      end

      if body = json
        Request.from_json json_with_url_overrides(body)
      else
        Request.from_www_form to_query
      end
    rescue ex : Response::Error
      raise ex
    rescue ex : JSON::Error | URI::SerializableError | Time::Format::Error | ArgumentError
      raise Response::BadRequest.new(ex.message.to_s)
    end

    private def typed_request_with_json_hygiene(hygiene : HygieneConfiguration) : Request
      if !(body = json).nil?
        normalized = normalize_json_object_body!(body, hygiene)
        begin
          Request.from_json json_with_url_overrides(normalized)
        rescue ex : JSON::Error | Time::Format::Error | ArgumentError
          raise Response::ValidationError.new(ex.message.to_s, code: hygiene.non_object_json_code)
        end
      elsif to_query.empty?
        begin
          Request.from_json json_with_url_overrides("{}")
        rescue ex : JSON::Error | Time::Format::Error | ArgumentError
          raise Response::ValidationError.new(ex.message.to_s, code: hygiene.non_object_json_code)
        end
      else
        begin
          Request.from_www_form to_query
        rescue ex : URI::SerializableError | Time::Format::Error | ArgumentError
          raise Response::ValidationError.new(ex.message.to_s, code: hygiene.non_object_json_code)
        end
      end
    end

    private def normalize_json_object_body!(body : String, hygiene : HygieneConfiguration) : String
      trimmed = body.strip
      return "{}" if trimmed.empty? || trimmed == "null"

      parsed = begin
        JSON.parse(trimmed)
      rescue JSON::ParseException
        if hygiene.malformed_json_status == HTTP::Status::UNPROCESSABLE_ENTITY
          raise Response::ValidationError.new(hygiene.malformed_json_message, code: hygiene.malformed_json_code)
        else
          raise Response::BadRequest.new(
            hygiene.malformed_json_message,
            code: hygiene.malformed_json_code
          )
        end
      end

      unless parsed.raw.is_a?(Hash)
        raise Response::ValidationError.new(hygiene.non_object_json_message, code: hygiene.non_object_json_code)
      end

      trimmed
    end

    # The path and the query string win over the body, as for forms. A JSON body is the contract's input, so a key
    # the URL also names is replaced there, keeping the JSON type the body gave it (a number stays a number when the
    # URL value is one). Keys the body does not have are not added: a JSON contract declares what it takes from the
    # body, and only top-level keys are replaced (`{"x":{"id":2}}` keeps `x.id`). Keys are compared decoded
    # (`"\u0069d"` is `id`), a key renamed with `@[JSON::Field(key:)]` is matched by the URL parameter named like the
    # field, and a body in which no key matches is returned as it came (one scan, nothing built). Otherwise the body is
    # rewritten with the same values: numbers keep their raw text (integers beyond Int64, float notation), strings and
    # nested values are re-serialized as equivalent JSON.
    private def json_with_url_overrides(body : String) : String
      return body if path.empty? && query.empty?
      overrides = url_overrides
      return body unless json_object_names_any?(body, overrides)

      pull = JSON::PullParser.new(body)
      JSON.build do |json|
        json.object do
          pull.read_object do |key|
            if value = overrides[key]?
              kind = pull.kind
              pull.skip
              json.field(key) { write_same_type(json, value, kind) }
            else
              json.field(key) { pull.read_raw(json) }
            end
          end
        end
      end
    end

    # :nodoc: for specs
    def json_with_url_overrides_for_spec(body : String) : String
      json_with_url_overrides(body)
    end

    # URL parameters by the JSON key they replace. When `?user_name=` and `?name=` both target a field renamed to
    # `user_name`, the real field name (`name`) wins; within a name the path wins over the query.
    private def url_overrides : Hash(String, String)
      overrides = Hash(String, String).new
      {false, true}.each do |renamed|
        {query.to_h, path}.each do |source|
          source.each do |name, value|
            key = json_key(name)
            overrides[key] = value if (key != name) == renamed
          end
        end
      end
      overrides
    end

    private def json_object_names_any?(body : String, names : Hash(String, String)) : Bool
      pull = JSON::PullParser.new(body)
      return false unless pull.kind.begin_object?
      pull.read_object do |key|
        return true if names.has_key?(key)
        pull.skip
      end
      false
    end

    # The JSON key of the contract field named `name` (its `@[JSON::Field(key:)]`, else the name itself).
    private def json_key(name : String) : String
      {% begin %}
        {% if Request.is_a?(TypeNode) && !Request.instance_vars.empty? %}
          case name
          {% for ivar in Request.instance_vars %}
            {% ann = ivar.annotation(::JSON::Field) %}
            {% if ann && ann[:key] %}
          when {{ ivar.name.stringify }} then {{ ann[:key] }}.to_s
            {% end %}
          {% end %}
          else name
          end
        {% else %}
          name
        {% end %}
      {% end %}
    end

    # Writes the URL `value` as the JSON type `like` the body used; a value that is not one (`abc` for a number, a
    # non-finite float) stays a string, which the contract then refuses.
    private def write_same_type(json : JSON::Builder, value : String, like : JSON::PullParser::Kind) : Nil
      case like
      when .int?
        (number = value.to_i64?) ? json.number(number) : json.string(value)
      when .float?
        number = value.to_f64?
        number && number.finite? ? json.number(number) : json.string(value)
      when .bool?
        value == "true" || value == "false" ? json.bool(value == "true") : json.string(value)
      else
        json.string(value)
      end
    end

    # Custom exception for file upload errors
    class FileUploadError < Exception
      getter field_name : String?
      getter filename : String?

      def initialize(message : String, @field_name : String? = nil, @filename : String? = nil)
        super(message)
      end
    end

    # Raised when a request body or upload goes over the configured size limit
    class TooLarge < FileUploadError
    end

    # :nodoc:
    #
    # Refuses text that no text column, pattern or template can take: bytes that are not UTF-8, on which a `match:` rule
    # raises, and NUL, which PostgreSQL refuses and SQLite's driver reads as the end of the value. Both are the client's
    # mistake (400), found here rather than as a server error wherever the value is first used.
    module Text
      def self.check(value : String) : Nil
        raise Response::BadRequest.new("The request has text that is not valid UTF-8") unless value.valid_encoding?
        refuse_nul if value.to_slice.includes?(0_u8)
      end

      def self.check(params : HTTP::Params) : HTTP::Params
        params.each do |name, value|
          check(name)
          check(value)
        end
        params
      end

      # A NUL is written `\u0000` in JSON, and a raw one is not JSON at all. The document is read only when it has those
      # characters: they may also stand for themselves, after an escaped backslash. `hygiene.allow_json_nul` lets it pass.
      def self.check_json(body : String) : String
        raise Response::BadRequest.new("The request has text that is not valid UTF-8") unless body.valid_encoding?
        refuse_escaped_nul(body) if body.includes?("\\u0000") && !Azu.current_config.hygiene.allow_json_nul?
        body
      end

      private def self.refuse_escaped_nul(body : String) : Nil
        lexer = JSON::Lexer.new(body)
        until (token = lexer.next_token).kind.eof?
          refuse_nul if token.kind.string? && token.string_value.includes?('\0')
        end
      rescue JSON::ParseException
        # Not JSON: whoever parses it answers for that
      end

      private def self.refuse_nul : NoReturn
        raise Response::BadRequest.new("The request has text with a NUL character")
      end
    end

    # Reads request bodies through the configured size limit.
    module Body
      # Parses the body by content type into its form, uploaded files and raw JSON.
      # A body that is too large is answered with 413, any other unreadable one with 400.
      def self.parse(request : HTTP::Request) : {HTTP::Params, Hash(String, Multipart::File), String?}
        no_files = Hash(String, Multipart::File).new

        case sub_type(request)
        when "json"
          raw_json = request.body.try { |body| Text.check_json(read(body)) }
          raw_json = "" if raw_json.nil? && Azu.current_config.hygiene.require_json_object?
          {HTTP::Params.new, no_files, raw_json}
        when "x-www-form-urlencoded"
          {Text.check(Form.parse(request)), no_files, nil}
        when "form-data"
          form, files = Multipart.parse(request)
          check_fields(form, files)
          {form, files, nil}
        else
          {HTTP::Params.new, no_files, nil}
        end
      rescue ex : TooLarge
        raise Response::PayloadTooLarge.new(ex.message.to_s)
      rescue ex : FileUploadError
        raise Response::BadRequest.new(ex.message.to_s)
      rescue MIME::Error
        raise Response::BadRequest.new("Malformed Content-Type header")
      end

      def self.multipart?(request : HTTP::Request) : Bool
        sub_type(request) == "form-data"
      rescue MIME::Error
        false
      end

      # Without a Content-Type there is no body format to parse; this skips building the "text/plain" default
      private def self.sub_type(request : HTTP::Request) : String?
        return unless format?(request)
        sub_type = request.content_type.sub_type
        sub_type.try(&.ends_with?("+json")) ? "json" : sub_type # `application/vnd.api+json` and the like (RFC 6839)
      end

      # A refused request keeps none of its uploads.
      private def self.check_fields(form : HTTP::Params, files : Hash(String, Multipart::File)) : Nil
        Text.check(form)
      rescue ex : Response::BadRequest
        files.each_value(&.cleanup)
        raise ex
      end

      # :nodoc:
      #
      # A body is parsed only when a Content-Type names its format.
      def self.format?(request : HTTP::Request) : Bool
        request.headers.has_key?("Content-Type")
      end

      # An oversized body is refused after at most limit + 1 bytes, instead of buffering all of it first.
      def self.read(io : IO) : String
        limit = Azu.current_config.hygiene.max_body_size || Azu.current_config.upload.max_file_size
        content = IO::Sized.new(io, read_size: limit.to_i64 + 1).gets_to_end
        raise TooLarge.new("Request body exceeds maximum allowed size") if content.bytesize > limit
        content
      end
    end

    module Multipart
      # The body of a multipart request, counted as it is read: more than *limit* bytes raise `TooLarge` at the byte after
      # the limit, whether or not the client declared a length.
      class LimitedBody < IO
        getter count = 0_u64

        def initialize(@io : IO, @limit : UInt64)
        end

        def read(slice : Bytes) : Int32
          allowed = @limit - Math.min(@count, @limit) + 1 # one byte past the limit shows that there is more
          read = @io.read(slice[0, Math.min(slice.size.to_u64, allowed).to_i])
          @count += read
          raise TooLarge.new("Request body exceeds maximum allowed size of #{@limit} bytes") if @count > @limit
          read
        end

        # What the body has buffered, never more than the limit allows plus the byte that shows there is more. The
        # stdlib's `IO::Delimited` (the multipart parser) scans ahead through `peek` and falls back to a byte at a time
        # without it, which is twenty times slower.
        def peek : Bytes?
          data = @io.peek || return
          allowed = (@limit - Math.min(@count, @limit) + 1).to_i64
          data.size <= allowed ? data : data[0, allowed]
        end

        def skip(bytes_count : Int) : Nil
          @io.skip(bytes_count)
          @count += bytes_count.to_u64
          raise TooLarge.new("Request body exceeds maximum allowed size of #{@limit} bytes") if @count > @limit
        end

        def write(slice : Bytes) : NoReturn
          raise IO::Error.new("A request body is read only")
        end

        def close : Nil
          @io.close
          super
        end
      end

      private def self.refuse_declared_length(request : HTTP::Request, limits : UploadConfiguration) : Nil
        length = request.headers["Content-Length"]?.try(&.to_u64?)
        return unless length && length > limits.max_request_size
        raise TooLarge.new("Request body of #{length} bytes exceeds maximum allowed size of #{limits.max_request_size} bytes")
      end

      class File
        getter file : ::File
        getter filename : String?
        getter headers : HTTP::Headers
        getter creation_time : Time?
        getter modification_time : Time?
        getter read_time : Time?
        getter size : UInt64?
        getter temp_path : String

        def initialize(upload)
          @filename = upload.filename
          @headers = upload.headers
          @creation_time = upload.creation_time
          @modification_time = upload.modification_time
          @read_time = upload.read_time
          @size = upload.size

          upload_config = Azu.current_config.upload
          upload_config.prepare

          # Created exclusively (O_EXCL) with mode 0600, in the temp directory, under a name nobody can guess: the
          # client's file name is only a hint in it, reduced to safe characters (`File#filename` keeps the original).
          suffix = @filename && !@filename.try(&.empty?) ? "_#{safe_name(@filename)}" : nil
          @file = ::File.tempfile(prefix: "azu_upload_#{Time.utc.to_unix_ms}_", suffix: suffix, dir: upload_config.temp_dir)
          @temp_path = @file.path
          stream_upload_data(upload.body, upload_config)
        end

        private def safe_name(name : String?) : String
          safe = name.to_s.gsub(/[^A-Za-z0-9._-]/, "_").lstrip('.')
          safe[Math.max(0, safe.size - 80)..]
        end

        private def stream_upload_data(source_io : IO, upload_config : UploadConfiguration)
          buffer = Bytes.new(upload_config.buffer_size)
          total_bytes = 0_u64
          max_size = upload_config.max_file_size

          begin
            while (bytes_read = source_io.read(buffer)) > 0
              total_bytes += bytes_read.to_u64

              # Check size limit
              if total_bytes > max_size
                raise TooLarge.new(
                  "File size exceeds maximum allowed size of #{max_size} bytes",
                  filename: @filename
                )
              end

              # Write buffer to temp file
              @file.write(buffer[0, bytes_read])

              # Yield to other fibers periodically for non-blocking behavior
              Fiber.yield if total_bytes % (upload_config.buffer_size * 10) == 0
            end

            # Flush and rewind file for reading
            @file.flush
            @file.rewind

            # Update size with actual written bytes
            @size = total_bytes
          rescue ex : FileUploadError
            # Clean up temp file on error
            cleanup_temp_file
            raise ex
          rescue ex
            # Clean up temp file on unexpected error
            cleanup_temp_file
            raise FileUploadError.new(
              "Failed to process uploaded file: #{ex.message}",
              filename: @filename
            )
          end
        end

        # Clean up the temporary file
        def cleanup
          cleanup_temp_file
        end

        private def cleanup_temp_file
          if @file && !@file.closed?
            @file.close rescue nil
          end

          if ::File.exists?(@temp_path)
            ::File.delete(@temp_path) rescue nil
          end
        end

        # Finalizer to ensure cleanup
        def finalize
          cleanup_temp_file
        end
      end

      def self.parse(request : HTTP::Request)
        multipart_params = HTTP::Params.new
        files = Hash(String, Multipart::File).new
        limits = Azu.current_config.upload
        refuse_declared_length(request, limits)
        request.body.try { |body| request.body = LimitedBody.new(body, limits.max_request_size) }

        begin
          parts = 0
          file_count = 0
          HTTP::FormData.parse(request) do |upload|
            next unless upload
            parts += 1
            raise TooLarge.new("Too many parts in the request (at most #{limits.max_parts})") if parts > limits.max_parts
            filename = upload.filename
            if filename.is_a?(String) && !filename.empty?
              file_count += 1 # every file counts, whatever the field name
              raise TooLarge.new("Too many files in the request (at most #{limits.max_files})", filename: filename) if file_count > limits.max_files
              begin
                files.delete(upload.name).try(&.cleanup) # a second file under one name replaces the first
                files[upload.name] = File.new(upload: upload)
              rescue ex : FileUploadError
                # Log the error and continue processing other uploads
                Log.for("Azu::Params::Multipart").error(exception: ex) do
                  "Failed to process upload for field '#{upload.name}': #{ex.message}"
                end
                # Re-raise for now - you might want to collect errors and continue
                raise ex
              end
            else
              multipart_params.add(upload.name, Body.read(upload.body))
            end
          end
        rescue ex : FileUploadError
          # Clean up any successfully created files
          files.each_value(&.cleanup)
          raise ex
        rescue ex : IO::TimeoutError
          # The client stopped sending: not a malformed form (`Rescuer` answers 408).
          files.each_value(&.cleanup)
          raise ex
        rescue ex
          # Clean up any successfully created files
          files.each_value(&.cleanup)
          raise FileUploadError.new("Failed to parse multipart form data: #{ex.message}")
        end

        {multipart_params, files}
      end
    end

    module Form
      def self.parse(request : HTTP::Request)
        parse_part(request.body)
      end

      # The query string's parameters: `HTTP::Request#query_params`, which parses at most `upload.max_params` pairs
      # (it answers an empty set past that, so the other readers of the query stay cheap); here that is a 413.
      def self.query(request : HTTP::Request) : HTTP::Params
        params = request.query_params
        raise Response::PayloadTooLarge.new("Too many query parameters (at most #{Azu.current_config.upload.max_params})") if request.query_too_large?
        Text.check(params)
        params
      end

      def self.parse_part(input : IO) : HTTP::Params
        parse_part(Body.read(input))
      end

      def self.parse_part(input : String) : HTTP::Params
        raise TooLarge.new("Form data exceeds maximum allowed size") if input.bytesize > Azu.current_config.upload.max_file_size
        parse_encoded(input)
      end

      # Parses a urlencoded string that is within `upload.max_file_size`, refusing one with more than
      # `upload.max_params` pairs (`TooLarge`). Every parse of a form body goes through here (the router's `_method`
      # override and `Handler::CSRF`'s token field too), so the count is checked before the pairs are allocated.
      def self.parse_encoded(input : String) : HTTP::Params
        raise TooLarge.new("Too many form parameters (at most #{Azu.current_config.upload.max_params})") if too_many?(input)
        HTTP::Params.parse(input)
      end

      # Counted before parsing: each pair costs an allocation, and the count is what a flood of `a=&a=&a=...` grows.
      # `HTTP::Params` splits on `&` and on `;`, so both are counted.
      def self.too_many?(encoded : String) : Bool
        encoded.count { |char| char == '&' || char == ';' } >= Azu.current_config.upload.max_params
      end

      def self.parse_part(input : Nil) : HTTP::Params
        HTTP::Params.parse("")
      end
    end
  end
end
