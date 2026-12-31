module Azu
  module Mailbox
    # :nodoc:
    # What the development dashboard does with inbound mail by hand: read one, write one, run one again.
    module Conductor
      PROVIDER = "dashboard"
      # Pictures inside the message are put into the HTML up to this many bytes: a small mail can name one many times.
      MAX_INLINE = 5_000_000

      TOOLS = Instrumentation::InboundMailTools.new(
        sends: -> { ::Azu::Mail.config.transport.real? },
        open: ->(id : Int64) { open(id) },
        receive: ->(draft : Instrumentation::InboundMailDraft) { receive(draft) },
        again: ->(id : Int64) { InboundEmail.find_by(id: id).try { |email| run(email, again: true) } }
      )

      def self.open(id : Int64) : Instrumentation::MailPreviewContent?
        return unless email = InboundEmail.find_by(id: id)
        mail = email.mail
        problems = mail.problems.map(&.to_s.underscore.tr("_", " ")).join(", ").presence
        Instrumentation::MailPreviewContent.new(
          headers: headers(email, mail), html: mail.html.try { |html| with_pictures(html, mail.attachments) }, text: mail.text,
          attachments: mail.attachments.map { |file| {file.filename || "(no name)", file.content_type, file.content.size} }, problem: problems
        )
      rescue ex : NotFound
        Instrumentation::MailPreviewContent.new([] of {String, String}, nil, nil, [] of {String, String, Int32}, ex.message)
      end

      # Keeps the mail and has its mailbox process it before this returns. A job is not queued for it.
      def self.receive(draft : Instrumentation::InboundMailDraft) : Instrumentation::InboundMailRun
        raw, recipient = message(draft)
        email = InboundEmail.keep(raw, PROVIDER, recipient)
        return Instrumentation::InboundMailRun.new(email.id!, "Mail #{email.id} is this same message, kept before: run it again to process it") if email.duplicate?
        run(email)
      rescue ex : TooLarge | ::Azu::Mail::InvalidMessage | ::Azu::Mail::InvalidAddress
        raise ArgumentError.new(ex.message)
      end

      private def self.message(draft : Instrumentation::InboundMailDraft) : {String, String?}
        if raw = draft.raw.presence
          return raw, draft.to.presence
        end
        message = ::Azu::Mail::Message.new(to: draft.to, from: draft.from, subject: draft.subject, text: draft.text)
        {message.to_rfc822, message.to.first.email}
      end

      private def self.run(email : InboundEmail, again : Bool = false) : Instrumentation::InboundMailRun
        id = email.id!
        begin
          return Instrumentation::InboundMailRun.new(id, "Mail #{id} is being processed by somebody else") unless again ? email.route_again : email.route
        rescue ex
          return Instrumentation::InboundMailRun.new(id, "Mail #{id} failed in #{email.mailbox || "the routes"}", "#{ex.class.name}: #{ex.message}")
        end
        case place = email.mailbox
        when nil then Instrumentation::InboundMailRun.new(id, "Mail #{id} failed: no route takes it")
        else          Instrumentation::InboundMailRun.new(id, "Mail #{id}: #{email.status.to_s.downcase} by #{place}")
        end
      end

      private def self.headers(email : InboundEmail, mail : Mail) : Array({String, String})
        list = [{"Subject", mail.subject}]
        {"From", "Reply-To", "To", "Cc", "Bcc", "Date", "Message-ID"}.each do |name|
          mail.header(name).try { |value| list << {name, value} }
        end
        email.recipient.try { |address| list << {"Delivered to", address} }
        list
      end

      private def self.with_pictures(html : String, files : Array(Attachment)) : String
        left = MAX_INLINE
        html.gsub(::Azu::Mail::Preview::INLINE) do |match, found|
          file = files.find { |candidate| candidate.content_id == found[2] && candidate.content_type.starts_with?("image/") }
          next match unless file && (left -= file.content.size) >= 0
          "#{found[1]}data:#{file.content_type};base64,#{Base64.strict_encode(file.content)}"
        end
      end
    end
  end
end
