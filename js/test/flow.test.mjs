import assert from "node:assert/strict";
import { test } from "node:test";
import { runInNewContext } from "node:vm";
import { render } from "../build.mjs";

const page = { console, structuredClone };
page.globalThis = page;
runInNewContext((await render("azu-flow")).replace(/^/, "var window, document;"), page);
const { layout, telling } = page.AzuFlow;
const step = (id, status, ...needs) => ({ id, name: id, about: "", status, state: status, notes: [], needs });

test("steps go left to right, and those that wait for the same one are beside each other", () => {
  const places = layout([step("a", "good"), step("b", "idle", "a"), step("c", "idle", "a"), step("d", "idle", "b", "c", "gone")], () => ({ width: 200, height: 100 }));
  const at = (id) => places.get(id);
  assert.ok(at("b").x >= at("a").x + 200 && at("d").x >= at("b").x + 200);
  assert.equal(at("b").x, at("c").x);
  assert.ok(Math.abs(at("b").y - at("c").y) >= 100);
});

test("the step to look at is the one that failed, else the first that is not done", () => {
  assert.equal(telling([step("a", "good"), step("b", "idle"), step("c", "bad")]).id, "c");
  assert.equal(telling([step("a", "good"), step("b", "idle"), step("c", "idle")]).id, "b");
  assert.equal(telling([step("a", "good"), step("b", "good")]).id, "b");
});
