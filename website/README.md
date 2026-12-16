# The Azu website

The marketing site at <https://azutoolkit.github.io/azu/>. Plain HTML, CSS and a little JavaScript; the build is one
Node script with no dependencies (Node 20 or newer).

```bash
node website/build.mjs            # website/src -> website/_site
node website/build.mjs --serve    # build, then serve http://127.0.0.1:4173/azu/
node website/check.mjs            # links, anchors, snippets, no third-party requests
```

## Where the content comes from

| On the site | Source | So that |
|---|---|---|
| Code samples | `src/snippets/`, which `check.mjs` requires to be code `README.md` shows | a sample is code CI compiles |
| Benchmark charts and tables | `benchmark/snapshots/*.json` (`lib/benchmarks.mjs`) | no number is typed by hand |
| The features page | `docs/explanation/features.md` (`lib/features.mjs`) | the site lists what the docs list |
| The version | `shard.yml` | it follows releases |
| Dashboard and exception page screenshots | `docs/assets/` | one copy of each image |

Pages are `src/pages/*.html` with a small header (`title`, `description`, `out`); `src/partials/layout.html` wraps
them. `{{> name}}` includes a partial, `{{code file}}` a highlighted snippet, `{{bench charts-sqlite}}` a chart.
The page works without JavaScript; `assets/js/site.js` only adds to it. The demos on the home page are simulations
that run in the browser and say so: nothing is sent anywhere, and the site loads nothing from another host (the
fonts are in `src/assets/fonts`, under the SIL Open Font License).

To use a newer benchmark snapshot, change the file names at the top of `lib/benchmarks.mjs` and the versions in the
prose of `src/pages/performance.html`.

## Deployment

`.github/workflows/website.yml` builds and checks the site, then `deploy.sh` copies it into the `gh-pages` branch,
which GitHub Pages serves. The 2021 MkDocs site that branch held lives on under `/legacy/`: the first deploy moved it
there and later deploys replace everything except that folder.

## Themes

The site is black by default and has a paper (light) theme behind the header toggle. Every colour is a custom
property at the top of `src/assets/css/site.css`: `:root` holds the black theme, `:root[data-theme="light"]` the
light one. The choice is kept in `localStorage` (`azu-theme`) and applied by the inline script in
`src/partials/layout.html` before the first paint. Without JavaScript the site is black and the toggle is hidden.

## Toolkit pages

`lib/toolkit.mjs` has one entry per toolkit project (CQL, JoobQ, Authly, Session, Azu CLI). Each entry becomes a
page under `ecosystem/<slug>/`, a card on the toolkit page (`grid()`, which puts a card for Azu first: its facts come
from `shard.yml`), a smaller card on the home page (`cards()`) and a footer link. Their code
samples are in `src/snippets/toolkit/`, copied from each project's README (the "with Azu" samples from Azu's own
docs). Those repositories are not checked out when the site is built, so `check.mjs` cannot compare them: when a
project's README changes, update its entry and its snippets by hand.

## Documentation links

A link to a documentation page is written `{{doc docs/<file>.md}}` (an `#anchor` may follow, in GitHub's form) and
goes to the page on GitBook. `lib/docs.mjs` works out the address from `docs/SUMMARY.md`: the slug of the page's
section, then the file's name, so `docs/reference/api/auth.md` is `reference/auth`. The links in `features.md`
go through the same map. `check.mjs` fails when a built page links to `docs/` on GitHub. The build cannot fetch
GitBook, so after renaming a section in `SUMMARY.md` check a few links by hand once GitBook has synced.
