# APMS 花名册风格 · 业务页面类型细则

> 从 `SKILL.md` 拆出的按需参考。改造某类页面时读取对应章节，**保留完整原规则**；日常调用先读 [SKILL.md](../SKILL.md) 的统一红线、验证和入口示例。

## 记录详情页（athlete 模式）

以 `src/views/apms/athlete/detail.vue` 为标杆。壳层 class 全在 roster-kit.scss「详情壳层」段（`.rk-detail-page/.rk-crumb/.rk-profile(-avatar/-name/-meta)/.rk-mini-stat(s)/.rk-banner/.rk-tabs/.rk-tab(-panel)/.rk-toolbar/.rk-card/-head/-body/.rk-desc-grid/.rk-rtp-panel`）。

- 顺序：`.rk-crumb`（← 列表名 / 记录名，点击回列表）→ `.rk-profile`（72px 头像 + 姓名行：状态徽章/soft-chip + meta 两行 + 右侧 `.rk-mini-stats` 关键指标 + 返回/主操作钮）→ `.rk-banner`（仅 y/r 等预警态渲染）→ `.rk-tabs`（原生按钮 + `v-show` 面板，不要用 el-tabs）→ 各面板内 `.rk-toolbar` + `rk-table`/`rk-card`。
- 头像取色与所属列表页同口径（运动员按年龄组 `GROUP_COLORS`，不要用列表的哈希色）。空值统一显示「—」。
- 多面板数据 `Promise.all` 一次 loadAll；主键以实际 API 为准（运动员是 `athleteId` 不是 id，`Number(route.params.athleteId)`）。
- 详情正确路由以 router/index.js 为准（运动员是 `/apms/athlete/detail/:athleteId`，`/apms/athlete/:id` 会 404）。
- 所有 el-dialog / $modal.confirm / el-dropdown / v-hasPermi 原样保留，只换外壳；新增弹窗打开时若有「带入最新一条值」逻辑必须保留。
- 页面滚动容器是 `.app-main`，验证滚顶/滚底时操作它，`window.scrollTo` 无效；侧栏折叠钮是 SVG，`el.click()` 不存在，用 `dispatchEvent(new MouseEvent('click',{bubbles:true}))`。
- **useDict 字典项字段是 `{label,value,elTagType,elTagClass}`**，没有 `type/listClass` 字段；取色用 `elTagType`。
- 浏览器内 fetch API 时 token 取 **cookie** `document.cookie.match(/Admin-Token=([^;]+)/)`（localStorage 没有），header `Authorization: Bearer <token>`。

## 数据看板页（dashboard 模式）

以 `src/views/apms/dashboard/index.vue` 为标杆。壳层 class 全在 roster-kit.scss「看板壳层（dashboard）」段，**先读该段确认 class 名再写**：`.rk-dash-page`（全幅 canvas 底，margin:-20px + 32/40px padding）→ `.rk-kpi-grid`（6 卡响应式 2/3/6 列）+ `.rk-kpi-card`（顶部 `.rk-kpi-accent` 3px 色条 + `-label/-value/-unit/-chip`）→ `.rk-chips-bar`（队伍分布白条）→ `.rk-chart-grid`（7fr/5fr，<1280px 单列）→ `.rk-chart-card/-head/-title/-sub/-actions/-body/-box(320px 高)/-empty/-foot` → `.rk-progress` + `.rk-progress-bar(tone-ok/warn/risk/gray)`。

- **原页 API 与 4 个图一个不换**：只重写外壳与 option 主题；汇总表 el-table→`rk-table`、el-progress→`rk-progress`、状态→`rk-status-badge`；日期空值「−」；百分比 clamp 0-100（原数据可能 selected>athlete，如 12/5）。
- **ECharts 主题对齐 demo**（chartConsts.ts/theme.ts），页面顶部固定常量直接抄：`C`（brand `#2563EB`/ok `#16A34A`/warn `#D97706`/risk `#DC2626`/violet `#8B5CF6`/cyan/indigo/slate）、`AXIS_LABEL={fontSize:11,color:'#94A3B8'}`、`SPLIT_LINE={lineStyle:{color:'#EEF2F7'}}`、`DARK_TOOLTIP`（`#0F172A` 圆角 10）、`LEGEND_TEXT`；轴 axisLine/axisTick 隐藏、柱圆角、正值/负值用 `echarts.graphic.LinearGradient` 分流配色。
- 雷达 splitNumber 用 5、min/max 按原业务（-2/3）保留；柱状计数轴 `minInterval:1`（消除 alignTicks/小数刻度警告）；只有 3 维度时雷达是三角形，属数据正常。
- 散点图点簇密集时：grid right 留 60px 防轴名/标签裁切，加 `labelLayout:{hideOverlap:true}`，细节靠深色 tooltip 承载。
- **resize 必须用 ResizeObserver 观察每个 chart-box，不要只监听 window resize**——侧栏折叠只改容器不触发 window resize，只听 window 会导致折叠后 canvas 不跟随（本批次实测 bug）。一个 observer observe 全部 box，回调直接 `chart.resize()`（observer 已按帧合批，无需再 rAF 节流）；`onBeforeUnmount` 里 disconnect + 每个 chart.dispose()。
- el-select 保留（如雷达切运动员），外层局部类 + `:deep()` 收敛成 30px/9px 小尺寸，不要为此引第三方控件。

