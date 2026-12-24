// The Azu Toolkit: one entry per project. Each becomes a page under
// ecosystem/<slug>/ and a footer link; `pieces` has the cards of the ecosystem page and the home page.
// `showcase`, further down, lists the applications built with the toolkit.
//
// The words and the code come from each project's own README (and, for the
// "with Azu" part, from Azu's docs). Those repositories are not checked out
// when the site is built, so nothing can verify them here: when a project's
// README changes, update its entry and its files in src/snippets/toolkit/.

import { DOCS_URL } from "./site.mjs"

const GITHUB = "https://github.com/azutoolkit"

export const projects = [
  {
    slug: "cql",
    seo: { title: "CQL: type-safe query builder and ORM for Crystal", description: "CQL is a type-safe query builder and Active Record ORM for Crystal. A misspelled column is a compiler error. SQLite, PostgreSQL, MySQL and CockroachDB." },
    name: "CQL",
    icon: "db",
    accent: "teal",
    repo: `${GITHUB}/cql`,
    docs: `${DOCS_URL}cql/`,
    short: "A type-safe query builder and ORM for SQLite, PostgreSQL, MySQL and CockroachDB.",
    tagline: "A type-safe query builder and Active Record ORM for Crystal.",
    lead: "Schemas, models and queries are Crystal code, so a misspelled column or a value of the wrong type stops the build instead of failing in production. For SQLite, PostgreSQL, MySQL and CockroachDB.",
    facts: ["MIT", "Crystal 1.19.1+", "SQLite · PostgreSQL · MySQL · CockroachDB"],
    features: [
      ["Mistakes stop the build", "A misspelled column, or a string compared with an integer column, is a compiler error with a message that says so."],
      ["Values are always bound", "Every value reaches the database as a parameter. Names that cannot be bound, such as index and alias names, are validated."],
      ["PostgreSQL needs no extra shard", "CQL ships its own wire-protocol driver, with a fiber-safe pool, streaming, pipelining, <code>COPY</code> and <code>LISTEN</code>/<code>NOTIFY</code>."],
      ["Schema and migrations", "Tables, indexes and foreign keys in <code>CQL::Schema.define</code>, and versioned migrations that apply, roll back and redo."],
      ["Models and associations", "Validations, callbacks, scopes, soft deletes and optimistic locking, with <code>belongs_to</code>, <code>has_many</code>, <code>many_to_many</code> and <code>preload</code>."],
      ["Telemetry and N+1 detection", "<code>CQL::Telemetry.subscribe</code> sees every statement, and <code>CQL::Performance</code> adds a profiler and N+1 detection. Both stay off until you enable them."],
    ],
    install: { file: "cql-install.yml", title: "shard.yml" },
    start: { file: "cql-quickstart.cr", title: "src/app.cr", caption: "A schema, two models and the queries they run: the quick start from the CQL README." },
    extra: `
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">The compiler reads your queries</p>
      <h2>Neither of these lines compiles</h2>
      <p class="lead">Take a <code>users</code> table with a text <code>name</code> and an integer <code>age</code>. The first line misspells a column; the second compares an integer column with a string.</p>
    </div>
    <div>
      <div class="window">
        <div class="window-bar"><span class="window-dots" aria-hidden="true"><i></i><i></i><i></i></span><span class="window-title">queries</span></div>
        {{code toolkit/cql-errors.cr}}
      </div>
      <div class="window mt-s">
        <div class="window-bar"><span class="window-dots" aria-hidden="true"><i></i><i></i><i></i></span><span class="window-title">crystal build</span></div>
        {{code toolkit/cql-errors.txt label="Compiler errors"}}
      </div>
    </div>
  </div>
</section>`,
    azu: {
      title: "Every query, tied to its request",
      text: `<code>require "azu/cql"</code> declares the schema with <code>Azu::CQL.schema</code>, builds a model from a request contract with <code>FromRequest</code>, and ties every query to the request that ran it. The development dashboard shows slow queries and N+1 patterns, and has a SQL playground.`,
      code: { file: "cql-azu.cr", title: "with azu/cql" },
      link: ["The CQL bridge", "{{doc docs/reference/api/cql-bridge.md}}"],
    },
  },
  {
    slug: "joobq",
    seo: { title: "JoobQ: background jobs and workflows for Crystal", description: "JoobQ runs background jobs and durable workflows for Crystal on your own Redis: typed jobs, retries, dead letters and cron, with the JoobQUI console." },
    name: "JoobQ",
    icon: "queue",
    accent: "amber",
    repo: `${GITHUB}/joobq`,
    docs: `${DOCS_URL}joobq/`,
    short: "Background jobs and durable workflows on your own Redis: typed jobs, retries, dead letters and cron.",
    tagline: "Background jobs and durable workflows for Crystal on your own Redis.",
    lead: "Typed jobs, retries, dead letters and cron, and workflows that pick up where they stopped after a crash. It all runs in any Crystal program, straight on your Redis, with no server to operate.",
    facts: ["MIT", "Crystal 1.22+", "Redis 6.2+"],
    features: [
      ["Durable workflows", "Several steps as one unit: activities, signals, timers and child workflows, with every state change kept as history in Redis. <a href=\"#workflows\">See workflows</a>."],
      ["Typed jobs", "A job is a Crystal struct with typed arguments and a <code>perform</code> method. Enqueue it with <code>MyJob.enqueue(...)</code>."],
      ["Retries with backoff", "A failed job is retried with exponential backoff, or with a retry strategy of your own."],
      ["Dead letters", "A job that runs out of retries, or passes its <code>expires</code> deadline, goes to the dead-letter queue instead of disappearing."],
      ["Cron and delayed jobs", "Recurring jobs on a cron schedule, and jobs that run after a delay."],
      ["Throttling and priorities", "Rate limits per queue, and a worker count per queue so the important ones get more of the machine."],
      ["At-least-once delivery", "A job can run more than once, so write jobs that tolerate redelivery. A worker that is stopped finishes its job first."],
      ["A console: JoobQUI", "Queues, dead letters, workers and workflow runs in the browser, live. Free, MIT licensed and hosted by you. <a href=\"#console\">See JoobQUI</a>."],
    ],
    install: { file: "joobq-install.yml", title: "shard.yml" },
    start: { file: "joobq-quickstart.cr", title: "src/worker.cr", caption: "A job, a queue with two workers and one enqueue: the quick start from the JoobQ README. Among the log lines it prints <code>Processed order 42</code>." },
    extra: `
<section class="section-tight" id="workflows">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Workflows</p>
      <h2>Work that outlives the process running it</h2>
      <p class="lead">A workflow is a declared graph of steps. Each state change is an event appended to the run's history in Redis, and the state is always rebuilt from that history, so a run continues after a worker crashes or is redeployed.</p>
      <p>Workflows ship in the JoobQ shard: activities run as ordinary JoobQ jobs on the queues you already have. <a href="#console">JoobQUI</a>, the console, shows each run as a live graph.</p>
      <p><a class="btn btn-ghost btn-small" href="${DOCS_URL}joobq/how-to/build-and-run-workflows">Build and run workflows <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    <div>
      <div class="window" data-copy>
<div class="window-bar"><span class="window-dots" aria-hidden="true"><i></i><i></i><i></i></span><span class="window-title">src/workflows/checkout.cr</span></div>
{{code toolkit/joobq-workflow.cr}}
</div>
      <p class="sim">A charge retried up to three times, then a wait of up to an hour for an <code>approve</code> signal: the JoobQ workflow DSL.</p>
    </div>
  </div>
  <div class="wrap">
    <div class="cards reveal mt-l">
      <article class="card"><h3>Steps of four kinds</h3><p>Activities, signals to wait for, timers and child workflows. Steps run in sequence, in <code>parallel</code> blocks, or are skipped by a <code>condition</code>.</p></article>
      <article class="card"><h3>Sagas with compensation</h3><p>Give a step a <code>compensate</code> activity. When the workflow fails, is cancelled or times out, the compensations run newest first.</p></article>
      <article class="card"><h3>Retries and timeouts per step</h3><p>Backoff, errors that are not retried, a timeout, a heartbeat and a limit on time spent queued, each set on the step. A timeout on the definition bounds the whole run.</p></article>
      <article class="card"><h3>Signals and queries</h3><p>Send a run a signal from any process, ask it for its state, or wait for its result. Starting a run twice with the same id starts it once.</p></article>
      <article class="card"><h3>Find runs by what they are about</h3><p>Typed search attributes, such as a customer or a total, set at the start or from inside an activity, and a filter to list runs by them.</p></article>
      <article class="card"><h3>Controls for operators</h3><p>Cancel a run, which compensates first, terminate it, or retry one failed step, from code or from JoobQUI. Cancelling and terminating reach child workflows too.</p></article>
    </div>
    <div class="note reveal mt-m"><strong>What it relies on.</strong> A run can only be rebuilt from history Redis kept, and an activity can run more than once: configure Redis to persist, and make activities idempotent with the key the activity context gives them.</div>
    <div class="reveal mt-l">
      <h3>Watch a run in JoobQUI</h3>
      <p>Open a run to see its steps, its history and its search attributes. Signal it, query it, cancel it or retry a failed step from the same page. <a href="${DOCS_URL}joobqui/develop/workflows/operations">Operating runs</a></p>
      <div class="mt-m">{{shot joobqui-workflow}}</div>
    </div>
  </div>
</section>
<section class="section-tight">
  <div class="wrap reveal">
    <p class="eyebrow">Beyond Crystal</p>
    <h2>SDKs and a console</h2>
    <p class="lead">JoobQ is the core. What builds on it, and under which licence:</p>
    <div class="table-scroll mt-m" role="region" aria-label="What builds on JoobQ" tabindex="0">
      <table class="bench-table kit-table">
        <thead><tr><th scope="col">You need</th><th scope="col">Use</th><th scope="col">Licence</th></tr></thead>
        <tbody>
          <tr><th scope="row">Jobs, retries, dead letters and cron in a Crystal application</th><td>The JoobQ shard</td><td>MIT, free</td></tr>
          <tr><th scope="row">Workers in Python, TypeScript, Ruby, Go, Rust, Java, PHP, .NET or Elixir, on queues every language shares</th><td><a href="${DOCS_URL}joobqui/develop/">The JoobQ SDKs</a></td><td>SDKs are MIT; they connect to a JoobQUI server</td></tr>
          <tr><th scope="row"><a href="#workflows">Durable workflows</a>, sagas with compensation, batches, unique jobs, rate limits</th><td><a href="${DOCS_URL}joobq/explanation/durable-workflows">The JoobQ shard</a></td><td>MIT, free</td></tr>
          <tr><th scope="row"><a href="#console">A console for operators</a>: live queues, dead-letter triage, roles, audit log</th><td><a href="${DOCS_URL}joobqui/">JoobQUI</a>, self-hosted on your servers</td><td>MIT, free</td></tr>
        </tbody>
      </table>
    </div>
  </div>
</section>
<section class="section-tight" id="console">
  <div class="wrap reveal">
    <div class="section-head">
      <p class="eyebrow">JoobQUI</p>
      <h2>A console for the people on call</h2>
      <p class="lead">JoobQUI is the operator console for JoobQ: queues, jobs, dead letters, workers and workflow runs in the browser, live. It is a separate, free application (MIT) that you host on your own servers. It works on the Redis your workers already use, and keeps its accounts and audit log in a PostgreSQL database.</p>
    </div>
    {{shot joobqui-overview}}
    <div class="kit-split kit-even mt-l">{{shot joobqui-queues}}{{shot joobqui-dead-letters}}</div>
    <p class="mt-m"><a class="btn btn-ghost btn-small" href="${DOCS_URL}joobqui/quickstart">Install JoobQUI <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a> <a class="btn btn-ghost btn-small" href="${DOCS_URL}joobqui/">JoobQUI documentation <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
  </div>
</section>`,
    azu: {
      title: "A job knows the request that enqueued it",
      text: `<code>require "azu/joobq"</code> makes a job carry the id of the request that enqueued it, holds a job until the response is a success with <code>Azu::Jobs.enqueue_later</code>, and lists a failing request's jobs on the exception page.`,
      code: { file: "joobq-azu.cr", title: "with azu/joobq" },
      link: ["The JoobQ bridge", "{{doc docs/reference/api/joobq-bridge.md}}"],
    },
  },
  {
    slug: "authly",
    seo: { title: "Authly: OAuth 2.0 and OpenID Connect for Crystal", description: "Authly is OAuth 2.0 and OpenID Connect for Crystal: run an authorization server, or protect an API with access tokens." },
    name: "Authly",
    icon: "key",
    accent: "violet",
    repo: `${GITHUB}/authly`,
    docs: `${DOCS_URL}authly/`,
    short: "OAuth 2.0 and OpenID Connect, as an authorization server or to protect an API.",
    tagline: "OAuth 2.0 and OpenID Connect for Crystal.",
    lead: "A library built on Crystal's standard <code>HTTP::Handler</code>. Mount it as an authorization server, protect your API routes as a resource server, or run both in the same process.",
    facts: ["MIT", "Crystal 1.22+", "No framework required"],
    features: [
      ["The OAuth 2.0 grants", "Authorization code, client credentials, refresh tokens with rotation and reuse detection, device authorization and challenge-response."],
      ["OpenID Connect", "ID tokens, <code>/oauth/userinfo</code>, discovery at <code>/.well-known/openid-configuration</code> and a JWKS endpoint."],
      ["Social sign-in", "Adapters for Google, GitHub, Apple, Microsoft Entra ID and Discord, and for any OAuth 2.0 or OpenID Connect provider. ID tokens are verified against the provider's keys, and the flow is bound to the browser that started it."],
      ["Advanced security", "PKCE with <code>S256</code> enforced, pushed authorization requests, JARM, certificate-bound access tokens and dynamic client registration."],
      ["Token lifecycle", "JWT or opaque tokens, asymmetric key rotation, introspection and revocation."],
      ["Resource server", "<code>Authly::Handler::Bearer</code> verifies the token and its audience; <code>Authly::Handler::RequireScope</code> enforces scopes per route."],
    ],
    install: { file: "authly-install.yml", title: "shard.yml" },
    start: { file: "authly-quickstart.cr", title: "server.cr", caption: "An authorization server and a protected API in one file: the quick start from the Authly README." },
    extra: `
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Try it</p>
      <h2>Issue a token, call the API</h2>
      <p class="lead">With the server above running, the billing service asks for a token with its client credentials and uses it on the protected route.</p>
    </div>
    <div class="window" data-copy>
      <div class="window-bar"><span class="window-dots" aria-hidden="true"><i></i><i></i><i></i></span><span class="window-title">terminal</span></div>
      {{code toolkit/authly-curl.sh}}
    </div>
  </div>
</section>`,
    azu: {
      title: "Roles and scopes, declared on the route",
      text: `Azu has an Authly authenticator beside its bearer and JWT ones: <code>config.auth.authly(verifier)</code> turns an Authly token into the request's principal. An endpoint then says what it needs with <code>require_role</code> and <code>require_scopes</code>, and the router answers 401 or 403 before <code>call</code> runs.`,
      code: { file: "authly-azu.cr", title: "an Azu endpoint" },
      link: ["Authentication and authorization", "{{doc docs/reference/api/auth.md}}"],
    },
  },
  {
    slug: "session",
    seo: { title: "Session: type-safe sessions for Crystal", description: "Session gives Crystal apps type-safe sessions, stored in a cookie, in memory or in Redis." },
    name: "Session",
    icon: "cookie",
    accent: "teal",
    repo: `${GITHUB}/session`,
    docs: `${DOCS_URL}session/`,
    short: "Type-safe sessions in a cookie, in memory or in Redis.",
    tagline: "Type-safe session management for Crystal.",
    lead: "A session is a Crystal class with typed properties, kept in a cookie, in memory, in Redis or in clustered Redis.",
    facts: ["MIT", "Crystal 1.22.1+", "Cookie · Memory · Redis"],
    features: [
      ["Sessions are classes", "Define the session's data as properties of a Crystal class, and the compiler checks every read and write."],
      ["Four stores", "Cookie, memory, Redis or clustered Redis. Pick the one that fits and change it in one place."],
      ["Encrypted and signed", "AES-256 encryption, HMAC-SHA256 signatures, PBKDF2 key derivation and client binding."],
      ["Safe cookie defaults", "Cookies are <code>HttpOnly</code>, <code>Secure</code> and <code>SameSite=Strict</code> unless you say otherwise."],
      ["Built for a bad day", "Circuit breakers, retries and graceful degradation when the store behind the sessions misbehaves."],
      ["Flash messages", "<code>context.flash</code> carries a message to the next request, and <code>flash.now</code> to this one."],
    ],
    install: { file: "session-install.yml", title: "shard.yml" },
    start: { file: "session-quickstart.cr", title: "session.cr", caption: "A session class, a store and a first session: the quick start from the Session README." },
    extra: "",
    azu: {
      title: "A typed session on every request",
      text: `Azu reads sessions through <code>Azu::SessionAdapter</code>, and <code>require "session/azu"</code> fills it: an endpoint gets a typed <code>context.session</code> and <code>context.flash</code>, with the secret read through <code>Azu::Env.secret</code>.`,
      code: { file: "session-azu.cr", title: "with session/azu" },
      link: ["Use sessions", "{{doc docs/how-to/middleware/use-sessions.md}}"],
    },
  },
  {
    slug: "cli",
    seo: { title: "Azu CLI: generate Crystal web apps and scaffolds", description: "The Azu CLI creates Crystal web projects and generates scaffolds, models, frontends, mailers and authentication, then runs them with azu dev." },
    name: "Azu CLI",
    icon: "terminal",
    accent: "amber",
    repo: `${GITHUB}/azu_cli`,
    docs: `${DOCS_URL}cli/`,
    docsLabel: "Commands",
    short: "Creates projects and generates scaffolds, models, frontends, mailers and authentication.",
    tagline: "The command line for the Azu Toolkit.",
    lead: "It creates Azu projects, generates code, manages the CQL database and runs a development server that rebuilds when your sources change.",
    facts: ["MIT", "Crystal 1.22.1+", "Web, API, CLI and agentic projects"],
    features: [
      ["Project generator", "<code>azu new</code> creates a web, API or CLI project, or with <code>--type agentic</code> an app that AI agents use for the people who sign in. <code>--docker</code> adds a multi-stage Dockerfile; a GitHub Actions workflow comes by default."],
      ["Generators", "Models, endpoints, CRUD scaffolds, migrations, services, requests, pages, channels, jobs, mailers and feature flags; policies, model questions, durable runs and MCP tools for what agents do."],
      ["Frontends", "<code>azu new --frontend</code> sets up Vite, or Inertia with the page components of your choice; <code>scaffold --inertia</code> writes the CRUD pages as components, and <code>azu dev</code> runs Vite beside the app."],
      ["Authentication", "<code>azu generate auth</code> writes session sign-in; <code>--social</code> adds sign-in with Google, GitHub and other providers through Authly."],
      ["Database commands", "Create, migrate, roll back, seed, reset and status, on CQL migrations."],
      ["Development server", "<code>azu dev</code> rebuilds and restarts the app when sources change, and keeps the running app when a build fails."],
      ["Diagnostics", "<code>azu routes</code> lists the routes, <code>azu doctor</code> checks the environment and <code>azu console</code> opens Crystal's interpreter with the app loaded."],
      ["Ready for coding agents", "Every new project has an <code>AGENTS.md</code> with its commands, layout and rules, and <code>azu mcp</code> connects an assistant to the toolkit. <code>azu verify --json</code> checks a change in one run. <a href=\"{{root}}ecosystem/ai-agents/\">Azu and AI agents</a>."],
      ["OpenAPI", "Export a document from the code, or generate code from a document."],
    ],
    install: { file: "cli-install.sh", title: "terminal" },
    start: { file: "cli-quickstart.sh", title: "terminal", caption: "A project, a CRUD scaffold, a database and a running server. Then open <code>http://localhost:4000/posts</code>." },
    extra: `
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">azu new</p>
      <h2>A project that already compiles</h2>
      <p class="lead">One command writes the project, generates its secrets into a git-ignored <code>.env</code>, makes the first commit, installs the shards and type-checks the result. Without <code>--yes</code> it asks, one step per option.</p>
    </div>
    {{shot cli-new}}
  </div>
</section>
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Generators</p>
      <h2>One line per piece</h2>
      <p class="lead">Each generator writes code in the same contract style as the rest of the app, and a scaffold adds its section to the navigation.</p>
    </div>
    <div class="window" data-copy>
      <div class="window-bar"><span class="window-dots" aria-hidden="true"><i></i><i></i><i></i></span><span class="window-title">terminal</span></div>
      {{code toolkit/cli-generators.sh}}
    </div>
  </div>
</section>
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Preview</p>
      <h2>See the files before they exist</h2>
      <p class="lead">A generator run on a terminal opens a preview: every file it would create or change, with its content. <code>--dry-run</code> prints the same plan and writes nothing.</p>
    </div>
    {{shot cli-generate}}
  </div>
</section>
<section class="section-tight" id="dev">
  <div class="wrap reveal">
    <div class="section-head">
      <p class="eyebrow amber">azu dev</p>
      <h2>A dashboard in the terminal</h2>
      <p class="lead"><code>azu dev</code> builds the app, runs it and rebuilds when a source file changes. On a terminal it opens a dashboard: the build, the app's requests, queries, errors and log, sent by the app itself.</p>
    </div>
    {{shot cli-dev-overview}}
  </div>
</section>
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Commands panel</p>
      <h2>The other commands, one key away</h2>
      <p class="lead">Migrations, tests, routes and the doctor run from the dashboard while the app keeps serving. A Console panel evaluates Crystal with the app loaded.</p>
    </div>
    {{shot cli-dev-commands}}
  </div>
</section>
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Pipeline panel</p>
      <h2>The middleware chain, drawn</h2>
      <p class="lead">The Pipeline panel is a flowchart of the handlers the app registered, in order, each with a line on what it does: the request goes down, the response comes back up. <kbd>M</kbd> shows the chain as Mermaid text to paste into a document. It needs an app on azu 1.6.2 or newer.</p>
    </div>
    {{shot cli-dev-pipeline}}
  </div>
</section>
<section class="section-tight">
  <div class="wrap reveal">
    <div class="section-head">
      <p class="eyebrow amber">Mailers and Features</p>
      <h2>Mail and flags, in the terminal</h2>
      <p class="lead">An app that sends mail or defines feature flags gets two more panels: each delivery with its mailer, transport and outcome, and each flag with what decides it. The same data is in the browser on the <a href="{{root}}ecosystem/developer-dashboard/">development dashboard</a>.</p>
    </div>
    <div class="kit-split kit-even">
      {{shot cli-dev-mailers}}
      {{shot cli-dev-features}}
    </div>
  </div>
</section>
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Diagnostics</p>
      <h2>What is routed, and what is wrong</h2>
      <p class="lead"><code>azu routes</code> reads the routes and their contract types from the compiled app. <code>azu doctor</code> runs checks that change nothing and says which one failed.</p>
    </div>
    {{shot cli-routes-doctor}}
  </div>
</section>`,
    azu: null,
  },
]

