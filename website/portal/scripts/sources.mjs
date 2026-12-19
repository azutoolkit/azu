// The repositories the portal is built from, other than this one, and the branch to read each at: one
// "<repo> [<branch>]" per line. No branch means the repository's default branch. The Website workflow clones what
// this prints, so projects.mjs is the one place that names a source and its branch.
//   node scripts/sources.mjs

import { fileURLToPath } from "node:url"
import { projects } from "../projects.mjs"

export const sources = () => projects.filter(project => project.repo !== "azu").map(({ repo, branch }) => ({ repo, branch }))

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  for (const { repo, branch } of sources()) console.log(branch ? `${repo} ${branch}` : repo)
}
