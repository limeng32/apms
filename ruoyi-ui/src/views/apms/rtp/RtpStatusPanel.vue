<template>
  <section class="rtp-panel" :class="{ 'is-touch-device': isCoarsePointer }">
    <div class="ha-section-head">
      <h2 class="ha-section-title">RTP 状态管理</h2>
      <p class="ha-section-sub">
        全队 {{ summary.total }} 人 · 已评估 {{ summary.green + summary.yellow + summary.red }} 人 ·
        点击卡片查看详情与变更时间线<template v-if="canEdit && !isCoarsePointer"> · 拖拽卡片更新状态</template><template v-else-if="canEdit"> · 点卡片「改状态」更新状态</template>
      </p>
    </div>

    <!-- ===== KPI 卡带（4 张） ===== -->
    <div class="rk-kpi-grid is-4">
      <div class="rk-kpi-card" v-for="k in kpiCards" :key="k.label">
        <span class="rk-kpi-accent" :style="{ background: k.accent }"></span>
        <div class="rk-kpi-label">{{ k.label }}</div>
        <div class="rk-kpi-value">{{ k.value }}<span class="rk-kpi-unit">人</span></div>
        <span class="rk-kpi-chip" :class="k.chipTone">{{ k.chip }}</span>
      </div>
    </div>

    <!-- ===== 筛选（看板列本身即状态维度，只留队伍 + 姓名） ===== -->
    <div class="rk-filter">
      <label class="rk-group">
        <span class="rk-label">队伍</span>
        <select v-model="filters.deptId" class="rk-select rt-select-team">
          <option :value="null">全部队伍</option>
          <option v-for="d in flatDepts" :key="d.deptId" :value="d.deptId">
            {{ '　'.repeat(d.depth) }}{{ d.deptName }}
          </option>
        </select>
      </label>
      <label class="rk-group">
        <span class="rk-label">姓名</span>
        <input v-model="filters.keyword" class="rk-input" type="text" placeholder="队员姓名" />
      </label>
      <div class="rk-filter-right">
        <button v-if="canEdit" type="button" class="rk-btn rk-btn-sm rk-btn-primary"
                @click="openBatch()">
          <el-icon><EditPen /></el-icon>批量评估
        </button>
        <button v-if="canEdit && confirmHidden" type="button" class="rk-btn-reset"
                title="状态变更当前无需确认即生效，点击恢复确认提示" @click="restoreConfirm">
          <el-icon><CircleCheck /></el-icon>恢复变更确认
        </button>
        <button type="button" class="rk-btn-reset" @click="resetFilter">
          <el-icon><RefreshLeft /></el-icon>重置
        </button>
      </div>
    </div>

    <!-- ===== 操作指引条（可关闭，偏好持久化） ===== -->
    <div v-if="canEdit && !guideHidden" class="rt-guide-bar">
      <el-icon class="rt-guide-ic"><Pointer /></el-icon>
      <div class="rt-guide-text">
        <template v-if="isCoarsePointer">
          <!-- 触屏设备不启用原生拖拽：iOS Safari 会把拖拽文本（队员ID）带去搜索引擎 -->
          <b>手机/平板更新 RTP 状态：</b>
          点队员卡片上的<b>「改状态」</b>选择红/黄/绿，或<b>点击卡片</b>在详情中调整；
          也可用顶部「批量评估」。
        </template>
        <template v-else>
          <b>更新 RTP 状态有两种方式：</b>
          ① 将队员卡片<b>拖拽</b>到下方对应状态列（红/黄/绿），确认后生效；
          ② <b>点击卡片</b>查看详情并选择状态，或直接点卡片右上角的「改状态」。
        </template>
        <button type="button" class="rt-guide-replay" @click="startTour">再看一次引导</button>
      </div>
      <button type="button" class="rt-guide-close" title="不再提示" @click="hideGuide">
        <el-icon><Close /></el-icon>
      </button>
    </div>

    <!-- ===== RTP 看板（红/黄/绿/灰 四列） ===== -->
    <div v-loading="loading" class="rk-kanban-grid" id="rt-kanban-grid">
      <section
        v-for="col in COLUMNS"
        :key="col.key"
        class="rk-kanban-col"
        :class="[col.tone, { 'is-dragover': dragOverKey === col.key }]"
        @dragover="onDragOver(col.key, $event)"
        @dragenter="onDragOver(col.key, $event)"
        @dragleave="onDragLeave(col.key, $event)"
        @drop="onDrop(col.key, $event)"
      >
        <div class="rk-kanban-head" :class="{ 'is-collapsible': col.collapse }"
             @click="col.collapse && toggleCollapse(col.key)">
          <span class="rk-kanban-dot"></span>
          <span class="rk-kanban-title">{{ col.title }}</span>
          <span class="rk-kanban-count rk-mono">{{ columnList(col.key).length }}</span>
          <button v-if="canEdit && col.key === 'na' && columnList('na').length"
                  type="button" class="rt-batch-first"
                  title="批量为当前筛选出的未评估队员做首次评估"
                  @click.stop="openBatch(columnList('na').map(a => a.athleteId))">
            批量首评
          </button>
          <span class="rk-kanban-hint" v-if="canEdit && !col.collapse">{{ col.hint }}</span>
          <el-icon v-if="col.collapse" class="rt-col-caret"
                   :class="{ 'is-open': !collapsed[col.key] }"><ArrowRight /></el-icon>
        </div>

        <!-- 折叠态：全名胶囊墙（人数多、无需细节的两列），点列头展开 -->
        <div v-if="col.collapse && collapsed[col.key]" class="rt-avatar-wall">
          <span v-for="row in columnList(col.key)"
                :key="row.athleteId"
                class="rt-name-chip"
                :style="{ background: avatarColor(row) }"
                :title="(row.athleteTeam || '无队伍') + ' · #' + row.athleteId + '（点击查看详情）'"
                @click="openDrawer(row)">
            {{ row.athleteName || '未评估' }}
          </span>
          <span v-if="!loading && columnList(col.key).length === 0" class="rk-kanban-empty">暂无队员</span>
        </div>

        <div v-else class="rk-kanban-body">
          <div
            v-for="row in pagedColumnList(col.key)"
            :key="row.athleteId"
            class="rk-kanban-card"
            :class="{ 'is-dragging': dragId === row.athleteId, 'is-readonly': !canEdit }"
            :draggable="canEdit && !isCoarsePointer"
            @dragstart="onDragStart(row, $event)"
            @dragend="onDragEnd"
            @click="openDrawer(row)"
          >
            <div class="rk-kanban-card-top">
              <span class="rk-avatar rt-avatar" :style="{ background: avatarColor(row) }">
                {{ (row.athleteName || '?').charAt(0) }}
              </span>
              <span class="rk-kanban-card-name">
                {{ row.athleteName || '未评估' }}
                <GenderBadge :gender="row.athleteGender" :size="14"/>
              </span>
              <!-- 点击式状态切换（管理系统更常见的交互）：阻止冒泡，避免触发卡片详情抽屉 -->
              <el-dropdown
                v-if="canEdit && statusOptions(row).length"
                trigger="click"
                placement="bottom-end"
                @command="(key) => onCardCommand(row, key)"
                @click.stop
              >
                <span class="rt-card-set" @click.stop title="点击切换状态">
                  改状态<el-icon class="rt-card-set-caret"><ArrowDown /></el-icon>
                </span>
                <template #dropdown>
                  <el-dropdown-menu>
                    <el-dropdown-item v-for="o in statusOptions(row)" :key="o.key" :command="o.key">
                      {{ o.label }}
                    </el-dropdown-item>
                  </el-dropdown-menu>
                </template>
              </el-dropdown>
            </div>
            <div class="rk-kanban-card-sub">{{ row.athleteTeam || '—' }} · #{{ row.athleteId }}</div>
            <template v-if="row.status">
              <div v-if="row.reason" class="rk-kanban-card-reason">{{ row.reason }}</div>
              <div v-if="row.trainingLimit" class="rk-kanban-card-limit">限制：{{ row.trainingLimit }}</div>
              <div class="rk-kanban-card-foot">
                <span v-if="row.nextReviewDate"
                      :class="{ 'is-overdue': isOverdue(row.nextReviewDate), 'is-soon': isSoon(row.nextReviewDate) }">
                  复检 {{ row.nextReviewDate }}
                </span>
                <span v-else>未设复检</span>
                <span class="rt-card-time rk-mono">{{ (row.updatedTime || '').replace('T', ' ').substring(5, 10) }}</span>
              </div>
            </template>
            <div v-else class="rk-kanban-card-foot">
              <span>尚未评估</span>
            </div>
          </div>
          <div v-if="!loading && columnList(col.key).length === 0" class="rk-kanban-empty">暂无队员</div>
          <!-- 展开卡片态：该列超过 10 人时列内独立分页（收起胶囊墙不裁切、显示全部） -->
          <RkPager
            v-if="!loading && columnList(col.key).length > PAGE_SIZE"
            mini
            :page="columnPage[col.key]"
            :total="columnList(col.key).length"
            :page-size="PAGE_SIZE"
            @update:page="columnPage[col.key] = $event"
          />
        </div>
      </section>
    </div>

    <!-- ========== 编辑弹窗 ========== -->
    <el-dialog :title="editMode === 'new' ? '新增 RTP 评估' : '更新 RTP 状态'" v-model="showEdit" width="520px" append-to-body>
      <el-form :model="editForm" label-width="100px">
        <el-form-item label="队员">
          <span class="edit-athlete">{{ currentAthlete?.athleteName || '—' }} (ID: {{ editForm.athleteId }})</span>
        </el-form-item>
        <el-form-item label="当前状态" required>
          <el-radio-group v-model="editForm.status">
            <el-radio value="g">🟢 正常参训</el-radio>
            <el-radio value="y">🟡 限制参训</el-radio>
            <el-radio value="r">🔴 不建议训练</el-radio>
          </el-radio-group>
        </el-form-item>
        <el-form-item label="标记原因">
          <el-input v-model="editForm.reason" type="textarea" :rows="2"
                    :placeholder="editForm.status === 'g' ? '康复完成 / 综合评估正常…' : '如：腘绳肌轻度拉伤恢复期'"/>
        </el-form-item>
        <el-form-item v-if="editForm.status !== 'g'" label="训练限制">
          <el-input v-model="editForm.trainingLimit" placeholder="如：限制长距离 / 避免高强度间歇"/>
        </el-form-item>
        <el-form-item label="下次复检">
          <el-date-picker v-model="editForm.nextReviewDate" type="date" value-format="YYYY-MM-DD"
                          placeholder="选择日期" style="width:100%"/>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="showEdit = false">取消</el-button>
        <el-button type="primary" :loading="saving" @click="submitEdit">保存</el-button>
      </template>
    </el-dialog>

    <!-- ========== RTP 详情抽屉 ========== -->
    <el-drawer v-model="drawer" :size="drawerSize" :with-header="false" destroy-on-close
               class="rt-drawer-wrap" :style="drawerPanelStyle">
      <div class="rt-drawer" v-if="currentAthlete" v-drawer-swipe="handleSwipeClose">
        <!-- 抽屉头：人（固定，不随内容滚动） -->
        <div class="rt-drawer-head">
          <div class="rt-drawer-title">
            <span class="rk-avatar rt-avatar rt-avatar-lg" :style="{ background: avatarColor(currentAthlete) }">
              {{ (currentAthlete.athleteName || '?').charAt(0) }}
            </span>
            <div class="rt-drawer-id">
              <div class="rt-drawer-name">
                {{ currentAthlete.athleteName || '未评估' }}
                <GenderBadge :gender="currentAthlete.athleteGender" :size="16"/>
                <span class="rk-status-badge" :class="statusTone(currentAthlete.status)">
                  <i class="rk-status-dot"></i>{{ statusLabel(currentAthlete.status) }}
                </span>
              </div>
              <div class="rt-drawer-sub">
                {{ currentAthlete.athleteTeam || '无队伍' }} · #{{ currentAthlete.athleteId }}
              </div>
            </div>
          </div>
          <button type="button" class="rt-drawer-close" @click="drawer = false">
            <el-icon><Close /></el-icon>
          </button>
        </div>

        <!-- 内容体：独立纵向滚动，头部固定 -->
        <div class="rt-drawer-body">
        <!-- 当前状态卡 -->
        <div class="rk-rtp-panel" :class="statusTone(currentAthlete.status)">
          <div class="rk-rtp-icon" :class="statusTone(currentAthlete.status)">
            <el-icon><component :is="statusIcon(currentAthlete.status)" /></el-icon>
          </div>
          <div class="rt-panel-main">
            <div class="rk-rtp-label">当前 RTP 状态</div>
            <div class="rk-rtp-value">{{ statusLabel(currentAthlete.status) }}</div>
            <div class="rk-rtp-meta">
              <div v-if="currentAthlete.reason">原因：{{ currentAthlete.reason }}</div>
              <div v-if="currentAthlete.trainingLimit">训练限制：{{ currentAthlete.trainingLimit }}</div>
              <div v-if="currentAthlete.nextReviewDate">
                下次复检：<span :class="{ 'is-overdue': isOverdue(currentAthlete.nextReviewDate) }">{{ currentAthlete.nextReviewDate }}</span>
              </div>
              <div v-if="!currentAthlete.status">暂无评估记录，可通过下方操作完成首次评估</div>
            </div>
            <div class="rk-rtp-foot">
              更新人：{{ currentAthlete.updatedBy || '—' }} · {{ formatDT(currentAthlete.updatedTime) }}
            </div>
          </div>
        </div>

        <!-- 快捷操作 -->
        <div class="rt-quick" v-hasPermi="['apms:rtp:edit']">
          <button v-if="currentAthlete.status !== 'g'" type="button"
                  class="rk-btn rk-btn-sm rt-qg" @click="quickSet('g')">标记 正常参训</button>
          <button v-if="currentAthlete.status !== 'y'" type="button"
                  class="rk-btn rk-btn-sm rt-qy" @click="quickSet('y')">标记 限制参训</button>
          <button v-if="currentAthlete.status !== 'r'" type="button"
                  class="rk-btn rk-btn-sm rt-qr" @click="quickSet('r')">标记 不建议训练</button>
          <button type="button" class="rk-btn rk-btn-sm" @click="showEditDialog(currentAthlete)">详细编辑…</button>
        </div>

        <!-- 变更时间线 -->
        <div class="rt-section-title">
          RTP 变更时间线
          <span class="rt-section-sub">共 {{ logList.length }} 条记录</span>
        </div>
        <el-timeline v-if="logList.length" class="rt-timeline">
          <el-timeline-item v-for="log in logList" :key="log.id"
                            :timestamp="formatDT(log.operateTime)"
                            placement="top"
                            :color="logDotColor(log.toStatus)">
            <div class="tl-main">
              <div class="tl-flow">
                <span v-if="log.fromStatus" class="rk-status-badge" :class="statusTone(log.fromStatus)">
                  <i class="rk-status-dot"></i>{{ statusLabel(log.fromStatus) }}
                </span>
                <span class="tl-arrow">→</span>
                <span class="rk-status-badge" :class="statusTone(log.toStatus)">
                  <i class="rk-status-dot"></i>{{ statusLabel(log.toStatus) }}
                </span>
              </div>
              <div v-if="log.reason" class="tl-reason">{{ log.reason }}</div>
              <div v-if="log.trainingLimit" class="tl-limit">限制：{{ log.trainingLimit }}</div>
              <div class="tl-operator">操作人：{{ log.operatorName || '—' }}</div>
            </div>
          </el-timeline-item>
        </el-timeline>
        <div v-else class="rt-tl-empty">暂无变更记录</div>

        <!-- 清除状态 -->
        <div class="rk-drawer-foot" v-if="currentAthlete.status" v-hasPermi="['apms:rtp:clear']">
          <button type="button" class="rk-btn rk-btn-sm rk-btn-danger" @click="handleClear(currentAthlete)">
            清除状态（回到未评估）
          </button>
        </div>
        </div>
        <!-- /rt-drawer-body -->
      </div>
    </el-drawer>

    <!-- ========== 首次使用引导蒙层（仅自动播放一次，可在指引条中重播） ==========
         注意：element-plus 2.13 的 el-tour 不支持 :steps 属性，必须用 el-tour-step 插槽声明步骤，
         否则内容浮层为空（只剩遮罩+白条）并锁住全屏 -->
    <el-tour v-model="tourOpen" @close="finishTour" @finish="finishTour">
      <!-- 触屏端不教拖拽（iOS Safari 不支持，已禁用）：只播点击操作这一步 -->
      <el-tour-step
        v-if="!isCoarsePointer"
        target=".rk-kanban-col.tone-red .rk-kanban-head"
        title="方式①：拖拽更新状态"
        description="按住任意队员卡片，拖到红/黄/绿任一状态列，松开后在确认框中点确定即完成变更。"
        placement="bottom"
      />
      <el-tour-step
        v-if="fullList.length"
        target=".rk-kanban-card"
        :title="isCoarsePointer ? '如何更新状态' : '方式②：点击操作'"
        :description="isCoarsePointer
          ? '点队员卡片右上角「改状态」即可选择红/黄/绿；也可点击卡片查看详情与变更时间线，或用顶部「批量评估」。'
          : '点击卡片可查看详情与变更时间线；不习惯拖拽时，点卡片右上角「改状态」即可直接选择状态。'"
        :placement="isCoarsePointer ? 'bottom' : 'right'"
      />
    </el-tour>

    <!-- ========== 批量评估弹窗（选人 → 统一/逐人结论 → 结果重试） ========== -->
    <RtpBatchAssessDialog v-model="batchVisible" :athletes="fullList"
                         :preset-athlete-ids="batchPresetIds"
                         @success="loadAll"/>
  </section>