## KPI 业务列表页（phv / bodyMeasure 模式）

业务台账类页面（记录数不大、接口全量返回）：在普通列表外壳之上加一条 4 卡 KPI 带，无分页、纯前端本地过滤。以 `src/views/apms/phv/index.vue`、`src/views/apms/bodyMeasure/index.vue` 为标杆。

- 壳层：`app-container > .rk-dash-page.rk-page.pm-page`（与看板同 canvas 满铺口径）→ `rk-header`（标题 + `N 条记录 · N 名队员 · 一句业务注脚` 副标题 + 右侧主操作按钮，`v-hasPermi` 原样挂在按钮上）→ `.rk-kpi-grid.is-4`（4 卡，≥1100px 四列，修饰已在 roster-kit.scss）→ `rk-filter` → `rk-table-card` 内原生 `rk-table`（**无 rk-pager**）。
- **全量加载 + computed 本地过滤**：原页若就是 `list({}).then(res => rawData = res.data)` 全量口径，保持不变，不要改成分页请求；KPI summary 也是前端 `buildSummary(rawData)` 实时算（总数/去重队员数/均值/偏移分级），不新增后端接口。空值「—」。
- KPI 卡的 `chip` 放业务注脚（如「Mirwald v2014.1」「按 DataScope 隔离」）或派生分级（早熟/晚熟倾向 tone-red/green/warn）；accent 随分级变色时在 computed 里按阈值返回色值。
- 筛选：文本原生 `input.rk-input` 即时 computed 过滤（非 watch 300ms 防抖——本地数组不需要）；重置就一个 `resetFilter` 清空 filters 对象字段。
- **部门树 → 原生 select**：原页用 el-tree-select 或需要按队伍过滤时，递归拍平成 `{deptId,deptName,depth}` 数组，option 文案用**全角空格 `'\u3000'.repeat(depth)` 缩进**（`&nbsp;` 在 option 文本里不可靠）；注意行数据里只有队伍名字符串（`athleteTeam`），过滤时 `flatDepts.find(deptId).deptName === row.athleteTeam` 按名字匹配，不是按 id。首项 `<option :value="null">全部队伍</option>`。
- **业务弹窗 100% 原样**：PHV 式双模式计算弹窗（radio 切 fromMeasure/direct）的运动员联动加载（真实状态名以源码为准，如 `currentAthleteMeasures`）、选择记录回填（fillFromMeasure）、decimalAge/父母身高自动带入、两种提交（`calculate` 用 params、`calculateDirect` 用 data 且补 gender）、结果 alert 预览，全部照抄只换外壳 class；upsert 弹窗的 `editForm` 字段、rules、按钮文案（如「保存」非「确定」）保持原样。
- 表格派生列（腿长=身高−坐高、BMI）保留原计算口径；来源/枚举用 tone-gray 等徽章映射表（SOURCE_META 之）；人列仍用 rk-person + 哈希头像。
- 死代码可删（如无引用的 handleRowClick），拿不准则保留。

## 状态看板页（rtp 模式）

业务状态从表格升级为「按状态分列 + 卡片拖拽流转」。以 `src/views/apms/rtp/index.vue` 为标杆，壳层 class 在 roster-kit.scss「看板」段：`.rk-kanban-grid`（4 列；≤1279px 2 列、≤760px 1 列）→ `.rk-kanban-col.tone-red/amber/green/gray`（列头 `.rk-kanban-head`：dot/title/count 胶囊/hint；体 `.rk-kanban-body`）→ `.rk-kanban-card`（inset 3px 左色边，hover -1px，`-top/-name/-sub/-reason/-limit/-foot`）→ `.rk-kanban-empty`。色调走 CSS 变量 `--rk-tone`，列计数胶囊与列头淡底由 color-mix 生成，不要手写每列颜色。

