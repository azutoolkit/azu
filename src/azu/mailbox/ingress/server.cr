require "crypto/subtle"
require "digest/sha256"

module Azu
  module Mailbox
    # :nodoc:
    # What `app` answers.
    INGRESSES = [] of {String, HTTP::Handler}

    # :nodoc:
    # Takes the mails of one provider: lets it in, reads the mail out of the request, keeps it. 204 says the mail is kept;
    # everything else makes the provider send it again, except the refusal of a mail that will never fit.
    abstract class Ingress
      include HTTP::Handler

      # Around the mail: names of fields, headers of parts, the text and files a provider sends besides the raw mail.
      ROOM = 1024 * 1024

      # A mail, and who it was delivered to.
      record Delivery, raw : Bytes, recipients : Array(String?)

      def call(context : HTTP::Server::Context) : Nil
        raise Response::NotFound.new(context.request.path) unless secret = self.secret.presence
        delivery = read(context.request, secret)
        delivery.recipients.each { |recipient| keep(delivery.raw, recipient) }
        context.response.status = :no_content
      rescue TooLarge | Params::TooLarge | Cloud::Amazon::TooLarge
        Log.warn { "Refused a mail from #{provider} that is over config.mailbox.limits" }
        refuse!(too_large, "The mail is too large")
      rescue ex : ::CQL::Error | DB::Error | IO::Error | ::Redis::Error | Cloud::Unavailable | Cloud::Untrusted
        unavailable!(ex)
      rescue ex
        {% if Azu.has_constant?("Storage") %}
          unavailable!(ex) if ex.is_a?(Azu::Storage::ServiceError)
        {% end %}
        raise ex
      end

      abstract def provider : String

      # What turns it on.
      protected abstract def secret : String?

      # Raises when *request* does not prove that it comes from who has the *secret*.
      protected abstract def read(request : HTTP::Request, secret : String) : Delivery

      # The status with which the provider gives up. Not every one has one.
      protected def too_large : HTTP::Status
        HTTP::Status::PAYLOAD_TOO_LARGE
      end

      private def keep(raw : Bytes, recipient : String?) : Nil
        email = InboundEmail.receive!(raw, provider: provider, recipient: recipient)
        Log.info { "#{email.duplicate? ? "A mail came again: inbound mail" : "Kept inbound mail"} #{email.id} from #{provider} (#{email.byte_size} bytes)" }
      end

      protected def limits : Limits
        Mailbox.config.limits
      end

      # The body, which ends with `Params::TooLarge` where no mail within the limits is that large. *factor* is
      # how much larger than the raw mail its spelling can be.
      protected def body(request : HTTP::Request, factor : Int32) : IO
        body(request, limit: limits.bytes.to_u64 * factor + ROOM)
      end

      protected def body(request : HTTP::Request, *, limit : UInt64) : IO
        raise TooLarge.new("The request is too large") if (length = request.content_length) && length > limit
        Params::Multipart::LimitedBody.new(request.body || IO::Memory.new, limit)
      end

      # For what is wrong here and not with the mail: the sender shall try again.
      protected def misconfigured!(what : String) : NoReturn
        Log.error { "A mail from #{provider} could not be kept: #{what}; it is asked for again" }
        raise closing(Response::ServiceUnavailable.new("The mail could not be kept at the moment", retry_after: 60))
      end

      protected def missing!(setting : String) : NoReturn
        Log.warn { "No raw mail came from #{provider}: #{setting}" }
        refuse!(HTTP::Status::UNPROCESSABLE_ENTITY, "The request has no raw mail")
      end

      protected def unreadable! : NoReturn
        refuse!(HTTP::Status::UNPROCESSABLE_ENTITY, "The request cannot be read")
      end

      # What was not read of the body is in the way of the next request.
      protected def refuse!(status : HTTP::Status, message : String) : NoReturn
        raise closing(Response::Error.new(title: status.description || "Refused", status: status, detail: message))
      end

      protected def unauthorized!(challenge : String? = nil) : NoReturn
        Log.warn { "A request to the address of #{provider} did not prove that it comes from there" }
        raise closing(Response::AuthenticationError.new("The sender is not known", www_authenticate: challenge))
      end

      private def unavailable!(ex : Exception) : NoReturn
        Log.error { "A mail from #{provider} could not be kept (#{ex.class.name}); it is asked for again" }
        raise closing(Response::ServiceUnavailable.new("The mail could not be kept at the moment", retry_after: 60))
      end

      private def closing(error : Response::Error) : Response::Error
        error.headers["Connection"] = "close"
        error
      end
    end

    # :nodoc:
    # An ingress with a password: Basic authentication, whose name does not matter. It is checked before the body is read.
    abstract class PasswordIngress < Ingress
      protected def read(request : HTTP::Request, secret : String) : Delivery
        unauthorized!(%(Basic realm="Inbound mail")) unless password?(request, secret)
        read(request)
      end

      protected abstract def read(request : HTTP::Request) : Delivery

      private def password?(request : HTTP::Request, secret : String) : Bool
        scheme, _, credentials = request.headers["Authorization"]?.to_s.partition(' ')
        return false unless scheme.compare("basic", case_insensitive: true).zero?
        given = Base64.decode_string(credentials.strip).partition(':')[2]
        # Digests are of one length: the comparison does not tell that of the password
        Crypto::Subtle.constant_time_compare(Digest::SHA256.digest(given), Digest::SHA256.digest(secret))
      rescue Base64::Error
        false
      end
    end
  end
end
