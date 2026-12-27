require "../spec_helper"
require "http/client"
require "../../playground/responses/page"
require "../../playground/handlers/page_errors"

# The example app's error pages over a real connection: a response written twice only shows on the wire, where the
# chunks of the second page follow the first one's.
private module PageErrorsSpec
  BROWSER   = HTTP::Headers{"Accept" => "text/html,application/xhtml+xml,*/*;q=0.8"}
  TEMPLATES = File.expand_path("../../playground/templates", __DIR__)

  # The templates and the not-found responder belong to the global configuration, which the other specs use too.
  def self.serve(env : Azu::Environment, &)
    config = Azu::CONFIG
    not_found = config.router.not_found
    config.templates.path = TEMPLATES
    with_azu_env(env) do
      handlers = [Azu::Handler::RequestId.new, Azu::Handler::Rescuer.new, ExampleApp::PageErrors.new] of HTTP::Handler
      server = HTTP::Server.new(handlers) { |context| config.router.process(context) }
      address = server.bind_unused_port("127.0.0.1")
      spawn { server.listen }
      Fiber.yield
      client = HTTP::Client.new(address.address, address.port)
      begin
        yield client
      ensure
        client.close
        server.close
      end
    end
  ensure
    config = Azu::CONFIG
    config.router.not_found = not_found
    config.templates.path.delete(TEMPLATES)
    config.templates.error_path = config.templates.error_path # builds the loader again, without the directory
  end
end

describe ExampleApp::PageErrors do
  {Azu::Environment::Development, Azu::Environment::Production}.each do |env|
    it "answers a browser's unknown path with one whole friendly page in #{env}" do
      PageErrorsSpec.serve(env) do |client|
        # The second request finds the connection as the first response left it
        2.times do
          response = client.get("/page-errors/nope", headers: PageErrorsSpec::BROWSER)

          response.status_code.should eq 404
          response.content_type.should eq "text/html"
          response.headers["X-Request-ID"]?.should_not be_nil
          response.body.scan(/<!doctype html>/i).size.should eq 1
          response.body.strip.should end_with "</html>"
          response.body.should contain "Nothing lives at /page-errors/nope."
        end
      end
    end

    it "leaves an API client's 404 to the framework in #{env}" do
      PageErrorsSpec.serve(env) do |client|
        response = client.get("/page-errors/nope", headers: HTTP::Headers{"Accept" => "application/json"})

        response.status_code.should eq 404
        response.content_type.should eq "application/json"
        JSON.parse(response.body)
        response.body.should contain "/page-errors/nope"
      end
    end
  end
end
