---
description: Show a model's answer while it is written, with server-sent events or in a Spark component, and stop paying for it when the reader leaves.
---

# Stream a model's answer

A long answer takes a model many seconds. `Azu::AI` can give it to the page as it is written. Use an event stream for a page
with a little script of its own, and a Spark component when the page is live already.

Both need `require "azu/ai"` and a key, see [AI](../../reference/api/ai.md#configuration).

{% hint style="warning" %}
Every question costs you money. Let only signed-in people ask, and limit how often with
[`Azu::Handler::Throttle`](../../reference/handlers/built-in.md#handlerthrottle).
{% endhint %}

## With server-sent events

`Azu::AI.events` asks the model and returns the event stream:

```crystal
require "azu"
require "azu/ai"

struct AskRequest
  include Azu::Request

  getter question : String

  validate question, presence: true, size: 1..2000
end

struct AskEndpoint
  include Azu::Endpoint(AskRequest, Azu::Response::EventStream)

  get "/ask"

  def call : Azu::Response::EventStream
    Azu::AI.events(ask_request.question, system: "Answer briefly, in plain text.")
  end
end
```

The browser gets a `start` event, which needs no listener, `text` events with the next piece, then one `done` or `failed`:

```html
<p id="answer"></p>
<script>
  function ask(question) {
    const answer = document.getElementById("answer")
    const events = new EventSource("/ask?question=" + encodeURIComponent(question))
    answer.textContent = ""
    events.addEventListener("text", (event) => { answer.textContent += JSON.parse(event.data).text })
    events.addEventListener("done", () => events.close())
    events.addEventListener("failed", (event) => {
      events.close()
      const { reason, message } = JSON.parse(event.data)
      if (reason === "declined") answer.textContent = ""
      answer.append(" " + message)
    })
  }
</script>
```

- **Close the stream on `done` and `failed`.** An `EventSource` connects again when a stream ends. If the connection breaks
  in the middle of an answer the browser does so by itself; it then gets `failed` with the reason `interrupted`, and nothing is
  asked again.
- **Write the text with `textContent`.** What a model writes is untrusted, so never put it into `innerHTML`.
- When the reader leaves, the call to the provider is stopped at the next piece or heartbeat (every 5 seconds).

## In a Spark component

`Azu::AI.stream(socket, ...)` asks in the background and tells the component how the answer is getting on:

```crystal
require "azu"
require "azu/ai"

class Assistant < Azu::Spark::Component
  mountable

  state answer : String = ""
  state note : String = ""

  event def ask(question : String) : Nil
    return if question.blank?
    self.answer = ""
    self.note = "Thinking..."
    Azu::AI.stream(socket, question, system: "Answer briefly, in plain text.")
  end

  def handle_info(message : Azu::PubSub::Message, socket : Azu::Spark::Socket) : Nil
    return unless progress = Azu::AI::Progress.from?(message)
    self.answer = progress.reason == "declined" ? "" : progress.text
    self.note = progress.message || ""
  end

  def render
    form(**spark_submit(:ask)) do
      input type: "text", name: "question"
      button "Ask", type: "submit"
    end
    div answer
    div note
  end
end
```

- Each `Progress` has the whole text so far and comes at most every 100 ms.
- A component has one answer at a time: another question stops the one before. The call also stops when the page is
  closed.
- For a stop button, keep the `Azu::Spark::Task` that `AI.stream` returns and call `stop` on it. The component hears nothing more of
  that answer.

## Test it

A fake gives its text word by word:

<!-- skip -->
```crystal
require "azu/ai/testing"

it "shows the answer" do
  Azu::AI.fake { "Forty two" }
  Azu::Spark::Testing.mount(Assistant) do |view|
    view.trigger("ask", question: "What is it?").settle(50.milliseconds)
    view.html.should contain "Forty two"
  end
ensure
  Azu::AI.unfake
end
```

## See also

- [AI](../../reference/api/ai.md#streaming)
- [Stream server-sent events](stream-server-sent-events.md)
- [Spark live views](../../explanation/spark-live-views.md)
