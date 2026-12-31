module Azu
  module Mailbox
    # How far a kept mail got.
    enum Status
      Pending
      Processing
      Delivered
      Failed
      Bounced
    end

    # A mail that arrived: when, from which provider, for which address, and how far it got. What it says is in its raw
    # message only, which `raw` and `mail` read. Load it with `require "azu/mailbox/cql"`.
    class InboundEmail
      include ::CQL::ActiveRecord::Model(Int64)
      db_context table: :azu_inbound_emails

      MAX_RECIPIENT = 254

      property id : Int64?
      # Tells one mail from another: SHA-256 of the recipient and the raw message.
      property checksum : String
      property status : ::Azu::Mailbox::Status = ::Azu::Mailbox::Status::Pending
      # Who handed it over.
      property provider : String
      # The address it was delivered to, which its headers need not have: a `Bcc`, a list.
      property recipient : String?
      # What took it.
      property mailbox : String?
      property byte_size : Int64
      property created_at : Time
      property updated_at : Time

      @[DB::Field(ignore: true)]
      @[JSON::Field(ignore: true)]
      @[YAML::Field(ignore: true)]
      @duplicate = false

      @[DB::Field(ignore: true)]
      @[JSON::Field(ignore: true)]
      @[YAML::Field(ignore: true)]
      @mail : Mail?

      # :nodoc:
      def initialize(@checksum : String, @provider : String, @recipient : String?, @byte_size : Int64)
        @created_at = @updated_at = Clock.now
      end

      # :nodoc:
      def self.bind(schema : ::CQL::Schema) : Nil
        # Without `self` this is the macro of the same name
        self.db_context(schema: schema) # ameba:disable Style/RedundantSelf
        # Names the type of the id for the compiler: CQL 1.2.14 deletes rows in a way that does not compile when the app has
        # no `Int64` key before its first migration
        typeof(::CQL::PrimaryKey(Int64).new(:id).expression)
      end

      # Keeps *raw*, unless the same message for the same *recipient* is there already: then it answers that one, which is a
      # `duplicate?`. Providers send a mail again when they got no answer. Raises `TooLarge` before anything is written.
      #
      # The message is not parsed here, so nothing in it can keep it from being kept. Its `Message-ID` does not count: the
      # sender chooses it.
      def self.receive!(raw : Bytes | String, provider : String, recipient : String? = nil) : InboundEmail
        email = keep(raw, provider, recipient)
        email.arrived unless email.duplicate?
        email
      end

      # :nodoc:
      # `receive!` without a job for it.
      def self.keep(raw : Bytes | String, provider : String, recipient : String? = nil) : InboundEmail
        bytes = raw.to_slice
        Mailbox.check_size!(bytes, Mailbox.config.limits)
        recipient = recipient.try { |address| Content.line(address.scrub).downcase.presence }
        started = Time.instant
        checksum = digest(bytes, recipient)
        kept?(checksum) || begin
          email = new(checksum, provider, recipient.try(&.[0, MAX_RECIPIENT]), bytes.size.to_i64)
          Mailbox.config.sources.keep(email, bytes)
          email.report(started)
          email
        end
      rescue ex : ::CQL::RecordNotUnique
        # The same mail came at the same moment, and was first
        checksum.try { |value| kept?(value) } || raise ex
      end

      private def self.digest(raw : Bytes, recipient : String?) : String
        digest = Digest::SHA256.new
        digest.update(recipient || "")
        digest.update("\0")
        digest.update(raw)
        digest.hexfinal
      end

      private def self.kept?(checksum : String) : InboundEmail?
        find_by(checksum: checksum).try(&.found_again)
      end

      # Whether `receive!` found it instead of keeping it.
      def duplicate? : Bool
        @duplicate
      end

      # The message as it came. Raises `NotFound` when it is gone.
      def raw : Bytes
        places.each { |place| place.read?(self).try { |raw| return raw } }
        raise NotFound.new("The raw message of the inbound mail #{id} is gone")
      end

      # What the message says, read when it is first asked for.
      def mail : Mail
        @mail ||= Mailbox.parse(raw)
      end

      # Deletes the row and the raw message. The same mail can then come again.
      def purge : Nil
        self.class.schema.transaction do
          places.each(&.forget(self))
          self.class.delete!(id!)
        end
      end

      protected def found_again : self
        @duplicate = true
        self
      end

      private def places : Array(Sources)
        current = Mailbox.config.sources
        [current] + Sources.known.reject { |place| place.class == current.class }
      end
    end
  end
end
