require "./api"

module Azu
  module Mail
    abstract class Transport
      # Resend: `require "azu/mail/resend"` and `MAIL_URL=resend:API_KEY`.
      class Resend < Api
        def initialize(@key : String)
        end

        def self.from_url(value : String) : Resend
          new(ApiUrl.parse(value).no_options!.key)
        end

        def label : String
          "Resend"
        end

        protected def compose(message : Message) : {URI, HTTP::Headers, String}
          body = JSON.build do |json|
            json.object do
              json.field "from", mailbox(sender(message))
              json.field "to", list(message.to)
              json.field "cc", list(message.cc) unless message.cc.empty?
              json.field "bcc", list(message.bcc) unless message.bcc.empty?
              message.reply_to.try { |address| json.field "reply_to", mailbox(address) }
              json.field "subject", message.subject
              message.text.try { |text| json.field "text", text }
              message.html.try { |html| json.field "html", html }
              json.field "headers", message.headers unless message.headers.empty?
              files(json, message.attachments)
            end
          end
          {address("https://api.resend.com/emails"), HTTP::Headers{"Authorization" => "Bearer #{@key}"}, body}
        end

        private def files(json : JSON::Builder, attachments : Array(Attachment)) : Nil
          return if attachments.empty?
          json.field "attachments" do
            json.array do
              attachments.each do |file|
                json.object do
                  json.field "filename", file.filename
                  json.field "content_type", file.content_type
                  json.field "content", encoded(file)
                  file.content_id.try { |id| json.field "content_id", id }
                end
              end
            end
          end
        end

        private def list(addresses : Array(Address)) : Array(String)
          addresses.map { |address| mailbox(address) }
        end

        protected def error_code(response : HTTP::Client::Response, text : String) : String?
          error_field(text, "name")
        end
      end

      register("resend") { |value, _from| Resend.from_url(value) }
    end
  end
end
