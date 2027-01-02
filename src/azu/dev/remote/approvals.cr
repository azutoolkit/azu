require "./grant"

module Azu
  module Dev
    module Remote
      # Who decides whether somebody may look at this deployment. `SignedApprovals` (`config.remote_dashboard.signed`) needs
      # nothing but SSH keys; `OAuthApprovals` (`.oauth`) asks an OAuth server such as Authority. For something else, inherit
      # and set `config.remote_dashboard.approvals`.
      abstract class Approvals
        # What the client is told, so that it knows how to ask.
        abstract def kind : String

        # The version of the remote dashboard a client must speak at least to come in this way.
        def version : Int32
          1
        end

        # What *token* allows now, nil when nothing: it was never approved, is over, or was taken back. It is asked with every
        # request. Raises `Unavailable` when it cannot say.
        abstract def grant(token : String) : Grant?

        # What is wrong with the settings, as a sentence that stops the boot.
        def problem : String?
        end

        # What the client needs to know besides `kind`. Everyone who reaches the listener can read it.
        def hints : Hash(String, String)
          {} of String => String
        end

        # Takes an approval back as *text* says, and answers who asked for it. nil when *text* is not good for that.
        def revoke(text : String) : String?
        end

        # Who signed *document*, a change asked for with *grant*, when that person may decide it; nil when it is not good. Without
        # an answer here there is no edit mode.
        def signer_of(document : String, signature : String, grant : Grant) : Signer?
        end

        # Whether changes can be signed.
        def edits? : Bool
          false
        end

        # Forgets answers that were kept for a while.
        def forget : Nil
        end
      end
    end
  end
end
