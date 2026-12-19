# RPA 助手 M3 · 受控动作（第一批）实施计划

> 文档类别：实施方案
> 决策状态：已确认（范围三决策已于 2026-12-13 拍板，详细设计经 16 轮评审闭环）
> 实现状态：前后端代码已完成；开发库 `apms-dev` 补丁已于 2026-12-19 由用户执行并核对表结构/CHECK 通过；29 项 Node 桩测通过。2026-12-19 已在本地 `APP_EDITION=ai` 后端 + `dev:ai` 前端完成真实登录态主链路、权限回退/no-perm、跨用户 404 服务探针与跨账号在途隔离验收，修复 SSE ASYNC 认证、Vue 响应式代理、跨账号回执三个缺陷，见修订 21–23 与 §6.4；真实专岗账号登录矩阵、Mapper 故障注入与并发时序专项仍待执行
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
> 6. 消息审计写入晚于 done 事件，回执可能在审计行提交前到达而 404 丢失。根因修复为 SSE 成功路径「先落审计后发动作/done」（§5.3.4），并以客户端有界重试 + 待发队列兜底反馈传输层故障（§4.6）；源行缺失的死局由第 9 条修订拦截。
> 7. payload v2 只定义字段未规定写入时机，且 running 刷新后语义无归属。补充状态转换同步落盘纪律（§4.7 时机表、`setActionState` 统一入口）与客户端内部 `interrupted` 状态（§4.5）：running 残留恢复即中断，锁定不重放、不冒充结果、不进 DB 枚举。
> 8. `chk_action_decision` 原为单向蕴含，漏放非法组合 `(1,cancelled)`；改为完整合法组合枚举。另补 MySQL <8.0.16 CHECK 不强制执行的版本守卫（PREPARE 哨兵表中止补丁），并明确应用层 DTO 校验才是跨版本主防线，见 §5.3.1。
> 9. `finishOnce` 吞掉 insert 异常后 openDialog 仍会下发，回执必然永久 404 且待发队列无法补建源行。初次修订引入 auditPersisted 抑制规则；其状态机缺陷后由第 13 条两阶段重构彻底解决，openDialog 抑制规则保留于新状态机中，见 §5.3.4、§4.6。
> 10. `session_id` 注释误标为「非客户端入参」。核验代码后确认其原始值由客户端生成、服务端仅做 UUID v4 校验后保存；修正字段注释与事实源描述，明确它是关联标识而非鉴权凭证，安全依据为 messageId/userId 归属/action_json 交叉验证，见 §5.3.1、§5.3.2、§5.4。
> 11. 待发队列存在 401 入队与登出清理的矛盾，且 sessionStorage/FIFO 的丢失边界被「绝不静默丢弃」过度承诺掩盖。明确功能定位为 best-effort 辅助统计：401 不重试不入队、队列随会话清理，列明四类已知丢失且不补偿，权威证据仍归业务库/sys_oper_log，见 §4.6、§5.4 要点 8。
> 12. 「persist 失败只 warn 不阻断」与防重复承诺矛盾：存储故障时 openDialog 仍执行，刷新后 awaiting-confirm 复活可重复触发。改为分级闸门——openDialog 的 running 落盘失败即中止（弹窗从未打开，可安全重试），navigate/highlight 只读放行；saveAssistantSession 改返回 boolean、setActionState 透传该结果，见 §4.4 步骤 0、§4.7 纪律 3。
> 13. 单阶段 CAS 把「审计已插入」与「流已完成」混为一谈：SUCCESS 在发送前锁死，断连/超时后 DB 仍记 success，且 terminalWon 未被消费。重构为两阶段状态机（PENDING→PROCESSING→SUCCESS/ABORTED/ERROR）：processing 行 + CAS 闸门先行，终态按真实发送结果 updateStatus 收敛，terminalWon=false 必停；auditPersisted 改以 insert rows>0 判定；补丁幂等放宽 M1 CHECK 加入 processing，见 §5.3.4、§5.4 要点 9。
> 14. JVM AtomicReference 与 MySQL 行状态仍非原子，存在三个 P1：DB 更新失败却 JVM 成功、回调夺权后继续发事件、补偿 insert 唯一键竞争。终稿改为「DB 条件更新（expected 状态、rows==1）唯一仲裁 + 每流 terminalLock 互斥 + 每事件 PROCESSING 检查点 + 重复键重读收敛 + 有限重试与监控告警」，并给出 I1/I2/I3 三条不变式，见 §5.3.4。
> 15. 第 14 轮三 P1 复审：架构方向（DB 仲裁、锁、检查点、重复键收敛）确认成立，补齐两处落地缝隙——①阶段三收敛代码样例未捕获 Mapper 异常，异常会逃逸重试循环，与「异常锁外退避重试」文字矛盾，改为循环内显式 try/catch、保留 lastError，3 次重试耗尽才走 converge.fail 告警；②transitionTo 回调侧 DB 写原只有「仍异常→告警」单分支，补上与工作线程对称的 3 次锁外退避重试。另显式化检查点语义（在途单个文本事件可能送达，action/done 绝不越终态流出），并把 I1 精确化为 SUCCESS 严格 DB 先行、ERROR/ABORTED 可 JVM 先行但必须重试收敛的非对称规则，见 §5.3.4、§6.3 用例 11。
> 16. 阶段二 `alive()` 只锁状态检查、返回即释放，check 与 send 之间存在回调夺权窗口（终态已定后 action 仍可能发出，违反 I3）。改为 `sendIfAlive`：每事件的 PROCESSING 检查与单次 send 收进同一个 `terminalLock` 临界区，回调在 send 持锁期间只能阻塞、锁释放后才能翻终态；锁不跨事件、不跨退避持有，心跳不经此 helper；I3 升级为「终态后零业务事件（含 delta）流出」，§6.3 P1-2 增补持锁期间触发 onTimeout 的原子性验收，见 §5.3.4。
>
> 实现期补充（2026-12-19，不改变已确认决策）：
> 17. **navigate/纯问答维持 M1 容错**：success 条件更新 3 次仍失败时，仅 openDialog 走「不发 done + AUDIT_UNAVAILABLE + 关闭流」；navigate/纯问答仍发 done，随后显式 `transitionTo(ABORTED, audit-success-unavailable)` 收敛（doneSent=true 后 onCompletion 会跳过，不能依赖回调）；若 DB 实际已 success，processing->aborted 条件更新 0 行不覆盖。与 §5.3.4 第 7 条「navigate 维持容错」一致。
> 18. **反馈队列并发边界**：store 增加 `feedbackFlushing` 重入锁与 `feedbackEpoch` 会话纪元——reset/登出/切号递增纪元，在途重试在下一次尝试前与入队前检查纪元，冲刷循环与回写前同样检查；401 立即终止冲刷且不把旧快照写回（request 拦截器已清队列）；冲刷按 `messageId+queuedAt` 精确移除已处理项，避免覆盖冲刷期间新入队条目。另明确：仅「清空对话/token 变化」保留待发队列，登出/401/Demo 切换才清空。
> 19. SQL 字典修正：`information_schema.CHECK_CONSTRAINTS` 无 `TABLE_NAME` 列，放宽 `chk_assistant_status` 的存在性查询必须 JOIN `TABLE_CONSTRAINTS`；补丁时间戳 `patch-1.0-261219094343.sql`。
> 20. superseded（被更新动作取代）不再提前返回而把状态留在 running：同样落 `failed` + errorMsg 并正常回执（仅 openDialog），避免按钮永久「执行中」。
> 21. **真实 SSE 验收发现 ASYNC 分派认证丢失**：`JwtAuthenticationTokenFilter` 继承 `OncePerRequestFilter` 默认跳过 ASYNC 分派；无 session 模式下 SecurityContext 不跨分派保留，`emitter.complete()` 后的 asyncDispatch 被 AuthorizationFilter 以匿名拒绝（响应已提交，日志重复 Access Denied），客户端表现为 done 已收到但连接不关闭/`network error`。重写 `shouldNotFilterAsyncDispatch()` 返回 `false`，让 ASYNC 分派重新解析 JWT；未放行任何匿名路径。修复后原始 SSE 576ms 内完整收到 `meta/delta/action/done`、正常 EOF，安全异常为 0。该修复位于 `ruoyi-framework`，适用于全部 SSE/异步控制器。
> 22. **真实 UI 验收发现 action 非响应式写入**：`send()` 将 `freshMessage()` 原始对象 push 进 Pinia 数组后继续修改该 raw 对象，action/actionState 不触发依赖更新；正文因打字机定时器持续刷新而正常，动作区却因 `showAction` computed 不失效而不渲染（持久化 JSON 正常）。改为 push 后从数组取回 reactive proxy，SSE/异常路径统一使用代理。新增 effect 级回归测试：action 到达时 actionState/action.type 必须立即触发订阅。
> 23. **跨账号在途动作回执隔离（低权限 404 排查结论）**：低权限本人并不是 404——规则引擎对无按钮权限正确回退 `navigate`，执行器权限撤销时落 `no-perm` 且回执成功；他人/不存在 messageId 的 404 是防探测契约，不得改为成功/403。排查发现真实缝隙：A 用户动作 `await runAction()` 期间切到 B，`resetSession()` 后旧流程仍可能以 B 的 token 上报 A 的 messageId，从而稳定得到 404，甚至进入 B 的待发队列。修复为动作入口捕获 `userId`，await 返回后用户已变化则不回填新会话、不回执；确认、取消、navigate、running 落盘失败四个路径均覆盖；`reportFeedback` 增加可选 expectedUserId 守卫。**同账号清空会话**仅 epoch 变化、userId 不变，仍允许一次性审计上报，重试继续受 epoch 约束。新增 4 项回归（在途确认/取消与落盘失败/同账号清空/no-perm 契约），共 29 项桩测。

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

