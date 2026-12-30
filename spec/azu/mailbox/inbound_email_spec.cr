require "../../spec_helper"
require "./database"

private alias Mailbox = Azu::Mailbox
private alias InboundEmail = Azu::Mailbox::InboundEmail
private alias Source = Azu::Mailbox::InboundEmailSource

private MAIL = "From: ada@example.com\r\nTo: support@example.org\r\nSubject: Hello\r\n\r\nHi"

private def receive(raw : Bytes | String = MAIL, provider : String = "postmark", recipient : String? = "support@example.org") : InboundEmail
  InboundEmail.receive!(raw, provider: provider, recipient: recipient)
end

# How many raw mails are kept, wherever.
private def raws(service) : Int32
  service.keys.size + Source.count.to_i
end

describe Azu::Mailbox::InboundEmail do
  MailboxDatabase.each("keeps a mail as it came") do |_, service|
    bytes = "Subject: Hello\r\n\r\n".to_slice + Bytes.new(256, &.to_u8!)
    email = receive(bytes)
    email.duplicate?.should be_false
    email = InboundEmail.find!(email.id!)
    email.raw.should eq(bytes)
    {email.provider, email.recipient, email.mailbox, email.byte_size}.should eq({"postmark", "support@example.org", nil, bytes.size})
    email.status.should eq(Mailbox::Status::Pending)
    {email.created_at, email.updated_at}.each(&.should be_close(Time.utc, 5.seconds))
    email.mail.subject.should eq("Hello")
    email.mail.should be(email.mail)
    raws(service).should eq(1)
  end

  MailboxDatabase.each("keeps a large one") do |_, _|
    bytes = Bytes.new(20 * 1024 * 1024) { |index| (index % 251).to_u8 }
    InboundEmail.find!(receive(bytes).id!).raw.should eq(bytes)
  end

  MailboxDatabase.each("keeps a mail that comes again once") do |_, service|
    first = receive
    first.update!(status: Mailbox::Status::Delivered)
    again = receive(provider: "relay", recipient: " Support@example.org ")
    {again.id, again.duplicate?, again.status, again.provider}.should eq({first.id, true, Mailbox::Status::Delivered, "postmark"})
    {InboundEmail.count, raws(service)}.should eq({1, 1})
  end

  MailboxDatabase.each("takes the same mail for two recipients for two, and one id of a sender for no reason to refuse") do |_, service|
    receive
    receive(recipient: "sales@example.org").duplicate?.should be_false
    receive(recipient: nil).duplicate?.should be_false
    ["one", "two"].each { |text| receive("Message-ID: <same@example.com>\r\n\r\n#{text}").duplicate?.should be_false }
    {InboundEmail.count, raws(service)}.should eq({5, 5})
  end

  MailboxDatabase.each("keeps one of many that come at the same moment") do |_, service|
    results = Channel(InboundEmail | Exception).new
    10.times do
      spawn do
        results.send(receive)
      rescue ex
        results.send(ex)
      end
    end
    emails = Array.new(10) { results.receive }
    emails.select(Exception).should be_empty
    kept = emails.select(InboundEmail)
    kept.map(&.id).uniq!.size.should eq(1)
    kept.count(&.duplicate?).should eq(9)
    kept.each { |email| String.new(email.raw).should eq(MAIL) }
    {InboundEmail.count, raws(service)}.should eq({1, 1})
  end

  MailboxDatabase.each("goes with the transaction around it") do |schema, service|
    schema.transaction do
      receive
      raise DB::Rollback.new
    end
    {InboundEmail.count, raws(service)}.should eq({0, 0})

    first = receive
    schema.transaction do
      receive.duplicate?.should be_true
      receive("Subject: other\r\n\r\n")
    end
    {InboundEmail.count, raws(service), InboundEmail.first!.id}.should eq({2, 2, first.id})
  end

  MailboxDatabase.each("keeps no raw mail without its row") do |schema, service|
    schema.exec("ALTER TABLE azu_inbound_emails RENAME TO azu_inbound_gone")
    expect_raises(Exception) { InboundEmail.new("x", "test", nil, 1_i64).tap { |email| Azu::CONFIG.mailbox.sources.keep(email, "x".to_slice) } }
    schema.exec("ALTER TABLE azu_inbound_gone RENAME TO azu_inbound_emails")
    raws(service).should eq(0)
  end

  MailboxDatabase.each("refuses one that is too large before it writes") do |_, service|
    Azu::CONFIG.mailbox.limits = Mailbox::Limits.new(bytes: MAIL.bytesize - 1)
    expect_raises(Mailbox::TooLarge) { receive }
    expect_raises(Mailbox::TooLarge) { Mailbox.parse(MAIL) }
    {InboundEmail.count, raws(service)}.should eq({0, 0})
    Azu::CONFIG.mailbox.limits = Mailbox::Limits.new(bytes: MAIL.bytesize)
    receive.mail.text.should eq("Hi")
  end

  MailboxDatabase.each("purges the row and the raw mail, once that is committed") do |schema, service|
    email, other = receive, receive("Subject: other\r\n\r\n")
    schema.transaction do
      email.purge
      raise DB::Rollback.new
    end
    String.new(InboundEmail.find!(email.id!).raw).should eq(MAIL)
    email.purge
    {InboundEmail.all.map(&.id), raws(service)}.should eq({[other.id], 1})
    receive.duplicate?.should be_false # it can come again
  end

  MailboxDatabase.each("says so when the raw mail is gone") do |schema, service|
    email = receive
    schema.exec("DELETE FROM azu_inbound_email_sources")
    schema.exec("DELETE FROM azu_storage_attachments")
    expect_raises(Mailbox::NotFound) { InboundEmail.find!(email.id!).raw }
  end

  MailboxDatabase.each("lists mails without reading them") do |_, _|
    3.times { |index| receive("Subject: #{index}\r\n\r\n") }
    emails = [] of InboundEmail
    StorageDatabase.count { emails = InboundEmail.where(status: Mailbox::Status::Pending).order_by(created_at: :asc).all }.should eq(1)
    emails.size.should eq(3)
  end

  MailboxDatabase.each("does not trust the recipient's length") do |_, _|
    email = receive(recipient: "#{"é" * 300}@example.org")
    InboundEmail.find!(email.id!).recipient.to_s.size.should eq(254)
    receive(recipient: "#{"é" * 300}@example.net").duplicate?.should be_false
  end

  describe "in storage" do
    MailboxDatabase.each("is a file of the row, which the sweep leaves", sources: %w[storage]) do |_, service|
      receive
      blob = Azu::Storage::Blob.first!
      {blob.content_type, blob.filename}.should eq({"message/rfc822", "mail.eml"})
      left = [] of Azu::Storage::Blob
      Azu::Storage::Blob.each_unattached(older_than: -1.hour) { |found| left << found }
      left.should be_empty
      service.keys.should eq([blob.key])
    end

    MailboxDatabase.each("still reads and purges what the table has from before, and the other way round", sources: %w[table storage]) do |_, service|
      email = receive
      Azu::CONFIG.mailbox.sources.is_a?(Mailbox::Sources::Table) ? MailboxDatabase.use("storage") : MailboxDatabase.use("table")
      again = receive
      {again.duplicate?, String.new(again.raw)}.should eq({true, MAIL})
      email.purge
      {InboundEmail.count, raws(service)}.should eq({0, 0})
    end
  end
end
