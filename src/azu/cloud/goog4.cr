require "json"
require "./sigv4"
require "./rsa"

module Azu
  module Cloud
    # A Google service account: who signs, and its private key, which does not show when it is printed.
    class GoogleAccount
      getter email : String

      def initialize(@email : String, private_key : String)
        raise ArgumentError.new("The service account has no client_email") if @email.blank?
        @key = RSA::PrivateKey.new(private_key)
      end

      # The JSON key file Google gives for a service account.
      def self.from_json(json : String) : GoogleAccount
        data = JSON.parse(json).as_h
        email, key = data["client_email"]?.try(&.as_s?), data["private_key"]?.try(&.as_s?)
        raise ArgumentError.new("The service account key needs client_email and private_key") unless email && key
        new(email, key)
      rescue JSON::ParseException | TypeCastError
        raise ArgumentError.new("The service account key is not the JSON file Google gives for one")
      end

      # `GOOGLE_CREDENTIALS` (the JSON itself), or the file `GOOGLE_APPLICATION_CREDENTIALS` names.
      def self.from_env : GoogleAccount
        if json = Env.fetch?("GOOGLE_CREDENTIALS").presence
          return from_json(json)
        end
        path = Env.fetch?("GOOGLE_APPLICATION_CREDENTIALS").presence
        raise ArgumentError.new("Set GOOGLE_APPLICATION_CREDENTIALS to a service account's key file, or GOOGLE_CREDENTIALS to its JSON") unless path
        from_json(::File.read(path))
      rescue ::File::Error
        raise ArgumentError.new("The file GOOGLE_APPLICATION_CREDENTIALS names cannot be read")
      end

      def sign(text : String) : Bytes
        @key.sign(text)
      end

      def inspect(io : IO) : Nil
        io << "#<Azu::Cloud::GoogleAccount>"
      end

      def to_s(io : IO) : Nil
        inspect(io)
      end
    end

    # Google Cloud Storage's V4 signature with a service account's key, for its XML API.
    class Goog4 < Signer
      def initialize(@account : GoogleAccount)
      end

      protected def algorithm : String
        "GOOG4-RSA-SHA256"
      end

      protected def vendor : String
        "Goog"
      end

      protected def account : String
        @account.email
      end

      protected def scope(time : Time) : String
        "#{day(time)}/auto/storage/goog4_request"
      end

      protected def seal(time : Time, text : String) : String
        @account.sign(text).hexstring
      end
    end
  end
end