// Applications built with the toolkit. They are not shards, so they are not in `projects`: each gets a page under
// ecosystem/<slug>/, a card in the "Built with the toolkit" section of the toolkit page and a footer
// link. `docs` is its space in the docs portal (website/portal/projects.mjs) or, without one, its repository. The words come from the application's own README and
// docs, and the screenshots from the running application (lib/shots.mjs).
export const showcase = [
  {
    slug: "vintage",
    name: "Vintage",
    icon: "vintage",
    accent: "wine",
    mark: "vintage-mark.svg",
    shot: "vintage-review",
    stack: "An application built with Azu, CQL, JoobQ, Session and Authly.",
    repo: `${GITHUB}/vintage`,
    docs: `${DOCS_URL}vintage/`,
    short: "Intent-first code review and landing for teams that ship with coding agents.",
    tagline: "Intent-first code review and landing for teams that ship with coding agents.",
    lead: "Vintage sits over Git and GitHub. It shows what a change is meant to do before the diff, orders the diff by risk, lets a reviewer hand an instruction to the agent that wrote the change, and lands approved work through a queue that keeps the default branch green.",
    facts: ["MIT", "Crystal 1.22.1+", "PostgreSQL · Redis", "MCP and HTTP for agents"],
    built: "Azu serves the pages, the MCP server and the agent API; CQL holds the data; JoobQ runs every Git and GitHub operation; Session and Authly sign people in with GitHub.",
    features: [
      ["Intent before the diff", "A review opens with what the change does, why, and the author's claims. Each claim that points at a line shows \"In the diff\" or \"Not in the diff\"."],
      ["The diff ordered by risk", "Every hunk is tagged: security sensitive, public API, logic, tests, moved, generated, formatting, comments. What must be read closely comes first, and mechanical changes are folded."],
      ["Policies", "Who has to approve which kind of change, as a short YAML file per organization. A repository adds rules of its own, read at the commit the change started from."],
      ["Agents as authors", "A coding agent opens reviews in its own name over MCP or HTTP, answers the instructions reviewers leave in threads, and asks for its change to land. It cannot approve its own change. <a href=\"{{root}}ecosystem/ai-agents/\">Azu and AI agents</a>."],
      ["A landing queue", "Approved reviews are squashed, one commit each, and tested together on a branch. The default branch moves only to the commit that was tested."],
      ["Pull requests, if you want them", "Per repository, a review and a GitHub pull request can be two views of one change, with a <code>vintage/review</code> commit status."],
    ],
    // Which piece of the toolkit does what, from Vintage's architecture page.
    pieces: [
      ["Azu", "{{root}}features/", "Endpoints with typed requests and one response type, Jinja templates, the handler chain (CSRF, security headers, request ids), the OpenAPI document of the agent API, and pub/sub for live updates."],
      ["CQL", "{{root}}ecosystem/cql/", "Models, queries and migrations on PostgreSQL."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "The background jobs on Redis: syncing an organization, reading a revision, stepping a landing queue, mirroring a pull request."],
      ["Session", "{{root}}ecosystem/session/", "The signed-in session, kept in an encrypted cookie."],
      ["Authly", "{{root}}ecosystem/authly/", "Sign-in with GitHub."],
      ["Azu CLI", "{{root}}ecosystem/cli/", "The project was created with <code>azu new</code>; <code>azu dev</code>, the database commands and the generators are how it is developed."],
    ],
    piecesTitle: "One application, every piece",
    status: ({ name, docs }) => `${name} is version 0.1.0. The review and landing loop is covered by specs, and it ran against the real GitHub for the first time on 2026-12-19, on one computer. <a href="${docs}tutorials/first-installation#what-the-first-run-showed">What that run showed</a>, and what it did not reach, is in its documentation.`,
    sections: ({ docs }) => `<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">The inbox</p>
      <h2>The riskiest review first</h2>
      <p class="lead">Open reviews are grouped by how closely they have to be read: security and high-risk logic at the top, mechanical changes at the bottom. Each row says what the policy still needs.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}explanation/risk-ordering">Why the diff is ordered by risk <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot vintage-inbox}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Policies</p>
      <h2>Who approves what, in a few lines of YAML</h2>
      <p class="lead">A rule matches paths and tags and asks for a team or a number of approvals. The file is read strictly: an unknown key or tag is an error, so a typo cannot quietly loosen a rule.</p>
      <div class="window" data-copy>
${bar("Settings, Default policy")}
{{code toolkit/vintage-policy.yml}}
</div>
    </div>
    {{shot vintage-policy}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Landing</p>
      <h2>Tested as it will land</h2>
      <p class="lead">Up to four approved reviews that touch different files are stacked on the tip of the default branch and pushed to a <code>vintage/landing/</code> branch. When CI passes there, the default branch moves to exactly that commit. A change that fails stays open with the reason, and an agent that wrote it gets the repair as a task.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}explanation/the-landing-queue">The landing queue <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot vintage-landing}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split kit-even reveal">
    <div>
      <p class="eyebrow">Run it</p>
      <h2>Two commands and a GitHub App</h2>
      <p class="lead">The bundle in <code>deploy/</code> runs the web process, the worker, PostgreSQL and Redis with Docker Compose. Then <code>/setup</code> creates the GitHub App.</p>
      <div class="window" data-copy>
${bar("terminal")}
{{code toolkit/vintage-run.sh}}
</div>
      <p class="sim">From the Vintage README. <a href="${docs}tutorials/first-installation">The first installation</a> does it on one computer in about twenty minutes.</p>
    </div>
    <div>
      <p class="eyebrow amber">Connect an agent</p>
      <h2>Claude Code, or anything that speaks MCP</h2>
      <p class="lead">An owner makes the agent under Settings, Agents, and its token is shown once. The agent then has thirteen tools, among them: open a review, read the diff and the feedback, wait for work, report progress, reply, and ask to land.</p>
      <div class="window" data-copy>
${bar("terminal")}
{{code toolkit/vintage-agent.sh}}
</div>
      <p class="sim">From <a href="${docs}how-to/agents/connect-an-agent">Connect an agent</a>. The same operations are a JSON API under <code>/api/v1</code>.</p>
    </div>
  </div>
</section>`,
  },
  {
    slug: "joobqui",
    name: "JoobQUI",
    icon: "joobqui",
    accent: "amber",
    mark: "joobqui-mark.svg",
    shot: "joobqui-overview",
    stack: "An application built with Azu, CQL, JoobQ and Session.",
    repo: `${GITHUB}/joobqui`,
    docs: `${DOCS_URL}joobqui/`,
    short: "The self-hosted operator console for JoobQ queues and workflows.",
    tagline: "The self-hosted operator console for JoobQ queues and workflows.",
    lead: "JoobQUI shows what your background jobs are doing and lets the people on call act on it: queues, jobs, dead letters, schedules, workers and workflow runs in the browser, live. It works on the Redis your JoobQ workers already use, so an existing application needs no change.",
    facts: ["MIT", "One binary", "PostgreSQL · Redis", "SDKs in nine languages"],
    built: "Azu serves the REST API, the live WebSocket stream and the console's files; CQL keeps accounts, tokens and the audit log; JoobQ is what it operates, and sends its mail; Session signs people in.",
    features: [
      ["Live numbers", "Throughput, queue depth and latency percentiles for all queues or one, over windows from one minute to seven days."],
      ["Queues and jobs", "Pause, resume or clear a queue and change its concurrency. Open a job, retry it or delete it. Payload values whose keys look like secrets are masked."],
      ["Dead letters", "See which error stopped each job, then re-drive or purge them one by one or in bulk, with the outcome of each reported."],
      ["Workflow runs", "Each run is a live graph with its event history. Signal it, cancel it with its compensations, or retry the one step that failed."],
      ["Alerts", "Rules on queue size, error rate, throughput or running workers, sent by email, Slack, PagerDuty or a signed webhook."],
      ["Access control", "Viewer, operator and admin roles, an audit log, two-factor authentication, OpenID Connect single sign-on and API tokens with a role and an expiry."],
    ],
    // Which piece of the toolkit does what, from JoobQUI's README and source. It does not use Authly.
    pieces: [
      ["Azu", "{{root}}features/", "The endpoints of the REST API, the channel behind the live stream, and the handler chain. The console itself is a JavaScript application, which Azu serves as static files."],
      ["CQL", "{{root}}ecosystem/cql/", "Models and migrations on PostgreSQL: accounts, API tokens, settings, notification channels and the audit log."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "The queues and workflows it shows and operates, on Redis, and the jobs that send its own mail."],
      ["Session", "{{root}}ecosystem/session/", "The signed-in session, kept in an encrypted cookie."],
    ],
    piecesTitle: "What each piece does here",
    status: ({ name, docs }) => `${name} is version 0.8.0, and its server and its nine SDKs share that version. Only the latest release is supported: fixes ship in new releases. <a href="${docs}operate/changelog">The changelog</a> lists them.`,
    sections: ({ docs }) => `<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Queues</p>
      <h2>Slow one down without a deploy</h2>
      <p class="lead">Each queue has a card with what is waiting, running and dead. Pause it, change how many jobs run at once, or throttle it from the same card.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}develop/throttling">Queue throttling and controls <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot joobqui-queues}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Dead letters</p>
      <h2>What failed, and why</h2>
      <p class="lead">A job that ran out of retries waits here with its queue and its error. Fix the cause, then re-drive the jobs it stopped.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}develop/dead-letters">Dead letters <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot joobqui-dead-letters}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Workflows</p>
      <h2>A run you can follow</h2>
      <p class="lead">The graph shows which steps are done, which is running and which are waiting. The history can be replayed event by event.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}develop/workflows/operations">Operating runs <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot joobqui-workflow}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Run it</p>
      <h2>One container, then a setup page</h2>
      <p class="lead">With PostgreSQL and Redis already running, the server is one container with one volume. Its setup page asks for the two connections and creates the tables.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}quickstart">Quickstart <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    <div>
      <div class="window" data-copy>
${bar("terminal")}
{{code toolkit/joobqui-run.sh}}
</div>
      <p class="sim">From <a href="${docs}operate/deploy/container">A single container</a>; put the release you want in place of <code>vX.Y.Z</code>. The quickstart brings PostgreSQL, Redis and HTTPS with Docker Compose.</p>
    </div>
  </div>
</section>`,
  },
  {
    slug: "authority",
    name: "Authority",
    icon: "shield",
    accent: "violet",
    mark: "authority-mark.svg",
    shot: "authority-overview",
    stack: "An application built with Azu, CQL, JoobQ, Session and Authly.",
    repo: `${GITHUB}/authority`,
    docs: `${GITHUB}/authority/blob/main/docs/`,
    short: "One sign-in for all your applications, on your own server.",
    tagline: "One sign-in for all your applications, on your own server.",
    lead: "Authority is an OAuth 2 and OpenID Connect server. People have one account and one place to sign in; your applications send them there and learn who they are, without ever seeing a password. Administrators get a console, and AI agents get tools that a person keeps in hand.",
    facts: ["MIT", "OAuth 2 · OpenID Connect", "PostgreSQL · Redis", "MCP for agents"],
    built: "Azu serves the pages, the administration API and the MCP tools; CQL holds accounts and the audit log; Authly speaks the protocols; Session keeps the browser signed in; JoobQ sends the mail.",
    features: [
      ["Sign-in pages", "Password, second factor, password reset and other providers such as Google and GitHub. The pages work without JavaScript."],
      ["Modern OAuth only", "Authorization code with PKCE, rotating refresh tokens, device codes, client credentials, token exchange, pushed requests and DPoP. No implicit or password grant."],
      ["A console", "Accounts, applications, scopes, sessions, permissions, settings and signing keys in one place."],
      ["An audit log", "Every change of who may do what, and every sign-in, with who did it and how it ended."],
      ["Tools for agents", "Fourteen tools over MCP. Reading answers at once; the four that change something wait for a person."],
      ["Never the last word", "Agents cannot change roles, passwords, secrets, settings or keys, and cannot delete anything."],
    ],
    // From Authority's README and docs/explanation/architecture.md.
    pieces: [
      ["Azu", "{{root}}features/", "The sign-in pages, the administration API with its OpenAPI document, the MCP server, and the durable runs in which an agent's change waits for a person."],
      ["CQL", "{{root}}ecosystem/cql/", "Accounts, applications, permissions, sessions, signing keys and the audit log on PostgreSQL."],
      ["Authly", "{{root}}ecosystem/authly/", "The protocols: it checks codes, secrets and proofs, and makes the tokens."],
      ["Session", "{{root}}ecosystem/session/", "The browser's signed cookie."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "The worker on Redis: mail, and the changes agents were allowed to make."],
    ],
    piecesTitle: "What each piece does here",
    status: ({ name, docs }) => `${name} is version 2.0.0, a new server with an empty database and other addresses than 1.x. <a href="${docs}how-to/move-from-1x.md">Move an application from 1.x</a> says what to change.`,
    sections: ({ docs }) => `<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Permission</p>
      <h2>People see what they allow</h2>
      <p class="lead">An application asks for scopes, and the person reads them in plain words before allowing any. They can take the permission back later.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}tutorials/first-application.md">Sign people in to an application <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot authority-consent}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Agents</p>
      <h2>An agent asks, a person decides</h2>
      <p class="lead">Agents connect over MCP and see at most what their person may see. When one wants to invite, unlock, sign out or disable, the change waits here until somebody allows it.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}how-to/connect-an-agent.md">Connect an agent <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot authority-agents}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Run it</p>
      <h2>On your computer first</h2>
      <p class="lead">The Compose file starts the server, its worker, PostgreSQL and Redis, and here a mailbox that catches the mail. One more command makes the first account.</p>
      <p><a class="btn btn-ghost btn-small" href="${docs}tutorials/first-application.md">The tutorial <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    <div>
      <div class="window" data-copy>
${bar("terminal")}
{{code toolkit/authority-run.sh}}
</div>
      <p class="sim">From the Authority README, in a checkout of the repository. <a href="${docs}how-to/run-in-production.md">Run it in production</a> says what changes on a server.</p>
    </div>
  </div>
</section>`,
  },
  {
    slug: "northstar",
    name: "Northstar Ledger",
    icon: "northstar",
    accent: "teal",
    mark: "northstar-mark.svg",
    shot: "northstar-queue",
    stack: "An application whose server is built with Azu, CQL and JoobQ.",
    repo: `${GITHUB}/northstar-ledger`,
    docs: `${GITHUB}/northstar-ledger#readme`,
    docsButton: "Read the README",
    short: "Bookkeeping where agents prepare the entries and a person decides.",
    tagline: "Bookkeeping where agents prepare the entries and a person decides.",
    lead: "Northstar Ledger keeps the books of small companies: bills, invoices, the bank, the monthly close and the reports. A bill is read and proposed as an entry, the queue says what is odd about it, and only balanced entries are posted.",
    facts: ["Version 0.1.0", "Double entry", "PostgreSQL · Redis", "Runs on sample books"],
    built: "Azu serves the API and runs the reading of a bill as a durable workflow; CQL keeps the books in PostgreSQL; JoobQ carries the work that follows a change.",
    features: [
      ["A queue of decisions", "Bills that were stopped come first, each with the reason: a closed month, a different bank account, a number already in the books."],
      ["Posted means posted", "An entry needs equal debits and credits and an open period. It never changes afterwards: a correction is a new entry."],
      ["Two people where it counts", "A large bill or a vendor's changed bank account needs two approvals, from two different people."],
      ["Bills read from files", "The worker has Claude read a PDF or an image, checks the answer strictly and proposes a bill. The first bill of a new vendor always waits for a person."],
      ["Invoices and the bank", "Send an invoice by mail or as a private link, then match the bank line that pays it."],
      ["Reports and the close", "Income statement, balance sheet and cash flow for any period. Months are locked in order, for good."],
    ],
    // From the READMEs of the repository and of its server/. It uses neither Session nor Authly.
    pieces: [
      ["Azu", "{{root}}features/", "The API with its OpenAPI document, contracts on what an invoice is owed, mail, and the durable run that reads, proposes and posts a bill. The interface is a JavaScript application of its own."],
      ["CQL", "{{root}}ecosystem/cql/", "The books on PostgreSQL, where triggers refuse an unbalanced entry or a changed one."],
      ["JoobQ", "{{root}}ecosystem/joobq/", "What follows from a change, on Redis: reading bills, matching bank lines, sending mail. PostgreSQL says what is done, so an empty Redis loses no work."],
    ],
    piecesTitle: "What each piece does here",
    status: ({ name }) => `${name} is version 0.1.0. It never sends money: payments are made at the bank and recorded here.`,
    sections: ({ repo }) => `<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Overview</p>
      <h2>Where the company stands</h2>
      <p class="lead">Cash, what customers owe, what is owed to vendors, what needs attention, and the next 30 days if everybody pays on time.</p>
      <p><a class="btn btn-ghost btn-small" href="${repo}#rules">The rules it follows <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot northstar-overview}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow amber">Bank</p>
      <h2>Every line explained</h2>
      <p class="lead">A bank line is matched to payments, to open invoices or bills, or to an account such as bank fees. It settles by itself only when one payment has that exact amount.</p>
      <p><a class="btn btn-ghost btn-small" href="${repo}/tree/main/server#work">What the worker does <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    {{shot northstar-bank}}
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Run it</p>
      <h2>Try it with sample books</h2>
      <p class="lead">The interface runs on sample books kept in the browser, without a server. The Crystal server keeps real ones in PostgreSQL, and its README says how to connect the two.</p>
      <p><a class="btn btn-ghost btn-small" href="${repo}/tree/main/server#readme">The server <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    <div>
      <div class="window" data-copy>
${bar("terminal")}
{{code toolkit/northstar-run.sh}}
</div>
      <p class="sim">From the Northstar Ledger README, in a checkout of the repository.</p>
    </div>
  </div>
</section>`,
  },
]

