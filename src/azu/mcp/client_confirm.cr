require "digest/sha256"
require "../spark/token"

module Azu::MCP
  # Asks the person through the agent's own client before a `confirm: true` tool runs (protocol 2026-07-28, "multi
  # round-trip requests"): the call is answered with a question, the client shows it, and sends the call again with the
  # answer. Give it to the handler as `client_confirm`.
  #
  # **The answer comes from the agent's client, which could make it up.** It stops an honest agent from doing something
  # its user did not want; it does not prove that a person agreed. For that, use the handler's `approval` or a tool that
  # runs as a task, which waits for `Runs.approve` in your app.
  #
  # The server keeps no question open. What it needs comes back with the answer, signed: it is good for the caller, the
  # tool and the arguments it was made for, until `ttl` has passed, and for one answer.
  class ClientConfirm
    # The key of the question and of its answer.
    KEY = "confirm"
    # The longest arguments the question shows, in characters. Longer ones are refused: nobody can agree to what the
    # question leaves out.
    MAX_ARGUMENTS = 4000

    getter ttl : Time::Span

    # `secret` signs the state and must be the same on every server (`MCP_SECRET`; see `Azu::Env.secret`). `store`
    # remembers which questions were answered: with several servers give them a shared one (`Cache::RedisStore`), as with
    # the default an answer could be used once on each. It must count atomically (`increment`), as the memory and Redis
    # stores do; a `Cache::NullStore` remembers nothing.
    def initialize(@secret : String = Env.secret("MCP_SECRET", production: Azu.strict_environment?), @ttl : Time::Span = 5.minutes,
                   @store : Cache::Store = Cache::MemoryStore.new(max_size: 10_000, default_ttl: nil))
      raise ArgumentError.new("the secret must not be empty") if @secret.empty?
      raise ArgumentError.new("ttl must be at least a second") if @ttl < 1.second
    end

    # The question, as an `InputRequiredResult`, or a tool error for arguments too long to show.
    def ask(tool : Tool, arguments : Hash(String, JSON::Any), principal : Auth::Principal?) : OpenAPI::Map
      shown = arguments.to_json
      if shown.size > MAX_ARGUMENTS
        return Result.error("The arguments of #{tool.name} are #{shown.size} characters long, too long to show the person " \
                            "who must allow them (at most #{MAX_ARGUMENTS}). Call it with less.")
      end
      claims = {"for" => binding_of(tool, arguments, principal), "id" => Random::Secure.urlsafe_base64(16)}
      OpenAPI::Map{
        "resultType"    => "input_required",
        "inputRequests" => OpenAPI::Map{KEY => OpenAPI::Map{
          "method" => "elicitation/create",
          "params" => OpenAPI::Map{
            "mode"            => "form",
            "message"         => "Allow #{tool.options.title || tool.name}? #{tool.description}\n\nArguments: #{shown}",
            "requestedSchema" => OpenAPI::Map{"type" => "object", "properties" => OpenAPI::Map.new},
          },
        }},
        "requestState" => Spark::Token.sign("mcp-confirm", JSON.parse(claims.to_json), @ttl, @secret),
      }
    end

    # What the person answered to the question `state` belongs to: true, false, or nil when the client sent no answer.
    # Raises `TaskError` for a state that is not this call's, has expired or was answered before.
    def answer(state : JSON::Any, responses : JSON::Any?, tool : Tool, arguments : Hash(String, JSON::Any),
               principal : Auth::Principal?) : Bool?
      claims = verify(state)
      unless claims["for"]?.try(&.as_s?) == binding_of(tool, arguments, principal) && (id = claims["id"]?.try(&.as_s?))
        refuse!("requestState belongs to another call")
      end
      action = responses.try(&.as_h?).try(&.[KEY]?).try(&.as_h?).try(&.["action"]?).try(&.as_s?)
      return unless action
      # Counted before the tool runs. A store that cannot count (nil) refuses.
      refuse!("requestState was already used") unless @store.increment("azu:mcp:confirm:#{id}", 1, @ttl + 1.minute) == 1
      action == "accept"
    end

    private def verify(state : JSON::Any) : JSON::Any
      Spark::Token.verify("mcp-confirm", state.as_s? || "", @secret)
    rescue Spark::InvalidToken
      refuse!("requestState is not valid or has expired")
    end

    private def refuse!(problem : String) : NoReturn
      raise TaskError.new(Server::INVALID_PARAMS, "#{problem}: call the tool again without it")
    end

    # Who asks for what. A digest, so that the state shows the client nothing it could not know.
    private def binding_of(tool : Tool, arguments : Hash(String, JSON::Any), principal : Auth::Principal?) : String
      delegator = principal.as?(Auth::Agent).try(&.delegator).try(&.id)
      Digest::SHA256.hexdigest({principal.try(&.agent?), principal.try(&.id), delegator, tool.name, sorted(JSON::Any.new(arguments))}.to_json)
    end

    # The same arguments with their keys in another order are the same call.
    private def sorted(value : JSON::Any) : JSON::Any
      if fields = value.as_h?
        JSON::Any.new(fields.to_a.sort_by!(&.[0]).to_h { |name, field| {name, sorted(field)} })
      elsif items = value.as_a?
        JSON::Any.new(items.map { |item| sorted(item) })
      else
        value
      end
    end
  end
end
