<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useUPSStore } from '@/stores/ups'
import { upsApi } from '@/api/ups'
import type { UPSCommand } from '@/types/ups'
import type { FeedbackMessage } from '@/types/ui'
import ConfirmDialog from '@/components/ConfirmDialog.vue'
import FeedbackBanner from '@/components/FeedbackBanner.vue'
import { useConfirm, type ConfirmDialogOptions } from '@/composables/useConfirm'
import {
  batteryTestMeta,
  batteryTestStateOf,
  beeperMeta,
  beeperStateOf,
  beeperToggleHint,
  describeStatusChanges,
  friendlyCommandError,
  groupCommands,
  readableBackendMessage,
  takeSnapshot,
  type CommandView,
  type ControlSnapshot
} from '@/utils/upsState'

const BEEPER_COMMAND = 'beeper.toggle'
const QUICK_TEST_COMMAND = 'test.battery.start.quick'
const FULL_TEST_COMMAND = 'test.battery.start'
const STOP_TEST_COMMAND = 'test.battery.stop'
const COMMON_COMMANDS = [BEEPER_COMMAND, QUICK_TEST_COMMAND, FULL_TEST_COMMAND, STOP_TEST_COMMAND]
/** 命令执行后轮询 UPS 状态的参数（部分 UPS 更新状态较慢） */
const REFRESH_TIMEOUT_MS = 4000
const REFRESH_INTERVAL_MS = 400

const upsStore = useUPSStore()
const { state: confirmState, confirm: askConfirm, settle: settleConfirm } = useConfirm()

const commands = ref<UPSCommand[]>([])
const loadingCommands = ref(false)
const refreshing = ref(false)
const commandsError = ref('')
const executing = ref<string | null>(null)
const message = ref<FeedbackMessage | null>(null)

const queryUpsName = new URLSearchParams(window.location.search).get('ups') || 'ups'
const upsName = computed(() => upsStore.status?.name || queryUpsName)

const beeperState = computed(() => beeperStateOf(upsStore.status))
const beeper = computed(() => beeperMeta(beeperState.value))
const batteryTestState = computed(() => batteryTestStateOf(upsStore.status))
const batteryTest = computed(() => batteryTestMeta(batteryTestState.value))
const testInProgress = computed(() => batteryTestState.value === 'in_progress')
const alarm = computed(() => (upsStore.status?.alarm ?? '').trim())

const busy = computed(() => executing.value !== null)
const commandNames = computed(() => new Set(commands.value.map((command) => command.name)))
const commandsReady = computed(
  () => !loadingCommands.value && !commandsError.value && commands.value.length > 0
)
const extraGroups = computed(() => groupCommands(commands.value, COMMON_COMMANDS))
const extraCount = computed(() => extraGroups.value.reduce((total, group) => total + group.commands.length, 0))

const canToggleBeeper = computed(
  () => commandsReady.value && commandNames.value.has(BEEPER_COMMAND) && !busy.value
)
const quickTestAvailable = computed(() => commandNames.value.has(QUICK_TEST_COMMAND))
const fullTestAvailable = computed(() => commandNames.value.has(FULL_TEST_COMMAND))
const stopTestAvailable = computed(() => commandNames.value.has(STOP_TEST_COMMAND))

const quickTestDisabled = computed(
  () => busy.value || !commandsReady.value || !quickTestAvailable.value || testInProgress.value
)
const fullTestDisabled = computed(
  () => busy.value || !commandsReady.value || !fullTestAvailable.value || testInProgress.value
)
const stopTestDisabled = computed(
  () => busy.value || !commandsReady.value || !stopTestAvailable.value
)

const unsupportedTestCommands = computed(() => {
  const missing: string[] = []
  if (!quickTestAvailable.value) missing.push('快速测试')
  if (!fullTestAvailable.value) missing.push('完整测试')
  if (!stopTestAvailable.value) missing.push('停止测试')
  return missing
})

