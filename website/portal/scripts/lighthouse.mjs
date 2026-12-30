// Lighthouse accessibility and SEO of the built portal: each must score 95 or more on every page listed.
//   node scripts/lighthouse.mjs   (needs dist/, a Chrome or Chromium in CHROME_PATH or on the system, and npx)

import { execFile } from "node:child_process"
import { promisify } from "node:util"
import { mkdtempSync, readFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { serve } from "./serve.mjs"
import { DOCS_BASE } from "../../lib/site.mjs"

const PAGES = ["", "azu/tutorials/getting-started", "azu/reference/api/endpoint", "cql/", "joobq/", "flint/", "authority/", "vintage/", "vintage/reference/mcp-tools", "northstar-ledger/"]
const MIN = 0.95
const port = 4175
const out = mkdtempSync(join(tmpdir(), "lighthouse-"))
const server = await serve(port)
const failures = []

try {
  for (const [i, page] of PAGES.entries()) {
    const url = `http://127.0.0.1:${port}${DOCS_BASE}${page}`
    const report = join(out, `${i}.json`)
    // Async: the server answers from this process.
    await promisify(execFile)("npx", ["-y", "lighthouse@12.8.2", url, "--quiet", "--output=json", `--output-path=${report}`,
      "--only-categories=accessibility,seo", "--chrome-flags=--headless=new --no-sandbox"])
    const { categories } = JSON.parse(readFileSync(report, "utf8"))
    const scores = Object.values(categories).map(c => `${c.title} ${Math.round(c.score * 100)}`).join(", ")
    console.log(`${url}: ${scores}`)
    for (const c of Object.values(categories)) if (c.score < MIN) failures.push(`${url}: ${c.title} ${Math.round(c.score * 100)}`)
  }
} finally {
  server.close()
}

if (failures.length) {
  console.error(`below ${MIN * 100}:\n  ${failures.join("\n  ")}`)
  process.exit(1)
}
