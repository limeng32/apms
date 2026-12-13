# RPA 助手 M3 · 受控动作（第一批）实施计划

> 文档类别：实施方案
> 决策状态：已确认（范围三决策已于 2026-12-13 拍板，详细设计待评审）
> 实现状态：未开始
> 适用范围：ruoyi-ai 的 rpa 插件（仅 apms-ai 线装配）、ruoyi-ui 双构建（standard 走空桩）
> 依据：[rpa_assistant_plan.md](./rpa_assistant_plan.md) §1.5/§3.3/§5.5.6/§11、[edition_split_plan.md](./edition_split_plan.md) §3.6
> 替代关系：本文是 rpa_assistant_plan.md 中 M3 里程碑的第一批落地设计；M1 协议与前端执行器保持兼容，不替代原文档
>
> 评审修订（2026-12-13）：
> 1. 初稿 §4.5「刷新后不可重复执行」在现行 M1 代码上不成立——actionState/sessionId/messageId 均未持久化。修订见 §4.5 终态锁定与 §4.7 会话持久化加固（payload v2），对应缺陷事实与兼容规则以该两节为准。
> 2. 动作回执原设计缺少服务端关联校验，可被构造请求伪造。修订见 §5.3 八步校验链（消息归属/会话/动作交叉验证、服务端 action_json 为事实源、uk_message_id 幂等）与 §5.4 审计可信边界。
> 3. 前端状态机与数据库枚举语义不一致（confirmed 同时表达「点了确认」与「成功」）。修订为两个正交字段：`confirmed`（用户决策）+ `result` 四值终态（opened/cancelled/failed/no-perm），前后端枚举逐字一致，见 §4.5、§5.3.1。
> 4. 反馈限流原描述未给出独立 key 的实现方式，直接复用 `check()` 会与聊天共用计数。修订为 namespace 重载：旧方法签名与 chat key 字节级不变，反馈走 `assistant:feedback:user:{userId}`，见 §5.3.3。
> 5. prefill/athleteId 在首批没有任何消费者（两个弹窗均忽略），属于无消费者的预留字段。本批整体移除 prefill 协议字段、Prefill 嵌套类与注册表 payload 形参，动作零入参；预填能力推迟到第二批有真实上下文弹窗时再向后兼容引入，见 §1.2、§3.1、§9。

---

## 一、目标与已确认决策

### 1.1 目标

在 M1「导航 + 高亮」能力之上，增加**受控动作**：助手可以替用户打开业务弹窗（可选切换页签、可选带入上下文标识），但**只打开、不提交**，任何写操作仍由用户在弹窗内手动完成。

### 1.2 已确认决策（2026-12-13，用户拍板）

| 决策项 | 结论 |
|---|---|
| 审计落点 | **方案 A**：新增独立轻量表 `apms_assistant_action_log`，与消息审计表 `apms_assistant_log` 解耦 |
| 首批场景 | ①花名册「新建运动员档案」弹窗；②dispatch 页切到「测试结果」页签后打开「批量导入」弹窗 |
| 预填边界 | **本批只打开空弹窗，不引入任何 prefill 字段**；运动员上下文预填（athleteId）随第二批对应弹窗一并设计，避免无消费者的协议字段提前进入契约 |
| 模型路线（背景决策） | M4 先走公有云 API、后续切公有云机密推理 API；本批不接模型，但语义键按可演进为 function-calling 工具名设计 |

### 1.3 明确不做（本批）

- 不自动提交、不自动保存、不自动点击弹窗内任何按钮；
- 不做 `requestExport` 导出动作（M3 第二批）；
- 不做 combo-dispatch 页签切换（同机制，后续按同一注册表扩展）；
- 不接大模型 / Agent，规则引擎与 SSE 主干不变；
- 不放开通用 `click/fill/submit/eval`，只开放语义化白名单动作；
- 不新增任何 prefill/预填协议字段（本批动作无入参，打开的都是空弹窗）；
- 不新增菜单与权限点，复用现有 `apms:athlete:add`、`apms:testResult:add`。

---

## 二、现状事实（已按当前分支源码核验）

### 2.1 场景①：花名册新建弹窗