</template>

<script setup name="RtpStatusPanel">
import { listStatus, getLog, updateStatus, clearStatus } from '@/api/apms/rtp'
import { listAthlete } from '@/api/apms/athlete'
import { listDept } from '@/api/system/dept'
import { checkPermi } from '@/utils/permission'
import { ElMessageBox, ElCheckbox } from 'element-plus'
import { Close, RefreshLeft, CircleCheck, Warning, CircleClose, QuestionFilled, ArrowRight, ArrowDown, Pointer, EditPen } from '@element-plus/icons-vue'
import GenderBadge from '@/components/GenderBadge/index.vue'
import RkPager from '@/components/RkPager/index.vue'
import RtpBatchAssessDialog from './RtpBatchAssessDialog.vue'
import { ageAvatarColor } from '@/utils/athleteAvatar'
import { useDrawerOffset, useDrawerSize } from '@/utils/drawerOffset'
import { useDrawerHistory } from '@/utils/useDrawerHistory'
import { vDrawerSwipe } from '@/utils/drawerSwipe'

const { proxy } = getCurrentInstance()

// 后端 updateStatus 要求 apms:rtp:edit（此前误写为 apms:athlete:edit，
// 导致仅被授予健康写权限的 medic 无法拖拽/快捷标记）
const canEdit = checkPermi(['apms:rtp:edit'])

