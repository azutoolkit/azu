require "mime"
require "uri/params/serializable"

module Azu
  # Every HTTP request message has a specific form:
  #
  # ```text
  # POST /path HTTP/1.1
  # Host: example.com
  #
  # foo=bar&baz=bat
  # ```
  #
  # A HTTP message is either a request from a client to a server or a response from a server to a client
  # The `Azu::Request` represents a client request and it provides additional helper methods to access different
  # parts of the HTTP Request extending the Crystal `HTTP::Request` standard library class.
  # These methods are define in the `Helpers` class.
  #
  # Azu Request are design by contract in order to enforce correctness. What this means is that requests
  # are strictly typed and can have pre-conditions. With this concept Azu::Request provides a consice way
  # to type safe and validate requests objects.
  #
  # Azu Requests benefits:
  #
  # * Self documented request objects.
  # * Type safe requests and parameters
  # * Enables Focused and effective testing.
  # * Json body requests render object instances.
  #
  # Azu Requests contracts is provided by tight integration with Crystal's built-in URI::Params::Serializable
  # and the [Schema](https://github.com/eliasjpr/schema) shard for validation
  #
  # ### Example Use:
  #
  # ```
  # class UserRequest
  #   include Azu::Request
  #
  #   @name : String
  #   validate name, presence: true, message: "Name param must be present!"
  # end
  # ```
  #
  # ### Initializers
  #
  # ```
  # UserRequest.from_json(payload: String)
  # UserRequest.from_www_form(params: String)
  # UserRequest.new(name: "value")
  # ```
  #
  # ### Available Methods
  #
  # ```
  # getters       - For each of the params
  # valid?        - Bool
  # validate!     - True or Raise Error
  # errors        - Errors(T, S)
  # rules         - Rules(T, S)
  # to_www_form   - Outputs URL-encoded form
  # to_json       - Outputs JSON
  # to_yaml       - Outputs YAML
  # ```
  module Request
    macro included
      include JSON::Serializable
      include URI::Params::Serializable

      # A subclass that includes `Azu::Request` once more has all of this from its parent.
      {% unless @type.has_constant?("SCHEMA_VALIDATIONS") %}
        include Schema::Validation
        include ::Azu::RequestValidation

        # Goes through a method that every subclass has its own version of, so an `errors` that a contract writes
        # itself (with `previous_def` or `super`) still sees the rules of its subclasses.
        def errors
          __azu_rule_errors
        end

        # :nodoc:
        def __azu_rule_errors(replaced = Tuple.new) : Array(Schema::Error)
          Validator.validate(self, replaced)
        end

        macro inherited
          inherit_validation
        end
      {% end %}

      def error_messages
        errors.map(&.message)
      end

      # Compatibility method for existing endpoints that use from_query
      def self.from_query(query_string : String)
        from_www_form(query_string)
      end
    end
  end

  # :nodoc:
  #
  # The rules of a contract. `Schema::Validation` gives only the type that includes it the constants that hold them,
  # and a subclass would write its own into its parent's. Here every subclass has constants of its own: it is checked
  # against the rules of its parent, except those of the fields it validates itself, and then against its own.
  module RequestValidation
    DECLARED = {} of Nil => Nil

    # Refuses a second `validate` for a field in the same type.
    macro validate(attribute, **options)
      {% declared = ::Azu::RequestValidation::DECLARED[@type] || [] of Nil %}
      {% if declared.includes?(attribute.id.stringify) %}
        {% raise "#{attribute.id} already has validation rules; put them in one validate call" %}
      {% end %}
      {% ::Azu::RequestValidation::DECLARED[@type] = declared + [attribute.id.stringify] %}
      {% SCHEMA_VALIDATIONS[attribute] = options %}
    end

    macro inherit_validation
      SCHEMA_VALIDATORS  = [] of Nil
      SCHEMA_VALIDATIONS = {} of Nil => Nil

      macro finished
        create_validator({{ @type }})

        \{% names = SCHEMA_VALIDATIONS.keys.map(&.id.symbolize) %}
        # :nodoc:
        def __azu_rule_errors(replaced = Tuple.new) : Array(Schema::Error)
          super(\{% if names.empty? %}replaced\{% else %}replaced + { \{{ names.splat }} }\{% end %}) + Validator.validate(self, replaced)
        end
      end
    end

    # The validator of the rules one type declares, written out in that type so that a rule finds the constants it
    # names. `replaced` holds the fields a subclass has rules of its own for.
    macro create_validator(type_validator)
      class Validator
        def self.validate(instance, replaced = Tuple.new) : Array(::Schema::Error)
          rules = Array(::Schema::Constraint | ::Schema::Validator).new
          {% for validator in SCHEMA_VALIDATORS %}
            rules << {{ validator }}.new(instance)
          {% end %}
          rules << ::Schema::Constraint.new do |rule, errors|
            {% for name, options in SCHEMA_VALIDATIONS %}
              unless replaced.includes?({{ name.id.symbolize }})
                {% for predicate, expected in options %}
                  {% unless predicate.stringify == "message" %}
                    unless rule.{{ predicate.id }}?(instance.{{ name.id }}, {{ expected }})
                      errors << ::Schema::Error.new({{ name.id.symbolize }}, {{ options["message"] || "Invalid field: " + name.stringify }})
                    end
                  {% end %}
                {% end %}
              end
            {% end %}
          end
          rules.flat_map(&.valid?)
        end
      end
    end
  end

  # :nodoc:
  #
  # Exactly what a bare `include Request` defines, which `Endpoint` compares a contract with. Not nested in
  # `Request`: every contract would resolve the name before its own namespace's.
  struct BareRequest
    include Request
  end
end
