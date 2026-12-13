# RPA 助手 M3 · 受控动作（第一批）实施计划

> 文档类别：实施方案
> 决策状态：已确认（范围三决策已于 2026-12-13 拍板，详细设计待评审）
> 实现状态：未开始
> 适用范围：ruoyi-ai 的 rpa 插件（仅 apms-ai 线装配）、ruoyi-ui 双构建（standard 走空桩）
> 依据：[rpa_assistant_plan.md](./rpa_assistant_plan.md) §1.5/§3.3/§5.5.6/§11、[edition_split_plan.md](./edition_split_plan.md) §3.6
> 替代关系：本文是 rpa_assistant_plan.md 中 M3 里程碑的第一批落地设计；M1 协议与前端执行器保持兼容，不替代原文档

---

## 一、目标与已确认决策

### 1.1 目标

在 M1「导航 + 高亮」能力之上，增加**受控动作**：助手可以替用户打开业务弹窗（可选切换页签、可选带入上下文标识），但**只打开、不提交**，任何写操作仍由用户在弹窗内手动完成。

### 1.2 已确认决策（2026-12-13，用户拍板）

| 决策项 | 结论 |
|---|---|
| 审计落点 | **方案 A**：新增独立轻量表 `apms_assistant_action_log`，与消息审计表 `apms_assistant_log` 解耦 |
| 首批场景 | ①花名册「新建运动员档案」弹窗；②dispatch 页切到「测试结果」页签后打开「批量导入」弹窗 |
| 预填边界 | 仅支持「打开空弹窗」与带入 `athleteId`；不做自然语言实体提取（那是 M4 的能力） |
| 模型路线（背景决策） | M4 先走公有云 API、后续切公有云机密推理 API；本批不接模型，但动作/预填结构按可演进为 function-calling 工具目录设计 |

### 1.3 明确不做（本批）

- 不自动提交、不自动保存、不自动点击弹窗内任何按钮；
- 不做 `requestExport` 导出动作（M3 第二批）；
- 不做 combo-dispatch 页签切换（同机制，后续按同一注册表扩展）；
- 不接大模型 / Agent，规则引擎与 SSE 主干不变；
- 不放开通用 `click/fill/submit/eval`，只开放语义化白名单动作；
- 不新增菜单与权限点，复用现有 `apms:athlete:add`、`apms:testResult:add`。

---

## 二、现状事实（已按当前分支源码核验）

### 2.1 场景①：花名册新建弹窗

- 页面 [athlete/index.vue](../../ruoyi-ui/src/views/apms/athlete/index.vue)，「新建运动员档案」按钮已有 `data-rpa="athlete-add"` 锚点（L33），权限 `apms:athlete:add`（L36）。
- 弹窗是**页内内联 `el-dialog`**（L284，已带 `append-to-body`），触发函数 `handleAdd()`（L741）= `reset()` + `open=true` + 设标题。
- **安全事实**：`submitForm()`（L759）依据 `form.value.athleteId` 是否存在区分新增/编辑分支；因此新建弹窗**绝不能带入 athleteId**，否则提交会误走 `updateAthlete`。本场景的注册处理器固定打开空弹窗，忽略 prefill。

### 2.2 场景②：dispatch 页签 + 批量导入弹窗

- 路由 `/testings/dispatch` 宿主为 [dispatch/index.vue](../../ruoyi-ui/src/views/apms/dispatch/index.vue)：三个页签 `indicator/task/result`（L50-54），`switchTab(key)`（L67）切页签并同步 URL `?tab=`；子页面**懒挂载**（`v-if="loaded.xxx"`），挂载后 `v-show` 保留状态。
- 「测试结果」子页面 [testResult/index.vue](../../ruoyi-ui/src/views/apms/testResult/index.vue)：批量导入按钮（L14）调用 `importDialogRef?.open()`，组件为 `ImportPreviewDialog`（L352），权限 `apms:testResult:add`（`hasImportPerm`，L400）。
- 因懒挂载，RPA 执行顺序必须是：导航 → 切页签（触发子页挂载）→ 等待处理器注册 → 打开弹窗。M1 的 5s `waitForAnchor` 超时范式可直接复用为「等待处理器注册」。

