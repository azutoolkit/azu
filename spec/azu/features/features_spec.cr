require "../../spec_helper"
require "../../../src/azu/features"
require "../../../src/azu/testing/testing"
require "file_utils"

private REDIS_URL = ENV["REDIS_URL"]? || "redis://localhost:6379/0"

private def redis_available? : Bool
  redis = Redis.new(url: REDIS_URL, reconnect: false)
  redis.ping
  redis.close
  true
rescue
  false
end

private def registry : Azu::Features::Registry
  registry = Azu::Features::Registry.new
  registry.define :checkout, description: "One-page checkout"
  registry.define :legacy, default: true
  registry.define :search, percentage: 30
  registry
end

private def with_env(name : String, value : String, &)
  previous = ENV[name]?
  ENV[name] = value
  yield
ensure
  ENV[name] = previous
end

module FeaturesSpec
  struct Gated
    include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

    require_feature :checkout, for: context.request.headers["X-User"]?

    def call : Azu::Response::Empty
      context.response << "in"
      Azu::Response::Empty.new
    end
  end
end

describe Azu::Features do
  it "answers a flag's default until it is switched" do
    flags = registry
    flags.active?(:checkout).should be_false
    flags.active?("legacy").should be_true

    flags.switch(:checkout, true)
    flags.active?(:checkout).should be_true
    flags.switch(:legacy, false)
    flags.active?(:legacy).should be_false

    flags.reset(:checkout)
    flags.active?(:checkout).should be_false
  end

  it "switches a flag for one scope, which wins over the flag's own switch" do
    flags = registry
    flags.switch(:checkout, true, 42)
    flags.active?(:checkout, 42).should be_true
    flags.active?(:checkout, "42").should be_true
    flags.active?(:checkout, 43).should be_false
    flags.active?(:checkout).should be_false

    flags.switch(:checkout, true)
    flags.switch(:checkout, false, 43)
    flags.active?(:checkout, 43).should be_false
    flags.active?(:checkout, 44).should be_true
  end

  it "rolls out to a stable share of the scopes, and to nobody without a scope" do
    flags = registry
    on = (1..2000).count { |id| flags.active?(:search, id) }
    (500..700).should contain(on)
    (1..50).each { |id| flags.active?(:search, id).should eq flags.active?(:search, id) }
    flags.active?(:search).should be_false

    flags.rollout(:search, 100)
    (1..50).all? { |id| flags.active?(:search, id) }.should be_true
    flags.rollout(:search, 0)
    (1..50).none? { |id| flags.active?(:search, id) }.should be_true

    before = (1..500).select { |id| Azu::Features::Registry.bucket("search", id.to_s) < 30 }
    after = (1..500).select { |id| Azu::Features::Registry.bucket("search", id.to_s) < 60 }
    (before - after).should be_empty
  end

  it "lets FEATURE_<NAME> decide before anything else, and refuses a value that is not a boolean" do
    flags = registry
    flags.switch(:checkout, false)
    with_env("FEATURE_CHECKOUT", "on") { flags.active?(:checkout).should be_true }
    flags.switch(:legacy, true, 7)
    with_env("FEATURE_LEGACY", "0") { flags.active?(:legacy, 7).should be_false }
    with_env("FEATURE_CHECKOUT", "maybe") do
      expect_raises(Azu::Env::InvalidError) { flags.active?(:checkout) }
      config = Azu::Configuration.new
      config.features.define :checkout
      expect_raises(Azu::Configuration::BootError, /FEATURE_CHECKOUT/) { config.check_boot }
    end
  end

  it "refuses unknown flags, bad names and bad percentages" do
    flags = registry
    expect_raises(Azu::Features::UnknownFeature, /No feature named chekout/) { flags.active?(:chekout) }
    expect_raises(Azu::Features::UnknownFeature) { flags.switch(:nope, true) }
    expect_raises(ArgumentError, /not a feature name/) { flags.define "New Checkout" }
    expect_raises(ArgumentError, /0 to 100/) { flags.define :x, percentage: 101 }
    expect_raises(ArgumentError, /0 to 100/) { flags.rollout(:search, -1) }
  end

  it "forces a flag inside a block and restores what was there" do
    flags = registry
    with_env("FEATURE_CHECKOUT", "false") do
      flags.with(:checkout, true) do
        flags.active?(:checkout).should be_true
        flags.with(:checkout, false) { flags.active?(:checkout).should be_false }
        flags.active?(:checkout).should be_true
      end
      flags.active?(:checkout).should be_false
    end
  end

  it "gates an endpoint and a template through the current app" do
    dir = File.tempname("azu-features")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "page.jinja"), %({% if feature("checkout", for=user) %}new{% else %}old{% endif %}))
    app = Azu::App.new
    app.config.env = Azu::Environment::Test
    app.config.templates.path = dir
    app.config.features.define :checkout
    app.routes { get "/checkout", FeaturesSpec::Gated }
    client = Azu::Testing::Client.new(app)

    client.get("/checkout").status_code.should eq 404
    Azu.with_config(app.config) do
      Azu::Features.enable(:checkout, for: "ada")
      app.config.templates.render("page.jinja", {user: "ada"}).should eq "new"
      app.config.templates.render("page.jinja", {user: "bob"}).should eq "old"
      Azu::Features.definitions.map(&.name).should eq ["checkout"]
    end
    client.get("/checkout", headers: HTTP::Headers{"X-User" => "ada"}).body.should eq "in"
    client.get("/checkout", headers: HTTP::Headers{"X-User" => "bob"}).status_code.should eq 404
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "updates a flag's state in the memory store from what it holds" do
    store = Azu::Features::Store::Memory.new
    store.update("checkout", &.switched(true, "a"))
    store.update("checkout", &.switched(true, "b"))
    store.get("checkout").not_nil!.scopes.should eq({"a" => true, "b" => true})
  end

  describe Azu::Features::Store::Redis do
    it "shares switches between nodes, within the cache's lifetime" do
      next pending!("Redis is not running") unless redis_available?

      key = "azu:features:spec:#{Random::Secure.hex(4)}"
      with_fake_clock do |clock|
        one = registry.tap { |flags| flags.store = Azu::Features::Store::Redis.new(REDIS_URL, key, 5.seconds) }
        two = registry.tap { |flags| flags.store = Azu::Features::Store::Redis.new(REDIS_URL, key, 5.seconds) }

        two.active?(:checkout).should be_false
        one.switch(:checkout, true)
        one.switch(:checkout, false, 9)
        one.active?(:checkout).should be_true
        two.active?(:checkout).should be_false
        clock.advance(6.seconds)
        two.active?(:checkout).should be_true
        two.active?(:checkout, 9).should be_false

        one.reset(:checkout)
        clock.advance(6.seconds)
        two.active?(:checkout).should be_false
      ensure
        Redis.new(url: REDIS_URL).del(key)
      end
    end

    it "keeps a switch another node made after this one read the flag" do
      next pending!("Redis is not running") unless redis_available?

      key = "azu:features:spec:#{Random::Secure.hex(4)}"
      begin
        one = registry.tap { |flags| flags.store = Azu::Features::Store::Redis.new(REDIS_URL, key, 1.minute) }
        two = registry.tap { |flags| flags.store = Azu::Features::Store::Redis.new(REDIS_URL, key, 1.minute) }

        one.active?(:checkout, "a").should be_false # cached for a minute
        two.switch(:checkout, true, "b")
        one.switch(:checkout, true, "a")

        fresh = registry.tap { |flags| flags.store = Azu::Features::Store::Redis.new(REDIS_URL, key, 1.minute) }
        {fresh.active?(:checkout, "a"), fresh.active?(:checkout, "b")}.should eq({true, true})
      ensure
        Redis.new(url: REDIS_URL).del(key)
      end
    end

    it "starts over when the flag changes while it is being switched" do
      next pending!("Redis is not running") unless redis_available?

      key = "azu:features:spec:#{Random::Secure.hex(4)}"
      begin
        store = Azu::Features::Store::Redis.new(REDIS_URL, key, 1.minute)
        rival = Azu::Features::Store::Redis.new(REDIS_URL, key, 1.minute)
        runs = 0
        store.update("checkout") do |state|
          runs += 1
          rival.update("checkout", &.switched(true, "b")) if runs == 1
          state.switched(true, "a")
        end

        runs.should eq(2)
        Azu::Features::Store::Redis.new(REDIS_URL, key, 1.minute).get("checkout").not_nil!.scopes.should eq({"a" => true, "b" => true})
      ensure
        Redis.new(url: REDIS_URL).del(key)
      end
    end

    it "keeps answering from the last known state when Redis is gone" do
      flags = registry
      config = Azu::Redis::Config.new(url: "redis://127.0.0.1:1/0", pool_size: 1, connect_timeout: 200.milliseconds, command_timeout: 200.milliseconds)
      flags.store = Azu::Features::Store::Redis.new(Azu::Redis.acquire(config))
      flags.active?(:checkout).should be_false
      flags.active?(:legacy).should be_true
    end
  end
end
