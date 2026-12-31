// Browser test of the SQL editor on the dashboard's Database tab: colours, the check and its underline, suggestions,
// undo and running, against spec/browser/cql_app.cr. Its editor is shared with the CQL Runner's (cql_editor.cjs).
//
//   spec/browser/run.sh          # see there for the requirements
const assert = require("assert");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { App, freePort, launchChromium } = require("./support.cjs");

const COMMAND = process.env.CQL_SERVER_CMD || "crystal run spec/browser/cql_app.cr";

(async () => {
  const browser = await launchChromium();
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "azu-sql-editor-"));
  const app = new App(COMMAND, await freePort(), { CRYSTAL_ENV: "development", CQL_RUNNER_DB: `sqlite3://${folder}/app.db` });
  try {
    await app.start();
    const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
    const problems = [];
    page.on("pageerror", (error) => problems.push(error.message));
    await page.goto(`${app.origin}/dev-dashboard#database/browse`);

    const area = page.locator("#azd-sql");
    const check = page.locator("#azd-sql-check");
    const options = page.locator('#azd-sql-suggest [role="option"]:visible');
    const names = () => options.evaluateAll((all) => all.map((option) => option.firstChild.textContent));
    const painted = (kind) => page.locator(`#azd-sql-box .azd-sql-${kind}`).allTextContents();
    const wrong = () => page.locator("#azd-sql-box .azd-editor-paint .is-wrong").allTextContents();
    const type = async (text) => { await area.fill(""); await area.pressSequentially(text); };

    // Colours and line numbers follow the text
    await area.fill("SELECT name, 1 -- all\nFROM people WHERE name = 'Ada'");
    assert.deepEqual(await painted("keyword"), ["SELECT", "FROM", "WHERE"]);
    assert.deepEqual(await painted("table"), ["people"]);
    assert.deepEqual(await painted("column"), ["name", "name"]);
    assert.deepEqual(await painted("text"), ["'Ada'"]);
    assert.deepEqual(await painted("number"), ["1"]);
    assert.deepEqual(await painted("comment"), ["-- all"]);
    assert.equal(await page.locator("#azd-sql-box .azd-editor-lines span").count(), 2);
    await check.getByText("The database accepts this statement.").waitFor();

    // A name the database does not know is underlined at its place, and the closest one put there
    await area.fill("SELECT name\nFROM peple");
    await check.getByText("no such table: peple").waitFor();
    assert.deepEqual(await wrong(), ["peple"]);
    assert.deepEqual(await page.locator("#azd-sql-box .azd-editor-lines .is-wrong").allTextContents(), ["2"]);
    await check.getByRole("button", { name: "Line 2, column 6" }).click();
    assert.deepEqual(await area.evaluate((el) => [el.selectionStart, el.selectionEnd]), [17, 22]);
    await check.getByRole("button", { name: "Use people" }).click();
    assert.equal(await area.inputValue(), "SELECT name\nFROM people");
    await check.getByText("The database accepts this statement.").waitFor();
    await area.press("ControlOrMeta+z");
    assert.equal(await area.inputValue(), "SELECT name\nFROM peple");

    // Tables after FROM, columns of an alias, nothing inside a text
    await type("SELECT * FROM p");
    assert.deepEqual(await names(), ["people", "pets"]);
    await area.press("ArrowDown");
    assert.equal(await area.getAttribute("aria-activedescendant"), await options.nth(1).getAttribute("id"));
    await area.press("Enter");
    assert.equal(await area.inputValue(), "SELECT * FROM pets");
    assert.equal(await options.count(), 0);
    await type("SELECT * FROM pets x WHERE x.");
    assert.deepEqual(await names(), ["id", "person_id", "nickname"]);
    await options.nth(2).click();
    assert.equal(await area.inputValue(), "SELECT * FROM pets x WHERE x.nickname");
    await type("SELECT 'p");
    assert.equal(await options.count(), 0);
    await type("SELECT * FROM p");
    await area.press("Escape");
    assert(await page.locator("#azd-sql-suggest").isHidden());
    await area.press("Control+Space");
    assert.deepEqual(await names(), ["people", "pets"]);
    await area.press("Escape");

    // Run by the keyboard and by the button; the statement is in the history, and what was typed survives a refresh
    await area.fill("SELECT name FROM people");
    await area.press("ControlOrMeta+Enter");
    await page.locator("#azd-rows").getByText("Ada").waitFor();
    await area.fill("SELECT nickname FROM pets");
    await page.locator('[data-action="sql-run"][data-mode="run"]').click();
    await page.locator("#azd-rows").getByText("Rex").waitFor();
    const age = await page.locator("#azd-tables").elementHandle();
    await page.locator('[data-action="refresh"]').first().click();
    await page.waitForFunction((el) => !el.isConnected, age);
    assert.equal(await area.inputValue(), "SELECT nickname FROM pets");
    await page.locator("#azd-sql-history").selectOption({ label: "SELECT name FROM people" });
    assert.equal(await area.inputValue(), "SELECT name FROM people");

    // One table of results: the rows of a table take the place of a statement's answer, and the other way round
    const results = page.locator("#azd-rows");
    const cells = (index) => results.locator(`tbody tr td:nth-child(${index})`).allTextContents();
    await area.fill("SELECT 2 AS n, 'b' AS t UNION ALL SELECT 10, NULL UNION ALL SELECT 1, 'a'");
    await area.press("ControlOrMeta+Enter");
    await results.getByText("3 rows").waitFor();
    assert.equal(await page.locator("#panel-database [data-database='browse'] table").count(), 1);
    await results.getByRole("button", { name: "n", exact: true }).click();
    assert.deepEqual(await cells(1), ["1", "2", "10"]);
    await results.getByRole("button", { name: /^n/ }).click();
    assert.deepEqual(await cells(1), ["10", "2", "1"]);
    await results.getByRole("button", { name: "t", exact: true }).click();
    assert.deepEqual(await cells(2), ["a", "b", "NULL"]);

    await page.locator('#azd-tables [data-table="pets"]').click();
    await results.getByText("Rex").waitFor();
    assert.equal(await page.locator("#panel-database [data-database='browse'] table").count(), 1);
    assert.equal(new URL(page.url()).hash, "#database/browse/pets");
    assert.match(await area.inputValue(), /UNION ALL/, "a statement someone wrote is not replaced");
    await results.getByRole("button", { name: "Open as SQL" }).click();
    assert.match(await area.inputValue(), /pets/);

    // While nothing of one's own is in it, the editor follows the tables
    await area.fill("");
    await page.locator('#azd-tables [data-table="people"]').click();
    await results.getByText("Ada").waitFor();
    assert.match(await area.inputValue(), /people/);
    await page.locator('#azd-tables [data-table="pets"]').click();
    await results.getByText("Rex").waitFor();
    assert.match(await area.inputValue(), /pets/);

    // A statement that fails says so there too, with the way back to the table
    await area.fill("SELECT * FROM nowhere");
    await area.press("ControlOrMeta+Enter");
    await results.getByText(/no such table/).waitFor();
    assert.equal(new URL(page.url()).hash, "#database/browse");
    assert.equal(await page.locator('#azd-tables [aria-current]').count(), 0);
    await results.getByRole("button", { name: "Back to pets" }).click();
    await results.getByText("Rex").waitFor();

    // The tables stand left of the editor and the results on a wide screen, above them on a phone
    const place = async (selector) => page.locator(selector).boundingBox();
    const [tables, editor, table] = [await place("#azd-tables"), await place("#azd-sql-box"), await place("#azd-rows")];
    assert(tables.x + tables.width < editor.x && Math.abs(editor.x - table.x) < 40 && editor.y < table.y);
    await page.setViewportSize({ width: 390, height: 844 });
    assert((await place("#azd-tables")).y < (await place("#azd-sql-box")).y);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), 0);
    assert.deepEqual(problems, []);
    console.log("PASS sql_editor");
  } finally {
    await app.stop();
    await browser.close();
    fs.rmSync(folder, { recursive: true, force: true });
  }
})().catch((error) => { console.error(error); process.exit(1); });
