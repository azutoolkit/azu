require "../router"
require "../channel"

# :nodoc: The line of a handler, read while the app compiles. Here and not in the router, so that a program built without
# `azu/dev` holds no path of its sources.
abstract class Azu::Router::Target
  abstract def source : {String, Int32}?

  class Of(T) < Target
    def source : {String, Int32}?
      {% begin %}
        {% if T <= Channel::Upgrader %}
          Dev::Source.channels[@endpoint.channel.name]?
        {% else %}
          {% own = T.methods.find { |method| method.name == "call" && method.args.empty? } || T.methods.find { |method| method.name == "call" } %}
          {% if own && own.filename && own.line_number %} { {{ own.filename }}, {{ own.line_number }} } {% end %}
        {% end %}
      {% end %}
    end
  end
end

module Azu
  module Dev
    module Source
      # The line of `on_connect` in each channel.
      def self.channels : Hash(String, {String, Int32})
        found = {} of String => {String, Int32}
        {% for channel in Azu::Channel.all_subclasses %}
          {% own = channel.methods.find(&.name.==("on_connect")) %}
          {% if own && own.filename && own.line_number %} found[{{ channel.name.stringify }}] = { {{ own.filename }}, {{ own.line_number }} } {% end %}
        {% end %}
        found
      end
    end
  end
end
