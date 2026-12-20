require "../../spec_helper"

private def claims(json : String) : Hash(String, JSON::Any)
  JSON.parse(json).as_h
end

describe Azu::Auth::Agent do
  it "is an agent, never a person, and says whom it acts for" do
    person = Azu::Auth::Identity.new("user-7", name: "Ada")
    agent = Azu::Auth::Agent.new("reviewer-bot", name: "reviewer-bot", delegator: person, supervisor: "ada",
      permissions: ["reviews:read"])

    agent.agent?.should be_true
    agent.human?.should be_false
    agent.id.should eq "reviewer-bot"
    agent.agent_id.should eq "reviewer-bot"
    agent.delegator.try(&.id).should eq "user-7"
    agent.delegated?.should be_true
    agent.supervisor.should eq "ada"
    agent.auth_scheme.should eq :agent
    agent.has_scope?("reviews:read").should be_true
  end

  it "acts for no one unless given a delegator" do
    agent = Azu::Auth::Agent.new("ci-bot")
    agent.delegated?.should be_false
    agent.delegator.should be_nil
    agent.chain.should eq ["ci-bot"]
  end

  it "leaves every other principal a person" do
    Azu::Auth::Identity.new("user-1").agent?.should be_false
    Azu::Auth::Identity.new("user-1").human?.should be_true
  end
end

describe "Azu::Auth::Identity.from_claims with an act claim (RFC 8693)" do
  it "makes the actor the principal and the subject its delegator" do
    payload = claims(%({"sub":"user-7","name":"Ada","scope":"reviews:read reviews:comment",
      "act":{"sub":"agent:reviewer","client_id":"reviewer-app"},"cid":"reviewer-app"}))
    principal = Azu::Auth::Identity.from_claims(payload)

    principal.should be_a(Azu::Auth::Agent)
    principal.agent?.should be_true
    agent = principal.as(Azu::Auth::Agent)
    agent.id.should eq "agent:reviewer"
    agent.client.should eq "reviewer-app"
    agent.delegator.try(&.id).should eq "user-7"
    agent.delegator.try(&.name).should eq "Ada"
    agent.has_scope?("reviews:comment").should be_true
    agent.claims["sub"].as_s.should eq "user-7"
  end

  it "keeps a nested act as the chain, the current actor first" do
    payload = claims(%({"sub":"user-7","act":{"sub":"agent:planner","act":{"sub":"agent:orchestrator"}}}))
    agent = Azu::Auth::Identity.from_claims(payload).as(Azu::Auth::Agent)

    agent.id.should eq "agent:planner"
    agent.chain.should eq ["agent:planner", "agent:orchestrator"]
  end

  it "ignores an act claim without a subject" do
    payload = claims(%({"sub":"user-7","act":{"client_id":"x"}}))
    Azu::Auth::Identity.from_claims(payload).agent?.should be_false
  end

  it "reads a token without act as a person, as before" do
    Azu::Auth::Identity.from_claims(claims(%({"sub":"user-7"}))).agent?.should be_false
  end
end

describe Azu::Auth::AgentToken do
  it "makes tokens with the prefix that only their digest can find" do
    token = Azu::Auth::AgentToken.generate("vtg_")
    token.should start_with "vtg_"
    Azu::Auth::AgentToken.shaped?(token, "vtg_").should be_true
    Azu::Auth::AgentToken.shaped?(token, "abc_").should be_false
    Azu::Auth::AgentToken.shaped?("vtg_short", "vtg_").should be_false
    Azu::Auth::AgentToken.digest(token).should eq Digest::SHA256.hexdigest(token)
    Azu::Auth::AgentToken.hint(token).should eq token[-4..]
    Azu::Auth::AgentToken.generate("vtg_").should_not eq token
  end

  it "refuses a prefix that would make tokens hard to recognise" do
    expect_raises(ArgumentError) { Azu::Auth::AgentToken.generate("VTG") }
    expect_raises(ArgumentError) { Azu::Auth::AgentToken.generate("a_") }
  end
end

private record AgentSpecReview, author_id : String

private struct AgentSpecReviewPolicy
  include Azu::Policy(AgentSpecReview)

  def approve? : Bool
    human? && record.author_id != principal.id
  end

  def read? : Bool
    agent? || human?
  end
end

describe "Azu::Policy agent? and human?" do
  it "keeps a decision for people with one line" do
    review = AgentSpecReview.new("ada")
    AgentSpecReviewPolicy.new(Azu::Auth::Identity.new("bob"), review).approve?.should be_true
    AgentSpecReviewPolicy.new(Azu::Auth::Identity.new("ada"), review).approve?.should be_false
    AgentSpecReviewPolicy.new(Azu::Auth::Agent.new("agent:x"), review).approve?.should be_false
    AgentSpecReviewPolicy.new(Azu::Auth::Agent.new("agent:x"), review).read?.should be_true
  end
end
