export type FeedbackType = 'success' | 'error' | 'info' | 'warning'

/** 页面内统一的操作反馈信息 */
export interface FeedbackMessage {
  type: FeedbackType
  /** 一句话说明结果，例如“蜂鸣器已切换为：已关闭（静音）” */
  title: string
  /** 补充说明，例如状态变化明细、原始错误信息 */
  lines?: string[]
}
