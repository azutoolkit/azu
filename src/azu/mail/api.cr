require "base64"
require "json"
require "../cloud/http"
require "./mail"

module Azu
  module Mail
    abstract class Transport
      # A provider's HTTP API. A subclass builds the request; this sends it and says whether trying again can help: yes
      # when the provider is busy (408, 429), had an error of its own (5xx) or could not be reached, no when it refused
      # the message or the key. As with SMTP, an answer that never came can mean that the message was sent.
      abstract class Api < Transport
        # The whole request, the attachments included.
        property deadline : Time::Span = 30.seconds
        # Where requests go instead of the provider's address; for specs.
        property endpoint : URI? = nil

        # The provider's name in errors.
        abstract def label : String
        # The provider's address, the headers with the key, and the body.
        protected abstract def compose(message : Message) : {URI, HTTP::Headers, String}

        def deliver(message : Message) : Nil
          uri, headers, body = compose(message)
          headers["Content-Type"] = "application/json"
          headers["Accept"] = "application/json"
          headers["Content-Length"] = body.bytesize.to_s
          Cloud::Http.new(silence: deadline, deadline: deadline).exec("POST", uri, headers, body) do |response|
            text = response.body_io?.try { |io| IO::Sized.new(io, MAX_ANSWER).gets_to_end } || ""
            check(response, text)
          end
        rescue ex : Cloud::Unavailable
          raise DeliveryError.new("#{label}: #{ex.message}", retry: true)
        rescue ex : Cloud::Untrusted
          raise DeliveryError.new("#{label}: #{ex.message}", retry: false)
        end

        MAX_ANSWER = 64 * 1024

        # The key is not part of it.
        def inspect(io : IO) : Nil
          io << "#<" << self.class.name << '>'
        end

        def to_s(io : IO) : Nil
          inspect(io)
        end

        private def check(response : HTTP::Client::Response, text : String) : Nil
          status = response.status_code
          return if response.success?
          code = error_code(response, text).try { |value| value[0, 64] if value.matches?(/\A[\w.:-]+\z/) }
          reason = status.in?(401, 403) ? "did not accept the key, or the key may not send this" : "did not accept the message"
          reason = "is busy, or had an error of its own" if passing?(status)
          raise DeliveryError.new("#{label} #{reason} (#{status}#{", #{code}" if code})", retry: passing?(status))
        end

        private def passing?(status : Int32) : Bool
          status.in?(408, 429) || status >= 500
        end

        # The provider's code for the error. Never its sentence, which can quote a recipient.
        protected def error_code(response : HTTP::Client::Response, text : String) : String?
          nil
        end

        protected def error_field(text : String, name : String) : String?
          JSON.parse(text).as_h?.try(&.[name]?).try(&.raw).try(&.to_s)
        rescue JSON::ParseException
          nil
        end

        protected def address(fallback : String) : URI
          endpoint || URI.parse(fallback)
        end

        protected def sender(message : Message) : Address
          message.from || raise InvalidMessage.new("The message has no sender")
        end

        # A mailbox for a JSON field: `Ada <ada@example.com>`, without the encoded words a message header needs.
        protected def mailbox(address : Address) : String
          return address.email unless name = address.name
          %("#{name.gsub(/(["\\])/, "\\\\\\1")}" <#{address.email}>)
        end

        protected def encoded(file : Attachment) : String
          Base64.strict_encode(file.content)
        end
      end

      # `MAIL_URL=postmark:TOKEN`: the key, and the options after a `?`.
      record ApiUrl, key : String, options : URI::Params do
        def self.parse(value : String) : ApiUrl
          key, _, query = value.partition('?')
          raise ArgumentError.new("the key is missing") if key.blank?
          new(key, URI::Params.parse(query))
        end

        # Raises for an option the transport does not have.
        def option(name : String) : String?
          unknown = options.map(&.first).find { |given| given != name }
          raise ArgumentError.new("#{unknown} is not an option of this transport") if unknown
          options[name]?.presence
        end

        def no_options! : self
          raise ArgumentError.new("this transport has no options") unless options.empty?
          self
        end
      end
    end
  end
end
