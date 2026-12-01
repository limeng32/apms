<template>
  <div class="app-container dm-page" :class="{ 'is-embedded': embedded }">
    <!-- ===== 页头（花名册风格） ===== -->
    <div class="rk-header">
      <div>
        <h1 class="rk-title">{{ embedded ? '部门管理' : '组织架构' }}</h1>
        <p class="rk-subtitle">{{ embedded ? totalDepts + ' 个部门' : '队伍与训练小组维护 · ' + totalDepts + ' 个部门' }}</p>
      </div>
      <div class="rk-header-actions">
        <right-toolbar v-model:showSearch="showSearch" @queryTable="getList" class="dm-col-toolbar" />
        <el-button plain class="rk-btn" @click="handleSaveSort" v-hasPermi="['system:dept:edit']">
          <el-icon><Check /></el-icon>保存排序
        </el-button>
        <el-button plain class="rk-btn" @click="toggleExpandAll">
          <el-icon><Sort /></el-icon>展开/折叠
        </el-button>
        <el-button type="primary" class="rk-btn rk-btn-primary" :icon="Plus" @click="handleAdd()" v-hasPermi="['system:dept:add']">新增部门</el-button>
      </div>
    </div>

    <!-- ===== 筛选条卡片 ===== -->
    <div class="rk-filter dm-filter" v-show="showSearch">
      <label class="rk-group">
        <span class="rk-label">部门名称</span>
        <input v-model="queryParams.deptName" class="rk-input" type="text" placeholder="部门名称" @keyup.enter="handleQuery" />
      </label>

      <label class="rk-group">
        <span class="rk-label">状态</span>
        <select v-model="queryParams.status" class="rk-select">
          <option value="">全部</option>
          <option v-for="dict in sys_normal_disable" :key="dict.value" :value="dict.value">{{ dict.label }}</option>
        </select>
      </label>

      <div class="rk-filter-right">
        <button type="button" class="rk-btn-reset" @click="resetQuery">
          <el-icon><RefreshLeft /></el-icon>重置
        </button>
      </div>
    </div>

    <!-- ===== 部门树表卡片（保留 el-table 树能力，收敛为花名册视觉） ===== -->
    <div v-loading="loading" class="rk-table-card">
      <el-table
        v-if="refreshTable"
        :data="deptList"
        row-key="deptId"
        :default-expand-all="isExpandAll"
        :indent="24"
        :tree-props="{ children: 'children', hasChildren: 'hasChildren' }"
        class="dm-tree-table"
      >
        <!-- 名称列宽度下限 260 的测算（真实事故：220 时三级长名组在 H5 被压成「...」）：
             最深 level3 前缀 = indent(3×24=72) + 叶子占位 20 = 92；
             名称单元 = 头像 28 + gap 10 + 6 字中文名约 88 = 126；合计 218，
             加 .cell 左右 padding 28 → 列宽需 ≥246，取 260 留余量（cell content 232，
             给名称单元的可用空间 140 > 需求 126）。min-width 仅在表格超宽时作地板，
             桌面宽屏仍自动拉伸填满，视觉不变；超宽部分由 el-table 横滚承载。 -->
        <el-table-column label="部门名称" min-width="260">
          <template #default="scope">
            <div class="dm-dept-cell">
              <span class="dm-avatar" :style="{ background: avatarColor(scope.row.deptName) }">{{ (scope.row.deptName || '?').charAt(0) }}</span>
              <span class="dm-dept-name" :title="scope.row.deptName">{{ scope.row.deptName }}</span>
            </div>
          </template>
        </el-table-column>
        <el-table-column label="类型" width="105">
          <template #default="scope">
            <span class="dm-type-chip" :class="'dm-type-' + scope.row.deptType">{{ deptTypeLabel(scope.row.deptType) }}</span>
          </template>
        </el-table-column>
        <!-- H5（≤768）隐藏排序列：手机端改排序走「修改」弹窗，避免列过多挤压；
             用 v-if 而非 CSS display:none——后者单元格消失但 colgroup 仍占 120px，形成幽灵空白列 -->
        <el-table-column v-if="!isTouchViewport" label="排序" width="120">
          <template #default="scope">
            <el-input-number v-model="scope.row.orderNum" controls-position="right" :min="0" class="dm-order-input" />
          </template>
        </el-table-column>
        <el-table-column label="状态" width="110">
          <template #default="scope">
            <span class="rk-status-badge" :class="scope.row.status === '0' ? 'tone-green' : 'tone-gray'">
              <span class="rk-status-dot-wrap"><span class="rk-status-dot"></span></span>
              {{ scope.row.status === '0' ? '正常' : '停用' }}
            </span>
          </template>
        </el-table-column>
        <!-- 窄窗（≤1080）隐藏创建时间列，同样走 v-if 让 EP 重算 colgroup，杜绝幽灵列空白滚动区 -->
        <el-table-column v-if="!isNarrowViewport" label="创建时间" prop="createTime" width="180">
          <template #default="scope">
            <span class="rk-mono rk-num dm-cell-time" :title="parseTime(scope.row.createTime)">{{ fmtDate(scope.row.createTime) }}</span>
          </template>
        </el-table-column>
        <!-- 固定宽度而非 min-width：H5 触摸热区加大后三按钮实际约需 212px（含 cell padding），
             min-width 在表宽超出容器时不会分到剩余空间，200px 会把「删除」裁成半个字；
             固定 240 保证任何视口下按钮完整，宽度不足由 el-table 自身横滚承载 -->
        <el-table-column label="操作" width="240">
          <template #default="scope">
            <div class="rk-actions dm-row-actions">
              <button type="button" class="rk-link" @click="handleUpdate(scope.row)" v-hasPermi="['system:dept:edit']">修改</button>
              <!-- 嵌入角色权限页（super）时只允许在既有非根部门下新增下级，
                   即只能建在 APMS 总部及其子树内，不能挂到根公司下 -->
              <button
                v-if="!embedded || scope.row.parentId != 0"
                type="button"
                class="rk-link"
                @click="handleAdd(scope.row)"
                v-hasPermi="['system:dept:add']"
              >新增下级</button>
              <button
                v-if="scope.row.parentId != 0"
                type="button"
                class="rk-link is-danger"
                @click="handleDelete(scope.row)"
                v-hasPermi="['system:dept:remove']"
              >删除</button>
            </div>
          </template>
        </el-table-column>
        <template #empty>
          <div class="rk-empty">
            <p class="rk-empty-title">没有匹配的部门</p>
            <p class="rk-empty-desc">请调整筛选条件后重试</p>
          </div>
        </template>
      </el-table>
    </div>

    <!-- 添加或修改部门对话框 -->
    <el-dialog :title="title" v-model="open" width="600px" append-to-body>
      <el-form ref="deptRef" :model="form" :rules="rules" label-width="80px">
        <el-row>
          <el-col :span="24" v-if="form.parentId !== 0">
            <el-form-item label="上级部门" prop="parentId">
              <el-tree-select
                v-model="form.parentId"
                :data="parentDeptOptions"
                :props="{ value: 'deptId', label: 'deptName', children: 'children' }"
                value-key="deptId"
                placeholder="选择上级部门"
                check-strictly
                @change="onParentChange"
              />
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="部门名称" prop="deptName">
              <el-input v-model="form.deptName" placeholder="请输入部门名称" />
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="部门类型" prop="deptType">
              <el-select v-model="form.deptType" placeholder="请选择类型" style="width: 100%">
                <el-option
                  v-for="d in deptTypeOptions"
                  :key="d.value"
                  :label="d.label"
                  :value="d.value"
                />
              </el-select>
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="显示排序" prop="orderNum">
              <el-input-number v-model="form.orderNum" controls-position="right" :min="0" />
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="负责人" prop="leader">
              <el-input v-model="form.leader" placeholder="请输入负责人" maxlength="20" />
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="联系电话" prop="phone">
              <el-input v-model="form.phone" placeholder="请输入联系电话" maxlength="11" />
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="邮箱" prop="email">
              <el-input v-model="form.email" placeholder="请输入邮箱" maxlength="50" />
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="部门状态">
              <el-radio-group v-model="form.status">
                <el-radio
                  v-for="dict in sys_normal_disable"
                  :key="dict.value"
                  :value="dict.value"
                >{{ dict.label }}</el-radio>
              </el-radio-group>
            </el-form-item>
          </el-col>
        </el-row>
      </el-form>
      <template #footer>
        <div class="dialog-footer">
          <el-button type="primary" @click="submitForm">确 定</el-button>
          <el-button @click="cancel">取 消</el-button>
        </div>
      </template>
    </el-dialog>
  </div>
