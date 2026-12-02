# APMS 短信认证与登录手机号管理规范

> 文档类别：现行专项规范（由 2026-10 两次已确认实施方案合并）
> 决策状态：已确认；实现状态：代码已实现，未在本次文档治理中重新验证部署
> 校准依据：`main2@1e24ee4a` 的后端/前端代码及 `patch-0.0.9-261015154949.sql`
> 适用范围：业务站登录、账号创建、登录手机号绑定与管理员代绑
> 历史来源：原 `sms_login_plan.md` 和 `sms_login_hardening_plan.md`，原文在 Git 历史中可追溯；**本文取代二者作为 Agent 的现行入口**。

## 一、认证入口与账号身份

1. `sys.account.smsLoginEnabled` 控制短信登录能力（未开启时不按短信登录流程）；登录页通过公开配置 `smsEnabled` 决定显示。**短信启用时默认只展示短信登录**，1.5 秒内连续点击主 Logo **6 次**临时显示账号密码入口；刷新或重新进入页面后恢复隐藏。
2. 隐藏密码入口是 **UI 行为，不是后端安全边界**。有已知密码的普通账号仍可按受控接口登录；平台内置管理员以 **userId=1** 识别，后端 `sys.login.adminPasswordEnabled`（默认 true）可单独关闭其密码登录；开关判断不依赖用户名。
3. 只有绑定的手机号且至少有一个**正常、未删除**的对应账号，短信验证码才可用于登录。**不自动创建账号**。同一个手机号可以绑定多个不同账号；只有一个可登录账号时直接发 token，多个账号时返回候选列表及 5 分钟的一次性 `selectToken`，由用户选择账号兑换 token（Redis 原子消费）。
4. 一个账号最多绑定 **3 个登录手机号**，同一账号不能重复绑定同号；不同账号可以重复绑定同一手机号（数据库约束 `uk_user_phone(user_id, phonenumber)`）。`sys_user.phonenumber` 是联系手机号，**登录手机号以 `apms_user_phone` 为准**。

## 二、新建用户与各角色绑定权限

| 操作 | 平台 admin（userId=1） | 客户 super / 部门管理员 | 本人 |
|---|---|---|---|
| 新建账号 | 密码、登录手机号至少选一项；只填手机号时自动生成随机强密码 | **必须填登录手机号，传入的显式密码忽略**；系统生成 32 位随机强密码 | 不适用 |
| 新建时绑定登录手机号 | 创建用户同事务免验证码绑定 | 对自己有权创建的专岗账号同事务免验证码绑定 | 不适用 |
| 给已有账号添加登录手机号 | 任意有效用户，免验证码，操作审计 | 仅数据范围内 `portal_*` 专岗账号，须向**目标号码**发送并校验 `adminbind` 验证码 | 必须通过 `bind` 场景验证码 |
| 解绑已绑定号码 | 按管理接口执行，受审计 | 仅允许管理的目标用户；免验证码 | 只能解除本人绑定 |

- 原始随机密码**不返回客户端、不写日志**，只存 BCrypt；初始仅支持短信登录的账号之后若由具备权限的管理员重置密码，仍可通过受控密码入口登录。
- 用户逻辑删除链路需与其绑定清理同事务；同账号并发绑号通过 `sys_user` 行锁序列化并在事务内计数，防突破三个上限。
- 管理员端读/绑/解绑不可只靠按钮隐藏或 `@PreAuthorize`：须按目标用户过管理边界和数据范围；解绑**先按绑定 ID 查归属 userId 再鉴权**，不能信任前端传入的用户 ID。super 代绑须在发码及消费时均复核 portal 身份和数据范围。
- 管理员功能复用 `system:user:list` / `system:user:edit` 权限，不引入第二套自定义授权点。

## 三、短信服务安全不变量

- 场景隔离：`login`、`bind`、`adminbind` 分别使用对应缓存键，码不可跨场景使用；验证码是 `SecureRandom` 的 6 位数字，**有效期 300 秒，连续输错 5 次作废**。
- 比对与消费一次性通过 Redis Lua 原子完成，禁止先 GET 比较再 DEL；新验证码发送前清理旧错误计数；发送失败清除码/错误计数/重发占位，不能让无效码残留。
- 当前 `SmsCodeService` 发送频控：**同号 60 秒间隔、同号每日最多 30 次、同 IP 每日最多 50 次**；另外 `SmsController` 对发码接口设置 IP 限流，按实际注解核验。旧起始计划的“同号每天 10 次”已经过期，不能复用。
- `sys.sms.whitelistPhones` 中的手机号可以豁免该服务内的**发送频率计数**，不豁免需要的人机验证和验证码错误次数；IP 注解等外层限流另按实际实现裁决。
- 发送登录验证码前验证手机号存在可用账号；密码与短信登录共同执行 IP 黑名单等安全判断；短信服务密钥只来自受控环境配置，不写仓库。
- 演示/Trial 模式不应把本地假会话退化成真实发送短信或请求生产认证服务；具体边界见 [演示维护规范](./demo_mode_maintenance.md) 及 [Trial 独立构建](./trial_demo_plan.md)。

## 四、当前接口与代码入口

| 能力 | 接口 | 主要代码 |
|---|---|---|
| 发码（login/bind/adminbind） | `POST /sms/code` | `SmsController`, `SmsCodeService` |
| 短信登录 | `POST /login/sms` | `SmsController`, `SysLoginService` |
| 同号多账号选择 | `POST /login/sms/select` | `SmsController`, `SmsCodeService` |
| 本人查看/绑定/解绑 | `GET /system/user/profile/phone/list`、`POST /system/user/profile/phone/bind`、`DELETE /system/user/profile/phone/unbind/{id}` | `UserPhoneController` |
| 管理员查看/绑定/解绑 | `GET /system/user/phone/list/{userId}`、`POST /system/user/phone/bind`、`DELETE /system/user/phone/unbind/{id}` | `UserPhoneController` |
| 平台 admin 密码登录开关 | `sys.login.adminPasswordEnabled` | `SysLoginService`, `SysConfigServiceImpl` |

代码参考：
- [登录页交互](../../ruoyi-ui/src/views/login.vue)、[短信表单](../../ruoyi-ui/src/views/login/SmsLoginForm.vue)
- [短信控制器](../../ruoyi-admin/src/main/java/com/ruoyi/web/controller/common/SmsController.java)、[手机号管理控制器](../../ruoyi-admin/src/main/java/com/ruoyi/web/controller/system/UserPhoneController.java)
- [验证码/频控与多账号选择](../../ruoyi-framework/src/main/java/com/ruoyi/framework/sms/SmsCodeService.java)、[账号登录](../../ruoyi-framework/src/main/java/com/ruoyi/framework/web/service/SysLoginService.java)
- [绑定事务/并发控制](../../ruoyi-system/src/main/java/com/ruoyi/system/service/apms/impl/ApmsUserPhoneServiceImpl.java)

## 五、变更与验证要求

涉及登录、绑号、角色管理、安全频控变更时，至少检查：短信开启/关闭、Logo 后门和刷新复位、普通账号与 admin 密码开关、同号一/多账号、selectToken 一次性、错码/过期/重放、并发三号上限、账号删除解绑、super 跨部门/非 portal 绑定拒绝、admin 免码审计，以及演示态不发真实认证请求。

此文档只描述当前源码中已证实的约束；变更运行时配置、真实短信发送、密码开关或用户绑定均是**实际环境操作**，不得由文档治理任务自动执行。
