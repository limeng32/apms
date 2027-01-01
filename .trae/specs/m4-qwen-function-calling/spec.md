# M4：接入 Qwen 公有云模型与受控 function-calling

## 背景与问题

APMS RPA 助手当前由 `PseudoAssistantProvider` 以关键词和固定模板生成回答与动作，无法理解自然语言中的运动员上下文，也无法把“给张三录入成绩”解析为具体 `athleteId`。

M4 在不放宽既有消息归属、菜单权限、受控动作二次确认和审计状态机的前提下，接入阿里云百炼 Qwen 的 OpenAI 兼容接口，并允许模型从**服务端预定义工具目录**中选择动作及查询当前用户可见的运动员。

## 用户与目标

- 教练、测量员、队医等已登录用户可以用更自然的语言询问系统操作、导航到有权限的页面，或打开受控弹窗。
- 对“给某运动员录成绩”这类请求，模型可先查询当前用户数据范围内的运动员，再把匹配到的 `athleteId` 放入 `result-entry-dialog` 的 `prefill`。
- 模型超时、限流、服务错误、协议错误或返回非法动作时，助手仍可用既有规则引擎完成基础回答，且用户能感知发生了降级。
- 审计和 SSE 元数据能区分 `qwen`、`pseudo` 与 `qwen-fallback`，不得把实际降级回答记为 qwen 成功。

## 非目标

- 不实现通用浏览器 click/fill/eval，不允许模型直接生成 CSS 选择器、JavaScript、SQL、URL 或任意 HTTP 请求。
- 不新增多轮聊天历史上报；本轮只使用当前消息、前端当前路由/实体上下文及服务端运动员查询。
- 不自动提交成绩、生成报告、下载文件或执行任何受控业务写入。
- 不改变第一批/第二批已经验收的 `doneReceived`、弹窗占用保护、动作回执和数据隔离规则。
- 不在本仓库保存真实 API Key，不把密钥写入文档、日志、异常消息、测试快照或 Git。
- 不测试或部署 UAT/prod；真实云端冒烟仅作为用户自行配置密钥后的可选项。

## 功能需求

### F1：可配置的 Qwen Provider

- 通过环境变量/外部配置启用 Qwen，默认关闭；未配置密钥时不得发起网络请求，也不得导致应用启动失败。
- 至少支持：base-url、model、api-key 引用、超时、最大工具轮次和开关。
- 使用 JDK 17 自带 HTTP 客户端或项目已有依赖实现，不引入重量级 SDK；请求和响应使用 Jackson。
- 密钥只从配置读取，任何日志和异常均须脱敏。

### F2：受控工具目录与服务端校验

- 工具由服务端 Java 元数据定义，至少覆盖现有合法 navigate/openDialog 意图及 `lookupAthlete`。
- 每个动作工具只接受目录内的 `actionKey` 和受限参数；`path`、`dialogKey`、`tabKey`、`requiresPerm`、`highlightKey` 等由服务端目录填充，模型不得覆盖。
- 模型返回的动作必须再次满足：
  - `type/path/dialogKey/tabKey/highlightKey` 在白名单内；
  - `principal.allowedPaths` 包含目标路径；
  - `principal.permissions` 覆盖动作要求的全部权限（超管按现有 `*:*:*` 语义）；
  - `openDialog.confirm=true`；
  - `prefill` 仅允许用于 `result-entry-dialog`，且 `athleteId` 必须是本次查询工具在同一请求中返回且仍可见的 id。
- 校验失败的动作必须丢弃；若整个模型响应无可信文本，则降级规则引擎。不得“修正”为另一个动作后冒充模型原意。

### F3：运动员查询与数据权限

- `lookupAthlete` 接受姓名关键词，长度 1–50，返回少量候选（建议最多 10 条）的 `athleteId/name/teamName`，不返回身份证、联系方式、健康数据等敏感字段。
- 查询必须复用现有运动员 Mapper，并应用与运动员列表一致的 `@DataScope` 队伍数据权限；不能因异步线程丢失登录上下文而退化为全量查询。
- 工具调用期间只恢复必要的 `LoginUser` 上下文，调用结束恢复原状态并清理；不得把用户上下文跨请求缓存或共享。
- 无 `apms:athlete:list` 权限时工具不可用/返回无权限；查询异常不得泄露 SQL 或其他队伍信息。
- 重名或多候选时不得自动选择第一个并预填；应返回候选让用户补充姓名/队伍，或只给导航，不生成带 athleteId 的受控动作。

