require "./mail_preview_page"

module Azu
  module Dev
    # A mail others sent (`azu/mailbox/cql`) as a page of the dev dashboard. Nobody here wrote it, so its HTML loads nothing
    # from elsewhere: opening it does not tell its sender.
    class InboundMailPage < MailPreviewPage
      BODY_POLICY = "sandbox; default-src 'none'; img-src data:; style-src 'unsafe-inline'"

      def self.path(dashboard : String, id : Int64, part : String? = nil) : String
        query = URI::Params{"id" => id.to_s}
        query["part"] = part if part
        "#{dashboard}/mailbox/mail?#{query}"
      end

      def initialize(dashboard : String, @id : Int64, content : Instrumentation::MailPreviewContent, text : Bool)
        super(dashboard, "Inbound mail #{@id}", content, text)
      end

      private def tab : String
        "mailbox"
      end

      private def address(part : String) : String
        InboundMailPage.path(@dashboard, @id, part)
      end

      private def render_problem(problem : String) : Nil
        paragraph { badge Status::Warn, "read in part"; text " #{problem}" }
      end
    end
  end
end
