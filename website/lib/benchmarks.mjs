// Turns the committed benchmark snapshots into the charts and tables on the site.
// Every number shown is computed here from benchmark/snapshots/*.json, the same
// way the report does it: median requests per second as a percentage of the
// baseline (a hand-written HTTP::Server) in the same scenario. The HTTP/2 set
// (benchmark/http2) compares the CPU time a request or a megabyte takes, with the
// http2 shard as the baseline. The site shows Azu against those two baselines
// only: the snapshots hold other projects' results too, and no page names them.

import { readFileSync } from "node:fs"
import { join } from "node:path"
import { escapeHtml } from "./highlight.mjs"

const SNAPSHOTS = {
  sqlite: "2026-12-15-v1.5.3-cql1.1.2-cr1.22.1",
  postgres: "2026-12-16-v1.5.4-cql1.1.2-postgres16-cr1.22.1",
}
const HTTP2_SNAPSHOT = "2026-12-24-http2-0.2.3-azu1.19.1"

const APPS = [
  { key: "azu", label: "Azu", note: "default stack", kind: "azu" },
  { key: "azu-min", label: "Azu", note: "minimal stack", kind: "azu-min" },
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

const HTTP2_SETS = {
  frameworks: {
    title: "HTTP/2",
    axis: 120,
    apps: [
      { key: "azu", label: "Azu", note: "default, no log", kind: "azu" },
      { key: "azu-min", label: "Azu", note: "minimal stack", kind: "azu-min" },
    ],
    cases: [
      ["small-20", "Small responses, 20 at a time"],
      ["headers-30", "30 response headers, 20 at a time"],
      ["body-100k", "100 KB responses", "MB"],
      ["small-1-tls", "Small responses, one at a time, TLS"],
      ["upload", "Upload, 10 MB", "MB"],
    ],
  },
}
// A star marks a server whose runs spread by more than this: half the distance between the best and the worst run,
// as a percentage of the median.
const HTTP2_NOISY = 10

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
    const base = result("baseline")
    const baseline = base.rps.median
    const cells = APPS.map(app => {
      const found = result(app.key)
      return { app, percent: Math.round((100 * found.rps.median) / baseline), noisy: Boolean(found.noisy) }
    })
    return { name, label, baseline: Math.round(baseline), cells, measured: { baseline: base, azu: result("azu"), "azu-min": result("azu-min") } }
  })
  return {
    set,
    date: snapshot.environment.date.slice(0, 10),
    commit: snapshot.environment.git,
    file: SNAPSHOTS[set],
    idle: Object.fromEntries(snapshot.apps.map(app => [app.name, app.idle_rss_kb])),
    scenarios,
    apps: APPS,
    axis: AXIS_MAX,
    title: set === "postgres" ? "PostgreSQL" : "SQLite",
    measure: "requests per second as a percentage of a hand-written HTTP::Server",
    baselineNote: scenario => `baseline ${scenario.baseline.toLocaleString("en-US")} req/s = 100`,
    star: "The repetitions disagreed by more than 5 %: indicative only",
    caption: "Requests per second as a percentage of the baseline in the same scenario. * the repetitions disagreed by more than 5 %.",
    baselineHead: "Baseline req/s",
  }
}

const median = values => {
  const sorted = [...values].sort((a, b) => a - b)
  const middle = sorted.length >> 1
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
}

// One set of the HTTP/2 snapshot: how much a server does in a second of CPU time, as a percentage of the http2 shard.
function loadHttp2(directory, name) {
  const snapshot = JSON.parse(readFileSync(join(directory, `${HTTP2_SNAPSHOT}.json`), "utf8"))
  const { apps, cases, axis, title } = HTTP2_SETS[name]
  const measured = snapshot.sets.find(candidate => candidate.name === name)
  if (!measured) throw new Error(`http2: no set ${name}`)
  const scenarios = cases.map(([key, label, unit = "request"]) => {
    const found = measured.cases.find(candidate => candidate.case === key)
    if (!found) throw new Error(`http2/${name}: no case ${key}`)
    const cpu = server => {
      const result = found.results.find(candidate => candidate.server === server)
      if (!result || !result.runs.length) throw new Error(`http2/${name}/${key}: no result for ${server}`)
      const times = result.runs.map(run => run.cpu_us)
      const middle = median(times)
      return { middle, noisy: ((Math.max(...times) - Math.min(...times)) / middle) * 50 > HTTP2_NOISY }
    }
    const baseline = cpu("http2").middle
    const cells = apps.map(app => {
      const { middle, noisy } = cpu(app.key)
      return { app, percent: Math.round((100 * baseline) / middle), noisy }
    })
    return { name: key, label, unit, baseline: baseline.toPrecision(3), cells }
  })
  return {
    set: "http2",
    date: snapshot.environment.date.slice(0, 10),
    commit: snapshot.environment.git,
    file: HTTP2_SNAPSHOT,
    scenarios,
    apps,
    axis,
    title,
    baseLabel: "http2 shard = 100",
    measure: "work per second of CPU time as a percentage of the http2 shard",
    baselineNote: scenario => `http2 shard ${scenario.baseline} µs of CPU per ${scenario.unit} = 100`,
    star: `The runs varied by more than ${HTTP2_NOISY} % around the median: indicative only`,
    caption: `Work per second of CPU time as a percentage of the bare http2 shard in the same row. * the runs varied by more than ${HTTP2_NOISY} % around the median.`,
    baselineHead: "http2 shard, CPU",
    baselineCell: scenario => `${scenario.baseline} µs/${scenario.unit === "MB" ? "MB" : "req"}`,
  }
}

