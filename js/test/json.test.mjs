import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

// The JSON of the dev dashboard's REST client: `window.azdJSON` in rest.js.
const window = {};
runInNewContext(readFileSync(new URL("../../src/azu/dev/dev_dashboard/rest.js", import.meta.url), "utf8"), { window });
const { mistake, indented, written } = window.azdJSON;

const valid = (text) => { try { JSON.parse(text); return true; } catch { return false; } };

test("finds a mistake exactly when JSON.parse does", () => {
  const pieces = ["{", "}", "[", "]", ",", ":", '"a"', '"\\n"', '"\\x"', '"', "1", "-0.5e3", "01", "1.", "-", "true", "nul", "null", " ", "\n", "é", "/", "'b'"];
  let seed = 7;
  const random = (limit) => { seed = (seed * 48271) % 2147483647; return seed % limit; };
  const value = (depth) => [() => "1", () => '"é\\u00e9"', () => "null", () => `[${Array.from({ length: random(3) }, () => value(depth + 1)).join(", ")}]`,
    () => `{${Array.from({ length: random(3) }, (_, i) => `"k${i}": ${value(depth + 1)}`).join(",")}}`][random(depth > 3 ? 3 : 5)]();
  let good = 0;
  for (let i = 0; i < 40000; i += 1) {
    let text = i % 2 ? Array.from({ length: 1 + random(7) }, () => pieces[random(pieces.length)]).join("") : value(0);
    if (i % 4 === 0) { const at = random(text.length + 1); text = text.slice(0, at) + pieces[random(pieces.length)] + text.slice(at + random(2)); }
    const found = mistake(text);
    assert.equal(found === null, valid(text), JSON.stringify(text));
    if (found) assert(found.error && found.at >= 0 && found.at <= text.length && found.length > 0, JSON.stringify(text));
    else { good += 1; assert.equal(JSON.stringify(JSON.parse(written(indented(text)))), JSON.stringify(JSON.parse(text))); }
  }
  assert(good > 5000);
});

test("says where the mistake is", () => {
  const at = (text) => { const { error, at: place } = mistake(text); return [error, place]; };
  assert.deepEqual(at('{"a": 1,}'), ["A comma may not come before }", 8]);
  assert.deepEqual(at("{a: 1}"), ["A name in double quotes goes here", 1]);
  assert.deepEqual(at('[1 2]'), ["A comma or ] goes here", 3]);
  assert.deepEqual(at('{"a": "b'), ["This text is not closed, or holds a wrong escape", 6]);
  assert.deepEqual(at('{"a": 1'), ["The JSON ends too early", 6]);
});

test("indents without touching a number", () => {
  assert.equal(written(indented('{"id":12345678901234567890,"n":1.10,"e":{},"l":[1]}')),
    '{\n  "id": 12345678901234567890,\n  "n": 1.10,\n  "e": {},\n  "l": [\n    1\n  ]\n}');
});
