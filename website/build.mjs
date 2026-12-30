#!/usr/bin/env node
// Builds the Azu website: website/src -> website/_site. No dependencies.
//
//   node website/build.mjs            # build
//   node website/build.mjs --serve    # build, then serve _site on http://127.0.0.1:4173/
//
// What it does: joins pages with the layout and partials, highlights code
// snippets, computes the benchmark charts from benchmark/snapshots/*.json and
// stamps the version from shard.yml.

import { readFileSync, writeFileSync, mkdirSync, rmSync, readdirSync, cpSync, existsSync, statSync } from "node:fs"
import { dirname, join, extname } from "node:path"
import { fileURLToPath } from "node:url"
import { createServer } from "node:http"
import { highlight, escapeHtml } from "./lib/highlight.mjs"
import { benchmarks } from "./lib/benchmarks.mjs"
import { features } from "./lib/features.mjs"
import * as apps from "./lib/apps.mjs"
import * as toolkit from "./lib/toolkit.mjs"
import { docs } from "./lib/docs.mjs"
import * as shots from "./lib/shots.mjs"
import { SITE_URL, BASE_PATH, DOCS_URL, CUSTOM_DOMAIN } from "./lib/site.mjs"

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, "..")
const src = join(here, "src")
const out = join(here, "_site")

const REPO_URL = "https://github.com/azutoolkit/azu"