// ========= 字典 =========
const COLUMNS = [
  { key: 'r', title: '不建议训练', tone: 'tone-red', hint: '拖入即停训' },
  { key: 'y', title: '限制参训', tone: 'tone-amber', hint: '拖入即限制' },
  { key: 'g', title: '正常参训', tone: 'tone-green', collapse: true },
  { key: 'na', title: '未评估', tone: 'tone-gray', collapse: true }
]
/* 人数多、无需细节的两列默认折叠（只显示姓氏首字）；状态不跨会话记忆 */
const collapsed = reactive({ g: true, na: true })
function toggleCollapse(key) {
  collapsed[key] = !collapsed[key]
}
const statusLabel = (s) => s === 'g' ? '正常参训' : s === 'y' ? '限制参训' : s === 'r' ? '不建议训练' : '未评估'
const statusTone  = (s) => s === 'g' ? 'tone-green' : s === 'y' ? 'tone-amber' : s === 'r' ? 'tone-red' : 'tone-gray'
const statusIcon  = (s) => s === 'g' ? CircleCheck : s === 'y' ? Warning : s === 'r' ? CircleClose : QuestionFilled
const logDotColor = (s) => s === 'g' ? '#16A34A' : s === 'y' ? '#D97706' : s === 'r' ? '#DC2626' : '#94A3B8'

