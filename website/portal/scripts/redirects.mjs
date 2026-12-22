// After the build: the pages that forward an old address of the portal to the page that replaced it.

import { writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { DOCS_URL } from "../../lib/site.mjs"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const dist = join(portal, "dist")
const ROOT = DOCS_URL.replace(/\/$/, "")

const forward = (file, target) => writeFileSync(
  join(dist, file),
  `<!doctype html><meta charset="utf-8"><title>Moved</title><meta name="robots" content="noindex"><link rel="canonical" href="${target}">` +
    `<meta http-equiv="refresh" content="0; url=${target}"><a href="${target}">Moved here</a>`,
)

// Pages that were merged into another: the old address leads to the new page.
const MOVED = { azu: { "how-to/database/define-schema": "how-to/database/run-migrations" } }
// Short addresses: /docs/<name> leads to a page of one project.
const SHORT = { "ai-ready": "azu/how-to/ai/work-with-coding-agents" }

let count = 0
for (const [slug, pages] of Object.entries(MOVED)) {
  for (const [from, to] of Object.entries(pages)) forward(join(slug, `${from}.html`), `${ROOT}/${slug}/${to}`), count++
}
for (const [name, to] of Object.entries(SHORT)) forward(`${name}.html`, `${ROOT}/${to}`), count++
console.log(`redirects: ${count} forwarded addresses`)
