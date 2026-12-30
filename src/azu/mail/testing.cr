# `require "azu/mail/testing"` in specs: `assert_emails` and `assert_no_emails`.
require "./mail"

module Azu
  module Mail
    # Assertions on what a block delivers through the `Memory` transport, the default when `CRYSTAL_ENV` is `test`.
    #
    # ```
    # include Azu::Mail::TestHelper
    #
    # it "welcomes a new user" do
    #   mail = assert_emails(1) { sign_up("ada@example.com") }.first
    #   mail.subject.should eq("Welcome, Ada")
    # end
    # ```
    module TestHelper
      # Fails unless the block delivers exactly *count* messages, and returns them in the order they were delivered.
      def assert_emails(count : Int32, file = __FILE__, line = __LINE__, & : ->) : Array(Message)
        transport = Mail.config.transport.as?(Transport::Memory)
        fail "assert_emails needs the memory transport (MAIL_URL=memory:), the app has #{Mail.config.transport.name}", file, line unless transport
        before = transport.messages.size
        yield
        sent = transport.messages.skip(before)
        return sent if sent.size == count
        list = sent.map { |message| "#{message.origin || "a message"} (#{message.subject.inspect})" }.join(", ")
        fail "Expected #{count} email(s), #{sent.size} delivered#{": #{list}" unless sent.empty?}", file, line
      end

      def assert_no_emails(file = __FILE__, line = __LINE__, & : ->) : Nil
        assert_emails(0, file, line) { yield }
      end
    end
  end
end
