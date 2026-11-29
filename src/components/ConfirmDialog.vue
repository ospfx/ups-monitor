<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import type { ConfirmDialogOptions } from '@/composables/useConfirm'

defineProps<{ options: ConfirmDialogOptions }>()

const emit = defineEmits<{
  (e: 'confirm'): void
  (e: 'cancel'): void
}>()

const confirmButton = ref<HTMLButtonElement | null>(null)

function handleKeydown(event: KeyboardEvent) {
  if (event.key === 'Escape') {
    event.preventDefault()
    emit('cancel')
  }
}

onMounted(() => {
  window.addEventListener('keydown', handleKeydown)
  nextTick(() => confirmButton.value?.focus())
})

onBeforeUnmount(() => {
  window.removeEventListener('keydown', handleKeydown)
})
</script>

<template>
  <Teleport to="body">
    <div
      class="fixed inset-0 z-[1000] flex items-center justify-center p-4"
      role="dialog"
      aria-modal="true"
      :aria-label="options.title"
    >
      <div class="absolute inset-0 bg-black/70" @click="emit('cancel')"></div>
      <div class="relative w-full max-w-md overflow-hidden rounded-xl border border-dark-border bg-dark-surface shadow-2xl">
        <div class="flex items-start gap-3 p-5">
          <span class="shrink-0 text-2xl" aria-hidden="true">{{ options.danger ? '⚠️' : '❓' }}</span>
          <div class="min-w-0">
            <h4 class="text-base font-semibold text-white">{{ options.title }}</h4>
            <p class="mt-1 text-sm leading-relaxed text-gray-300">{{ options.message }}</p>
          </div>
        </div>

        <ul
          v-if="options.details && options.details.length"
          class="mx-5 mb-4 space-y-1 rounded-lg border border-dark-border bg-gray-800/50 p-3 text-xs leading-relaxed text-gray-400"
        >
          <li v-for="(detail, index) in options.details" :key="index">· {{ detail }}</li>
        </ul>

        <div class="flex justify-end gap-2 border-t border-dark-border bg-gray-900/40 px-5 py-3">
          <button
            type="button"
            class="rounded-lg border border-dark-border px-4 py-2 text-sm text-gray-300 transition-colors hover:border-gray-500 hover:text-white"
            @click="emit('cancel')"
          >
            {{ options.cancelText || '取消' }}
          </button>
          <button
            ref="confirmButton"
            type="button"
            :class="[
              'rounded-lg px-4 py-2 text-sm font-medium transition-colors',
              options.danger
                ? 'bg-red-500 text-white hover:bg-red-600'
                : 'bg-accent-cyan text-dark-bg hover:bg-cyan-600'
            ]"
            @click="emit('confirm')"
          >
            {{ options.confirmText || '确定' }}
          </button>
        </div>
      </div>
    </div>
  </Teleport>
</template>
