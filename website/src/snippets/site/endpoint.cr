struct SignUpRequest
  include Azu::Request
  getter email : String = ""
  validate email, presence: true, match: /@/
end

record Account, email : String do
  include JSON::Serializable
end

struct SignUpEndpoint
  include Azu::Endpoint(SignUpRequest, Azu::Response::Json(Account))
  post "/accounts"

  def call : Azu::Response::Json(Account)
    Azu::Response::Json.new Account.new(sign_up_request.email)
  end
end
