import "./app.css"
import { createInertiaApp, router } from "@inertiajs/react"
import { createRoot } from "react-dom/client"

const csrf = document.querySelector('meta[name="csrf-token"]')?.content
router.on("before", event => {
  if (csrf) event.detail.visit.headers["X-CSRF-TOKEN"] = csrf
})

createInertiaApp({
  resolve: name => {
    const pages = import.meta.glob("./pages/**/*.jsx", { eager: true })
    return pages[`./pages/${name}.jsx`]
  },
  setup({ el, App, props }) {
    createRoot(el).render(<App {...props} />)
  },
})
