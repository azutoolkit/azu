require "digest/sha256"
require "../cloud/sigv4"
require "./api"

module Azu
  module Mail
    abstract class Transport
      # Amazon SES (API v2): `require "azu/mail/ses"` and `MAIL_URL=ses:eu-west-1`, with `?configuration_set=NAME` for a
      # configuration set. The key comes from `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN`.
      #
      # The message travels as Azu writes it (`Message#to_rfc822`), so it is the one SMTP would send.
      class Ses < Api
        REGION = /\A[a-z]{2}(?:-[a-z]+)+-\d\z/

        def initialize(@region : String, credentials : Cloud::Credentials, @configuration_set : String? = nil)
          raise ArgumentError.new("#{@region.inspect} is not an AWS region, for example eu-west-1") unless @region.matches?(REGION)
          @signer = Cloud::SigV4.new(credentials, @region, "ses")
        end

        def self.from_url(value : String) : Ses
          url = ApiUrl.parse(value)
          new(url.key, Cloud::Credentials.from_env, url.option("configuration_set"))
        end

        def label : String
          "Amazon SES"
        end

        protected def compose(message : Message) : {URI, HTTP::Headers, String}
          body = {
            FromEmailAddress:     sender(message).email,
            Destination:          {ToAddresses: emails(message.to), CcAddresses: emails(message.cc), BccAddresses: emails(message.bcc)},
            Content:              {Raw: {Data: Base64.strict_encode(message.to_rfc822)}},
            ConfigurationSetName: @configuration_set,
          }.to_json
          uri = address("https://email.#{@region}.amazonaws.com/v2/email/outbound-emails")
          {uri, @signer.sign("POST", uri, HTTP::Headers.new, Digest::SHA256.hexdigest(body)), body}
        end

        private def emails(addresses : Array(Address)) : Array(String)
          addresses.map(&.email)
        end

        # `MessageRejected`, before the address some answers put after a colon.
        protected def error_code(response : HTTP::Client::Response, text : String) : String?
          response.headers["x-amzn-ErrorType"]?.try(&.partition(':').first)
        end
      end

      register("ses") { |value, _from| Ses.from_url(value) }
    end
  end
end