- 页面 [athlete/index.vue](../../ruoyi-ui/src/views/apms/athlete/index.vue)，「新建运动员档案」按钮已有 `data-rpa="athlete-add"` 锚点（L33），权限 `apms:athlete:add`（L36）。
- 弹窗是**页内内联 `el-dialog`**（L284，已带 `append-to-body`），触发函数 `handleAdd()`（L741）= `reset()` + `open=true` + 设标题。
- **安全事实**：`submitForm()`（L759）依据 `form.value.athleteId` 是否存在区分新增/编辑分支；因此新建弹窗处理器固定走 `handleAdd()`（内含 reset），本批不接收任何入参，从机制上杜绝把 athleteId 带进新增表单而误走 `updateAthlete`。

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
| `requiresPerm` | 前端执行前复核按钮权限，无权限则不打开，记 `no-perm` |
| `confirm` | 本批 `openDialog` 恒为 `true`，前端必须二次确认后才执行 |

> 本批动作**零入参**：不定义 prefill 或任何载荷字段。需要上下文预填的弹窗在第二批引入时，再以向后兼容的可选字段扩展本表与 DTO。

### 3.2 首批语义键注册表（前后端共同事实源）

| dialogKey / tabKey | 所在页面 | 处理器行为 | 权限 |
|---|---|---|---|
| `athlete-add-dialog` | 花名册 | 调 `handleAdd()` 打开空白新建弹窗（无入参） | `apms:athlete:add` |
| `result-import-dialog` | 测试结果（dispatch 子页） | 调 `importDialogRef.open()` 打开导入弹窗（无入参） | `apms:testResult:add` |
| tab `result`（页 `/testings/dispatch`） | dispatch 宿主 | 调 `switchTab('result')` | 路由可见即可用 |

### 3.3 与 M4 的衔接

本批刻意保持：①语义键稳定、页面唯一，未来可直接作为 function-calling 的工具名；②处理器只做「打开」，写权限永远留在用户手里；③动作零入参，待第二批出现真正需要上下文的弹窗时，再以可选字段向后兼容地引入工具入参 schema（不提前设计无消费者的字段）。M4 接公有云 API 时在 Provider 前增加脱敏/最小化层，切换机密推理端点只改 env.conf 注入的端点与凭证，动作目录不动。

---

## 四、前端设计（本批工作量主体）

### 4.1 新增动作总线 actionRegistry.js

新建 `src/ai/plugins/rpa/actionRegistry.js`，**纯 Map 叶子模块**（不依赖 Vue，可直接 Node 桩测）：

```js
// API 形态（实现时以 JSDoc 固化）
registerRpaAction(key, handler)   // onMounted 注册；handler: () => void|Promise（本批零入参）
unregisterRpaAction(key)          // onUnmounted 注销
hasRpaAction(key)                 // 同步判断
waitRpaAction(key, { timeoutMs, isCancelled })  // 等待懒挂载页面完成注册，5s 超时 resolve null
runRpaAction(key)                 // 未知键返回普通失败结果对象，不抛未捕获异常
```

- 键冲突（多实例/重复注册）以最后注册生效并在 dev 控制台 warn；
- 页面卸载必须注销，避免抽屉/keep-alive 场景调用到失效实例；
- handler 本批统一无参；第二批需要上下文时再以向后兼容方式给 `register/run` 增加可选 payload，本批不预留。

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
6. `runRpaAction(dialogKey)`（无参），成功后面板收起（沿用 M1 导航后收起的体验）。

### 4.5 二次确认交互与终态锁定（禁止模态框套模态框）

- [AssistantMessage.vue](../../ruoyi-ui/src/ai/plugins/rpa/AssistantMessage.vue) 对 `confirm:true` 的动作渲染**面板内联确认条**：主按钮「确认执行」+ 次按钮「取消」，不使用 ElMessageBox；
- 消息动作状态机：
  - 受控动作（`openDialog`）：`awaiting-confirm`（收到 action 事件的初始态）→ `running` → 终态 `opened` / `cancelled` / `failed` / `no-perm`；
  - 只读动作（M1 `navigate`）：空态（单击即执行）→ `running` → 终态 `navigated` / `highlighted` / `failed`；
- **两个正交维度，禁止混用一个字段表达（评审修订 3）**：
  - 用户决策 `confirmed`：`true`=点击「确认执行」，`false`=点击「取消」；
  - 执行结果 `result`（即 actionState 终态）：`opened`=确认且弹窗成功打开；`cancelled`=用户取消、未执行；`no-perm`=确认后权限复核失败、未打开；`failed`=确认后执行失败（处理器未就绪/运行异常）；
  - 合法组合只有四种：`false+cancelled`、`true+opened`、`true+no-perm`、`true+failed`。「点了确认」不等于「打开成功」，因此不存在 `confirmed` 这种结果态——确认只是决策，成功与否由 result 表达；
  - 前端 actionState 终态字符串与数据库 result 枚举**逐字一致**（`no-perm` 保持 kebab-case），前后端之间不做翻译映射，Java 侧以枚举 code 常量承载；