const icon = name => `<svg class="i" aria-hidden="true"><use href="#i-${name}"/></svg>`
const bar = title => `<div class="window-bar"><span class="window-dots" aria-hidden="true"><i></i><i></i><i></i></span><span class="window-title">${title}</span></div>`
const window_ = ({ file, title }) => `<div class="window" data-copy>\n${bar(title)}\n{{code toolkit/${file}}}\n</div>`

// The source of one project's page, in the same form as a file in src/pages.
export function page(project) {
  const { slug, name, azu } = project
  const others = projects.filter(other => other !== project)
  const body = `
<section class="page-hero">
  <div class="wrap">
    <p class="crumbs"><a href="{{root}}ecosystem/">Ecosystem</a> <span aria-hidden="true">/</span> ${name}</p>
    <div class="kit-title reveal">
      <div class="card-icon accent-${project.accent}">${icon(project.icon)}</div>
      <h1>${name}</h1>
    </div>
    <p class="kit-tagline">${project.tagline}</p>
    <p class="lead">${project.lead}</p>
    <div class="hero-cta">
      <a class="btn btn-primary" href="${project.repo}">${icon("github")} ${name} on GitHub</a>
      <a class="btn btn-ghost" href="${project.docs}">${project.docsLabel || "Documentation"} <svg class="i i-out" aria-hidden="true"><use href="#i-out"/></svg></a>
    </div>
    <ul class="hero-meta">${project.facts.map(fact => `<li class="pill">${fact}</li>`).join("")}</ul>
  </div>
</section>

<section class="section-tight">
  <div class="wrap">
    <h2 class="sr-only">What ${name} gives you</h2>
    <div class="cards reveal">
${project.features.map(([title, text]) => `      <article class="card"><h3>${title}</h3><p>${text}</p></article>`).join("\n")}
    </div>
  </div>
</section>

<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">Start here</p>
      <h2>${slug === "cli" ? "Install it" : "Add the shard"}</h2>
      <p class="lead">${slug === "cli" ? "Build the <code>azu</code> binary from the repository:" : "Add it to <code>shard.yml</code> and run <code>shards install</code>:"}</p>
      ${window_(project.install)}
    </div>
    <div>
      ${window_(project.start)}
      <p class="sim">${project.start.caption}</p>
    </div>
  </div>
</section>
${project.extra}
${
  azu
    ? `
<section class="section-tight">
  <div class="wrap kit-split reveal">
    <div>
      <p class="eyebrow">With Azu</p>
      <h2>${azu.title}</h2>
      <p class="lead">${azu.text}</p>
      <p><a class="btn btn-ghost btn-small" href="${azu.link[1]}">${azu.link[0]} <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a></p>
    </div>
    ${window_(azu.code)}
  </div>
</section>`
    : `
<section class="section-tight">
  <div class="wrap reveal">
    <div class="note"><strong>With Azu.</strong> The CLI is where most Azu apps start: <a href="{{root}}get-started/">Get started</a> walks through a first project.</div>
  </div>
</section>`
}

<section class="section-tight">
  <div class="wrap">
    <p class="eyebrow">The rest of the toolkit</p>
    <h2 class="kit-more">Made to fit together</h2>
    <div class="kit reveal">
      <article class="card">
        <div class="card-icon">${icon("bolt")}</div>
        <h3>Azu</h3>
        <p>The web framework: typed contracts and built-in real-time.</p>
        <a class="more" href="{{root}}">Azu ${icon("arrow")}</a>
      </article>
${others.map(card).join("\n")}
    </div>
  </div>
</section>
`
  return {
    meta: {
      // The page's title and description in search results: say what it is and that it is for Crystal, once.
      title: project.seo ? `${project.seo.title} · Azu Toolkit` : `${name} · The Azu Toolkit`,
      description: project.seo ? project.seo.description : `${project.tagline} ${project.short}`,
      software: { name, description: project.tagline, repo: project.repo },
      out: `ecosystem/${slug}/index.html`,
      page: "ecosystem",
    },
    body,
  }
}

