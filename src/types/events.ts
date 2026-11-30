/** 电源事件守护进程（ups-eventd）的配置，保存在 /etc/config/ups_monitor 的 events 段 */
export interface EventsConfig {
  enabled: boolean
  /** 轮询 upsc 的间隔（秒） */
  poll_interval: number
  /** 市电丢失后等待多久再确认并执行 on-battery（秒） */
  on_battery_delay: number
  /** 市电恢复后等待多久再确认并执行 on-line（秒） */
  on_line_delay: number
  /** 单个 hook 的最长运行时间（秒），超时会杀掉进程 */
  hook_timeout: number
  /** 是否启用低电量事件 */
  low_battery_enabled: boolean
  /** battery.charge 低于等于该值视为低电量（%） */
  low_battery_charge: number
  /** 检测到低电量后等待多久执行 on-lowbattery（秒） */
  low_battery_delay: number
  /** 守护进程启动时已在电池模式，是否也触发 on-battery */
  fire_on_start: boolean
  ups_name: string
}

export type HookName = 'on-battery' | 'on-line' | 'on-lowbattery'

export interface HookFile {
  path: string
  exists: boolean
  executable: boolean
  content: string
}

/** get-hooks 返回：当前 hook 内容和随包安装的默认示例 */
export interface HooksState {
  hooks: Record<HookName, HookFile>
  defaults: Record<HookName, string>
}

/** events.jsonl 中的一行 */
export interface EventLogEntry {
  ts: number
  event: string
  status: string
  charge: number | null
  exit: number
  duration: number
  timeout: boolean
  hook: string
}

/** get-ssh-key 返回，私钥永远不会返回给前端 */
export interface SshKeyInfo {
  exists: boolean
  public: string
  fingerprint: string
}
