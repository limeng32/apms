---
name: roster-style-pages
description: Reconstruct APMS ruoyi-ui (Vue3 + Element Plus) management list pages and record detail pages into the roster 花名册 style via roster-kit.scss. Use when the user asks to 按花名册风格重构/改造/美化 a 管理/列表/详情 page such as 菜单/岗位/字典/参数管理 or 运动员详情. Do not use for backend changes or new feature pages.
---

# 花名册风格列表页 / 详情页 / 看板页改造

把 RuoYi 原生 `app-container + el-form 查询 + el-row 按钮 + el-table + pagination` 的管理页、`el-tabs + el-descriptions + el-table` 的记录详情页，或「KPI 卡 + ECharts」的数据看板页，改造为 APMS demo「花名册」视觉。**纯前端改造，零后端改动。**

## 改造前必读（每次都要核对）

1. **样式包**：[roster-kit.scss](../../../ruoyi-ui/src/assets/styles/roster-kit.scss)，scoped style 内 `@use "../../../assets/styles/roster-kit.scss" as *;`（页面在 `src/views/<三级目录>/index.vue` 时是三级；路径层级按实际文件调整）。不要在页面里重造同名 token/class。
2. **标杆范例**（改前先读对应模式的页面，不要凭记忆写）：
   - 普通分页列表（全宽）：`src/views/system/role/index.vue`
   - 普通分页列表（左树双栏）：`src/views/system/user/index.vue`
   - 树形列表（保留 el-table）：`src/views/system/dept/index.vue`
   - 记录详情页（ProfileHeader + 多 Tab + 预警横幅）：`src/views/apms/athlete/detail.vue`
   - 数据看板页（KPI 带 + 2×2 ECharts + 汇总表）：`src/views/apms/dashboard/index.vue`
   - KPI 业务列表页（is-4 KPI 带 + 全量本地过滤 rk-table + 业务弹窗）：`src/views/apms/phv/index.vue`、`src/views/apms/bodyMeasure/index.vue`
   - 状态看板页（四列拖看看板 + HTML5 拖拽 confirm 落库 + el-drawer 详情/时间线）：`src/views/apms/rtp/index.vue`
   - 主从双栏页（rk-split-grid + 左服务端分页表/右详情卡 + KPI 带）：`src/views/apms/medical/index.vue`
   - testing 三页：`src/views/apms/testResult/index.vue`（主从 + 尝试子表/值网格/REP 分级条）、`src/views/apms/testTask/index.vue`（主从 + 原生 rk-tabs + 多选 + 5 业务弹窗）、`src/views/apms/comboScore/index.vue`（phv 式全量本地过滤 + 列排序三态 + 整体保留的可打印快照报告弹窗）
   - config 配置三页：`src/views/apms/indicator/index.vue`（主从 + 参考范围卡 + rk-table 评级内联编辑/实时区间校验）、`src/views/apms/testModel/index.vue`（主从 + 规程 banner + 字段表）、`src/views/apms/comboModel/index.vue`（主从 + 公式卡 + 权重平衡条 + 内联权重编辑）
   - 文档型主从页：`src/views/apms/report/index.vue`（主从 + 类型 KPI + 类型渐变 banner + 文件状态条 + 暗色 JSON 快照卡 + 鉴权 blob 下载）
3. 完整读一遍目标页现有 `<script>`，列出必须原样保留的逻辑清单（API、权限指令、字典、弹窗、路由跳转、保护口径），改造后逐条对照。

## 页面骨架

