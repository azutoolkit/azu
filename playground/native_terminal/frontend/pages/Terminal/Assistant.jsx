import { useForm } from "@inertiajs/react"
import { useEffect, useRef, useState } from "react"
import { ask, parts } from "../../ask"

export default function Assistant({ keyNeeded, keyKept, problem, shell }) {
  return (
    <aside className="flex w-96 flex-col gap-3 border-l border-base-300 bg-base-100 p-4" aria-label="Assistant">
      {keyKept || !keyNeeded ? <Questions shell={shell} keyKept={keyKept} /> : <KeyForm problem={problem} />}
    </aside>
  )
}

function KeyForm({ problem }) {
  const { data, setData, put, processing, errors } = useForm({ key: "" })
  const save = event => {
    event.preventDefault()
    // The tabs stay: this page is drawn again, not opened again.
    put("/key", { preserveState: true, onSuccess: () => setData("key", "") })
  }
  return (
    <form className="flex flex-col gap-3" onSubmit={save}>
      <label className="font-semibold" htmlFor="key">Your key for Claude</label>
      <input id="key" type="password" autoComplete="off" className="input w-full" value={data.key} onChange={event => setData("key", event.target.value)} />
      {(errors.key || problem) && <p role="alert" className="text-sm text-error">{errors.key ?? problem}</p>}
      <p className="text-sm text-base-content/70">It is kept in this computer's keychain.</p>
      <button className="btn btn-primary" disabled={processing}>Keep the key</button>
    </form>
  )
}

function Questions({ shell, keyKept }) {
  const [question, setQuestion] = useState("")
  const [withScreen, setWithScreen] = useState(false)
  const [answer, setAnswer] = useState("")
  const [failure, setFailure] = useState(null)
  const [asking, setAsking] = useState(null)
  const { delete: forget } = useForm({})
  const running = useRef(null)
  useEffect(() => () => running.current?.abort(), [])

  const send = async event => {
    event.preventDefault()
    const call = (running.current = new AbortController())
    setAsking(call)
    setAnswer("")
    setFailure(null)
    try {
      await ask(question, withScreen ? shell().screen() : "", { signal: call.signal, onText: text => setAnswer(all => all + text) })
    } catch (error) {
      if (!call.signal.aborted) setFailure(error.message)
    }
    setAsking(null)
  }

  return (
    <>
      <form className="flex flex-col gap-2" onSubmit={send}>
        <label className="font-semibold" htmlFor="question">Ask</label>
        <textarea id="question" rows="3" className="textarea w-full" value={question} onChange={event => setQuestion(event.target.value)} />
        <label className="flex items-center gap-2 text-sm">
          <input type="checkbox" className="checkbox checkbox-sm" checked={withScreen} onChange={event => setWithScreen(event.target.checked)} />
          Send the last 200 lines of this terminal too
        </label>
        {asking
          ? <button type="button" className="btn" onClick={() => asking.abort()}>Stop</button>
          : <button className="btn btn-primary" disabled={!question.trim()}>Ask</button>}
      </form>
      {/* What a model writes is untrusted: it is shown as text, never as HTML. */}
      <div className="min-h-0 flex-1 overflow-y-auto text-sm" aria-live="polite" aria-busy={!!asking}>
        {parts(answer).map((part, index) => (part.code ? <Code key={index} text={part.text} shell={shell} /> : <p key={index} className="my-2 whitespace-pre-wrap">{part.text}</p>))}
        {asking && !answer && <p className="text-base-content/70">Thinking…</p>}
        {failure && <p role="alert" className="text-error">{failure}</p>}
      </div>
      {keyKept && <button className="btn btn-ghost btn-xs self-start" onClick={() => forget("/key", { preserveState: true })}>Forget my key</button>}
    </>
  )
}

function Code({ text, shell }) {
  return (
    <div className="my-2 rounded-box bg-base-200 p-3">
      <pre className="overflow-x-auto">{text}</pre>
      {/* Only one line: a second one would run the first. */}
      {!text.includes("\n") && <button className="btn btn-xs mt-2" onClick={() => shell().type(text)}>Put it in the terminal</button>}
    </div>
  )
}