</template>

<script setup name="Dept">
import { listDept, getDept, delDept, addDept, updateDept, updateDeptSort, listDeptExcludeChild } from "@/api/system/dept"
import useUserStore from '@/store/modules/user'
import { Plus, RefreshLeft, Check, Sort } from '@element-plus/icons-vue'
import { useTouchViewport } from '@/utils/touchViewport'

const { proxy } = getCurrentInstance()
const { sys_normal_disable, apms_dept_type } = useDict("sys_normal_disable", "apms_dept_type")

// H5 触摸视口（≤768，与 roster-kit 断点一致）：隐藏排序列
const { isTouchViewport } = useTouchViewport()
// 窄桌面视口（≤1080）：隐藏创建时间列。matchMedia 响应式，窗口缩放/旋转实时更新
const isNarrowViewport = ref(false)
let narrowMql = null
onMounted(() => {
  if (!window.matchMedia) return
  narrowMql = window.matchMedia('(max-width: 1080px)')
  isNarrowViewport.value = narrowMql.matches
  const onChange = (e) => { isNarrowViewport.value = e.matches }
  if (narrowMql.addEventListener) narrowMql.addEventListener('change', onChange)
  else narrowMql.addListener(onChange)
  narrowMql._apmsOnChange = onChange
})
onBeforeUnmount(() => {
  if (!narrowMql) return
  const onChange = narrowMql._apmsOnChange
  if (narrowMql.removeEventListener) narrowMql.removeEventListener('change', onChange)
  else narrowMql.removeListener(onChange)
})

