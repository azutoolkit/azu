require "./value"
require "./components"

module Azu::OpenAPI
  # Where a component reference points inside an OpenAPI document.
  COMPONENT_REF = "#/components/schemas/"

  # `schema` as one self-contained JSON Schema (2020-12): the components it refers to move into `$defs` and every
  # `$ref` points there, so it can leave the OpenAPI document (an MCP tool's `inputSchema`, a model's
  # structured-output format). A schema that is only a reference becomes the schema it refers to.
  def self.standalone(schema : Map, components : Components) : Map
    root = schema
    if (ref = schema["$ref"]?.as?(String)) && ref.starts_with?(COMPONENT_REF)
      root = components.schemas[ref.lchop(COMPONENT_REF)]?.try(&.as?(Map)) || schema
    end
    result = relocate(root).as(Map)
    defs = Map.new
    collect_defs(root, components, defs)
    result["$defs"] = defs unless defs.empty?
    result
  end

  # The names of the components `value` refers to, directly or through other components, each with its schema.
  private def self.collect_defs(value : Value, components : Components, defs : Map) : Nil
    case value
    when Hash
      if (ref = value["$ref"]?.as?(String)) && ref.starts_with?(COMPONENT_REF)
        name = ref.lchop(COMPONENT_REF)
        if !defs.has_key?(name) && (target = components.schemas[name]?)
          defs[name] = Map.new # taken first, so a type that refers to itself terminates
          defs[name] = relocate(target)
          collect_defs(target, components, defs)
        end
      end
      value.each_value { |child| collect_defs(child, components, defs) }
    when Array
      value.each { |child| collect_defs(child, components, defs) }
    end
  end

  # A copy of `value` with every component reference pointing into `$defs`.
  private def self.relocate(value : Value) : Value
    case value
    when Hash
      value.each_with_object(Map.new) do |(key, child), copy|
        copy[key] = if key == "$ref" && child.is_a?(String) && child.starts_with?(COMPONENT_REF)
                      "#/$defs/#{child.lchop(COMPONENT_REF)}"
                    else
                      relocate(child)
                    end
      end
    when Array
      value.each_with_object([] of Value) { |child, copy| copy << relocate(child) }
    else
      value
    end
  end
end
