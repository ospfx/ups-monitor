<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { eventsApi } from '@/api/ups'
import type { EventsConfig } from '@/types/events'
import type { FeedbackMessage } from '@/types/ui'
import ConfirmDialog from '@/components/ConfirmDialog.vue'
import FeedbackBanner from '@/components/FeedbackBanner.vue'
import { useConfirm, type ConfirmDialogOptions } from '@/composables/useConfirm'

/** 后端英文提示 -> 中文界面文案 */
const BACKEND_MESSAGES: Record<string, string> = {
  'Power event settings saved and the event daemon restarted': '设置已保存，事件守护进程已重启。',
  'Failed to commit UCI configuration': '写入 UCI 配置失败，请查看系统日志。',
  'No power event configuration provided': '未收到配置数据，请刷新页面后重试。',
  'Invalid power event configuration': '配置数据无效，请检查填写内容。',
  'Invalid UPS name': 'UPS 名称无效，只能使用字母、数字、点、短横线和下划线。',
  'Invalid poll_interval value': '轮询间隔格式无效，请填写整数秒。',
  'Invalid poll_interval range (1-300)': '轮询间隔需在 1-300 秒之间。',
  'Invalid on_battery_delay value': '断电延迟格式无效，请填写整数秒。',
  'Invalid on_battery_delay range (0-86400)': '断电延迟需在 0-86400 秒之间。',
  'Invalid on_line_delay value': '来电延迟格式无效，请填写整数秒。',
  'Invalid on_line_delay range (0-86400)': '来电延迟需在 0-86400 秒之间。',
  'Invalid hook_timeout value': '脚本超时格式无效，请填写整数秒。',
  'Invalid hook_timeout range (1-3600)': '脚本超时需在 1-3600 秒之间。',
  'Invalid low_battery_charge value': '低电量阈值格式无效，请填写整数。',
  'Invalid low_battery_charge range (1-100)': '低电量阈值需在 1-100% 之间。',
  'Invalid low_battery_delay value': '低电量延迟格式无效，请填写整数秒。',
  'Invalid low_battery_delay range (0-86400)': '低电量延迟需在 0-86400 秒之间。'
}

const DEFAULT_CONFIG: EventsConfig = {
  enabled: false,
  poll_interval: 2,
  on_battery_delay: 120,
  on_line_delay: 0,
  hook_timeout: 120,
  low_battery_enabled: true,
  low_battery_charge: 20,
  low_battery_delay: 0,
  fire_on_start: false,
  ups_name: 'ups'
}

const { state: confirmState, confirm: askConfirm, settle: settleConfirm } = useConfirm()

const loading = ref(false)
const saving = ref(false)
const message = ref<FeedbackMessage | null>(null)
const config = ref<EventsConfig>({ ...DEFAULT_CONFIG })

onMounted(() => {
  void load()
})

async function load() {
  loading.value = true
  try {
    config.value = await eventsApi.getConfig()
  } catch (error) {
    message.value = {
      type: 'error',
      title: '加载电源事件配置失败',
      lines: [errorText(error)]
    }
  } finally {
    loading.value = false
  }
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : '未知错误，请稍后重试。'
}

function translateBackendMessage(raw?: string): string {
  const text = (raw ?? '').trim()
  if (!text) return ''
  return BACKEND_MESSAGES[text] ?? '后端返回：' + text
}

