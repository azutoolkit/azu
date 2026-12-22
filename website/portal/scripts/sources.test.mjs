import { test } from "node:test"
import assert from "node:assert/strict"
import { sources } from "./sources.mjs"

test("every project but azu is a source, at the branch projects.mjs names", () => {
  const list = sources()
  assert.deepEqual(list.map(source => source.repo), ["cql", "joobq", "joobqui", "authly", "session", "azu_cli", "vintage"])
  assert.equal(list.find(source => source.repo === "vintage").branch, "main")
  assert.ok(list.filter(source => source.repo !== "vintage").every(source => source.branch === undefined))
})
