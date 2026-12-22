// After the build: llms.txt (page index) and llms-full.txt (all pages as Markdown), for the portal and per project.

import { readFileSync, readdirSync, statSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { DOCS_URL } from "../../lib/site.mjs"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const ROOT = DOCS_URL.replace(/\/$/, "")
const generated = JSON.parse(readFileSync(join(portal, ".vitepress", "generated.json"), "utf8"))

const walk = dir => readdirSync(dir).sort().flatMap(name => {
  const path = join(dir, name)
  return statSync(path).isDirectory() ? walk(path) : [path]
})

const pagesOf = slug => walk(join(portal, "content", slug)).filter(path => path.endsWith(".md")).map(path => {
  const text = readFileSync(path, "utf8")
  const body = text.replace(/^---\n[\s\S]*?\n---\n/, "")
  const file = path.slice(join(portal, "content").length + 1)
  return {
    url: `${ROOT}/${file.replace(/(^|\/)index\.md$/, "$1").replace(/\.md$/, "")}`,
    title: (body.match(/^#\s+(.+)$/m) || [, file])[1].trim(),
    description: ((text.match(/^description:\s*"?(.+?)"?\s*$/m) || [])[1] || "").trim(),
    body: body.trim(),
  }
})

const index = (title, sections) => `# ${title}\n\n` + sections.map(([name, pages]) =>
  `## ${name}\n\n` + pages.map(p => `- [${p.title}](${p.url})${p.description ? `: ${p.description}` : ""}`).join("\n")).join("\n\n") + "\n"
const full = pages => pages.map(p => `<!-- ${p.url} -->\n${p.body}`).join("\n\n---\n\n") + "\n"

// Pages in sidebar order; pages the sidebar does not list come last.
const links = items => items.flatMap(item => [item.link, ...links(item.items || [])]).filter(Boolean)
const all = []
for (const project of generated.projects) {
  const order = links(project.sidebar).map(link => `${ROOT}${link}`)
  const rank = page => (order.indexOf(page.url) + 1 || order.length + 1)
  const pages = pagesOf(project.slug).sort((a, b) => rank(a) - rank(b))
  all.push([`${project.name} ${project.version}`, pages])
  writeFileSync(join(portal, "dist", project.slug, "llms.txt"), index(`${project.name} ${project.version}`, [[project.name, pages]]))
  writeFileSync(join(portal, "dist", project.slug, "llms-full.txt"), full(pages))
}
writeFileSync(join(portal, "dist", "llms.txt"), index("Azu Toolkit documentation", all))
writeFileSync(join(portal, "dist", "llms-full.txt"), full(all.flatMap(([, pages]) => pages)))
console.log(`llms: ${all.reduce((n, [, pages]) => n + pages.length, 0)} pages`)