- 壳层：`app-container > .rk-dash-page.rk-page.xx-page` → rk-header（副标题给操作提示，如「全队 N 人 · 已评估 N 人 · 点击卡片…拖拽更新」）→ `.rk-kpi-grid.is-4`（各状态人数 + 未评估兜底列）→ rk-filter → `.rk-kanban-grid`（列宽由栅格自带，不接 --rk-split-* 变量；那是 split-grid 专用）。
- **全量本地口径**：`Promise.all` 拉状态全量 + 人员全量（pageSize 500）+ 部门树，左连接成 summary（无状态记录归「未评估」列，`r.status||'na'`）；筛选是 computed 即时过滤，不分页不防抖。
- **COLUMNS 常量数组**（key/title/tone/hint）驱动列渲染，`columnList(key)` 分组；禁止写死四套列模板。
- **HTML5 拖拽**（不要引 vuedraggable）：`:draggable="canEdit"`，`canEdit = checkPermi([...])`（从 `@/utils/permission` 导入，与 v-hasPermi 同权限点）；dragstart 存 dragId + `e.dataTransfer.setData`；dragover `preventDefault` + dragOverKey；dragleave 用 `relatedTarget && col.contains(relatedTarget)` 判定防子元素闪烁；drop：同列跳过 → **必须先 `$modal.confirm` 再落库**，取消则什么都不做（不落库不回滚）。
- 拖拽落库载荷与原页快捷操作同口径（如非 g 状态补默认 trainingLimit、清状态走独立 clear 接口）；成功后 msgSuccess + 全量重载；抽屉若正开着同一人则同步刷新其时间线。
- **详情放 el-drawer**（右侧 size 460px，`:with-header="false"` 自绘头部含 Close 图标）：`currentId` ref + `currentAthlete` computed 从全量列表查（loadAll 后自动不陈旧，不要把行对象快照塞抽屉）；内含状态面板（rk-rtp-panel，tone 跟状态，图标 CircleCheck/Warning/CircleClose/QuestionFilled 显式导入）、快捷操作按钮组（当前状态对应的那个按钮隐藏，v-hasPermi 原样）、el-timeline（deep 收敛 node/wrapper/timestamp，from→to 徽章）、危险操作（清除状态）放抽屉底部。
- 原编辑 el-dialog（radio + 条件字段：如非 g 才显示训练限制）、`$prompt` 快捷标记等交互全部保留，看板只是新增入口不替换原接口。
- scoped deep 收敛：el-drawer body padding 0、el-timeline 配色/尺寸；不要全局改。

## 主从双栏页（medical 模式）

左列表 + 右详情同屏联动的台账页。以 `src/views/apms/medical/index.vue` 为标杆，壳层 class 在 roster-kit.scss「主从双栏」段：`.rk-split-grid`（`grid-template-columns: minmax(0,var(--rk-split-l,1fr)) minmax(0,var(--rk-split-r,1fr))`，gap 16px，≤1279px 单列；页面上写 `style="--rk-split-l:11fr;--rk-split-r:13fr"`）。左 `rk-table-card`（rk-table + 服务端分页 rk-pager），右 `rk-card`（选中 banner + 分段详情 + 空态）。