0. **持久化闸门（store 侧，先于本执行器）**：confirmAction 先 `setActionState(message, 'running')`；openDialog 仅在返回 true（running 已落盘）时才进入下列步骤，返回 false 直接中止并按 §4.7 纪律 3 落 failed，执行器不会被调用；
1. 路由规范化 → allowedPaths 命中 → 排除 404 兜底（复用现有校验，不新写第二套）；
2. `router.push(path)`，`actionSeq` 作废校验同 M1；
3. 若带 `tabKey`：先校验页签白名单 → `waitRpaAction('dispatch-result-tab')` → 执行切页签；
4. `waitRpaAction(dialogKey, 5s)` 等待懒挂载完成；超时/作废返回 `{ ok:false, reason:'dialog-not-ready' }`，**静默不抛错**；
5. `requiresPerm` 复核（`checkPermi` 必须传数组），无权限返回 `no-perm`；
6. `runRpaAction(dialogKey)`（无参），成功后面板收起（沿用 M1 导航后收起的体验）。

> navigate/highlight 路径不设闸门：store 同样先写 running，但 persist 返回 false 时仅 warn 并继续调用 `runAction`，刷新后的锁定不做承诺（§4.7 纪律 3）。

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
- **终态锁定（修订点，修正初稿的失效断言）**：除空态、`awaiting-confirm`、`running` 外全部为锁定态。锁定态动作按钮一律 `disabled` 并展示状态文案（已打开/已取消/无权限·未执行/执行失败/已定位/已打开/执行中断），**同一会话内与刷新恢复后都不可再次执行**；store 的 `confirmAction/executeAction/cancelAction` 入口先做终态守卫再执行，UI 禁用只是第一道防线；
- 这同时收紧 M1 既有行为：导航/高亮动作首次执行落终态后不再允许重复点击（原实现同会话内可重复触发），避免无审计约束的重复动作；
- `navigate` 类只读动作仍单击即执行，不加确认条，也不产生动作回执（无确认环节）。
- **`interrupted` 客户端内部状态（评审修订 7，不进数据库枚举）**：
  - 来源唯一——`initialize()` 恢复会话时，若存储中的 `actionState === 'running'`，在内存中映射为 `interrupted`（存储里的原值不就地改写，下一次 persist 时自然落为 interrupted）；
  - 语义：页面在动作执行期间被刷新/关闭，客户端无法证明弹窗是否真的打开；因此**禁止自动重放动作**，也**禁止冒充 opened/failed 上报服务端**——该消息不产生动作回执、不进 §4.6 待发队列，按钮锁定并显示「执行中断，请重新提问或手动操作」；
  - `interrupted` 纳入 `isActionFinished()` 锁定集合，但与四个 DB 终态严格区分：它只存在于前端 actionState，反馈 DTO 的 result 枚举不接受该值；
  - `awaiting-confirm` 不属于中断：用户尚未决策，恢复后仍可正常确认/取消（此时消息审计行已由 §5.3.4 保证提交，回执链路有效）。

### 4.6 动作反馈上报：有界重试 + 尽力而为的待发队列

**功能定位（先于实现明确）**：动作回执按 §5.4 不是权威业务审计证据，本机制的目标是**提升运行诊断与行为统计的完整度**，不追求每条回执必达。因此采用浏览器侧轻量队列，接受标签页关闭、会话清理、容量溢出等场景下的少量丢失；不引入服务端可靠投递/本地数据库等重型设施。

- [assistantClient.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantClient.js) 新增 `postActionFeedback(payload)`：`isDemoMode()` 时直接 resolve 不发请求；真实模式走 axios `request()`（自动获得 baseURL/Bearer/错误处理）；
- store 在用户确认/取消且执行落定后调用一次；**界面不阻塞、不弹错误**，上报失败按下列策略尽力补偿，但不向用户承诺必达；
- 反馈 payload 与前端终态 1:1：`{ messageId, sessionId, actionType, actionKey, confirmed, result, errorMsg }`，其中 `confirmed` 为布尔、`result` 取 §4.5 四值之一（取消路径 `confirmed:false, result:'cancelled'`；确认路径 `confirmed:true` + opened/no-perm/failed）；
- 上报 payload 中的 `sessionId/messageId` 必须取自消息所属会话（见 §4.7 持久化加固）：**恢复后的历史动作携带它原来的 sessionId 与 SSE messageId**，不允许使用刷新后新生成的会话 ID；历史消息缺少 messageId（旧版本残留数据）时跳过反馈上报，不发关联不明的审计行；
- payload 中的 `actionType/actionKey` 仅用于服务端交叉校验，**不作为落库事实源**——服务端以 `apms_assistant_log.action_json` 为准（校验链见 §5.3.2）；
- mock 第二道防线无需新增 handler（demo 在 client 层已短路，不产生 axios 调用）。

**失败分类与有界重试（竞态修复的客户端第二道防线，根因修复见 §5.3.4）**：

| 响应 | 含义 | 客户端行为 |
|---|---|---|
| 200 / 幂等 200 | 已落库 | 结束 |
| 400 | 校验永久失败（枚举/组合/动作不匹配） | **不重试**，记控制台 warn，避免无效请求刷屏；不进队列（重试无意义） |
| 404 / 429 / 5xx / 网络异常 | 瞬时失败（含审计行提交晚于回执的竞态窗口、DB 切换、限流） | 有界重试：最多 3 次，退避 300ms → 1s → 3s（带 ±20% 抖动），总窗口约 4.3s |
| 401 | 登录失效 | 不重试、**不入队**：401 会触发既有登出/重新登录链路，而登出必须清理会话数据（含本队列，见下），两者不能并存；该回执随会话结束自然放弃，控制台 warn 留痕 |

**待发队列（best-effort，明确可丢失的边界）**：

- 3 次重试仍失败（仅 404/429/5xx/网络异常类）：写入 sessionStorage 待发队列（新键 `apms_assistant_pending_feedback`，与会话同 owner 校验、上限 10 条、FIFO 溢出丢弃最旧并 console.warn）；
- 冲刷时机：`initialize()` 会话恢复后、每次面板打开时；冲刷成功即出队，仍失败则保留在队首等下一次面板打开；
- **生命周期与清理（消除 401 矛盾）**：队列归属当前账号会话，登出/401/进出 Demo 时随 `clearAssistantSession()` 一并清除，不跨账号、不跨登录态携带；因此 401 场景不存在「入队后重新登录冲刷」，入队只服务于同一登录态内的临时故障；
- **已知丢失场景（接受，不做补偿）**：
  1. 标签页/浏览器关闭或清理会话数据——sessionStorage 随会话销毁；
  2. 队列超 10 条后 FIFO 溢出的最旧条目；
  3. 401/登出时未投递的条目；
  4. 存储不可用（隐私模式/配额耗尽）时连入队都失败，仅 warn；
- 以上丢失只影响辅助统计完整度；权威操作证据始终是业务库与 `sys_oper_log`（§5.4），不因此形成合规缺口；
- 待发队列的存取函数放在 [assistantSession.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantSession.js)（叶子模块，可 Node 桩测），不新增文件；
- `interrupted` 消息（§4.5）从不生成反馈 payload，因此不进待发队列——结果未知就不回执，这是可信边界（§5.4）的一部分；
- **能力边界**：队列只解决「源审计行已存在、同一登录态内反馈传输暂时失败」；源行从未写入的场景由 §5.3.4 在动作下发前拦截（openDialog 抑制），队列不承担也无法补建 `apms_assistant_log`。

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

1. `saveAssistantSession(userId, sessionId, messages)` 签名增加 sessionId（全仓仅 store.persist 一个调用方，同步修改），**返回值由 void 改为 boolean**（存储异常返回 false，不再静默吞掉）；消息映射增加 `actionState` 与 `messageId`；
2. `loadAssistantSession(userId)` 返回形态由数组改为 `{ sessionId, messages }`（全仓仅 store.initialize 一个调用方）；owner 校验、30 条/32KB 上限、损坏丢弃策略不变；
3. 兼容旧数据：payload 无 `sessionId` 字段时返回 `sessionId: null`，store 按 UUID v4 校验失败则保留新生成的会话 ID；消息缺 `actionState` 回落空态、缺 `messageId` 回落空串（此类消息只展示、不参与动作反馈）；
4. `initialize()` 恢复时：还原 `sessionId`、逐条还原 `actionState` 与 `messageId`；**还原的 `running` 一律映射为内存态 `interrupted`（见 §4.5）**，锁定态消息直接渲染为禁用按钮，不经过任何重新执行路径；
5. 终态判定抽为纯函数 `isActionFinished(state)` 与常量集合，放在 [assistantActions.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantActions.js)（无 Vue 依赖，可 Node 桩测），锁定集合 = 四个 DB 终态（opened/cancelled/failed/no-perm）+ 导航终态（navigated/highlighted）+ `interrupted`；store 与 AssistantMessage 共用同一判定，禁止各自维护状态字符串；
6. `resetSession()`/`clear()` 仍生成新 sessionId 并清空存储，登出/401/进出 Demo 的清理触发点不变。