### F4：function-calling 编排

- 最多 2 轮模型调用：第一轮可请求 `lookupAthlete`，第二轮基于工具结果生成最终文本和动作；达到上限仍未收敛则降级。
- 运动员查询结果只作为模型上下文和本请求合法性凭证，不得写入前端持久化或审计明文之外的新表。
- 最终响应仍转换为现有 `AssistantReply(intent, answer, action)`，复用现有 SSE `meta/delta/action/done`、审计 processing/success/failed 和前端确认流程。
- 模型回答保持简洁中文操作指引；不得声称已经执行了需用户确认的动作。

### F5：超时、错误与降级

- 连接/请求超时、429、5xx、网络错误、无效 JSON、协议不兼容、工具轮次超限均捕获，不向用户暴露堆栈、Authorization 或上游敏感响应。
- 降级时调用同一 `PseudoAssistantProvider`，保留其合法动作，并在回答前追加明确提示：“智能理解暂时不可用，已切换基础助手。”
- 若规则引擎也无法给出匹配结果，仍返回其现有兜底文本，不得伪造模型成功。
- 客户端断开后应停止后续无意义工具/模型处理；不改变现有审计 `unknown` 规则。

### F6：真实 Provider 标识与审计准确性

- `AssistantReply` 增加实际 provider 标识，默认保持 `pseudo` 以兼容既有构造和测试。
- 正常 Qwen 成功为 `qwen`；Qwen 失败后规则降级为 `qwen-fallback`；未启用 Qwen 为 `pseudo`。
- SSE `meta.provider`、审计 `apms_assistant_log.provider` 与实际结果一致；不新增数据库列，现有 provider 字段长度必须容纳 `qwen-fallback`。
- 日志可记录模型名、耗时、工具名和降级原因类别，但不得记录 API Key、完整 Authorization、运动员敏感信息或完整请求体。

### F7：部署与配置文档

- `application.yml` 提供非敏感默认项，密钥通过 `${AI_QWEN_API_KEY:}` 等环境变量注入。
- `deploy/env.conf.example` 只增加空值/占位说明，不放真实密钥。
- 受控动作计划或部署说明记录启用条件、超时、降级、数据权限和可选冒烟方法。

## 非功能需求

- **安全**：默认关闭；服务端白名单和数据权限是强制边界，不能只依赖模型自觉或前端校验。
- **兼容**：未启用 Qwen 时，现有所有 SSE、审计、动作和测试行为不变；旧前端无需新增必填字段。
- **性能**：单次问答最多两次上游请求；查询最多 10 条；总超时可配置，默认不超过 30 秒，且必须小于现有前端 195 秒总超时和后端审计重试窗口。
- **可观测**：降级原因可通过后端日志分类定位，但不打印敏感载荷。
- **可测试**：通过本地 Mock OpenAI 兼容服务覆盖成功、工具、权限、超时、429/5xx、非法参数、重名、上下文清理和审计 provider，不依赖公网即可重复执行。

## 约束、依赖与假设

- 工作区：`/Users/limeng/Local/Documents/trae_projects/apms`；后端 Java 17 / Spring Boot，前端 Vue 3。
- 百炼使用 OpenAI 兼容模式，具体 model 名和端点以用户账号可用模型为准；规格不固定唯一模型版本。
- `IApmsAthleteService.selectApmsAthleteList` 的数据范围依赖 Mapper 的 `params.dataScope`，因此查询入口必须经过受 Spring AOP 管理的独立 Bean 方法。
- 现有 `AssistantPrincipal` 是请求开始时生成的不可变快照；恢复 `SecurityContext` 所需 `LoginUser` 必须来自同一次请求，不能仅凭 userId 重新构造出更大的权限。
- 不修改 UAT/prod，不部署；真实云端请求产生的费用由用户自行决定。