// 嵌入角色权限管理合并页 Tab 时传 true，去除独立页全宽外扩样式
const props = defineProps({ embedded: { type: Boolean, default: false } })

const userStore = useUserStore()
// super 的部门维护口径（独立「组织架构」页仅 super 可见，角色页内嵌同样适用）：
// 上级树最高只到「APMS 总部」，不展示平台根公司「康耐特科技」
const isSuper = computed(() => userStore.roles.includes('super'))
// 新增/编辑对话框的上级部门树是否裁掉根公司层
const trimRootCompany = computed(() => props.embedded || isSuper.value)

const deptList = ref([])
const open = ref(false)
const loading = ref(true)
const showSearch = ref(true)
const title = ref("")
const deptOptions = ref([])
const isExpandAll = ref(true)
const refreshTable = ref(true)
const originalOrders = ref({})

const data = reactive({
  form: {},
  queryParams: {
    deptName: undefined,
    status: undefined
  },
  rules: {
    parentId: [{ required: true, message: "上级部门不能为空", trigger: "blur" }],
    deptName: [{ required: true, message: "部门名称不能为空", trigger: "blur" }],
    deptType: [{ required: true, message: "请选择部门类型", trigger: "change" }],
    orderNum: [{ required: true, message: "显示排序不能为空", trigger: "blur" }],
    email: [{ type: "email", message: "请输入正确的邮箱地址", trigger: ["blur", "change"] }],
    phone: [{ pattern: /^1[3|4|5|6|7|8|9][0-9]\d{8}$/, message: "请输入正确的手机号码", trigger: "blur" }]
  },
})

const { queryParams, form, rules } = toRefs(data)

/* ===== 花名册风格展示辅助 ===== */
const AVATAR_COLORS = ['#3B82F6', '#8B5CF6', '#06B6D4', '#22C55E', '#F59E0B', '#EF4444', '#EC4899', '#14B8A6']
function avatarColor(name) {
  const s = name || ''
  let hash = 0
  for (let i = 0; i < s.length; i++) hash = (hash * 31 + s.charCodeAt(i)) >>> 0
  return AVATAR_COLORS[hash % AVATAR_COLORS.length]
}
function fmtDate(t) {
  return t ? proxy.parseTime(t, '{y}-{m}-{d}') : '—'
}

/* 部门总数（含所有层级） */
const totalDepts = computed(() => {
  let n = 0
  const walk = list => {
    list.forEach(item => {
      n += 1
      if (item.children && item.children.length) walk(item.children)
    })
  }
  walk(deptList.value)
  return n
})

/* APMS 受管部门类型集合；平台根公司（真实库「康耐特科技」）dept_type 为空，不在此列。
   边界一律按 deptType 判定，不能用 parentId===0——演示库裁剪了根公司层，
   APMS 总部本身 parentId=0，但它是受管子树顶端，必须整体保留并允许在其下新增。 */