**状态转换的持久化时机（评审修订 7，终态锁定成立的前提）**：

M1 的 `persist()` 只在流结束/停止/异常时调用，动作执行路径没有落盘点。本批规定**每次 actionState 转换后同步写一次 sessionStorage**（sessionStorage 写入为同步 API，不涉及异步竞态）：

| actionState | 触发时机 | 持久化要求 |
|---|---|---|
| `awaiting-confirm` | 收到 action 事件、消息流 `done` 后 | 随消息完成的既有 persist 落盘（消息体含 action 与该状态） |
| `running` | 用户确认后、调用执行器**之前** | **先置 running 并立即 persist，再执行**；persist 结果是 openDialog 的执行闸门（见纪律 3），保证正常情况下刷新瞬间存储里一定是 running，恢复才能识别为 interrupted |
| `opened` | 执行器返回成功后 | 立即 persist，随后发起反馈上报 |
| `cancelled` | 用户点取消后 | 立即 persist，随后发起反馈上报 |
| `failed` | 执行器返回失败后 | 立即 persist，随后发起反馈上报 |
| `no-perm` | 权限复核拒绝后 | 立即 persist，随后发起反馈上报 |
| `navigated` / `highlighted` | 导航动作落定后 | 立即 persist（无回执） |
| `interrupted` | 仅 initialize 恢复时由 running 映射 | 内存态；下一次任意 persist 自然落盘，不单独触发写入 |

纪律：

1. 「先 persist 再执行/再上报」是硬顺序，禁止先跑异步动作再补写——刷新可能发生在两者之间；
2. 每次转换只写当前消息所属会话，沿用 30 条/32KB 上限与 owner 校验，不新增存储通道（待发队列除外）；
3. **persist 失败按动作类型分级（评审修订 12，修正「只 warn 不阻断」与防重复承诺的矛盾）**：
   - **openDialog（受控写动作）：running 落盘失败 = 禁止执行**。存储不可用时无法证明刷新后不会重复触发，因此执行器不得被调用；store 在内存把 actionState 置为 `failed`（errorMsg 记 `state-persist-unavailable`），面板内联提示「本地状态暂不可用，动作未执行，请恢复存储后重试」，并按 §4.6 上报 `confirmed=true, result='failed'`（网络仍可能正常，服务端审计链路不受影响；上报本身失败再走待发队列的 best-effort 规则）；
   - **navigate/highlight（只读动作）：允许继续执行**。无写入副作用，重复导航不产生业务后果；persist 失败仅 console.warn，明确**不承诺刷新后的状态锁定**（刷新后可能回到空态/awaiting-confirm，用户可再次导航）；
   - 终态（opened/cancelled/failed/no-perm/navigated/highlighted）写入失败不回滚已发生的动作：只要 running 闸门已通过，刷新后存储里的 running 会被恢复为 interrupted（锁定、不重放），防重复承诺仍然成立；
4. store 内集中一个 `setActionState(message, state)` 动作封装「赋值 + persist」并**返回 persist 布尔结果**，所有转换必须经过它，禁止业务分支直接改 `message.actionState`；
5. 配套签名调整：[assistantSession.js](../../ruoyi-ui/src/ai/plugins/rpa/assistantSession.js) 的 `saveAssistantSession()` 不再内部吞错返回 void，改为返回 boolean（捕获存储异常后返回 false 并 warn），使闸门判断成为可能；`clearAssistantSession()` 签名不变。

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
  session_id   varchar(64)  NOT NULL COMMENT '会话关联标识：取自服务端已记录的原始消息，其原始值由客户端生成并经 UUID v4 校验，不作身份认证或权限依据',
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
  CONSTRAINT chk_action_decision CHECK (
    (confirmed = '0' AND result = 'cancelled')
    OR
    (confirmed = '1' AND result IN ('opened','failed','no-perm'))
  )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='RPA助手受控动作客户端回执审计日志';
```

- 两个正交字段：`confirmed` 记录用户决策（确认/取消），`result` 记录执行终态（四值），查询审计时不会把「点击确认」误读为「操作成功」；
- `session_id` 注释如实写明溯源：落库值复制自消息审计行，但其原始值由客户端生成、服务端只做 UUID v4 校验，不作鉴权依据（详见 §5.3.2 安全定位与 §5.4 要点 3）；
- `chk_action_decision` 采用**完整合法组合枚举**而非单向蕴含：旧写法 `confirmed='1' OR result='cancelled'` 漏放了非法组合 `(1, cancelled)`；修订后四种合法组合（0,cancelled）/（1,opened）/（1,failed）/（1,no-perm）之外一律拒绝，与 §4.5 状态机、§5.3.2 步骤 1 的应用层校验三处同源；
- `message_id` 唯一约束：当前协议一条助手消息最多携带一个动作（`AssistantReply` 单 action、SSE 单 action 事件），一条消息只允许一条回执，重复写入在数据库层被拒绝；
- 不建硬外键：与现有审计表风格一致，避免消息审计清理/归档时产生外键约束冲突，关联完整性由应用校验保证。

**MySQL 版本前提与 CHECK 生效性核验（CHECK 作为第二道防线的可验证性）**：

- 事实：MySQL **8.0.16 之前 CHECK 约束被解析但不强制执行**；项目基线见 [INIT.md](../../INIT.md)（MySQL 8.0+，dev 实际 8.0.46）与 [apms_schema.sql](../../.trae/sql/apms_schema.sql)，且 M1 审计表 `apms_assistant_log` 已含 `chk_assistant_status`——8.0.16+ 已是系统隐含运行前提；
- 但部署脚本目前不做版本核验，不能假设 UAT/生产实例必然达标。本批补丁**前置一段只读版本守卫**（由用户本人执行补丁时首先运行），沿用仓库既有 PREPARE/EXECUTE 守卫风格（见 patch-0.0.7），不引入存储过程/DELIMITER：

```sql
-- 版本守卫：解析 VERSION() 主/次/补丁号；< 8.0.16 时 EXECUTE 一条必然失败的语句，
-- mysql cli 非交互模式遇错即中止（errno 1146），后续建表不会执行。
SET @v := VERSION();
SET @major := CAST(SUBSTRING_INDEX(@v, '.', 1) AS UNSIGNED);
SET @minor := CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@v, '.', 2), '.', -1) AS UNSIGNED);
SET @patch := CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@v, '-', 1), '.', -1) AS UNSIGNED);
SELECT CONCAT('MySQL version guard: ', @v) AS guard;
SET @ok := IF(@major > 8 OR (@major = 8 AND (@minor > 0 OR @patch >= 16)), 1, 0);
SET @sql := IF(@ok = 1,
  'SELECT ''mysql >= 8.0.16, CHECK enforced'' AS msg',
  'SELECT 1 FROM `__requires_mysql_8_0_16_or_newer_check_constraints__`');
