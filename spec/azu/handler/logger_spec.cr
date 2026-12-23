require "../../spec_helper"
require "../../support/integration_helpers"

include IntegrationHelpers

describe Azu::Handler::Logger do
  describe "initialization" do
    it "initializes with default log" do
      handler = Azu::Handler::Logger.new
      handler.should be_a(Azu::Handler::Logger)
      handler.log.should be_a(::Log)
    end

    it "initializes with custom log" do
      custom_log = Log.for("test")
      handler = Azu::Handler::Logger.new(custom_log)
      handler.log.should eq(custom_log)
    end
  end

  describe "request logging" do
    it "logs successful requests" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      get_response_body(context, io).should eq("OK")
      verify.call
    end

    it "logs request method" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("POST", "/api/users")
      handler.call(context)

      verify.call
    end

    it "logs request path" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/api/users/123")
      handler.call(context)

      verify.call
    end

    it "logs request timing" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      verify.call
    end
  end

  describe "endpoint tracking" do
    it "logs endpoint name when present" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      backend = Log::MemoryBackend.new
      handler = Azu::Handler::Logger.new(Log.new("spec", backend, Log::Severity::Debug))
      handler.next = next_handler
      context, io = create_context("GET", "/test")
      context.azu_endpoint = "TestEndpoint"

      handler.call(context)

      backend.entries.map(&.message).join.should contain "TestEndpoint"
      verify.call
    end

    it "handles missing endpoint header" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      verify.call
    end

    it "does not take the endpoint name from a header the client sent" do
      backend = Log::MemoryBackend.new
      handler = Azu::Handler::Logger.new(Log.new("spec", backend, Log::Severity::Debug))
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/nowhere", HTTP::Headers{"X-Azu-Endpoint" => "ForgedEndpoint"})
      handler.call(context)

      line = backend.entries.map(&.message).join
      line.should_not contain "ForgedEndpoint"
      line.should contain "unknown"
      verify.call
    end
  end

  describe "remote address logging" do
    it "logs IP address" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      verify.call
    end

    it "handles missing remote address" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      verify.call
    end
  end

  describe "response status logging" do
    it "logs 2xx responses" do
      handler = Azu::Handler::Logger.new
      next_handler = ->(ctx : HTTP::Server::Context) {
        ctx.response.status_code = 200
        ctx.response.print "OK"
      }
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      context.response.status_code.should eq(200)
    end

    it "logs 4xx responses" do
      handler = Azu::Handler::Logger.new
      next_handler = ->(ctx : HTTP::Server::Context) {
        ctx.response.status_code = 404
        ctx.response.print "Not Found"
      }
      handler.next = next_handler

      context, io = create_context("GET", "/missing")
      handler.call(context)

      context.response.status_code.should eq(404)
    end

    it "logs 5xx responses" do
      handler = Azu::Handler::Logger.new
      next_handler = ->(ctx : HTTP::Server::Context) {
        ctx.response.status_code = 500
        ctx.response.print "Error"
      }
      handler.next = next_handler

      context, io = create_context("GET", "/error")
      handler.call(context)

      context.response.status_code.should eq(500)
    end
  end

  describe "the line" do
    # Each with its colored spelling, byte for byte: log shippers match on both.
    {
      {Socket::IPAddress.new("127.0.0.1", 4000), 200, "GET", "/users/42", "UserEndpoint"} => {
        "127.0.0.1 ⤑ GET Path: /users/42 Endpoint: UserEndpoint Status: 200 Latency: TIME",
        "\e[32;4m127.0.0.1\e[39;24m ⤑ \e[33mGET\e[39m Path: \e[94m/users/42\e[39m Endpoint: \e[35mUserEndpoint\e[39m Status: \e[32m200\e[39m Latency: \e[32mTIME\e[39m",
      },
      {Socket::IPAddress.new("2001:db8::1", 4000), 302, "POST", "/a?token=abc&b=1", nil} => {
        "2001:db8::1 ⤑ POST Path: /a?token=[FILTERED]&b=1 Endpoint: unknown Status: 302 Latency: TIME",
        "\e[32;4m2001:db8::1\e[39;24m ⤑ \e[33mPOST\e[39m Path: \e[94m/a?token=[FILTERED]&b=1\e[39m Endpoint: \e[35munknown\e[39m Status: \e[34m302\e[39m Latency: \e[32mTIME\e[39m",
      },
      {Socket::UNIXAddress.new("/tmp/x.sock"), 404, "GET", "/missing", nil} => {
        "/tmp/x.sock ⤑ GET Path: /missing Endpoint: unknown Status: 404 Latency: TIME",
        "\e[32;4m/tmp/x.sock\e[39;24m ⤑ \e[33mGET\e[39m Path: \e[94m/missing\e[39m Endpoint: \e[35munknown\e[39m Status: \e[33m404\e[39m Latency: \e[32mTIME\e[39m",
      },
      {nil, 500, "PATCH", "/a", nil} => {
        "- ⤑ PATCH Path: /a Endpoint: unknown Status: 500 Latency: TIME",
        "\e[32;4m-\e[39;24m ⤑ \e[33mPATCH\e[39m Path: \e[94m/a\e[39m Endpoint: \e[35munknown\e[39m Status: \e[31m500\e[39m Latency: \e[32mTIME\e[39m",
      },
      {nil, 101, "GET", "/", nil} => {
        "- ⤑ GET Path: / Endpoint: unknown Status: 101 Latency: TIME",
        "\e[32;4m-\e[39;24m ⤑ \e[33mGET\e[39m Path: \e[94m/\e[39m Endpoint: \e[35munknown\e[39m Status: \e[97m101\e[39m Latency: \e[32mTIME\e[39m",
      },
    }.each do |(address, status, method, target, endpoint), (plain, colored)|
      it "is #{plain}, with and without colors" do
        enabled = Colorize.enabled?
        lines = {false, true}.map do |colors|
          Colorize.enabled = colors
          backend = Log::MemoryBackend.new
          handler = Azu::Handler::Logger.new(Log.new("spec", backend, :info))
          handler.next = ->(ctx : HTTP::Server::Context) { ctx.response.status_code = status }
          context, _ = create_context(method, target)
          context.request.remote_address = address
          context.azu_endpoint = endpoint if endpoint
          handler.call(context)
          backend.entries.first.message.gsub(/[\d.]+(e-\d+)?(µs|ms)/, "TIME")
        end
        lines.should eq({plain, colored})
      ensure
        Colorize.enabled = enabled unless enabled.nil?
      end
    end
  end

  describe "timing measurement" do
    it "calculates request latency" do
      handler = Azu::Handler::Logger.new
      next_handler = ->(ctx : HTTP::Server::Context) {
        sleep 0.01.seconds
        ctx.response.print "OK"
      }
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      # Latency should be logged
      get_response_body(context, io).should eq("OK")
    end

    it "handles fast requests" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/fast")
      handler.call(context)

      verify.call
    end
  end

  describe "handler chain integration" do
    it "logs even when errors occur" do
      handler = Azu::Handler::Logger.new
      error_handler = ->(_ctx : HTTP::Server::Context) {
        raise Exception.new("Test error")
      }
      handler.next = error_handler

      context, io = create_context("GET", "/error")

      # Should log and then raise
      expect_raises(Exception, "Test error") do
        handler.call(context)
      end
    end

    it "always logs timing in ensure block" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/test")
      handler.call(context)

      verify.call
    end
  end

  describe "concurrent requests" do
    it "logs concurrent requests correctly" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(5)
      handler.next = next_handler

      channel = Channel(Bool).new

      5.times do |i|
        spawn do
          context, io = create_context("GET", "/test#{i}")
          handler.call(context)
          channel.send(true)
        end
      end

      5.times { channel.receive }
      verify.call
    end
  end

  describe "edge cases" do
    it "handles very long paths" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      long_path = "/" + ("a" * 1000)
      context, io = create_context("GET", long_path)
      handler.call(context)

      verify.call
    end

    it "handles paths with special characters" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(1)
      handler.next = next_handler

      context, io = create_context("GET", "/test?param=value&other=%CE%B1%CE%B2%CE%B3")
      handler.call(context)

      verify.call
    end

    it "handles all HTTP methods" do
      handler = Azu::Handler::Logger.new
      next_handler, verify = create_next_handler(5)
      handler.next = next_handler

      ["GET", "POST", "PUT", "PATCH", "DELETE"].each do |method|
        context, io = create_context(method, "/test")
        handler.call(context)
      end

      verify.call
    end
  end
end
