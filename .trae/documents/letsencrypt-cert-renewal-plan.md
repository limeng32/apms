# Let’s Encrypt 证书替换与自动续签方案

> 文档类别：实施方案
> 决策状态：域名范围与直连 ECS 接入层已确认；外部告警暂缓，`TLS_ALERT_ENABLED=0`，仅本地日志与异常退出码
> 实现状态：**脚本与配置已开发，本地 28 项 TLS + 7 项 Nginx 测试通过；未在服务器安装/签发/切换，未做真实 Certbot 与生产验收**
> 适用范围：正式 ECS `39.97.246.69` 上的 Nginx；不涉及本机 UAT、M4 助手或应用业务代码
> 依据：2027-01-01 公网 DNS/HTTP 只读检查；2027-01-02 用户确认自行维护的直连架构与告警策略；Certbot 官方 webroot/renew 文档
> 操作边界：已获方案开发授权，但未获生产 SSH/DNS/签发操作授权；生产执行仍需用户确认时间窗口，不以 root 身份直接登录生产

## 1. 目标与非目标

### 1.1 目标

1. 将当前手动维护的阿里云测试证书替换为 Let’s Encrypt 签发、受公共信任的证书。
2. 使用 HTTP-01 + webroot 验证，申请和续签期间**不停止 Nginx**。
3. 证书续签成功后自动同步到 APMS 当前使用的 `/etc/nginx/ssl/<域名>/` 路径，执行配置校验并平滑 reload。
4. 防止后续 APMS 发版通过 `build.sh → upload/ssl → deploy.sh` 重新上传或安装旧证书，覆盖自动续签结果。
5. 保留旧证书、私钥和 Nginx 配置备份，支持快速回滚。

### 1.2 非目标

- 不更换服务器、负载均衡、CDN、DNS 托管商或域名注册商。
- 不默认申请通配符证书；通配符需要 DNS-01 和阿里云 DNS API 凭据，另行评估。
- 不修改 HTTPS 业务路由、API 反代、TLS 协议版本或前端构建产物。
- 不把证书私钥、Let’s Encrypt account key、阿里云 AccessKey、告警 Webhook 或注册邮箱等敏感/个人信息提交到 Git。
- 不部署或测试 UAT/prod；实际生产切换须由用户明确授权后执行。

## 2. 现状与已核实前置条件

### 2.1 现有证书族

仓库当前 Nginx 配置见 `deploy/apms-nginx.conf`：

| cert-name / 目录 | 用途与最终 Nginx `server_name` | 证书路径 |
|---|---|---|
| `aoti.apms.top`（证书 B） | 奥体业务系统；仅 `aoti.apms.top` | `/etc/nginx/ssl/aoti.apms.top/fullchain.pem`、`privkey.pem` |
| `www.apms.top`（证书 A） | 产品官网；`www.apms.top`、`apms.top` | `/etc/nginx/ssl/www.apms.top/fullchain.pem`、`privkey.pem` |

域名决策（2027-01-01 用户确认）：

| 域名 | 用途 | DNS | 证书 |
|---|---|---|---|
| `apms.top` | 产品官网 | 保留 | 证书 A |
| `www.apms.top` | 产品官网 | 保留 | 证书 A |
| `aoti.apms.top` | 奥体业务系统 | 保留 | 证书 B |
| `www.aoti.apms.top` | 无实际需求 | **不添加** | **不申请** |

现有 80 端口行为：

- `aoti.apms.top`：301 到 `https://aoti.apms.top$request_uri`；
- `www.apms.top/apms.top`：301 到 `https://$host$request_uri`；
- 其他 Host/IP：保留 HTTP 完整站点。

### 2.2 公网检查（2027-01-01）

| 域名 | DNS A/CNAME 检查 | HTTP ACME 探测 |
|---|---|---|
| `aoti.apms.top` | A → `39.97.246.69` | `/.well-known/acme-challenge/` 当前 301 到 HTTPS |
| `www.aoti.apms.top` | **无 A、无 CNAME、无 AAAA，DNS 无法解析** | 无法访问 |
| `apms.top` | A → `39.97.246.69` | 未单独探测；同一 80 server 预计同样跳转 |
| `www.apms.top` | A → `39.97.246.69` | `/.well-known/acme-challenge/` 当前 301 到 HTTPS |

