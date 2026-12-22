module Azu
  module Inertia
    # An endpoint's answer: a page component and its props.
    struct Response(Props)
      include Azu::Response

      getter component : String
      getter props : Props

      def initialize(@component : String, @props : Props)
      end

      # What the props are, for the OpenAPI document.
      def self.openapi_type : Props.class
        Props
      end

      def render : String
        {component: @component, props: @props}.to_json
      end

      # The markup a first visit mounts on, with the page object where the configured client looks for it.
      # In a script element only `<` needs escaping: it is what could end the element or open a comment.
      def self.root(config : Configuration, page : String) : String
        id = HTML.escape(config.root_id)
        if config.initial_page.script?
          %(<script data-page="#{id}" type="application/json">#{page.gsub("<", "\\u003c")}</script><div id="#{id}"></div>)
        else
          %(<div id="#{id}" data-page="#{HTML.escape(page)}"></div>)
        end
      end

      def write_to(context : HTTP::Server::Context) : Nil
        app = Azu.current_config
        page = Page.build(context, app.inertia, @component, @props)
        response = context.response
        response.headers.add("Vary", HEADER) unless response.headers.includes_word?("Vary", HEADER)

        if Inertia.request?(context.request)
          response.headers[HEADER] = "true"
          response.content_type = "application/json"
          response << page
        else
          root = Response.root(app.inertia, page)
          response.content_type = "text/html; charset=utf-8"
          data = {} of String => String | Crinja::SafeString
          data.merge!(app.inertia.template_data(context))
          data["inertia_root"] = Crinja::SafeString.new(root)
          data["inertia_page"] = page
          response << app.templates.render(app.inertia.root_template, data)
        end
      end
    end
  end
end