const avatarColor = (row) => ageAvatarColor(row.athleteAge)

function formatDT(d) { if (!d) return '—'; return String(d).substring(0, 19).replace('T', ' ') }
function isOverdue(d) { return d && new Date(d) < new Date() }
function isSoon(d)    { return d && !isOverdue(d) && (new Date(d) - new Date()) < 14 * 86400000 }

// ========= 数据 =========
const loading = ref(false)
const fullList = ref([])      // 含未评估（全员）
const allAthletes = ref([])

const summary = reactive({ green: 0, yellow: 0, red: 0, notAssessed: 0, total: 0 })

const filters = reactive({ deptId: null, keyword: '' })
const deptOpts = ref([])

/* 部门树拍平（原生 select 用，缩进体现层级） */
const flatDepts = computed(() => {
  const out = []
  const walk = (nodes, depth) => {
    (nodes || []).forEach(n => {
      out.push({ deptId: n.deptId, deptName: n.deptName, depth })
      if (n.children && n.children.length) walk(n.children, depth + 1)
    })
  }
  walk(deptOpts.value, 0)
  return out
})

const kpiCards = computed(() => [
  { label: '正常参训', value: summary.green, accent: '#16A34A', chip: '可正常参加训练', chipTone: 'tone-ok' },
  { label: '限制参训', value: summary.yellow, accent: '#D97706', chip: '需关注训练安排', chipTone: 'tone-warn' },
  { label: '不建议训练', value: summary.red, accent: '#DC2626', chip: '停训管理中', chipTone: 'tone-risk' },
  { label: '未评估', value: summary.notAssessed, accent: '#94A3B8', chip: '待完成首次评估', chipTone: '' }
])

// ========= 加载 =========
function loadAll() {
  loading.value = true
  Promise.all([
    listStatus(),
    listAthlete({ pageNum: 1, pageSize: 500 }),
    listDept({ pageNum: 1, pageSize: 500 })
  ]).then(([rtpRes, athRes, deptRes]) => {
    const rtpArr = rtpRes.data || []
    const athArr = (athRes.rows || [])
    fullList.value = athArr.map(a => {
      const r = rtpArr.find(x => x.athleteId === a.athleteId)
      return {
        athleteId: a.athleteId,
        athleteName: a.name,
        athleteGender: a.gender,
        athleteAge: a.age,
        athleteTeam: (r && r.athleteTeam) || a.primaryTeamName || '—',
        position: a.position,
        status: r ? r.status : null,
        reason: r ? r.reason : null,
        trainingLimit: r ? r.trainingLimit : null,
        nextReviewDate: r ? r.nextReviewDate : null,
        updatedBy: r ? r.updatedBy : null,
        updatedTime: r ? r.updatedTime : null
      }
    })
    allAthletes.value = athArr

    summary.green = rtpArr.filter(r => r.status === 'g').length
    summary.yellow = rtpArr.filter(r => r.status === 'y').length
    summary.red = rtpArr.filter(r => r.status === 'r').length
    summary.notAssessed = athArr.length - rtpArr.length
    summary.total = athArr.length

    deptOpts.value = Array.isArray(deptRes.data) ? deptRes.data : []
  }).finally(() => { loading.value = false })
}