结论：

- `aoti.apms.top`、`apms.top`、`www.apms.top` 具备指向当前 ECS 的 DNS 条件，但必须先开放 HTTP-01 验证路径。
- `www.aoti.apms.top` 曾是待确认项；现已明确**不添加 DNS、不申请证书、不配置 server_name**，不再阻塞签发。
- 上述检查不能证明阿里云安全组、本机防火墙和 Nginx 对所有来源均放行；正式申请前仍需从公网验证 80 端口和测试文件。

### 2.3 现有发版链路会覆盖证书

`deploy/build.sh` 当前会从以下本地路径上传证书：

- `.trae/CA/aoti/aoti.apms.top.pem` 与 `.key`；
- `.trae/CA/www/www.apms.top.pem` 与 `.key`。

远端 `deploy/deploy.sh` 随后遍历 `/opt/apms/upload/ssl/<域名>/`，将其中的 `fullchain.pem/privkey.pem` 安装到 `/etc/nginx/ssl/<域名>/`。

因此，只在服务器运行 certbot 并不够：

1. 本地旧阿里云证书仍可能在下次发版时被上传；
2. 即使停止上传，远端残留的 `upload/ssl/<域名>/` 仍可能被现有部署脚本再次安装；
3. 下次发布的 `apms-nginx.conf` 若没有 ACME location，会覆盖验证路径并导致后续续签失败。

另外，`deploy.sh` 当前用 `openssl rsa -noout -modulus` 比较证书和私钥，只适用于 RSA。若改用 ECDSA，该检查会误报不匹配；实施时应改为比较证书与私钥的公钥指纹，或本轮明确继续使用 RSA。

## 3. 已确认决策与剩余生产前置

### 3.1 域名（已确认）

- 证书 A：`apms.top`、`www.apms.top`；
- 证书 B：`aoti.apms.top`；
- `www.aoti.apms.top` 不添加 DNS、不申请、不配置。

### 3.2 已确认接入层与当前告警策略

1. **接入层：用户 → ECS 公网 IP → Nginx → APMS**。
   - 2027-01-02 用户确认该 ECS 由用户自行购买、配置和维护，前面没有 CDN、SLB、WAF 或其他云代理；
   - 三个有效域名的 HTTP-01 可直接由本 ECS Nginx 的 webroot 路径响应；
   - 线上 TLS 指纹可直接与 `/etc/nginx/ssl`、`/etc/letsencrypt/live` 比较，保持 `TLS_COMPARE_LIVE=1`；
   - **无须为证书方案额外购买阿里云负载均衡、CDN、WAF、证书或 DNS API 服务**。沿用现有 DNS、安全组和 ECS 即可。
2. **外部告警暂缓**：`TLS_ALERT_ENABLED="0"`。
   - 证书问题仍写入 `/var/log/apms-tls-check.log` 和 `/var/log/apms-tls-alert.log`；部署/回滚问题写入 `/var/log/apms-certbot-deploy.log`；
   - 巡检保留退出码 `0/1/2`，关闭外发不产生 `3`；Certbot hook 失败仍非零退出；
   - 运维人员需主动查看日志或 systemd timer/service 状态；当前阶段不宣称具备主动通知能力；
   - 以后需要通知时，再将开关改为 `1` 并配置 generic、钉钉或企业微信 Webhook。
3. **ACME 注册邮箱**：可选择不提供。Let’s Encrypt 已于 **2025-06-04** 停止证书到期提醒邮件，注册邮箱不能替代巡检。
4. **密钥类型**：推荐 ECDSA；现有部署检查已兼容 RSA/ECDSA，可在首次签发时确定。

## 4. 推荐技术方案

### 4.1 Certbot webroot

为两个 cert-name 分别申请：

- `aoti.apms.top`（证书 B）：仅包含 `aoti.apms.top`；
- `www.apms.top`（证书 A）：包含 `www.apms.top` 和 `apms.top`。

验证目录统一为：

```text
/var/www/certbot/.well-known/acme-challenge/
```

Nginx 在两个正式域名的 **80 server** 中提供该目录，且优先级高于全站跳转。申请命令使用 `certonly --webroot`，不使用 `--nginx` 自动改写站点配置，也不需要 standalone 模式停止 Nginx。

