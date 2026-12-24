# The Azu website

The marketing site at <https://azutoolkit.org/>. Plain HTML, CSS and a little JavaScript; the build is one
Node script with no dependencies (Node 20 or newer).

```bash
node website/build.mjs            # website/src -> website/_site
node website/build.mjs --serve    # build, then serve http://127.0.0.1:4173/
node website/check.mjs            # links, anchors, snippets, no third-party requests
```

## Where the content comes from

| On the site | Source | So that |
|---|---|---|
| Code samples | `src/snippets/`, which `check.mjs` requires to be code `README.md` shows | a sample is code CI compiles |
| Code samples written for the site | `src/snippets/site/`, which nothing checks for you (see below) | the page shows the shortest true example |
| Benchmark charts and tables | `benchmark/snapshots/*.json` (`lib/benchmarks.mjs`) | no number is typed by hand |
| The features page | `docs/explanation/features.md` (`lib/features.mjs`) | the site lists what the docs list |
| The version | `shard.yml` | it follows releases |
| Dashboard and exception page screenshots | `docs/assets/` | one copy of each image |
| CLI, terminal dashboard and dev dashboard screenshots | `src/assets/img/shots/` (`lib/shots.mjs`) | they are real output, retaken as described below |

Pages are `src/pages/*.html` with a small header (`title`, `description`, `out`); `src/partials/layout.html` wraps
them. `{{> name}}` includes a partial, `{{code file}}` a highlighted snippet, `{{bench charts-sqlite}}` a chart.
The page works without JavaScript; `assets/js/site.js` only adds to it. The demos on the home page are simulations
that run in the browser and say so: nothing is sent anywhere, and the site loads nothing from another host (the
fonts are in `src/assets/fonts`, under the SIL Open Font License).

`{{bench absolute-sqlite}}` is the table of measured numbers, and `{{bench number-sqlite scenario="json" metric="rps"}}`
one of them for the prose (`rps`, `p50`, `p99`, `rss`, `percent`; `metric="idle"` needs no scenario).
The HTTP/2 section (`{{bench charts-http2}}`, `{{bench table-http2}}`) reads a snapshot of `benchmark/http2`, which counts
CPU time instead of requests per second.

`src/snippets/site/` holds samples written for the site. The Crystal was type-checked against azu and cql, and the
projects of the get started tracks were generated and run with azu_cli 0.2.0, on 2026-12-24. When you change one, do the
same from a checkout with the shards installed. `query-errors.txt` is what the compiler printed, wrapped.

## No other frameworks

The site describes Azu by what it does. It names no other web, API or UI framework and compares itself with none: the
benchmark charts show Azu against a hand-written `HTTP::Server` and the bare http2 shard. `check.mjs` fails when a page
names one (`FRAMEWORKS`). `features.md` is on the site too, so the rule holds there.

To use a newer benchmark snapshot, change the file names at the top of `lib/benchmarks.mjs` and the versions in the
prose of `src/pages/performance.html`.

## Screenshots

`{{shot name}}` in a page becomes a framed `<figure>` with the image, its size, alt text and caption from
`lib/shots.mjs`; the files are in `src/assets/img/shots/`. Every one shows what the program printed: nothing is drawn
by hand. To retake them (Crystal 1.22.1, Node with Playwright; azu_cli 0.1.62 and azu 1.0 were used for `cli-new`, `cli-generate` and
`cli-routes-doctor`; azu_cli 0.1.64 and azu 1.6.0 for the `cli-dev-*` and `dev-dashboard-*` ones, except
`cli-dev-pipeline` and `dev-dashboard-pipeline`: azu_cli 0.1.70 and azu 1.6.2):

1. Build the CLI (`shards build` in `azu_cli`) and put `bin/azu` on `PATH`. Use a clean `HOME` with a git identity,
   so the prompt reads `~` and `~/blog`.
