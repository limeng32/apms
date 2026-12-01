<template>
  <el-drawer title="用户信息详情" v-model="visible" direction="rtl" :size="drawerSize" append-to-body :before-close="handleClose" class="detail-drawer">
    <div v-loading="loading" class="drawer-content" v-drawer-swipe="handleSwipeClose">
      <!-- 基本信息 -->
      <h4 class="section-header">基本信息</h4>
      <el-row :gutter="20" class="mb8">
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">用户名称：</label>
            <span class="info-value plaintext">{{ info.nickName }}</span>
          </div>
        </el-col>
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">归属部门：</label>
            <span class="info-value plaintext">{{ (info.dept && info.dept.deptName) }}</span>
          </div>
        </el-col>
      </el-row>
      <el-row :gutter="20" class="mb8">
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">手机号码：</label>
            <span class="info-value plaintext">{{ info.phonenumber }}</span>
          </div>
        </el-col>
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">邮箱：</label>
            <span class="info-value plaintext">{{ info.email }}</span>
          </div>
        </el-col>
      </el-row>
      <el-row :gutter="20" class="mb8">
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">登录账号：</label>
            <span class="info-value plaintext">{{ info.userName }}</span>
          </div>
        </el-col>
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">用户状态：</label>
            <span class="info-value plaintext">
              <el-tag size="small" :type="info.status === '0' ? 'success' : 'danger'">{{ info.status === '0' ? '正常' : '停用' }}</el-tag>
            </span>
          </div>
        </el-col>
      </el-row>
      <el-row :gutter="20" class="mb8">
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">岗位：</label>
            <span class="info-value plaintext">{{ postNames || '无岗位' }}</span>
          </div>
        </el-col>
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">用户性别：</label>
            <span class="info-value plaintext">{{ sexLabel }}</span>
          </div>
        </el-col>
      </el-row>
      <el-row :gutter="20" class="mb8">
        <el-col :span="24">
          <div class="info-item full-width">
            <label class="info-label">角色：</label>
            <span class="info-value plaintext">{{ roleNames || '无角色' }}</span>
          </div>
        </el-col>
      </el-row>
      <!-- 其他信息 -->
      <h4 class="section-header">其他信息</h4>
      <el-row :gutter="20" class="mb8">
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">创建者：</label>
            <span class="info-value plaintext">{{ info.createBy }}</span>
          </div>
        </el-col>
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">创建时间：</label>
            <span class="info-value plaintext">{{ info.createTime }}</span>
          </div>
        </el-col>
      </el-row>
      <el-row :gutter="20" class="mb8">
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">更新者：</label>
            <span class="info-value plaintext">{{ info.updateBy }}</span>
          </div>
        </el-col>
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">更新时间：</label>
            <span class="info-value plaintext">{{ info.updateTime }}</span>
          </div>
        </el-col>
      </el-row>
      <el-row :gutter="20" class="mb8">
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">最后登录IP：</label>
            <span class="info-value plaintext">{{ info.loginIp }}</span>
          </div>
        </el-col>
        <el-col :span="12">
          <div class="info-item">
            <label class="info-label">最后登录时间：</label>
            <span class="info-value plaintext">{{ info.loginDate }}</span>
          </div>
        </el-col>
      </el-row>
      <el-row :gutter="20" class="mb8">
        <el-col :span="24">
          <div class="info-item full-width">
            <label class="info-label">备注：</label>
            <span class="info-value plaintext">{{ info.remark }}</span>
          </div>
        </el-col>
      </el-row>
    </div>
  </el-drawer>
</template>

<script setup>
import { getUser } from '@/api/system/user'
import { useTouchViewport } from '@/utils/touchViewport'
import { useDrawerHistory } from '@/utils/useDrawerHistory'
import { vDrawerSwipe } from '@/utils/drawerSwipe'

const visible = ref(false)
const loading = ref(false)
const info = reactive({})
const postOptions = ref([])
const roleOptions = ref([])

// H5（≤768px）抽屉全宽，桌面端保留既有 68% 尺寸；断点与 touchViewport.js 统一
const { isTouchViewport } = useTouchViewport()
const drawerSize = computed(() => (isTouchViewport.value ? '100%' : '68%'))
// H5：系统返回手势（iOS 左沿/Android 返回键）先关抽屉不跳路由；默认 touchOnly，桌面零影响
useDrawerHistory(visible)
// H5：面板内向右跟手滑动关闭（指令内部 closest('.el-drawer') 解析面板）
function handleSwipeClose() {
  visible.value = false
}

const { sys_user_sex } = useDict("sys_user_sex")

const sexLabel = computed(() => selectDictLabel(sys_user_sex.value, info.sex) || '-')

const postNames = computed(() => {
  if (!postOptions.value.length || !info.postIds) return ''
  return postOptions.value.filter(p => info.postIds?.includes(p.postId)).map(p => p.postName).join('、') || ''
})

const roleNames = computed(() => {
  if (!roleOptions.value.length || !info.roleIds) return ''
  return roleOptions.value.filter(r => info.roleIds?.includes(r.roleId)).map(r => r.roleName).join('、') || ''
})

const open = async (userId) => {
  visible.value = true
  loading.value = true
  try {
    const res = await getUser(userId)
    Object.assign(info, res.data || {})
    postOptions.value = res.posts || []
    roleOptions.value = res.roles || []
    info.postIds = res.postIds || []
    info.roleIds = res.roleIds || []
  } catch (error) {
    console.error('获取用户信息失败:', error)
  } finally {
    loading.value = false
  }
}

function handleClose() {
  visible.value = false
}

defineExpose({
  open
})
</script>

<!-- 非 scoped：el-drawer 经 teleport 挂到 body，scoped 的 data-v 选择器无法命中其内部元素。
     桌面样式仍由全局 ruoyi.scss 的 .detail-drawer 承担，此处只做 768 窄屏覆盖，桌面零影响。 -->
<style lang="scss">
@media (max-width: 768px) {
  .detail-drawer.el-drawer .el-drawer__header {
    padding: 10px 14px 8px;
    margin-bottom: 0;
  }

  .detail-drawer .drawer-content {
    padding: 0 14px 16px;
  }

  /* 双列表单降为单列：EP 的 .el-col-12 是 flex 0 0 50%，半列在全宽抽屉里仍不足，
     用更高权重选择器压过，窄屏每项独占一行 */
  .detail-drawer .el-drawer__body .el-col {
    max-width: 100%;
    flex: 0 0 100%;
  }

  .detail-drawer .drawer-content .section-header {
    margin: 14px 0 10px;
    padding-bottom: 6px;
  }

  .detail-drawer .drawer-content .info-item {
    padding: 6px 0;
    min-height: 0;
  }

  /* 全局规则把 label 钉死 width:200px，窄屏半列里反把取值区挤成逐字竖排；
     窄屏改为内容自适应宽度、不折行、左对齐，取值区拿剩余宽度 */
  .detail-drawer .drawer-content .info-item .info-label {
    width: auto;
    white-space: nowrap;
    text-align: left;
    margin-right: 10px;
    padding-top: 4px;
  }

  /* flex 子项默认 min-width:auto 会被长邮箱/长 IP 撑开，归 0 后在区内正常折行 */
  .detail-drawer .drawer-content .info-item .info-value {
    min-width: 0;
  }
}
</style>
