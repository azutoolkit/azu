import { readFileSync } from "node:fs"
import { defineConfig } from "vitepress"
import { shiki } from "../scripts/tokens.mjs"
import { SITE_URL, DOCS_BASE } from "../../lib/site.mjs"

const generated = JSON.parse(readFileSync(new URL("./generated.json", import.meta.url), "utf8"))
const SITE = SITE_URL.replace(/\/$/, "")
const BASE = DOCS_BASE

// GitHub-style heading ids, so the anchors the repositories link to (#handlercors) keep working.
const slugify = (text: string) =>
  text.trim().toLowerCase().replace(/<[^>]+>/g, "").replace(/[^\p{L}\p{N} _-]/gu, "").replace(/ /g, "-")

const switcher = {
  text: "Projects",
  items: generated.projects.map(p => ({ text: `${p.name} v${p.version}`, link: `/${p.slug}/`, activeMatch: `^/${p.slug}/` })),
}

export default defineConfig({
  title: "Azu Toolkit",
  titleTemplate: ":title · Azu Toolkit docs",
  description: "Documentation for Azu, CQL, JoobQ, Authly, Session, the Azu CLI, Flint, Authority, Vintage and Northstar Ledger.",
  lang: "en",
  base: BASE,
  srcDir: "content",
  // Example URLs of an app the reader runs are not pages of this site.
  ignoreDeadLinks: [/^https?:\/\/localhost/, /^https?:\/\/127\.0\.0\.1/],
  outDir: "dist",
  cleanUrls: true,
  lastUpdated: false,
  appearance: "dark",
  sitemap: { hostname: `${SITE}/docs/` },
  head: [
    // The website keeps the theme in localStorage "azu-theme"; carry it over before VitePress reads its own key.
    ["script", {}, `try{localStorage.setItem("vitepress-theme-appearance",localStorage.getItem("azu-theme")==="light"?"light":"dark")}catch(e){}`],
    ["link", { rel: "icon", href: `${BASE}mark.svg`, type: "image/svg+xml" }],
    ["link", { rel: "preload", href: `${BASE}fonts/inter.woff2`, as: "font", type: "font/woff2", crossorigin: "" }],
    ["meta", { name: "theme-color", content: "#000000" }],
  ],
  markdown: {
    anchor: { slugify },
    container: { infoLabel: "Note", tipLabel: "Tip", warningLabel: "Warning", dangerLabel: "Danger" },
    // Jinja's {{ }} in inline code and prose must not reach Vue's template compiler.
    config(md) {
      // ```mermaid -> <Mermaid>, rendered in the browser (theme/Mermaid.vue).
      const fence = md.renderer.rules.fence!
      md.renderer.rules.fence = (tokens, index, ...rest) => {
        const token = tokens[index]
        if (token.info.trim() === "mermaid") return `<Mermaid code="${encodeURIComponent(token.content)}" />`
        return fence(tokens, index, ...rest)
      }
      for (const rule of ["code_inline", "text"]) {
        const render = md.renderer.rules[rule]!
        md.renderer.rules[rule] = (...args) => render(...args).replace(/\{\{/g, "&#123;&#123;").replace(/\}\}/g, "&#125;&#125;")
      }
    },
    theme: { light: shiki("light"), dark: shiki("dark") },
    languages: ["jinja", "erb", "dotenv", "ini"],
    languageAlias: { ecr: "erb", crinja: "jinja", env: "dotenv", conf: "ini" },
  },
  transformPageData(page) {
    const description = page.frontmatter.description
    const url = `${SITE}/docs/${page.relativePath.replace(/(^|\/)index\.md$/, "$1").replace(/\.md$/, "")}`
    // The same title the browser tab shows (titleTemplate), for link previews.
    const title = page.title ? `${page.title} · Azu Toolkit docs` : "Azu Toolkit docs"
    page.frontmatter.head ??= []
    // A project with a brand of its own (`card` in projects.mjs) has its colours in theme/custom.css, under this class.
    const project = generated.projects.find(p => page.relativePath.startsWith(`${p.slug}/`))
    if (project?.card) page.frontmatter.pageClass = `project-${project.slug}`
    const card = project?.card ?? { file: "og.png", width: 1200, height: 630 }
    page.frontmatter.head.push(["link", { rel: "canonical", href: url }])
    // Link previews on Slack, Discord, X and the forums: the website's card image, with the page's own title.
    page.frontmatter.head.push(
      ["meta", { property: "og:type", content: "article" }],
      ["meta", { property: "og:site_name", content: "Azu Toolkit" }],
      ["meta", { property: "og:title", content: title }],
      ["meta", { property: "og:url", content: url }],
      ["meta", { property: "og:image", content: `${SITE}/assets/img/${card.file}` }],
      ["meta", { property: "og:image:width", content: String(card.width) }],
      ["meta", { property: "og:image:height", content: String(card.height) }],
      ["meta", { name: "twitter:card", content: "summary_large_image" }],
    )
    if (description) page.frontmatter.head.push(["meta", { property: "og:description", content: description }])
  },
  themeConfig: {
    logo: { src: "/mark.svg", alt: "" },
    siteTitle: "Azu Toolkit",
    nav: [
      switcher,
      { text: "Website", link: `${SITE}/`, target: "_self" },
      { text: "Ecosystem", link: `${SITE}/ecosystem/`, target: "_self" },
    ],
    sidebar: Object.fromEntries(generated.projects.map(p => [`/${p.slug}/`, [
      { text: `${p.name} v${p.version}`, link: `/${p.slug}/` },
      ...p.sidebar,
      // crystal docs of the latest release, published by website.yml next to the pages (shards only: `api: false`
      // in projects.mjs is an application).
      ...(p.api === false ? [] : [{ text: "API (crystal docs)", link: `${SITE}/docs/${p.slug}/crystal-docs/` }]),
    ]])),
    outline: { level: [2, 3] },
    socialLinks: [{ icon: "github", link: "https://github.com/azutoolkit" }],
    search: {
      provider: "local",
      options: {
        detailedView: true,
        miniSearch: {
          searchOptions: { fuzzy: 0.2, prefix: true, boost: { title: 4, text: 2, titles: 1 } },
        },
        _render(src, env, md) {
          const html = md.render(src, env)
          const project = generated.projects.find(p => env.relativePath.startsWith(`${p.slug}/`))
          if (env.frontmatter?.search === false || !project) return html
          // Prefix the page title with its project, so results say where they come from.
          return html.replace(/<h1([^>]*)>/, `<h1$1>${project.name}: `)
        },
      },
    },
    editLink: {
      // Serialized to the client by its source text, so it carries the repository map itself.
      pattern: new Function("page", `
        const repos = ${JSON.stringify(Object.fromEntries(generated.projects.map(p => [p.slug, p.repo])))}
        const branches = ${JSON.stringify(Object.fromEntries(generated.projects.filter(p => p.branch).map(p => [p.slug, p.branch])))}
        const [slug, ...rest] = page.filePath.split("/")
        const file = rest.join("/").replace(/(^|\\/)index\\.md$/, "$1README.md")
        return "https://github.com/azutoolkit/" + (repos[slug] || "azu") + "/edit/" + (branches[slug] || "master") + "/docs/" + file
      `) as (page: { filePath: string }) => string,
      text: "Edit this page on GitHub",
    },
    docFooter: { prev: "Previous", next: "Next" },
    footer: { message: "MIT licensed.", copyright: "Azu Toolkit" },
  },
})
