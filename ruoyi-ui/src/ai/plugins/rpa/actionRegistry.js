/**
 * RPA 受控动作处理器注册表（纯 Map 叶子模块，不依赖 Vue，可直接 Node 桩测）。
 *
 * 语义键是前后端共同事实源：后端只下发 dialogKey，前端按本表找到页面注册的处理器；
 * 本批 handler 统一零参，第二批引入上下文时再向后兼容增加可选 payload。
 */

const handlers = new Map()

function devWarn(...args) {
  if (typeof console !== 'undefined' && console.warn) console.warn(...args)
}

/** 页面 onMounted 注册；重复键以最后注册生效并在 dev 环境提示 */
export function registerRpaAction(key, handler) {
  if (!key || typeof handler !== 'function') return
  if (handlers.has(key)) {
    devWarn(`[rpa-action] duplicate handler replaced: ${key}`)
  }
  handlers.set(key, handler)
}

/** 页面 onUnmounted 注销；仅当当前处理器仍是自己时移除，避免误删新实例 */
export function unregisterRpaAction(key, handler) {
  if (!key) return
  if (arguments.length > 1 && handlers.get(key) !== handler) return
  handlers.delete(key)
}

export function hasRpaAction(key) {
  return !!key && handlers.has(key)
}

/**
 * 等待懒挂载页面完成注册；超时/取消 resolve null，不 reject。
 * @param {string} key
 * @param {{ timeoutMs?: number, isCancelled?: () => boolean }} [opts]
 * @returns {Promise<Function|null>}
 */
export function waitRpaAction(key, { timeoutMs = 5000, isCancelled } = {}) {
  if (!key) return Promise.resolve(null)
  const immediate = handlers.get(key)
  if (immediate) return Promise.resolve(immediate)

  return new Promise(resolve => {
    const startedAt = Date.now()
    const timer = setInterval(() => {
      if (isCancelled && isCancelled()) {
        clearInterval(timer)
        resolve(null)
        return
      }
      const handler = handlers.get(key)
      if (handler) {
        clearInterval(timer)
        resolve(handler)
        return
      }
      if (Date.now() - startedAt >= timeoutMs) {
        clearInterval(timer)
        resolve(null)
      }
    }, 100)
  })
}

/**
 * 执行处理器，可携带可选上下文 payload（第二批起的 prefill，如 athleteId）。
 * 未知键/同步或异步异常统一转为失败结果，不抛未捕获异常。
 * 处理器可返回 { ok:false, reason } 主动拒绝执行（例如弹窗已占用，拒绝重置表单）；
 * 未返回失败对象的既有处理器仍按成功处理。第一批零参 handler 忽略 payload，行为不变。
 * @param {string} key
 * @param {object} [payload] 可选上下文预填载荷，透传给 handler
 * @returns {Promise<{ok:boolean, reason?:string, error?:string}>}
 */
export async function runRpaAction(key, payload) {
  const handler = handlers.get(key)
  if (!handler) return { ok: false, reason: 'handler-not-found' }
  try {
    const result = await handler(payload)
    if (result && result.ok === false) {
      return {
        ok: false,
        reason: result.reason || 'action-rejected',
        ...(result.error ? { error: result.error } : {})
      }
    }
    return { ok: true }
  } catch (e) {
    return { ok: false, reason: 'handler-error', error: (e && e.message) || String(e) }
  }
}

/** 仅供桩测/重置使用：清空全部注册 */
export function clearRpaActions() {
  handlers.clear()
}
