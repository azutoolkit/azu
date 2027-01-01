require "./catalog"

module Azu
  module Dev
    # What the REST client starts a request to a route with: values made from its contract, and who may call it.
    struct Example
      include JSON::Serializable

      # One way to send it. *body* is JSON text, empty when the fields go in the query.
      record Variant, name : String, params : Hash(String, String), query : String, body : String do
        include JSON::Serializable
      end

      UUID = "6f1c2b9e-8f0a-4c57-9d3e-2a7b5c8d1e4f"

      # Values for a string by what its name says, when the contract says no more than that it is one.
      BY_NAME = {
        /email/ => "ada@example.com", /(url|link|website)$/ => "https://example.com", /phone/ => "+15550100", /password|secret/ => "correct horse battery",
        /(first_?|given_?)name/ => "Ada", /(last_?|family_?|sur)name/ => "Lovelace", /name$/ => "Ada Lovelace", /title|subject/ => "A first title",
        /body|text|content|message|description|comment/ => "A few words.", /slug/ => "a-first-title", /currency/ => "USD", /country/ => "US", /locale|language/ => "en",
        /color|colour/ => "#3366ff", /_at$|date/ => "2030-01-15T09:30:00Z", /uuid/ => UUID,
      }

      getter roles : Array(String)
      getter scopes : Array(String)
      getter? mfa : Bool
      # The access rule in words.
      getter access : String
      getter variants : Array(Variant)

      # Nil when the app has no such route.
      def self.for(method : String, path : String, config : Configuration = Azu.current_config) : self?
        catalog = Catalog.new(config)
        endpoint = catalog.endpoints.find { |found| found.method == method && found.path == path } || return
        config.router.leaf_routes.each do |(route_path, route, router)|
          next unless route_path == path && route.method.to_s.upcase == method
          requirement = route.effective_requirement((router.mounted_as.try(&.child) || config).auth) unless route.public?
          return new(endpoint, catalog.schemas, requirement)
        end
      end

      def initialize(endpoint : Catalog::Endpoint, schemas : OpenAPI::Map, requirement : Access::Requirement? = nil)
        @roles = requirement.try(&.role_groups.map(&.first).uniq!) || [] of String
        @scopes = requirement.try { |rule| (rule.all_permissions + rule.any_permission_groups.map(&.first)).uniq! } || [] of String
        @mfa = requirement.try(&.mfa_requirement?) || false
        @access = endpoint.access
        @variants = [] of Variant
        maker = Maker.new(schemas)
        all = maker.object(endpoint.request_schema)
        required = endpoint.fields.select(&.required).map(&.name)
        in_path = endpoint.path.scan(/\/[:*](\w+)/).map(&.[1])
        params = in_path.to_h { |name| {name, all[name]?.try { |value| Example.plain(value) } || maker.param(name)} }
        fields = all.reject(in_path)
        add("All fields", endpoint, params, fields)
        return if fields.empty?
        needed = fields.select { |name, _| required.includes?(name) }
        add("Required fields only", endpoint, params, needed) if needed.size < fields.size
        add("Without the required fields", endpoint, params, fields.reject { |name, _| required.includes?(name) }) unless needed.empty?
      end

      private def add(name : String, endpoint : Catalog::Endpoint, params : Hash(String, String), fields : Hash(String, JSON::Any)) : Nil
        if %w[GET HEAD DELETE OPTIONS].includes?(endpoint.method)
          query = fields.map { |field, value| "#{field}=#{Example.plain(value)}" }.join('\n')
          @variants << Variant.new(name, params, query, "")
        else
          @variants << Variant.new(name, params, "", endpoint.request_schema ? fields.to_pretty_json : "")
        end
      end

      # A value as it is written in an address.
      def self.plain(value : JSON::Any) : String
        value.as_s? || value.to_json
      end

      # Makes a value a schema accepts, as far as its keywords say; a `pattern` is not read.
      private struct Maker
        DEPTH = 5

        def initialize(@schemas : OpenAPI::Map)
        end

        def object(schema : OpenAPI::Value, depth : Int32 = 0) : Hash(String, JSON::Any)
          properties = resolved(schema).try(&.["properties"]?).as?(OpenAPI::Map) || return {} of String => JSON::Any
          properties.map { |name, type| {name, value(name, type, depth + 1)} }.to_h
        end

        def param(name : String) : String
          by_name(name.downcase) || "1"
        end

        private def value(name : String, type : OpenAPI::Value, depth : Int32) : JSON::Any
          schema = resolved(type)
          return JSON::Any.new(nil) if schema.nil? || depth > DEPTH
          %w[example default const].each { |keyword| schema[keyword]?.try { |given| return json(given) } }
          schema["enum"]?.as?(Array).try(&.first?).try { |first| return json(first) }
          (schema["anyOf"]? || schema["oneOf"]?).as?(Array).try do |variants|
            found = variants.find { |one| resolved(one).try(&.["type"]?) != "null" }
            return value(name, found, depth) if found
          end
          typed(name, schema, depth)
        end

        private def typed(name : String, schema : OpenAPI::Map, depth : Int32) : JSON::Any
          case type_of(schema)
          when "object"  then JSON::Any.new(object(schema, depth))
          when "array"   then JSON::Any.new(Array.new(Math.max(1, number(schema, "minItems").try(&.to_i) || 1).clamp(1, 5)) { value(name.rchop('s'), schema["items"]?, depth + 1) })
          when "integer" then JSON::Any.new(bounded(schema).ceil.to_i64)
          when "number"  then JSON::Any.new(bounded(schema))
          when "boolean" then JSON::Any.new(true)
          when "string"  then JSON::Any.new(string(name.downcase, schema))
          else                JSON::Any.new(nil)
          end
        end

        private def type_of(schema : OpenAPI::Map) : String?
          type = schema["type"]?
          return type.find(&.!=("null")).as?(String) if type.is_a?(Array)
          type.as?(String) || ("object" if schema["properties"]?)
        end

        private def bounded(schema : OpenAPI::Map) : Float64
          low = number(schema, "minimum") || number(schema, "exclusiveMinimum").try(&.+(1))
          high = number(schema, "maximum") || number(schema, "exclusiveMaximum").try(&.-(1))
          return low if low
          high ? Math.min(high, 1.0) : 1.0
        end

        private def string(name : String, schema : OpenAPI::Map) : String
          by_format(schema["format"]?).try { |text| return text }
          text = by_name(name) || "example"
          least, most = number(schema, "minLength").try(&.to_i) || 0, number(schema, "maxLength").try(&.to_i)
          text = text.ljust(least, 'x') if least <= 10_000
          most ? text[0, Math.max(most, 0)] : text
        end

        private def by_format(format : OpenAPI::Value) : String?
          case format
          when "email"          then "ada@example.com"
          when "uuid"           then UUID
          when "date"           then "2030-01-15"
          when "date-time"      then "2030-01-15T09:30:00Z"
          when "uri"            then "https://example.com"
          when "binary", "byte" then ""
          end
        end

        private def by_name(name : String) : String?
          BY_NAME.each { |pattern, text| return text if name.matches?(pattern) }
        end

        private def number(schema : OpenAPI::Map, keyword : String) : Float64?
          schema[keyword]?.as?(Number).try(&.to_f)
        end

        private def resolved(schema : OpenAPI::Value) : OpenAPI::Map?
          map = schema.as?(OpenAPI::Map) || return
          return map unless name = map["$ref"]?.as?(String)
          @schemas[name.rpartition('/')[2]]?.as?(OpenAPI::Map)
        end

        private def json(value : OpenAPI::Value) : JSON::Any
          JSON.parse(OpenAPI.encode(value))
        end
      end
    end
  end
end
