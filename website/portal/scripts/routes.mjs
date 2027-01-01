// The page of the built portal a link opens, as GitHub Pages serves it: <name>.html answers /<name> and not /<name>/,
// and a folder's index.html answers /<folder>/, where /<folder> is redirected. `pages` has the page of each route, a
// folder's with its slash. undefined: a reader gets "not found".

export function pageAt(pages, path) {
  return pages.get(path) || pages.get(`${path}/`)
}