// The source of one showcase application's page.
export function showcasePage(app) {
  const { slug, name } = app
  const body = `
<section class="page-hero">
  <div class="wrap">
    <p class="crumbs"><a href="{{root}}ecosystem/">Ecosystem</a> <span aria-hidden="true">/</span> <a href="{{root}}ecosystem/#built-with">Built with the toolkit</a> <span aria-hidden="true">/</span> ${name}</p>
    <div class="kit-title reveal">
      <img class="kit-mark" src="{{root}}assets/img/${app.mark}" width="64" height="64" alt="">
      <h1>${name}</h1>
    </div>
    <p class="kit-tagline">${app.tagline}</p>
    <p class="lead">${app.lead}</p>
    <div class="hero-cta">
      <a class="btn btn-primary" href="${app.docs}">${app.docsButton || "Documentation"} <svg class="i i-arrow" aria-hidden="true"><use href="#i-arrow"/></svg></a>
      <a class="btn btn-ghost" href="${app.repo}">${icon("github")} ${name} on GitHub</a>
    </div>
    <ul class="hero-meta">${app.facts.map(fact => `<li class="pill">${fact}</li>`).join("")}</ul>
  </div>
</section>

<section class="section-tight">
  <div class="wrap reveal">
    {{shot ${app.shot} eager="yes"}}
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

${app.sections(app)}

<section class="section-tight" id="built-with">
  <div class="wrap reveal">
    <div class="section-head">
      <p class="eyebrow">Built with the toolkit</p>
      <h2>${app.piecesTitle}</h2>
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
    <div class="note"><strong>Status.</strong> ${app.status(app)}</div>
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
      title: `${name} · Built with the Azu Toolkit`,
      description: `${app.tagline} ${app.stack}`,
      out: `ecosystem/${slug}/index.html`,
      page: "ecosystem",
    },
    body,
  }
}

// A card that links to the project's page ("the rest of the toolkit").
export function card(project) {
  return `      <article class="card">
        <div class="card-icon accent-${project.accent}">${icon(project.icon)}</div>
        <h3>${project.name}</h3>
        <p>${project.short}</p>
        <a class="more" href="{{root}}ecosystem/${project.slug}/">${project.name} ${icon("arrow")}</a>
      </article>`
}

// The wide card of a showcase application. A card is not a link itself: its title and its links are, so nothing nests.
const out = `<svg class="i i-out" aria-hidden="true"><use href="#i-out"/></svg>`

function kitCard({ name, icon: glyph, accent, tagline, lead, facts, note, page, pageLabel, repo, docs, docsLabel, featured, heading = "h2" }) {
  return `    <article class="kit-card accent-${accent}${featured ? " kit-card-azu" : ""}">
      <header class="kit-card-head">
        <div class="card-icon accent-${accent}">${icon(glyph)}</div>
        <div>
          <${heading}><a href="${page}">${name}</a></${heading}>
          <p class="kit-card-tagline">${tagline}</p>
        </div>
      </header>
      <p>${lead}</p>
      <ul class="kit-card-facts" aria-label="${name} at a glance">${facts.map(fact => `<li class="pill">${fact}</li>`).join("")}</ul>
      <p class="kit-card-azu-note"><strong>${note[0]}</strong> ${note[1]}</p>
      <ul class="kit-card-links">
        <li><a class="kit-card-more" href="${page}">${pageLabel} ${icon("arrow")}</a></li>
        <li><a href="${repo}" aria-label="${name} repository on GitHub">${icon("github")} Repository</a></li>
        <li><a href="${docs}" aria-label="${name}: ${(docsLabel || "Documentation").toLowerCase()}">${docsLabel === "CLI reference" ? "Reference" : "Docs"} ${out}</a></li>
      </ul>
    </article>`
}

// The ecosystem page's grid: every piece in the same shape (what it is for, what it does, how to add it, where to
// read on). `azu` is what the build knows about Azu itself: { repo, docs, crystal, version }. `compact` marks the
// ones the home page shows, with their short line there. Schema and http2 have no page here: they link to GitHub.
const pieces = azu => [
  { slug: "azu", name: "azu", icon: "bolt", accent: "teal", compact: "Endpoints, live components and channels.",
    purpose: "The web framework: typed endpoints, server-driven UI and real-time.",
    facts: [`v${azu.version}`, `Crystal ${azu.crystal}+`],
    does: ["Requests validated before your code runs", "Spark components, channels and presence", "OpenAPI, MCP tools and a test client from the same types"],
    add: "site/azu-install.yml", page: "{{root}}features/", docs: azu.docs, repo: azu.repo },
  { slug: "cql", name: "cql", icon: "db", accent: "teal", compact: "Queries the compiler checks.",
    purpose: "The data layer: a typed query builder, models and migrations.",
    facts: ["SQLite · PostgreSQL", "MySQL · CockroachDB"],
    does: ["Unknown columns and wrong types fail the build", "Its own PostgreSQL driver, with no extra shard", "Associations, transactions, optimistic locking"],
    add: "toolkit/cql-install.yml", page: "{{root}}ecosystem/cql/", docs: `${DOCS_URL}cql/`, repo: `${GITHUB}/cql` },
  { slug: "azu_cli", name: "azu_cli", icon: "terminal", accent: "violet", compact: "Generators and the <code>azu dev</code> display.",
    purpose: "The command line: create, generate, run, inspect and verify a project.",
    facts: ["Linux · macOS", "Installed, not a dependency"],
    does: ["Generators with a preview and an undo", "A terminal dashboard for the running app", "JSON output for scripts and agents"],
    add: "site/hero.sh", addTitle: "terminal", page: "{{root}}ecosystem/cli/", docs: `${DOCS_URL}cli/`, repo: `${GITHUB}/azu_cli` },
  { slug: "authly", name: "authly", icon: "key", accent: "violet", compact: "Sign-in, tokens and OAuth 2.0.",
    purpose: "Identity: an OAuth 2.0 and OpenID Connect provider inside your app.",
    facts: ["OAuth 2.0 · OIDC", "JWT · PKCE · DPoP"],
    does: ["Issues and verifies access tokens", "Sign-in through other identity providers", "Delegated tokens for agents that act for a person"],
    add: "toolkit/authly-install.yml", page: "{{root}}ecosystem/authly/", docs: `${DOCS_URL}authly/`, repo: `${GITHUB}/authly` },
  { slug: "joobq", name: "joobq", icon: "queue", accent: "amber", compact: "Background jobs and durable workflows.",
    purpose: "Background work on your own Redis, from one job to a long workflow.",
    facts: ["Redis 6.2+", "Workflows included"],
    does: ["Typed jobs with retries, schedules and dead letters", "Workflows that continue after a crash or a deploy", "JoobQUI, a console you host yourself"],
    add: "toolkit/joobq-install.yml", page: "{{root}}ecosystem/joobq/", docs: `${DOCS_URL}joobq/`, repo: `${GITHUB}/joobq` },
  { slug: "http2", name: "http2", icon: "route", accent: "amber", compact: "HTTP/2 for Crystal's own server.",
    purpose: "The protocol: HTTP/2 for the standard library's <code>HTTP::Server</code>.",
    facts: ["RFC 9113 · RFC 7541", "New in December 2026"],
    does: ["Written on Crystal's standard library alone", "Passes the h2spec conformance suite", "Early Hints, priorities and bounded limits"],
    add: "site/http2-install.yml", docs: "{{doc docs/how-to/deployment/enable-http2.md}}", docsLabel: "Use it in Azu", repo: `${GITHUB}/http2` },
  { slug: "schema", name: "schema", icon: "contract", accent: "teal",
    purpose: "Validation: typed objects built from JSON, forms or query parameters.",
    facts: ["JSON · forms · params", "Under every Azu request"],
    does: ["Rules declared beside the fields", "Nested objects and predicates of your own", "<code>valid?</code>, <code>validate!</code> and readable errors"],
    add: "site/schema-install.yml", docs: `${GITHUB}/schema#readme`, repo: `${GITHUB}/schema` },
  { slug: "session", name: "session", icon: "cookie", accent: "amber",
    purpose: "Sessions: typed session objects, signed and encrypted.",
    facts: ["Cookie · memory · Redis", "Clustered Redis"],
    does: ["The session is a class with typed properties", "Stores change without changing your code", "Reads and writes through Azu's session adapter"],
    add: "toolkit/session-install.yml", page: "{{root}}ecosystem/session/", docs: `${DOCS_URL}session/`, repo: `${GITHUB}/session` },
  { slug: "vintage", name: "vintage", icon: "vintage", accent: "wine",
    purpose: "The proof: a code review and landing app built from the other pieces.",
    facts: ["Version 0.1.0", "An application, not a shard"],
    does: ["Shows the intent and the risk before the diff", "Lets agents open reviews, never approve their own", "Tests changes together before they land"],
    add: "toolkit/vintage-run.sh", addTitle: "terminal, in a checkout", page: "{{root}}ecosystem/vintage/", docs: `${DOCS_URL}vintage/`, repo: `${GITHUB}/vintage` },
]

