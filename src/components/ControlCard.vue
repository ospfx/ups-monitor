<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { useUPSStore } from '@/stores/ups'
import { capacityApi, upsApi } from '@/api/ups'
import type { CapacityRecord, CapacityState, UPSCommand } from '@/types/ups'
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

/* 电池容量评估（手动记录，不触发任何放电命令） */
const capacity = ref<CapacityState>({ active: null, history: [] })
const capacityLoading = ref(false)
const capacityBusy = ref(false)
const capacityMessage = ref<FeedbackMessage | null>(null)
const capacityForm = ref({ load_w: 0, nominal_ah: 0, nominal_wh: 0, efficiency: 90 })
const nowTick = ref(Date.now())
let capacityTimer: number | null = null

const queryUpsName = new URLSearchParams(window.location.search).get('ups') || 'ups'
const upsName = computed(() => upsStore.status?.name || queryUpsName)

const beeperState = computed(() => beeperStateOf(upsStore.status))
const beeper = computed(() => beeperMeta(beeperState.value))
const batteryTestState = computed(() => batteryTestStateOf(upsStore.status))
const batteryTest = computed(() => batteryTestMeta(batteryTestState.value))
const testInProgress = computed(() => batteryTestState.value === 'in_progress')
const alarm = computed(() => (upsStore.status?.alarm ?? '').trim())
/** 驱动未提供 ups.test.result：测试结果无法回读 */
const testReportingUnsupported = computed(() => upsStore.status?.test?.supported === false)

const capacityActive = computed(() => capacity.value.active)
const capacityHistory = computed(() => capacity.value.history)
const capacityElapsed = computed(() => {
  const active = capacityActive.value
  if (!active) return 0
  return Math.max(0, Math.floor(nowTick.value / 1000) - active.start_ts)
})
const capacityElapsedText = computed(() => formatDuration(capacityElapsed.value))
const capacityCurrentVoltage = computed(() => upsStore.status?.battery.voltage ?? 0)
const capacityCurrentCharge = computed(() => upsStore.status?.battery.charge ?? 0)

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
  await Promise.all([ loadCommands(), loadCapacity() ])
})