// 供外部（如风险预警采纳后）刷新本面板
defineExpose({ reload: loadAll })

// ========= 批量评估弹窗 =========
const batchVisible = ref(false)
const batchPresetIds = ref([])
function openBatch(presetIds) {
  batchPresetIds.value = Array.isArray(presetIds) ? presetIds : []
  batchVisible.value = true
}

// ========= 筛选（按队名匹配）；每列独立分页（仅展开卡片态分页，收起胶囊墙显示全部） =========
const PAGE_SIZE = 10
const filteredList = computed(() => {
  const kw = (filters.keyword || '').trim().toLowerCase()
  let deptName = null
  if (filters.deptId != null) {
    deptName = flatDepts.value.find(d => d.deptId === filters.deptId)?.deptName ?? null
  }
  return fullList.value.filter(row => {
    if (deptName && row.athleteTeam !== deptName) return false
    if (kw && !(row.athleteName || '').toLowerCase().includes(kw)) return false
    return true
  })
})

// 该列（筛选后）全部成员：收起胶囊墙与列头计数用
function columnList(key) {
  return filteredList.value.filter(r => (r.status || 'na') === key)
}
// 每列各自的页码
const columnPage = reactive({ r: 1, y: 1, g: 1, na: 1 })
// 展开卡片态：每页 10 人
function pagedColumnList(key) {
  const all = columnList(key)
  const p = columnPage[key] || 1
  return all.slice((p - 1) * PAGE_SIZE, p * PAGE_SIZE)
}
// 筛选变化时所有列回到第 1 页
watch(() => [filters.keyword, filters.deptId], () => {
  Object.keys(columnPage).forEach(k => { columnPage[k] = 1 })
})
// 状态变更导致某列人数减少时收敛该列页码
watch(filteredList, () => {
  Object.keys(columnPage).forEach(k => {
    const maxPage = Math.max(1, Math.ceil(columnList(k).length / PAGE_SIZE))
    if (columnPage[k] > maxPage) columnPage[k] = maxPage
  })
}, { flush: 'post' })
function resetFilter() { filters.deptId = null; filters.keyword = '' }

// ========= 拖拽（弹确认后落库；清除走 clearStatus，其余走 updateStatus） =========
// 触屏（手机/平板）不启用 HTML5 拖拽：iOS Safari 对 draggable 支持不完整，
// 松手未命中投放区时会把 dataTransfer 里的文本（运动员ID）带去系统搜索/查词典页，
// 表现为"报错并跳到搜索 ID 的页面"。触屏改用卡片上的「改状态」点击交互。
//
// 检测必须双保险：
// ① (pointer: coarse)：iPhone / 安卓默认模式命中；
// ② iPadOS 的 Safari 默认「请求桌面网站」、iPhone 也可对单站开启该模式，此时浏览器
//    伪装成 Mac：pointer 上报 fine、hover 上报 hover、UA 是 Macintosh，①完全失效；
//    该模式下唯一稳定的触屏特征是 navigator.maxTouchPoints > 0 且支持 touch 事件。
//    （触屏笔记本同样命中，但 HTML5 拖放在触屏上本就不工作，点击交互不受影响。）
function detectCoarsePointer() {
  if (typeof window === 'undefined') return false
  if (typeof window.matchMedia === 'function'
      && window.matchMedia('(pointer: coarse)').matches) {
    return true
  }
  return typeof navigator !== 'undefined'
    && (navigator.maxTouchPoints || 0) > 0
    && ('ontouchstart' in window)
}
const isCoarsePointer = detectCoarsePointer()
const dragId = ref(null)
const dragOverKey = ref(null)

function onDragStart(row, ev) {
  // 双保险：正常情况下触屏卡片 draggable=false 不会触发本事件；
  // 个别浏览器（桌面网站模式伪装、厂商 ROM）判定可能不一致，再拦一次
  if (!canEdit || isCoarsePointer) { ev.preventDefault(); return }
  dragId.value = row.athleteId
  if (ev.dataTransfer) {
    ev.dataTransfer.effectAllowed = 'move'
    // 不用 text/plain：iOS Safari 在拖拽未命中投放区时会把纯文本载荷（运动员ID）
    // 当搜索词跳系统搜索/查词典页。投放逻辑只依赖闭包 dragId，不读载荷
    try { ev.dataTransfer.setData('application/x-apms-athlete', String(row.athleteId)) } catch (e) { /* 忽略 */ }
  }
}
function onDragEnd() {
  dragId.value = null
  dragOverKey.value = null
}
function onDragOver(key, ev) {
  if (!canEdit || dragId.value == null) return
  ev.preventDefault()
  if (ev.dataTransfer) ev.dataTransfer.dropEffect = 'move'
  dragOverKey.value = key
  // 折叠的目标列在拖拽悬停时自动展开，便于看清投放位置
  if (collapsed[key] === true) collapsed[key] = false
}
function onDragLeave(key, ev) {
  // 进入子元素时不清高亮，只有真正离开列才清
  const next = ev.relatedTarget
  if (next && ev.currentTarget && ev.currentTarget.contains(next)) return
  if (dragOverKey.value === key) dragOverKey.value = null
}
function onDrop(key) {
  const athleteId = dragId.value
  onDragEnd()
  if (!canEdit || athleteId == null) return
  const row = fullList.value.find(r => r.athleteId === athleteId)
  if (row) applyStatusChange(row, key)
}

