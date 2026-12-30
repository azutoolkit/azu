// Renders the features page from docs/explanation/features.md, so the site
// lists exactly what the documentation lists. Links are resolved against the
// docs folder, must point at a file that exists, and go to the page on the docs portal.

import { readFileSync, existsSync } from "node:fs"
import { join, dirname, normalize } from "node:path"
import { escapeHtml } from "./highlight.mjs"

const ICONS = {
  "Routing and endpoints": "route",
  "Request contracts and validation": "contract",
  "Responses and errors": "reply",
  "Real-time": "bolt",
  "Templates and helpers": "braces",
  "Background jobs": "queue",
  Mail: "mail",
  Files: "layers",
  Security: "shield",
  "Performance and operations": "gauge",
  "Developer experience": "terminal",
}

const slug = text => text.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "")

export function features(repo, blob, docPages) {
  const source = "docs/explanation/features.md"
  const markdown = readFileSync(join(repo, source), "utf8").replace(/^---[\s\S]*?---\n/, "")

  const href = target => {
    if (/^https?:/.test(target)) return target
    const [path, anchor] = target.split("#")
    const file = normalize(join(dirname(source), path))
    if (!existsSync(join(repo, file))) throw new Error(`features.md links to a missing file: ${target}`)
    // A documentation page is linked on the docs portal; anything else (a script, a snapshot) on GitHub.
    if (file.startsWith("docs/") && file.endsWith(".md")) return docPages.url(file + (anchor ? `#${anchor}` : ""))
    return `${blob}/${file}${anchor ? `#${anchor}` : ""}`
  }
  const inline = text =>
    escapeHtml(text)
      .replace(/`([^`]+)`/g, "<code>$1</code>")
      .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
      .replace(/\[([^\]]+)\]\(([^)]+)\)/g, (_, label, target) => `<a href="${href(target)}">${label}</a>`)

  const groups = markdown
    .split(/^## /m)
    .slice(1)
    .map(block => {
      const [title, ...rest] = block.split("\n")
      const items = rest
        .join("\n")
        .split(/^- /m)
        .slice(1)
        .map(item => {
          const match = item.trim().match(/^\*\*(.+?)\.\*\*\s+([\s\S]+)$/)
          if (!match) throw new Error(`features.md: cannot read "${item.slice(0, 60)}"`)
          let [, name, body] = match
          let tag = ""
          const optIn = name.match(/^(.*?)\s*\(opt-in: `([^`]+)`\)$/)
          if (optIn) [name, tag] = [optIn[1], `opt-in: ${optIn[2]}`]
          // A feature of a product that builds on the toolkit is tagged with the product's name.
          const product = name.match(/^(.*?)\s*\((JoobQ|JoobQUI)\)$/)
          if (product) [name, tag] = [product[1], product[2]]
          // The trailing run of links is the "learn more" list.
          const tail = body.match(/((?:\[[^\]]+\]\([^)]+\)(?:,\s*)?)+)\.?\s*$/)
          let links = ""
          if (tail && tail.index > 0) {
            links = tail[1].replace(/\),\s*\[/g, ") [")
            body = body.slice(0, tail.index).trim()
          }
          return { name, tag, body, links }
        })
      return { title: title.trim(), items }
    })

  const html = groups
    .map(group => {
      const icon = ICONS[group.title]
      if (!icon) throw new Error(`features.md has a new group "${group.title}": give it an icon in website/lib/features.mjs`)
      const items = group.items
        .map(
          item => `<li>
          <h3>${inline(item.name)}${item.tag ? ` <span class="tag">${escapeHtml(item.tag)}</span>` : ""}</h3>
          <p>${inline(item.body)}</p>
          ${item.links ? `<p class="links">${inline(item.links)}</p>` : ""}
        </li>`,
        )
        .join("\n")
      return `<section class="feature-group reveal" id="${slug(group.title)}">
        <header>
          <div class="card-icon"><svg class="i" aria-hidden="true"><use href="#i-${icon}"/></svg></div>
          <h2>${escapeHtml(group.title)}</h2>
          <p>${group.items.length} ${group.items.length === 1 ? "feature" : "features"}</p>
        </header>
        <ul class="feature-list">${items}</ul>
      </section>`
    })
    .join("\n")

  const toc = groups.map(group => `<a class="chip" href="#${slug(group.title)}">${escapeHtml(group.title)}</a>`).join("")
  const count = groups.reduce((sum, group) => sum + group.items.length, 0)
  return { html, toc, count: String(count) }
}