## 验收标准

### AC1：默认关闭与无密钥安全启动 — `rule`

未设置 `AI_QWEN_ENABLED=true` 或 API Key 为空时，应用正常启动，助手仍由 Pseudo 回答，不发生上游请求，SSE/审计 provider 为 `pseudo`。证据：配置条件测试、启动/装配测试和 Node/Java 回归。

### AC2：Qwen 正常对话与协议适配 — `rule`

Mock 返回合法最终文本/工具调用时，Provider 正确解析 OpenAI 兼容响应，输出对应 `AssistantReply`，不泄露上游原始结构；`meta.provider=qwen`、审计 provider=qwen。证据：Mock HTTP 测试与流服务测试。

### AC3：受控动作白名单 — `rule`

模型尝试任意 path、未授权 path、未知 dialogKey、伪造 requiresPerm、非 confirm、非法 tab/highlight 或额外 prefill 时，该动作不会进入 SSE action 或审计 actionJson；合法目录动作可通过。证据：参数化安全测试，至少覆盖上述 7 类。

### AC4：运动员数据权限与上下文清理 — `rule`

不同数据范围/权限主体调用 `lookupAthlete` 时只返回其可见运动员；无列表权限不查询；调用后 `SecurityContext` 恢复原状，异步线程不残留 LoginUser。证据：带 `@DataScope` 的查询 Bean 测试或 Mapper 集成测试、上下文清理单测。

### AC5：athleteId 预填凭证与重名处理 — `rule`

只有本次 lookup 返回且唯一匹配的 athleteId 可进入 `result-entry-dialog.prefill`；伪造未查询 id、跨请求 id、多候选自动选择均被拒绝。证据：编排与白名单测试。

### AC6：失败降级与提示 — `rule`

超时、429、5xx、无效 JSON、工具轮次超限分别触发一次规则降级；回答包含“已切换基础助手”，保留规则引擎合法动作，provider=`qwen-fallback`，不向客户端暴露堆栈/密钥。证据：参数化故障注入测试。

### AC7：审计与 SSE 状态机不回归 — `rule`

Qwen 成功、Qwen 降级和 Pseudo 三种路径均保持现有 processing→success/failed/unknown 收敛、消息归属和 action-feedback 行为；不新增数据库列。证据：`AssistantStreamServiceTest` 全量通过及新增 provider 断言。

### AC8：第一批/第二批功能不回归 — `rule`

助手 Node 44/44、demo 58/58、现有 Java 测试、`build:ai`、`build:standard` 全部通过；doneReceived、弹窗占用保护、prefill 透传和 report-download 锚点行为保持。证据：命令输出与构建结果。

### AC9：敏感信息零泄漏 — `rule`

日志、异常、SSE 错误和审计 errorMsg 中不出现测试 API Key、Authorization 头或完整上游敏感响应；`env.conf.example` 不含真实密钥。证据：故障注入日志断言与 diff 检查。

### AC10：实现与既有架构一致性 — `rubric`

新增代码应贴合现有 RPA 分层、语义键目录和最小改动原则，避免把 HTTP/模型细节泄漏到前端或 Controller，也避免复制一套难以维护的权限目录。按 0–2 分评分：0=重复且分散的白名单/权限逻辑或明显越层；1=基本可用但存在重复或耦合；2=目录、Provider、查询服务和流服务职责清晰，复用既有能力且改动收敛。通过阈值：2。证据：独立代码复核。

### AC11：真实云端可选冒烟 — `rubric`

在用户自行提供可用密钥并明确选择真实联调时，验证一次自然语言导航和一次受控动作；若未提供，则该项记录为 NOT_RUN 而非 FAIL，不得以 Mock 结果冒充真实模型质量。按 0–2 分评分：0=未说明且声称真实云端通过；1=执行但证据不完整；2=明确区分 Mock 与真实结果，记录模型、耗时和是否成功，不记录密钥。通过阈值：2（未执行时如实记录 NOT_RUN，不阻塞默认 Mock 验收）。
