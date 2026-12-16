# `require "azu/inertia/testing"` in specs: `response.inertia` reads the page an endpoint answered with.
require "./inertia"
require "../testing/testing"
require "xml"

module Azu
  module Inertia
    # What a spec sends to be answered as the Inertia client is.
    def self.headers(version : String = Inertia.config.version) : HTTP::Headers
      HTTP::Headers{HEADER => "true", "X-Inertia-Version" => version, "X-Requested-With" => "XMLHttpRequest"}
    end

    struct TestPage
      include JSON::Serializable

      getter component : String
      getter props : JSON::Any
      getter url : String
      getter version : String
    end
  end

  module Testing
    struct Response
      # The Inertia page in this response: the JSON body of a client visit, or what a first visit carries
      # (the JSON script element, or the root element's `data-page`).
      def inertia : Inertia::TestPage
        return Inertia::TestPage.from_json(body) if headers[Inertia::HEADER]? == "true"
        document = XML.parse_html(body)
        if script = document.xpath_node("//script[@data-page][@type='application/json']")
          return Inertia::TestPage.from_json(script.content)
        end
        node = document.xpath_node("//*[@data-page]") || raise "The response is not an Inertia page (status #{status_code})"
        Inertia::TestPage.from_json(node["data-page"])
      end
    end
  end
end
