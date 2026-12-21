require "../spec_helper"

private SECRET_PROMPT = "Summarize the account of Ada Lovelace, card 4111 1111 1111 1111"

private def llm_events(& : ->) : Array(Azu::Instrumentation::LLMEvent)
  events = [] of Azu::Instrumentation::LLMEvent
  Azu::Instrumentation.isolate do
    Azu::Instrumentation.on_llm { |event| events << event }
    yield
  end
  events
end

describe Azu::LLM do
  it "returns the answer and reports the call by the prompt's digest, never its text" do
    answer = nil
    events = llm_events do
      answer = Azu::LLM.call(model: "fake-1", prompt: SECRET_PROMPT) do |call|
        call.model.should eq "fake-1"
        call.tokens(12, 3)
        "a summary"
      end
    end

    answer.should eq "a summary"
    events.size.should eq 1
    event = events.first
    event.model.should eq "fake-1"
    event.prompt_sha256.should eq Digest::SHA256.hexdigest(SECRET_PROMPT)
    event.tokens_in.should eq 12
    event.tokens_out.should eq 3
    event.outcome.should eq "ok"
    event.run_id.should be_nil
    event.inspect.should_not contain "Lovelace"
    event.inspect.should_not contain "summary"
  end

  it "digests a list of messages as its JSON" do
    messages = [{role: "user", content: "hi"}]
    Azu::LLM.digest(messages).should eq Digest::SHA256.hexdigest(messages.to_json)
  end

  it "reports a failure by the exception's class only, and raises it again" do
    events = llm_events do
      expect_raises(IO::TimeoutError) do
        Azu::LLM.call(model: "fake-1", prompt: SECRET_PROMPT) do |_call|
          raise IO::TimeoutError.new("timed out asking about #{SECRET_PROMPT}")
          "never"
        end
      end
    end

    events.map(&.outcome).should eq ["error"]
    events.first.error.should eq "IO::TimeoutError"
    events.first.inspect.should_not contain "Lovelace"
  end

  it "calls the model every time outside a run" do
    calls = 0
    2.times { Azu::LLM.call(model: "fake-1", prompt: "same") { |_call| calls += 1 } }
    calls.should eq 2
  end
end