const pieceCard = piece => `    <article class="kit-card accent-${piece.accent}" id="${piece.slug}">
      <header class="kit-card-head">
        <div class="card-icon accent-${piece.accent}">${icon(piece.icon)}</div>
        <h2><a href="${piece.page || piece.repo}">${piece.name}</a></h2>
      </header>
      <p>${piece.purpose}</p>
      <ul class="kit-card-facts" aria-label="${piece.name} at a glance">${piece.facts.map(fact => `<li class="pill">${fact}</li>`).join("")}</ul>
      <ul class="kit-card-does">${piece.does.map(line => `<li>${line}</li>`).join("")}</ul>
      <div class="kit-card-add"><strong>${piece.addTitle || "shard.yml"}</strong>
{{code ${piece.add} label="Adding ${piece.name}"}}</div>
      <ul class="kit-card-links">
        ${piece.page ? `<li><a class="kit-card-more" href="${piece.page}" aria-label="Explore ${piece.name}">Explore ${icon("arrow")}</a></li>` : ""}
        <li><a href="${piece.repo}" aria-label="${piece.name} repository on GitHub">${icon("github")} Repository</a></li>
        <li><a href="${piece.docs}" aria-label="${piece.name}: ${piece.docsLabel || "documentation"}">${piece.docsLabel || "Docs"} ${out}</a></li>
      </ul>
    </article>`

