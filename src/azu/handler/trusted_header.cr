require "http/server"
require "http/headers"

module Azu
  module Handler
    # :nodoc:
    #
    # Header writes for values already known to be valid, without `HTTP::Headers#[]=` checking every byte of the
    # value again or wrapping the name on each call. SecurityHeaders checks its values once, when it is built; RequestId
    # writes an id it generated, or the client's once `HTTP::Headers#valid_value?` accepted it.
    #
    # It depends on two stdlib internals: the `:nodoc:` `HTTP::Headers::Key`, and the `@hash` of `Key` to value that
    # `HTTP::Headers` keeps (`HTTP::Headers#dup` writes it the same way; Crystal 1.22 dropped the `forward_missing_to
    # @hash` this used before). If either changes, this stops compiling; the public fallback is `headers[name] = value`,
    # which checks the name and the value and hashes the name on every call.
    module TrustedHeader
      # The name as `HTTP::Headers` keys it, built once.
      def self.key(name : String) : HTTP::Headers::Key
        HTTP::Headers::Key.new(name)
      end

      # Sets *key* to *value*, replacing a value under any spelling of the name. *value* must be valid already.
      def self.set(headers : HTTP::Headers, key : HTTP::Headers::Key, value : String) : Nil
        headers.@hash[key] = value
      end

      # Yields each header's name and value, a header with several values once per value, without the array
      # `HTTP::Headers#each` makes around every single value (48 bytes per header per response).
      def self.each_value(headers : HTTP::Headers, & : String, String ->) : Nil
        headers.@hash.each do |key, value|
          case value
          in String        then yield key.name, value
          in Array(String) then value.each { |item| yield key.name, item }
          end
        end
      end

      # Yields the key of each header in *headers*, for comparing with `Key#==` as `HTTP::Headers` compares names.
      def self.each_key(headers : HTTP::Headers, & : HTTP::Headers::Key ->) : Nil
        headers.@hash.each_key { |key| yield key }
      end
    end
  end
end

{% if HTTP::Server::Response.has_method?(:write_headers) %}
  class HTTP::Server::Response
    # The status line and the headers, as the standard library writes them, read through
    # `Azu::Handler::TrustedHeader.each_value`. Checked against Crystal 1.22.1; without a `write_headers` to replace
    # (a later Crystal that names it differently) the standard library's own writer is used.
    protected def write_headers
      @io << @version << ' ' << @status.code << ' ' << status_message << "\r\n"
      Azu::Handler::TrustedHeader.each_value(headers) do |name, value|
        @io << name << ": " << value << "\r\n"
      end
      @io << "\r\n"
      @wrote_headers = true
    end
  end
{% end %}
