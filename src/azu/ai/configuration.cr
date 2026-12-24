require "uri"

module Azu
  module AI
    # Who is asked. Each has a fixed address, except `Custom`: a server of your own that speaks Chat Completions.
    enum Provider
      Anthropic
      OpenAI
      Gemini
      Grok
      Custom

      def label : String
        case self
        in Anthropic then "Claude"
        in OpenAI    then "OpenAI"
        in Gemini    then "Gemini"
        in Grok      then "Grok"
        in Custom    then "The model server"
        end
      end

      # The address of the API, nil for `Custom`.
      def url : String?
        case self
        in Anthropic then "https://api.anthropic.com/v1/messages"
        in OpenAI    then "https://api.openai.com/v1/chat/completions"
        in Gemini    then "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        in Grok      then "https://api.x.ai/v1/chat/completions"
        in Custom    then nil
        end
      end

      def default_model : String?
        "claude-opus-5-6" if anthropic?
      end
    end

    # A key that does not show itself: not in `inspect`, `pp`, `to_s` or JSON. Only `reveal` gives it.
    struct Key
      HIDDEN = "[hidden]"

      def initialize(@value : String)
        raise NotConfigured.new("The AI key holds a space, a line break or another character a key cannot have") unless @value.matches?(/\A[\x21-\x7E]+\z/)
      end

      def reveal : String
        @value
      end

      def to_s(io : IO) : Nil
        io << HIDDEN
      end

      def inspect(io : IO) : Nil
        io << HIDDEN
      end

      def pretty_print(pp) : Nil
        pp.text HIDDEN
      end

      def to_json(json : JSON::Builder) : Nil
        json.string HIDDEN
      end
    end

    # `config.ai`: which model is asked, and how.
    #
    # | Variable | Meaning |
    # |---|---|
    # | `AI_PROVIDER` | `anthropic` (default), `openai`, `gemini`, `grok` or `custom` |
    # | `AI_MODEL` | the model; needed for every provider but `anthropic` |
    # | `AI_API_KEY` | the key; `custom` may do without |
    # | `AI_URL` | `custom` only: the base address, such as `http://localhost:11434/v1` |
    class Configuration
      LOOPBACK = {"localhost", "127.0.0.1", "::1", "[::1]"}

      setter provider : Provider?
      setter model : String?
      setter url : String?
      # How hard the model thinks (`low`, `medium`, `high`, ...). Not set, Claude gets `medium` and others their default.
      property effort : String? = nil
      property max_tokens : Int32 = 16_000
      # Asks another Claude model when the first one declines, inside the same call.
      property? fallback : Bool = true
      # How often a request is sent again when the provider is busy or cannot be reached.
      property retries : Int32 = 2
      # The longest wait between two attempts. A provider that asks for more ends the call.
      property max_wait : Time::Span = 30.seconds
      property connect_timeout : Time::Span = 10.seconds
      # For one call with its retries and waits. In a stream: the longest silence.
      property deadline : Time::Span = 5.minutes
      # For one streamed answer, with its retries and waits.
      property stream_deadline : Time::Span = 30.minutes
      setter client : Client?
      @api_key : Key?

      # A process that runs specs: `CRYSTAL_ENV=test`, or `pipeline`, the name CI gives the same thing.
      def self.test_process? : Bool
        Env.environment.in?("test", "pipeline")
      end

      def provider : Provider
        @provider ||= begin
          name = Env.fetch("AI_PROVIDER", "anthropic")
          Provider.parse?(name) || raise NotConfigured.new("AI_PROVIDER is not one of #{Provider.names.map(&.downcase).join(", ")}")
        end
      end

      def api_key=(value : String?) : Nil
        @api_key = value.try { |key| Key.new(key) }
      end

      # The key; nil only for a server of your own.
      def api_key : Key?
        @api_key ||= Env.fetch?("AI_API_KEY").try { |key| Key.new(key) }
        raise NotConfigured.new("AI_API_KEY is not set (or config.ai.api_key)") if @api_key.nil? && !provider.custom?
        @api_key
      end

      # The variables are read when they are asked for, so a `.env` loaded after `require "azu"` counts.
      def url : String?
        @url || Env.fetch?("AI_URL")
      end

      def model : String
        @model.presence || Env.fetch?("AI_MODEL") || provider.default_model || raise NotConfigured.new("AI_MODEL is not set (or config.ai.model): #{provider} has no default model")
      end

      # What is asked: the HTTP client, unless another one was given. In a process that runs specs nothing is asked
      # by accident: use `Azu::AI.fake` there.
      def client : Client
        @client || (Configuration.test_process? ? NoClient.new : Http.new(self))
      end

      # Where requests go. It comes from the configuration alone, and a key or a prompt leaves this machine only over TLS.
      def endpoint : URI
        if fixed = provider.url
          raise NotConfigured.new("AI_URL is for AI_PROVIDER=custom: #{provider} has an address of its own") if url.presence
          return URI.parse(fixed)
        end
        uri = URI.parse(url.presence || raise NotConfigured.new("AI_URL is not set (or config.ai.url): AI_PROVIDER=custom needs the address of the server"))
        check_address(uri)
        uri.path = "#{uri.path.rchop('/')}/chat/completions"
        uri
      rescue URI::Error
        raise NotConfigured.new("AI_URL is not an address")
      end

      private def check_address(uri : URI) : Nil
        host = uri.host.presence
        unless host && uri.scheme.in?("http", "https")
          raise NotConfigured.new("AI_URL must be an http:// or https:// address")
        end
        raise NotConfigured.new("AI_URL must hold no user name, query or fragment (the key goes into AI_API_KEY)") if uri.user || uri.password || uri.query || uri.fragment
        if uri.scheme == "http" && !LOOPBACK.includes?(host.downcase)
          raise NotConfigured.new("AI_URL must be https:// unless the server runs on this machine")
        end
      end

      # What must hold before the server binds in a strict environment: a provider, its address, a model and a key.
      def check_boot!(strict : Bool) : Nil
        return if !strict || @client
        endpoint
        model
        api_key
      rescue ex : NotConfigured
        raise Azu::Configuration::BootError.new(ex.message)
      end
    end
  end

  class Configuration
    getter ai : AI::Configuration = AI::Configuration.new

    # Adds the model client to the boot checks. A process that runs specs is exempt whatever `env` a spec gave this
    # configuration: it asks no model.
    def check_boot : Nil
      previous_def
      ai.check_boot!(strict_environment? && !AI::Configuration.test_process?)
    end
  end
end
