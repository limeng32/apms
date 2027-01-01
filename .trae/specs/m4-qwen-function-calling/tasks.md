# M4 实施任务队列

> 本文件在 Specify/Plan 阶段生成，实现期间只更新 Status、Completion Evidence 和 Review 问题。
> 验收标准编号对应 [spec.md](./spec.md)。

## Task 1: Provider 结果携带实际来源标识

- **Status:** pending
- **Priority:** high
- **Depends On:** None
- **覆盖 AC:** AC7
- **范围:**
  - `AssistantReply` 增加 `provider` 字段与兼容旧三参构造的重载。
  - Pseudo 显式返回 `pseudo`；StreamContext/meta/buildRow 使用 reply.provider。
  - 保持现有 `version`、SSE 事件顺序和审计字段不变。
- **Test Requirements:**
  - `rule`: 旧三参构造默认 provider=pseudo；新四参值可读取。证据：Java 单元测试。
  - `rule`: 成功流的 meta.provider 与审计 row.provider 均取 reply.provider。证据：扩展 `AssistantStreamServiceTest`。

## Task 2: Qwen 配置、HTTP 客户端与默认关闭装配

- **Status:** pending
- **Priority:** high
- **Depends On:** Task 1
- **覆盖 AC:** AC1, AC9
- **范围:**
  - 新增 `QwenProperties`（enabled、base-url、model、api-key、connect/read timeout、max-rounds、max-candidates）。
  - `application.yml` 与 `env.conf.example` 只提供环境变量占位；未启用/无 key 时不创建上游调用。
  - 实现 JDK HttpClient 请求/响应基础层与错误分类；禁止记录 Authorization/key。
  - Provider 选择采用明确配置或条件装配，避免同一 `AssistantProvider` 多实例注入冲突。
- **Test Requirements:**
  - `rule`: enabled=false 或 key 空时选择 Pseudo 且不发 HTTP。证据：装配/选择测试。
  - `rule`: 401/429/5xx/超时转换为内部错误类别，异常 message 不含测试 key。证据：MockWebServer 或 JDK HttpServer 测试。

## Task 3: 服务端动作目录与响应校验器

- **Status:** pending
- **Priority:** high
- **Depends On:** Task 1
- **覆盖 AC:** AC3, AC5, AC10
- **范围:**
  - 从现有 Pseudo 动作和前端 `DIALOG_KEYS/TARGETS` 提取唯一的服务端动作目录（可用不可变 Java 注册表），包含 actionKey、type、path、tabKey、dialogKey、highlightKey、requiresPerm。
  - 校验 principal.allowedPaths 与 permissions；超管保持 `*:*:*` 语义；openDialog 强制 confirm。
  - 限制 prefill 只用于 result-entry-dialog，并接收“本次 lookup 可见 id 集合”作为额外凭证。
  - 不让模型直接提供 path/权限/选择器；模型只给 actionKey 和受限 athleteId。
- **Test Requirements:**
  - `rule`: AC3 列出的 7 类伪造/越权动作全部被拒绝，合法动作通过。证据：参数化 Java 测试。
  - `rule`: 未授权 path/permission 与超管通配符行为符合 principal。证据：权限参数化测试。
  - `rubric`: 目录无重复硬编码，Pseudo 与 Qwen 共用校验/构造入口。0–2，阈值 2。证据：代码复核。

## Task 4: 带数据权限的运动员查询工具与请求上下文

- **Status:** pending
- **Priority:** high
- **Depends On:** Task 2
- **覆盖 AC:** AC4, AC9, AC10
- **范围:**
  - 新增独立查询 Bean，复用 `IApmsAthleteService`/Mapper，方法添加与列表一致的 `@DataScope(deptAlias="d", userAlias="u")`。
  - 仅选择 id/name/teamName，关键词长度与返回条数受控；无 `apms:athlete:list` 时拒绝。
  - 实现请求级 LoginUser 上下文恢复/清理；只使用当前 principal 对应的已有会话身份，不扩大权限。
  - 工具返回候选及“是否唯一”标记；多候选不允许自动 prefill。