const APMS_DEPT_TYPES = ['10', '20', '30', '40', '50']
function isPlatformRootDept(row) {
  return !row || !APMS_DEPT_TYPES.includes(String(row.deptType))
}

/* 上级部门可选项：super 维护口径（独立组织架构页 / 角色页内嵌）去掉平台根公司这一层，
   以根节点的全部直接子节点作为可选树根（APMS 总部及平级单位，
   其各自 children 子树完整保留）。
   注意 deptOptions 是树不是平铺列表，不能直接 filter 顶层数组，
   否则会连同挂在根节点 children 里的 APMS 总部一起丢掉变成「无数据」 */
function pickAllowedRoots(tree) {
  const out = []
  ;(tree || []).forEach(node => {
    // 仅平台根公司（deptType 为空）整层裁掉、展开其子节点；
    // APMS 机构(10)及以下属于受管子树，整体保留（演示库 APMS 总部就在树顶）
    if (isPlatformRootDept(node)) {
      if (Array.isArray(node.children) && node.children.length) out.push(...node.children)
    } else {
      out.push(node)
    }
  })
  return out
}
const parentDeptOptions = computed(() =>
  trimRootCompany.value ? pickAllowedRoots(deptOptions.value) : deptOptions.value
)

/* ===== 部门类型（apms_dept_type）与层级联动 =====
   机构(10) → 队伍(20) → 训练/科研/恢复小组(30/40/50)。
   父级类型决定本节点允许选择的类型，保证在部门管理里建的
   「队伍」就是运动员主属队伍下拉（dept_type=20）的来源 */
function flattenTree(list, acc = []) {
  ;(list || []).forEach(n => {
    acc.push(n)
    if (n.children && n.children.length) flattenTree(n.children, acc)
  })
  return acc
}
const deptNodeMap = computed(() => {
  const map = new Map()
  flattenTree(deptOptions.value).forEach(n => map.set(n.deptId, n))
  return map
})
function allowedChildTypes(parentType) {
  if (!props.embedded && (parentType == null || parentType === '')) return ['10']
  if (parentType === '10') return ['20']
  // parentType 为 20/30/40/50 或嵌入态兜底：只能建小组
  return ['30', '40', '50']
}
const deptTypeOptions = computed(() => {
  const parent = deptNodeMap.value.get(form.value.parentId)
  const allow = allowedChildTypes(parent ? String(parent.deptType) : null)
  return (apms_dept_type.value || []).filter(d => allow.includes(d.value))
})
function onParentChange(pid) {
  const parent = deptNodeMap.value.get(pid)
  const allow = allowedChildTypes(parent ? String(parent.deptType) : null)
  if (!allow.includes(form.value.deptType)) form.value.deptType = allow[0]
}
function deptTypeLabel(t) {
  return ((apms_dept_type.value || []).find(d => d.value === String(t)) || {}).label || '—'
}

/* 表格可见行（平铺数据上处理，兼容搜索时后端只返回匹配行的情况）：
   super 不需要看到「根公司」与其直接下级（APMS 总部）这两级，
   从 APMS 总部的下级（队伍/小组）开始展示；
   搜索结果中父级缺席时，匹配到的队伍会自然成为树根 */
function embeddedVisibleRows(rows) {
  const rootIds = new Set(
    rows.filter(r => r.parentId === 0 || r.parentId == null).map(r => r.deptId)
  )
  const level2Ids = new Set(
    rows.filter(r => rootIds.has(r.parentId)).map(r => r.deptId)
  )
  return rows.filter(r => !rootIds.has(r.deptId) && !level2Ids.has(r.deptId))
}

/** 查询部门列表 */
function getList() {
  loading.value = true
  listDept(queryParams.value).then(response => {
    const rows = props.embedded ? embeddedVisibleRows(response.data || []) : (response.data || [])
    deptList.value = proxy.handleTree(rows, "deptId")
    recordOriginalOrders(deptList.value)
    loading.value = false
  })
}

/* 筛选条件变化（部门名称/状态）自动防抖查询 */
let filterTimer = null
watch(
  () => [queryParams.value.deptName, queryParams.value.status],
  () => {
    clearTimeout(filterTimer)
    filterTimer = setTimeout(handleQuery, 300)
  }
)

/** 取消按钮 */
function cancel() {
  open.value = false
  reset()
}