export const grid = azu => pieces(azu).map(pieceCard).join("\n")

// The home page's compact grid: a name and a line, linking to the piece's card on the ecosystem page.
export const compact = azu =>
  pieces(azu).filter(piece => piece.compact).map(piece => `      <article class="card">
        <div class="card-icon accent-${piece.accent}">${icon(piece.icon)}</div>
        <h3>${piece.name}</h3>
        <p>${piece.compact}</p>
        <a class="more" href="{{root}}ecosystem/#${piece.slug}">${piece.name} ${icon("arrow")}</a>
      </article>`).join("\n")

// What ships inside the azu shard behind a require of its own (the toolkit page's second grid).
const modules = [
  { name: "Mail", icon: "mail", accent: "teal", path: "azu/mail", doc: "docs/reference/api/mail.md",
    tagline: "Mailers with Jinja bodies.",
    lead: "An <code>Azu::Mailer</code> builds a message from templates, checks its headers and hands it to a transport chosen by <code>MAIL_URL</code>.",
    facts: ["SMTP, log and memory transports", "Specs read the mailbox"],
    note: "<code>deliver_later</code> sends through a JoobQ job, and the dev dashboard lists recent deliveries." },
  { name: "Vite", icon: "bolt", accent: "amber", path: "azu/vite", doc: "docs/reference/templates/vite.md",
    tagline: "Front-end assets, built by Vite.",
    lead: "<code>vite_tags</code> prints the script and style tags: from the dev server while it runs, from the build manifest otherwise.",
    facts: ["Hot reload in development", "Hashed files in production"],
    note: "<code>azu new --frontend vite</code> sets it up, and <code>azu dev</code> starts Vite beside the app." },
  { name: "Inertia", icon: "layers", accent: "violet", path: "azu/inertia", doc: "docs/reference/api/inertia.md",
    tagline: "JavaScript page components, no API to write.",
    lead: "An endpoint answers with a page component and typed props. Shared props, partial reloads and validation errors follow the Inertia protocol.",
    facts: ["Inertia 3", "Typed props"],
    note: "<code>azu generate scaffold --inertia</code> writes a resource's CRUD pages as components." },
  { name: "Feature flags", icon: "flag", accent: "teal", path: "azu/features", doc: "docs/reference/api/features.md",
    tagline: "Ship it off, turn it on later.",
    lead: "Define a flag in code, then switch it for everyone, for one user or for a percentage. <code>FEATURE_&lt;NAME&gt;</code> in the environment decides first.",
    facts: ["Memory or Redis store", "Percentage rollouts"],
    note: "<code>require_feature</code> guards an endpoint, <code>feature()</code> a template block." },
  { name: "Dev tools", icon: "gauge", accent: "amber", path: "azu/dev", doc: "docs/reference/dev/azu-dev.md",
    page: "{{root}}ecosystem/developer-dashboard/", pageLabel: "See the dashboard",
    tagline: "See what the app is doing.",
    lead: "A dashboard in the browser with requests, SQL and N+1 findings, errors, jobs, mail and feature flags, and a profiler beside it.",
    facts: ["For development", "Browser dashboard"],
    note: "it also feeds the terminal dashboard of <code>azu dev</code>." },
  { name: "Testing", icon: "flask", accent: "violet", path: "azu/testing", doc: "docs/reference/api/testing.md",
    tagline: "Specs through the real router.",
    lead: "A test client that sends requests through the handlers and the router without a socket, with a cookie jar, sessions and WebSocket connections.",
    facts: ["No server to boot", "WebSocket client"],
    note: "the Inertia module adds <code>response.inertia</code>, and specs read sent mail from <code>Azu::Mail.deliveries</code>." },
]

