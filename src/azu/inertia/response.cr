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
          root = %(<div id="#{HTML.escape(app.inertia.root_id)}" data-page="#{HTML.escape(page)}"></div>)
          response.content_type = "text/html; charset=utf-8"
          response << app.templates.render(app.inertia.root_template, {
            "inertia_root" => Crinja::SafeString.new(root),
            "inertia_page" => page,
          })
        end
      end
    end
  end
end
