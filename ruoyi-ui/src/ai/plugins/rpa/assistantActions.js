import { nextTick } from 'vue'
import { checkPermi } from '@/utils/permission'
import { waitRpaAction, runRpaAction } from './actionRegistry'

const HIGHLIGHT_CLASS = 'rk-assistant-highlight'
const WAIT_TIMEOUT_MS = 5000

const TARGETS = {
  'athlete-add': '[data-rpa="athlete-add"]',
  // requestExport：只高亮「下载 PDF 报告」锚点，不自动下载
  'report-download': '[data-rpa="report-download"]'
}

/** 与后端 result 枚举逐字一致的四个受控动作终态 + 导航终态 + 客户端内部 interrupted */
export const ACTION_FINAL_STATES = Object.freeze([
  'opened', 'cancelled', 'failed', 'no-perm', 'navigated', 'highlighted', 'interrupted'
])

/** 锁定态：除空态 / awaiting-confirm / running 外全部不可再次执行 */
export function isActionFinished(state) {
  return ACTION_FINAL_STATES.includes(state)
}

/** 回执 result 四值（与后端 result 枚举、数据库 CHECK 逐字一致） */
export const FEEDBACK_RESULTS = Object.freeze(['opened', 'cancelled', 'failed', 'no-perm'])

/** confirmed/result 完整合法组合只有四种，与后端 chk_action_decision 同源 */
export function isValidFeedbackDecision(confirmed, result) {
  if (!FEEDBACK_RESULTS.includes(result)) return false
  if (confirmed === false) return result === 'cancelled'
  if (confirmed === true) return result !== 'cancelled'
  return false
}

/** 页签语义键白名单：只登记助手可切换的页签，不接受页面选择器或任意 key */
const TAB_HANDLERS = {
  '/testings/dispatch': {
    result: 'dispatch-result-tab'
  },
  '/testings/combo-dispatch': {
    score: 'combo-score-tab'
  }
}

/** 允许经助手打开的弹窗语义键（与后端 §3.2 注册表一致，仅用于未知键提前失败） */
const DIALOG_KEYS = new Set(['athlete-add-dialog', 'result-import-dialog', 'report-generate-dialog', 'result-entry-dialog'])

function normalizePath(path) {
  if (!path) return ''
  let p = String(path).split('?')[0].split('#')[0]
  p = p.replace(/\/+/g, '/')
  if (p.length > 1 && p.endsWith('/')) p = p.slice(0, -1)
  return p
}

function isCatchAllRoute(resolved) {
  const matched = resolved && resolved.matched
  if (!matched || !matched.length) return true
  return matched.some(r => r.path === '/:pathMatch(.*)*' || r.path.includes('pathMatch'))
}

function nextFrames(count = 2) {
  return new Promise(resolve => {
    let n = 0
    const tick = () => {
      n += 1
      if (n >= count) resolve()
      else requestAnimationFrame(tick)
    }
    requestAnimationFrame(tick)
  })
}

function clearHighlights() {
  document.querySelectorAll(`.${HIGHLIGHT_CLASS}`).forEach(el => el.classList.remove(HIGHLIGHT_CLASS))
}

/**
 * 等待页面内锚点出现；超时 resolve null，不 reject。
 */
function waitForAnchor(key, { isCancelled } = {}) {
  const selector = TARGETS[key]
  if (!selector) return Promise.resolve(null)

  return new Promise(resolve => {
    let observer = null
    let timer = null
    let settled = false

    const finish = (el) => {
      if (settled) return
      settled = true
      if (timer) clearTimeout(timer)
      if (observer) observer.disconnect()
      resolve(el || null)
    }

    const find = () => {
      if (isCancelled && isCancelled()) {
        finish(null)
        return null
      }
      return document.querySelector(selector)
    }

    timer = setTimeout(() => finish(null), WAIT_TIMEOUT_MS)
    const immediate = find()
    if (immediate) {
      finish(immediate)
      return
    }
    observer = new MutationObserver(() => {
      const el = find()
      if (el) finish(el)
    })
    observer.observe(document.body, { childList: true, subtree: true })
  })
}

function highlight(el, durationMs) {
  if (!el) return
  clearHighlights()
  el.classList.add(HIGHLIGHT_CLASS)
  try {
    el.scrollIntoView({ block: 'center', behavior: 'smooth' })
  } catch (e) {
    // 旧浏览器忽略平滑滚动
  }
  setTimeout(() => el.classList.remove(HIGHLIGHT_CLASS), durationMs || 3000)
}

/** 路由规范化 + allowedPaths + 404 兜底排除，navigate/openDialog 共用同一套校验 */
function validateRoute(action, ctx) {
  const path = normalizePath(action.path)
  if (!path || !ctx.allowedPaths || !ctx.allowedPaths.has(path)) {
    return { ok: false, reason: 'route-not-allowed' }
  }
  const resolved = ctx.router.resolve(path)
  const matched = resolved.matched || []
  const last = matched[matched.length - 1]
  if (isCatchAllRoute(resolved) || !last || !last.name) {
    return { ok: false, reason: 'route-not-found' }
  }
  return { ok: true, path }
}

/**
 * 执行受控页签切换。handler 由目标宿主页面注册，key 必须命中 TAB_HANDLERS。
 * @returns {Promise<{ok:boolean, reason?:string, error?:string}>}
 */