/** 表单重置 */
function reset() {
  form.value = {
    deptId: undefined,
    parentId: undefined,
    deptName: undefined,
    deptType: undefined,
    orderNum: 0,
    leader: undefined,
    phone: undefined,
    email: undefined,
    status: "0"
  }
  proxy.resetForm("deptRef")
}

/** 搜索按钮操作 */
function handleQuery() {
  getList()
}

/** 重置按钮操作 */
function resetQuery() {
  queryParams.value.deptName = undefined
  queryParams.value.status = undefined
  handleQuery()
}

/** 新增按钮操作 */
function handleAdd(row) {
  // super 口径不允许把部门挂到平台根公司下（与 APMS 总部平级）：
  // 行内入口若来自根公司行（deptType 为空）则拦截；顶部按钮放开，弹窗的上级选项已排除根公司，
  // 并默认选中 APMS 总部。边界按 deptType 判定而非 parentId——演示库 APMS 总部 parentId=0，
  // 但 deptType=10 属受管子树，在其下新增队伍必须放行。
  if (trimRootCompany.value && row != null && isPlatformRootDept(row)) {
    proxy.$modal.msgWarning('仅支持在 APMS 总部及其下级部门下新增')
    return
  }
  reset()
  listDept().then(response => {
    deptOptions.value = proxy.handleTree(response.data, "deptId")
    // 顶部按钮：默认挂到 APMS 总部（裁剪后可选树的第一个节点）
    if (trimRootCompany.value && row == null) {
      const allowed = pickAllowedRoots(deptOptions.value)
      if (allowed[0]) form.value.parentId = allowed[0].deptId
    }
    // 按上级类型给默认部门类型（机构→队伍，队伍→训练小组）
    const parent = deptNodeMap.value.get(form.value.parentId)
    form.value.deptType = allowedChildTypes(parent ? String(parent.deptType) : null)[0]
  })
  if (row != undefined) {
    form.value.parentId = row.deptId
  }
  open.value = true
  title.value = "添加部门"
}

/** 展开/折叠操作 */
function toggleExpandAll() {
  refreshTable.value = false
  isExpandAll.value = !isExpandAll.value
  nextTick(() => {
    refreshTable.value = true
  })
}

/** 修改按钮操作 */
function handleUpdate(row) {
  reset()
  listDeptExcludeChild(row.deptId).then(response => {
    deptOptions.value = proxy.handleTree(response.data, "deptId")
  })
  getDept(row.deptId).then(response => {
    form.value = response.data
    open.value = true
    title.value = "修改部门"
  })
}

/** 提交按钮 */
function submitForm() {
  proxy.$refs["deptRef"].validate(valid => {
    if (valid) {
      if (form.value.deptId != undefined) {
        updateDept(form.value).then(response => {
          proxy.$modal.msgSuccess("修改成功")
          open.value = false
          getList()
        })
      } else {
        addDept(form.value).then(response => {
          proxy.$modal.msgSuccess("新增成功")
          open.value = false
          getList()
        })
      }
    }
  })
}

/** 递归记录原始排序 */
function recordOriginalOrders(list) {
  list.forEach(item => {
    originalOrders.value[item.deptId] = item.orderNum
    if (item.children && item.children.length) {
      recordOriginalOrders(item.children)
    }
  })
}

/** 保存排序 */
function handleSaveSort() {
  const changedDeptIds = []
  const changedOrderNums = []
  const collectChanged = (list) => {
    list.forEach(item => {
      if (String(originalOrders.value[item.deptId]) !== String(item.orderNum)) {
        changedDeptIds.push(item.deptId)
        changedOrderNums.push(item.orderNum)
      }
      if (item.children && item.children.length) {
        collectChanged(item.children)
      }
    })
  }
  collectChanged(deptList.value)
  if (changedDeptIds.length === 0) {
   proxy.$modal.msgWarning("未检测到排序修改")
    return
  }
  updateDeptSort({ deptIds: changedDeptIds.join(","), orderNums: changedOrderNums.join(",") }).then(() => {
   proxy.$modal.msgSuccess("排序保存成功")
    recordOriginalOrders(deptList.value)
  })
}

/** 删除按钮操作 */
function handleDelete(row) {
  proxy.$modal.confirm('是否确认删除名称为"' + row.deptName + '"的数据项?').then(function() {
    return delDept(row.deptId)
  }).then(() => {
    getList()
    proxy.$modal.msgSuccess("删除成功")
  }).catch(() => {})
}

