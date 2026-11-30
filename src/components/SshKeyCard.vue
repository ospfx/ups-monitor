<script setup lang="ts">
import { onMounted, onUnmounted, ref } from 'vue'
import { sshKeyApi } from '@/api/ups'
import type { SshKeyInfo } from '@/types/events'
import type { FeedbackMessage } from '@/types/ui'
import ConfirmDialog from '@/components/ConfirmDialog.vue'
import FeedbackBanner from '@/components/FeedbackBanner.vue'
import { useConfirm, type ConfirmDialogOptions } from '@/composables/useConfirm'

const KEY_PATH = '/etc/ups-monitor/id_ed25519'

const { state: confirmState, confirm: askConfirm, settle: settleConfirm } = useConfirm()

const loading = ref(false)
const busy = ref<'generate' | 'upload' | 'delete' | null>(null)
const message = ref<FeedbackMessage | null>(null)
const keyInfo = ref<SshKeyInfo>({ exists: false, public: '', fingerprint: '' })
const showUpload = ref(false)
const uploadText = ref('')
const uploadBase64 = ref('')
const uploadFileName = ref('')
const copyState = ref<'idle' | 'ok' | 'fail'>('idle')

let copyTimer: number | null = null

onMounted(() => {
  void load()
})

onUnmounted(() => {
  if (copyTimer !== null) window.clearTimeout(copyTimer)
})

async function load() {
  loading.value = true
  try {
    keyInfo.value = await sshKeyApi.get()
  } catch (error) {
    message.value = { type: 'error', title: '读取 SSH 密钥失败', lines: [errorText(error)] }
  } finally {
    loading.value = false
  }
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : '未知错误，请稍后重试。'
}

async function generateKey() {
  if (busy.value) return

  const options: ConfirmDialogOptions = {
    title: '生成新的 SSH 密钥？',
    message: '将用 dropbearkey 生成 ed25519 私钥并保存到 ' + KEY_PATH + '，同时把现有私钥备份为 .bak。',
    details: [
      '现有私钥（若有）会移动到 ' + KEY_PATH + '.bak，旧 .bak 会被覆盖',
      '私钥仅保存在路由器上，不会回显到网页',
      '生成后可复制公钥部署到目标主机'
    ],
    confirmText: '生成密钥',
    danger: true
  }
  if (!(await askConfirm(options))) return

  busy.value = 'generate'
  message.value = { type: 'info', title: '正在生成 SSH 密钥…', lines: ['正在调用 dropbearkey 生成 ed25519 私钥。'] }

  try {
    const result = await sshKeyApi.generate()
    if (!result.success) {
      message.value = {
        type: 'error',
        title: '生成 SSH 密钥失败',
        lines: [result.error || '请确认路由器已安装 dropbear 并查看系统日志。']
      }
      return
    }
    message.value = {
      type: 'success',
      title: 'SSH 密钥已生成',
      lines: [result.message || '公钥已更新，可复制到目标主机。']
    }
    showUpload.value = false
    uploadText.value = ''
    uploadBase64.value = ''
    uploadFileName.value = ''
    await load()
  } catch (error) {
    message.value = { type: 'error', title: '生成 SSH 密钥失败', lines: [errorText(error)] }
  } finally {
    busy.value = null
  }
}

function toggleUpload() {
  showUpload.value = !showUpload.value
  if (!showUpload.value) {
    uploadText.value = ''
    uploadBase64.value = ''
    uploadFileName.value = ''
  }
}

