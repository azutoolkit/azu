// The applications built with the toolkit, in the order the Apps page shows them. An entry is not a shard, so it is
// not in `projects` (lib/toolkit.mjs). It becomes a page under apps/<slug>/, a card beside a screenshot on the Apps
// page and a line in the footer. `docs` is its space in the docs portal (website/portal/projects.mjs), or its README.
//
// The words come from the application's own README and docs, and the screenshots from the running application
// (lib/shots.mjs). Those repositories are not checked out when the site is built, so nothing can verify them here:
// when an application changes, update its entry and its files in src/snippets/toolkit/.

import { DOCS_URL, SITE_URL } from "./site.mjs"
import { GITHUB, bar, card, icon, out, projects } from "./toolkit.mjs"

export const apps = [
  {
    slug: "authority",
    name: "Authority",
    icon: "authority",
    accent: "amber",
    repo: `${GITHUB}/authority`,
    docs: `${DOCS_URL}authority/`,
    seo: { title: "Authority: self-hosted OAuth 2 and OpenID Connect server", description: "One sign-in for all your applications, on your own server: OAuth 2 and OpenID Connect, a console, an audit log, and agents whose changes wait for a person." },
    tagline: "One sign-in for all your applications, on your own server.",
    lead: "Authority is an OAuth 2 and OpenID Connect server with a console for administrators. People sign in once and decide what each application may see. AI agents can help run it, and every change an agent asks for waits until a person allows it.",
    facts: ["MIT", "OAuth 2 · OpenID Connect", "PostgreSQL · Redis", "MCP for agents"],
    built: "Azu serves the pages, the API and the agents' tools; CQL holds the data; Authly speaks the protocols; JoobQ sends the mail and makes approved changes; Session keeps people signed in.",
    shot: "authority-overview",
    features: [
      ["Modern OAuth only", "Authorization code with PKCE, rotating refresh tokens, device codes, client credentials, token exchange, pushed requests and DPoP. There is no implicit or password grant."],
      ["Sign-in pages that need no JavaScript", "Password, second factor, password reset, and sign-in with Google, GitHub and five more. They are plain HTML from the server, on every device."],
      ["A console", "Accounts, applications, scopes, sessions, permissions, settings and signing keys, each behind a role."],
      ["Everything on record", "Each change and each sign-in goes into the audit log with who did it, to what and how it ended. Export it as CSV or JSON."],
      ["Secrets that cannot be read back", "Session tokens, application secrets and agent tokens are random, and only their digest is kept. What must be read back is encrypted with a key that is not in the database."],
      ["Agents ask, people decide", "An agent sees what its person may see. It cannot change roles, passwords, secrets, settings or keys, and it cannot delete anything. <a href=\"{{root}}ecosystem/ai-agents/\">Azu and AI agents</a>."],
    ],
    sections: [
      { eyebrow: "Agents", title: "A request, and a person who answers it",
        lead: "An assistant asked to sign one account out everywhere. Nothing has happened yet: the request waits in the console, with the agent's name and the person it acts for. An allowed change is made by the worker a moment later, and both the request and the decision are in the audit log.",
        more: ["Connect an AI agent", "how-to/connect-an-agent"], shot: "authority-agents" },
      { eyebrow: "Audit log", amber: true, title: "Who did what, and how it ended",
        lead: "New applications, changed settings, permissions given and sign-ins refused, in one list. Search it by name or address, by subject, by outcome or by date.",
        more: ["What is recorded", "reference/audit-log"], shot: "authority-audit" },
      { eyebrow: "Permissions", title: "People see what they agree to",
        lead: "An application asks, and the page says in plain words what it will be able to do and where the person goes next. A permission can be taken back at any time.",
        more: ["Build the first application", "tutorials/first-application"], shot: "authority-consent" },
      { sides: [
        { eyebrow: "Run it", title: "On your machine with Docker",
          lead: "Compose starts the server, its worker, PostgreSQL, Redis and a mailbox that catches the mail. The first account is the administrator's.",
          code: { title: "terminal, in a checkout", file: "authority-run.sh" },
          sim: docs => `From the Authority README. <a href="${docs}how-to/run-in-production">Run it in production</a> has what comes after.` },
        { eyebrow: "Connect an agent", amber: true, title: "One address, one token",
          lead: "Make a token under Agents, Tokens, and choose whether it may only read or also ask for changes. It is shown once and ends after the days you chose.",
          code: { title: "terminal", file: "authority-agent.sh" },
          sim: docs => `From <a href="${docs}how-to/connect-an-agent">Connect an AI agent</a>. The <a href="${docs}reference/agent-tools">tools</a> are listed in the reference.` },
      ] },
    ],
    pieces: [
      ["Azu", "{{root}}features/", "Endpoints with typed requests, the sign-in pages, the OpenAPI document of the administration API, and the agents' tools: an endpoint becomes one with <code>mcp_tool</code>, and <code>confirm: true</code> makes it wait for a person."],
      ["CQL", "{{root}}ecosystem/cql/", "Models, queries and migrations on PostgreSQL."],
      ["Authly", "{{root}}ecosystem/authly/", "The protocols: it checks codes, secrets and proofs, and makes the tokens. Authority decides who people and applications are and what was allowed."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "The worker on Redis: mail, cleaning up, and the durable runs in which an agent's change waits for its decision."],
      ["Session", "{{root}}ecosystem/session/", "The browser's session, kept in an encrypted cookie."],
      ["Azu CLI", "{{root}}ecosystem/cli/", "<code>azu verify</code> checks the project in one command, and <code>azu dev</code> is how it is developed."],
    ],
    status: "Authority is version 2, a new server written on the current toolkit. An application that used version 1 has <a href=\"{{docs}}how-to/move-from-1x\">a page about what changes</a>.",
  },
  {
    slug: "vintage",
    name: "Vintage",
    icon: "vintage",
    accent: "wine",
    repo: `${GITHUB}/vintage`,
    docs: `${DOCS_URL}vintage/`,
    tagline: "Intent-first code review and landing for teams that ship with coding agents.",
    lead: "Vintage sits over Git and GitHub. It shows what a change is meant to do before the diff, orders the diff by risk, lets a reviewer hand an instruction to the agent that wrote the change, and lands approved work through a queue that keeps the default branch green.",
    facts: ["MIT", "Crystal 1.22.1+", "PostgreSQL · Redis", "MCP and HTTP for agents"],
    built: "Azu serves the pages, the MCP server and the agent API; CQL holds the data; JoobQ runs every Git and GitHub operation; Session and Authly sign people in with GitHub.",
    shot: "vintage-review",
    features: [
      ["Intent before the diff", "A review opens with what the change does, why, and the author's claims. Each claim that points at a line shows \"In the diff\" or \"Not in the diff\"."],
      ["The diff ordered by risk", "Every hunk is tagged: security sensitive, public API, logic, tests, moved, generated, formatting, comments. What must be read closely comes first, and mechanical changes are folded."],
      ["Policies", "Who has to approve which kind of change, as a short YAML file per organization. A repository adds rules of its own, read at the commit the change started from."],
      ["Agents as authors", "A coding agent opens reviews in its own name over MCP or HTTP, answers the instructions reviewers leave in threads, and asks for its change to land. It cannot approve its own change. <a href=\"{{root}}ecosystem/ai-agents/\">Azu and AI agents</a>."],
      ["A landing queue", "Approved reviews are squashed, one commit each, and tested together on a branch. The default branch moves only to the commit that was tested."],
      ["Pull requests, if you want them", "Per repository, a review and a GitHub pull request can be two views of one change, with a <code>vintage/review</code> commit status."],
    ],
    sections: [
      { eyebrow: "The inbox", title: "The riskiest review first",
        lead: "Open reviews are grouped by how closely they have to be read: security and high-risk logic at the top, mechanical changes at the bottom. Each row says what the policy still needs.",
        more: ["Why the diff is ordered by risk", "explanation/risk-ordering"], shot: "vintage-inbox" },
      { eyebrow: "Policies", amber: true, title: "Who approves what, in a few lines of YAML",
        lead: "A rule matches paths and tags and asks for a team or a number of approvals. The file is read strictly: an unknown key or tag is an error, so a typo cannot quietly loosen a rule.",
        code: { title: "Settings, Default policy", file: "vintage-policy.yml" }, shot: "vintage-policy" },
      { eyebrow: "Landing", title: "Tested as it will land",
        lead: "Up to four approved reviews that touch different files are stacked on the tip of the default branch and pushed to a <code>vintage/landing/</code> branch. When CI passes there, the default branch moves to exactly that commit. A change that fails stays open with the reason, and an agent that wrote it gets the repair as a task.",
        more: ["The landing queue", "explanation/the-landing-queue"], shot: "vintage-landing" },
      { sides: [
        { eyebrow: "Run it", title: "Two commands and a GitHub App",
          lead: "The bundle in <code>deploy/</code> runs the web process, the worker, PostgreSQL and Redis with Docker Compose. Then <code>/setup</code> creates the GitHub App.",
          code: { title: "terminal", file: "vintage-run.sh" },
          sim: docs => `From the Vintage README. <a href="${docs}tutorials/first-installation">The first installation</a> does it on one computer in about twenty minutes.` },
        { eyebrow: "Connect an agent", amber: true, title: "Claude Code, or anything that speaks MCP",
          lead: "An owner makes the agent under Settings, Agents, and its token is shown once. The agent then has thirteen tools, among them: open a review, read the diff and the feedback, wait for work, report progress, reply, and ask to land.",
          code: { title: "terminal", file: "vintage-agent.sh" },
          sim: docs => `From <a href="${docs}how-to/agents/connect-an-agent">Connect an agent</a>. The same operations are a JSON API under <code>/api/v1</code>.` },
      ] },
    ],
    pieces: [
      ["Azu", "{{root}}features/", "Endpoints with typed requests and one response type, Jinja templates, the handler chain (CSRF, security headers, request ids), the OpenAPI document of the agent API, and pub/sub for live updates."],
      ["CQL", "{{root}}ecosystem/cql/", "Models, queries and migrations on PostgreSQL."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "The background jobs on Redis: syncing an organization, reading a revision, stepping a landing queue, mirroring a pull request."],
      ["Session", "{{root}}ecosystem/session/", "The signed-in session, kept in an encrypted cookie."],
      ["Authly", "{{root}}ecosystem/authly/", "Sign-in with GitHub."],
      ["Azu CLI", "{{root}}ecosystem/cli/", "The project was created with <code>azu new</code>; <code>azu dev</code>, the database commands and the generators are how it is developed."],
    ],
    status: "Vintage is version 0.1.0. The review and landing loop is covered by specs, and it ran against the real GitHub for the first time on 2026-12-19, on one computer. <a href=\"{{docs}}tutorials/first-installation#what-the-first-run-showed\">What that run showed</a>, and what it did not reach, is in its documentation.",
  },
  {
    slug: "northstar-ledger",
    name: "Northstar Ledger",
    icon: "northstar",
    accent: "teal",
    repo: `${GITHUB}/northstar-ledger`,
    docs: `${DOCS_URL}northstar-ledger/`,
    seo: { title: "Northstar Ledger: bookkeeping where agents prepare and people decide", description: "Double-entry books in Crystal and PostgreSQL. Agents prepare the entries, a person decides, and only balanced entries are posted. Built with Azu, CQL and JoobQ." },
    tagline: "Agents prepare the entries, a person decides, and only balanced entries are posted.",
    lead: "Northstar Ledger keeps a company's books: bills, invoices, the bank, the ledger and its reports. A bill is read and checked against what the books already know. If the evidence is incomplete, it stops and says why.",
    facts: ["MIT", "Crystal 1.22.1+", "PostgreSQL · Redis", "Double-entry"],
    built: "Azu serves the API and checks every request; CQL keeps the books in PostgreSQL; JoobQ reads bills, sends invoices and does the daily round. The interface is a separate browser application.",
    shot: "northstar-queue",
    features: [
      ["Balanced, or not at all", "Debits equal credits when the transaction commits, and an entry only goes into an open period. PostgreSQL itself refuses anything else."],
      ["Posted means posted", "An entry never changes. Undoing an approval posts a reversing entry, and a month that is locked stays locked."],
      ["Two people where it counts", "A bill above the limit, or one that names a changed bank account, needs two approvals from two different people."],
      ["The evidence decides", "The score of a bill comes from what is in the books: the vendor, the usual amount, the account, the order. It never comes from what an agent claims about itself."],
      ["Safe to try again", "Every command carries a key. Sent twice, it gets the first answer and posts once."],
      ["Reports that name their gaps", "Income statement, balance sheet and cash flow, for any period, to print or as CSV. Each says itself what the books leave out."],
    ],
    sections: [
      { eyebrow: "Stopped", title: "The bill looks normal. The bank account is new",
        lead: "A changed account is a common sign of invoice fraud. This bill waits until somebody has called the vendor on a number the company already had, and two people have approved it. The entry it would post and everything that was checked are beside the decision.",
        more: ["Bills", "reference/bills"], shot: "northstar-stopped" },
      { eyebrow: "Bank", amber: true, title: "One deposit, two invoices",
        lead: "A line from the bank is matched to payments on their way, to open invoices or bills, or to an account such as bank fees. One line may pay several, and the entries it posts are shown before it is matched.",
        more: ["Bank", "reference/bank"], shot: "northstar-bank" },
      { eyebrow: "Overview", title: "Where the company stands",
        lead: "Cash, what customers owe, what the company owes and what needs attention, then the cash of the next 30 days. Below the forecast is what it does not count: late invoices and bills nobody has decided on.",
        more: ["Overview, reports and aging", "reference/reports"], shot: "northstar-overview" },
      { sides: [
        { eyebrow: "Try it", title: "Sample books in your browser",
          lead: "The interface runs without a server, on the books of a made-up coffee company. The name at the bottom left lets you act as another person, because large bills need two.",
          code: { title: "terminal, in a checkout", file: "northstar-try.sh" },
          sim: docs => `From <a href="${docs}tutorials/getting-started">Getting started</a>, which goes on with the server. It needs Node.js 22 or newer.` },
        { eyebrow: "Keep real books", amber: true, title: "The server and its worker",
          lead: "The server needs an empty PostgreSQL database, and the worker Redis. <code>northstar check</code> compares every journal with its invoices, bills and payments.",
          code: { title: "terminal, in server/", file: "northstar-server.sh" },
          sim: () => `From <a href="${GITHUB}/northstar-ledger/blob/main/server/README.md">the server's README</a>, which also says how to run it in production.` },
      ] },
    ],
    pieces: [
      ["Azu", "{{root}}features/", "One endpoint per command with a typed request and the least role it takes, the OpenAPI document, mail, <code>Azu::Structured</code> to check what a model read from a bill, and runtime contracts on posting."],
      ["CQL", "{{root}}ecosystem/cql/", "The books: tables, migrations and queries on PostgreSQL. Each command is one transaction that first locks its company."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "The worker on Redis. Reading a bill is a durable run that waits for the decision. PostgreSQL says what there is to do, so an empty Redis delays work and loses none."],
    ],
    status: "Northstar Ledger's server is version 0.1.0. The pictures show its sample books, whose clock stands still on December 24, 2026. Bills are paid at your bank and written down here, or paid from here with a bank file or through Plaid: <a href=\"{{docs}}reference/paying-bills\">Paying bills</a> says who has to agree. Its connections to payment services, banks and accounting software are tested against stand-ins, not yet with real accounts.",
  },
  {
    slug: "joobqui",
    name: "JoobQUI",
    icon: "joobqui",
    accent: "violet",
    repo: `${GITHUB}/joobqui`,
    docs: `${DOCS_URL}joobqui/`,
    tagline: "The self-hosted operator console for JoobQ queues and workflows.",
    lead: "JoobQUI shows what your background jobs are doing and lets the people on call act on it: queues, jobs, dead letters, schedules, workers and workflow runs in the browser, live. It works on the Redis your JoobQ workers already use, so an existing application needs no change.",
    facts: ["MIT", "One binary", "PostgreSQL · Redis", "SDKs in nine languages"],
    built: "Azu serves the REST API, the live WebSocket stream and the console's files; CQL keeps accounts, tokens and the audit log; JoobQ is what it operates, and sends its mail; Session signs people in.",
    shot: "joobqui-overview",
    features: [
      ["Live numbers", "Throughput, queue depth and latency percentiles for all queues or one, over windows from one minute to seven days."],
      ["Queues and jobs", "Pause, resume or clear a queue and change its concurrency. Open a job, retry it or delete it. Payload values whose keys look like secrets are masked."],
      ["Dead letters", "See which error stopped each job, then re-drive or purge them one by one or in bulk, with the outcome of each reported."],
      ["Workflow runs", "Each run is a live graph with its event history. Signal it, cancel it with its compensations, or retry the one step that failed."],
      ["Alerts", "Rules on queue size, error rate, throughput or running workers, sent by email, Slack, PagerDuty or a signed webhook."],
      ["Access control", "Viewer, operator and admin roles, an audit log, two-factor authentication, OpenID Connect single sign-on and API tokens with a role and an expiry."],
    ],
    sections: [
      { eyebrow: "Queues", title: "Slow one down without a deploy",
        lead: "Each queue has a card with what is waiting, running and dead. Pause it, change how many jobs run at once, or throttle it from the same card.",
        more: ["Queue throttling and controls", "develop/throttling"], shot: "joobqui-queues" },
      { eyebrow: "Dead letters", amber: true, title: "What failed, and why",
        lead: "A job that ran out of retries waits here with its queue and its error. Fix the cause, then re-drive the jobs it stopped.",
        more: ["Dead letters", "develop/dead-letters"], shot: "joobqui-dead-letters" },
      { eyebrow: "Workflows", title: "A run you can follow",
        lead: "The graph shows which steps are done, which is running and which are waiting. The history can be replayed event by event.",
        more: ["Operating runs", "develop/workflows/operations"], shot: "joobqui-workflow" },
      { eyebrow: "Run it", amber: true, title: "One container, then a setup page",
        lead: "With PostgreSQL and Redis already running, the server is one container with one volume. Its setup page asks for the two connections and creates the tables.",
        more: ["Quickstart", "quickstart"], code: { title: "terminal", file: "joobqui-run.sh" },
        sim: docs => `From <a href="${docs}operate/deploy/container">A single container</a>; put the release you want in place of <code>vX.Y.Z</code>. The quickstart brings PostgreSQL, Redis and HTTPS with Docker Compose.` },
    ],
    // It does not use Authly.
    pieces: [
      ["Azu", "{{root}}features/", "The endpoints of the REST API, the channel behind the live stream, and the handler chain. The console itself is a JavaScript application, which Azu serves as static files."],
      ["CQL", "{{root}}ecosystem/cql/", "Models and migrations on PostgreSQL: accounts, API tokens, settings, notification channels and the audit log."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "The queues and workflows it shows and operates, on Redis, and the jobs that send its own mail."],
      ["Session", "{{root}}ecosystem/session/", "The signed-in session, kept in an encrypted cookie."],
    ],
    status: "JoobQUI is version 0.8.0, and its server and its nine SDKs share that version. Only the latest release is supported: fixes ship in new releases. <a href=\"{{docs}}operate/changelog\">The changelog</a> lists them.",
  },
]

