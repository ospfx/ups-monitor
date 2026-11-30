<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useUPSStore } from '@/stores/ups'
import { configApi } from '@/api/ups'
import type { FeedbackMessage } from '@/types/ui'
import ConfirmDialog from '@/components/ConfirmDialog.vue'
import FeedbackBanner from '@/components/FeedbackBanner.vue'
import { useConfirm, type ConfirmDialogOptions } from '@/composables/useConfirm'

interface DriverConfig {
  name: string
  enabled: boolean
  driver: string
  port: string
  desc: string
  /** 加载时的 section 名，用于改名后清理旧的 UCI section */
  original_name?: string
}

interface UpsdConfig {
  enabled: boolean
  listen_address: string
  listen_port: number
}

interface UserConfig {
  name: string
  password: string
  actions: string
  instcmds: string
  upsmon: string
}

/** 周期性电池自检（浅测）配置，保存在 /etc/config/ups_monitor */
interface DischargeConfig {
  enabled: boolean
  interval_days: number
  run_hour: number
  max_minutes: number
  min_charge: number
  stop_charge: number
  command: string
  last_run: number
  last_result: string
  next_due: number
  dry_run: boolean
}

interface NutConfig {
  drivers: DriverConfig[]
  upsd: UpsdConfig
  users: UserConfig[]
  discharge: DischargeConfig
}

interface DetectedDevice {
  path: string
  name: string
  vendor_id: string
  product_id: string
  suggested_driver: string
}

interface DriverOption {
  name: string
  desc?: string
}

interface DriverInfo {
  label: string
  hint: string
}

const DRIVER_INFO: Record<string, DriverInfo> = {
  'usbhid-ups': {
    label: 'USB HID 驱动',
    hint: '大多数 USB 接口 UPS 通用，优先选择。'
  },
  'blazer_usb': {
    label: 'Megatec/Q1 协议 USB 驱动',
    hint: '用于部分国产或 Megatec 兼容的 USB UPS。'
  },
  'nutdrv_qx': {
    label: 'Q* 协议驱动（Megatec/Qx）',
    hint: '兼容性更广的 Megatec 协议驱动，可作为 usbhid-ups 的替代。'
  },
  'blazer_ser': {
    label: 'Megatec/Q1 协议串口驱动',
    hint: '使用串口（如 /dev/ttyUSB0）连接时选择。'
  },
  'apcsmart': {
    label: 'APC Smart 协议串口驱动',
    hint: '适用于 APC Smart 系列的串口 UPS。'
  },
  'bcmxcp_usb': {
    label: 'BCM/XCP 协议 USB 驱动',
    hint: '适用于部分 Eaton / Powerware USB UPS。'
  },
  'dummy-ups': {
    label: '虚拟测试驱动',
    hint: '仅用于调试和演示，不会连接真实 UPS。'
  }
}

const BACKEND_MESSAGES: Record<string, string> = {
  'Configuration saved and service restarted': '配置已保存，NUT 服务已重启。',
  'Invalid configuration data': '配置数据无效，请检查填写内容。',
  'No configuration data provided': '未收到配置数据，请刷新页面后重试。',
  'Failed to commit UCI configuration': '写入 UCI 配置失败，请查看系统日志。',
  'Failed to convert UCI configuration': '生成 NUT 配置文件失败，请检查驱动与用户配置。',
  'Failed to restart NUT service': 'NUT 服务重启失败，请查看系统日志。',
  'Invalid battery self-test configuration': '电池自检配置无效，请检查填写内容。',
  'Invalid battery self-test command': '电池自检方式无效，请重新选择。',
  'Failed to commit battery self-test configuration': '保存电池自检配置失败，请查看系统日志。',
  'Invalid interval_days value': '自检周期格式无效，请填写整数天数。',
  'Invalid interval_days range (1-3650)': '自检周期需在 1-3650 天之间。',
  'Invalid run_hour value': '执行时刻格式无效，请填写整数小时。',
  'Invalid run_hour range (0-23)': '执行时刻需在 0-23 时之间。',
  'Invalid max_minutes value': '最长监控时长格式无效。',
  'Invalid max_minutes range (1-120)': '最长监控时长需在 1-120 分钟之间。',
  'Invalid min_charge value': '最低启动电量格式无效。',
  'Invalid min_charge range (50-100)': '最低启动电量需在 50-100% 之间。',
  'Invalid stop_charge value': '停止电量格式无效。',
  'Invalid stop_charge range (20-100)': '停止电量需在 20-100% 之间。'
}

