require "json"
require "../structured"

module Azu
  module Contract
    # Cases for a request contract, read from its `validate` rules: the values at the edge of each rule, a value
    # just past it, and random fills, all from one seed. Each case is labelled by what the contract itself says
    # about it (`Structured.parse`), so the label never disagrees with the rules.
    #
    # ```
    # Azu::Contract.properties(SignUpRequest, seed: 42).each do |c|
    #   c.valid? # what SignUpRequest's rules say about c.params
    # end
    # ```
    #
    # The values come from the contract's JSON Schema (`Structured.schema_map`): strings at `minLength`/`maxLength`
    # and one past, numbers at their bounds and one past, every `enum` member and one that is not, booleans, empty and
    # one-item arrays of those, a required field left out. A field of another type keeps its one sample. A `match:`
    # pattern is not generated from: cases that break it are labelled invalid.
    module Properties
      # One case: the JSON object sent, and whether the contract accepts it (with its problems when not).
      record Case, params : Hash(String, JSON::Any), valid : Bool, problems : Array(String) do
        def json : String
          params.to_json
        end

        def valid? : Bool
          valid
        end
      end

      # A value that stands for "leave the field out".
      private OMIT = JSON::Any.new("\u{0}azu-omit")

      # Up to `count` distinct cases for `type`: every edge value of every field first, then random fills.
      def self.cases(type : T.class, seed : Int = Random.new_seed, count : Int32 = 100) : Array(Case) forall T
        schema = JSON.parse(Structured.schema(type))
        fields = fields(schema)
        random = Random.new(seed)
        objects = [] of Hash(String, JSON::Any)
        typical = fields.to_h { |name, field| {name, field.typical} }
        objects << typical
        fields.each do |name, field|
          field.edges.each { |value| objects << typical.merge({name => value}) }
        end
        attempts = 0
        while objects.size < count * 2 && attempts < count * 10
          attempts += 1
          objects << fields.to_h { |name, field| {name, field.pick(random)} }
        end
        seen = Set(String).new
        objects.compact_map do |object|
          params = object.reject { |_, value| value == OMIT }
          next unless seen.add?(params.to_json)
          result = Structured.parse(type, params.to_json)
          Case.new(params, result.ok?, result.problems.map { |problem| line(problem) })
        end.first(count)
      end

      private def self.line(problem : Structured::Problem) : String
        message = problem.message.lines.first? || problem.message
        problem.field.empty? ? message : "#{problem.field}: #{message}"
      end

      # What can be generated for one field.
      private record Field, typical : JSON::Any, edges : Array(JSON::Any) do
        def pick(random : Random) : JSON::Any
          choices = edges + [typical]
          choices[random.rand(choices.size)]
        end
      end

      private def self.fields(schema : JSON::Any) : Hash(String, Field)
        properties = schema["properties"]?.try(&.as_h) || {} of String => JSON::Any
        properties.to_h do |name, property|
          field = field(property)
          # Each field is also left out once: a required one is then missing, an optional one takes its default.
          {name, Field.new(field.typical, (field.edges + [OMIT]).uniq)}
        end
      end

      private def self.field(property : JSON::Any) : Field
        if members = property["enum"]?.try(&.as_a?)
          return Field.new(members.first, members + [stranger(members)])
        end
        if constant = property["const"]?
          return Field.new(constant, [constant, stranger([constant])])
        end
        case property["type"]?.try(&.as_s?)
        when "string"  then string(property)
        when "integer" then number(property, integer: true)
        when "number"  then number(property, integer: false)
        when "boolean" then Field.new(JSON::Any.new(true), [JSON::Any.new(true), JSON::Any.new(false)])
        when "array"   then array(property)
        else                Field.new(JSON::Any.new(nil), [] of JSON::Any)
        end
      end

      private def self.string(property : JSON::Any) : Field
        min = property["minLength"]?.try(&.as_i64?) || 0_i64
        max = property["maxLength"]?.try(&.as_i64?)
        lengths = [min, min - 1, min + 1]
        lengths.concat([max, max + 1, max - 1]) if max
        lengths << 0_i64 << 1_i64
        typical = max ? (min + max) // 2 : Math.max(min, 3_i64)
        edges = lengths.select { |length| length >= 0 && length <= 10_000 }.uniq!.map { |length| text(length) }
        Field.new(text(typical), edges)
      end

      private def self.text(length : Int64) : JSON::Any
        JSON::Any.new("a" * length)
      end

      private def self.number(property : JSON::Any, integer : Bool) : Field
        step = integer ? 1.0 : 0.5
        values = [0.0, -step, step]
        property["minimum"]?.try { |bound| values.concat([bound.as_f, bound.as_f - step]) }
        property["maximum"]?.try { |bound| values.concat([bound.as_f, bound.as_f + step]) }
        property["exclusiveMinimum"]?.try { |bound| values.concat([bound.as_f, bound.as_f + step]) }
        property["exclusiveMaximum"]?.try { |bound| values.concat([bound.as_f, bound.as_f - step]) }
        low = property["minimum"]?.try(&.as_f) || property["exclusiveMinimum"]?.try { |bound| bound.as_f + step }
        high = property["maximum"]?.try(&.as_f) || property["exclusiveMaximum"]?.try { |bound| bound.as_f - step }
        middle = if low && high
                   ((low + high) / 2).floor
                 else
                   low || high || 1.0
                 end
        edges = values.uniq.map { |value| number(value, integer) }
        Field.new(number(middle, integer), edges)
      end

      private def self.number(value : Float64, integer : Bool) : JSON::Any
        integer ? JSON::Any.new(value.to_i64) : JSON::Any.new(value)
      end

      private def self.array(property : JSON::Any) : Field
        item = property["items"]?.try { |items| field(items) }
        one = item ? [item.typical] : [] of JSON::Any
        empty = JSON::Any.new([] of JSON::Any)
        Field.new(empty, [empty, JSON::Any.new(one)])
      end

      # A value of the members' type that is none of them.
      private def self.stranger(members : Array(JSON::Any)) : JSON::Any
        case members.first?.try(&.raw)
        when String         then JSON::Any.new(members.map(&.as_s).join("-") + "-other")
        when Int64, Float64 then JSON::Any.new(members.max_of(&.as_f).to_i64 + 1)
        when Bool           then JSON::Any.new(!members.first.as_bool)
        else                     JSON::Any.new("other")
        end
      end
    end

    # `Properties.cases`.
    def self.properties(type : T.class, seed : Int = Random.new_seed, count : Int32 = 100) : Array(Properties::Case) forall T
      Properties.cases(type, seed, count)
    end
  end
end