- 根节点仍保留 `class="app-container"`（依赖全局 20px padding），追加页面类（如 `rm-page`/`dm-page`）。
- 顺序：`rk-header`（标题 + `N 个XX` 副标题 + 右侧操作）→ `rk-filter` 筛选卡 → `rk-table-card`（表格 + 可选 `rk-pager`）。弹窗/drawer 保持在根 div 内。
- 全宽页 canvas 底色：页面类 `margin:-20px; padding:40px 16px 36px 40px; min-height:calc(100vh - 84px); background:$rk-canvas;`。**左/上 padding 必须补偿 20px**——侧栏与头部是 fixed 定位，负 margin 会让盒子钻到它们下面，只补 16px 会导致 hero 被遮挡（详见 references/skeletons.md 第 8 节，含几何量测验收）。
- 左树双栏页：不改 margin，仅 `:deep(.tree-sidebar-manage-wrap)` 与 `.tree-sidebar-content/.content-inner` 覆盖底色与 16px padding（参照 user 页）。

## 筛选卡

- 文本用原生 `<input class="rk-input">`、下拉用原生 `<select class="rk-select">`（字典项 `dict.label/dict.value`，首项 `<option value="">全部</option>`）；日期仍用 el-date-picker，外层 `rm-date-field` + deep 收敛 32px/10px 圆角（直接抄范例 CSS）。
- 右侧 `rk-btn-reset`。筛选项变化 300ms 防抖自动查询（watch + `clearTimeout/setTimeout(handleQuery)`）；resetQuery 必须显式清空每个字段，不能依赖 resetForm（原生控件无 ref 校验绑定）。

## 普通列表（role 模式）

- el-table → 原生 `<table class="rk-table">`；复选框、全选/半选/禁选、`openMenuId` 行菜单、自定义分页（PAGE_SIZE=12、页码省略号窗口、空页自动回退一页）整套 script 直接按 role 页复制改字段名。
- 主实体列用 `rk-person`（32/34px 哈希首字头像 `avatarColor()` + 主名/副行）；编码类字段用 `rk-mono` 或 `rk-soft-chip`；状态用可点击 `rk-status-badge`（先翻转行 status 再走原 confirm/API，取消 catch 里回滚）。
- 操作列：可编辑行给「编辑 →」+ ⋮ 菜单（删除/其他次要动作）；内置/保护行给 `rk-dash` 文字。
- 批量按钮只在 `ids.length` 时出现；「修改选中」`:disabled="single"`。删除成功后清空 ids。
- 列宽：窄屏 media query 隐藏次要列（role：≤1280 隐创建时间、≤1080 隐编号）；验证 `scrollWidth <= clientWidth`。

## 树形列表（dept 模式）

- **保留 el-table**（树能力不要手写），用 `class="dm-tree-table"` + `:deep()` 收敛：CSS 变量覆盖 `--el-table-*` 颜色、th 12px 灰字、cell padding、展开箭头配色；整块外面包 `rk-table-card`。
- 名称列自定义 cell：首字方块/圆头像 + 名称 ellipsis；状态用**非按钮** `rk-status-badge`（树表状态通常无行内切换）。
- 内联编辑控件（如 el-input-number 排序）保留，deep 收敛高度圆角；展开/折叠的 `refreshTable + isExpandAll` 重建法保留。
- 无分页；副标题计数递归 walk。

## 业务页面细则：按目标类型读取

完整的页面级布局/交互/数据绑定规则保存在 [references/page-patterns.md](./references/page-patterns.md)。只需读取目标页面匹配的章节，不必为每次 UI 小改动加载全部业务范例：

| 页面类型 | 原范例与参考章节 |
|---|---|
| 运动员详情 | athlete · 档案页与多 Tab |
| 数据驾驶舱 | dashboard · KPI / ECharts / 详情区 |
| PHV / 体态等 KPI 列表 | phv / bodyMeasure |
| RTP 状态看板 | rtp |
| 医疗主从双栏 | medical |
| 测试业务 | testResult / testTask / comboScore |
| 指标与模型配置 | indicator / testModel / comboModel |
| 文档型报告 | report |

**高优先级约束仍在本文件的“红线”和“验证”章节。** 新增功能页的业务行为不能机械套用旧视觉范例；只在明确要求花名册风格或局部视觉统一时使用此 Skill。

