// Azu website behaviour. No dependencies; every feature is an enhancement of
// markup that already works without it.
(() => {
  "use strict"
  const $ = (selector, root = document) => root.querySelector(selector)
  const $$ = (selector, root = document) => [...root.querySelectorAll(selector)]
  const calm = matchMedia("(prefers-reduced-motion: reduce)").matches
  const text = value => document.createTextNode(value)

  // ---- navigation
  const toggle = $(".nav-toggle")
  const nav = $("#site-nav")
  if (toggle && nav) {
    toggle.addEventListener("click", () => {
      const open = nav.classList.toggle("open")
      toggle.setAttribute("aria-expanded", String(open))
    })
    addEventListener("keydown", event => {
      if (event.key === "Escape" && nav.classList.contains("open")) {
        nav.classList.remove("open")
        toggle.setAttribute("aria-expanded", "false")
        toggle.focus()
      }
    })
  }

  // ---- theme: black by default, paper on request; the choice is kept in
  // localStorage and applied before first paint by the inline script in <head>.
  const themeButton = $(".theme-toggle")
  if (themeButton) {
    const root = document.documentElement
    const meta = $('meta[name="theme-color"]')
    const show = () => {
      const light = root.dataset.theme === "light"
      themeButton.setAttribute("aria-label", light ? "Switch to dark theme" : "Switch to light theme")
      if (meta) meta.content = light ? "#faf8f3" : "#000000"
    }
    themeButton.addEventListener("click", () => {
      const light = root.dataset.theme !== "light"
      if (light) root.dataset.theme = "light"
      else delete root.dataset.theme
      try {
        localStorage.setItem("azu-theme", light ? "light" : "dark")
      } catch (error) {
        // Storage can be refused (private mode): the theme still changes for this page.
      }
      show()
    })
    show()
  }

  // ---- reveal on scroll
  const reveals = $$(".reveal")
  if (calm || !("IntersectionObserver" in window)) {
    reveals.forEach(element => element.classList.add("in"))
  } else {
    const observer = new IntersectionObserver(
      entries => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            entry.target.classList.add("in")
            observer.unobserve(entry.target)
          }
        }
      },
      { rootMargin: "0px 0px -8% 0px", threshold: 0.08 },
    )
    reveals.forEach(element => observer.observe(element))
  }

  // ---- copy buttons on code windows
  for (const box of $$("[data-copy]")) {
    const bar = $(".window-bar", box)
    const code = $("pre.code", box)
    if (!bar || !code || !navigator.clipboard) continue
    const button = document.createElement("button")
    button.type = "button"
    button.className = "copy"
    button.textContent = "Copy"
    button.setAttribute("aria-label", "Copy the code")
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(code.textContent)
        button.textContent = "Copied"
        button.classList.add("done")
      } catch {
        button.textContent = "Press Ctrl+C"
      }
      setTimeout(() => {
        button.textContent = "Copy"
        button.classList.remove("done")
      }, 1600)
    })
    bar.append(button)
  }

  // ---- tabs (the tour)
  for (const group of $$("[data-tabs]")) {
    const tabs = $$('[role="tab"]', group)
    const select = (tab, focus) => {
      for (const other of tabs) {
        const on = other === tab
        other.setAttribute("aria-selected", String(on))
        other.tabIndex = on ? 0 : -1
        document.getElementById(other.getAttribute("aria-controls")).hidden = !on
      }
      if (focus) {
        tab.focus()
        // On a phone the tabs are a strip that scrolls sideways: keep the selected one in view.
        tab.scrollIntoView({ block: "nearest", inline: "nearest" })
      }
    }
    tabs.forEach((tab, index) => {
      tab.addEventListener("click", () => select(tab, false))
      tab.addEventListener("keydown", event => {
        const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[event.key]
        let next = null
        if (step) next = tabs[(index + step + tabs.length) % tabs.length]
        if (event.key === "Home") next = tabs[0]
        if (event.key === "End") next = tabs[tabs.length - 1]
        if (next) {
          event.preventDefault()
          select(next, true)
        }
      })
    })
    select(tabs.find(tab => tab.getAttribute("aria-selected") === "true") || tabs[0], false)
  }

  // ---- benchmark scenario switch
  for (const box of $$("[data-bench-switch]")) {
    const chips = $$("[data-bench-tab]", box)
    const panels = $$("[data-bench-panel]", box)
    const show = id => {
      for (const panel of panels) panel.hidden = panel.id !== id
      for (const chip of chips) chip.setAttribute("aria-pressed", String(chip.dataset.benchTab === id))
    }
    chips.forEach(chip => chip.addEventListener("click", () => show(chip.dataset.benchTab)))
    if (chips.length) show(chips[0].dataset.benchTab)
  }

  // ---- hero: what the GreetEndpoint answers, simulated
  const form = $("[data-try]")
  if (form) {
    const input = $("input", form)
    const out = $("[data-try-out]")
    const steps = Object.fromEntries($$(".flow li").map(item => [item.dataset.step, item]))
    const set = (name, state, label) => {
      steps[name].className = state
      if (label) steps[name].textContent = label
    }
    // The contract in the window above: `validate name, size: 2..30`.
    const respond = name => {
      // Crystal counts characters, not UTF-16 units: an emoji is one.
      const size = [...name].length
      const valid = size >= 2 && size <= 30
      const status = document.createElement("span")
      status.className = `try-status ${valid ? "ok" : "fail"}`
      set("request", "ok")
      if (valid) {
        set("contract", "ok")
        set("call", "ok")
        set("response", "ok", "200")
        status.textContent = "200 OK"
        out.replaceChildren(status, text("\n" + JSON.stringify({ message: `Hello, ${name}!` })))
      } else {
        set("contract", "fail")
        set("call", "skipped")
        set("response", "fail", "422")
        status.textContent = "422 Unprocessable Entity"
        const problem = {
          type: "about:blank",
          title: "Validation Error",
          status: 422,
          detail: "The request could not be processed due to validation errors.",
          errors: { name: ["must be 2 to 30 characters"] },
          instance: "/hello",
        }
        out.replaceChildren(status, text("  call never ran\n" + JSON.stringify(problem)))
      }
    }
    form.addEventListener("submit", event => {
      event.preventDefault()
      respond(input.value)
    })
    // Answer once typing pauses, so a screen reader hears one result and not one per key.
    let pending = 0
    input.addEventListener("input", () => {
      clearTimeout(pending)
      pending = setTimeout(() => respond(input.value), 350)
    })
  }

  // ---- Spark counter illustration
  const counter = $("[data-counter]")
  if (counter) {
    const count = $("[data-count]", counter)
    const wire = $("[data-wire]", counter)
    let value = 0
    const log = (direction, line) => {
      const item = document.createElement("li")
      item.className = `${direction} new`
      item.textContent = `${direction === "up" ? "↑ event" : "↓ patch"}  ${line}`
      wire.append(item)
      while (wire.children.length > 6) wire.firstElementChild.remove()
    }
    for (const button of $$("button[data-by]", counter)) {
      button.addEventListener("click", () => {
        const by = Number(button.dataset.by)
        log("up", by === 1 ? "increment" : `increment by: ${by}`)
        setTimeout(
          () => {
            value += by
            count.textContent = String(value)
            count.classList.remove("bump")
            void count.offsetWidth
            count.classList.add("bump")
            log("down", `<h2>Clicks: ${value}</h2>`)
          },
          calm ? 0 : 140,
        )
      })
    }
  }

  // ---- channel and presence illustration
  const room = $("[data-room]")
  if (room) {
    const clients = $$("[data-client]", room).map(element => ({
      name: element.dataset.client,
      people: $(".people", element),
      messages: $(".msgs", element),
      form: $("form", element),
      input: $("input", element),
    }))
    const present = new Set()
    const push = (client, node) => {
      client.messages.append(node)
      while (client.messages.children.length > 5) client.messages.firstElementChild.remove()
    }
    const line = (who, what) => {
      const item = document.createElement("li")
      const name = document.createElement("b")
      name.textContent = who
      item.append(name, text(` ${what}`))
      return item
    }
    const system = what => {
      const item = document.createElement("li")
      item.className = "sys"
      item.textContent = what
      return item
    }
    const roster = () => {
      for (const client of clients) {
        client.people.replaceChildren(
          ...[...present].map(name => {
            const item = document.createElement("li")
            item.textContent = name
            return item
          }),
        )
      }
    }
    const join = name => {
      present.add(name)
      roster()
      clients.forEach(client => push(client, system(`${name} joined`)))
    }
    const leave = name => {
      present.delete(name)
      roster()
      clients.forEach(client => push(client, system(`${name} left`)))
    }
    const broadcast = (who, what) => clients.forEach(client => push(client, line(who, what)))

    for (const client of clients) {
      client.form.addEventListener("submit", event => {
        event.preventDefault()
        const value = client.input.value.trim()
        if (!value) return
        broadcast(client.name, value)
        client.input.value = ""
      })
    }

    const script = [
      [0, () => join("Ada")],
      [700, () => join("Grace")],
      [1500, () => broadcast("Ada", "is the build green?")],
      [2700, () => broadcast("Grace", "green, shipping it")],
      [4200, () => join("Linus")],
      [7200, () => leave("Linus")],
    ]
    const play = () => script.forEach(([delay, step]) => setTimeout(step, calm ? 0 : delay))
    if ("IntersectionObserver" in window && !calm) {
      const watcher = new IntersectionObserver(entries => {
        if (entries.some(entry => entry.isIntersecting)) {
          watcher.disconnect()
          play()
        }
      })
      watcher.observe(room)
    } else {
      play()
    }
  }
})()
