import axios from 'axios'
import type {
  CapacityActive,
  CapacityRecord,
  CapacityStartInput,
  CapacityState,
  CommandResult,
  UPSCommand,
  UPSStatus,
  UPSVariable
} from '@/types/ups'
import type {
  EventLogEntry,
  EventsConfig,
  HookFile,
  HookName,
  HooksState,
  SshKeyInfo
} from '@/types/events'

// Same-origin request to the LuCI-protected JSON endpoint.
const api = axios.create({
  baseURL: '',
  timeout: 10000,
  withCredentials: true
})

const API_URL = '/cgi-bin/luci/admin/services/ups-monitor/data'
const COMMANDS_URL = '/cgi-bin/luci/admin/services/ups-monitor/commands'
const RUN_COMMAND_URL = '/cgi-bin/luci/admin/services/ups-monitor/run-command'

// Development-only sample data, used when no router is reachable.
const mockData: UPSStatus = {
  name: 'ups',
  status: 'online',
  battery: {
    charge: 85,
    runtime: 1800,
    voltage: 13.5,
    temperature: 28
  },
  input: {
    voltage: 220,
    frequency: 50
  },
  output: {
    voltage: 220,
    frequency: 50,
    load: 35,
    power: 420
  },
  device: {
    manufacturer: 'APC',
    model: 'Smart-UPS 1500',
    type: 'ups'
  },
  beeper: {
    status: 'enabled',
    supported: true
  },
  test: {
    result: 'No test initiated',
    supported: true
  },
  statusRaw: 'OL',
  alarm: '',
  lastUpdate: Date.now()
}

const mockCommands: UPSCommand[] = [
  { name: 'beeper.toggle', description: 'Toggle the beeper' },
  { name: 'beeper.on', description: 'Turn on the beeper' },
  { name: 'beeper.off', description: 'Turn off the beeper' },
  { name: 'test.battery.start', description: 'Start a battery test' },
  { name: 'test.battery.start.quick', description: 'Start a quick battery test' },
  { name: 'test.battery.stop', description: 'Stop the battery test' },
  { name: 'test.panel.start', description: 'Start a front panel test' },
  { name: 'shutdown.return', description: 'Turn off the load and return when power is back' },
  { name: 'load.off', description: 'Turn off the load' },
  { name: 'load.on', description: 'Turn on the load' }
]

export const upsApi = {
  async getStatus(upsName: string = 'ups'): Promise<UPSStatus> {
    try {
      const response = await api.get(API_URL, {
        params: { ups: upsName }
      })
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('UPS 接口未返回 JSON，请先登录 LuCI')
      return normalizeStatus(response.data)
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('UPS API unreachable, using mock data', error)
        return mockData
      }
      throw new Error('无法连接 UPS 服务，请确认已登录 LuCI 且 NUT 正在运行')
    }
  },

  async getVariables(_upsName: string = 'ups'): Promise<UPSVariable[]> {
    return []
  },

  async getCommands(upsName: string = 'ups'): Promise<UPSCommand[]> {
    try {
      const response = await api.get(COMMANDS_URL, {
        params: { ups: upsName }
      })
      if (typeof response.data !== 'object' || !Array.isArray(response.data.commands))
        throw new Error('命令接口返回格式错误')
      return response.data.commands
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Commands API unreachable, using mock data', error)
        return mockCommands
      }
      throw new Error('无法获取 UPS 命令列表')
    }
  },

  async runCommand(upsName: string = 'ups', command: string): Promise<CommandResult> {
    try {
      const response = await api.get(RUN_COMMAND_URL, {
        params: { ups: upsName, command }
      })
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('命令执行接口返回格式错误')
      return response.data as CommandResult
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Run command API unreachable, simulating success', error)
        return { success: true, message: '命令已执行（模拟）' }
      }
      const detail = axios.isAxiosError(error)
        ? error.response
          ? `HTTP ${error.response.status}`
          : '网络连接失败'
        : error instanceof Error
          ? error.message
          : '未知错误'
      throw new Error(`无法执行 UPS 命令（${detail}），请确认已登录 LuCI 且 NUT 服务正常`)
    }
  }
}

