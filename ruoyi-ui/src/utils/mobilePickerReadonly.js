/**
 * H5 日期选择器屏蔽系统软键盘。
 *
 * 背景：el-date-picker（含 date/daterange 等全部类型）内部是原生 input，移动端点击时
 * 浏览器先唤起输入法（占近半屏、只能手动收起），再展开日历面板。日期是选择类控件，
 * 用户不需要文本键入，键盘纯属干扰。
 *
 * 策略：触摸视口（与 touchViewport.js 统一 768px 断点）内，让 .el-date-editor 的 input
 * 持久保持 readonly。readonly 输入仍可点击与聚焦（EP 单日期面板正是靠 focus 事件打开），
 * 但浏览器不会为其唤起软键盘。
 *
 * 为什么 readonly 必须在触摸手势「之前」就位，而不能在 touchstart 里临时切换：
 * iOS WKWebView 对「手势进行中才变成 readonly」的输入不会移动焦点，EP 等待的 focus
 * 事件在第一次点击时不触发、面板不开；第二次点击时 input 已 readonly 才正常 focus——
 * 表现为「必须点两次」。因此本模块在进入触摸断点时即完成置位，并靠 MutationObserver
 * 覆盖两类后续变化：
 *   1) 弹窗/抽屉内动态挂载的日期控件（childList）；
 *   2) EP 按自身 editable 绑定在重渲染时回写掉 readonly 属性（attributes，再补回）。
 *
 * 仅有 readonly 仍不够（真机二次事故）：EP 单日期面板靠 input 的原生 focus 事件打开
 * （useFocusController.afterFocus → pickerVisible=true），而 iOS WKWebView 对「有值的
 * readonly input」第一次 tap 不保证派发原生 focus（无值 input 正常，故空值不复现）。
 * 因此再补一道 touchstart 捕获阶段的「程序式 focus」：在用户手势内主动 input.focus()，
 * 确定性触发 EP 的 focus 链路打开面板；readonly 保证该 focus 不唤起键盘。daterange 本就
 * 靠 wrapper click 开面板，额外 focus 仅使其 isFocused 提前就位，无副作用。
 *
 * 离开触摸断点（旋转横屏/桌面宽窗）时解除全部 readonly 并断开观察，桌面端键入不受影响。
 * 仅处理 .el-date-editor，不碰普通文本框与可搜索下拉（那些场景键盘是必需的）。
 */
const TOUCH_QUERY = '(max-width: 768px)'
const DATE_EDITOR_SELECTOR = '.el-date-editor'

function touchActive() {
  return typeof window !== 'undefined' && !!window.matchMedia && window.matchMedia(TOUCH_QUERY).matches
}

export function setupMobilePickerReadonly() {
  if (typeof document === 'undefined' || typeof MutationObserver === 'undefined') return

  let observer = null
  // 解除流程中屏蔽 attr 回写补位，避免「刚移除又被观察器加回」
  let suppressAssert = false

  function applyToInputs(root) {
    const scope = root && root.querySelectorAll ? root : document
    scope.querySelectorAll(`${DATE_EDITOR_SELECTOR} input`).forEach((input) => {
      if (!input.readOnly) input.readOnly = true
    })
  }

  function clearAll() {
    document.querySelectorAll(`${DATE_EDITOR_SELECTOR} input`).forEach((input) => {
      input.readOnly = false
    })
  }

  // 程序式 focus 补偿：在 touchstart 捕获阶段（先于 EP 绑在 input 上的 passive 监听）
  // 主动聚焦，确保 EP 当次手势即走 focus→开面板链路，不依赖 iOS 对 readonly input 的
  // 原生 focus 时序。readonly 已持久就位，focus 不会唤起软键盘
  function onTouchStart(event) {
    if (!touchActive()) return
    const target = event.target
    if (!target || typeof target.closest !== 'function') return
    const editor = target.closest(DATE_EDITOR_SELECTOR)
    if (!editor) return
    const input = editor.querySelector('input')
    if (input && typeof input.focus === 'function' && document.activeElement !== input) {
      input.focus({ preventScroll: true })
    }
  }

  function startObserve() {
    if (observer) return
    observer = new MutationObserver((mutations) => {
      if (suppressAssert || !touchActive()) return
      for (const mutation of mutations) {
        if (mutation.type === 'childList') {
          mutation.addedNodes.forEach((node) => {
            if (node.nodeType !== 1) return
            applyToInputs(node)
          })
        } else if (mutation.type === 'attributes' && mutation.target.nodeType === 1) {
          // EP 重渲染把 readonly 回写掉时立即补回；置位本身触发的回调因已为 true 而终止，无循环
          const input = mutation.target
          if (input.closest(DATE_EDITOR_SELECTOR) && !input.readOnly) {
            input.readOnly = true
          }
        }
      }
    })
    observer.observe(document.documentElement, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ['readonly']
    })
  }

  function stopObserve() {
    if (observer) {
      observer.disconnect()
      observer = null
    }
  }

  function enterTouchMode() {
    suppressAssert = false
    applyToInputs(document)
    startObserve()
    document.addEventListener('touchstart', onTouchStart, { passive: true, capture: true })
  }

  function leaveTouchMode() {
    suppressAssert = true
    stopObserve()
    document.removeEventListener('touchstart', onTouchStart, { capture: true })
    clearAll()
    suppressAssert = false
  }

  // 启动时按当前断点初始化（应用在手机上直接以触摸视口加载，弹窗等动态节点由观察器接管）
  if (touchActive()) enterTouchMode()

  if (typeof window !== 'undefined' && window.matchMedia) {
    const mql = window.matchMedia(TOUCH_QUERY)
    const onChange = (ev) => {
      if (ev.matches) enterTouchMode()
      else leaveTouchMode()
    }
    if (mql.addEventListener) mql.addEventListener('change', onChange)
    else if (mql.addListener) mql.addListener(onChange)
  }
}