### 4.2 保持 APMS 证书路径不变

Certbot 原始文件保留在：

```text
/etc/letsencrypt/live/<cert-name>/fullchain.pem
/etc/letsencrypt/live/<cert-name>/privkey.pem
```

通过 deploy-hook 同步到 APMS 已引用的路径：

```text
/etc/nginx/ssl/aoti.apms.top/
/etc/nginx/ssl/www.apms.top/
```

这样无需修改现有 443 `ssl_certificate` 配置，回滚也只需恢复旧文件并 reload。

### 4.3 自动续签

优先使用系统软件包安装的 Certbot timer；若发行版未提供或 timer 不可靠，再配置 root cron。二者只启用一套，避免重复执行。

续签钩子只在证书实际续签成功后运行，负责：

1. 根据 `RENEWED_LINEAGE` 确定 cert-name；
2. **先校验后替换**：读取新 `fullchain.pem/privkey.pem`，验证证书可解析、证书与私钥公钥匹配、SAN 包含预期域名；校验失败则在改动生产文件前退出；
3. 将新文件写入同目录临时文件并设置 `fullchain=644`、`privkey=600`，使用 `mv` 原子替换；**禁止先 `cp` 覆盖一半再校验**；替换前保留上一版证书和私钥备份；
4. 执行 `nginx -t`；
5. 校验成功后 `systemctl reload nginx`，并确认 reload 命令成功；
6. 若替换后 `nginx -t` 或 reload 失败，立即恢复上一版完整证书/私钥，再次 `nginx -t && systemctl reload nginx`；恢复失败也要醒目标记为紧急故障；
7. 任何同步、校验、reload 或回滚失败均非零退出并写本地错误日志；`TLS_ALERT_ENABLED=1` 时另发 Webhook，关闭时不外发。不得吞掉错误后返回 0。注意：Certbot 不一定因钩子失败返回非零，因此不能只依赖 `certbot renew` 的退出码；
8. 钩子自身日志统一写入 `/var/log/apms-certbot-deploy.log`（同时保留 Certbot 自身输出），每条记录至少包含时间、cert-name、同步结果、`nginx -t`、reload、回滚和告警处理结果，不打印私钥或完整敏感内容。

即使钩子完全没有被执行，4.4 的每日线上巡检也必须独立发现“Certbot 已续期但 Nginx 仍使用旧证书”的风险。

日常检查命令：

```bash
sudo certbot certificates
# --dry-run 默认不执行 deploy-hook；验收同步/reload 必须显式加 --run-deploy-hooks。
# 此时钩子使用当前有效证书，不会把 staging 临时证书部署到生产。
sudo certbot renew --dry-run --run-deploy-hooks
systemctl list-timers | grep -i certbot
```

注意：`--run-deploy-hooks` 只解决“钩子是否被执行”的问题，**不能单独证明同步脚本和 Nginx reload 成功**。验收还必须检查钩子自身日志中的成功记录、目标证书文件更新时间/公钥指纹，以及 Nginx 对外实际提供的证书；详见阶段 E/F。

只读核对示例（将 `<cert-name>`、`<域名>` 替换为实际值；比较输出的指纹，不输出私钥）：

```bash
sudo tail -n 100 /var/log/apms-certbot-deploy.log
sudo openssl x509 -in "/etc/letsencrypt/live/<cert-name>/fullchain.pem" \
  -noout -serial -fingerprint -sha256
sudo openssl x509 -in "/etc/nginx/ssl/<cert-name>/fullchain.pem" \
  -noout -serial -fingerprint -sha256
echo | openssl s_client -connect "<域名>:443" -servername "<域名>" 2>/dev/null \
  | openssl x509 -noout -serial -fingerprint -sha256
```

三次输出应指向同一张当前有效叶子证书；若前面存在 CDN/SLB，第三条命令验证的是接入层证书，不能直接与 ECS 文件比较，需改为在接入层核对。

### 4.4 每日线上证书巡检与可选告警

新增一个独立于 Certbot 续签结果的只读巡检脚本（安装到 `/usr/local/sbin/`），由 systemd timer **每日执行一次**。不引入 Prometheus、Grafana 或其他监控平台。当前外部告警暂缓，但巡检、本地日志和异常退出码保持启用。

