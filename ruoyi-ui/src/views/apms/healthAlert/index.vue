<template>
  <div class="app-container">
    <!-- 整页只读遮罩：健康域（RTP 状态/风险处置）写权限归 medic，其他角色全页只读 -->
    <read-only-block :perms="['apms:rtp:edit', 'apms:rtpRisk:handle']">
    <div class="rk-dash-page rk-page ha-page">

      <!-- ===== 页头 ===== -->
      <div class="rk-header">
        <div>
          <h1 class="rk-title">健康预警中心</h1>
          <p class="rk-subtitle">
            RTP 参训状态看板与风险预警处置 · 系统建议仅供参考，红黄绿由康复师人工确认
          </p>
        </div>
      </div>

      <!-- ===== 功能区 Tab：RTP 状态管理 / RTP 风险预警
           懒挂载（首屏只加载一个模块）、挂载后切换保留各页筛选/抽屉状态、与 URL ?tab= 同步 ===== -->
      <div class="ha-tabs rk-tabs">
        <button v-for="t in TABS" :key="t.key" type="button"
                class="rk-tab" :class="{ 'is-active': activeTab === t.key }"
                @click="switchTab(t.key)">
          {{ t.label }}
        </button>
      </div>

      <!-- RTP 状态管理（红黄绿看板 · 拖拽更新 · 评估时间线留痕） -->
      <section class="ha-block" v-show="activeTab === 'status'">
        <p class="ha-block-intro">红黄绿参训状态看板 · 拖拽更新 · 评估时间线留痕</p>
        <RtpStatusPanel v-if="loaded.status" ref="statusPanelRef" />
      </section>

      <!-- RTP 风险预警（采纳建议后同步刷新状态面板；功能导语沿用原独立页说明） -->
      <section class="ha-block" v-show="activeTab === 'warning'">
        <p class="ha-block-intro">规则引擎每日扫描 · 健康风险与流程待办分栏 · 处置全留痕</p>
        <RtpWarningPanel v-if="loaded.warning" @accepted="reloadStatus" />
      </section>
    </div>
    </read-only-block>
  </div>
</template>

<script setup name="ApmsHealthAlert">
import { useRoute, useRouter } from 'vue-router'
import RtpStatusPanel from '@/views/apms/rtp/RtpStatusPanel.vue'
import RtpWarningPanel from '@/views/apms/rtpWarning/RtpWarningPanel.vue'
import ReadOnlyBlock from '@/components/ReadOnlyBlock/index.vue'

const TABS = [
  { key: 'status', label: 'RTP 状态管理' },
  { key: 'warning', label: 'RTP 风险预警' }
]
const TAB_KEYS = TABS.map(t => t.key)

const route = useRoute()
const router = useRouter()

// 状态面板实例：风险预警采纳后刷新其看板（面板未懒挂载时 ref 为 null，可选链安全跳过，
// 首次切入挂载时组件自身会 loadAll 拉取最新数据，联动不丢）
const statusPanelRef = ref(null)

// 初始 Tab 取自 URL ?tab=（非法值回落到「RTP 状态管理」）
const initialTab = TAB_KEYS.includes(route.query.tab) ? route.query.tab : 'status'
const activeTab = ref(initialTab)
// 懒挂载：首次切入才发请求加载，挂载后不再销毁，保留筛选/分页/抽屉等页面状态
const loaded = reactive({ status: false, warning: false })
loaded[initialTab] = true

function switchTab(key) {
  if (activeTab.value === key) return
  activeTab.value = key
  loaded[key] = true
  // replace 同步 URL，不污染浏览历史
  if (route.query.tab !== key) {
    router.replace({ query: { ...route.query, tab: key } })
  }
}

// 支持浏览器前进/后退及外部链接切区
watch(() => route.query.tab, (v) => {
  const key = TAB_KEYS.includes(v) ? v : 'status'
  if (key !== activeTab.value) {
    activeTab.value = key
    loaded[key] = true
  }
})

function reloadStatus() {
  statusPanelRef.value?.reload?.()
}
</script>

<style lang="scss" scoped>
@use "@/assets/styles/roster-kit.scss" as *;

.ha-tabs {
  margin-top: 4px;
}

.ha-block {
  display: block;
  margin-top: 16px;

  &:last-child { margin-bottom: 0; }
}
/* 面板功能导语（原独立页副标题，tab 化后保留在白卡上方） */
.ha-block-intro {
  margin: 0 0 10px 2px;
  font-size: 13px;
  line-height: 1.5;
  color: $rk-text-3;
}
</style>