const beeperActionHint = computed(() => {
  if (!commandsReady.value) {
    if (loadingCommands.value) return '正在加载命令列表…'
    if (commandsError.value) return '命令列表不可用，暂时无法切换'
    return '当前 UPS 未提供即时命令'
  }
  if (!commandNames.value.has(BEEPER_COMMAND)) {
    return '当前 UPS 未提供 beeper.toggle 命令'
  }
  return `当前：${beeper.value.label} · ${beeperToggleHint(beeperState.value)}`
})

const refreshDisabled = computed(() => refreshing.value || busy.value)

onMounted(async () => {
  await loadCommands()
})

async function loadCommands() {
  if (loadingCommands.value) return
  loadingCommands.value = true
  commandsError.value = ''
  try {
    commands.value = await upsApi.getCommands(upsName.value)
  } catch (error) {
    commands.value = []
    commandsError.value = error instanceof Error ? error.message : '获取命令列表失败'
  } finally {
    loadingCommands.value = false
  }
}

async function refreshAll() {
  if (refreshDisabled.value) return
  refreshing.value = true
  message.value = null
  try {
    await Promise.all([loadCommands(), upsStore.fetchStatus(upsName.value)])
    if (commandsError.value) {
      message.value = {
        type: 'warning',
        title: 'UPS 状态已刷新，但命令列表获取失败',
        lines: [commandsError.value]
      }
    } else if (upsStore.error) {
      message.value = {
        type: 'warning',
        title: '命令列表已刷新，但 UPS 状态获取失败',
        lines: [upsStore.error]
      }
    } else {
      message.value = {
        type: 'success',
        title: '已刷新 UPS 状态与命令列表',
        lines: [`蜂鸣器：${beeper.value.label}`, `电池测试：${batteryTest.value.label}`]
      }
    }
  } finally {
    refreshing.value = false
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => window.setTimeout(resolve, ms))
}

/** 命令执行后轮询状态，直到检测到变化或超时（部分 UPS 状态更新有延迟） */
async function refreshStatusAfterCommand(
  commandName: string,
  before: ControlSnapshot | null
): Promise<void> {
  const stateCommands = [BEEPER_COMMAND, QUICK_TEST_COMMAND, FULL_TEST_COMMAND, STOP_TEST_COMMAND]
  if (!stateCommands.includes(commandName)) {
    await sleep(800)
    await upsStore.fetchStatus(upsName.value)
    return
  }
  const deadline = Date.now() + REFRESH_TIMEOUT_MS
  for (;;) {
    await sleep(REFRESH_INTERVAL_MS)
    await upsStore.fetchStatus(upsName.value)
    const current = takeSnapshot(upsStore.status)
    if (before && describeStatusChanges(before, current).length > 0) return
    if (Date.now() >= deadline) return
  }
}

function changesExcept(changes: string[], prefix: string): string[] {
  return changes.filter((line) => !line.startsWith(prefix))
}

