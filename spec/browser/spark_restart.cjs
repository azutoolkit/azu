// Browser test of a Spark page whose server is killed and started again: the client reconnects on its own, the
// persisted state comes back from the signed snapshot, and a click made meanwhile is delivered once.
// (spark_reconnect.cjs cuts the connection and keeps the process, so the server's own state never goes away there.)
//
//   spec/browser/run.sh          # see there for the requirements
//
// Negative control: after a restart with another SPARK_SECRET the page's tokens must be refused.
const assert = require("assert");
const { App, freePort, launchChromium, sleep } = require("./support.cjs");

const COMMAND = process.env.SPARK_SERVER_CMD || "crystal run playground/spark_demo/app.cr";
const SECRET = "browser-test-secret-of-at-least-32-bytes";
const apps = [];

async function restart(browser, secretAfter) {
  const port = await freePort();
  const app = (secret) => {
    const made = new App(COMMAND, port, { CRYSTAL_ENV: "development", REDIS_URL: undefined, SPARK_HEARTBEAT_INTERVAL: "1", SPARK_SECRET: secret });
    apps.push(made);
    return made;
  };
  const before = await app(SECRET).start();
  const page = await browser.newPage();
  await page.goto(`${before.origin}/`);
  await page.waitForSelector("html[data-spark-status=connected]", { timeout: 20000 });
  await page.evaluate(() => { window.__errors = []; AzuSpark.on("error", (detail) => window.__errors.push(detail.code)); });
  await page.click("#inc10");
  await page.waitForFunction(() => document.querySelector("#count").textContent === "Clicks: 10");

  await before.stop();
  await page.waitForSelector("html:not([data-spark-status=connected])", { timeout: 20000 });
  await page.click("#inc");
  assert.strictEqual(await page.evaluate(() => AzuSpark.queued), 1, "the click waits for the server");

  await app(secretAfter).start();
  return page;
}

async function main() {
  const browser = await launchChromium();
  try {
    let page = await restart(browser, SECRET);
    await page.waitForFunction(() => document.querySelector("#count").textContent === "Clicks: 11", null, { timeout: 30000 });
    await sleep(1500);
    assert.strictEqual(await page.textContent("#count"), "Clicks: 11", "the queued click is delivered exactly once");
    assert.strictEqual(await page.evaluate(() => AzuSpark.queued), 0);
    await page.click("#inc");
    await page.waitForFunction(() => document.querySelector("#count").textContent === "Clicks: 12");
    console.log("ok   clicks update, and after a server restart the page reconnects with its state and the queued click");
    await page.close();

    page = await restart(browser, `${SECRET}-rotated`);
    await page.waitForFunction(() => window.__errors.includes("invalid_token"), null, { timeout: 30000 });
    await sleep(1500);
    assert.strictEqual(await page.textContent("#count"), "Clicks: 10", "control: another secret refuses the page, so nothing is applied");
    assert.notStrictEqual(await page.evaluate(() => document.documentElement.dataset.sparkStatus), "connected");
    console.log("ok   a restart with another SPARK_SECRET refuses the page's old tokens");
  } finally {
    await browser.close();
    await Promise.all(apps.map((app) => app.stop()));
  }
}

main().then(() => process.exit(0), (error) => {
  console.error("FAIL", error);
  Promise.all(apps.map((app) => app.stop())).then(() => process.exit(1));
});
