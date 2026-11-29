import { ref } from 'vue'

/** 二次确认弹窗的配置项 */
export interface ConfirmDialogOptions {
  title: string
  message: string
  details?: string[]
  confirmText?: string
  cancelText?: string
  danger?: boolean
}

/**
 * 轻量的 Promise 风格确认弹窗状态。
 * 用法：const { state, confirm, settle } = useConfirm()
 *   if (!(await confirm({...}))) return
 */
export function useConfirm() {
  const state = ref<ConfirmDialogOptions | null>(null)
  let resolver: ((confirmed: boolean) => void) | null = null

  function confirm(options: ConfirmDialogOptions): Promise<boolean> {
    // 同一时间只允许一个确认框，旧的视为取消
    if (resolver) {
      resolver(false)
      resolver = null
    }
    state.value = options
    return new Promise<boolean>((resolve) => {
      resolver = resolve
    })
  }

  function settle(confirmed: boolean): void {
    const resolve = resolver
    resolver = null
    state.value = null
    resolve?.(confirmed)
  }

  return { state, confirm, settle }
}