### 2.3 可复用的 M1 资产

- 后端：SSE 协议、权限快照 `AssistantPrincipal.hasPermission()`、`allowedPaths` 路由校验、限流、CAS 审计、插件双层门控均不变。
- 前端：[assistantActions.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantActions.js) 的路由校验序列、`actionSeq` 作废机制、失败静默降级策略；[AssistantMessage.vue](../../ruoyi-ui/src/ai/plugins/rpa/AssistantMessage.vue) 的动作 chip；store 的动作状态字段。
- 双构建接缝：主干只允许 `from '@ai'`（现有 4 个消费点：layout、mock/handlers、user.js、demo.js），standard 构建别名指向 [ai-stub/index.js](../../ruoyi-ui/src/ai-stub/index.js)，新导出必须在空桩逐键同形。

---

## 三、SSE 协议扩展（v1 增量，不破坏既有字段）

### 3.1 新增动作类型 `openDialog`

在 `action` 事件中下发，`AssistantAction` 新增字段（`@JsonInclude(NON_NULL)` 保证旧事件线格式不变）：

```json
{
  "type": "openDialog",
  "path": "/testings/dispatch",
  "label": "打开批量导入弹窗",
  "tabKey": "result",
  "dialogKey": "result-import-dialog",
  "prefill": { "athleteId": null },
  "requiresPerm": ["apms:testResult:add"],
  "confirm": true,
  "durationMs": 3000
}
```

| 字段 | 约束 |
|---|---|
| `type` | 本批新增 `openDialog`；`navigate/highlight` 语义不变 |
| `path` | 与 M1 相同，必须命中 Principal.allowedPaths，禁止外链 |
| `tabKey` | 可选；仅允许目标页白名单值（首批仅 `/testings/dispatch` 的 `indicator/task/result`） |
| `dialogKey` | 必填；语义键，只允许前端注册表中存在的键，后端不下发任何选择器 |
| `prefill` | 可选；**schema 封闭**，本批唯一合法字段 `athleteId`（Long）；后端 DTO 白名单，未知字段忽略 |
| `requiresPerm` | 前端执行前复核按钮权限，无权限则不打开，记 `no-perm` |
| `confirm` | 本批 `openDialog` 恒为 `true`，前端必须二次确认后才执行 |

### 3.2 首批语义键注册表（前后端共同事实源）

| dialogKey / tabKey | 所在页面 | 处理器行为 | 权限 |
|---|---|---|---|
| `athlete-add-dialog` | 花名册 | 调 `handleAdd()` 打开空白新建弹窗；**忽略 prefill** | `apms:athlete:add` |
| `result-import-dialog` | 测试结果（dispatch 子页） | 调 `importDialogRef.open()` 打开导入弹窗；本批忽略 prefill | `apms:testResult:add` |
| tab `result`（页 `/testings/dispatch`） | dispatch 宿主 | 调 `switchTab('result')` | 路由可见即可用 |

### 3.3 与 M4 的衔接

语义键即未来 function-calling 的工具名，prefill 即工具入参 schema。本批刻意保持：①键名稳定、语义化、页面唯一；②prefill 封闭 schema 而非自由 Map；③处理器只做「打开」，写权限永远留在用户手里。M4 接公有云 API 时在 Provider 前增加脱敏/最小化层，切换机密推理端点只改 env.conf 注入的端点与凭证，动作目录不动。

---

## 四、前端设计（本批工作量主体）

### 4.1 新增动作总线 actionRegistry.js

新建 `src/ai/plugins/rpa/actionRegistry.js`，**纯 Map 叶子模块**（不依赖 Vue，可直接 Node 桩测）：

```js
// API 形态（实现时以 JSDoc 固化）
registerRpaAction(key, handler)   // onMounted 注册；handler: (payload?) => void|Promise
unregisterRpaAction(key)          // onUnmounted 注销
hasRpaAction(key)                 // 同步判断
waitRpaAction(key, { timeoutMs, isCancelled })  // 等待懒挂载页面完成注册，5s 超时 resolve null
runRpaAction(key, payload)        // 未知键 reject 为普通结果对象，不抛未捕获异常
```

