// Turns the committed benchmark snapshots into the charts and tables on the site.
// Every number shown is computed here from benchmark/snapshots/*.json, the same
// way the report does it: median requests per second as a percentage of the
// baseline (a hand-written HTTP::Server) in the same scenario.

import { readFileSync } from "node:fs"
import { join } from "node:path"
import { escapeHtml } from "./highlight.mjs"

const SNAPSHOTS = {
  sqlite: "2026-12-15-v1.5.3-cql1.1.2-cr1.22.1",
  postgres: "2026-12-16-v1.5.4-cql1.1.2-postgres16-cr1.22.1",
}

const APPS = [
  { key: "azu", label: "Azu", note: "default stack", kind: "azu" },
  { key: "azu-min", label: "Azu", note: "minimal stack", kind: "azu-min" },
  { key: "kemal", label: "Kemal", kind: "other" },
  { key: "lucky", label: "Lucky", kind: "other" },
  { key: "athena", label: "Athena", kind: "other" },
]

const SCENARIOS = {
  sqlite: [
    ["plaintext", "Plaintext"],
    ["json", "JSON"],
    ["routing", "100 routes"],
    ["template", "Template"],
    ["db_single", "One SQLite row"],
    ["db_multi", "20 SQLite rows"],
  ],
  postgres: [
    ["db_single", "One PostgreSQL row"],
    ["db_multi", "20 PostgreSQL rows"],
  ],
}

// The cross-language run: every server on one core, absolute requests per second.
const LANGUAGES = "SNAPSHOT_TODO"
const LANGUAGE_APPS = [
  { key: "baseline", label: "HTTP::Server", note: "Crystal, no framework", kind: "base" },
  { key: "azu", label: "Azu", note: "Crystal, default stack", kind: "azu" },
  { key: "azu-min", label: "Azu", note: "Crystal, minimal stack", kind: "azu-min" },
  { key: "axum", label: "Axum", note: "Rust", kind: "other" },
  { key: "gin", label: "Gin", note: "Go", kind: "other" },
  { key: "spring", label: "Spring Boot", note: "Java", kind: "other" },
  { key: "fastapi", label: "FastAPI", note: "Python", kind: "other" },
  { key: "django", label: "Django", note: "Python", kind: "other" },
  { key: "rails", label: "Rails", note: "Ruby", kind: "other" },
  { key: "laravel", label: "Laravel", note: "PHP", kind: "other" },
]

// The axis runs to 120 so a bar above the baseline still fits.
const AXIS_MAX = 120

function load(directory, set) {
  const snapshot = JSON.parse(readFileSync(join(directory, `${SNAPSHOTS[set]}.json`), "utf8"))
  const suffix = set === "postgres" ? "-pg" : ""
  const scenarios = SCENARIOS[set].map(([name, label]) => {
    const scenario = snapshot.scenarios.find(candidate => candidate.name === name)
    if (!scenario) throw new Error(`${set}: no scenario ${name}`)
    const result = app => {
      const found = scenario.results.find(candidate => candidate.app === app + suffix)
      if (!found || !found.rps) throw new Error(`${set}/${name}: no result for ${app}`)
      if (found.non2xx || found.socket_errors || found.invalid) throw new Error(`${set}/${name}/${app}: errors in the run`)
      return found
    }
    const baseline = result("baseline").rps.median
    const cells = APPS.map(app => {
      const found = result(app.key)
      return { app, percent: Math.round((100 * found.rps.median) / baseline), noisy: Boolean(found.noisy) }
    })
    return { name, label, baseline: Math.round(baseline), cells }
  })
  return { set, date: snapshot.environment.date.slice(0, 10), commit: snapshot.environment.git, file: SNAPSHOTS[set], scenarios }
}

function loadLanguages(directory) {
  const snapshot = JSON.parse(readFileSync(join(directory, `${LANGUAGES}.json`), "utf8"))
  const scenarios = SCENARIOS.sqlite.map(([name, label]) => {
    const scenario = snapshot.scenarios.find(candidate => candidate.name === name)
    if (!scenario) throw new Error(`languages: no scenario ${name}`)
    const cells = LANGUAGE_APPS.map(app => {
      const found = scenario.results.find(candidate => candidate.app === app.key)
      if (!found || !found.rps) throw new Error(`languages/${name}: no result for ${app.key}`)
      if (found.non2xx || found.socket_errors || found.invalid) throw new Error(`languages/${name}/${app.key}: errors in the run`)
      return { app, rps: Math.round(found.rps.median), p99: found.p99_ms, noisy: Boolean(found.noisy) }
    })
    const azu = cells.find(cell => cell.app.key === "azu").rps
    for (const cell of cells) cell.ratio = cell.rps / azu
    return { name, label, cells, max: Math.max(...cells.map(cell => cell.rps)) }
  })
  return { set: "languages", date: snapshot.environment.date.slice(0, 10), commit: snapshot.environment.git, file: LANGUAGES, scenarios }
}

const count = value => value.toLocaleString("en-US")
const STAR = '<abbr class="bar-star" title="The repetitions disagreed by more than 5 %: indicative only">*</abbr>'