function normalizeStatus(data: any): UPSStatus {
  const n = (value: unknown, fallback = 0): number => {
    const parsed = Number(value)
    return Number.isFinite(parsed) ? parsed : fallback
  }
  const status = ['online', 'onbatt', 'offline', 'unknown'].includes(data?.status)
    ? (data.status as UPSStatus['status'])
    : 'unknown'
  const temperature = Number(data?.battery?.temperature)
  const rawBeeper = data?.beeper
  const beeperStatus = typeof rawBeeper === 'string'
    ? rawBeeper.trim()
    : typeof rawBeeper?.status === 'string'
      ? rawBeeper.status.trim()
      : ''
  const rawTest = data?.test
  const testResult = typeof rawTest === 'string'
    ? rawTest.trim()
    : typeof rawTest?.result === 'string'
      ? rawTest.result.trim()
      : ''
  // 后端用 upsc 的退出码判断变量是否受支持，这里兼容 boolean/数字/字符串
  const flag = (value: unknown): boolean | undefined => {
    if (typeof value === 'boolean') return value
    if (typeof value === 'number') return value !== 0
    if (typeof value === 'string') {
      const lower = value.trim().toLowerCase()
      if (lower === '1' || lower === 'true' || lower === 'yes') return true
      if (lower === '0' || lower === 'false' || lower === 'no') return false
    }
    return undefined
  }
  const beeperSupported = typeof rawBeeper === 'object' && rawBeeper !== null
    ? flag((rawBeeper as { supported?: unknown }).supported)
    : undefined
  const testSupported = typeof rawTest === 'object' && rawTest !== null
    ? flag((rawTest as { supported?: unknown }).supported)
    : undefined
  const statusRaw = typeof data?.statusRaw === 'string' ? data.statusRaw.trim() : ''
  const alarm = typeof data?.alarm === 'string' ? data.alarm.trim() : ''

  return {
    name: String(data?.name ?? 'ups'),
    status,
    battery: {
      charge: n(data?.battery?.charge),
      runtime: n(data?.battery?.runtime),
      voltage: n(data?.battery?.voltage),
      temperature: Number.isFinite(temperature) ? temperature : undefined
    },
    input: {
      voltage: n(data?.input?.voltage),
      frequency: n(data?.input?.frequency)
    },
    output: {
      voltage: n(data?.output?.voltage),
      frequency: n(data?.output?.frequency),
      load: n(data?.output?.load),
      power: n(data?.output?.power)
    },
    device: {
      manufacturer: String(data?.device?.manufacturer ?? ''),
      model: String(data?.device?.model ?? ''),
      serial: data?.device?.serial ? String(data.device.serial) : undefined,
      type: data?.device?.type ? String(data.device.type) : 'ups'
    },
    beeper: {
      status: beeperStatus,
      supported: beeperSupported
    },
    test: {
      result: testResult,
      supported: testSupported
    },
    statusRaw,
    alarm,
    lastUpdate: n(data?.lastUpdate, Date.now())
  }
}

const GET_CONFIG_URL = '/cgi-bin/luci/admin/services/ups-monitor/get-config'
const SAVE_CONFIG_URL = '/cgi-bin/luci/admin/services/ups-monitor/save-config'
const DETECT_DEVICES_URL = '/cgi-bin/luci/admin/services/ups-monitor/detect-devices'
const LIST_DRIVERS_URL = '/cgi-bin/luci/admin/services/ups-monitor/list-drivers'
const RUN_DISCHARGE_URL = '/cgi-bin/luci/admin/services/ups-monitor/run-discharge'
const CAPACITY_START_URL = '/cgi-bin/luci/admin/services/ups-monitor/capacity-start'
const CAPACITY_STOP_URL = '/cgi-bin/luci/admin/services/ups-monitor/capacity-stop'
const CAPACITY_HISTORY_URL = '/cgi-bin/luci/admin/services/ups-monitor/capacity-history'
const CAPACITY_CLEAR_URL = '/cgi-bin/luci/admin/services/ups-monitor/capacity-clear'