- **终态锁定（修订点，修正初稿的失效断言）**：除空态、`awaiting-confirm`、`running` 外全部为终态。终态动作按钮一律 `disabled` 并展示状态文案（已打开/已取消/无权限·未执行/执行失败/已定位/已打开），**同一会话内与刷新恢复后都不可再次执行**；store 的 `confirmAction/executeAction/cancelAction` 入口先做终态守卫再执行，UI 禁用只是第一道防线；
- 这同时收紧 M1 既有行为：导航/高亮动作首次执行落终态后不再允许重复点击（原实现同会话内可重复触发），避免无审计约束的重复动作；
- `navigate` 类只读动作仍单击即执行，不加确认条，也不产生动作回执（无确认环节）。

### 4.6 动作反馈上报（demo 零网络不变）

- [assistantClient.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantClient.js) 新增 `postActionFeedback(payload)`：`isDemoMode()` 时直接 resolve 不发请求；真实模式走 axios `request()`（自动获得 baseURL/Bearer/错误处理）；
- store 在用户确认/取消且执行落定后调用一次，网络失败只吞错记日志，不影响界面；
- 反馈 payload 与前端终态 1:1：`{ messageId, sessionId, actionType, actionKey, confirmed, result, errorMsg }`，其中 `confirmed` 为布尔、`result` 取 §4.5 四值之一（取消路径 `confirmed:false, result:'cancelled'`；确认路径 `confirmed:true` + opened/no-perm/failed）；
- 上报 payload 中的 `sessionId/messageId` 必须取自消息所属会话（见 §4.7 持久化加固）：**恢复后的历史动作携带它原来的 sessionId 与 SSE messageId**，不允许使用刷新后新生成的会话 ID；历史消息缺少 messageId（旧版本残留数据）时跳过反馈上报，不发关联不明的审计行；
- payload 中的 `actionType/actionKey` 仅用于服务端交叉校验，**不作为落库事实源**——服务端以 `apms_assistant_log.action_json` 为准（校验链见 §5.3.2）；
- mock 第二道防线无需新增 handler（demo 在 client 层已短路，不产生 axios 调用）。

### 4.7 会话持久化加固（修复 M1 既有缺陷，本批前置必做）

**缺陷事实（已核验当前代码）**：

- [assistantSession.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantSession.js) 的 `saveAssistantSession()` 只存 `action` 不存 `actionState`，payload 中也没有 `sessionId`；
- [assistantStore.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantStore.js) 的 `initialize()` 把恢复消息的 `actionState` 一律重置为空字符串，且 store 的 `sessionId` 在刷新后永远是新 uuid；
- [AssistantMessage.vue](../../ruoyi-ui/src/ai/plugins/rpa/AssistantMessage.vue) 的 `showAction` 不检查终态；
- 另发现 SSE meta 下发的 `messageId` 只存在内存，从未持久化，而 §5.3 动作审计以 messageId 关联消息。

**修订设计（payload v2，向后兼容）**：

```js
// sessionStorage 结构
{
  owner: { mode, userId },
  sessionId: 'uuid',        // 新增：会话级，恢复时原样还原
  updatedAt: 1790000000000,
  messages: [{
    id, role, text, intent,
    action,
    actionState,            // 新增：终态随消息持久化
    messageId,              // 新增：SSE meta 的消息 ID，动作反馈关联用
    error, createdAt
  }]
}
```

落地规则：

1. `saveAssistantSession(userId, sessionId, messages)` 签名增加 sessionId（全仓仅 store.persist 一个调用方，同步修改）；消息映射增加 `actionState` 与 `messageId`；
2. `loadAssistantSession(userId)` 返回形态由数组改为 `{ sessionId, messages }`（全仓仅 store.initialize 一个调用方）；owner 校验、30 条/32KB 上限、损坏丢弃策略不变；
3. 兼容旧数据：payload 无 `sessionId` 字段时返回 `sessionId: null`，store 按 UUID v4 校验失败则保留新生成的会话 ID；消息缺 `actionState` 回落空态、缺 `messageId` 回落空串（此类消息只展示、不参与动作反馈）；
4. `initialize()` 恢复时：还原 `sessionId`、逐条还原 `actionState` 与 `messageId`；终态消息直接渲染为禁用按钮，不经过任何重新执行路径；
5. 终态判定抽为纯函数 `isActionFinished(state)` 与常量集合，放在 [assistantActions.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantActions.js)（无 Vue 依赖，可 Node 桩测），store 与 AssistantMessage 共用同一判定，禁止各自维护状态字符串；
6. `resetSession()`/`clear()` 仍生成新 sessionId 并清空存储，登出/401/进出 Demo 的清理触发点不变。

