export type BeeperState = 'enabled' | 'disabled' | 'unknown'

export type BatteryTestState =
  | 'in_progress'
  | 'passed'
  | 'failed'
  | 'not_tested'
  | 'unknown'
  /** 驱动未提供 ups.test.result，无法回读测试结果 */
  | 'unsupported'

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
  /** 蜂鸣器状态（后端新增字段，旧版本可能缺失；supported=false 表示驱动未提供 ups.beeper.status） */
  beeper?: {
    status?: string
    supported?: boolean
  }
  /** 电池测试结果（后端新增字段，旧版本可能缺失；supported=false 表示驱动未提供 ups.test.result） */
  test?: {
    result?: string
    supported?: boolean
  }
  /** upsc 返回的原始 ups.status，例如 'OL TEST'（后端新增字段） */
  statusRaw?: string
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

/* ------------------------------------------------------------------ */
/* 电池容量评估（手动记录的估算值，由用户自行触发深放/断电放电）            */
/* ------------------------------------------------------------------ */

/** 正在进行的容量评估记录 */
export interface CapacityActive {
  start_ts: number
  ups: string
  load_w: number
  efficiency: number
  nominal_ah: number
  nominal_wh: number
  start_voltage: number
  start_charge: number
}

/** 已完成的容量评估记录（后端计算的平均值，均为估算） */
export interface CapacityRecord extends CapacityActive {
  end_ts: number
  duration_s: number
  end_voltage: number
  end_charge: number
  output_wh: number
  battery_wh: number
  avg_voltage: number
  capacity_ah: number
  percent_ah: number
  percent_wh: number
}

/** capacity-history 接口返回的结构 */
export interface CapacityState {
  active: CapacityActive | null
  history: CapacityRecord[]
}

/** capacity-start 的请求参数 */
export interface CapacityStartInput {
  load_w: number
  nominal_ah?: number
  nominal_wh?: number
  efficiency?: number
}