#### 探测对象

- 直接对用户实际访问的每个域名执行 TLS 握手并读取**线上叶子证书**，而不是只检查 `/etc/letsencrypt/live/` 或 `/etc/nginx/ssl/` 文件；
- 默认检查 `aoti.apms.top`、`www.apms.top`、`apms.top`；不检查 `www.aoti.apms.top`；
- 若前面有 CDN/SLB，探测公网域名即可覆盖用户真实证书，同时明确此时 ECS 文件指纹不能代表线上证书；
- 每个域名记录：探测时间、是否成功、issuer、SAN、notAfter、剩余天数、证书序列号/SHA-256 指纹。

#### 告警规则

| 情况 | 级别 | 当前行为（`TLS_ALERT_ENABLED=0`） |
|---|---|---|
| 剩余有效期 **< 14 天** | warning | 写本地 `ISSUE`/`ALERT-DISABLED` 日志，巡检退出 `1`；提示立即检查 Certbot 与 deploy-hook |
| 剩余有效期 **< 3 天**、已过期、TLS 握手失败或证书链不受信任 | critical | 每次巡检写本地错误日志并退出 `1`，按紧急故障人工处理 |
| 线上证书与 `/etc/letsencrypt/live/<cert-name>/` 当前证书指纹不一致，且新证书已签发超过宽限期（默认 24 小时） | critical | 明确记录“Certbot 可能已续期，但线上 Nginx 仍使用旧证书”，退出 `1` |
| 巡检脚本自身缺少 `openssl`、状态目录不可写或配置错误 | error | 写本地错误日志并退出 `2`；不得静默退出 0 |
| 已启用 Webhook，但未配置地址、发送失败或返回业务错误 | alert-delivery | 退出 `3`，便于区分证书异常与通知通道故障；关闭外发时不会出现该退出码 |

14 天是最低预警线；考虑当前 Let’s Encrypt 证书为 90 天且通常提前约 30 天续签，应同时检查 deploy-hook 的失败日志。未来若切换到更短有效期证书，应重新评估阈值和每日检查频率。

#### 可选告警去重与恢复

- `TLS_ALERT_ENABLED` 显式默认 `0`，配置模板和脚本默认值一致；旧配置缺少该键也按关闭处理；
- 关闭时不请求 Webhook、不返回发送失败 `3`，也不写入“已通知”去重状态；每次巡检仍记录问题，之后启用可立即通知；
- 启用后，状态保存在 `/var/lib/apms-tls-check/state`（不含私钥、Token 或个人敏感信息）；
- 同一域名、同一级别、同一原因**每 24 小时最多提醒一次**，critical 每 6 小时最多一次；
- 剩余天数跨越更严重阈值或证书指纹变化时立即再次提醒；
- 所有域名恢复正常、证书已更新且线上指纹一致后，发送一次“已恢复”通知并清除对应告警状态；
- 以后启用时，Webhook 凭据放在 root 仅可读的 `/etc/apms/tls-alert.conf`（`600`），不得写入 Git；
- 每日结果追加到 `/var/log/apms-tls-check.log`；**当前关闭外部通知时，运维人员需主动查看该日志及 systemd 状态，不能将其视为已主动告警**。

#### 最小测试要求

- 使用 `openssl x509 -enddate` 无法直接伪造线上时间时，可让脚本支持注入测试证书目录/测试端点，生成剩余 **15 天、13 天、2 天、0 天**的短期测试证书验证阈值；
- 验证握手失败、证书链失败、Certbot 新证书与线上旧证书不一致时均产生对应级别；
- 启用 Webhook 时，验证重复执行不会在 24 小时内重复轰炸，恢复后只发送一次恢复通知；
- 额外验证 `TLS_ALERT_ENABLED=0`：异常退出码保持为 `1`、仅记录 `ALERT-DISABLED`、不请求 Webhook、不写已通知状态；旧配置缺少开关时也默认关闭；
- 若以后启用外部通知，使用测试 Webhook/接收端确认“告警实际发出”，不能只验证脚本打印了一段文本；测试消息不得包含任何密钥或敏感业务数据。

## 5. 实施任务与顺序

### 阶段 A：本地脚本与配置改造（已完成）

