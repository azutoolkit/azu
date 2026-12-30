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
  # against the rules of its parent, except those it has itself for the same field (the `gt` of `age`), and then
  # against its own.
  module RequestValidation
    # Adds rules for a field to those the type already has. `SCHEMA_VALIDATIONS` holds the options of every call, by
    # the name of the field: a call has a message of its own. Refuses a rule the field already has.
    macro validate(attribute, **options)
      {% calls = SCHEMA_VALIDATIONS[attribute.id] || [] of Nil %}
      {% for rule in options.keys.map(&.stringify).reject(&.==("message")) %}
        {% if calls.any?(&.keys.map(&.stringify).includes?(rule)) %}
          {% raise "#{attribute.id} already has the rule #{rule.id}; a field takes each rule once" %}
        {% end %}
      {% end %}
      {% SCHEMA_VALIDATIONS[attribute.id] = calls + [options] %}
    end

    macro inherit_validation
      SCHEMA_VALIDATORS  = [] of Nil
      SCHEMA_VALIDATIONS = {} of Nil => Nil

      macro finished
        create_validator({{ @type }})

        \{% own = [] of Nil %}
        \{% for name, calls in SCHEMA_VALIDATIONS %}
          \{% for options in calls %}
            \{% for rule in options.keys.map(&.stringify).reject(&.==("message")) %}
              \{% own << {name.symbolize, rule.id.symbolize} %}
            \{% end %}
          \{% end %}
        \{% end %}
        # :nodoc:
        def __azu_rule_errors(replaced = Tuple.new) : Array(Schema::Error)
          super(\{% if own.empty? %}replaced\{% else %}replaced + { \{{ own.splat }} }\{% end %}) + Validator.validate(self, replaced)
        end
      end
    end

    # The validator of the rules one type declares, written out in that type so that a rule finds the constants it
    # names. `replaced` holds the rules a subclass has its own version of, as `{:age, :gt}`.
    macro create_validator(type_validator)
      class Validator
        def self.validate(instance, replaced = Tuple.new) : Array(::Schema::Error)
          rules = Array(::Schema::Constraint | ::Schema::Validator).new
          {% for validator in SCHEMA_VALIDATORS %}
            rules << {{ validator }}.new(instance)
          {% end %}
          rules << ::Schema::Constraint.new do |rule, errors|
            {% for name, calls in SCHEMA_VALIDATIONS %}
              {% for options in calls %}
                {% for predicate, expected in options %}
                  {% unless predicate.stringify == "message" %}
                    unless replaced.includes?({ {{ name.symbolize }}, {{ predicate.id.symbolize }} }) || rule.{{ predicate.id }}?(instance.{{ name }}, {{ expected }})
                      errors << ::Schema::Error.new({{ name.symbolize }}, {{ options["message"] || "Invalid field: " + name.stringify }})
                    end
                  {% end %}
                {% end %}
              {% end %}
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
