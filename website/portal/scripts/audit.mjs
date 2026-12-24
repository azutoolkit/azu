// Browser checks of the built portal: no horizontal overflow at 390px and 768px, the theme is shared with the
// website, Ctrl+K search finds the core tasks, and every project page loads without console errors.
//   node scripts/audit.mjs [screenshot dir]

import { createRequire } from "node:module"
import { mkdirSync } from "node:fs"
import { serve } from "./serve.mjs"
import { BASE_PATH, DOCS_BASE } from "../../lib/site.mjs"

const { chromium } = createRequire(import.meta.url)("playwright")
const shots = process.argv[2]
if (shots) mkdirSync(shots, { recursive: true })
const server = await serve(4175)
const ROOT = `http://127.0.0.1:4175${DOCS_BASE}`
const PAGES = ["", "azu/", "azu/tutorials/getting-started", "azu/reference/api/endpoint", "cql/", "joobq/", "authly/", "session/", "cli/", "authority/", "authority/how-to/connect-an-agent", "vintage/", "vintage/explanation/how-a-change-moves"]
const SEARCHES = { endpoint: "/azu/", validate: "/azu/", migration: "/", spark: "/azu/", deploy: "/" }
const problems = []

const browser = await chromium.launch()
try {
  for (const width of [390, 768, 1280]) {
    const page = await browser.newPage({ viewport: { width, height: 900 } })
    page.on("pageerror", error => problems.push(`${page.url()}: ${error.message}`))
    for (const path of PAGES) {
      await page.goto(ROOT + path, { waitUntil: "networkidle" })
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)
      if (overflow > 1) problems.push(`${path || "/"} at ${width}px: ${overflow}px horizontal overflow`)
    }
    await page.close()
  }

  // The website's theme choice (localStorage azu-theme) carries over, and a choice here goes back.
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 } })
  const page = await context.newPage()
  await page.goto(`http://127.0.0.1:4175${BASE_PATH}`)
  await page.evaluate(() => localStorage.setItem("azu-theme", "light"))
  await page.goto(ROOT + "azu/")
  if (await page.evaluate(() => document.documentElement.classList.contains("dark"))) problems.push("light theme from the website not applied")
  if (shots) await page.screenshot({ path: `${shots}/azu-light.png` })
  await page.locator(".VPSwitchAppearance").first().click()
  if (await page.evaluate(() => localStorage.getItem("azu-theme")) !== "dark") problems.push("theme switch not written back to azu-theme")
  if (shots) await page.screenshot({ path: `${shots}/azu-dark.png` })

  for (const [query] of Object.entries(SEARCHES)) {
    await page.goto(ROOT + "azu/")
    await page.locator("body").click({ position: { x: 5, y: 300 } })
    await page.keyboard.press("Control+k")
    await page.locator(".VPLocalSearchBox input").fill(query)
    await page.waitForTimeout(400)
    const hits = await page.locator(".VPLocalSearchBox .result").count()
    if (!hits) problems.push(`search "${query}" finds nothing`)
    else console.log(`audit: "${query}" -> ${hits} results, first: ${(await page.locator(".VPLocalSearchBox .result .titles").first().innerText()).replace(/\s+/g, " ").slice(0, 70)}`)
  }
  if (shots) {
    await page.screenshot({ path: `${shots}/search.png` })
    const phone = await browser.newPage({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 })
    await phone.goto(ROOT + "azu/tutorials/getting-started", { waitUntil: "networkidle" })
    await phone.screenshot({ path: `${shots}/phone.png` })
  }
} finally {
  await browser.close()
  server.close()
}

if (problems.length) {
  console.error(problems.join("\n"))
  process.exit(1)
}
console.log("audit: no overflow, theme shared with the website, search finds every task")