async function handleFileChange(event: Event) {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0]
  if (!file) return

  try {
    // Dropbear private keys are binary; read the raw bytes and transport them
    // as base64 so the HTTP JSON body does not corrupt NUL/0xff bytes.
    const buffer = await file.arrayBuffer()
    const bytes = new Uint8Array(buffer)
    let binary = ''
    const chunk = 0x8000

    for (let i = 0; i < bytes.length; i += chunk)
      binary += String.fromCharCode.apply(null, Array.from(bytes.subarray(i, i + chunk)))

    uploadBase64.value = btoa(binary)
    uploadText.value = ''
    uploadFileName.value = file.name
    message.value = {
      type: 'info',
      title: '已读取私钥文件：' + file.name,
      lines: [file.size + ' 字节；将按二进制文件（base64）上传，确认后点击“上传私钥”。']
    }
  } catch (error) {
    message.value = { type: 'error', title: '读取私钥文件失败', lines: [errorText(error)] }
  } finally {
    input.value = ''
  }
}

async function uploadKey() {
  if (busy.value) return

  const base64 = uploadBase64.value
  const text = uploadText.value

  if (!base64 && !text.trim()) {
    message.value = { type: 'warning', title: '请先粘贴或选择私钥文件' }
    return
  }

  const options: ConfirmDialogOptions = {
    title: '上传 SSH 私钥？',
    message: '私钥内容会经局域网 HTTP 明文发送到路由器，并覆盖 ' + KEY_PATH + '。',
    details: [
      '仅支持 Dropbear 格式私钥，OpenSSH 私钥会被拒绝',
      '现有私钥会备份为 ' + KEY_PATH + '.bak',
      '上传后私钥不会回显，建议只在可信局域网内操作'
    ],
    confirmText: '上传'
  }
  if (!(await askConfirm(options))) return

  busy.value = 'upload'
  message.value = { type: 'info', title: '正在验证并保存私钥…', lines: ['正在用 dropbearkey -y 校验私钥格式。'] }

  try {
    const result = base64 ? await sshKeyApi.uploadBase64(base64) : await sshKeyApi.upload(text)
    if (!result.success) {
      message.value = {
        type: 'error',
        title: '上传 SSH 私钥失败',
        lines: [result.error || '请确认私钥格式后重试。']
      }
      return
    }
    message.value = {
      type: 'success',
      title: 'SSH 私钥已上传',
      lines: [result.message || '私钥已保存，公钥已更新。']
    }
    uploadText.value = ''
    uploadBase64.value = ''
    uploadFileName.value = ''
    showUpload.value = false
    await load()
  } catch (error) {
    message.value = { type: 'error', title: '上传 SSH 私钥失败', lines: [errorText(error)] }
  } finally {
    busy.value = null
  }
}

async function deleteKey() {
  if (busy.value) return

  const options: ConfirmDialogOptions = {
    title: '删除 SSH 私钥？',
    message: '将删除 ' + KEY_PATH + ' 及其备份 .bak，使用该密钥的自动关机 / WoL 脚本会立即失效。',
    details: ['此操作不可撤销', '不会影响已部署到目标主机的公钥'],
    confirmText: '删除密钥',
    danger: true
  }
  if (!(await askConfirm(options))) return

  busy.value = 'delete'
  message.value = { type: 'info', title: '正在删除 SSH 私钥…' }

  try {
    const result = await sshKeyApi.remove()
    if (!result.success) {
      message.value = {
        type: 'error',
        title: '删除 SSH 私钥失败',
        lines: [result.error || '请查看系统日志。']
      }
      return
    }
    message.value = { type: 'success', title: 'SSH 私钥已删除', lines: [result.message || ''] }
    uploadText.value = ''
    uploadBase64.value = ''
    uploadFileName.value = ''
    showUpload.value = false
    await load()
  } catch (error) {
    message.value = { type: 'error', title: '删除 SSH 私钥失败', lines: [errorText(error)] }
  } finally {
    busy.value = null
  }
}

async function copyPublicKey() {
  if (!keyInfo.value.public) return

  const ok = await copyText(keyInfo.value.public)
  copyState.value = ok ? 'ok' : 'fail'

  if (copyTimer !== null) window.clearTimeout(copyTimer)
  copyTimer = window.setTimeout(() => {
    copyState.value = 'idle'
  }, 2000)
}

