// Whether a path on the site's host is outside the portal. The website (/) and each project's crystal docs
// (/docs/<project>/crystal-docs/) share the portal's host but are not VitePress pages: its router, which takes over
// every click on a link of the same host, would show them as "page not found".

export function leavesPortal(path, base) {
  const { pathname } = new URL(path, "http://site")
  if (!`${pathname}/`.startsWith(base)) return true
  return /^[^/]+\/crystal-docs(\/|$)/.test(pathname.slice(base.length))
}
