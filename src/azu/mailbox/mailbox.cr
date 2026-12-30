require "../../azu"
require "../mail/mail"
require "./mail"
require "./parser"

module Azu
  # Inbound email: opt in with `require "azu/mailbox"`. `require "azu"` alone does not load it.
  #
  # `Azu::Mailbox.parse` reads a raw message, as a mail server or a provider hands it over, into a `Mailbox::Mail`.
  #
  # See docs/reference/api/mailbox.md.
  module Mailbox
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

    # Reads *raw*. A malformed message does not raise: what can be read is there, and `Mail#problems` names the rest.
    # Raises `TooLarge` when it is over `limits.bytes`.
    def self.parse(raw : Bytes | String, limits : Limits = Limits.new) : Mail
      bytes = raw.to_slice
      raise TooLarge.new("The message has #{bytes.size} bytes, more than the #{limits.bytes} allowed") if bytes.size > limits.bytes
      Parser.new(limits).parse(bytes)
    end
  end
end
