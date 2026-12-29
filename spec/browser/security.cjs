// Browser acceptance tests of the CSRF, WebSocket origin and proxy trust checks, against playground/example_app.cr.
//
//   spec/browser/run.sh          # see there for the requirements
//
// Every refusal has a negative control: the same attack against an app without that protection, which must succeed.
// Without it, a scenario that is refused for another reason (a typo, a cookie that is not sent) would look like a pass.
const http = require("http");
const assert = require("assert");
const { App, freePort, launchChromium } = require("./support.cjs");

const PLAYGROUND = process.env.PLAYGROUND_SERVER_CMD || "crystal run playground/example_app.cr";
const BROKEN = process.env.BROKEN_PLAYGROUND_SERVER_CMD || "crystal run spec/browser/broken_playground.cr";

const servers = [];
const apps = [];

// A site of someone else's: an empty page on its own origin.
async function foreignSite() {
  const server = http.createServer((_, res) => res.writeHead(200, { "Content-Type": "text/html" }).end("<!doctype html><title>elsewhere</title>"));
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  servers.push(server);
  return `http://127.0.0.1:${server.address().port}`;
}

// A reverse proxy that sends the app its own Host and names the public one in X-Forwarded-*, overwriting the client's.
async function reverseProxy(app) {
  const server = http.createServer((req, res) => {
    const headers = { ...req.headers, "host": "backend.internal", "x-forwarded-host": req.headers.host, "x-forwarded-proto": "http" };
    const upstream = http.request({ host: "127.0.0.1", port: app.port, method: req.method, path: req.url, headers }, (answer) => {
      res.writeHead(answer.statusCode, answer.headers);
      answer.pipe(res);
    });
    upstream.on("error", () => res.destroy());
    req.pipe(upstream);
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  servers.push(server);
  return `http://127.0.0.1:${server.address().port}`;
}

async function startApp(command, env = {}) {
  const app = new App(command, await freePort(), {
    CRYSTAL_ENV: "development", TRUSTED_PROXIES: undefined, WEBSOCKET_ALLOWED_ORIGINS: undefined, BREAK_CSRF: undefined, ...env,
  });
  apps.push(app);
  return app.start();
}

let people = 0;
const newName = () => `Visitor ${++people} Test`;

// Submits what the page has and returns the status of the answer to the POST.
async function submit(page, action) {
  const [answer] = await Promise.all([
    page.waitForResponse((response) => response.request().method() === "POST" && response.request().isNavigationRequest()),
    page.waitForEvent("load"), // the page answered, or the one it redirects to
    action(),
  ]);
  return answer;
}

// Fills the "add a person" form in a fresh browser profile; `tamper` may change the page before it is sent.
async function addPerson(browser, origin, tamper = async () => {}) {
  const context = await browser.newContext();
  const page = await context.newPage();
  await page.goto(`${origin}/users`);
  const name = newName();
  await page.fill("#name", name);
  await page.fill("#email", "visitor@example.com");
  await tamper(page);
  const answer = await submit(page, () => page.click("#person-form button[type=submit]"));
  await page.goto(`${origin}/users`);
  const listed = (await page.locator(".person__name", { hasText: name }).count()) === 1;
  await context.close();
  return { status: answer.status(), listed };
}

const TOKEN = "#person-form input[name=_csrf]";
const removeToken = (page) => page.locator(TOKEN).evaluate((input) => input.remove());
const alterToken = (page) => page.locator(TOKEN).evaluate((input) => { input.value = `${input.value.slice(0, -1)}${input.value.endsWith("A") ? "B" : "A"}`; });

// The visitor has a session with the app and opens another site, which posts the app's form with the visitor's own
// token. Ports do not separate sites, so the browser sends the cookie too: only the Origin tells the request apart.
async function forgeFrom(browser, site, app) {
  const context = await browser.newContext();
  const page = await context.newPage();
  await page.goto(`${app.origin}/users`);
  const token = await page.inputValue(TOKEN);
  const name = newName();
  await page.goto(site);
  const answer = await submit(page, () => page.evaluate(([action, fields]) => {
    const form = document.body.appendChild(Object.assign(document.createElement("form"), { method: "post", action }));
    for (const [key, value] of Object.entries(fields)) form.append(Object.assign(document.createElement("input"), { type: "hidden", name: key, value }));
    form.submit();
  }, [`${app.origin}/users`, { _csrf: token, name, email: "visitor@example.com" }]));
  const sent = await answer.request().allHeaders();
  assert.strictEqual(sent.origin, site, "the browser names the other site");
  assert((sent.cookie || "").includes(token), "the browser sends the visitor's cookie");
  await page.goto(`${app.origin}/users`);
  const listed = (await page.locator(".person__name", { hasText: name }).count()) === 1;
  await context.close();
  return { status: answer.status(), listed };
}

// Opens the app's channel from a page of `site`: "open" once the server has sent a message, else the reason.
async function openSocket(browser, site, app) {
  const page = await browser.newPage();
  const errors = [];
  page.on("console", (message) => { if (message.type() === "error") errors.push(message.text()); });
  await page.goto(site);
  const outcome = await page.evaluate((url) => new Promise((resolve) => {
    const socket = new WebSocket(url);
    socket.onmessage = () => { resolve("open"); socket.close(); };
    socket.onclose = () => resolve("closed");
  }), `ws://127.0.0.1:${app.port}/hi`);
  if (outcome !== "open" && !errors.length) await page.waitForEvent("console", { timeout: 5000 }).catch(() => {});
  await page.close();
  return outcome === "open" ? outcome : (errors.join(" ").match(/Unexpected response code: (\d+)/) || [])[1] || `closed (${errors.join(" ")})`;
}

const ACCEPTED = { status: 303, listed: true };
const REFUSED = { status: 403, listed: false };

async function main() {
  const browser = await launchChromium();
  try {
    const [friend, stranger] = [await foreignSite(), await foreignSite()];
    const [app, bare, noToken, noOrigin] = await Promise.all([
      startApp(PLAYGROUND, { TRUSTED_PROXIES: "127.0.0.1", WEBSOCKET_ALLOWED_ORIGINS: friend }),
      startApp(PLAYGROUND),
      startApp(BROKEN, { BREAK_CSRF: "token", WEBSOCKET_ALLOWED_ORIGINS: "*" }),
      startApp(BROKEN, { BREAK_CSRF: "origin" }),
    ]);

    assert.deepStrictEqual(await addPerson(browser, app.origin), ACCEPTED);
    console.log("ok   a form with its CSRF token is accepted");

    assert.deepStrictEqual(await addPerson(browser, app.origin, removeToken), REFUSED);
    assert.deepStrictEqual(await addPerson(browser, app.origin, alterToken), REFUSED);
    assert.deepStrictEqual(await addPerson(browser, noToken.origin, removeToken), ACCEPTED, "control: without the token check the form is accepted");
    assert.deepStrictEqual(await addPerson(browser, noToken.origin, alterToken), ACCEPTED, "control: without the token check the form is accepted");
    console.log("ok   a form without its CSRF token, or with another, is refused");

    assert.deepStrictEqual(await forgeFrom(browser, stranger, app), REFUSED);
    assert.deepStrictEqual(await forgeFrom(browser, stranger, noOrigin), ACCEPTED, "control: without the origin check the forged form is accepted");
    console.log("ok   a cross-origin form is refused, even with the visitor's token and cookie");

    const page = await browser.newPage();
    await page.goto(`${app.origin}/realtime`);
    await page.waitForFunction(() => document.querySelector("[data-rt-status-text]").textContent === "Connected");
    await page.close();
    assert.strictEqual(await openSocket(browser, friend, app), "open");
    assert.strictEqual(await openSocket(browser, friend, bare), "403", "control: an origin nobody listed is refused");
    console.log("ok   a WebSocket opens from the app's own origin and from an allowed one");

    assert.strictEqual(await openSocket(browser, stranger, app), "403");
    assert.strictEqual(await openSocket(browser, stranger, noToken), "open", "control: with every origin allowed the socket opens");
    console.log("ok   a WebSocket from another origin is refused");

    assert.deepStrictEqual(await addPerson(browser, await reverseProxy(app)), ACCEPTED);
    assert.deepStrictEqual(await addPerson(browser, await reverseProxy(bare)), REFUSED, "control: X-Forwarded-Host is not believed without TRUSTED_PROXIES");
    console.log("ok   behind a proxy the public origin is accepted only with TRUSTED_PROXIES");
  } finally {
    await browser.close();
    await Promise.all(apps.map((app) => app.stop()));
    servers.forEach((server) => server.close());
  }
}

main().then(() => process.exit(0), (error) => {
  console.error("FAIL", error);
  Promise.all(apps.map((app) => app.stop())).then(() => process.exit(1));
});
