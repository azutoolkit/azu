module Azu
  module Jobs
    # Makes a job carry the id of the request that created it.
    #
    # ```
    # struct WelcomeMailJob
    #   include JoobQ::Job
    #   include Azu::Jobs::Traced
    #
    #   def initialize(@user_id : Int64)
    #   end
    #
    #   def perform
    #     Log.info { "sending" } # runs under the request id of the request that enqueued it
    #   end
    # end
    # ```
    #
    # `request_id` is stored with the job (JoobQ has no metadata field, hence a field of the job). It is the id
    # of the request being served when the job object is built, nil outside a request. `Azu::Jobs::Middleware`
    # runs the job under it.
    module Traced
      macro included
        # Written as null too: a stored job without a request id must read back as nil, not take the id of
        # whichever request is reading it (the default below is evaluated when the key is missing).
        @[JSON::Field(emit_null: true)]
        property request_id : String? = ::Azu::RequestContext.current_id
      end
    end
  end
end
