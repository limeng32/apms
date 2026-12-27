<template>
  <div class="app-container">
    <read-only-block :perms="['apms:report:generate', 'apms:report:remove']">
    <div class="rk-dash-page rk-page rp-page">

      <!-- ===== 页头 ===== -->
      <div class="rk-header">
        <div>
          <h1 class="rk-title">报告中心</h1>
          <p class="rk-subtitle">
            {{ stats.total }} 份 PDF 报告 · 数据快照锁定口径，历史不漂移、可复现
          </p>
        </div>
        <div class="rk-header-actions">
          <button type="button" class="rk-btn rk-btn-primary" @click="openGen"
                  v-hasPermi="['apms:report:generate']">
            <el-icon><Plus /></el-icon>生成新报告
          </button>
        </div>
      </div>

      <!-- ===== KPI 卡带（额外只读全量请求统计，零后端改动） ===== -->
      <div class="rk-kpi-grid is-4">
        <div class="rk-kpi-card" v-for="k in kpiCards" :key="k.label">
          <span class="rk-kpi-accent" :style="{ background: k.accent }"></span>
          <div class="rk-kpi-label">{{ k.label }}</div>
          <div class="rk-kpi-value">{{ k.value }}<span class="rk-kpi-unit" v-if="k.unit">{{ k.unit }}</span></div>
          <span class="rk-kpi-chip" :class="k.chipTone">{{ k.chip }}</span>
        </div>
      </div>

      <!-- ===== 筛选卡 ===== -->
      <div class="rk-filter">
        <label class="rk-group">
          <span class="rk-label">报告类型</span>
          <select v-model="queryParams.reportType" class="rk-select rp-select-type">
            <option :value="null">全部类型</option>
            <option v-for="t in typeOpts" :key="t.v" :value="t.v">{{ t.label }}</option>
          </select>
        </label>
        <div class="rk-filter-right">
          <button type="button" class="rk-btn-reset" @click="resetQuery">
            <el-icon><RefreshLeft /></el-icon>重置
          </button>
        </div>
      </div>

      <!-- ===== 报告台账（点击行右侧抽屉预览 PDF / 快照） ===== -->
      <div class="rk-table-card">
          <div class="rk-card-head">
            <h3 class="rk-card-title">PDF 报告</h3>
            <span class="rk-card-sub">共 {{ total }} 份 · 点击行查看快照详情</span>
          </div>
          <div class="rk-card-body flush">
            <div v-loading="loading" class="rk-table-scroll">
              <table class="rk-table rp-table is-compact">
                <thead>
                  <tr>
                    <th class="text-center col-type">类型</th>
                    <th class="col-subject">主体</th>
                    <th class="col-time">生成时间</th>
                    <th class="text-center col-ver">版本</th>
                    <th class="text-center col-ops">操作</th>
                  </tr>
                </thead>
                <tbody>
                  <tr v-for="row in reportList" :key="row.id" class="rk-row rk-row-clickable"
                      :class="{ 'is-selected': current && current.id === row.id }"
                      @click="handleRowClick(row)">
                    <td class="text-center">
                      <span class="rk-soft-chip" :class="typeChipClass(row.reportType)">
                        {{ typeLabel(row.reportType) }}
                      </span>
                    </td>
                    <!-- 主体列：H5 显式触摸入口，@click.stop 直连 openDetail（整行在触摸端被视口守卫屏蔽） -->
                    <td class="col-subject col-user" @click.stop="openDetail(row)">
                      <div class="rp-subject">
                        <span class="rp-subject-name rk-row-link">
                          {{ subjectOf(row) }}
                          <GenderBadge v-if="row.reportType === 'INDIVIDUAL'" :gender="row.athleteGender" :size="14"/>
                        </span>
                        <span class="rp-subject-sub">{{ subjectSub(row) }}</span>
                      </div>
                    </td>
                    <td class="rk-mono rp-time">{{ formatDateTime(row.generateTime) }}</td>
                    <td class="text-center">
                      <span class="rk-soft-chip rp-ver-chip">{{ row.templateVersion || '—' }}</span>
                    </td>
                    <td class="text-center col-ops">
                      <button type="button" class="rk-link rk-row-detail" @click.stop="openDetail(row)">详情</button>
                      <button v-if="row.filePath" type="button" class="rk-link" @click.stop="handleDownload(row)"
                              v-hasPermi="['apms:report:download']">下载</button>
                      <span v-else class="rk-dash">—</span>
                      <button type="button" class="rk-link is-danger" @click.stop="handleDelete(row)"
                              v-hasPermi="['apms:report:remove']">删除</button>
                    </td>
                  </tr>
                  <tr v-if="!loading && reportList.length === 0">
                    <td colspan="5" class="rk-empty-cell">
                      <div class="rk-empty">
                        <p class="rk-empty-title">暂无报告</p>
                        <p class="rk-empty-desc">点击右上角「生成新报告」生成单人 / 任务 / 队伍 PDF 报告</p>
                      </div>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
            <div class="rk-pager" v-if="total > 0">
              <span class="rk-pager-info">
                共 <b class="rk-mono">{{ total }}</b> 份 · 第 <span class="rk-mono">{{ queryParams.pageNum }}</span> / {{ totalPages }} 页
              </span>
              <div class="rk-pager-btns">
                <button type="button" class="rk-page-btn" :disabled="queryParams.pageNum <= 1" @click="goPage(queryParams.pageNum - 1)">
                  <el-icon><ArrowLeft /></el-icon>
                </button>
                <template v-for="p in pageNumbers" :key="p">
                  <span v-if="p === '…'" class="rk-page-btn is-ellipsis rk-mono">…</span>
                  <button v-else type="button" class="rk-page-btn rk-mono"
                          :class="{ 'is-active': p === queryParams.pageNum }"
                          @click="goPage(p)">{{ p }}</button>
                </template>
                <button type="button" class="rk-page-btn" :disabled="queryParams.pageNum >= totalPages" @click="goPage(queryParams.pageNum + 1)">
                  <el-icon><ArrowRight /></el-icon>
                </button>
              </div>
            </div>
          </div>
        </div>

      <!-- ===== 报告详情抽屉（点击左表行打开，PDF / 数据快照） ===== -->
      <el-drawer v-model="detailDrawerVisible" :size="drawerSize" :with-header="false"
                 destroy-on-close class="rp-drawer-wrap" :style="drawerPanelStyle"
                 @closed="handleDetailClose">
        <div class="rp-drawer" v-if="current" v-drawer-swipe="handleSwipeClose">
          <div class="rp-drawer-head">
            <div class="rp-drawer-id">
              <div class="rp-drawer-title">报告详情</div>
              <div class="rp-drawer-sub">
                {{ typeLabel(current.reportType) }} · <span class="rk-mono">{{ formatDateTime(current.generateTime) }}</span>
              </div>
            </div>
            <button type="button" class="rp-drawer-close" @click="detailDrawerVisible = false">
              <el-icon><Close /></el-icon>
            </button>
          </div>

          <div class="rp-drawer-body" v-loading="detailLoading">
            <!-- 类型 banner -->
            <div class="rp-banner" :class="bannerClass(current.reportType)">
              <div class="rp-banner-id rk-mono">#{{ current.id }}</div>
              <div class="rp-banner-title">
                <span class="rk-soft-chip" :class="typeChipClass(current.reportType)">
                  {{ typeLabel(current.reportType) }}
                </span>
                <span>{{ subjectOf(current) }}</span>
              </div>
              <div class="rp-banner-meta">
                <span v-if="current.athleteName">
                  Athlete: <b>{{ current.athleteName }}</b> <GenderBadge :gender="current.athleteGender" :size="14"/> <b>/ {{ current.athleteTeam || '—' }}</b>
                </span>
                <span v-if="current.taskName">Task: <b>{{ current.taskName }}</b></span>
                <span v-if="current.deptName">Team: <b>{{ current.deptName }}</b></span>
              </div>
              <div class="rp-banner-foot">
                Generated by <b>{{ current.generateBy || '—' }}</b>
                @ <span class="rk-mono">{{ formatDateTime(current.generateTime) }}</span>
                · Template <b class="rk-mono">{{ current.templateVersion || '—' }}</b>
              </div>
            </div>

            <div class="rp-detail-content">
              <!-- 文件状态 -->
              <div class="rp-file">
                <el-icon class="rp-file-icon"><Document /></el-icon>
                <span class="rp-file-name">{{ current.filePath?.split('/').pop() || '未生成' }}</span>
                <span v-if="current.filePath" class="rk-soft-chip rp-file-ready">PDF Ready</span>
                <span v-else class="rk-soft-chip rp-file-missing">No File</span>
                <button v-if="current.filePath" type="button" class="rk-link rp-snapshot-toggle"
                        @click="showSnapshot = !showSnapshot">
                  {{ showSnapshot ? '查看 PDF' : '查看数据快照' }}
                </button>
              </div>

              <!-- PDF 在线预览（默认） -->
              <div v-if="current.filePath && !showSnapshot">
                <div class="rp-section-title">
                  报告预览
                  <span class="rp-privacy-note">与下载文件完全一致</span>
                </div>
                <div v-if="pdfLoading" class="rp-pdf-state">PDF 加载中…</div>
                <div v-else-if="pdfError" class="rp-pdf-state">
                  PDF 无法在线预览（{{ pdfError }}），请点击下方按钮下载查看
                </div>
                <iframe v-else-if="pdfPreviewUrl" class="rp-pdf-frame" :src="pdfPreviewUrl"
                        :title="current.filePath"></iframe>
              </div>

              <!-- JSON 快照（无 PDF 或手动切换时显示） -->
              <template v-else>
                <div class="rp-section-title">
                  Data Snapshot 🔒
                  <span class="rp-privacy-note">历史不漂移 · 可复现</span>
                </div>
                <div class="rp-snapshot">
                  <pre>{{ formatSnapshot(current.contentSnapshot) }}</pre>
                </div>
              </template>

              <!-- 下载 -->
              <div v-if="current.filePath" class="rp-download-bar">
                <button type="button" class="rk-btn rk-btn-sm rk-btn-primary" data-rpa="report-download" @click="handleDownload(current)"
                        v-hasPermi="['apms:report:download']">
                  <el-icon><Download /></el-icon>下载 PDF 报告
                </button>
                <span class="rp-file-path rk-mono">{{ current.filePath }}</span>
              </div>
              <div v-else class="rp-no-file">
                <div class="rk-empty">
                  <p class="rk-empty-title">PDF 文件未生成</p>
                  <p class="rk-empty-desc">该报告仅保留数据快照，无 PDF 产物</p>
                </div>
              </div>
            </div>
          </div>
        </div>
      </el-drawer>

      <!-- ========== 生成 Dialog（原逻辑保留） ========== -->
      <el-dialog title="生成新报告" v-model="showGenDialog" width="520px" append-to-body>
        <el-form :model="genForm" :rules="genRules" ref="genFormRef" label-width="100px">
          <el-form-item label="报告类型" prop="reportType">
            <el-radio-group v-model="genForm.reportType">
              <el-radio value="INDIVIDUAL">单人综合</el-radio>
              <el-radio value="TASK">任务报告</el-radio>
              <el-radio value="TEAM">队伍汇总</el-radio>
            </el-radio-group>
          </el-form-item>
          <el-form-item v-if="genForm.reportType === 'INDIVIDUAL'" label="运动员" prop="athleteId">
            <el-select v-model="genForm.athleteId" placeholder="选运动员" filterable style="width:100%">
              <el-option v-for="a in athleteOpts" :key="a.athleteId"
                         :label="a.name + '（' + genderText(a.gender) + '）'" :value="a.athleteId"/>
            </el-select>
          </el-form-item>
          <el-form-item v-if="genForm.reportType === 'TASK'" label="测试任务" prop="taskId">
            <el-select v-model="genForm.taskId" placeholder="选任务" filterable style="width:100%">
              <el-option v-for="t in taskOpts" :key="t.id" :label="t.taskName" :value="t.id"/>
            </el-select>
          </el-form-item>
          <el-form-item v-if="genForm.reportType === 'TEAM'" label="队伍/小组" prop="deptId">
            <el-tree-select v-model="genForm.deptId" :data="deptOpts" :render-after-expand="false"
                            :props="{ label: 'label', value: 'id', children: 'children', disabled: 'disabled' }"
                            expand-on-click-node filterable default-expand-all check-strictly
                            placeholder="选择队伍或训练/科研/恢复小组（机构节点不可选）" style="width:100%"/>
          </el-form-item>
        </el-form>
        <template #footer>
          <el-button @click="showGenDialog = false">取消</el-button>
          <el-button type="primary" :loading="genLoading" @click="submitGen">生成</el-button>
        </template>
      </el-dialog>
    </div>
    </read-only-block>
  </div>
