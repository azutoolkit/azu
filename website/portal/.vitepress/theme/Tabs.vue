<script setup lang="ts">
import { provide, ref, useSlots } from "vue"

// GitBook {% tabs %}: the titles come from the <Tab title="..."> children.
const slots = useSlots()
const titles = (slots.default?.() || []).filter(node => (node.props as any)?.title).map(node => (node.props as any).title as string)
const active = ref(0)
provide("tabs", { active, titles })
const id = `tabs-${Math.random().toString(36).slice(2, 8)}`
</script>

<template>
  <div class="azu-tabs">
    <div class="azu-tabs-bar" role="tablist">
      <button v-for="(title, index) in titles" :key="title + index" type="button" role="tab"
        :id="`${id}-${index}`" :aria-selected="active === index" :class="{ active: active === index }"
        @click="active = index">{{ title }}</button>
    </div>
    <slot />
  </div>
</template>
