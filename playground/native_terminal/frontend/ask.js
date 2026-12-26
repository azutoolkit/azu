const csrf = () => document.querySelector('meta[name="csrf-token"]').content

// Asks, and gives `onText` each piece of the answer. Returns nothing when it is complete and raises what went wrong.
export async function ask(question, screen, { signal, onText }) {
  const response = await fetch("/questions", {
    method: "POST",
    signal,
    headers: { "Content-Type": "application/json", Accept: "text/event-stream", "X-CSRF-TOKEN": csrf() },
    body: JSON.stringify({ question, screen }),
  })
  if (!response.ok) throw new Error("The question was not accepted")

  const reader = response.body.pipeThrough(new TextDecoderStream()).getReader()
  let rest = ""
  for (;;) {
    const { done, value } = await reader.read()
    if (done) throw new Error("The answer broke off")
    const events = (rest + value).split("\n\n")
    rest = events.pop()
    for (const event of events) {
      const name = event.match(/^event: ?(.*)$/m)?.[1]
      const data = event.match(/^data: ?(.*)$/m)?.[1]
      if (name === "text") onText(JSON.parse(data).text)
      if (name === "done") return
      if (name === "failed") throw new Error(JSON.parse(data).message)
    }
  }
}

// The answer in parts: text, and blocks of code.
export function parts(answer) {
  return answer.split(/^```.*$/m).map((text, index) => ({ code: index % 2 === 1, text: text.replace(/^\n|\n$/g, "") })).filter(part => part.text)
}
