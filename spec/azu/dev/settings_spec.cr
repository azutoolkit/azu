require "../../spec_helper"
require "../../../src/azu/dev/dev"

private LOCAL = {"Host" => "127.0.0.1:4000", "X-Requested-With" => "azu-dashboard"}

private def in_project(files = {} of String => String, git : Bool = true, &)
  dir = File.tempname("azu-settings")
  Dir.mkdir(dir)
  files.each { |name, text| File.write(File.join(dir, name), text) }
  Process.run("git", ["init", "-q"], chdir: dir) if git
  yield dir
ensure
  FileUtils.rm_rf(dir) if dir
end

private def with_env(vars : Hash(String, String?), &)
  before = vars.keys.to_h { |name| {name, ENV[name]?} }
  vars.each { |name, value| ENV[name] = value }
  yield
ensure
  before.try(&.each { |name, value| ENV[name] = value })
end

private def named(settings : Azu::Dev::Settings, name : String) : Azu::Dev::Settings::Setting
  settings.all.find { |setting| setting.name == name } || raise "#{name} is not listed"
end

private def post(path : String, body : String, headers = LOCAL, remote = "127.0.0.1") : {Int32, String}
  io = IO::Memory.new
  request = HTTP::Request.new("POST", path, HTTP::Headers.new.tap { |all| headers.each { |name, value| all[name] = value } }, body)
  request.remote_address = Socket::IPAddress.new(remote, 50_000)
  response = HTTP::Server::Response.new(io)
  Azu::Handler::DevDashboard.new.call(HTTP::Server::Context.new(request, response))
  response.close
  answer = HTTP::Client::Response.from_io(IO::Memory.new(io.to_s))
  {answer.status_code, answer.body}
end