export const configApi = {
  async getConfig(): Promise<any> {
    try {
      const response = await api.get(GET_CONFIG_URL)
      if (typeof response.data !== 'object')
        throw new Error('配置接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Config API unreachable, using mock data', error)
        return {
          drivers: [{ name: 'ups', enabled: true, driver: 'usbhid-ups', port: 'auto', desc: 'UPS Device' }],
          upsd: { enabled: true, listen_address: '127.0.0.1', listen_port: 3493 },
          users: [
            { name: 'admin', password: 'admin', actions: 'SET', instcmds: 'ALL', upsmon: '' },
            { name: 'monuser', password: 'monpass', actions: '', instcmds: '', upsmon: 'master' }
          ]
        }
      }
      throw new Error('无法获取配置信息')
    }
  },

  async saveConfig(config: any): Promise<{ success: boolean; message?: string; error?: string }> {
    try {
      const response = await api.post(SAVE_CONFIG_URL, config, {
        headers: { 'Content-Type': 'application/json' }
      })
      if (typeof response.data !== 'object')
        throw new Error('保存配置接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Save config API unreachable, simulating success', error)
        return { success: true, message: '配置已保存（模拟）' }
      }
      throw new Error('保存配置失败')
    }
  },

  async detectDevices(): Promise<any[]> {
    try {
      const response = await api.get(DETECT_DEVICES_URL)
      if (typeof response.data !== 'object' || !Array.isArray(response.data.devices))
        throw new Error('设备检测接口返回格式错误')
      return response.data.devices
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Detect devices API unreachable, using mock data', error)
        return [
          {
            path: '/dev/hidraw0',
            name: 'INNO TECH USB to Serial',
            vendor_id: '0665',
            product_id: '5161',
            suggested_driver: 'usbhid-ups'
          }
        ]
      }
      throw new Error('设备检测失败')
    }
  },

  async listDrivers(): Promise<any[]> {
    try {
      const response = await api.get(LIST_DRIVERS_URL)
      if (typeof response.data !== 'object' || !Array.isArray(response.data.drivers))
        throw new Error('驱动列表接口返回格式错误')
      return response.data.drivers
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('List drivers API unreachable, using mock data', error)
        return [
          { name: 'usbhid-ups', desc: 'USB HID UPS driver (most common)' },
          { name: 'blazer_usb', desc: 'Megatec/Q1 protocol USB driver' },
          { name: 'nutdrv_qx', desc: 'Q* protocol driver (Qx/Megatec)' }
        ]
      }
      throw new Error('获取驱动列表失败')
    }
  },

  /** 立即触发一次周期电池自检（后台执行，接口立即返回 accepted） */
  async runDischarge(): Promise<{ success: boolean; accepted?: boolean; message?: string; error?: string }> {
    try {
      const response = await api.get(RUN_DISCHARGE_URL)
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('立即执行接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Run discharge API unreachable, simulating success', error)
        return { success: true, accepted: true, message: '已触发（模拟）' }
      }
      throw new Error('无法触发电池自检，请确认已登录 LuCI 且服务正常')
    }
  }
}

/* ------------------------------------------------------------------ */
/* 电池容量评估（手动记录，结果为估算值）                                 */
/* ------------------------------------------------------------------ */

const EMPTY_CAPACITY: CapacityState = { active: null, history: [] }

function capacityNumber(value: unknown): number {
  const parsed = Number(value)
  return Number.isFinite(parsed) ? parsed : 0
}

function normalizeCapacityActive(data: any): CapacityActive | null {
  if (typeof data !== 'object' || data === null) return null
  const start = capacityNumber(data.start_ts)
  if (start <= 0) return null
  return {
    start_ts: start,
    ups: String(data.ups ?? 'ups'),
    load_w: capacityNumber(data.load_w),
    efficiency: capacityNumber(data.efficiency),
    nominal_ah: capacityNumber(data.nominal_ah),
    nominal_wh: capacityNumber(data.nominal_wh),
    start_voltage: capacityNumber(data.start_voltage),
    start_charge: capacityNumber(data.start_charge)
  }
}