/**
 * 统一的状态变更流程（拖拽投放与卡片「改状态」下拉共用，保证两种操作口径一致）：
 * 确认框 → 清除走 clearStatus / 其余走 updateStatus → 刷新看板与抽屉时间线
 */
// 确认框「不再显示」偏好：勾选后拖拽投放 / 卡片改状态都直接生效，可在筛选条随时恢复
const SKIP_CONFIRM_KEY = 'apms-rtp-confirm-hidden'
const confirmHidden = ref(localStorage.getItem(SKIP_CONFIRM_KEY) === '1')
function restoreConfirm() {
  localStorage.removeItem(SKIP_CONFIRM_KEY)
  confirmHidden.value = false
  proxy.$modal.msgSuccess('已恢复「更新 RTP 状态」确认提示')
}

function applyStatusChange(row, key) {
  const fromKey = row.status || 'na'
  if (fromKey === key) return
  const athleteId = row.athleteId
  const targetLabel = key === 'na' ? '未评估（清除当前状态）' : statusLabel(key)

  const execute = () => {
    const req = key === 'na'
      ? clearStatus(athleteId, {})
      : updateStatus({
        athleteId,
        status: key,
        reason: null,
        trainingLimit: key === 'g' ? null : '待补充',
        nextReviewDate: null
      })
    req.then(() => {
      proxy.$modal.msgSuccess('RTP 状态已更新')
      loadAll()
      if (drawer.value && currentAthlete.value && currentAthlete.value.athleteId === athleteId) {
        getLog(athleteId).then(res => { logList.value = res.data || [] })
      }
    }).catch(() => {})
  }

  // 已勾选「不再显示」：跳过确认直接执行
  if (confirmHidden.value) return execute()

  const dontShow = ref(false)
  ElMessageBox.confirm(
    h('div', [
      h('div', { style: 'line-height:1.7' },
        `确认将「${row.athleteName}」的 RTP 状态标记为「${targetLabel}」？`),
      h(ElCheckbox, {
        style: 'display:inline-flex;margin-top:12px;color:#606266;font-size:13px;white-space:normal',
        'onUpdate:modelValue': v => { dontShow.value = v }
      }, () => '不再显示此确认（拖拽/改状态时直接生效，可在列表上方恢复）')
    ]),
    '更新 RTP 状态',
    { confirmButtonText: '确定', cancelButtonText: '取消', type: 'warning', closeOnClickModal: false }
  ).then(() => {
    if (dontShow.value) {
      localStorage.setItem(SKIP_CONFIRM_KEY, '1')
      confirmHidden.value = true
    }
    execute()
  }).catch(() => {})
}

// 卡片「改状态」下拉选项：不列出当前所处状态
const STATUS_OPTIONS = [
  { key: 'g', label: '🟢 正常参训' },
  { key: 'y', label: '🟡 限制参训' },
  { key: 'r', label: '🔴 不建议训练' }
]
function statusOptions(row) {
  const cur = row.status || 'na'
  return STATUS_OPTIONS.filter(o => o.key !== cur)
}
function onCardCommand(row, key) {
  applyStatusChange(row, key)
}

// ========= 详情抽屉 =========
const drawer = ref(false)
const currentId = ref(null)
const logList = ref([])

// 抽屉顶栏偏移（避开 fixed navbar/tagsView）+ 窄屏全宽（桌面保持 460px）
const { drawerPanelStyle } = useDrawerOffset()
const { drawerSize } = useDrawerSize('460px')
// H5：系统返回手势（左沿滑动/Android 返回键）优先关抽屉而非路由后退
useDrawerHistory(drawer)
// H5：面板内向右跟手滑动关闭
function handleSwipeClose() {
  drawer.value = false
}

// 用 computed 保持详情在 loadAll 后不陈旧
const currentAthlete = computed(() =>
  currentId.value == null ? null : fullList.value.find(r => r.athleteId === currentId.value) || null
)

function openDrawer(row) {
  currentId.value = row.athleteId
  logList.value = []
  drawer.value = true
  if (row.athleteId) {
    getLog(row.athleteId).then(res => { logList.value = res.data || [] })
  }
}

// ========= 编辑 =========
const showEdit = ref(false)
const saving = ref(false)
const editMode = ref('update')
const editForm = reactive({ athleteId: null, status: 'g', reason: '', trainingLimit: '', nextReviewDate: null })

function showEditDialog(row) {
  currentId.value = row.athleteId
  editForm.athleteId = row.athleteId
  editForm.status = row.status || 'g'
  editForm.reason = row.reason || ''
  editForm.trainingLimit = row.trainingLimit || ''
  editForm.nextReviewDate = row.nextReviewDate || null
  showEdit.value = true
}

function quickSet(status) {
  if (!currentAthlete.value) return
  proxy.$prompt('请输入标记原因（可选）', '快速更新 RTP 状态', {
    inputType: 'textarea', inputPlaceholder: '如：康复完成、赛前评估正常…',
    confirmButtonText: '确认更新', cancelButtonText: '取消'
  }).then(({ value: reason }) => {
    saving.value = true
    updateStatus({
      athleteId: currentAthlete.value.athleteId,
      status, reason,
      trainingLimit: status === 'g' ? null : '待补充',
      nextReviewDate: null
    }).then(() => {
      proxy.$modal.msgSuccess('RTP 状态已更新')
      loadAll()
      getLog(currentAthlete.value.athleteId).then(res => { logList.value = res.data || [] })
    }).finally(() => saving.value = false)
  }).catch(() => {})
}

function submitEdit() {
  saving.value = true
  updateStatus({
    athleteId: editForm.athleteId,
    status: editForm.status,
    reason: editForm.reason || null,
    trainingLimit: editForm.trainingLimit || null,
    nextReviewDate: editForm.nextReviewDate || null
  }).then(() => {
    proxy.$modal.msgSuccess('RTP 状态已更新')
    showEdit.value = false
    loadAll()
    if (currentId.value != null) {
      getLog(currentId.value).then(res => { logList.value = res.data || [] })
    }
  }).finally(() => saving.value = false)
}