</template>

<script setup name="ApmsReport">
import { listReport, getReport, generateReport, regenerateReport, delReport, downloadReportUrl } from '@/api/apms/report'
import { listTestTask } from '@/api/apms/testTask'
import { listAthlete } from '@/api/apms/athlete'
import { listDept } from '@/api/system/dept'
import { getToken, isDemoMode } from '@/utils/auth'
import { checkPermi } from '@/utils/permission'
import { Plus, RefreshLeft, ArrowLeft, ArrowRight, Download, Document, Close } from '@element-plus/icons-vue'
import GenderBadge from '@/components/GenderBadge/index.vue'
import ReadOnlyBlock from '@/components/ReadOnlyBlock/index.vue'
import { useDrawerOffset, useDrawerSize } from '@/utils/drawerOffset'
import { useDrawerHistory } from '@/utils/useDrawerHistory'
import { vDrawerSwipe } from '@/utils/drawerSwipe'
import { useTouchViewport } from '@/utils/touchViewport'
import { registerRpaAction, unregisterRpaAction } from '@ai'

const { proxy } = getCurrentInstance()
const { drawerPanelStyle } = useDrawerOffset()
const { drawerSize } = useDrawerSize('880px')
const { isTouchViewport } = useTouchViewport()

const PAGE_SIZE = 10

