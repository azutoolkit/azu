require "./live"
require "./helper"

module Expenses
  # ---- the app -------------------------------------------------------------------------------------------------

  # The app, its routes and its auth: people sign in with a bearer token (`people`), agents get through the gate
  # with theirs.
  def self.app(people : Hash(String, Azu::Auth::Principal)) : Azu::App
    app = Azu::App.new
    app.config.auth.bearer(people)
    # A route that names no rule of its own is for anybody who is signed in.
    app.config.auth.default_access = Azu::Access.authenticated
    app.routes do
      post "/api/expenses", SubmitEndpoint, public: false
      get "/api/expenses/:id", ShowEndpoint, public: false
      delete "/api/expenses/:id", WithdrawEndpoint, public: false
      post "/expenses/:id/decision", DecideEndpoint, public: false
      get "/expenses/:id", PageEndpoint, public: false
      post "/helper", HelpEndpoint, public: false
      post "/helper/decision", HelpDecisionEndpoint, public: false
    end
    self.helper_app = app
    Azu::Spark.install(app.router)
    live!
    app
  end

  # The handlers in front of the router: the gate (agents, by the digest of their token), the people's bearer tokens
  # (`Handler::Authentication` keeps the principal the gate set), then the MCP server.
  def self.handlers(app : Azu::App, agents : Hash(String, Azu::Auth::Agent)) : Array(HTTP::Handler)
    gate = Azu::Handler::AgentGate.new(paths: ["/mcp", "/mcp/", "/api/"], prefix: "exp_") do |token, _context|
      agents[Azu::Auth::AgentToken.digest(token)]?
    end
    mcp = Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("expenses", "1.0.0"),
      instructions: "File expenses for the person you act for with expenses_submit, then follow them with expenses_get. " \
                    "A person decides each one; you cannot approve.")
    [Azu::Handler::RequestId.new, Azu::Handler::Rescuer.new, gate, Azu::Handler::Authentication.new(app.config), mcp] of HTTP::Handler
  end
end