function normalizeCapacityRecord(data: any): CapacityRecord | null {
  const base = normalizeCapacityActive(data)
  if (!base) return null
  return {
    ...base,
    end_ts: capacityNumber(data.end_ts),
    duration_s: capacityNumber(data.duration_s),
    end_voltage: capacityNumber(data.end_voltage),
    end_charge: capacityNumber(data.end_charge),
    output_wh: capacityNumber(data.output_wh),
    battery_wh: capacityNumber(data.battery_wh),
    avg_voltage: capacityNumber(data.avg_voltage),
    capacity_ah: capacityNumber(data.capacity_ah),
    percent_ah: capacityNumber(data.percent_ah),
    percent_wh: capacityNumber(data.percent_wh)
  }
}

export const capacityApi = {
  async getState(): Promise<CapacityState> {
    try {
      const response = await api.get(CAPACITY_HISTORY_URL)
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('容量记录接口返回格式错误')
      return {
        active: normalizeCapacityActive(response.data.active),
        history: Array.isArray(response.data.history)
          ? (response.data.history as unknown[])
              .map((item) => normalizeCapacityRecord(item))
              .filter((item): item is CapacityRecord => item !== null)
          : []
      }
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Capacity API unreachable, using empty state', error)
        return EMPTY_CAPACITY
      }
      throw new Error('无法读取电池容量记录，请确认已登录 LuCI')
    }
  },

  async start(
    input: CapacityStartInput,
    upsName = 'ups'
  ): Promise<{ success: boolean; error?: string; active?: CapacityActive }> {
    try {
      const response = await api.post(CAPACITY_START_URL, input, {
        params: { ups: upsName },
        headers: { 'Content-Type': 'application/json' }
      })
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('开始记录接口返回格式错误')
      const payload = response.data as { success?: boolean; error?: string; active?: any }
      return {
        success: payload.success === true,
        error: payload.error,
        active: normalizeCapacityActive(payload.active) ?? undefined
      }
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Capacity start API unreachable, simulating success', error)
        return {
          success: true,
          active: {
            start_ts: Math.floor(Date.now() / 1000),
            ups: 'ups',
            load_w: input.load_w,
            efficiency: input.efficiency ?? 90,
            nominal_ah: input.nominal_ah ?? 0,
            nominal_wh: input.nominal_wh ?? 0,
            start_voltage: 13.4,
            start_charge: 100
          }
        }
      }
      throw new Error('无法开始记录，请确认已登录 LuCI 且 NUT 服务正常')
    }
  },

  async stop(): Promise<{ success: boolean; error?: string; record?: CapacityRecord; history?: CapacityRecord[] }> {
    try {
      const response = await api.post(
        CAPACITY_STOP_URL,
        {},
        { headers: { 'Content-Type': 'application/json' } }
      )
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('结束记录接口返回格式错误')
      const payload = response.data as { success?: boolean; error?: string; record?: any; history?: any[] }
      return {
        success: payload.success === true,
        error: payload.error,
        record: normalizeCapacityRecord(payload.record) ?? undefined,
        history: Array.isArray(payload.history)
          ? (payload.history as unknown[])
              .map((item) => normalizeCapacityRecord(item))
              .filter((item): item is CapacityRecord => item !== null)
          : undefined
      }
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Capacity stop API unreachable, simulating success', error)
        return { success: true }
      }
      throw new Error('无法结束记录，请确认已登录 LuCI')
    }
  },

  async clear(): Promise<{ success: boolean; error?: string }> {
    try {
      const response = await api.post(
        CAPACITY_CLEAR_URL,
        {},
        { headers: { 'Content-Type': 'application/json' } }
      )
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('清空记录接口返回格式错误')
      const payload = response.data as { success?: boolean; error?: string }
      return { success: payload.success === true, error: payload.error }
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Capacity clear API unreachable, simulating success', error)
        return { success: true }
      }
      throw new Error('无法清空历史记录，请确认已登录 LuCI')
    }
  }
}

