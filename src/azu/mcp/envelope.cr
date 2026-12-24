require "base64"

module Azu::MCP
  # What a request of protocol 2026-07-28 or later says about itself in `params._meta`: there is no handshake and no
  # session, so every request names its protocol version, its client and what the client can do.
  #
  # Three HTTP headers repeat parts of the body, so that proxies can route without reading it: `MCP-Protocol-Version`,
  # `Mcp-Method` and, for `tools/call` and the methods of a task, `Mcp-Name`. `read` refuses a request whose headers and body disagree.
  struct Envelope
    PREFIX       = "io.modelcontextprotocol/"
    VERSION      = "#{PREFIX}protocolVersion"
    CLIENT_INFO  = "#{PREFIX}clientInfo"
    CAPABILITIES = "#{PREFIX}clientCapabilities"
    SERVER_INFO  = "#{PREFIX}serverInfo"

    # The extension for tasks (https://github.com/modelcontextprotocol/ext-tasks).
    TASKS = "#{PREFIX}tasks"
    # Methods whose `Mcp-Name` header repeats a parameter, and that parameter.
    NAMED = {"tools/call" => "name", "tasks/get" => "taskId", "tasks/update" => "taskId", "tasks/cancel" => "taskId"}

    # JSON-RPC error codes the specification reserves.
    HEADER_MISMATCH     = -32020
    MISSING_CAPABILITY  = -32021
    UNSUPPORTED_VERSION = -32022

    # A request the server refuses for what it says about itself: status 400 and a JSON-RPC error.
    class Refused < Exception
      getter code : Int32
      getter data : OpenAPI::Map?

      def initialize(@code : Int32, message : String, @data : OpenAPI::Map? = nil)
        super(message)
      end
    end

    getter version : String
    getter client : Client
    # `clientCapabilities`, as the client sent them.
    getter capabilities : Hash(String, JSON::Any)

    def initialize(@version : String, @client : Client, @capabilities : Hash(String, JSON::Any))
    end

    # Whether the client can be answered with a task.
    def tasks? : Bool
      !@capabilities["extensions"]?.try(&.as_h?).try(&.[TASKS]?).try(&.as_h?).nil?
    end

    # Whether the client can show its user a form. A client that names no kind of elicitation means forms.
    def forms? : Bool
      kinds = @capabilities["elicitation"]?.try(&.as_h?) || return false
      kinds.empty? || kinds.has_key?("form")
    end

    # Raises `Refused` for a request the server can only answer with something the client did not say it understands.
    def self.missing_capability!(required : OpenAPI::Map) : NoReturn
      raise Refused.new(MISSING_CAPABILITY, "Missing required client capability", OpenAPI::Map{"requiredCapabilities" => required})
    end

    # Whether the message is to be read this way: its `_meta` or its header names a version that `initialize` does not
    # negotiate. Anything else is a message of an earlier protocol.
    def self.modern?(message : Hash(String, JSON::Any), headers : HTTP::Headers) : Bool
      named = meta(message)[VERSION]?
      return true if named && !PROTOCOL_VERSIONS.includes?(named.as_s?)
      header = headers["MCP-Protocol-Version"]?
      !header.nil? && !PROTOCOL_VERSIONS.includes?(header)
    end

    # Reads and checks a request's envelope; raises `Refused`.
    def self.read(message : Hash(String, JSON::Any), method : String, headers : HTTP::Headers) : self
      meta = meta(message)
      version = read_version(meta, headers["MCP-Protocol-Version"]?)
      capabilities = meta[CAPABILITIES]?.try(&.as_h?) || missing!(CAPABILITIES, "an object")
      check_header("Mcp-Method", headers["Mcp-Method"]?, method)
      if (field = NAMED[method]?) && (name = params(message)[field]?.try(&.as_s?))
        check_header("Mcp-Name", headers["Mcp-Name"]?.try { |value| decode(value) }, name)
      end
      new(version, Client.from(meta[CLIENT_INFO]?), capabilities)
    end

    # A notification needs no `_meta`, and the specification sets no header rules for it: only a version the server does
    # not speak is refused. Raises `Refused`.
    def self.check_notification(headers : HTTP::Headers) : Nil
      headers["MCP-Protocol-Version"]?.try { |version| supported!(version) }
    end

    # A header value as the client meant it: one that plain ASCII cannot carry is sent as `=?base64?<value>?=`. Nil
    # when it says it is Base64 and is not.
    def self.decode(value : String) : String?
      return value unless value.starts_with?("=?base64?") && value.ends_with?("?=") && value.size >= 11
      text = String.new(Base64.decode(value[9...-2]))
      text if text.valid_encoding?
    rescue Base64::Error
      nil
    end

    private def self.read_version(meta : Hash(String, JSON::Any), header : String?) : String
      unless named = meta[VERSION]?
        supported!(header) if header
        missing!(VERSION, "a string")
      end
      version = named.as_s? || missing!(VERSION, "a string")
      supported!(version)
      check_header("MCP-Protocol-Version", header, version)
      version
    end

    private def self.supported!(version : String) : Nil
      return if SUPPORTED_VERSIONS.includes?(version)
      supported = SUPPORTED_VERSIONS.map(&.as(OpenAPI::Value))
      raise Refused.new(UNSUPPORTED_VERSION, "Unsupported protocol version",
        OpenAPI::Map{"supported" => supported, "requested" => version})
    end

    private def self.check_header(name : String, given : String?, expected : String) : Nil
      return if given == expected
      problem = given ? "does not match the body's #{expected.inspect}" : "is missing or cannot be read"
      raise Refused.new(HEADER_MISMATCH, "Header mismatch: #{name} #{problem}")
    end

    private def self.missing!(key : String, kind : String) : NoReturn
      raise Refused.new(Server::INVALID_PARAMS, "params._meta needs #{key.inspect}, #{kind}")
    end

    private def self.params(message : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      message["params"]?.try(&.as_h?) || {} of String => JSON::Any
    end

    private def self.meta(message : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      params(message)["_meta"]?.try(&.as_h?) || {} of String => JSON::Any
    end
  end
end
