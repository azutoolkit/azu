// The docs' block tags (`{% hint %}`, `{% tabs %}`, ...) -> VitePress Markdown.
//
// Code fences are copied untouched (Jinja `{% if %}` in a template example stays). Outside them:
// hint -> ::: container, tabs/tab -> <Tabs>/<Tab>, stepper/step -> numbered steps, code title -> fence title,
// content-ref -> link card, raw -> dropped. `{{` and tags that are not HTML are escaped so Vue does not compile them,
// and every link goes through `rewriteLink`. VitePress adds the site's base to Markdown links only: the address of an
// HTML `<a href>` within the portal gets `base` here.

const HINTS = { info: "info", success: "tip", tip: "tip", warning: "warning", danger: "danger" }

const HTML = new Set(("a abbr b blockquote br caption code col colgroup dd del details div dl dt em figcaption figure " +
  "h1 h2 h3 h4 h5 h6 hr i img input ins kbd li mark ol p picture pre q s samp section small source span strong sub " +
  "summary sup table tbody td tfoot th thead tr u ul var video iframe svg path Tabs Tab").split(" "))

const LAYOUT_KEYS = new Set(["layout", "icon", "cover", "coverY", "hidden"])

const attr = (tag, name) => (tag.match(new RegExp(`${name}\\s*=\\s*"([^"]*)"`)) || [])[1]
const escapeAttr = text => text.replace(/&/g, "&amp;").replace(/"/g, "&quot;")

// `description: Deploy from render.yaml: one service` is not YAML (a plain scalar cannot hold ": "), and one such
// page stops the whole build: a one-line value that YAML would misread is quoted.
function plainScalar(line) {
  const pair = line.match(/^([A-Za-z_][\w-]*):[ \t]+(.*\S)\s*$/)
  if (!pair || /^["'|>\[{&*!]/.test(pair[2]) || !/: | #|:$/.test(pair[2])) return line
  return `${pair[1]}: ${JSON.stringify(pair[2])}`
}

// Front matter without the keys VitePress reads differently (a `layout:` object would break its `layout`).
function frontMatter(text) {
  const match = text.match(/^---\n([\s\S]*?)\n---\n/)
  if (!match) return { head: "", body: text }
  const kept = []
  let skipping = false
  for (const line of match[1].split("\n")) {
    const key = line.match(/^([A-Za-z_][\w-]*):/)
    if (key) skipping = LAYOUT_KEYS.has(key[1])
    else if (!/^\s/.test(line)) skipping = false
    if (!skipping) kept.push(key ? plainScalar(line) : line)
  }
  const head = kept.some(line => line.trim()) ? `---\n${kept.join("\n")}\n---\n` : ""
  return { head, body: text.slice(match[0].length) }
}

// Escapes what Vue would compile and rewrites links, outside inline code spans.
export function inline(line, rewriteLink, base = "/") {
  const withBase = target => (/^\/(?!\/)/.test(target) && !target.startsWith(base) ? base + target.slice(1) : target)
  return line.split(/(`+[^`]*`+)/).map((part, index) => {
    if (index % 2) return part
    return part
      .replace(/\{\{/g, "&#123;&#123;")
      .replace(/<(\/?)([A-Za-z][\w-]*)(?=[\s>/])/g, (whole, slash, name) => (HTML.has(name) ? whole : `&lt;${slash}${name}`))
      .replace(/(\]\()(<[^>]+>|[^)\s]+)((?:\s+"[^"]*")?\))/g, (whole, open, target, close) =>
        `${open}${rewriteLink(target.replace(/^<|>$/g, ""))}${close}`)
      .replace(/^(\s*\[[^\]]+\]:\s+)(\S+)/, (whole, open, target) => `${open}${rewriteLink(target)}`)
      .replace(/(\bsrc=")([^"]+)(")/g, (whole, open, target, close) => `${open}${rewriteLink(target)}${close}`)
      .replace(/(\bhref=")([^"]+)(")/g, (whole, open, target, close) => `${open}${withBase(rewriteLink(target))}${close}`)
  }).join("")
}

export function convert(text, { rewriteLink = target => target, base = "/" } = {}) {
  const { head, body } = frontMatter(text.replace(/\r\n/g, "\n"))
  const out = []
  const warnings = []
  let fence = null // the opening run of backticks or tildes
  let pendingCode = null // {title, lineNumbers} from {% code %}

  body.split("\n").forEach((line, index) => {
    const fenceMatch = line.match(/^(\s*)(`{3,}|~{3,})(.*)$/)
    if (fence) {
      out.push(line)
      if (fenceMatch && fenceMatch[2][0] === fence[0] && fenceMatch[2].length >= fence.length && !fenceMatch[3].trim()) fence = null
      return
    }
    if (fenceMatch) {
      fence = fenceMatch[2]
      let info = fenceMatch[3].trim()
      if (pendingCode) {
        const [lang = "", ...rest] = info.split(/\s+/)
        info = [lang || "text", pendingCode.title ? `[${pendingCode.title}]` : "", pendingCode.lineNumbers ? ":line-numbers" : "", ...rest]
          .filter(Boolean).join(" ")
        pendingCode = null
      }
      out.push(`${fenceMatch[1]}${fence}${info}`)
      return
    }

    const tag = line.match(/^(\s*)\{%-?\s*(\/?[\w-]+)([^%]*?)-?%\}\s*$/)
    if (!tag) {
      out.push(inline(line, rewriteLink, base))
      return
    }
    const [, indent, name, rest] = tag
    switch (name) {
      case "hint":
        out.push(`${indent}::: ${HINTS[attr(rest, "style")] || "info"}`)
        break
      case "endhint":
        out.push(`${indent}:::`)
        break
      case "tabs":
        out.push(`${indent}<Tabs>`, "")
        break
      case "tab":
        out.push(`${indent}<Tab title="${escapeAttr(attr(rest, "title") || "")}">`, "")
        break
      case "endtab":
        out.push("", `${indent}</Tab>`, "")
        break
      case "endtabs":
        out.push("", `${indent}</Tabs>`, "")
        break
      case "stepper":
        out.push(`${indent}<div class="steps">`, "")
        break
      case "step":
        out.push(`${indent}<div class="step">`, "")
        break
      case "endstep":
      case "endstepper":
        out.push("", `${indent}</div>`, "")
        break
      case "code":
        pendingCode = { title: attr(rest, "title"), lineNumbers: attr(rest, "lineNumbers") === "true" }
        break
      case "endcode":
      case "raw":
      case "endraw":
        break
      case "content-ref":
        out.push(`${indent}<div class="content-ref">`, "")
        break
      case "endcontent-ref":
        out.push("", `${indent}</div>`, "")
        break
      default:
        warnings.push(`line ${index + 1}: unknown block {% ${name} %}`)
        out.push(inline(line, rewriteLink, base))
    }
  })

  return { text: head + out.join("\n"), warnings }
}
