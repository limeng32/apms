import { isDemoMode } from '@/utils/auth'

const STORAGE_KEY = 'apms_assistant_session'
const PENDING_KEY = 'apms_assistant_pending_feedback'
const MAX_MESSAGES = 30
const MAX_BYTES = 32 * 1024
const MAX_PENDING = 10

function currentMode() {
  return isDemoMode() ? 'demo' : 'real'
}

function ownerOf(userId) {
  return { mode: currentMode(), userId: userId == null ? 'anon' : String(userId) }
}

function sameOwner(payload, owner) {
  return payload && payload.owner
    && payload.owner.mode === owner.mode
    && String(payload.owner.userId) === owner.userId
}

/**
 * 读取当前账号/模式的会话；owner 不匹配、损坏或存储不可用时一律丢弃。
 * @param {number|string} userId
 * @returns {{sessionId: string|null, messages: Array}}
 */
export function loadAssistantSession(userId) {
  const empty = { sessionId: null, messages: [] }
  try {
    const raw = sessionStorage.getItem(STORAGE_KEY)
    if (!raw) return empty
    const payload = JSON.parse(raw)
    const owner = ownerOf(userId)
    if (!sameOwner(payload, owner)) {
      sessionStorage.removeItem(STORAGE_KEY)
      return empty
    }
    return {
      // 旧 payload 无 sessionId 时为 null，由 store 校验 UUID v4 后决定是否新生成
      sessionId: typeof payload.sessionId === 'string' ? payload.sessionId : null,
      messages: Array.isArray(payload.messages) ? payload.messages.slice(-MAX_MESSAGES) : []
    }
  } catch (e) {
    try { sessionStorage.removeItem(STORAGE_KEY) } catch (ignored) { /* ignore */ }
    return empty
  }
}

/**
 * 保存会话（仅文本与动作，不存 token/手机号等凭证）。
 * @param {number|string} userId
 * @param {string} sessionId
 * @param {Array} messages
 * @returns {boolean} 是否真正写入成功（存储异常返回 false，供 openDialog 执行闸门判断）
 */
export function saveAssistantSession(userId, sessionId, messages) {
  if (!Array.isArray(messages) || messages.length === 0) {
    // 空会话只清正文，不动待发回执队列（队列独立于消息列表，仍可在下次开面板冲刷）
    clearAssistantSession(false, false)
    return true
  }
  const payload = {
    owner: ownerOf(userId),
    sessionId: sessionId || null,
    messages: messages.slice(-MAX_MESSAGES).map(m => ({
      id: m.id,
      role: m.role,
      text: m.fullText || m.text || '',
      intent: m.intent || null,
      action: m.action || null,
      actionState: m.actionState || '',
      // 只有正常 done 才为 true；用于刷新后继续阻止异常流的未确认 openDialog。
      doneReceived: m.doneReceived === true,
      messageId: m.messageId || '',
      // 逐条保存原属会话，恢复后的历史消息反馈不使用新 sessionId
      sessionId: m.sessionId || sessionId || null,
      actionError: m.actionError || null,
      error: m.error || null,
      createdAt: m.createdAt || Date.now()
    })),
    updatedAt: Date.now()
  }
  let raw = JSON.stringify(payload)
  if (raw.length > MAX_BYTES) {
    payload.messages = payload.messages.slice(-10)
    raw = JSON.stringify(payload)
  }
  try {
    sessionStorage.setItem(STORAGE_KEY, raw)
    return true
  } catch (e) {
    console.warn('[assistant] session persist failed', e)
    return false
  }
}

/* ===================== 待发动作反馈队列（best-effort） ===================== */

/**
 * 读取当前登录态的待发回执；owner 不符/损坏时清空并返回空数组。
 * @returns {Array}
 */
export function loadPendingFeedback(userId) {
  try {
    const raw = sessionStorage.getItem(PENDING_KEY)
    if (!raw) return []
    const payload = JSON.parse(raw)
    if (!sameOwner(payload, ownerOf(userId)) || !Array.isArray(payload.items)) {
      sessionStorage.removeItem(PENDING_KEY)
      return []
    }
    return payload.items.slice(0, MAX_PENDING)
  } catch (e) {
    try { sessionStorage.removeItem(PENDING_KEY) } catch (ignored) { /* ignore */ }
    return []
  }
}

/** 整体写回队列（冲刷后删除成功项用）；失败返回 false，不影响主流程 */
export function savePendingFeedback(userId, items) {
  const list = Array.isArray(items) ? items.slice(-MAX_PENDING) : []
  try {
    if (list.length === 0) {
      sessionStorage.removeItem(PENDING_KEY)
      return true
    }
    sessionStorage.setItem(PENDING_KEY, JSON.stringify({
      owner: ownerOf(userId),
      items: list,
      updatedAt: Date.now()
    }))
    return true
  } catch (e) {
    console.warn('[assistant] pending feedback persist failed', e)
    return false
  }
}

/**
 * 追加一条待发回执；上限 10 条，FIFO 丢弃最旧。
 * @returns {boolean} 是否入队成功
 */
export function enqueuePendingFeedback(userId, feedback) {
  const items = loadPendingFeedback(userId)
  items.push({ ...feedback, queuedAt: Date.now() })
  while (items.length > MAX_PENDING) {
    const dropped = items.shift()
    console.warn('[assistant] pending feedback overflow, dropped oldest', dropped && dropped.messageId)
  }
  return savePendingFeedback(userId, items)
}

/**
 * 清除会话并广播重置。
 * @param {boolean} notify 是否广播 apms:assistant-reset
 * @param {boolean} clearPending 是否同时清除待发回执队列：
 *   登出/401/进出 Demo 必须为 true（默认）；仅清空对话内容/token 变化时传 false 保留队列。
 */
export function clearAssistantSession(notify = true, clearPending = true) {
  try { sessionStorage.removeItem(STORAGE_KEY) } catch (e) { /* ignore */ }
  if (clearPending) {
    try { sessionStorage.removeItem(PENDING_KEY) } catch (e) { /* ignore */ }
  }
  if (!notify) return
  try {
    if (typeof window !== 'undefined') {
      window.dispatchEvent(new CustomEvent('apms:assistant-reset'))
    }
  } catch (e) { /* ignore */ }
}
