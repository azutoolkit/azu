// The screenshots in src/assets/img/shots: real output of the CLI and of a generated app; the joobqui-* ones are
// the JoobQUI console in its mock mode (synthetic data, stated in the image and the caption)
// the vintage-* ones are Vintage running on its demo seed, and the authority-* and northstar-* ones those applications
// with made-up data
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
    width: 2520,
    height: 1760,
    title: "azu dev",
    alt: "The azu dev terminal dashboard on its Overview panel: a navigation column ending in Mailers and Features, a system health card at 70, cards for uptime, memory, latency, routes, traffic, errors, cache, database, components and runtime, and the latest log lines and queries of the running app.",
    caption: "<code>azu dev</code> after a few requests to the scaffolded blog. The app reports its own numbers to the terminal: 16 requests, a 404, 8 queries.",
  },
  "cli-dev-commands": {
    ...term,
    width: 2520,
    height: 1760,
    title: "azu dev · Commands",
    alt: "The Commands panel of azu dev: the CLI's commands grouped under health, app, database, sessions and other, with the output of azu doctor, nine checks passing, in the pane beside it.",
    caption: "The Commands panel runs the other commands without leaving the dashboard. Those that change the database ask for a <kbd>y</kbd> first.",
  },
  "cli-dev-build": {
    ...term,
    width: 2520,
    height: 1760,
    title: "azu dev · Build",
    alt: "The Build panel of azu dev: built in 16.9 seconds, the app's uptime, restarts, crashes and memory, and the application's request log below, with three lines from azu.mail.",
    caption: "<code>azu dev</code> on its Build panel: the build, the running app and its log. Save a source file and it rebuilds; a failed build keeps the running app.",
  },
  "cli-dev-mailers": {
    ...term,
    width: 2520,
    height: 1760,
    title: "azu dev · Mailers",
    alt: "The Mailers panel of azu dev: three delivered, none failed, a list of three UserMailer deliveries on the log transport, and the details of the selected one: time, transport, recipients and duration.",
    caption: "The Mailers panel after three posts were created, each sending a welcome email. It shows the mailer, the transport and the outcome, never an address, a subject or a body.",
  },
  "cli-dev-features": {
    ...term,
    width: 2520,
    height: 1760,
    title: "azu dev · Features",
    alt: "The Features panel of azu dev: two flags, one on. new_checkout is off on a 25% rollout, beta_search is on by a switch, and the details pane says what decides the selected flag.",
    caption: "The Features panel: every flag the app defines, whether it is on, and what decides it. The panel only reads; flags change in code or the environment.",
  },
  "cli-dev-pipeline": {
    ...term,
    width: 2520,
    height: 1760,
    title: "azu dev · Pipeline",
    alt: "The Pipeline panel of azu dev: a flowchart of the app's middleware, a Request box and then numbered boxes for CSRF, RequestId, DevDashboard, PerformanceMonitor, Logger, Rescuer and SecurityHeaders, each with a one-line note, joined by a request arrow going down and a response arrow coming up; the card says 8 handlers and shows rows 1 to 37 of 54.",
    caption: "The Pipeline panel draws the handler chain in the order the app registered it: the request goes down, the response comes back up. <kbd>M</kbd> shows the same chain as Mermaid text.",
  },
  "dev-dashboard-overview": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard",
    alt: "The Azu development dashboard in a browser, Overview page: a health score of 70 with a high error rate flagged, uptime, memory, latency, active routes, traffic, errors, cache, database, components and runtime cards.",
    caption: "The development dashboard of the generated app at <code>/dev-dashboard</code>, after the same requests.",
  },
  "dev-dashboard-database": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Database",
    alt: "The Database page of the Azu development dashboard: 8 queries, no slow queries, no N+1 patterns, and a table of recent SQL statements, each with its time, the request that ran it and the call site.",
    caption: "The dashboard's Database page in a generated app: each CQL query with its time, the request that ran it and the line it came from.",
  },
  "dev-dashboard-mail": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Mail",
    alt: "The Mail page of the Azu development dashboard: a table of three deliveries by UserMailer on the log transport, each with one recipient, the outcome delivered and a duration.",
    caption: "The Mail page lists what <code>azu/mail</code> attempted: mailer, transport, recipients, outcome and duration, and the error class when a delivery fails.",
  },
  "dev-dashboard-features": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Features",
    alt: "The Features page of the Azu development dashboard: two flags, one on. beta_search is on by a switch; new_checkout is off on a 25% rollout.",
    caption: "The Features page lists the flags from <code>azu/features</code> and what decides each one right now.",
  },
  "dev-dashboard-pipeline": {
    ...web,
    width: 2880,
    height: 2480,
    title: "/dev-dashboard · Routes",
    alt: "The Routes page of the Azu development dashboard: a flowchart from Client through eight numbered handlers, CSRF, RequestId, DevDashboard, PerformanceMonitor, Logger, Rescuer, SecurityHeaders and Static, to the Router and the Endpoint, with solid request arrows going down and dotted response arrows coming back up.",
    caption: "The Routes page of the generated app: its eight handlers in order, each with what it does, and the round trip of a request.",
  },
  "joobqui-overview": {
    ...web,
    width: 2880,
    height: 1840,
    title: "JoobQUI · Overview",
    alt: "The Overview page of the JoobQUI console in mock mode: tiles for 8 active workflows, 60.6 jobs per second, 48 failed jobs, 5 worker nodes and a p99 of 226 ms, charts of throughput and latency, and the queues with their waiting and busy counts.",
    caption: "The console's Overview in its mock mode, which the banner at the top states: the data is synthetic, the pages are the real ones.",
  },
  "joobqui-workflow": {
    ...web,
    width: 2880,
    height: 1840,
    title: "JoobQUI · Workflows",
    alt: "A workflow run in the JoobQUI console in mock mode: its search attributes, a history slider, and a graph where three completed extract steps feed a running transform step, followed by two pending steps.",
    caption: "One run as a graph: three extract steps done, <code>transform</code> running, two steps pending. The slider above it replays the run's history. The console is in its mock mode: the data is synthetic.",
  },
  "joobqui-dead-letters": {
    ...web,
    width: 2880,
    height: 1840,
    title: "JoobQUI · Dead letters",
    alt: "The Dead letters page of the JoobQUI console in mock mode: a table of jobs that ran out of retries, each with its queue, the error class and message, and when it failed; 39 in total.",
    caption: "Dead letters, each with its queue and the error that stopped it.",
  },
  "joobqui-queues": {
    ...web,
    width: 2880,
    height: 1840,
    title: "JoobQUI · Queues",
    alt: "The Queues page of the JoobQUI console in mock mode: one card per queue with jobs per second, waiting, running and dead counts, utilisation, a concurrency slider, a throttle, and Pause and Clear buttons.",
    caption: "A card per queue: counts, utilisation, concurrency and throttle, and Pause and Clear.",
  },
  // Vintage (azutoolkit/vintage) on its demo seed, dark theme: taken from the running application.
  "vintage-review": {
    ...web,
    width: 2560,
    height: 1800,
    title: "Vintage · a review",
    alt: "A review page in Vintage: the title Pin JWT verification to the key id and add a 30-second replay window, marked high risk; what changes and why; four claims, three marked In the diff and one Not in the diff; what the revision needs before it can land; the files grouped under Read closely, Logic and Mechanical; and panels for approval, threads and revisions.",
    caption: "A review in Vintage's demo data: the intent and the claims come before the diff, the files are grouped by risk, and the panel on the right says which teams still have to approve.",
  },
  "vintage-inbox": {
    ...web,
    width: 2560,
    height: 1520,
    title: "Vintage · Inbox",
    alt: "The Vintage inbox: three open reviews under Security and high-risk logic, each marked High with the team it still needs, and three under Approved, marked Low.",
    caption: "The inbox, riskiest first. Two of the six reviews were opened by agents, and each row says what its policy still needs.",
  },
  "vintage-landing": {
    ...web,
    width: 2560,
    height: 1800,
    title: "Vintage · Landing",
    alt: "The landing page of a repository in Vintage: one review waiting in line, one under test with one of two checks passed, the default branch passing; below, a review that did not land because a check failed, with the agent that wrote it asked to repair it.",
    caption: "A repository's landing page: what is in line, what is under test, what CI said about the newest commits, and a change that did not land, with the reason.",
  },
  "vintage-policy": {
    ...web,
    width: 2560,
    height: 1800,
    title: "Vintage · Default policy",
    alt: "The default policy page in Vintage: four rules in words, such as security-sensitive or logic changes in files matching auth need one approval from the security team; a form to try the policy on an open review; and the policy as YAML.",
    caption: "The organization's policy in words, a trial on an open review, and the YAML it is written in.",
  },
  // Authority (azutoolkit/authority): the pictures of its own documentation, made-up accounts.
  "authority-overview": {
    ...web,
    width: 2560,
    height: 1600,
    title: "Authority · Overview",
    alt: "The Overview page of the Authority console: 6 users, 3 applications, 2 sessions and 1 permission, a chart of sign-ins over 14 days with two signed in and one refused on December 24, and the newest entries of the audit log.",
    caption: "The console's Overview, with the made-up accounts of Authority's documentation.",
  },
  "authority-agents": {
    ...web,
    width: 2560,
    height: 1600,
    title: "Authority · Agents",
    alt: "The Agents page of the Authority console: under Waiting for a person, a Support assistant asks on behalf of ada@example.com to sign the account mary@example.com out everywhere, with the buttons Allow and Decline.",
    caption: "A change an agent asked for, waiting for a person: what it is, on whose behalf, and about which account.",
  },
  "authority-consent": {
    ...web,
    width: 1800,
    height: 1280,
    title: "Authority · Allow an application",
    alt: "The permission page of Authority: Allow Harbor? You are signed in as ada@example.com. It will be able to know who you are, see your name and picture, and see your email address, with the buttons Refuse and Allow.",
    caption: "The page a person sees before an application learns anything about them.",
  },
  // Northstar Ledger (azutoolkit/northstar-ledger) on its sample books, dark theme.
  "northstar-queue": {
    ...web,
    width: 2560,
    height: 1720,
    title: "Northstar Ledger · Queue",
    alt: "The queue of Northstar Ledger: three bills under Stopped, one dated in a closed month, one asking for payment to a different bank account and one with the number of a bill already in the books; and six under Needs your decision, each with a short reason, the amount and how long it has waited.",
    caption: "The queue on the sample books of a made-up company: what was stopped and why, then what needs a decision.",
  },
  "northstar-overview": {
    ...web,
    width: 2560,
    height: 1720,
    title: "Northstar Ledger · Overview",
    alt: "The Overview of Northstar Ledger: cash 178,839.98, customers owe 15,569.52, you owe 14,410.70, 51,113.13 left over in December; five things that need attention; and the start of a chart of cash in the next 30 days.",
    caption: "The company at a glance, on the sample books: the numbers on top, then what needs attention.",
  },
  "northstar-bank": {
    ...web,
    width: 2560,
    height: 1720,
    title: "Northstar Ledger · Bank",
    alt: "The Bank page of Northstar Ledger: 187,709.32 in the bank, 8,869.34 more than the ledger, and five lines to match, among them a payment for invoices 1006 and 1009 in full and one that nothing explains yet.",
    caption: "Five bank lines to match on the sample books, each with what the ledger makes of it.",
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
