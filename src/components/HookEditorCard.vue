<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { eventsApi } from '@/api/ups'
import type { HookName } from '@/types/events'
import type { FeedbackMessage } from '@/types/ui'
import ConfirmDialog from '@/components/ConfirmDialog.vue'
import FeedbackBanner from '@/components/FeedbackBanner.vue'
import { useConfirm, type ConfirmDialogOptions } from '@/composables/useConfirm'

interface HookMeta {
  title: string
  icon: string
  description: string
}

interface HookEditor {
  name: HookName
  title: string
  icon: string
  description: string
  path: string
  exists: boolean
  executable: boolean
  content: string
  defaultContent: string
  checking: boolean
  saving: boolean
  result: FeedbackMessage | null
}

const HOOK_META: Record<HookName, HookMeta> = {
  'on-battery': {
    title: '断电（市电丢失）',
    icon: '⚡',
    description: 'OL → OB 并保持“断电延迟”后执行；一次断电只执行一次，延迟期间来电会取消。'
  },
  'on-line': {
    title: '来电（市电恢复）',
    icon: '🔌',
    description: 'OB → OL 并保持“来电延迟”后执行；可用于来电唤醒（WoL）或恢复业务。'
  },
  'on-lowbattery': {
    title: '低电量',
    icon: '🪫',
    description: '电池供电且 status 含 LB 或电量低于阈值时执行；一次断电只执行一次。'
  }
}

const HOOK_ORDER: HookName[] = ['on-battery', 'on-line', 'on-lowbattery']

const { state: confirmState, confirm: askConfirm, settle: settleConfirm } = useConfirm()

const loading = ref(false)
const loadError = ref('')
const editors = ref<HookEditor[]>([])

onMounted(() => {
  void load()
})

async function load() {
  loading.value = true
  loadError.value = ''

  try {
    const state = await eventsApi.getHooks()
    editors.value = HOOK_ORDER.map((name) => {
      const file = state.hooks[name]
      const meta = HOOK_META[name]

      return {
        name,
        title: meta.title,
        icon: meta.icon,
        description: meta.description,
        path: file.path,
        exists: file.exists,
        executable: file.executable,
        content: file.content,
        defaultContent: state.defaults[name] ?? '',
        checking: false,
        saving: false,
        result: null
      }
    })
  } catch (error) {
    loadError.value = error instanceof Error ? error.message : '无法读取电源事件脚本'
  } finally {
    loading.value = false
  }
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : '未知错误，请稍后重试。'
}

async function saveHook(editor: HookEditor) {
  if (editor.saving || editor.checking) return

  editor.saving = true
  editor.result = { type: 'info', title: '正在保存脚本…', lines: ['脚本会以 root 权限执行。'] }

  try {
    const result = await eventsApi.saveHook(editor.name, editor.content)
    if (result.success) {
      editor.exists = true
      editor.executable = true
      editor.result = {
        type: 'success',
        title: '脚本已保存',
        lines: ['事件守护进程在下一次事件时读取新脚本，无需重启服务。']
      }
    } else {
      editor.result = {
        type: 'error',
        title: '保存脚本失败',
        lines: [translateBackendMessage(result.error) || '请检查内容后重试。']
      }
    }
  } catch (error) {
    editor.result = { type: 'error', title: '保存脚本失败', lines: [errorText(error)] }
  } finally {
    editor.saving = false
  }
}

async function checkHook(editor: HookEditor) {
  if (editor.saving || editor.checking) return

  editor.checking = true

  try {
    const result = await eventsApi.checkHook(editor.name, editor.content)
    if (result.success) {
      editor.result = { type: 'success', title: '语法检查通过', lines: ['sh -n 未发现语法错误（未执行脚本）。'] }
    } else {
      editor.result = {
        type: 'error',
        title: '语法检查失败',
        lines: [translateBackendMessage(result.error) || '脚本存在语法错误。']
      }
    }
  } catch (error) {
    editor.result = { type: 'error', title: '语法检查失败', lines: [errorText(error)] }
  } finally {
    editor.checking = false
  }
}

async function restoreDefault(editor: HookEditor) {
  const options: ConfirmDialogOptions = {
    title: '恢复默认示例脚本？',
    message: '编辑器内容会被替换为随包安装的默认示例，点击“保存脚本”后才会写入路由器。',
    details: [
      '当前编辑内容（包括尚未保存的修改）会丢失',
      '默认示例只记录日志，不会关机或唤醒设备',
      '恢复后仍建议先做语法检查再保存'
    ],
    confirmText: '恢复默认',
    danger: true
  }
  if (!(await askConfirm(options))) return

  editor.content = editor.defaultContent
  editor.result = {
    type: 'info',
    title: '已恢复默认示例',
    lines: ['内容尚未保存，点击“保存脚本”后才会生效。']
  }
}

function translateBackendMessage(raw?: string): string {
  const text = (raw ?? '').trim()
  if (!text) return ''

  if (text === 'Syntax OK') return '语法检查通过。'
  if (text === 'Unknown hook name') return '未知的脚本名称。'
  if (text === 'Hook script content is missing') return '脚本内容为空。'
  if (text === 'Hook script is too large (64 KB max)') return '脚本过大（上限 64 KB）。'
  if (text === 'Failed to write the hook script') return '写入脚本失败，请查看系统日志。'
  if (text === 'Failed to run the syntax check') return '无法执行语法检查。'

  return '后端返回：' + text
}
</script>