const arrow = `<svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg>`
const mark = app => `{{root}}assets/img/${app.slug}-mark.svg`
const path = app => `apps/${app.slug}/`
const shot = (name, attrs = "") => `{{shot ${name}${attrs}}}`

const words = ({ eyebrow, amber, title, lead }) => `      <p class="eyebrow${amber ? " amber" : ""}">${eyebrow}</p>
      <h2>${title}</h2>
      <p class="lead">${lead}</p>`

const codeWindow = ({ title, file }) => `
      <div class="window" data-copy>
${bar(title)}
{{code toolkit/${file}}}
</div>`

const side = (app, part) => `    <div>
${words(part)}${codeWindow(part.code)}
      <p class="sim">${part.sim(app.docs)}</p>
    </div>`

// Words beside a picture; without a picture, the code takes its place.
const beside = (app, part) => `    <div>
${words(part)}${part.more ? `
      <p><a class="btn btn-ghost btn-small" href="${app.docs}${part.more[1]}">${part.more[0]} ${arrow}</a></p>` : ""}${part.shot && part.code ? codeWindow(part.code) : ""}
    </div>
${part.shot ? `    ${shot(part.shot)}` : `    <div>${codeWindow(part.code)}
      <p class="sim">${part.sim(app.docs)}</p>
    </div>`}`

