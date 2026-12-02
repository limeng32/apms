# APMS 演示模式 · 正式页面开发/重构后的同步维护指南

> 文档类别：现行维护规范。旧演示实施计划已整合至本文，原稿保留于 Git 历史。
> 适用范围：`ruoyi-ui`（Vue3 + Element Plus + Vite + Pinia）「一键体验」演示模式
> 代码校准：2026-12-02（main2@1e24ee4a；本次未做运行验收）

## 一句话结论

**只动 UI 随便改，动「接口契约」（URL/方法/参数/返回形状）就必须同步 handler。**

演示模式的设计原则是「真实系统外壳 + 同一份真实页面」：它没有复制任何业务页面，
路由 `apmsRouters` 指向的就是 `src/views/apms/` 下的真实 `.vue` 文件，请求拦截器只在
请求发出时把 axios adapter 换成本地 mock 引擎。因此 mock 本质上是一个跑在浏览器内存里的
"假后端"，维护它和"改后端时同步前端 api 文件"是同一种成本。

---

## 一、会自动更新的部分（无需改 mock）

以下改动演示环境立即生效：

- 页面模板、表单、表格列、弹窗、样式、交互逻辑（含 roster 花名册风格重构）
- 组件拆分、props/emit 调整、Pinia store 改动
- Element Plus 升级、字典标签渲染等
- 任何不涉及新接口/新参数/新响应字段的纯前端行为变更

---

## 二、需要手动同步的部分

| 改动类型 | 不改 mock 的后果 | 要改的地方 |
|---|---|---|
| 页面调了**新接口**（api 文件新增函数） | dev（strict）下请求 601「接口尚未实现」+ 控制台 `[DEMO MOCK MISS]`；生产（lenient）下 GET 静默空态、写操作 601 | `src/mock/handlers/` 对应模块加路由 |
| 视图里**直接 `request({...})`**（没走 api 文件，如 testTask 页内联调用） | 同上，但覆盖率脚本扫不到，容易漏 | 建议统一走 api 文件；否则只能靠 strict MISS 日志发现 |
| 接口**参数/响应结构变了**（字段改名、分页变 data 数组等） | 页面拿到的形状对不上，表现为空列/渲染异常 | 对应 handler 的筛选条件与返回形状 |
| 新增**字典** `useDict('xxx')` | 字典下拉为空 | `src/mock/fixtures/system.js` 的 `dictMap` |
| 页面依赖**新数据列/新关联表** | 字段空白（一般不崩），演示效果打折 | `src/mock/fixtures/business.js` 补样本行 |
| 新增/改名**菜单或页面** | 演示态看不到新页面（菜单清单是静态的） | `src/mock/fixtures/system.js` 的 `apmsRouters` |
| 新增**上传/下载**入口 | 演示态会真发请求到不存在的后端 | 视图处加 `isDemoMode()` 守卫（5 个共享上传组件已内置） |

---

## 三、每次重构后的三道闸

```bash
# 1. API 覆盖率：按当前 API 与 handler 比对，内联请求另查
node .trae/demo-tests/coverage.mjs

# 2. 桩测：执行当前脚本，数量随业务扩展变化
node .trae/demo-tests/run.mjs

# 3. 编译兜底
cd ruoyi-ui && npx vite build
```

**日常开发提示**：dev 环境默认 strict。开发时开一个标签页挂着演示模式，
任何漏同步的接口都会在浏览器控制台立刻报 `[DEMO MOCK MISS]`，不会悄悄坏掉。

---

## 四、同步 handler 的写法要点

### 4.1 注册与路由匹配规则

- handler 集中注册于 `src/mock/handlers/index.js`，每模块一个文件。
- 匹配顺序：先 `METHOD /精确路径` Map，再按 `:param` 段数模板匹配（注册顺序即优先级）。
- **具体字面路径与同段数 `:param` 冲突时**，字面路径是精确键，天然优先
  （如 `/rtp/status/list` 先于 `/rtp/status/:athleteId`）；
  不同段数（如 `/medical-record/file/:id` vs `/medical-record/:id`）天然不冲突。

### 4.2 handler 契约

```js
// ctx = { method, path, query, body, params, rawConfig }
route('get', '/apms/xxx/list', (ctx) => paginate(rows, ctx.query, [
  { key: 'name', mode: 'like', value: ctx.query.name },
  { key: 'status', value: ctx.query.status }
]))
```

- 列表筛选参数**只从 `ctx.query` 取**（handler 禁止读 `ctx.rawConfig.params`）；
  非 GET 的 `params`（如 POST `?taskId=`）由引擎 `flattenParams` 补拍进 query。
- 分页：`paginate(rows, query)` → `{code:200, rows, total}`；
  data 数组型列表：`listData(rows)` → `{code:200, data:[...]}`。
- 写操作返回 `ok('msg')` / `detail(row)`；失败返回 `{code:601, msg}`，
  **未匹配绝不静默成功**。
- 新行用 `nextId()`（负数 ID），`stampCreate/stampUpdate` 补审计字段；
- 所有数据读写一律 `getDb()`，不持有表引用；假增删改只作用于内存克隆体，刷新即还原。

### 4.3 常见响应形状（别踩坑）

