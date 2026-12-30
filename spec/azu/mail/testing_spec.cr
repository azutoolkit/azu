require "../../spec_helper"
require "../../../src/azu/mail/testing"

include Azu::Mail::TestHelper

private def send(subject : String) : Nil
  Azu::Mail::Message.new(to: "ada@example.com", from: "app@example.com", subject: subject, text: "x").deliver
end

private def with_mail(url : String = "memory:", &)
  config = Azu::Configuration.new
  config.mail.transport = Azu::Mail::Configuration.transport_from(url)
  Azu.with_config(config) { yield }
end

describe Azu::Mail::TestHelper do
  it "returns what the block delivered, and not what was delivered before" do
    with_mail do
      send "before"
      assert_emails(2) { send "one"; send "two" }.map(&.subject).should eq(["one", "two"])
      assert_no_emails { }
    end
  end

  it "fails with the subjects when the count differs" do
    with_mail do
      expect_raises(Spec::AssertionFailed, /Expected 1 email\(s\), 2 delivered: .*"one".*"two"/) { assert_emails(1) { send "one"; send "two" } }
      expect_raises(Spec::AssertionFailed, "Expected 1 email(s), 0 delivered") { assert_emails(1) { } }
      expect_raises(Spec::AssertionFailed, /Expected 0/) { assert_no_emails { send "one" } }
    end
  end

  it "says so when the app keeps no messages" do
    with_mail("log:") do
      expect_raises(Spec::AssertionFailed, /memory transport/) { assert_no_emails { } }
    end
  end
end