/* ------------------------------------------------------------------ */
/* 电源事件守护进程（ups-eventd）                                        */
/* ------------------------------------------------------------------ */

const EVENTS_CONFIG_URL = '/cgi-bin/luci/admin/services/ups-monitor/get-events-config'
const EVENTS_SAVE_URL = '/cgi-bin/luci/admin/services/ups-monitor/save-events-config'
const HOOKS_URL = '/cgi-bin/luci/admin/services/ups-monitor/get-hooks'
const HOOK_SAVE_URL = '/cgi-bin/luci/admin/services/ups-monitor/save-hook'
const HOOK_CHECK_URL = '/cgi-bin/luci/admin/services/ups-monitor/check-hook'
const EVENTS_LOG_URL = '/cgi-bin/luci/admin/services/ups-monitor/events-log'
const SSH_KEY_GET_URL = '/cgi-bin/luci/admin/services/ups-monitor/get-ssh-key'
const SSH_KEY_GENERATE_URL = '/cgi-bin/luci/admin/services/ups-monitor/generate-ssh-key'
const SSH_KEY_UPLOAD_URL = '/cgi-bin/luci/admin/services/ups-monitor/upload-ssh-key'
const SSH_KEY_DELETE_URL = '/cgi-bin/luci/admin/services/ups-monitor/delete-ssh-key'