const moduleCard = module => `    <article class="kit-card accent-${module.accent}">
      <header class="kit-card-head">
        <div class="card-icon accent-${module.accent}">${icon(module.icon)}</div>
        <div>
          <h3><a href="${module.page || `{{doc ${module.doc}}}`}">${module.name}</a></h3>
          <p class="kit-card-tagline">${module.tagline}</p>
        </div>
      </header>
      <p>${module.lead}</p>
      <ul class="kit-card-facts" aria-label="${module.name} at a glance"><li class="pill"><code>require "${module.path}"</code></li>${module.facts.map(fact => `<li class="pill">${fact}</li>`).join("")}</ul>
      <p class="kit-card-azu-note"><strong>With the toolkit</strong> ${module.note}</p>
      <ul class="kit-card-links">${module.page ? `
        <li><a class="kit-card-more" href="${module.page}" aria-label="${module.name}: ${module.pageLabel}">${module.pageLabel} ${icon("arrow")}</a></li>` : ""}
        <li><a class="kit-card-more" href="{{doc ${module.doc}}}" aria-label="${module.name}: documentation">Read the reference ${out}</a></li>
      </ul>
    </article>`

export const moduleGrid = () => modules.map(moduleCard).join("\n")

// The "Built with the toolkit" section: one wide card per application, beside a screenshot of it.
const showcaseCard = app =>
  kitCard({
    ...app,
    heading: "h3", // it sits under the section's own heading on both pages
    note: ["Built with", app.built],
    page: `{{root}}ecosystem/${app.slug}/`,
    pageLabel: `See ${app.name}`,
  })

export const showcaseGrid = () =>
  showcase.map((app, index) => `    <div class="kit-split kit-even reveal${index ? " mt-l" : ""}">\n${showcaseCard(app)}\n      {{shot ${app.shot}}}\n    </div>`).join("\n")

export const footerLinks = () =>
  [
    ...projects.map(project => `        <li><a href="{{root}}ecosystem/${project.slug}/">${project.name}</a></li>`),
    ...showcase.map(app => `        <li><a href="{{root}}ecosystem/${app.slug}/">${app.name}</a></li>`),
    `        <li><a href="{{root}}ecosystem/developer-dashboard/">Dev dashboard</a></li>`,
  ].join("\n")