function buildCommandFeedback(
  commandName: string,
  label: string,
  before: ControlSnapshot | null,
  after: ControlSnapshot | null,
  resultMessage?: string,
  refreshError?: string | null
): FeedbackMessage {
  const changes = describeStatusChanges(before, after)
  const backend = readableBackendMessage(resultMessage)

  if (commandName === BEEPER_COMMAND) {
    if (!after) {
      return {
        type: 'info',
        title: `已执行${label}命令`,
        lines: ['无法读取 UPS 最新状态，请稍后点击“刷新状态”确认。']
      }
    }
    const meta = beeperMeta(after.beeper)
    if (after.beeper === 'unknown') {
      return {
        type: 'info',
        title: `已执行${label}命令`,
        lines: [
          '无法读取蜂鸣器当前状态，可能该 UPS 未上报 ups.beeper.status。',
          ...(backend ? [backend] : []),
          ...changesExcept(changes, '蜂鸣器：')
        ]
      }
    }

    const beforeKnown = before !== null && before.beeper !== 'unknown'
    const verifiedChange = beforeKnown && before.beeper !== after.beeper
    const lines = [`当前蜂鸣器：${meta.label}（${meta.desc}）`]
    if (beforeKnown && !verifiedChange) {
      lines.push('状态与执行前一致，可能该 UPS 不支持切换，或需要稍后再刷新。')
    }
    if (backend) lines.push(backend)
    lines.push(...changesExcept(changes, '蜂鸣器：'))

    if (verifiedChange) {
      return { type: 'success', title: `蜂鸣器已切换为：${meta.label}`, lines }
    }
    if (beforeKnown) {
      return { type: 'warning', title: `已执行切换蜂鸣器，当前仍为：${meta.label}`, lines }
    }
    return { type: 'success', title: `已执行切换蜂鸣器，当前：${meta.label}`, lines }
  }

  if (commandName === QUICK_TEST_COMMAND || commandName === FULL_TEST_COMMAND) {
    if (!after) {
      return {
        type: 'info',
        title: `${label}命令已发送`,
        lines: ['无法读取电池测试状态，请稍后刷新确认。']
      }
    }
    const meta = batteryTestMeta(after.test)
    const otherChanges = changesExcept(changes, '电池测试：')
    switch (after.test) {
      case 'in_progress':
        return {
          type: 'success',
          title: `${label}已启动，正在测试中`,
          lines: [
            `电池测试状态：${meta.label}`,
            '测试期间请保持 UPS 供电稳定，完成后可在卡片顶部查看结果。',
            ...otherChanges
          ]
        }
      case 'passed':
        return {
          type: 'success',
          title: `${label}已完成：通过`,
          lines: [`电池测试状态：${meta.label}`, '电池自检通过，无需处理。', ...otherChanges]
        }
      case 'failed':
        return {
          type: 'error',
          title: `${label}已完成：失败`,
          lines: [
            `电池测试状态：${meta.label}`,
            '测试未通过，请检查电池健康状况或联系设备维护。',
            ...otherChanges
          ]
        }
      case 'not_tested':
        return {
          type: 'warning',
          title: `${label}命令已发送，但未检测到测试进行中`,
          lines: [
            '部分 UPS 需要数十秒才进入测试状态，请稍后点击“刷新状态”确认。',
            ...(backend ? [backend] : []),
            ...otherChanges
          ]
        }
      default:
        return {
          type: 'info',
          title: `${label}命令已执行`,
          lines: [
            '无法读取电池测试状态，请稍后刷新确认。',
            ...(backend ? [backend] : []),
            ...otherChanges
          ]
        }
    }
  }

  if (commandName === STOP_TEST_COMMAND) {
    if (!after) {
      return { type: 'info', title: '停止命令已发送', lines: ['无法读取电池测试状态，请稍后刷新确认。'] }
    }
    const meta = batteryTestMeta(after.test)
    const otherChanges = changesExcept(changes, '电池测试：')
    if (after.test === 'in_progress') {
      return {
        type: 'warning',
        title: '停止命令已发送，但测试仍在进行中',
        lines: [
          '请稍后刷新确认；部分 UPS 需要等待当前测试步骤结束后才能停止。',
          ...(backend ? [backend] : []),
          ...otherChanges
        ]
      }
    }
    return {
      type: 'success',
      title: '电池测试已停止',
      lines: [`电池测试状态：${meta.label}`, ...(backend ? [backend] : []), ...otherChanges]
    }
  }

  const lines: string[] = []
  if (backend) lines.push(backend)
  if (changes.length > 0) lines.push(...changes)
  else if (refreshError) lines.push('执行后无法读取 UPS 状态，请稍后点击“刷新状态”确认结果。')
  else lines.push('UPS 状态无明显变化。')
  return { type: 'success', title: `命令“${label}”已执行`, lines }
}