2. Record each command in a pseudo-terminal of a fixed size: an interactive `bash --norc` started with Python's
   `pty.fork`, `TIOCSWINSZ` set, `TERM=xterm-256color COLORTERM=truecolor`, the command typed into it and every byte it
   writes saved. For a full-screen command save the bytes up to the moment you want.

   | File | Size | Typed |
   |---|---|---|
   | `cli-new` | 98x46 | `azu new blog --db sqlite --no-joobq --yes` (in `~`) |
   | `cli-generate` | 110x37 | `azu generate scaffold Post title:string body:text`, Down eight times; saved before Enter |
   | `cli-routes-doctor` | 98x34 | `azu routes`, then `azu doctor` (after `azu db:setup`) |
   | `cli-dev-overview`, `-commands`, `-build`, `-mailers`, `-features` | 140x44 | `azu dev`; once the app runs, some requests with curl (pages, three form posts with their CSRF token, one 404); then the keys `x`, `d`, `m` and `F` (`p` for `cli-dev-pipeline`) |

   Before `azu dev`, the blog gets mail and flags, so those panels have something to show: `azu` in `shard.yml`
   set to `~> 1.6` and `shards update azu` (a new project pins `~> 1.0.4`, which has no `azu/mail`), then
   `azu generate mailer User welcome password_reset`, `azu generate feature new_checkout --percentage 25` and
   `azu generate feature beta_search`. By hand: `UserMailer.new.welcome("ada@example.com").deliver` in
   `Posts::CreateEndpoint#call`, `Azu::Features.enable :beta_search` at the end of `src/initializers/features.cr`, and
   `MAIL_FROM="Blog <noreply@example.com>"` in `.env.development`.

3. Replay the bytes in xterm.js (`@xterm/xterm`; the first three also used `@xterm/addon-canvas`, which drew the
   later ones at the wrong scale and was left out for them; JetBrains Mono 15 px, background
   `#0b0e14`) in headless Chromium and screenshot the terminal at twice the size; rows below the last line are cut off
   the inline ones. Save as lossless WebP (Pillow: `lossless=True, method=6`).
4. `dev-dashboard-overview`, `-database`, `-mail` and `-features`: while that `azu dev` runs, Playwright at 1440x920,
   `deviceScaleFactor: 2`, `colorScheme: "dark"`, on `/dev-dashboard`, `/dev-dashboard#database`, `#mail` and
   `#features`; WebP quality 90. `dev-dashboard-pipeline` is `/dev-dashboard#routes` at 1440x1240, taken once the
   chart's `svg` is in the page.
5. Update `width`, `height`, `alt` and `caption` in `lib/shots.mjs`: the alt text and the captions quote numbers
   that are in the image.
6. `joobqui-overview`, `-queues`, `-dead-letters` and `-workflow` (the JoobQ and JoobQUI pages) are the JoobQUI console from
   `azutoolkit/joobqui` in mock mode, the way its own `docs/scripts/screenshots.mjs` takes them:
   `NUXT_PUBLIC_MOCK_MODE=true pnpm dev --port 3311` in `frontend/`, then Playwright at 1440x920,
   `deviceScaleFactor: 2`, dark (`localStorage` `joobqui.theme` = `dark`), on `/`, `/queues`, `/dlq` and the Graph tab
   of the first run under `/workflows`; WebP quality 90. The data is synthetic: the console's banner says so, and
   the captions and alt text must keep saying so.
7. `vintage-review`, `-inbox`, `-landing` and `-policy` (the Vintage page) are `azutoolkit/vintage` running on its
   demo seed (`azu db:seed`; its `docs/contributing/setup.md` says how to run it): signed in as the seed's account,
   Playwright at 1280 px wide, `deviceScaleFactor: 2`, `colorScheme: "dark"`, on a review, the inbox, a repository's
   landing page and the organization's default policy; saved as WebP. The data is the seed's, and no page that
   shows a token is photographed.
8. `authority-overview`, `-agents` and `-consent` (the Authority page) are `docs/images/*.png` of
   `azutoolkit/authority`, saved as WebP quality 90. `northstar-queue`, `-overview` and `-bank` are
   `azutoolkit/northstar-ledger` on its sample books: `npm run build && npm start`, then Playwright at 1280x860,
   `deviceScaleFactor: 2`, `colorScheme: "dark"`, on `/`, `/overview` and `/bank`; WebP quality 90.

The files are 41 to 207 KB, about 2.4 MB together. Keep a new one under about 250 KB.

## Deployment

`.github/workflows/website.yml` builds and checks the site, then `deploy.sh` copies it into the `gh-pages` branch,
which GitHub Pages serves. Each deploy replaces the whole branch: the site at the root, the docs portal in `docs/`.

