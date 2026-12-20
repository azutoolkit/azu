// After the build: redirects.json, the map from every GitBook address to its page here.

import { readFileSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { DOCS_URL } from "../../lib/site.mjs"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const dist = join(portal, "dist")
const ROOT = DOCS_URL.replace(/\/$/, "")
const generated = JSON.parse(readFileSync(join(portal, ".vitepress", "generated.json"), "utf8"))
// The GitBook spaces that were published (the other projects linked to GitHub).
const SPACES = { azu: ["azutopia.gitbook.io/azu"], cql: ["azutopia.gitbook.io/cql"], session: ["azutopia.gitbook.io/session", "azutoolkit.gitbook.io/session"] }

const map = {}
for (const p of generated.projects) {
  for (const space of SPACES[p.slug] || []) {
    for (const [path, route] of Object.entries(p.gitbook)) map[`https://${space}/${path}`.replace(/\/$/, "")] = ROOT + route
  }
}
// Pages that were merged into another: their GitBook address and their old address here lead to the new page.
const MOVED = { azu: { "how-to/database/define-schema": "how-to/database/run-migrations" } }
for (const [slug, pages] of Object.entries(MOVED)) {
  for (const [from, to] of Object.entries(pages)) {
    const target = `${ROOT}/${slug}/${to}`
    for (const space of SPACES[slug] || []) map[`https://${space}/${from}`] = target
    const html = `<!doctype html><meta charset="utf-8"><title>Moved</title><link rel="canonical" href="${target}">` +
      `<meta http-equiv="refresh" content="0; url=${target}"><a href="${target}">Moved here</a>`
    writeFileSync(join(dist, slug, `${from}.html`), html)
  }
}
// Short addresses: /docs/<name> leads to a page of one space.
const SHORT = { "ai-ready": "azu/how-to/ai/work-with-coding-agents" }
for (const [name, to] of Object.entries(SHORT)) {
  const target = `${ROOT}/${to}`
  writeFileSync(
    join(dist, `${name}.html`),
    `<!doctype html><meta charset="utf-8"><title>Moved</title><meta name="robots" content="noindex"><link rel="canonical" href="${target}">` +
      `<meta http-equiv="refresh" content="0; url=${target}"><a href="${target}">Moved here</a>`,
  )
}
writeFileSync(join(dist, "redirects.json"), JSON.stringify(map, null, 2))
console.log(`redirects: ${Object.keys(map).length} GitBook addresses`)