function handleClear(row) {
  proxy.$modal.confirm(`确认清除 ${row.athleteName} 的 RTP 状态？将回到"未评估"。`, '清除 RTP 状态').then(() => {
    clearStatus(row.athleteId, {}).then(() => {
      proxy.$modal.msgSuccess('已清除')
      loadAll()
      drawer.value = false
      currentId.value = null
      logList.value = []
    })
  }).catch(() => {})
}

// ========= 操作指引：指引条（可永久关闭）+ 首次使用引导蒙层（仅一次，可重播） =========
const GUIDE_BAR_KEY = 'apms-rtp-guide-hidden'
const TOUR_DONE_KEY = 'apms-rtp-tour-done-v1'

const guideHidden = ref(localStorage.getItem(GUIDE_BAR_KEY) === '1')
function hideGuide() {
  guideHidden.value = true
  localStorage.setItem(GUIDE_BAR_KEY, '1')
}

const tourOpen = ref(false)
/** 是否有可播放的步骤：触屏端只剩「点击操作」一步，依赖看板至少有一张卡片 */
function tourHasSteps() {
  return !isCoarsePointer || fullList.value.length > 0
}
function startTour() {
  if (!tourHasSteps()) return // 无步骤时打开 el-tour 会只剩遮罩锁住全屏
  tourOpen.value = true
}
function finishTour() {
  tourOpen.value = false
  localStorage.setItem(TOUR_DONE_KEY, '1')
}
// 首次进入（有编辑权限且未看过）：看板数据渲染完成后自动播放一次
let tourTried = false
watch(loading, (v) => {
  if (!v && canEdit && !tourTried && localStorage.getItem(TOUR_DONE_KEY) !== '1') {
    tourTried = true
    if (!tourHasSteps()) return
    nextTick(() => setTimeout(() => { tourOpen.value = true }, 250))
  }
})

loadAll()
</script>

<style lang="scss" scoped>
@use "@/assets/styles/roster-kit.scss" as *;

.rtp-panel {
  background: #fff;
  border: 1px solid $rk-line;
  border-radius: 16px;
  padding: 20px 22px 24px;
}

/* 面板区块头（合并页中充当分区标题） */
.ha-section-head {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  gap: 6px 12px;
  margin-bottom: 16px;
}
.ha-section-title {
  margin: 0;
  font-size: 17px;
  font-weight: 700;
  color: $rk-text-1;
  position: relative;
  padding-left: 10px;
  &::before {
    content: '';
    position: absolute;
    left: 0; top: 50%;
    transform: translateY(-50%);
    width: 4px; height: 16px;
    border-radius: 2px;
    background: $rk-brand-600;
  }
}
.ha-section-sub {
  margin: 0;
  font-size: 12px;
  color: $rk-text-3;
}

.rt-select-team { width: 170px; }
.rt-avatar {
  width: 30px;
  height: 30px;
  font-size: 13px;
}
.rt-card-time { margin-left: auto; color: $rk-text-3; }

