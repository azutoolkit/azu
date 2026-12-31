import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

// The places of the tables in the dev dashboard's entity-relationship diagram: `window.azdERD.layout` in erd.js.
const window = {};
runInNewContext(readFileSync(new URL("../../src/azu/dev/dev_dashboard/erd.js", import.meta.url), "utf8"), { window });
const { layout } = window.azdERD;

const box = (name, height = 120, width = 200) => ({ name, width, height });
const places = (boxes, lines) => new Map([...layout(boxes, lines.map(([from, to]) => ({ from, to })))].map(([name, spot]) => [name, [...spot]]));

function apart(boxes, found) {
  assert.equal(found.size, boxes.length);
  boxes.forEach((a, i) => boxes.slice(i + 1).forEach((b) => {
    const [[ax, ay], [bx, by]] = [found.get(a.name), found.get(b.name)];
    assert([ax, ay, bx, by].every(Number.isFinite), `${a.name} or ${b.name} has no place`);
    const over = ax < bx + b.width && bx < ax + a.width && ay < by + b.height - 0.01 && by < ay + a.height - 0.01;
    assert(!over, `${a.name} is on ${b.name}`);
  }));
}

test("puts a table right of those it refers to", () => {
  const found = places([box("comments"), box("posts"), box("users")], [["posts", "users"], ["comments", "posts"], ["comments", "users"]]);
  const [users, posts, comments] = ["users", "posts", "comments"].map((name) => found.get(name)[0]);
  assert(users + 200 < posts && posts + 200 < comments);
});

test("ends when relations go in a circle, and with a table that refers to itself", () => {
  const boxes = ["a", "b", "c"].map((name) => box(name));
  apart(boxes, places(boxes, [["a", "b"], ["b", "c"], ["c", "a"], ["a", "a"]]));
  const alone = [box("tree")];
  assert.deepEqual(places(alone, [["tree", "tree"]]).get("tree"), [0, 0]);
});

test("draws nothing on something else, whatever the tables are like", () => {
  let seed = 11;
  const random = (limit) => { seed = (seed * 48271) % 2147483647; return seed % limit; };
  for (let round = 0; round < 300; round += 1) {
    const boxes = Array.from({ length: 1 + random(60) }, (_, i) => box(`t${i}`, 60 + random(400), 170 + random(170)));
    const lines = Array.from({ length: random(boxes.length * 2) }, () => [`t${random(boxes.length)}`, `t${random(boxes.length)}`]);
    apart(boxes, places(boxes, lines));
  }
});

test("gives the same places whatever order the tables come in", () => {
  const boxes = Array.from({ length: 20 }, (_, i) => box(`t${i}`, 80 + i * 10));
  const lines = Array.from({ length: 24 }, (_, i) => [`t${(i * 7) % 20}`, `t${(i * 3) % 20}`]);
  const sorted = (found) => [...found].sort(([a], [b]) => (a < b ? -1 : 1));
  assert.deepEqual(sorted(places(boxes, lines)), sorted(places([...boxes].reverse(), [...lines].reverse())));
});

test("wraps a column of many tables instead of one long row", () => {
  const boxes = [box("users"), ...Array.from({ length: 40 }, (_, i) => box(`t${i}`))];
  const found = places(boxes, boxes.slice(1).map(({ name }) => [name, "users"]));
  const [width, height] = [0, 1].map((axis) => Math.max(...[...found.values()].map((spot) => spot[axis])) - Math.min(...[...found.values()].map((spot) => spot[axis])));
  assert(height < 2500 && width < 3500, `${width} by ${height}`);
  apart(boxes, found);
});
