import { test } from "node:test"
import assert from "node:assert/strict"
import { convert } from "./convert.mjs"

const run = (text, options) => convert(text, options).text

test("hint becomes a container", () => {
  assert.equal(run('{% hint style="warning" %}\nCareful.\n{% endhint %}'), "::: warning\nCareful.\n:::")
})

test("tabs become components with blank lines around content", () => {
  assert.match(run('{% tabs %}\n{% tab title="A & B" %}\nx\n{% endtab %}\n{% endtabs %}'),
    /^<Tabs>\n\n<Tab title="A &amp; B">\n\nx\n\n<\/Tab>\n\n\n<\/Tabs>/)
})

test("stepper becomes numbered steps", () => {
  assert.match(run("{% stepper %}\n{% step %}\n### One\n{% endstep %}\n{% endstepper %}"), /<div class="steps">[\s\S]*<div class="step">[\s\S]*### One/)
})

test("code title moves onto the fence", () => {
  assert.equal(run('{% code title="src/app.cr" lineNumbers="true" %}\n```crystal\nputs 1\n```\n{% endcode %}'),
    "```crystal [src/app.cr] :line-numbers\nputs 1\n```")
})

test("Jinja inside a fence is left alone", () => {
  const text = "```jinja\n{% if user %}{{ user.name }}{% endif %}\n{% include \"x.jinja\" %}\n```"
  assert.equal(run(text), text)
})

test("mustaches and unknown tags in prose are escaped, inline code is not", () => {
  assert.equal(run("Write {{ x }} in docs/<name>.md, or `{{ y }}` <br>"), "Write &#123;&#123; x }} in docs/&lt;name>.md, or `{{ y }}` <br>")
})

test("links are rewritten outside code", () => {
  const rewriteLink = target => (target === "a.md" ? "/azu/a" : target)
  assert.equal(run("[A](a.md) and `[A](a.md)`", { rewriteLink }), "[A](/azu/a) and `[A](a.md)`")
})

test("layout front matter keys are dropped", () => {
  assert.equal(run("---\ndescription: D\nlayout:\n  title:\n    visible: false\n---\n# T"), "---\ndescription: D\n---\n# T")
})

test("a front matter value YAML cannot read as plain text is quoted", () => {
  assert.equal(run("---\ndescription: Run it: one service # here\ntitle: T\n---\n# T"), '---\ndescription: "Run it: one service # here"\ntitle: T\n---\n# T')
  assert.equal(run('---\ndescription: "A: b"\n---\n# T'), '---\ndescription: "A: b"\n---\n# T')
  assert.equal(run("---\ndescription: >-\n  A: b\n---\n# T"), "---\ndescription: >-\n  A: b\n---\n# T")
})

test("unknown blocks are reported", () => {
  assert.deepEqual(convert("{% swagger %}").warnings, ["line 1: unknown block {% swagger %}"])
})

test("a front matter value YAML would misread is quoted", () => {
  assert.equal(run("---\ndescription: From render.yaml: one \"web\" service\ntitle: Plain\nother: 'a: b'\n---\n# T"),
    "---\ndescription: \"From render.yaml: one \\\"web\\\" service\"\ntitle: Plain\nother: 'a: b'\n---\n# T")
})

test("an HTML link within the portal gets the base, which VitePress adds to Markdown links only", () => {
  const rewriteLink = target => target.replace(/^(\w+)\.md$/, "/cql/$1")
  const { text } = convert('<td><a href="setup.md">a</a> <a href="https://x.io/">b</a> <a href="#c">c</a></td>\n[d](setup.md)', { rewriteLink, base: "/docs/" })
  assert.equal(text, '<td><a href="/docs/cql/setup">a</a> <a href="https://x.io/">b</a> <a href="#c">c</a></td>\n[d](/cql/setup)')
})
