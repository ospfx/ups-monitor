import type {
  BatteryTestState,
  BeeperState,
  UPSCommand,
  UPSStatus
} from '@/types/ups'

/** 状态展示所需的文案、图标与配色 */
export interface StateMeta {
  label: string
  shortLabel: string
  icon: string
  desc: string
  textClass: string
  dotClass: string
  badgeClass: string
}

const BEEPER_META: Record<BeeperState, StateMeta> = {
  enabled: {
    label: '已开启',
    shortLabel: '开启',
    icon: '🔔',
    desc: '告警时会发出提示音',
    textClass: 'text-green-400',
    dotClass: 'bg-green-400',
    badgeClass: 'border-green-500/40 bg-green-500/10 text-green-400'
  },
  disabled: {
    label: '已关闭（静音）',
    shortLabel: '静音',
    icon: '🔕',
    desc: '告警提示音已静音',
    textClass: 'text-gray-300',
    dotClass: 'bg-gray-400',
    badgeClass: 'border-gray-500/40 bg-gray-500/10 text-gray-300'
  },
  unknown: {
    label: '未知',
    shortLabel: '未知',
    icon: '🔔',
    desc: 'UPS 未上报蜂鸣器状态',
    textClass: 'text-gray-400',
    dotClass: 'bg-gray-500',
    badgeClass: 'border-gray-600/40 bg-gray-600/10 text-gray-400'
  }
}

const BATTERY_TEST_META: Record<BatteryTestState, StateMeta> = {
  in_progress: {
    label: '测试中',
    shortLabel: '测试中',
    icon: '🧪',
    desc: '电池测试正在进行，请勿断电',
    textClass: 'text-accent-cyan',
    dotClass: 'bg-accent-cyan animate-pulse',
    badgeClass: 'border-cyan-500/40 bg-cyan-500/10 text-accent-cyan'
  },
  passed: {
    label: '通过',
    shortLabel: '通过',
    icon: '✅',
    desc: '最近一次电池测试通过',
    textClass: 'text-green-400',
    dotClass: 'bg-green-400',
    badgeClass: 'border-green-500/40 bg-green-500/10 text-green-400'
  },
  failed: {
    label: '失败',
    shortLabel: '失败',
    icon: '⛔',
    desc: '最近一次电池测试未通过，请检查电池',
    textClass: 'text-red-400',
    dotClass: 'bg-red-400',
    badgeClass: 'border-red-500/40 bg-red-500/10 text-red-400'
  },
  not_tested: {
    label: '未测试',
    shortLabel: '未测试',
    icon: '🔋',
    desc: '尚未执行电池测试',
    textClass: 'text-gray-400',
    dotClass: 'bg-gray-500',
    badgeClass: 'border-gray-600/40 bg-gray-600/10 text-gray-400'
  },
  unknown: {
    label: '未知',
    shortLabel: '未知',
    icon: '🧪',
    desc: 'UPS 未上报测试结果',
    textClass: 'text-gray-400',
    dotClass: 'bg-gray-500',
    badgeClass: 'border-gray-600/40 bg-gray-600/10 text-gray-400'
  },
  unsupported: {
    label: '不支持上报',
    shortLabel: '不支持',
    icon: '🚫',
    desc: '该 UPS 驱动未提供测试结果回读',
    textClass: 'text-gray-400',
    dotClass: 'bg-gray-500',
    badgeClass: 'border-gray-600/40 bg-gray-600/10 text-gray-400'
  }
}

export function beeperMeta(state: BeeperState): StateMeta {
  return BEEPER_META[state]
}

export function batteryTestMeta(state: BatteryTestState): StateMeta {
  return BATTERY_TEST_META[state]
}

/** 根据 UPS 状态解析蜂鸣器状态，字段缺失时返回 unknown */
export function beeperStateOf(status: UPSStatus | null | undefined): BeeperState {
  const raw = status?.beeper?.status
  if (!raw) return 'unknown'
  const value = String(raw).trim().toLowerCase()
  if (value === 'enabled' || value === 'on') return 'enabled'
  if (value === 'disabled' || value === 'off' || value === 'muted') return 'disabled'
  return 'unknown'
}