async function runTabSwitch(action, path, { isCurrent, onTarget }) {
  const cancelled = () => !isCurrent() || !onTarget()
  const tabHandler = action.tabKey && TAB_HANDLERS[path] && TAB_HANDLERS[path][action.tabKey]
  if (!tabHandler) return { ok: false, reason: 'tab-not-allowed' }

  const tabReady = await waitRpaAction(tabHandler, {
    timeoutMs: WAIT_TIMEOUT_MS,
    isCancelled: cancelled
  })
  if (!tabReady) return { ok: false, reason: cancelled() ? 'superseded' : 'tab-not-ready' }
  if (!isCurrent()) return { ok: false, reason: 'superseded' }
  const switched = await runRpaAction(tabHandler)
  if (!switched.ok) return { ok: false, reason: 'tab-switch-failed', error: switched.error }
  await nextTick()
  if (!isCurrent()) return { ok: false, reason: 'superseded' }
  if (!onTarget()) return { ok: false, reason: 'not-on-target' }
  return { ok: true }
}

/**
 * 执行 openDialog：导航 → 可选切页签 → 等懒挂载处理器 → 权限复核 → 打开弹窗。
 * 第一批零入参；第二批起把 action.prefill（如 athleteId）作为可选 payload 透传给处理器，
 * 弹窗可据此预填运动员身份。任何一步失败只返回原因，不抛错。
 */
export async function runOpenDialog(action, ctx, normalizedPath) {
  const path = normalizedPath || normalizePath(action.path)
  const seq = ctx.actionSeq
  const isCurrent = () => (ctx.isCurrent ? ctx.isCurrent() : seq === ctx.actionSeq)
  const onTarget = () => normalizePath(ctx.router.currentRoute.value.path) === path
  const cancelled = () => !isCurrent() || !onTarget()

  await ctx.router.push(path)
  if (!isCurrent()) return { ok: false, reason: 'superseded' }
  if (!onTarget()) return { ok: false, reason: 'not-on-target' }

  if (action.tabKey) {
    const switched = await runTabSwitch(action, path, { isCurrent, onTarget })
    if (!switched.ok) return switched
  }

  const dialogKey = action.dialogKey
  if (!dialogKey || !DIALOG_KEYS.has(dialogKey)) {
    return { ok: false, reason: 'dialog-not-allowed' }
  }
  const handler = await waitRpaAction(dialogKey, {
    timeoutMs: WAIT_TIMEOUT_MS,
    isCancelled: cancelled
  })
  if (!handler) return { ok: false, reason: cancelled() ? 'superseded' : 'dialog-not-ready' }
  if (!isCurrent()) return { ok: false, reason: 'superseded' }

  // 前端二次复核按钮权限；无权限不打开，独立终态 no-perm
  if (action.requiresPerm && !checkPermi(action.requiresPerm)) {
    return { ok: false, reason: 'no-perm' }
  }

  // 第二批起：把 prefill（如 athleteId）透传给处理器；第一批 handler 忽略 payload
  const opened = await runRpaAction(dialogKey, action.prefill || null)
  if (!opened.ok) {
    return { ok: false, reason: opened.reason || 'dialog-open-failed', error: opened.error }
  }
  return { ok: true, opened: true }
}

/**
 * 执行 navigate（+ highlightKey）或 openDialog。失败只返回原因，不抛错。
 * @param {object} action 后端下发动作
 * @param {object} ctx { router, allowedPaths, actionSeq, isCurrent }
 */
export async function runAction(action, ctx) {
  if (!action || (action.type !== 'navigate' && action.type !== 'openDialog')) {
    return { ok: false, reason: 'unsupported-action' }
  }
  const checked = validateRoute(action, ctx)
  if (!checked.ok) return checked
  if (action.type === 'openDialog') {
    return runOpenDialog(action, ctx, checked.path)
  }
  const path = checked.path

  const seq = ctx.actionSeq
  const isCurrent = () => (ctx.isCurrent ? ctx.isCurrent() : seq === ctx.actionSeq)
  const onTarget = () => normalizePath(ctx.router.currentRoute.value.path) === path
  await ctx.router.push(path)
  if (!isCurrent()) return { ok: false, reason: 'superseded' }
  if (!onTarget()) return { ok: false, reason: 'not-on-target' }

  if (action.tabKey) {
    const switched = await runTabSwitch(action, path, { isCurrent, onTarget })
    if (!switched.ok) return switched
  }

  if (!action.highlightKey) {
    return { ok: true, highlighted: false, tabSwitched: !!action.tabKey }
  }
  if (action.requiresPerm && !checkPermi(action.requiresPerm)) {
    return { ok: true, highlighted: false, reason: 'no-perm' }
  }

  await nextTick()
  await nextFrames(2)
  if (!isCurrent()) return { ok: false, reason: 'superseded' }

  const el = await waitForAnchor(action.highlightKey, {
    isCancelled: () => !isCurrent()
      || normalizePath(ctx.router.currentRoute.value.path) !== path
  })
  if (!el) {
    return { ok: true, highlighted: false, reason: 'anchor-not-found' }
  }
  if (!isCurrent()) return { ok: false, reason: 'superseded' }
  highlight(el, action.durationMs)
  return { ok: true, highlighted: true }
}

export { clearHighlights }
