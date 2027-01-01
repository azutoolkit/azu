import { test } from "node:test"
import assert from "node:assert/strict"
import { pageAt } from "./routes.mjs"

const pages = new Map([["/", "home"], ["/azu/", "azu"], ["/azu/how-to/deploy", "deploy"]])

test("a page answers without a slash, a folder's page with and without one", () => {
  assert.equal(pageAt(pages, "/azu/how-to/deploy"), "deploy")
  assert.equal(pageAt(pages, "/azu/"), "azu")
  assert.equal(pageAt(pages, "/azu"), "azu")
  assert.equal(pageAt(pages, "/"), "home")
})

test("a page does not answer with a slash, nor a folder without a page", () => {
  assert.equal(pageAt(pages, "/azu/how-to/deploy/"), undefined)
  assert.equal(pageAt(pages, "/azu/how-to/"), undefined)
})
