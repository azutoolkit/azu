require "../spec_helper"
require "../support/integration_helpers"

include IntegrationHelpers

private struct HardeningResponse
  include Azu::Response

  def initialize(@body : String)
  end

  def render
    @body
  end
end

private struct HardeningPathEndpoint
  include Azu::Endpoint(Azu::Request, HardeningResponse)

  get "/hardening/:identifier/:id"

  def call : HardeningResponse
    HardeningResponse.new("ok")
  end
end

private struct HardeningRedirectEndpoint
  include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

  def call : Azu::Response::Empty
    redirect to: "/elsewhere"
  end
end

# An unauthenticated write, as the audit hook sees it after the 401.
private def audited_request(peer : String?, port : Int32 = 40_000, forwarded_for : String? = nil) : HTTP::Server::Context
  headers = HTTP::Headers.new
  headers["X-Forwarded-For"] = forwarded_for if forwarded_for
  request = HTTP::Request.new("POST", "/login", headers)
  request.remote_address = Socket::IPAddress.new(peer, port) if peer
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
  context.response.status_code = 401
  context
end

private def audit_app(limit : Int32? = nil) : {Azu::App, Array(Azu::Instrumentation::AuditEvent)}
  events = [] of Azu::Instrumentation::AuditEvent
  app = Azu::App.new
  app.config.audit.anonymous_rate_limit = limit
  app.config.on_audit { |event| events << event }
  {app, events}
end

