require "../../azu"
require "../mail/mail"
require "./mail"
require "./parser"

module Azu
  # Inbound email: opt in with `require "azu/mailbox"`. `require "azu"` alone does not load it.
  #
  # `Azu::Mailbox.parse` reads a raw message, as a mail server or a provider hands it over, into a `Mailbox::Mail`.
  # `require "azu/mailbox/cql"` keeps messages in the database: `InboundEmail`.
  #
  # See docs/reference/api/mailbox.md.
  module Mailbox
    Log = ::Log.for("azu.mailbox")

    class Error < Exception
    end

    # The message is larger than `Limits#bytes`; nothing of it was read.
    class TooLarge < Error
    end

    # What a message may have. Over `bytes` it is refused; over the others the rest is left out, and
    # `Mail#problems` says so.
    record Limits,
      bytes : Int32 = 25 * 1024 * 1024,
      # How deep parts are nested.
      depth : Int32 = 20,
      parts : Int32 = 500,
      # Of the message, and of each part.
      header_lines : Int32 = 1000,
      header_bytes : Int32 = 256 * 1024

    def self.config : Configuration
      Azu.current_config.mailbox
    end

    # Reads *raw*. A malformed message does not raise: what can be read is there, and `Mail#problems` names the rest.
    # Raises `TooLarge` when it is over `limits.bytes`.
    def self.parse(raw : Bytes | String, limits : Limits = config.limits) : Mail
      bytes = raw.to_slice
      check_size!(bytes, limits)
      Parser.new(limits).parse(bytes)
    end

    # :nodoc:
    def self.check_size!(raw : Bytes, limits : Limits) : Nil
      raise TooLarge.new("The message has #{raw.size} bytes, more than the #{limits.bytes} allowed") if raw.size > limits.bytes
    end
  end
end

require "./configuration"
