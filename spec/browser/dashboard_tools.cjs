// Browser test of the dashboard's tools on spec/browser/tools_app.cr: the REST client, settings, flags, the catalog's parts
// the task runner and the mail written by hand.
//
//   spec/browser/run.sh          # see there for the requirements
const assert = require("assert");
const http = require("http");
const { once } = require("events");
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
    const rest = page.locator("#azd-rest-form");
    const part = (name) => rest.locator('[data-action="rest-part"]').filter({ hasText: new RegExp(`^${name}`) });
    const send = async (status) => {
      await rest.getByRole("button", { name: "Send", exact: true }).click();
      await rest.locator("#azd-rest-result strong", { hasText: String(status) }).waitFor();
    };
    const route = (name) => page.locator("#azd-rest-routes").getByRole("button", { name, exact: true });
    await page.getByLabel("Filter routes and recent requests").fill("put ord");
    assert(!(await route("GET /orders").isVisible()));
    await route("PUT /orders/:id").click();
    await page.waitForFunction(() => document.querySelector("#azd-rest-body").value.includes("ada@example.com"));
    assert.equal(await rest.locator("#azd-rest-roles").inputValue(), "clerk");
    assert.equal(await rest.locator("#azd-rest-param-id").inputValue(), "1");
    await send(200);
    assert.deepEqual(JSON.parse(await rest.locator(".azd-output").textContent()), { id: 1, email: "ada@example.com", by: "developer" });
    await part("Sign in").click();
    await rest.locator("#azd-rest-name").fill("Zoë");
    await send(200);
    assert.equal(JSON.parse(await rest.locator(".azd-output").textContent()).by, "Zoë");
    await rest.getByLabel("Example requests").selectOption({ label: "Without the required fields" });
    await send(422);
    await part("Sign in").click();
    await rest.locator("#azd-rest-roles").fill("guest");
    await send(403);
    await rest.locator("#azd-rest-signed").uncheck();
    await send(401);
    await rest.getByRole("button", { name: "Change who signs in" }).click();
    await refresh();
    assert.equal(await rest.locator("#azd-rest-name").inputValue(), "Zoë", "a refresh emptied the form");
    assert.equal(await page.getByLabel("Filter routes and recent requests").inputValue(), "put ord", "a refresh emptied the filter");
    assert(!(await route("GET /orders").isVisible()), "a refresh forgot the filter");
    console.log("ok   the REST client fills a route in, signs itself in, and shows what refuses it");

    // The body: colours, a mistake at its place, the contract's fields, and an indentation that changes no number
    const body = rest.locator("#azd-rest-body");
    await part("Body").click();
    assert.equal(await rest.locator(".azd-editor-paint .azd-sql-column").first().textContent(), '"quantity"');
    await body.fill('{"id": 9007199254740993,\n "x" 1}');
    await rest.getByText("A colon goes after the name").waitFor();
    assert.equal(await rest.locator(".azd-editor-paint .is-wrong").textContent(), "1");
    await body.fill('{"id": 9007199254740993, "tags": []}');
    await rest.getByRole("button", { name: "Format" }).click();
    assert.equal(await body.inputValue(), '{\n  "id": 9007199254740993,\n  "tags": []\n}');
    await body.fill("{");
    await body.pressSequentially("quan");
    await rest.getByRole("option", { name: "quantity" }).waitFor();
    await body.press("Enter");
    assert.equal(await body.inputValue(), '{"quantity": 2');

    // Query rows, and an answer to fold
    await page.getByLabel("Filter routes and recent requests").fill("");
    await route("GET /orders").click();
    await part("Params").click();
    await page.waitForFunction(() => document.querySelector("#azd-rest-query input[type=text]").value === "page");
    const query = rest.locator("#azd-rest-query .azd-rest-row");
    await query.nth(0).getByLabel("Value of the parameter").fill("3");
    await rest.getByLabel("Path", { exact: true }).press("Enter");
    await rest.locator(".azd-json").waitFor();
    const answer = await rest.locator(".azd-json").textContent();
    assert(answer.includes('"page": 3') && answer.includes("9007199254740993") && answer.includes("<b>new</b>"), answer);
    const last = rest.locator(".azd-json-line", { hasText: "<b>new</b>" });
    await rest.getByRole("button", { name: "Lines 9 to 12" }).click();
    assert(!(await last.isVisible()));
    await rest.getByRole("button", { name: "Lines 4 to 13" }).click();
    await rest.getByRole("button", { name: "Lines 4 to 13" }).click();
    assert(await rest.locator(".azd-json-line", { hasText: "9007199254740993" }).isVisible());
    assert(!(await last.isVisible()), "a part folded inside another one opened with it");
    await query.nth(0).getByLabel("Send this parameter").uncheck();
    await query.nth(1).getByLabel("Name of the parameter").fill("html");
    await query.nth(1).getByLabel("Value of the parameter").fill("1");
    assert((await rest.locator("#azd-rest-url").textContent()).endsWith("/orders?html=1"));
    await send(200);
    await rest.getByRole("button", { name: "Preview" }).click();
    await page.frameLocator(".azd-rest-preview").getByRole("heading", { name: "Orders" }).waitFor();
    await page.locator("#azd-rest-recent button").nth(1).click();
    assert.equal(await query.nth(0).getByLabel("Value of the parameter").inputValue(), "3");
    console.log("ok   the REST client colours and checks JSON, folds an answer, shows a page and goes back to a request");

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
    const entry = page.locator("#azd-catalog-services .azd-entry", { hasText: "/orders/:id" });
    await entry.locator("summary").click();
    await entry.getByRole("button", { name: "Try it in the REST client" }).click();
    await page.waitForFunction(() => document.querySelector("#azd-rest-body").value.includes("ada@example.com"));
    console.log("ok   the catalog opens in parts, and hands a route to the REST client");

    // A task of the app with an argument
    await page.goto(`${board}#tasks`);
    await page.locator('[data-argument="state"]').fill("open");
    await page.keyboard.press("Enter");
    await page.locator("#azd-task-result .azd-output", { hasText: "3 open" }).waitFor();
    console.log("ok   a task takes its argument");

    // A mail written in the Mailbox tab is processed, opened and run again; what a stranger wrote does nothing
    await page.goto(`${board}#mailbox`);
    const mailbox = page.locator("#panel-mailbox");
    const result = mailbox.locator("#azd-mailbox-result");
    const write = mailbox.locator('form[data-form="mailbox"]').first();
    await write.getByLabel("From").fill("Ada <ada@example.com>");
    await write.getByLabel("To").fill("help@example.com");
    await write.getByLabel("Subject").fill("Fail");
    await write.getByLabel("Text").fill("Hello");
    await refresh();
    assert.equal(await write.getByLabel("Subject").inputValue(), "Fail", "a refresh emptied the mail");
    await write.getByRole("button", { name: "Receive it" }).click();
    await result.getByText("Exception: <b>no</b> ticket").waitFor();
    await write.getByLabel("Subject").fill("Hello");
    await write.getByRole("button", { name: "Receive it" }).click();
    await result.getByText("delivered by ToolsApp::SupportMailbox").waitFor();
    await mailbox.getByRole("button", { name: "Run mail 1" }).click();
    await result.getByText("Mail 1 failed in ToolsApp::SupportMailbox").waitFor();
    await mailbox.getByText("Or paste a whole message").click();
    const paste = mailbox.locator('form[data-form="mailbox"]').last();
    // A server of the sender's: the browser announces what the policy stops too, so what arrives is what counts
    const outside = [];
    const sender = http.createServer((request, response) => { outside.push(request.url); response.end(); }).listen(0, "127.0.0.1");
    await once(sender, "listening");
    const theirs = `http://127.0.0.1:${sender.address().port}`;
    await paste.getByLabel("Message").fill("To: help@example.com\nSubject: <img src=x onerror=\"document.title='owned'\">\nMIME-Version: 1.0\nContent-Type: text/html\n\n"
      + `<h1>Dear you</h1><script>top.document.title="owned"</script><img src="${theirs}/seen.gif"><meta http-equiv="refresh" content="0;url=${theirs}/gone">`);
    await paste.getByRole("button", { name: "Receive it" }).click();
    await result.getByText("Mail 3: delivered").waitFor();
    await result.getByRole("link", { name: "Open it" }).click();
    await page.frameLocator("iframe").getByRole("heading", { name: "Dear you" }).waitFor();
    await page.waitForTimeout(500);
    assert.equal(await page.title(), "Inbound mail 3 · Azu");
    assert.deepEqual(outside, [], "the mail told its sender");
    sender.close();
    assert.equal(await page.getByRole("link", { name: "Azu" }).getAttribute("href"), "/dev-dashboard#mailbox");
    console.log("ok   a mail is written, processed, run again and opened, and nothing in it runs or loads");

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
    for (const tab of ["rest", "config", "features", "catalog/services", "tasks", "mailbox", "ship"]) {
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