const DEFAULT_EVENTS_CONFIG: EventsConfig = {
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

function eventsInt(value: unknown, fallback: number): number {
  const parsed = Number(value)
  return Number.isFinite(parsed) ? parsed : fallback
}

function eventsFlag(value: unknown, fallback: boolean): boolean {
  if (typeof value === 'boolean') return value
  if (typeof value === 'number') return value !== 0
  if (typeof value === 'string') {
    const lower = value.trim().toLowerCase()
    if (lower === '1' || lower === 'true' || lower === 'yes') return true
    if (lower === '0' || lower === 'false' || lower === 'no') return false
  }
  return fallback
}

function normalizeEventsConfig(data: any): EventsConfig {
  return {
    enabled: eventsFlag(data?.enabled, false),
    poll_interval: eventsInt(data?.poll_interval, 2),
    on_battery_delay: eventsInt(data?.on_battery_delay, 120),
    on_line_delay: eventsInt(data?.on_line_delay, 0),
    hook_timeout: eventsInt(data?.hook_timeout, 120),
    low_battery_enabled: eventsFlag(data?.low_battery_enabled, true),
    low_battery_charge: eventsInt(data?.low_battery_charge, 20),
    low_battery_delay: eventsInt(data?.low_battery_delay, 0),
    fire_on_start: eventsFlag(data?.fire_on_start, false),
    ups_name: String(data?.ups_name ?? 'ups')
  }
}

/** 开发模式（无路由器）下的默认示例脚本 */
const DEFAULT_HOOK_CONTENT: Record<HookName, string> = {
  'on-battery':
    '#!/bin/sh\n' +
    '# on-battery 默认示例：只记录日志，不会真的关机\n' +
    'logger -t ups-hook "on-battery: ups=$UPS_NAME status=$UPS_STATUS charge=$UPS_CHARGE" 2>/dev/null || true\n' +
    'exit 0\n',
  'on-line':
    '#!/bin/sh\n' +
    '# on-line 默认示例：只记录日志；来电 WoL 示例见路由器上的默认文件\n' +
    'logger -t ups-hook "on-line: ups=$UPS_NAME status=$UPS_STATUS" 2>/dev/null || true\n' +
    'exit 0\n',
  'on-lowbattery':
    '#!/bin/sh\n' +
    '# on-lowbattery 默认示例：只记录日志，强制关机由用户脚本决定\n' +
    'logger -t ups-hook "on-lowbattery: ups=$UPS_NAME charge=$UPS_CHARGE" 2>/dev/null || true\n' +
    'exit 0\n'
}

const HOOK_NAMES: HookName[] = ['on-battery', 'on-line', 'on-lowbattery']

function normalizeHookFile(data: any): HookFile {
  return {
    path: String(data?.path ?? ''),
    exists: Boolean(data?.exists),
    executable: Boolean(data?.executable),
    content: String(data?.content ?? '')
  }
}

function normalizeHooksState(data: any): HooksState {
  const hooks = {} as Record<HookName, HookFile>
  const defaults = {} as Record<HookName, string>
  for (const name of HOOK_NAMES) {
    hooks[name] = normalizeHookFile(data?.hooks?.[name])
    defaults[name] = String(data?.defaults?.[name] ?? DEFAULT_HOOK_CONTENT[name])
  }
  return { hooks, defaults }
}

function normalizeEventLogEntry(data: any): EventLogEntry | null {
  if (typeof data !== 'object' || data === null) return null
  const ts = eventsInt(data.ts, 0)
  if (ts <= 0) return null
  return {
    ts,
    event: String(data.event ?? ''),
    status: String(data.status ?? ''),
    charge: typeof data.charge === 'number' ? data.charge : null,
    exit: eventsInt(data.exit, 0),
    duration: eventsInt(data.duration, 0),
    timeout: Boolean(data.timeout),
    hook: String(data.hook ?? '')
  }
}

function normalizeSshKey(data: any): SshKeyInfo {
  return {
    exists: Boolean(data?.exists),
    public: String(data?.public ?? ''),
    fingerprint: String(data?.fingerprint ?? '')
  }
}

export const eventsApi = {
  /** 读取 /etc/config/ups_monitor 的 events 段 */
  async getConfig(): Promise<EventsConfig> {
    try {
      const response = await api.get(EVENTS_CONFIG_URL)
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('电源事件配置接口返回格式错误')
      return normalizeEventsConfig(response.data)
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Events config API unreachable, using defaults', error)
        return { ...DEFAULT_EVENTS_CONFIG }
      }
      throw new Error('无法读取电源事件配置，请确认已登录 LuCI')
    }
  },

  async saveConfig(config: EventsConfig): Promise<{ success: boolean; message?: string; error?: string }> {
    try {
      const response = await api.post(EVENTS_SAVE_URL, config, {
        headers: { 'Content-Type': 'application/json' }
      })
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('保存接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Events save API unreachable, simulating success', error)
        return { success: true, message: '电源事件设置已保存（模拟）' }
      }
      throw new Error('保存电源事件配置失败，请确认已登录 LuCI')
    }
  },

  /** 三个 hook 的当前内容 + 随包默认示例 */
  async getHooks(): Promise<HooksState> {
    try {
      const response = await api.get(HOOKS_URL)
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('脚本接口返回格式错误')
      return normalizeHooksState(response.data)
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Hooks API unreachable, using defaults', error)
        const hooks = {} as Record<HookName, HookFile>
        const defaults = {} as Record<HookName, string>
        for (const name of HOOK_NAMES) {
          defaults[name] = DEFAULT_HOOK_CONTENT[name]
          hooks[name] = {
            path: '/etc/ups-monitor/hooks/' + name + '.sh',
            exists: false,
            executable: false,
            content: DEFAULT_HOOK_CONTENT[name]
          }
        }
        return { hooks, defaults }
      }
      throw new Error('无法读取电源事件脚本，请确认已登录 LuCI')
    }
  },

  async saveHook(
    name: HookName,
    content: string
  ): Promise<{ success: boolean; message?: string; error?: string }> {
    try {
      const response = await api.post(
        HOOK_SAVE_URL,
        { name, content },
        { headers: { 'Content-Type': 'application/json' } }
      )
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('保存脚本接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Hook save API unreachable, simulating success', error)
        return { success: true, message: '脚本已保存（模拟）' }
      }
      throw new Error('保存脚本失败，请确认已登录 LuCI')
    }
  },

  /** sh -n 语法检查（检查编辑器中尚未保存的内容） */
  async checkHook(
    name: HookName,
    content: string
  ): Promise<{ success: boolean; message?: string; error?: string }> {
    try {
      const response = await api.post(
        HOOK_CHECK_URL,
        { name, content },
        { headers: { 'Content-Type': 'application/json' } }
      )
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('语法检查接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Hook check API unreachable, simulating success', error)
        return { success: true, message: '语法检查通过（模拟）' }
      }
      throw new Error('语法检查失败，请确认已登录 LuCI')
    }
  },

  /** 最近 50 条事件日志（/tmp/ups-monitor/events.jsonl） */
  async getLog(): Promise<EventLogEntry[]> {
    try {
      const response = await api.get(EVENTS_LOG_URL)
      if (typeof response.data !== 'object' || !Array.isArray(response.data.events))
        throw new Error('事件日志接口返回格式错误')
      return (response.data.events as unknown[])
        .map((item) => normalizeEventLogEntry(item))
        .filter((item): item is EventLogEntry => item !== null)
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('Events log API unreachable, using empty log', error)
        return []
      }
      throw new Error('无法读取事件日志，请确认已登录 LuCI')
    }
  }
}