---

## 五、后端设计

### 5.1 协议对象扩展

- [AssistantAction.java](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/domain/assistant/AssistantAction.java) 新增 `dialogKey/tabKey/confirm` 三个字段，**不新增 prefill 或嵌套载荷类**（本批动作零入参）；
- 不改动 `navigate` 既有字段，SSE 事件名与帧格式不变；第二批引入预填时再以可选字段向后兼容扩展。

### 5.2 规则引擎意图调整（PseudoAssistantProvider）

| 意图 | 有权限时的动作 | 无权限回退 |
|---|---|---|
| `ATHLETE_CREATE` | `openDialog`：path `/athletes/roster`、dialogKey `athlete-add-dialog`、confirm true | 退回 M1 纯 navigate（不 highlight，因按钮被 v-hasPermi 隐藏） |
| `IMPORT_RESULT` | `openDialog`：path `/testings/dispatch`、tabKey `result`、dialogKey `result-import-dialog`、confirm true | 退回 M1 纯 navigate，回答仍写明切换「测试结果」页签 |

- 权限判定继续用 `principal.hasPermission(...)`，路径判定继续用 `allowedPaths.contains(...)`；
- 回答文案补一句「确认后将为你打开弹窗，不会自动提交」；
- 其余意图与兜底逻辑零改动。

### 5.3 动作审计（方案 A）：服务端关联校验，不信任客户端内容

#### 5.3.1 表结构（进 `patches/`，**补丁由用户本人执行**）

```sql
CREATE TABLE IF NOT EXISTS apms_assistant_action_log (
  id           bigint       NOT NULL AUTO_INCREMENT COMMENT '主键',
  session_id   varchar(64)  NOT NULL COMMENT '会话ID（取自服务端消息审计，非客户端入参）',
  message_id   varchar(64)  NOT NULL COMMENT '关联 apms_assistant_log.message_id（不建硬外键）',
  user_id      bigint       NOT NULL COMMENT '用户ID（取自登录态）',
  user_name    varchar(64)  DEFAULT NULL COMMENT '用户名（取自登录态）',
  action_type  varchar(32)  NOT NULL COMMENT '动作类型（解析自服务端 action_json）',
  action_key   varchar(64)  NOT NULL COMMENT '语义键（解析自服务端 action_json）',
  action_json  json         DEFAULT NULL COMMENT '动作快照（服务端原始 action_json 原样落库）',
  confirmed    char(1)      NOT NULL DEFAULT '0' COMMENT '用户决策：1=点击确认执行，0=点击取消',
  result       varchar(20)  NOT NULL COMMENT '执行结果终态：opened/cancelled/failed/no-perm',
  error_msg    varchar(500) DEFAULT NULL COMMENT '失败原因（客户端上报，仅排障参考）',
  create_time  datetime     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  PRIMARY KEY (id),
  UNIQUE KEY uk_message_id (message_id),
  KEY idx_action_user_time (user_id, create_time),
  CONSTRAINT chk_action_confirmed CHECK (confirmed IN ('0','1')),
  CONSTRAINT chk_action_result CHECK (result IN ('opened','cancelled','failed','no-perm')),
  CONSTRAINT chk_action_decision CHECK (confirmed = '1' OR result = 'cancelled')
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='RPA助手受控动作客户端回执审计日志';
```

- 两个正交字段：`confirmed` 记录用户决策（确认/取消），`result` 记录执行终态（四值），查询审计时不会把「点击确认」误读为「操作成功」；
- `chk_action_decision` 强制不变量：只有 `cancelled` 允许 confirmed=0，其余终态必须 confirmed=1；
- `message_id` 唯一约束：当前协议一条助手消息最多携带一个动作（`AssistantReply` 单 action、SSE 单 action 事件），一条消息只允许一条回执，重复写入在数据库层被拒绝；
- 不建硬外键：与现有审计表风格一致，避免消息审计清理/归档时产生外键约束冲突，关联完整性由应用校验保证。