- [x] 修改 `deploy/apms-nginx.conf`：在两个正式域名的 80 server 中增加 `location ^~ /.well-known/acme-challenge/`，将原 301 跳转放入 `location /`，保持其他路径跳转语义不变。
- [x] 确认 ACME location 不被静态资源正则或其他 location 抢占；`root`、`try_files` 和默认 `text/plain` 行为正确。
- [x] 为 `build.sh` / `deploy.sh` 增加显式 `TLS_SOURCE=manual|letsencrypt`：
  - 默认 `manual`，保持旧机器和既有流程兼容；
  - 目标服务器使用 `letsencrypt` 时，`build.sh` 跳过 `.trae/CA` 上传；读取远端配置失败时中止，避免误回退 manual；
  - `deploy.sh` 将旧 `upload/ssl` 移到本次备份目录，不覆盖 `/etc/nginx/ssl` 中由 Certbot 钩子维护的文件。
- [x] 将证书/私钥匹配检查改为兼容 RSA 与 ECDSA 的公钥指纹比较。
- [x] 编写 deploy-hook：先校验完整新证书/私钥，再通过同目录临时文件 + `mv` 原子替换；失败保留/恢复上一版，非零退出并写本地日志；外部通知受显式开关控制。
- [x] 编写每日线上巡检脚本：TLS 握手读取实际证书、14 天 warning / 3 天 critical、续签后线上旧证书不一致检测；启用告警时支持按指纹去重与恢复通知，`TLS_ALERT_ENABLED=0` 时仅本地记录并保留异常退出码；告警凭据不入库。
- [x] 所有 shell 变量使用 `${name}`，执行 `bash -n`（含 macOS bash 3.2）语法检查。
- [x] 本地 Nginx 完整配置 `nginx -t` 通过，并用临时端口验证 ACME 200、缺失 token 404、原有 301 与 Host 保留。

本地回归命令：

```bash
bash .trae/demo-tests/tls-scripts.test.sh   # 28 passed
bash .trae/demo-tests/tls-nginx.test.sh     # 7 passed；无 nginx 时 SKIP
```

已新增/修改的运行文件：

| 文件 | 用途 |
|---|---|
| `deploy/setup-letsencrypt.sh` | 首次 HTTP 预检、可选 staging/正式签发；无参数只预检 |
| `deploy/install-tls-monitor.sh` | 安装 hook、巡检、systemd timer 和配置模板，不覆盖已有告警配置 |
| `deploy/certbot-deploy-hook.sh` | 原子同步、备份、`nginx -t`、reload、失败回滚；失败非零退出并写日志，外部通知可选 |
| `deploy/check-tls-expiry.sh` | 每日线上 TLS 证书巡检 |
| `deploy/tls-alert.sh` | `TLS_ALERT_ENABLED` 开关与可选 generic / 钉钉 / 企业微信 Webhook；默认仅本地日志 |
| `deploy/tls-check.service`、`deploy/tls-check.timer` | 每日 03:17（随机延迟 15 分钟）执行巡检 |
| `deploy/tls-alert.conf.example`、`deploy/tls-check.conf.example` | root-only 配置模板，不含真实凭据 |

### 阶段 B：服务器备份与预检

- [ ] 记录 Nginx、Certbot、操作系统版本和当前证书 SAN/issuer/有效期。
- [ ] 备份 `/etc/nginx/ssl/`、`/etc/letsencrypt/`（如已存在）和 `/etc/nginx/conf.d/apms.conf`。
- [ ] 执行 `sudo nginx -t`，确保变更前配置有效。
- [ ] 确认 80 端口公网可达，检查阿里云安全组和本机防火墙。
- [ ] 安装 Certbot 及所需 Nginx 插件；本方案只使用 webroot，不依赖插件自动改配置。确认 `certbot renew --help` 支持 `--run-deploy-hooks`；若版本过旧先升级，不能用不带该参数的 dry-run 代替钩子验收。

### 阶段 C：开放 ACME 验证路径

- [ ] 发布包含 ACME location 的 Nginx 配置。
- [ ] 创建 `/var/www/certbot`，确保 Nginx 可读、Certbot 可写。
- [ ] 在每个待签发域名的验证目录放置临时测试文件。
- [ ] 从公网请求 `http://<域名>/.well-known/acme-challenge/<测试文件>`，确认返回 200 而非 301。
- [ ] 确认业务 HTTP 跳转规则未变，删除临时测试文件。

