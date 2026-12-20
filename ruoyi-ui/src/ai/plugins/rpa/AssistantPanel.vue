<template>
  <teleport to="body">
    <!-- 遮罩关闭的判定锚定在 pointerdown（DOM 尚未被本次点击逻辑改变，祖先链稳定）：
         记录手势是否起源于面板内；click 阶段只信该标志。
         不能只靠 click 时 target.closest——点击 chip 触发 send 后建议区被 v-if 卸载，
         target 成为脱离文档的节点，closest 返回 null 会误判为点了外部而关闭面板。
         aside @click.stop 再做一道物理阻断，双保险。 -->
    <div v-if="store.open" class="as-mask" @pointerdown="onMaskPointerDown" @click="onMaskClick">
      <!-- swipe-panel：自定义 teleport 浮层复用 vDialogSwipe 右滑关闭（仅 ≤768px 触摸视口生效）；
           关闭走 store.closePanel，与头部 X/遮罩点击同通道；纵滚与 textarea 输入由指令内核放行 -->
      <aside class="as-panel swipe-panel" role="dialog" aria-label="APMS 助手"
             @click.stop v-dialog-swipe="() => store.closePanel()">
        <header class="as-head">
          <div class="as-head-main">
            <span class="as-logo">AI</span>
            <div>
              <div class="as-title">APMS 助手</div>
              <div class="as-sub">页面导航 · 操作指引</div>
            </div>
          </div>
          <div class="as-head-actions">
            <button type="button" class="as-icon-btn" title="清空会话" @click="store.clear()">
              <el-icon><Delete /></el-icon>
            </button>
            <button type="button" class="as-icon-btn" title="关闭" @click="store.closePanel()">
              <el-icon><Close /></el-icon>
            </button>
          </div>
        </header>

        <main ref="bodyRef" class="as-body">
          <div v-if="!store.messages.length" class="as-empty">
            <div class="as-empty-title">可以帮你找到功能入口</div>
            <div class="as-empty-desc">回答会逐字显示；可点击动作直接跳转，不会自动提交表单。</div>
            <div class="as-suggest">
              <button v-for="s in store.suggestions" :key="s" type="button" class="as-chip"
                      @click="sendSuggestion(s)">{{ s }}</button>
            </div>
          </div>
          <AssistantMessage v-for="m in store.messages" :key="m.id" :message="m"
                            @action="onAction" @cancel="onCancel" />
          <!-- 对话开始后仍可一键选择默认问题：紧凑横条置于消息末尾，随滚动区一起浏览 -->
          <div v-if="store.messages.length" class="as-suggest-bar">
            <div class="as-suggest-label">推荐问题</div>
            <div class="as-suggest">
              <button v-for="s in store.suggestions" :key="s" type="button" class="as-chip"
                      :disabled="store.loading" @click="sendSuggestion(s)">{{ s }}</button>
            </div>
          </div>
        </main>

        <footer class="as-foot">
          <textarea v-model="draft" class="as-input" rows="2"
                    placeholder="问页面、功能或操作步骤…（Alt+A 呼出，Esc 关闭）"
                    @keydown.enter.exact="onEnterKey" />
          <div class="as-foot-actions">
            <span class="as-hint">Enter 发送 · Shift+Enter 换行</span>
            <button v-if="store.loading" type="button" class="as-stop" @click="store.stop()">停止</button>
            <button type="button" class="as-send" :disabled="!draft.trim() || store.loading" @click="send">
              发送
            </button>
          </div>
        </footer>
      </aside>
    </div>
  </teleport>
</template>

<script setup>
import { nextTick, ref, watch } from 'vue'
import { Close, Delete } from '@element-plus/icons-vue'
import useAssistantStore from './assistantStore'
import AssistantMessage from './AssistantMessage.vue'
import { createDismissState } from './useMaskDismiss'
import { vDialogSwipe } from '@/utils/dialogSwipe'

const store = useAssistantStore()
const draft = ref('')
const bodyRef = ref(null)

function scrollBottom() {
  nextTick(() => {
    if (bodyRef.value) bodyRef.value.scrollTop = bodyRef.value.scrollHeight
  })
}

watch(() => store.open, (open) => {
  // 展开面板不自动聚焦输入域：移动端会因此弹出软键盘遮挡面板，桌面端也会抢走页面焦点；
  // 用户需要输入时手动点击 textarea 即可。仅保留滚动定位。
  if (open) scrollBottom()
})

watch(() => store.messages, scrollBottom, { deep: true })

function send() {
  const text = draft.value.trim()
  if (!text || store.loading) return
  draft.value = ''
  store.send(text)
}

function onEnterKey(e) {
  if (e.isComposing) return
  e.preventDefault()
  send()
}

function sendSuggestion(text) {
  draft.value = ''
  store.send(text)
}

function onAction(message) {
  store.onActionClick(message)
}

function onCancel(message) {
  store.cancelAction(message)
}