#### 5.3.2 反馈 DTO 与服务端校验链

`AssistantActionFeedback` 入参（仅做传输与交叉校验，**不作为落库事实源**）：`messageId`（非空 ≤64）、`sessionId`（UUID v4）、`actionType`（非空 ≤32）、`actionKey`（非空 ≤64）、`confirmed`（布尔，必填）、`result`（枚举四值 `opened/cancelled/failed/no-perm`）、`errorMsg`（≤500，可选）。

端点 `POST /apms/ai/rpa/action-feedback`（普通 JSON，同一 `@RequireAiPlugin("rpa")` 门控）按序执行，任一不过即拒绝、不写库：

| 步骤 | 校验 | 失败响应 |
|---|---|---|
| 1 | DTO 字段格式、result 枚举校验；决策一致性：`result=cancelled` 必须 `confirmed=false`，其余三值必须 `confirmed=true`（复用 `AiRequestException`） | 400 |
| 2 | 按 userId 独立限流（见下），先限流再查库 | 429 |
| 3 | `apms_assistant_log` 按 messageId 查原始消息（Mapper 新增 `selectByMessageId`） | 查无 → 404 |
| 4 | 原始消息 `user_id` == 当前登录 userId；不匹配与「查无」返回**完全相同**的 404，避免跨账号探测消息是否存在 | 404 |
| 5 | 原始消息 `session_id` 与入参 sessionId 一致 | 400 |
| 6 | 原始消息 `action_json` 非空，fastjson2 解析出 `type` 与语义键（本批即 `dialogKey`；`tabKey` 同快照保留）；本批反馈端点只受理 `openDialog`，navigate/highlight 不产生回执 | 无动作/类型不受理 → 400 |
| 7 | 解析出的 type/dialogKey 与入参 actionType/actionKey 交叉比对一致 | 400 |
| 8 | 幂等检查：该 messageId 已存在回执 → 直接返回成功，不二次插入、不更新 | 200（幂等） |

校验通过后组装落库行，**事实源全部来自服务端**：

- userId/userName ← `SecurityUtils.getLoginUser()`；
- sessionId/actionJson/actionType/actionKey ← 步骤 3/6 查到的 `apms_assistant_log` 原始记录（action_json 原样存）；
- 仅 `confirmed`、`result`、`errorMsg` 取自客户端（confirmed 落库为 `'1'/'0'`），其中 confirmed/result 的合法组合已在步骤 1 与数据库 CHECK 双重约束；
- 唯一索引作为第二道防线：并发重复提交触发 `DuplicateKeyException` 时捕获并按幂等成功返回，不向客户端报错。

`no-perm` 是独立终态，直接以 `result='no-perm', confirmed='1'` 落库，**不再降级混入 failed**；`dialog-not-ready`、处理器运行异常等其他失败以 `result='failed'` + errorMsg 记录原因。这些异常理论上不应出现（服务端已按权限 gated），出现即说明能力表过期或页面改版，便于审计发现。

#### 5.3.3 限流：namespace 重载，聊天 key 字节级不变

**现状事实**：[AssistantRateLimiter.java](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/ratelimit/AssistantRateLimiter.java) 只有 `check(Long userId, int count, int timeSeconds)`，key 在方法内硬编码为 `RATE_LIMIT_KEY + "assistant:user:" + userId`；[RpaAssistantController.java](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/web/RpaAssistantController.java) 的 chat 以 `check(userId, 20, 60)` 调用。若反馈接口直接复用该方法，两类请求共用同一计数器，「独立限流」不成立。

**修订设计（保留旧方法签名，新增 namespace 重载，旧方法零行为变化）**：

```java
public static final String NS_FEEDBACK = "feedback";   // 唯一允许的非默认命名空间

/** 聊天限流：签名与 key 完全不变，内部委托重载，namespace 传 null */
public void check(Long userId, int count, int timeSeconds) {
    check(null, userId, count, timeSeconds);
}

/** 通用入口：namespace 为 null 时 key 与现状字节级一致 */
public void check(String namespace, Long userId, int count, int timeSeconds) {
    String scope = (namespace == null || namespace.isBlank()) ? "" : namespace + ":";
    // 内部常量，禁止外部传入任意字符串，防 Redis key 注入
    String key = CacheConstants.RATE_LIMIT_KEY + "assistant:" + scope + "user:" + userId;
    List<Object> keys = Collections.singletonList((Object) key);
    Long number = redisTemplate.execute(limitScript, keys, count, timeSeconds);
    if (number == null || number.intValue() > count) {
        throw new AiRequestException(429, "请求过于频繁，请稍后再试");
    }
}
```

