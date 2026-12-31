require "../mail_store"
require "../mail_preview_page"

module Azu
  module Components
    module Dashboard
      # "Mail" tab: the deliveries `azu/mail` attempted in this process, newest first, from `Dev::MailStore`.
      # Metadata only: a message's addresses, subject and body never reach the dashboard. The previews below them
      # (`Mail::Preview`) are built from the app's example data, each on a page of its own (`Dev::MailPreviewPage`).
      module MailSection
        # Whether the page is for somebody on another machine, who gets no tool.
        private abstract def remote? : Bool

        MAIL_ROWS = 100

        abstract def mail : Dev::MailStore
        abstract def path : String

        private def render_mail : Nil
          kept = mail.deliveries
          card "Mail deliveries", "mail", meta: kept.empty? ? nil : mail_summary(kept) do
            if kept.empty?
              empty_state "No mail delivered",
                "Deliveries appear here once the app requires azu/mail and a mailer delivers. In development the Log transport writes each message to the log instead of sending it.", "mail"
            else
              data_table "Mail deliveries, newest first", ["Time", "Mailer", "Transport", "Recipients", "Outcome", "Duration", "Error"], numbers: ["Recipients", "Duration"] do
                kept.last(MAIL_ROWS).reverse_each { |delivery| render_delivery_row(delivery) }
              end
            end
          end
          return if remote?
          Instrumentation.mail_previews.try { |previews| render_mail_previews(previews.call) }
        end

        private def render_mail_previews(previews : Array(Instrumentation::MailPreview)) : Nil
          card "Previews", "mail", meta: previews.empty? ? nil : "#{previews.size} defined" do
            if previews.empty?
              empty_state "No previews defined", "Subclass Azu::Mail::Preview: each public method that returns a message is listed here.", "mail"
            else
              data_table "Mail previews", ["Preview"] do
                previews.each do |preview|
                  tr data_filter: preview.name do
                    td { a preview.name, href: Dev::MailPreviewPage.path(path, preview.name), class: "azd-link azd-mono" }
                  end
                end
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