/**
 * 遮罩关闭采用「pointerdown 起源 + click 裁决」两段式（状态机见 useMaskDismiss.js，有桩测），
 * 规避 click 阶段 DOM 已被本次交互重渲染（如建议 chip 卸载）导致 target.closest 失效。
 */
const dismiss = createDismissState()

function onMaskPointerDown(e) {
  dismiss.notePointerDown(e.target)
}

function onMaskClick() {
  if (dismiss.shouldDismissOnClick()) store.closePanel()
}
</script>

<style scoped>
.as-mask {
  position: fixed;
  inset: 0;
  z-index: 2200;
  background: rgba(15, 23, 42, 0.18);
  display: flex;
  justify-content: flex-end;
}
.as-panel {
  width: 420px;
  height: 100%;
  background: #fff;
  display: flex;
  flex-direction: column;
  box-shadow: -12px 0 40px rgba(15, 23, 42, 0.18);
  animation: as-slide-in 0.18s ease-out;
}
@keyframes as-slide-in {
  from { transform: translateX(16px); opacity: 0.6; }
  to { transform: translateX(0); opacity: 1; }
}
.as-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 14px 16px;
  border-bottom: 1px solid #eef2f7;
}
.as-head-main {
  display: flex;
  align-items: center;
  gap: 10px;
}
.as-logo {
  width: 32px;
  height: 32px;
  border-radius: 10px;
  background: linear-gradient(135deg, var(--el-color-primary), #06b6d4);
  color: #fff;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 12px;
  font-weight: 700;
}
.as-title {
  font-size: 14px;
  font-weight: 600;
  color: #0f172a;
}
.as-sub {
  font-size: 11.5px;
  color: #94a3b8;
}
.as-head-actions {
  display: flex;
  gap: 4px;
}
.as-icon-btn {
  border: 0;
  background: transparent;
  color: #64748b;
  width: 28px;
  height: 28px;
  border-radius: 8px;
  cursor: pointer;
  display: flex;
  align-items: center;
  justify-content: center;
}
.as-icon-btn:hover {
  background: #f1f5f9;
  color: #0f172a;
}
.as-body {
  flex: 1;
  overflow-y: auto;
  padding: 16px;
  background: #fbfcfe;
}
.as-empty {
  padding: 20px 4px;
}
.as-empty-title {
  font-size: 14px;
  font-weight: 600;
  color: #1f2937;
}
.as-empty-desc {
  margin-top: 6px;
  font-size: 12.5px;
  color: #64748b;
  line-height: 1.6;
}
.as-suggest {
  margin-top: 14px;
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}
.as-chip {
  border: 1px solid #e2e8f0;
  background: #fff;
  color: #334155;
  border-radius: 999px;
  padding: 6px 10px;
  font-size: 12px;
  cursor: pointer;
}
.as-chip:hover {
  border-color: var(--el-color-primary);
  color: var(--el-color-primary);
}
.as-chip:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}
/* 对话中的推荐问题横条：顶部分隔 + 小标签，与空态大卡片区分但不抢视觉 */
.as-suggest-bar {
  margin-top: 16px;
  padding-top: 12px;
  border-top: 1px dashed #e2e8f0;
}
.as-suggest-label {
  font-size: 11.5px;
  color: #94a3b8;
  margin-bottom: 8px;
}
.as-foot {
  padding: 12px 16px 14px;
  border-top: 1px solid #eef2f7;
  background: #fff;
}
.as-input {
  width: 100%;
  box-sizing: border-box;
  resize: none;
  border: 1px solid #e2e8f0;
  border-radius: 10px;
  padding: 9px 10px;
  font-size: 13px;
  line-height: 1.5;
  color: #1f2937;
  outline: none;
  font-family: inherit;
}
.as-input:focus {
  border-color: var(--el-color-primary);
  box-shadow: 0 0 0 3px rgba(37, 99, 235, 0.08);
}
.as-foot-actions {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 8px;
  margin-top: 8px;
}
.as-hint {
  margin-right: auto;
  font-size: 11px;
  color: #94a3b8;
}
.as-stop {
  border: 1px solid #e2e8f0;
  background: #fff;
  color: #475569;
  border-radius: 8px;
  padding: 6px 10px;
  font-size: 12px;
  cursor: pointer;
}
.as-send {
  border: 0;
  border-radius: 8px;
  padding: 7px 16px;
  color: #fff;
  background: linear-gradient(90deg, var(--el-color-primary), #06b6d4);
  font-size: 12.5px;
  cursor: pointer;
}
.as-send:disabled {
  opacity: 0.45;
  cursor: default;
}
@media (max-width: 768px) {
  .as-mask {
    align-items: flex-end;
  }
  .as-panel {
    width: 100%;
    height: 85vh;
    border-radius: 16px 16px 0 0;
    animation: as-sheet-in 0.18s ease-out;
  }
  .as-input {
    /* iOS WKWebView 对聚焦时字号 <16px 的输入框会自动放大页面。 */
    font-size: 16px;
  }
  @keyframes as-sheet-in {
    from { transform: translateY(16px); opacity: 0.7; }
    to { transform: translateY(0); opacity: 1; }
  }
}
</style>