/**
 * 根据 UPS 状态解析电池测试结果，兼容不同厂商的 result 文案。
 *
 * - ups.status 里的 TEST 标记最可靠：部分驱动（如 blazer_usb）根本不实现
 *   ups.test.result，但测试时仍会上报 'OL TEST' / 'OB TEST'。
 * - result 为空且 supported === false 表示驱动未提供该变量，此时结果无法回读，
 *   返回 'unsupported' 而不是含糊的 'unknown'。
 */
export function batteryTestStateOf(status: UPSStatus | null | undefined): BatteryTestState {
  const rawStatus = status?.statusRaw
  if (typeof rawStatus === 'string' && /(^|\s)TEST(\s|$)/i.test(rawStatus)) return 'in_progress'

  const supported = status?.test?.supported
  const raw = status?.test?.result

  if (!raw || !String(raw).trim()) {
    if (supported === false) return 'unsupported'
    return 'unknown'
  }

  const value = String(raw).trim().toLowerCase()
  if (value.includes('in progress')) return 'in_progress'
  if (value.includes('failed')) return 'failed'
  if (value.includes('passed')) return 'passed'
  if (value.includes('no test') || value.includes('not tested') || value.includes('none')) return 'not_tested'
  return 'unknown'
}

export function powerStatusLabel(status: UPSStatus['status'] | null | undefined): string {
  switch (status) {
    case 'online':
      return '市电正常'
    case 'onbatt':
      return '电池供电'
    case 'offline':
      return '离线'
    default:
      return '未知'
  }
}

export function beeperToggleHint(state: BeeperState): string {
  switch (state) {
    case 'enabled':
      return '点击后切换为静音'
    case 'disabled':
      return '点击后恢复提示音'
    default:
      return '当前状态未知，点击尝试切换'
  }
}

/* ------------------------------------------------------------------ */
/* 命令中文化、分类与风险评估                                            */
/* ------------------------------------------------------------------ */

export type CommandCategory = 'test' | 'power' | 'beeper' | 'maintenance' | 'other'

export interface CommandCategoryMeta {
  key: CommandCategory
  title: string
  icon: string
  hint: string
}

export const COMMAND_CATEGORIES: ReadonlyArray<CommandCategoryMeta> = [
  { key: 'test', title: '测试与校准', icon: '🧪', hint: '测试与校准类命令，可能影响电池或设备状态。' },
  { key: 'power', title: '供电与输出', icon: '⚡', hint: '供电与输出类命令，可能中断 UPS 输出。' },
  { key: 'beeper', title: '蜂鸣器与面板', icon: '🔔', hint: '蜂鸣器与面板类命令，影响提示音或指示灯。' },
  { key: 'maintenance', title: '驱动维护', icon: '🛠️', hint: '驱动维护类命令，可能短暂中断监控。' },
  { key: 'other', title: '其他命令', icon: '⚙️', hint: 'UPS 厂商提供的其他命令。' }
]

interface KnownCommand {
  title: string
  description: string
  caution?: boolean
}