const section = app => part => `
<section class="section-tight">
  <div class="wrap kit-split${part.sides ? " kit-even" : ""} reveal">
${part.sides ? part.sides.map(half => side(app, half)).join("\n") : beside(app, part)}
  </div>
</section>`

const COUNT = { 3: "three pieces", 4: "four pieces" }
const names = pieces => pieces.map(([piece]) => piece).filter(piece => piece !== "Azu CLI").join(", ").replace(/, ([^,]*)$/, " and $1")

// The source of one application's page, in the same form as a file in src/pages.
export function page(app) {
  const { name } = app
  const body = `
<section class="page-hero">
  <div class="wrap">
    <p class="crumbs"><a href="{{root}}apps/">Apps</a> <span aria-hidden="true">/</span> ${name}</p>
    <div class="kit-title reveal">
      <img class="kit-mark" src="${mark(app)}" width="64" height="64" alt="">
      <h1>${name}</h1>
    </div>
    <p class="kit-tagline">${app.tagline}</p>
    <p class="lead">${app.lead}</p>
    <div class="hero-cta">
      <a class="btn btn-primary" href="${app.docs}">${app.docsLabel ? `Read the ${app.docsLabel}` : "Documentation"} ${arrow}</a>
      <a class="btn btn-ghost" href="${app.repo}">${icon("github")} ${name} on GitHub</a>
    </div>
    <ul class="hero-meta">${app.facts.map(fact => `<li class="pill">${fact}</li>`).join("")}</ul>
  </div>
</section>

<section class="section-tight">
  <div class="wrap reveal">
    ${shot(app.shot, ' eager="yes"')}
  </div>
</section>

<section class="section-tight">
  <div class="wrap">
    <h2 class="sr-only">What ${name} does</h2>
    <div class="cards reveal">
${app.features.map(([title, text]) => `      <article class="card"><h3>${title}</h3><p>${text}</p></article>`).join("\n")}
    </div>
  </div>
</section>
${app.sections.map(section(app)).join("\n")}

<section class="section-tight" id="built-with">
  <div class="wrap reveal">
    <div class="section-head">
      <p class="eyebrow">Built with the toolkit</p>
      <h2>One application, ${COUNT[app.pieces.length] || "every piece"}</h2>
      <p class="lead">${name} is an Azu application written in Crystal. This is what each piece of the toolkit does in it.</p>
    </div>
    <div class="table-scroll" role="region" aria-label="What each piece of the toolkit does in ${name}" tabindex="0">
      <table class="bench-table kit-table">
        <thead><tr><th scope="col">Piece</th><th scope="col">In ${name}</th></tr></thead>
        <tbody>
${app.pieces.map(([piece, href, does]) => `          <tr><th scope="row"><a href="${href}">${piece}</a></th><td>${does}</td></tr>`).join("\n")}
        </tbody>
      </table>
    </div>
    <div class="note"><strong>Status.</strong> ${app.status.replaceAll("{{docs}}", app.docs)}</div>
  </div>
</section>

<section class="section-tight">
  <div class="wrap">
    <p class="eyebrow">The toolkit it is built with</p>
    <h2 class="kit-more">Made to fit together</h2>
    <div class="kit reveal">
${projects.map(card).join("\n")}
    </div>
  </div>
</section>
`
  return {
    meta: {
      title: app.seo ? app.seo.title : `${name} · Built with the Azu Toolkit`,
      description: app.seo ? app.seo.description : `${app.tagline} An application built with ${names(app.pieces)}.`,
      out: `${path(app)}index.html`,
      page: "apps",
    },
    body,
  }
}

