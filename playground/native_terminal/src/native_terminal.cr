# Load .env, .env.<CRYSTAL_ENV> and .env.local from the working directory before azu is required: Azu::CONFIG
# reads PORT, HOST and CRYSTAL_ENV when it is created. A variable already in the process environment always
# wins, so a container that injects real values is unaffected. See docs/reference/configuration/env.md in azu.
require "azu/env"
require "azu/native/boot"
# An installed desktop app keeps its secrets in the person's data folder. Does nothing elsewhere.
Azu::Native.boot(secrets: ["CSRF_SECRET", "INERTIA_SECRET"], database: nil)
Azu::Env.load_all
require "azu"
# The development dashboard and performance monitor live behind azu/dev (needs azu >= 0.5.118).
require "azu/dev"
# vite_tags: assets from the Vite dev server while it runs (`azu dev` starts it), from public/build otherwise.
require "azu/vite"
require "azu/inertia"
require "azu/ai"
require "./assistant/**"
require "./initializers/**"

# Azu Framework Application
# Docs: https://azutoolkit.org
module NativeTerminal
  include Azu
  VERSION = "0.1.0"

  configure do |c|
    c.templates.path = "./public/templates"
    # Production refuses to boot when the build (`npm run build`) lacks this entry.
    c.vite.entrypoints = ["frontend/app.jsx", "frontend/app.css"]
    # The root template (public/templates/app.jinja) prints the token the client sends with every write.
    c.inertia.template_data { |context| {"csrf_token" => Azu::Handler::CSRF.token(context)} }
    # The key is in the keychain, not in the environment. A client of its own also lets the app start before there is one.
    c.ai.client = Assistant::KeychainClient.new
    c.ai.max_tokens = 4_000
  end

  Azu::Handler::CSRF.configure do |csrf|
    csrf.strategy = Azu::Handler::CSRF::Strategy::SignedDoubleSubmit
    # CSRF_SECRET comes from the environment or the git-ignored .env. Development falls back to a random key per
    # process (forms break behind several processes); production refuses to boot without it.
    csrf.secret_key = Azu::Env.secret("CSRF_SECRET")
  end

  # A typed array: handing Azu an array of a union of handler classes as Array(HTTP::Handler) corrupts it
  # in optimized builds (IndexError / SIGSEGV at boot).
  def self.handlers : Array(HTTP::Handler)
    [
      Azu::Handler::CSRF.default, # the instance configured above signs the tokens the forms render
      Azu::Handler::RequestId.new,
      *dev_handlers,
      # Logger outside Rescuer, as azu's default_handlers: it logs the status the Rescuer set (a 404, not a 200).
      Azu::Handler::Logger.new,
      Azu::Handler::Rescuer.new,
      # The Inertia protocol: a reload when the build changed, 303 after a write, validation errors back to the form.
      Azu::Inertia::Handler.new,
      # HSTS only when this app terminates TLS itself (Azu::CONFIG.tls?); a TLS-terminating proxy must add it.
      Azu::Handler::SecurityHeaders.new(hsts: Azu::CONFIG.tls?),
      # Static files from public/: a missing file falls through to the router, so azu's own 404 answers it
      # (a handler used as a route has no next handler and would answer with a bare text/plain 404).
      # except: never serves /templates from public/ (the Jinja sources), whatever the case, encoding or dot segments
      # of the path; routes of your own under /templates still work, the router answers them.
      Azu::Handler::Static.new(except: ["/templates"]),
    ] of HTTP::Handler
  end

  # Development tooling (query dashboard, performance monitor); decided when the app boots, so a
  # production process never serves it. This is the one place that wires it. The dashboard reads the
  # requests that Azu::CONFIG.performance_monitor records, which exists when PERFORMANCE_MONITORING=true
  # (.env.development sets it); mounting that same monitor is what fills the dashboard.
  def self.dev_handlers : Array(HTTP::Handler)
    return [] of HTTP::Handler unless Azu::CONFIG.env.development?

    handlers = [Azu::Handler::DevDashboard.new] of HTTP::Handler
    if monitor = Azu::CONFIG.performance_monitor
      handlers << monitor
    end
    handlers
  end
end

require "./requests/**"
require "./channels/**"
require "./pages/**"
require "./endpoints/**"