// ========= 字典 =========
const typeOpts = [
  { v: 'INDIVIDUAL', label: '单人综合' },
  { v: 'TASK',       label: '任务报告' },
  { v: 'TEAM',       label: '队伍汇总' }
]
function typeLabel(t) { return typeOpts.find(x => x.v === t)?.label || t }
function typeChipClass(t) {
  return ({ INDIVIDUAL: 'rp-type-ind', TASK: 'rp-type-task', TEAM: 'rp-type-team' })[t] || ''
}
function bannerClass(t) {
  return ({ INDIVIDUAL: 'is-individual', TASK: 'is-task', TEAM: 'is-team' })[t] || ''
}
function genderText(g) { return g === 'F' ? '女' : '男' }
function subjectOf(row) { return row.athleteName || row.taskName || row.deptName || '—' }
function subjectSub(row) {
  if (row.reportType === 'INDIVIDUAL') {
    return [row.athleteTeam].filter(Boolean).join(' · ')
  }
  return ({ TASK: '测试任务', TEAM: '部门队伍' })[row.reportType] || ''
}

// ========= 查询 =========
const loading = ref(false)
const reportList = ref([])
const total = ref(0)
const queryParams = reactive({ pageNum: 1, pageSize: PAGE_SIZE, reportType: null })