- **Test Requirements:**
  - `rule`: 无权限/空关键词/超长关键词/异常均安全失败，不返回堆栈。证据：单元测试。
  - `rule`: 查询方法经过 Spring 代理并携带 dataScope 参数；异步上下文 afterEach 清理。证据：代理/上下文测试。
  - `rule`: 候选最多 10 条且只含允许字段。证据：返回结构测试。

## Task 5: Qwen function-calling 编排与 prefill 凭证

- **Status:** pending
- **Priority:** high
- **Depends On:** Task 2, Task 3, Task 4
- **覆盖 AC:** AC2, AC5, AC10
- **范围:**
  - 构造最小系统提示、当前消息和前端 route/entity 上下文；工具 schema 只暴露 lookupAthlete 与目录 actionKey。
  - 最多两轮：lookup → 最终文本/action；解析 tool_calls 与 arguments，忽略无关工具。
  - 唯一匹配时才允许 athleteId 进入 prefill；多候选要求用户补充信息。
  - 最终动作统一经 Task 3 校验后构造 `AssistantReply`，provider=qwen。
- **Test Requirements:**
  - `rule`: Mock 普通文本、单次动作、lookup 后 prefill、多候选、伪造 id、二轮上限均符合预期。证据：编排测试。
  - `rule`: 请求 JSON 不含 apiKey，工具 schema 不含任意 path/selector/SQL。证据：捕获 Mock 请求断言。

## Task 6: 失败回退、用户提示与审计闭环

- **Status:** pending
- **Priority:** high
- **Depends On:** Task 5
- **覆盖 AC:** AC6, AC7, AC9
- **范围:**
  - 超时、401/403/429/5xx、网络、无效 JSON、非法协议、轮次超限统一回退 Pseudo。
  - 回答前追加“智能理解暂时不可用，已切换基础助手。”，provider=qwen-fallback。
  - 记录安全的降级原因类别；不得将上游 body/key 写入日志。
  - 客户端断开沿用现有 StreamContext 取消/审计逻辑，不另起状态机。
- **Test Requirements:**
  - `rule`: AC6 每类故障均回退一次、提示存在、动作仍经白名单、provider 正确。证据：参数化故障测试。
  - `rule`: 日志/异常/SSE error/审计 errorMsg 不含测试 key 或敏感上游内容。证据：日志捕获与断言。
  - `rule`: 不新增 DB 列，qwen-fallback 可写入现有 provider 字段。证据：schema 字段长度核对/持久化测试。

## Task 7: 配置说明与回归文档

- **Status:** pending
- **Priority:** medium
- **Depends On:** Task 6
- **覆盖 AC:** AC1, AC9, AC11
- **范围:**
  - 更新受控动作计划或部署文档：Qwen 开关、base-url/model、密钥环境变量、超时、降级、数据权限和可选真实冒烟步骤。
  - 不记录真实密钥；明确 Mock 与真实云端结果的边界。
  - 更新 `.trae/INDEX.md` 的 M4 状态。
- **Test Requirements:**
  - `rule`: 示例配置无真实 key，文档中的环境变量名与代码一致。证据：脚本/grep 检查。
  - `rubric`: 运维可按文档独立启用并理解降级/审计语义。0–2，阈值 2。证据：复核。

## Task 8: 全量验证与可选真实云端冒烟

- **Status:** pending
- **Priority:** high
- **Depends On:** Task 7
- **覆盖 AC:** AC8, AC11
- **范围:**
  - 串行执行助手 Node 44+、demo、`mvn test`、双前端构建、diagnostics、md-names、diff-check、standard AI 标识检查。
  - 如用户已配置密钥并明确同意真实请求，则只检查变量存在性后执行一次导航和一次受控动作冒烟；否则记录 NOT_RUN。
  - 临时 Mock Server/测试数据不得残留；不部署、不触碰 UAT/prod。
- **Test Requirements:**
  - `rule`: AC8 所有命令通过且无新增 diagnostics。证据：命令输出。
  - `rubric`: 真实冒烟如实区分 PASS/FAIL/NOT_RUN，不夸大模型质量。0–2，阈值 2。证据：冒烟记录。

## Review 问题队列

> 独立 Review 发现的可执行问题在此追加为 `## Issue Rn: ...`，不得直接勾掉而不实现/验证。
