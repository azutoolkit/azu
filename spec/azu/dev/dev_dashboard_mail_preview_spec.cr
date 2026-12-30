require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../../src/azu/mail/mail"
require "../../support/integration_helpers"

include IntegrationHelpers

class SpecShopMailerPreview < Azu::Mail::Preview
  def welcome : Azu::Mail::Message
    message(html: %(<script>steal()</script><img src="cid:logo.png"><img src="cid:other.png">), text: "Hello <Ada>")
      .inline("logo.png", Bytes[1, 2, 3], "image/png").attach("terms.txt", "x", "text/plain")
  end

  def text_only : Azu::Mail::Message
    message(text: "Only text")
  end

  def nobody : Azu::Mail::Message
    Azu::Mail::Message.new(to: [] of String, from: "shop@example.com", subject: "x", text: "x")
  end

  def broken : Azu::Mail::Message
    message(text: ENV["SPEC_PREVIEW_DATA"]? || raise "preview data is missing")
  end

  def with_argument(name : String) : Azu::Mail::Message
    message(text: name)
  end

  private def message(html : String? = nil, text : String? = nil) : Azu::Mail::Message
    Azu::Mail::Message.new(to: "Ada <ada@example.com>", from: "shop@example.com", subject: "Hi <b>Ada</b>", html: html, text: text)
  end
end

private def get(query : String, env = Azu::Environment::Development, host : String = "localhost:4000") : {HTTP::Server::Response, String}
  with_azu_env(env) do
    handler = Azu::Handler::DevDashboard.new
    handler.next, _ = create_next_handler(1)
    context, io = create_context("GET", "/dev-dashboard#{query}", HTTP::Headers{"Host" => host})
    handler.call(context)
    context.response.close
    {context.response, HTTP::Client::Response.from_io(io.rewind).body}
  end
end

private def preview(name : String, part : String? = nil) : String
  Azu::Dev::MailPreviewPage.path("", "SpecShopMailer##{name}", part)
end

describe "Dev dashboard mail previews" do
  it "lists the public methods without arguments" do
    names = Azu::Mail::Preview.all.map(&.name).select(&.starts_with?("SpecShopMailer"))
    names.should eq(%w[SpecShopMailer#broken SpecShopMailer#nobody SpecShopMailer#text_only SpecShopMailer#welcome])
    get("")[1].should contain "/dev-dashboard/mail/preview?name=SpecShopMailer%23welcome"
  end

  it "shows the headers and files, escaped, and frames the HTML without letting it run" do
    response, page = get(preview("welcome"))
    response.status_code.should eq(200)
    page.should contain "Hi &lt;b&gt;Ada&lt;/b&gt;"
    page.should contain "&quot;Ada&quot; &lt;ada@example.com&gt;"
    page.should contain "terms.txt (text/plain, 1B)"
    page.should contain "sandbox=''"
    page.should_not contain "steal()"
    page.should_not contain "cannot be sent"
  end

  it "answers the HTML body alone under a sandbox policy, inline files in place" do
    response, body = get(preview("welcome", "body"))
    response.headers["Content-Security-Policy"].should start_with("sandbox; default-src 'none'")
    body.should contain %(src="data:image/png;base64,AQID")
    body.should contain %(src="cid:other.png")
  end

  it "shows the text when it is asked for, or when there is no HTML" do
    get(preview("welcome", "text"))[1].should contain "Hello &lt;Ada&gt;"
    page = get(preview("text_only"))[1]
    page.should contain "Only text"
    page.should_not contain "<iframe"
  end

  it "says why a message could not be sent" do
    get(preview("nobody"))[1].should contain "The message has no recipient"
  end

  it "answers with the exception page when the preview raises" do
    response, page = get(preview("broken"))
    response.status_code.should eq(500)
    page.should contain "preview data is missing"
  end

  it "answers 404 for an unknown name, 403 for a foreign host, and nothing outside development" do
    get("/mail/preview?name=Nope")[0].status_code.should eq(404)
    get(preview("welcome"), host: "evil.example.com")[0].status_code.should eq(403)
    get(preview("welcome"), env: Azu::Environment::Production)[1].should eq("OK")
  end

  it "exports names and addresses to azu dev, never what a preview shows" do
    Azu::Handler::DevDashboard.new
    config = Azu.current_config
    metrics = Azu::PerformanceMetrics.new
    json = Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log).telemetry(config).to_json
    row = JSON.parse(json)["mailers"]["registered"].as_a.find! { |entry| entry["name"] == "SpecShopMailer#welcome" }
    row["path"].as_s.should eq("/dev-dashboard/mail/preview?name=SpecShopMailer%23welcome")
    json.should_not contain "ada@example.com"
  end
end
