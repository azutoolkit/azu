#!/usr/bin/env node
// Checks the built site (run `node website/build.mjs` first):
//   - every internal link, asset and #anchor resolves
//   - every link into this repository on GitHub points at a file that exists
//   - no page loads anything from another host
//   - every code snippet is, character for character, code the README shows
//     (README examples are compiled in CI), except the ones listed in OWN
//   - every address that moved forwards to its new page
//   - no page names another web, API or UI framework: Azu is described by what it does.

import { readFileSync, readdirSync, existsSync, statSync } from "node:fs"
import { dirname, join, relative } from "node:path"
import { fileURLToPath } from "node:url"
import { MOVED } from "./lib/apps.mjs"
import { BASE_PATH, CUSTOM_DOMAIN, SITE_URL } from "./lib/site.mjs"

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, "..")
const site = join(here, "_site")
const BLOB = "https://github.com/azutoolkit/azu/blob/master/"
// Snippets that are not README code: commands of this repository's own scripts,
// and the shard.yml whose version constraint the build fills in.
const OWN = new Set(["bench.sh", "shard.yml"])

// Names that must not appear in a page's text or metadata, as whole words with this capitalisation. Names that are
// also ordinary words ("Express", "Remix") are listed only in the form that cannot be mistaken.
const FRAMEWORKS = /\b(?:Kemal|Lucky|Athena|Amber|Marten|Rails|Sinatra|Hanami|Hotwire|Django|Flask|FastAPI|Starlette|Laravel|Livewire|Symfony|Phoenix|LiveView|Next\.js|Nuxt|NestJS|Express\.js|Fastify|Hono|React|Preact|Vue|Svelte|SvelteKit|SolidJS|Angular|Ember\.js|htmx|HTMX|Alpine\.js|Astro|Axum|Actix|Leptos|Spring Boot|Quarkus|Micronaut|Blazor|ASP\.NET)\b/g

const problems = []
const walk = dir => readdirSync(dir, { withFileTypes: true }).flatMap(entry => (entry.isDirectory() ? walk(join(dir, entry.name)) : [join(dir, entry.name)]))
if (!existsSync(site)) {
  console.error("website/_site does not exist: run node website/build.mjs first")
  process.exit(2)
}

const pages = walk(site).filter(file => file.endsWith(".html"))
const ids = new Map(pages.map(file => [file, new Set([...readFileSync(file, "utf8").matchAll(/\sid="([^"]+)"/g)].map(match => match[1]))]))

for (const file of pages) {
  const html = readFileSync(file, "utf8")
  const name = relative(site, file)
  const absolute = name === "404.html"
  for (const [, attribute, raw] of html.matchAll(/\s(href|src)="([^"]*)"/g)) {
    const url = raw.replace(/&amp;/g, "&")
    if (url.startsWith(BLOB)) {
      const path = url.slice(BLOB.length).split("#")[0]
      if (!existsSync(join(repo, path))) problems.push(`${name}: ${url} is not a file in this repository`)
      continue
    }
    if (/^(https?:|mailto:)/.test(url)) {
      if (attribute === "src") problems.push(`${name}: loads ${url} from another host`)
      continue
    }
    let [path, anchor] = url.split("#")
    if (absolute && path !== "") {
      if (!path.startsWith(BASE_PATH)) problems.push(`${name}: ${url} must be absolute (the 404 page is served for any path)`)
      path = path.slice(BASE_PATH.length)
    }
    let target = path === "" ? file : join(absolute ? site : dirname(file), path)
    if (existsSync(target) && statSync(target).isDirectory()) target = join(target, "index.html")
    if (!existsSync(target)) {
      problems.push(`${name}: ${url} does not exist`)
      continue
    }
    if (anchor && target.endsWith(".html") && !ids.get(target).has(anchor)) problems.push(`${name}: ${url} has no such anchor`)
  }
  for (const [, id] of html.matchAll(/aria-(?:controls|labelledby|describedby)="([^"]+)"/g)) {
    if (!ids.get(file).has(id)) problems.push(`${name}: aria reference to missing id ${id}`)
  }
  for (const [, id] of html.matchAll(/<use href="#([^"]+)"/g)) {
    if (!ids.get(file).has(id)) problems.push(`${name}: icon ${id} is not in the sprite`)
  }
  if (/<link[^>]+href="https?:[^"]+"[^>]+rel="stylesheet"|<link[^>]+rel="stylesheet"[^>]+href="https?:/.test(html)) problems.push(`${name}: stylesheet from another host`)
  if (/github\.com\/azutoolkit\/azu\/(?:blob|tree)\/master\/docs\//.test(html)) problems.push(`${name}: a documentation link goes to GitHub; use {{doc docs/<file>.md}} so it goes to the docs portal`)
  const words = html.replace(/<script(?! type="application\/ld\+json")[\s\S]*?<\/script>/g, "")
  for (const found of new Set(words.match(FRAMEWORKS) || [])) problems.push(`${name}: names ${found}; the site describes Azu without naming other frameworks`)
  if (/\{\{/.test(html.replace(/<pre[\s\S]*?<\/pre>/g, ""))) problems.push(`${name}: an unrendered {{...}} is left`)
}

for (const file of walk(join(site, "assets")).filter(file => /\.(css|js)$/.test(file))) {
  const source = readFileSync(file, "utf8")
  if (/url\(\s*["']?https?:|@import|fetch\(|XMLHttpRequest|WebSocket\(/.test(source)) problems.push(`${relative(site, file)}: reaches for another host`)
}

// Each deploy replaces the whole branch, so the built site must carry the domain GitHub Pages serves it at.
if (CUSTOM_DOMAIN && (!existsSync(join(site, "CNAME")) || readFileSync(join(site, "CNAME"), "utf8").trim() !== CUSTOM_DOMAIN)) {
  problems.push(`CNAME must hold ${CUSTOM_DOMAIN}, or the deploy removes the custom domain`)
}

// An address that moved leads to its new page, and search engines are told so.
for (const [from, to] of Object.entries(MOVED)) {
  const file = join(site, from, "index.html")
  const html = existsSync(file) ? readFileSync(file, "utf8") : ""
  const refresh = html.match(/http-equiv="refresh" content="0; url=([^"]+)"/)?.[1]
  if (!refresh || join(dirname(file), refresh) !== join(site, to)) problems.push(`${from} must forward to ${to}`)
  if (!html.includes(`rel="canonical" href="${SITE_URL}${to}"`)) problems.push(`${from} must name ${to} as its canonical address`)
  if (readFileSync(join(site, "sitemap.xml"), "utf8").includes(`${SITE_URL}${from}<`)) problems.push(`${from} moved, so it must not be in the sitemap`)
}

const readme = readFileSync(join(repo, "README.md"), "utf8")
// src/snippets/toolkit holds code from the other projects' READMEs, which are not checked out here, and
// src/snippets/site code written for the site (README.md here says how it was compiled and run).
for (const name of readdirSync(join(here, "src", "snippets"))) {
  if (OWN.has(name) || name === "toolkit" || name === "site") continue
  const snippet = readFileSync(join(here, "src", "snippets", name), "utf8")
  if (!readme.includes(snippet)) problems.push(`src/snippets/${name} is no longer code the README shows: update one of them`)
}

if (problems.length) {
  console.error(problems.join("\n"))
  console.error(`\n${problems.length} problem(s)`)
  process.exit(1)
}
console.log(`website: ${pages.length} pages checked, 0 problems`)
