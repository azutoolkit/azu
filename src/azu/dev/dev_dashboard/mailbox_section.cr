require "../mailbox_store"

module Azu
  module Components
    module Dashboard
      # "Mailbox" tab: how far the mails `azu/mailbox/cql` keeps got, where the routes send them, and what happened in this
      # process, from `Dev::MailboxStore`. No address, subject or pattern of a route reaches it.
      module MailboxSection
        MAILBOX_ROWS = 100

        abstract def mailbox : Dev::MailboxStore

        private def render_mailbox : Nil
          setup = Instrumentation.inbound_mail_setup.try(&.call(Azu.current_config))
          unless setup
            card "Mailbox", "inbox" do
              empty_state "Inbound mail is not loaded", "Require azu/mailbox/cql to keep the mail others send, and to give it to your code.", "inbox"
            end
            return
          end
          kept = mailbox.kept
          render_mailbox_state(setup, kept)
          render_mailbox_routes(setup.routes)
          kept.try { |found| render_mailbox_mails(found.recent) }
          render_mailbox_events
        end

        private def render_mailbox_state(setup : Instrumentation::InboundMailSetup, kept : Instrumentation::InboundMailKept?) : Nil
          card "Kept mails", "database" do
            if kept
              facts do
                kept.counts.each { |status, count| fact(status.capitalize) { text count.to_s } }
              end
            else
              para "The tables cannot be read: call Azu::Mailbox.bind with your schema, and run the migration."
            end
            mailbox_hints(setup, kept).each { |hint| para { badge(Status::Warn, "look"); text " #{hint}" } }
          end
        end

        private def mailbox_hints(setup : Instrumentation::InboundMailSetup, kept : Instrumentation::InboundMailKept?) : Array(String)
          hints = [] of String
          hints << "No route: name your mailboxes in Azu::Mailbox.routing. Until then every mail stays pending." if setup.routes.empty?
          hints << "Mails are not queued: require azu/mailbox/joobq, or call InboundEmail#route yourself." unless setup.queued
          late = kept.try(&.late) || 0_i64
          hints << "#{late} mail#{late == 1 ? " waits" : "s wait"} for more than 5 minutes: is a worker running, with SweepJob?" if late > 0
          hints
        end

        private def render_mailbox_routes(routes : Array(Instrumentation::InboundMailRoute)) : Nil
          return if routes.empty?
          card "Routes", "routes", meta: "the first that fits takes the mail" do
            data_table "Mailbox routes, in order", ["Order", "Takes", "Mailbox"], numbers: ["Order"] do
              routes.each_with_index(1) do |route, index|
                tr data_filter: "#{route.takes} #{route.mailbox}" do
                  td index.to_s, class: "azd-num"
                  td route.takes
                  td route.mailbox, class: "azd-mono azd-wrap"
                end
              end
            end
          end
        end

        private def render_mailbox_mails(rows : Array(Instrumentation::InboundMailRow)) : Nil
          card "Newest mails", "inbox", meta: rows.empty? ? nil : "the last #{rows.size}" do
            if rows.empty?
              empty_state "No mail was received", "Mails appear here once Azu::Mailbox.app or InboundEmail.receive! keeps them.", "inbox"
            else
              data_table "Newest mails", ["Id", "Received", "Provider", "Status", "Mailbox", "Size"], numbers: ["Id", "Size"] do
                rows.each { |row| render_mailbox_mail(row) }
              end
            end
          end
        end

        private def render_mailbox_mail(row : Instrumentation::InboundMailRow) : Nil
          tr data_filter: "#{row.id} #{row.provider} #{row.status} #{row.mailbox}" do
            td row.id.to_s, class: "azd-num"
            td row.created_at.to_s("%b %d %H:%M:%S"), class: "azd-mono", title: row.created_at.to_rfc3339
            td row.provider
            td { mailbox_badge(row.status) }
            td row.mailbox || "", class: "azd-mono azd-wrap"
            td row.byte_size.humanize_bytes, class: "azd-num"
          end
        end

        private def render_mailbox_events : Nil
          events = mailbox.events
          return if events.empty?
          card "In this process", "list", meta: "#{events.size} event#{"s" unless events.size == 1}, #{mailbox.failed} failed" do
            data_table "What happened to mails, newest first", ["Time", "Provider", "Status", "Mailbox", "Duration", "Error"], numbers: ["Duration"] do
              events.last(MAILBOX_ROWS).reverse_each { |event| render_mailbox_event(event) }
            end
          end
        end

        private def render_mailbox_event(event : Dev::MailboxStore::Entry) : Nil
          tr data_filter: "#{event.provider} #{event.status} #{event.mailbox} #{event.error}" do
            td event.at.to_s("%H:%M:%S"), class: "azd-mono", title: event.at.to_rfc3339
            td event.provider
            td { mailbox_badge(event.status) }
            td event.mailbox || (event.failed? ? "no route" : ""), class: "azd-mono azd-wrap"
            td Format.ms(event.duration.total_milliseconds), class: "azd-num"
            td event.error || "", class: "azd-wrap"
          end
        end

        private def mailbox_badge(status : String) : Nil
          badge(case status
          when "delivered" then Status::Good
          when "failed"    then Status::Bad
          when "bounced"   then Status::Warn
          else                  Status::Idle
          end, status)
        end
      end
    end
  end
end