function getList() {
  loading.value = true
  listReport(queryParams).then(r => { reportList.value = r.rows; total.value = r.total }).finally(() => { loading.value = false })
}
function handleQuery() { queryParams.pageNum = 1; getList() }

let filterGuard = false
function resetQuery() {
  filterGuard = true
  queryParams.reportType = null
  queryParams.pageNum = 1
  getList()
  nextTick(() => { filterGuard = false })
}

let filterTimer = null
watch(() => queryParams.reportType, () => {
  if (filterGuard) return
  clearTimeout(filterTimer)
  filterTimer = setTimeout(handleQuery, 300)
})

const totalPages = computed(() => Math.max(1, Math.ceil(total.value / PAGE_SIZE)))
const pageNumbers = computed(() => {
  const pages = totalPages.value, cur = queryParams.pageNum
  if (pages <= 7) return Array.from({ length: pages }, (_, i) => i + 1)
  const start = Math.max(2, Math.min(pages - 4, cur - 2))
  const nums = [1]
  for (let i = start; i < Math.min(pages, start + 3); i++) nums.push(i)
  nums.push(pages)
  return nums
})
function goPage(p) {
  if (p === '…' || p < 1 || p > totalPages.value || p === queryParams.pageNum) return
  queryParams.pageNum = p
  getList()
}

// ========= KPI 统计 =========
const stats = reactive({ total: 0, INDIVIDUAL: 0, TASK: 0, TEAM: 0 })
let statsSeq = 0
function loadStats() {
  const seq = ++statsSeq
  listReport({ pageNum: 1, pageSize: 500 }).then(r => {
    if (seq !== statsSeq) return
    const rows = r.rows || []
    stats.total = r.total || rows.length
    stats.INDIVIDUAL = rows.filter(x => x.reportType === 'INDIVIDUAL').length
    stats.TASK = rows.filter(x => x.reportType === 'TASK').length
    stats.TEAM = rows.filter(x => x.reportType === 'TEAM').length
  })
}
const kpiCards = computed(() => [
  { label: '报告总数', value: stats.total, unit: '份', accent: '#2563EB', chip: '快照可复现', chipTone: 'tone-info' },
  { label: '单人综合', value: stats.INDIVIDUAL, unit: '份', accent: '#06B6D4', chip: 'INDIVIDUAL', chipTone: '' },
  { label: '任务报告', value: stats.TASK, unit: '份', accent: '#16A34A', chip: 'TASK', chipTone: '' },
  { label: '队伍汇总', value: stats.TEAM, unit: '份', accent: '#D97706', chip: 'TEAM', chipTone: '' }
])

