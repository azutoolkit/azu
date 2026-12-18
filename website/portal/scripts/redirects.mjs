// After the build: redirect pages for the 2021 MkDocs site (dist/_legacy/, which website/deploy.sh copies over
// legacy/ on gh-pages) and redirects.json, the map from every GitBook address to its page here.

import { mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const dist = join(portal, "dist")
const ROOT = "https://azutoolkit.github.io/azu/docs"
const generated = JSON.parse(readFileSync(join(portal, ".vitepress", "generated.json"), "utf8"))
// The GitBook spaces that were published (the other projects linked to GitHub).
const SPACES = { azu: ["azutopia.gitbook.io/azu"], cql: ["azutopia.gitbook.io/cql"], session: ["azutopia.gitbook.io/session", "azutoolkit.gitbook.io/session"] }

const page = target => `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Moved</title>
<link rel="canonical" href="${target}"><meta name="robots" content="noindex">
<meta http-equiv="refresh" content="0; url=${target}"></head>
<body><p>This page moved to <a href="${target}">${target}</a>.</p></body></html>
`

// Longest legacy prefix wins: azu/Azu/Handler/Logger -> azu/Azu/Handler.
const legacy = JSON.parse(readFileSync(join(portal, "redirects", "legacy.json"), "utf8"))
const keys = Object.keys(legacy).sort((a, b) => b.length - a.length)
const legacyPages = readFileSync(join(portal, "redirects", "legacy-pages.txt"), "utf8").split("\n").filter(Boolean)
for (const path of legacyPages) {
  const key = keys.find(prefix => path === prefix || path.startsWith(`${prefix}/`) || prefix === "")
  const out = join(dist, "_legacy", path, "index.html")
  mkdirSync(dirname(out), { recursive: true })
  writeFileSync(out, page(ROOT + legacy[key]))
}

mkdirSync(join(dist, "_legacy"), { recursive: true })
writeFileSync(join(dist, "_legacy", "index.html"), page(`${ROOT}/`))

const map = {}
for (const p of generated.projects) {
  for (const space of SPACES[p.slug] || []) {
    for (const [path, route] of Object.entries(p.gitbook)) map[`https://${space}/${path}`.replace(/\/$/, "")] = ROOT + route
  }
}
writeFileSync(join(dist, "redirects.json"), JSON.stringify(map, null, 2))
console.log(`redirects: ${legacyPages.length} legacy pages, ${Object.keys(map).length} GitBook addresses`)
