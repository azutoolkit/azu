require "./client"

module Azu
  module AI
    # HTTPS to the provider: certificates checked, no redirects followed, retries when it is busy, one deadline over all.
    class Http < Client
      MAX_BODY = 16 * 1024 * 1024
      # What a provider calls an error that passes, in the events of a stream.
      PASSING = /overloaded|rate_limit|timeout|unavailable|api_error|server_error|internal/i
      @endpoint : URI

      # *endpoint* is where requests go instead of the provider's address; for specs.
      def initialize(@config : Configuration, endpoint : URI? = nil)
        @endpoint = endpoint || @config.endpoint
      end

      def ask(request : Request) : Reply
        key = @config.api_key
        headers, body = compose(request, key)
        handle = Handle.new
        retrying(@config.deadline, handle, -> { true }) do |time|
          exchange(headers, body, time, time, handle, Outside.new) { |response| whole(response, request, key) }
        end
      end

      # Tries again only until the first piece was given: after that somebody has read it.
      def stream(request : Request, handle : Handle, & : String ->) : Reply
        key = @config.api_key
        headers, body = compose(request, key, stream: true)
        given = false
        retrying(@config.stream_deadline, handle, -> { !given }) do |time|
          outside = Outside.new
          exchange(headers, body, time, Math.min(time, @config.deadline), handle, outside) do |response|
            pieces(response, request, key, handle) do |text|
              given = outside.running = true
              yield text
              outside.running = false
            end
          end
        end
      end

      private def pieces(response : HTTP::Client::Response, request : Request, key : Key?, handle : Handle, & : String ->) : Reply
        if response.status_code == 200 && response.mime_type.try(&.media_type) == "text/event-stream"
          return follow(ServerEvents.new(response.body_io), reader(request, handle), key, handle) { |text| yield text }
        end
        # An error, or a server that knows no streams.
        reply = whole(response, request, key)
        handle.tokens_in, handle.tokens_out = reply.answer.tokens_in, reply.answer.tokens_out
        yield reply.answer.text unless reply.answer.text.empty?
        reply
      end

      private def provider : Provider
        @config.provider
      end

      private def reader(request : Request, handle : Handle) : Reader
        provider.anthropic? ? Anthropic::Reader.new(request.model, handle) : ChatCompletions::Reader.new(request.model, handle)
      end

      private def compose(request : Request, key : Key?, stream : Bool = false) : Tuple(HTTP::Headers, String)
        headers, body = if provider.anthropic?
                          {Anthropic.headers(key, request, @config.fallback?), Anthropic.body(request, @config.fallback?, stream)}
                        else
                          {ChatCompletions.headers(key), ChatCompletions.body(request, provider, stream)}
                        end
        headers["user-agent"] = "azu"
        headers["host"] = @endpoint.port ? "#{host}:#{port}" : host
        {headers, body}
      end

      # Runs the block with the time that is left, again while the provider is busy and *again* allows it.
      private def retrying(limit : Time::Span, handle : Handle, again : -> Bool, & : Time::Span -> Reply) : Reply
        started = Clock.instant
        attempt = 0
        loop do
          return yield limit - (Clock.instant - started)
        rescue ex : Unavailable
          wait = ex.retry_after || (2 ** attempt).seconds * (0.5 + rand / 2)
          left = limit - (Clock.instant - started)
          raise ex if !again.call || attempt >= @config.retries || wait > @config.max_wait || wait >= left
          attempt += 1
          handle.pause(wait)
        end
      end

      # Whether the caller's block is running. What it raises is not the provider's doing and passes unchanged.
      private class Outside
        property? running = false
      end

      # One request on a connection of its own, which ends after *time*, or when nothing arrives for *silence*.
      private def exchange(headers : HTTP::Headers, body : String, time : Time::Span, silence : Time::Span, handle : Handle,
                           outside : Outside, & : HTTP::Client::Response -> Reply) : Reply
        handle.check
        raise late unless time.positive?
        started = Time.instant
        timed_out = false
        done = ::Channel(Nil).new
        socket = connect(time, silence)
        handle.holding(socket) do
          Azu.spawn_scoped("azu-ai-deadline") do
            select
            when done.receive?
            when timeout(Math.max(time - (Time.instant - started), Time::Span.zero))
              timed_out = true
              Handle.shut(socket)
            end
          end
          client = HTTP::Client.new(secure(socket), host, port)
          # No compressed answers: they are small, and a broken one raises errors of its own.
          client.compress = false
          client.post(@endpoint.request_target, headers, body) { |response| yield response }
        end
      rescue ex
        raise ex if outside.running?
        # A connection that was shut reads like one that ended, so the reason comes first.
        handle.check
        raise late(ex) if timed_out || ex.is_a?(IO::TimeoutError)
        raise ex if ex.is_a?(Error)
        # `IO::Error` and `OpenSSL::Error`, and the plain ones `HTTP::Client` raises for a connection that ended before it
        # answered or that speaks something else.
        raise Unavailable.new("#{provider.label} could not be reached, or broke off", cause: ex)
      ensure
        done.try(&.close)
        # Only the socket: a goodbye over TLS could wait for the other side.
        close(socket)
      end

      private def host : String
        @endpoint.host.to_s
      end

      # The host without the brackets of an IPv6 address.
      private def name : String
        host.lchop('[').rchop(']')
      end

      private def port : Int32
        @endpoint.port || (@endpoint.scheme == "https" ? 443 : 80)
      end

      private def connect(time : Time::Span, silence : Time::Span) : TCPSocket
        wait = Math.min(@config.connect_timeout, time)
        socket = TCPSocket.new(name, port, wait, wait)
        socket.read_timeout = socket.write_timeout = silence
        socket.sync = false
        socket
      end

      # Over TLS the certificate must be valid and name the host, as with `HTTP::Client`.
      private def secure(socket : TCPSocket) : IO
        return socket unless @endpoint.scheme == "https"
        OpenSSL::SSL::Socket::Client.new(socket, context: OpenSSL::SSL::Context::Client.new, sync_close: true, hostname: name.rchop('.'))
      end

      private def close(socket : TCPSocket?) : Nil
        socket.try(&.close)
      rescue IO::Error
        # Something unsent could not be sent any more.
      end

      private def late(cause : Exception? = nil) : Unavailable
        Unavailable.new("#{provider.label} did not answer in time", cause: cause)
      end

      # The events of a stream until it is over.
      private def follow(events : ServerEvents, reader : Reader, key : Key?, handle : Handle, & : String ->) : Reply
        while !reader.ended? && (data = events.next?)
          handle.check
          text = take(reader, data, key)
          yield text if text
        end
        handle.check
        reader.reply
      end

      private def take(reader : Reader, data : String, key : Key?) : String?
        if data.includes?(%("error")) && (error = JSON.parse(data).as_h["error"]?.try(&.as_h?))
          fail(error, data, key)
        end
        reader.take(data)
      rescue ex : Error
        raise ex
      rescue Exception # `JSON::Any` raises a plain one for a value of another kind
        raise Unusable.new("#{provider.label} answered something that could not be read")
      end

      # An error in a stream comes as an event, after the 200.
      private def fail(error : Hash(String, JSON::Any), data : String, key : Key?) : NoReturn
        kind = {error["type"]?, error["code"]?, error["status"]?}.map(&.to_s).join(' ')
        detail = Http.detail(data, key)
        raise Unavailable.new("#{provider.label} had an error of its own") if kind.matches?(PASSING) || kind.matches?(/\b(429|5\d\d)\b/)
        raise Unusable.new("#{provider.label} ended the answer with an error#{": #{detail}" if detail}")
      end

      private def whole(response : HTTP::Client::Response, request : Request, key : Key?) : Reply
        text = drain(response.body_io? || IO::Memory.new)
        check_available(response)
        read(response.status_code, text, request, key)
      end

      private def drain(io : IO) : String
        text = IO::Memory.new
        buffer = Bytes.new(8192)
        while (count = io.read(buffer)) > 0
          text.write(buffer[0, count])
          raise Unusable.new("#{provider.label} answered more than #{MAX_BODY} bytes") if text.size > MAX_BODY
        end
        text.to_s
      end

      private def check_available(response : HTTP::Client::Response) : Nil
        case status = response.status_code
        when 408, 429, 529
          raise Unavailable.new("#{provider.label} is busy or over its limit (#{status})", Http.retry_after(response.headers["retry-after"]?))
        when 500..599
          raise Unavailable.new("#{provider.label} had an error of its own (#{status})", Http.retry_after(response.headers["retry-after"]?))
        end
      end

      # The seconds or the date of a `Retry-After` header.
      def self.retry_after(value : String?) : Time::Span?
        return unless value
        if seconds = value.to_f?
          return unless seconds.finite?
          return seconds.clamp(0.0, 86_400.0).seconds
        end
        HTTP.parse_time(value).try { |time| Math.max(time - Clock.now, Time::Span.zero) }
      end

      private def read(status : Int32, text : String, request : Request, key : Key?) : Reply
        case status
        when 200
          parse(text, request)
        when 401, 403
          raise Rejected.new("#{provider.label} did not accept the key, or the key may not do this (#{status})")
        else
          detail = Http.detail(text, key)
          raise Unusable.new("#{provider.label} did not accept the request (#{status})#{": #{detail}" if detail}")
        end
      end

      private def parse(text : String, request : Request) : Reply
        doc = JSON.parse(text)
        provider.anthropic? ? Anthropic.read(doc, request) : ChatCompletions.read(doc, request)
      rescue Exception # `JSON::Any` raises a plain one for a value of another kind
        raise Unusable.new("#{provider.label} answered something that could not be read")
      end

      # The provider's own sentence about an error: one line, bounded, and without the key.
      def self.detail(body : String, key : Key?) : String?
        error = JSON.parse(body).as_h?.try(&.["error"]?)
        message = error.try { |value| value.as_s? || value.as_h?.try(&.["message"]?).try(&.as_s?) }
        return unless message
        message = message.gsub(key.reveal, Key::HIDDEN) if key
        message.gsub(/[[:cntrl:]]+/, ' ').strip.rchop('.')[0, 200].presence
      rescue JSON::ParseException
        nil
      end
    end
  end
end