// ========= 辅助下拉 =========
const athleteOpts = ref([]), taskOpts = ref([]), deptOpts = ref([])
listAthlete({ pageNum: 1, pageSize: 300 }).then(r => { athleteOpts.value = r.rows || [] })
listTestTask({ pageNum: 1, pageSize: 200 }).then(r => { taskOpts.value = r.rows || [] })
// 部门树：保留 机构→队伍→小组 的主属层级（与系统用户「归属部门」树同构），
// 仅队伍(20)/训练(30)/科研(40)/恢复(50)小组可选，机构(10)节点置灰但保留展示以体现层级
const SELECTABLE_DEPT_TYPES = ['20', '30', '40', '50']
listDept({ pageNum: 1, pageSize: 500 }).then(r => {
  const flat = (r.data || []).map(d => ({
    id: d.deptId, label: d.deptName, parentId: d.parentId, deptType: d.deptType
  }))
  const tree = proxy.handleTree(flat, 'id', 'parentId', 'children') || []
  const markDisabled = (nodes) => nodes.forEach(n => {
    if (!SELECTABLE_DEPT_TYPES.includes(n.deptType)) n.disabled = true
    if (n.children && n.children.length) markDisabled(n.children)
  })
  markDisabled(tree)
  deptOpts.value = tree
})

// ========= 主从（右侧抽屉） =========
const detailDrawerVisible = ref(false)
// H5：系统返回手势（左沿滑动/Android 返回键）优先关抽屉而非路由后退
useDrawerHistory(detailDrawerVisible)
// H5：面板内向右跟手滑动关闭（PDF iframe 区域由其阅读器自身接管手势）
function handleSwipeClose() {
  detailDrawerVisible.value = false
}
const current = ref(null)
const detailLoading = ref(false)

// PDF 在线预览（blob URL 随报告切换回收）
const pdfPreviewUrl = ref('')
const pdfLoading = ref(false)
const pdfError = ref('')
const showSnapshot = ref(false)
let previewSeq = 0

function revokePreview() {
  if (pdfPreviewUrl.value) {
    URL.revokeObjectURL(pdfPreviewUrl.value)
    pdfPreviewUrl.value = ''
  }
}

/** 拉取 PDF 供 iframe 预览；返回的业务错误（如文件被清理）以字符串形式呈现 */
async function loadPdfPreview(row) {
  revokePreview()
  pdfError.value = ''
  if (!row?.filePath) return
  if (isDemoMode()) { pdfError.value = '演示环境不支持文件访问'; return }
  const seq = ++previewSeq
  pdfLoading.value = true
  try {
    const res = await fetch(import.meta.env.VITE_APP_BASE_API + downloadReportUrl(row.id), {
      headers: { 'Authorization': 'Bearer ' + getToken() }
    })
    if (!res.ok) { if (seq === previewSeq) pdfError.value = '无下载权限或请求失败'; return }
    const contentType = res.headers.get('content-type') || ''
    if (contentType.includes('application/json')) {
      const errBody = await res.json().catch(() => null)
      if (seq === previewSeq) pdfError.value = errBody?.msg || '文件不可用'
      return
    }
    const blob = await res.blob()
    if (seq === previewSeq) pdfPreviewUrl.value = URL.createObjectURL(blob)
  } catch (e) {
    if (seq === previewSeq) pdfError.value = '网络错误'
  } finally {
    if (seq === previewSeq) pdfLoading.value = false
  }
}

function openDetail(row) {
  current.value = row
  detailDrawerVisible.value = true
  detailLoading.value = true
  showSnapshot.value = false
  revokePreview()
  getReport(row.id).then(r => {
    if (current.value?.id !== row.id) return
    current.value = r.data
    loadPdfPreview(r.data)
  }).finally(() => { detailLoading.value = false })
}
function handleRowClick(row) {
  if (isTouchViewport.value) return
  openDetail(row)
}

/**
 * 抽屉离场动画结束后（@closed，非 @close）：销毁 iframe 同时回收 blob URL，重置选中态。
 * 必须用 @closed：@close 触发时面板仍在右滑/EP 离场的 transform 合成阶段，
 * 此刻 revoke blob 会让 PDF iframe 瞬间白屏、current=null 又立即卸载 iframe 子树，
 * iOS Safari 合成层重绘产生可见白闪（本页是唯一含 iframe 的抽屉，其他页无此现象）。
 * @closed 时面板已 display:none，清理不可见；若动画期间被重新打开则跳过本轮清理。
 */
