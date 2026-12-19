// Where the site is published: the one place that names the address. The website build, the docs portal
// (website/portal) and its scripts all read it from here.
//
// GitHub Pages serves the gh-pages branch at the custom domain in its CNAME file (build.mjs writes it), so the
// site is at the root of the domain and the portal in docs/. The old address, azutoolkit.github.io/azu/, is
// redirected here by GitHub. SITE_URL overrides it for a build that is published somewhere else.

export const SITE_URL = (process.env.SITE_URL || "https://azutoolkit.org/").replace(/\/?$/, "/")
export const BASE_PATH = new URL(SITE_URL).pathname
export const DOCS_URL = `${SITE_URL}docs/`
export const DOCS_BASE = `${BASE_PATH}docs/`

// The custom domain GitHub Pages serves the branch at; none when the address is a github.io one.
const host = new URL(SITE_URL).hostname
export const CUSTOM_DOMAIN = host.endsWith(".github.io") ? null : host
