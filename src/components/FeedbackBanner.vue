<script setup lang="ts">
import { computed } from 'vue'
import type { FeedbackMessage } from '@/types/ui'

const props = defineProps<{ message: FeedbackMessage }>()

const emit = defineEmits<{ (e: 'dismiss'): void }>()

const tone = computed(() => {
  switch (props.message.type) {
    case 'success':
      return {
        icon: '✅',
        box: 'border-green-500/40 bg-green-500/10',
        title: 'text-green-400',
        body: 'text-green-200/80'
      }
    case 'error':
      return {
        icon: '⛔',
        box: 'border-red-500/40 bg-red-500/10',
        title: 'text-red-400',
        body: 'text-red-200/80'
      }
    case 'warning':
      return {
        icon: '⚠️',
        box: 'border-yellow-500/40 bg-yellow-500/10',
        title: 'text-yellow-400',
        body: 'text-yellow-200/80'
      }
    default:
      return {
        icon: 'ℹ️',
        box: 'border-cyan-500/40 bg-cyan-500/10',
        title: 'text-accent-cyan',
        body: 'text-cyan-100/80'
      }
  }
})
</script>

<template>
  <div
    :class="['flex items-start gap-2 rounded-lg border p-3 text-sm', tone.box]"
    role="status"
    aria-live="polite"
  >
    <span class="shrink-0" aria-hidden="true">{{ tone.icon }}</span>
    <div class="min-w-0 flex-1">
      <div :class="['font-medium', tone.title]">{{ message.title }}</div>
      <ul v-if="message.lines && message.lines.length" class="mt-1 space-y-0.5 text-xs leading-relaxed">
        <li v-for="(line, index) in message.lines" :key="index" :class="tone.body">· {{ line }}</li>
      </ul>
    </div>
    <button
      type="button"
      class="shrink-0 rounded p-1 text-gray-400 transition-colors hover:bg-white/5 hover:text-white"
      aria-label="关闭提示"
      @click="emit('dismiss')"
    >
      ✕
    </button>
  </div>
</template>
