require "base64"
require "digest/sha256"
require "digest/sha512"
require "./ed25519"

module Azu
  module Dev
    module Remote
      # What a key or signature of OpenSSH is made of: strings with their length in front (RFC 4251).
      private class SSHReader
        class Malformed < ArgumentError
          def initialize
            super("This is not an SSH key or signature")
          end
        end

        def initialize(@rest : Bytes)
        end

        def string : Bytes
          take(uint32)
        end

        def text : String
          value = String.new(string)
          raise Malformed.new unless value.valid_encoding?
          value
        end

        def uint32 : UInt32
          IO::ByteFormat::BigEndian.decode(UInt32, take(4))
        end

        def byte : UInt8
          take(1)[0]
        end

        def take(size : Int) : Bytes
          raise Malformed.new if size > @rest.size
          taken = @rest[0, size]
          @rest += size
          taken
        end

        # Nothing may follow: two readings of the same bytes are how a check is fooled.
        def finish : Nil
          raise Malformed.new unless @rest.empty?
        end
      end

      # An Ed25519 public key as OpenSSH writes it: a line of `~/.ssh/id_ed25519.pub`, or of a key on a hardware token.
      class SSHKey
        PLAIN    = "ssh-ed25519"
        HARDWARE = "sk-ssh-ed25519@openssh.com"

        getter kind : String
        getter blob : Bytes
        getter ed25519 : Ed25519::PublicKey
        # What a hardware key was made for, `ssh:` unless its owner said something else.
        getter application : String?

        # Reads `ssh-ed25519 AAAA... comment`. Raises `ArgumentError`.
        def self.parse(line : String) : SSHKey
          kind, _, rest = line.strip.partition(' ')
          raise ArgumentError.new("#{kind.inspect} keys are not supported: use #{PLAIN} or #{HARDWARE}") unless kind.in?(PLAIN, HARDWARE)
          key = new(Base64.decode(rest.lstrip.partition(' ')[0]))
          raise ArgumentError.new("The key is not a #{kind} key") unless key.kind == kind
          key
        rescue Base64::Error
          raise ArgumentError.new("The key is not a line of a .pub file")
        end

        # Raises `ArgumentError`.
        def initialize(blob : Bytes)
          @blob = blob.dup
          reader = SSHReader.new(@blob)
          @kind = reader.text
          raise ArgumentError.new("#{@kind.inspect} keys are not supported") unless @kind.in?(PLAIN, HARDWARE)
          @ed25519 = Ed25519::PublicKey.new(reader.string)
          @application = reader.text if hardware?
          reader.finish
        end

        # Whether the private key is on a token that signs only by itself.
        def hardware? : Bool
          @kind == HARDWARE
        end

        # As `ssh-keygen -l` prints it: `SHA256:...`.
        def fingerprint : String
          "SHA256:#{Base64.strict_encode(Digest::SHA256.digest(@blob)).rstrip('=')}"
        end

        def_equals_and_hash @blob
      end

      # A signature of `ssh-keygen -Y sign` (OpenSSH's PROTOCOL.sshsig), checked here: no program is run.
      class SSHSignature
        MAGIC   = "SSHSIG"
        VERSION = 1_u32
        # The flag of a hardware key that somebody touched it.
        USER_PRESENT = 0x01_u8
        MAX_SIZE     =    2048

        getter key : SSHKey
        # What the signature was made for. One for Git says nothing about anything else.
        getter namespace : String
        @hash : String
        @signature : Bytes
        @flags : UInt8 = 0_u8
        @counter : UInt32 = 0_u32

        # Reads what is between `BEGIN SSH SIGNATURE` and `END SSH SIGNATURE`, decoded. Raises `ArgumentError`.
        def initialize(bytes : Bytes)
          raise ArgumentError.new("The signature is too large") if bytes.size > MAX_SIZE
          reader = SSHReader.new(bytes)
          raise SSHReader::Malformed.new unless reader.take(MAGIC.bytesize) == MAGIC.to_slice && reader.uint32 == VERSION
          @key = SSHKey.new(reader.string)
          @namespace = reader.text
          reader.string # reserved
          @hash = reader.text
          signature = reader.string
          reader.finish

          inner = SSHReader.new(signature)
          raise SSHReader::Malformed.new unless inner.text == @key.kind
          @signature = inner.string
          @flags, @counter = inner.byte, inner.uint32 if @key.hardware?
          inner.finish
        end

        # Whether *key* signed *message* for *namespace*. Give the key from your own list, not the one the signature brought.
        def signs?(message : String, namespace : String, key : SSHKey) : Bool
          return false unless @key == key && @namespace == namespace && (digest = digest_of(message))
          key.ed25519.signed?(@key.hardware? ? token_message(digest) : signed_data(digest), @signature)
        end

        # Whether somebody touched the hardware key to make it. Believe it only when `signs?` is true.
        def touched? : Bool
          @key.hardware? && @flags.bits_set?(USER_PRESENT)
        end

        private def digest_of(message : String) : Bytes?
          case @hash
          when "sha512" then Digest::SHA512.digest(message).to_slice.dup
          when "sha256" then Digest::SHA256.digest(message).to_slice.dup
          end
        end

        # What the key signs in place of the message (the `reserved` string is empty).
        private def signed_data(digest : Bytes) : Bytes
          data = IO::Memory.new
          data << MAGIC
          {@namespace.to_slice, Bytes.empty, @hash.to_slice, digest}.each do |part|
            data.write_bytes(part.size.to_u32, IO::ByteFormat::BigEndian)
            data.write(part)
          end
          data.to_slice
        end

        # What a hardware key signs in place of that: its application, the flags and a counter (PROTOCOL.u2f).
        private def token_message(digest : Bytes) : Bytes
          data = IO::Memory.new
          data.write(Digest::SHA256.digest(@key.application || "").to_slice)
          data.write_byte(@flags)
          data.write_bytes(@counter, IO::ByteFormat::BigEndian)
          data.write(Digest::SHA256.digest(signed_data(digest)).to_slice)
          data.to_slice
        end
      end
    end
  end
end
