# Docs portal

<https://azutoolkit.org/docs/>: the docs of Azu, CQL, JoobQ, JoobQUI, Authly, Session, the CLI, Flint, Authority, Vintage
and Northstar Ledger in one VitePress site. Each project's pages stay in its own `docs/` and `docs/SUMMARY.md`; this folder only builds them.

```bash
cd website/portal && npm ci
npm run build     # sync + vitepress build + llms.txt + forwarded addresses -> dist/
npm run check     # links (to the website too: node ../build.mjs first), anchors, cross-project version pins
npm test          # the block converter and the other scripts
npm run audit     # browser: themes, search, links out of the portal, no overflow at 390/768/1280 (needs a build)
node scripts/lighthouse.mjs       # accessibility and SEO >= 95 (needs a build)
scripts/api-docs.sh <sources>     # crystal docs of each latest tag -> dist/<project>/crystal-docs/
```

`package.json` overrides VitePress's vite with 6.4.6 or a later 6.x: VitePress 1 asks for vite 5, which has no release
with the fixes for its security alerts. Remove the override when the portal moves to VitePress 2.

The repositories are read from `DOCS_SOURCES` (default: the folder holding this checkout).

| File | Does |
|---|---|
| `projects.mjs` | the projects, the sidebar groups (Start, Tutorials, Guides, Reference, Concepts) and Azu's modules |
| `scripts/sources.mjs` | the repositories to clone and the branch of each, for the Website workflow |
| `scripts/sync.mjs` | copies each `docs/`, converts it, writes the sidebars from `SUMMARY.md` |
| `scripts/convert.mjs` | the docs' block tags (`hint`, `tabs`, `stepper`, `code`, `content-ref`) to VitePress |
| `scripts/tokens.mjs` | colours and code theme from `website/src/assets/css/site.css` |
| `scripts/leaves.mjs` | which addresses on the site's host are not portal pages (the website, crystal docs): the theme loads them instead of routing to them |
| `scripts/api-docs.sh` | crystal docs of each latest tag; a project whose docs fail gets a page that says so, and the run a warning |
| `scripts/llms.mjs` | `llms.txt` and `llms-full.txt`, per project and for the portal |
| `scripts/redirects.mjs` | pages that forward a moved or short address to its page |

A new page appears once it is in its project's `SUMMARY.md`. A new project goes in `projects.mjs` and
`scripts/api-docs.sh`; the Website workflow clones what `projects.mjs` lists (`scripts/sources.mjs`).

Three optional keys of a project in `projects.mjs`: `branch`, the branch the portal reads the repository at (the
workflow clones it, and "Edit this page" and links to files in the repository point at it; the default branch,
`master`, when left out; Flint, Authority, Vintage and Northstar Ledger use `main`), `shard`, the path of
the `shard.yml` that holds its version when that is not at the root (Northstar Ledger's is in `server/`), and `api: false` for a project without crystal docs (they are
programs: they are not in `scripts/api-docs.sh` and their sidebars have no API link).

The workflow clones each repository anonymously, so a source must be public and have `docs/SUMMARY.md` and its `shard.yml` on
that branch before it is added: without them the Website build stops at the clone or when the pages are read.