## 全局视觉约定

- **全站主题色 #2563EB 的唯一事实源是「登录页配置」的 `colors.accent`**：App.vue watch loginTheme store → `applyGlobalBrand` 把 accent 写入 `--el-color-primary` 及 light/dark 派生色 + `--current-color`（侧栏激活文字）+ settingsStore.theme（tagsView card 模式标签选中色走 `tagActiveStyle` 内联 `background-color: theme`，见 TagsView/index.vue）。所以标签页/侧栏/弹窗主按钮/开关/分页选中全跟随 accent。改品牌色必须三处一致：① 已保存的后端配置（管理端 `PUT /system/login/config`，公开 GET `/login/config` 校验）② `views/login/login.defaults.js` 的 colors.accent/inputFocus（新环境默认）③ `views/system/loginConfig/index.vue` 的 PALETTES「科技蓝（默认）」预设（须与 defaults 逐字段一致；其他预设是可选主题不要动）。历史教训：accent 曾是 #22d3ee（青/天蓝），导致标签选中色与花名册品牌蓝不符；hero 渐变固定写死 #2563EB→#06B6D4 不跟随 accent，所以标签/按钮会与 hero 不同色系——排查「某元素颜色不对」先读运行时 getComputedStyle 与 pinia loginTheme.config.colors.accent 取证，勿猜。
- **整体字体（黑体/宋体）跟随登录页设计器 `typography.fontFamily`**：字体栈唯一事实源是 `utils/theme.js` 的 `FONT_STACKS`（login.utils.js re-export，禁止第二份栈），`applyGlobalBrand` 写 `--app-font-family` + `--el-font-family`；index.scss 的 body 消费 `var(--app-font-family,<heiti 默认栈>)`，且必须有 `button,input,select,textarea{font-family:inherit}`——**EP `.el-button` 基类不声明 font-family，按钮会回退 UA 字体（macOS 为 Arial），只改变量按钮不跟随**（实测 btnFF='Arial' 才发现）。枚举白名单只开放 heiti/songti，mergeWithDefaults 把历史值 system/pingfang/yahei 归一 heiti（设计器 radio 必须始终有选中项）。字体栈必须跨平台命名：黑体 `"Heiti SC","SimHei","PingFang SC","Hiragino Sans GB","Microsoft YaHei",sans-serif`；宋体 `"Songti SC","STSong","SimSun","NSimSun","Noto Serif CJK SC",serif`（先 mac 后 win，serif/sans 兜底最后，否则 macOS 无 SimSun 会静默回退黑体，观感"没变化"）。设计器用卡片式 radio（每卡示例句内联绑定对应 FONT_STACKS 实时预览），保存链路 mergeWithDefaults→store（App.vue watch 即时 applyGlobalBrand，无需刷新）→PUT。回归读 getComputedStyle 的 fontFamily 取证 body/按钮/输入/下拉/表头五处；等宽类（rk-mono 等）保持 monospace 不受影响。改动用户配置类数据后必须 GET 原值并复原（曾误把用户已选的 songti PUT 成 heiti，发现 before 值后立即复原）。
- **二级/三级菜单图标走数据库 `sys_menu.icon` + SidebarItem 嵌套层渲染**：RuoYi 原版 `SidebarItem.vue` 用 `v-if="!isNest"` 屏蔽了嵌套层图标，但库里菜单（含 APMS）icon 字段本就全配（user/peoples/tree/dict/chart/monitor/documentation…），加图标=改前端两处：①SidebarItem 的 el-menu-item 与 el-sub-menu title 两个分支，isNest 时渲染带 `class="sub-menu-icon"` 的 svg-icon，无 icon 用 `.sub-menu-dot`（6px currentColor 圆点，占位 4+6+13=23px 与图标 15+8 对齐）兜底；②sidebar.scss：`.sub-menu-icon{15px;margin-right:8px}`，并把 EP inline 菜单缩进（公式 20+level*20，二级 40/三级 60）覆盖为二级 30/三级 46（选择器限定 `.sidebar-container .el-menu--inline…`，折叠态弹层 teleported 到 body 不受影响、保持 EP 默认）。svg-icon 是 `fill:currentColor` 1em，图标色自动跟随菜单文字/激活色，深/浅主题零额外配色。改完必须核对菜单引用的每个 icon 名在 `src/assets/icons/svg/` 有同名文件，否则显示空白（实测 2300「登录页设计」icon=skin 但目录缺 skin.svg，放开关后才暴露；补 svg 用 RuoYi-Vue3 仓库的 color.svg 调色板另存为 skin.svg，去掉 DOCTYPE 行否则 IDE 报外部 DTD 校验错；vite-plugin-svg-icons watch 图标目录，新增文件无需重启，可用 `curl localhost:5173/@id/virtual:svg-icons-register | grep icon-xxx` 验证注册）。**同一展开列表内图标不得重复**：改菜单 icon 走数据库 UPDATE + `patches/patch-<apms.version>-<时间戳>.sql` 幂等补丁（WHERE 带旧 icon 值守卫；deploy.sh 按 apms_db_version 自动应用，当前库立即手工执行），曾修 2263 组合体能评分 star→validCode（避开与 2200 顶级 star 重复；rate.svg 本身就是五角星不能当去重替换）、2262 组合模型 build→component（拼图块，避开与 2232 测试模型库 build 重复；补丁同日两项并入同一 patch 文件，deploy 前可随意增补）。核查重复用 `/getRouters` 拉全树按 parent 分组统计 icon（C 与父级 M 在同一展开列表也算重复）。
- **移动端断点约定（roster-kit 内置，新页不要重复造）**：壳层 `.rk-dash-page` 三档 padding——桌面 32/40/36、≤900 平板 28/20/32、≤768 手机 20/14/24（规则在文件 ~987 行，**必须放在 `.rk-dash-page` 基础规则之后**：roster-kit 被各页 scoped `@use`，data-v 选择器同特异性完全靠源码顺序，曾把 768 块加在 835 基础规则前，被 900 块 28/20/32 覆盖失效）；`.rk-detail-page` ≤768 为 18/14/20。≤768 同档还含：`.rk-profile{padding:16px}` + `.rk-profile-main{min-width:0}`（280 固定最小宽在 320px 屏撑破卡片）、`.rk-card-head/body` 14px 内距、`.rk-title` 20px。所有 actions 行（`.rk-header-actions`/`.rk-profile-actions` 及各页 *-header-actions）必须 `flex-wrap:wrap`；多列统计 grid 小屏降 2 列时注意补行分隔（奇/偶项去 border-right、换行项加 border-top），参考 testTask `.tt-summary` 的 640 块。数据表格一律放 `.rk-table-scroll{overflow-x:auto}` 内，窄屏卡片内横滚不算页面溢出。
- **无真机时的移动端测法**：顶层页注入 `position:fixed;width:375px;height:812px` 的**同源 iframe** 指向业务路由——iframe 内 `@media` 按 iframe 宽真实命中（CDP 视口改不了时的可靠替代），逐页读 `contentDocument.documentElement.scrollWidth > contentWindow.innerWidth` 判溢出；iframe 内 Vue app 同样触发 layout 的 <992 mobile 态（抽屉侧栏）。注意同源 iframe 共享 cookie/localStorage：测登录页清 token 前先把值带出 iframe 备份（SPA 跳 /login 会重建 iframe 的 window，备份留在里面会丢），测完恢复；或直接重新走登录接口取 token 写回。
- **hero 主操作按钮必须渐变**（demo `bg-btn-brand` 口径）：`.rk-header-actions .rk-btn-primary` 与 `.rk-profile-actions .rk-btn-primary` 已在 roster-kit 统一定义为 `linear-gradient(90deg,#2563EB,#06B6D4)` + 品牌色投影 `0 4px 12px rgba(37,99,235,.22)`，hover 切 `#3B82F6→#22D3EE` + 加深投影，禁用态保留渐变（`.is-disabled` 去投影，靠 `.rk-btn:disabled` 的 opacity .45）。**卡片/工具栏内的 rk-btn-sm 小按钮保持纯色**（demo 组件按钮是 `bg-primary` 纯色，只有页级主 CTA 渐变）。新增页面时 hero CTA 必须挂 `rk-btn-primary` 且放进 `rk-header-actions`/`rk-profile-actions`，不要在页面 scoped 自造；私有壳层页（如 athlete 花名册的 `.rp-btn-primary`，样式完全自包含、不 @use kit）需按同口径手写并与 kit 值逐字节保持一致（90deg 两色停、hover、投影）。页头没有创建类主操作的页面（如 rtp、dashboard）不要硬加。**hero 按钮只能有一个 Element Plus 图标（`<el-icon><Xxx/></el-icon>` + 文字），禁止图标与 emoji 并用（comboScore「批量计算」曾 Cpu 图标 + 🧮 emoji 双图标）**；全站 hero 渐变回归时逐页读 getComputedStyle 的 backgroundImage（含 hover），必须全部等于 `linear-gradient(90deg, rgb(37,99,235), rgb(6,182,212))` / hover `rgb(59,130,246)→rgb(34,211,238)`，el-button 页要重点查：kit 规则 0,3,0 特异度压过 EP `.el-button--primary:hover/focus` 的 0,2,0，hover 不应闪纯色。**渐变按钮必须 `border:0`（不能保留 1px 透明边框）**：`background` 简写后 `background-origin` 初始 padding-box、`background-clip` 初始 border-box、`background-repeat` 默认 repeat——渐变图像按 padding-box 定位却裁剪铺到 border-box，1px 边框环由**相邻重复平铺块**填充：左缘=上一块末端色（青）、右缘=下一块起点色（蓝），实测像素为左 #02B7D5/右 #2663EB 的反色细线（demo Tailwind preflight `border-width:0`，两盒重合无此问题）。注意把 `background-clip:border-box` 长属性写在 `background` 简写之前会被简写重置（无效修复，曾因此返工一轮）；若要保边框只能显式 `background-origin:border-box`（且长属性必须在简写之后）。全站 `*{box-sizing:inherit}`(border-box)，去边框不改变按钮外尺寸。排查此类"色线"先用 PIL 读截图边缘像素列取色，勿凭猜测改 CSS。