key 推导与调用点：

| 调用点 | 代码 | 实际 Redis key | 窗口额度 |
|---|---|---|---|
| chat（[RpaAssistantController](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/web/RpaAssistantController.java) 现有调用不改） | `check(userId, 20, 60)` | `…:assistant:user:{userId}`（与现状一致） | 20 次/60s |
| action-feedback（本批新增） | `check(AssistantRateLimiter.NS_FEEDBACK, userId, 60, 60)` | `…:assistant:feedback:user:{userId}` | 60 次/60s |

约束：

1. namespace 不接受任意入参——Controller 只能传类常量 `NS_FEEDBACK`（实现时可用 `[a-z0-9-]{1,16}` 白名单正则兜底，非法值直接抛参数异常），杜绝通过入参构造越权 key；
2. 两套 key 在 Redis 中天然隔离，窗口计数互不影响；Lua 脚本、`RedisTemplate`、429 异常类型全部复用，不新增基础设施；
3. 先限流（校验链步骤 2）再查库，超限请求不触发任何 SQL。

### 5.4 审计可信边界（必须随表一起交付的语义约定）

本批有两张审计表，证据效力不同，任何合规解读都不能混用：

| 表 | 能证明 | 不能证明 |
|---|---|---|
| `apms_assistant_log`（M1 已有） | 服务端在某时向某登录用户真实下发了某条回答与某个动作（action_json 服务端生成） | 用户是否看到、是否执行 |
| `apms_assistant_action_log`（本批） | 该用户的客户端针对一条**经服务端验证确实下发过**的动作，上报了某个执行结果及时间 | 浏览器真的打开了弹窗、用户真的填了表单、业务数据真的发生了变化 |

要点：

1. 客户端回执本质上可被持有合法会话的用户伪造——5.3.2 的校验能证明「这个动作确实下发给了这个用户」，不能证明 UI 真实完成；表注释与字段注释已写明「客户端回执」。
2. M3 不自动提交任何写操作，所有真实业务写入（新建运动员、导入成绩等）仍由用户在弹窗内手动触发，其权威审计是业务接口既有的操作日志（`sys_oper_log`）与业务数据本身；合规追溯需两表 JOIN，以业务写入日志为准。
3. `confirmed` 与 `result` 是两个维度：统计「用户确认次数」用 confirmed=1，统计「实际打开成功」必须用 result='opened'；禁止用确认数代替成功数，`no-perm/failed` 行同样 confirmed=1 但弹窗并未打开。
4. 因此本批不新增任何「自动执行成功」口径的状态文案，前端状态只描述客户端本地结果，且终态字符串与库内 result 逐字一致。

### 5.5 不做的后端改动

- SSE 编排、心跳、CAS 终态、`apms_assistant_log` 结构均不动（仅给其 Mapper 增加只读查询方法）；
- 不新增权限点、不新增菜单；
- provider 字段仍为 `pseudo`，meta.version 保持 `v1`（纯增量协议，无破坏）。

---

## 六、演示模式与测试

### 6.1 Demo 同源

- [assistantDemo.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantDemo.js) 的 `actionFor()` 同步产出两个新动作（与后端同构），demo 下确认/取消全本地闭环，反馈上报短路为零网络；
- demo 能力表路径与建议问题不变。

### 6.2 Node 桩测（.trae/demo-tests/assistant.mjs 扩展）

新增断言：
1. 两个意图在 demo 下下发 `openDialog` 且 dialogKey/tabKey/confirm/requiresPerm 正确，且动作对象**不含 prefill 或任何载荷字段**；
2. 无网络断言保持（fetch 调用次数 0）；
3. actionRegistry 纯函数行为：注册/重复注册/注销/未知键/等待超时/无参执行；
4. 旧意图（PHV/RTP/报告等）仍下发 navigate，防止回归；
5. **会话持久化（桩内挂内存版 sessionStorage）**：
   - save → load 往返后 `sessionId` 不变、消息的 `actionState/messageId` 原样还原；
   - 落为终态（opened/cancelled/failed/no-perm/navigated/highlighted）的动作经 `isActionFinished()` 判定为已锁定，空态/awaiting-confirm/running 不锁定；
   - 旧形态存储（无 sessionId、消息无 actionState/messageId）可正常加载并按规则回落，不抛错；
   - owner 不匹配仍丢弃整个会话；
