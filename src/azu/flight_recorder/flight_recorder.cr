require "../../azu"

module Azu
  # A ring buffer of what came into the app (requests, and job triggers when `azu/flight_recorder/joobq` is
  # loaded), scrubbed of credentials. When a request ends in an unhandled exception the buffer is written out
  # as a Replay Bundle: the inputs that led to the failure, with their timing, for `azu/sim` to run again
  # (`bin/app_sim --replay-bundle FILE`).
  #
  # ```
  # require "azu/flight_recorder"
  #
  # Azu::FlightRecorder.configure do |recorder|
  #   recorder.directory = "tmp/flight"
  #   recorder.capacity = 500
  # end
  #
  # MyApp.start [Azu::Handler::RequestId.new, Azu::FlightRecorder::Handler.new, Azu::Handler::Rescuer.new, ...]
  # ```
  #
  # What a bundle holds is inputs, not state: it replays against the data the simulation seeds, not against
  # the production database. Cookies and credential-looking headers, query parameters and body fields are
  # replaced before anything is stored (`Azu::Env::SENSITIVE`, plus `scrub`); a body that is not JSON or a
  # form, or is larger than `max_body`, is not kept at all. See docs/reference/api/flight-recorder.md.
  module FlightRecorder
    FORMAT = "azu.replay-bundle/1"

    # One recorded input.
    class Input
      include JSON::Serializable

      # "http" or "job"
      getter kind : String
      getter at : Time
      # Milliseconds since the first input of the bundle; set when a bundle is written.
      property offset_ms : Int64 = 0_i64
      @[JSON::Field(emit_null: false)]
      getter request_id : String?
      # http: the verb. job: the job class.
      getter method : String
      # http: the request target. job: the queue.
      getter target : String
      getter headers : Hash(String, String)
      @[JSON::Field(emit_null: false)]
      getter body : String?
      # Why there is no body, when one was sent.
      @[JSON::Field(emit_null: false)]
      getter body_omitted : String?
      # Who sent it, as `Recorder#principal` names them (never a credential).
      @[JSON::Field(emit_null: false)]
      getter principal : String?
      @[JSON::Field(emit_null: false)]
      property status : Int32?

      def initialize(@kind, @at, @method, @target, @headers = {} of String => String, @body = nil, @body_omitted = nil,
                     @request_id = nil, @principal = nil)
      end
    end

    # What is written when something goes wrong.
    class Bundle
      include JSON::Serializable

      getter format : String = FORMAT
      getter azu : String = Azu::VERSION
      getter recorded_at : Time
      # What made the recorder write: an exception class, or the reason given to `dump`.
      getter trigger : String
      @[JSON::Field(emit_null: false)]
      getter message : String?
      @[JSON::Field(emit_null: false)]
      getter request_id : String?
      getter inputs : Array(Input)

      def initialize(@trigger, @message, @request_id, @inputs, @recorded_at = Time.utc)
        first = @inputs.first?.try(&.at)
        @inputs.each { |input| input.offset_ms = first ? (input.at - first).total_milliseconds.to_i64 : 0_i64 }
      end

      def self.read(path : String) : Bundle
        bundle = from_json(File.read(path))
        raise ArgumentError.new("#{path} is a #{bundle.format} file; this azu reads #{FORMAT}") unless bundle.format == FORMAT
        bundle
      end
    end

    # :nodoc:
    #
    # A body whose beginning was read and is given back: the bytes that were read, then the rest of the stream.
    class Rejoined < IO
      def initialize(@head : IO::Memory, @rest : IO)
      end

      def read(slice : Bytes) : Int32
        count = @head.read(slice)
        count == 0 ? @rest.read(slice) : count
      end

      def write(slice : Bytes) : Nil
        raise IO::Error.new("a request body is read-only")
      end
    end

    class Recorder
      SCRUBBED_BODY_TYPES = {"application/json", "application/x-www-form-urlencoded"}

      # Inputs kept; the oldest is dropped when a new one arrives.
      property capacity : Int32 = 256
      # Bodies above this many bytes are not kept.
      property max_body : Int32 = 16_384
      # Where bundles are written.
      property directory : String = "tmp/flight"
      # Bundles kept in `directory`; the oldest files are removed.
      property keep : Int32 = 20
      # At most one bundle per this span, so a failing endpoint under load does not fill the disk.
      property min_interval : Time::Span = 10.seconds
      # More field, header and parameter names to replace, beyond `Azu::Env::SENSITIVE`.
      property scrub : Array(Regex) = [] of Regex
      # Names the sender of a request (a user id, a tenant) for the bundle. Never return a credential.
      property principal : Proc(HTTP::Server::Context, String?)?
      property? enabled : Bool = true

      @inputs = Deque(Input).new
      @mutex = Mutex.new
      @last_dump : Time::Instant?

      def inputs : Array(Input)
        @mutex.synchronize { @inputs.to_a }
      end

      def clear : Nil
        @mutex.synchronize { @inputs.clear }
        @last_dump = nil
      end

      def record(input : Input) : Input
        @mutex.synchronize do
          while @inputs.size >= @capacity
            @inputs.shift
          end
          @inputs << input
        end
        input
      end

      # Records the request of *context*. The body is read here and put back for the app.
      def record(context : HTTP::Server::Context) : Input
        request = context.request
        body, omitted = body_of(request)
        headers = {} of String => String
        request.headers.each { |name, values| headers[name] = scrub_value(name, values.join(", ")) }
        record Input.new("http", Clock.now, request.method, Env.redact_url(scrub_query(request.resource)), headers, body, omitted,
          RequestContext.current_id(context), @principal.try(&.call(context)))
      end

      # Writes the buffer as a bundle and returns its path; nil when the recorder is off, the buffer is empty
      # or a bundle was written less than `min_interval` ago (*force* skips that last check).
      def dump(trigger : String, message : String? = nil, request_id : String? = nil, force : Bool = false, status : Int32? = nil) : String?
        return unless enabled?
        inputs = @mutex.synchronize do
          now = Clock.instant
          last = @last_dump
          next if !force && last && now - last < @min_interval
          next if @inputs.empty?
          @last_dump = now
          # The failing request has not been answered yet when its exception is reported
          @inputs.reverse_each.find { |input| input.request_id == request_id }.try(&.status=(status)) if status && request_id
          @inputs.to_a
        end
        return unless inputs
        bundle = Bundle.new(trigger, message.try { |text| Env.redact_url(text) }, request_id, inputs)
        Dir.mkdir_p(@directory)
        path = File.join(@directory, "bundle-#{bundle.recorded_at.to_s("%Y%m%dT%H%M%S%L")}-#{Random::Secure.hex(3)}.json")
        File.write(path, bundle.to_pretty_json, perm: 0o600)
        prune
        path
      end

      private def prune : Nil
        files = Dir.glob(File.join(@directory, "bundle-*.json")).sort!
        files.first({files.size - @keep, 0}.max).each { |file| File.delete?(file) }
      end

      private def sensitive?(name : String) : Bool
        name.matches?(Env::SENSITIVE) || @scrub.any? { |pattern| name.matches?(pattern) }
      end

      private def scrub_value(name : String, value : String) : String
        sensitive?(name) ? Env::REDACTED : Env.redact_url(value)
      end

      private def scrub_query(resource : String) : String
        return resource if @scrub.empty?
        resource.gsub(Env::QUERY_PAIR) { |pair, match| sensitive?(match[2]) ? "#{match[1]}#{match[2]}=#{Env::REDACTED}" : pair }
      end

      # The scrubbed body and, when there is none to keep, why.
      private def body_of(request : HTTP::Request) : {String?, String?}
        return {nil, nil} unless io = request.body
        type = request.headers["Content-Type"]?.try(&.split(';').first.strip.downcase) || "unknown"
        return {nil, "content type #{type}"} unless SCRUBBED_BODY_TYPES.includes?(type)
        length = request.headers["Content-Length"]?.try(&.to_i64?) || 0_i64
        return {nil, "#{length} bytes"} if length > @max_body

        raw = take_body(request, io)
        return {nil, "more than #{@max_body} bytes"} unless raw
        scrub_body(type, raw)
      end

      # :nodoc:
      #
      # A body without its credentials and, when it cannot be kept, why. *type* is one of `SCRUBBED_BODY_TYPES`.
      def scrub_body(type : String, raw : String) : {String?, String?}
        return {nil, nil} if raw.empty?
        {type == "application/json" ? scrub_json(raw) : scrub_form(raw), nil}
      rescue JSON::ParseException
        {nil, "not valid JSON"}
      end

      # Reads the body and puts it back for the app. One byte past the limit is read, so a body without a
      # length that turns out larger goes back whole; nil then.
      private def take_body(request : HTTP::Request, io : IO) : String?
        head = Bytes.new(@max_body + 1)
        filled = 0
        while filled < head.size
          count = io.read(head[filled..])
          break if count == 0
          filled += count
        end
        if filled > @max_body
          request.body = Rejoined.new(IO::Memory.new(head[0, filled]), io)
          return
        end
        raw = String.new(head[0, filled])
        request.body = IO::Memory.new(raw)
        raw
      end

      private def scrub_form(raw : String) : String
        HTTP::Params.build do |form|
          HTTP::Params.parse(raw) { |name, value| form.add(name, scrub_value(name, value)) }
        end
      end

      private def scrub_json(raw : String) : String
        JSON.build { |json| scrub_json(JSON.parse(raw), json) }
      end

      private def scrub_json(value : JSON::Any, json : JSON::Builder) : Nil
        if object = value.as_h?
          json.object do
            object.each do |name, inner|
              json.field(name) { sensitive?(name) ? json.string(Env::REDACTED) : scrub_json(inner, json) }
            end
          end
        elsif array = value.as_a?
          json.array { array.each { |inner| scrub_json(inner, json) } }
        elsif text = value.as_s?
          json.string(Env.redact_url(text))
        else
          value.to_json(json)
        end
      end
    end

    class_getter recorder = Recorder.new
    @@subscribed = false

    def self.configure(& : Recorder ->) : Recorder
      yield recorder
      recorder
    end

    # Writes the buffer out now, whatever happened last (an invariant the app checks itself, an alert).
    def self.dump(reason : String, message : String? = nil) : String?
      recorder.dump(reason, message, RequestContext.current_id, force: true)
    end

    # :nodoc:
    #
    # Subscribes to unhandled exceptions, once. The handler does it when it is built.
    def self.subscribe : Nil
      return if @@subscribed
      @@subscribed = true
      Instrumentation.on_exception do |report|
        recorder.dump(report.exception_class, report.message, RequestContext.current_id, status: report.status)
      rescue ex
        Log.for("azu.flight_recorder").warn(exception: ex) { "could not write a replay bundle" }
      end
    end

    # Records every request that passes. Mount it after `Handler::RequestId` (so the input carries the id)
    # and before `Handler::Rescuer` (so the status of a failed request is recorded too).
    class Handler
      include HTTP::Handler

      def initialize(@recorder : Recorder = FlightRecorder.recorder)
        FlightRecorder.subscribe
      end

      def call(context : HTTP::Server::Context)
        return call_next(context) unless @recorder.enabled?
        input = @recorder.record(context)
        begin
          call_next(context)
        ensure
          input.status = context.response.status_code
        end
      end
    end
  end
end