function defaultConfig(): NutConfig {
  return {
    drivers: [{ name: 'ups', enabled: true, driver: 'usbhid-ups', port: 'auto', desc: 'UPS Device' }],
    upsd: { enabled: true, listen_address: '127.0.0.1', listen_port: 3493 },
    users: [
      { name: 'admin', password: 'admin', actions: 'SET', instcmds: 'ALL', upsmon: '' },
      { name: 'monuser', password: 'monpass', actions: '', instcmds: '', upsmon: 'master' }
    ],
    discharge: {
      enabled: false,
      interval_days: 90,
      run_hour: 3,
      max_minutes: 5,
      min_charge: 80,
      stop_charge: 50,
      command: 'test.battery.start.quick',
      last_run: 0,
      last_result: '',
      next_due: 0,
      dry_run: false
    }
  }
}

const upsStore = useUPSStore()
const { state: confirmState, confirm: askConfirm, settle: settleConfirm } = useConfirm()

const loading = ref(false)
const saving = ref(false)
const detecting = ref(false)
const refreshingConnection = ref(false)
const applyingDevice = ref<string | null>(null)
const triggering = ref(false)
const advancedMode = ref(false)
const message = ref<FeedbackMessage | null>(null)
const config = ref<NutConfig>(defaultConfig())
const availableDrivers = ref<DriverOption[]>([])
const detectedDevices = ref<DetectedDevice[]>([])

const mainDriver = computed(() => (config.value.drivers.length > 0 ? config.value.drivers[0] : null))

const driverOptions = computed<DriverOption[]>(() => {
  const options = [...availableDrivers.value]
  const names = new Set(options.map((option) => option.name))
  for (const driver of config.value.drivers) {
    if (driver.driver && !names.has(driver.driver)) {
      names.add(driver.driver)
      options.push({ name: driver.driver })
    }
  }
  return options
})

const nutConnection = computed(() => {
  if (upsStore.loading && !upsStore.status) {
    return {
      label: '连接中…',
      detail: '正在获取 UPS 状态',
      textClass: 'text-yellow-400',
      dotClass: 'bg-yellow-400 animate-pulse',
      badgeClass: 'border-yellow-500/40 bg-yellow-500/10 text-yellow-400'
    }
  }
  if (upsStore.status) {
    const device = [upsStore.status.device.manufacturer, upsStore.status.device.model]
      .filter((part) => Boolean(part && part.trim()))
      .join(' ')
    return {
      label: '已连接',
      detail: `${upsStore.status.name}${device ? ` · ${device}` : ''}`,
      textClass: 'text-green-400',
      dotClass: 'bg-green-400',
      badgeClass: 'border-green-500/40 bg-green-500/10 text-green-400'
    }
  }
  if (upsStore.error) {
    return {
      label: '未连接',
      detail: upsStore.error,
      textClass: 'text-red-400',
      dotClass: 'bg-red-400',
      badgeClass: 'border-red-500/40 bg-red-500/10 text-red-400'
    }
  }
  return {
    label: '未知',
    detail: '尚未获取 UPS 状态，请检查 NUT 服务',
    textClass: 'text-gray-400',
    dotClass: 'bg-gray-500',
    badgeClass: 'border-gray-500/40 bg-gray-500/10 text-gray-400'
  }
})

/** 数字字段的稳健解析：0 是合法值，不能被 || 吞掉 */
function intOr(value: unknown, fallback: number): number {
  const parsed = Number(value)
  return Number.isFinite(parsed) ? parsed : fallback
}

const SELF_TEST_RESULT_LABELS: Record<string, string> = {
  completed: '已完成（测试自行结束，UPS 已回到市电）',
  stopped_timeout: '已完成（达到最长监控时长后自动停止）',
  stopped_low_battery: '已完成（UPS 上报低电量后自动停止）',
  stopped_stop_charge: '已完成（电量到达停止阈值后自动停止）',
  stopped_unreachable: '已停止（读取不到 UPS 状态，已发送停止命令）',
  failed_start: '失败：自检命令未被接受',
  failed_stop: '失败：停止命令未被接受，请检查 UPS',
  dry_run: '试运行（仅记录，未发送命令）'
}

function formatSelfTestTime(epochSeconds: number): string {
  if (!Number.isFinite(epochSeconds) || epochSeconds <= 0) return '尚未执行'
  return new Date(epochSeconds * 1000).toLocaleString('zh-CN', { hour12: false })
}

function selfTestResultLabel(raw?: string): string {
  const text = (raw ?? '').trim()
  if (!text) return '—'
  return SELF_TEST_RESULT_LABELS[text] ?? text
}

const nextSelfTestText = computed(() => {
  const discharge = config.value.discharge
  if (!discharge.enabled) return '未启用'
  if (discharge.next_due > 0) return `约 ${formatSelfTestTime(discharge.next_due)}`
  return '保存后开始计时'
})

onMounted(async () => {
  await loadConfig()
  await loadDrivers()
})