## APMS 列表页交互统一（现行长期规范）

> 来源：原 `documents/apms_ux_consistency_plan.md` 的已确认统一口径；具体代码以当前分支为准。这里保留行为契约，不保留已执行的逐页改造清单。

- **搜索**：本地数据用 computed 即时筛选；服务端请求用 watch + 300ms 防抖；无专门「搜索」按钮，保留「重置」；不要重复绑定 Enter 发多次请求。
- **行操作**：≤3 项平铺 `rk-link`，危险操作用 `is-danger`；>3 项将非主操作收入 `⋮`；文字统一「查看 / 编辑 / 删除」，不使用「改 / 删」单字。花名册按业务称「离队 / 退役 / 重入队」。
- **确认和弹窗**：写操作通过 `$modal.confirm(content, title)` 带具体动作标题（默认「系统提示」仍兼容）；表单保留 `el-dialog`，取消在左、主操作在右；按钮文案不插字间空格（取消、确定、保存等）。详情抽屉不强行改成表单弹窗。
- **表格主列**：有批量功能才保留首列 checkbox，并支持全选/半选；否则以人员或名称等主体列开头，避免无信息量的 `#` 序号列。删除列后同步核对空态 `colspan`、宽度、key。
- **分页**：对业务列表统一 `RkPager`/`rk-pager` 视觉与服务端分页口径，不为了风格统一强迫所有手写分页重构。删空页回退仍需正确。
- **空态**：用 roster-kit `.rk-empty`（花名册为 `.rp-empty`），灰色线性空盒图标 + 两行文案；小型弹层空态按尺寸适配，不复制业务逻辑。
- **抽屉底栏**：复用 `.rk-drawer-foot`，只放弹层级操作，不把内嵌列表按钮全部下沉。
- **验证**：抽查即时搜索/重置、实际权限按钮、操作列收纳、动作确认标题、弹窗按钮顺序、勾选半选、空状态与窄屏横向滚动；检查真实后端/权限边界不因样式调整改变。