- 键冲突（多实例/重复注册）以最后注册生效并在 dev 控制台 warn；
- 页面卸载必须注销，避免抽屉/keep-alive 场景调用到失效实例。

### 4.2 经 @ai 接缝透出，standard 空桩同形

- [src/ai/index.js](../../ruoyi-ui/src/ai/index.js) re-export 上述 4 个函数；
- [src/ai-stub/index.js](../../ruoyi-ui/src/ai-stub/index.js) 增加同形空实现：register/unregister 为 no-op，`hasRpaAction` 恒 false，`waitRpaAction` 恒 resolve null，`runRpaAction` 返回失败结果；
- 业务页面一律 `import { registerRpaAction, unregisterRpaAction } from '@ai'`，standard 产物中零 AI 逻辑、构建自检（dist grep）继续通过。

### 4.3 三个页面的注册改动（每处约 10 行）

| 文件 | 注册内容 |
|---|---|
| [athlete/index.vue](../../ruoyi-ui/src/views/apms/athlete/index.vue) | onMounted 注册 `athlete-add-dialog` → `handleAdd`；onUnmounted 注销 |
| [dispatch/index.vue](../../ruoyi-ui/src/views/apms/dispatch/index.vue) | 注册 `dispatch-result-tab` → `() => switchTab('result')` |
| [testResult/index.vue](../../ruoyi-ui/src/views/apms/testResult/index.vue) | 注册 `result-import-dialog` → `() => importDialogRef.value?.open()`；随懒挂载自然延迟注册 |

### 4.4 执行器扩展（assistantActions.js）

保留 M1 `runAction` 全部分支与路由校验，新增 `runOpenDialog(action, ctx)`，序列：

1. 路由规范化 → allowedPaths 命中 → 排除 404 兜底（复用现有校验，不新写第二套）；
2. `router.push(path)`，`actionSeq` 作废校验同 M1；
3. 若带 `tabKey`：先校验页签白名单 → `waitRpaAction('dispatch-result-tab')` → 执行切页签；
4. `waitRpaAction(dialogKey, 5s)` 等待懒挂载完成；超时/作废返回 `{ ok:false, reason:'dialog-not-ready' }`，**静默不抛错**；
5. `requiresPerm` 复核（`checkPermi` 必须传数组），无权限返回 `no-perm`；
6. `runRpaAction(dialogKey, action.prefill || {})`，成功后面板收起（沿用 M1 导航后收起的体验）。

### 4.5 二次确认交互（禁止模态框套模态框）

- [AssistantMessage.vue](../../ruoyi-ui/src/ai/plugins/rpa/AssistantMessage.vue) 对 `confirm:true` 的动作渲染**面板内联确认条**：主按钮「确认执行」+ 次按钮「取消」，不使用 ElMessageBox；
- 消息动作状态机扩展：`awaiting-confirm`（初始）→ `running` → `opened` / `cancelled` / `failed` / `no-perm`；
- `navigate` 类只读动作仍单击即执行，不加确认；
- 状态随会话持久化（sessionStorage 既有机制），刷新后终态可见但不可重复执行（处理器可能已失效，重复点击重新走注册等待）。

### 4.6 动作反馈上报（demo 零网络不变）

- [assistantClient.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantClient.js) 新增 `postActionFeedback(payload)`：`isDemoMode()` 时直接 resolve 不发请求；真实模式走 axios `request()`（自动获得 baseURL/Bearer/错误处理）；
- store 在用户确认/取消且执行落定后调用一次，网络失败只吞错记日志，不影响界面；
- mock 第二道防线无需新增 handler（demo 在 client 层已短路，不产生 axios 调用）。

---

## 五、后端设计

### 5.1 协议对象扩展

- [AssistantAction.java](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/domain/assistant/AssistantAction.java) 新增 `dialogKey/tabKey/confirm/prefill`；新增静态嵌套类 `Prefill { Long athleteId; }`；
- 不改动 `navigate` 既有字段，SSE 事件名与帧格式不变。

### 5.2 规则引擎意图调整（PseudoAssistantProvider）

