<template>
  <div class="as-msg" :class="message.role === 'user' ? 'is-user' : 'is-assistant'">
    <div class="as-bubble">
      <div class="as-text">{{ visibleText }}<span v-if="typing" class="as-caret">▍</span></div>
      <div v-if="message.error" class="as-error">{{ message.error }}</div>
      <div v-if="showAction" class="as-action">
        <!-- 受控动作：面板内联二次确认，禁止 ElMessageBox / 新 dialog 套娃 -->
        <div v-if="isDialog && canConfirm && awaitingConfirm" class="as-confirm">
          <span class="as-confirm-tip">确认后为你打开弹窗，不会自动提交</span>
          <span class="as-confirm-btns">
            <button type="button" class="as-action-btn as-action-primary"
                    @click="$emit('action', message)">确认执行</button>
            <button type="button" class="as-action-btn"
                    @click="$emit('cancel', message)">取消</button>
          </span>
        </div>

        <!-- 只读导航：空态单击即执行 -->
        <button v-else-if="!isDialog && !finished" type="button" class="as-action-btn"
                :disabled="message.actionState === 'running'"
                @click="$emit('action', message)">
          <span>{{ message.action.label || '打开页面' }}</span>
          <span v-if="message.actionState === 'running'" class="as-action-state">执行中…</span>
          <el-icon v-else><ArrowRight /></el-icon>
        </button>

        <!-- 受控动作落定 / 导航终态：统一禁用并展示结果 -->
        <button v-else type="button" class="as-action-btn" disabled>
          <span>{{ message.action.label || '打开页面' }}</span>
          <span v-if="message.actionState === 'running'" class="as-action-state">执行中…</span>
          <span v-else-if="stateText" class="as-action-state">{{ stateText }}</span>
          <el-icon v-else><ArrowRight /></el-icon>
        </button>
        <div v-if="showFailedHint" class="as-action-hint">{{ failedHint }}</div>
      </div>
      <div v-if="message.stopped" class="as-meta">已停止展示</div>
    </div>
  </div>
</template>

<script setup>
import { computed } from 'vue'
import { ArrowRight } from '@element-plus/icons-vue'
import { isActionFinished } from './assistantActions'

const props = defineProps({
  message: { type: Object, required: true }
})
defineEmits(['action', 'cancel'])

const STATE_TEXT = {
  opened: '已打开',
  cancelled: '已取消',
  failed: '执行失败',
  'no-perm': '无权限·未执行',
  navigated: '已打开',
  highlighted: '已定位',
  interrupted: '未执行·已中断'
}

const visibleText = computed(() => {
  const m = props.message
  if (!m) return ''
  if (m.role === 'user') return m.text || ''
  return (m.fullText || '').slice(0, m.visibleLength || 0)
})

const typing = computed(() => {
  const m = props.message
  return m && m.role === 'assistant' && m.pending && (m.visibleLength || 0) < (m.fullText || '').length
})

const showAction = computed(() => {
  const m = props.message
  return m && m.role === 'assistant' && m.action && !m.pending
})

const isDialog = computed(() => props.message?.action?.type === 'openDialog')

// 后端只有在审计成功收敛后才发 done；无 done 的 error/EOF/停止不得确认受控动作。
const canConfirm = computed(() => props.message?.doneReceived === true)

// 空态兼容旧数据；新动作到达即 awaiting-confirm
const awaitingConfirm = computed(() => {
  const s = props.message?.actionState || ''
  return s === '' || s === 'awaiting-confirm'
})

const stateText = computed(() => {
  if (props.message?.actionState === 'failed'
    && props.message?.actionError === 'dialog-already-open') {
    return '未执行·已有弹窗'
  }
  return STATE_TEXT[props.message?.actionState] || ''
})

const showFailedHint = computed(() => {
  const m = props.message
  return m?.actionState === 'failed' || m?.actionState === 'interrupted'
})

const failedHint = computed(() => {
  if (props.message?.actionError === 'state-persist-unavailable') {
    return '本地状态暂不可用，动作未执行，请恢复存储后重试'
  }
  if (props.message?.actionError === 'dialog-already-open') {
    return '当前已有业务弹窗打开，助手未重复初始化；请先完成或关闭当前操作，未保存内容已保留'
  }
  if (props.message?.actionState === 'interrupted') {
    return '响应未正常完成，受控动作未执行；请按上方指引手动操作或重新提问'
  }
  return '动作未执行，可手动进入页面操作'
})

// 锁定判定与 store 同源，不在组件内另维护状态集合
const finished = computed(() => isActionFinished(props.message?.actionState))
</script>

<style scoped>
.as-msg {
  display: flex;
  margin-bottom: 12px;
}
.as-msg.is-user {
  justify-content: flex-end;
}
.as-msg.is-assistant {
  justify-content: flex-start;
}
.as-bubble {
  max-width: 86%;
  border-radius: 12px;
  padding: 10px 12px;
  font-size: 13px;
  line-height: 1.65;
}
.is-user .as-bubble {
  background: var(--el-color-primary);
  color: #fff;
  border-bottom-right-radius: 4px;
}
.is-assistant .as-bubble {
  background: #f1f5f9;
  color: #1f2937;
  border-bottom-left-radius: 4px;
}
.as-text {
  white-space: pre-wrap;
  word-break: break-word;
}
.as-caret {
  color: var(--el-color-primary);
  animation: as-blink 1s steps(1) infinite;
}
@keyframes as-blink {
  50% { opacity: 0; }
}
.as-error {
  margin-top: 6px;
  color: #dc2626;
  font-size: 12px;
}
.as-action {
  margin-top: 8px;
}
.as-action-btn {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 6px 10px;
  border: 1px solid rgba(37, 99, 235, 0.25);
  background: #fff;
  color: var(--el-color-primary);
  border-radius: 8px;
  font-size: 12.5px;
  cursor: pointer;
}
.as-action-btn:hover {
  background: rgba(37, 99, 235, 0.06);
}
.as-action-btn:disabled {
  opacity: 0.7;
  cursor: default;
}
.as-action-state {
  color: #64748b;
  font-size: 11.5px;
}
.as-confirm {
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.as-confirm-tip {
  color: #64748b;
  font-size: 11.5px;
}
.as-confirm-btns {
  display: inline-flex;
  gap: 8px;
}
.as-action-primary {
  background: var(--el-color-primary);
  border-color: var(--el-color-primary);
  color: #fff;
}
.as-action-primary:hover {
  background: var(--el-color-primary-light-3);
}
.as-action-hint {
  margin-top: 5px;
  color: #b45309;
  font-size: 11.5px;
}
.as-meta {
  margin-top: 4px;
  color: #94a3b8;
  font-size: 11px;
}
</style>
