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
  const app = new App(COMMAND, await freePort(), { CRYSTAL_ENV: "development", PERFORMANCE_MONITORING: "true" });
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
    await page.locator("#azd-map .azd-canvas-dots").waitFor();
    await page.locator('#panel-catalog [data-part="data"]').click();
    assert.equal(new URL(page.url()).hash, "#catalog/data");
    await refresh();
    assert(await page.locator("#azd-catalog-data").isVisible() && !(await page.locator("#azd-catalog-map").isVisible()));
    await page.goto(`${board}#catalog/services`); // the address of a tab that is gone
    await page.reload();
    assert(await page.locator("#azd-catalog-map").isVisible());
    await page.locator('.azd-map-box[data-box="services/Orders"]').click();
    const entry = page.locator("#azd-box .azd-entry", { hasText: "/orders/:id" });
    await entry.locator("summary").click();
    await entry.getByRole("button", { name: "Try it in the REST client" }).click();
    await page.waitForFunction(() => document.querySelector("#azd-rest-body").value.includes("ada@example.com"));
    assert(!(await page.locator("#azd-box").isVisible()), "the drawer stayed over another tab");
    console.log("ok   the catalog opens in parts, and hands a route to the REST client");

    // The tables as a diagram: each line ends at its columns, also after a table was moved
    await page.goto(`${board}#catalog/data`);
    const erd = page.locator("#azd-erd");
    const box = (name) => erd.locator(`.azd-erd-table[data-table="${name}"]`);
    await erd.locator(".azd-erd-line").first().waitFor({ state: "attached" });
    // How far each line is from the rows it should end at, and whether two tables overlap
    const drawn = () => page.evaluate(() => {
      const el = document.querySelector("#azd-erd");
      const at = (table, column) => [...el.querySelectorAll(".azd-erd-table")].find((one) => one.dataset.table === table).querySelector(`[data-column="${column}"]`).getBoundingClientRect();
      const paths = [...el.querySelectorAll(".azd-erd-line")];
      const off = JSON.parse(el.dataset.erd).map((line, i) => {
        const path = paths[i];
        const ends = [path.getPointAtLength(0), path.getPointAtLength(path.getTotalLength())].map((point) => point.matrixTransform(path.getScreenCTM()));
        return Math.max(...[at(line.from, line.columns[0]), at(line.to, line.references[0])].map((row, end) => Math.max(
          Math.abs(row.top + row.height / 2 - ends[end].y), Math.min(Math.abs(row.left - ends[end].x), Math.abs(row.right - ends[end].x)))));
      });
      const boxes = [...el.querySelectorAll(".azd-erd-table")].map((one) => one.getBoundingClientRect());
      const over = boxes.some((a, i) => boxes.slice(i + 1).some((b) => a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom));
      return { off: Math.max(...off), lines: off.length, over };
    });
    let state = await drawn();
    assert(state.lines === 6 && state.off < 2.5 && !state.over, JSON.stringify(state));
    assert.equal(await page.locator("#azd-erd-list").getAttribute("open"), null);
    await page.waitForFunction(() => !document.querySelector(".is-entering").getAnimations().length); // the tab fades in from below
    const drag = async (from, dx, dy) => {
      const place = await from.boundingBox();
      await page.mouse.move(place.x + 20, place.y + 8);
      await page.mouse.down();
      await page.mouse.move(place.x + 20 + dx, place.y + 8 + dy, { steps: 4 });
      await page.mouse.up();
      const now = await from.boundingBox();
      return [now.x - place.x, now.y - place.y].map(Math.round);
    };
    assert.deepEqual(await drag(box("sales"), 30, 45), [30, 45]);
    assert((await drawn()).off < 2.5, "the lines did not follow");
    const spot = () => box("sales").evaluate((el) => el.style.transform);
    const moved = await spot();
    await page.keyboard.press("Escape");
    await refresh();
    assert.equal(await spot(), moved);
    await page.reload();
    await erd.locator(".azd-erd-line").first().waitFor({ state: "attached" });
    assert.equal(await spot(), moved);

    // What a table is joined to stays bright; the keyboard moves a table too
    await box("customers").hover();
    assert.deepEqual(await erd.locator(".azd-erd-table.is-near").evaluateAll((all) => all.map((el) => el.dataset.table)), ["addresses", "customers", "sales"]);
    await page.mouse.move(2, 2);
    await box("sales").focus();
    await page.keyboard.press("ArrowRight");
    assert.notEqual(await spot(), moved);
    assert((await drawn()).off < 2.5);
    const scale = () => erd.locator(".azd-canvas-scale").textContent();
    const fitted = await scale();
    await erd.getByRole("button", { name: "Zoom in" }).click();
    assert.notEqual(await scale(), fitted);
    await erd.getByRole("button", { name: "Fit" }).click();
    await erd.getByRole("button", { name: "Reset layout" }).click();
    assert.notEqual(await spot(), moved);
    state = await drawn();
    assert(state.off < 2.5 && !state.over);

    // A tall table opens, the quick filter dims the others, and a table's rows are one click away
    await box("articles").getByRole("button", { name: "more columns" }).click();
    assert(await box("articles").locator('[data-column="detail_16"]').isVisible());
    assert((await drawn()).off < 2.5);
    await box("articles").getByRole("button", { name: "Fewer columns" }).click();
    await page.locator("#azd-filter").fill("customer");
    assert.equal(await erd.locator(".azd-erd-table:not(.is-out)").count(), 3);
    await page.locator("#azd-filter").fill("");
    await page.locator("#azd-erd-list > summary").click();
    await page.locator("#azd-erd-list h3", { hasText: "categories" }).waitFor();
    await box("settings").getByRole("button", { name: "Browse the rows of settings" }).click();
    await page.waitForFunction(() => location.hash === "#database/browse/settings");
    console.log("ok   the catalog draws the tables, and keeps where they were put");

    // The architecture map: a drawer says all about a box, and a refresh adds what is new without moving the rest
    const asked = [];
    page.on("request", (request) => asked.push(request.url()));
    await page.goto(`${board}#catalog/map`);
    await page.reload();
    const map = page.locator("#azd-map");
    const card = (name) => map.locator(`.azd-map-box[data-box="${name}"]`);
    await map.locator(".azd-map-line").first().waitFor({ state: "attached" });
    await page.waitForFunction(() => !document.querySelector(".is-entering")?.getAnimations().length);
    // How far each line is from the sides of its boxes
    const joined = () => page.evaluate(() => {
      const el = document.querySelector("#azd-map");
      const at = new Map([...el.querySelectorAll(".azd-map-box")].map((one) => [one.dataset.box, one.getBoundingClientRect()]));
      const paths = [...el.querySelectorAll(".azd-map-line")];
      const lines = JSON.parse(el.dataset.map);
      return Math.max(...lines.slice(0, paths.length).map((line, i) => Math.max(...[line.from, line.to].map((name, end) => {
        const path = paths[i];
        const point = path.getPointAtLength(end * path.getTotalLength()).matrixTransform(path.getScreenCTM());
        const side = at.get(name);
        return Math.max(side.top - point.y, point.y - side.bottom, Math.min(Math.abs(side.left - point.x), Math.abs(side.right - point.x)));
      }))));
    });
    assert((await joined()) < 2, `a line ends ${await joined()} px from its box`);
    assert.deepEqual(await drag(card("tables/sales"), 20, 60), [20, 60]);
    assert((await joined()) < 2, "the lines did not follow");
    const panel = page.locator("#azd-box");
    assert(!(await panel.isVisible()), "a drag opened the drawer");
    const spots = () => map.locator(".azd-map-box").evaluateAll((all) => Object.fromEntries(all.map((el) => [el.dataset.box, el.style.transform])));
    await page.keyboard.press("Escape");
    const before = await spots();
    const lines = await map.locator(".azd-map-line").count();
    assert.equal(await page.evaluate(async () => (await fetch("/orders?busy=1")).status), 200);
    await refresh();
    await card("hosts/127.0.0.1").waitFor();
    const after = await spots();
    assert.equal(await map.locator(".azd-map-line").count(), lines + 2);
    assert.equal(await map.locator(".azd-map-line.is-seen").count(), 2);
    Object.entries(before).forEach(([name, place]) => assert.equal(after[name], place, `${name} moved`));
    assert((await joined()) < 2);

    await card("services/Orders").click();
    const section = (title) => panel.locator(".azd-box-part", { has: page.getByRole("heading", { name: new RegExp(`^${title}`) }) });
    await section("What it uses").getByRole("link", { name: "table sales" }).waitFor();
    assert.equal(await card("services/Orders").getAttribute("aria-expanded"), "true");
    assert.deepEqual(await section("What it uses").locator("small").allTextContents(), ["seen", "seen"]);
    const fold = panel.locator(".azd-entry", { hasText: "GET/orders" }).first();
    assert.match(await fold.locator("summary").textContent(), /[1-9]\d* calls?, /);
    await fold.locator("summary").click();
    assert.match(await fold.textContent(), /tools_app\.cr:\d+/);
    await section("Recent requests").getByRole("link", { name: /GET \/orders\?busy=1/ }).first().click(); // a trace, over the drawer
    await page.locator("#azd-drawer .azd-waterfall").waitFor();
    await page.keyboard.press("Escape");
    assert(!(await page.locator("#azd-drawer").isVisible()) && (await panel.isVisible()), "Escape closed more than the trace");
    // The map stays in use beside the drawer
    const fit = async () => {
      await map.getByRole("button", { name: "Fit" }).click();
      await page.waitForFunction(() => !document.querySelector("#azd-map .is-gliding"));
    };
    await fit();
    await card("tables/sales").click();
    await section("Columns").waitFor();
    assert.match(await section("What a change reaches").textContent(), /serviceOrdersseen/);
    await section("What it uses").getByRole("link", { name: "table customers" }).waitFor();
    assert.match(await section("Needs attention").textContent(), /No declared index starts with customer_id/);
    assert.match(await section("Statements").textContent(), /SELECT COUNT/i);
    await section("What it uses").getByRole("link", { name: "table customers" }).click();
    await panel.getByRole("heading", { name: "customers", exact: true }).waitFor();
    assert.equal(await card("tables/customers").getAttribute("aria-expanded"), "true");
    await panel.getByRole("button", { name: "Previous box" }).click();
    await panel.getByRole("heading", { name: "sales", exact: true }).waitFor();
    assert(await panel.getByRole("button", { name: "Next box" }).isEnabled());
    await page.keyboard.press("Escape");
    assert(!(await panel.isVisible()));
    assert.equal(await page.evaluate(() => document.activeElement.dataset.box), "tables/sales");
    await page.keyboard.press("Enter");
    await section("Columns").waitFor();
    assert.equal(await page.evaluate(() => document.activeElement.id), "azd-box-body");
    // A refresh leaves the drawer, what is open in it and its place
    await fit();
    await card("services/Orders").click();
    await fold.locator("summary").click();
    await page.evaluate(() => { document.activeElement.blur(); document.querySelector("#azd-box-body").scrollTop = 120; });
    await fold.evaluate((el) => { el.dataset.old = "1"; });
    await refresh();
    await page.waitForFunction(() => !document.querySelector("#azd-box [data-old]"));
    assert.deepEqual(await page.evaluate(() => [document.querySelector("#azd-box-body").scrollTop, document.querySelectorAll("#azd-box .azd-entry[open]").length]), [120, 1]);
    await panel.getByRole("button", { name: "Close" }).click();
    assert(!(await panel.isVisible()));

    const mini = map.locator(".azd-canvas-mini");
    const view = () => map.locator(".azd-canvas").evaluate((el) => el.style.transform);
    await map.getByRole("button", { name: "Fit" }).click();
    assert(!(await mini.isVisible()));
    for (let i = 0; i < 5; i += 1) await map.getByRole("button", { name: "Zoom in" }).click();
    const zoomed = await view();
    await mini.click({ position: { x: 12, y: 12 } });
    assert.notEqual(await view(), zoomed);
    await page.locator("#azd-filter").fill("127.0.0.1");
    assert.equal(await map.locator(".azd-map-box:not(.is-out)").count(), 1);
    await page.locator("#azd-filter").fill("/orders/:id");
    assert.equal(await map.locator(".azd-map-box:not(.is-out)").getAttribute("data-box"), "services/Orders");
    await page.locator("#azd-filter").fill("");
    await page.reload();
    await map.locator(".azd-map-line").first().waitFor({ state: "attached" });
    assert.equal((await spots())["tables/sales"], before["tables/sales"]);
    await map.getByRole("button", { name: "Reset layout" }).click();
    assert.notEqual((await spots())["tables/sales"], before["tables/sales"]);
    await card("tables/sales").click();
    await panel.getByRole("button", { name: "Show in the diagram" }).click();
    await page.waitForFunction(() => location.hash === "#catalog/data");
    assert(!(await panel.isVisible()));
    assert(!asked.some((url) => url.endsWith("/mermaid.js")), "the map loaded Mermaid");

    // Two fingers zoom, and a phone reads a box that is tapped
    const phone = await browser.newContext({ viewport: { width: 390, height: 800 }, hasTouch: true, isMobile: true });
    const small = await phone.newPage();
    small.on("pageerror", (error) => problems.push(error.message));
    await small.goto(`${board}#catalog/map`);
    await small.locator("#azd-map .azd-map-line").first().waitFor({ state: "attached" });
    const percent = async () => parseInt(await small.locator("#azd-map .azd-canvas-scale").textContent(), 10);
    const tiny = await percent();
    await small.locator("#azd-map .azd-canvas-view").scrollIntoViewIfNeeded();
    const area = await small.locator("#azd-map .azd-canvas-view").boundingBox();
    const touch = await phone.newCDPSession(small);
    const fingers = (type, apart) => touch.send("Input.dispatchTouchEvent", {
      type, touchPoints: apart ? [-apart, apart].map((dx, id) => ({ x: area.x + area.width / 2 + dx, y: area.y + 60, id })) : [],
    });
    await fingers("touchStart", 20);
    for (const apart of [30, 40, 60]) await fingers("touchMove", apart);
    await fingers("touchEnd");
    assert((await percent()) > tiny * 2, `two fingers: ${tiny}% to ${await percent()}%`);
    await small.locator('#azd-map [data-action="map-fit"]').click();
    await small.waitForFunction(() => !document.querySelector("#azd-map .is-gliding"));
    await small.locator('.azd-map-box[data-box="services/Orders"]').tap({ force: true });
    await small.locator("#azd-box .azd-entry").first().waitFor();
    await small.waitForFunction(() => document.querySelector("#azd-map .azd-canvas-scale").textContent === "70%");
    assert((await small.evaluate(() => document.documentElement.scrollWidth)) <= 390);
    assert.equal(await small.locator("#azd-box-body").evaluate((el) => el.scrollWidth - el.clientWidth), 0);
    await phone.close();
    console.log("ok   the architecture map says what uses what, and grows with what the app does");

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
    await write.getByLabel("Text").fill("Hello\n".repeat(20));
    await refresh();
    assert.equal(await write.getByLabel("Subject").inputValue(), "Fail", "a refresh emptied the mail");
    // A refresh follows each result and draws the panel anew. A click while it does is lost, so each step waits for it.
    const outdate = () => mailbox.evaluate((el) => { el.dataset.old = ""; });
    const refreshed = () => page.locator("#panel-mailbox:not([data-old])").waitFor();
    const answers = async (button, answer) => {
      await outdate();
      await button.click();
      await result.getByText(answer).waitFor();
      await refreshed();
    };
    // Here one comes while the next subject is being typed
    let release;
    const held = new Promise((resolve) => { release = resolve; });
    const isBoard = (url) => url.pathname === new URL(board).pathname;
    await page.route(isBoard, async (route) => { await held; await route.continue(); });
    await write.getByRole("button", { name: "Receive it" }).click();
    await result.getByText("Exception: <b>no</b> ticket").waitFor();
    await write.getByLabel("Subject").fill("Hel?");
    await page.keyboard.press("Shift+ArrowLeft");
    await write.getByLabel("Text").evaluate((el) => { el.scrollTop = 40; });
    await outdate();
    release();
    await refreshed();
    await page.keyboard.type("lo");
    assert.equal(await write.getByLabel("Subject").inputValue(), "Hello", "a refresh took the focus or the selection from the mail being written");
    assert.equal(await write.getByLabel("Text").evaluate((el) => el.scrollTop), 40, "a refresh scrolled the mail back to its start");
    await page.unroute(isBoard);
    await answers(write.getByRole("button", { name: "Receive it" }), "delivered by ToolsApp::SupportMailbox");
    await answers(mailbox.getByRole("button", { name: "Run mail 1" }), "Mail 1 failed in ToolsApp::SupportMailbox");
    await mailbox.getByText("Or paste a whole message").click();
    const paste = mailbox.locator('form[data-form="mailbox"]').last();
    // A server of the sender's: the browser announces what the policy stops too, so what arrives is what counts
    const outside = [];
    const sender = http.createServer((request, response) => { outside.push(request.url); response.end(); }).listen(0, "127.0.0.1");
    await once(sender, "listening");
    const theirs = `http://127.0.0.1:${sender.address().port}`;
    await paste.getByLabel("Message").fill("To: help@example.com\nSubject: <img src=x onerror=\"document.title='owned'\">\nMIME-Version: 1.0\nContent-Type: text/html\n\n"
      + `<h1>Dear you</h1><script>top.document.title="owned"</script><img src="${theirs}/seen.gif"><meta http-equiv="refresh" content="0;url=${theirs}/gone">`);
    await answers(paste.getByRole("button", { name: "Receive it" }), "Mail 3: delivered");
    await result.getByRole("link", { name: "Open it" }).click();
    await page.frameLocator("iframe").getByRole("heading", { name: "Dear you" }).waitFor();
    await page.waitForTimeout(500);
    assert.equal(await page.title(), "Inbound mail 3 · Azu");
    assert.deepEqual(outside, [], "the mail told its sender");
    sender.close();
    assert.equal(await page.getByRole("link", { name: "Azu" }).getAttribute("href"), "/dev-dashboard#mailbox");
    console.log("ok   a mail is written, processed, run again and opened, and nothing in it runs or loads");

    // A panel's workflow follows its steps in place, also while the button that moves it has the focus
    await page.goto(`${board}#ship`);
    const flow = page.locator("#azd-flow-deploy");
    const step = (name, state) => flow.locator(`.azd-flow-step[data-state="${state}"]`).filter({ has: page.locator("strong", { hasText: new RegExp(`^${name}$`) }) });
    const advance = () => page.evaluate((path) => fetch(`${path}/panels/run`, {
      method: "POST", headers: { "Content-Type": "application/json", "X-Requested-With": "azu-dashboard" }, body: JSON.stringify({ panel: "ship", action: "go", value: "" }),
    }).then((response) => response.status), new URL(board).pathname);
    await step("pull", "running").waitFor();
    const rocket = () => flow.locator(".azd-flow-rocket").evaluate((el) => new DOMMatrix(getComputedStyle(el).transform).m42);
    assert.equal(await rocket(), 0);
    await flow.evaluate((el) => { el.dataset.mine = "kept"; });
    await page.getByRole("button", { name: "Go on" }).focus();
    assert.equal(await advance(), 200);
    await step("start", "running").waitFor({ timeout: 6000 });
    assert.equal(await step("pull", "done").getByText("web1: <b>ok</b>").count(), 1);
    assert.equal(await flow.getAttribute("data-mine"), "kept", "the workflow was replaced, so nothing can move");
    assert(await page.getByRole("button", { name: "Go on" }).evaluate((el) => el === document.activeElement), "the focus was lost");
    await page.waitForTimeout(900);
    assert(await rocket() > 30, "the rocket did not follow");
    await advance();
    const finish = flow.locator('.azd-flow-end[data-state="done"]');
    await finish.waitFor({ timeout: 6000 });
    assert(await flow.locator(".azd-flow-spark").count() > 20, "no confetti");
    await page.waitForFunction(() => !document.querySelector(".azd-flow-spark"));
    await flow.getByRole("button", { name: "Replay" }).click();
    await step("start", "pending").waitFor();
    await finish.waitFor();
    assert.equal(await flow.locator(".azd-flow-now").textContent(), "Every step is done");
    console.log("ok   a workflow follows its steps, celebrates the last one, and can be played again");

    // Somebody who asked for less motion gets the states and no confetti
    await page.emulateMedia({ reducedMotion: "reduce" });
    await flow.getByRole("button", { name: "Replay" }).click();
    await step("pull", "pending").waitFor();
    await finish.waitFor();
    assert.equal(await flow.locator(".azd-flow-spark").count(), 0);
    await page.emulateMedia({ reducedMotion: null });

    // Everything fits a phone
    await page.setViewportSize({ width: 390, height: 800 });
    for (const tab of ["rest", "config", "features", "catalog/map", "catalog/data", "tasks", "mailbox", "ship"]) {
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
