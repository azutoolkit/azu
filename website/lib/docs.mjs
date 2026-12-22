// Where a documentation page lives on the docs portal (website/portal).
//
// The portal publishes docs/<file>.md at <base>azu/<file without .md>, a README at its folder, and uses GitHub's
// heading ids, so an anchor that works on GitHub works there. Only pages listed in docs/SUMMARY.md are linked.

import { readFileSync } from "node:fs"
import { join } from "node:path"

const plain = heading => heading.replace(/[`*_]/g, "").replace(/\[([^\]]+)\]\([^)]*\)/g, "$1").trim()
const githubAnchor = heading => plain(heading).toLowerCase().replace(/[^\p{L}\p{N} _-]/gu, "").replace(/ /g, "-")

export function docs(repo, base) {
  const root = `${base.replace(/\/?$/, "/")}azu/`
  const listed = new Set([...readFileSync(join(repo, "docs", "SUMMARY.md"), "utf8").matchAll(/\]\(([^)#]+\.md)\)/g)].map(m => `docs/${m[1]}`))
  const page = file => root + file.replace(/^docs\//, "").replace(/(^|\/)README\.md$/, "$1").replace(/\.md$/, "")
  return {
    pages: new Map([...listed].map(file => [file, page(file)])),
    // `file` is repository-relative (docs/...md), with an optional #anchor.
    url(target) {
      const [file, anchor] = target.split("#")
      if (!listed.has(file)) throw new Error(`${file} is not in docs/SUMMARY.md, so the portal does not list it`)
      if (!anchor) return page(file)
      const headings = [...readFileSync(join(repo, file), "utf8").matchAll(/^#{1,6}\s+(.+)$/gm)].map(match => match[1])
      if (!headings.some(text => githubAnchor(text) === anchor)) throw new Error(`${file} has no heading for #${anchor}`)
      return `${page(file)}#${anchor}`
    },
  }
}
