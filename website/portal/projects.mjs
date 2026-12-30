// The Azu Toolkit projects the portal publishes, in the order the switcher lists them.
//
// Each project's docs stay in its own repository (docs/ + docs/SUMMARY.md). scripts/sync.mjs reads them from
// DOCS_SOURCES/<repo> (default: the directory holding this azu checkout) and writes content/<slug>/.
//
// `branch` is the branch the portal reads a repository at, when it is not its default branch master: the Website
// workflow clones it (scripts/sources.mjs), and "Edit this page" and links out of docs/ go there. `api: false` is
// for a project that is used as a program, not as a library (Flint, JoobQUI, Authority, Vintage, Northstar Ledger): it has no
// crystal docs to link to. `card` is for a project with a brand of its own: the picture of its link previews (a file of
// website/src/assets/img); its colours are in .vitepress/theme/custom.css under `.project-<slug>`. `shard` is where the shard.yml that holds the project's version is, when it is not at the root.

export const projects = [
  { slug: "azu", name: "Azu", repo: "azu", tagline: "Type-safe web framework: endpoints, contracts, real-time, templates." },
  { slug: "cql", name: "CQL", repo: "cql", tagline: "Type-safe query builder and ORM for SQLite, PostgreSQL and MySQL." },
  { slug: "joobq", name: "JoobQ", repo: "joobq", tagline: "Redis-backed background jobs, schedules and workflows." },
  { slug: "joobqui", name: "JoobQUI", repo: "joobqui", api: false, tagline: "Self-hosted console and SDK gateway for JoobQ: queues, workflows, and workers in nine languages." },
  { slug: "authly", name: "Authly", repo: "authly", tagline: "OAuth 2.0 and OpenID Connect provider." },
  { slug: "session", name: "Session", repo: "session", tagline: "Signed and encrypted sessions: cookie, memory, Redis, clustered." },
  { slug: "cli", name: "CLI", repo: "azu_cli", tagline: "Generators, migrations, a dev server and a terminal dashboard." },
  { slug: "flint", name: "Flint", repo: "flint", branch: "main", api: false, card: { file: "og-flint.jpg", width: 1408, height: 704 }, tagline: "Deploys to your own Linux servers over SSH: planned, resumable, and undone when a step fails." },
  { slug: "authority", name: "Authority", repo: "authority", branch: "main", api: false, tagline: "One sign-in for all your applications: an OAuth 2 and OpenID Connect server with a console. Built with the toolkit." },
  { slug: "vintage", name: "Vintage", repo: "vintage", branch: "main", api: false, tagline: "Intent-first code review and landing for teams that ship with coding agents. Built with the toolkit." },
  { slug: "northstar-ledger", name: "Northstar Ledger", repo: "northstar-ledger", branch: "main", shard: "server/shard.yml", api: false, tagline: "Bookkeeping where agents prepare the entries, a person decides, and only balanced entries are posted. Built with the toolkit." },
]

// The five sidebar groups, in order. `More` holds contributing and maintainer pages.
export const GROUPS = ["Start", "Tutorials", "Guides", "Reference", "Concepts", "More"]

// A SUMMARY.md `##` heading -> sidebar group. Unmatched headings become a sub-group of Guides.
export function groupOf(heading) {
  const h = heading.toLowerCase()
  if (/start|getting started|introduction/.test(h)) return "Start"
  if (/tutorial/.test(h)) return "Tutorials"
  if (/how-?to|guide|help|troubleshoot/.test(h)) return "Guides"
  if (/reference/.test(h)) return "Reference"
  if (/concept|explanation|architecture/.test(h)) return "Concepts"
  if (/contribut|maintainer|resources/.test(h)) return "More"
  return "Guides"
}

// Azu's guides and reference pages are grouped by module, read from the page's path.
const AZU_MODULES = [
  ["Mail", /\bmail\b/],
  ["Vite", /\bvite\b/],
  ["Inertia", /inertia/],
  ["Feature flags", /features|feature-flags/],
  ["Dev tools", /reference\/dev\/|debug-exceptions|database-dashboard/],
  ["Testing", /testing/],
  ["Real-time", /real-time|channel|pubsub|presence|component|spark|streaming|server-sent/],
  ["Templates", /templates/],
  ["Security and middleware", /middleware|handlers|handler-pipeline|\bauth\b|session|errors/],
  ["Data, cache and jobs", /database|cql|joobq|jobs|caching|cache|redis/],
  ["Configuration and deployment", /configuration|deployment|performance|clock|instrumentation|apps\//],
  ["Endpoints and requests", /./],
]

export function azuModule(file) {
  return AZU_MODULES.find(([, pattern]) => pattern.test(file))[0]
}

// Sidebar order: the core first, the opt-in modules after.
export const MODULE_ORDER = [
  "Endpoints and requests", "Security and middleware", "Templates", "Real-time", "Data, cache and jobs",
  "Configuration and deployment", "Testing", "Dev tools", "Mail", "Vite", "Inertia", "Feature flags",
]
