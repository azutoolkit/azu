# The playground with one CSRF check switched off, for the negative controls of spec/browser/security.cjs: a scenario
# proves something only if the attack works once its protection is gone. Test only; nothing in src/ or playground/ has
# such a switch.
#
#   BREAK_CSRF=token   any token passes, or none
#   BREAK_CSRF=origin  any Origin and Referer pass
require "../../src/azu"

broken = ENV["BREAK_CSRF"]?
abort "BREAK_CSRF must be token or origin" unless broken.in?("token", "origin")

class Azu::Handler::CSRF
  def valid_token?(context : HTTP::Server::Context) : Bool
    ENV["BREAK_CSRF"] == "token" || previous_def
  end

  private def origin_refused?(context : HTTP::Server::Context) : Bool
    ENV["BREAK_CSRF"] != "origin" && previous_def
  end
end

require "../../playground/example_app"
