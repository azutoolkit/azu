require "../database"
require "../../../../src/azu/testing/testing"
require "../../../../src/azu/mailbox/ingress"

# An app that takes mail at `/inbound`, with the CSRF check in front of everything.
module IngressSpec
  PASSWORD = "a-long-password-of-the-spec"
  KEY      = "key-of-the-spec"
  MAIL     = "From: ada@example.com\r\nTo: support@example.org\r\nSubject: H\xE9llo\r\n\r\nHi & bye + 100%\r\n\0\xFF"

  def self.open(limits : Azu::Mailbox::Limits = Azu::Mailbox::Limits.new, &)
    app = Azu::App.new
    mailbox = app.config.mailbox = Azu::CONFIG.mailbox
    app.config.storage = Azu::CONFIG.storage
    mailbox.limits = limits
    mailbox.relay_password = mailbox.postmark_password = mailbox.sendgrid_password = PASSWORD
    mailbox.mailgun_signing_key = KEY
    app.routes { mount Azu::Mailbox.app(app.config), at: "/inbound" }
    handlers = [Azu::Handler::RequestId.new, Azu::Handler::Rescuer.new, Azu::Handler::CSRF.new(secret_key: "s" * 64)] of HTTP::Handler
    Azu.with_config(app.config) { yield Azu::Testing::Client.new(app, handlers), mailbox }
  end

  def self.basic(password : String = PASSWORD, name : String = "azu") : HTTP::Headers
    HTTP::Headers{"Authorization" => "Basic #{Base64.strict_encode("#{name}:#{password}")}"}
  end

  def self.form(fields : Hash(String, String)) : {HTTP::Headers, String}
    io = IO::Memory.new
    boundary = "spec-boundary"
    HTTP::FormData.build(io, boundary) { |form| fields.each { |name, value| form.field(name, value) } }
    {HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, io.to_s}
  end

  def self.kept : Array({String, String?})
    Azu::Mailbox::InboundEmail.order(id: :asc).all.map { |email| {email.provider, email.recipient} }
  end

  def self.raw(index = 0) : String
    String.new(Azu::Mailbox::InboundEmail.order(id: :asc).all[index].raw)
  end
end