// Ranked bars: absolute requests per second, the fastest first, on an axis that ends at the fastest.
function rankChart(data, scenario) {
  const rows = [...scenario.cells]
    .sort((a, b) => b.rps - a.rps)
    .map(({ app, rps, noisy }) => `<div class="bar-row" data-kind="${app.kind}">
        <dt class="bar-label">${appName(app)}</dt>
        <dd class="bar-track"><span class="bar-fill" style="--f:${(rps / scenario.max).toFixed(4)}"></span><span class="bar-value">${count(rps)}${noisy ? STAR : ""}</span></dd>
      </div>`)
    .join("\n")
  const title = `${scenario.label}: requests per second on one core, fastest first`
  return `<figure class="bench-panel" id="bench-languages-${scenario.name}" data-bench-panel>
    <figcaption class="bench-caption"><strong>${escapeHtml(scenario.label)}</strong><span>requests per second, one core</span></figcaption>
    <dl class="bars bars-rank" aria-label="${escapeHtml(title)}">
      ${rows}
    </dl>
  </figure>`
}

function rankTable(data) {
  const head = data.scenarios.map(scenario => `<th scope="col">${escapeHtml(scenario.label)}</th>`).join("")
  const body = LANGUAGE_APPS.map(app => {
    const cells = data.scenarios
      .map(scenario => {
        const cell = scenario.cells.find(candidate => candidate.app === app)
        return `<td data-kind="${app.kind}">${count(cell.rps)}${cell.noisy ? "*" : ""}</td>`
      })
      .join("")
    return `<tr><th scope="row">${app.label} <span class="row-note">${app.note}</span></th>${cells}</tr>`
  }).join("\n")
  return `<div class="table-scroll" tabindex="0" role="region" aria-label="Benchmark table, other languages">
  <table class="bench-table">
    <caption>Median requests per second with every server on one CPU core. * the repetitions disagreed by more than 5 %.</caption>
    <thead><tr><th scope="col">Framework</th>${head}</tr></thead>
    <tbody>${body}</tbody>
  </table></div>`
}

const appName = app => (app.note ? `${app.label} <span class="bar-note">${app.note}</span>` : app.label)

function chart(data, scenario) {
  const rows = scenario.cells
    .map(({ app, percent, noisy }) => {
      const width = (percent / AXIS_MAX).toFixed(4)
      const star = noisy ? '<abbr class="bar-star" title="The repetitions disagreed by more than 5 %: indicative only">*</abbr>' : ""
      return `<div class="bar-row" data-kind="${app.kind}">
        <dt class="bar-label">${appName(app)}</dt>
        <dd class="bar-track"><span class="bar-fill" style="--f:${width}"></span><span class="bar-value">${percent}${star}</span></dd>
      </div>`
    })
    .join("\n")
  const title = `${scenario.label}: requests per second as a percentage of a hand-written HTTP::Server`
  return `<figure class="bench-panel" id="bench-${data.set}-${scenario.name}" data-bench-panel>
    <figcaption class="bench-caption"><strong>${escapeHtml(scenario.label)}</strong><span>baseline ${scenario.baseline.toLocaleString("en-US")} req/s = 100</span></figcaption>
    <dl class="bars" aria-label="${escapeHtml(title)}" style="--base:${(100 / AXIS_MAX).toFixed(4)}">
      ${rows}
    </dl>
  </figure>`
}

function table(data) {
  const head = APPS.map(app => `<th scope="col">${appName(app)}</th>`).join("")
  const body = data.scenarios
    .map(scenario => {
      const cells = scenario.cells
        .map(({ app, percent, noisy }) => `<td data-kind="${app.kind}">${percent}${noisy ? "*" : ""}</td>`)
        .join("")
      return `<tr><th scope="row">${escapeHtml(scenario.label)}</th>${cells}<td class="num-muted">${scenario.baseline.toLocaleString("en-US")}</td></tr>`
    })
    .join("\n")
  return `<div class="table-scroll" tabindex="0" role="region" aria-label="Benchmark table, ${data.set === "postgres" ? "PostgreSQL" : "SQLite"}">
  <table class="bench-table">
    <caption>Requests per second as a percentage of the baseline in the same scenario. * the repetitions disagreed by more than 5 %.</caption>
    <thead><tr><th scope="col">Scenario</th>${head}<th scope="col">Baseline req/s</th></tr></thead>
    <tbody>${body}</tbody>
  </table></div>`
}

export function benchmarks(directory) {
  const sets = { sqlite: load(directory, "sqlite"), postgres: load(directory, "postgres"), languages: loadLanguages(directory) }
  return {
    date: sets.sqlite.date,
    sets,
    render(what, attrs) {
      const [kind, set] = what.split("-")
      const data = sets[set]
      if (!data) throw new Error(`unknown benchmark set in "${what}"`)
      const ranked = set === "languages"
      if (kind === "table") return ranked ? rankTable(data) : table(data)
      if (kind === "charts") {
        const only = attrs.only ? attrs.only.split(",") : null
        return data.scenarios
          .filter(scenario => !only || only.includes(scenario.name))
          .map(scenario => (ranked ? rankChart(data, scenario) : chart(data, scenario)))
          .join("\n")
      }
      if (kind === "tabs") {
        return data.scenarios
          .map(
            (scenario, index) =>
              `<button type="button" class="chip" data-bench-tab="bench-${set}-${scenario.name}" aria-pressed="${index === 0}">${escapeHtml(scenario.label)}</button>`,
          )
          .join("")
      }
      if (kind === "file") return data.file
      if (kind === "date") return data.date
      if (kind === "commit") return data.commit
      throw new Error(`unknown benchmark block "${what}"`)
    },
  }
}
