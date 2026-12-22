<script setup lang="ts">
import { computed, getCurrentInstance, inject, type Ref } from "vue"

const props = defineProps<{ title: string }>()
const tabs = inject<{ active: Ref<number>; titles: string[] }>("tabs")
const index = computed(() => tabs?.titles.indexOf(props.title) ?? 0)
</script>

<template>
  <div class="azu-tab" role="tabpanel" v-show="!tabs || tabs.active.value === index">
    <slot />
  </div>
</template>
