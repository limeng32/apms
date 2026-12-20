import { defineStore } from 'pinia'
import router from '@/router'
import useUserStore from '@/store/modules/user'
import { isDemoMode } from '@/utils/auth'
import {
  loadAssistantSession,
  saveAssistantSession,
  clearAssistantSession,
  loadPendingFeedback,
  savePendingFeedback,
  enqueuePendingFeedback
} from './assistantSession'
import { getCapabilities, streamChat, postActionFeedback } from './assistantClient'
import { runAction, clearHighlights, isActionFinished, isValidFeedbackDecision } from './assistantActions'

const TYPE_INTERVAL_MS = 20
const TYPE_STEP = 2
const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
/** 反馈瞬时失败重试：最多 3 次，300ms → 1s → 3s（±20% 抖动） */
const FEEDBACK_BACKOFF_MS = [300, 1000, 3000]
const sleep = (ms) => new Promise(resolve => setTimeout(resolve, ms))

/**
 * 流异常终止时，撤销尚未执行的受控动作确认资格。
 * 已 opened/cancelled/failed/no-perm/running 的消息不改写；navigate 继续维持只读容错。
 */
function disableUnconfirmedDialog(message, reason = 'stream-interrupted') {
  if (!message || message.action?.type !== 'openDialog' || message.doneReceived === true) return false
  const state = message.actionState || ''
  if (state !== '' && state !== 'awaiting-confirm') return false
  message.actionState = 'interrupted'
  message.actionError = reason
  return true
}

function uuid() {
  const c = typeof globalThis !== 'undefined' ? globalThis.crypto : undefined
  if (c && typeof c.randomUUID === 'function') return c.randomUUID()
  if (c && typeof c.getRandomValues === 'function') {
    const bytes = new Uint8Array(16)
    c.getRandomValues(bytes)
    bytes[6] = (bytes[6] & 0x0f) | 0x40
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    const hex = [...bytes].map(b => b.toString(16).padStart(2, '0')).join('')
    return `${hex.slice(0, 4)}-${hex.slice(4, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16)}`
  }
  // 最后兜底：时间戳 + 随机数，保证仍是 v4 形态
  const rand = () => Math.floor(Math.random() * 0xffffffff).toString(16).padStart(8, '0')
  return `${rand().slice(0, 8)}-${rand().slice(0, 4)}-4${rand().slice(0, 3)}-a${rand().slice(0, 3)}-${rand()}${rand().slice(0, 4)}`
}

function freshMessage(role, text) {
  return {
    id: uuid(),
    role,
    text: role === 'user' ? text : '',
    fullText: role === 'user' ? text : '',
    visibleLength: role === 'user' ? text.length : 0,
    pending: role === 'assistant',
    streamEnded: role === 'user',
    // 只有收到正常 done 才允许未执行的 openDialog 进入确认；EOF/error/abort 均为 false。
    doneReceived: role === 'user',
    stopped: false,
    error: '',
    intent: '',
    action: null,
    actionState: '',
    messageId: '',
    sessionId: '',
    actionError: '',
    createdAt: Date.now()
  }
}

