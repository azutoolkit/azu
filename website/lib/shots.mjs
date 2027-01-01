// The screenshots in src/assets/img/shots: real output of the CLI and of a generated app; the joobqui-* ones are
// the JoobQUI console in its mock mode (synthetic data, stated in the image and the caption)
// and the vintage-*, authority-* and northstar-* ones are those applications running on example data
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
    caption: "<code>azu dev</code> after a few requests to the scaffolded blog. The app reports its own numbers to the terminal: 15 requests, a 404, 10 queries.",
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
    alt: "The Azu development dashboard in a browser, Overview page: a health score of 70 with a high error rate flagged; cards for traffic, latency, failed requests and queries; the latest failure, a 404 on GET /nope; the slowest endpoints; and the runtime with uptime, memory and versions.",
    caption: "The development dashboard of the generated app at <code>/dev-dashboard</code>, after the same requests.",
  },
  "dev-dashboard-requests": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Requests",
    alt: "The Requests page of the Azu development dashboard with the trace of POST /posts open beside the list: answered 303 in 1.62 ms by Blog::Posts::CreateEndpoint, and a waterfall of three operations, a committed transaction, the INSERT into posts inside it and a mail from UserMailer.",
    caption: "One <code>POST /posts</code> as a waterfall: the transaction, the <code>INSERT</code> inside it and the mail sent at the end.",
  },
  "dev-dashboard-catalog": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Catalog",
    alt: "The Catalog page of the Azu development dashboard: an architecture map of eight boxes, where the selected service Posts has dashed lines to the mailer UserMailer and the table posts; beside it a drawer about Posts with 12 calls, none failed, the slowest 1.62 ms, what it uses, and its seven endpoints.",
    caption: "The map of the generated app with the service <code>Posts</code> open: the mailer and the table it was seen using, its numbers and its endpoints.",
  },
  "dev-dashboard-database": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Database",
    alt: "The Database page of the Azu development dashboard, Activity view: 10 queries, no slow queries, no N+1 patterns, a query health of 100, and a table of recent SQL statements, each with its time, the request that ran it and the call site.",
    caption: "The dashboard's Database page in a generated app: each CQL query with its time, the request that ran it and the line it came from.",
  },
  "dev-dashboard-mail": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Mail",
    alt: "The Mail page of the Azu development dashboard: a table of three deliveries by UserMailer on the log transport, each with one recipient, the outcome delivered and a duration; below it, the previews of two mails, password_reset and welcome.",
    caption: "The Mail page lists what <code>azu/mail</code> attempted: mailer, transport, recipients, outcome and duration, and the error class when a delivery fails. Below are the previews the app defines.",
  },
  "dev-dashboard-features": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Features",
    alt: "The Features page of the Azu development dashboard: two flags with a switch each, one on. beta_search is on by a switch and can be reset; new_checkout is off on a 25% rollout. A New flag button is at the top.",
    caption: "The Features page lists the flags from <code>azu/features</code>, switches them, and says what decides each one right now.",
  },
  "dev-dashboard-pipeline": {
    ...web,
    width: 2880,
    height: 2780,
    title: "/dev-dashboard · Routes",
    alt: "The Middleware view of the Routes page of the Azu development dashboard: a flowchart from Client through eight numbered handlers, CSRF, RequestId, DevDashboard, PerformanceMonitor, Logger, Rescuer, SecurityHeaders and Static, to the Router and the Endpoint, with solid request arrows going down and dotted response arrows coming back up.",
    caption: "The Middleware view of the generated app: its eight handlers in order, each with what it does, and the round trip of a request.",
  },
  "dev-dashboard-cql": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · CQL Runner",
    alt: "The CQL Runner of the Azu development dashboard: an editor with a three-line snippet that creates a user, prints the number of users and lists the last four; buttons to run, check and explain it; below them the note that the run was rolled back, the four users as a table, the printed line and the SQL statements with their times.",
    caption: "A snippet that adds a user and lists the newest four. Linus is in the result and not in the database: the run was rolled back.",
  },
  "dev-dashboard-rest": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · REST Client",
    alt: "The REST Client of the Azu development dashboard: the list of the app's routes on the left, POST /users with a JSON body on the right, and below it the answer, 201 Created in 5 ms, with its JSON body.",
    caption: "<code>POST /users</code> with a JSON body, sent through the app, CSRF check included.",
  },
  "dev-dashboard-tasks": {
    ...web,
    width: 2880,
    height: 1840,
    title: "/dev-dashboard · Task Runner",
    alt: "The Task Runner of the Azu development dashboard: the task users:seed with a Run button, its output of ten created users, and the list of recent runs with one done.",
    caption: "The task <code>users:seed</code> after a run: its state, what it wrote and the recent runs.",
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
  // Flint (azutoolkit/flint), deploying the small app of its end-to-end tests to two servers in containers.
  "flint-deploy": {
    ...term,
    width: 1712,
    height: 736,
    title: "flint deploy",
    alt: "Terminal output of flint deploy: fourteen steps from lock to unlock, each ticked with its duration, roll-worker the longest with 15.8 seconds, then the release's id and that it is live at shop.example.com.",
    caption: "A small app to two test servers. The 15 seconds of <code>roll-worker</code> are the time a new worker has to stay up before the old one stops.",
  },
  "flint-undo": {
    ...term,
    width: 1712,
    height: 976,
    title: "flint deploy, with a worker that crashes",
    alt: "Terminal output of a failing flint deploy: nine steps ticked, roll-worker crossed out because the new worker does not stay up, then six steps undone, newest first, and the message that the release before still serves.",
    caption: "Undone in about a second, newest step first. Undoing <code>migrate</code> removes its container; the database keeps what the migration did.",
  },
  // An installed desktop app on Linux: the image of azu_cli's docs (docs/assets/native/window.png).
  "native-window": {
    ...web,
    width: 1280,
    height: 560,
    title: "an installed app",
    alt: "A desktop window with a menu bar (My Notes, Edit, Window) above a generated page: a list of three posts with Show, Edit and Delete links and a New post button.",
    caption: "A generated scaffold in the window of an installed app, on Linux. The menu is the app's own.",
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
  // Authority (azutoolkit/authority) with example accounts and example sign-ins, dark theme.
  "authority-overview": {
    ...web,
    width: 2560,
    height: 1600,
    title: "Authority · Overview",
    alt: "The overview of the Authority console: 6 users, 3 applications, 2 sessions and 1 permission; a bar chart of sign-ins and refusals for the last 14 days; and the start of the table of changes and refusals.",
    caption: "Authority's console with example accounts and example sign-ins: who uses the server, and how signing in goes.",
  },
  "authority-agents": {
    ...web,
    width: 2560,
    height: 1160,
    title: "Authority · Agents",
    alt: "The Agents page of the Authority console: under Waiting for a person, the request Sign an account out everywhere, asked by Support assistant on behalf of ada@example.com about mary@example.com, with the buttons Allow and Decline.",
    caption: "An agent's request in the example data. Nothing changes until a person chooses <strong>Allow</strong>.",
  },
  "authority-audit": {
    ...web,
    width: 2560,
    height: 1600,
    title: "Authority · Audit log",
    alt: "The audit log of the Authority console: filters for a name, a subject, the outcome and dates, buttons for CSV and JSON, and rows such as agent_token.create ok, session.sign_in refused, consent.grant ok and client.create ok, each with who did it and to what.",
    caption: "The audit log of the example server, newest first, with a sign-in that was refused.",
  },
  "authority-consent": {
    ...web,
    width: 1800,
    height: 1280,
    title: "Authority · Allow an application",
    alt: "A page that asks Allow Harbor? to a person signed in as ada@example.com. It lists what the application will be able to do: know who you are, see your name and picture, see your email address. The buttons are Refuse and Allow.",
    caption: "What a person sees when an application, here the example Harbor, asks for the first time.",
  },
  // Northstar Ledger (azutoolkit/northstar-ledger) on its sample company, dark theme.
  "northstar-queue": {
    ...web,
    width: 2560,
    height: 1800,
    title: "Northstar Ledger · Queue",
    alt: "The queue in Northstar Ledger: three stopped bills, one dated in a closed month, one that asks for payment to a different bank account and one with the number of a bill already in the books; and six bills that need a decision, two of them marked with how many of two approvals they have.",
    caption: "The queue of the sample company: what was stopped and why, then what needs a decision.",
  },
  "northstar-stopped": {
    ...web,
    width: 1840,
    height: 1800,
    title: "Northstar Ledger · a stopped bill",
    alt: "A bill of 655.20 from Brightline Freight in Northstar Ledger. A red panel says the bank account changed and asks to confirm a call to the vendor. Below are the balanced entry it will post, five checks that passed, and the buttons Give first approval, Edit and Reject. Two people must approve.",
    caption: "All five checks pass, and the bill still waits: the bank account is not the one confirmed before. Sample data.",
  },
  "northstar-bank": {
    ...web,
    width: 1840,
    height: 1800,
    title: "Northstar Ledger · matching a bank line",
    alt: "A deposit of 3,475.44 in Northstar Ledger being matched: invoices 1006 and 1009 of Parallel Cafe are ticked, the entry debits Cash and credits Accounts Receivable with the same amount, and a note says it is posted as 3 entries.",
    caption: "A deposit that pays two invoices in full, with the entry it will post. Sample data.",
  },
  "northstar-overview": {
    ...web,
    width: 2560,
    height: 1800,
    title: "Northstar Ledger · Overview",
    alt: "The overview of Northstar Ledger: cash 178,839.98, customers owe 15,569.52, the company owes 14,410.70, 51,113.13 left over in December; five things that need attention; and the start of a chart of the cash in the next 30 days.",
    caption: "The sample company on one page: what it has, what needs attention, and the cash ahead.",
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
