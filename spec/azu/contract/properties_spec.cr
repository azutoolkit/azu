require "../../spec_helper"
require "../../../src/azu/contract/check"

module PropertiesSpec
  struct SignUp
    include Azu::Request

    getter name : String = ""
    getter age : Int32 = 0
    getter role : String = "user"

    validate name, presence: true, size: 2..5
    validate age, gte: 18, lt: 130
    validate role, in: %w[user admin]
  end

  struct Created
    include Azu::Response

    def initialize(@body : String)
    end

    def render
      @body
    end
  end

  # Correct: the contract decides, the code only runs on what it accepts.
  struct Sound
    include Azu::Endpoint(SignUp, Created)

    post "/sound"

    def call : Created
      Created.new({name: sign_up.name}.to_json)
    end
  end

  # A planted bug: an admin aged 100 or more makes the code fail.
  struct Planted
    include Azu::Endpoint(SignUp, Created)

    post "/planted"

    def call : Created
      raise "age overflow" if sign_up.role == "admin" && sign_up.age >= 100
      Created.new("{}")
    end
  end

  def self.client : Azu::Testing::Client
    app = Azu::App.new
    app.config.env = Azu::Environment::Production
    app.routes do
      post "/sound", Sound
      post "/planted", Planted
    end
    Azu::Testing::Client.new(app, [Azu::Handler::Rescuer.new] of HTTP::Handler)
  end
end

describe Azu::Contract::Properties do
  it "puts a case on each side of every rule, labelled by the contract" do
    cases = Azu::Contract.properties(PropertiesSpec::SignUp, seed: 1, count: 200)
    label = ->(params : Hash(String, JSON::Any)) do
      cases.find { |c| params.all? { |k, v| c.params[k]? == v } && c.params.size == params.size }.try(&.valid?)
    end
    typical = cases.first.params
    cases.first.valid?.should be_true

    label.call(typical.merge({"age" => JSON::Any.new(17_i64)})).should be_false
    label.call(typical.merge({"age" => JSON::Any.new(18_i64)})).should be_true
    label.call(typical.merge({"age" => JSON::Any.new(129_i64)})).should be_true
    label.call(typical.merge({"age" => JSON::Any.new(130_i64)})).should be_false
    label.call(typical.merge({"name" => JSON::Any.new("a")})).should be_false
    label.call(typical.merge({"name" => JSON::Any.new("aaaaaa")})).should be_false
    label.call(typical.merge({"role" => JSON::Any.new("admin")})).should be_true
    cases.any? { |c| !c.valid? && c.params["role"]?.try(&.as_s?).try { |r| !%w[user admin].includes?(r) } }.should be_true
    cases.select(&.valid?.!).all?(&.problems.any?).should be_true
  end

  it "gives the same cases for the same seed" do
    a = Azu::Contract.properties(PropertiesSpec::SignUp, seed: 7, count: 60).map(&.json)
    b = Azu::Contract.properties(PropertiesSpec::SignUp, seed: 7, count: 60).map(&.json)
    a.should eq b
    a.uniq.size.should eq a.size
  end
end

describe "Azu::Contract.check" do
  it "passes an endpoint that answers what its contract says" do
    report = Azu::Contract.check(PropertiesSpec.client, PropertiesSpec::SignUp, "POST", "/sound", seed: 3, count: 60)

    report.ok?.should be_true, failure_message: report.to_s
    report.cases.count(&.valid?).should be > 0
    report.cases.count(&.valid?.!).should be > 0
  end

  it "finds a planted error and shrinks it to the fields that cause it" do
    report = Azu::Contract.check(PropertiesSpec.client, PropertiesSpec::SignUp, "POST", "/planted", seed: 3, count: 100)

    report.ok?.should be_false
    failure = report.failures.first
    failure.status.should eq 500
    failure.shrunk["role"].should eq "admin"
    failure.shrunk["age"].as_i.should be >= 100
    typical = report.cases.first.params
    report.failures.each do |each|
      each.shrunk.keys.sort.should eq typical.keys.sort
      each.shrunk.keys.reject { |key| each.shrunk[key] == typical[key] }.sort.should eq ["age", "role"]
    end
    report.failures.any? { |each| each.sent.params != each.shrunk }.should be_true
    report.to_s.should contain "seed 3"
    report.to_s.should contain %("role":"admin")
  end
end
