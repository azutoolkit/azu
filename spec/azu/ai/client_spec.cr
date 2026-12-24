require "../../spec_helper"
require "../../../src/azu/ai/testing"

private record Said, status : Int32, body : String, headers : HTTP::Headers = HTTP::Headers.new

private CLAUDE = %({"model":"claude-opus-4-8","content":[{"type":"thinking","thinking":""},{"type":"text","text":"Hello"},{"type":"text","text":" you"}],
  "stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":3}})
private CHAT = %({"model":"m-1","choices":[{"message":{"content":"Hello"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":2}})

private def request(model = "claude-opus-5-6", schema : Azu::OpenAPI::Map? = nil, effort : String? = nil) : Azu::AI::Request
  Azu::AI::Request.new(model, [Azu::AI::Message.user("Hi")], "Be kind", schema, schema ? "Thing" : nil, effort)
end

private def config(provider = Azu::AI::Provider::Anthropic) : Azu::AI::Configuration
  config = Azu::AI::Configuration.new
  config.provider = provider
  config.api_key = "sk-secret"
  config
end

# A server on this machine that answers *said* in order, the last one for good, and keeps what it was sent.
private def serving(*said : Said, &)
  seen = [] of {HTTP::Headers, JSON::Any}
  answers = said.to_a
  server = HTTP::Server.new do |context|
    seen << {context.request.headers.dup, JSON.parse(context.request.body.not_nil!)}
    now = answers.size > 1 ? answers.shift : answers.first
    context.response.status_code = now.status
    now.headers.each { |name, values| context.response.headers[name] = values }
    context.response.print now.body
  end
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  yield URI.parse("http://#{address}/v1/test"), seen
ensure
  server.try(&.close)
end

private SCHEMA = Azu::OpenAPI::Map{"type" => "object"}

describe Azu::AI::Anthropic do
  it "writes the request" do
    body = JSON.parse(Azu::AI::Anthropic.body(request(schema: SCHEMA), true))
    body.should eq({
      "model" => "claude-opus-5-6", "max_tokens" => 16000, "system" => "Be kind", "messages" => [{"role" => "user", "content" => "Hi"}],
      "output_config" => {"effort" => "medium", "format" => {"type" => "json_schema", "schema" => {"type" => "object"}}},
      "fallbacks" => "default",
    })
    headers = Azu::AI::Anthropic.headers(Azu::AI::Key.new("k"), request, true)
    headers["x-api-key"].should eq "k"
    headers["anthropic-version"].should eq "2026-10-21"
    headers["anthropic-beta"].should eq "server-side-fallback-2026-07-01"
  end

  it "leaves out what is switched off or a model does not know" do
    Azu::AI::Anthropic.headers(nil, request, false).has_key?("anthropic-beta").should be_false
    JSON.parse(Azu::AI::Anthropic.body(request, false)).as_h.has_key?("fallbacks").should be_false
    %w[claude-haiku-4-5 claude-sonnet-4-5-20250929 claude-opus-4-1 claude-opus-4-20250514 claude-3-5-haiku-20241022].each do |model|
      JSON.parse(Azu::AI::Anthropic.body(request(model), true)).as_h.keys.sort!.should eq %w[max_tokens messages model system]
    end
    %w[claude-opus-4-8 claude-sonnet-4-6 claude-haiku-5-5].each do |model|
      JSON.parse(Azu::AI::Anthropic.body(request(model), true))["output_config"].should eq({"effort" => "medium"})
    end
    JSON.parse(Azu::AI::Anthropic.body(request(effort: "high"), true))["output_config"].should eq({"effort" => "high"})
  end

  it "reads the text, the model that wrote it, the tokens and why it stopped" do
    reply = Azu::AI::Anthropic.read(JSON.parse(CLAUDE), request)
    {reply.answer.text, reply.answer.model, reply.answer.tokens_in, reply.answer.tokens_out}.should eq({"Hello you", "claude-opus-4-8", 12, 3})
    Azu::AI::Anthropic.read(JSON.parse(CLAUDE), request(schema: SCHEMA)).answer.text.should eq " you"
    {"end_turn" => "Finished", "stop_sequence" => "Finished", "max_tokens" => "CutOff", "model_context_window_exceeded" => "CutOff",
     "refusal" => "Declined", "schema_enforcement_failed" => "SchemaFailed", "tool_use" => "ToolUse"}.each do |reason, stop|
      Azu::AI::Anthropic.read(JSON.parse(%({"content":[],"stop_reason":"#{reason}"})), request).stop.to_s.should eq stop
    end
  end
end

describe Azu::AI::ChatCompletions do
  it "writes the request" do
    body = JSON.parse(Azu::AI::ChatCompletions.body(request("m", SCHEMA, "low"), Azu::AI::Provider::OpenAI))
    body.should eq({
      "model" => "m", "max_completion_tokens" => 16000, "reasoning_effort" => "low",
      "messages" => [{"role" => "system", "content" => "Be kind"}, {"role" => "user", "content" => "Hi"}],
      "response_format" => {"type" => "json_schema", "json_schema" => {"name" => "Thing", "strict" => true, "schema" => {"type" => "object"}}},
    })
    JSON.parse(Azu::AI::ChatCompletions.body(request("m"), Azu::AI::Provider::Custom)).as_h.keys.should eq %w[model max_tokens messages]
    Azu::AI::ChatCompletions.headers(Azu::AI::Key.new("k"))["authorization"].should eq "Bearer k"
    Azu::AI::ChatCompletions.headers(nil).has_key?("authorization").should be_false
  end

  it "reads the reply and why it stopped" do
    reply = Azu::AI::ChatCompletions.read(JSON.parse(CHAT), request)
    {reply.answer.text, reply.answer.model, reply.answer.tokens_in, reply.stop.to_s}.should eq({"Hello", "m-1", 5, "Finished"})
    {"length" => "CutOff", "content_filter" => "Declined", "tool_calls" => "ToolUse"}.each do |reason, stop|
      doc = JSON.parse(%({"choices":[{"message":{"content":null},"finish_reason":"#{reason}"}]}))
      Azu::AI::ChatCompletions.read(doc, request).stop.to_s.should eq stop
    end
    refused = JSON.parse(%({"choices":[{"message":{"refusal":"No."},"finish_reason":"stop"}]}))
    Azu::AI::ChatCompletions.read(refused, request).stop.declined?.should be_true
  end
end

describe Azu::AI::Http do
  it "asks over HTTP in both shapes" do
    serving(Said.new(200, CLAUDE)) do |uri, seen|
      Azu::AI::Http.new(config, uri).ask(request).answer.text.should eq "Hello you"
      seen.first[0]["x-api-key"].should eq "sk-secret"
      seen.first[0]["user-agent"].should eq "azu"
      seen.first[1]["messages"][0]["content"].should eq "Hi"
    end
    serving(Said.new(200, CHAT)) do |uri, seen|
      Azu::AI::Http.new(config(Azu::AI::Provider::Grok), uri).ask(request("m")).answer.text.should eq "Hello"
      seen.first[0]["authorization"].should eq "Bearer sk-secret"
    end
  end

  it "asks again when the provider is busy, after the time it names" do
    busy = Said.new(529, "{}", HTTP::Headers{"retry-after" => "7"})
    serving(busy, Said.new(500, ""), Said.new(200, CLAUDE)) do |uri, seen|
      with_fake_clock do
        started = Azu::Clock.instant
        Azu::AI::Http.new(config, uri).ask(request).answer.text.should eq "Hello you"
        seen.size.should eq 3
        (8.seconds..9.seconds).should contain(Azu::Clock.instant - started)
      end
    end
  end

  it "gives up after the retries, when asked to wait too long, and at the deadline" do
    with_fake_clock do
      serving(Said.new(429, "{}")) do |uri, seen|
        expect_raises(Azu::AI::Unavailable, /Claude is busy or over its limit \(429\)/) { Azu::AI::Http.new(config, uri).ask(request) }
        seen.size.should eq 3
      end
      serving(Said.new(429, "{}", HTTP::Headers{"retry-after" => "3600"})) do |uri, seen|
        error = expect_raises(Azu::AI::Unavailable) { Azu::AI::Http.new(config, uri).ask(request) }
        error.retry_after.should eq 1.hour
        seen.size.should eq 1
      end
      serving(Said.new(429, "{}", HTTP::Headers{"retry-after" => "8"})) do |uri, seen|
        short = config
        short.deadline = 10.seconds
        expect_raises(Azu::AI::Unavailable) { Azu::AI::Http.new(short, uri).ask(request) }
        seen.size.should eq 2
      end
    end
  end

  it "says what went wrong without the key, and does not ask again" do
    serving(Said.new(401, %({"error":{"message":"bad key sk-secret"}}))) do |uri, seen|
      error = expect_raises(Azu::AI::Rejected, "Claude did not accept the key, or the key may not do this (401)") { Azu::AI::Http.new(config, uri).ask(request) }
      error.message.to_s.should_not contain "sk-secret"
      seen.size.should eq 1
    end
    details = {
      "[]"                                                 => "",
      "<html>"                                             => "",
      %({"error":"plain"})                                 => ": plain",
      %({"error":{"message":"no model\\nfor sk-secret."}}) => ": no model for [hidden]",
    }
    details.each do |body, detail|
      serving(Said.new(404, body)) do |uri, _|
        error = expect_raises(Azu::AI::Unusable) { Azu::AI::Http.new(config, uri).ask(request) }
        error.message.should eq "Claude did not accept the request (404)#{detail}"
      end
    end
    serving(Said.new(302, "", HTTP::Headers{"location" => "http://127.0.0.1:1/"})) do |uri, seen|
      expect_raises(Azu::AI::Unusable, /302/) { Azu::AI::Http.new(config, uri).ask(request) }
      seen.size.should eq 1
    end
  end

  it "refuses a 200 of another shape" do
    ["", "[]", "{}", "null", %({"content":"text"}), %({"content":[1]}), %({"content":[{}]})].each do |body|
      serving(Said.new(200, body)) do |uri, _|
        expect_raises(Azu::AI::Unusable, /could not be read/) { Azu::AI::Http.new(config, uri).ask(request) }
      end
    end
    ["{}", %({"choices":[]}), %({"choices":[{}]}), %({"choices":[{"message":null}]}), %({"choices":{"a":1}})].each do |body|
      serving(Said.new(200, body)) do |uri, _|
        expect_raises(Azu::AI::Unusable, /could not be read/) { Azu::AI::Http.new(config(Azu::AI::Provider::Gemini), uri).ask(request) }
      end
    end
  end

  it "reports a server that cannot be reached or does not answer" do
    quick = config
    quick.retries = 0
    expect_raises(Azu::AI::Unavailable, /could not be reached/) { Azu::AI::Http.new(quick, URI.parse("http://127.0.0.1:1/")).ask(request) }

    silent = TCPServer.new("127.0.0.1", 0)
    quick.deadline = 100.milliseconds
    expect_raises(Azu::AI::Unavailable, /did not answer in time/) do
      Azu::AI::Http.new(quick, URI.parse("http://127.0.0.1:#{silent.local_address.port}/")).ask(request)
    end
    silent.close
  end

  it "reads Retry-After as seconds or a date" do
    with_fake_clock do |clock|
      Azu::AI::Http.retry_after("1.5").should eq 1.5.seconds
      Azu::AI::Http.retry_after("-3").should eq 0.seconds
      Azu::AI::Http.retry_after("1e400").should be_nil
      Azu::AI::Http.retry_after("nan").should be_nil
      Azu::AI::Http.retry_after("soon").should be_nil
      Azu::AI::Http.retry_after(nil).should be_nil
      later = Azu::AI::Http.retry_after(HTTP.format_time(clock.now + 1.minute)).not_nil!
      (58.seconds..60.seconds).should contain later
    end
  end
end

describe "Azu::AI::ChatCompletions tool calls" do
  it "reads a call for which the server wrote no arguments" do
    doc = JSON.parse(%({"choices":[{"message":{"tool_calls":[{"id":"c","type":"function","function":{"name":"ping","arguments":""}}]},"finish_reason":"tool_calls"}]}))
    Azu::AI::ChatCompletions.read(doc, Azu::AI::Request.new("m", [Azu::AI::Message.user("Hi")])).calls.first.arguments.should eq({} of String => JSON::Any)
  end
end
