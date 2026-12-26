import { FitAddon } from "@xterm/addon-fit"
import { Terminal } from "@xterm/xterm"

const bytes = new TextEncoder()
const linux = !navigator.platform.startsWith("Mac")

// One terminal and its shell. It lives outside React: drawing the page again must not touch it.
export class Shell {
  constructor(element, { onTitle, onEnd }) {
    this.view = new Terminal({
      fontFamily: "ui-monospace, Menlo, 'DejaVu Sans Mono', monospace",
      fontSize: 13,
      scrollback: 10_000,
      theme: { background: "#151b27", foreground: "#e5ebf5", cursor: "#93b4ff" },
    })
    this.fitting = new FitAddon()
    this.view.loadAddon(this.fitting)
    this.view.open(element)
    this.fitting.fit()
    this.view.attachCustomKeyEventHandler(event => !this.copies(event))

    const { cols, rows } = this.view
    this.socket = new WebSocket(`/terminal?columns=${cols}&rows=${rows}`)
    this.socket.binaryType = "arraybuffer"
    this.socket.onmessage = ({ data }) => {
      if (typeof data === "string") return this.told(JSON.parse(data), onEnd)
      // "ack" says it was drawn. Without it a program that prints without end would fill memory.
      this.view.write(new Uint8Array(data), () => this.send('{"ack":1}'))
    }
    this.view.onData(text => this.send(bytes.encode(text)))
    this.view.onResize(({ cols, rows }) => this.send(JSON.stringify({ resize: [cols, rows] })))
    this.view.onTitleChange(onTitle)

    this.sizes = new ResizeObserver(() => element.offsetParent && this.fitting.fit())
    this.sizes.observe(element)
    this.view.focus()
  }

  // The end of a program is told, not hidden: its last words may matter.
  told({ exit, signal, error }, onEnd) {
    if (exit === 0) return onEnd()
    const reason = error ?? (signal ? `ended by ${signal}` : `ended with ${exit}`)
    this.view.write(`\r\n\x1b[2m[${reason}]\x1b[0m\r\n`)
  }

  send(message) {
    if (this.socket.readyState === WebSocket.OPEN) this.socket.send(message)
  }

  // Ctrl+C belongs to the program, so on Linux copying is Ctrl+Shift+C. Pasting is the browser's own Ctrl+Shift+V.
  copies(event) {
    if (!linux || event.type !== "keydown" || !event.ctrlKey || !event.shiftKey || event.code !== "KeyC") return false
    event.preventDefault()
    document.execCommand("copy")
    return true
  }

  // The last lines, as text.
  screen(lines = 200) {
    const buffer = this.view.buffer.active
    const text = []
    for (let row = Math.max(0, buffer.length - lines); row < buffer.length; row++) {
      text.push(buffer.getLine(row)?.translateToString(true) ?? "")
    }
    return text.join("\n").trimEnd().slice(-20_000)
  }

  // Puts a command at the prompt. It is never run from here: pressing Enter is the person's.
  type(command) {
    this.view.paste(command.replace(/[\x00-\x1f\x7f]/g, ""))
    this.view.focus()
  }

  close() {
    this.sizes.disconnect()
    this.socket.onmessage = null
    this.socket.close()
    this.view.dispose()
  }
}
