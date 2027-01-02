module Azu
  module Dev
    module Remote
      # Whether an approval still stands could not be found out. Nothing is shown then.
      class Unavailable < Exception
      end

      # What was approved: who may look, with what, until when, and whose session key it is for (*jkt*, RFC 7638).
      # *details* are for the audit log: who approved it and why, as far as that is known here.
      record Grant, token : String, subject : String, person : String, scopes : Array(String), ends_at : Time, jkt : String,
        details : Hash(String, String) = {} of String => String do
        OBSERVE = "dashboard:observe"
        # To ask for changes as well. Each change is signed on its own.
        EDIT = "dashboard:edit"

        def observe? : Bool
          @scopes.includes?(OBSERVE)
        end

        def edit? : Bool
          @scopes.includes?(EDIT)
        end
      end

      # Who signed a change: their name on the list and the fingerprint of their key.
      record Signer, name : String, key : String
    end
  end
end
