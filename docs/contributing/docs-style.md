---
description: The rules every page under docs/ follows, and which GitBook block to use for what.
---

# Documentation style

A reader who knows these rules can guess where a fact lives and what a page will contain. CI enforces the mechanical ones (see [Checks](#checks)); review enforces the rest.

## Sections

The docs follow [Diátaxis](https://diataxis.fr). A page does one of four jobs, and its section decides its shape.

| Section | Folder | The page | Shape |
|---|---|---|---|
| Tutorials | `tutorials/` | teaches by building one thing, in order | numbered steps; every step runs; ends with `## Next steps` |
| How-to guides | `how-to/` | gets one task done | goal, steps, result; no theory beyond a sentence |
| Reference | `reference/` | states exact facts | the [reference layout](#reference-pages); tables over prose |
| Concepts | `explanation/` | explains why and how it fits together | prose and diagrams; no option tables, no step lists |

A page that does two of these jobs is split, and the parts link to each other.

## Titles

- Write titles in sentence case. The page's `# ` heading and its sidebar label in `SUMMARY.md` are the same text.
- How-to: an imperative, with no "How to" prefix: *Create an endpoint*, *Set up a Redis cache*.
- Reference: the name of the thing, with no "Reference" suffix: *Endpoint*, *Configuration options*.
- Concepts: a noun phrase: *Contracts*, *Request lifecycle*.
- Headings inside a page are sentence case too, and stay at `##` and `###`.

## Openings and endings

- The page's front matter `description` says what the reader gets from the page, in one sentence (the portal uses
  it for search engines and llms.txt). The first paragraph does not repeat it. Do not open with "This guide shows you how to…"
  or "This document explains…".
- A how-to page with prerequisites says so right after the opening: `Before you start: …`.
- The last section is `## See also`, with 2 to 4 links, preferably to other sections (a how-to links its
  reference and its concept page). Tutorials end with `## Next steps` instead.

## Voice

- State what the code does, in the present tense. Facts about speed need a measurement and its method, or a
  link to [the benchmark suite](https://github.com/azutoolkit/azu/blob/master/benchmark/README.md).
- Do not use marketing adjectives ("blazing fast", "powerful", "robust"), banners ("Your API is ready!") or
  recap lists ("Key takeaways"). Comparisons with other frameworks or languages belong on Concepts pages, and
  only where they explain an Azu design choice.
- Do not write in a lab-notebook voice ("this was run", "came back 35 bytes", "in this checkout"), and do not
  mention Azu's own specs or the docs checker.
- Changes between versions go in [Breaking changes](../reference/breaking-changes.md) only. Other pages
  describe the current behavior.

## Code examples

- **One app style.** Single-app examples use the facade that `azu new` generates:
  `module MyApp; include Azu; configure do |config| … end; end` and `MyApp.start`. Use `Azu::App.new` only
  where the page is about apps, mounting or tests.
- **Handler order.** A handler array follows the default stack: `RequestId`, `Logger`, `Rescuer`, then the rest
  (see [App](../reference/api/app.md)).
- **Secrets.** Read secrets through the variable Azu reads itself (`CSRF_SECRET`, `SPARK_SECRET`) or through
  `Azu::Env.secret`. Never write `ENV.fetch("NAME", "literal")`: the fallback ships to production.
- **Templates** end in `.jinja`.
- **Define once.** Each type is defined once per page. A page that builds on earlier code marks the shared
  block with `<!-- prelude -->` on the line before its fence; the checker then prepends it to every later block
  of the page. `<!-- skip -->` marks a fragment that cannot compile on its own; use it sparingly, since
  skipped code is not checked.
- **Behavior is run, not assumed.** A status code, an order, a header or an output shown on a page comes from
  running the code, and the page shows the real output.
- **Cite only what exists.** Every class, method, option and environment variable a page names exists in
  `src/` (or in the shard the page is about).

## Reference pages

Every reference page has these sections, in this order. Leave out the ones that have nothing in them.

1. A summary paragraph: what it is, the `require` line it needs, and what it is not.
2. One minimal example.
3. `## API`: a constructor parameter table (name, type, default, meaning), then a method table (signature,
   returns, notes).
4. `## Options`: option, type, default, environment variable.
5. `## Behavior`: exact semantics, the errors it raises, statuses, ordering.
6. `## Limits`: what it does not support.
7. `## See also`.

[Redis](../reference/api/redis.md) is the model page.

## One owner per topic

A fact is written on one page, and other pages link to that page instead of restating the fact. For
example, the default handler stack lives on [App](../reference/api/app.md), error bodies and statuses on
[Error types](../reference/errors/error-types.md), and the test client on [Testing](../reference/api/testing.md).

## GitBook blocks

Pages use GitBook's blocks where a block reads better than plain Markdown. The
[docs portal](https://azutoolkit.github.io/azu/docs/) (`website/portal`) converts them when it builds: hint to a
callout, tabs to tabs, stepper to numbered steps, code title to a titled fence, page link to a link card. GitHub
shows the block tags as text; the portal is the target. Use each block for its one job:

| Block | Use it for | Not for |
|---|---|---|
| Front matter `description` | The one-sentence summary the portal uses for search engines and llms.txt. It replaces the page's opening summary sentence. | Repeating the title |
| Hint | An aside the reader must not miss: `info` for a useful note, `warning` for a pitfall, `danger` for security or data loss | Ordinary paragraphs; more than two per section |
| Tabs | Alternatives of the same thing: JSON or form, SQLite or PostgreSQL, development or production | Sequential steps |
| Stepper | A how-to's ordered steps, when each step is short | Long tutorial steps (tutorials keep numbered `##` headings, which the page outline lists) |
| Code title | The file a block belongs in, when the text names one | Snippets that belong in no particular file |
| Expandable | Long output or detail most readers skip, and each question of the FAQ | The main path of a page |
| Cards | Entry points on the landing page | Lists of links inside a page |
| Page link | A tutorial's `## Next steps` | `## See also`, which stays a short list |
| Mermaid | Flows, sequences and topologies (GitHub renders these too) | Tables or lists drawn as boxes |

The exact syntax, as GitBook writes it:

````markdown
---
description: Validate a request before your endpoint runs.
---

{% hint style="warning" %}
A second `validate` call for the same field replaces the first.
{% endhint %}

{% tabs %}
{% tab title="JSON" %}
Body text or a code block.
{% endtab %}

{% tab title="Form" %}
Body text or a code block.
{% endtab %}
{% endtabs %}

{% stepper %}
{% step %}
#### Create the contract

Step body.
{% endstep %}

{% step %}
#### Register the endpoint

Step body.
{% endstep %}
{% endstepper %}

{% code title="src/hello.cr" %}
(a fenced code block)
{% endcode %}

<details>

<summary>The full response</summary>

Long output.

</details>

{% content-ref url="../reference/api/endpoint.md" %}
[endpoint.md](../reference/api/endpoint.md)
{% endcontent-ref %}
````

A cards block is an HTML table whose hidden third column holds each card's target:

```html
<table data-view="cards"><thead><tr><th></th><th></th><th data-hidden data-card-target data-type="content-ref"></th></tr></thead><tbody>
<tr><td><strong>Tutorials</strong></td><td>Learn by building, in order.</td><td><a href="tutorials/getting-started.md">getting-started.md</a></td></tr>
</tbody></table>
```

A `<!-- skip -->` or `<!-- prelude -->` marker goes above the block tags that wrap its fence (above
`{% code %}` or `{% step %}`), and the checker still finds it. The link check reads card targets and page links
too.

## Navigation

`docs/SUMMARY.md` is the portal's sidebar. Its `##` sections map to Start, Tutorials, Guides, Reference and
Concepts; Azu's guides and reference pages are grouped by module from their path (`how-to/mail/` and
`reference/api/mail.md` go under Mail; the rules are in `website/portal/projects.mjs`).

## Adding a page

1. Write it in its section's folder, with a title that follows the rules above.
2. Add it to `docs/SUMMARY.md` (one item, labelled with its title) and link it from `docs/README.md`.
3. If it has `crystal` blocks, add it to `docs/.checked`.
4. Run the checks.

## Checks

```bash
crystal run scripts/check_docs_listed.cr   # every page with crystal blocks is in docs/.checked
crystal run scripts/check_doc_links.cr     # links, anchors, the sidebar, and links from the landing page
crystal run scripts/check_docs.cr -- $(grep -v '^#' docs/.checked)   # every listed crystal block compiles
npm ci --prefix scripts/mermaid && node scripts/mermaid/parse.mjs $(git ls-files 'docs/*.md' 'docs/**/*.md')   # every mermaid block parses
```

The link check also fails when a page under `docs/` links outside it with a relative link, because the portal
publishes `docs/` only. To link a file elsewhere in the repository, use its GitHub URL
(`https://github.com/azutoolkit/azu/blob/master/<path>`); the check still verifies that the file exists.

## See also

- [Code standards](standards.md)
- [Development setup](setup.md)