async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text)
      return true
    }
  } catch {
    // Fall back to the legacy copy path below (HTTP / older browsers).
  }

  try {
    const helper = document.createElement('textarea')
    helper.value = text
    helper.setAttribute('readonly', 'readonly')
    helper.style.position = 'fixed'
    helper.style.top = '-1000px'
    helper.style.opacity = '0'
    document.body.appendChild(helper)
    helper.select()
    const copied = document.execCommand('copy')
    document.body.removeChild(helper)
    return copied
  } catch {
    return false
  }
}
</script>

<template>
  <div class="card">
    <div class="mb-4 flex flex-wrap items-start justify-between gap-3">
      <div>
        <h3 class="text-lg font-medium text-white">SSH 密钥</h3>
        <p class="mt-0.5 text-xs text-gray-500">供断电 / 低电量脚本 SSH 登录目标主机，私钥不会回显</p>
      </div>
      <span class="inline-flex items-center gap-1.5 rounded-full border border-cyan-500/40 bg-cyan-500/10 px-2.5 py-1 text-xs text-accent-cyan">
        Dropbear · ed25519
      </span>
    </div>

    <p class="mb-4 rounded-lg border border-dark-border bg-gray-800/40 p-3 text-[11px] leading-relaxed text-gray-400">
      本系统 SSH 为 Dropbear，只支持 Dropbear 格式私钥：OpenSSH 私钥（ssh-keygen 默认格式）会报错
      “String too long”，请用本页“生成密钥”或上传 Dropbear 格式私钥。
      私钥保存在 <code class="text-gray-300">{{ KEY_PATH }}</code>（0600），页面只显示公钥与指纹。
      上传私钥会经局域网 HTTP 明文传输，建议在网页生成后只复制公钥，不要把私钥粘贴到不可信环境。
    </p>

    <FeedbackBanner v-if="message" :message="message" class="mb-4" @dismiss="message = null" />

    <div v-if="loading" class="flex items-center justify-center gap-2 py-8 text-sm text-gray-400">
      <span class="spinner"></span>
      正在读取 SSH 密钥…
    </div>

    <div v-else class="space-y-4">
      <div
        :class="[
          'rounded-lg border p-3',
          keyInfo.exists
            ? 'border-green-500/30 bg-green-500/5'
            : 'border-dark-border bg-gray-800/40'
        ]"
      >
        <div class="mb-2 flex flex-wrap items-center justify-between gap-2">
          <div class="flex items-center gap-2 text-sm">
            <span aria-hidden="true">{{ keyInfo.exists ? '🔑' : '🔒' }}</span>
            <span class="font-medium text-white">{{ keyInfo.exists ? '已配置私钥' : '尚未配置私钥' }}</span>
            <span v-if="keyInfo.exists && !keyInfo.public" class="text-[11px] text-red-400">
              私钥存在但无法读取（可能不是 Dropbear 格式）
            </span>
          </div>
          <button
            v-if="keyInfo.public"
            type="button"
            class="rounded-lg border border-accent-cyan/50 bg-cyan-500/10 px-3 py-1.5 text-xs text-accent-cyan transition-colors hover:bg-cyan-500/20"
            @click="copyPublicKey"
          >
            {{ copyState === 'ok' ? '已复制' : copyState === 'fail' ? '复制失败，请手动选择' : '复制公钥' }}
          </button>
        </div>

        <div v-if="keyInfo.public" class="space-y-2">
          <textarea
            readonly
            :value="keyInfo.public"
            rows="4"
            spellcheck="false"
            class="w-full resize-y rounded-lg border border-gray-600 bg-dark-bg px-3 py-2 font-mono text-[11px] leading-relaxed text-gray-200 focus:outline-none"
          ></textarea>
          <div class="text-xs text-gray-400">
            指纹：<code class="break-all text-gray-200">{{ keyInfo.fingerprint || '驱动未提供指纹' }}</code>
          </div>
          <p class="text-[11px] text-gray-500">
            把公钥追加到目标主机的 <code class="text-gray-400">~/.ssh/authorized_keys</code> 后即可免密登录。
          </p>
        </div>
        <p v-else class="text-xs text-gray-500">
          尚未生成密钥。脚本中的 <code class="text-gray-400">ssh -i {{ KEY_PATH }} ...</code> 需要先生成或上传私钥。
        </p>
      </div>

      <div class="flex flex-wrap items-center gap-2">
        <button
          type="button"
          :disabled="busy !== null"
          class="inline-flex items-center gap-1.5 rounded-lg bg-accent-cyan px-3 py-1.5 text-sm font-medium text-dark-bg transition-colors hover:bg-cyan-600 disabled:cursor-not-allowed disabled:opacity-50"
          @click="generateKey"
        >
          <span v-if="busy === 'generate'" class="spinner"></span>
          {{ busy === 'generate' ? '生成中…' : (keyInfo.exists ? '重新生成密钥' : '生成密钥') }}
        </button>
        <button
          type="button"
          :disabled="busy !== null"
          class="rounded-lg border border-accent-cyan/50 bg-cyan-500/10 px-3 py-1.5 text-sm text-accent-cyan transition-colors hover:bg-cyan-500/20 disabled:cursor-not-allowed disabled:opacity-50"
          @click="toggleUpload"
        >
          {{ showUpload ? '取消上传' : '上传私钥' }}
        </button>
        <button
          v-if="keyInfo.exists"
          type="button"
          :disabled="busy !== null"
          class="rounded-lg border border-red-500/40 bg-red-500/10 px-3 py-1.5 text-sm text-red-400 transition-colors hover:bg-red-500/20 disabled:cursor-not-allowed disabled:opacity-50"
          @click="deleteKey"
        >
          <span v-if="busy === 'delete'" class="spinner"></span>
          删除密钥
        </button>
        <span class="text-[11px] text-gray-500">生成会备份旧私钥为 .bak；删除会同时删除 .bak。</span>
      </div>

      <div v-if="showUpload" class="rounded-lg border border-dark-border bg-gray-800/40 p-3">
        <div class="mb-2 text-sm font-medium text-white">上传 Dropbear 格式私钥</div>
        <p class="mb-2 text-[11px] leading-relaxed text-gray-500">
          私钥内容只会写入路由器，不会回显。私钥会经 HTTP 明文传输，请仅在可信局域网内使用；
          更安全的做法是在本页生成密钥，然后只把公钥复制到目标主机。
        </p>
        <textarea
          v-model="uploadText"
          rows="6"
          spellcheck="false"
          :placeholder="uploadFileName ? '已选择文件：' + uploadFileName : '粘贴 Dropbear 私钥文本，或选择私钥文件…'"
          @input="uploadBase64 = ''; uploadFileName = ''"
          class="w-full resize-y rounded-lg border border-gray-600 bg-dark-bg px-3 py-2 font-mono text-[11px] leading-relaxed text-gray-200 focus:border-accent-cyan focus:outline-none"
        ></textarea>
        <div class="mt-2 flex flex-wrap items-center gap-2">
          <label class="cursor-pointer rounded-lg border border-dark-border px-3 py-1.5 text-xs text-gray-400 transition-colors hover:border-gray-500 hover:text-white">
            选择私钥文件
            <input type="file" class="hidden" accept="*/*" @change="handleFileChange" />
          </label>
          <button
            type="button"
            :disabled="busy !== null"
            class="inline-flex items-center gap-1.5 rounded-lg bg-accent-cyan px-3 py-1.5 text-xs font-medium text-dark-bg transition-colors hover:bg-cyan-600 disabled:cursor-not-allowed disabled:opacity-50"
            @click="uploadKey"
          >
            <span v-if="busy === 'upload'" class="spinner"></span>
            {{ busy === 'upload' ? '上传中…' : '上传私钥' }}
          </button>
          <span class="text-[11px] text-gray-500">文件会按二进制 base64 上传；OpenSSH 私钥会被拒绝并提示原因。</span>
        </div>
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
