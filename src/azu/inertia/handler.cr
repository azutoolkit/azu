module Azu
  module Inertia
    # The parts of the Inertia protocol that are not a page: mount it after the rescuer.
    #
    # - A GET from a client built from other assets is answered `409` with `X-Inertia-Location`, and the
    #   client loads the page in full.
    # - A `302` after PUT, PATCH or DELETE becomes `303`, so the browser follows it with GET.
    # - A request the contract refuses (`Response::ValidationError`) is sent back where it came from with the
    #   errors flashed; the page gets them as `props.errors`.
    class Handler
      include HTTP::Handler

      SEE_OTHER_AFTER = {"PUT", "PATCH", "DELETE"}

      def initialize(@config : Configuration? = nil)
      end

      def call(context : HTTP::Server::Context)
        request = context.request
        return call_next(context) unless Inertia.request?(request)

        config = @config || Inertia.config
        context.response.headers.add("Vary", HEADER) unless context.response.headers.includes_word?("Vary", HEADER)
        return stale(context) if request.method == "GET" && request.headers["X-Inertia-Version"]? != config.version

        begin
          call_next(context)
        rescue ex : Azu::Response::ValidationError
          return Handler.refuse(context, ex, config)
        end
        see_other(context) if SEE_OTHER_AFTER.includes?(request.method)
      end

      private def stale(context : HTTP::Server::Context) : Nil
        context.response.status = HTTP::Status::CONFLICT
        context.response.headers["X-Inertia-Location"] = context.request.resource
      end

      private def see_other(context : HTTP::Server::Context) : Nil
        context.response.status = HTTP::Status::SEE_OTHER if context.response.status.found?
      rescue IO::Error
        # the response is already on its way
      end

      # Sends the browser back where it came from, with *error*'s messages kept for that page.
      def self.refuse(context : HTTP::Server::Context, error : Azu::Response::ValidationError, config : Configuration = Inertia.config) : Nil
        errors = Handler.errors(error)
        if bag = context.request.headers["X-Inertia-Error-Bag"]?.presence
          config.flash.write(context, {bag => errors}.to_json)
        else
          config.flash.write(context, errors.to_json)
        end
        context.response.status = HTTP::Status::SEE_OTHER
        context.response.headers["Location"] = Handler.back(context.request)
      end

      # One message per field, as the Inertia form helpers expect.
      def self.errors(error : Azu::Response::ValidationError) : Hash(String, String)
        errors = error.field_errors.compact_map { |field, messages| messages.first?.try { |message| {field, message} } }.to_h
        errors.empty? ? {"base" => error.detail} : errors
      end

      # The page the request came from, when it is a page of this site; the home page otherwise.
      def self.back(request : HTTP::Request) : String
        referer = request.headers["Referer"]?.try { |value| URI.parse(value) }
        return "/" unless referer && referer.host && referer.authority == request.headers["Host"]?
        path = referer.request_target
        path.starts_with?('/') && !path.starts_with?("//") && !path.includes?('\\') ? path : "/"
      rescue URI::Error
        "/"
      end
    end
  end

  module Response
    class ValidationError
      # An endpoint writes the error it refuses a request with. For the Inertia client that is the way back
      # to the form, not a 422 document it would show in a modal.
      def to_s(context : HTTP::Server::Context)
        return super unless Inertia.request?(context.request)
        Inertia::Handler.refuse(context, self)
      end
    end
  end
end