### 阶段 D：staging 验证与正式签发

- [ ] 首次签发前，先对完整域名集合执行 Let’s Encrypt staging 或 dry-run 验证，避免频繁失败触发正式限额；此阶段尚未安装生产 deploy-hook，不把该结果计为自动续签验收。
- [ ] staging 成功后正式申请两张证书：证书 B 仅 `aoti.apms.top`，证书 A 为 `www.apms.top` + `apms.top`；不申请 `www.aoti.apms.top`。
- [ ] 不删除或覆盖旧阿里云证书备份。
- [ ] 将新证书同步到 APMS 路径，保持 `fullchain.pem=644`、`privkey.pem=600`、目录权限符合最小暴露原则。
- [ ] 执行 `sudo nginx -t && sudo systemctl reload nginx`。

### 阶段 E：自动续签与发版防覆盖

- [ ] 安装并启用 deploy-hook，检查脚本权限为 root 可执行。
- [ ] 执行 `sudo certbot renew --dry-run --run-deploy-hooks`，确认模拟续签和 deploy-hook 均执行；普通 `--dry-run` 的退出码不能作为钩子验收证据。
- [ ] 检查 deploy-hook 自身日志：每个 cert-name 都有本次执行的开始/成功记录、`nginx -t` 通过及 reload 成功；不得只有 Certbot 的 “dry run succeeded” 而没有钩子记录。
- [ ] 比较 `/etc/letsencrypt/live/<cert-name>/fullchain.pem` 与 `/etc/nginx/ssl/<cert-name>/fullchain.pem` 的公钥指纹/证书序列号，确认同步逻辑使用当前有效证书且目标文件一致；不得误把 staging 临时证书写入生产路径。
- [ ] 启用 Certbot timer 或配置唯一 cron，并确认下次运行时间。
- [ ] 安装每日线上巡检 timer/cron，确认首次执行成功、日志产生且无配置错误；用测试证书端点完成 15/13/2/0 天、握手失败、新旧指纹不一致和恢复场景测试。
- [ ] 当前 `TLS_ALERT_ENABLED=0`：确认异常场景仅写本地日志、不调用 Webhook、不产生告警发送失败退出码 `3`，证书异常仍按类型退出 `1/2`；外部 warning/critical/恢复通知及去重测试暂缓，以后启用时补验。
- [ ] 在目标部署环境设置 `TLS_SOURCE=letsencrypt`。
- [ ] 清理远端旧 `/opt/apms/upload/ssl/` 暂存证书，避免下次部署误装。
- [ ] 做一次不更新业务产物的部署配置演练，确认 Nginx 配置发布后 ACME location 仍在、证书未被旧文件覆盖。

### 阶段 F：验收与记录

- [ ] 用浏览器和 `openssl s_client` 验证证书 issuer、SAN、有效期和证书链；将各域名线上证书序列号/公钥指纹与 `/etc/nginx/ssl/<cert-name>/fullchain.pem` 比对，确认 Nginx 实际加载的是目标文件，而不只是磁盘文件已更新。
- [ ] 验证 `https://aoti.apms.top`、`https://www.apms.top`、`https://apms.top` 的登录页、静态资源和 `/prod-api/` 请求正常。
- [ ] 确认 `www.aoti.apms.top` 未配置 DNS、未进入任何证书 SAN，也不再出现在 Nginx `server_name` 或巡检目标中；不对其做可访问性验收。
- [ ] 验证 HTTP ACME 路径返回 200，其他 HTTP 路径仍按原规则跳转。
- [ ] 记录实际执行时间、cert-name、证书有效期、Certbot 版本、`--dry-run --run-deploy-hooks` 结果、钩子日志位置/关键成功行、每日巡检本地日志与退出码、`TLS_ALERT_ENABLED=0` 核验结果、线上证书核对结果和备份位置；不得记录私钥、Account Key、AccessKey、Webhook 或告警凭据。
- [ ] 将本文实现状态按证据更新为“代码已实现 / 已验证 / 已部署”，不得仅凭仓库修改写成生产已生效。

### 生产执行顺序（尚未执行）