| 接口类型 | 形状 |
|---|---|
| 分页列表（花名册/指标/任务/医疗/报告） | `{code, rows, total}` |
| 全量列表（体态/PHV/RTP 状态/组合分/子资源） | `{code, data:[...]}` |
| 详情 | `{code, data:{...}}`，主子表详情需手工组装子表（如 indicator.refs.levels） |
| 批量计算（组合分） | `{code, data:{totalAthletes, successCount, skipCount, items:[...]}}` |
| 框架 getInfo | fixture 必须自带 `code:200,msg`（真实接口无 code，但响应拦截器要判） |

---

## 五、身份隔离与故障安全（P0）

以下为旧实施计划的必须保留契约，不得因样式或架构整理破坏：

- **会话物理隔离**：正式身份存在 Admin-Token Cookie；演示身份仅存 sessionStorage 的 apms_demo_session 单键 JSON（mode=demo 与 demo-static- 前缀 token 原子同存）。演示不得读取、覆盖、删除正式 Cookie；内存业务数据刷新还原。
- **四态裁决**：readDemoSessionState() 必须区分 none / demo / broken / storage-error。demo 使用假 token；broken 和 storage-error 仍然 isDemoMode()=true，保持 adapter 与下载/上传守卫，getToken() 必须返回 undefined，不能回落任何真实 Cookie。正常 none 仅在非 Trial 锁定构建可以回落正式 Cookie。
- **双重门禁**：Trial 锁定构建的路由仅承认严格有效的 demo 会话；异常态只可去登录/阻断页。网络层的宽义 isDemoMode() 必须继续拦截 broken/storage-error 请求。不能将两个门禁混成一种判定。
- **真实请求禁止旁路**：普通 axios 请求通过 config.adapter=demoAdapter 转为本地响应；独立 axios、原生 fetch、上传、下载等旁路都要在发请求前单独守卫，保证演示态零真实业务请求。
- **漏配与口令**：出现 [DEMO MOCK MISS] 必须处理；strict 模式下请求返回业务码 601，lenient 可为未匹配 GET 返回空态，但写操作绝不能返回假成功。8888 是可配置的前端体验口令，绝非后端授权凭证。

## 六、Mock 请求结构约定

- GET 进入 adapter 前，request 拦截器可能已将 params 编到 URL 查询串并清空 config.params。统一由 mock/index.js 的 normalizeRequest 解析；handler 只用 ctx.path 匹配、ctx.query 读取筛选分页、ctx.body 读取写入内容。
- 路由按 method + 字面路径优先，再按 :id 模板匹配；handler 返回 RuoYi 业务 body，demoAdapter 再包装 AxiosResponse。
- 内存模拟数据统一通过 getDb() 取当前实例，新增用 nextId()，不在模块外缓存重置前的数组；不要将原计划写的菜单数量和测试用例数量作为永久合同。

## 七、Trial 与正式站的退出边界

- 正式站 / 和演示站 /trial/ 是分开的前端构建，Trial 固定包含演示 AI 能力。口令前置之后同标签跳转保持 sessionStorage 会话，锁定态在输口令前不能向真实后端发请求，尤其注意 loginTheme、ClickCaptcha、loginConfig 旁路。
- **Trial 退出只能通过 trial.js 的 exitToFormal() 返回同源正式站根路径 /**。旧的 /trial/index 或只跳 /trial/login 的设计均已废弃。Banner、Navbar、401 兜底需要统一出口。
- 退出仅清演示单键与 store，不得请求真实 /logout 或清主站 Cookie。非 Trial 的原地演示遵守其现有退出流程。独立构建细节见 [trial_demo_plan](./trial_demo_plan.md)。

## 八、演示模式架构速查

```
登录页「一键体验」→ DemoPassDialog（口令 8888）
  → enterDemo()：setDemoSession(demo token 仅存 sessionStorage) + resetDb() + 清 roles/permissions
  → request.js 拦截器末尾：isDemoMode() 时 config.adapter = demoAdapter（只此一行挂钩）
  → mock/index.js 引擎：normalizeRequest → mockDispatch → handlers → 内存 db
  → 复用真实业务页面渲染本地样本（菜单数量随当前业务变化）
```

关键文件：

- 会话四态：`src/utils/auth.js`（none/demo/broken/storage-error，fail-closed）
- 演示入口/退出：`src/utils/demo.js`
- mock 引擎：`src/mock/index.js`（strict：dev 或 `VITE_DEMO_MOCK_STRICT=true`）
- 数据表：`src/mock/fixtures/system.js`（框架）+ `business.js`（21 张业务表）
- 下载/上传守卫：`utils/request.js`、`plugins/download.js`、5 个共享上传组件
- 环境开关：`VITE_DEMO_ENABLED=false` 关闭入口；`VITE_DEMO_PASSCODE` 覆盖口令

---

## 九、人工验收清单（默认口令 8888）

1. 登录页点「一键体验演示环境 →」→ 输 8888 → 进看板，KPI 与四个图表有数据
2. 13 个菜单逐页点：花名册筛选、指标/模型/任务详情子表、测试结果选最佳、
   PHV 计算、RTP 改灯、组合分批量计算、报告生成均即时生效
3. F5 刷新 → 所有假数据还原蓝本；底部演示条「退出演示」→ Trial 中回正式站 /
4. 下载报告/医疗附件、上传附件 → 提示演示环境不支持
5. A 标签真实 super 登录、B 标签演示，两边互不干扰（demo token 只在 sessionStorage，绝不碰 Cookie）
6. broken/storage-error 异常态：adapter 仍拦截、无真实 Cookie 回落；检查阻断/自愈流程以及零真实请求