getList()
</script>

<style lang="scss" scoped>
@use "../../../assets/styles/roster-kit.scss" as *;

/* 全宽页面铺满 canvas 底色：
   侧栏 fixed（宽 200）+ 固定头部在文档流之外，负 margin 仅用于底色外扩，
   左右对称 40px 内边距（与角色管理 rm-page 一致），避免内容视觉偏右/贴边 */
.dm-page {
  min-height: calc(100vh - 84px);
  margin: -20px;
  padding: 40px 40px 36px;
  background: $rk-canvas;
}

/* 嵌入「角色权限管理」合并页 Tab 时：去掉全宽外扩与独立页面留白，
   由父页 Tab 面板统一控制布局；Tab 名即模块标题，隐藏本页自带大标题/计数，
   仅保留右侧操作按钮行（保存排序/展开折叠/新增部门） */
.dm-page.is-embedded {
  min-height: 0;
  margin: 0;
  padding: 0;
  background: transparent;

  .rk-header {
    /* 与角色权限 Tab 的 .rm-sub-header 间距/左缘保持一致（对齐 Tab 标签文字） */
    margin: 18px 0 14px;
    padding-left: 16px;
    > div:first-child { display: none; }
  }
}

/* ===== el-table 树表收敛为花名册视觉 ===== */
.dm-tree-table {
  --el-table-border-color: #{$rk-line};
  --el-table-header-bg-color: #fff;
  --el-table-header-text-color: #{$rk-text-3};
  --el-table-bg-color: #fff;
  --el-table-tr-bg-color: #fff;
  --el-table-row-hover-bg-color: #{$rk-canvas};
  font-size: 14px;

  :deep(.el-table__cell) {
    padding: 7px 0;
  }
  :deep(th.el-table__cell) {
    font-size: 12px;
    font-weight: 500;
    background: #fff;
  }
  :deep(.cell) {
    padding-left: 14px;
    padding-right: 14px;
    /* 树单元格强制不折行（真实事故，几何夹具实测定位）：
       EP 的 .cell 默认 white-space:normal，内部是 [indent 占位 span(inline, 内联 padding-left)
       + expand/placeholder(inline) + 插槽 .dm-dept-cell(inline-flex)] 同一行盒。
       三级缩进(72px)+箭头占位(20px)+头像+长部门名总宽超过列宽(220px)时，inline-flex 插槽
       被折到第二行、从 cell 左缘重新排，第一行的 indent 被 .cell 的 overflow:hidden 裁掉——
       视觉上子部门完全贴左、缩进丢失（短名行放得下则不折行，故同层级表现不一致）。
       nowrap 让三者保持同一行盒，缩进恒生效；超宽部分由 el-table 自身横向滚动承载。
       名称省略号由 .dm-dept-name 的 ellipsis 兜底，不会撑破布局。 */
    white-space: nowrap;
  }
  /* 展开箭头 */
  :deep(.el-table__expand-icon) {
    color: $rk-text-3;
    &:hover { color: $rk-brand-600; }
  }
  /* 树层级缩进用 el-table 原生 :indent="24"：EP 以「内联样式」给行内缩进占位符
     写 padding-left（见 element-plus table config.mjs treeCellPrefix）。
     注意不可给 .el-table__indent 改 display，也不可让插槽根节点变成块级盒子——
     EP 的 .cell 内是 [行内前缀(缩进/箭头), 插槽内容] 同级行内流，块级元素会
     另起一行贴 .cell 左缘，缩进再正确也推不动它（本页历史上「子部门无缩进」
     的真正根因）。保持 EP 默认行内契约即可，桌面与安卓内核行为一致。
     补充：inline-flex 插槽虽属行内级，但内容超宽仍会在行盒内折行（见上方 nowrap 说明），
     两道防线缺一不可。 */
}

/* 部门名称单元：必须保持 inline-level（inline-flex）。
   EP 树表把缩进占位符/展开箭头作为行内前缀放在 .cell 内，与本插槽同级；
   若用 display:flex（块级）会另起一行并贴 .cell 左缘，树缩进视觉失效。
   不使用 width:max-content——微信 WKWebView 对「overflow:hidden 祖先内 inline-flex +
   max-content」的处理与桌面 Chrome 不一致，实测仍会被压成省略号。确定性做法是让名称列
   min-width(260) 足够容纳最深层级+最长名称（见模板测算），空间充足时 shrink-to-fit
   天然不收缩，不依赖任何宽度关键字的内核实现差异。 */