describe Azu::Dev::Settings do
  it "lists names, where each comes from and what is missing, without a value" do
    in_project({
      ".gitignore"   => ".env\n.env.local\n",
      ".env"         => "SPEC_API_KEY=from-base\nSPEC_PLAIN=1\nPATH=/evil\n",
      ".env.local"   => "SPEC_API_KEY=from-local\n",
      ".env.example" => "SPEC_ASKED=\n",
    }) do |dir|
      with_env({"SPEC_API_KEY" => "from-local", "SPEC_PLAIN" => "2", "SPEC_ASKED" => nil}) do
        settings = Azu::Dev::Settings.new(dir)
        key = named(settings, "SPEC_API_KEY")
        {key.secret, key.set, key.origin, key.restart}.should eq({true, true, ".env.local", false})
        plain = named(settings, "SPEC_PLAIN")
        {plain.secret, plain.origin, plain.restart}.should eq({false, "environment", true})
        named(settings, "SPEC_ASKED").set.should be_false
        settings.all.map(&.name).should_not contain "PATH"
        settings.all.to_s.should_not contain "from-local"
      end
    end
  end

  it "takes an address with a password for a secret" do
    in_project({".env" => "SPEC_ADDRESS=postgres://ada:pw@localhost/db\n"}) do |dir|
      named(Azu::Dev::Settings.new(dir), "SPEC_ADDRESS").secret.should be_true
    end
  end

  it "reveals a listed setting only" do
    in_project({".env" => "SPEC_TOKEN=abc\n"}) do |dir|
      settings = Azu::Dev::Settings.new(dir)
      settings.reveal("SPEC_TOKEN").should eq "abc"
      expect_raises(Azu::Dev::Settings::Refused, "not a setting") { settings.reveal("HOME") }
    end
  end

  it "saves in .env.local, readable by the owner only, and keeps the rest of the file" do
    in_project({".gitignore" => ".env*\n", ".env.local" => "# mine\nSPEC_A=1 # one\n\nSPEC_B='two\nlines'\n"}) do |dir|
      settings = Azu::Dev::Settings.new(dir)
      settings.save("SPEC_A", %(new "value" # \\ $HOME)).should eq ".env.local"
      settings.save("SPEC_B", "b").should eq ".env.local"
      settings.save("SPEC_NEW_KEY", "line\nline").should eq ".env.local"
      path = File.join(dir, ".env.local")
      File.read(path).should eq %(# mine\nSPEC_A="new \\"value\\" # \\\\ $HOME" # one\n\nSPEC_B=b\nSPEC_NEW_KEY="line\\nline"\n)
      Azu::Env.parse(File.read(path)).should eq({"SPEC_A" => %(new "value" # \\ $HOME), "SPEC_B" => "b", "SPEC_NEW_KEY" => "line\nline"})
      File.info(path).permissions.value.should eq 0o600
      Dir.children(dir).sort!.should eq [".env.local", ".git", ".gitignore"]
      named(settings, "SPEC_A").restart.should be_true
    end
  end

  it "saves in .env when that decides the setting, and never in the committed .env.development" do
    in_project({".gitignore" => ".env\n.env.local\n", ".env" => "SPEC_A=1\nSPEC_B=1\n", ".env.#{Azu::Env.environment}" => "SPEC_B=2\n"}) do |dir|
      settings = Azu::Dev::Settings.new(dir)
      settings.save("SPEC_A", "3").should eq ".env"
      settings.save("SPEC_B", "3").should eq ".env.local"
      File.read(File.join(dir, ".env.#{Azu::Env.environment}")).should eq "SPEC_B=2\n"
    end
  end

  it "refuses a file git would commit" do
    in_project do |dir|
      expect_raises(Azu::Dev::Settings::Refused, "not ignored by git") { Azu::Dev::Settings.new(dir).save("SPEC_A", "1") }
      Dir.children(dir).should eq [".git"]
    end
    in_project({".gitignore" => ".env*\n", ".env.local" => "SPEC_A=1\n"}) do |dir|
      Process.run("git", ["add", "-f", ".env.local"], chdir: dir) # ignored, but tracked all the same
      expect_raises(Azu::Dev::Settings::Refused, "not ignored by git") { Azu::Dev::Settings.new(dir).save("SPEC_A", "2") }
    end
  end

  it "refuses what is no setting, and an empty value" do
    in_project({".gitignore" => ".env*\n"}) do |dir|
      settings = Azu::Dev::Settings.new(dir)
      ["", "A B", "A=1\nB", "1A"].each { |name| expect_raises(Azu::Dev::Settings::Refused, "named with") { settings.save(name, "1") } }
      ["PATH", "LD_PRELOAD", "ld_preload"].each { |name| expect_raises(Azu::Dev::Settings::Refused, "how processes start") { settings.save(name, "1") } }
      expect_raises(Azu::Dev::Settings::Refused, "Type a value") { settings.save("SPEC_A", "") }
      File.exists?(File.join(dir, ".env.local")).should be_false
    end
  end

  it "refuses to touch a file it cannot read" do
    in_project({".gitignore" => ".env*\n", ".env.local" => "SPEC_A='open\n"}) do |dir|
      expect_raises(Azu::Dev::Settings::Refused, ".env.local:1") { Azu::Dev::Settings.new(dir).save("SPEC_A", "1") }
      File.read(File.join(dir, ".env.local")).should eq "SPEC_A='open\n"
      File.write(File.join(dir, ".env"), "SPEC_C=1\n")
      settings = Azu::Dev::Settings.new(dir)
      settings.all.map(&.name).should contain "SPEC_C"
      settings.problems.first.should start_with ".env.local:1"
    end
  end

  it "refuses an address of another kind than the app declares" do
    Azu::Infrastructure.database(:spec_main, url: "SPEC_DATABASE_URL", engine: :postgres)
    in_project({".gitignore" => ".env*\n"}) do |dir|
      expect_raises(Azu::Dev::Settings::Refused, "starts with postgres") { Azu::Dev::Settings.new(dir).save("SPEC_DATABASE_URL", "redis://localhost") }
    end
  ensure
    Azu::Infrastructure.reset!
    Azu::Env.reset_required_at_boot!
  end

  it "keeps a linked file a link, and Windows line ends" do
    in_project({".gitignore" => ".env*\n", ".env.real" => "SPEC_A=1\r\nSPEC_B=2\r\n"}) do |dir|
      File.symlink(File.join(dir, ".env.real"), File.join(dir, ".env.local"))
      Azu::Dev::Settings.new(dir).save("SPEC_A", "3")
      File.symlink?(File.join(dir, ".env.local")).should be_true
      File.read(File.join(dir, ".env.real")).should eq "SPEC_A=3\r\nSPEC_B=2\r\n"
    end
  end

  describe "the dashboard" do
    around_each do |example|
      in_project { |dir| Dir.cd(dir) { with_azu_env(Azu::Environment::Development) { example.run } } }
    end

    it "answers this machine's own page only" do
      %w[settings features].each do |tool|
        body = %({"action":"show","name":"SPEC_X"})
        post("/dev-dashboard/#{tool}", body, remote: "10.0.0.5")[0].should eq 403
        post("/dev-dashboard/#{tool}", body, headers: {"Host" => "localhost:4000"})[0].should eq 403
        post("/dev-dashboard/#{tool}", body, headers: LOCAL.merge({"Origin" => "http://evil.test"}))[0].should eq 403
        post("/dev-dashboard/#{tool}", %({"action":"drop"}))[0].should eq 400
      end
    end

    it "shows a value when it is asked for, and has none in the page" do
      Azu::Env.require_at_boot("SPEC_SHOWN_SECRET")
      with_env({"SPEC_SHOWN_SECRET" => "h1dden-value"}) do
        html = Azu::Components::DevDashboardComponent.new.render
        html.should contain "SPEC_SHOWN_SECRET"
        html.should_not contain "h1dden-value"
        post("/dev-dashboard/settings", %({"action":"show","name":"SPEC_SHOWN_SECRET"})).should eq({200, %({"secret":"h1dden-value"})})
        post("/dev-dashboard/settings", %({"action":"show","name":"HOME"}))[0].should eq 422
      end
    ensure
      Azu::Env.reset_required_at_boot!
    end
  end
end

describe "Azu::Env.assign" do
  it "replaces the assignment that counts, wherever it stands" do
    Azu::Env.assign("A=1\nexport A = 2 # last\nB=3", "A", "x").should eq "A=1\nexport A = x # last\nB=3"
    Azu::Env.assign("B=3", "A", "x").should eq "B=3\nA=x\n"
    Azu::Env.assign("A=\nB=1\n", "A", "x").should eq "A=x\nB=1\n"
    Azu::Env.assign("# A=1\nAA=2\n", "A", "x").should eq "# A=1\nAA=2\nA=x\n"
  end

  it "writes any value so that it is read back the same" do
    ["plain", "a b", "#x", " lead", "'q'", %("), "\\", "\\n", "a\nb\r\tc", "$X `id`", "é✓", "a=b&c"].each do |value|
      ["", "A=old\n", "A=\"old\nold\" # c\nB=1"].each do |source|
        Azu::Env.parse(Azu::Env.assign(source, "A", value))["A"].should eq value
      end
    end
  end
end