1. 由具备 sudo 的部署账户完成阶段 B 备份、Certbot 安装与版本确认。
2. 发布 Nginx ACME 配置；先运行 `sudo bash deploy/setup-letsencrypt.sh` 做无签发预检。
3. 按已确认域名集合执行：先 `--issue --staging`，再 `--issue` 正式签发；`AOTI_DOMAINS` 保持仅 `aoti.apms.top`，不要加入 `www.aoti`。
4. 运行 `sudo bash deploy/install-tls-monitor.sh`；保持 `/etc/apms/tls-alert.conf` 中 `TLS_ALERT_ENABLED="0"`，按阶段 E 完成真实 dry-run hook、本地日志/退出码和线上指纹验收。以后需要外部通知时再单独启用并配置 Webhook。
5. 确认稳定后，在 `/etc/apms/env.conf` 设置 `TLS_SOURCE="letsencrypt"`；下次 `build.sh` 会读取该值并跳过 CA 上传。不要提前设置，否则首次手工证书切换仍需另行执行。
6. 做一次部署配置演练并完成阶段 F；生产状态只能依据真实命令和线上证据更新。

## 6. 回滚方案

### 6.1 签发失败

`certonly` 不修改 Nginx 现有证书配置。若申请失败：

- 保持现有阿里云证书和 Nginx 运行；
- 根据 Certbot 日志修正 DNS、80 端口或 ACME 路径；
- 不反复触发正式签发，先使用 staging/dry-run。

### 6.2 新证书加载失败

1. 停止继续 reload；
2. 恢复备份的 `/etc/nginx/ssl/<域名>/fullchain.pem` 和 `privkey.pem`；
3. 如 Nginx 配置也有问题，恢复备份的 `/etc/nginx/conf.d/apms.conf`；
4. 执行 `sudo nginx -t`，成功后 `sudo systemctl reload nginx`；
5. 若 reload 时 Nginx 未运行，先检查服务状态并启动 Nginx，不能用 reload 代替启动。

### 6.3 自动续签成功但部署失败

此场景不能等待 Certbot 下一次续签：Certbot 已持有新证书，后续定时任务可能认为尚未到期而不再执行 deploy-hook。

1. 不删除 `/etc/letsencrypt/live/` 中已续期的新证书；
2. 若原子替换前的校验失败，生产证书文件应保持原样；若替换后校验/reload 失败，钩子自动恢复上一版完整证书和私钥；
3. 查看 `/var/log/apms-certbot-deploy.log` 与 Certbot 日志，定位同步、权限、`nginx -t` 或 reload 错误；
4. 立即根据本地错误日志人工处理（若以后启用 Webhook，同时处理外部通知），手工执行同目录原子同步、`nginx -t` 和 `systemctl reload nginx`，并核对线上指纹；
5. 修复后可使用 `certbot renew --force-renewal` 配合 deploy-hook 做完整验证，但它会重复签发并受 CA 频率限制，**不是首选日常重试手段**；优先直接验证/修复部署脚本和同步过程；
6. 即使暂时无法修复，每日线上巡检会在剩余 <14 天或新旧指纹不一致时写 warning/critical 本地日志并返回非零；当前外部告警关闭，必须主动查看日志，不得把“Certbot 已续期”视为线上已安全；
7. 必要时临时禁用有故障的 deploy-hook，避免重复 reload，但不能同时关闭每日巡检。

## 7. 风险与注意事项

