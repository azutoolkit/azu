require "../openapi/document"
require "../openapi/docs_page"
require "../query_store"
require "../instrumentation"
require "./seen"

module Azu
  module Dev
    # What the application is made of, read from what it declares: endpoints with their contracts, access rules and
    # tools, channels, tables with their foreign keys, and the sections optional modules add with
    # `Instrumentation.catalog` (jobs, schedules, runs, mailers, tools). Nothing of the application runs to build it, and
    # no database is asked. The "Catalog" tab shows it, the architecture map is drawn from it (`CatalogMap`), and
    # `<path>/catalog.json` answers it as JSON.
    class Catalog
      include JSON::Serializable

      # One field of a contract, as a person reads it.
      # `rules` are its `validate` rules, as far as JSON Schema has a keyword for them: `minLength 2, maxLength 50`.
      record Field, name : String, type : String, required : Bool, rules : String? = nil do
        include JSON::Serializable
      end

      # One route. `service` is the namespace of its handler (see `Catalog.services`).
      record Endpoint,
        service : String,
        method : String,
        path : String,
        handler : String,
        summary : String?,
        access : String,
        fields : Array(Field),
        response : String?,
        # The MCP tool that calls it.
        tool : String?,
        request_schema : OpenAPI::Map?,
        response_schema : OpenAPI::Map? do
        include JSON::Serializable

        def id : String
          "#{method} #{path}"
        end
      end

      # The version of the document.
      getter v : Int32 = 1
      getter endpoints : Array(Endpoint)
      # WebSocket routes.
      getter channels : Array(Endpoint)
      # Nil when no database integration says what is declared.
      getter tables : Array(DatabaseAdapter::Table)?
      getter sections : Hash(String, Array(Instrumentation::CatalogEntry))
      # The schemas that contracts refer to as `#/components/schemas/<name>`.
      getter schemas : OpenAPI::Map

      # The service of a handler without a namespace.
      TOP = "Application"

      def initialize(config : Configuration = Azu.current_config, adapter : DatabaseAdapter? = QueryStore.instance.adapter)
        @sections = sections_of(config)
        components = OpenAPI::Components.new
        routes = config.router.leaf_routes.reject { |(_, route, _)| route.auto_head? }
        services = Catalog.services(routes.map { |(_, route, _)| route.target.handler_name.as(String) })
        tools = tools_by_route
        all = routes.map do |(path, route, router)|
          requirement = route.effective_requirement((router.mounted_as.try(&.child) || config).auth)
          endpoint(path, route, requirement, services, tools, components)
        end.sort_by! { |found| {found.service, found.path, found.method} }
        @channels, @endpoints = all.partition { |found| found.method == "WS" }
        @tables = adapter.try(&.tables).try(&.sort_by(&.name))
        @schemas = components.schemas
      end

      # The section of each handler: its namespace, without the first part when that is the application's own (every
      # handler but Azu's is under it): `Shop::Users::ShowEndpoint` is `Users`, `Shop::Admin::Users::ShowEndpoint` is
      # `Admin::Users`.
      def self.services(handlers : Array(String)) : Hash(String, String)
        namespaces = handlers.uniq.to_h { |name| {name, name.gsub(/\(.*\)/, "").split("::")[...-1]} }
        own = namespaces.values.reject { |parts| parts.first? == "Azu" }
        root = own.first?.try(&.first?)
        root = nil unless own.all? { |parts| parts.first? == root }
        namespaces.transform_values do |parts|
          parts = parts[1..] if parts.size > 1 && parts.first == root
          parts.empty? ? TOP : parts.join("::")
        end
      end

      private def endpoint(path : String, route : Router::Route, requirement : Access::Requirement?, services : Hash(String, String),
                           tools : Hash(String, String), components : OpenAPI::Components) : Endpoint
        handler = route.target.handler_name
        operation = route.target.openapi_operation
        operation.try { |found| components.merge(found.components) }
        method = route.method.web_socket? ? "WS" : route.method.to_s.upcase
        access = route.public? ? "public" : requirement.try(&.summary.delete('`')) || "none declared"
        Endpoint.new(services[handler], method, path, handler, route.summary, access, Catalog.fields(operation.try(&.request_schema)),
          operation.try(&.response_schema).try { |schema| Catalog.type_name(schema) }, tools["#{method} #{path}"]?,
          operation.try(&.request_schema), operation.try(&.response_schema))
      end

      private def sections_of(config : Configuration) : Hash(String, Array(Instrumentation::CatalogEntry))
        Instrumentation.catalog_sections.transform_values do |entries|
          entries.call(config).sort_by(&.name)
        rescue ex
          Log.debug(exception: ex) { "a section of the catalog could not be read" }
          [] of Instrumentation::CatalogEntry
        end
      end

      private def tools_by_route : Hash(String, String)
        (@sections["tools"]? || [] of Instrumentation::CatalogEntry).each_with_object({} of String => String) do |tool, found|
          tool.links.each { |(section, route)| found[route] = tool.name if section == "endpoints" }
        end
      end

      # The properties of an object schema.
      def self.fields(schema : OpenAPI::Map?) : Array(Field)
        properties = schema.try(&.["properties"]?).as?(OpenAPI::Map) || return [] of Field
        required = schema.try(&.["required"]?).as?(Array) || [] of OpenAPI::Value
        properties.map { |name, type| Field.new(name, type_name(type), required.includes?(name), rules(type)) }
      end

      # An `enum` is left to `type_name`, which shows the values. A field that may be null has its rules in a variant.
      def self.rules(schema : OpenAPI::Value) : String?
        return unless schema.is_a?(OpenAPI::Map)
        found = (OpenAPI::DocsPage::CONSTRAINTS - ["enum"]).compact_map do |keyword|
          schema[keyword]?.try { |value| "#{keyword} #{value.is_a?(String) ? value : OpenAPI.encode(value)}" }
        end
        (schema["anyOf"]? || schema["oneOf"]?).as?(Array).try(&.each { |one| rules(one).try { |text| found << text } })
        found.join(", ") unless found.empty?
      end

      # A schema as one short phrase: `string`, `integer[]`, `User`, `"draft" | "published"`.
      def self.type_name(schema : OpenAPI::Value) : String
        return "any" unless schema.is_a?(OpenAPI::Map)
        if name = schema["$ref"]?.as?(String)
          name.rpartition('/')[2]
        elsif values = schema["enum"]?.as?(Array)
          values.map(&.to_json).join(" | ")
        elsif any = (schema["anyOf"]? || schema["oneOf"]?).as?(Array)
          any.map { |one| type_name(one) }.join(" | ")
        else
          plain_name(schema)
        end
      end

      private def self.plain_name(schema : OpenAPI::Map) : String
        type = schema["type"]?
        type = type.join(" | ") if type.is_a?(Array)
        case type
        when "array" then "#{type_name(schema["items"]?)}[]"
        when String  then schema["format"]?.as?(String).try { |format| "#{type} (#{format})" } || type
        else              "any"
        end
      end
    end
  end
end
