// Reads each project's docs/ and SUMMARY.md, converts the pages, and writes content/ plus .vitepress/generated.json
// (versions and sidebars). DOCS_SOURCES is the directory that holds the repositories (default: next to this azu
// checkout).

import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs"
import { dirname, join, posix, relative, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { convert } from "./convert.mjs"
import { css } from "./tokens.mjs"
import { GROUPS, MODULE_ORDER, azuModule, groupOf, projects } from "../projects.mjs"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const sources = resolve(process.env.DOCS_SOURCES || join(portal, "..", "..", ".."))
const content = join(portal, "content")
const GITHUB = "https://github.com/azutoolkit"

const slugify = text => text.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "")

// docs/<file> -> the portal route of that page.
export function route(slug, file) {
  const path = file.replace(/\.md$/, "")
  if (/(^|\/)README$/.test(path)) return `/${slug}/${path.replace(/README$/, "")}`
  return `/${slug}/${path}`
}

// SUMMARY.md -> [{section, subsection, depth, title, file}] in order.
export function readSummary(text) {
  const entries = []
  let section = ""
  let subsection = ""
  for (const line of text.split("\n")) {
    const heading = line.match(/^(#{2,3})\s+(.+?)\s*$/)
    if (heading) {
      if (heading[1] === "##") [section, subsection] = [heading[2], ""]
      else subsection = heading[2]
      continue
    }
    const item = line.match(/^(\s*)[*-]\s+\[([^\]]+)\]\(([^)#\s]+\.md)[^)]*\)/)
    if (item) entries.push({ section, subsection, depth: Math.floor(item[1].replace(/\t/g, "  ").length / 2), title: item[2], file: item[3] })
  }
  return entries
}

// The address GitBook gives a page: the slug of its `##` section, then the file name (website/lib/docs.mjs).
export function gitbookPaths(entries) {
  const paths = new Map()
  for (const { section, file } of entries) {
    const name = posix.basename(file, ".md")
    const prefix = section ? slugify(section) : ""
    const path = name === "README" ? (prefix ? `${prefix}/${slugify(posix.basename(posix.dirname(file)))}` : "") : `${prefix ? prefix + "/" : ""}${name}`
    if (!paths.has(path)) paths.set(path.replace(/^\/|\/$/g, ""), file)
  }
  return paths
}

const DIATAXIS = /^(start here|getting started|tutorials?|how-?to guides?|guides|reference|concepts|explanation)$/i

function sidebar(project, entries) {
  const groups = new Map(GROUPS.map(name => [name, []]))
  const containers = new Map() // "group/section/subsection" -> items array
  const stack = [] // per depth: the item that children attach to

  const containerFor = (group, section, subsection) => {
    const key = `${group}/${section}/${subsection}`
    if (containers.has(key)) return containers.get(key)
    let items = groups.get(group)
    if (section && !DIATAXIS.test(section) && group === "Guides") {
      let sub = items.find(item => item.text === section && !item.link)
      if (!sub) items.push((sub = { text: section, collapsed: true, items: [] }))
      items = sub.items
    }
    if (subsection) {
      let sub = items.find(item => item.text === subsection && !item.link)
      if (!sub) items.push((sub = { text: subsection, collapsed: true, items: [] }))
      items = sub.items
    }
    containers.set(key, items)
    return items
  }

  for (const entry of entries) {
    const group = entry.section ? groupOf(entry.section) : "Start"
    const item = { text: entry.title, link: route(project.slug, entry.file) }
    if (entry.depth > 0 && stack[entry.depth - 1]) {
      const parent = stack[entry.depth - 1]
      ;(parent.items ||= []).push(item)
      parent.collapsed = true
    } else {
      containerFor(group, entry.section, entry.subsection).push(item)
    }
    stack[entry.depth] = item
    stack.length = entry.depth + 1
  }

  // Azu: guides and reference grouped by module.
  if (project.slug === "azu") {
    for (const name of ["Guides", "Reference"]) {
      const byModule = new Map(MODULE_ORDER.map(module => [module, []]))
      for (const item of groups.get(name)) byModule.get(azuModule(item.link.replace("/azu/", "")))?.push(item)
      groups.set(name, [...byModule].filter(([, items]) => items.length).map(([text, items]) => ({ text, collapsed: true, items })))
    }
  }

  // A group holding one overview page with children (joobq, authly) becomes that page's group.
  return [...groups].filter(([, items]) => items.length).map(([text, items]) => {
    if (items.length === 1 && items[0].link && items[0].items) return { text, link: items[0].link, collapsed: false, items: items[0].items }
    return { text, collapsed: text === "More", items }
  })
}

function walk(dir) {
  return readdirSync(dir).flatMap(name => {
    const path = join(dir, name)
    if (name === "node_modules" || name === ".vitepress") return []
    return statSync(path).isDirectory() ? walk(path) : [path]
  })
}

function linkRewriter(project, file, gitbook) {
  const bySpace = { "azu-cli": "cli", azu_cli: "cli" }
  return target => {
    if (/^(#|mailto:|tel:)/.test(target)) return target
    const gb = target.match(/^https?:\/\/(?:azutopia|azutoolkit)\.gitbook\.io\/([^/#?]+)\/?([^#?]*)(#.*)?$/)
    if (gb) {
      const slug = bySpace[gb[1]] || gb[1]
      const map = gitbook.get(slug)
      if (!map) return target
      const page = map.get(gb[2].replace(/\/$/, ""))
      return page ? route(slug, page) : `/${slug}/`
    }
    const gh = target.match(/^https:\/\/github\.com\/azutoolkit\/([^/]+)\/(?:blob|tree)\/[^/]+\/docs\/([^#]+?\.md)(#.*)?$/)
    if (gh) {
      const other = projects.find(p => p.repo === gh[1])
      return other ? route(other.slug, gh[2]) + (gh[3] || "") : target
    }
    if (/^[a-z][a-z0-9+.-]*:/i.test(target) || target.startsWith("/")) return target
    const [path, anchor = ""] = target.split(/(?=#)/)
    const resolved = posix.normalize(posix.join(posix.dirname(file), decodeURI(path)))
    if (resolved.startsWith("../")) {
      const inRepo = resolved.replace(/^\.\.\//, "")
      const kind = /\.(png|jpe?g|gif|svg|webp)$/i.test(inRepo) ? "raw" : "blob"
      return kind === "raw"
        ? `https://raw.githubusercontent.com/azutoolkit/${project.repo}/${project.branch || "master"}/${inRepo}`
        : `${GITHUB}/${project.repo}/blob/${project.branch || "master"}/${inRepo}${anchor}`
    }
    if (resolved.endsWith(".md")) return route(project.slug, resolved) + anchor
    // A bare relative asset path is a module import for Vite; it must start with "./".
    return /^\.\.?\//.test(target) ? target : `./${target}`
  }
}

export function sync() {
  rmSync(content, { recursive: true, force: true })
  mkdirSync(content, { recursive: true })
  const summaries = new Map()
  const gitbook = new Map()
  for (const project of projects) {
    const docs = join(sources, project.repo, "docs")
    if (!existsSync(join(docs, "SUMMARY.md"))) throw new Error(`${docs}/SUMMARY.md not found (set DOCS_SOURCES)`)
    const entries = readSummary(readFileSync(join(docs, "SUMMARY.md"), "utf8"))
    summaries.set(project.slug, entries)
    gitbook.set(project.slug, gitbookPaths(entries))
  }

  const generated = { projects: [] }
  const warnings = []
  for (const project of projects) {
    const repo = join(sources, project.repo)
    const docs = join(repo, "docs")
    const shard = readFileSync(join(repo, "shard.yml"), "utf8")
    const version = (shard.match(/^version:\s*["']?([\d.]+)/m) || [])[1]
    const entries = summaries.get(project.slug)
    const target = join(content, project.slug)
    for (const path of walk(docs)) {
      const file = relative(docs, path).split("\\").join("/")
      if (file === "SUMMARY.md" || file.startsWith(".")) continue
      const out = join(target, file.replace(/(^|\/)README\.md$/, "$1index.md"))
      mkdirSync(dirname(out), { recursive: true })
      if (!file.endsWith(".md")) {
        cpSync(path, out)
        continue
      }
      const result = convert(readFileSync(path, "utf8"), { rewriteLink: linkRewriter(project, file, gitbook) })
      warnings.push(...result.warnings.map(warning => `${project.repo}/docs/${file}: ${warning}`))
      writeFileSync(out, result.text)
    }
    generated.projects.push({
      ...project,
      version,
      start: route(project.slug, entries.find(entry => entry.file !== "README.md")?.file || "README.md"),
      pages: entries.length,
      sidebar: sidebar(project, entries),
      gitbook: Object.fromEntries([...gitbook.get(project.slug)].map(([path, file]) => [path, route(project.slug, file)])),
    })
  }
  writeFileSync(join(content, "index.md"), overview(generated.projects))
  // Fonts and the mark come from the website, so both look the same.
  const assets = join(portal, "..", "src", "assets")
  mkdirSync(join(content, "public"), { recursive: true })
  cpSync(join(assets, "fonts"), join(content, "public", "fonts"), { recursive: true })
  cpSync(join(portal, "..", "src", "partials", "mark.svg"), join(content, "public", "mark.svg"))
  mkdirSync(join(portal, ".vitepress", "theme"), { recursive: true })
  writeFileSync(join(portal, ".vitepress", "theme", "tokens.css"), css())
  mkdirSync(join(portal, ".vitepress"), { recursive: true })
  writeFileSync(join(portal, ".vitepress", "generated.json"), JSON.stringify(generated, null, 2))
  for (const warning of warnings) console.warn(`sync: ${warning}`)
  console.log(`sync: ${generated.projects.map(p => `${p.slug} ${p.version} (${p.pages} pages)`).join(", ")}`)
  return generated
}

// The landing page: one card per project and the tasks people come for.
function overview(list) {
  const cards = list.map(p => `  <a class="kit-card" href="${p.slug}/"><strong>${p.name}</strong> <span class="kit-version">v${p.version}</span><span>${p.tagline}</span></a>`).join("\n")
  return `---
title: Azu Toolkit documentation
description: Documentation for Azu, CQL, JoobQ, JoobQUI, Authly, Session, the Azu CLI and Vintage.
layout: doc
aside: false
prev: false
next: false
---

# Azu Toolkit documentation

<div class="kit-grid">
${cards}
</div>

## Common tasks

| Task | Guide |
|---|---|
| Create an endpoint | [Create an endpoint](/azu/how-to/endpoints/create-endpoint) |
| Validate a request | [Validate requests](/azu/how-to/validation/validate-requests) |
| Query a database | [Query data with CQL](/azu/how-to/database/query-data) |
| Build a live component | [Build a live component](/azu/how-to/real-time/build-live-component) |
| Run background jobs | [Run background jobs](/azu/how-to/jobs/background-jobs) |
| Send email | [Send email](/azu/how-to/mail/send-email) |
| Deploy | [Deploying to production](/azu/tutorials/deploying-to-production) |
`
}

if (process.argv[1] === fileURLToPath(import.meta.url)) sync()