async function loadConfig() {
  loading.value = true
  try {
    const data = await configApi.getConfig()
    applyLoadedConfig(data)
  } catch (error) {
    message.value = { type: 'error', title: '加载配置失败', lines: [errorText(error)] }
  } finally {
    loading.value = false
  }
}

function applyLoadedConfig(data: any) {
  const drivers: DriverConfig[] = Array.isArray(data?.drivers)
    ? data.drivers.map((driver: any) => ({
        name: String(driver?.name ?? 'ups'),
        original_name: String(driver?.name ?? 'ups'),
        enabled: Boolean(driver?.enabled),
        driver: String(driver?.driver ?? 'usbhid-ups'),
        port: String(driver?.port ?? 'auto'),
        desc: String(driver?.desc ?? '')
      }))
    : []

  const rawUpsd = data?.upsd
  const upsd: UpsdConfig = {
    enabled: Boolean(rawUpsd?.enabled),
    listen_address: String(rawUpsd?.listen_address ?? '127.0.0.1'),
    listen_port: Number(rawUpsd?.listen_port) || 3493
  }

  const users: UserConfig[] = Array.isArray(data?.users)
    ? data.users.map((user: any) => ({
        name: String(user?.name ?? 'admin'),
        password: String(user?.password ?? ''),
        actions: String(user?.actions ?? ''),
        instcmds: String(user?.instcmds ?? ''),
        upsmon: String(user?.upsmon ?? '')
      }))
    : []

  const rawDischarge = data?.discharge
  const discharge: DischargeConfig = {
    enabled: Boolean(rawDischarge?.enabled),
    interval_days: intOr(rawDischarge?.interval_days, 90),
    run_hour: intOr(rawDischarge?.run_hour, 3),
    max_minutes: intOr(rawDischarge?.max_minutes, 5),
    min_charge: intOr(rawDischarge?.min_charge, 80),
    stop_charge: intOr(rawDischarge?.stop_charge, 50),
    command: String(rawDischarge?.command ?? 'test.battery.start.quick'),
    last_run: intOr(rawDischarge?.last_run, 0),
    last_result: String(rawDischarge?.last_result ?? ''),
    next_due: intOr(rawDischarge?.next_due, 0),
    dry_run: Boolean(rawDischarge?.dry_run)
  }

  config.value = {
    drivers: drivers.length > 0 ? drivers : defaultConfig().drivers,
    upsd,
    users,
    discharge
  }

  if (drivers.length === 0) {
    message.value = {
      type: 'warning',
      title: '未发现已配置的 UPS 驱动',
      lines: ['当前显示的是默认配置，请确认驱动与端口后保存。']
    }
  }
}

async function loadDrivers() {
  try {
    availableDrivers.value = await configApi.listDrivers()
  } catch (error) {
    console.error('Failed to load drivers:', error)
    message.value = {
      type: 'warning',
      title: '无法获取驱动列表',
      lines: ['将仅显示当前配置中的驱动，请检查后端服务。']
    }
  }
}

function driverLabel(name: string): string {
  const info = DRIVER_INFO[name]
  return info ? `${name} · ${info.label}` : name
}

function driverHint(name: string): string {
  return DRIVER_INFO[name]?.hint ?? '未知驱动：请确认驱动名称与 UPS 的通信协议匹配。'
}

function deviceDisplayName(device: DetectedDevice): string {
  return device.name?.trim() || '未识别设备'
}

function deviceVendorText(device: DetectedDevice): string {
  const ids = [device.vendor_id, device.product_id].filter((part) => Boolean(part && part.trim()))
  return ids.length > 0 ? `VID:PID ${ids.join(':')}` : '未知 VID/PID'
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : '未知错误，请稍后重试。'
}

function translateBackendMessage(raw?: string): string {
  const text = (raw ?? '').trim()
  if (!text) return ''
  return BACKEND_MESSAGES[text] ?? `后端返回：${text}`
}

async function refreshConnection() {
  if (refreshingConnection.value) return
  refreshingConnection.value = true
  try {
    await upsStore.fetchStatus(upsStore.status?.name || 'ups')
  } finally {
    refreshingConnection.value = false
  }
}

async function detectDevices() {
  if (detecting.value) return
  detecting.value = true
  message.value = { type: 'info', title: '正在扫描 USB 设备…', lines: ['此过程通常需要几秒钟。'] }
  try {
    const devices = (await configApi.detectDevices()) as DetectedDevice[]
    detectedDevices.value = devices
    if (devices.length === 0) {
      message.value = {
        type: 'warning',
        title: '未检测到 USB UPS 设备',
        lines: ['请确认 UPS 已通过 USB 连接并上电，然后重新检测。']
      }
    } else {
      message.value = {
        type: 'success',
        title: `检测到 ${devices.length} 个 USB 设备`,
        lines: devices.map((device) => `${deviceDisplayName(device)}（${device.path}）`)
      }
    }
  } catch (error) {
    message.value = { type: 'error', title: '设备检测失败', lines: [errorText(error)] }
  } finally {
    detecting.value = false
  }
}