async function executeCommand(
  commandName: string,
  label: string,
  confirmOptions?: ConfirmDialogOptions
): Promise<void> {
  if (busy.value) return
  if (confirmOptions && !(await askConfirm(confirmOptions))) return

  const before = takeSnapshot(upsStore.status)
  executing.value = commandName
  message.value = {
    type: 'info',
    title: `${label}：正在执行…`,
    lines: ['命令已发送，正在等待 UPS 返回结果。']
  }

  try {
    const result = await upsApi.runCommand(upsName.value, commandName)
    if (!result.success) {
      const friendly = friendlyCommandError(result.error)
      const lines = [friendly]
      if (result.error && friendly !== result.error.trim()) {
        lines.push(`原始信息：${result.error.trim()}`)
      }
      message.value = { type: 'error', title: `${label}失败`, lines }
      return
    }

    message.value = {
      type: 'info',
      title: `${label}：已发送，正在刷新状态…`,
      lines: ['正在读取 UPS 最新状态（部分设备更新较慢，最多约 4 秒）…']
    }
    await refreshStatusAfterCommand(commandName, before)
    const after = takeSnapshot(upsStore.status)
    const refreshError = upsStore.error
    const feedback = buildCommandFeedback(
      commandName,
      label,
      before,
      after,
      result.message,
      refreshError
    )
    if (refreshError) {
      feedback.lines = [
        ...(feedback.lines ?? []),
        `执行后无法刷新 UPS 状态：${refreshError}`
      ]
      if (feedback.type === 'success') feedback.type = 'warning'
    }
    message.value = feedback
  } catch (error) {
    message.value = {
      type: 'error',
      title: `${label}失败`,
      lines: [error instanceof Error ? error.message : '执行命令时发生未知错误，请稍后重试。']
    }
  } finally {
    executing.value = null
  }
}

async function toggleBeeper(): Promise<void> {
  if (!canToggleBeeper.value) return
  await executeCommand(BEEPER_COMMAND, '切换蜂鸣器')
}

async function startQuickTest(): Promise<void> {
  if (quickTestDisabled.value) return
  await executeCommand(QUICK_TEST_COMMAND, '快速电池测试')
}

async function startFullTest(): Promise<void> {
  if (fullTestDisabled.value) return
  await executeCommand(FULL_TEST_COMMAND, '完整电池测试', {
    title: '开始完整电池测试？',
    message: '完整测试会让 UPS 切换到电池供电进行放电检查，测试期间若市电中断或电量不足，所连设备可能断电。',
    details: [
      '测试通常需要数分钟，期间 UPS 由电池供电',
      '卡片顶部会显示“测试中”，完成后显示通过或失败',
      '可随时点击“停止电池测试”终止测试'
    ],
    confirmText: '开始完整测试',
    danger: true
  })
}

async function stopTest(): Promise<void> {
  if (stopTestDisabled.value) return
  await executeCommand(STOP_TEST_COMMAND, '停止电池测试')
}

async function runExtraCommand(command: CommandView): Promise<void> {
  if (busy.value) return
  let confirmOptions: ConfirmDialogOptions | undefined
  if (command.danger) {
    const details = [`命令：${command.name}`]
    if (command.showRawDescription) details.push(`原始说明（未翻译）：${command.rawDescription}`)
    confirmOptions = {
      title: `执行危险命令：${command.title}`,
      message: command.dangerNote || '该命令可能中断 UPS 输出供电或影响所连设备。',
      details,
      confirmText: '仍要执行',
      danger: true
    }
  }
  await executeCommand(command.name, command.title, confirmOptions)
}
</script>

