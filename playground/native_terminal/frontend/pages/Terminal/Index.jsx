import "@xterm/xterm/css/xterm.css"
import { useEffect, useRef, useState } from "react"
import { Shell } from "../../shell"
import Assistant from "./Assistant"

let made = 0
const tab = () => ({ id: ++made, title: "Shell" })

export default function Index({ key_needed, key_kept, keychain_problem }) {
  const [tabs, setTabs] = useState(() => [tab()])
  const [chosen, setChosen] = useState(tabs[0].id)
  const [assistant, setAssistant] = useState(true)
  const shells = useRef(new Map())
  const active = tabs.some(({ id }) => id === chosen) ? chosen : tabs.at(-1).id

  const open = () => {
    const added = tab()
    setTabs(all => [...all, added])
    setChosen(added.id)
  }
  // The last tab is replaced: a terminal without a shell is of no use.
  const close = id => setTabs(all => (all.length > 1 ? all.filter(one => one.id !== id) : [tab()]))
  const rename = (id, title) => setTabs(all => all.map(one => (one.id === id ? { ...one, title } : one)))

  // What the menu of the window asks for, see src/channels/command_channel.cr.
  const commands = useRef({})
  commands.current = { new_tab: open, close_tab: () => close(active), assistant: () => setAssistant(shown => !shown) }
  useEffect(() => {
    const socket = new WebSocket("/commands")
    socket.onmessage = ({ data }) => commands.current[data]?.()
    return () => socket.close()
  }, [])

  useEffect(() => shells.current.get(active)?.view.focus(), [active])

  return (
    <main className="flex h-screen">
      <section className="flex min-w-0 flex-1 flex-col">
        <nav className="flex items-center gap-1 p-1" aria-label="Terminals">
          {tabs.map(({ id, title }) => (
            <span key={id} className={`join ${id === active ? "" : "opacity-60"}`}>
              <button className="btn btn-sm join-item max-w-48" aria-pressed={id === active} onClick={() => setChosen(id)}>
                <span className="truncate">{title}</span>
              </button>
              <button className="btn btn-sm join-item px-2" aria-label={`Close ${title}`} onClick={() => close(id)}>×</button>
            </span>
          ))}
          <button className="btn btn-sm btn-ghost" aria-label="New tab" onClick={open}>+</button>
          <button className="btn btn-sm btn-ghost ml-auto" aria-pressed={assistant} onClick={() => setAssistant(!assistant)}>
            Assistant
          </button>
        </nav>
        <div className="relative min-h-0 flex-1 bg-[#151b27]">
          {tabs.map(({ id }) => (
            <Screen key={id} shown={id === active} onShell={shell => (shell ? shells.current.set(id, shell) : shells.current.delete(id))}
              onTitle={title => rename(id, title)} onEnd={() => close(id)} />
          ))}
        </div>
      </section>
      {assistant && <Assistant keyNeeded={key_needed} keyKept={key_kept} problem={keychain_problem} shell={() => shells.current.get(active)} />}
    </main>
  )
}

function Screen({ shown, onShell, onTitle, onEnd }) {
  const element = useRef(null)
  const told = useRef({})
  told.current = { onTitle, onEnd }

  useEffect(() => {
    const shell = new Shell(element.current, { onTitle: title => told.current.onTitle(title), onEnd: () => told.current.onEnd() })
    onShell(shell)
    return () => {
      onShell(null)
      shell.close()
    }
  }, [])

  return <div ref={element} className="absolute inset-2" hidden={!shown} />
}
