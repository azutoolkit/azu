require "./api"

module Azu
  module Mail
    abstract class Transport
      # SendGrid: `require "azu/mail/sendgrid"` and `MAIL_URL=sendgrid:API_KEY`.
      class SendGrid < Api
        def initialize(@key : String)
        end

        def self.from_url(value : String) : SendGrid
          new(ApiUrl.parse(value).no_options!.key)
        end

        def label : String
          "SendGrid"
        end

        protected def compose(message : Message) : {URI, HTTP::Headers, String}
          body = JSON.build do |json|
            json.object do
              json.field("personalizations") { json.array { recipients(json, message) } }
              json.field("from") { mailbox_object(json, sender(message)) }
              message.reply_to.try { |address| json.field("reply_to") { mailbox_object(json, address) } }
              json.field "subject", message.subject
              json.field("content") { content(json, message) }
              json.field "headers", message.headers unless message.headers.empty?
              files(json, message.attachments)
            end
          end
          {address("https://api.sendgrid.com/v3/mail/send"), HTTP::Headers{"Authorization" => "Bearer #{@key}"}, body}
        end

        # SendGrid refuses a message that names an address twice, so each stays where it is named first.
        private def recipients(json : JSON::Builder, message : Message) : Nil
          seen = Set(String).new
          json.object do
            {"to" => message.to, "cc" => message.cc, "bcc" => message.bcc}.each do |name, addresses|
              fresh = addresses.select { |address| seen.add?(address.email.downcase) }
              next if fresh.empty?
              json.field(name) { json.array { fresh.each { |address| mailbox_object(json, address) } } }
            end
          end
        end

        private def mailbox_object(json : JSON::Builder, address : Address) : Nil
          json.object do
            json.field "email", address.email
            address.name.try { |name| json.field "name", name }
          end
        end

        # The text first: SendGrid refuses the other order.
        private def content(json : JSON::Builder, message : Message) : Nil
          json.array do
            {"text/plain" => message.text, "text/html" => message.html}.each do |type, value|
              json.object { json.field "type", type; json.field "value", value } if value
            end
          end
        end

        private def files(json : JSON::Builder, attachments : Array(Attachment)) : Nil
          return if attachments.empty?
          json.field "attachments" do
            json.array do
              attachments.each do |file|
                json.object do
                  json.field "filename", file.filename
                  json.field "type", file.content_type
                  json.field "content", encoded(file)
                  json.field "disposition", file.inline? ? "inline" : "attachment"
                  file.content_id.try { |id| json.field "content_id", id }
                end
              end
            end
          end
        end
      end

      register("sendgrid") { |value, _from| SendGrid.from_url(value) }
    end
  end
end
