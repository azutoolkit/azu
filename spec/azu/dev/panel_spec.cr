require "../../spec_helper"
require "../../../src/azu/dev/dev"

private class SpecPanel < Azu::Dev::Panel
  class_property broken = false
  class_getter done = [] of {String, String}

  def content : Nil
    raise "no data" if SpecPanel.broken
    card "Deploys", "send" do
      paragraph "<script>alert(1)</script>"
      action_button "Go", "go", value: "7", confirm: "Really?"
    end
  end

  def count : Int32
    3
  end

  def perform(action : String, value : String) : String
    return super unless action == "go"
    SpecPanel.done << {action, value}
    "Went with #{value}"
  end
end

private def html : String
  Azu::Components::DevDashboardComponent.new.render
end

private def post(body : String, headers = {} of String => String) : {Int32, JSON::Any}
  given = {"Host" => "localhost:4000", "X-Requested-With" => "azu-dashboard"}.merge(headers)
  request = HTTP::Request.new("POST", "/dev-dashboard/panels/run", HTTP::Headers.new.merge!(given), body)
  request.remote_address = Socket::IPAddress.new("127.0.0.1", 50_000)
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  handler = Azu::Handler::DevDashboard.new(metrics: Azu::PerformanceMetrics.new)
  Azu.with_config(Azu::Configuration.new.tap { |config| config.env = Azu::Environment::Development }) do
    handler.call(HTTP::Server::Context.new(request, response))
  end
  response.close
  {response.status_code, JSON.parse(HTTP::Client::Response.from_io(io.rewind).body)}
end

describe Azu::Dev::Panel do
  # The other specs count the dashboard's own tabs.
  around_each do |example|
    before = Azu::Dev::Panels.instance
    Azu::Dev::Panels.instance = Azu::Dev::Panels.new
    Azu::Dev.panel("spec-panel", "Spec panel", "A tab of a library") { SpecPanel.new }
    Azu::Dev.panel("spec-group", "Another", group: "Elsewhere") { SpecPanel.new }
    example.run
  ensure
    Azu::Dev::Panels.instance = before if before
  end

  it "is a tab after the last one of its group, with its count" do
    page = html
    page.should contain "id='panel-spec-panel'"
    page.should match(/id='count-spec-panel'[^>]*>3</)
    (page.index!("id='tab-tasks'") < page.index!("id='tab-spec-panel'") < page.index!("id='tab-config'")).should be_true
    page.index!("id='tab-spec-group'").should be > page.index!("id='tab-config'")
  end

  it "escapes what a panel writes and says which panel a button belongs to" do
    page = html
    page.should_not contain "<script>alert(1)"
    page.should contain "data-panel='spec-panel' data-run='go' data-value='7' data-confirm='Really?'"
  end

  it "shows a panel that fails as failed, with the rest of the dashboard" do
    SpecPanel.broken = true
    page = html
    page.should contain "This panel failed"
    page.should contain "id='panel-config'"
  ensure
    SpecPanel.broken = false
  end

  it "does what a button asks for" do
    post(%({"panel":"spec-panel","action":"go","value":"7"})).should eq({200, JSON.parse(%({"message":"Went with 7"}))})
    SpecPanel.done.should eq [{"go", "7"}]
  end

  it "refuses an unknown action, an unknown panel, and anyone but this machine's dashboard" do
    SpecPanel.done.clear
    post(%({"panel":"spec-panel","action":"nope"}))[0].should eq 422
    post(%({"panel":"nope","action":"go"}))[0].should eq 422
    post(%({"panel":"spec-panel","action":"go"}), {"Host" => "evil.test"})[0].should eq 403
    post(%({"panel":"spec-panel","action":"go"}), {"Origin" => "http://evil.test"})[0].should eq 403
    post(%({"panel":"spec-panel","action":"go"}), {"X-Requested-With" => ""})[0].should eq 403
    SpecPanel.done.should be_empty
  end

  it "refuses an id that is taken or cannot be one" do
    ["spec-panel", "routes", "Not an id"].each do |id|
      expect_raises(ArgumentError) { Azu::Dev.panel(id, "Taken") { SpecPanel.new } }
    end
  end
end
