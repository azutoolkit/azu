require "../../spec_helper"
require "log/spec"
require "./database"
require "../../../src/azu/mailbox/joobq"

private alias Mailbox = Azu::Mailbox
private alias InboundEmail = Azu::Mailbox::InboundEmail
private alias Status = Azu::Mailbox::Status

private MAIL = "From: Ada <ada@example.com>\r\nTo: support@example.org\r\nMessage-ID: <m1@example.com>\r\nSubject: Help\r\n\r\nIt is cold.\r\n"

module MailboxRoutingSpec
  class_getter seen = [] of String
  class_property failing = 0
  class_property during : Proc(Nil)?

  class Support < Azu::Mailbox::Base
    def process : Nil
      MailboxRoutingSpec.during.try(&.call)
      if MailboxRoutingSpec.failing > 0
        MailboxRoutingSpec.failing -= 1
        raise "the ticket system said ada@example.com is unknown"
      end
      MailboxRoutingSpec.seen << "support: #{mail.subject}"
    end
  end

  class Everything < Azu::Mailbox::Base
    def process : Nil
      MailboxRoutingSpec.seen << "everything"
    end
  end

  class Checked < Azu::Mailbox::Base
    before_processing :first, :known_sender
    before_processing :last

    def process : Nil
      MailboxRoutingSpec.seen << "processed"
    end

    private def first
      MailboxRoutingSpec.seen << "first"
    end

    private def known_sender
      return unless mail.subject == "Help"
      bounce_with Azu::Mail::Message.new(to: "ada@example.com", from: "support@example.org", subject: "No account", text: "Who are you?")
    end

    private def last
      MailboxRoutingSpec.seen << "last"
    end
  end

  class CheckedMore < Checked
    before_processing :more

    private def more
      MailboxRoutingSpec.seen << "more"
    end
  end

  class Dropped < Azu::Mailbox::Base
    before_processing :drop

    def process : Nil
      MailboxRoutingSpec.seen << "processed"
    end

    private def drop
      bounced!
    end
  end

  def self.reset : Nil
    seen.clear
    self.failing = 0
    self.during = nil
  end
end

private alias Spec = MailboxRoutingSpec

private def arrive(raw = MAIL, recipient : String? = "support@example.org") : InboundEmail
  InboundEmail.receive!(raw, "relay", recipient)
end

private def stored(email : InboundEmail) : InboundEmail
  InboundEmail.find!(email.id!)
end

private def age(email : InboundEmail, by : Time::Span, status : Status? = nil) : Nil
  email.created_at -= by
  email.updated_at -= by
  status.try { |value| email.status = value }
  email.save!
  # `save!` may set `updated_at` itself
  InboundEmail.schema.exec("UPDATE azu_inbound_emails SET updated_at = created_at WHERE id = #{email.id!}")
end

# Down for as long as *failure* is set.
private class BrokenTransport < Azu::Mail::Transport
  def initialize(@retry : Bool)
  end

  def deliver(message : Azu::Mail::Message) : Nil
    raise Azu::Mail::DeliveryError.new("refused", retry: @retry)
  end
end

private def with_transport(transport : Azu::Mail::Transport, &)
  before = Azu::CONFIG.mail.transport
  Azu::CONFIG.mail.transport = transport
  yield
ensure
  before.try { |original| Azu::CONFIG.mail.transport = original }
end

private def queued : Array(String)
  JoobQ.store.as(JoobQ::RedisStore).redis.lrange(JoobQ::Keys.queue("azu_spec_mailbox"), 0, -1).map(&.to_s)
end

private def with_queue(&)
  config = JoobQ::Configure.new
  JoobQ.set_config(config)
  Mailbox.config.queue = "azu_spec_mailbox"
  JoobQ.store.clear_queue("azu_spec_mailbox")
  yield
ensure
  JoobQ.store.clear_queue("azu_spec_mailbox")
end

