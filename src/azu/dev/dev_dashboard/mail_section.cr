require "../mail_store"

module Azu
  module Components
    module Dashboard
      # "Mail" tab: the deliveries `azu/mail` attempted in this process, newest first, from `Dev::MailStore`.
      # Metadata only: a message's addresses, subject and body never reach the dashboard.
      module MailSection
        MAIL_ROWS = 100

        abstract def mail : Dev::MailStore

        private def render_mail : Nil
          kept = mail.deliveries
          card "Mail deliveries", "logs", meta: kept.empty? ? nil : mail_summary(kept) do
            if kept.empty?
              empty_state "No mail delivered",
                "Deliveries appear here once the app requires azu/mail and a mailer delivers. In development the Log transport writes each message to the log instead of sending it.", "logs"
            else
              data_table "Mail deliveries, newest first", ["Time", "Mailer", "Transport", "Recipients", "Outcome", "Duration", "Error"] do
                kept.last(MAIL_ROWS).reverse_each { |delivery| render_delivery_row(delivery) }
              end
            end
          end
        end

        private def mail_summary(kept : Array(Dev::MailStore::Delivery)) : String
          failed = kept.count { |delivery| !delivery.delivered? }
          shown = kept.size > MAIL_ROWS ? "the last #{MAIL_ROWS} of #{kept.size} deliveries" : "#{kept.size} deliver#{kept.size == 1 ? "y" : "ies"}"
          failed.zero? ? shown : "#{shown}, #{failed} failed"
        end

        private def render_delivery_row(delivery : Dev::MailStore::Delivery) : Nil
          outcome = delivery.delivered? ? "delivered" : "failed"
          tr data_filter: "#{delivery.origin} #{delivery.transport} #{outcome} #{delivery.error}" do
            td delivery.at.to_s("%H:%M:%S"), class: "azd-mono", title: delivery.at.to_rfc3339
            td delivery.origin, class: "azd-mono"
            td delivery.transport, class: "azd-mono"
            td delivery.recipients.to_s, class: "azd-num"
            td { badge delivery.delivered? ? Status::Good : Status::Bad, outcome }
            td Format.ms(delivery.duration.total_milliseconds), class: "azd-num"
            td delivery.error || "", class: "azd-wrap"
          end
        end
      end
    end
  end
end
