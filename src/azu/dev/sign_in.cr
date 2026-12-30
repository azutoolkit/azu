require "json"
require "../auth/principal"
require "./local_request"

module Azu
  module Dev
    # Signs the REST client in to an app that keeps who is signed in somewhere of its own, such as a session. Without a
    # block a request has a principal (`context.principal`) with the name, roles and scopes that were picked, which is all
    # that `requires:` and `authorize` ask for.
    #
    # ```
    # Azu::Dev.sign_in do |context, name|
    #   Session.session.current_session.user_id = User.find_by!(email: name).id
    # end
    # ```
    #
    # It is called in development only, for a request the dashboard's own page sent from this machine, before the handlers
    # that come after the dashboard's: put the handler that loads the session in front of it.
    def self.sign_in(&block : HTTP::Server::Context, String ->) : Nil
      SignIn.block = block
    end

    # Who the REST client's request says it is from.
    module SignIn
      # The JSON of a `Person`, in ASCII.
      HEADER = "X-Azu-Sign-In"
      # The principal of a request that names nobody.
      NOBODY = "developer"

      class_property block : Proc(HTTP::Server::Context, String, Nil)?

      record Person, name : String = "", roles : Array(String) = [] of String, scopes : Array(String) = [] of String, mfa : Bool = false do
        include JSON::Serializable

        def principal : Auth::Principal
          Auth::Identity.new(name.presence || NOBODY, name.presence, roles: roles, permissions: scopes, auth_scheme: :development, mfa_verified: mfa)
        end
      end

      # Signs the request in when it asks for that. Answers why it may not, or nil when it can go on.
      def self.apply(context : HTTP::Server::Context) : String?
        return unless text = context.request.headers[HEADER]?
        LocalRequest.refusal(context.request).try { |refusal| return refusal }
        person = Person.from_json(text)
        context.principal = person.principal
        name = person.name.presence
        block.try(&.call(context, name)) if name
        nil
      rescue JSON::ParseException
        "#{HEADER} is not what the REST client sends"
      rescue ex
        Log.warn(exception: ex) { "the block of Azu::Dev.sign_in failed" }
        "Azu::Dev.sign_in failed for #{name}: #{ex.message}"
      end
    end
  end
end
