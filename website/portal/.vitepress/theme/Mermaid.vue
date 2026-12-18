<script setup lang="ts">
import { onMounted, ref, watch } from "vue"
import { useData } from "vitepress"

// A ```mermaid block. Mermaid is loaded on the first page that has one, not with the app.
const props = defineProps<{ code: string }>()
const svg = ref("")
const { isDark } = useData()
let seq = 0

async function render() {
  const { default: mermaid } = await import("mermaid")
  // Labels are measured in this font: it must be the one they render in, and loaded, or they are cut off.
  await document.fonts.ready
  const fontFamily = getComputedStyle(document.body).fontFamily
  mermaid.initialize({
    startOnLoad: false,
    theme: isDark.value ? "dark" : "neutral",
    securityLevel: "strict",
    fontFamily,
    themeVariables: { fontFamily },
  })
  const id = `mermaid-${Math.random().toString(36).slice(2)}-${seq++}`
  svg.value = (await mermaid.render(id, decodeURIComponent(props.code))).svg
}

onMounted(render)
watch(isDark, render)
</script>

<template>
  <div class="azu-mermaid" v-html="svg" />
</template>
