import DefaultTheme from "vitepress/theme"
import { useData } from "vitepress"
import { watch } from "vue"
import type { Theme } from "vitepress"
import Tabs from "./Tabs.vue"
import Tab from "./Tab.vue"
import Mermaid from "./Mermaid.vue"
import "./tokens.css"
import "./custom.css"

export default {
  extends: DefaultTheme,
  enhanceApp({ app }) {
    app.component("Tabs", Tabs)
    app.component("Tab", Tab)
    app.component("Mermaid", Mermaid)
  },
  setup() {
    // Keep the website's own key in step, so a choice made here holds on the website too.
    const { isDark } = useData()
    watch(isDark, dark => {
      try { localStorage.setItem("azu-theme", dark ? "dark" : "light") } catch {}
    })
  },
} satisfies Theme