function handleDetailClose() {
  if (detailDrawerVisible.value) return
  revokePreview()
  showSnapshot.value = false
  current.value = null
}

onBeforeUnmount(() => revokePreview())

// ========= 生成 =========
const showGenDialog = ref(false)
const genLoading = ref(false)
const genFormRef = ref(null)
const genForm = reactive({ reportType: 'INDIVIDUAL', athleteId: null, taskId: null, deptId: null })
// 修复原页缺陷：rules 的 key 原为 INDIVIDUAL/TASK/TEAM，与表单项 prop（athleteId/taskId/deptId）不匹配，条件必填从未生效
const genRules = {
  athleteId: [{ required: true, message: '请选运动员', trigger: 'change' }],
  taskId: [{ required: true, message: '请选测试任务', trigger: 'change' }],
  deptId: [{ required: true, message: '请选队伍', trigger: 'change' }]
}

function openGen() {
  // 每次打开重置（修复原页残留：上次生成的 id 会被无条件带入下一次生成参数）
  Object.assign(genForm, { reportType: 'INDIVIDUAL', athleteId: null, taskId: null, deptId: null })
  showGenDialog.value = true
  nextTick(() => genFormRef.value?.clearValidate())
}

// RPA 受控动作：只打开重置后的生成弹窗，不选择对象、不点击「生成」
// 生成弹窗已打开时保留用户已选参数，禁止 RPA 再次 openGen() 清空。
const rpaGenerateDialogHandler = () => {
  if (showGenDialog.value) {
    proxy.$modal.msgWarning('请先完成或关闭当前报告生成操作，助手不会重置已选参数')
    return { ok: false, reason: 'dialog-already-open' }
  }
  return openGen()
}
onMounted(() => registerRpaAction('report-generate-dialog', rpaGenerateDialogHandler))
onUnmounted(() => unregisterRpaAction('report-generate-dialog', rpaGenerateDialogHandler))

function submitGen() {
  genFormRef.value.validate(valid => {
    if (!valid) return
    genLoading.value = true
    const params = { reportType: genForm.reportType }
    if (genForm.athleteId) params.athleteId = genForm.athleteId
    if (genForm.taskId) params.taskId = genForm.taskId
    if (genForm.deptId) params.deptId = genForm.deptId
    generateReport(params).then(() => {
      proxy.$modal.msgSuccess('报告生成成功 📄')
      showGenDialog.value = false
      getList()
      loadStats()
    }).finally(() => { genLoading.value = false })
  })
}

// ========= 操作 =========
/** 物理文件缺失类错误（filePath 有记录但 PDF 已被清理，或压根没生成） */
function isFileMissingError(body) {
  const msg = body?.msg || ''
  return msg.includes('文件不存在') || msg.includes('未生成文件')
}

/**
 * 下载报告 PDF。
 * @param regenerating true 表示下载的是刚重新生成的新报告，此时文件再缺失就不再二次询问
 */
async function handleDownload(row, regenerating = false) {
  // 演示模式：原生 fetch 不走 service 实例（adapter 换不到），前置拦截，零真实请求
  if (isDemoMode()) {
    proxy.$modal.msgWarning('演示环境暂不支持文件下载')
    return
  }
  // 裸相对路径缺 /dev-api 前缀；改为带鉴权头的 blob 下载，
  // 并识别 200+JSON 业务错误（如 PDF 物理文件被清理）而非把错误体存成 .pdf
  let res
  try {
    res = await fetch(import.meta.env.VITE_APP_BASE_API + downloadReportUrl(row.id), {
      headers: { 'Authorization': 'Bearer ' + getToken() }
    })
  } catch (e) {
    proxy.$modal.msgError('下载失败')
    return
  }
  if (!res.ok) {
    proxy.$modal.msgError('下载失败或无下载权限')
    return
  }
  const contentType = res.headers.get('content-type') || ''
  if (contentType.includes('application/json')) {
    const errBody = await res.json().catch(() => null)
    // PDF 物理文件缺失：询问是否按相同条件重新生成并下载
    if (!regenerating && isFileMissingError(errBody) && checkPermi(['apms:report:generate'])) {
      proxy.$modal.confirm(
        '该报告的 PDF 文件已不存在（可能已被清理）。是否立即重新生成？将按相同条件刷新本报告的数据快照与 PDF（覆盖原记录，不会新增报告），生成后自动下载。',
        '重新生成报告'
      ).then(() => regenerateAndDownload(row)).catch(() => {})
      return
    }
    proxy.$modal.msgError(errBody?.msg || '下载失败')
    return
  }
  const blob = await res.blob()
  const a = document.createElement('a')
  const url = URL.createObjectURL(blob)
  a.href = url
  a.download = row.filePath?.split('/').pop() || 'report.pdf'
  a.click()
  URL.revokeObjectURL(url)
}

