// Browser test of the dev dashboard: the request filters, the trace drawer and the figures that open a list, against
// playground/example_app.cr built with performance monitoring.
//
//   spec/browser/run.sh          # see there for the requirements
const assert = require("assert");
const { App, freePort, launchChromium } = require("./support.cjs");

const COMMAND = process.env.MONITORED_PLAYGROUND_SERVER_CMD ||
  "PERFORMANCE_MONITORING=true crystal run playground/example_app.cr";
const ROW = "#panel-requests .azd-trace-row:visible";

(async () => {
  const browser = await launchChromium();
  const app = new App(COMMAND, await freePort(), { CRYSTAL_ENV: "development", PERFORMANCE_MONITORING: "true" });
  try {
    await app.start();
    const board = `${app.origin}/dev-dashboard`;
    const problems = [];
    const open = async (options = {}, hash = "") => {
      const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, ...options });
      const page = await context.newPage();
      page.on("pageerror", (error) => problems.push(error.message));
      await page.goto(board + hash);
      return page;
    };
    for (const path of ["/html", "/html/one", "/no-such-page", "/no-such-page-2"]) await fetch(app.origin + path);

    // A figure opens the requests it counts, narrowed to them
    let page = await open();
    await page.getByRole("button", { name: "Failed requests" }).click();
    assert.equal(new URL(page.url()).hash, "#requests/4xx");
    const all = await page.locator("#panel-requests .azd-trace-row").count();
    const failed = await page.locator(ROW).count();
    assert(failed >= 2 && failed < all, `${failed} of ${all} rows are shown`);
    const pressed = () => page.locator('#panel-requests [data-action="flag"][aria-pressed="true"]').getAttribute("data-flag");
    assert.equal(await pressed(), "4xx");

    // A refresh takes the new request in and keeps the filter
    await fetch(`${app.origin}/no-such-page-3`);
    await page.locator('[data-action="refresh"]').first().click();
    await page.waitForFunction(([row, n]) => [...document.querySelectorAll(row)].filter((r) => !r.hidden).length > n, ["#panel-requests .azd-trace-row", failed]);
    assert.equal(await pressed(), "4xx");
    assert.equal(await page.locator(".azd-panel.is-entering").count(), 0, "a refresh faded the page in again");
    assert((await page.locator(ROW).evaluateAll((rows) => rows.every((row) => row.dataset.flags.split(" ").includes("4xx")))));

    // The address alone brings the same list back
    await page.reload();
    assert.equal(await pressed(), "4xx");

    // A trace opens beside the list; Escape, the button and the backdrop close it and the focus returns to its link
    const link = page.locator(`${ROW} a[data-action="trace"]`).first();
    const drawer = page.locator("#azd-drawer");
    const closings = {
      Escape: () => page.keyboard.press("Escape"),
      button: () => drawer.locator('[data-action="drawer-close"]').click(),
      backdrop: () => page.mouse.click(5, 400),
    };
    for (const [name, close] of Object.entries(closings)) {
      await link.click();
      await drawer.getByText("/no-such-page").first().waitFor();
      assert.equal(new URL(page.url()).pathname, "/dev-dashboard", "the list was left");
      await close();
      await drawer.waitFor({ state: "hidden" });
      assert(await link.evaluate((el) => el === document.activeElement), `focus is lost after closing with ${name}`);
    }

    // So do the links of Tracing
    await page.evaluate(() => { location.hash = "#tracing"; });
    await page.locator("#panel-tracing a[data-action='trace']").first().click();
    await drawer.locator("h1, h2").first().waitFor();
    assert.equal(new URL(page.url()).pathname, "/dev-dashboard", "Tracing was left");
    await page.keyboard.press("Escape");
    await page.evaluate(() => { location.hash = "#requests/4xx"; });

    // A modified click is the browser's: the trace's page in a tab of its own, with a way back to the list
    const [tab] = await Promise.all([page.context().waitForEvent("page"), link.click({ modifiers: ["ControlOrMeta"] })]);
    await tab.waitForURL(/\/dev-dashboard\/traces\//); // it starts out blank
    assert(await drawer.isHidden());
    assert.equal(await tab.locator('a[href$="#requests"]').count() > 0, true);

    // A trace that is no longer kept says so in the drawer
    await link.evaluate((el) => { el.href = el.href.replace(/[^/]+$/, "gone"); });
    await link.click();
    await drawer.getByText(/no longer|not kept/i).first().waitFor();
    await page.context().close();

    // Without JavaScript the link leads to the trace's page
    page = await open({ javaScriptEnabled: false });
    const href = await page.locator("#panel-requests a[data-action='trace']").first().getAttribute("href");
    assert.equal((await page.goto(new URL(href, app.origin).href)).status(), 200);
    await page.context().close();

    // A phone, in both themes: nothing is wider than the screen, with the drawer open too
    for (const colorScheme of ["light", "dark"]) {
      page = await open({ viewport: { width: 390, height: 844 }, colorScheme, reducedMotion: "reduce" }, "#requests");
      const overflow = () => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
      assert.equal(await overflow(), 0, `the list overflows (${colorScheme})`);
      await page.locator(`${ROW} a[data-action="trace"]`).first().click();
      await page.locator("#azd-drawer-body h1, #azd-drawer-body h2").first().waitFor();
      const box = await page.locator("#azd-drawer").boundingBox();
      assert(box.x >= 0 && box.x + box.width <= 390, `the drawer is off the screen (${colorScheme})`);
      assert.equal(await overflow(), 0, `the drawer overflows (${colorScheme})`);
      await page.context().close();
    }
    assert.deepEqual(problems, []);
    console.log("OK dev dashboard");
  } catch (error) {
    console.error(error, `\n${(app.output || "").slice(-2000)}`);
    process.exitCode = 1;
  } finally {
    await app.stop();
    await browser.close();
  }
})();