// A card is not a link itself: its title and its links are, so nothing nests.
const appCard = app => `      <article class="kit-card accent-${app.accent}">
        <header class="kit-card-head">
          <div class="card-icon accent-${app.accent}">${icon(app.icon)}</div>
          <div>
            <h2><a href="{{root}}${path(app)}">${app.name}</a></h2>
            <p class="kit-card-tagline">${app.tagline}</p>
          </div>
        </header>
        <p>${app.lead}</p>
        <ul class="kit-card-facts" aria-label="${app.name} at a glance">${app.facts.map(fact => `<li class="pill">${fact}</li>`).join("")}</ul>
        <p class="kit-card-azu-note"><strong>Built with</strong> ${app.built}</p>
        <ul class="kit-card-links">
          <li><a class="kit-card-more" href="{{root}}${path(app)}">See ${app.name} ${icon("arrow")}</a></li>
          <li><a href="${app.repo}" aria-label="${app.name} repository on GitHub">${icon("github")} Repository</a></li>
          <li><a href="${app.docs}" aria-label="${app.name}: ${app.docsLabel || "documentation"}">${app.docsLabel || "Docs"} ${out}</a></li>
        </ul>
      </article>`

// The Apps page: one wide row per application, its card beside a screenshot of it.
export const showcase = () =>
  apps.map(app => `    <div class="kit-split app-row reveal" id="${app.slug}">\n${appCard(app)}\n      ${shot(app.shot)}\n    </div>`).join("\n")

export const footerLinks = () => apps.map(app => `        <li><a href="{{root}}${path(app)}">${app.name}</a></li>`).join("\n")

// Addresses that moved: the build writes a page there that forwards to the new one (check.mjs follows each).
export const MOVED = { "ecosystem/vintage/": "apps/vintage/" }

export const forward = to => {
  const target = SITE_URL + to
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Moved</title><meta name="robots" content="noindex"><link rel="canonical" href="${target}"><meta http-equiv="refresh" content="0; url=${"../".repeat(2)}${to}"></head>
<body><main><h1>This page moved</h1><p><a href="${"../".repeat(2)}${to}">Go to its new address</a></p></main></body></html>
`
}
