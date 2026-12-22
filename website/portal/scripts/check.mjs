// Checks the built portal (dist/): every internal link and #anchor resolves, and every page that pins a toolkit
// shard pins the release its repository's shard.yml holds.

import { existsSync, readFileSync, readdirSync, statSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { DOCS_BASE as BASE } from "../../lib/site.mjs"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const dist = join(portal, "dist")
const problems = []

const walk = dir => readdirSync(dir).flatMap(name => {
  const path = join(dir, name)
  return statSync(path).isDirectory() ? walk(path) : [path]
})

if (!existsSync(dist)) throw new Error("dist/ not found: run npm run build first")
// <project>/crystal-docs/ is crystal docs (scripts/api-docs.sh): its links are the compiler's, not ours.
const pages = walk(dist).filter(path => path.endsWith(".html") && !/^\/[^/]+\/crystal-docs\//.test(path.slice(dist.length)))

// Route -> ids on that page.
const ids = new Map()
const pathOf = file => "/" + file.slice(dist.length + 1).replace(/\.html$/, "").replace(/(^|\/)index$/, "$1")
for (const file of pages) {
  const html = readFileSync(file, "utf8")
  ids.set(pathOf(file), new Set([...html.matchAll(/\sid="([^"]+)"/g)].map(match => match[1])))
}

let links = 0
for (const file of pages) {
  const html = readFileSync(file, "utf8").replace(/<pre[\s\S]*?<\/pre>/g, "")
  const from = pathOf(file)
  for (const [, href] of html.matchAll(/<a [^>]*href="([^"]+)"/g)) {
    if (!href.startsWith(BASE) && !href.startsWith("#")) continue
    links++
    const [path, anchor] = href.startsWith("#") ? [from, href.slice(1)] : href.slice(BASE.length - 1).split("#")
    const target = decodeURI(path.replace(/\.html$/, ""))
    const known = ids.get(target) || ids.get(target.replace(/\/$/, "")) || ids.get(`${target}/`)
    if (!known) {
      if (!existsSync(join(dist, target))) problems.push(`${from}: link to missing page ${href}`)
      continue
    }
    if (anchor && !known.has(decodeURIComponent(anchor))) problems.push(`${from}: link to missing anchor ${href}`)
  }
}

// Cross-project pins: `github: azutoolkit/<repo>` then `version:` in any page.
const generated = JSON.parse(readFileSync(join(portal, ".vitepress", "generated.json"), "utf8"))
const versions = Object.fromEntries(generated.projects.map(p => [p.repo, p.version.split(".").map(Number)]))
const content = join(portal, "content")
for (const file of walk(content).filter(path => path.endsWith(".md"))) {
  const lines = readFileSync(file, "utf8").split("\n")
  lines.forEach((line, index) => {
    const repo = (line.match(/github:\s*azutoolkit\/([\w-]+)\s*$/) || [])[1]
    if (!repo || !versions[repo]) return
    const pin = lines.slice(index + 1, index + 3).map(next => next.match(/^\s*version:\s*["']?\s*(~>|>=|=)?\s*([\d.]+)/)).find(Boolean)
    if (!pin) return
    const [operator = "=", value] = [pin[1], pin[2].split(".").map(Number)]
    const current = versions[repo]
    const compare = (a, b) => (a[0] - b[0]) || ((a[1] || 0) - (b[1] || 0)) || ((a[2] || 0) - (b[2] || 0))
    const ok = operator === ">=" ? compare(value, current) <= 0
      : operator === "~>" && value.length === 2 ? value[0] === current[0] && compare(value, current) <= 0
      : value[0] === current[0] && value[1] === current[1]
    if (!ok) problems.push(`${file.slice(content.length + 1)}:${index + 2}: pins ${repo} ${operator} ${pin[2]}, but ${repo} is ${current.join(".")}`)
  })
}

if (problems.length) {
  console.error(problems.join("\n"))
  console.error(`check: ${problems.length} problem(s)`)
  process.exit(1)
}
console.log(`check: ${pages.length} pages, ${links} internal links and anchors, version pins agree`)
