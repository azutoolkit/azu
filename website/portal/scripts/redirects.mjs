// After the build: redirects.json, the map from every GitBook address to its page here.

import { readFileSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const dist = join(portal, "dist")
const ROOT = "https://azutoolkit.github.io/azu/docs"
const generated = JSON.parse(readFileSync(join(portal, ".vitepress", "generated.json"), "utf8"))
// The GitBook spaces that were published (the other projects linked to GitHub).
const SPACES = { azu: ["azutopia.gitbook.io/azu"], cql: ["azutopia.gitbook.io/cql"], session: ["azutopia.gitbook.io/session", "azutoolkit.gitbook.io/session"] }

const map = {}
for (const p of generated.projects) {
  for (const space of SPACES[p.slug] || []) {
    for (const [path, route] of Object.entries(p.gitbook)) map[`https://${space}/${path}`.replace(/\/$/, "")] = ROOT + route
  }
}
writeFileSync(join(dist, "redirects.json"), JSON.stringify(map, null, 2))
console.log(`redirects: ${Object.keys(map).length} GitBook addresses`)
