// A small build-time highlighter: enough for the snippets on the site.
// Each language is a list of [class, sticky regex]; the first match wins.

export function escapeHtml(text) {
  return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;")
}

const CRYSTAL_KEYWORDS =
  "require|module|include|extend|struct|class|def|end|do|if|else|elsif|unless|private|protected|getter|property|return|self|nil|true|false|case|when|raise|rescue|yield|abstract|macro|puts"
const CRYSTAL_DSL = "get|post|put|patch|delete|ws|validate|prop|state|event|mountable|content_type|subscribe|broadcast|presence_updates|track_presence"

const LANGUAGES = {
  cr: [
    ["c", /#(?!\{).*/y],
    ["s", /"(?:\\.|[^"\\])*"/y],
    ["y", /(?<![:\w]):[a-zA-Z_]\w*[?!]?/y],
    ["v", /@\w+/y],
    ["n", /\b\d[\d_]*(?:\.\d+)?\b/y],
    ["f", /(?<=\bdef\s+)(?:self\.)?[a-z_]\w*[?!=]?/y],
    ["t", /\b[A-Z]\w*\b/y],
    ["k", new RegExp(`\\b(?:${CRYSTAL_KEYWORDS})\\b(?![?!:])`, "y")],
    ["d", new RegExp(`(?<=^[ \\t]*)(?:${CRYSTAL_DSL})\\b(?![?!:(.])`, "my")],
    ["d", /(?<=^[ \t]*)(?:expects|ensures|invariant)\b/my],
  ],
  sh: [
    ["c", /(?<=^|\s)#.*/my],
    ["s", /"(?:\\.|[^"\\])*"|'[^']*'/y],
    ["d", /(?<=^[ \t]*)[a-z][\w.-]*/my],
    ["y", /(?<=\s)--?[a-zA-Z][\w-]*/y],
    ["v", /\$\w+/y],
  ],
  jinja: [
    ["c", /\{#[\s\S]*?#\}/y],
    ["k", /\{\{|\}\}|\{%|%\}/y],
    ["s", /"(?:\\.|[^"\\])*"/y],
    ["f", /\b[a-z_]\w*(?=\()/y],
  ],
  json: [
    ["v", /"(?:\\.|[^"\\])*"(?=\s*:)/y],
    ["s", /"(?:\\.|[^"\\])*"/y],
    ["n", /-?\b\d+(?:\.\d+)?\b/y],
    ["k", /\b(?:true|false|null)\b/y],
  ],
  yml: [
    ["c", /#.*/y],
    ["s", /"(?:\\.|[^"\\])*"/y],
    ["v", /(?<=^[ \t]*)[\w.-]+(?=:)/my],
    ["n", /(?<=:\s)[~>=\d][\w .~>=-]*$/my],
  ],
  txt: [["c", /#.*/y]],
}

export function highlight(code, lang) {
  const rules = LANGUAGES[lang]
  if (!rules) throw new Error(`no highlighter for "${lang}"`)
  let html = ""
  let plain = ""
  let at = 0
  scan: while (at < code.length) {
    for (const [name, regex] of rules) {
      regex.lastIndex = at
      const match = regex.exec(code)
      if (match && match[0].length > 0) {
        html += escapeHtml(plain) + `<span class="tok-${name}">${escapeHtml(match[0])}</span>`
        plain = ""
        at += match[0].length
        continue scan
      }
    }
    plain += code[at++]
  }
  return html + escapeHtml(plain)
}