## 红线（违反即返工）

- 不动任何 API 文件、后端、SQL、路由、菜单。
- 弹窗（新增/编辑/导入/数据权限/树勾选）、`v-hasPermi`、`useDict`、`v-loading`、表单 rules、跳转路径全部保留原逻辑；只改列表页外壳。
- 保护口径不能丢：内置角色/账户只读或禁选、自己不能停用自己等（按原 `isReadonlyXxx/checkRowSelectable` 语义搬）。
- 图标从 `@element-plus/icons-vue` 显式导入，不使用字符串 icon。
- 不新建无关文件、不主动写 README/文档。
- `handleCommand` 等原页死代码不必保留；但拿不准是否死代码时保留。

## 完成后的验证（GetDiagnostics 0 错误 + 浏览器实测）

浏览器 `browser_evaluate` 取不到返回值时，用 Image beacon（本地起 `python3 -m http.server`，脚本里 `new Image().src='http://127.0.0.1:9999/p?d='+encodeURIComponent(JSON.stringify(x))`，读 http server 日志解析）。验证完杀掉 server、删日志。

逐项过：
1. 标题/副标题计数、表格无横向溢出（`scrollWidth<=clientWidth`）、底色 `rgb(248,250,255)`、卡 14px 圆角。**hero 不被遮挡**：量 `rk-title` 位置，展开侧栏时 left=220/top=104，折叠侧栏（54px 窄栏）时 left=74。
2. 状态徽章/开关：confirm 文案、确定切换、**取消回滚**；保护行禁用态。
3. 复选：单选、全选、半选 indeterminate、禁选行、批量按钮显隐与 disabled。
4. ⋮ 菜单各项动作与弹窗外点击关闭（`onBeforeUnmount` 移除 document 监听）。
5. 筛选防抖、空状态、重置；左树页还要测节点点击 → chip → × 清除。
6. 新增/修改弹窗打开与数据回填、导入弹窗、抽屉；树表测展开折叠、行内新增下级、根节点无删除。
7. 分页：翻页、禁用态、删空页回退（数据不足 1 页时验证按钮 disabled）。
8. console 无 error。

