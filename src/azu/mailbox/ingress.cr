# Receives mail over HTTP, from a mail server of your own or from a provider: `require "azu/mailbox/ingress"`.
# docs/how-to/mail/receive-mail.md says how to set up each.
require "./cql"
require "../cloud/amazon"
require "./ingress/replays"
require "./ingress/topic"
require "./ingress/configuration"
require "./ingress/server"
require "./ingress/relay"
require "./ingress/postmark"
require "./ingress/sendgrid"
require "./ingress/mailgun"
require "./ingress/ses"

module Azu
  module Mailbox
    Log = ::Log.for("azu.mailbox")

    # The app that takes mail: mount it once, where its addresses shall start.
    #
    # ```
    # Azu::App.default.routes { mount Azu::Mailbox.app, at: "/inbound" }
    # ```
    #
    # It has `/relay`, `/postmark`, `/sendgrid`, `/mailgun/mime` and `/ses`. Each answers 404 until its secret is set. *host* is the
    # app the mail is for.
    def self.app(host : Azu::Configuration = Azu.current_config) : App
      host.mailbox.ingress ||= App.new.tap do |app|
        app.config.mailbox = host.mailbox
        app.config.env = host.env
        {% if Azu.has_constant?("Storage") %}
          app.config.storage = host.storage
        {% end %}
        app.routes do
          INGRESSES.each { |path, handler| post path, handler, public: true }
        end
        # No browser sends these, and each proves itself in its own way
        Handler::CSRF.exempt do |path|
          !app.router.mounted_as.nil? && INGRESSES.any? { |name, _| path == app.router.mount_prefix + name }
        end
      end
    end
  end
end
