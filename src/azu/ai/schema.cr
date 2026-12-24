module Azu
  module AI
    # A contract's JSON Schema in the form providers hold an answer to. They refuse open objects, optional fields and
    # most rules, so:
    #
    # * every object is closed and all its fields are required; a field that may be left out may be `null` instead,
    #   which reads as `nil` or as the field's default;
    # * a rule they do not know (a range, a length, a pattern) becomes a sentence in the field's description. It is
    #   still checked when the answer is read;
    # * what cannot be expressed raises `UnsupportedSchema`, naming the field: a `Hash`, a type that contains itself, or
    #   a field of any type. It would come back empty or be refused at the first call.
    module Schema
      KEPT    = %w[type enum const description]
      FORMATS = %w[date-time time date duration email hostname ipv4 ipv6 uuid]
      # Formats that say how large a number is, which is no rule for the model.
      SIZES = %w[int32 int64 float double]
      RULES = {
        "minimum" => "at least %s", "exclusiveMinimum" => "more than %s",
        "maximum" => "at most %s", "exclusiveMaximum" => "less than %s",
        "minLength" => "at least %s characters", "maxLength" => "at most %s characters",
        "minItems" => "at least %s items", "maxItems" => "at most %s items",
        "pattern" => "matches the pattern %s", "format" => "in the format %s",
      }

      def self.strict(type : T.class) : OpenAPI::Map forall T
        convert(Structured.schema_map(T), T.name)
      end

      # A name a provider accepts for the contract.
      def self.name(type : T.class) : String forall T
        T.name.gsub(/[^a-zA-Z0-9]+/, "_").strip('_')[0, 64]
      end

      # :nodoc:
      def self.convert(schema : OpenAPI::Map, name : String) : OpenAPI::Map
        defs = schema["$defs"]?.as?(OpenAPI::Map) || OpenAPI::Map.new
        defs.each_key { |key| refuse_recursion(key, defs, [] of String) }
        result = node(schema, name)
        unless defs.empty?
          result["$defs"] = defs.each_with_object(OpenAPI::Map.new) { |(key, value), copy| copy[key] = node(value.as(OpenAPI::Map), key) }
        end
        result
      end

      private def self.node(schema : OpenAPI::Map, path : String) : OpenAPI::Map
        result = OpenAPI::Map.new
        KEPT.each { |keyword| result[keyword] = schema[keyword] if schema.has_key?(keyword) }
        shape(schema, result, path)
        describe(schema, result)
        # A reference stands alone: a provider refuses other keywords beside it.
        if (ref = schema["$ref"]?) && result.empty?
          return OpenAPI::Map{"$ref" => ref}
        elsif ref
          result["anyOf"] = [OpenAPI::Map{"$ref" => ref}] of OpenAPI::Value
        end
        result
      end

      private def self.shape(schema : OpenAPI::Map, result : OpenAPI::Map, path : String) : Nil
        if members = schema["anyOf"]?.as?(Array(OpenAPI::Value))
          result["anyOf"] = members.map { |member| node(member.as(OpenAPI::Map), path).as(OpenAPI::Value) }
        elsif schema["type"]? == "object"
          object(schema, result, path)
        elsif schema["type"]? == "array"
          items = schema["items"]?.as?(OpenAPI::Map) || refuse(path, "a list of anything")
          result["items"] = node(items, "#{path}[]")
        elsif !%w[type enum const $ref].any? { |keyword| schema.has_key?(keyword) }
          refuse(path, "a value of any type")
        end
      end

      private def self.object(schema : OpenAPI::Map, result : OpenAPI::Map, path : String) : Nil
        properties = schema["properties"]?.as?(OpenAPI::Map)
        refuse(path, "a Hash, whose keys are not known") if properties.nil? || schema.has_key?("additionalProperties")
        required = schema["required"]?.as?(Array(OpenAPI::Value)) || [] of OpenAPI::Value
        result["properties"] = properties.each_with_object(OpenAPI::Map.new) do |(key, value), copy|
          field = node(value.as(OpenAPI::Map), "#{path}.#{key}")
          copy[key] = required.includes?(key) ? field : nullable(field)
        end
        result["required"] = properties.keys.map(&.as(OpenAPI::Value))
        result["additionalProperties"] = false
      end

      private def self.nullable(field : OpenAPI::Map) : OpenAPI::Map
        null = OpenAPI::Map{"type" => "null"}
        result = OpenAPI::Map{"anyOf" => [field, null] of OpenAPI::Value}
        if description = field.delete("description")
          result["description"] = description
        end
        result
      end

      private def self.describe(schema : OpenAPI::Map, result : OpenAPI::Map) : Nil
        rules = RULES.compact_map { |keyword, words| rule(keyword, words, schema, result) }
        if forbidden = schema["not"]?.as?(OpenAPI::Map).try(&.["enum"]?)
          rules << "none of #{OpenAPI.encode(forbidden)}"
        end
        return if rules.empty?
        sentence = "Must be: #{rules.join(", ")}."
        result["description"] = (text = schema["description"]?) ? "#{text}. #{sentence}" : sentence
      end

      private def self.rule(keyword : String, words : String, schema : OpenAPI::Map, result : OpenAPI::Map) : String?
        return unless value = schema[keyword]?
        if keyword == "format"
          return if SIZES.includes?(value)
          if FORMATS.includes?(value)
            result["format"] = value
            return
          end
        end
        return if value == 0 && keyword.starts_with?("min") && keyword != "minimum"
        return "not empty" if value == 1 && keyword.in?("minLength", "minItems")
        words % value
      end

      private def self.refuse_recursion(name : String, defs : OpenAPI::Map, above : Array(String)) : Nil
        raise UnsupportedSchema.new("#{name} contains itself, which a model's answer cannot be held to") if above.includes?(name)
        return unless schema = defs[name]?
        references(schema) { |reference| refuse_recursion(reference, defs, above + [name]) }
      end

      private def self.references(value : OpenAPI::Value, &block : String ->) : Nil
        case value
        when Hash
          value["$ref"]?.as?(String).try { |ref| block.call(ref.lchop("#/$defs/")) }
          value.each_value { |child| references(child, &block) }
        when Array
          value.each { |child| references(child, &block) }
        end
      end

      private def self.refuse(path : String, what : String) : NoReturn
        raise UnsupportedSchema.new("#{path} is #{what}, which a model's answer cannot be held to")
      end
    end
  end
end
