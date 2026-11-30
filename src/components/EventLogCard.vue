<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { eventsApi } from '@/api/ups'
import type { EventLogEntry } from '@/types/events'
import type { FeedbackMessage } from '@/types/ui'
import FeedbackBanner from '@/components/FeedbackBanner.vue'

const EVENT_LABELS: Record<string, string> = {
  'on-battery': '断电',
  'on-line': '来电',
  'on-lowbattery': '低电量'
}

const EVENT_CLASSES: Record<string, string> = {
  'on-battery': 'border-yellow-500/40 bg-yellow-500/10 text-yellow-400',
  'on-line': 'border-green-500/40 bg-green-500/10 text-green-400',
  'on-lowbattery': 'border-red-500/40 bg-red-500/10 text-red-400'
}

const loading = ref(false)
const loaded = ref(false)
const message = ref<FeedbackMessage | null>(null)
const events = ref<EventLogEntry[]>([])

onMounted(() => {
  void refresh()
})

async function refresh() {
  loading.value = true
  message.value = null

  try {
    events.value = await eventsApi.getLog()
    loaded.value = true
  } catch (error) {
    message.value = {
      type: 'error',
      title: '读取事件日志失败',
      lines: [error instanceof Error ? error.message : '请确认已登录 LuCI']
    }
  } finally {
    loading.value = false
  }
}

function eventLabel(event: string): string {
  return EVENT_LABELS[event] ?? (event || '未知事件')
}

function eventClass(event: string): string {
  return EVENT_CLASSES[event] ?? 'border-dark-border bg-gray-800/60 text-gray-300'
}

function formatTime(ts: number): string {
  if (!Number.isFinite(ts) || ts <= 0) return '—'
  return new Date(ts * 1000).toLocaleString('zh-CN', { hour12: false })
}

function formatCharge(charge: number | null): string {
  if (charge === null || !Number.isFinite(charge)) return '—'
  return String(charge) + '%'
}

function formatDuration(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds < 0) return '—'
  return String(seconds) + ' 秒'
}

function exitClass(entry: EventLogEntry): string {
  if (entry.timeout) return 'text-red-400'
  return entry.exit === 0 ? 'text-green-400' : 'text-red-400'
}
</script>

<template>
  <div class="card">
    <div class="mb-4 flex flex-wrap items-start justify-between gap-3">
      <div>
        <h3 class="text-lg font-medium text-white">事件日志</h3>
        <p class="mt-0.5 text-xs text-gray-500">
          最近 50 条电源事件（/tmp/ups-monitor/events.jsonl，重启后清空）
        </p>
      </div>
      <button
        type="button"
        :disabled="loading"
        class="inline-flex shrink-0 items-center gap-1.5 rounded-lg border border-accent-cyan/50 bg-cyan-500/10 px-3 py-1.5 text-xs text-accent-cyan transition-colors hover:bg-cyan-500/20 disabled:cursor-not-allowed disabled:opacity-50"
        @click="refresh"
      >
        <span v-if="loading" class="spinner"></span>
        {{ loading ? '刷新中…' : '刷新' }}
      </button>
    </div>

    <FeedbackBanner v-if="message" :message="message" class="mb-4" @dismiss="message = null" />

    <div v-if="loading && !loaded" class="flex items-center justify-center gap-2 py-8 text-sm text-gray-400">
      <span class="spinner"></span>
      正在读取事件日志…
    </div>

    <div
      v-else-if="events.length === 0"
      class="rounded-lg border border-dashed border-dark-border bg-gray-800/30 px-4 py-10 text-center"
    >
      <div class="text-2xl" aria-hidden="true">🗒️</div>
      <p class="mt-2 text-sm text-gray-400">暂无事件记录</p>
      <p class="mt-1 text-xs leading-relaxed text-gray-500">
        启用电源事件并发生市电丢失 / 恢复 / 低电量后，这里会显示每次脚本执行的时间、结果与耗时。
      </p>
    </div>

    <div v-else class="overflow-x-auto">
      <table class="w-full min-w-[640px] border-collapse text-left text-xs">
        <thead>
          <tr class="border-b border-dark-border text-gray-500">
            <th class="px-2 py-2 font-medium">时间</th>
            <th class="px-2 py-2 font-medium">事件</th>
            <th class="px-2 py-2 font-medium">状态</th>
            <th class="px-2 py-2 font-medium">电量</th>
            <th class="px-2 py-2 font-medium">退出码</th>
            <th class="px-2 py-2 font-medium">耗时</th>
            <th class="px-2 py-2 font-medium">超时</th>
          </tr>
        </thead>
        <tbody>
          <tr
            v-for="(entry, index) in events"
            :key="entry.ts + '-' + index"
            class="border-b border-dark-border/60 transition-colors hover:bg-white/5"
          >
            <td class="whitespace-nowrap px-2 py-2 text-gray-300">{{ formatTime(entry.ts) }}</td>
            <td class="px-2 py-2">
              <span :class="['inline-flex rounded-full border px-2 py-0.5 text-[10px]', eventClass(entry.event)]">
                {{ eventLabel(entry.event) }}
              </span>
            </td>
            <td class="whitespace-nowrap px-2 py-2 font-mono text-gray-300">{{ entry.status || '—' }}</td>
            <td class="whitespace-nowrap px-2 py-2 text-gray-300">{{ formatCharge(entry.charge) }}</td>
            <td :class="['whitespace-nowrap px-2 py-2 font-mono', exitClass(entry)]">{{ entry.exit }}</td>
            <td class="whitespace-nowrap px-2 py-2 text-gray-300">{{ formatDuration(entry.duration) }}</td>
            <td class="whitespace-nowrap px-2 py-2">
              <span :class="entry.timeout ? 'text-red-400' : 'text-gray-500'">{{ entry.timeout ? '是' : '否' }}</span>
            </td>
          </tr>
        </tbody>
      </table>
      <p class="mt-2 text-[11px] text-gray-500">
        退出码 0 表示脚本成功；127/126 表示脚本不存在或不可执行；超时表示脚本被执行器强制结束。
      </p>
    </div>
  </div>
</template>