const KNOWN_COMMANDS: Record<string, KnownCommand> = {
  'beeper.toggle': { title: '切换蜂鸣器', description: '在提示音开启与静音之间切换。' },
  'beeper.on': { title: '开启蜂鸣器', description: '恢复 UPS 告警与按键提示音。' },
  'beeper.enable': { title: '开启蜂鸣器', description: '恢复 UPS 告警与按键提示音。' },
  'beeper.off': { title: '关闭蜂鸣器', description: '静音 UPS 告警与按键提示音。', caution: true },
  'beeper.disable': { title: '关闭蜂鸣器', description: '静音 UPS 告警与按键提示音。', caution: true },
  'beeper.mute': { title: '静音蜂鸣器', description: '临时静音正在响的告警提示音。', caution: true },
  'test.battery.start': {
    title: '启动完整电池测试',
    description: '让 UPS 切换到电池供电进行放电检查，用于评估电池容量。',
    caution: true
  },
  'test.battery.start.quick': { title: '快速电池测试', description: '短时检查电池是否正常，通常几秒内完成，不影响供电。' },
  'test.battery.start.deep': { title: '深度电池测试', description: '长时间放电测试电池容量，期间由电池供电。', caution: true },
  'test.battery.stop': { title: '停止电池测试', description: '立即终止正在进行的电池测试，恢复市电供电。' },
  'test.panel.start': { title: '前面板自检', description: '触发 UPS 前面板指示灯与告警测试。' },
  'test.panel.stop': { title: '停止前面板自检', description: '结束正在进行的前面板自检。' },
  'test.failure.start': { title: '模拟故障测试', description: '模拟 UPS 故障，用于验证告警与关机流程。', caution: true },
  'test.failure.stop': { title: '停止模拟故障', description: '结束模拟的 UPS 故障状态。' },
  'calibrate.start': { title: '开始电池校准', description: '放电并校准电池电量计，耗时较长，期间由电池供电。', caution: true },
  'calibrate.stop': { title: '停止电池校准', description: '中止正在进行的电池校准。' },
  'load.off': { title: '立即关闭负载输出', description: '马上切断 UPS 输出供电，所连设备会断电。' },
  'load.off.delay': { title: '延时关闭负载输出', description: '在设定延时后切断 UPS 输出供电。' },
  'shutdown.return': { title: '关闭输出（市电恢复后重启）', description: '切断 UPS 输出，市电恢复后自动重新供电。' },
  'shutdown.stayoff': { title: '关闭输出并保持关闭', description: '切断 UPS 输出且不再自动恢复，需要手动开启。' },
  'shutdown.reboot': { title: '重启 UPS 输出', description: '切断输出后重新接通，所连设备会重启。' },
  'shutdown.reboot.graceful': { title: '优雅重启 UPS 输出', description: '通知设备关机后再重启输出，对设备更安全。' },
  'driver.killpower': { title: '强制切断 UPS 输出', description: '在驱动层强制关闭输出，通常需要手动恢复。' },
  'driver.reload': { title: '重载驱动配置', description: '重新读取驱动配置，可能短暂中断监控。', caution: true },
  'driver.reload-or-error': { title: '重载驱动（出错返回）', description: '重载驱动配置，无法热应用时返回错误。', caution: true },
  'driver.reload-or-exit': { title: '重载驱动（不可用则退出）', description: '重载驱动配置，无法热应用时退出驱动以便重启。', caution: true },
  'shutdown.stop': { title: '取消关机', description: '取消正在进行的关机流程，UPS 保持当前输出。' },
  'shutdown.default': { title: '执行默认关机序列', description: '按驱动默认流程关闭 UPS 输出。' },
  'bypass.start': { title: '进入旁路模式', description: '市电直通负载，暂时失去 UPS 保护。' },
  'bypass.stop': { title: '退出旁路模式', description: '切回 UPS 逆变供电。', caution: true },
  'load.on': { title: '开启负载输出', description: '接通 UPS 输出供电（需 UPS 支持）。', caution: true },
  'load.on.delay': { title: '延时开启负载输出', description: '在设定延时后接通 UPS 输出供电。', caution: true }
}

function outletKnownCommand(name: string): KnownCommand | null {
  const loadMatch = /^outlet\.(\d+)\.(?:load\.)?(on|off)$/.exec(name)
  if (loadMatch) {
    const index = loadMatch[1]
    const on = loadMatch[2] === 'on'
    return on
      ? { title: `开启插座 ${index} 输出`, description: `接通第 ${index} 路插座输出。` }
      : { title: `关闭插座 ${index} 输出`, description: `切断第 ${index} 路插座输出，所连设备会断电。`, caution: true }
  }

  const shutdownMatch = /^outlet\.(\d+)\.shutdown\.(return|stayoff|reboot)$/.exec(name)
  if (shutdownMatch) {
    const index = shutdownMatch[1]
    const mode = shutdownMatch[2]
    const title = mode === 'stayoff'
      ? `关闭插座 ${index} 并保持关闭`
      : mode === 'reboot'
        ? `重启插座 ${index} 输出`
        : `关闭插座 ${index}（市电恢复后重启）`
    return { title, description: `控制第 ${index} 路插座输出的通断。`, caution: true }
  }

  return null
}