PREPARE stmt FROM @sql; EXECUTE stmt; DEALLOCATE PREPARE stmt;
```

- 阻断原理：不达标时 EXECUTE 引用不存在的哨兵表，抛 errno 1146 且 mysql cli 返回非零退出码，补丁在首条语句即终止，建表 DDL 没有执行机会；UAT 公共补丁失败硬终止策略（edition_split_plan §3.7.3）与 deploy.sh 同链路天然捕获；
- 为什么不用 SIGNAL：MySQL 的 SIGNAL 只能在存储程序/触发器内使用，普通会话脚本不支持；本仓补丁无 DELIMITER/存储过程先例，哨兵表方案与现有 information_schema 守卫同为 PREPARE 模式，dev 手工执行与脚本执行行为一致；
- 守卫失败后由用户升级数据库再重跑；补丁整体幂等（CREATE TABLE IF NOT EXISTS），升级后重跑无副作用；
- **应用层校验是第一道且在低版本下唯一可靠的防线**：§5.3.2 步骤 1 的 DTO 枚举/组合校验不依赖数据库特性，任何版本都生效；CHECK 只是纵深防御，不允许把校验逻辑下沉到仅靠约束；
- 部署侧：deploy.sh/deploy-uat.sh 的补丁步骤增加 `SELECT VERSION()` 回显写入补丁日志（复用 mysql_cli，不改主流程），发版检查项中核对守卫输出行。

#### 5.3.2 反馈 DTO 与服务端校验链

`AssistantActionFeedback` 入参（仅做传输与交叉校验，**不作为落库事实源**）：`messageId`（非空 ≤64）、`sessionId`（UUID v4 格式，客户端生成的会话关联标识）、`actionType`（非空 ≤32）、`actionKey`（非空 ≤64）、`confirmed`（布尔，必填）、`result`（枚举四值 `opened/cancelled/failed/no-perm`）、`errorMsg`（≤500，可选）。

端点 `POST /apms/ai/rpa/action-feedback`（普通 JSON，同一 `@RequireAiPlugin("rpa")` 门控）按序执行，任一不过即拒绝、不写库：

| 步骤 | 校验 | 失败响应 |
|---|---|---|
| 1 | DTO 字段格式、result 枚举校验；决策一致性：`result=cancelled` 必须 `confirmed=false`，其余三值必须 `confirmed=true`（复用 `AiRequestException`） | 400 |
| 2 | 按 userId 独立限流（见下），先限流再查库 | 429 |
| 3 | `apms_assistant_log` 按 messageId 查原始消息（Mapper 新增 `selectByMessageId`，**只按主键 message_id 过滤、不带 status 条件**，processing 行同样可被查到） | 查无 → 404 |
| 4 | 原始消息 `user_id` == 当前登录 userId；不匹配与「查无」返回**完全相同**的 404，避免跨账号探测消息是否存在 | 404 |
| 5 | 原始消息 `session_id` 与入参 sessionId 一致 | 400 |
| 6 | 原始消息 `action_json` 非空，fastjson2 解析出 `type` 与语义键（本批即 `dialogKey`；`tabKey` 同快照保留）；本批反馈端点只受理 `openDialog`，navigate/highlight 不产生回执 | 无动作/类型不受理 → 400 |
| 7 | 解析出的 type/dialogKey 与入参 actionType/actionKey 交叉比对一致 | 400 |
| 8 | 幂等检查：该 messageId 已存在回执 → 直接返回成功，不二次插入、不更新 | 200（幂等） |

校验通过后组装落库行，**事实源全部来自服务端已持有的数据**：

- userId/userName ← `SecurityUtils.getLoginUser()`；
- actionJson/actionType/actionKey ← 步骤 3/6 查到的 `apms_assistant_log` 原始记录（action_json 原样存）；
- sessionId ← 原始消息审计行中的 `session_id`（**而非直接采用入参值**）；注意溯源：该值最初由客户端生成、经 `AssistantServiceImpl.validate()` 做 UUID v4 格式校验后写入消息审计，本端点只做「入参 == 审计行」的一致性比对；
- 仅 `confirmed`、`result`、`errorMsg` 取自客户端（confirmed 落库为 `'1'/'0'`），其中 confirmed/result 的合法组合已在步骤 1 与数据库 CHECK 双重约束；
- 唯一索引作为第二道防线：并发重复提交触发 `DuplicateKeyException` 时捕获并按幂等成功返回，不向客户端报错。

**sessionId 的安全定位（避免误读为鉴权依据）**：sessionId 是客户端生成的关联标识，服务端只校验格式、不赋予信任；本端点的安全不依赖它，真正依据是 ①服务端生成并唯一的 messageId、②登录态 userId 与消息归属校验（步骤 4）、③服务端 action_json 的动作交叉验证（步骤 6/7）。步骤 5 的 sessionId 一致性仅用于发现会话错配与异常客户端，不承担鉴权。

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

#### 5.3.4 SSE 审计两阶段状态机：持久化与完成态分离（竞态根因修复）

**缺陷事实（已核验 [AssistantStreamService.java](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/stream/AssistantStreamService.java) 当前代码）**：

1. M1 成功路径 `send(done)` → `doneSent=true` → `finishOnce(SUCCESS)`，审计在 done 之后，反馈可能先于审计到达而 404；
2. 上一版修订把 `finishOnce(SUCCESS)` 提到发送之前，但引入新问题：**SUCCESS 在 action/done 真正发出前就被 CAS 永久锁定**。若随后 send 抛 IOException 或 onTimeout 抢先，ABORTED/ERROR 的 CAS 必然失败，DB 永久记录 success 而流实际中断——状态语义失真；
3. `FinishResult.terminalWon` 没有被消费：超时回调赢得 CAS 后，工作线程仍可能继续 send action/done，不是完整的并发状态机；
4. `auditPersisted` 仅以「没抛异常」判定，未使用 Mapper 返回的影响行数；MyBatis `insert` 本就返回 int（[ApmsAssistantLogMapper](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/persistence/ApmsAssistantLogMapper.java) 现有签名），应以 rows>0 为准；
5. **JVM 状态与 DB 状态非原子（P1）**：两阶段版只在 JVM 内 CAS，DB 更新不检查返回值。CAS 成功后 `updateStatus` 失败/0 行时，JVM=SUCCESS、MySQL=processing、doneSent=false，onCompletion 的 ABORTED 又被 CAS 挡住——留下非崩溃导致的永久 processing 行；
6. **阶段二发送过程无状态检查点（P1）**：阶段一 CAS 只保护入口。onTimeout 在 delta 与 action 之间触发并把 DB 改成 ERROR 后，工作线程仍会继续发 action/done——DB=ERROR 而用户收到完整事件；
7. **补偿 insert 的唯一键竞争（P1）**：PENDING 阶段回调走「update 0 行 → insert 终态行」时，工作线程可能正插入 processing 行，两条 insert 撞 `uk_message_id`；唯一索引防住了重复行，但没人保证最终状态正确收敛。

> 三个 P1 同根：AtomicReference 与 MySQL 行是两个独立状态管理者，缺少「DB 条件更新参与终态竞争 + 线程间互斥 + 失败收敛」机制。

**核心思路：两个事实分离，且让数据库条件更新成为终态的唯一仲裁者**

- 事实 A「审计行已持久化」——由 insert rows>0 证明；
- 事实 B「SSE 流成功完成」——必须由**数据库条件更新返回 1 行**证明，JVM 的 AtomicReference 只做线程间短路标志，不充当事实源；
- 工作线程与三个容器回调（onCompletion/onError/onTimeout）通过 StreamContext 内的每流一把 `ReentrantLock terminalLock` 互斥，所有状态检查与转换都在锁内发生。

**Mapper 能力（[ApmsAssistantLogMapper](../../ruoyi-ai/src/main/java/com/ruoyi/ai/plugin/rpa/persistence/ApmsAssistantLogMapper.java) 新增两个方法）**：

```java
/** 条件更新：仅当当前 status 等于 expected 时才改，返回实际影响行数（0/1） */
int updateStatusIfCurrent(@Param("messageId") String messageId,
                          @Param("expected") String expected,
                          @Param("next") String next,
                          @Param("errorMsg") String errorMsg);
/** 按主键查（不带 status 条件，processing 行也能查到，供 §5.3.2 与补偿流程用） */
ApmsAssistantLog selectByMessageId(String messageId);
```

**状态枚举与流转（Terminal 增加唯一中间态 PROCESSING）**：

```
PENDING ──工作线程 insert processing(rows>0) + 锁内 CAS 赢──> PROCESSING
PROCESSING ──全部 send 成功 且 条件更新 processing->success 返回 1──> SUCCESS（随后才发 done）
PROCESSING ──send 抛 IOException/IllegalStateException──> ABORTED（条件更新 processing->aborted）
PENDING/PROCESSING ──onTimeout──> ERROR（条件更新；0 行走补偿 insert）
PENDING/PROCESSING ──onCompletion/onError（doneSent=false）──> ABORTED（条件更新；0 行走补偿 insert）
SUCCESS ──done 发送失败的极小窗口──> ABORTED（条件更新 success->aborted）
```

SUCCESS/ERROR/ABORTED 是终态，PROCESSING 是唯一中间态；任何终态转换都以「锁内 CAS + DB 条件更新 rows==1」双条件成立为准。

**阶段一：插入 processing 行并在锁内争夺流控制权**

```java
// insert 已返回 int；auditPersisted 判定从「无异常」改为 rows > 0
int rows = 0;
try { rows = assistantLogMapper.insert(processingRow); }
catch (DuplicateKeyException dup) {
    // 唯一键竞争：回调补偿 insert 可能先到（见 transitionTo）。重读判定，不抢写
    ApmsAssistantLog existing = assistantLogMapper.selectByMessageId(messageId);
    rows = (existing != null && "processing".equals(existing.getStatus())) ? 1 : 0;
}
catch (Throwable e) { log.error("[assistant] processing insert failed, messageId={}", messageId, e); }
boolean auditPersisted = rows > 0;

terminalLock.lock();
try {
    // 回调可能已抢先定终态；CAS 失败立即退出，工作线程不再发送任何事件
    if (!state.compareAndSet(Terminal.PENDING, Terminal.PROCESSING)) {
        return;
    }
} finally {
    terminalLock.unlock();
}
```

**阶段二：检查与发送同临界区的原子事件发送（修复 P1-2，回调夺权后立即停发）**

每个事件独立走一次 `sendIfAlive`：**状态检查与单次 send 在同一个 `terminalLock` 临界区内完成**，锁在 send 返回后才释放。锁从不跨事件、不跨退避 sleep 持有，因此不会退化为包住整条 SSE 流程的长锁：

```java
// 原子「检查 + 单事件发送」：返回 false 表示回调已取得终态控制权，工作线程必须立刻停止后续发送
boolean sendIfAlive(String event, Object payload) throws IOException {
    terminalLock.lock();
    try {
        if (state.get() != Terminal.PROCESSING) {
            return false;          // 终态已定，本事件及后续事件一律不发
        }
        send(emitter, event, payload);   // 持锁发送：回调无法在检查与发送之间插入
        return true;
    } finally {
        terminalLock.unlock();
    }
}

if (!sendIfAlive("meta", meta(messageId))) return;
if (!sendIfAlive("delta", single("text", reply.getAnswer()))) return;

