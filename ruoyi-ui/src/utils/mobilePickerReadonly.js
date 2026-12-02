/**
 * H5 日期选择器屏蔽系统软键盘。
 *
 * 背景：el-date-picker（含 date/daterange 等全部类型）内部是原生 input，移动端点击时
 * 浏览器先唤起输入法（占近半屏、只能手动点空白处收起），再展开日历面板。日期是选择类
 * 控件，用户不需要文本键入，键盘纯属干扰。
 *
 * 策略：在触摸视口（与 touchViewport.js 统一 768px 断点）的 touchstart 捕获阶段，把
 * .el-date-editor 内部 input 置为 readonly。readonly 输入仍可点击与聚焦，EP 的面板
 * 展开逻辑挂在 wrapper 点击上、不受影响，但浏览器不会为 readonly 输入唤起软键盘。
 *
 * 为什么用全局委托而不是给 29 处组件逐个加 readonly prop：
 * - 一处初始化覆盖现有全部日期控件与未来新增，无遗漏；
 * - 桌面视口 matchMedia 门控直接 return，零干预，桌面端保留手动键入能力；
 * - 旋转/分屏离开触摸断点时自动解除 readonly，跨断点状态不串。
 * 仅处理 .el-date-editor，不碰普通文本框与可搜索下拉（那些场景键盘是必需的）。
 */
const TOUCH_QUERY = '(max-width: 768px)'
const DATE_EDITOR_SELECTOR = '.el-date-editor'

function touchActive() {
  return typeof window !== 'undefined' && !!window.matchMedia && window.matchMedia(TOUCH_QUERY).matches
}

function onTouchStart(e) {
  if (!touchActive()) return
  const target = e.target
  if (!target || typeof target.closest !== 'function') return
  const editor = target.closest(DATE_EDITOR_SELECTOR)
  if (!editor) return
  // 捕获阶段先于 focus：readonly 在输入法唤起前就位；幂等，重复点击不重复写
  editor.querySelectorAll('input').forEach((input) => {
    if (!input.readOnly) input.readOnly = true
  })
}

export function setupMobilePickerReadonly() {
  if (typeof document === 'undefined') return
  document.addEventListener('touchstart', onTouchStart, { passive: true, capture: true })

  if (typeof window !== 'undefined' && window.matchMedia) {
    const mql = window.matchMedia(TOUCH_QUERY)
    // 离开触摸断点（旋转到横屏/桌面宽窗）：解除全部 readonly，恢复桌面端手动键入
    const onBreakpointChange = (ev) => {
      if (!ev.matches) {
        document.querySelectorAll(`${DATE_EDITOR_SELECTOR} input`).forEach((input) => {
          input.readOnly = false
        })
      }
    }
    if (mql.addEventListener) mql.addEventListener('change', onBreakpointChange)
    else if (mql.addListener) mql.addListener(onBreakpointChange)
  }
}
