module Azu
  # Builds an application's emails from templates.
  #
  # ```
  # class UserMailer < Azu::Mailer
  #   default from: "Blog <noreply@example.com>"
  #
  #   def welcome(name : String, email : String) : Azu::Mail::Message
  #     mail to: email, subject: "Welcome, #{name}", template: "mailers/user/welcome", data: {name: name}
  #   end
  # end
  #
  # UserMailer.new.welcome("Ada", "ada@example.com").deliver
  # ```
  #
  # `mail` renders `<template>.html.jinja` and `<template>.text.jinja` from the app's template directories
  # (either one is enough; with both the message is `multipart/alternative`). The HTML template is
  # autoescaped like a page; the text template is not.
  abstract class Mailer
    macro default(*, from = nil, reply_to = nil)
      {% if from %}
        def default_from : ::Azu::Mail::Address?
          ::Azu::Mail::Address.parse({{ from }})
        end
      {% end %}
      {% if reply_to %}
        def default_reply_to : ::Azu::Mail::Address?
          ::Azu::Mail::Address.parse({{ reply_to }})
        end
      {% end %}
    end

    def initialize(@config : Azu::Configuration = Azu.current_config)
    end

    def default_from : Mail::Address?
      @config.mail.from
    end

    def default_reply_to : Mail::Address?
      nil
    end

    # A message with its bodies rendered. *data* is what the templates see (a NamedTuple or a Hash). The templates
    # link into the app with `absolute_url("/path")`, which starts at this mailer's `config.public_url`.
    def mail(*, to, subject : String, template : String, data = nil, from = nil, cc = nil, bcc = nil,
             reply_to = nil, attachments = [] of Mail::Attachment) : Mail::Message
      html = render?("#{template}.html.jinja", data)
      text = render?("#{template}.text.jinja", data)
      unless html || text
        raise Mail::InvalidMessage.new("No template for #{template}: add #{template}.html.jinja or #{template}.text.jinja to the template directories")
      end

      Mail::Message.new(
        to: to, subject: subject, from: from || default_from, cc: cc, bcc: bcc,
        reply_to: reply_to || default_reply_to, text: text, html: html, origin: self.class.name,
        attachments: attachments.to_a,
      )
    end

    # :nodoc: The application's mailers with the mails each builds, for the development catalog.
    def self.catalog : Array(Instrumentation::CatalogEntry)
      {% begin %}
        [
          {% for mailer in Mailer.all_subclasses.reject(&.abstract?) %}
            {% mails = mailer.methods.select { |method| method.visibility == :public && !%w[initialize default_from default_reply_to].includes?(method.name.stringify) } %}
            Instrumentation::CatalogEntry.new({{ mailer.name.stringify }}, { "mails" => {{ mails.map(&.name.stringify).uniq.join(", ") }} }),
          {% end %}
        ] of Instrumentation::CatalogEntry
      {% end %}
    end

    private def render?(name : String, data) : String?
      Azu.with_config(@config) { @config.templates.render(name, data) }
    rescue Crinja::TemplateNotFoundError
      nil
    end
  end

  Instrumentation.catalog("mailers") { Mailer.catalog }
end
