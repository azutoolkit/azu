// What the browser tests that start (and restart) an app share: free ports, playwright, the app's process.
const net = require("net");
const http = require("http");
const { spawn } = require("child_process");

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Missing playwright or chromium means SKIP (exit 0), unless SPARK_BROWSER_REQUIRED=1.
function skip(reason) {
  console.log(`SKIP browser test: ${reason}`);
  process.exit(process.env.SPARK_BROWSER_REQUIRED === "1" ? 1 : 0);
}

function freePort() {
  return new Promise((resolve, reject) => {
    const probe = net.createServer().on("error", reject);
    probe.listen(0, "127.0.0.1", () => { const { port } = probe.address(); probe.close(() => resolve(port)); });
  });
}

async function launchChromium() {
  let playwright;
  for (const name of [process.env.PLAYWRIGHT_MODULE, "playwright", "playwright-core"].filter(Boolean)) {
    try { playwright = require(name); break; } catch (e) { /* try the next */ }
  }
  if (!playwright) return skip("playwright is not installed (npm i playwright, or set PLAYWRIGHT_MODULE)");
  try {
    return await playwright.chromium.launch({ args: ["--no-sandbox"], executablePath: process.env.CHROMIUM_PATH || undefined });
  } catch (e) { return skip(`chromium cannot start (${e.message.split("\n")[0]})`); }
}

// The apps run in process groups of their own, so an interrupted test has to end them itself.
const running = new Set();
const kill = (child) => { try { process.kill(-child.pid, "SIGKILL"); } catch (e) { /* gone */ } };
process.on("exit", () => running.forEach(kill));
for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => process.exit(1));

// An app on 127.0.0.1:port. `env` is laid over this process's environment; a variable given as undefined is unset,
// so a setting the shell happens to export never decides a scenario.
class App {
  constructor(command, port, env = {}) {
    this.command = command;
    this.port = port;
    this.env = { ...process.env, PORT: String(port), HOST: "127.0.0.1", ...env };
    for (const name of Object.keys(this.env)) if (this.env[name] === undefined) delete this.env[name];
  }

  get origin() { return `http://127.0.0.1:${this.port}`; }

  async start() {
    const child = spawn("sh", ["-c", this.command], { env: this.env, stdio: ["ignore", "pipe", "pipe"], detached: true });
    this.child = child;
    running.add(child);
    this.output = "";
    for (const stream of [child.stdout, child.stderr]) stream.on("data", (chunk) => { this.output = (this.output + chunk).slice(-20000); });
    this.exited = new Promise((resolve) => child.on("exit", () => { child.gone = true; running.delete(child); resolve(); }));
    // Long enough for a command that compiles the app first
    for (const deadline = Date.now() + 300000; !(await this.answers()); await sleep(100)) {
      if (child.gone || Date.now() > deadline) throw new Error(`the app did not start: ${this.command}\n${this.output}`);
    }
    return this;
  }

  answers() {
    return new Promise((resolve) => {
      http.get(`${this.origin}/`, (res) => { res.resume(); resolve(true); }).on("error", () => resolve(false));
    });
  }

  // SIGKILL: no close frame and no graceful shutdown, as when a host dies.
  async stop() {
    if (!this.child || this.child.gone) return;
    kill(this.child);
    await this.exited;
  }
}

module.exports = { App, freePort, launchChromium, skip, sleep };
