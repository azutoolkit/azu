require "../../../spec_helper"
require "./signing"

private alias Remote = Azu::Dev::Remote

private def approvals(pair : SignedPair, & : Remote::SignedApprovals ->) : Remote::Approvals
  settings = Remote::Configuration.new(enabled: true)
  settings.url = SignedPair::TARGET
  settings.signed do |people|
    people.asker "ana", pair.ana.line
    people.approver "sam", pair.sam.line
    yield people
  end
  settings.approvals.not_nil!
end

private def approvals(pair : SignedPair) : Remote::Approvals
  approvals(pair) { }
end

# Ana is on a list that needs nobody else.
private def alone(pair : SignedPair, & : Remote::SignedApprovals ->) : Remote::Approvals
  settings = Remote::Configuration.new(enabled: true)
  settings.url = SignedPair::TARGET
  settings.signed do |people|
    people.asker "ana", pair.ana.line
    people.without_approval = true
    yield people
  end
  settings.approvals.not_nil!
end

private def alone(pair : SignedPair) : Remote::Approvals
  alone(pair) { }
end

private def with_env(variables, &)
  before = variables.keys.to_h { |name| {name, ENV[name]?} }
  variables.each { |name, value| ENV[name] = value }
  yield
ensure
  before.try &.each { |name, value| ENV[name] = value }
end

private def from_env(variables : Hash(String, String)) : Remote::Approvals?
  with_env(variables) do
    settings = Remote::Configuration.new(enabled: true)
    settings.url = SignedPair::TARGET
    settings.approvals
  end
end