<template>
  <div class="card">
    <!-- 标题与刷新 -->
    <div class="mb-4 flex flex-wrap items-start justify-between gap-2">
      <div>
        <h3 class="text-lg font-medium text-white">UPS 控制</h3>
        <p class="mt-0.5 text-xs text-gray-500">管理蜂鸣器、执行电池测试或发送 UPS 命令</p>
      </div>
      <button
        type="button"
        :disabled="refreshDisabled"
        class="inline-flex items-center gap-1.5 rounded-lg border border-dark-border px-3 py-1.5 text-xs text-gray-300 transition-colors hover:border-gray-500 hover:text-white disabled:cursor-not-allowed disabled:opacity-50"
        @click="refreshAll"
      >
        <span v-if="refreshing" class="spinner"></span>
        {{ refreshing ? '刷新中…' : '刷新状态' }}
      </button>
    </div>

    <!-- 状态总览 -->
    <div class="mb-4 grid grid-cols-1 gap-3 sm:grid-cols-2">
      <div class="rounded-lg border border-dark-border bg-gray-800/40 px-3 py-2.5">
        <div class="flex items-start justify-between gap-2">
          <div class="flex items-center gap-2">
            <span class="text-xl" aria-hidden="true">{{ beeper.icon }}</span>
            <div>
              <div class="text-xs text-gray-400">蜂鸣器</div>
              <div :class="['text-base font-semibold', beeper.textClass]">{{ beeper.label }}</div>
            </div>
          </div>
          <span :class="['mt-1 h-2 w-2 shrink-0 rounded-full', beeper.dotClass]"></span>
        </div>
        <p class="mt-1 text-[11px] text-gray-500">{{ beeper.desc }}</p>
      </div>

      <div
        :class="[
          'rounded-lg border px-3 py-2.5',
          testInProgress ? 'border-cyan-500/50 bg-cyan-500/5' : 'border-dark-border bg-gray-800/40'
        ]"
      >
        <div class="flex items-start justify-between gap-2">
          <div class="flex items-center gap-2">
            <span class="text-xl" aria-hidden="true">{{ batteryTest.icon }}</span>
            <div>
              <div class="text-xs text-gray-400">电池测试</div>
              <div :class="['text-base font-semibold', batteryTest.textClass]">{{ batteryTest.label }}</div>
            </div>
          </div>
          <div class="flex shrink-0 flex-col items-end gap-1">
            <span :class="['h-2 w-2 rounded-full', batteryTest.dotClass]"></span>
            <span v-if="testInProgress" class="text-[10px] text-accent-cyan">进行中</span>
          </div>
        </div>
        <p class="mt-1 text-[11px] text-gray-500">{{ batteryTest.desc }}</p>
      </div>
    </div>

    <!-- UPS 告警 -->
    <div
      v-if="alarm"
      class="mb-4 flex items-start gap-2 rounded-lg border border-yellow-500/40 bg-yellow-500/10 p-3 text-sm text-yellow-300"
    >
      <span aria-hidden="true">⚠️</span>
      <div class="min-w-0">
        <div class="font-medium">UPS 告警</div>
        <div class="mt-0.5 break-words text-xs text-yellow-200/80">{{ alarm }}</div>
      </div>
    </div>

    <!-- 操作反馈 -->
    <FeedbackBanner v-if="message" :message="message" class="mb-4" @dismiss="message = null" />

    <!-- 蜂鸣器 -->
    <section class="rounded-lg border border-dark-border bg-gray-800/30 p-3">
      <div class="mb-2 flex flex-wrap items-center justify-between gap-2">
        <div class="flex items-center gap-2">
          <span aria-hidden="true">🔔</span>
          <h4 class="text-sm font-medium text-gray-200">蜂鸣器控制</h4>
        </div>
        <span
          :class="[
            'inline-flex items-center gap-1 rounded-full border px-2 py-0.5 text-[11px]',
            beeper.badgeClass
          ]"
        >
          <span :class="['h-1.5 w-1.5 rounded-full', beeper.dotClass]"></span>
          当前：{{ beeper.label }}
        </span>
      </div>

      <button
        type="button"
        :disabled="!canToggleBeeper"
        class="flex w-full items-center justify-between gap-3 rounded-lg border border-dark-border bg-dark-surface px-3 py-2.5 text-left transition-colors hover:border-cyan-500/60 hover:bg-gray-800 disabled:cursor-not-allowed disabled:opacity-50"
        @click="toggleBeeper"
      >
        <span class="min-w-0">
          <span class="block text-sm font-medium text-white">切换蜂鸣器</span>
          <span class="mt-0.5 block text-xs text-gray-400">{{ beeperActionHint }}</span>
        </span>
        <span class="flex shrink-0 items-center gap-2 text-xs text-accent-cyan">
          <span v-if="executing === BEEPER_COMMAND" class="spinner"></span>
          <template v-else>执行 →</template>
        </span>
      </button>
    </section>

    <!-- 电池测试 -->
    <section class="mt-3 rounded-lg border border-dark-border bg-gray-800/30 p-3">
      <div class="mb-2 flex flex-wrap items-center justify-between gap-2">
        <div class="flex items-center gap-2">
          <span aria-hidden="true">🧪</span>
          <h4 class="text-sm font-medium text-gray-200">电池测试</h4>
          <span
            :class="[
              'inline-flex items-center gap-1 rounded-full border px-2 py-0.5 text-[11px]',
              batteryTest.badgeClass
            ]"
          >
            <span :class="['h-1.5 w-1.5 rounded-full', batteryTest.dotClass]"></span>
            {{ batteryTest.label }}
          </span>
        </div>
        <span v-if="testInProgress" class="text-[11px] text-accent-cyan">
          测试进行中，开始类命令已禁用
        </span>
      </div>

      <div class="grid grid-cols-1 gap-2 md:grid-cols-3">
        <button
          type="button"
          :disabled="quickTestDisabled"
          class="rounded-lg border border-dark-border bg-dark-surface px-3 py-2.5 text-left transition-colors hover:border-cyan-500/60 hover:bg-gray-800 disabled:cursor-not-allowed disabled:opacity-50"
          @click="startQuickTest"
        >
          <span class="flex items-center gap-2 text-sm font-medium text-white">
            <span aria-hidden="true">⚡</span>快速测试
            <span v-if="executing === QUICK_TEST_COMMAND" class="spinner ml-auto"></span>
          </span>
          <span class="mt-1 block text-[11px] text-gray-400">
            短时检查电池是否正常，通常几秒完成，不影响供电
          </span>
        </button>

        <button
          type="button"
          :disabled="fullTestDisabled"
          class="rounded-lg border border-yellow-500/30 bg-dark-surface px-3 py-2.5 text-left transition-colors hover:border-yellow-500/60 hover:bg-gray-800 disabled:cursor-not-allowed disabled:opacity-50"
          @click="startFullTest"
        >
          <span class="flex items-center gap-2 text-sm font-medium text-white">
            <span aria-hidden="true">🔋</span>完整测试
            <span class="ml-auto rounded-full border border-yellow-500/50 bg-yellow-500/10 px-1.5 py-0.5 text-[10px] text-yellow-400">
              谨慎
            </span>
            <span v-if="executing === FULL_TEST_COMMAND" class="spinner"></span>
          </span>
          <span class="mt-1 block text-[11px] text-gray-400">
            放电测试电池容量，会短暂使用电池供电，可能影响所连设备
          </span>
        </button>

        <button
          type="button"
          :disabled="stopTestDisabled"
          :class="[
            'rounded-lg border px-3 py-2.5 text-left transition-colors disabled:cursor-not-allowed disabled:opacity-50',
            testInProgress
              ? 'border-accent-orange/70 bg-orange-500/10 hover:bg-orange-500/20'
              : 'border-dark-border bg-dark-surface hover:border-orange-500/50 hover:bg-gray-800'
          ]"
          @click="stopTest"
        >
          <span class="flex items-center gap-2 text-sm font-medium text-white">
            <span aria-hidden="true">⏹️</span>停止测试
            <span v-if="executing === STOP_TEST_COMMAND" class="spinner ml-auto"></span>
          </span>
          <span class="mt-1 block text-[11px] text-gray-400">
            立即终止正在进行的电池测试，恢复市电供电
          </span>
        </button>
      </div>

      <p v-if="commandsReady && unsupportedTestCommands.length > 0" class="mt-2 text-[11px] text-yellow-400/80">
        当前 UPS 不支持：{{ unsupportedTestCommands.join('、') }}，对应按钮已禁用。
      </p>
      <p class="mt-2 text-[11px] text-gray-500">
        完整测试会放电，请确认电池健康且所连设备可承受短时断电风险；测试进行中可随时停止。
      </p>
    </section>

    <!-- 更多命令 -->
    <section v-if="extraGroups.length > 0" class="mt-3 rounded-lg border border-dark-border bg-gray-800/30">
      <details class="group">
        <summary
          class="flex cursor-pointer list-none items-center justify-between gap-2 px-3 py-2.5 text-sm text-gray-300 hover:text-white"
        >
          <span class="flex items-center gap-2">
            <span aria-hidden="true">⚙️</span>
            更多命令（{{ extraCount }}）
          </span>
          <span class="text-xs text-gray-500 transition-transform group-open:rotate-180">⌄</span>
        </summary>

        <div class="space-y-3 border-t border-dark-border p-3">
          <p class="text-[11px] text-gray-500">
            命令按用途分类；标有“危险”的命令会再次确认。执行后会刷新状态并显示变化。
          </p>
          <div v-for="group in extraGroups" :key="group.key">
            <div class="mb-2 flex items-center gap-2 text-xs font-medium text-gray-400">
              <span aria-hidden="true">{{ group.icon }}</span>
              <span>{{ group.title }}</span>
              <span class="rounded bg-gray-700/60 px-1.5 py-0.5 text-[10px] text-gray-400">
                {{ group.commands.length }}
              </span>
            </div>

            <div class="space-y-2">
              <div
                v-for="command in group.commands"
                :key="command.name"
                class="rounded-lg border border-dark-border bg-dark-surface p-2.5"
              >
                <div class="flex flex-wrap items-start justify-between gap-2">
                  <div class="min-w-0 flex-1">
                    <div class="flex flex-wrap items-center gap-1.5">
                      <span class="text-sm font-medium text-gray-100">{{ command.title }}</span>
                      <code class="rounded bg-gray-800 px-1 py-0.5 text-[10px] text-gray-500">
                        {{ command.name }}
                      </code>
                      <span
                        :class="[
                          'rounded-full border px-1.5 py-0.5 text-[10px]',
                          command.riskClass
                        ]"
                      >
                        {{ command.riskLabel }}
                      </span>
                    </div>
                    <p class="mt-1 text-xs leading-relaxed text-gray-400">{{ command.description }}</p>
                    <p v-if="command.showRawDescription" class="mt-0.5 text-[11px] text-gray-500">
                      原始说明（未翻译）：{{ command.rawDescription }}
                    </p>
                  </div>

                  <button
                    type="button"
                    :disabled="busy"
                    :class="[
                      'shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-colors disabled:cursor-not-allowed disabled:opacity-50',
                      command.danger
                        ? 'border-red-500/60 bg-red-500/10 text-red-400 hover:bg-red-500/20'
                        : 'border-dark-border bg-gray-800 text-gray-300 hover:border-cyan-500/60 hover:text-white'
                    ]"
                    @click="runExtraCommand(command)"
                  >
                    <span v-if="executing === command.name" class="spinner"></span>
                    <template v-else>{{ command.danger ? '危险执行' : '执行' }}</template>
                  </button>
                </div>
              </div>
            </div>
          </div>
        </div>
      </details>
    </section>

    <!-- 命令列表状态 -->
    <div
      v-if="loadingCommands"
      class="mt-3 flex items-center gap-2 rounded-lg border border-dark-border bg-gray-800/30 p-3 text-xs text-gray-400"
    >
      <span class="spinner"></span>
      正在加载 UPS 命令列表…
    </div>
    <div
      v-else-if="commandsError"
      class="mt-3 rounded-lg border border-red-500/40 bg-red-500/10 p-3 text-xs text-red-300"
    >
      <div class="font-medium">无法获取命令列表</div>
      <div class="mt-0.5 break-words text-red-200/80">{{ commandsError }}</div>
      <button
        type="button"
        class="mt-2 rounded border border-red-500/50 px-2 py-1 text-red-300 transition-colors hover:bg-red-500/10"
        @click="loadCommands"
      >
        重试
      </button>
    </div>
    <div
      v-else-if="commands.length === 0"
      class="mt-3 rounded-lg border border-dark-border bg-gray-800/30 p-3 text-xs text-gray-400"
    >
      当前 UPS 未提供即时命令。
    </div>

    <ConfirmDialog
      v-if="confirmState"
      :options="confirmState"
      @confirm="settleConfirm(true)"
      @cancel="settleConfirm(false)"
    />
  </div>
</template>
