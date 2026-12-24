require "http/client"

module Azu
  module AI
    # Asks a model and gives back what it said. `Http` is the real one; specs install a `Fake`.
    abstract class Client
      abstract def ask(request : Request) : Reply
    end

    # What a process that runs specs has until it installs a fake.
    class NoClient < Client
      def ask(request : Request) : Reply
        raise NotConfigured.new("No model is asked while specs run: install a fake with Azu::AI.fake { |request| \"...\" } " \
                                "(require \"azu/ai/testing\"), or set config.ai.client")
      end
    end

    # HTTPS to the provider: certificates checked, no redirects followed, retries when it is busy, one deadline over all.
    class Http < Client
      MAX_BODY = 16 * 1024 * 1024
      @endpoint : URI

      # *endpoint* is where requests go instead of the provider's address; for specs.
      def initialize(@config : Configuration, endpoint : URI? = nil)
        @endpoint = endpoint || @config.endpoint
      end

      def ask(request : Request) : Reply
        key = @config.api_key
        headers, body = compose(request, key)
        started = Clock.instant
        attempt = 0
        loop do
          status, text = exchange(headers, body, remaining(started))
          return read(status, text, request, key)
        rescue ex : Unavailable
          wait = ex.retry_after || (2 ** attempt).seconds * (0.5 + rand / 2)
          raise ex if attempt >= @config.retries || wait > @config.max_wait || wait >= remaining(started)
          attempt += 1
          Clock.sleep(wait)
        end
      end

      private def provider : Provider
        @config.provider
      end

      private def compose(request : Request, key : Key?) : Tuple(HTTP::Headers, String)
        headers, body = if provider.anthropic?
                          {Anthropic.headers(key, request, @config.fallback?), Anthropic.body(request, @config.fallback?)}
                        else
                          {ChatCompletions.headers(key), ChatCompletions.body(request, provider)}
                        end
        headers["user-agent"] = "azu"
        {headers, body}
      end

      private def remaining(started : Time::Instant) : Time::Span
        @config.deadline - (Clock.instant - started)
      end

      # One request. Answers its status and body, or raises `Unavailable` when no whole answer came or the status says so.
      private def exchange(headers : HTTP::Headers, body : String, time : Time::Span) : Tuple(Int32, String)
        raise Unavailable.new("#{provider.label} did not answer in time") unless time.positive?
        started = Clock.instant
        client = HTTP::Client.new(@endpoint)
        # No compressed answers: they are small, and a broken one raises errors of its own.
        client.compress = false
        client.dns_timeout = client.connect_timeout = Math.min(@config.connect_timeout, time)
        client.read_timeout = client.write_timeout = time
        client.post(@endpoint.request_target, headers, body) do |response|
          text = drain(response.body_io? || IO::Memory.new, started, time)
          check_available(response)
          {response.status_code, text}
        end
      rescue ex : IO::Error | OpenSSL::Error
        raise Unavailable.new(ex.is_a?(IO::TimeoutError) ? "#{provider.label} did not answer in time" : "#{provider.label} could not be reached", cause: ex)
      ensure
        client.try(&.close)
      end

      private def drain(io : IO, started : Time::Instant, time : Time::Span) : String
        text = IO::Memory.new
        buffer = Bytes.new(8192)
        while (count = io.read(buffer)) > 0
          text.write(buffer[0, count])
          raise Unusable.new("#{provider.label} answered more than #{MAX_BODY} bytes") if text.size > MAX_BODY
          raise Unavailable.new("#{provider.label} did not answer in time") if Clock.instant - started > time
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
