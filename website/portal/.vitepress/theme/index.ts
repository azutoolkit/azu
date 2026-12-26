import DefaultTheme from "vitepress/theme"
import { useData } from "vitepress"
import { watch } from "vue"
import type { Theme } from "vitepress"
import Tabs from "./Tabs.vue"
import Tab from "./Tab.vue"
import Mermaid from "./Mermaid.vue"
import { leavesPortal } from "../../scripts/leaves.mjs"
import "./tokens.css"
import "./custom.css"

export default {
  extends: DefaultTheme,
  enhanceApp({ app, router, siteData }) {
    app.component("Tabs", Tabs)
    app.component("Tab", Tab)
    app.component("Mermaid", Mermaid)
    // The build calls this hook too, with addresses that have no base.
    if (import.meta.env.SSR) return
    router.onBeforeRouteChange = to => {
      // The address already open is never loaded again: on a page that is not found, that would not end.
      const here = location.pathname.replace(/\.html$/, "")
      if (new URL(to, location.href).pathname === here || !leavesPortal(to, siteData.value.base)) return
      location.assign(to)
      return false
    }
  },
  setup() {
    // Keep the website's own key in step, so a choice made here holds on the website too.
    const { isDark } = useData()
    watch(isDark, dark => {
      try { localStorage.setItem("azu-theme", dark ? "dark" : "light") } catch {}
    })
  },
} satisfies Theme
