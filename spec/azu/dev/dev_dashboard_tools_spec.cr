require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../support/integration_helpers"

include IntegrationHelpers

private LOCAL = {"X-Requested-With" => "azu-dashboard", "Host" => "localhost:4000"}

private def send(path : String, body : String? = nil, method : String = "POST", headers : Hash(String, String) = LOCAL,
                 remote : String = "127.0.0.1") : {Int32, String}
  sent = HTTP::Headers.new
  headers.each { |name, value| sent[name] = value }
  context, io = create_context(method, path, sent, body)
  context.request.remote_address = Socket::IPAddress.new(remote, 0)
  handler = Azu::Handler::DevDashboard.new
  next_handler, _ = create_next_handler(1)
  handler.next = next_handler
  handler.call(context)
  {context.response.status_code, get_response_body(context, io)}
end

private def wait_for(run : Azu::Dev::TaskRun) : Azu::Dev::TaskRun
  1000.times do
    break unless run.running?
    sleep 1.millisecond
  end
  run
end

private def define(name : String, &block : Azu::AppTask::Run ->) : Nil
  Azu::Dev.task(name, "about <#{name}>", &block)
end

describe "Dev dashboard tools" do
  around_each { |example| with_azu_env(Azu::Environment::Development) { example.run } }

  describe Azu::Dev::LocalRequest do
    body = %({"name":"guard:none"})

    it "lets the dashboard's page on this machine through" do
      ["localhost:4000", "localhost", "127.0.0.1:4000", "[::1]:4000", "app.localhost:4000"].each do |host|
        send("/dev-dashboard/tasks/run", body, headers: LOCAL.merge({"Host" => host}))[0].should eq 404 # no such task
        send("/dev-dashboard/tasks/run", body, headers: LOCAL.merge({"Host" => host, "Origin" => "http://#{host}"}))[0].should eq 404
      end
      send("/dev-dashboard/tasks/run", body, headers: LOCAL.merge({"X-Forwarded-For" => "127.0.0.1"}))[0].should eq 404
    end

    ["cql", "tasks/run"].each do |tool|
      it "refuses everyone else at #{tool}" do
        path = "/dev-dashboard/#{tool}"
        send(path, body, remote: "10.0.0.5")[0].should eq 403
        send(path, body, headers: {"Host" => "localhost:4000"})[0].should eq 403
        send(path, body, headers: LOCAL.merge({"Origin" => "http://evil.test"}))[0].should eq 403
        # DNS rebinding: same origin, on a name that is not this machine's
        send(path, body, headers: LOCAL.merge({"Host" => "evil.test:4000", "Origin" => "http://evil.test:4000"}))[0].should eq 403
        ["127.0.0.1.evil.test", "localhost.evil.test", "evil-localhost", ""].each do |host|
          send(path, body, headers: LOCAL.merge({"Host" => host}))[0].should eq 403
        end
        send(path, body, headers: LOCAL.merge({"X-Forwarded-For" => "203.0.113.9, 127.0.0.1"}))[0].should eq 403
        send(path, body, headers: LOCAL.merge({"Forwarded" => "for=203.0.113.9;proto=https"}))[0].should eq 403
      end

      it "refuses other methods and bodies that are not an object at #{tool}" do
        path = "/dev-dashboard/#{tool}"
        send(path, method: "GET")[0].should eq 405
        send(path, "nope")[0].should eq 400
        send(path, "[1]")[0].should eq 400
        send(path, %({"code":"#{"x" * 100_001}"}))[0].should eq 413
      end

      it "is passed on outside development at #{tool}" do
        (Azu::Environment.values - [Azu::Environment::Development]).each do |env|
          with_azu_env(env) { send("/dev-dashboard/#{tool}", body)[1].should eq "OK" }
        end
      end
    end

    it "guards the output of a run" do
      send("/dev-dashboard/tasks/runs/x", method: "GET", remote: "10.0.0.5")[0].should eq 403
      send("/dev-dashboard/tasks/runs/x", method: "GET")[0].should eq 404
    end
  end

  describe Azu::Dev::Tasks do
    it "runs a task and answers its output" do
      define("spec:hello", &.puts("héllo"))
      status, body = send("/dev-dashboard/tasks/run", %({"name":"spec:hello"}))
      status.should eq 202
      id = JSON.parse(body)["id"].as_s
      wait_for(Azu::Dev::Tasks.instance.run(id).not_nil!)

      status, body = send("/dev-dashboard/tasks/runs/#{id}", method: "GET")
      status.should eq 200
      run = JSON.parse(body)
      run["state"].should eq "done"
      run["output"].should eq "héllo\n"
      run["error"].raw.should be_nil
    end

    it "keeps what a failed task printed, with the exception" do
      define("spec:fail") { |task| task.print "before"; raise ArgumentError.new("no data") }
      run = wait_for(Azu::Dev::Tasks.instance.start("spec:fail"))
      run.failed?.should be_true
      run.output.should eq "before"
      run.error.should eq "ArgumentError: no data"
    end

    it "passes the arguments on, and says which one is wrong before anything runs" do
      Azu::App.default.tasks.define("spec:args", args: ["count"]) { |task| task.print task["count"] }
      status, body = send("/dev-dashboard/tasks/run", %({"name":"spec:args","arguments":["count=3"]}))
      status.should eq 202
      wait_for(Azu::Dev::Tasks.instance.run(JSON.parse(body)["id"].as_s).not_nil!).output.should eq "3"
      status, body = send("/dev-dashboard/tasks/run", %({"name":"spec:args","arguments":["1","2"]}))
      status.should eq 422
      JSON.parse(body)["error"].as_s.should contain "spec:args takes count"
      Azu::Components::DevDashboardComponent.new.render.should contain "data-argument='count'"
    end

    it "offers the tasks of the app being served only" do
      other = Azu::App.new
      other.tasks.define("spec:other") { }
      names = Azu.with_scope(other, other.config) { Azu::Dev::Tasks.instance.definitions.map(&.name) }
      names.should eq ["spec:other"]
      Azu::Dev::Tasks.instance.definitions.map(&.name).should_not contain "spec:other"
    end

    it "runs a task once at a time" do
      gate = Channel(Nil).new
      define("spec:slow") { gate.receive }
      run = Azu::Dev::Tasks.instance.start("spec:slow")
      send("/dev-dashboard/tasks/run", %({"name":"spec:slow"}))[0].should eq 409
      gate.send(nil)
      wait_for(run).state.should eq "done"
    end

    it "refuses a name already taken" do
      define("spec:twice") { }
      expect_raises(ArgumentError, "already defined") { define("spec:twice") { } }
      expect_raises(ArgumentError, "needs a name") { Azu::Dev.task(" ") { } }
    end

    it "runs under the configuration of the app that was asked, tagged with the task" do
      seen = nil
      define("spec:config") { seen = {Azu.current_config, Azu::RequestContext.current?.try(&.endpoint)} }
      config = Azu::Configuration.new
      run = Azu.with_config(config) { Azu::Dev::Tasks.instance.start("spec:config") }
      wait_for(run)
      seen.not_nil![0].should be config
      seen.not_nil![1].should eq "Task spec:config"
    end

    it "caps the output of a run and forgets the oldest runs" do
      define("spec:loud") { |task| 5.times { task.write(Bytes.new(100_000, 'x'.ord.to_u8)) } }
      run = wait_for(Azu::Dev::Tasks.instance.start("spec:loud"))
      run.output.bytesize.should eq Azu::Dev::TaskRun::MAX_OUTPUT
      run.truncated?.should be_true

      define("spec:many") { }
      25.times { wait_for(Azu::Dev::Tasks.instance.start("spec:many")) }
      Azu::Dev::Tasks.instance.runs.size.should eq Azu::Dev::Tasks::MAX_RUNS
      Azu::Dev::Tasks.instance.run(run.id).should be_nil
    end
  end

  describe "the page" do
    it "offers the three tools and escapes what a task says about itself" do
      define("spec:b") { }
      html = Azu::Components::DevDashboardComponent.new.render
      %w[cql rest tasks].each { |id| html.should contain "id='panel-#{id}'" }
      html.should contain "data-task='spec:b'"
      html.should_not contain "about <spec"
      html.should contain "id='azd-rest-form' class='azd-rest-main' data-keep"
    end

    it "offers the three ways to run CQL, and refuses any other" do
      adapter = Azu::QueryStore.instance.adapter
      Azu::QueryStore.instance.adapter = nil
      status, answer = send("/dev-dashboard/cql", %({"code":"1","mode":"drop"}))
      status.should eq 400
      answer.should contain "explain_analyze"
      send("/dev-dashboard/cql", %({"code":"1","mode":3}))[0].should eq 400
      send("/dev-dashboard/cql", %({"code":"1","mode":"explain_analyze"}))[0].should eq 404 # accepted, but no database
      %w[validate check].each { |mode| send("/dev-dashboard/cql", %({"code":"1","mode":"#{mode}"}))[0].should eq 404 }
    ensure
      Azu::QueryStore.instance.adapter = adapter
    end

    it "says why the CQL runner is not available" do
      adapter = Azu::QueryStore.instance.adapter
      Azu::QueryStore.instance.adapter = nil
      Azu::Components::DevDashboardComponent.new.render.should contain "No database is attached"
      send("/dev-dashboard/cql", %({"code":"1"}))[0].should eq 404
    ensure
      Azu::QueryStore.instance.adapter = adapter
    end
  end

  # The pages without a side effect: read by a browser elsewhere too (a container), never under a name someone else owns
  describe "the pages that only show data" do
    around_each do |example|
      Azu::ErrorStore.instance.clear
      Azu::ErrorStore.instance.record(Azu::ExceptionPage::Report.build(Exception.new("kept-secret")))
      example.run
      Azu::ErrorStore.instance.clear
    end

    pages = -> do
      id = Azu::ErrorStore.instance.groups.first.latest_id
      ["", "/errors.json", "/errors/#{id}", "/errors/#{id}.json", "/csrf.json"].map { |page| "/dev-dashboard#{page}" }
    end

    it "refuses a domain name that could be anyone's (DNS rebinding)" do
      ["evil.test:4000", "evil.test", "localhost.evil.test", "127.0.0.1.evil.test:4000", "evil-localhost", "localhost.:4000", "localhost, evil.test", "localhost@evil.test", ""].each do |host|
        pages.call.each do |page|
          status, body = send(page, method: "GET", headers: {"Host" => host})
          {page, host, status}.should eq({page, host, 403})
          body.should contain "localhost"
          body.should_not contain "kept-secret"
          body.should_not contain "token"
        end
      end
    end

    it "answers refusals as JSON where the page is JSON" do
      JSON.parse(send("/dev-dashboard/errors.json", method: "GET", headers: {"Host" => "evil.test"})[1])["error"].as_s.should contain "localhost"
      JSON.parse(send("/dev-dashboard/errors/x", method: "GET", headers: {"Host" => "evil.test", "Accept" => "application/json"})[1])["error"].as_s.should contain "localhost"
    end

    it "clears nothing for such a name" do
      send("/dev-dashboard?clear=true", method: "GET", headers: {"Host" => "evil.test:4000"})[0].should eq 403
      Azu::ErrorStore.instance.size.should eq 1
      send("/dev-dashboard?clear=true", method: "GET", headers: {"Host" => "localhost:4000"})[0].should eq 302
      Azu::ErrorStore.instance.size.should eq 0
    end

    it "serves localhost and IP addresses, to a browser on another machine too" do
      ["localhost:4000", "LOCALHOST", "app.localhost:4000", "127.0.0.1:4000", "192.168.1.5:4000", "[::1]:4000"].each do |host|
        pages.call.each do |page|
          status, _ = send(page, method: "GET", headers: {"Host" => host}, remote: "172.17.0.1")
          {page, host, status}.should eq({page, host, 200})
        end
      end
      # No browser leaves the Host out
      send("/dev-dashboard/errors.json", method: "GET", headers: {} of String => String)[0].should eq 200
    end

    it "leaves other paths, and other environments, to the app" do
      send("/dev-dashboard/other", method: "GET", headers: {"Host" => "app.example"})[1].should_not contain "localhost"
      send("/dev-dashboard/other", method: "GET", headers: {"Host" => "app.example"})[0].should eq 200
      with_azu_env(Azu::Environment::Production) do
        send("/dev-dashboard", method: "GET", headers: {"Host" => "app.example"})[0].should eq 200
      end
    end
  end

  describe "the REST client's CSRF token" do
    it "is one the CSRF handler accepts, and none without the handler" do
      Azu::Handler::CSRF.reset_default!
      JSON.parse(send("/dev-dashboard/csrf.json", method: "GET")[1])["token"].raw.should be_nil

      csrf = Azu::Handler::CSRF.default
      csrf.next = Azu::Handler::DevDashboard.new.tap(&.next = create_next_handler(1)[0])
      context, io = create_context("GET", "/dev-dashboard/csrf.json")
      csrf.call(context)
      answer = JSON.parse(get_response_body(context, io))
      cookie = context.response.cookies[csrf.cookie_name]
      headers = HTTP::Headers{"Cookie" => "#{cookie.name}=#{cookie.value}", answer["header"].as_s => answer["token"].as_s}
      context, _ = create_context_with_remote_addr("POST", "/users", headers: headers)
      csrf.call(context)
      context.response.status_code.should eq 200
    ensure
      Azu::Handler::CSRF.reset_default!
    end
  end
end