const TRANSLATED_DESCRIPTIONS: Record<string, string> = {
  'toggle the beeper': '切换蜂鸣器',
  'turn on the beeper': '开启蜂鸣器',
  'turn off the beeper': '关闭蜂鸣器',
  'start a battery test': '启动电池测试',
  'start a quick battery test': '启动快速电池测试',
  'start a deep battery test': '启动深度电池测试',
  'stop the battery test': '停止电池测试',
  'start a front panel test': '启动前面板自检',
  'turn off the load': '关闭负载输出',
  'turn on the load': '开启负载输出',
  'turn off the load and return when power is back': '关闭输出，市电恢复后重新供电',
  'turn off the load and stay off': '关闭输出并保持关闭',
  'reboot the ups': '重启 UPS',
  'start a battery calibration': '开始电池校准',
  'stop battery calibration': '停止电池校准',
  'abort battery calibration': '中止电池校准'
}

export interface CommandView {
  name: string
  title: string
  description: string
  rawDescription: string
  showRawDescription: boolean
  category: CommandCategory
  categoryTitle: string
  categoryIcon: string
  danger: boolean
  caution: boolean
  dangerNote?: string
  riskLevel: 'normal' | 'caution' | 'danger'
  riskLabel: string
  riskClass: string
}

export function commandCategoryOf(name: string): CommandCategory {
  const lower = name.trim().toLowerCase()
  if (lower.startsWith('test.') || lower.startsWith('calibrate.')) return 'test'
  if (lower.startsWith('driver.')) return lower.includes('killpower') ? 'power' : 'maintenance'
  if (
    lower.startsWith('shutdown.') ||
    lower.startsWith('load.') ||
    lower.startsWith('outlet.') ||
    lower.startsWith('bypass.') ||
    lower.includes('killpower')
  ) {
    return 'power'
  }
  if (lower.startsWith('beeper.') || lower.startsWith('panel.')) return 'beeper'
  return 'other'
}

export function categoryMetaOf(category: CommandCategory): CommandCategoryMeta {
  return (
    COMMAND_CATEGORIES.find((item) => item.key === category) ??
    COMMAND_CATEGORIES.find((item) => item.key === 'other')!
  )
}

/** 危险命令：可能直接造成输出断电或设备关机 */
export function isDangerousCommand(name: string): boolean {
  const lower = name.trim().toLowerCase()
  if (!lower) return false
  if (lower.startsWith('beeper.') || lower.startsWith('test.') || lower.startsWith('calibrate.')) return false
  if (lower === 'shutdown.stop' || lower === 'shutdown.cancel') return false
  if (lower.startsWith('driver.reload')) return false
  if (lower.startsWith('bypass.stop')) return false
  if (lower === 'load.on' || lower.startsWith('load.on.')) return false
  if (lower.includes('killpower')) return true
  if (lower.startsWith('shutdown.')) return !/^shutdown\.reboot/.test(lower)
  if (lower === 'load.off' || lower.startsWith('load.off.')) return true
  if (/^outlet\.\d+\./.test(lower) && /(off|shutdown)/.test(lower)) return true
  if (lower.includes('.shutdown.') || lower.endsWith('.shutdown')) return true
  return lower.startsWith('bypass.start')
}