.dm-dept-cell {
  display: inline-flex;
  vertical-align: middle;
  align-items: center;
  gap: 10px;
}
.dm-avatar {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  flex: none;
  width: 28px;
  height: 28px;
  border-radius: 8px;
  color: #fff;
  font-size: 12px;
  font-weight: 600;
}
.dm-dept-name {
  /* 不设 min-width:0：flex item 默认 min-width:auto 即内容首选宽度，不会被压缩成省略号。
     列宽已按最深层级+6 字名测算留足（见模板注释），常规名称完整显示；
     overflow/ellipsis 仅在极端超长名（8 字以上）超过列宽时兜底，避免撑破布局。 */
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  font-weight: 600;
  color: $rk-text-1;
}

/* 部门类型 chip */
.dm-type-chip {
  display: inline-block;
  padding: 1px 8px;
  font-size: 12px;
  line-height: 18px;
  border-radius: 999px;
  border: 1px solid;
  white-space: nowrap;
}
.dm-type-20 { color: $rk-brand-600; background: $rk-brand-50; border-color: #bfdbfe; }
.dm-type-30 { color: $rk-ok; background: #e8f7ee; border-color: #b7e4c7; }
.dm-type-40 { color: #7c3aed; background: #f3e8ff; border-color: #d8b4fe; }
.dm-type-50 { color: $rk-warn; background: #fef3e0; border-color: #f5d9a8; }
.dm-type-10 { color: $rk-text-2; background: $rk-canvas; border-color: $rk-line; }

/* 行操作：显式不换行，按钮组整体交给 el-table 横滚，任何视口都不得压缩/裁切按钮文字 */
.dm-row-actions {
  flex-wrap: nowrap;
  white-space: nowrap;
  justify-content: flex-start;
  gap: 10px;
}
.rk-link.is-danger {
  color: $rk-risk;
  &:hover { color: #b91c1c; }
}

/* 排序输入框收敛 */
.dm-order-input {
  width: 88px;
}
.dm-order-input :deep(.el-input__wrapper) {
  height: 30px;
  border-radius: 8px;
  padding: 0 4px;
}
.dm-order-input :deep(.el-input__inner) {
  height: 30px;
}

.dm-cell-time {
  white-space: nowrap;
}

/* 移动端布局修正（本页 .dm-page 与 .app-container 在同一元素，与花名册页的
   .app-container > .rk-dash-page 两层嵌套结构不同，不能照搬其 margin:-20 补偿算法）：
   1) 取消负 margin：同元素下 margin:-20 + 小 padding 会让内容净位置跑到视口外（标题左缘被裁，
      几何夹具实测 -5px），且会制造幻影滚动行程（夹具实测旧 137px 死滚动区→新 59px）；
   2) margin 归零后 padding 即真实内缩，取 roster-kit H5 统一的 14px 横向节奏；
   3) 底部安全区由 app-main 自身的 padding-bottom（safe-area）承担，这里不重复预留。
   is-embedded 态（.dm-page.is-embedded 特异性更高）margin/padding 本就为 0，不受影响。 */
@media (max-width: 768px) {
  .dm-page {
    margin: 0;
    padding: 14px 14px 20px;
    min-height: 100%;
  }
  /* 禁止给 .el-scrollbar__wrap 加 touch-action:pan-x（真实事故）：
     pan-x 的语义是「该元素上起始的手势垂直平移完全禁用」，而非转交祖先；
     该 wrap 覆盖整张表，会导致手指在部门列表上纵滑时页面纹丝不动。
     保持默认 auto 即可：wrap 横向溢出→横滑由表格原生处理；纵向不溢出（auto-height）
     →原生 scroll chaining 自动链给 app-main 纵向滚动，双向手势都正常。 */
}

/* 右上角工具按钮收敛为描边小按钮 */
.dm-col-toolbar {
  margin-right: 2px;
}
.dm-col-toolbar :deep(.el-button) {
  width: 32px;
  height: 32px;
  padding: 0;
  border: 1px solid $rk-line;
  border-radius: 10px;
  background: #fff;
  color: $rk-text-2;
  &:hover {
    background: $rk-canvas;
    color: $rk-brand-600;
    border-color: $rk-brand-500;
  }
}
</style>
