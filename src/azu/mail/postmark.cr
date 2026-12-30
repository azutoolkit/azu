require "./api"

module Azu
  module Mail
    abstract class Transport
      # Postmark: `require "azu/mail/postmark"` and `MAIL_URL=postmark:SERVER_TOKEN`, with `?stream=broadcasts` for
      # another message stream than the transactional one.
      class Postmark < Api
        def initialize(@token : String, @stream : String = "outbound")
        end

        def self.from_url(value : String) : Postmark
          url = ApiUrl.parse(value)
          new(url.key, url.option("stream") || "outbound")
        end

        def label : String
          "Postmark"
        end

        protected def compose(message : Message) : {URI, HTTP::Headers, String}
          body = JSON.build do |json|
            json.object do
              json.field "From", mailbox(sender(message))
              json.field "To", list(message.to)
              json.field "Cc", list(message.cc) unless message.cc.empty?
              json.field "Bcc", list(message.bcc) unless message.bcc.empty?
              message.reply_to.try { |address| json.field "ReplyTo", mailbox(address) }
              json.field "Subject", message.subject
              message.text.try { |text| json.field "TextBody", text }
              message.html.try { |html| json.field "HtmlBody", html }
              json.field "MessageStream", @stream
              json.field "Headers", message.headers.map { |name, value| {Name: name, Value: value} } unless message.headers.empty?
              files(json, message.attachments)
            end
          end
          {address("https://api.postmarkapp.com/email"), HTTP::Headers{"X-Postmark-Server-Token" => @token}, body}
        end

        private def files(json : JSON::Builder, attachments : Array(Attachment)) : Nil
          return if attachments.empty?
          json.field "Attachments" do
            json.array do
              attachments.each do |file|
                json.object do
                  json.field "Name", file.filename
                  json.field "ContentType", file.content_type
                  json.field "Content", encoded(file)
                  file.content_id.try { |id| json.field "ContentID", "cid:#{id}" }
                end
              end
            end
          end
        end

        private def list(addresses : Array(Address)) : String
          addresses.join(", ") { |address| mailbox(address) }
        end

        protected def error_code(response : HTTP::Client::Response, text : String) : String?
          error_field(text, "ErrorCode")
        end
      end

      register("postmark") { |value, _from| Postmark.from_url(value) }
    end
  end
end
