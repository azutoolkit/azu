import { test } from "node:test"
import assert from "node:assert/strict"
import { leavesPortal } from "./leaves.mjs"

test("the website and the crystal docs are outside the portal", () => {
  for (const path of ["/", "/get-started/#api", "/docsearch", "/docs/azu/crystal-docs/", "/docs/cli/crystal-docs", "/docs/cql/crystal-docs/CQL/Schema.html"])
    assert.equal(leavesPortal(path, "/docs/"), true, path)
})

test("the portal's own pages are inside", () => {
  for (const path of ["/docs/", "/docs", "/docs/azu/", "/docs/cql/reference/#api", "/docs/azu/how-to/crystal-docs/", "/docs/azu/?q=/get-started/"])
    assert.equal(leavesPortal(path, "/docs/"), false, path)
})

test("the base may be deeper than one folder", () => {
  assert.equal(leavesPortal("/azu/docs/cql/", "/azu/docs/"), false)
  assert.equal(leavesPortal("/azu/get-started/", "/azu/docs/"), true)
})
