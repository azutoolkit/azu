require "azu"

struct SecretEndpoint
  include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

  get "/secrets"
  require_role :operator
  require_scopes "secrets:read"

  def call : Azu::Response::Empty
    Azu::Response::Empty.new
  end
end