| 意图 | 有权限时的动作 | 无权限回退 |
|---|---|---|
| `ATHLETE_CREATE` | `openDialog`：path `/athletes/roster`、dialogKey `athlete-add-dialog`、confirm true | 退回 M1 纯 navigate（不 highlight，因按钮被 v-hasPermi 隐藏） |
| `IMPORT_RESULT` | `openDialog`：path `/testings/dispatch`、tabKey `result`、dialogKey `result-import-dialog`、confirm true | 退回 M1 纯 navigate，回答仍写明切换「测试结果」页签 |

- 权限判定继续用 `principal.hasPermission(...)`，路径判定继续用 `allowedPaths.contains(...)`；
- 回答文案补一句「确认后将为你打开弹窗，不会自动提交」；
- 其余意图与兜底逻辑零改动。

### 5.3 动作审计（方案 A）

新表 DDL（进 `patches/`，**补丁由用户本人执行**）：

```sql
CREATE TABLE IF NOT EXISTS apms_assistant_action_log (
  id           bigint       NOT NULL AUTO_INCREMENT COMMENT '主键',
  session_id   varchar(64)  NOT NULL COMMENT '会话ID',
  message_id   varchar(64)  NOT NULL COMMENT '关联助手消息ID（不建硬外键）',
  user_id      bigint       NOT NULL COMMENT '用户ID',
  user_name    varchar(64)  DEFAULT NULL COMMENT '用户名',
  action_type  varchar(32)  NOT NULL COMMENT '动作类型：openDialog',
  action_key   varchar(64)  NOT NULL COMMENT '语义键：dialogKey/tabKey',
  action_json  json         DEFAULT NULL COMMENT '动作完整快照',
  result       varchar(20)  NOT NULL COMMENT 'confirmed/cancelled/failed',
  error_msg    varchar(500) DEFAULT NULL COMMENT '失败原因',
  create_time  datetime     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  PRIMARY KEY (id),
  KEY idx_action_message (message_id),
  KEY idx_action_user_time (user_id, create_time),
  CONSTRAINT chk_action_result CHECK (result IN ('confirmed','cancelled','failed'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='RPA助手受控动作审计日志';
```

- 新增 `ApmsAssistantActionLog` 域对象 + `ApmsAssistantActionLogMapper`（放 `.persistence` 包，遵守 edition 拆分的 MapperScan 约定）+ `mapper/rpa/ApmsAssistantActionLogMapper.xml`；
- 新增端点 `POST /apms/ai/rpa/action-feedback`，普通 JSON 接口（非 SSE），同一 `@RequireAiPlugin("rpa")` 门控；
- 请求 DTO `AssistantActionFeedback`：messageId（≤64）、sessionId（UUID v4）、actionType、actionKey、result（枚举三值）、errorMsg（≤500），复用 `AiRequestException` 做 4xx 前置校验；
- 身份在请求线程直接取 `SecurityUtils.getLoginUser()` 落库，不涉及异步 ThreadLocal 问题；
- 反馈接口单独限流：Redis key `assistant:feedback:user:{userId}`，60 次/60s，复用 `AssistantRateLimiter`，避免反馈端点被刷库。

### 5.4 不做的后端改动

- SSE 编排、心跳、CAS 终态、`apms_assistant_log` 结构均不动；
- 不新增权限点、不新增菜单；
- provider 字段仍为 `pseudo`，meta.version 保持 `v1`（纯增量协议，无破坏）。

---

## 六、演示模式与测试

### 6.1 Demo 同源

- [assistantDemo.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantDemo.js) 的 `actionFor()` 同步产出两个新动作（与后端同构），demo 下确认/取消全本地闭环，反馈上报短路为零网络；
- demo 能力表路径与建议问题不变。

### 6.2 Node 桩测（.trae/demo-tests/assistant.mjs 扩展）

新增断言：
1. 两个意图在 demo 下下发 `openDialog` 且 dialogKey/tabKey/confirm/requiresPerm 正确；
2. 无网络断言保持（fetch 调用次数 0）；
3. actionRegistry 纯函数行为：注册/重复注册/注销/未知键/等待超时/执行 payload 透传；
4. prefill 封闭性：只接受 athleteId；
5. 旧意图（PHV/RTP/报告等）仍下发 navigate，防止回归。

### 6.3 验证门禁（不使用无头浏览器）

