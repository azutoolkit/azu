module Azu
  module AI
    # Everything a call can raise, apart from `Structured::Invalid` (the answer broke the contract twice) and
    # `ArgumentError` (a prompt that cannot be sent). A message never contains the
    # key; that of `Unusable` may hold a sentence of the provider's, and that sentence may quote the request.
    class Error < Exception
    end

    # Something is missing or wrong in `config.ai`.
    class NotConfigured < Error
    end

    # The provider did not accept the key, or the key may not do what was asked.
    class Rejected < Error
    end

    # The provider is busy, over its limit, failing or out of reach, also after the retries: worth asking again later.
    class Unavailable < Error
      # What the provider asked to wait, when it said so.
      getter retry_after : Time::Span?

      def initialize(message : String, @retry_after : Time::Span? = nil, cause : Exception? = nil)
        super(message, cause)
      end
    end

    # The model declined to answer.
    class Declined < Error
    end

    # The answer reached `max_tokens`, or filled the model's context, before it was finished.
    class CutOff < Error
    end

    # The answer was stopped before it was finished, with `Handle#stop`.
    class Stopped < Error
    end

    # The provider refused the request, or answered something that cannot be used.
    class Unusable < Error
    end

    # The model could not write an answer of the asked shape.
    class SchemaFailed < Unusable
    end

    # An assistant does not go on: the conversation is another person's, the decision came too late or a second time, or
    # the person is no longer signed in.
    class Refused < Error
    end

    # The contract holds something a model's answer cannot be held to.
    class UnsupportedSchema < Error
    end
  end
end