详情页额外逐项过（参照 athlete/detail 批次 0）：
1. ProfileHeader：头像取色与列表同口径、徽章/soft-chip、meta 空值「—」、mini stat 取最新一条；展开/折叠侧栏均无遮挡（折叠时卡 left=74）。
2. 每个 Tab 面板切换；面板内所有 `rk-table-scroll` 逐面板量 `scrollWidth<=clientWidth`（v-show 隐藏面板量出 0，先切再量）。
3. 预警横幅：找 g/y/r 三种状态的真实记录各验证一条（可 fetch list 筛 rtpStatus），g 不渲染、y amber、r red，原因/限制/复核日期齐全。
4. 每个 el-dialog 打开核对标题/字段/数据预填后取消；每个 $modal.confirm（离开/删除等）核对文案后取消（取消钮选择器用 `.el-message-box__btns button`，不要按文案找）。
5. 需 ≥2 条数据才出现的趋势/图表卡，找数据够的记录验证；下拉计算类入口验证菜单项内容。

看板页额外逐项过（参照 dashboard 批次 1）：
1. KPI：卡数/数值/单位/chip 与接口 summary 逐一核对；chips-bar 队伍分布；图表标题/副标题 5 张卡齐全。
2. 4 个 canvas 全部渲染（ECharts 实例数）；雷达 el-select 切换每名运动员，图随动；汇总表行数/状态徽章/进度条色调（≥80 ok/≥50 brand/≥20 warn/其余 risk）/日期空值「−」。
3. **resize 实测**：展开（200px）与折叠（54px）侧栏两态各量一次 chart-card 宽与 canvas clientWidth——必须相等跟随（折叠后约 +146px）。窗口宽度 1102 时图表卡正确单列堆叠。
4. console 无 error、无 ECharts alignTicks/ElProgress validator 警告。
5. **自动化环境冻结坑**：后台/非前台 guest view 会冻结渲染帧与 rAF——表现为 `browser_take_screenshot` 60s 超时、ECharts 入场动画冻结（canvas 导出时柱子/散点透明，雷达轴正常）、改了 class 但 getBoundingClientRect 返回旧布局（注入/移除一个 `<style>` 强刷样式可解）、`fetch().then` 与 `navigator.sendBeacon` 均不返回。这些都是环境问题不是代码 bug。验证图表最终视觉时：临时给 4 个 setOption 加 `animation:false` → HMR 重载 → canvas.toDataURL 经 GET 发给日志 server（`/img?n=xx&d=<encodeURIComponent(dataURL)>`，单张 URL 控制在 ~40KB 内，超限先离屏 canvas 缩 0.36~0.5 倍或转 jpeg），从日志 base64 解码 PNG 后用 Read 查看 → 验完移除 animation:false 恢复动画（真实浏览器动画是加分项）。