6. **回执枚举一致性（纯函数桩测）**：四种合法组合（false+cancelled、true+opened、true+no-perm、true+failed）通过校验；`false+opened`、`true+cancelled` 等非法组合被拒；result 仅接受四值枚举。

### 6.3 验证门禁（不使用无头浏览器）

- `node .trae/demo-tests/assistant.mjs` 全绿；
- `npm run build:ai` 与 `npm run build:standard` 均成功；standard dist 自检 `apms/ai/rpa` 零命中、edition.txt 正确；
- GetDiagnostics 0 错误；后端 `mvn clean package`（或按 dev 热重启流程 install）编译通过；
- 反馈端点校验链由用户在 dev 环境用真实登录态手工验收（curl/前端均可），至少覆盖：
  1. 正常回执：先经 chat 取得真实 messageId，分别走「确认成功」「取消」两条路径 → 两表各一条、action_log 的 action_json 与消息审计一致，confirmed/result 分别为 `1/opened`、`0/cancelled`；
  2. 伪造 messageId（不存在）→ 404；伪造为**他人消息**的 messageId → 同样 404（响应不可区分）；
  3. sessionId 不一致、actionType/actionKey 与原始 action_json 不符 → 400 且无新增行；
  4. 决策组合非法（`confirmed=false` 却给 `result=opened`、或 result 传已废弃的 `confirmed`）→ 400 且无新增行；
  5. 同一 messageId 重复反馈 → 仅一行、第二次幂等 200；
  6. 超限连打 → 429；额度隔离验收：连打反馈至 429 后，chat 接口仍可正常返回（两套 Redis key 互不占用），反之亦然；
  7. 无权限账号触发动作时回执落 `confirmed=1, result='no-perm'`（可通过收回权限点模拟），与 failed 行可区分；
- 页面视觉与真机交互由用户在浏览器自行验收（含 H5 底部面板内联确认条、弹窗 append-to-body 层级）。

---

## 七、文件变更清单

**后端（ruoyi-ai，9 项）**

1. `domain/assistant/AssistantAction.java`：新增 dialogKey/tabKey/confirm 三字段（无载荷类）
2. `service/PseudoAssistantProvider.java`：两意图动作构建与无权限回退
3. `domain/assistant/AssistantActionFeedback.java`：反馈请求 DTO（新，仅传输/交叉校验用；含 confirmed 布尔与 result 四值枚举）
4. `domain/ApmsAssistantActionLog.java`：动作回执域对象（新，confirmed/result 两字段）
5. `persistence/ApmsAssistantActionLogMapper.java` + `resources/mapper/rpa/ApmsAssistantActionLogMapper.xml`（新，insert/幂等查询）；既有 `ApmsAssistantLogMapper(.xml)` 增加只读 `selectByMessageId`
6. `web/RpaAssistantController.java`：新增 `/action-feedback` 端点，编排 §5.3.2 八步校验链
7. `service/IAssistantService.java` + `impl/AssistantServiceImpl.java`：反馈 DTO 校验与 action_json 解析比对逻辑
8. `ratelimit/AssistantRateLimiter.java`：新增 `check(namespace, userId, count, seconds)` 重载与 `NS_FEEDBACK` 常量；旧 `check(userId, count, seconds)` 保留并委托，chat 的 key 与行为不变
9. `patches/patch-1.0-<时间戳>.sql`：新表 DDL（confirmed/result 正交字段、三个 CHECK、uk_message_id 唯一约束，幂等，用户执行）

**前端（12 项）**

1. `src/ai/plugins/rpa/actionRegistry.js`（新）
2. `src/ai/index.js`、`src/ai-stub/index.js`：透出注册 API，空桩同形
3. `assistantActions.js`：`runOpenDialog` 序列、页签白名单、`isActionFinished()` 终态常量与纯函数
4. `assistantSession.js`：payload v2——持久化 sessionId/actionState/messageId，load 返回形态改 `{ sessionId, messages }`，兼容旧 payload
5. `assistantStore.js`：确认/取消/执行状态机（含终态守卫）、恢复时还原 sessionId 与动作终态、反馈上报
6. `AssistantMessage.vue`：内联确认条、终态按钮禁用与状态文案
7. `assistantClient.js`：`postActionFeedback`（demo 短路；缺 messageId 的历史消息跳过上报）
8. `assistantDemo.js`：新动作同构
9. `views/apms/athlete/index.vue`、`views/apms/dispatch/index.vue`、`views/apms/testResult/index.vue`：注册/注销
10. `.trae/demo-tests/assistant.mjs`：新增用例（含持久化往返与终态锁定）
11. `.trae/INDEX.md`：登记本文档入口

