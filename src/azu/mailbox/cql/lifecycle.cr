module Azu
  module Mailbox
    class InboundEmail
      # Has the mailbox `Mailbox.routing` names for it process this mail, now. False when it is finished, or somebody else is
      # at it: only one can have a mail, whatever the number of processes. A failed one is tried again.
      #
      # Raises what the mailbox raised. A mail no route takes has failed, and is only logged.
      def route : Bool
        process_from(Status::Pending, Status::Failed)
      end

      # :nodoc:
      # `route`, also for a mail a mailbox was done with: the dashboard's "Run again".
      def route_again : Bool
        process_from(Status::Pending, Status::Failed, Status::Delivered, Status::Bounced)
      end

      private def process_from(*free : Status) : Bool
        return false unless claim(free.to_a)
        place, started = nil, Time.instant
        begin
          if place = Mailbox.config.router.find?(self)
            finish(place.build.call(self).handle, place.name)
          else
            Mailbox::Log.error { "Inbound mail #{id} has no route" }
            finish(Status::Failed, nil)
          end
        rescue ex
          # The class only: what an exception says may be the mail's
          Mailbox::Log.error { "Inbound mail #{id} failed in #{place.try(&.name) || "the routes"}: #{ex.class.name}" }
          finish(Status::Failed, place.try(&.name))
          report(started, ex)
          raise ex
        end
        report(started)
        true
      end

      # :nodoc:
      def report(started : Time::Instant, error : Exception? = nil) : Nil
        Instrumentation.report_inbound_mail(Instrumentation::InboundMailEvent.new(provider, mailbox, status.to_s.downcase, error.try(&.class.name), Time.instant - started))
      end

      # :nodoc:
      # What the development dashboard shows.
      def self.kept(rows : Int32 = 50) : Instrumentation::InboundMailKept
        counts = Status.values.to_h { |value| {value.to_s.downcase, where(status: value).count.to_i64} }
        recent = order_by(id: :desc).limit(rows).all.map do |email|
          Instrumentation::InboundMailRow.new(email.id!, email.provider, email.mailbox, email.status.to_s.downcase, email.byte_size, email.created_at)
        end
        Instrumentation::InboundMailKept.new(counts, waiting(5.minutes).count.to_i64, recent)
      end

      # Mails nobody has started within *older_than*, and those a worker died with.
      def self.each_waiting(older_than : Time::Span = 5.minutes, & : InboundEmail ->) : Nil
        in_batches(-> { waiting(older_than) }) { |email| yield email }
      end

      private def self.waiting(older_than : Time::Span)
        now = Clock.now
        pending, stuck = now - older_than, now - Mailbox.config.processing_timeout
        where { ((status == Status::Pending) & (created_at < pending)) | ((status == Status::Processing) & (updated_at < stuck)) }
      end

      # Purges finished mails that came more than *older_than* ago, and says how many.
      def self.incinerate(older_than : Time::Span = Mailbox.config.keep_for) : Int32
        before, count = Clock.now - older_than, 0
        finished = [Status::Delivered, Status::Bounced, Status::Failed]
        in_batches(-> { where { status.in(finished) & (created_at < before) } }) do |email|
          email.purge
          count += 1
        end
        count
      end

      private def self.in_batches(query, size : Int32 = 100, & : InboundEmail ->) : Nil
        last = 0_i64
        loop do
          emails = query.call.where { id > last }.order_by(id: :asc).limit(size).all
          emails.each { |email| yield email }
          break if emails.size < size
          last = emails.last.id!
        end
      end

      private def claim(free : Array(Status)) : Bool
        now = Clock.now
        won = self.class.claim?(id!, now, free)
        note(Status::Processing, nil, now) if won
        won
      end

      # One statement: of two that ask at the same moment the second changes no row.
      protected def self.claim?(key : Int64, now : Time, from : Array(Status)) : Bool
        free = from.map { |status| column(status) }
        stuck = now - Mailbox.config.processing_timeout
        change(Status::Processing, nil, now).where do
          (azu_inbound_emails.id == key) & (azu_inbound_emails.status.in(free) | ((azu_inbound_emails.status == column(Status::Processing)) & (azu_inbound_emails.updated_at < stuck)))
        end.commit.rows_affected == 1
      end

      private def finish(status : Status, mailbox : String?) : Nil
        now, name = Clock.now, mailbox.try(&.[0, 255])
        self.class.change(status, name, now).where(id: id!, status: self.class.column(Status::Processing)).commit
        note(status, name, now)
      end

      # *status* as the model writes it.
      protected def self.column(status : Status) : DB::Any
        ::CQL::EnumStorage.value(status, schema.tables[:azu_inbound_emails].columns[:status])
      end

      protected def self.change(status : Status, mailbox : String?, now : Time) : ::CQL::Update
        values = {:status => column(status), :mailbox => mailbox, :updated_at => now} of Symbol => DB::Any
        schema.update.table(:azu_inbound_emails).set(values)
      end

      private def note(@status : Status, @mailbox : String?, @updated_at : Time) : Nil
      end

      # :nodoc:
      # `azu/mailbox/joobq` queues it.
      def arrived : Nil
      end
    end
  end
end
