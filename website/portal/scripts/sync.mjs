// Reads each project's docs/ and SUMMARY.md, converts the pages, and writes content/ plus .vitepress/generated.json
// (versions and sidebars). DOCS_SOURCES is the directory that holds the repositories (default: next to this azu
// checkout).

import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs"
import { dirname, join, posix, relative, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { convert } from "./convert.mjs"
import { css } from "./tokens.mjs"
import { DOCS_BASE, DOCS_URL, SITE_URL } from "../../lib/site.mjs"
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

function linkRewriter(project, file) {
  return target => {
    if (/^(#|mailto:|tel:)/.test(target)) return target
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
  for (const project of projects) {
    const docs = join(sources, project.repo, "docs")
    if (!existsSync(join(docs, "SUMMARY.md"))) throw new Error(`${docs}/SUMMARY.md not found (set DOCS_SOURCES)`)
    const entries = readSummary(readFileSync(join(docs, "SUMMARY.md"), "utf8"))
    summaries.set(project.slug, entries)
  }

  const generated = { projects: [] }
  const warnings = []
  for (const project of projects) {
    const repo = join(sources, project.repo)
    const docs = join(repo, "docs")
    const shard = readFileSync(join(repo, project.shard || "shard.yml"), "utf8")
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
      const result = convert(readFileSync(path, "utf8"), { rewriteLink: linkRewriter(project, file), base: DOCS_BASE })
      warnings.push(...result.warnings.map(warning => `${project.repo}/docs/${file}: ${warning}`))
      writeFileSync(out, result.text)
    }
    generated.projects.push({
      ...project,
      version,
      start: route(project.slug, entries.find(entry => entry.file !== "README.md")?.file || "README.md"),
      pages: entries.length,
      sidebar: sidebar(project, entries),
    })
  }
  writeFileSync(join(content, "index.md"), overview(generated.projects, summaries))
  // Fonts and the mark come from the website, so both look the same.
  const assets = join(portal, "..", "src", "assets")
  mkdirSync(join(content, "public"), { recursive: true })
  cpSync(join(assets, "fonts"), join(content, "public", "fonts"), { recursive: true })
  cpSync(join(portal, "..", "src", "partials", "mark.svg"), join(content, "public", "mark.svg"))
  for (const mark of ["flint-mark.svg", "flint-mark-dark.svg"]) cpSync(join(assets, "img", mark), join(content, "public", mark))
  mkdirSync(join(portal, ".vitepress", "theme"), { recursive: true })
  writeFileSync(join(portal, ".vitepress", "theme", "tokens.css"), css())
  mkdirSync(join(portal, ".vitepress"), { recursive: true })
  writeFileSync(join(portal, ".vitepress", "generated.json"), JSON.stringify(generated, null, 2))
  for (const warning of warnings) console.warn(`sync: ${warning}`)
  console.log(`sync: ${generated.projects.map(p => `${p.slug} ${p.version} (${p.pages} pages)`).join(", ")}`)
  return generated
}

// The tasks the landing page leads to: [task, project slug, docs/ file]. Each file must be in its SUMMARY.md.
const TASKS = [
  ["Build your first endpoint", "azu", "tutorials/getting-started.md"],
  ["Validate a request", "azu", "how-to/validation/validate-requests.md"],
  ["Query a database", "azu", "how-to/database/query-data.md"],
  ["Build a live component", "azu", "how-to/real-time/build-live-component.md"],
  ["Run background jobs", "azu", "how-to/jobs/background-jobs.md"],
  ["Send email", "azu", "how-to/mail/send-email.md"],
  ["Add OAuth sign-in", "authly", "tutorials/authorization-code-pkce.md"],
  ["Generate a project", "cli", "getting-started/quickstart.md"],
  ["Deploy to production", "azu", "tutorials/deploying-to-production.md"],
  ["Deploy to your own server", "flint", "getting-started.md"],
]

// The three ways in, the same as the tracks of the site's get started page: what it builds, then its pages in order.
const TRACKS = [
  ["Build a high-throughput JSON API", "Typed endpoints, validation and an OpenAPI document.", "api", [
    ["Building a user API", "azu", "tutorials/building-a-user-api.md"],
    ["OpenAPI", "azu", "reference/api/openapi.md"],
  ]],
  ["Build a real-time app with Spark", "Server-rendered components that update in place.", "live", [
    ["Building live components", "azu", "tutorials/building-live-components.md"],
    ["Adding WebSockets", "azu", "tutorials/adding-websockets.md"],
  ]],
  ["Add PostgreSQL, sign-in and jobs", "CQL for data, Authly for identity, JoobQ for background work.", "full", [
    ["Working with databases", "azu", "tutorials/working-with-databases.md"],
    ["OAuth sign-in", "authly", "tutorials/authorization-code-pkce.md"],
    ["Background jobs", "azu", "how-to/jobs/background-jobs.md"],
  ]],
]

// A sidebar group's first page: where "Tutorials" or "Reference" of a project starts.
const firstLink = item => item.link || (item.items || []).map(firstLink).find(Boolean)

// The landing page: the search, one card per project (its sections and API reference) and the tasks people come
// for. Every link stays inside the portal.
export function overview(list, summaries) {
  const cards = list.map(p => {
    const sections = p.sidebar.filter(group => ["Tutorials", "Guides", "Reference", "Concepts"].includes(group.text))
      .map(group => `<a href="${DOCS_BASE.replace(/\/$/, "")}${firstLink(group)}">${group.text}</a>`)
    if (p.api !== false) sections.push(`<a href="${DOCS_URL}${p.slug}/crystal-docs/">API</a>`)
    return `  <article class="kit-card">
    <h3><a class="kit-card-title" href="${DOCS_BASE}${p.slug}/">${p.name}</a> <span class="kit-version">v${p.version}</span></h3>
    <p>${p.tagline}</p>
    <nav aria-label="${p.name} sections">${sections.join("")}</nav>
  </article>`
  }).join("\n")
  const address = (slug, file) => {
    if (!summaries.get(slug)?.some(entry => entry.file === file)) throw new Error(`landing page: ${slug}/docs/${file} is not in its SUMMARY.md`)
    return `${DOCS_BASE.replace(/\/$/, "")}${route(slug, file)}`
  }
  const tasks = TASKS.map(([task, slug, file]) =>
    `  <a class="kit-task" href="${address(slug, file)}"><span>${task}</span><small>${list.find(p => p.slug === slug).name}</small></a>`).join("\n")
  const tracks = TRACKS.map(([title, text, anchor, pages]) => `  <article class="kit-card">
    <h3><a class="kit-card-title" href="${SITE_URL}get-started/#${anchor}">${title}</a></h3>
    <p>${text}</p>
    <nav aria-label="${title}: pages">${pages.map(([label, slug, file]) => `<a href="${address(slug, file)}">${label}</a>`).join("")}</nav>
  </article>`).join("\n")
  const azu = list.find(p => p.slug === "azu")
  const pages = list.reduce((sum, p) => sum + p.pages, 0)
  return `---
title: Documentation
description: Documentation for Azu, CQL, JoobQ, Authly, Session, the Azu CLI, Flint, Authority, Vintage and Northstar Ledger.
layout: page
editLink: false
---

<div class="kit-home">

<header class="kit-hero">
  <p class="kit-eyebrow">Azu Toolkit · ${list.length} projects · ${pages} pages</p>
  <h1>Documentation</h1>
  <p class="kit-lede">Tutorials, guides and reference for the web framework, the ORM, background jobs, authentication, sessions, the command line and deploys. One site, one search.</p>
  <div class="kit-actions">
    <a class="kit-button kit-button-brand" href="${DOCS_BASE.replace(/\/$/, "")}${azu.start}">Get started</a>
    <a class="kit-button" href="${DOCS_BASE}azu/">Azu overview</a>
    <span class="kit-hint">Press <kbd>Ctrl</kbd> <kbd>K</kbd> or <kbd>/</kbd> to search every project</span>
  </div>
</header>

<section aria-labelledby="tracks">
  <h2 id="tracks">From concept to running app</h2>
  <div class="kit-grid">
${tracks}
  </div>
</section>

<section aria-labelledby="projects">
  <h2 id="projects">Projects</h2>
  <div class="kit-grid">
${cards}
  </div>
</section>

<section aria-labelledby="tasks">
  <h2 id="tasks">Common tasks</h2>
  <div class="kit-tasks">
${tasks}
  </div>
</section>

<section class="kit-agents" aria-labelledby="agents">
  <h2 id="agents">For coding agents</h2>
  <p>Every page is also plain Markdown: <a href="${DOCS_BASE}llms.txt">llms.txt</a> lists the pages of all projects, <a href="${DOCS_BASE}llms-full.txt">llms-full.txt</a> holds their text, and each project has its own under <code>/docs/&lt;project&gt;/llms.txt</code>.</p>
</section>

</div>
`
}

if (process.argv[1] === fileURLToPath(import.meta.url)) sync()
