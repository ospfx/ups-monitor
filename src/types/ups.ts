export type BeeperState = 'enabled' | 'disabled' | 'unknown'

export type BatteryTestState = 'in_progress' | 'passed' | 'failed' | 'not_tested' | 'unknown'

export interface UPSStatus {
  name: string
  status: 'online' | 'onbatt' | 'offline' | 'unknown'
  battery: {
    charge: number
    runtime: number
    voltage: number
    temperature?: number
  }
  input: {
    voltage: number
    frequency: number
  }
  output: {
    voltage: number
    frequency: number
    load: number
    power: number
  }
  device: {
    manufacturer: string
    model: string
    serial?: string
    type?: string
  }
  /** 蜂鸣器状态（后端新增字段，旧版本可能缺失） */
  beeper?: {
    status?: string
  }
  /** 电池测试结果（后端新增字段，旧版本可能缺失） */
  test?: {
    result?: string
  }
  /** UPS 当前告警文本，空字符串表示无告警（后端新增字段） */
  alarm?: string
  lastUpdate: number
}

export interface UPSVariable {
  name: string
  value: string
  description?: string
}

export interface UPSCommand {
  name: string
  description: string
}

export interface CommandResult {
  success: boolean
  message?: string
  error?: string
}