<template>
  <div class="card">
    <div class="mb-4 flex flex-wrap items-start justify-between gap-3">
      <div>
        <h3 class="text-lg font-medium text-white">电源事件脚本</h3>
        <p class="mt-0.5 text-xs text-gray-500">断电 / 来电 / 低电量时执行的 hook，保存在 /etc/ups-monitor/hooks</p>
      </div>
      <span class="inline-flex items-center gap-1.5 rounded-full border border-yellow-500/40 bg-yellow-500/10 px-2.5 py-1 text-xs text-yellow-400">
        <span aria-hidden="true">⚠️</span>
        以 root 权限执行
      </span>
    </div>

    <p class="mb-4 rounded-lg border border-yellow-500/30 bg-yellow-500/5 p-3 text-[11px] leading-relaxed text-yellow-200/80">
      脚本由事件守护进程以 root 身份执行，只有本页生成的示例默认只记录日志。
      添加关机、SSH、WoL 等命令前请确认命令正确，建议先“语法检查”再保存；
      深度强制关机 / 唤醒策略完全由脚本决定，守护进程只负责触发。
    </p>

    <div v-if="loading" class="flex items-center justify-center gap-2 py-8 text-sm text-gray-400">
      <span class="spinner"></span>
      正在加载脚本…
    </div>

    <div v-else-if="loadError" class="rounded-lg border border-red-500/40 bg-red-500/10 p-3 text-sm text-red-300">
      {{ loadError }}
    </div>

    <div v-else class="space-y-5">
      <div
        v-for="editor in editors"
        :key="editor.name"
        class="rounded-lg border border-dark-border bg-gray-800/40 p-3"
      >
        <div class="mb-2 flex flex-wrap items-start justify-between gap-2">
          <div class="min-w-0">
            <div class="flex flex-wrap items-center gap-2">
              <span aria-hidden="true">{{ editor.icon }}</span>
              <span class="text-sm font-medium text-white">{{ editor.title }}</span>
              <code class="text-[11px] text-gray-500">{{ editor.path }}</code>
            </div>
            <p class="mt-1 text-[11px] leading-relaxed text-gray-500">{{ editor.description }}</p>
          </div>
          <div class="flex shrink-0 flex-wrap items-center gap-1.5">
            <span
              :class="[
                'rounded-full border px-2 py-0.5 text-[10px]',
                editor.exists
                  ? 'border-green-500/40 bg-green-500/10 text-green-400'
                  : 'border-yellow-500/40 bg-yellow-500/10 text-yellow-400'
              ]"
            >
              {{ editor.exists ? '已安装' : '未安装' }}
            </span>
            <span
              v-if="editor.exists"
              :class="[
                'rounded-full border px-2 py-0.5 text-[10px]',
                editor.executable
                  ? 'border-green-500/40 bg-green-500/10 text-green-400'
                  : 'border-red-500/40 bg-red-500/10 text-red-400'
              ]"
            >
              {{ editor.executable ? '可执行' : '不可执行' }}
            </span>
          </div>
        </div>

        <textarea
          v-model="editor.content"
          spellcheck="false"
          class="h-64 w-full resize-y rounded-lg border border-gray-600 bg-dark-bg px-3 py-2 font-mono text-xs leading-relaxed text-gray-200 focus:border-accent-cyan focus:outline-none"
        ></textarea>

        <div class="mt-2 flex flex-wrap items-center gap-2">
          <button
            type="button"
            :disabled="editor.saving || editor.checking"
            class="inline-flex items-center gap-1.5 rounded-lg bg-accent-cyan px-3 py-1.5 text-xs font-medium text-dark-bg transition-colors hover:bg-cyan-600 disabled:cursor-not-allowed disabled:opacity-50"
            @click="saveHook(editor)"
          >
            <span v-if="editor.saving" class="spinner"></span>
            {{ editor.saving ? '保存中…' : '保存脚本' }}
          </button>
          <button
            type="button"
            :disabled="editor.saving || editor.checking"
            class="inline-flex items-center gap-1.5 rounded-lg border border-accent-cyan/50 bg-cyan-500/10 px-3 py-1.5 text-xs text-accent-cyan transition-colors hover:bg-cyan-500/20 disabled:cursor-not-allowed disabled:opacity-50"
            @click="checkHook(editor)"
          >
            <span v-if="editor.checking" class="spinner"></span>
            {{ editor.checking ? '检查中…' : '语法检查（sh -n）' }}
          </button>
          <button
            type="button"
            :disabled="editor.saving || editor.checking"
            class="rounded-lg border border-dark-border px-3 py-1.5 text-xs text-gray-400 transition-colors hover:border-gray-500 hover:text-white disabled:cursor-not-allowed disabled:opacity-50"
            @click="restoreDefault(editor)"
          >
            恢复默认示例
          </button>
        </div>

        <FeedbackBanner
          v-if="editor.result"
          :message="editor.result"
          class="mt-2"
          @dismiss="editor.result = null"
        />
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