KPI 业务列表页额外逐项过（参照 phv/bodyMeasure 批次 2）：
1. 副标题三段式（N 条记录 · N 名队员 · 业务注脚）；4 张 KPI 与 `buildSummary` 手算口径逐一核对（去重队员用 Set(athleteId)、均值只算非空、toFixed 位数）；派生分级卡的 accent/chip tone 按阈值用真实数据各验证一条。
2. 全量表格无 `scrollWidth>clientWidth`、无分页器；空值单元格「—」；派生列（腿长/BMI）拿计算器核对一条。
3. 筛选即时 computed：关键词命中/无匹配空态/重置恢复；部门 select 缩进层级正确、选项数 = 树节点总数 + 1「全部」，按队伍过滤后每行 athleteTeam 一致，关键词+队伍组合过滤。
4. 业务弹窗：双模式 radio 切换各验一遍；运动员联动数组加载条数、选记录回填字段、decimalAge/父母身高自动带入；提交核对**网络面板实际请求**（URL/方法/params vs data 载荷）与成功后 list 重载。upsert 弹窗验新增默认值（id=null、日期=今天）与编辑回填。
5. **冻结环境弹窗坑**：合成 MouseEvent 对 el-select 下拉不可靠（优先 browser_snapshot 拿 ref 后真实 browser_click）；多个 `$alert/$confirm` 堆叠时合成 click/Escape/Enter 可能全部失效导致弹窗僵死，只能 navigate 刷新——环境问题非页面 bug。此时改读 Vue setupState（`el.__vueParentComponent` 向上找含目标键的实例）+ 网络面板验证逻辑；**真实写接口的回归会落库**（如计算生成重复记录），验完用 DELETE API 清理脏数据并复查 list 条数恢复。
6. 删除 confirm 文案核对；取消回滚路径若因僵死没走完，至少确认文案弹出 + 删除接口本身可用。