async function applyDetectedDevice(device: DetectedDevice) {
  if (applyingDevice.value) return
  const suggestedDriver = device.suggested_driver || 'usbhid-ups'
  const options: ConfirmDialogOptions = {
    title: '应用检测到的设备配置？',
    message: `将使用 ${driverLabel(suggestedDriver)} 作为驱动，并将端口设置为 auto。`,
    details: [
      `设备：${deviceDisplayName(device)}（${device.path}）`,
      '会覆盖当前 UPS 名称、驱动与端口配置',
      '点击“保存并重启服务”后才会生效'
    ],
    confirmText: '应用配置'
  }
  if (!(await askConfirm(options))) return

  applyingDevice.value = device.path
  try {
    if (config.value.drivers.length === 0) {
      config.value.drivers.push({
        name: 'ups',
        original_name: 'ups',
        enabled: true,
        driver: suggestedDriver,
        port: 'auto',
        desc: deviceDisplayName(device)
      })
    } else {
      const target = config.value.drivers[0]
      target.driver = suggestedDriver
      target.port = 'auto'
      target.desc = deviceDisplayName(device) || target.desc
    }
    message.value = {
      type: 'success',
      title: '已应用设备配置',
      lines: ['驱动和端口已更新，请在完成后点击“保存并重启服务”使其生效。']
    }
  } finally {
    applyingDevice.value = null
  }
}

async function saveConfig() {
  if (saving.value || loading.value) return

  const options: ConfirmDialogOptions = {
    title: '保存配置并重启 NUT 服务？',
    message: '配置会写入 UCI 并重新生成 NUT 配置文件，随后重启 NUT 服务。',
    details: [
      '保存期间 UPS 监控会短暂中断（约数秒）',
      '若正在执行电池测试，测试可能会被中断',
      '如驱动或端口填写有误，UPS 可能暂时失联',
      '电池自检计划会按新配置重启（未启用时不执行任何命令）'
    ],
    confirmText: '保存并重启'
  }
  if (!(await askConfirm(options))) return

  saving.value = true
  message.value = { type: 'info', title: '正在保存配置…', lines: ['正在写入配置并重启 NUT 服务。'] }
  try {
    const result = await configApi.saveConfig(config.value)
    if (result.success) {
      const translated = translateBackendMessage(result.message)
      message.value = {
        type: 'success',
        title: '配置已保存',
        lines: [translated || 'NUT 服务已重启。', '监控数据将在数秒后恢复。']
      }
      window.setTimeout(() => {
        void loadConfig()
        void upsStore.fetchStatus(upsStore.status?.name || 'ups')
      }, 2000)
    } else {
      message.value = {
        type: 'error',
        title: '保存配置失败',
        lines: [translateBackendMessage(result.error) || '请检查配置后重试。']
      }
    }
  } catch (error) {
    message.value = { type: 'error', title: '保存配置失败', lines: [errorText(error)] }
  } finally {
    saving.value = false
  }
}

/** 立即执行一次周期自检（后台执行，接口立即返回 accepted） */
async function runDischargeNow(): Promise<void> {
  if (triggering.value) return

  const command =
    config.value.discharge.command === 'test.battery.start'
      ? '标准电池测试（test.battery.start）'
      : '快速自检（test.battery.start.quick）'

  const options: ConfirmDialogOptions = {
    title: '立即执行一次电池自检？',
    message: '将在后台立即检查市电与电量，条件满足时发送浅放电自检命令，UPS 会短暂使用电池供电。',
    details: [
      `自检方式：${command}`,
      '执行前会再次校验：市电在线、电量不低于最低启动电量',
      `最多监控 ${config.value.discharge.max_minutes} 分钟后自动发送停止命令`,
      '本次执行不改变周期计划，最近一次结果会记录在下方状态中'
    ],
    confirmText: '立即执行',
    danger: true
  }
  if (!(await askConfirm(options))) return

  triggering.value = true
  message.value = {
    type: 'info',
    title: '正在触发电池自检…',
    lines: ['命令已在后台执行，稍后刷新页面查看上次执行时间与结果。']
  }
  try {
    const result = await configApi.runDischarge()
    if (!result.success) {
      message.value = {
        type: 'error',
        title: '触发电池自检失败',
        lines: [translateBackendMessage(result.error) || '请确认服务状态后重试。']
      }
      return
    }
    message.value = {
      type: 'success',
      title: '已触发电池自检',
      lines: [
        '后台会自动检查市电与电量，不满足条件时会跳过并记录日志。',
        '稍后刷新页面（或稍等片刻）即可看到上次执行时间与结果。'
      ]
    }
  } catch (error) {
    message.value = { type: 'error', title: '触发电池自检失败', lines: [errorText(error)] }
  } finally {
    triggering.value = false
  }
}
</script>