const read = path => readFileSync(path, "utf8")
const version = (read(join(repo, "shard.yml")).match(/^version:\s*(\S+)/m) || [])[1]
if (!version) throw new Error("no version in shard.yml")
const crystal = (read(join(repo, "shard.yml")).match(/^crystal:\s*['"]?>=\s*([\d.]+)/m) || [])[1]
if (!crystal) throw new Error("no crystal version in shard.yml")

const partials = Object.fromEntries(
  readdirSync(join(src, "partials")).map(name => [name.replace(/\.[^.]+$/, ""), read(join(src, "partials", name)).trimEnd()]),
)
const bench = benchmarks(join(repo, "benchmark", "snapshots"))
// Documentation links go to the docs portal (website/portal); lib/docs.mjs knows each page's address there.
const docPages = docs(repo, DOCS_URL)
const featureList = features(repo, `${REPO_URL}/blob/master`, docPages)

function frontMatter(source) {
  const match = source.match(/^<!--\n([\s\S]*?)\n-->\n/)
  if (!match) throw new Error("page without front matter")
  const meta = {}
  for (const line of match[1].split("\n")) {
    const at = line.indexOf(":")
    if (at > 0) meta[line.slice(0, at).trim()] = line.slice(at + 1).trim()
  }
  return { meta, body: source.slice(match[0].length) }
}

// schema.org data for search engines, inline in the page (nothing loads from another host). The home page
// describes Azu itself and the site; a toolkit project's page describes that project. Other pages carry none.
function structuredData(meta, path) {
  const software = ({ name, description, repo: codeRepository, version: softwareVersion }) => ({
    "@type": "SoftwareSourceCode",
    name,
    description,
    codeRepository,
    programmingLanguage: { "@type": "ComputerLanguage", name: "Crystal", url: "https://crystal-lang.org/" },
    license: "https://opensource.org/licenses/MIT",
    ...(softwareVersion ? { version: softwareVersion } : {}),
  })
  let data
  if (meta.page === "home" && path === "") {
    data = [
      { "@type": "WebSite", name: "Azu", url: SITE_URL },
      {
        ...software({ name: "Azu", description: meta.description, repo: REPO_URL, version }),
        url: SITE_URL,
        runtimePlatform: `Crystal ${crystal}+`,
        keywords: "Crystal, web framework, type-safe, WebSockets, OpenAPI, live components",
      },
    ]
  } else if (meta.software) {
    data = [{ ...software(meta.software), url: SITE_URL + path }]
  } else {
    return ""
  }
  const json = JSON.stringify({ "@context": "https://schema.org", "@graph": data }).replace(/</g, "\\u003c")
  return `<script type="application/ld+json">${json}</script>`
}

function snippet(file, attrs) {
  const path = join(src, "snippets", file)
  const lang = attrs.lang || extname(file).slice(1)
  const code = read(path).replace(/\n+$/, "").replaceAll("{{minor}}", version.split(".").slice(0, 2).join("."))
  const label = attrs.label ? ` aria-label="${escapeHtml(attrs.label)}"` : ""
  return `<pre class="code" data-lang="${lang}"${label} tabindex="0"><code>${highlight(code, lang)}</code></pre>`
}

// A generated section (lib/toolkit.mjs) may hold a screenshot or a snippet too.
const figures = html =>
  html
    .replace(/\{\{shot\s+([\w-]+)\s*\}\}/g, (_, name) => shots.render(name))
    .replace(/\{\{code\s+(\S+?)((?:\s+\w+="[^"]*")*)\s*\}\}/g, (_, file, rest) => snippet(file, attributes(rest)))

function attributes(text) {
  const attrs = {}
  for (const [, key, value] of text.matchAll(/(\w+)="([^"]*)"/g)) attrs[key] = value
  return attrs
}

function render(template, vars) {
  let html = template
  // Partials may include partials and use variables; three passes are plenty.
  for (let pass = 0; pass < 3; pass++) {
    html = html.replace(/\{\{>\s*([\w-]+)\s*\}\}/g, (_, name) => {
      if (!(name in partials)) throw new Error(`unknown partial ${name}`)
      return partials[name]
    })
  }
  html = html.replace(/\{\{code\s+(\S+?)((?:\s+\w+="[^"]*")*)\s*\}\}/g, (_, file, rest) => snippet(file, attributes(rest)))
  html = html.replace(/\{\{doc\s+(\S+?)\s*\}\}/g, (_, target) => docPages.url(target))
  html = html.replace(/\{\{shot\s+([\w-]+)((?:\s+\w+="[^"]*")*)\s*\}\}/g, (_, name, rest) => shots.render(name, { eager: attributes(rest).eager === "yes" }))
  html = html.replace(/\{\{bench\s+([\w-]+)((?:\s+\w+="[^"]*")*)\s*\}\}/g, (_, what, rest) => bench.render(what, attributes(rest)))
  html = html.replace(/\{\{(\w+)\}\}/g, (whole, name) => {
    if (!(name in vars)) throw new Error(`unknown variable ${whole}`)
    return vars[name]
  })
  return html
}

function build() {
  rmSync(out, { recursive: true, force: true })
  mkdirSync(out, { recursive: true })
  cpSync(join(src, "assets"), join(out, "assets"), { recursive: true })
  // Screenshots live with the docs; the site shows the same files.
  const shots = {
    "dev-dashboard.png": "docs/assets/dev-dashboard/overview-light-desktop.png",
    "exception-page.png": "docs/assets/exception-page/dev-dark.png",
  }
  for (const [name, from] of Object.entries(shots)) cpSync(join(repo, from), join(out, "assets", "img", name))

  const layout = partials.layout
  const pages = []
  // Pages are the files in src/pages plus one generated page per toolkit project and per application.
  const sources = [
    ...readdirSync(join(src, "pages")).sort().map(name => frontMatter(read(join(src, "pages", name)))),
    ...toolkit.projects.map(toolkit.page),
    ...apps.apps.map(apps.page),
  ]
  for (const { meta, body } of sources) {
    const target = meta.out
    const depth = target.split("/").length - 1
    // The 404 page is served for any missing path, so its links are absolute.
    const root = meta.absolute ? BASE_PATH : depth === 0 ? "./" : "../".repeat(depth)
    const path = target.replace(/index\.html$/, "")
    const blob = `${REPO_URL}/blob/master`
    const local = html =>
      figures(html)
        .replace(/\{\{doc\s+(\S+?)\s*\}\}/g, (_, target) => docPages.url(target))
        .replaceAll("{{root}}", root)
        .replaceAll("{{blob}}", blob)
    const azu = { repo: REPO_URL, docs: `${DOCS_URL}azu/`, crystal, version }
    // The picture of a link preview: the site's, or the project's own.
    const preview = meta.card || { file: "og.png", width: 1200, height: 630, alt: "Azu, the full-stack web framework for Crystal" }
    const vars = {
      card_file: preview.file,
      card_width: String(preview.width),
      card_height: String(preview.height),
      card_alt: preview.alt,
      title: meta.title,
      description: meta.description,
      root,
      version,
      canonical: SITE_URL + path,
      site_url: SITE_URL,
      repo_url: REPO_URL,
      docs_url: DOCS_URL,
      blob,
      page: meta.page || "",
      robots: meta.noindex ? '<meta name="robots" content="noindex">' : "",
      jsonld: structuredData(meta, path),
      year: String(new Date().getUTCFullYear()),
      content: body,
      bench_date: bench.date,
      features: featureList.html,
      features_toc: featureList.toc,
      features_count: featureList.count,
      toolkit_compact: local(toolkit.compact(azu)),
      toolkit_modules: local(toolkit.moduleGrid()),
      toolkit_grid: local(toolkit.grid(azu)),
      apps_showcase: local(apps.showcase()),
      toolkit_footer: local(toolkit.footerLinks()),
      apps_footer: local(apps.footerLinks()),
    }
    for (const key of ["home", "start", "features", "performance", "ecosystem", "apps", "ai", "dx"]) {
      vars[`current_${key}`] = meta.page === key ? ' aria-current="page"' : ""
    }
    vars.content = render(body, vars)
    const html = render(layout, vars)
    mkdirSync(dirname(join(out, target)), { recursive: true })
    writeFileSync(join(out, target), html)
    if (!meta.noindex) pages.push(path)
  }
  for (const [from, to] of Object.entries(apps.MOVED)) {
    mkdirSync(join(out, from), { recursive: true })
    writeFileSync(join(out, from, "index.html"), apps.forward(to))
  }
  writeFileSync(
    join(out, "sitemap.xml"),
    `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n` +
      pages.map(path => `  <url><loc>${SITE_URL}${path}</loc></url>`).join("\n") +
      `\n</urlset>\n`,
  )
  // Both sitemaps: this site's and the docs portal's (VitePress writes docs/sitemap.xml).
  writeFileSync(
    join(out, "robots.txt"),
    `User-agent: *\nAllow: /\n\nSitemap: ${SITE_URL}sitemap.xml\nSitemap: ${DOCS_URL}sitemap.xml\n`,
  )
  writeFileSync(join(out, ".nojekyll"), "")
  // GitHub Pages reads the custom domain from this file, and each deploy replaces the whole branch: without it
  // the next deploy would take the domain away.
  if (CUSTOM_DOMAIN) writeFileSync(join(out, "CNAME"), CUSTOM_DOMAIN)
  // The deploy workflow leaves a branch alone unless this marker says the root is this site.
  writeFileSync(join(out, ".azu-site"), `azu ${version}\n`)
  console.log(`built ${sources.length} pages for azu ${version} -> ${out}`)
}

const TYPES = {
  ".html": "text/html; charset=utf-8", ".css": "text/css", ".js": "text/javascript", ".svg": "image/svg+xml",
  ".png": "image/png", ".webp": "image/webp", ".woff2": "font/woff2", ".xml": "application/xml", ".json": "application/json", ".txt": "text/plain",
}

function serve(port) {
  createServer((request, response) => {
    let path = decodeURIComponent(new URL(request.url, "http://x").pathname)
    if (!path.startsWith(BASE_PATH)) {
      response.writeHead(302, { location: BASE_PATH }).end()
      return
    }
    let file = join(out, path.slice(BASE_PATH.length))
    if (!file.startsWith(out)) file = out
    if (existsSync(file) && statSync(file).isDirectory()) file = join(file, "index.html")
    const found = existsSync(file)
    if (!found) file = join(out, "404.html")
    response.writeHead(found ? 200 : 404, { "content-type": TYPES[extname(file)] || "application/octet-stream" })
    response.end(readFileSync(file))
  }).listen(port, "127.0.0.1", () => console.log(`serving http://127.0.0.1:${port}${BASE_PATH}`))
}

build()
if (process.argv.includes("--serve")) serve(Number(process.env.PORT || 4173))
