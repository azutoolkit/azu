require "../../spec_helper"
require "../../../src/azu/mail/joobq"

private MAIL_QUEUE = "azu_spec_mail"

private class RefusingTransport < Azu::Mail::Transport
  def initialize(@retry : Bool)
  end

  def deliver(message : Azu::Mail::Message) : Nil
    raise Azu::Mail::DeliveryError.new("refused", retry: @retry)
  end
end

private def message : Azu::Mail::Message
  Azu::Mail::Message.new(to: "ada@example.com", from: "noreply@example.com", subject: "Later", text: "Hi", html: "<p>Hi</p>")
end

private def with_transport(transport : Azu::Mail::Transport, &)
  original = Azu::Mail.config.transport
  Azu::Mail.config.transport = transport
  yield
ensure
  Azu::Mail.config.transport = original
end

describe "azu/mail/joobq" do
  Spec.before_suite do
    JoobQ.set_config(JoobQ::Configure.new)
  end

  it "stores the rendered message in the job and sends that" do
    memory = Azu::Mail::Transport::Memory.new
    job = Azu::Mail::DeliveryJob.from_json(Azu::Mail::DeliveryJob.new(message, MAIL_QUEUE).to_json)
    job.queue.should eq(MAIL_QUEUE)

    with_transport(memory) { job.perform }
    memory.messages.map(&.html).should eq(["<p>Hi</p>"])
  end

  it "can be put on a queue whatever was required first" do
    JoobQ::Queue(Azu::Mail::DeliveryJob).new(MAIL_QUEUE, 1).name.should eq(MAIL_QUEUE)
    Azu::Mail::DeliveryJob.json_schema.to_json.should contain(%("message"))
  end

  it "raises a refusal worth a retry and drops one that is not" do
    job = Azu::Mail::DeliveryJob.new(message, MAIL_QUEUE)
    with_transport(RefusingTransport.new(retry: true)) do
      expect_raises(Azu::Mail::DeliveryError) { job.perform }
    end
    with_transport(RefusingTransport.new(retry: false)) { job.perform }
  end

  it "enqueues on deliver_later, and refuses an unsendable message before it is queued" do
    JoobQ.store.clear_queue(MAIL_QUEUE)
    message.deliver_later(MAIL_QUEUE).should be_false # outside a request: enqueued at once
    JoobQ.store.queue_size(MAIL_QUEUE).should eq(1)

    unsendable = Azu::Mail::Message.new(to: "ada@example.com", from: "noreply@example.com", subject: "x")
    expect_raises(Azu::Mail::InvalidMessage) { unsendable.deliver_later(MAIL_QUEUE) }
    JoobQ.store.queue_size(MAIL_QUEUE).should eq(1)
  ensure
    JoobQ.store.clear_queue(MAIL_QUEUE)
  end
end