- 壳层同 KPI 业务列表页（header → is-4 KPI → filter → split-grid）。**列表分页时 KPI 要单独发一次只读全量请求**（pageSize 500）前端统计，不新增后端接口；KPI 口径必须与接口逐一核对（总数用 total 而非 rows.length、去重 Set(id)、chip 派生人均值）。
- **服务端分页 vs 本地全量的取舍**：接口本身分页、总数可能 >10 时保留服务端分页（PAGE_SIZE=10 + rk-pager + 删空页回退），筛选用 watch 300ms 防抖；resetQuery 显式清字段 + **filterGuard 标志 + nextTick 防止 watcher 与手动 getList 双重请求**（重置只应产生 getList + loadStats 两个请求）。
- 行点击 `handleRowClick`：先置 `current=row` 立即响应，再异步 getById 拉完整详情覆盖（带「仍选中同一条才覆盖」判定防快速切换闪烁）；选中行 `.is-selected`（brand-50 底 + inset 3px brand 边）。
- 右卡 banner 用前端枚举 META 表驱动（如 TYPE_META：key → color/bg/label，非 useDict 时写死在页面），tone 经 style 传 CSS 变量 `--pm-tone/--pm-bg`；附件卡 `md-file-card`：类型图标 42px（pdf/img/doc/xls/file 五色）、文件名、大小日期 meta、下载/删除文字链；隐私标记 Lock + 「仅授权用户可下载」。
- **list 接口常常不回传子集合**（本项目 medical list 行 `files:null`，只有 getById 带 files）。两个致命点必须查：① 行内附件计数胶囊/KPI 附件统计不能用 `row.files`——loadStats 全量后对每条记录并发 getById 汇总（低频小表可接受，加 seq 防竞态）；② **编辑弹窗回填必须先 getById**，否则提交空数组配合后端「删旧增新」update 会静默清空全部附件（原页遗留数据丢失缺陷）。
- **私有下载端点的正确打开方式**：`window.open(相对路径)` 在 dev 下既缺 `/dev-api` 前缀（只有 /dev-api 走 vite proxy）又无法携带 Bearer，必失败。改为 `fetch(import.meta.env.VITE_APP_BASE_API + url, {headers:{Authorization:'Bearer '+getToken()}})` → blob → 临时 `<a download>` 触发；**若依业务错误是 HTTP 200 + JSON `{code:500,msg}`（如物理文件未落盘），必须检查 `content-type` 是否 application/json，是则 parse 出 msg 弹 msgError，不能把 JSON 错误体当文件下载**。
- 新增/编辑 el-dialog、el-upload（drag + action `/dev-api/common/upload` + Bearer headers + beforeUpload 大小限制 + success/remove 映射）、rules、提交体结构（`{record, files}`，form.id 决定 POST/PUT）全部原样；保存/删附件后 getList + loadStats 双刷。

## 测试业务页（testing 模式：testResult / testTask / comboScore）

medical 主从壳层在测试域的三种变体，标杆三页见上。共性要点：

- **主从 + KPI**：testResult（11/13）、testTask（10/14）均为 header → is-4 KPI → filter → rk-split-grid，左 rk-table-card 服务端分页（PAGE_SIZE 10 + filterGuard/防抖范式同 medical），右 rk-card（banner + 分段 + 空态）。写操作（选为最佳/改状态/登记/删除项）成功后 **getList + loadStats + loadDetail 三刷**，回归实测写路径后必须用 API 核对复原。
- **右详情私有件留在页面 scoped，不进 kit**：testResult 的尝试历史用 rk-table 子表（选中 ★n 绿胶囊 / 备选 #n 灰胶囊、状态 rk-status-badge、「选为最佳」rk-link + selectingId 锁 + confirm）；测试值用页面网格卡（fieldKey+派生 tag/大 mono 值+unit/fieldName，派生卡灰）；REP 四级行（Excellent 绿/Good 橙/Normal 灰/Poor 红，25×repNo% 条）。
- **el-tabs → 原生 rk-tabs/rk-tab**：`activeTab` ref + 按钮 is-active，面板用 `v-show`（别 v-if，切回不丢滚动/状态）；tab 文案带计数小胶囊（页面私有 `.tt-tab-count`）。testTask 右卡顶部还有 5 格等宽摘要条（页面私有 grid，数字按状态着色）。
- **多选删除**：左表首列原生 `<input type="checkbox" class="rk-check">`（td 上 `@click.stop` 防触发行点击），ids 数组 + `multiple` 控制头部 rk-btn-danger disabled；删除成功后清空 ids。**el-progress 换 rk-progress**（`tone-ok` 100% / brand ≥50% / `tone-warn` 更低，百分比文字 mono 放条右侧）。
- **业务 el-dialog 一个都不换**：el-tree-select（目标队伍）、el-switch（必测）、el-input-number、multiple filterable select（批量登记）、el-radio-group、el-alert、弹窗内 el-table（计算预览）原样保留；`v-hasPermi`、rules、`$modal.confirm`、`$alert(dangerouslyUseHTMLString)` 口径不动。
- **全量数组接口的 phv 式页**：comboScore 的 list 返回 `res.data` 数组（非分页 rows），用 `rawList` + computed 做即时 keyword 过滤与三态列排序（'' → desc → asc，表头按钮 ↕/↑↓）；KPI/统计从 computed 派生（保留原页「筛选后统计」语义）。
- **大型只读报告弹窗整体保留**：comboScore 快照报告（880px，头部大分+grade 徽章、T-Score 20~80 映射条形、11 列 el-table 明细、notes、`@media print`）连样式一起搬，el-dialog teleport 到 body 后 scoped data-v 仍生效，`:deep(.component-skip td)` 照旧。
- **本批顺手修的三个历史缺陷（改造时发现原页 bug 要修并在汇报中说明）**：① testTask 把 `reactive({items,members})` 当 ref 用（`detail.value.items.length`/`detail.value.members.map`），导致「添加测试项」默认排序与「批量登记」预选直接抛错——改 `detail.xxx`；② comboScore 模板 `@click="window.print()"` 在 setup 中不可达——加 `printReport(){ window.print() }`；③ 数据语义：combo-model 的 `modelId` 是数字码（4）而非 slug，列表模型 chip 显示 `模型#${m.modelId} · ${normalizationMethod}`，title 放公式长名 `comboModelName`。