状态看板页额外逐项过（参照 rtp 批次 3）：
1. KPI 各状态人数 + 未评估数（=全员数 − 状态记录数）与四列 count/卡片数完全一致；副标题计数同步；列 tone 修饰类与 dot/胶囊配色正确（底色 rgb(248,250,255)）。
2. 队伍 select（flatDepts 选项数 = 树节点 + 1、全角空格缩进）按队名过滤真实生效——重点查原页 `_deptId` 类从未赋值的失效筛选；姓名过滤 + 组合过滤 + 重置恢复。
3. 点卡片开抽屉：状态面板 tone/图标随状态、快捷按钮按当前状态隐藏同态项、时间线条数与 from→to 徽章、清除按钮仅 status 非空时出现；编辑弹窗 radio 选中态与条件字段（如非 g 才显示训练限制）回填正确。
4. **拖拽实测**：用 `browser_drag({sourceRef,targetRef})`（参数名不是 startRef/endRef）；drop 后 confirm 文案核对，先取消一次并查网络面板**无 update/clear 请求**，再拖一次确定——网络面板见 `POST .../update`（载荷 status/trainingLimit 等）或 `/clear/{id}`，列计数即时更新。confirm 框 ref 偶发失效时用 DOM 点击 `.el-message-box__btns` 里文案为「确定」的按钮。
5. **真实写操作必须复原**：禁止 SQL；用 fetch/curl 携带完整原始字段（status/reason/trainingLimit/nextReviewDate）调同一 update 接口复原，再 curl status/list 核对分组计数与该记录字段。变更日志会多出测试条目（无删除日志 API，属可接受痕迹），汇报时说明。

主从双栏页额外逐项过（参照 medical 批次 3）：
1. KPI 与接口口径逐一 curl 核对：total 用服务端 total、分类计数、Set(id) 去重人数、**附件总数**——警惕 list 行子集合为 null 导致永远统计为 0（需并发 getById 汇总）；左表行内附件胶囊与 getById 条数一致。
2. 左表分页/翻页/省略号/删空页回退；筛选 watch 防抖只发 1 个 list 请求；重置只发 getList + loadStats 两个请求（filterGuard 生效），字段真正清空。
3. 点行：选中态高亮（inset brand 边）、右栏 banner tone 色（量 --pm-tone 与左边框 computed color）、附件卡类型图标 class、大小日期 meta、隐私锁；未选时空态。
4. 编辑弹窗：必须先 getById 再回填（附件 el-upload-list 出现既有文件、运动员/类型 el-select 显示选中文本、日期/机构/标题/remark 回填）；**回归时顺手验证附件回填是本批修掉的数据丢失缺陷**。新增弹窗全空 + rules 必填项数核对，均取消不落库。
5. 下载：网络面板见 `/dev-api/.../file/download/{id}` Fetch 且带 Authorization；物理文件缺失时弹后端 msg 错误 toast（200+JSON 识别），不下载错误体。删除附件只验 confirm 文案后取消，查无 DELETE 请求。
6. console 无页面 error（beacon 的 ORB 错误是验证工具噪音，忽略）。

通用编译教训（批次 3）：
- **GetDiagnostics 0 错误 ≠ Vite 编译通过**：模板标签错配（如 `<div>...</span>`）VS Code 诊断可能不报错但 vue compiler 报 "Invalid end tag" 整页白屏（路由动态 import 失败）。交付前必须 `curl "http://localhost:5173/src/views/<page>/index.vue?t=时间戳"`，返回 JS 即 200 通过；返回 Error HTML 时解析其中 `"loc":{"line":N,"column":M}` 精确定位。
- 沙箱里 `nohup ... &` 起的 beacon server 会随 Shell 命令结束被杀，要用 Shell 工具的 `run_in_background` 起 `python3 -m http.server`，日志读 job 输出文件。

## 可复用代码骨架

见 [references/skeletons.md](references/skeletons.md)：头像哈希、分页、多选、行菜单、筛选 watch、el-table 树表 deep 样式块。优先从标杆范例文件直接复制改名，骨架文件只作速查。
