// Browser test of the dashboard's tools on spec/browser/tools_app.cr: the REST client, settings, flags, the catalog's parts
// and the task runner.
//
//   spec/browser/run.sh          # see there for the requirements
const assert = require("assert");
const { App, freePort, launchChromium } = require("./support.cjs");

const COMMAND = process.env.TOOLS_SERVER_CMD || "crystal run spec/browser/tools_app.cr";

(async () => {
  const browser = await launchChromium();
  const app = new App(COMMAND, await freePort(), { CRYSTAL_ENV: "development" });
  try {
    await app.start();
    const problems = [];
    const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
    page.on("pageerror", (error) => problems.push(error.message));
    const board = `${app.origin}/dev-dashboard`;
    const refresh = async () => {
      const done = page.waitForResponse((response) => response.url().split("#")[0] === board);
      await page.locator('[data-action="refresh"]').first().click();
      await done;
      await page.waitForTimeout(100);
    };

    // The REST client: a route is enough. It is filled in, signed in and accepted.
    await page.goto(`${board}#rest`);
    const rest = page.locator("#azd-rest");
    const send = async (status) => {
      await rest.getByRole("button", { name: "Send", exact: true }).click();
      await rest.locator("#azd-rest-result strong", { hasText: String(status) }).waitFor();
    };
    await rest.getByLabel("Registered route").selectOption("PUT /orders/:id");
    await page.waitForFunction(() => document.querySelector("#azd-rest-body").value.includes("ada@example.com"));
    assert.equal(await rest.locator("#azd-rest-roles").inputValue(), "clerk");
    assert.equal(await rest.locator("#azd-rest-param-id").inputValue(), "1");
    await send(200);
    assert.deepEqual(JSON.parse(await rest.locator(".azd-output").textContent()), { id: 1, email: "ada@example.com", by: "developer" });
    await rest.locator("#azd-rest-name").fill("Zoë");
    await send(200);
    assert.equal(JSON.parse(await rest.locator(".azd-output").textContent()).by, "Zoë");
    await rest.getByLabel("Example requests").selectOption({ label: "Without the required fields" });
    await send(422);
    await rest.locator("#azd-rest-roles").fill("guest");
    await send(403);
    await rest.locator("#azd-rest-signed").uncheck();
    await send(401);
    await refresh();
    assert.equal(await rest.locator("#azd-rest-name").inputValue(), "Zoë", "a refresh emptied the form");
    console.log("ok   the REST client fills a route in, signs itself in, and shows what refuses it");

    // Settings: no value in the page; one is shown when asked for, and a new one is saved
    await page.goto(`${board}#config`);
    assert(!(await (await fetch(board)).text()).includes("sk-first"), "the page holds a secret");
    const row = (name) => page.locator("#panel-config tr", { hasText: name });
    const dialog = page.locator("#azd-setting");
    await page.getByRole("button", { name: "Show PAYMENT_API_KEY" }).click();
    await page.waitForFunction(() => document.querySelector("#azd-setting [name=secret]").value === "sk-first");
    await dialog.locator("[name=secret]").fill('sk "two" # $x');
    await dialog.getByRole("button", { name: "Save", exact: true }).click();
    await row("PAYMENT_API_KEY").getByText("restart to use").waitFor();
    assert.equal(await dialog.locator("[name=secret]").inputValue(), "", "the value stayed in the closed dialog");
    await page.getByRole("button", { name: "Set MAILER_TOKEN" }).click();
    await dialog.getByRole("button", { name: "Save a random value" }).click();
    await row("MAILER_TOKEN").getByText(".env.local").waitFor();
    await page.getByRole("button", { name: "Add a setting" }).click();
    await dialog.locator("[name=name]").fill("PATH");
    await dialog.locator("[name=secret]").fill("/evil");
    await dialog.getByRole("button", { name: "Save", exact: true }).click();
    await dialog.getByText("how processes start").waitFor();
    await dialog.getByRole("button", { name: "Cancel" }).click();
    console.log("ok   a setting is shown when asked for, saved, generated and refused");

    // Flags: a new one, a taken name, and the switches
    await page.goto(`${board}#features`);
    const flag = page.locator("#azd-flag");
    const create = async (name) => {
      await page.getByRole("button", { name: "New flag" }).click();
      await flag.locator("[name=name]").fill(name);
      await flag.locator("[name=description]").fill('a "beta"');
      await flag.getByRole("button", { name: "Create flag" }).click();
    };
    await create("beta");
    await page.getByRole("button", { name: "Turn beta on" }).click();
    await page.getByRole("button", { name: "Turn beta off" }).waitFor();
    await page.getByRole("button", { name: "Reset beta" }).click();
    await page.getByRole("button", { name: "Turn beta on" }).waitFor();
    await create("new_checkout");
    await flag.getByText("already defined").waitFor();
    await flag.getByRole("button", { name: "Cancel" }).click();
    console.log("ok   a flag is created, switched and reset, and a taken name refused");

    // The catalog's parts, one in the address and kept by a refresh; "Try it" goes to the REST client
    await page.goto(`${board}#catalog`);
    await page.locator("#azd-map svg").waitFor();
    await page.locator('#panel-catalog [data-part="services"]').click();
    assert.equal(new URL(page.url()).hash, "#catalog/services");
    await refresh();
    assert(await page.locator("#azd-catalog-services").isVisible() && !(await page.locator("#azd-catalog-map").isVisible()));
    await page.reload();
    await page.locator("#azd-catalog-services .azd-entry summary").first().click();
    await page.getByRole("button", { name: "Try it in the REST client" }).first().click();
    await page.waitForFunction(() => document.querySelector("#azd-rest-body").value.includes("ada@example.com"));
    console.log("ok   the catalog opens in parts, and hands a route to the REST client");

    // A task of the app with an argument
    await page.goto(`${board}#tasks`);
    await page.locator('[data-argument="state"]').fill("open");
    await page.keyboard.press("Enter");
    await page.locator("#azd-task-result .azd-output", { hasText: "3 open" }).waitFor();
    console.log("ok   a task takes its argument");

    // A panel's workflow is a canvas that stays while its steps change; on a phone it is a list
    await page.goto(`${board}#ship`);
    const canvas = page.locator("#azd-flow-ship, #azd-flow-deploy");
    await canvas.locator('[data-running]', { hasText: "pull" }).waitFor();
    assert.equal(await canvas.getByText("web1: <b>ok</b>").count(), 1);
    assert.equal(await canvas.locator(".vue-flow__edge").count(), 1);
    await canvas.getByRole("button", { name: "Zoom in" }).click();
    await page.waitForTimeout(400);
    const view = () => canvas.locator(".vue-flow__transformationpane").getAttribute("style");
    const zoomed = await view();
    await page.getByRole("button", { name: "Go on" }).click();
    await canvas.locator('[data-running]', { hasText: "start" }).waitFor();
    assert.equal(await view(), zoomed, "a new state moved the canvas");
    assert(!(await page.locator("#panel-ship ol[data-flow]").isVisible()));
    await page.setViewportSize({ width: 390, height: 800 });
    await page.locator("#panel-ship ol[data-flow]").waitFor();
    assert(!(await canvas.isVisible()));
    console.log("ok   a workflow is drawn on a canvas, follows its steps, and is a list on a phone");

    // Everything fits a phone
    await page.setViewportSize({ width: 390, height: 800 });
    for (const tab of ["rest", "config", "features", "catalog/services", "tasks", "ship"]) {
      await page.goto(`${board}#${tab}`);
      const over = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
      assert(over <= 0, `#${tab} is ${over}px too wide`);
    }
    assert.deepEqual(problems, []);
    console.log("PASS dashboard tools");
  } catch (error) {
    console.error(error, app.output.slice(-3000));
    process.exitCode = 1;
  } finally {
    await app.stop?.();
    await browser.close();
    process.exit(process.exitCode || 0);
  }
})();