/** 谨慎命令：可能中断监控或短暂影响输出，但不直接造成设备断电 */
export function isCautionCommand(name: string): boolean {
  const lower = name.trim().toLowerCase()
  if (!lower) return false
  if (/^shutdown\.reboot/.test(lower)) return true
  if (/^load\.on/.test(lower)) return true
  if (/^bypass\.stop/.test(lower)) return true
  if (/^calibrate\./.test(lower)) return true
  if (/^driver\.reload/.test(lower)) return true
  if (/^test\.battery\.start(\.deep)?$/.test(lower)) return true
  if (/^test\.failure\.start$/.test(lower)) return true
  if (/^outlet\.\d+\.(load\.)?on$/.test(lower)) return true
  return false
}

export function dangerNoteFor(name: string): string {
  const lower = name.trim().toLowerCase()
  if (lower.includes('killpower')) return '强制切断 UPS 输出供电，所连设备会立即断电，通常需要手动重启 UPS。'
  if (lower.includes('shutdown.stayoff')) return '立即切断 UPS 输出，所连设备断电且不会自动恢复供电。'
  if (lower.includes('shutdown.reboot.graceful')) return '中断输出后重新接通，所连设备会安全重启。'
  if (lower.includes('shutdown.reboot')) return '切断输出后重新接通，所连设备会重启。'
  if (lower.includes('shutdown.return')) return '切断 UPS 输出，所连设备会断电，市电恢复后才会重新供电。'
  if (lower.includes('load.off')) return '关闭 UPS 输出供电，所连设备会立即断电。'
  if (/^outlet\.\d+\./.test(lower) && lower.includes('off')) return '关闭对应插座输出，接入该插座的设备会断电。'
  return '该命令可能中断 UPS 输出供电或影响所连设备，请确认已做好准备。'
}

function translatedDescription(raw: string): string | null {
  const normalized = raw.trim().toLowerCase()
  return TRANSLATED_DESCRIPTIONS[normalized] ?? null
}

export function commandViewOf(command: UPSCommand): CommandView {
  const lower = command.name.trim().toLowerCase()
  const known = KNOWN_COMMANDS[lower] ?? outletKnownCommand(lower)
  const category = commandCategoryOf(command.name)
  const categoryMeta = categoryMetaOf(category)
  const danger = isDangerousCommand(command.name)
  const caution = !danger && Boolean(known?.caution || isCautionCommand(command.name))
  const rawDescription = (command.description || '').trim()
  const translated = translatedDescription(rawDescription)

  let title: string
  let description: string
  let showRawDescription = false

  if (known) {
    title = known.title
    description = known.description
  } else if (translated) {
    title = translated
    description = `${categoryMeta.hint} 该命令由 UPS 厂商提供。`
  } else if (rawDescription) {
    title = command.name
    description = `${categoryMeta.hint} 该命令暂无中文说明。`
    showRawDescription = true
  } else {
    title = command.name
    description = `${categoryMeta.hint} 该命令没有提供说明。`
  }

  const riskLevel = danger ? 'danger' : caution ? 'caution' : 'normal'
  const riskLabel = danger ? '危险' : caution ? '谨慎' : '常规'
  const riskClass = danger
    ? 'border-red-500/50 bg-red-500/10 text-red-400'
    : caution
      ? 'border-yellow-500/50 bg-yellow-500/10 text-yellow-400'
      : 'border-gray-600/50 bg-gray-600/10 text-gray-400'

  return {
    name: command.name,
    title,
    description,
    rawDescription,
    showRawDescription,
    category,
    categoryTitle: categoryMeta.title,
    categoryIcon: categoryMeta.icon,
    danger,
    caution,
    dangerNote: danger ? dangerNoteFor(command.name) : undefined,
    riskLevel,
    riskLabel,
    riskClass
  }
}

export interface CommandGroup extends CommandCategoryMeta {
  commands: CommandView[]
}

/** 按用途把“更多命令”分组，并排除已在专用按钮中展示的命令 */
export function groupCommands(commands: UPSCommand[], excludedNames: string[]): CommandGroup[] {
  const excluded = new Set(excludedNames)
  const groups = new Map<CommandCategory, CommandGroup>()
  for (const meta of COMMAND_CATEGORIES) {
    groups.set(meta.key, { ...meta, commands: [] })
  }

  for (const command of commands) {
    if (excluded.has(command.name)) continue
    const view = commandViewOf(command)
    groups.get(view.category)?.commands.push(view)
  }

  return COMMAND_CATEGORIES
    .map((meta) => groups.get(meta.key))
    .filter((group): group is CommandGroup => Boolean(group && group.commands.length > 0))
}