<template>
  <div class="card">
    <!-- 标题与操作 -->
    <div class="mb-4 flex flex-wrap items-start justify-between gap-3">
      <div>
        <h3 class="text-lg font-medium text-white">NUT 配置</h3>
        <p class="mt-0.5 text-xs text-gray-500">配置 UPS 驱动、upsd 服务与命令账户</p>
      </div>
      <div class="flex flex-wrap items-center gap-2">
        <span
          :class="[
            'inline-flex items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs',
            nutConnection.badgeClass
          ]"
          :title="nutConnection.detail"
        >
          <span :class="['h-1.5 w-1.5 rounded-full', nutConnection.dotClass]"></span>
          {{ nutConnection.label }}
        </span>
        <button
          type="button"
          class="rounded-lg bg-dark-border px-3 py-1.5 text-sm text-gray-400 transition-colors hover:bg-gray-700"
          @click="advancedMode = !advancedMode"
        >
          {{ advancedMode ? '简单模式' : '高级模式' }}
        </button>
        <button
          type="button"
          :disabled="detecting"
          class="inline-flex items-center gap-1.5 rounded-lg bg-accent-cyan px-3 py-1.5 text-sm text-dark-bg transition-colors hover:bg-cyan-600 disabled:cursor-not-allowed disabled:opacity-50"
          @click="detectDevices"
        >
          <span v-if="detecting" class="spinner"></span>
          {{ detecting ? '检测中…' : '自动检测设备' }}
        </button>
      </div>
    </div>

    <!-- NUT 连接状态 -->
    <div
      class="mb-4 flex flex-wrap items-center justify-between gap-2 rounded-lg border border-dark-border bg-gray-800/40 px-3 py-2"
    >
      <div class="flex min-w-0 flex-wrap items-center gap-2 text-xs text-gray-400">
        <span aria-hidden="true">🔌</span>
        <span>NUT 连接</span>
        <span :class="['font-medium', nutConnection.textClass]">{{ nutConnection.label }}</span>
        <span class="text-gray-600">·</span>
        <span class="min-w-0 truncate">{{ nutConnection.detail }}</span>
      </div>
      <button
        type="button"
        :disabled="refreshingConnection"
        class="shrink-0 text-[11px] text-accent-cyan transition-colors hover:text-cyan-300 disabled:cursor-not-allowed disabled:opacity-50"
        @click="refreshConnection"
      >
        {{ refreshingConnection ? '刷新中…' : '刷新' }}
      </button>
    </div>

    <!-- 操作反馈 -->
    <FeedbackBanner v-if="message" :message="message" class="mb-4" @dismiss="message = null" />

    <!-- 检测到的设备 -->
    <div v-if="detectedDevices.length > 0" class="mb-4 rounded-lg border border-dark-border bg-gray-800/40 p-3">
      <div class="mb-2 flex items-center justify-between gap-2">
        <div class="text-sm font-medium text-white">检测到的 USB 设备</div>
        <button
          type="button"
          class="text-[11px] text-gray-500 transition-colors hover:text-gray-300"
          @click="detectedDevices = []"
        >
          收起
        </button>
      </div>
      <div class="space-y-2">
        <div
          v-for="device in detectedDevices"
          :key="device.path"
          class="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-dark-border bg-dark-surface p-2.5"
        >
          <div class="min-w-0 text-sm">
            <div class="font-medium text-white">{{ deviceDisplayName(device) }}</div>
            <div class="mt-0.5 text-xs text-gray-400">
              {{ device.path }}<span class="mx-1 text-gray-600">·</span>{{ deviceVendorText(device) }}
            </div>
            <div class="mt-0.5 text-xs text-accent-cyan">建议驱动：{{ driverLabel(device.suggested_driver) }}</div>
            <div class="mt-0.5 text-[11px] text-gray-500">{{ driverHint(device.suggested_driver) }}</div>
          </div>
          <button
            type="button"
            :disabled="Boolean(applyingDevice)"
            class="inline-flex shrink-0 items-center gap-1.5 rounded-lg border border-accent-cyan/50 bg-cyan-500/10 px-3 py-1.5 text-xs text-accent-cyan transition-colors hover:bg-cyan-500/20 disabled:cursor-not-allowed disabled:opacity-50"
            @click="applyDetectedDevice(device)"
          >
            <span v-if="applyingDevice === device.path" class="spinner"></span>
            {{ applyingDevice === device.path ? '应用中…' : '应用此设备' }}
          </button>
        </div>
      </div>
      <p class="mt-2 text-[11px] text-gray-500">应用后需保存并重启 NUT 服务才会生效。</p>
    </div>

    <div v-if="loading" class="flex items-center justify-center gap-2 py-8 text-sm text-gray-400">
      <span class="spinner"></span>
      正在加载 NUT 配置…
    </div>

    <div v-else class="space-y-4">
      <!-- 简单模式 -->
      <div v-if="!advancedMode && mainDriver" class="space-y-3">
        <div>
          <label class="mb-2 block text-sm font-medium text-gray-300" for="ups-name">UPS 名称</label>
          <input
            id="ups-name"
            v-model="mainDriver.name"
            type="text"
            class="w-full rounded-lg border border-gray-600 bg-gray-800 px-3 py-2 text-white focus:border-accent-cyan focus:outline-none"
            placeholder="ups"
          />
          <p class="mt-1 text-xs text-gray-500">
            NUT 中这台 UPS 的标识，通常保持 ups；状态与命令接口都会使用该名称。
          </p>
        </div>

        <div>
          <label class="mb-2 block text-sm font-medium text-gray-300" for="ups-driver">驱动</label>
          <select
            id="ups-driver"
            v-model="mainDriver.driver"
            class="w-full rounded-lg border border-gray-600 bg-gray-800 px-3 py-2 text-white focus:border-accent-cyan focus:outline-none"
          >
            <option v-for="driver in driverOptions" :key="driver.name" :value="driver.name">
              {{ driverLabel(driver.name) }}
            </option>
          </select>
          <p class="mt-1 text-xs text-gray-500">{{ driverHint(mainDriver.driver) }}</p>
        </div>

        <div>
          <label class="mb-2 block text-sm font-medium text-gray-300" for="ups-port">USB 端口</label>
          <input
            id="ups-port"
            v-model="mainDriver.port"
            type="text"
            class="w-full rounded-lg border border-gray-600 bg-gray-800 px-3 py-2 text-white focus:border-accent-cyan focus:outline-none"
            placeholder="auto"
          />
          <p class="mt-1 text-xs text-gray-500">
            通常使用 auto 自动检测；也可填写 /dev/ttyUSB0、/dev/hidraw0 等实际设备路径。
          </p>
        </div>

        <div>
          <label class="mb-2 block text-sm font-medium text-gray-300" for="ups-desc">描述</label>
          <input
            id="ups-desc"
            v-model="mainDriver.desc"
            type="text"
            class="w-full rounded-lg border border-gray-600 bg-gray-800 px-3 py-2 text-white focus:border-accent-cyan focus:outline-none"
            placeholder="UPS Device"
          />
          <p class="mt-1 text-xs text-gray-500">仅用于显示，可填写设备型号或摆放位置。</p>
        </div>
      </div>

      <div v-else-if="!advancedMode" class="rounded-lg border border-dark-border bg-gray-800/40 p-3 text-sm text-gray-400">
        尚未配置 UPS 驱动，请点击“自动检测设备”或在高级模式中添加。
      </div>

      <!-- 高级模式 -->
      <div v-if="advancedMode" class="space-y-4">
        <!-- 驱动配置 -->
        <div class="rounded-lg border border-dark-border bg-gray-800/40 p-3">
          <div class="mb-1 text-sm font-medium text-white">驱动配置</div>
          <p class="mb-3 text-xs text-gray-500">每个驱动对应一台 UPS，驱动与端口必须与实际连接方式匹配。</p>
          <div v-for="(driver, index) in config.drivers" :key="index" class="mb-4 space-y-3 last:mb-0">
            <div class="grid grid-cols-2 gap-3">
              <div>
                <label class="mb-1 block text-xs text-gray-400">名称</label>
                <input
                  v-model="driver.name"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                />
              </div>
              <div>
                <label class="mb-1 block text-xs text-gray-400">驱动</label>
                <select
                  v-model="driver.driver"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                >
                  <option v-for="option in driverOptions" :key="option.name" :value="option.name">
                    {{ driverLabel(option.name) }}
                  </option>
                </select>
                <p class="mt-1 text-[11px] text-gray-500">{{ driverHint(driver.driver) }}</p>
              </div>
              <div>
                <label class="mb-1 block text-xs text-gray-400">端口</label>
                <input
                  v-model="driver.port"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                  placeholder="auto"
                />
                <p class="mt-1 text-[11px] text-gray-500">auto 自动检测，或填写 /dev/ttyUSB0 等路径。</p>
              </div>
              <div>
                <label class="mb-1 block text-xs text-gray-400">描述</label>
                <input
                  v-model="driver.desc"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                />
              </div>
            </div>
            <label class="flex items-center gap-2">
              <input v-model="driver.enabled" type="checkbox" class="h-4 w-4" />
              <span class="text-sm text-gray-400">启用此驱动</span>
            </label>
          </div>
        </div>

        <!-- upsd 配置 -->
        <div class="rounded-lg border border-dark-border bg-gray-800/40 p-3">
          <div class="mb-1 text-sm font-medium text-white">upsd 服务配置</div>
          <p class="mb-3 text-xs text-gray-500">upsd 负责向监控页面与 upsmon 提供 UPS 数据。</p>
          <div class="space-y-3">
            <label class="flex items-center gap-2">
              <input v-model="config.upsd.enabled" type="checkbox" class="h-4 w-4" />
              <span class="text-sm text-gray-400">启用 upsd 服务</span>
            </label>
            <div class="grid grid-cols-2 gap-3">
              <div>
                <label class="mb-1 block text-xs text-gray-400">监听地址</label>
                <input
                  v-model="config.upsd.listen_address"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                />
                <p class="mt-1 text-[11px] text-gray-500">
                  127.0.0.1 仅本机访问；0.0.0.0 允许局域网访问（注意安全）。
                </p>
              </div>
              <div>
                <label class="mb-1 block text-xs text-gray-400">监听端口</label>
                <input
                  v-model.number="config.upsd.listen_port"
                  type="number"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                />
                <p class="mt-1 text-[11px] text-gray-500">NUT 默认端口为 3493。</p>
              </div>
            </div>
          </div>
        </div>

        <!-- 用户配置 -->
        <div class="rounded-lg border border-dark-border bg-gray-800/40 p-3">
          <div class="mb-1 text-sm font-medium text-white">用户配置</div>
          <p class="mb-3 text-xs text-gray-500">执行 UPS 命令与监控告警所需的 NUT 账户权限。</p>
          <div v-for="(user, index) in config.users" :key="index" class="mb-4 space-y-2 last:mb-0">
            <div class="grid grid-cols-2 gap-3">
              <div>
                <label class="mb-1 block text-xs text-gray-400">用户名</label>
                <input
                  v-model="user.name"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                />
              </div>
              <div>
                <label class="mb-1 block text-xs text-gray-400">密码</label>
                <input
                  v-model="user.password"
                  type="password"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                />
              </div>
              <div>
                <label class="mb-1 block text-xs text-gray-400">变量权限 (actions)</label>
                <input
                  v-model="user.actions"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                  placeholder="SET"
                />
                <p class="mt-1 text-[11px] text-gray-500">允许修改变量，留空表示只读。</p>
              </div>
              <div>
                <label class="mb-1 block text-xs text-gray-400">命令权限 (instcmds)</label>
                <input
                  v-model="user.instcmds"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                  placeholder="ALL"
                />
                <p class="mt-1 text-[11px] text-gray-500">允许执行的即时命令，ALL 表示全部命令。</p>
              </div>
              <div class="col-span-2">
                <label class="mb-1 block text-xs text-gray-400">upsmon 角色</label>
                <input
                  v-model="user.upsmon"
                  type="text"
                  class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
                  placeholder="master / slave，留空表示不用于监控"
                />
              </div>
            </div>
          </div>
        </div>
      </div>

      <!-- 周期性电池自检（浅测） -->
      <div class="rounded-lg border border-dark-border bg-gray-800/40 p-3">
        <div class="mb-1 flex flex-wrap items-center justify-between gap-2">
          <div class="flex items-center gap-2">
            <span aria-hidden="true">🔋</span>
            <div class="text-sm font-medium text-white">周期性电池自检（浅测）</div>
          </div>
          <span
            v-if="config.discharge.dry_run && advancedMode"
            class="rounded-full border border-yellow-500/50 bg-yellow-500/10 px-2 py-0.5 text-[10px] text-yellow-400"
          >
            试运行（dry_run，不发送命令）
          </span>
        </div>

        <p class="mb-3 text-xs leading-relaxed text-gray-500">
          定期做一次浅放电自检有助于保持电池活性，默认每 90 天（约 3 个月）在凌晨执行一次。
          执行前会检查市电是否在线、电量是否达到最低启动电量；达到最长监控时长或电量过低时会自动发送停止命令。
          这里只调度浅测，深度放电（test.battery.start.deep）需要手动执行，建议每年最多 1-2 次或换电池时校准。
        </p>

        <div class="space-y-3">
          <label class="flex items-center gap-2">
            <input v-model="config.discharge.enabled" type="checkbox" class="h-4 w-4" />
            <span class="text-sm text-gray-300">启用周期性电池自检</span>
            <span class="text-[11px] text-gray-500">（默认关闭，避免意外放电）</span>
          </label>

          <div class="grid grid-cols-2 gap-3 md:grid-cols-4">
            <div>
              <label class="mb-1 block text-xs text-gray-400">周期（天）</label>
              <input
                v-model.number="config.discharge.interval_days"
                type="number"
                min="1"
                max="3650"
                class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
              />
              <p class="mt-1 text-[11px] text-gray-500">默认 90 天，约 3 个月。</p>
            </div>
            <div>
              <label class="mb-1 block text-xs text-gray-400">执行时刻（时）</label>
              <input
                v-model.number="config.discharge.run_hour"
                type="number"
                min="0"
                max="23"
                class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
              />
              <p class="mt-1 text-[11px] text-gray-500">默认 3 点，只在此时段内执行。</p>
            </div>
            <div>
              <label class="mb-1 block text-xs text-gray-400">最长监控（分钟）</label>
              <input
                v-model.number="config.discharge.max_minutes"
                type="number"
                min="1"
                max="120"
                class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
              />
              <p class="mt-1 text-[11px] text-gray-500">超时自动执行 test.battery.stop，默认 5 分钟。</p>
            </div>
            <div>
              <label class="mb-1 block text-xs text-gray-400">最低启动电量（%）</label>
              <input
                v-model.number="config.discharge.min_charge"
                type="number"
                min="50"
                max="100"
                class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
              />
              <p class="mt-1 text-[11px] text-gray-500">低于该电量不执行，默认 80%。</p>
            </div>
            <div>
              <label class="mb-1 block text-xs text-gray-400">停止电量（%）</label>
              <input
                v-model.number="config.discharge.stop_charge"
                type="number"
                min="20"
                max="100"
                class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
              />
              <p class="mt-1 text-[11px] text-gray-500">放电期间电量降到该值立即停止，默认 50%。</p>
            </div>
            <div class="col-span-2 md:col-span-3">
              <label class="mb-1 block text-xs text-gray-400">自检方式</label>
              <select
                v-model="config.discharge.command"
                class="w-full rounded border border-gray-600 bg-gray-800 px-2 py-1 text-sm text-white"
              >
                <option value="test.battery.start.quick">快速自检（test.battery.start.quick，推荐）</option>
                <option value="test.battery.start">标准电池测试（test.battery.start，稍深）</option>
              </select>
              <p class="mt-1 text-[11px] text-gray-500">
                两种都属于浅测；需要深度放电时请在控制页手动执行并全程看护。
              </p>
            </div>
          </div>

          <div class="rounded-lg border border-dark-border bg-dark-surface/60 p-2.5 text-[11px]">
            <div class="grid grid-cols-1 gap-1 sm:grid-cols-3">
              <div>
                <span class="text-gray-500">上次执行：</span>
                <span class="text-gray-200">{{ formatSelfTestTime(config.discharge.last_run) }}</span>
              </div>
              <div>
                <span class="text-gray-500">上次结果：</span>
                <span class="text-gray-200">{{ selfTestResultLabel(config.discharge.last_result) }}</span>
              </div>
              <div>
                <span class="text-gray-500">下次预计：</span>
                <span class="text-gray-200">{{ nextSelfTestText }}</span>
              </div>
            </div>
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <button
              type="button"
              :disabled="triggering || saving"
              class="inline-flex items-center gap-1.5 rounded-lg border border-accent-cyan/50 bg-cyan-500/10 px-3 py-1.5 text-xs text-accent-cyan transition-colors hover:bg-cyan-500/20 disabled:cursor-not-allowed disabled:opacity-50"
              @click="runDischargeNow"
            >
              <span v-if="triggering" class="spinner"></span>
              立即执行一次
            </button>
            <span class="text-[11px] text-gray-500">
              不等待周期，立即检查并执行一次自检（同样会校验市电与电量）。
            </span>
          </div>
        </div>
      </div>

      <!-- 保存 -->
      <div class="flex flex-wrap items-center justify-between gap-3 border-t border-dark-border pt-4">
        <p class="text-xs text-gray-500">
          保存会写入 UCI 配置、重新生成 NUT 配置文件并重启服务，监控会短暂中断。
        </p>
        <button
          type="button"
          :disabled="saving || loading"
          class="inline-flex items-center gap-2 rounded-lg bg-accent-cyan px-6 py-2 font-medium text-dark-bg transition-colors hover:bg-cyan-600 disabled:cursor-not-allowed disabled:opacity-50"
          @click="saveConfig"
        >
          <span v-if="saving" class="spinner"></span>
          {{ saving ? '保存中…' : '保存并重启服务' }}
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