## 配置型主从页（config 模式：indicator / testModel / comboModel）

testing 主从壳层在「字典配置」域的三页变体。结构：rk-header（新增 + 批量删除 rk-btn-danger）→ is-4 KPI → 可选 rk-filter（无查询参数的页如 comboModel 直接省略，不要硬加）→ rk-split-grid 10/14。标杆三页见上。

- **KPI 必须 getById 汇总，别信列表行的子集合字段**：这三页 list 行里 `refs/fields/components` 要么是 null 要么不返回（combo-model list 行甚至带 `components: null` 的键，极易误判为有数据）。统一范式：全量 list（pageSize 500）→ `Promise.all(rows.map(x => getX(x.id).then(r=>r.data).catch(()=>null)))` 汇总引用范围数/评级档数/字段数/组成项数/权重平衡（`|Σw−1|≤0.001`），配 statsSeq 防竞态。
- **表头全选复选**：左表首列表头放 `<input type="checkbox" class="rk-check" :checked="allChecked" @change="toggleAll">`（allChecked = 当前页全选），行格 `td.col-check @click.stop`；切换状态/删除后清空 ids。工具栏删除按钮必须 `@click="handleDelete()"` **显式无参调用**——原页写 `@click="handleDelete"` 时 MouseEvent 会被当成 row（原代码 `row ? row.id : ids` 判真后传 undefined）。
- **状态 el-switch 稀疏 PUT 是高频原页坑（本批两页中招）**：APMS 多个 mapper 是**全字段内联 UPDATE（无 `<if>` 判空）**，`updateX({id,status})` 会把 name 等 NOT NULL 列置空直接 SQL 500——即原页开关从来没真正生效过。改造遇到 el-switch/快速状态更新时，先 curl PUT 稀疏体验证后端；失败就显式带齐**列表行全部持久化字段**（indicator 含 code/category/name/unit/dataType/evaluationDirection/collectionMethod/status/version）。
- **内联编辑取消必须有快照**：编辑入口把原始值存入 Map（id → 字段快照），取消 `Object.assign(row, snap)`；comboModel 原页取消直接 `editing=false`，el-input-number 改过的值不会还原（本批修复）。
- **实时校验联动**：indicator 评级区间前端预览（重叠/空洞/min≥max）用 el-alert 原样保留；错误行高亮比对评级名时**大小写不敏感**（数据是 `Normal/Good` 混合大小写，原代码 toUpperCase 后去匹配原文导致红行从未生效）：`issue.toUpperCase().includes('['+level.toUpperCase()+']')`。
- **右卡私有件留在页面 scoped**：indicator 参考范围卡（性别胶囊 M/F/通用色条 + ageGroup chip + 范围 mono + 版本 + rk-table 评级内联编辑 + 「一键三档模板」confirm 批量 addLevel）；testModel 规程卡（📋 + white-space:pre-wrap）+ 必填 ●红/○灰；comboModel 公式渐变卡 + 权重合计条（is-ok 绿/is-err 红随 Σw 实时变色）。评级/分类/方向/归一化全部用 `:deep(.rk-soft-chip.is-xxx)` 自定义色。
- **业务弹窗一个不换**：el-radio-group（方向/组合/状态/必填）、el-input-number（precision/min/max/step）、filterable el-select（comboModel 只列 isCombo==='1' 模型）、textarea、rules、`$modal.confirm/$alert` 口径全部原样；新增弹窗内的默认值计算（字段 sortOrder=max+1、组成项 weight 0.25）保留。
- **所有写操作后 getList + loadStats（+ loadDetail）按影响范围刷新**；评级保存失败读 `err.response.data.msg` 透传后端 IndicatorRefInvalidException 的具体冲突说明。

