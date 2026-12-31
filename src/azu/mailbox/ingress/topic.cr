require "../../cloud/rsa"

module Azu
  module Mailbox
    # :nodoc:
    # A topic of Amazon SNS, and what proves that a message comes from it. The signature alone proves only that some
    # account of Amazon sent it: whoever asks has to compare the topic first.
    class Topic
      ARN = /\Aarn:(aws[a-z-]*):sns:([a-z0-9-]+):\d+:[A-Za-z0-9_.-]+\z/
      # What is signed, in this order, each when the message has it.
      SIGNED      = %w[Message MessageId Subject SubscribeURL Timestamp Token TopicArn Type]
      REQUIRED    = %w[Message MessageId Timestamp TopicArn Type]
      DIGESTS     = {"1" => "SHA1", "2" => "SHA256"}
      CERTIFICATE = /\A\/[A-Za-z0-9_-]+\.pem\z/
      MAX_ANSWER  = 64_i64 * 1024

      alias Message = Hash(String, String)

      getter arn : String
      getter region : String

      # The certificates that were fetched, by their address. Amazon changes the address with the certificate.
      @@certificates = {} of String => Cloud::RSA::Certificate
      @@lock = Mutex.new

      def self.parse?(arn : String) : Topic?
        match = arn.match(ARN) || return
        new(arn, match[2], match[1] == "aws-cn" ? "amazonaws.com.cn" : "amazonaws.com")
      end

      def initialize(@arn : String, @region : String, domain : String)
        @host = "sns.#{@region}.#{domain}"
      end

      # *text* as an address of Amazon's service in the region of the topic, compared as a whole; nil when it is another.
      def address?(text : String) : URI?
        uri = URI.parse(text)
        uri if uri.scheme == "https" && uri.host == @host && uri.port.nil? && uri.user.nil? && uri.password.nil?
      rescue URI::Error
        nil
      end

      # Whether the topic sent *message*. Raises `Cloud::Unavailable` when the certificate cannot be had.
      def sent?(message : Message, amazon : Cloud::Amazon) : Bool
        return false unless message["TopicArn"]? == arn && REQUIRED.all? { |name| message.has_key?(name) }
        digest = DIGESTS[message["SignatureVersion"]?]? || return false
        signature = decode(message["Signature"]?) || return false
        address = address?(message["SigningCertURL"]?.to_s) || return false
        return false unless address.path.matches?(CERTIFICATE) && address.query.nil?
        certificate(address, amazon).signed?(text(message), signature, digest)
      end

      private def text(message : Message) : String
        String.build do |io|
          SIGNED.each { |name| message[name]?.presence.try { |value| io << name << '\n' << value << '\n' } }
        end
      end

      private def certificate(address : URI, amazon : Cloud::Amazon) : Cloud::RSA::Certificate
        key = address.to_s
        @@lock.synchronize { @@certificates[key]? } || begin
          status, body = amazon.get(address, MAX_ANSWER)
          raise Cloud::Unavailable.new("The certificate of the topic was not given (#{status})") unless status == 200
          certificate = Cloud::RSA::Certificate.new(String.new(body))
          @@lock.synchronize { @@certificates[key] = certificate }
        end
      rescue ArgumentError
        raise Cloud::Unavailable.new("What came is not the certificate of the topic")
      end

      private def decode(signature : String?) : Bytes?
        signature.try { |text| Base64.decode(text) }
      rescue Base64::Error
        nil
      end

      # :nodoc:
      # For specs.
      def self.forget_certificates : Nil
        @@lock.synchronize { @@certificates.clear }
      end
    end
  end
end