export interface SshKeyResult {
  success: boolean
  exists?: boolean
  public?: string
  fingerprint?: string
  message?: string
  error?: string
}

export const sshKeyApi = {
  /** 只返回公钥与指纹，私钥永远不离开路由器 */
  async get(): Promise<SshKeyInfo> {
    try {
      const response = await api.get(SSH_KEY_GET_URL)
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('SSH 密钥接口返回格式错误')
      return normalizeSshKey(response.data)
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('SSH key API unreachable, using empty state', error)
        return { exists: false, public: '', fingerprint: '' }
      }
      throw new Error('无法读取 SSH 密钥状态，请确认已登录 LuCI')
    }
  },

  async generate(): Promise<SshKeyResult> {
    try {
      const response = await api.post(SSH_KEY_GENERATE_URL, {}, {
        headers: { 'Content-Type': 'application/json' }
      })
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('生成密钥接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('SSH key generate API unreachable, simulating success', error)
        return {
          success: true,
          public: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoKeyForDevelopmentOnly',
          fingerprint: 'SHA256:demo-fingerprint',
          message: 'SSH 私钥已生成（模拟）'
        }
      }
      throw new Error('生成 SSH 密钥失败，请确认已登录 LuCI')
    }
  },

  async upload(privateKey: string): Promise<SshKeyResult> {
    try {
      const response = await api.post(
        SSH_KEY_UPLOAD_URL,
        { private_key: privateKey },
        { headers: { 'Content-Type': 'application/json' } }
      )
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('上传密钥接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('SSH key upload API unreachable, simulating success', error)
        return { success: true, message: 'SSH 私钥已上传（模拟）' }
      }
      throw new Error('上传 SSH 密钥失败，请确认已登录 LuCI')
    }
  },

  async uploadBase64(privateKeyBase64: string): Promise<SshKeyResult> {
    try {
      const response = await api.post(
        SSH_KEY_UPLOAD_URL,
        { private_key_base64: privateKeyBase64 },
        { headers: { 'Content-Type': 'application/json' } }
      )
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('上传密钥接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('SSH key upload API unreachable, simulating success', error)
        return { success: true, message: 'SSH 私钥已上传（模拟）' }
      }
      throw new Error('上传 SSH 密钥失败，请确认已登录 LuCI')
    }
  },

  async remove(): Promise<SshKeyResult> {
    try {
      const response = await api.post(SSH_KEY_DELETE_URL, {}, {
        headers: { 'Content-Type': 'application/json' }
      })
      if (typeof response.data !== 'object' || response.data === null)
        throw new Error('删除密钥接口返回格式错误')
      return response.data
    } catch (error) {
      if (import.meta.env.DEV) {
        console.warn('SSH key delete API unreachable, simulating success', error)
        return { success: true, message: 'SSH 私钥已删除（模拟）' }
      }
      throw new Error('删除 SSH 密钥失败，请确认已登录 LuCI')
    }
  }
}
