module Azu
  module Inertia
    # The page object of the Inertia protocol: `{component, props, url, version}`.
    module Page
      ERRORS = "errors"

      def self.build(context : HTTP::Server::Context, config : Configuration, component : String, props) : String
        own = JSON.parse(props.to_json).as_h? || raise ArgumentError.new("Inertia props must be a JSON object, not #{props.class}")
        merged = config.shared(context).merge!(own)
        partial(merged, component, context.request.headers)
        merged[ERRORS] = errors(context, config)

        JSON.build do |json|
          json.object do
            json.field "component", component
            json.field "props", merged
            json.field "url", context.request.resource
            json.field "version", config.version
          end
        end
      end

      # A partial reload names the component it is on and the props it wants (or does not want).
      private def self.partial(props : Hash(String, JSON::Any), component : String, headers : HTTP::Headers) : Nil
        return unless headers["X-Inertia-Partial-Component"]? == component
        if only = names(headers["X-Inertia-Partial-Data"]?)
          props.select!(only)
        end
        if except = names(headers["X-Inertia-Partial-Except"]?)
          props.reject!(except)
        end
      end

      private def self.names(header : String?) : Array(String)?
        names = header.try(&.split(',').map(&.strip).reject(&.empty?))
        names unless names.nil? || names.empty?
      end

      # Always an object, so a page can read `props.errors.name` without a guard. What was flashed is used
      # only when it is one.
      private def self.errors(context : HTTP::Server::Context, config : Configuration) : JSON::Any
        flashed = config.flash.take(context).try { |json| JSON.parse(json) }
        flashed && flashed.as_h? ? flashed : JSON::Any.new({} of String => JSON::Any)
      rescue JSON::ParseException
        JSON::Any.new({} of String => JSON::Any)
      end
    end
  end
end
