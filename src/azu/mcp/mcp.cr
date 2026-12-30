# MCP tools from endpoints: `require "azu/mcp"`.
#
# An endpoint that declares `mcp_tool` is offered to AI agents (Claude Code, Cursor, any MCP client) by
# `Azu::MCP::Handler`, with the same contract, validation and access rules as its HTTP route. See
# docs/reference/api/mcp.md.
require "json"
require "../../azu"
require "./tool"
require "./catalog"
require "./invocation"
require "./server"
require "./envelope"
require "./client_confirm"
require "./modern"
require "./handler"
require "./endpoint"

module Azu
  module MCP
    # The protocol versions `initialize` negotiates, newest first: it answers with the client's version when it is one
    # of them, and with the newest otherwise.
    PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26"]

    # The versions without a handshake, newest first: each request names its version (see `Envelope`).
    MODERN_VERSIONS = ["2026-07-28"]

    # Every version the server speaks, newest first.
    SUPPORTED_VERSIONS = MODERN_VERSIONS + PROTOCOL_VERSIONS

    # What runs MCP tasks; `require "azu/mcp/tasks"` sets it. Nil: the server runs no tasks.
    class_property tasks : TaskBackend? = nil

    @@declared = {} of String => ToolOptions
    @@mutex = Mutex.new

    # Records that the endpoint type `type_name` is a tool (what `mcp_tool` does).
    def self.declare(type_name : String, options : ToolOptions) : Nil
      @@mutex.synchronize { @@declared[type_name] = options }
    end

    # The options `mcp_tool` declared on `type_name`, or `nil` when it is not a tool.
    def self.declared(type_name : String) : ToolOptions?
      @@mutex.synchronize { @@declared[type_name]? }
    end

    # `value` as the JSON value type the server's messages are built from.
    def self.value(any : JSON::Any) : OpenAPI::Value
      case raw = any.raw
      when Hash  then raw.each_with_object(OpenAPI::Map.new) { |(key, child), map| map[key] = value(child) }
      when Array then raw.each_with_object([] of OpenAPI::Value) { |child, list| list << value(child) }
      when Int64, Float64, String, Bool, Nil
        raw
      else
        raw.to_s
      end
    end
  end

  # The tools agents can call, for the development catalog, each linked to the route it calls.
  Instrumentation.catalog("tools") do |config|
    MCP::Catalog.new(App.new(config)).tools.map do |tool|
      route = "#{tool.method.to_s.upcase} #{tool.path}"
      facts = {"calls" => route}
      facts["asks a person first"] = "yes" if tool.options.confirm
      Instrumentation::CatalogEntry.new(tool.name, facts, [{"endpoints", route}])
    end
  end
end