| 风险 | 影响 | 控制措施 |
|---|---|---|
| 误把 `www.aoti` 加入 SAN 或巡检 | 该域名无 DNS，会导致签发/巡检失败 | 已明确不添加 DNS、不申请、不配置；保持 `AOTI_DOMAINS=aoti.apms.top`，发布后核对 SAN 与巡检目标 |
| 80 端口全站 301 | HTTP-01 校验失败 | ACME location 优先，公网测试文件必须 200 |
| 安全组/防火墙未放行 80 | 校验超时 | 申请前从外网验证，不只在服务器 curl localhost |
| 发版上传旧证书 | 新证书被覆盖、浏览器再次显示旧签发者 | `TLS_SOURCE=letsencrypt` + 清理 upload/ssl + 部署脚本守卫 |
| 下次发版覆盖 ACME location | 自动续签失败 | 将 ACME location 固化到仓库 Nginx 模板并做发布演练 |
| RSA 模数比较不适用于 ECDSA | 部署脚本误判公私钥不匹配 | 改为公钥指纹比较，或本轮继续 RSA |
| 同时启用 timer 和 cron | 重复检查/续签、日志混乱 | 只保留一种调度方式 |
| 未来新增 CDN/SLB/WAF | ECS 证书可能不再是实际对外证书，HTTP 验证可能未回源 | 当前已确认直连 ECS，无此问题；若以后变更接入层，再调整 HTTP-01 回源、`TLS_COMPARE_LIVE` 和证书部署位置 |
| 续签成功但 Nginx 未 reload | 磁盘已更新、内存仍用旧证书；Certbot 后续可能不再触发钩子，旧证书最终过期 | 原子替换 + 失败回滚；`--dry-run --run-deploy-hooks` 验证钩子；每日线上巡检记录新旧指纹不一致和剩余 <14 天异常并非零退出 |
| 普通 `--dry-run` 未执行 deploy-hook | 模拟续签成功但同步/reload 脚本可能完全不可用，形成假验收 | 验收命令必须加 `--run-deploy-hooks`，且必须有钩子自身成功日志与 Nginx 线上证书证据 |
| 钩子失败但 Certbot 退出码仍为 0 | 定时任务表面成功，故障可能被忽略 | 钩子自身非零退出并写本地错误日志；每日巡检独立探测线上证书；当前需人工查看日志，以后可启用 Webhook |
| 依赖 CA 到期提醒邮件或误以为本地日志会主动通知 | 2025-06-04 后 CA 已停止提醒；关闭 Webhook 后不会主动推送 | 保留每日巡检、本地日志和异常退出码，由运维主动检查；需要通知时启用 `TLS_ALERT_ENABLED=1`；注册邮箱不能作为监控手段 |
| 同步中途失败造成证书/私钥半更新 | Nginx 配置校验或 TLS 握手失败 | 先完整校验，再同目录临时文件 + `mv` 原子替换；保留上一版并支持自动回滚 |

## 8. 完成定义

只有同时满足以下条件，才能标记本方案“已验证/已部署”：

- 线上证书由 Let’s Encrypt 签发，SAN 与确认的域名集合一致；
- HTTPS 页面、静态资源和 API 正常；
- HTTP-01 测试路径与原跳转行为均符合预期；
- `certbot renew --dry-run --run-deploy-hooks` 成功；每个 cert-name 的 deploy-hook 均有本次执行的成功日志，目标证书同步一致、`nginx -t` 与 reload 成功，且 Nginx 对外提供的证书与目标文件一致；仅有 Certbot dry-run 成功不算通过；
- 每日线上巡检已启用并实际执行；15/13/2/0 天阈值、握手失败和新旧证书不一致测试有证据；当前 `TLS_ALERT_ENABLED=0` 下仅写本地日志、不请求 Webhook、不产生发送失败 `3`，证书异常仍正确返回 `1/2`；启用告警后的去重、恢复和真实送达测试不作为本轮前置，以后启用时补验；
- deploy-hook 已验证原子替换和失败保留/恢复上一版，不会留下半套证书/私钥；
- 下一次 APMS 配置发布不会恢复旧阿里云证书，也不会删除 ACME location；
- 备份位置和回滚步骤已记录；
- 文档状态、INDEX 和实际执行记录一致。

## 9. 参考资料

- Certbot 官方用户指南：Webroot、证书管理、Renewing certificates：<https://eff-certbot.readthedocs.io/en/stable/using.html>
- Certbot 5.12.1 命令行文档（`renew` / `--run-deploy-hooks` 及 hooks 失败语义）：<https://eff-certbot.readthedocs.io/en/stable/man/certbot.html>
- Let’s Encrypt 工作原理与 HTTP-01 挑战：<https://letsencrypt.org/how-it-works/>
- Let’s Encrypt：Expiration Notification Service Has Ended（2025-06-04 停止到期提醒邮件）：<https://letsencrypt.org/2025/06/26/expiration-notification-service-has-ended/>
- 仓库部署入口：`deploy/build.sh`、`deploy/deploy.sh`、`deploy/apms-nginx.conf`
