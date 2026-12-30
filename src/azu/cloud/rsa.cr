require "base64"
require "openssl"

module Azu
  module Cloud
    # RSA signatures with SHA-256 (PKCS #1 v1.5), which the standard library has no binding for.
    module RSA
      # Crystal refuses a C function that two shards declare with different types. These are the ones `openssl_ext`
      # (which `jwt` loads) does not declare; that is why a key is read as DER here and never freed.
      @[Link("crypto")]
      lib Lib
        fun d2i_AutoPrivateKey(key : Void**, data : UInt8**, size : LibC::Long) : Void*
        {% if compare_versions(LibCrypto::OPENSSL_VERSION, "3.0.0") >= 0 %}
          fun EVP_DigestSignInit_ex(context : LibCrypto::EVP_MD_CTX, key_context : Void**, digest : LibC::Char*, library : Void*, properties : LibC::Char*, key : Void*, params : Void*) : LibC::Int
          fun EVP_DigestSignUpdate(context : LibCrypto::EVP_MD_CTX, data : UInt8*, size : LibC::SizeT) : LibC::Int
          fun EVP_DigestSignFinal(context : LibCrypto::EVP_MD_CTX, signature : UInt8*, size : LibC::SizeT*) : LibC::Int
        {% end %}
      end

      # Keep one for the life of the process: OpenSSL's half of it is not given back.
      class PrivateKey
        # *pem* is an unencrypted key: `-----BEGIN PRIVATE KEY-----` or `-----BEGIN RSA PRIVATE KEY-----`.
        def initialize(pem : String)
          der = decode(pem)
          start = der.to_unsafe
          @key = Lib.d2i_AutoPrivateKey(nil, pointerof(start), der.size)
          return unless @key.null?
          LibCrypto.err_get_error
          raise ArgumentError.new("The private key is not an unencrypted PEM key")
        end

        def sign(text : String) : Bytes
          {% if compare_versions(LibCrypto::OPENSSL_VERSION, "3.0.0") < 0 %}
            {% raise "Azu::Cloud::RSA needs OpenSSL 3.0 or newer" %}
          {% else %}
            context = LibCrypto.evp_md_ctx_new
            begin
              check Lib.EVP_DigestSignInit_ex(context, nil, "SHA256", nil, nil, @key, nil)
              check Lib.EVP_DigestSignUpdate(context, text, text.bytesize)
              size = LibC::SizeT.new(0)
              check Lib.EVP_DigestSignFinal(context, nil, pointerof(size))
              signature = Bytes.new(size)
              check Lib.EVP_DigestSignFinal(context, signature, pointerof(size))
              signature[0, size]
            ensure
              LibCrypto.evp_md_ctx_free(context)
            end
          {% end %}
        end

        private def decode(pem : String) : Bytes
          match = pem.match(/-----BEGIN (?:RSA )?PRIVATE KEY-----([A-Za-z0-9+\/=\s]+)-----END/)
          raise ArgumentError.new("The private key is not an unencrypted PEM key") unless match
          Base64.decode(match[1])
        rescue Base64::Error
          raise ArgumentError.new("The private key is not an unencrypted PEM key")
        end

        private def check(result : LibC::Int) : Nil
          raise OpenSSL::Error.new("EVP_DigestSign") unless result == 1
        end

        def inspect(io : IO) : Nil
          io << "#<Azu::Cloud::RSA::PrivateKey>"
        end
      end
    end
  end
end
