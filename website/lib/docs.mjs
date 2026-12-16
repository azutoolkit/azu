// Where a documentation page lives on GitBook.
//
// GitBook does not use the repository path: a page's address is the slug of
// its section in docs/SUMMARY.md followed by the file's name, so
// docs/reference/api/auth.md, listed under "## Reference", is
// <docs>/reference/auth. This reads SUMMARY.md and builds that map.

import { readFileSync } from "node:fs"
import { join, basename } from "node:path"

const slug = text => text.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "")

// A heading's anchor on GitHub (what the docs link to) and on GitBook are built
// differently: "Handler::CORS" is #handlercors on GitHub and #handler-cors on
// GitBook, and GitBook puts "id-" before an anchor that starts with a digit.
const plain = heading => heading.replace(/[`*_]/g, "").replace(/\[([^\]]+)\]\([^)]*\)/g, "$1").trim()
const githubAnchor = heading => plain(heading).toLowerCase().replace(/[^a-z0-9 _-]/g, "").replace(/ /g, "-")
const gitbookAnchor = heading => {
  const anchor = plain(heading).toLowerCase().replace(/[^a-z0-9.]+/g, "-").replace(/^-|-$/g, "")
  return /^[0-9]/.test(anchor) ? `id-${anchor}` : anchor
}

export function docs(repo, base) {
  const root = base.replace(/\/?$/, "/")
  const pages = new Map()
  let section = ""
  for (const line of readFileSync(join(repo, "docs", "SUMMARY.md"), "utf8").split("\n")) {
    const heading = line.match(/^## (.+)$/)
    if (heading) section = slug(heading[1])
    const entry = line.match(/^\s*\* \[[^\]]+\]\(([^)#]+\.md)\)/)
    if (!entry) continue
    const file = entry[1]
    const name = basename(file, ".md")
    const path = name === "README" && !section ? "" : `${section ? section + "/" : ""}${name === "README" ? "" : name}`
    pages.set(`docs/${file}`, root + path.replace(/\/$/, ""))
  }
  return {
    pages,
    // `file` is repository-relative (docs/...md), with an optional #anchor.
    url(target) {
      const [file, anchor] = target.split("#")
      if (!pages.has(file)) throw new Error(`${file} is not in docs/SUMMARY.md, so it has no GitBook page`)
      if (!anchor) return pages.get(file)
      const headings = [...readFileSync(join(repo, file), "utf8").matchAll(/^#{1,6}\s+(.+)$/gm)].map(match => match[1])
      const heading = headings.find(text => githubAnchor(text) === anchor)
      if (!heading) throw new Error(`${file} has no heading for #${anchor}`)
      return `${pages.get(file)}#${gitbookAnchor(heading)}`
    },
  }
}