describe "Azu::Mailbox routing" do
  before_each { Spec.reset }

  MailboxDatabase.each("gives a mail to the first route that fits, once") do |_, _|
    Mailbox.routing do
      route /^support@/i, to: Spec::Support
      route :all, to: Spec::Everything
    end
    email = arrive
    {email.route, email.route, stored(email).route}.should eq({true, false, false})
    Spec.seen.should eq(["support: Help"])
    {stored(email).status, stored(email).mailbox}.should eq({Status::Delivered, "MailboxRoutingSpec::Support"})
  end

  MailboxDatabase.each("matches an address, a pattern, a block and anything", %w[table]) do |_, _|
    router = Mailbox::Router.new
    router.route "Sales@Example.org", to: Spec::Support
    router.route /^reply\+\w+@/, to: Spec::Checked
    router.route ->(email : InboundEmail) { email.provider == "relay" && email.mail.subject == "Special" }, to: Spec::Dropped
    names = ["sales@example.org", "reply+a1@example.org", "other@example.org"].map do |recipient|
      router.find?(arrive(recipient: recipient)).try(&.name.split("::").last)
    end
    names.should eq(["Support", "Checked", nil])
    router.find?(arrive(MAIL.sub("Help", "Special"), "x@example.org")).try(&.name).should eq("MailboxRoutingSpec::Dropped")
  end

  MailboxDatabase.each("trusts the address it was delivered to over the one in the headers", %w[table]) do |_, _|
    Mailbox.routing do
      route "support@example.org", to: Spec::Support
      route :all, to: Spec::Everything
    end
    arrive(recipient: "public@example.org").route
    arrive(recipient: nil).route
    Spec.seen.should eq(["everything", "support: Help"])
  end

  MailboxDatabase.each("fails a mail no route takes, and takes it once there is one", %w[table]) do |_, _|
    email = arrive
    email.route.should be_true
    {stored(email).status, stored(email).mailbox}.should eq({Status::Failed, nil})
    Mailbox.routing { route :all, to: Spec::Everything }
    email.route.should be_true
    stored(email).status.should eq(Status::Delivered)
  end

  MailboxDatabase.each("raises what a mailbox raised, and can be tried again", %w[table]) do |_, _|
    Mailbox.routing { route :all, to: Spec::Support }
    Spec.failing = 1
    email = arrive
    Log.capture("azu.mailbox") do |logs|
      expect_raises(Exception, "ticket system") { email.route }
      logs.check(:error, /Inbound mail #{email.id} .*MailboxRoutingSpec::Support: Exception/)
      logs.entry.message.should_not contain("ada")
    end
    stored(email).status.should eq(Status::Failed)
    email.route.should be_true
    {stored(email).status, Spec.seen}.should eq({Status::Delivered, ["support: Help"]})
  end

  MailboxDatabase.each("lets one of many workers have it", %w[table]) do |_, _|
    Mailbox.routing { route :all, to: Spec::Support }
    Spec.during = -> { sleep 20.milliseconds }
    email = arrive
    answers = Channel(Bool | Exception).new
    8.times { spawn { answers.send(begin
      stored(email).route
    rescue ex
      ex
    end) } }
    results = Array.new(8) { answers.receive }
    results.count(true).should eq(1)
    results.count(false).should eq(7)
    Spec.seen.should eq(["support: Help"])
  end

  MailboxDatabase.each("takes over from a worker that died, not from one at work", %w[table]) do |_, _|
    Mailbox.routing { route :all, to: Spec::Everything }
    email = arrive
    age(email, 50.minutes, Status::Processing)
    stored(email).route.should be_false
    age(email, 20.minutes)
    stored(email).route.should be_true
    stored(email).status.should eq(Status::Delivered)
  end

  describe "before_processing" do
    MailboxDatabase.each("runs in order, those of the parent first", %w[table]) do |_, _|
      Mailbox.routing { route :all, to: Spec::CheckedMore }
      arrive(MAIL.sub("Help", "Hello")).route
      Spec.seen.should eq(["first", "last", "more", "processed"])
    end

    MailboxDatabase.each("ends at a bounce, which answers the mail", %w[table]) do |_, _|
      Mailbox.routing { route :all, to: Spec::CheckedMore }
      memory = Azu::Mail::Transport::Memory.new
      with_transport(memory) do
        email = arrive
        email.route
        stored(email).status.should eq(Status::Bounced)
        email.route.should be_false
      end
      Spec.seen.should eq(["first"])
      sent = memory.messages.first
      memory.messages.size.should eq(1)
      sent.headers["Auto-Submitted"].should eq("auto-replied")
      {sent.headers["In-Reply-To"], sent.headers["References"]}.should eq({"<m1@example.com>", "<m1@example.com>"})
      Mailbox.parse(sent.to_rfc822).automatic?.should be_true
    end

    MailboxDatabase.each("never answers a program", %w[table]) do |_, _|
      Mailbox.routing { route :all, to: Spec::Checked }
      memory = Azu::Mail::Transport::Memory.new
      with_transport(memory) do
        email = arrive("Auto-Submitted: auto-replied\r\n#{MAIL}")
        email.route
        stored(email).status.should eq(Status::Bounced)
      end
      memory.messages.should be_empty
    end

    MailboxDatabase.each("bounces without an answer", %w[table]) do |_, _|
      Mailbox.routing { route :all, to: Spec::Dropped }
      email = arrive
      email.route
      {stored(email).status, Spec.seen}.should eq({Status::Bounced, [] of String})
    end

    MailboxDatabase.each("tries again when the answer could not be sent, unless it never can", %w[table]) do |_, _|
      Mailbox.routing { route :all, to: Spec::Checked }
      email = arrive
      with_transport(BrokenTransport.new(retry: true)) { expect_raises(Azu::Mail::DeliveryError) { email.route } }
      stored(email).status.should eq(Status::Failed)
      with_transport(BrokenTransport.new(retry: false)) { email.route.should be_true }
      stored(email).status.should eq(Status::Bounced)
    end
  end

  describe "jobs" do
    MailboxDatabase.each("queues a mail when it is committed, and not one that is there already", %w[table]) do |schema, _|
      with_queue do
        Mailbox.routing { route :all, to: Spec::Everything }
        schema.transaction do
          arrive
          queued.should be_empty
        end
        arrive.duplicate?.should be_true
        queued.size.should eq(1)
        queued.first.should_not contain("example")
        job = Mailbox::RoutingJob.from_json(queued.first)
        2.times { job.perform }
        Spec.seen.should eq(["everything"])
        InboundEmail.all.first.purge
        job.perform
      end
    end

    MailboxDatabase.each("queues nothing while the app has no routes", %w[table]) do |_, _|
      with_queue do
        arrive.status.should eq(Status::Pending)
        queued.should be_empty
      end
    end

    MailboxDatabase.each("keeps the mail when the queue is down, for the sweep", %w[table]) do |_, _|
      with_queue do
        email = arrive
        JoobQ.store.clear_queue("azu_spec_mailbox")
        Mailbox::SweepJob.new.perform
        queued.should be_empty
        age(email, 10.minutes)
        stuck = arrive(recipient: "b@example.org")
        age(stuck, 2.hours, Status::Processing)
        failed = arrive(recipient: "c@example.org")
        age(failed, 2.hours, Status::Failed)
        JoobQ.store.clear_queue("azu_spec_mailbox")
        Mailbox::SweepJob.new.perform
        queued.map { |job| Mailbox::RoutingJob.from_json(job).email_id }.sort!.should eq([email.id!, stuck.id!])
      end
    end

    MailboxDatabase.each("deletes what is finished and old, with its raw mail") do |_, _|
      with_queue do
        old = %w[Delivered Bounced Failed Pending Processing].map do |status|
          arrive(recipient: "#{status}@example.org").tap { |email| age(email, 31.days, Status.parse(status)) }
        end
        young = arrive(recipient: "young@example.org")
        age(young, 29.days, Status::Delivered)
        Mailbox::IncinerationJob.new.perform
        InboundEmail.all.map(&.id!).sort!.should eq([old[3].id!, old[4].id!, young.id!])
        expect_raises(Mailbox::NotFound) { old[0].raw }
        young.raw.size.should eq(MAIL.bytesize)
      end
    end
  end

  it "compiles in an app whose first migration makes its tables" do
    source = File.join(Dir.current, "mailbox_first_migration_#{Random::Secure.hex(4)}.cr")
    File.write(source, <<-CRYSTAL)
      require "./src/azu"
      require "./src/azu/joobq/joobq"
      require "./src/azu/mailbox/joobq"
      require "sqlite3"

      AppDB = Azu::CQL.schema(:app_db, "sqlite3://:memory:") { }

      class CreateMails < CQL::Migration(1_i64)
        def change
          create_table(:azu_inbound_emails) { primary :id, Int64, auto_increment: true }
        end
      end

      Azu::Mailbox.bind(AppDB)
      JoobQ.configure { scheduler { every 1.day, Azu::Mailbox::IncinerationJob } }
      CreateMails.new(AppDB).change
      CRYSTAL
    begin
      output = IO::Memory.new
      status = Process.run("crystal", ["build", "--no-codegen", source], output: output, error: output)
      fail output.to_s unless status.success?
    ensure
      File.delete?(source)
    end
  end
end
