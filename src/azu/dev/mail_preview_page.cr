require "../markup"
require "../ui/widgets"
require "../exception_page/page"
require "../instrumentation"

module Azu
  module Dev
    # One mail preview as a page of the dev dashboard: its headers, its files, and its HTML or text body. The HTML is a
    # document of its own in a sandboxed frame, since it is the application's markup and not the dashboard's.
    class MailPreviewPage
      include Markup
      include Components::Dashboard::Widgets

      alias Status = Components::Dashboard::Status

      # For the HTML body, framed or opened by itself: no script, form or access to the dashboard's origin.
      BODY_POLICY = "sandbox; default-src 'none'; img-src * data:; style-src * 'unsafe-inline'; font-src * data:"

      STYLES = <<-CSS
        .azx .azx-main { display: flex; }
        .azx .azx-main > .azd-card { width: 100%; }
        .azd .azd-btn[aria-current] { border-color: currentColor; font-weight: 600; }
        .azd-mail-body { display: block; width: 100%; height: 70vh; margin-top: 12px; border: 0; background: #fff; }
        CSS

      # The address of a preview, for links and for `azu dev`.
      def self.path(dashboard : String, name : String, part : String? = nil) : String
        query = URI::Params{"name" => name}
        query["part"] = part if part
        "#{dashboard}/mail/preview?#{query}"
      end

      def initialize(@dashboard : String, @name : String, @content : Instrumentation::MailPreviewContent, @text : Bool)
      end

      def render : String
        @view = IO::Memory.new
        raw "<!DOCTYPE html>"
        html lang: "en" do
          head do
            meta charset: "utf-8"
            meta name: "viewport", content: "width=device-width, initial-scale=1"
            meta name: "color-scheme", content: "dark light"
            title "#{@name} · Azu"
            link rel: "icon", href: "data:,"
            style { raw ExceptionPage::STYLES; raw ExceptionPage::PAGE_STYLES; raw STYLES }
          end
          body class: "azd azx" do
            script { raw ExceptionPage::THEME_BOOT }
            raw ExceptionPage::ICONS
            render_top
            main class: "azx-main" do
              h1 @name
              render_headers
              render_body
            end
          end
        end
        @view.to_s
      end

      private def render_top : Nil
        header class: "azd-top" do
          a href: "#{@dashboard}##{tab}", class: "azd-brand" do
            icon "gem"
            text "Azu"
            span "Dev", class: "azd-brand-tag"
          end
        end
      end

      private def render_headers : Nil
        card "Message", "mail" do
          @content.problem.try { |problem| render_problem(problem) }
          data_table "Headers", ["Header", "Value"] do
            @content.headers.each do |name, value|
              tr do
                td name, class: "azd-mono"
                td value, class: "azd-wrap"
              end
            end
            @content.attachments.each do |filename, type, size|
              tr do
                td "File", class: "azd-mono"
                td "#{filename} (#{type}, #{size.humanize_bytes})", class: "azd-wrap"
              end
            end
          end
        end
      end

      private def render_body : Nil
        card "Body", "mail" do
          nav aria_label: "Body format", class: "azd-actions" do
            render_format("HTML", "html", !@text) if @content.html
            render_format("Text", "text", @text) if @content.text
          end
          if @text
            div(class: "azd-code") { pre @content.text.to_s }
          else
            iframe src: address("body"), title: "HTML body of #{@name}", sandbox: "", class: "azd-mail-body"
          end
        end
      end

      private def render_format(label : String, part : String, current : Bool) : Nil
        current ? a(label, href: address(part), class: "azd-btn", aria_current: "page") : a(label, href: address(part), class: "azd-btn")
      end

      # The dashboard's tab this page belongs to.
      private def tab : String
        "mail"
      end

      private def address(part : String) : String
        MailPreviewPage.path(@dashboard, @name, part)
      end

      private def render_problem(problem : String) : Nil
        paragraph { badge Status::Bad, "cannot be sent"; text " #{problem}" }
      end
    end
  end
end