const useAssistantStore = defineStore('assistant', {
  state: () => ({
    open: false,
    owner: { mode: '', userId: '' },
    initialized: false,
    messages: [],
    suggestions: [],
    allowedPathList: [],
    capabilityLoaded: false,
    loading: false,
    sessionId: uuid(),
    actionSeq: 0,
    /** 待发反馈队列冲刷重入锁（仅内存态，不持久化） */
    feedbackFlushing: false,
    /** 会话纪元：reset/登出/账号切换递增，使在途反馈重试与冲刷不得回写旧账号队列 */
    feedbackEpoch: 0,
    abortController: null,
    typeTimer: null
  }),
  getters: {
    allowedPaths: (state) => new Set(state.allowedPathList),
    hasMessages: (state) => state.messages.length > 0
  },
  actions: {
    async initialize() {
      const userStore = useUserStore()
      const owner = { mode: isDemoMode() ? 'demo' : 'real', userId: String(userStore.id || 'anon') }
      if (this.initialized && this.owner.mode === owner.mode && this.owner.userId === owner.userId) {
        return
      }
      const stored = loadAssistantSession(userStore.id)
      this.resetSession(false, false)
      this.owner = owner
      this.initialized = true
      // 还原原 sessionId（UUID v4 校验失败则保留新生成的），反馈必须携带消息原属会话
      if (stored.sessionId && UUID_V4.test(stored.sessionId)) {
        this.sessionId = stored.sessionId
      }
      this.messages = stored.messages.map(m => {
        const actionState = m.actionState === 'running' ? 'interrupted' : (m.actionState || '')
        const isUnconfirmedDialog = m.action?.type === 'openDialog'
          && (actionState === '' || actionState === 'awaiting-confirm')
        // 新会话才持久化 doneReceived；旧数据没有该标记。旧的未确认 openDialog 无法证明
        // 收到过正常 done，一律按中断锁定，不能在升级/刷新后继续打开受控弹窗。
        const doneReceived = m.doneReceived === true
        return {
          id: m.id || uuid(),
          role: m.role || 'assistant',
          text: m.text || '',
          fullText: m.text || '',
          visibleLength: (m.text || '').length,
          pending: false,
          streamEnded: true,
          doneReceived,
          stopped: false,
          error: m.error || '',
          intent: m.intent || '',
          action: m.action || null,
          // running 恢复即中断：锁定、不重放、不回执；异常流留下的未确认 openDialog 同样锁定。
          actionState: isUnconfirmedDialog && !doneReceived ? 'interrupted' : actionState,
          messageId: m.messageId || '',
          // 消息原属会话：刷新后反馈必须用它，而非新生成的 store.sessionId（旧数据回退当前会话）
          sessionId: m.sessionId || stored.sessionId || '',
          actionError: m.actionError || '',
          createdAt: m.createdAt || Date.now()
        }
      })
      if (!this.capabilityLoaded) await this.loadCapabilities()
      this.flushPendingFeedback()
    },

    async loadCapabilities() {
      try {
        const data = await getCapabilities()
        if (data) {
          this.allowedPathList = Array.isArray(data.paths) ? data.paths.slice() : []
          this.suggestions = Array.isArray(data.suggestions) ? data.suggestions.slice() : []
          this.capabilityLoaded = true
        }
      } catch (e) {
        // 能力预热失败不阻塞对话；动作执行时仍会用空集合兜底
        this.allowedPathList = []
      }
    },

    toggle() {
      this.open = !this.open
      if (this.open) {
        this.loadCapabilities()
        this.flushPendingFeedback()
      }
    },

    openPanel() {
      this.open = true
      this.loadCapabilities()
      this.flushPendingFeedback()
    },

    closePanel() {
      this.open = false
    },

    ensureSessionId() {
      if (typeof this.sessionId === 'string' && UUID_V4.test(this.sessionId)) {
        return this.sessionId
      }
      // HMR / 旧缓存可能留下 undefined 或非 UUID 的 sessionId
      this.sessionId = uuid()
      return this.sessionId
    },

    async send(rawText) {
      const text = String(rawText || '').trim()
      if (!text || this.loading) return
      if (!this.capabilityLoaded) await this.loadCapabilities()

      const sessionId = this.ensureSessionId()
      const userMessage = freshMessage('user', text)
      userMessage.sessionId = sessionId
      this.messages.push(userMessage)
      const replyRaw = freshMessage('assistant', '')
      replyRaw.sessionId = sessionId
      this.messages.push(replyRaw)
      // Pinia/Vue3 只对 push 进数组时生成的 reactive proxy 触发依赖更新；
      // 继续修改 replyRaw 不会驱动 action/actionState 渲染（正文仅靠打字机定时器刷新）。
      // 后续所有 SSE/异常处理必须使用数组中的代理对象。
      const reply = this.messages[this.messages.length - 1]
      this.loading = true
      this.abortController = new AbortController()

      const payload = {
        sessionId,
        message: text.slice(0, 1000),
        context: {
          route: router.currentRoute.value.path,
          pageTitle: router.currentRoute.value.meta?.title || ''
        }
      }

      try {
        await streamChat(payload, {
          signal: this.abortController.signal,
          onEvent: (event, data) => this.handleEvent(reply, event, data)
        })
        // EOF 不等于 done/error：代理截断、服务端超时后连接异常关闭都可能让 parseSse 正常结束。
        // 若不收口，loading/pending 会永久保持，确认条也可能看似可再次执行。
        if (!reply.streamEnded) {
          reply.error = '助手响应中断，请稍后重试'
          reply.streamEnded = true
          reply.visibleLength = reply.fullText?.length || reply.visibleLength || 0
          disableUnconfirmedDialog(reply)
          this.stopTyping()
          reply.pending = false
          this.loading = false
          this.persist()
        }
      } catch (e) {
        if (e && e.name === 'AbortError') {
          reply.stopped = true
        } else {
          reply.error = (e && e.message) || '助手请求失败'
        }
        reply.visibleLength = reply.fullText?.length || reply.visibleLength || 0
        disableUnconfirmedDialog(reply, e?.name === 'AbortError' ? 'stream-stopped' : 'stream-interrupted')
        this.stopTyping()
        reply.pending = false
        reply.streamEnded = true
        this.loading = false
        this.persist()
      }
    },

    handleEvent(message, event, data) {
      if (!message) return
      if (event === 'meta') {
        message.messageId = data?.messageId || ''
        return
      }
      if (event === 'delta') {
        const text = data?.text || ''
        if (text) {
          message.fullText += text
          this.startTyping(message)
        }
        return
      }
      if (event === 'action') {
        message.action = {
          type: data?.type,
          path: data?.path,
          label: data?.label,
          highlightKey: data?.highlightKey,
          requiresPerm: data?.requiresPerm,
          durationMs: data?.durationMs,
          tabKey: data?.tabKey,
          dialogKey: data?.dialogKey,
          confirm: data?.confirm
        }
        // 受控动作收到即待确认；只读导航保持空态，单击执行。
        // 消息仍在打字机流中（pending）时不单独 persist——finishTypingIfDone 的既有落盘会带上该状态。
        if (data?.type === 'openDialog' && !isActionFinished(message.actionState)) {
          message.actionState = 'awaiting-confirm'
          if (!message.pending) this.persist()
        }
        return
      }
      if (event === 'done') {
        message.streamEnded = true
        message.doneReceived = true
        // 打字机可能尚未播完；先持久化 done 凭证，避免此时刷新被旧会话迁移误锁。
        this.persist()
        this.finishTypingIfDone(message)
        return
      }
      if (event === 'error') {
        message.error = data?.msg || '助手暂时不可用'
        message.streamEnded = true
        message.visibleLength = message.fullText?.length || message.visibleLength || 0
        disableUnconfirmedDialog(message, data?.code || 'stream-error')
        message.pending = false
        this.stopTyping()
        this.loading = false
        this.persist()
      }
    },

    startTyping(message) {
      if (this.typeTimer) return
      this.typeTimer = setInterval(() => {
        const current = this.activeTypingMessage()
        if (!current) {
          this.stopTyping()
          return
        }
        if (current.visibleLength < current.fullText.length) {
          current.visibleLength = Math.min(
            current.fullText.length,
            current.visibleLength + TYPE_STEP
          )
        }
        this.finishTypingIfDone(current)
      }, TYPE_INTERVAL_MS)
    },

    activeTypingMessage() {
      for (let i = this.messages.length - 1; i >= 0; i -= 1) {
        const m = this.messages[i]
        if (m.role === 'assistant' && m.pending) return m
      }
      return null
    },

    finishTypingIfDone(message) {
      if (!message || !message.streamEnded) return
      if (message.visibleLength >= message.fullText.length) {
        message.pending = false
        this.stopTyping()
        this.loading = false
        this.persist()
      }
    },

    stopTyping() {
      if (this.typeTimer) {
        clearInterval(this.typeTimer)
        this.typeTimer = null
      }
    },

    stop() {
      const current = this.activeTypingMessage()
      if (current) {
        current.stopped = true
        current.visibleLength = current.fullText.length
        // done 已到达、仅打字机未播完时停止展示，不撤销后端已确认可审计的动作；
        // done 前主动停止才使未确认 openDialog 失效。
        disableUnconfirmedDialog(current, 'stream-stopped')
        current.pending = false
      }
      this.stopTyping()
      this.loading = false
      if (this.abortController) {
        this.abortController.abort()
        this.abortController = null
      }
      this.persist()
    },

    /**
     * 所有 actionState 转换的唯一入口：赋值 + 同步 persist，返回落盘是否成功。
     * 终态守卫：已锁定（含 interrupted）的消息不再接受任何转换。
     */
    setActionState(message, state) {
      if (!message) return false
      if (isActionFinished(message.actionState) && message.actionState !== state) {
        return false
      }
      message.actionState = state
      return this.persist()
    },

    /** 面板主按钮：openDialog 走确认，navigate 单击即执行 */
    onActionClick(message) {
      if (!message || !message.action || isActionFinished(message.actionState)) return
      if (message.action.type === 'openDialog') {
        return this.confirmAction(message)
      }
      return this.executeAction(message)
    },

    canConfirmDialog(message) {
      return !!message
        && message.action?.type === 'openDialog'
        && message.doneReceived === true
        && !isActionFinished(message.actionState)
        && message.actionState !== 'running'
    },

    async confirmAction(message) {
      const action = message && message.action
      if (!this.canConfirmDialog(message)) return

      this.actionSeq += 1
      const seq = this.actionSeq
      const actionUserId = String(useUserStore().id || '')
      // 硬顺序：先置 running 并同步落盘，成功后才允许执行 openDialog
      const persisted = this.setActionState(message, 'running')
      if (actionUserId !== String(useUserStore().id || '')) {
        return { ok: false, reason: 'account-changed' }
      }
      if (!persisted) {
        message.actionError = 'state-persist-unavailable'
        // 直接赋值 failed：running 落盘失败时 setActionState 会再尝试一次 persist（仍可能失败），
        // 但内存终态必须是 failed 以锁定 UI；不能因为存储故障让动作处于可重复点击态。
        message.actionState = 'failed'
        this.persist()
        this.reportFeedback(message, true, 'failed', 'state-persist-unavailable', actionUserId)
        return { ok: false, reason: 'state-persist-unavailable' }
      }

      const result = await runAction(action, {
        router,
        allowedPaths: this.allowedPaths,
        actionSeq: seq,
        isCurrent: () => this.actionSeq === seq
      })
      // 执行期间切换账号：消息属于旧用户，禁止回填新会话，更不能用新 token 回执旧 messageId。
      // 同一用户清空会话（feedbackEpoch 变化但 userId 不变）仍允许完成审计上报。
      if (actionUserId !== String(useUserStore().id || '')) return result

      let state = 'failed'
      if (result.ok) state = 'opened'
      else if (result.reason === 'no-perm') state = 'no-perm'
      // superseded 也必须落 failed：否则按钮会永久停在 running，只能等刷新映射 interrupted；
      // errorMsg 记录真实原因，便于区分「被新动作取代」与执行器异常。

      message.actionError = result.ok ? '' : (result.error || result.reason || 'action-failed')
      this.setActionState(message, state)
      // 先落终态再上报；interrupted 不产生回执，但本路径一定是真实执行后的终态
      this.reportFeedback(message, true, state, message.actionError, actionUserId)
      if (result.ok) this.open = false
      return result
    },

    cancelAction(message) {
      if (!this.canConfirmDialog(message)) return
      const action = message.action
      const actionUserId = String(useUserStore().id || '')
      this.setActionState(message, 'cancelled')
      this.reportFeedback(message, false, 'cancelled', '', actionUserId)
    },

    /** M1 只读动作：单击执行，无确认、无回执；running 落盘失败仅 warn 并放行 */
    async executeAction(message) {
      const action = message && message.action
      if (!action || action.type !== 'navigate') return
      if (isActionFinished(message.actionState) || message.actionState === 'running') return

      this.actionSeq += 1
      const seq = this.actionSeq
      const actionUserId = String(useUserStore().id || '')
      const persisted = this.setActionState(message, 'running')
      if (!persisted) {
        console.warn('[assistant] running state not persisted; navigate proceeds without refresh-lock guarantee')
      }
      const result = await runAction(action, {
        router,
        allowedPaths: this.allowedPaths,
        actionSeq: seq,
        isCurrent: () => this.actionSeq === seq
      })
      if (actionUserId !== String(useUserStore().id || '')) return result
      let state = result.ok ? (result.highlighted ? 'highlighted' : 'navigated') : 'failed'
      // M1 语义：锚点未找到/无高亮权限时仍算导航成功
      if (result.reason === 'anchor-not-found' || result.reason === 'no-perm') {
        state = 'navigated'
      }
      message.actionError = state === 'failed' ? (result.reason || 'action-failed') : ''
      this.setActionState(message, state)
      if (result.ok) this.open = false
      return result
    },

    /**
     * 反馈上报：400/401 不重试；404/429/5xx/网络异常最多 3 次退避，
     * 仍失败则进入 best-effort 待发队列（401 永不入队）。
     */
    async reportFeedback(message, confirmed, result, errorMsg, expectedUserId) {
      if (!message || !message.action) return
      // interrupted 等未知/中断态不产生回执；缺 messageId 的旧消息不发关联不明的审计行
      if (!message.messageId) return
      if (!isValidFeedbackDecision(confirmed, result)) return

      const epoch = this.feedbackEpoch
      const userStore = useUserStore()
      // 动作发起后已切换账号：禁止使用新账号 token 上报旧 messageId；
      // 同账号清空会话导致的 epoch 变化不影响本次一次性上报（重试仍受 epoch 约束）。
      if (expectedUserId !== undefined && expectedUserId !== String(userStore.id || '')) return
      const payload = {
        messageId: message.messageId,
        sessionId: message.sessionId || this.sessionId,
        actionType: message.action.type,
        actionKey: message.action.dialogKey,
        confirmed,
        result,
        errorMsg: errorMsg ? String(errorMsg).slice(0, 500) : undefined
      }

      let lastError = null
      for (let attempt = 0; attempt <= FEEDBACK_BACKOFF_MS.length; attempt += 1) {
        if (epoch !== this.feedbackEpoch) return // 已登出/切号/重置：停止重试，不得写入新账号队列
        try {
          const accepted = await postActionFeedback(payload)
          if (accepted !== false) return
          return // 400/401 等永久失败：不重试、不入队
        } catch (e) {
          lastError = e
          const status = e?.response?.status || e?.status || 0
          if (status === 401 || epoch !== this.feedbackEpoch) return
          if (attempt < FEEDBACK_BACKOFF_MS.length) {
            const base = FEEDBACK_BACKOFF_MS[attempt]
            const jitter = base * 0.2 * (Math.random() * 2 - 1)
            await sleep(Math.round(base + jitter))
          }
        }
      }
      if (epoch !== this.feedbackEpoch) return
      console.warn('[assistant] feedback retries exhausted, queued best-effort',
        message.messageId, lastError?.message || lastError)
      enqueuePendingFeedback(userStore.id, payload)
    },

    /** 面板打开/会话恢复时冲刷队列：成功/永久失败即出队，瞬时失败保留等下次 */
    async flushPendingFeedback() {
      if (!this.initialized || isDemoMode() || this.feedbackFlushing) return
      const userStore = useUserStore()
      const items = loadPendingFeedback(userStore.id)
      if (!items.length) return

      this.feedbackFlushing = true
      const epoch = this.feedbackEpoch
      // 本次快照中已可移除的项（成功、400/401 等永久失败）；
      // 用 queuedAt+messageId 标识，避免冲刷期间新入队项被整体旧快照覆盖。
      const handled = new Set()
      let unauthorized = false
      try {
        for (const item of items) {
          if (epoch !== this.feedbackEpoch) return // 登出/切号：旧队列已被清理，禁止继续与回写
          const key = `${item.messageId}|${item.queuedAt}`
          try {
            // queuedAt 只是本地队列元数据，不属于服务端 DTO
            const { queuedAt, ...payload } = item
            const accepted = await postActionFeedback(payload)
            handled.add(key) // true=已落库/幂等；false=400 等永久失败，均丢弃
          } catch (e) {
            const status = e?.response?.status || e?.status || 0
            if (status === 401) {
              // request 拦截器已走登出并清空队列；禁止再把旧快照回写导致队列复活
              unauthorized = true
              break
            }
            // 404/429/5xx/网络：保留，下次开面板再试
          }
        }
      } finally {
        // 旧纪元的冲刷不得清掉新纪元正在进行的重入锁
        if (epoch === this.feedbackEpoch) this.feedbackFlushing = false
      }

      if (unauthorized || epoch !== this.feedbackEpoch) return
      const latest = loadPendingFeedback(userStore.id)
      const merged = latest.filter(item => !handled.has(`${item.messageId}|${item.queuedAt}`))
      savePendingFeedback(userStore.id, merged)
    },

    async clear() {
      // 只清空会话内容，不关闭面板（用户在助手内点垃圾桶后应停留在空态，可继续选建议/提问）。
      // resetSession 同时会撤销 initialized；必须重新绑定当前账号，否则后续 running 无法落盘，
      // openDialog 会被持久化闸门误判为存储故障。initialize 也会重新加载能力表与建议。
      this.resetSession(false)
      await this.initialize()
    },

    resetSession(close = false, clearStorage = true) {
      // 使在途反馈重试/冲刷立即失效；reset 后 initialize 会重新绑定当前账号
      this.feedbackEpoch += 1
      this.feedbackFlushing = false
      this.stopTyping()
      if (this.abortController) {
        this.abortController.abort()
        this.abortController = null
      }
      this.messages = []
      this.loading = false
      this.actionSeq += 1
      this.sessionId = uuid()
      this.owner = { mode: '', userId: '' }
      this.initialized = false
      this.capabilityLoaded = false
      this.allowedPathList = []
      this.suggestions = []
      // 清空对话/token 变化只清正文；待发回执队列仅在登出/401/Demo（clearAiSession）时清除
      if (clearStorage) clearAssistantSession(false, false)
      clearHighlights()
      if (close) this.open = false
    },

    /** @returns {boolean} 会话是否成功写入 sessionStorage */
    persist() {
      if (!this.initialized) return false
      try {
        const userStore = useUserStore()
        const stable = this.messages.filter(m => !m.pending)
        return saveAssistantSession(userStore.id, this.sessionId, stable)
      } catch (e) {
        console.warn('[assistant] persist failed', e)
        return false
      }
    }
  }
})

export default useAssistantStore
