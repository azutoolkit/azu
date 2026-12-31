require "../mailbox_store"
require "../inbound_mail_page"

module Azu
  module Components
    module Dashboard
      # "Mailbox" tab: how far the mails `azu/mailbox/cql` keeps got, where the routes send them, and what happened in this
      # process, from `Dev::MailboxStore`. No address, subject or pattern of a route reaches it: what a mail says is on a page
      # of its own (`Dev::InboundMailPage`). `dashboard.js` sends a mail written here to `<dashboard>/mailbox/receive`, and asks
      # `<dashboard>/mailbox/again` to process a kept one once more.
      module MailboxSection
        # Whether the page is for somebody on another machine, who gets no tool.
        private abstract def remote? : Bool

        MAILBOX_ROWS = 100

        abstract def mailbox : Dev::MailboxStore
        abstract def path : String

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
          if !remote? && (tools = Instrumentation.inbound_mail_tools)
            sends = mailbox_sends?(tools)
            render_mailbox_form(sends)
          end
          kept.try { |found| render_mailbox_mails(found.recent, sends) }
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

        # A setting that cannot be read counts as one that sends.
        private def mailbox_sends?(tools : Instrumentation::InboundMailTools) : Bool
          tools.sends.call
        rescue
          true
        end

        private def render_mailbox_form(sends : Bool) : Nil
          card "Try a mail", "send" do
            paragraph class: "azd-muted" do
              text "This keeps the mail and runs your mailbox now, with the app's real database. "
              text sends ? "MAIL_URL sends for real: an answer of your mailbox reaches the sender you write here." : "MAIL_URL only records, so no answer leaves this machine."
            end
            div id: "azd-mailbox-try", data_keep: nil do
              tag "form", class: "azd-form", data_form: "mailbox", data_confirm: mailbox_question(sends) do
                form_field("From", "Who it comes from") { input name: "from", class: "azd-input", required: "", placeholder: "Ada <you@example.com>", autocomplete: "off" }
                form_field("To", "The address your routes look at") { input name: "to", class: "azd-input", required: "", placeholder: "help@example.com", autocomplete: "off" }
                form_field("Subject", "") { input name: "subject", class: "azd-input", autocomplete: "off" }
                form_field("Text", "") { textarea name: "text", class: "azd-input", rows: "4" { } }
                div { button "Receive it", type: "submit", class: "azd-btn azd-btn-primary" }
              end
              details class: "azd-mail-raw" do
                summary "Or paste a whole message"
                tag "form", class: "azd-form", data_form: "mailbox", data_confirm: mailbox_question(sends) do
                  form_field("Message", "Headers, an empty line and the body, as in an .eml file; 1 MB at most") { textarea name: "raw", class: "azd-input azd-mono", rows: "8", required: "", spellcheck: "false" { } }
                  form_field("Delivered to", "When it is not in the headers, such as a Bcc") { input name: "to", class: "azd-input", autocomplete: "off" }
                  div { button "Receive it", type: "submit", class: "azd-btn azd-btn-primary" }
                end
              end
              div id: "azd-mailbox-result", class: "azd-sql-result", aria_live: "polite"
            end
          end
        end

        private def mailbox_question(sends : Bool?) : String?
          "Your mailbox may send a real answer. Go on?" if sends
        end

        private def render_mailbox_mails(rows : Array(Instrumentation::InboundMailRow), sends : Bool?) : Nil
          card "Newest mails", "inbox", meta: rows.empty? ? nil : "the last #{rows.size}" do
            if rows.empty?
              empty_state "No mail was received", "Mails appear here once Azu::Mailbox.app or InboundEmail.receive! keeps them.", "inbox"
            else
              data_table "Newest mails", ["Id", "Received", "Provider", "Status", "Mailbox", "Size", ""], numbers: ["Id", "Size"] do
                rows.each { |row| render_mailbox_mail(row, sends) }
              end
            end
          end
        end

        private def render_mailbox_mail(row : Instrumentation::InboundMailRow, sends : Bool?) : Nil
          tr data_filter: "#{row.id} #{row.provider} #{row.status} #{row.mailbox}" do
            td row.id.to_s, class: "azd-num"
            td row.created_at.to_s("%b %d %H:%M:%S"), class: "azd-mono", title: row.created_at.to_rfc3339
            td row.provider
            td { mailbox_badge(row.status) }
            td row.mailbox || "", class: "azd-mono azd-wrap"
            td row.byte_size.humanize_bytes, class: "azd-num"
            td class: "azd-row-tools" do
              next if sends.nil?
              a "Open", href: Dev::InboundMailPage.path(path, row.id), class: "azd-link", aria_label: "Open mail #{row.id}"
              next if row.status == "processing"
              button row.status == "pending" ? "Run" : "Run again", type: "button", class: "azd-btn", data_action: "mailbox-run", data_id: row.id.to_s, data_confirm: mailbox_question(sends), aria_label: "Run mail #{row.id}"
            end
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