onUnmounted(() => {
  if (capacityTimer !== null) {
    window.clearInterval(capacityTimer)
    capacityTimer = null
  }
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
  // 驱动未提供 ups.test.result：命令发送后无法回读测试结果
  const testReportingUnsupported = after?.testSupported === false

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
    if (testReportingUnsupported && after.test !== 'in_progress') {
      return {
        type: 'info',
        title: `${label}命令已发送（无法确认结果）`,
        lines: [
          '命令已发送，但该 UPS 不支持上报测试结果，无法确认是否完成；可用「停止测试」终止',
          ...(backend ? [backend] : []),
          ...otherChanges
        ]
      }
    }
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
    if (testReportingUnsupported) {
      return {
        type: 'info',
        title: '停止命令已发送（无法确认结果）',
        lines: [
          '该 UPS 不支持上报测试结果，无法确认测试是否已停止；若仍在放电，请稍后再点一次「停止测试」。',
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

/* ------------------------------------------------------------------ */
/* 电池容量评估（手动）                                                  */
/* ------------------------------------------------------------------ */

function formatNumber(value: number, digits = 2): string {
  if (!Number.isFinite(value)) return '—'
  return value.toFixed(digits)
}

function formatDuration(seconds: number): string {
  const total = Math.max(0, Math.round(seconds))
  const hours = Math.floor(total / 3600)
  const minutes = Math.floor((total % 3600) / 60)
  const rest = total % 60
  if (hours > 0) return `${hours} 小时 ${minutes} 分`
  if (minutes > 0) return `${minutes} 分 ${rest} 秒`
  return `${rest} 秒`
}

function formatDateTime(epochSeconds: number): string {
  if (!Number.isFinite(epochSeconds) || epochSeconds <= 0) return '—'
  return new Date(epochSeconds * 1000).toLocaleString('zh-CN', { hour12: false })
}

function formatPercent(value: number): string {
  if (!Number.isFinite(value) || value <= 0) return '—'
  return `${value.toFixed(1)}%`
}

function syncCapacityTimer(): void {
  if (capacityActive.value && capacityTimer === null) {
    capacityTimer = window.setInterval(() => {
      nowTick.value = Date.now()
    }, 1000)
    return
  }
  if (!capacityActive.value && capacityTimer !== null) {
    window.clearInterval(capacityTimer)
    capacityTimer = null
  }
}

async function loadCapacity(): Promise<void> {
  if (capacityLoading.value) return
  capacityLoading.value = true
  try {
    capacity.value = await capacityApi.getState()
    nowTick.value = Date.now()
    syncCapacityTimer()
  } catch (error) {
    capacityMessage.value = {
      type: 'error',
      title: '无法读取容量记录',
      lines: [error instanceof Error ? error.message : '未知错误，请稍后重试。']
    }
  } finally {
    capacityLoading.value = false
  }
}

async function startCapacity(): Promise<void> {
  if (capacityBusy.value || capacityActive.value) return

  const load = Number(capacityForm.value.load_w)
  if (!Number.isFinite(load) || load < 1 || load > 10000) {
    capacityMessage.value = {
      type: 'warning',
      title: '负载功率无效',
      lines: ['请填写 1-10000 W 之间的实际负载功率（估算值取决于该数值）。']
    }
    return
  }

  const efficiency = Number(capacityForm.value.efficiency)
  if (!Number.isFinite(efficiency) || efficiency < 50 || efficiency > 100) {
    capacityMessage.value = {
      type: 'warning',
      title: '逆变效率无效',
      lines: ['请填写 50-100 % 之间的逆变效率，通常取 85-90。']
    }
    return
  }

  const confirmed = await askConfirm({
    title: '开始记录电池容量评估？',
    message: '开始记录只读取 UPS 当前电压与电量并开始计时，不会发送任何放电命令。',
    details: [
      '请先手动让 UPS 进入放电状态（深度电池测试或断市电放电）',
      `按负载 ${load} W、逆变效率 ${efficiency}% 估算电池能量`,
      '放电期间请人工看护，电量过低时请立即手动停止测试'
    ],
    confirmText: '开始记录'
  })
  if (!confirmed) return

  capacityBusy.value = true
  capacityMessage.value = { type: 'info', title: '正在开始记录…', lines: ['正在读取 UPS 电压与电量。'] }
  try {
    const result = await capacityApi.start(
      {
        load_w: load,
        nominal_ah: Number(capacityForm.value.nominal_ah) || 0,
        nominal_wh: Number(capacityForm.value.nominal_wh) || 0,
        efficiency
      },
      upsName.value
    )
    if (!result.success) {
      capacityMessage.value = {
        type: 'error',
        title: '开始记录失败',
        lines: [result.error ?? '请确认 UPS 状态正常后重试。']
      }
      return
    }
    await loadCapacity()
    capacityMessage.value = {
      type: 'success',
      title: '已开始记录',
      lines: [
        '放电结束后点击「结束记录」，即可得到本次估算容量。',
        '记录不会自动启停放电，安全性由你手动控制。'
      ]
    }
  } catch (error) {
    capacityMessage.value = {
      type: 'error',
      title: '开始记录失败',
      lines: [error instanceof Error ? error.message : '未知错误，请稍后重试。']
    }
  } finally {
    capacityBusy.value = false
  }
}

async function stopCapacity(): Promise<void> {
  if (capacityBusy.value || !capacityActive.value) return

  const confirmed = await askConfirm({
    title: '结束记录并计算容量？',
    message: '将读取当前电压与电量，生成一条容量评估记录。',
    details: [
      '计算假设负载恒定、逆变效率为估算值',
      `本次已记录 ${capacityElapsedText.value}`,
      '记录会保留在历史列表（最多 20 条）'
    ],
    confirmText: '结束记录'
  })
  if (!confirmed) return

  capacityBusy.value = true
  capacityMessage.value = { type: 'info', title: '正在结束记录…', lines: ['正在读取 UPS 电压与电量。'] }
  try {
    const result = await capacityApi.stop()
    if (!result.success) {
      capacityMessage.value = {
        type: 'error',
        title: '结束记录失败',
        lines: [result.error ?? '请确认 UPS 状态正常后重试。']
      }
      return
    }
    await loadCapacity()
    const record = result.record
    capacityMessage.value = record
      ? {
          type: 'success',
          title: '容量评估已完成',
          lines: [
            `放电时长：${formatDuration(record.duration_s)}`,
            `输出能量：${formatNumber(record.output_wh)} Wh（估算电池能量 ${formatNumber(record.battery_wh)} Wh）`,
            `平均电压：${formatNumber(record.avg_voltage, 2)} V`,
            `估算容量：${formatNumber(record.capacity_ah, 2)} Ah`,
            `对标称容量：${formatPercent(record.percent_ah || record.percent_wh)}`,
            '结果基于恒定负载与效率假设，仅用于横向对比，不是 UPS 原生容量。'
          ]
        }
      : { type: 'success', title: '容量评估已完成', lines: ['请在下方历史记录中查看结果。'] }
  } catch (error) {
    capacityMessage.value = {
      type: 'error',
      title: '结束记录失败',
      lines: [error instanceof Error ? error.message : '未知错误，请稍后重试。']
    }
  } finally {
    capacityBusy.value = false
  }
}

async function clearCapacityHistory(): Promise<void> {
  if (capacityBusy.value || capacityHistory.value.length === 0) return
  const confirmed = await askConfirm({
    title: '清空容量评估历史？',
    message: `将删除 ${capacityHistory.value.length} 条历史记录，此操作不可撤销。`,
    details: ['正在进行的记录不会被删除'],
    confirmText: '清空历史',
    danger: true
  })
  if (!confirmed) return

  capacityBusy.value = true
  try {
    const result = await capacityApi.clear()
    if (!result.success) {
      capacityMessage.value = {
        type: 'error',
        title: '清空历史失败',
        lines: [result.error ?? '请稍后重试。']
      }
      return
    }
    await loadCapacity()
    capacityMessage.value = { type: 'success', title: '历史记录已清空', lines: [] }
  } catch (error) {
    capacityMessage.value = {
      type: 'error',
      title: '清空历史失败',
      lines: [error instanceof Error ? error.message : '未知错误，请稍后重试。']
    }
  } finally {
    capacityBusy.value = false
  }
}

function capacityRecordLine(record: CapacityRecord): string {
  const percent = formatPercent(record.percent_ah || record.percent_wh)
  return `${formatDateTime(record.start_ts)} · ${formatDuration(record.duration_s)} · ${formatNumber(record.battery_wh)} Wh · ${formatNumber(record.capacity_ah, 2)} Ah${percent === '—' ? '' : ` · ${percent}`}`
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
      <p v-if="testReportingUnsupported" class="mt-2 text-[11px] text-gray-500">
        该 UPS 驱动未提供测试结果回读（ups.test.result），测试期间状态可能一直显示“市电正常”，
        无法自动判断通过/失败；可用「停止电池测试」确保测试结束。
      </p>
      <p class="mt-2 text-[11px] text-gray-500">
        完整测试会放电，请确认电池健康且所连设备可承受短时断电风险；测试进行中可随时停止。
      </p>
      <p class="mt-1 text-[11px] text-gray-500">
        深度放电（test.battery.start.deep）仅用于手动维护，建议每年 1-2 次且全程有人看护，系统不会自动执行。
      </p>
    </section>

    <!-- 电池容量评估（手动，仅记录数据） -->
    <section class="mt-3 rounded-lg border border-dark-border bg-gray-800/30 p-3">
      <div class="mb-2 flex flex-wrap items-center justify-between gap-2">
        <div class="flex items-center gap-2">
          <span aria-hidden="true">📊</span>
          <h4 class="text-sm font-medium text-gray-200">电池容量评估（手动）</h4>
        </div>
        <span
          v-if="capacityActive"
          class="inline-flex items-center gap-1 rounded-full border border-cyan-500/40 bg-cyan-500/10 px-2 py-0.5 text-[11px] text-accent-cyan"
        >
          <span class="h-1.5 w-1.5 rounded-full bg-accent-cyan animate-pulse"></span>
          记录中 {{ capacityElapsedText }}
        </span>
        <button
          v-else
          type="button"
          :disabled="capacityLoading"
          class="text-[11px] text-accent-cyan transition-colors hover:text-cyan-300 disabled:cursor-not-allowed disabled:opacity-50"
          @click="loadCapacity"
        >
          {{ capacityLoading ? '读取中…' : '刷新记录' }}
        </button>
      </div>

      <p class="text-[11px] leading-relaxed text-gray-500">
        先用「更多命令」里的深度电池测试（test.battery.start.deep）手动放电，或直接断开市电放电；放电开始后点「开始记录」，
        结束放电前点「结束记录」。结果是按负载与逆变效率估算的容量，不是 UPS 原生容量；本功能不会自动开始或停止放电。
      </p>

      <div v-if="!capacityActive" class="mt-2 grid grid-cols-2 gap-2 md:grid-cols-4">
        <label class="block">
          <span class="mb-1 block text-[11px] text-gray-400">负载功率（W）*</span>
          <input
            v-model.number="capacityForm.load_w"
            type="number"
            min="1"
            max="10000"
            placeholder="例如 300"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white focus:border-accent-cyan focus:outline-none"
          />
        </label>
        <label class="block">
          <span class="mb-1 block text-[11px] text-gray-400">标称容量（Ah）</span>
          <input
            v-model.number="capacityForm.nominal_ah"
            type="number"
            min="0"
            step="0.1"
            placeholder="可选"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white focus:border-accent-cyan focus:outline-none"
          />
        </label>
        <label class="block">
          <span class="mb-1 block text-[11px] text-gray-400">标称能量（Wh）</span>
          <input
            v-model.number="capacityForm.nominal_wh"
            type="number"
            min="0"
            step="1"
            placeholder="可选"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white focus:border-accent-cyan focus:outline-none"
          />
        </label>
        <label class="block">
          <span class="mb-1 block text-[11px] text-gray-400">逆变效率（%）</span>
          <input
            v-model.number="capacityForm.efficiency"
            type="number"
            min="50"
            max="100"
            class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white focus:border-accent-cyan focus:outline-none"
          />
        </label>
      </div>

      <div v-else class="mt-2 grid grid-cols-2 gap-2 text-[11px] md:grid-cols-4">
        <div class="rounded border border-dark-border bg-dark-surface px-2 py-1.5">
          <div class="text-gray-500">开始时间</div>
          <div class="text-gray-200">{{ formatDateTime(capacityActive.start_ts) }}</div>
        </div>
        <div class="rounded border border-dark-border bg-dark-surface px-2 py-1.5">
          <div class="text-gray-500">起始电压 / 电量</div>
          <div class="text-gray-200">
            {{ formatNumber(capacityActive.start_voltage, 2) }} V / {{ formatNumber(capacityActive.start_charge, 0) }}%
          </div>
        </div>
        <div class="rounded border border-dark-border bg-dark-surface px-2 py-1.5">
          <div class="text-gray-500">当前电压 / 电量</div>
          <div class="text-gray-200">
            {{ formatNumber(capacityCurrentVoltage, 2) }} V / {{ formatNumber(capacityCurrentCharge, 0) }}%
          </div>
        </div>
        <div class="rounded border border-dark-border bg-dark-surface px-2 py-1.5">
          <div class="text-gray-500">估算参数</div>
          <div class="text-gray-200">
            {{ formatNumber(capacityActive.load_w, 0) }} W · 效率 {{ formatNumber(capacityActive.efficiency, 0) }}%
          </div>
        </div>
      </div>

      <div class="mt-2 flex flex-wrap items-center gap-2">
        <button
          v-if="!capacityActive"
          type="button"
          :disabled="capacityBusy"
          class="inline-flex items-center gap-1.5 rounded-lg border border-accent-cyan/50 bg-cyan-500/10 px-3 py-1.5 text-xs text-accent-cyan transition-colors hover:bg-cyan-500/20 disabled:cursor-not-allowed disabled:opacity-50"
          @click="startCapacity"
        >
          <span v-if="capacityBusy" class="spinner"></span>
          开始记录
        </button>
        <button
          v-else
          type="button"
          :disabled="capacityBusy"
          class="inline-flex items-center gap-1.5 rounded-lg border border-orange-500/60 bg-orange-500/10 px-3 py-1.5 text-xs text-orange-300 transition-colors hover:bg-orange-500/20 disabled:cursor-not-allowed disabled:opacity-50"
          @click="stopCapacity"
        >
          <span v-if="capacityBusy" class="spinner"></span>
          结束记录并计算
        </button>
        <span class="text-[11px] text-gray-500">只记录数据，不发送放电/停止命令。</span>
      </div>

      <FeedbackBanner
        v-if="capacityMessage"
        :message="capacityMessage"
        class="mt-2"
        @dismiss="capacityMessage = null"
      />

      <div v-if="capacityHistory.length > 0" class="mt-3 rounded-lg border border-dark-border bg-dark-surface/60 p-2">
        <div class="mb-1.5 flex items-center justify-between gap-2">
          <span class="text-[11px] text-gray-400">历史记录（{{ capacityHistory.length }}，最多 20 条）</span>
          <button
            type="button"
            :disabled="capacityBusy"
            class="text-[11px] text-gray-500 transition-colors hover:text-red-400 disabled:cursor-not-allowed disabled:opacity-50"
            @click="clearCapacityHistory"
          >
            清空历史
          </button>
        </div>
        <div class="space-y-1">
          <div
            v-for="record in capacityHistory"
            :key="record.start_ts"
            class="rounded bg-gray-800/60 px-2 py-1 text-[11px] text-gray-300"
          >
            {{ capacityRecordLine(record) }}
          </div>
        </div>
        <p class="mt-1 text-[10px] text-gray-500">
          Wh / Ah 为按恒定负载与逆变效率估算的电池能量与容量；百分比只在填写标称值后显示。
        </p>
      </div>
      <p v-else-if="!capacityLoading" class="mt-2 text-[11px] text-gray-500">暂无容量评估记录。</p>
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
