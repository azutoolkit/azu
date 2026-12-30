import { test } from "node:test"
import assert from "node:assert/strict"
import { sources } from "./sources.mjs"

test("every project but azu is a source, at the branch projects.mjs names", () => {
  const list = sources()
  assert.deepEqual(list.map(source => source.repo), ["cql", "joobq", "joobqui", "authly", "session", "azu_cli", "flint", "authority", "vintage", "northstar-ledger"])
  const onMain = list.filter(source => source.branch === "main").map(source => source.repo)
  assert.deepEqual(onMain, ["flint", "authority", "vintage", "northstar-ledger"])
  assert.ok(list.every(source => onMain.includes(source.repo) || source.branch === undefined))
})
