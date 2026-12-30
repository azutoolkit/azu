// Browser test of azu_storage.js: a form whose files go to the storage service first, a refused file and the second try,
// a form that Spark handles, and a service of another origin.
//
//   spec/browser/run.sh          # see there for the requirements
const assert = require("assert");
const crypto = require("crypto");
const fs = require("fs");
const http = require("http");
const os = require("os");
const path = require("path");
const { App, freePort, launchChromium } = require("./support.cjs");

const md5 = (content) => crypto.createHash("md5").update(content).digest("base64");
const kept = (name, content) => `${name} ${content.length} ${md5(content)}`;
const chosen = (name, buffer, mimeType = "text/plain") => ({ name, mimeType, buffer });

// Another origin that takes a PUT as a bucket does: only with the headers its CORS rules name.
async function bucket() {
  const got = [];
  const server = http.createServer((request, response) => {
    response.setHeader("Access-Control-Allow-Origin", "*");
    response.setHeader("Access-Control-Allow-Headers", "Content-Type");
    response.setHeader("Access-Control-Allow-Methods", "PUT");
    const chunks = [];
    request.on("data", (chunk) => chunks.push(chunk)).on("end", () => {
      if (request.method === "PUT") got.push({ headers: request.headers, body: Buffer.concat(chunks) });
      response.end();
    });
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return { got, server, url: `http://127.0.0.1:${server.address().port}/key` };
}

(async () => {
  const browser = await launchChromium();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "azu_storage_"));
  const command = process.env.STORAGE_SERVER_CMD || "crystal run spec/browser/storage_app.cr";
  const app = new App(command, await freePort(), { STORAGE_TEST_DIR: dir, STORAGE_URL: undefined, CSRF_SECRET: "x".repeat(32), STORAGE_SECRET: "y".repeat(32), CRYSTAL_ENV: "test" });
  const other = await bucket();
  try {
    await app.start();
    const page = await browser.newPage();
    const puts = [];
    page.on("request", (request) => { if (request.method() === "PUT") puts.push(request.url()); });
    const watch = () => page.evaluate(() => {
      window.seen = [];
      for (const name of ["start", "progress", "done", "error"]) document.addEventListener(`azu-upload:${name}`, (event) => window.seen.push([name, event.detail.loaded]));
    });

    // A form with several files, one of them long; two clicks send it once
    await page.goto(app.origin);
    await watch();
    const long = Buffer.alloc(20 * 1024 * 1024, "azu"), short = Buffer.from("short");
    await page.setInputFiles("input[type=file]", [chosen("long.mp4", long, "video/mp4"), chosen("short.txt", short)]);
    await page.route("**/files/upload*", async (route) => { await new Promise((done) => setTimeout(done, 300)); await route.continue(); });
    await page.click("button");
    await page.waitForSelector("form[aria-busy=true]");
    await page.click("button");
    const seen = await page.evaluate(() => new Promise((resolve) => {
      let done = 0;
      document.addEventListener("azu-upload:done", () => { if (++done === 2) resolve(window.seen); });
    }));
    assert.ok(seen.some(([name, loaded]) => name === "progress" && loaded > 0), "progress is told");
    await page.waitForSelector("#kept");
    assert.equal(await page.textContent("#kept"), `${kept("long.mp4", long)}; ${kept("short.txt", short)}`);
    assert.equal(await page.textContent("#button"), "pressed");
    assert.equal(await page.textContent("#sent"), "0", "the form carries no file");
    assert.equal(puts.length, 2);
    await page.unroute("**/files/upload*");

    // A refused file: the form stays, and is sent with another one
    await page.goto(app.origin);
    const alerts = [];
    page.on("dialog", (dialog) => { alerts.push(dialog.message()); dialog.accept(); });
    await page.setInputFiles("input[type=file]", chosen("page.html", Buffer.from("<b>"), "text/html"));
    await page.click("button");
    await page.waitForSelector("form:not([aria-busy]) input[type=file]:not([disabled])");
    assert.deepEqual(alerts, ["page.html: The file was refused"]);
    assert.equal(new URL(page.url()).pathname, "/");
    await page.setInputFiles("input[type=file]", chosen("again.txt", short));
    await page.click("button");
    await page.waitForSelector("#kept");
    assert.equal(await page.textContent("#kept"), kept("again.txt", short));

    // A form that Spark handles gets the id in its event, once
    await page.goto(`${app.origin}/spark`);
    await page.waitForFunction(() => window.AzuSpark?.status === "connected");
    await page.setInputFiles("#spark-file", chosen("live.txt", short));
    await page.click("#spark-save");
    await page.waitForFunction(() => document.querySelector("#spark-saved").textContent.startsWith("1: live"));
    assert.equal(await page.textContent("#spark-saved"), `1: ${kept("live.txt", short)}`);
    assert.equal(new URL(page.url()).pathname, "/spark");

    // A bucket: the file arrives, and the CSRF token stays here
    await page.route("**/direct_uploads", async (route) => {
      const response = await route.fetch();
      await route.fulfill({ response, json: { ...(await response.json()), url: other.url } });
    });
    const id = await page.evaluate(() => window.AzuStorage.upload(new File(["bucket"], "b.txt", { type: "text/plain" }), { url: "/direct_uploads" }));
    assert.ok(id);
    assert.equal(other.got.length, 1);
    assert.equal(other.got[0].body.toString(), "bucket");
    assert.equal(other.got[0].headers["x-csrf-token"], undefined);
    console.log("PASS storage uploads");
  } catch (error) {
    console.error(app.output);
    throw error;
  } finally {
    other.server.close();
    await browser.close();
    await app.stop();
    fs.rmSync(dir, { recursive: true, force: true });
  }
})().catch((error) => { console.error(error); process.exit(1); });