/** 覆盖式重新生成原报告（ID 不变）→ 自动下载新 PDF → 刷新列表与详情 */
async function regenerateAndDownload(row) {
  try {
    const r = await regenerateReport(row.id)
    const fresh = r.data
    proxy.$modal.msgSuccess('已重新生成，开始下载')
    getList()
    loadStats()
    // 详情面板若正停留在该报告上，原地刷新（ID 不变）
    if (current.value?.id === row.id) {
      getReport(row.id).then(d => {
        current.value = d.data
        loadPdfPreview(d.data)
      }).catch(() => {})
    }
    if (fresh?.id) await handleDownload(fresh, true)
  } catch (e) {
    // request 拦截器已统一弹错误提示，这里吞掉避免控制台未处理 rejection
  }
}

function handleDelete(row) {
  proxy.$modal.confirm('确认删除该报告？PDF 文件一并清理。', '删除报告').then(() => delReport(row.id))
    .then(() => {
      proxy.$modal.msgSuccess('已删除')
      if (current.value?.id === row.id) detailDrawerVisible.value = false  // @closed 动画结束后回收预览并清空 current
      getList()
      loadStats()
    }).catch(() => {})
}

function formatSnapshot(snap) {
  if (!snap) return '(empty)'
  try {
    return JSON.stringify(JSON.parse(snap), null, 2)
  } catch { return snap }
}
function formatDateTime(d) { if (!d) return ''; return String(d).substring(0, 19).replace('T', ' ') }

getList()
loadStats()
</script>

<style lang="scss" scoped>
@use "@/assets/styles/roster-kit.scss" as *;

.rp-select-type { width: 160px; }

/* 左表：H5 不压缩列宽，在 .rk-table-scroll 内横滑（5 列自然宽合计约 660px） */
.rp-table { min-width: 660px; }
.col-id { width: 48px; }
.col-type { width: 88px; }
.col-time { width: 150px; }
.col-ver { width: 72px; }
.col-ops { width: 104px; }
.rk-empty-cell { padding: 36px 0; }
/* 行光标统一由 roster-kit 的 .rk-row-clickable 控制（桌面 pointer / H5 default） */
.rp-time { font-size: 12px; color: $rk-text-2; }
.rp-subject { display: flex; flex-direction: column; gap: 1px; min-width: 0; }
.rp-subject-name {
  display: inline-flex; align-items: center; gap: 5px;
  font-size: 13px; font-weight: 600; color: $rk-text-1;
  max-width: 100%;
  /* 自定义类不享受 roster-kit 768 全局 nowrap（全局只覆盖 rk-person 系列与 rk-mono），
     必须自查：长任务/队伍名逐字竖排是窄列压缩典型事故；表格横滑后桌面端零影响 */
  white-space: nowrap;
}
.rp-subject-sub { font-size: 11px; color: $rk-text-3; white-space: nowrap; }

