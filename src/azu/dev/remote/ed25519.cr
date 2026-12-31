require "openssl"

module Azu
  module Dev
    module Remote
      # Checks Ed25519 signatures (RFC 8032) with OpenSSL, for which the standard library has no binding.
      module Ed25519
        KEY_SIZE       = 32
        SIGNATURE_SIZE = 64

        # Functions that `openssl_ext` (which `jwt` loads) does not declare, or declares with the same types: Crystal refuses a C
        # function with two signatures. `EVP_PKEY_free` is one it declares differently: `PublicKey#bytes=`
        # gives a key back in another way.
        @[Link("crypto")]
        lib Lib
          fun d2i_PUBKEY_ex(key : Void**, data : UInt8**, size : LibC::Long, library : Void*, properties : LibC::Char*) : Void*
          fun EVP_DigestVerifyInit_ex(context : LibCrypto::EVP_MD_CTX, key_context : Void**, digest : LibC::Char*, library : Void*, properties : LibC::Char*, key : Void*, params : Void*) : LibC::Int
          fun EVP_DigestVerify(context : LibCrypto::EVP_MD_CTX, signature : UInt8*, size : LibC::SizeT, data : UInt8*, length : LibC::SizeT) : LibC::Int
        end

        # A public key, given to OpenSSL when it is first used. OpenSSL's half stays for the life of the process, so make only as
        # many as will be needed at a time, and give them other `bytes`.
        class PublicKey
          # What comes before the 32 bytes in a DER public key (RFC 8410).
          PREFIX = Bytes[0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]

          getter bytes : Bytes
          @handle : Void* = Pointer(Void).null

          @loaded = false

          def initialize(bytes : Bytes)
            @bytes = PublicKey.checked(bytes)
          end

          # Another key in the place of this one, whose half in OpenSSL is freed.
          def bytes=(bytes : Bytes) : Bytes
            @loaded = false
            @bytes = PublicKey.checked(bytes)
          end

          protected def self.checked(bytes : Bytes) : Bytes
            raise ArgumentError.new("An Ed25519 key has #{KEY_SIZE} bytes, not #{bytes.size}") unless bytes.size == KEY_SIZE
            bytes.dup
          end

          # Whether the owner of the key signed *message*.
          def signed?(message : Bytes, signature : Bytes) : Bool
            return false unless signature.size == SIGNATURE_SIZE
            context = LibCrypto.evp_md_ctx_new
            begin
              load && Lib.EVP_DigestVerifyInit_ex(context, nil, nil, nil, nil, @handle, nil) == 1 &&
                Lib.EVP_DigestVerify(context, signature, signature.size, message, message.size) == 1
            ensure
              LibCrypto.evp_md_ctx_free(context)
              forget_errors
            end
          end

          # `d2i_PUBKEY_ex` frees the key it is given and puts the new one there. When it cannot read one, it leaves the old.
          private def load : Bool
            return true if @loaded
            der = Bytes.new(PREFIX.size + KEY_SIZE)
            PREFIX.copy_to(der)
            @bytes.copy_to(der + PREFIX.size)
            start = der.to_unsafe
            @loaded = !Lib.d2i_PUBKEY_ex(pointerof(@handle), pointerof(start), der.size, nil, nil).null?
          end

          # What is left in OpenSSL's queue would be taken for the error of the next connection.
          private def forget_errors : Nil
            while LibCrypto.err_get_error != 0
            end
          end
        end
      end
    end
  end
end