---

## 八、风险与对策

| 风险 | 对策 |
|---|---|
| 懒挂载子页未注册导致找不到处理器 | `waitRpaAction` 5s 等待 + actionSeq 作废，超时静默降级，与 M1 锚点策略一致 |
| standard 构建误打包 AI 代码 | 业务页只走 `@ai` 别名；空桩同形；build:standard 后 dist grep 自检 |
| 组件重复实例/失效处理器 | onMounted 注册、onUnmounted 注销；键冲突 dev warn；执行前重新等待注册 |
| 新建弹窗误入 athleteId 变成编辑 | 本批动作零入参，`athlete-add-dialog` 处理器固定调 `handleAdd()`（内含 reset），不存在任何携带 athleteId 的链路 |
| 无权限用户收到打开动作 | 后端 hasPermission  gated + 前端 checkPermi 双复核；无权限回退纯导航 |
| 反馈端点刷库 / 与聊天共用计数 | namespace 重载派生独立 key `assistant:feedback:user:{userId}`（60 次/60s），chat key 字节级不变；登录态 + 插件门控；先限流再查库；入库失败不影响主流程 |
| namespace 入参被利用构造越权 Redis key | Controller 只传类常量 NS_FEEDBACK，限流器内白名单正则兜底，不接受外部字符串 |
| 客户端伪造回执（构造 HTTP 提交任意 messageId） | 八步服务端校验：消息存在且属本人（404 不可区分）、sessionId 一致、action_json 含匹配的 type/语义键；落库事实源取服务端原始记录，客户端字段仅交叉校验 |
| 「点击确认」被误记为「操作成功」 | confirmed（用户决策）与 result（四值终态）拆为两个正交字段 + CHECK 不变量；no-perm/failed 独立成态不混入成功；前后端枚举逐字一致，无翻译层 |
| 同一动作重复写审计 | 服务层幂等检查 + `uk_message_id` 唯一索引双保险，重复提交幂等 200 不报错 |
| 跨账号探测消息存在性 | 「查无」与「非本人」返回完全相同的 404 响应，不泄露差异 |
| 审计表被误读为「操作真实完成」的证据 | §5.4 可信边界写明回执语义；表/字段注释标注「客户端回执」；真实写入以 sys_oper_log 与业务数据为准 |
| 二次确认做成双层弹窗 | 强制面板内联确认条，禁止 ElMessageBox/新 dialog |
| 刷新后动作终态丢失、可重复执行（M1 既有缺陷） | payload v2 持久化 sessionId/actionState/messageId；恢复即还原终态；store 入口终态守卫 + UI disabled 双保险；桩测覆盖往返 |
| 反馈审计关联到刷新后的新会话 | 会话 ID 随存储还原，反馈取消息原属 sessionId/messageId；无 messageId 的旧消息跳过上报 |
| 演示模式发真实请求 | feedback 与 chat/capabilities 同规则，isDemoMode 前置短路；桩测断言零网络 |
| 弹窗层级被助手面板遮挡 | 成功执行即收起面板；两个目标弹窗均 append-to-body（实施时核验 ImportPreviewDialog） |
| M4 协议返工 | 语义键稳定即未来工具名、处理器只打开不写入；模型层只替换 Provider，动作目录与执行器不动；入参 schema 留待第二批按真实消费者设计 |

---

## 九、后续批次（不在本次范围）

- 第二批：`requestExport` 受控导出、combo-dispatch 页签切换；运动员上下文弹窗（如运动员维度成绩录入）落地时**才首次引入** prefill 可选字段（含 athleteId）与 actionRegistry 的 payload 形参，届时同步扩展协议表、DTO 与桩测，保持向后兼容；
- M2：只读数据问答（注意 `@DataScope` 必须在请求线程预取）；
- M4：`AgentAssistantProvider` 接公有云 LLM（function-calling 工具目录直接复用本文语义键），后续切机密推理 API。
