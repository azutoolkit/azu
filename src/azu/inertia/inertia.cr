# Inertia: `require "azu/inertia"` lets an endpoint answer with a page component and its props.
#
#   struct UsersIndex
#     include Azu::Endpoint(Azu::Request, Azu::Inertia::Response(UsersProps))
#     get "/users"
#
#     def call : Azu::Inertia::Response(UsersProps)
#       Azu::Inertia.render "Users/Index", UsersProps.new(User.all)
#     end
#   end
#
# A first visit gets the root template with the page object in it (`config.inertia.initial_page` says where); a
# visit made by the Inertia client (`X-Inertia: true`) gets the page object as JSON. `Azu::Inertia::Handler` does the rest of the protocol.
require "json"
require "html"
require "digest/sha1"
require "openssl/hmac"
require "../../azu"
require "./flash"
require "./configuration"
require "./page"
require "./response"
require "./handler"

module Azu
  module Inertia
    HEADER = "X-Inertia"

    def self.config : Configuration
      Azu.current_config.inertia
    end

    # Whether the Inertia client made this request.
    def self.request?(request : HTTP::Request) : Bool
      request.headers[HEADER]? == "true"
    end

    # The response for *component* with *props* (a `JSON::Serializable` type, a NamedTuple or a Hash: a JSON object).
    def self.render(component : String, props : Props) : Response(Props) forall Props
      Response(Props).new(component, props)
    end

    # Sends the browser to a URL the Inertia client must not fetch itself (another site, a download, a page
    # that is not an Inertia page): a full page visit. Answers `409` with `X-Inertia-Location` to the client
    # and a plain redirect to anything else.
    def self.location(context : HTTP::Server::Context, url : String) : Nil
      raise ArgumentError.new("A location cannot contain a line break") if url.matches?(/[\r\n]/)
      if request?(context.request)
        context.response.status = HTTP::Status::CONFLICT
        context.response.headers["X-Inertia-Location"] = url
      else
        context.response.status = HTTP::Status::FOUND
        context.response.headers["Location"] = url
      end
    end
  end
end