## 文档型主从页（report 模式：PDF/快照类报告）

config 主从壳层在「报告/产物」域的变体。结构：rk-header（生成主操作）→ is-4 KPI（总数 + 各类型计数，**list 行已带 contentSnapshot 等全字段，类型计数直接全量 list 即可，不用 getById 汇总**）→ 单字段类型筛选（原生 select + 300ms 防抖 + filterGuard）→ rk-split-grid 10/14。左表类型 rk-soft-chip + 主体双行（姓名行 + 性别·队伍副行）；右卡：类型渐变 banner（#id/类型 chip/主体/生成人时间/模板版本）→ 文件状态条（Document 图标 + 文件名 + PDF Ready/No File chip）→ 暗色 JSON 快照卡（`white-space:pre-wrap`，max-height 300 滚动）→ 下载条（无 filePath 给 rk-empty）。

- **私有文件下载端点三件套（medical 之后第二次踩，凡裸 window.open/裸 fetch 下载的原页都要查）**：① 路径必须拼 `import.meta.env.VITE_APP_BASE_API`（dev 下裸 `/apms/...` 不走 vite proxy）；② token 用 `getToken()`（@/utils/auth，Cookie 存储；原页读 `localStorage.getItem('Admin-Token')` 永远为空）；③ 若依业务错误是 **HTTP 200 + JSON `{code:500,msg}`**（如「PDF 文件不存在（可能被清理）」），必须按 `content-type: application/json` 识别后 msgError，不能把错误 JSON 存成 .pdf 交给用户。
- **el-radio 条件表单的两个原页经典坑**：① `genRules` 的 key 必须等于 form-item 的 **prop 名**（athleteId/taskId/deptId），原页写成类型名（INDIVIDUAL/…）导致条件必填从未生效；v-if 隐藏的 form-item 不参与 validate，不用手写动态规则。② submit 必须真的调 `formRef.validate()`（原页 rules 写了却从不校验直接提交）；**打开弹窗时重置表单**——原页各 id 无条件塞进 params，上一次生成的 taskId 会串进下一次单人报告请求。
- **el-tree-select 自动化断言**：EP 下渲染为 el-select，弹层 class 含 `.el-tree-select__popper`，节点是 `.el-select-dropdown__item`（**不是** `.el-tree-node__label`）；el-radio 选项点击用 `.querySelector('input').click()`。
- 写操作（生成/删除）后 getList + loadStats 双刷；真实生成回归验完必须用 DELETE API 清理新建报告并核对 total/id 列表复原。

- **禁用态按钮必须读运行时值，别被「渐变变显眼」误导成新回归**：testResult「CSV 批量导入」改成渐变主 CTA 后用户反馈点不了——根因是原页遗留：`proxy.$checkPermi?.('apms:testResult:add')` ① 本项目 main.js 从未挂载 `$checkPermi` 全局（只有 `$modal/$tab/download/resetForm…`，没有 `$checkPermi/$checkRole`）② `checkPermi`（@/utils/permission）形参要求**数组**（`value instanceof Array`），传字符串恒 false。结果 hasImportPerm 恒 undefined、按钮恒禁用，白底次按钮时不显眼，渐变后才被发现。修法同 rtp：`import { checkPermi } from '@/utils/permission'` + `checkPermi(['apms:xxx:add'])`。**setup 里的程序化权限判断一律 import checkPermi 传数组；模板里只用 v-hasPermi 指令**；排查禁用先读 `el.disabled`/`el.classList.contains('is-disabled')` 与 Vue setupState 实际值取证。

### 自动化回归备忘（长时浏览器会话）

- el-input-number 的 `<input type=number">` 用 browser_type 会报 `selectionEnd` 错误；改用 browser_evaluate 原生 setter：`setter.call(el,'4.55'); el.dispatchEvent(new Event('input',{bubbles:true})); dispatch change; el.blur()`。
- el-dialog 可能整体卡在 `dialog-fade-enter-from/enter-active`（animationend 不回调，按钮 pointer-events 间歇为 none、a11y 快照不暴露按钮）。先去**未改造页**（如 /system/user）复现以确认是浏览器会话降级而非代码问题；功能断言改用 browser_evaluate 读 DOM（弹窗 display:block、表单字段数、校验 `.el-form-item__error`），收尾用路由跳转清场。browser_take_screenshot 同样可能持续超时，不要被它阻塞交付。

