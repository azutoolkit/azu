// Serves the website (website/_site) at the root and the portal (dist/) at /docs/, as GitHub Pages does.
//   node scripts/serve.mjs [port]

import { createServer } from "node:http"
import { existsSync, readFileSync, statSync } from "node:fs"
import { dirname, extname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { BASE_PATH, DOCS_BASE } from "../../lib/site.mjs"

const portal = resolve(dirname(fileURLToPath(import.meta.url)), "..")
const roots = [[DOCS_BASE, join(portal, "dist")], [BASE_PATH, join(portal, "..", "_site")]]
const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg", ".woff2": "font/woff2", ".json": "application/json", ".txt": "text/plain; charset=utf-8", ".xml": "application/xml" }

export function serve(port = 4174) {
  const server = createServer((request, response) => {
    const path = decodeURIComponent(new URL(request.url, "http://x").pathname)
    const [prefix, root] = roots.find(([prefix]) => path.startsWith(prefix)) || []
    if (!root) return path === "/" ? response.writeHead(302, { location: BASE_PATH }).end() : response.writeHead(404).end()
    let file = join(root, path.slice(prefix.length))
    if (!file.startsWith(root)) return response.writeHead(403).end()
    for (const candidate of [file, `${file}.html`, join(file, "index.html")]) {
      if (existsSync(candidate) && statSync(candidate).isFile()) { file = candidate; break }
    }
    if (!existsSync(file) || !statSync(file).isFile()) return response.writeHead(404, { "content-type": TYPES[".html"] }).end(readFileSync(join(roots[0][1], "404.html")))
    response.writeHead(200, { "content-type": TYPES[extname(file)] || "application/octet-stream" }).end(readFileSync(file))
  })
  return new Promise(done => server.listen(port, "127.0.0.1", () => done(server)))
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const port = Number(process.argv[2] || 4174)
  await serve(port)
  console.log(`serve: http://127.0.0.1:${port}${DOCS_BASE}`)
}