The address is in one place, `lib/site.mjs` (`https://azutoolkit.org/`; `SITE_URL` overrides it): the site, the
portal and the portal's scripts read it from there. The build writes the domain into `CNAME`, which is where GitHub
Pages reads a branch's custom domain from, and `check.mjs` fails without it: a deploy that left it out would take
the domain away. GitHub redirects the old address, `azutoolkit.github.io/azu/`, to the domain. The DNS records
(the apex's `A`/`AAAA` records for GitHub Pages, `www` as a `CNAME` to `azutoolkit.github.io`) are set where the
domain's DNS is hosted, not in this repository.

## Themes

The site is black by default and has a paper (light) theme behind the header toggle. Every colour is a custom
property at the top of `src/assets/css/site.css`: `:root` holds the black theme, `:root[data-theme="light"]` the
light one. The choice is kept in `localStorage` (`azu-theme`) and applied by the inline script in
`src/partials/layout.html` before the first paint. Without JavaScript the site is black and the toggle is hidden.

## Toolkit pages

`lib/toolkit.mjs` has one entry per toolkit project (CQL, JoobQ, Authly, Session, Azu CLI). Each entry becomes a
page under `ecosystem/<slug>/` and a footer link. The cards of the ecosystem page (`grid()`) and the compact ones of
the home page (`compact()`) come from `pieces()`, which also has Azu (its facts come from `shard.yml`), http2 and schema
(no page of their own: they link to GitHub) and Vintage. Their code
samples are in `src/snippets/toolkit/`, copied from each project's README (the "with Azu" samples from Azu's own
docs). Those repositories are not checked out when the site is built, so `check.mjs` cannot compare them: when a
project's README changes, update its entry and its snippets by hand.

The same file has `showcase`: applications built with the toolkit (Vintage, JoobQUI, Authority and Northstar Ledger). An entry is not a shard, so it also gets a page under `ecosystem/<slug>/` (`showcasePage()`), a card with a screenshot in the
"Built with the toolkit" section of the ecosystem page (`showcaseGrid()`, the `{{toolkit_showcase}}`
variable) and a footer link. Its mark is `src/assets/img/<slug>-mark.svg` and the `i-<slug>` symbol in
`src/partials/icons.html`; its accent is a colour pair in `site.css` (`--wine` for Vintage, dark and light; the
others share the site's amber, violet and teal; Authority uses the `i-shield` symbol). `shot` names the screenshot of the card and of the top of the page, and `sections()` is the part
of the page that only this application has.

## The AI-native page

`src/pages/ai-agents.html` (`page: ai`, the "AI-native" item of the top navigation) stays at
`ecosystem/ai-agents/`. The home page has a card for it, and the ecosystem page a banner. Its samples
are in `src/snippets/toolkit/`: the Crystal and the command output are copied from Azu's docs and from the
references of azu_cli, joobq, mcp and ai-skills, and `mcp-tool.json` and `scope-refusal.json` are what Azu printed
for the endpoint beside them. Every capability carries a badge (shipped, preview, in review); move a row of the
status table only when the release exists.

The page is the hero with its outline (`.ai-toc`), the four pillars, then three numbered parts, each opened by a
`<section class="part">` header: Set up (`#setup`), Verify (`#verify`) and In practice (`#practice`), then the status
table. A new section goes inside the part it belongs to, and a new part gets a line in the outline. A section inside a part carries
`part-item` (and `section-head sub` on its heading block), which gives it the smaller heading and the closer spacing; the
columns are the plain `kit-split`. Spacing comes from classes (`mt-s`, `mt-m`, `mt-l`, `actions`, `stack`), not inline styles. A badge sits in
a `.kicker` beside the eyebrow or in a `.badges` line under a pillar's heading, not inside the heading.

## Documentation links

A link to a documentation page is written `{{doc docs/<file>.md}}` (an `#anchor` may follow, in GitHub's form) and
goes to the page on the docs portal (`lib/docs.mjs`). The links in `features.md` go through the same map.
`check.mjs` fails when a built page links to `docs/` on GitHub.

## Docs portal

`portal/` builds <https://azutoolkit.org/docs/> with VitePress from the `docs/` folder of each toolkit
repository (Azu, CQL, JoobQ, Authly, Session, CLI, Vintage). The pages stay in those repositories; see
`portal/README.md`.