const appName = app => (app.note ? `${app.label} <span class="bar-note">${app.note}</span>` : app.label)

function chart(data, scenario) {
  const rows = scenario.cells
    .map(({ app, percent, noisy }) => {
      const width = (percent / data.axis).toFixed(4)
      const star = noisy ? `<abbr class="bar-star" title="${data.star}">*</abbr>` : ""
      return `<div class="bar-row" data-kind="${app.kind}">
        <dt class="bar-label">${appName(app)}</dt>
        <dd class="bar-track"><span class="bar-fill" style="--f:${width}"></span><span class="bar-value">${percent}${star}</span></dd>
      </div>`
    })
    .join("\n")
  const title = `${scenario.label}: ${data.measure}`
  return `<figure class="bench-panel" id="bench-${data.set}-${scenario.name}" data-bench-panel>
    <figcaption class="bench-caption"><strong>${escapeHtml(scenario.label)}</strong><span>${data.baselineNote(scenario)}</span></figcaption>
    <dl class="bars" aria-label="${escapeHtml(title)}"${data.baseLabel ? ` data-base="${data.baseLabel}"` : ""} style="--base:${(100 / data.axis).toFixed(4)}">
      ${rows}
    </dl>
  </figure>`
}

function table(data) {
  const head = data.apps.map(app => `<th scope="col">${appName(app)}</th>`).join("")
  const body = data.scenarios
    .map(scenario => {
      const cells = scenario.cells
        .map(({ app, percent, noisy }) => `<td data-kind="${app.kind}">${percent}${noisy ? "*" : ""}</td>`)
        .join("")
      return `<tr><th scope="row">${escapeHtml(scenario.label)}</th>${cells}<td class="num-muted">${data.baselineCell ? data.baselineCell(scenario) : scenario.baseline.toLocaleString("en-US")}</td></tr>`
    })
    .join("\n")
  return `<div class="table-scroll" tabindex="0" role="region" aria-label="Benchmark table, ${data.title}">
  <table class="bench-table">
    <caption>${data.caption}</caption>
    <thead><tr><th scope="col">Scenario</th>${head}<th scope="col">${data.baselineHead}</th></tr></thead>
    <tbody>${body}</tbody>
  </table></div>`
}

const count = value => Math.round(value).toLocaleString("en-US")
const megabytes = kb => `${Math.round(kb / 1024)} MB`

// Requests per second, latency and memory of Azu's default stack, as measured (not relative to anything).
function absolute(data) {
  const body = data.scenarios
    .map(({ label, measured: { azu } }) => `<tr><th scope="row">${escapeHtml(label)}</th><td data-kind="azu">${count(azu.rps.median)}${azu.noisy ? "*" : ""}</td><td>${azu.p50_ms.toFixed(2)} ms</td><td>${azu.p99_ms.toFixed(2)} ms</td><td>${megabytes(azu.rss_kb)}</td></tr>`)
    .join("\n")
  return `<div class="table-scroll" tabindex="0" role="region" aria-label="Measured numbers, ${data.title}">
  <table class="bench-table">
    <caption>Azu, default stack without the request logger. Memory is the resident size of the one process after the scenario, and it adds up over the rows.${data.scenarios.some(({ measured }) => measured.azu.noisy) ? " * the repetitions disagreed by more than 5 %." : ""}</caption>
    <thead><tr><th scope="col">Scenario</th><th scope="col">Requests/s</th><th scope="col">Median</th><th scope="col">p99</th><th scope="col">Memory</th></tr></thead>
    <tbody>${body}</tbody>
  </table></div>`
}

// One measured number for the prose: {{bench number-sqlite scenario="json" metric="rps"}}
function number(data, { scenario: name, app = "azu", metric }) {
  if (metric === "idle") return megabytes(data.idle[app])
  const scenario = data.scenarios.find(candidate => candidate.name === name)
  const result = scenario && scenario.measured[app]
  if (!result) throw new Error(`benchmark number: no ${name}/${app}`)
  if (metric === "rps") return count(result.rps.median)
  if (metric === "percent") return String(scenario.cells.find(cell => cell.app.key === app).percent)
  if (metric === "p50" || metric === "p99") return `${result[`${metric}_ms`].toFixed(2)} ms`
  if (metric === "rss") return megabytes(result.rss_kb)
  throw new Error(`benchmark number: unknown metric ${metric}`)
}

export function benchmarks(directory) {
  const sets = { sqlite: load(directory, "sqlite"), postgres: load(directory, "postgres"), http2: loadHttp2(directory, "frameworks") }
  return {
    date: sets.sqlite.date,
    sets,
    render(what, attrs) {
      // "charts-sqlite": a kind, then the set
      const kind = what.split("-", 1)[0]
      const set = what.slice(kind.length + 1)
      const data = sets[set]
      if (!data) throw new Error(`unknown benchmark set in "${what}"`)
      if (kind === "table") return table(data)
      if (kind === "absolute") return absolute(data)
      if (kind === "number") return number(data, attrs)
      if (kind === "charts") {
        const only = attrs.only ? attrs.only.split(",") : null
        return data.scenarios
          .filter(scenario => !only || only.includes(scenario.name))
          .map(scenario => chart(data, scenario))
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
