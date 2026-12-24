require "json"

module Azu
  # JSON from outside the app (a model's structured output, a webhook, a tool result) read into a request
  # contract and checked by the same `validate` rules a request would be. Nothing is trusted until it passes:
  #
  # ```
  # struct Triage
  #   include Azu::Request
  #
  #   getter severity : Int32
  #   getter summary : String
  #
  #   validate severity, gte: 1, lte: 4
  #   validate summary, presence: true, size: 1..280
  # end
  #
  # result = Azu::Structured.parse(Triage, model_output)
  # if triage = result.value
  #   # typed and valid
  # else
  #   result.problems # => [Problem(field: "severity", message: "...")], what to send back to the model
  # end
  # ```
  #
  # `Structured.schema(Triage)` is the JSON Schema of the contract, with its rules as keywords, to give a model as
  # the format of its answer.
  module Structured
    # What was wrong with the input: the field (empty when the whole document is at fault) and why.
    record Problem, field : String, message : String do
      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "field", field
          json.field "message", message
        end
      end
    end

    # The outcome of `Structured.parse`: the value when the input was valid, the problems otherwise.
    struct Result(T)
      getter problems : Array(Problem)

      def initialize(@value : T?, @problems : Array(Problem))
      end

      # The parsed value, or `nil` when the input did not parse or broke a rule.
      def value : T?
        @value if @problems.empty?
      end

      # The parsed value; raises `Structured::Invalid` with the problems otherwise.
      def value! : T
        value || raise Invalid.new(@problems)
      end

      def ok? : Bool
        @problems.empty? && !@value.nil?
      end
    end

    # Raised by `Result#value!` when the input was not valid.
    class Invalid < Exception
      getter problems : Array(Problem)

      def initialize(@problems : Array(Problem))
        super(@problems.map { |problem| problem.field.empty? ? problem.message : "#{problem.field}: #{problem.message}" }.join("; "))
      end
    end

    # Parses `json` into `type` (an `Azu::Request`) and checks its `validate` rules.
    def self.parse(type : T.class, json : String) : Result(T) forall T
      value = T.from_json(json)
      problems = value.errors.map { |error| Problem.new(error.field.to_s, error.message) }
      Result(T).new(value, problems)
    rescue ex : JSON::SerializableError
      Result(T).new(nil, [Problem.new(ex.attribute || "", ex.message || "The value does not match the contract")])
    rescue ex : JSON::ParseException
      Result(T).new(nil, [Problem.new("", "Not valid JSON: #{ex.message}")])
    rescue ex : Time::Format::Error | ArgumentError
      # A `Time` or `UUID` that does not parse raises its own error, which names no field.
      Result(T).new(nil, [Problem.new("", "A value does not match the contract: #{ex.message}")])
    end

    # The JSON Schema (2020-12) of `type`, self-contained (`$defs`), as JSON.
    def self.schema(type : T.class) : String forall T
      OpenAPI.encode(schema_map(type))
    end

    # The JSON Schema of `type` as a map, for embedding in a larger document.
    def self.schema_map(type : T.class) : OpenAPI::Map forall T
      components = OpenAPI::Components.new
      OpenAPI.standalone(OpenAPI::Schema.object(T, components), components)
    end
  end
end