if (action != null && (!openDialog || auditPersisted)) {
    if (!sendIfAlive("action", action)) return;     // 受控动作只在这里发出
} else if (openDialog && !auditPersisted) {
    if (!sendIfAlive("delta", single("text", "…受控打开动作已暂停，可手动进入页面操作…"))) return;
}
// done 移到阶段三 DB 成功收敛之后、同样持锁发送，见下
```

- 旧写法 `alive()` 只锁检查、返回即释放，check 与 send 之间存在窗口：回调可在该窗口夺锁定 ERROR，工作线程仍把 action 发出，违反 I3。`sendIfAlive` 把两者收进同一临界区后，回调在 send 持锁期间只能阻塞等待，**状态翻转最早发生在本次 send 返回之后**——所以任何已发出的事件在发出瞬间状态必为 PROCESSING（合法），终态（ERROR/ABORTED）确定后零事件流出，含文本 delta；
- 持锁范围仅一次 SSE 事件写入，阻塞回调的时间上界就是单次 send 耗时；心跳不是业务事件，维持既有发送路径、不经此 helper，不会因锁竞争受影响；
- send 本身抛 IOException/IllegalStateException 时 `finally` 先释放锁，异常再由外层 catch 进入阶段三的 ABORTED 收敛，无锁泄漏。

**阶段三：DB 条件更新仲裁终态，done 必须在仲裁成功后发送（修复 P1-1）**

收敛序列整体在 `terminalLock` 内与回调互斥；**DB 先行、JVM 跟随**，重试时重新获锁并复查 JVM 状态：

```java
boolean dbSuccess = false;
RuntimeException lastError = null;
for (int attempt = 1; attempt <= 3 && !dbSuccess; attempt++) {
    terminalLock.lock();
    try {
        if (state.get() != Terminal.PROCESSING) {
            return;  // 回调已夺权终态，工作线程放弃收敛、不再发 done
        }
        try {
            // DB 条件更新是终态唯一仲裁：异常必须在循环内接住，绝不能逃逸出循环，
            // 更不能在 rows!=1 时先行翻转 JVM 状态
            int n = assistantLogMapper.updateStatusIfCurrent(messageId, "processing", "success", null);
            if (n == 1) {
                dbSuccess = true;                      // DB 仲裁成功
                state.set(Terminal.SUCCESS);          // JVM 跟随，不反过来主导
            }
            // n==0：行已被他处改状态（理论上锁内不应发生），落入退避后下轮复查
        } catch (RuntimeException dbEx) {
            lastError = dbEx;                          // 连接抖动/死锁等：保持待收敛态，锁外退避重试
        }
    } finally {
        terminalLock.unlock();
    }
    if (!dbSuccess) sleepBackoff(attempt);        // 50ms/200ms/500ms，锁外等待不堵回调
}

if (!dbSuccess) {
    // 3 次均 0 行或抛异常，DB 持续不可收敛：
    // 1) 不发 done、不置 doneSent，best-effort 发 error 事件；
    // 2) JVM 保持 PROCESSING，由 onTimeout/onCompletion 回调继续收敛；
    // 3) 行留 processing，打监控点 assistant.audit.converge.fail（与回调侧同一指标），交识别 SQL 巡检（配套规则 7）
    log.error("[assistant] cannot converge to success, messageId={}", messageId, lastError);
    safeSendError(emitter);
    return;
}

// DB 已确认 success，done 才允许发出（同一把锁保证期间回调无法插入）
terminalLock.lock();
try {
    send(emitter, "done", single("finishReason", "stop"));
    doneSent.set(true);
    emitter.complete();
}
catch (IOException | IllegalStateException doneFail) {
    // 极小窗口：success 已落库但 done 发送失败，条件更新 success -> aborted 如实纠正
    assistantLogMapper.updateStatusIfCurrent(messageId, "success", "aborted", "done-send-failed");
    state.set(Terminal.ABORTED);
}
finally {
    terminalLock.unlock();
}
```

```java
catch (IOException | IllegalStateException e) {
    // 业务事件发送中断：锁内 CAS + DB 条件更新 processing -> aborted；rows!=1 说明回调已收敛，不抢写
    terminalLock.lock();
    try {
        if (state.compareAndSet(Terminal.PROCESSING, Terminal.ABORTED)) {
            assistantLogMapper.updateStatusIfCurrent(messageId, "processing", "aborted", "client-disconnected");
        }
    } finally { terminalLock.unlock(); }
}
```

收敛失败纪律（工作线程与 `transitionTo` 回调共用同一套）：重试只覆盖瞬时连接抖动与死锁（3 次、50/200/500ms 锁外退避，重试前重新获锁复查）；条件更新返回 0 行不视为异常但同样进入复查循环；3 次仍失败则 `log.error`（携带 lastError）并打监控点（metric `assistant.audit.converge.fail`），不无限重试、不吞为成功、不伪造 done。

**回调侧统一入口 `transitionTo(target, errorMsg)`（替代原 finishOnce 的回调职责）**

以 `terminalLock` 与工作线程的 `sendIfAlive` 原子发送/收敛序列互斥：CAS 与每次 DB 写都在锁内，仅重试退避在锁外（见步骤 5）：

1. 锁内 CAS：`PENDING/PROCESSING -> target`，失败说明终态已定，直接返回（首个终态胜出，唯一记录）；
2. 先尝试条件更新（覆盖 processing 行已存在的常态）：`updateStatusIfCurrent(messageId, 'processing', target, errorMsg)`，rows==1 即完成；
3. rows==0 说明行还不存在（PENDING 阶段就断连/超时），执行**补偿 insert 终态行**（answer/actionJson 可能为空，如实落库）；
4. **补偿 insert 撞 `DuplicateKeyException`（修复 P1-3）**：说明工作线程的 processing insert 已抢先提交。不重试盲插，改为 `selectByMessageId` 重读：
   - 行仍是 processing → 再执行一次 `updateStatusIfCurrent(processing -> target)`，rows==1 收敛完成；
   - 行已是终态 → 首个终态胜出，当前回调放弃，不覆盖；
5. **回调侧 DB 写异常同样有限重试（与工作线程对称，修复 P1-1 的回调路径）**：步骤 2/4 的条件 update、补偿 insert、重读遇到连接抖动/死锁等瞬时 RuntimeException 时，按 3 次、50/200/500ms **锁外退避**重试——重试前释放并重新获取 `terminalLock` 复查；JVM 终态 CAS 已在步骤 1 胜出，工作线程无法把状态翻回，重试期间它只会在 `sendIfAlive` 锁内检查时读到非 PROCESSING 而停发；3 次仍失败则 log.error + 监控点 `assistant.audit.converge.fail`，行保留 processing 由识别 SQL 兜底——此时 I3 已由 JVM 终态保证（不再发业务事件），残留行仅影响统计口径且可观测；
6. `onCompletion` 仍保留 `doneSent` 前置判断；`onTimeout→ERROR`、`onError/onCompletion→ABORTED` 的映射不变；
7. 工作线程 catch Throwable（provider 等内部异常）走同一入口落 ERROR，再 best-effort 发 error 事件。

**不变式（可直接作为代码评审检查项）**：

- I1：终态仲裁方向不对称且无危险组合——SUCCESS 严格 DB 先行，JVM 只在条件更新 rows==1 后才允许进入；ERROR/ABORTED 允许 JVM 先行（保守止发），但 transitionTo 必须以有限重试把 DB 收敛到同一终态，重试耗尽则行留 processing 并打 `assistant.audit.converge.fail`。任何路径都不允许出现「JVM=SUCCESS 而 DB 非 success」；
- I2：`uk_message_id` 保证一消息一行；所有写路径（insert/补偿 insert/条件 update）对重复键与 0 行都有显式分支，无吞异常；
- I3：每个业务事件的「状态检查 + send」在同一把 `terminalLock` 临界区内完成（done 为 DB 确认 success 后的锁内发送），不存在检查通过后、发送前被回调夺权的窗口；终态已定后不可能再发任何业务事件（含文本 delta）。

配套规则与正确性论证：

1. **DB 是终态唯一仲裁者**：SUCCESS 必须由 `processing->success` 条件更新 rows==1 证明，修复 P1-1；更新失败走有限重试与告警，绝不 JVM 单方面宣布成功；
2. **检查与发送原子化 + 锁互斥**：每事件的状态检查与 send 在同一临界区，回调夺权最早只能在本次 send 返回、锁释放后发生；工作线程在下一事件的锁内检查必然发现状态已变并停发，ERROR/ABORTED 后零业务事件流出，修复 P1-2；
3. **补偿流程可收敛**：重复键重读 + 条件更新，保证唯一一行的最终 status 是首个胜出的终态，修复 P1-3；
4. **auditPersisted 以 rows>0 判定**：insert 异常或 0 行都视为未持久化，openDialog 抑制逻辑不建立在「无异常」的弱判定上；
5. **happens-before 仍成立且更强**：能下发的 openDialog，其 processing 行已提交；反馈校验链（§5.3.2）只校验行存在/归属/session/action_json、不依赖 status，processing 窗口内到达的反馈仍正确；done 发出时行必已 success；
6. **openDialog 抑制语义不变**：auditPersisted=false 时不发 action，前端无按钮即无回执，404 死局仍被源头拦截；
7. **processing 残留的两类来源都可观测**：JVM 崩溃（来不及更新）与 DB 收敛失败（已打 `assistant.audit.converge.fail` 监控点）。不做自动清理（无法区分存活长请求，SSE 上限 180s），统一用识别 SQL（`WHERE status='processing' AND create_time < NOW() - INTERVAL 10 MINUTE`）人工/巡检处理，补丁注释写明；
8. 心跳、SseEmitter 180s 超时、`message_id` 唯一索引、前端协议均不动；`doneSent` 语义收敛为「done 已真实发送」。

**SQL 联动（并入本批补丁，§5.3.1）**：processing 必须进入 M1 既有表的 CHECK 白名单，否则 insert 被拒。补丁以 information_schema 守卫幂等放宽约束：

```sql
-- 仅当现有 CHECK 未包含 processing 时执行（MySQL 8.0.16+，CHECK_CONSTRAINTS.CHECK_CLAUSE 可见）
SET @need := (SELECT COUNT(1) FROM information_schema.CHECK_CONSTRAINTS
               WHERE constraint_schema = DATABASE()
                 AND table_name = 'apms_assistant_log'
                 AND constraint_name = 'chk_assistant_status'
                 AND CHECK_CLAUSE NOT LIKE '%processing%');
