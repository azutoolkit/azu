module Azu
  module Mail
    # Example messages for the dev dashboard's Mail tab, which shows each as a mail program would. A subclass has one
    # public method without arguments per preview; it returns a message and must not deliver it or write anything,
    # since opening the page runs it.
    #
    # ```
    # class UserMailerPreview < Azu::Mail::Preview
    #   def welcome : Azu::Mail::Message
    #     UserMailer.new.welcome("Ada", "ada@example.com")
    #   end
    # end
    # ```
    #
    # It is listed as `UserMailer#welcome`. Only the dashboard builds previews, and it serves in development only.
    abstract class Preview
      INLINE = /(["'(]\s*)cid:([A-Za-z0-9._+@-]+)/

      # Every preview of the program, by name.
      def self.all : Array(Instrumentation::MailPreview)
        list = [] of Instrumentation::MailPreview
        {% for type in Azu::Mail::Preview.all_subclasses.reject(&.abstract?) %}
          {% for method in type.methods.select { |candidate| candidate.visibility == :public && candidate.args.empty? && !candidate.accepts_block? && candidate.name != "initialize" && !candidate.name.starts_with?("__") } %}
            list << Instrumentation::MailPreview.new(
              {{ type.name.stringify.gsub(/Preview\z/, "") + "#" + method.name.stringify }},
              -> { Azu::Mail::Preview.content({{ type }}.new.{{ method.name.id }}) }
            )
          {% end %}
        {% end %}
        list.sort_by!(&.name)
      end

      # :nodoc:
      def self.content(message : Message) : Instrumentation::MailPreviewContent
        message.from ||= Mail.config.from
        Instrumentation::MailPreviewContent.new(
          headers: headers(message), html: message.html.try { |html| with_inline_files(html, message.attachments) },
          text: message.text, attachments: message.attachments.map { |file| {file.filename, file.content_type, file.content.size} },
          problem: problem(message)
        )
      end

      private def self.headers(message : Message) : Array({String, String})
        list = [{"Subject", message.subject}, {"From", message.from.to_s}]
        {"To" => message.to, "Cc" => message.cc, "Bcc" => message.bcc}.each do |name, addresses|
          list << {name, addresses.join(", ")} unless addresses.empty?
        end
        message.reply_to.try { |address| list << {"Reply-To", address.to_s} }
        message.headers.each { |name, value| list << {name, value} }
        list
      end

      # A browser has no message to look a `cid:` up in, so the file takes the place of its id.
      private def self.with_inline_files(html : String, files : Array(Attachment)) : String
        html.gsub(INLINE) do |match, found|
          file = files.find { |candidate| candidate.content_id == found[2] }
          file ? "#{found[1]}data:#{file.content_type};base64,#{Base64.strict_encode(file.content)}" : match
        end
      end

      private def self.problem(message : Message) : String?
        message.validate!
        nil
      rescue ex : Error
        ex.message
      end
    end
  end

  Instrumentation.mail_previews = -> { Mail::Preview.all }
end