:deep(.rk-link.is-danger) { color: $rk-risk; }
:deep(.rk-link.is-danger:hover) { color: #a13a3a; }

:deep(.rk-soft-chip.rp-type-ind) { background: $rk-brand-50; color: $rk-brand-600; }
:deep(.rk-soft-chip.rp-type-task) { background: #e8f7ee; color: $rk-ok; }
:deep(.rk-soft-chip.rp-type-team) { background: #fdf1d6; color: #9a6b13; }
:deep(.rk-soft-chip.rp-ver-chip) { background: #f1f5f9; color: $rk-text-3; font-family: var(--app-font-mono); }
:deep(.rk-soft-chip.rp-file-ready) { background: #e8f7ee; color: $rk-ok; margin-left: auto; }
:deep(.rk-soft-chip.rp-file-missing) { background: #f1f5f9; color: $rk-text-3; margin-left: auto; }

/* 详情抽屉（teleport 到 body，头部固定、内容独立滚动） */
.rp-drawer {
  display: flex;
  flex-direction: column;
  height: 100%;
  background: $rk-canvas;
  overflow: hidden;
}
.rp-drawer-head {
  flex: none;
  display: flex; align-items: flex-start; justify-content: space-between;
  gap: 12px; padding: 16px 20px;
  background: #fff; border-bottom: 1px solid $rk-line;
}
.rp-drawer-title { font-size: 16px; font-weight: 700; color: $rk-text-1; line-height: 22px; }
.rp-drawer-sub {
  margin-top: 2px; font-size: 12px; color: $rk-text-3;
  .rk-mono { color: $rk-brand-600; }
}
.rp-drawer-close {
  display: inline-flex; align-items: center; justify-content: center;
  width: 32px; height: 32px; flex: none;
  color: $rk-text-3; background: none; border: none; border-radius: 8px;
  cursor: pointer; font-size: 16px;
  &:hover { background: $rk-canvas; color: $rk-text-1; }
}
.rp-drawer-body {
  flex: 1; min-height: 0; overflow-y: auto;
  padding: 16px 20px 28px;
}
@media (max-width: 768px) {
  .rp-drawer-body { padding: 14px 14px 24px; }
}

.rp-banner {
  padding: 12px 16px;
  margin-bottom: 14px;
  border: 1px solid $rk-line;
  border-radius: 12px;
  &.is-individual { background: linear-gradient(180deg, #eef4ff, #fff 85%); }
  &.is-task { background: linear-gradient(180deg, #eefaf1, #fff 85%); }
  &.is-team { background: linear-gradient(180deg, #fdf5e7, #fff 85%); }
}
.rp-banner-id { font-size: 11px; color: $rk-text-3; margin-bottom: 4px; }
.rp-banner-title {
  display: flex; align-items: center; flex-wrap: wrap; gap: 8px;
  font-size: 16px; font-weight: 700; color: $rk-text-1;
}
.rp-banner-meta {
  margin-top: 6px; font-size: 12px; color: $rk-text-2;
  b { color: $rk-text-1; font-weight: 700; }
}
.rp-banner-foot {
  margin-top: 5px; font-size: 11px; color: $rk-text-3;
  b { color: $rk-text-2; font-weight: 600; }
}

/* 文件状态 */
.rp-file {
  display: flex; align-items: center; gap: 10px;
  border: 1px solid $rk-line; border-radius: 12px;
  padding: 10px 14px; margin-bottom: 14px;
  background: #fff;
}
.rp-file-icon { font-size: 22px; color: $rk-brand-600; }
.rp-file-name {
  font-size: 13px; font-weight: 600; color: $rk-text-1;
  overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
}

/* JSON 快照 */
.rp-snapshot-toggle { flex: none; font-size: 12px; }

/* PDF 在线预览 */
.rp-pdf-frame {
  width: 100%;
  height: 70vh;
  min-height: 480px;
  border: 1px solid $rk-line;
  border-radius: 12px;
  background: #f8fafc;
}
.rp-pdf-state {
  display: flex; align-items: center; justify-content: center;
  height: 200px;
  border: 1px dashed $rk-line; border-radius: 12px;
  font-size: 13px; color: $rk-text-3;
}

.rp-section-title {
  display: flex; align-items: center; gap: 8px;
  font-size: 13px; font-weight: 700; color: $rk-text-1;
  margin: 14px 0 8px; padding-left: 9px;
  border-left: 3px solid $rk-brand-600;
}
.rp-privacy-note { margin-left: auto; font-size: 11px; font-weight: 400; color: $rk-ok; }
.rp-snapshot {
  background: #14181f; color: #c9d4e3;
  border-radius: 12px; padding: 12px 16px;
  font-family: var(--app-font-mono);
  font-size: 12px; line-height: 1.6;
  max-height: 300px; overflow: auto;
  pre { margin: 0; white-space: pre-wrap; word-break: break-all; }
}

/* 下载条 */
.rp-download-bar {
  display: flex; align-items: center; gap: 12px;
  margin-top: 14px; padding: 10px 14px;
  background: #f4f8ff; border: 1px solid #d6e4fb; border-radius: 12px;
}
.rp-file-path {
  font-size: 11px; color: $rk-text-3;
  overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
}
.rp-no-file {
  margin-top: 14px; padding: 24px 10px;
  border: 1px dashed $rk-line; border-radius: 12px;
}
</style>

<!-- 全局：el-drawer 面板 teleport 到 body，scoped 选择器无法可靠命中其内部 -->
<style lang="scss">
.el-drawer.rp-drawer-wrap .el-drawer__body {
  padding: 0;
  /* 横向滚动只允许发生在抽屉内部容器（PDF 帧/快照区），drawer body 仅承担纵向滚动 */
  overflow-x: hidden;
}
</style>