- `node .trae/demo-tests/assistant.mjs` 全绿；
- `npm run build:ai` 与 `npm run build:standard` 均成功；standard dist 自检 `apms/ai/rpa` 零命中、edition.txt 正确；
- GetDiagnostics 0 错误；后端 `mvn clean package`（或按 dev 热重启流程 install）编译通过；
- 页面视觉与真机交互由用户在浏览器自行验收（含 H5 底部面板内联确认条、弹窗 append-to-body 层级）。

---

## 七、文件变更清单

**后端（ruoyi-ai，9 项）**

1. `domain/assistant/AssistantAction.java`：新增 4 字段 + `Prefill` 嵌套类
2. `service/PseudoAssistantProvider.java`：两意图动作构建与无权限回退
3. `domain/assistant/AssistantActionFeedback.java`：反馈请求 DTO（新）
4. `domain/ApmsAssistantActionLog.java`：动作审计域对象（新）
5. `persistence/ApmsAssistantActionLogMapper.java` + `resources/mapper/rpa/ApmsAssistantActionLogMapper.xml`（新）
6. `web/RpaAssistantController.java`：新增 `/action-feedback` 端点
7. `service/IAssistantService.java` + `impl/AssistantServiceImpl.java`：反馈 DTO 校验
8. `ratelimit/AssistantRateLimiter.java`：复用，反馈独立 key（如需小改则加常量）
9. `patches/patch-1.0-<时间戳>.sql`：新表 DDL（幂等，用户执行）

**前端（11 项）**

1. `src/ai/plugins/rpa/actionRegistry.js`（新）
2. `src/ai/index.js`、`src/ai-stub/index.js`：透出注册 API，空桩同形
3. `assistantActions.js`：`runOpenDialog` 序列与页签白名单
4. `assistantStore.js`：确认状态机与反馈上报
5. `AssistantMessage.vue`：内联确认条
6. `assistantClient.js`：`postActionFeedback`（demo 短路）
7. `assistantDemo.js`：新动作同构
8. `views/apms/athlete/index.vue`、`views/apms/dispatch/index.vue`、`views/apms/testResult/index.vue`：注册/注销
9. `.trae/demo-tests/assistant.mjs`：新增用例
10. `.trae/INDEX.md`：登记本文档入口

---

## 八、风险与对策

| 风险 | 对策 |
|---|---|
| 懒挂载子页未注册导致找不到处理器 | `waitRpaAction` 5s 等待 + actionSeq 作废，超时静默降级，与 M1 锚点策略一致 |
| standard 构建误打包 AI 代码 | 业务页只走 `@ai` 别名；空桩同形；build:standard 后 dist grep 自检 |
| 组件重复实例/失效处理器 | onMounted 注册、onUnmounted 注销；键冲突 dev warn；执行前重新等待注册 |
| 新建弹窗误入 athleteId 变成编辑 | `athlete-add-dialog` 处理器固定调 `handleAdd()`（内含 reset），代码注释写明禁止透传 athleteId |
| 无权限用户收到打开动作 | 后端 hasPermission  gated + 前端 checkPermi 双复核；无权限回退纯导航 |
| 反馈端点刷库 | 独立 Redis 限流 60 次/60s；登录态 + 插件门控；入库失败不影响主流程 |
| 二次确认做成双层弹窗 | 强制面板内联确认条，禁止 ElMessageBox/新 dialog |
| 演示模式发真实请求 | feedback 与 chat/capabilities 同规则，isDemoMode 前置短路；桩测断言零网络 |
| 弹窗层级被助手面板遮挡 | 成功执行即收起面板；两个目标弹窗均 append-to-body（实施时核验 ImportPreviewDialog） |
| M4 协议返工 | 语义键 + 封闭 prefill schema 即工具目录，模型层只替换 Provider，动作目录与执行器不动 |

---

## 九、后续批次（不在本次范围）

- 第二批：`requestExport` 受控导出、combo-dispatch 页签切换、消费 `prefill.athleteId` 的运动员上下文弹窗（如运动员维度成绩录入）；
- M2：只读数据问答（注意 `@DataScope` 必须在请求线程预取）；
- M4：`AgentAssistantProvider` 接公有云 LLM（function-calling 工具目录直接复用本文语义键），后续切机密推理 API。
