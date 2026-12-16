require "azu"
require "session/azu"

class UserSession < Session::Base
  property user_id : Int64? = nil
  property csrf_token : String? = nil

  def authenticated? : Bool
    !user_id.nil?
  end
end

Session::Web.use_store(Session::CookieStore(UserSession))

Session.configure do |config|
  config.secret = Azu::Env.secret("SESSION_SECRET")
  config.store = Session::CookieStore(UserSession).new
end
