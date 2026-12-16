// The screenshots in src/assets/img/shots: real output of the CLI and of a generated app
// (README.md says how to retake them). `{{shot name}}` in a page becomes the figure below.
// width and height are the file's pixels, so the page reserves the space before it loads.
const term = { kind: "term" }
const web = { kind: "web" }

export const shots = {
  "cli-new": {
    ...term,
    width: 1852,
    height: 1472,
    title: "azu new",
    alt: "Terminal output of azu new blog: a Project card listing the web project's options, a progress card with files, secrets, git, shards and type-check ticked, and a green card with the next commands.",
    caption: "<code>azu new blog --db sqlite --no-joobq --yes</code>: 58 files, a first commit, the shards installed and the project type-checked.",
  },
  "cli-generate": {
    ...term,
    width: 2068,
    height: 1512,
    title: "azu generate scaffold",
    alt: "The preview of azu generate scaffold Post: a list of 29 new and 2 changed files on the left, the generated create endpoint on the right, and the keys to write or cancel.",
    caption: "On a terminal <code>azu generate</code> shows what it would write, and type-checks the project with those files, before you press Enter. <code>azu undo</code> reverts it.",
  },
  "cli-routes-doctor": {
    ...term,
    width: 1852,
    height: 1352,
    title: "azu routes, azu doctor",
    alt: "Terminal output of azu routes, a table of nine routes with method, path, endpoint and request to response types, followed by azu doctor with nine checks passing.",
    caption: "<code>azu routes</code> prints each route with its endpoint and contract types; <code>azu doctor</code> checks Crystal, the shards, the database, the environment and the port.",
  },
  "cli-dev-overview": {
    ...term,
    width: 2248,
    height: 1512,
    title: "azu dev",
    alt: "The azu dev terminal dashboard on its Overview panel: a navigation column, a system health card, and cards for uptime, memory, latency, routes, traffic, errors, cache and database of the running app.",
    caption: "<code>azu dev</code> after a few requests to the scaffolded blog. The app reports its own numbers to the terminal: latency, traffic, a 404, 56 queries.",
  },
  "cli-dev-commands": {
    ...term,
    width: 2248,
    height: 1512,
    title: "azu dev · Commands",
    alt: "The Commands panel of azu dev: the CLI's commands grouped under health, app, database, sessions and other, with the output of azu doctor in the pane beside it.",
    caption: "The Commands panel runs the other commands without leaving the dashboard. Those that change the database ask for a <kbd>y</kbd> first.",
  },
  "cli-dev-build": {
    ...term,
    width: 2248,
    height: 1512,
    title: "azu dev · Build",
    alt: "The Build panel of azu dev: built in 13 seconds, the app's uptime, restarts, crashes and memory, and the application's request log below.",
    caption: "<code>azu dev</code> on its Build panel: the build, the running app and its log. Save a source file and it rebuilds; a failed build keeps the running app.",
  },
  "dev-dashboard-overview": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard",
    alt: "The Azu development dashboard in a browser, Overview page: a health score of 86, uptime, memory, latency, active routes, traffic, errors, cache, database, components and runtime cards.",
    caption: "The development dashboard of the generated app at <code>/dev-dashboard</code>, after the same requests.",
  },
  "dev-dashboard-database": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Database",
    alt: "The Database page of the Azu development dashboard: 28 queries, no slow queries, no N+1 patterns, and a table of recent SQL statements, each with its time, the request that ran it and the call site.",
    caption: "The dashboard's Database page in a generated app: each CQL query with its time, the request that ran it and the line it came from.",
  },
}

const bar = title =>
  `<div class="window-bar"><span class="window-dots" aria-hidden="true"><i></i><i></i><i></i></span><span class="window-title">${title}</span></div>`

// `eager` is for a figure in the first screen; the others load when they come near.
export function render(name, { eager = false } = {}) {
  const shot = shots[name]
  if (!shot) throw new Error(`unknown screenshot ${name}`)
  const src = `{{root}}assets/img/shots/${name}.webp`
  const loading = eager ? "" : ` loading="lazy"`
  return `<figure class="capture capture-${shot.kind}">
  <div class="window">
    ${bar(shot.title)}
    <a class="capture-link" href="${src}"><img src="${src}" width="${shot.width}" height="${shot.height}"${loading} decoding="async" alt="${shot.alt}"><span class="sr-only"> (opens the full-size image)</span></a>
  </div>
  <figcaption>${shot.caption}</figcaption>
</figure>`
}
