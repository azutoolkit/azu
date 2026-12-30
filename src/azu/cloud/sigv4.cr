require "digest/sha256"
require "http/headers"
require "openssl/hmac"
require "uri"
require "./http"

module Azu
  module Cloud
    # An AWS access key. Its secret and its session token do not show when it is printed.
    struct Credentials
      getter access_key : String
      getter secret_key : String
      getter session_token : String?

      def initialize(@access_key : String, @secret_key : String, @session_token : String? = nil)
        raise ArgumentError.new("The AWS access key and its secret must not be empty") if @access_key.blank? || @secret_key.blank?
      end

      # `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and, for a temporary key, `AWS_SESSION_TOKEN`.
      def self.from_env : Credentials
        access, secret = Env.fetch?("AWS_ACCESS_KEY_ID"), Env.fetch?("AWS_SECRET_ACCESS_KEY")
        raise ArgumentError.new("Set AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY") unless access.presence && secret.presence
        new(access.to_s, secret.to_s, Env.fetch?("AWS_SESSION_TOKEN").presence)
      end

      def inspect(io : IO) : Nil
        io << "#<Azu::Cloud::Credentials>"
      end

      def to_s(io : IO) : Nil
        inspect(io)
      end
    end

    # The signature AWS and Google Cloud Storage share, in a header (`sign`) or in the address (`presign`): `SigV4` and
    # `Goog4` differ in the key, and in the names of the headers and parameters.
    abstract class Signer
      # The payload is not part of the signature: for a body whose digest is not known before it is sent.
      UNSIGNED = "UNSIGNED-PAYLOAD"
      # The longest an address can be valid.
      MAX_EXPIRES = 7.days

      # `AWS4-HMAC-SHA256`, and the word between its parts: `Amz` in `X-Amz-Date`.
      protected abstract def algorithm : String
      protected abstract def vendor : String
      # Who signs, and for what: `20260102/eu-west-1/s3/aws4_request`.
      protected abstract def account : String
      protected abstract def scope(time : Time) : String
      protected abstract def seal(time : Time, text : String) : String

      protected def session_token : String?
      end

      # Whether the service takes the path as it is and wants the payload's digest in a header; the others take the
      # path encoded once more.
      protected def objects? : Bool
        true
      end

      # Adds what the service asks for (`Host`, the date, the session token, for S3 the payload's digest) and the
      # `Authorization` over every header in *headers*. *payload* is the hex SHA-256 of the body, or `UNSIGNED`.
      def sign(method : String, uri : URI, headers : HTTP::Headers, payload : String, time : Time = Clock.now) : HTTP::Headers
        headers["Host"] = Http.host_header(uri)
        headers["X-#{vendor}-Date"] = stamp(time)
        headers["X-#{vendor}-Content-Sha256"] = payload if objects?
        session_token.try { |token| headers["X-#{vendor}-Security-Token"] = token }

        names = signed_names(headers)
        signature = signature(method, uri, query(uri), headers, names, payload, time)
        headers["Authorization"] = "#{algorithm} Credential=#{account}/#{scope(time)}, SignedHeaders=#{names.join(';')}, Signature=#{signature}"
        headers
      end

      # An address that carries its signature, valid for *expires*. Who uses it has to send *headers* as they are here.
      def presign(method : String, uri : URI, expires : Time::Span, headers : HTTP::Headers = HTTP::Headers.new, time : Time = Clock.now) : URI
        raise ArgumentError.new("An address is valid for a second to seven days") unless 1.second <= expires <= MAX_EXPIRES
        headers = headers.dup
        headers["Host"] = Http.host_header(uri)
        names = signed_names(headers)

        params = query(uri)
        params << {"X-#{vendor}-Algorithm", algorithm} << {"X-#{vendor}-Credential", "#{account}/#{scope(time)}"}
        params << {"X-#{vendor}-Date", stamp(time)} << {"X-#{vendor}-Expires", expires.total_seconds.to_i.to_s}
        params << {"X-#{vendor}-SignedHeaders", names.join(';')}
        session_token.try { |token| params << {"X-#{vendor}-Security-Token", token} }

        signed = uri.dup
        signature = signature(method, uri, params, headers, names, UNSIGNED, time)
        signed.query = "#{Signer.canonical_query(params)}&X-#{vendor}-Signature=#{signature}"
        signed
      end

      # Percent-encoded as AWS does it: everything but letters, digits and `-._~`.
      def self.encode(value : String) : String
        URI.encode_path_segment(value).gsub(/[!$&'()*+,;=:@]/) { |char| "%%%02X" % char[0].ord }
      end

      # :nodoc:
      def self.canonical_query(params : Array({String, String})) : String
        params.map { |name, value| {encode(name), encode(value)} }.sort!.join('&') { |name, value| "#{name}=#{value}" }
      end

      private def query(uri : URI) : Array({String, String})
        params = [] of {String, String}
        uri.query.try { |text| URI::Params.parse(text) { |name, value| params << {name, value} } }
        params
      end

      private def signed_names(headers : HTTP::Headers) : Array(String)
        headers.map { |name, _| name.downcase }.reject("authorization").sort!
      end

      private def signature(method : String, uri : URI, params : Array({String, String}), headers : HTTP::Headers, names : Array(String), payload : String, time : Time) : String
        request = String.build do |io|
          io << method << '\n' << canonical_path(uri) << '\n' << Signer.canonical_query(params) << '\n'
          names.each { |name| io << name << ':' << headers.get(name).join(',', &.strip.gsub(/ +/, ' ')) << '\n' }
          io << '\n' << names.join(';') << '\n' << payload
        end
        to_sign = "#{algorithm}\n#{stamp(time)}\n#{scope(time)}\n#{Digest::SHA256.hexdigest(request)}"
        seal(time, to_sign)
      end

      private def canonical_path(uri : URI) : String
        path = uri.path.presence || "/"
        objects? ? path : path.split('/').join('/') { |segment| Signer.encode(segment) }
      end

      protected def day(time : Time) : String
        time.to_utc.to_s("%Y%m%d")
      end

      private def stamp(time : Time) : String
        time.to_utc.to_s("%Y%m%dT%H%M%SZ")
      end
    end

    # AWS Signature Version 4.
    class SigV4 < Signer
      getter region : String
      getter service : String

      def initialize(@credentials : Credentials, @region : String, @service : String)
      end

      protected def algorithm : String
        "AWS4-HMAC-SHA256"
      end

      protected def vendor : String
        "Amz"
      end

      protected def account : String
        @credentials.access_key
      end

      protected def session_token : String?
        @credentials.session_token
      end

      protected def objects? : Bool
        @service == "s3"
      end

      protected def scope(time : Time) : String
        "#{day(time)}/#{@region}/#{@service}/aws4_request"
      end

      protected def seal(time : Time, text : String) : String
        key = "AWS4#{@credentials.secret_key}".to_slice
        {day(time), @region, @service, "aws4_request"}.each { |part| key = OpenSSL::HMAC.digest(:sha256, key, part) }
        OpenSSL::HMAC.hexdigest(:sha256, key, text)
      end
    end
  end
end