async function saveConfig() {
  if (saving.value || loading.value) return

  const options: ConfirmDialogOptions = {
    title: '保存电源事件设置？',
    message: '设置会写入 /etc/config/ups_monitor 并重启 ups-eventd，正在进行的延迟计时会重新开始。',
    details: [
      '守护进程重启后按当前 UPS 状态重新初始化',
      '已启用的 hook 会按新配置继续触发',
      '关闭电源事件后不会执行任何 hook'
    ],
    confirmText: '保存'
  }
  if (!(await askConfirm(options))) return

  saving.value = true
  message.value = {
    type: 'info',
    title: '正在保存电源事件设置…',
    lines: ['正在写入 UCI 配置并重启事件守护进程。']
  }

  try {
    const result = await eventsApi.saveConfig(config.value)
    if (result.success) {
      message.value = {
        type: 'success',
        title: '电源事件设置已保存',
        lines: [translateBackendMessage(result.message) || '事件守护进程已重启。']
      }
      await load()
    } else {
      message.value = {
        type: 'error',
        title: '保存电源事件设置失败',
        lines: [translateBackendMessage(result.error) || '请检查配置后重试。']
      }
    }
  } catch (error) {
    message.value = { type: 'error', title: '保存电源事件设置失败', lines: [errorText(error)] }
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <div class="card">
    <div class="mb-4 flex flex-wrap items-start justify-between gap-3">
      <div>
        <h3 class="text-lg font-medium text-white">电源事件守护进程</h3>
        <p class="mt-0.5 text-xs text-gray-500">市电丢失 / 恢复 / 低电量时自动执行自定义脚本</p>
      </div>
      <span class="inline-flex items-center gap-1.5 rounded-full border border-cyan-500/40 bg-cyan-500/10 px-2.5 py-1 text-xs text-accent-cyan">
        <span class="h-1.5 w-1.5 rounded-full bg-accent-cyan"></span>
        ups-eventd 轮询 upsc（无需 upsmon）
      </span>
    </div>

    <FeedbackBanner v-if="message" :message="message" class="mb-4" @dismiss="message = null" />

    <div v-if="loading" class="flex items-center justify-center gap-2 py-8 text-sm text-gray-400">
      <span class="spinner"></span>
      正在加载电源事件配置…
    </div>

    <div v-else class="space-y-4">
      <label class="flex flex-wrap items-center gap-2">
        <input v-model="config.enabled" type="checkbox" class="h-4 w-4" />
        <span class="text-sm text-gray-300">启用电源事件</span>
        <span class="text-[11px] text-gray-500">（默认关闭；关闭后守护进程不触发任何脚本）</span>
      </label>

      <div class="grid grid-cols-2 gap-3 md:grid-cols-3">
        <div>
          <label class="mb-1 block text-xs text-gray-400">轮询间隔（秒）</label>
          <input
            v-model.number="config.poll_interval"
            type="number"
            min="1"
            max="300"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
          />
          <p class="mt-1 text-[11px] text-gray-500">默认 2 秒；越短越灵敏，越长越省 CPU。</p>
        </div>
        <div>
          <label class="mb-1 block text-xs text-gray-400">断电延迟（秒）</label>
          <input
            v-model.number="config.on_battery_delay"
            type="number"
            min="0"
            max="86400"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
          />
          <p class="mt-1 text-[11px] text-gray-500">默认 120 秒，闪断会取消触发。</p>
        </div>
        <div>
          <label class="mb-1 block text-xs text-gray-400">来电延迟（秒）</label>
          <input
            v-model.number="config.on_line_delay"
            type="number"
            min="0"
            max="86400"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
          />
          <p class="mt-1 text-[11px] text-gray-500">默认 0 秒，来电后立即确认。</p>
        </div>
        <div>
          <label class="mb-1 block text-xs text-gray-400">脚本超时（秒）</label>
          <input
            v-model.number="config.hook_timeout"
            type="number"
            min="1"
            max="3600"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
          />
          <p class="mt-1 text-[11px] text-gray-500">默认 120 秒，超时会杀掉整个脚本进程树。</p>
        </div>
        <div>
          <label class="mb-1 block text-xs text-gray-400">UPS 名称</label>
          <input
            v-model="config.ups_name"
            type="text"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
            placeholder="ups"
          />
          <p class="mt-1 text-[11px] text-gray-500">upsc 使用的 NUT UPS 名称，通常保持 ups。</p>
        </div>
      </div>

      <div class="rounded-lg border border-dark-border bg-gray-800/40 p-3">
        <div class="mb-2 flex flex-wrap items-center gap-2">
          <span aria-hidden="true">🪫</span>
          <span class="text-sm font-medium text-white">低电量事件</span>
        </div>
        <label class="flex flex-wrap items-center gap-2">
          <input v-model="config.low_battery_enabled" type="checkbox" class="h-4 w-4" />
          <span class="text-sm text-gray-300">电池供电且电量低时执行 on-lowbattery</span>
          <span class="text-[11px] text-gray-500">（status 含 LB，或电量低于阈值）</span>
        </label>
        <div class="mt-3 grid grid-cols-2 gap-3 md:grid-cols-2">
          <div>
            <label class="mb-1 block text-xs text-gray-400">低电量阈值（%）</label>
            <input
              v-model.number="config.low_battery_charge"
              type="number"
              min="1"
              max="100"
              class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
            />
            <p class="mt-1 text-[11px] text-gray-500">默认 20%；battery.charge 小于等于该值时触发。</p>
          </div>
          <div>
            <label class="mb-1 block text-xs text-gray-400">低电量延迟（秒）</label>
            <input
              v-model.number="config.low_battery_delay"
              type="number"
              min="0"
              max="86400"
              class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
            />
            <p class="mt-1 text-[11px] text-gray-500">默认 0 秒；一次断电只触发一次，来电后重置。</p>
          </div>
        </div>
      </div>

      <label class="flex flex-wrap items-center gap-2">
        <input v-model="config.fire_on_start" type="checkbox" class="h-4 w-4" />
        <span class="text-sm text-gray-300">守护进程启动时若已在电池模式，也触发 on-battery</span>
        <span class="text-[11px] text-gray-500">（默认关闭，避免重启路由器后误触发）</span>
      </label>

      <p class="rounded-lg border border-dark-border bg-gray-800/40 p-2.5 text-[11px] leading-relaxed text-gray-500">
        守护进程每 {{ config.poll_interval }} 秒读取一次 ups.status，状态变化需保持到延迟结束才会执行脚本；
        未知状态（WAIT 或读取失败）只保持上一状态，不会触发。脚本以 root 权限运行，具体是否关机 / 唤醒由脚本内容决定。
      </p>

      <div class="flex flex-wrap items-center justify-between gap-3 border-t border-dark-border pt-4">
        <p class="text-xs text-gray-500">保存会重启 ups-eventd，正在进行的延迟计时重新开始。</p>
        <button
          type="button"
          :disabled="saving || loading"
          class="inline-flex items-center gap-2 rounded-lg bg-accent-cyan px-6 py-2 font-medium text-dark-bg transition-colors hover:bg-cyan-600 disabled:cursor-not-allowed disabled:opacity-50"
          @click="saveConfig"
        >
          <span v-if="saving" class="spinner"></span>
          {{ saving ? '保存中…' : '保存设置' }}
        </button>
      </div>
    </div>

    <ConfirmDialog
      v-if="confirmState"
      :options="confirmState"
      @confirm="settleConfirm(true)"
      @cancel="settleConfirm(false)"
    />
  </div>
</template>