/* ------------------------------------------------------------------ */
/* 错误信息与结果说明                                                    */
/* ------------------------------------------------------------------ */

/** 把 NUT / 后端的英文错误转换成可读的中文提示 */
export function friendlyCommandError(raw?: string): string {
  const text = (raw ?? '').trim()
  if (!text) return '命令执行失败，UPS 未返回错误信息，请查看路由器系统日志。'

  const mappings: Array<[RegExp, string]> = [
    [/ACCESS-DENIED/i, '权限不足：当前 NUT 用户没有执行该命令的权限。'],
    [/UNKNOWN-COMMAND/i, '此 UPS 不支持该命令。'],
    [/INSTCMDS-NOT-SUPPORTED/i, '此 UPS 未提供即时命令功能。'],
    [/DATA-STALE/i, 'UPS 数据已过期，请检查 NUT 驱动与连接。'],
    [/DRIVER-NOT-CONNECTED/i, 'UPS 驱动未连接，请检查驱动状态。'],
    [/INVALID-ARGUMENT/i, '命令参数无效。'],
    [/ALREADY-SET/i, '当前状态已是目标状态，无需重复执行。'],
    [/Failed to execute command/i, '无法执行命令：与 UPS 的通信可能已中断。'],
    [/Invalid command name/i, '命令名称无效。']
  ]

  for (const [pattern, message] of mappings) {
    if (pattern.test(text)) return message
  }

  return text.toUpperCase().startsWith('ERR')
    ? `UPS 返回错误：${text.replace(/^ERR\s*/i, '')}`
    : text
}

/** 命令成功时后端可能只返回 “OK”，转换成更明确的说明 */
export function readableBackendMessage(raw?: string): string | null {
  const text = (raw ?? '').trim()
  if (!text) return null
  if (/^ok$/i.test(text)) return 'UPS 已确认执行该命令。'
  return `UPS 返回：${text}`
}

/* ------------------------------------------------------------------ */
/* 状态快照与变化描述                                                   */
/* ------------------------------------------------------------------ */

export interface ControlSnapshot {
  power: UPSStatus['status']
  beeper: BeeperState
  test: BatteryTestState
  /** false 表示驱动未提供 ups.test.result，无法确认测试结果 */
  testSupported?: boolean
  alarm: string
  charge: number
}

export function takeSnapshot(status: UPSStatus | null | undefined): ControlSnapshot | null {
  if (!status) return null
  return {
    power: status.status,
    beeper: beeperStateOf(status),
    test: batteryTestStateOf(status),
    testSupported: status.test?.supported,
    alarm: (status.alarm ?? '').trim(),
    charge: status.battery.charge
  }
}

export function describeStatusChanges(
  before: ControlSnapshot | null,
  after: ControlSnapshot | null
): string[] {
  if (!before || !after) return []
  const changes: string[] = []

  if (before.beeper !== after.beeper) {
    changes.push(`蜂鸣器：${beeperMeta(before.beeper).label} → ${beeperMeta(after.beeper).label}`)
  }
  if (before.test !== after.test) {
    changes.push(`电池测试：${batteryTestMeta(before.test).label} → ${batteryTestMeta(after.test).label}`)
  }
  if (before.power !== after.power) {
    changes.push(`供电状态：${powerStatusLabel(before.power)} → ${powerStatusLabel(after.power)}`)
  }
  if (before.alarm !== after.alarm) {
    changes.push(after.alarm ? `新增告警：${after.alarm}` : '告警已清除')
  }
  if (before.charge !== after.charge) {
    changes.push(`电池电量：${before.charge}% → ${after.charge}%`)
  }

  return changes
}
