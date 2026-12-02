# APMS .trae 文档导航与生效规则

> 更新：2026-12-02 · 校准基线：`main2@58a9c339`。本文件是**导航索引**，不是额外的业务需求；此后代码/文档变化需重新核验状态。详见 [CUSTOM.md](./CUSTOM.md)。

## 快速选择：先读什么

| 任务 | 必读资料 | 判断原则 |
|---|---|---|
| 一期范围 / 本期是否交付 | [project-boundary.md](./project-boundary.md)、[knowledge/user-requirements.md](./knowledge/user-requirements.md) | 当前一期边界优先，roadmap 不自动进入交付 |
| 系统架构与主要实现映射 | [DESIGN.md](./DESIGN.md) + 对应源码 | DESIGN 是校准快照，代码需按目标 SHA 重新读取 |
| 权限 / 岗位 / 数据范围 | [DESIGN.md §2.3](./DESIGN.md)、[权限回归 SKILL](./skills/apms-permission-regression/SKILL.md) | [PERMISSION_DESIGN](./PERMISSION_DESIGN.md) 为历史设计；不得用无侧栏/旧首页断言验收 |
| Web/H5 页面及交互 | [roster-style-pages](./skills/roster-style-pages/SKILL.md)、[h5-pager-drawer-ux](./skills/h5-pager-drawer-ux/SKILL.md) | 主文件为执行规则；references 是按需读取的经验 |
| 构建、发版、SQL | [deploy-shell-scripts](./skills/deploy-shell-scripts/SKILL.md)、[edition_split_plan](./documents/edition_split_plan.md)、`deploy/` | SQL 迁移只认 `patches/*.sql`；是否执行看环境记录 |
| 演示环境、Trial | [demo_mode_maintenance](./documents/demo_mode_maintenance.md)、[trial_demo_plan](./documents/trial_demo_plan.md) | Trial 退出跳正式站 `/`；旧章节是历史 |
| AI/RPA | [rpa_assistant_plan](./documents/rpa_assistant_plan.md)、[edition_split_plan](./documents/edition_split_plan.md) | M1 已迁入 `ruoyi-ai`，路由 `/apms/ai/rpa/*`，M2+ 不是一期已实现功能 |
| 领域算法 | [knowledge/](./knowledge/) 具体卡片 + 对应代码 | `scope=current` / `phase=phase-1` 与 roadmap 区分 |

## 顶层设计文件状态

| 文件 | 生效判断 |
|---|---|
| [project-boundary.md](./project-boundary.md) | **canonical**：当前一期交付边界 |
| [DESIGN.md](./DESIGN.md) | **reference/current snapshot**：2026-10-30 校准的总体设计；后续变化按代码和已确认决策核对 |
| [PERMISSION_DESIGN.md](./PERMISSION_DESIGN.md) | **历史 / 部分 superseded**：保存 2026-09 D1–D11 决策推导；专岗侧栏、首页及权限矩阵已变 |
| [LOGIN_PAGE_DESIGN.md](./LOGIN_PAGE_DESIGN.md) | **历史实施基线**：登录页配置化已演进；后续变更见对应 documents |
| [DASHBOARD_DESIGN.md](./DASHBOARD_DESIGN.md) | **draft**：未批准的“图表配置化 + 跑马灯”提案，不能与已经实施的大屏门面混为一谈 |

## documents/ 功能方案索引

以下“已实现”描述的是仓库存在对应主要实现，**不是运行验收或生产部署成功证明**。

| 文档 | 用途与当前状态 |
|---|---|
| [batch_import_plan](./documents/batch_import_plan.md) | **implemented（主体）**：两阶段导入；安全/幂等边界仍须代码审查 |
| [dashboard_bigscreen_plan](./documents/dashboard_bigscreen_plan.md) | **implemented（主体）**：数据驾驶舱大屏门面 |
| [rpa_assistant_plan](./documents/rpa_assistant_plan.md) | **implemented M1**：正文保留旧端点历史，顶部迁移说明优先 |
| [edition_split_plan](./documents/edition_split_plan.md) | **implemented（主要链路）**：Standard/AI 双构建；部署实测另行验收 |
| [trial_demo_plan](./documents/trial_demo_plan.md) | **已实现代码、待按文档执行目标环境验收**：退出到正式站 `/` |
| [designer_undo_import_plan](./documents/designer_undo_import_plan.md) | **approved? 否：待批**；不能据此认定 Undo/Redo 已实现 |
| [demo_mode_plan](./documents/demo_mode_plan.md) | **历史实施计划**；维护按下行文档 |
| [demo_mode_maintenance](./documents/demo_mode_maintenance.md) | **操作规范**：真实接口变化时同步 Mock 适配 |
| [apms_ux_consistency_plan](./documents/apms_ux_consistency_plan.md) | **实施计划，需按目标分支重新核验完成度** |
| [index_growth_plan](./documents/index_growth_plan.md) | **实施计划，需按目标分支重新核验完成度** |
| [multi_entry_plan](./documents/multi_entry_plan.md) | **实施计划/入口决策记录**：业务站与展示站 |
| [sms_login_plan](./documents/sms_login_plan.md) | **历史起始方案，后续同号多账号规则已有修订** |
| [sms_login_hardening_plan](./documents/sms_login_hardening_plan.md) | **后续增强方案**；与短信登录起始方案区分 |

## 记录、规范与实际部署

- `knowledge/` 保留原有 `scope/phase/status/authority` 元数据，不再复制到本文维护第二套完整需求。
- `documents/` 记录设计过程、否决方案和版本变更；标“已实现”后仍可保留历史正文，但顶部须给出取代关系。
- `skills/` 是 Agent 可执行约束；**过期验收预期必须优先修**，不要照旧文档制造误报。
- `demo-tests/` 是可执行桩测，不等于浏览器真机/生产验证。
- `sql/` 是设计期参考、初始化与实验资料；生产/UAT 的迁移依据为仓库根部 `patches/*.sql`，不能把 `.trae/sql` 当自动部署目录。
- 判断文档冲突时先区分：**需求是否有效**、**代码是否已实现**、**环境是否实际部署**，三者不能互相替代。

## 索引维护约束

新增方案先写**状态、范围、替代关系、具体代码入口**；项目决策变化只更新索引中受影响的条目和相应权威文件。避免复制整篇业务规则或全量接口清单。历史方案优先追加简短“已被取代”说明，不为了看起来一致而抹去决策过程。
