require "http/client/response"

module Azu::MCP
  # One `tools/call`: the arguments become a request to the tool's route, answered by the app's router in
  # process. The router's hooks (`requires:`, roles, MFA) and the endpoint (its request contract and `validate`
  # rules, `authorize`, before actions) run exactly as for an HTTP request. The handlers before the router ran
  # once already, for the request to `/mcp` itself: the principal they authenticated is the caller of the tool.
  module Invocation
    Log = ::Log.for("azu.mcp")

    # A problem with the arguments themselves, told to the agent so it can correct the call.
    class ArgumentProblem < Exception
    end

    def self.call(app : App, tool : Tool, given : Hash(String, JSON::Any), outer : HTTP::Server::Context) : OpenAPI::Map
      headers = HTTP::Headers{"Host" => outer.request.headers["Host"]? || "localhost"}
      outer.request.headers["Authorization"]?.try { |value| headers["Authorization"] = value }
      outer.request.headers["X-Request-ID"]?.try { |value| headers["X-Request-ID"] = value }
      call(app, tool, given, principal: outer.principal?, headers: headers, remote_address: outer.request.remote_address)
    end

    # The call made for `principal` without a request to `/mcp` (an MCP task, run by a worker): `headers` are the
    # ones the route sees (`Host`, `X-Request-ID`), never a credential.
    def self.call(app : App, tool : Tool, given : Hash(String, JSON::Any), *, principal : Auth::Principal?,
                  headers : HTTP::Headers, remote_address : Socket::Address? = nil) : OpenAPI::Map
      refuse_unknown(tool, given)
      arguments = tool.route_arguments(given)
      target = target_for(tool, arguments)
      headers = headers.dup
      headers["Host"] ||= "localhost"
      headers["Accept"] = "application/json"
      body = nil
      unless Catalog::NO_BODY.includes?(tool.method)
        headers["Content-Type"] = "application/json"
        body = arguments.to_json
      end
      response = dispatch(app, tool.method.to_s.upcase, target, headers, body, principal, remote_address)
      result(tool, response)
    rescue ex : ArgumentProblem
      Result.error(ex.message || "Invalid arguments")
    end

    private def self.dispatch(app : App, method : String, target : String, headers : HTTP::Headers, body : String?,
                              principal : Auth::Principal?, remote_address : Socket::Address?) : HTTP::Client::Response
      request = HTTP::Request.new(method, target, headers, body)
      request.remote_address = remote_address
      # A runs worker may be a process that never built a server, which is what installs the access rules otherwise.
      # `App#start` installs them and freezes the router.
      app.config.install_preset_hooks! unless app.router.frozen?
      io = IO::Memory.new
      inner = HTTP::Server::Context.new(request, HTTP::Server::Response.new(io))
      inner.principal = principal
      begin
        app.router.process(inner)
      rescue ex
        Log.error(exception: ex) { "MCP tool call #{method} #{request.path} raised" }
        return HTTP::Client::Response.new(500, %({"title":"Internal Server Error","status":500}), HTTP::Headers{"Content-Type" => "application/problem+json"})
      end
      inner.response.close
      io.rewind
      HTTP::Client::Response.from_io(io)
    end

    # An argument the tool does not take is refused, not dropped: a misspelt name would otherwise be ignored.
    private def self.refuse_unknown(tool : Tool, given : Hash(String, JSON::Any)) : Nil
      known = tool.argument_names
      unknown = given.keys.reject { |name| known.includes?(name) }
      return if unknown.empty?
      takes = known.empty? ? "no arguments" : known.join(", ")
      raise ArgumentProblem.new("Unknown argument#{unknown.size == 1 ? "" : "s"}: #{unknown.join(", ")}. #{tool.name} takes #{takes}.")
    end

    # The route's path with its parameters filled in from the arguments, and for a method without a body the other
    # arguments as the query string.
    private def self.target_for(tool : Tool, arguments : Hash(String, JSON::Any)) : String
      path = tool.path.gsub(/\/([:*])(\w+)/) do
        glob, name = $1 == "*", $2
        value = arguments[name]?.try { |any| scalar(any) }
        if value.nil? || value.empty?
          argument = tool.aliases.key_for?(name) || name
          raise ArgumentProblem.new("Missing required argument #{argument.inspect} (part of the path)")
        end
        "/" + (glob ? URI.encode_path(value) : URI.encode_path_segment(value))
      end
      return path unless Catalog::NO_BODY.includes?(tool.method)
      query = URI::Params.build do |params|
        arguments.each do |name, value|
          next if tool.path_parameters.includes?(name)
          add_query(params, name, value)
        end
      end
      query.empty? ? path : "#{path}?#{query}"
    end

    private def self.add_query(params : URI::Params::Builder, name : String, value : JSON::Any) : Nil
      if array = value.as_a?
        array.each { |element| scalar(element).try { |text| params.add(name, text) } }
      else
        scalar(value).try { |text| params.add(name, text) }
      end
    end

    private def self.scalar(value : JSON::Any) : String?
      case raw = value.raw
      when Nil         then nil
      when String      then raw
      when Bool, Int64 then raw.to_s
      when Float64     then raw.to_s
      else
        raise ArgumentProblem.new("A path or query argument must be a string, number or boolean, not #{value.to_json}")
      end
    end

    # A success carries the body as text and, when the tool has an output schema and the body is a JSON object, as
    # `structuredContent`. A refusal (4xx) or failure (5xx) is a result with `isError`, so the agent reads the
    # problem (the validation errors, the missing permission) and can correct the call.
    private def self.result(tool : Tool, response : HTTP::Client::Response) : OpenAPI::Map
      body = response.body
      return Result.error(body.empty? ? "HTTP #{response.status_code} #{response.status.description}" : body) unless response.success?

      result = Result.text(body.empty? ? "Done (HTTP #{response.status_code})." : body)
      if tool.output_schema && (object = parse_object(body))
        result["structuredContent"] = object
      end
      result
    end

    private def self.parse_object(body : String) : OpenAPI::Map?
      parsed = JSON.parse(body)
      value = MCP.value(parsed)
      value.as?(OpenAPI::Map)
    rescue JSON::ParseException
      nil
    end
  end

  # `CallToolResult` objects.
  module Result
    def self.text(text : String) : OpenAPI::Map
      content = OpenAPI::Map{"type" => "text", "text" => text}
      OpenAPI::Map{"content" => [content.as(OpenAPI::Value)] of OpenAPI::Value, "isError" => false}
    end

    def self.error(text : String) : OpenAPI::Map
      text(text).tap { |result| result["isError"] = true }
    end
  end
end
