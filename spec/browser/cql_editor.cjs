// Browser test of the CQL Runner's editor: colours, the syntax while typing, the Check button, suggestions along a
// chain, running, and what a refresh leaves alone, against spec/browser/cql_app.cr. The SQL editor, which shares its
// code, is sql_editor.cjs. SCREENSHOTS=<directory> keeps pictures of it.
//
//   spec/browser/run.sh          # see there for the requirements
const assert = require("assert");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { App, freePort, launchChromium } = require("./support.cjs");

const COMMAND = process.env.CQL_SERVER_CMD || "crystal run spec/browser/cql_app.cr";
const COMPILE = { timeout: 120000 }; // a check and a run start the compiler

(async () => {
  const browser = await launchChromium();
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "azu-cql-editor-"));
  const app = new App(COMMAND, await freePort(), {
    CRYSTAL_ENV: "development", CQL_RUNNER_DB: `sqlite3://${folder}/app.db`, AZU_CQL_RUNNER: undefined,
  });
  try {
    await app.start();
    const page = await browser.newPage({ viewport: { width: 1280, height: 800 }, deviceScaleFactor: 2 });
    const problems = [];
    page.on("pageerror", (error) => problems.push(error.message));
    await page.goto(`${app.origin}/dev-dashboard#cql`);
    const picture = (name) => process.env.SCREENSHOTS && page.screenshot({ path: path.join(process.env.SCREENSHOTS, `${name}.png`) });

    const area = page.locator("#azd-cql-code");
    const check = page.locator("#azd-cql-code-check");
    const result = page.locator("#azd-cql-result");
    const options = page.locator('#azd-cql-code-suggest [role="option"]:visible');
    const names = () => options.evaluateAll((all) => all.map((option) => option.firstChild.textContent));
    const painted = (kind) => page.locator(`#azd-cql .azd-sql-${kind}`).allTextContents();
    const wrong = () => page.locator("#azd-cql .azd-editor-paint .is-wrong").allTextContents();
    const type = async (text) => { await area.fill(""); await area.pressSequentially(text); };
    const offers = async (text, first) => {
      await type(text);
      const found = await names();
      assert.deepEqual(found.slice(0, first.length), first, `after ${JSON.stringify(text)}: ${found}`);
      if (!first.length) assert.deepEqual(found, [], `after ${JSON.stringify(text)}`);
    };

    // Colours
    await area.fill('# all\npet = Zoo::Pet.where(nickname: "Rex #{1}").first\nputs pet if :rex != 12');
    assert.deepEqual(await painted("comment"), ["# all"]);
    assert.deepEqual(await painted("table"), ["Zoo::Pet"]);
    assert.deepEqual(await painted("function"), ["where", "first"]);
    assert.deepEqual(await painted("column"), ["nickname"]);
    assert.deepEqual(await painted("text"), ['"Rex #{1}"']);
    assert.deepEqual(await painted("keyword"), ["puts", "if"]);
    assert.deepEqual(await painted("symbol"), [":rex"]);
    assert.deepEqual(await painted("number"), ["12"]);
    assert.equal(await page.locator("#azd-cql .azd-editor-lines span").count(), 3);
    assert.equal(await page.locator("#azd-cql .azd-editor-paint").textContent(), `${await area.inputValue()}\n`);

    // The syntax is checked without a click, and without a compile; what is missing at the end is about the last letter
    await check.getByText("The syntax is fine").waitFor(COMPILE);
    await area.fill('Person.count\nPerson.where(name: "Ada"');
    await check.getByText(/expecting token '\)'/).waitFor();
    assert.deepEqual(await wrong(), ['"']);
    assert.deepEqual(await page.locator("#azd-cql .azd-editor-lines .is-wrong").allTextContents(), ["2"]);
    await area.fill('é = "ü😀"\nx = )');
    await check.getByText("unexpected token").waitFor();
    assert.deepEqual(await wrong(), [")"]);

    // Suggestions: models and variables, methods and scopes, columns, relations, and none where nothing is known
    await offers("P", ["Person"]);
    await offers("Pe", ["Person", "Zoo::Pet"]);
    await offers("Zoo::", ["Zoo::Pet"]);
    await offers("person", []);
    await offers("pets = Zoo::Pet.where\npe", ["pets"]);
    await offers("Person.", ["where", "find", "find_by"]);
    await offers("Zoo::Pet.", ["rexes", "where"]);
    await offers("Zoo::Pet.where(id: 1).ord", ["order"]);
    await offers("Zoo::Pet\n  .where(id: 1)\n  .rex", ["rexes"]);
    await offers("Zoo::Pet.where(", ["id", "person_id", "nickname"]);
    await offers("Zoo::Pet.where(id: 1, ", ["person_id", "nickname"]);
    await offers("Zoo::Pet.where(id: 1,", []);
    await offers("Zoo::Pet.order(nick", ["nickname"]);
    await offers("Zoo::Pet.order(:nick", [":nickname"]);
    await offers("Person.preload(", ["pets"]);
    await offers("ada = Person.find_by!(name: \"A(\")\nada.", ["id", "name", "pets", "save!"]);
    await offers("ada = Person.first!\nada.pets.", ["all", "where"]);
    await offers("Person.first(2).", []);
    await offers("Person.count.", []);
    await offers("unknown.", []);
    await offers('"Person.', []);
    await offers("# Person.", []);
    await offers("Person.all.each do", []);
    await type("Zoo::Pet.where(ni");
    await picture("suggestions");
    await area.press("Tab");
    assert.equal(await area.inputValue(), "Zoo::Pet.where(nickname: ");
    await type("Zoo::Pet.order(ni");
    await area.press("Enter");
    assert.equal(await area.inputValue(), "Zoo::Pet.order(:nickname");
    await area.press("ControlOrMeta+z");
    assert.equal(await area.inputValue(), "Zoo::Pet.order(ni");
    await area.press("Escape");

    // Enter keeps the margin of the line; Tab leaves the editor
    await type("2.times do\n  puts 1");
    await area.press("Enter");
    await area.pressSequentially("puts 2");
    assert.equal(await area.inputValue(), "2.times do\n  puts 1\n  puts 2");
    await area.press("Tab");
    assert(!(await area.evaluate((el) => el === document.activeElement)), "Tab is trapped");

    // Check: names and types at their place, the closest one a click away, and nothing is run
    await area.fill('puts "run"\nPerson.wher(name: "Ada")');
    await page.getByRole("button", { name: "Check", exact: true }).click();
    assert(await page.locator('[data-action="cql-run"]').first().isDisabled());
    await check.getByText("undefined method 'wher'").waitFor(COMPILE);
    assert.deepEqual(await wrong(), ["wher"]);
    await picture("check");
    await check.getByRole("button", { name: "Line 2, column 8" }).click();
    assert.deepEqual(await area.evaluate((el) => [el.selectionStart, el.selectionEnd]), [18, 22]);
    await check.getByRole("button", { name: "Use where" }).click();
    assert.equal(await area.inputValue(), 'puts "run"\nPerson.where(name: "Ada")');
    await area.press("ControlOrMeta+Shift+Enter");
    await check.getByText("The compiler accepts this snippet").waitFor(COMPILE);
    assert.equal(await result.textContent(), "");

    // Run, and an error of a run at its place
    await area.press("ControlOrMeta+Enter");
    await result.getByText("Rolled back").waitFor(COMPILE);
    assert.equal(await result.locator("td", { hasText: "Ada" }).count(), 1);
    await picture("run");
    await area.fill("Person.nope");
    await area.press("ControlOrMeta+Enter");
    await check.getByText("undefined method 'nope'").waitFor(COMPILE);
    assert.deepEqual(await wrong(), ["nope"]);

    // A refresh keeps the text and what was said about it, and the editor still listens
    const models = await page.locator("#azd-cql-models").elementHandle();
    await page.locator('[data-action="refresh"]').first().click();
    await page.waitForFunction((el) => !el.isConnected, models);
    assert.equal(await area.inputValue(), "Person.nope");
    assert.deepEqual(await wrong(), ["nope"]);
    await offers("Zoo::Pet.", ["rexes"]);
    await area.press("Escape");
    await page.locator("#azd-cql-history").selectOption({ index: 1 });
    assert.equal(await area.inputValue(), "Person.nope");

    // On a phone nothing is wider than the page, and in both schemes every letter can be read
    await page.setViewportSize({ width: 390, height: 844 });
    await type("Zoo::Pet.where(");
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
    const list = await page.locator("#azd-cql-code-suggest").boundingBox();
    assert(list.x >= 0 && list.x + list.width <= 390, JSON.stringify(list));
    await picture("phone");
    for (const scheme of ["light", "dark"]) {
      await page.evaluate((theme) => { document.body.dataset.theme = theme; }, scheme);
      const clear = await page.locator("#azd-cql .azd-editor-paint").evaluate((el) => getComputedStyle(el).color);
      assert.doesNotMatch(clear, /, 0\)$/, scheme);
    }
    assert.deepEqual(problems, []);
    console.log("PASS cql_editor");
  } finally {
    await app.stop();
    await browser.close();
    fs.rmSync(folder, { recursive: true, force: true });
  }
})().catch((error) => { console.error(error); process.exit(1); });
