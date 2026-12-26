import { defaultAllowedOrigins, defineConfig } from "vite"
import tailwindcss from "@tailwindcss/vite"
import react from "@vitejs/plugin-react"
import fs from "node:fs"
import path from "node:path"

// While `vite` runs this file holds its address: the app (azu/vite) then loads assets from the dev
// server, with hot module replacement. Without it the app reads the build in public/build.
const hotFile = "public/hot"

const azu = () => ({
  name: "azu",
  configureServer(server) {
    server.httpServer?.once("listening", () => {
      fs.writeFileSync(hotFile, `http://localhost:${server.httpServer.address().port}`)
    })
    const clean = () => fs.rmSync(hotFile, { force: true })
    process.on("exit", clean)
    for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => process.exit())
  },
})

// No page is in these. The shards in lib link back to it, so watching them costs seconds of every start.
const unwatched = ["lib", "bin", "src-tauri"].map(folder => path.resolve(folder))
const ignored = file => unwatched.some(folder => file === folder || file.startsWith(folder + path.sep))

export default defineConfig({
  plugins: [azu(), tailwindcss(), react()],
  publicDir: false,
  // The second address is the desktop window's (azu dev --native).
  server: { cors: { origin: [defaultAllowedOrigins, "app://localhost"] }, watch: { ignored } },
  build: {
    outDir: "public/build",
    manifest: true,
    rollupOptions: { input: ["frontend/app.jsx","frontend/app.css"] },
  },
})