describe Azu::Dev::Remote::SignedApprovals do
  it "lets the person in whom the approver named, until the time that was signed" do
    pair = SignedPair.new
    with_fake_clock do |clock|
      list = approvals(pair)
      token = pair.token
      grant = list.grant(token).should_not be_nil
      {grant.person, grant.scopes, grant.jkt, grant.ends_at}.should eq({"ana", ["dashboard:observe"], pair.session.jkt, Azu::Clock.now.at_beginning_of_second + 60.minutes})
      grant.details.values_at("approver", "reason", "ticket", "approver_key", "person_key").should eq({"sam", "Checkout answers 500", "OPS-7", pair.sam.fingerprint, pair.ana.fingerprint})
      clock.advance(60.minutes)
      list.grant(token).should be_nil
    end
  end

  it "takes a new session key for the same approval, so that a crashed client connects again" do
    pair = SignedPair.new
    list = approvals(pair)
    document = pair.approval
    other = SigningKey.new
    list.grant(pair.token(document)).try(&.jkt).should eq pair.session.jkt
    list.grant(pair.token(document, key: other)).try(&.jkt).should eq other.jkt
  end

  it "refuses everything else" do
    pair = SignedPair.new
    stranger = SigningKey.new
    ben = SigningKey.new
    list = approvals(pair) { |people| people.asker "ben", ben.line; people.asker "sam", pair.sam.line }
    now = Azu::Clock.now
    changed = pair.token.split('.')
    changed[0] = Base64.urlsafe_encode(pair.approval(minutes: 120), padding: false)
    {
      "an approver who is not listed"     => pair.token(by: stranger),
      "an asker who approves"             => pair.token(pair.approval(approver: "ben"), by: ben),
      "the approver under another name"   => pair.token(pair.approval(approver: "ben")),
      "approving for oneself"             => pair.token(pair.approval(person: "sam", key: pair.sam.fingerprint), connects: pair.sam),
      "a text that was changed"           => changed.join('.'),
      "another person's key"              => pair.token(connects: ben),
      "a key nobody listed"               => pair.token(connects: stranger),
      "another key of the person"         => pair.token(pair.approval(key: ben.fingerprint)),
      "another deployment"                => pair.token(pair.approval(url: "https://ledger-staging.example.com")),
      "a session for another deployment"  => pair.token(url: "https://ledger-staging.example.com"),
      "a session for another approval"    => pair.token(about: pair.approval(reason: "Something else")),
      "a signature made for Git"          => pair.token(namespaces: {"git", "azu-dashboard-session"}),
      "a session signed as an approval"   => pair.token(namespaces: {"azu-dashboard-approval", "azu-dashboard-approval"}),
      "an approval that is over"          => pair.token(pair.approval(at: now - 61.minutes)),
      "an approval of tomorrow"           => pair.token(pair.approval(at: now + 1.day)),
      "one that is longer than allowed"   => pair.token(pair.approval(minutes: 241)),
      "one that ends later than it says"  => pair.token(pair.approval(ends_at: (now + 3.hours).to_unix)),
      "one without an end"                => pair.token(pair.approval(ends_at: Int64::MAX)),
      "an answer to an old question"      => pair.token(pair.approval(asked_at: (now - 5.hours).to_unix)),
      "an answer before the question"     => pair.token(pair.approval(asked_at: (now + 1.minute).to_unix)),
      "no reason"                         => pair.token(pair.approval(reason: " ")),
      "a reason that would draw on a log" => pair.token(pair.approval(reason: "ok\e[2K")),
      "a version nobody knows"            => pair.token(pair.approval(v: 2)),
      "a field nobody knows"              => pair.token(pair.approval(instance: "web-1")),
      "nothing"                           => "",
      "three parts"                       => pair.token.rpartition('.')[0],
      "text that is no base64"            => "%.%.%.%",
    }.each { |what, token| {what, list.grant(token)}.should eq({what, nil}) }
    list.grant(pair.token).should_not be_nil
  end

  it "wants a touch when it was told to" do
    pair = SignedPair.new(hardware: true)
    list = approvals(pair, &.require_touch=(true))
    list.problem.should be_nil
    list.grant(pair.token).should_not be_nil
    list.grant(pair.token(touched: false)).should be_nil
    approvals(pair).grant(pair.token(touched: false)).should_not be_nil
  end

  it "forgets an approval that an approver takes back" do
    pair = SignedPair.new
    list = approvals(pair)
    token, other = pair.token, pair.token(pair.approval(reason: "Another one"))
    list.revoke(pair.revocation(token, by: pair.ana)).should be_nil
    list.revoke(pair.revocation(token, url: "https://ledger-staging.example.com")).should be_nil
    list.revoke("x.y").should be_nil
    list.grant(token).should_not be_nil
    list.revoke(pair.revocation(token)).should eq "sam"
    list.grant(token).should be_nil
    list.grant(other).should_not be_nil
  end

  it "asks the app whether an approval was taken back, and shows nothing when it cannot say" do
    pair = SignedPair.new
    answers = [false, true]
    asked = [] of String
    list = approvals(pair) do |people|
      people.revoked { |id| asked << id; answers.empty? ? raise("no database") : answers.shift }
    end
    with_fake_clock do |clock|
      token = pair.token
      3.times { list.grant(token).should_not be_nil }
      asked.should eq [Digest::SHA256.hexdigest(Base64.decode(token.split('.')[0]))]
      clock.advance(15.seconds)
      list.grant(token).should be_nil
      clock.advance(15.seconds)
      expect_raises(Remote::Unavailable) { list.grant(token) }
    end
  end

  it "says at boot what is wrong with the list" do
    pair = SignedPair.new
    settings = Remote::Configuration.new(enabled: true)
    settings.url = SignedPair::TARGET
    settings.problem.to_s.should contain "say who may approve"
    settings.signed { }
    settings.problem.to_s.should contain "nobody may ask"
    settings.signed(&.asker("ana", pair.ana.line))
    settings.problem.to_s.should contain "nobody may approve"
    settings.signed { |people| people.asker "ana", pair.ana.line; people.approver "sam", pair.ana.line }
    settings.problem.to_s.should contain "another name"
    settings.signed { |people| people.asker "ana", pair.ana.line; people.approver "ana", pair.ana.line }
    settings.problem.to_s.should contain "nobody else can approve what ana asks"
    settings.signed { |people| people.asker "ana", pair.ana.line; people.approver "sam", pair.sam.line; people.require_touch = true }
    settings.problem.to_s.should contain "hardware token"
    expect_raises(ArgumentError, /"sam".*ssh-rsa/) { settings.signed(&.approver("sam", "ssh-rsa AAAA")) }
  end

  it "takes a revocation however many there were" do
    pair = SignedPair.new
    list = approvals(pair)
    others = Array.new(Remote::SignedApprovals::KEPT) { |index| pair.revocation(pair.token(pair.approval(reason: "Number #{index}"))) }
    others.each { |revocation| list.revoke(revocation).should eq "sam" }
    token = pair.token
    list.revoke(pair.revocation(token)).should eq "sam"
    list.grant(token).should be_nil
  end

  it "refuses a ticket that would break a line of the log" do
    pair = SignedPair.new
    approvals(pair).grant(pair.token(pair.approval(ticket: "OPS-7\nadmin"))).should be_nil
  end

  describe "without approval" do
    it "lets a listed person in on their own word, until the time they signed" do
      pair = SignedPair.new
      with_fake_clock do |clock|
        list = alone(pair)
        list.problem.should be_nil
        {list.kind, list.version}.should eq({"none", 2})
        token = pair.entry_token
        grant = list.grant(token).should_not be_nil
        {grant.person, grant.scopes, grant.jkt, grant.ends_at}.should eq({"ana", ["dashboard:observe"], pair.session.jkt, Azu::Clock.now.at_beginning_of_second + 60.minutes})
        grant.details.values_at("approver", "approver_key", "person_key", "reason", "ticket").should eq({"ana", pair.ana.fingerprint, pair.ana.fingerprint, "Checkout answers 500", "OPS-7"})
        clock.advance(60.minutes)
        list.grant(token).should be_nil
      end
    end

    it "refuses everything else" do
      pair = SignedPair.new
      list = alone(pair)
      now = Azu::Clock.now
      changed = pair.entry_token.split('.')
      changed[0] = Base64.urlsafe_encode(pair.entry(jkt: SigningKey.new.jkt), padding: false)
      {
        "a key nobody listed"               => pair.entry_token(by: pair.sam),
        "another session key"               => changed.join('.'),
        "another deployment"                => pair.entry_token(pair.entry(url: "https://ledger-staging.example.com")),
        "a signature made for Git"          => pair.entry_token(namespace: "git"),
        "one signed as an approval"         => pair.entry_token(namespace: "azu-dashboard-approval"),
        "one that is over"                  => pair.entry_token(pair.entry(at: now - 61.minutes)),
        "one of tomorrow"                   => pair.entry_token(pair.entry(at: now + 1.day)),
        "one that is longer than allowed"   => pair.entry_token(pair.entry(minutes: 241)),
        "one that ends later than it says"  => pair.entry_token(pair.entry(ends_at: (now + 3.hours).to_unix)),
        "one without an end"                => pair.entry_token(pair.entry(ends_at: Int64::MAX)),
        "no reason"                         => pair.entry_token(pair.entry(reason: " ")),
        "a reason that would draw on a log" => pair.entry_token(pair.entry(reason: "ok\e[2K")),
        "a version nobody knows"            => pair.entry_token(pair.entry(v: 2)),
        "a field nobody knows"              => pair.entry_token(pair.entry(scope: "dashboard:data")),
        "an approval"                       => pair.token,
        "nothing"                           => "",
      }.each { |what, token| {what, list.grant(token)}.should eq({what, nil}) }
      list.grant(pair.entry_token).should_not be_nil
    end

    it "is refused as soon as somebody has to approve" do
      pair = SignedPair.new
      approvals(pair).grant(pair.entry_token).should be_nil
      both = approvals(pair, &.without_approval=(true))
      both.grant(pair.entry_token).should be_nil
      both.problem.to_s.should contain "sam is an approver"
    end

    it "wants the person's touch when it was told to" do
      pair = SignedPair.new
      alone(pair, &.require_touch=(true)).problem.to_s.should match /ana would come in with a key that is not on a hardware token/
      key = SigningKey.new(hardware: true)
      list = alone(pair) { |people| people.asker "ben", key.line; people.require_touch = true }
      list.grant(pair.entry_token(by: key)).should_not be_nil
      list.grant(pair.entry_token(by: key, touched: false)).should be_nil
      list.grant(pair.entry_token).should be_nil
    end

    it "asks the app whether it was taken back" do
      pair = SignedPair.new
      alone(pair, &.revoked { true }).grant(pair.entry_token).should be_nil
    end
  end

  describe "with the people in the environment" do
    it "lets the people of one variable in alone, and turns the dashboard on for them" do
      pair = SignedPair.new
      people = {"REMOTE_DASHBOARD_PEOPLE" => "ana #{pair.ana.line}"}
      list = from_env(people).should_not be_nil
      list.problem.should be_nil
      list.grant(pair.entry_token).try(&.person).should eq "ana"

      quoted = from_env({"REMOTE_DASHBOARD_PEOPLE" => %( "#{people.first_value}; ben #{SigningKey.new.line}" )}).should_not be_nil
      quoted.problem.should be_nil
      quoted.grant(pair.entry_token).try(&.person).should eq "ana"

      {nil => true, "" => true, "true" => true, "false" => false, "no" => false}.each do |switch, on|
        with_env(people.merge({"REMOTE_DASHBOARD_ENABLED" => switch})) { {switch, Remote::Configuration.new.enabled?}.should eq({switch, on}) }
      end
      with_env({"REMOTE_DASHBOARD_PEOPLE" => "", "REMOTE_DASHBOARD_ENABLED" => nil}) { Remote::Configuration.new.enabled?.should be_false }
      with_env({"REMOTE_DASHBOARD_ASKERS" => "ana #{pair.ana.line}", "REMOTE_DASHBOARD_ENABLED" => nil}) { Remote::Configuration.new.enabled?.should be_false }
    end

    it "wants an approval of the same people once an approver is named" do
      pair = SignedPair.new
      people = {"REMOTE_DASHBOARD_PEOPLE" => "ana #{pair.ana.line}"}
      list = from_env(people.merge({"REMOTE_DASHBOARD_APPROVERS" => "sam #{pair.sam.line}"})).should_not be_nil
      {list.kind, list.version, list.problem}.should eq({"signed", 1, nil})
      list.grant(pair.token).should_not be_nil
      list.grant(pair.entry_token).should be_nil

      # somebody meant to name one
      empty = from_env(people.merge({"REMOTE_DASHBOARD_APPROVERS" => " ; "})).should_not be_nil
      empty.problem.to_s.should contain "nobody may approve"
      empty.grant(pair.entry_token).should be_nil
    end

    it "says what is wrong with the list of people" do
      ana = SigningKey.new.line
      {
        {"ana #{ana}", "ben #{SigningKey.new.line}", ""} => /PEOPLE and REMOTE_DASHBOARD_ASKERS are set: keep one list/,
        {"ana #{ana}", "", "https://auth.example.com"}   => /ISSUER .* keep the server or the list/,
        {"ana", "", ""}                                  => /PEOPLE: entry 1 is not/,
        {" ; ", "", ""}                                  => /nobody may ask.*PEOPLE/,
        {"ana #{ana}; ben #{ana}", "", ""}               => /listed under another name/,
      }.each do |(people, askers, issuer), message|
        list = from_env({"REMOTE_DASHBOARD_PEOPLE" => people, "REMOTE_DASHBOARD_ASKERS" => askers, "REMOTE_DASHBOARD_ISSUER" => issuer}).should_not be_nil
        list.problem.to_s.should match message
      end
    end

    it "lets in whom they approve, as a list in code does" do
      pair = SignedPair.new
      ben = SigningKey.new
      list = from_env({"REMOTE_DASHBOARD_ASKERS"    => "ana #{pair.ana.line}; ben  #{ben.line} ;",
                       "REMOTE_DASHBOARD_APPROVERS" => "\nsam #{pair.sam.line}\n\n"}).should be_a Remote::SignedApprovals
      list.problem.should be_nil
      list.require_touch?.should be_false
      list.grant(pair.token).try(&.person).should eq "ana"
      list.grant(pair.token(pair.approval(person: "ben", key: ben.fingerprint), connects: ben)).try(&.person).should eq "ben"
      list.grant(pair.token(by: ben)).should be_nil
    end

    it "takes a name of several words" do
      pair = SignedPair.new
      list = from_env({"REMOTE_DASHBOARD_ASKERS" => "Ana Diaz #{pair.ana.line}", "REMOTE_DASHBOARD_APPROVERS" => "sam #{pair.sam.line}"}).not_nil!
      list.problem.should be_nil
      list.grant(pair.token(pair.approval(person: "Ana Diaz"))).try(&.person).should eq "Ana Diaz"
    end

    it "wants a touch when the environment says so" do
      pair = SignedPair.new(hardware: true)
      list = from_env({"REMOTE_DASHBOARD_ASKERS" => "ana #{pair.ana.line}", "REMOTE_DASHBOARD_APPROVERS" => "sam #{pair.sam.line}", "REMOTE_DASHBOARD_REQUIRE_TOUCH" => "true"}).not_nil!
      list.problem.should be_nil
      list.grant(pair.token).should_not be_nil
      list.grant(pair.token(touched: false)).should be_nil
    end

    it "decides nothing when neither list is set, or both are empty" do
      from_env({} of String => String).should be_nil
      from_env({"REMOTE_DASHBOARD_ASKERS" => "", "REMOTE_DASHBOARD_APPROVERS" => ""}).should be_nil
    end

    it "gives way to a list in code" do
      pair = SignedPair.new
      ENV["REMOTE_DASHBOARD_ASKERS"] = "ben #{SigningKey.new.line}"
      approvals(pair).grant(pair.token).try(&.person).should eq "ana"
    ensure
      ENV.delete("REMOTE_DASHBOARD_ASKERS")
    end

    it "says what stops the boot, and names the variable" do
      ana, sam = SigningKey.new.line, SigningKey.new.line
      rsa = "ssh-rsa AAAAB3NzaC1yc2E= ana@laptop"
      {
        {"ana #{ana}", "", "", ""}                                   => /nobody may approve/,
        {"", "sam #{sam}", "", ""}                                   => /nobody may ask/,
        {"ana #{ana}", "ana #{sam}", "", ""}                         => /nobody else can approve what ana asks/,
        {"ana #{ana}", "sam #{ana}", "", ""}                         => /also listed under another name/,
        {"ana #{ana}; #{sam}", "sam #{sam}", "", ""}                 => /ASKERS: entry 2 is not/,
        {"ana #{ana}", "sam", "", ""}                                => /APPROVERS: entry 1 is not/,
        {"ana #{rsa}", "sam #{sam}", "", ""}                         => /ASKERS: .*ssh-rsa.* not supported/,
        {"ana ssh-ed25519 %%%", "sam #{sam}", "", ""}                => /ASKERS: The key of "ana"/,
        {"ana #{ana}", "sam #{sam}", "yes", ""}                      => /REQUIRE_TOUCH must be true or false/,
        {"ana #{ana}", "sam #{sam}", "true", ""}                     => /not on a hardware token/,
        {"ana #{ana}", "sam #{sam}", "", "https://auth.example.com"} => /ISSUER .* keep the server or the list/,
      }.each do |(askers, approvers, touch, issuer), message|
        list = from_env({"REMOTE_DASHBOARD_ASKERS" => askers, "REMOTE_DASHBOARD_APPROVERS" => approvers, "REMOTE_DASHBOARD_REQUIRE_TOUCH" => touch, "REMOTE_DASHBOARD_ISSUER" => issuer})
        list.not_nil!.problem.to_s.should match message
      end
    end

    it "does not repeat what may be a private key" do
      key = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA"
      problem = from_env({"REMOTE_DASHBOARD_ASKERS" => key}).not_nil!.problem.to_s
      problem.should contain "entry 1"
      problem.should_not match /OPENSSH|b3Blbn/
    end
  end
end