/* ===== 操作指引条 ===== */
.rt-guide-bar {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  margin: 0 0 14px;
  padding: 10px 12px;
  border: 1px solid rgba(37, 99, 235, .22);
  border-radius: 12px;
  background: linear-gradient(180deg, #f5f8ff, #eef4ff);
}
.rt-guide-ic { flex: none; margin-top: 2px; font-size: 16px; color: $rk-brand-600; }
.rt-guide-text {
  flex: 1;
  font-size: 12.5px;
  line-height: 20px;
  color: #334155;
  b { color: #1e293b; }
}
.rt-guide-replay {
  margin-left: 8px;
  padding: 0;
  border: none;
  background: none;
  font-size: 12px;
  color: $rk-brand-600;
  cursor: pointer;
  &:hover { text-decoration: underline; }
}
.rt-guide-close {
  flex: none;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 24px;
  border: none;
  border-radius: 7px;
  background: transparent;
  color: #64748b;
  cursor: pointer;
  &:hover { background: rgba(37, 99, 235, .1); color: #1e293b; }
}

/* ===== 卡片右上角「改状态」点击入口（默认浅隐、悬停显现，不干扰拖拽主交互） ===== */
.rt-card-set {
  flex: none;
  margin-left: auto;
  display: inline-flex;
  align-items: center;
  gap: 2px;
  padding: 2px 8px;
  border: 1px solid $rk-line;
  border-radius: 999px;
  background: #fff;
  font-size: 11px;
  font-weight: 600;
  color: $rk-text-2;
  cursor: pointer;
  opacity: 0;
  transition: opacity .15s ease, color .15s ease, border-color .15s ease;
}
.rk-kanban-card:hover .rt-card-set { opacity: 1; }
.rt-card-set:hover, .rt-card-set:focus {
  color: $rk-brand-600;
  border-color: rgba(37, 99, 235, .4);
  background: #f5f8ff;
  outline: none;
}
.rt-card-set-caret { font-size: 11px; }
/* 给右侧入口让位后，姓名仍可正常省略号截断 */
.rk-kanban-card-top .rk-kanban-card-name { min-width: 0; flex: 1; }
/* 触摸设备无 hover：常显，保证平板上入口可见；
   同时禁用卡片长按系统菜单/选词（配合 draggable 关闭，避免 iOS 长按跳搜索） */
@media (hover: none) {
  .rt-card-set { opacity: 1; }
  .rk-kanban-card,
  .rt-name-chip {
    -webkit-touch-callout: none;
    -webkit-user-select: none;
    user-select: none;
  }
}
/* JS 检测兜底：iPadOS / iPhone 开启「请求桌面网站」后会上报 hover:hover、pointer:fine，
   上面的媒体查询不命中；改用根节点 class，保证「改状态」入口常显、长按不出系统菜单 */
.rtp-panel.is-touch-device {
  .rt-card-set { opacity: 1; }
  .rk-kanban-card,
  .rt-name-chip {
    -webkit-touch-callout: none;
    -webkit-user-select: none;
    user-select: none;
  }
}

/* ===== 列折叠（正常参训/未评估：人数多，默认只显姓氏首字） ===== */
.rk-kanban-head.is-collapsible { cursor: pointer; user-select: none; }
.rk-kanban-head.is-collapsible:hover { background: rgba(148, 163, 184, 0.10); }
.rt-col-caret {
  margin-left: 2px;
  font-size: 13px;
  color: $rk-text-3;
  transition: transform .18s ease;
  &.is-open { transform: rotate(90deg); }
}

/* 未评估列头「批量首评」轻入口（阻止冒泡，避免触发折叠） */
.rt-batch-first {
  margin-left: 8px;
  padding: 1px 8px;
  font-size: 11px; font-weight: 500;
  color: $rk-brand-600;
  background: $rk-brand-50;
  border: 1px solid transparent;
  border-radius: 999px;
  cursor: pointer;
  white-space: nowrap;
  &:hover { background: darken($rk-brand-50, 4%); }
}
.rt-avatar-wall {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  align-content: flex-start;
  padding: 4px 2px;
}
.rt-name-chip {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  height: 28px;
  padding: 0 12px;
  border-radius: 999px;
  font-size: 13px;
  font-weight: 600;
  color: #fff;
  white-space: nowrap;
  cursor: pointer;
  transition: transform .12s ease, box-shadow .12s ease;
  &:hover {
    transform: translateY(-1px);
    box-shadow: 0 3px 8px rgba(15, 23, 42, 0.18);
    z-index: 1;
  }
}

/* ===== 抽屉（teleport 到 body：固定头 + 内容体独立滚动） ===== */
.rt-drawer {
  display: flex;
  flex-direction: column;
  height: 100%;
  background: $rk-canvas;
  overflow: hidden;
}
.rt-drawer-head {
  flex: none;
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 10px;
  padding: 16px 20px;
  background: #fff;
  border-bottom: 1px solid $rk-line;
}
.rt-drawer-body {
  flex: 1;
  min-height: 0;
  display: flex;
  flex-direction: column;
  overflow-y: auto;
  padding: 16px 20px 28px;
}
@media (max-width: 768px) {
  .rt-drawer-body { padding: 14px 14px 24px; }
}
.rt-drawer-title { display: flex; align-items: center; gap: 12px; min-width: 0; }
.rt-avatar-lg {
  width: 44px;
  height: 44px;
  font-size: 18px;
}
.rt-drawer-name {
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: 16px;
  font-weight: 700;
  color: $rk-text-1;
}
.rk-kanban-card-name { display: inline-flex; align-items: center; gap: 5px; }
.rt-drawer-id { min-width: 0; }
.rt-drawer-sub { margin-top: 4px; font-size: 12px; color: $rk-text-3; }
.rt-drawer-close {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 30px;
  height: 30px;
  flex: none;
  color: $rk-text-3;
  background: #fff;
  border: 1px solid $rk-line;
  border-radius: 9px;
  cursor: pointer;
  &:hover { background: $rk-canvas; color: $rk-text-1; }
}
.rt-panel-main { min-width: 0; flex: 1; }
.rk-rtp-icon .el-icon { font-size: 24px; }
.is-overdue { color: $rk-risk; font-weight: 600; }

/* ===== 快捷操作 ===== */
.rt-quick {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin: 14px 0 4px;
}
.rt-qg { color: $rk-ok; border-color: #b7e4c7; &:hover { background: #e8f7ee; } }
.rt-qy { color: $rk-warn; border-color: #f5d9a8; &:hover { background: #fef3e0; } }
.rt-qr { color: $rk-risk; border-color: #f3c1c1; &:hover { background: #fcebeb; } }

/* ===== 区块标题 / 时间线 ===== */
.rt-section-title {
  display: flex;
  align-items: center;
  gap: 8px;
  margin: 18px 0 12px;
  padding-left: 9px;
  border-left: 3px solid $rk-brand-600;
  font-size: 13px;
  font-weight: 600;
  color: $rk-text-1;
}
.rt-section-sub { margin-left: auto; font-size: 11px; font-weight: 400; color: $rk-text-3; }

.rt-timeline { padding-left: 2px; }
.rt-timeline :deep(.el-timeline-item__tail) { border-left-color: $rk-line; }
.rt-timeline :deep(.el-timeline-item__node--normal) { width: 10px; height: 10px; left: 2px; }
.rt-timeline :deep(.el-timeline-item__wrapper) { padding-left: 22px; top: 2px; }
.rt-timeline :deep(.el-timeline-item__timestamp) {
  position: static;
  margin-bottom: 6px;
  font-size: 11px;
  color: $rk-text-3;
}
.tl-flow { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }
.tl-arrow { color: $rk-text-3; font-size: 12px; }
.tl-reason { margin-top: 5px; font-size: 12.5px; line-height: 18px; color: $rk-text-1; }
.tl-limit { margin-top: 2px; font-size: 12px; color: $rk-warn; }
.tl-operator { margin-top: 3px; font-size: 11px; color: $rk-text-3; }
.rt-tl-empty {
  padding: 24px 0;
  font-size: 12px;
  color: $rk-text-3;
  text-align: center;
}


/* ===== 弹窗内文字 ===== */
.edit-athlete { font-weight: 500; color: $rk-text-1; }
</style>

<!-- 全局样式：.el-drawer 面板经 teleport 挂到 body，scoped 选择器无法可靠命中其内部元素 -->
<style lang="scss">
.el-drawer.rt-drawer-wrap .el-drawer__body {
  padding: 0;
  /* 横向滚动只允许发生在抽屉内部容器，drawer body 仅承担纵向滚动 */
  overflow-x: hidden;
}
</style>
