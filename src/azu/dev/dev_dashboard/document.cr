module Azu
  module Components
    module Dashboard
      # A page of its own beside the dashboard, which its script also shows in a drawer: the content of `main`, without the
      # link back. For a class with `Markup` and `Widgets`.
      module Document
        abstract def path : String

        # *back* is the tab the link leads to, and what it says; *classes* names the content for the script.
        private def document(name : String, classes : String, back : {String, String}, &block : ->) : String
          @view = IO::Memory.new
          raw "<!DOCTYPE html>"
          html lang: "en" do
            head do
              meta charset: "utf-8"
              meta name: "viewport", content: "width=device-width, initial-scale=1"
              meta name: "color-scheme", content: "dark light"
              title name
              link rel: "icon", href: "data:,"
              style { raw DevDashboardComponent::STYLES }
            end
            body class: "azd" do
              script { raw DevDashboardComponent::THEME_BOOT }
              raw DevDashboardComponent::ICONS
              header class: "azd-top" do
                a href: "#{path}##{back[0]}", class: "azd-brand" do
                  icon "gem"
                  text "Azu"
                  span "Dev", class: "azd-brand-tag"
                end
              end
              main class: "azd-main #{classes}" do
                a back[1], href: "#{path}##{back[0]}", class: "azd-link azd-page-back"
                block.call
              end
            end
          end
          @view.to_s
        end
      end
    end
  end
end