SET @ddl := IF(@need = 1,
  'ALTER TABLE apms_assistant_log DROP CHECK chk_assistant_status, ADD CONSTRAINT chk_assistant_status CHECK (status IN (''success'',''error'',''aborted'',''processing''))',
  'SELECT ''chk_assistant_status already includes processing, skipped'' AS msg');
PREPARE stmt FROM @ddl; EXECUTE stmt; DEALLOCATE PREPARE stmt;
```

### 5.4 审计可信边界（必须随表一起交付的语义约定）

本批有两张审计表，证据效力不同，任何合规解读都不能混用：

| 表 | 能证明 | 不能证明 |
|---|---|---|
| `apms_assistant_log`（M1 已有） | 服务端在某时向某登录用户真实下发了某条回答与某个动作（action_json 服务端生成） | 用户是否看到、是否执行 |
| `apms_assistant_action_log`（本批） | 该用户的客户端针对一条**经服务端验证确实下发过**的动作，上报了某个执行结果及时间 | 浏览器真的打开了弹窗、用户真的填了表单、业务数据真的发生了变化 |

要点：

1. 客户端回执本质上可被持有合法会话的用户伪造——5.3.2 的校验能证明「这个动作确实下发给了这个用户」，不能证明 UI 真实完成；表注释与字段注释已写明「客户端回执」。
2. M3 不自动提交任何写操作，所有真实业务写入（新建运动员、导入成绩等）仍由用户在弹窗内手动触发，其权威审计是业务接口既有的操作日志（`sys_oper_log`）与业务数据本身；合规追溯需两表 JOIN，以业务写入日志为准。
3. **字段溯源如实标注**：两表的 `session_id` 原始值都由客户端生成、服务端仅做 UUID v4 格式校验后保存，属于关联标识而非信任凭证；安全依据是服务端生成的 messageId、登录态 userId 归属校验与 action_json 交叉验证，审计解读不得把 sessionId 当作服务端签发的身份证据。
4. `confirmed` 与 `result` 是两个维度：统计「用户确认次数」用 confirmed=1，统计「实际打开成功」必须用 result='opened'；禁止用确认数代替成功数，`no-perm/failed` 行同样 confirmed=1 但弹窗并未打开。
5. 因此本批不新增任何「自动执行成功」口径的状态文案，前端状态只描述客户端本地结果，且终态字符串与库内 result 逐字一致。
6. 前端 `interrupted`（执行中刷新）**不产生任何服务端记录**：结果未知即不回执，action_log 中没有也不应该有对应行；统计时该消息只在消息审计表中存在，不得按成功或失败推断。
7. 审计 insert 失败时被抑制的 openDialog（§5.3.4）：消息审计表无该 messageId 行、action_log 也必然无行，前端只收到文字指引；两表 JOIN 不到回执是预期行为而非数据缺失。
8. **待发队列是 best-effort 而非可靠投递**：sessionStorage 随标签页销毁、FIFO 溢出、401/登出清理、存储不可用都会导致回执缺失；action_log 允许少量缺行，统计口径需容忍。需要逐条可靠追溯动作的诉求不成立——权威证据在业务库与 sys_oper_log，本批不为此建设服务端消息可靠投递系统。
9. **processing 是瞬态而非业务结论**：`apms_assistant_log.status=processing` 只表示流尚未走完终态收敛；SUCCESS（由条件更新 rows==1 落库）才是完整送达的证据，ABORTED/ERROR 表示中断/故障。processing 残留行来源有二——JVM 崩溃与 DB 收敛失败（后者伴随 `assistant.audit.converge.fail` 监控点）；统计完成率时必须排除，不能按成功计。

### 5.5 不做的后端改动

- 心跳、SseEmitter 180s 超时、`message_id` 唯一索引、事件协议、帧格式、线程池均不动；
- `apms_assistant_log` 表结构不改列，仅：①Mapper 增加只读 `selectByMessageId` 与条件更新 `updateStatusIfCurrent`（带 expected 状态，返回 0/1）；②CHECK 约束经补丁幂等放宽为四状态（§5.3.4 SQL 联动）；
- SSE 流服务改动限定在 §5.3.4：Terminal 增 PROCESSING、StreamContext 增 terminalLock、insert/条件 update 两阶段持久化、发送检查点、`transitionTo` 回调统一入口（含重复键补偿）、openDialog 抑制规则；
- 不新增权限点、不新增菜单；provider 字段仍为 `pseudo`，meta.version 保持 `v1`（纯增量协议，无破坏）。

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
   - 落为锁定态（opened/cancelled/failed/no-perm/navigated/highlighted/interrupted）的动作经 `isActionFinished()` 判定为已锁定，空态/awaiting-confirm/running 不锁定；
   - 旧形态存储（无 sessionId、消息无 actionState/messageId）可正常加载并按规则回落，不抛错；
   - owner 不匹配仍丢弃整个会话；
   - **running 恢复映射**：存储中 actionState=running 的消息经 initialize 后在内存变为 interrupted、按钮锁定、无反馈 payload 产生、不自动重放；再次 persist 后存储落为 interrupted；
   - **写入时机**：以存储写入 spy 断言转换顺序——running 先于执行器调用落盘，四个终态/导航终态均在转换当次同步落盘，不存在「状态已变但存储未写」的窗口；
   - **持久化闸门**：打桩让 sessionStorage.setItem 抛异常——openDialog 的 running persist 返回 false 时执行器零调用、消息落 failed 且产生 `result='failed'` 回执；navigate 同条件下仍执行（runAction 被调用）仅 warn；恢复 setItem 后 openDialog 可正常执行；
6. **回执枚举一致性（纯函数桩测）**：四种合法组合（false+cancelled、true+opened、true+no-perm、true+failed）通过校验；`false+opened`、`true+cancelled` 等非法组合被拒；result 仅接受四值枚举；
7. **反馈重试与待发队列（桩内挂内存版 sessionStorage + axios 打桩）**：
   - 400 不重试、404/429/5xx/网络错误按 300ms→1s→3s 重试至多 3 次（用假定时器快进，不真实等待）；
   - 重试耗尽后回执进入待发队列，面板重开/initialize 时冲刷成功出队；
   - 队列上限 10 条 FIFO 溢出丢弃最旧并 warn、owner 不匹配丢弃、登出/401 清理（401 条目不入队）；
   - 断言队列定位为 best-effort：代码中不存在「必达/绝不丢弃」语义，存储写失败路径只 warn 不抛；
   - demo 模式下反馈零网络且不产生待发条目。

### 6.3 验证门禁（不使用无头浏览器）

- `node .trae/demo-tests/assistant.mjs` 全绿；
- `npm run build:ai` 与 `npm run build:standard` 均成功；standard dist 自检 `apms/ai/rpa` 零命中、edition.txt 正确；
- GetDiagnostics 0 错误；后端 `mvn clean package`（或按 dev 热重启流程 install）编译通过；
- 反馈端点校验链由用户在 dev 环境用真实登录态手工验收（curl/前端均可），至少覆盖：
  1. 正常回执：先经 chat 取得真实 messageId，分别走「确认成功」「取消」两条路径 → 两表各一条、action_log 的 action_json 与消息审计一致，confirmed/result 分别为 `1/opened`、`0/cancelled`；
  2. 伪造 messageId（不存在）→ 404；伪造为**他人消息**的 messageId → 同样 404（响应不可区分）；
  3. sessionId 不一致、actionType/actionKey 与原始 action_json 不符 → 400 且无新增行；
  4. 决策组合非法（`confirmed=false` 却给 `result=opened`、`confirmed=1` 却给 `result=cancelled`、或 result 传已废弃的 `confirmed`）→ 400 且无新增行；
  5. 同一 messageId 重复反馈 → 仅一行、第二次幂等 200；
  6. 超限连打 → 429；额度隔离验收：连打反馈至 429 后，chat 接口仍可正常返回（两套 Redis key 互不占用），反之亦然；
  7. 无权限账号触发动作时回执落 `confirmed=1, result='no-perm'`（可通过收回权限点模拟），与 failed 行可区分；
  8. **竞态时序验收**：正常 chat 后立即（最快手速）确认动作，反馈首次请求即 200——可在 `apms_assistant_log` 与 `apms_assistant_action_log` 对照 create_time 验证审计行先于/同时于 done 到达；另用网络节流（Slow 3G）重复 5 轮不出现 404 落库失败；
  9. 模拟瞬时 5xx（临时停服或打桩）后恢复：回执经重试或待发队列在**同一登录态内**最终落库；同时验证 best-effort 边界——登出/401 时队列被清理且无报错、队列超 10 条溢出仅 warn；
  10. **审计 insert 故障降级（打桩让 ApmsAssistantLogMapper.insert 抛异常或返回 0）**：openDialog 意图的回答正常返回、**无 action 事件**（无确认按钮），尾部出现动作暂停指引；navigate 意图仍正常下发导航动作；恢复后新一轮 openDialog 恢复正常；action_log 中无故障期间 messageId 的任何行；
  11. **两阶段状态机并发验收**：
      - 正常完成：消息审计行先 processing 后 success，全程无 aborted 残留；
      - 发送中断连（action/done 发送前断开连接）：行最终为 aborted，不出现 success；
      - 触发 180s 超时：行最终为 error（TIMEOUT），工作线程不再补发 action/done（查访问日志无后续事件）；
      - 模拟 JVM 中断后重放：手工把一行留置 processing，用识别 SQL 可查出；重跑补丁 CHECK 放宽语句幂等无副作用；
      - **P1-1 收敛失败**：打桩让 `updateStatusIfCurrent` 连续抛异常 3 次——不发 done、JVM 不进 SUCCESS、监控点 `assistant.audit.converge.fail` 触发、行留 processing；恢复后下一轮消息正常；
      - **P1-2 检查点**：在 delta 与 action 之间人工触发 onTimeout（测试钩子）——DB 落 error，前端收不到 action/done；另在某次 send 持锁期间触发 onTimeout——回调阻塞至该 send 返回后才翻 ERROR，该事件发出瞬间状态仍为 processing，其后零事件（含 delta）流出，验证检查与发送的原子性；
      - **P1-3 补偿竞争**：并发调度「PENDING 断连回调」与「processing insert」重复 20 轮——每轮最终恰一行、状态为首个胜出终态，无 DuplicateKey 逃逸到外层、无 processing 残留；
      - **回调侧重试对称**：打桩让 onTimeout 路径的 `updateStatusIfCurrent` 前两次抛瞬时 RuntimeException、第三次恢复——行最终为 error、无 processing 残留，`assistant.audit.converge.fail` 未计成功路径、重试期间工作线程无 action/done 流出；再打桩连续 3 次失败——JVM 已 ERROR、行留 processing、监控点 +1，识别 SQL 可查出；
  12. **执行中刷新**：点「确认执行」后在 running 期间立即刷新，恢复后该动作显示「执行中断」且按钮锁定、不可重放；`apms_assistant_action_log` 无该 messageId 的回执行；再次刷新状态不变；
  13. **写入时机抽查**：DevTools 中在 running/opened/cancelled 各转换断点检查 sessionStorage，确认每次转换当次已落盘，无滞后；
  14. **存储故障闸门（DevTools 用站点设置禁用存储或打桩配额溢出）**：openDialog 确认后不打开弹窗、面板提示动作未执行、当前会话内消息状态为 failed；navigate 仍可正常跳转；故障期间刷新会回到 awaiting-confirm（failed 同样无法落盘），此时重试是安全的——闸门保证过弹窗从未被打开；恢复存储后新一轮动作全程正常；
- SQL 补丁执行验收（用户本人执行时）：
  1. 先跑版本守卫段，确认输出 `mysql >= 8.0.16, CHECK enforced` 与实际 `VERSION()`；
  2. 建表后查 `information_schema.CHECK_CONSTRAINTS`（WHERE constraint_schema=DATABASE() AND table_name='apms_assistant_action_log'）确认三条 CHECK 已注册；
  3. 手工尝试插入非法组合 `(confirmed='1', result='cancelled')` 与 `(confirmed='0', result='opened')`，均被 CHECK 拒绝（errno 3819），合法四组合可插入后清理；
  4. 查 `apms_assistant_log` 的 `chk_assistant_status` 的 CHECK_CLAUSE 已含 `processing`；手工插一条 status=processing 的行成功、插 status=unknown 被拒，验证后清理；重跑整个补丁确认两段 ALTER/建表均幂等跳过；
- 页面视觉与真机交互由用户在浏览器自行验收（含 H5 底部面板内联确认条、弹窗 append-to-body 层级）。

### 6.4 2026-12-19 已执行的运行态验收

环境：本地 MySQL 8.0.46 / Redis 7.2.5 健康；后端 `APP_EDITION=ai` + 最新 `apms.jar`（8080，管理端口 8081），前端 `npm run dev:ai`（5173）；真实登录用户 `super`（userId=100）。未连接/查询数据库，审计写入以 MyBatis 日志和接口响应为证据。

| 用例 | 结果与证据 |
|---|---|
| AI 门控 | `/apms/ai/features` 返回 `edition=ai`、`rpa.enabled=true`；8081 健康检查 `components.ai.details.edition=ai`、plugins=`rpa`。standard 后端下同接口为 No static resource、助手隐藏，确认验收必须双 AI 启动 |
| SSE 正常完成 | 原始 fetch 流依次收到 `meta/delta/action/done`，576ms 正常 EOF、`readError=null`；审计 `processing` insert=1、`processing->success` update=1；修复后 ASYNC Access Denied=0 |
| 新增运动员取消 | 确认条文案「确认后为你打开弹窗，不会自动提交」；点击取消后显示「已取消」，本地 `actionState=cancelled`，服务端真实 insert 回执（`confirmed=0/result=cancelled`），无待发队列 |
| 新增运动员确认 | 点击确认后仅打开「新建运动员档案」空表单（姓名/性别/出生日期/主属队伍等），无 prefill、无提交；状态 `opened`，真实回执 insert，无待发队列 |
| 测试结果批量导入 | 「怎么导入测试成绩」确认后 URL 为 `/testings/dispatch?tab=result`，打开「测试成绩批量导入」弹窗；需手选关联任务、仅上传 xlsx，未上传/解析/提交；状态 `opened`，`action_key=result-import-dialog`，真实回执 insert |
| 刷新终态恢复 | 重载后历史动作显示「已打开」且按钮 disabled，不重复执行；另一 running 快照刷新后显示「执行中断」且 disabled、不重放、无新回执（存储保留 running 直到下一次 persist 为既定行为） |
| 存储故障闸门 | 仅对 `apms_assistant_session` 注入 `setItem` 配额异常后确认：执行器零调用、无可见业务弹窗，状态 `failed` + `actionError=state-persist-unavailable`，显示本地状态不可用提示；恢复原型后无残留影响 |
| 回执幂等/校验 | 已存在的 cancelled/opened 重放均 200；`true+cancelled`、错误 sessionId、错误 actionKey、非法 sessionId、缺 confirmed 均 400；不存在 messageId 为 404「消息不存在」。日志确认前三者先查源消息且未产生第二次 insert |
| 限流与额度隔离 | 使用随机不存在 messageId 探测：前 60 次均 404（不产生回执行），第 61 次 429；随后 chat 仍 200 且完整收到 `meta/done`，证明 `assistant:feedback` 与 `assistant` 两套计数独立。探测后需等 60s 窗口恢复，不影响 chat |
| 权限回退与 no-perm | Java 规则探针：`athlete:add`/`testResult:add` 缺失时两意图均回退 `navigate`，无 allowedPath 时不下发动作；真实页面在确认前临时移除当前用户 `athlete:add`，点击确认后零弹窗、`actionState=no-perm`、持久化一致、后端回执 insert 成功且队列无残留。普通取消复测亦成功 insert |
| 跨用户 404 契约 | `OwnershipProbe` 以 `userId=103` 访问 `userId=100` 的源消息：真实 `AssistantServiceImpl` 在动作表查询前抛 `404 消息不存在`，无 insert；与“消息不存在”不可区分。跨账号在途动作误报缝隙已修复，见修订 23 |
| 自动化回归 | `node .trae/demo-tests/assistant.mjs`：29 项通过（reactive effect、跨账号在途确认/取消/落盘失败、同账号清空审计、no-perm 契约）；`npm run build:ai`、`npm run build:standard` 成功，standard 产物对 `apms/ai/rpa`、`action-feedback`、两 dialogKey 零命中；`mvn clean package -DskipTests` 成功；`git diff --check` 与文档命名校验通过 |

**尚未覆盖**：使用真实专岗账号（medic/tester/coach）完成登录的端到端权限矩阵——本轮仅用权限快照、当前账号权限撤销与服务层跨用户探针替代，未获取/猜测专岗密码，也未修改账号角色；§6.3-8 慢网 5 轮；§6.3-9 瞬时 5xx 后真实重试/队列落库；§6.3-10/11 的 Mapper 故障注入、onTimeout/断连/补偿 insert 20 轮并发、收敛失败告警等专项；§6.3 SQL 负向 CHECK 探针（用户已核对定义与表结构，但未执行非法插入）；H5/真机视觉。上述专项需要测试钩子、可控异常或第二个低权限账号，不能由普通页面点击替代，故不得标记为全部验收完成。

---

## 七、文件变更清单

**后端（ruoyi-ai 10 项 + ruoyi-framework 1 项）**

1. `domain/assistant/AssistantAction.java`：新增 dialogKey/tabKey/confirm 三字段（无载荷类）
2. `service/PseudoAssistantProvider.java`：两意图动作构建与无权限回退
3. `domain/assistant/AssistantActionFeedback.java`：反馈请求 DTO（新，仅传输/交叉校验用；含 confirmed 布尔与 result 四值枚举）
4. `domain/ApmsAssistantActionLog.java`：动作回执域对象（新，confirmed/result 两字段）
5. `persistence/ApmsAssistantActionLogMapper.java` + `resources/mapper/rpa/ApmsAssistantActionLogMapper.xml`（新，insert/幂等查询）；既有 `ApmsAssistantLogMapper(.xml)` 增加 `selectByMessageId`（不带 status 条件）与 `updateStatusIfCurrent`（expected 条件更新，返回 0/1）
6. `web/RpaAssistantController.java`：新增 `/action-feedback` 端点，编排 §5.3.2 八步校验链
7. `service/IAssistantService.java` + `impl/AssistantServiceImpl.java`：反馈 DTO 校验与 action_json 解析比对逻辑
8. `ratelimit/AssistantRateLimiter.java`：新增 `check(namespace, userId, count, seconds)` 重载与 `NS_FEEDBACK` 常量；旧 `check(userId, count, seconds)` 保留并委托，chat 的 key 与行为不变
9. `stream/AssistantStreamService.java`：Terminal 增 PROCESSING、StreamContext 增 terminalLock；两阶段状态机——insert(rows>0，含 DuplicateKey 重读) → 锁内检查点发送 → DB 条件更新仲裁（3 次锁外退避重试，rows==1 才发 done）；`transitionTo` 锁内统一回调（条件 update + 补偿 insert 重复键重读收敛）；openDialog 抑制保留；事件协议与线程池不动
10. `patches/patch-1.0-261219094343.sql`：版本守卫 + 新表 DDL（完整组合枚举 CHECK 三条、uk_message_id）+ 幂等放宽 `apms_assistant_log` 的 chk_assistant_status 加入 processing（用户已在 dev 执行）
11. `ruoyi-framework/.../JwtAuthenticationTokenFilter.java`（运行验收新增）：`shouldNotFilterAsyncDispatch()` 返回 false，修复 SSE ASYNC 二次分派匿名拒绝导致连接不关闭

**前端（12 项）**

1. `src/ai/plugins/rpa/actionRegistry.js`（新）
2. `src/ai/index.js`、`src/ai-stub/index.js`：透出注册 API，空桩同形
3. `assistantActions.js`：`runOpenDialog` 序列、页签白名单、`isActionFinished()` 锁定集合（含 interrupted）与纯函数
4. `assistantSession.js`：payload v2——持久化 sessionId/actionState/messageId，load 返回形态改 `{ sessionId, messages }`，兼容旧 payload；`saveAssistantSession` 改返回 boolean；另增待发反馈队列（独立 storage 键、owner 校验、上限 10、FIFO）
5. `assistantStore.js`：确认/取消/执行状态机（含终态守卫）、`setActionState()` 统一转换入口并返回 persist 结果（赋值即 persist，running 先落盘后执行；openDialog 落盘失败中止、navigate 放行）、initialize 将 running 映射为 interrupted、反馈上报与待发队列冲刷；`send()` 在 push 后使用 reactive proxy，保证 SSE 动作变更驱动渲染（修订 22）
6. `AssistantMessage.vue`：内联确认条、锁定态按钮禁用与状态文案（含「执行中断」）
7. `assistantClient.js`：`postActionFeedback`（demo 短路；缺 messageId 的历史消息跳过上报；400 不重试、404/429/5xx/网络错误有界退避重试 3 次）
8. `assistantDemo.js`：新动作同构
9. `views/apms/athlete/index.vue`、`views/apms/dispatch/index.vue`、`views/apms/testResult/index.vue`：注册/注销
10. `.trae/demo-tests/assistant.mjs`：新增用例（持久化往返、写入时机 spy、running→interrupted 恢复、重试分类、待发队列、SSE reactive effect 失效回归、跨账号在途动作隔离、同账号清空审计、no-perm 契约，共 29 项）
11. `.trae/INDEX.md`：登记本文档入口

---

## 八、风险与对策

| 风险 | 对策 |
|---|---|
| **done 先于消息审计落库，回执 404 导致审计永久丢失（竞态）** | 两阶段状态机：processing 行先于事件发送（§5.3.4），同一 TCP 连接 happens-before 结构性消除窗口；客户端 best-effort 重试 + 待发队列覆盖同登录态临时故障 |
| **SUCCESS 在发送完成前被 CAS 锁死，断连/超时后 DB 仍记 success；terminalWon 被忽略** | DB 条件更新 `WHERE status=expected` 成为唯一终态仲裁，rows==1 才允许 JVM 进 SUCCESS、才发 done；失败有限重试并打 `assistant.audit.converge.fail`，不伪造成功（§5.3.4 不变式 I1） |
| 回调夺权后工作线程继续发 action/done | 每流一把 terminalLock，每事件的 PROCESSING 检查与单次 send 在同一临界区（`sendIfAlive`），回调在 send 持锁期间只能等待、锁释放后才能翻终态；终态后零业务事件流出（不变式 I3） |
| 补偿 insert 撞 uk_message_id，终态无人收敛 | 捕获 DuplicateKey 后重读：processing 则条件更新到目标终态，已终态则首个胜出放弃；20 轮并发验收保证恰一行（不变式 I2） |
| JVM 崩溃留下 processing 残留行 | 不自动清理（避免误杀存活请求）；区分两类来源（崩溃/收敛失败告警），提供 10 分钟阈值识别 SQL；统计口径排除 processing（§5.4 要点 9） |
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
| CHECK 约束单向蕴含漏放 `(1,cancelled)` 非法组合 | 改为完整合法组合枚举（0,cancelled）/（1,opened/failed/no-perm），与 DTO 校验、前端状态机三处同源；桩测与 SQL 手工插入双向验证 |
| MySQL < 8.0.16 不强制执行 CHECK，第二道防线静默失效 | 补丁前置版本守卫（PREPARE 哨兵表，不达标 errno 1146 中止建表）；应用层 DTO 校验不依赖 DB 特性，是任何版本下的主防线；部署日志回显 VERSION() |
| 跨账号探测消息存在性 | 「查无」与「非本人」返回完全相同的 404 响应，不泄露差异 |
| 审计表被误读为「操作真实完成」的证据 | §5.4 可信边界写明回执语义；表/字段注释标注「客户端回执」；真实写入以 sys_oper_log 与业务数据为准 |
| 二次确认做成双层弹窗 | 强制面板内联确认条，禁止 ElMessageBox/新 dialog |
| 刷新后动作终态丢失、可重复执行（M1 既有缺陷） | payload v2 持久化 sessionId/actionState/messageId；恢复即还原终态；store 入口终态守卫 + UI disabled 双保险；桩测覆盖往返 |
| 状态转换与落盘之间存在刷新窗口，running 被误恢复成可执行态 | 每次转换经 `setActionState()` 同步 persist，running 先落盘后执行；initialize 将残留 running 映射为 interrupted：锁定、不重放、不冒充结果回执 |
| persist 失败仍执行 openDialog，刷新后 awaiting-confirm 复活导致重复触发 | 分级闸门：openDialog 的 running 落盘失败即中止执行、落 failed 并回执，弹窗保证从未打开；navigate 只读无副作用，放行但不承诺刷新锁定；saveAssistantSession 返回 boolean 支撑闸门判断 |
| interrupted 被误当成功/失败写入审计 | interrupted 仅前端内部态，不进 DB 枚举、不产生反馈、不入待发队列；§5.4 明确其无服务端记录 |
| 反馈审计关联到刷新后的新会话 | 会话 ID 随存储还原，反馈取消息原属 sessionId/messageId；无 messageId 的旧消息跳过上报 |
| 401 入队与登出清理互相矛盾 | 明确 401 不重试不入队：401 必然走登出清理，队列只在同一登录态内有效；§4.6 生命周期单一规则 |
| sessionStorage 队列被误当可靠投递（关页/溢出/清数据丢回执） | 定位为 best-effort 辅助统计，§4.6 列明四类已知丢失且不补偿；§5.4 要点 8 声明 action_log 允许缺行，权威证据归业务库/sys_oper_log；不建设服务端可靠投递 |
| 演示模式发真实请求 | feedback 与 chat/capabilities 同规则，isDemoMode 前置短路；桩测断言零网络 |
| 弹窗层级被助手面板遮挡 | 成功执行即收起面板；两个目标弹窗均 append-to-body（实施时核验 ImportPreviewDialog） |
| M4 协议返工 | 语义键稳定即未来工具名、处理器只打开不写入；模型层只替换 Provider，动作目录与执行器不动；入参 schema 留待第二批按真实消费者设计 |

---

## 九、后续批次（不在本次范围）

- 第二批：`requestExport` 受控导出、combo-dispatch 页签切换；运动员上下文弹窗（如运动员维度成绩录入）落地时**才首次引入** prefill 可选字段（含 athleteId）与 actionRegistry 的 payload 形参，届时同步扩展协议表、DTO 与桩测，保持向后兼容；
- M2：只读数据问答（注意 `@DataScope` 必须在请求线程预取）；
- M4：`AgentAssistantProvider` 接公有云 LLM（function-calling 工具目录直接复用本文语义键），后续切机密推理 API。
