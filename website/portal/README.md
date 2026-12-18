# Docs portal

<https://azutoolkit.github.io/azu/docs/>: the docs of Azu, CQL, JoobQ, Authly, Session and the CLI in one VitePress
site. Each project's pages stay in its own `docs/` and `docs/SUMMARY.md`; this folder only builds them.

```bash
cd website/portal && npm ci
npm run build     # sync + vitepress build + llms.txt + redirects -> dist/
npm run check     # links, anchors, cross-project version pins
npm test          # the GitBook converter
npm run audit     # browser: themes, search, no overflow at 390/768/1280 (needs a build)
node scripts/lighthouse.mjs       # accessibility and SEO >= 95 (needs a build)
scripts/api-docs.sh <sources>     # crystal docs of each latest tag -> dist/<project>/crystal-docs/
```

The repositories are read from `DOCS_SOURCES` (default: the folder holding this checkout).

| File | Does |
|---|---|
| `projects.mjs` | the projects, the sidebar groups (Start, Tutorials, Guides, Reference, Concepts) and Azu's modules |
| `scripts/sync.mjs` | copies each `docs/`, converts it, writes the sidebars from `SUMMARY.md` |
| `scripts/convert.mjs` | GitBook blocks (`hint`, `tabs`, `stepper`, `code`, `content-ref`) to VitePress |
| `scripts/tokens.mjs` | colours and code theme from `website/src/assets/css/site.css` |
| `scripts/llms.mjs` | `llms.txt` and `llms-full.txt`, per project and for the portal |
| `scripts/redirects.mjs` | the 2021 site's pages (`redirects/legacy.json`) and the GitBook map (`redirects.json`) |

A new page appears once it is in its project's `SUMMARY.md`. A new project goes in `projects.mjs`,
`scripts/api-docs.sh` and `.github/workflows/website.yml`.