describe "Request path hardening" do
  describe "the audit hook's client address" do
    it "is the connection's peer without its port, whatever X-Forwarded-For says, when no proxy is trusted" do
      app, events = audit_app
      hook = Azu::Auth::AuditHook.new(app.config)

      hook.emit_unmatched(audited_request("198.51.100.7", forwarded_for: "1.1.1.1"), 1.millisecond)

      events.size.should eq 1
      events.first.client_address.should eq "198.51.100.7"
    end

    it "is the client a trusted proxy appended, read from the right" do
      app, events = audit_app
      app.config.trusted_proxies = ["10.0.0.0/8"]
      hook = Azu::Auth::AuditHook.new(app.config)

      hook.emit_unmatched(audited_request("10.0.0.1", forwarded_for: "6.6.6.6, 203.0.113.9"), 1.millisecond)

      events.first.client_address.should eq "203.0.113.9"
    end

    it "counts one client under one key however it varies its port and X-Forwarded-For" do
      app, events = audit_app(limit: 2)
      hook = Azu::Auth::AuditHook.new(app.config)

      6.times do |index|
        hook.emit_unmatched(audited_request("198.51.100.7", port: 40_000 + index, forwarded_for: "9.9.9.#{index}"), 1.millisecond)
      end

      events.map(&.error_code).should eq ["unauthorized", "unauthorized", "audit.rate_limited"]
      hook.tracked_clients.should eq 1
    end

    it "forgets a client once its window has ended" do
      app, _ = audit_app(limit: 2)
      app.config.audit.anonymous_rate_window = 20.milliseconds
      hook = Azu::Auth::AuditHook.new(app.config)

      3.times { |index| hook.emit_unmatched(audited_request("198.51.100.#{index + 1}"), 1.millisecond) }
      hook.tracked_clients.should eq 3

      sleep 40.milliseconds
      hook.emit_unmatched(audited_request("198.51.100.200"), 1.millisecond)
      hook.tracked_clients.should eq 1
    end
  end

  describe "the request id of the request scope" do
    it "is the one the RequestId handler accepted under its own header name" do
      handler = Azu::Handler::RequestId.new("X-Correlation-ID")
      seen = nil
      handler.next = ->(_context : HTTP::Server::Context) { seen = Azu::RequestContext.current?.try(&.request_id); nil }

      headers = HTTP::Headers{"X-Correlation-ID" => "corr-123", "X-Request-ID" => "client-chosen"}
      context, _ = create_context("GET", "/", headers)
      handler.call(context)

      seen.should eq "corr-123"
    end

    it "is the generated one when the RequestId handler refused the client's" do
      handler = Azu::Handler::RequestId.new(strict: true)
      seen = nil
      handler.next = ->(_context : HTTP::Server::Context) { seen = Azu::RequestContext.current?.try(&.request_id); nil }

      context, _ = create_context("GET", "/", HTTP::Headers{"X-Request-ID" => "not a plain id!"})
      handler.call(context)

      seen.should eq context.response.headers["X-Request-ID"]
      seen.to_s.should start_with "req_"
    end

    it "is not an oversized or empty header when no RequestId handler ran" do
      [("x" * 300), ""].each do |supplied|
        context, _ = create_context("GET", "/", HTTP::Headers{"X-Request-ID" => supplied})
        id = Azu::RequestContext.scope(context, &.request_id)
        id.should start_with "req_"
      end
    end

    it "is still a short client id when no RequestId handler ran" do
      context, _ = create_context("GET", "/", HTTP::Headers{"X-Request-ID" => "abc-123"})
      Azu::RequestContext.scope(context, &.request_id).should eq "abc-123"
    end
  end

  describe "an error after the response has started" do
    it "is logged with its own message instead of being replaced by 'Headers already sent'" do
      backend = Log::MemoryBackend.new
      handler = Azu::Handler::Rescuer.new(Log.new("spec", backend, Log::Severity::Debug))
      handler.next = ->(context : HTTP::Server::Context) do
        context.response.print "partial"
        context.response.flush
        raise "late boom"
      end

      context, _ = create_context("GET", "/stream")
      handler.call(context) # does not raise

      messages = backend.entries.compact_map(&.exception).map(&.message)
      messages.should contain "late boom"
      context.response.status_code.should eq 200
    end

    it "keeps a Response::Error raised after the response started too" do
      backend = Log::MemoryBackend.new
      handler = Azu::Handler::Rescuer.new(Log.new("spec", backend, Log::Severity::Debug))
      handler.next = ->(context : HTTP::Server::Context) do
        context.response.print "partial"
        context.response.flush
        raise Azu::Response::NotFound.new("/gone")
      end

      context, _ = create_context("GET", "/stream")
      handler.call(context)

      backend.entries.compact_map(&.exception).first.should be_a Azu::Response::NotFound
    end
  end

  describe "an error after a response with a Content-Length has started, on the wire" do
    it "closes the connection, so the next response cannot complete the short body" do
      rescuer = Azu::Handler::Rescuer.new(Log.new("spec", Log::MemoryBackend.new, Log::Severity::Debug))
      calls = 0
      rescuer.next = ->(context : HTTP::Server::Context) do
        calls += 1
        if calls == 1
          context.response.content_length = 100
          context.response.print "0123456789"
          context.response.flush
          raise "late boom"
        end
        context.response.print "SECOND-RESPONSE"
      end
      server = HTTP::Server.new([rescuer] of HTTP::Handler)
      address = server.bind_tcp("127.0.0.1", 0)
      spawn { server.listen }
      Fiber.yield

      begin
        socket = TCPSocket.new(address.address, address.port)
        socket.read_timeout = 3.seconds
        2.times { socket << "GET / HTTP/1.1\r\nHost: x\r\n\r\n" }
        socket.flush
        received = socket.gets_to_end # returns only because the server closes the connection

        received.should contain "0123456789"
        received.should_not contain "SECOND-RESPONSE"
        received.scan("HTTP/1.1 ").size.should eq 1
      ensure
        socket.try(&.close)
        server.close
      end
    end
  end

  describe "Endpoint.path" do
    it "fills the segment of that name only" do
      HardeningPathEndpoint.path(id: "5").should eq "/hardening/:identifier/5"
      HardeningPathEndpoint.path(id: 5, identifier: "n").should eq "/hardening/n/5"
    end

    it "percent-encodes a value as one path segment" do
      path = HardeningPathEndpoint.path(identifier: "n", id: "a/b?x=1#f")

      path.count('/').should eq 3
      path.should_not contain "?"
      path.should_not contain "#"
      URI.decode(path.split('/').last).should eq "a/b?x=1#f"
    end

    it "writes a backslash escape in a value as it is" do
      HardeningPathEndpoint.path(identifier: "n", id: "\\0").should eq "/hardening/n/%5C0"
    end

    it "encodes a value that is a dot segment, so it is not resolved away" do
      HardeningPathEndpoint.path(identifier: "n", id: "..").should eq "/hardening/n/%2E%2E"
      HardeningPathEndpoint.path(identifier: ".", id: "a.b").should eq "/hardening/%2E/a.b"
    end

    it "answers the declared path without values" do
      HardeningPathEndpoint.path.should eq "/hardening/:identifier/:id"
    end
  end

  describe "redirect" do
    it "answers 303 See Other unless told otherwise" do
      context, _ = create_context("POST", "/form")
      HardeningRedirectEndpoint.new.call(context)

      context.response.status_code.should eq 303
      context.response.headers["Location"].should eq "/elsewhere"
    end
  end

  describe "CSRF skip_routes" do
    it "skip a route and what is below it, not a path that only starts with the same letters" do
      Azu::Handler::CSRF.below?("/api", "/api").should be_true
      Azu::Handler::CSRF.below?("/api/users", "/api").should be_true
      Azu::Handler::CSRF.below?("/apiary/delete", "/api").should be_false
      Azu::Handler::CSRF.below?("/api/users", "/api/").should be_true
      Azu::Handler::CSRF.below?("/api", "/api/").should be_false
      Azu::Handler::CSRF.below?("/other", "/api").should be_false
    end

    it "still checks a POST to a path that merely shares a skipped prefix" do
      handler = Azu::Handler::CSRF.new(skip_routes: ["/api"], secret_key: "k" * 32)
      called = [] of String
      handler.next = ->(context : HTTP::Server::Context) { called << context.request.path; nil }

      skipped, _ = create_context("POST", "/api/items")
      handler.call(skipped)
      called.should eq ["/api/items"]

      checked, _ = create_context("POST", "/apiary/delete")
      handler.call(checked)
      checked.response.status_code.should eq 403
      called.should eq ["/api/items"]
    end
  end

  describe "Negotiation.accepts_encoding?" do
    it "is true for a coding the client names" do
      Azu::Negotiation.accepts_encoding?(HTTP::Headers{"Accept-Encoding" => "gzip, deflate"}, "gzip").should be_true
      Azu::Negotiation.accepts_encoding?(HTTP::Headers{"Accept-Encoding" => "br, GZIP;q=0.5"}, "gzip").should be_true
    end

    it "is false for a coding the client refuses with q=0, or does not name" do
      Azu::Negotiation.accepts_encoding?(HTTP::Headers{"Accept-Encoding" => "gzip;q=0, identity"}, "gzip").should be_false
      Azu::Negotiation.accepts_encoding?(HTTP::Headers{"Accept-Encoding" => "deflate, gzip; Q=0.000"}, "gzip").should be_false
      Azu::Negotiation.accepts_encoding?(HTTP::Headers{"Accept-Encoding" => "identity"}, "gzip").should be_false
      Azu::Negotiation.accepts_encoding?(HTTP::Headers.new, "gzip").should be_false
    end
  end

  describe "the memory throttle store" do
    it "counts the request that opens a new window" do
      with_fake_clock do |clock|
        store = Azu::Handler::Throttle::Store::Memory.new
        limits = Azu::Handler::Throttle::Limits.new(interval: 10, duration: 60, threshold: 2)

        2.times { store.hit("client", limits).blocked?.should be_false }
        clock.advance(9.5.seconds)
        store.hit("someone else", limits) # the sweep runs here, before the window of "client" ends
        clock.advance(0.7.seconds)

        # The window ended and no sweep dropped it: these are requests 1, 2 and 3 of the next one, and the third is
        # over the threshold
        store.hit("client", limits).blocked?.should be_false
        store.hit("client", limits).blocked?.should be_false
        store.hit("client", limits).blocked?.should be_true
      end
    end
  end

  describe "CORS and the app's own origin" do
    it "lets a write from the origin the request is served under through, and grants nothing" do
      handler = Azu::Handler::CORS.new(origins: ["https://partner.example"])
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      headers = HTTP::Headers{"Host" => "app.example", "Origin" => "http://app.example"}
      context, _ = create_context("POST", "/posts", headers)
      handler.call(context)

      context.response.status_code.should eq 200
      context.response.headers.has_key?("Access-Control-Allow-Origin").should be_false
      context.request.cors_allowed?.should be_false
      verify.call
    end

    it "passes another origin on with nothing granted, and an X-Origin that names the app" do
      handler = Azu::Handler::CORS.new(origins: ["https://partner.example"])
      next_handler, verify = create_next_handler(2)
      handler.next = next_handler

      foreign, _ = create_context("POST", "/posts", HTTP::Headers{"Host" => "app.example", "Origin" => "https://evil.example"})
      handler.call(foreign)
      foreign.response.status_code.should eq 200
      foreign.response.headers.has_key?("Access-Control-Allow-Origin").should be_false
      foreign.request.cors_allowed?.should be_false

      spoofed, _ = create_context("POST", "/posts", HTTP::Headers{"Host" => "app.example", "X-Origin" => "http://app.example"})
      handler.call(spoofed)
      spoofed.response.headers.has_key?("Access-Control-Allow-Origin").should be_false
      spoofed.request.cors_allowed?.should be_false
      verify.call
    end

    it "answers a preflight from another origin 204 with nothing allowed, without calling the app" do
      handler = Azu::Handler::CORS.new(origins: ["https://partner.example"])
      next_handler, verify = create_next_handler(0)
      handler.next = next_handler

      headers = HTTP::Headers{"Origin" => "https://evil.example", "Access-Control-Request-Method" => "POST"}
      context, _ = create_context("OPTIONS", "/posts", headers)
      handler.call(context)

      context.response.status_code.should eq 204
      context.response.headers.map { |name, _| name }.select(&.downcase.starts_with?("access-control-")).should be_empty
      verify.call
    end

    it "passes the preflight of the app's own origin on, and answers that of another origin naming the same host" do
      handler = Azu::Handler::CORS.new(origins: ["https://partner.example"])
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler
      asks = {"Access-Control-Request-Method" => "POST"}

      own, _ = create_context("OPTIONS", "/posts", HTTP::Headers{"Host" => "app.example", "Origin" => "http://app.example"}.merge!(asks))
      handler.call(own)
      own.response.status_code.should eq 200
      own.response.headers.has_key?("Access-Control-Allow-Origin").should be_false

      foreign, _ = create_context("OPTIONS", "/posts", HTTP::Headers{"Host" => "app.example", "Origin" => "https://evil.example"}.merge!(asks))
      handler.call(foreign)
      foreign.response.status_code.should eq 204

      spoofed, _ = create_context("OPTIONS", "/posts", HTTP::Headers{"Host" => "app.example", "X-Origin" => "http://app.example"}.merge!(asks))
      handler.call(spoofed)
      spoofed.response.status_code.should eq 204
      verify.call
    end

    it "leaves the write of another site to CSRF, which refuses it" do
      cors = Azu::Handler::CORS.new(origins: ["https://partner.example"])
      csrf = Azu::Handler::CSRF.new(secret_key: "k" * 32)
      called = 0
      cors.next = csrf
      csrf.next = ->(_context : HTTP::Server::Context) { called += 1; nil }

      context, _ = create_context("POST", "/posts", HTTP::Headers{"Host" => "app.example", "Origin" => "https://evil.example"})
      cors.call(context)

      context.response.status_code.should eq 403
      called.should eq 0
    end

    it "answers the preflight of a GET with a custom header from a listed origin" do
      handler = Azu::Handler::CORS.new(origins: ["https://partner.example"], headers: ["Authorization"])
      next_handler, verify = create_next_handler(0)
      handler.next = next_handler

      headers = HTTP::Headers{
        "Origin"                         => "https://partner.example",
        "Access-Control-Request-Method"  => "GET",
        "Access-Control-Request-Headers" => "authorization",
      }
      context, _ = create_context("OPTIONS", "/reports", headers)
      handler.call(context)

      context.response.status_code.should eq 200
      context.response.headers["Access-Control-Allow-Methods"].should eq "GET"
      verify.call
    end
  end

  describe "database instrumentation" do
    it "is on by default in development and test only, and AZU_DB_INSTRUMENT decides either way" do
      original_env = ENV["CRYSTAL_ENV"]?
      original_flag = ENV["AZU_DB_INSTRUMENT"]?
      begin
        ENV.delete("AZU_DB_INSTRUMENT")
        ENV["CRYSTAL_ENV"] = "production"
        Azu::DatabaseConfiguration.new.instrument?.should be_false
        ENV["CRYSTAL_ENV"] = "development"
        Azu::DatabaseConfiguration.new.instrument?.should be_true
        ENV["CRYSTAL_ENV"] = "test"
        Azu::DatabaseConfiguration.new.instrument?.should be_true

        ENV["CRYSTAL_ENV"] = "production"
        ENV["AZU_DB_INSTRUMENT"] = "true"
        Azu::DatabaseConfiguration.new.instrument?.should be_true
      ensure
        original_env ? (ENV["CRYSTAL_ENV"] = original_env) : ENV.delete("CRYSTAL_ENV")
        original_flag ? (ENV["AZU_DB_INSTRUMENT"] = original_flag) : ENV.delete("AZU_DB_INSTRUMENT")
      end
    end
  end

  describe "an upload the client is too slow to send" do
    it "raises the timeout as it is, not as a bad upload" do
      slow = Azu::ServerLimits::ClientTooSlow.new("too slow")
      body = "--b\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.txt\"\r\n\r\n#{"d" * 300_000}"
      request = HTTP::Request.new("POST", "/upload", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=b"},
        HardeningStallingBody.new(body, slow))

      expect_raises(Azu::ServerLimits::ClientTooSlow) { Azu::Params::Multipart.parse(request) }
    end
  end
end

# Hands out its content, then raises *error* instead of ending.
class HardeningStallingBody < IO
  def initialize(content : String, @error : Exception)
    @content = IO::Memory.new(content)
  end

  def read(slice : Bytes) : Int32
    count = @content.read(slice)
    raise @error if count.zero?
    count
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read only")
  end
end
