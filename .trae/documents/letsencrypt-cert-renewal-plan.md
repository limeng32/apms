# Let’s Encrypt 证书替换与自动续签方案

> 文档类别：实施方案
> 决策状态：草案（域名范围、提醒邮箱和接入层待确认）
> 实现状态：未开始
> 适用范围：正式 ECS `39.97.246.69` 上的 Nginx；不涉及本机 UAT、M4 助手或应用业务代码
> 依据：2027-01-01 对仓库部署脚本与公网 DNS/HTTP 的只读检查；Certbot 官方 webroot/renew 文档
> 操作边界：本文是实施规划，不构成直接操作服务器、修改 DNS 或部署生产的授权；执行前仍需用户确认目标环境与时间窗口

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
- 不把证书私钥、Let’s Encrypt account key、阿里云 AccessKey 或提醒邮箱之外的敏感信息提交到 Git。
- 不部署或测试 UAT/prod；实际生产切换须由用户明确授权后执行。

## 2. 现状与已核实前置条件

### 2.1 现有证书族

仓库当前 Nginx 配置见 `deploy/apms-nginx.conf`：

| cert-name / 目录 | Nginx `server_name` | 证书路径 |
|---|---|---|
| `aoti.apms.top` | `aoti.apms.top`、`www.aoti.apms.top` | `/etc/nginx/ssl/aoti.apms.top/fullchain.pem`、`privkey.pem` |
| `www.apms.top` | `www.apms.top`、`apms.top` | `/etc/nginx/ssl/www.apms.top/fullchain.pem`、`privkey.pem` |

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
- `www.aoti.apms.top` 是当前阻塞项：要么先补 DNS A 记录，要么从首张证书的本轮 SAN 中移除。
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

## 3. 待用户确认的决策

开始生产操作前必须确认：

1. **`www.aoti.apms.top` 是否保留**
   - 保留：先添加指向 `39.97.246.69` 的 A 记录，并验证公网解析；
   - 暂不保留：`aoti.apms.top` 证书只包含裸域，现有 Nginx server_name 可暂时保留 www，但 www 在 DNS 恢复前仍无法访问。
2. **证书提醒邮箱**：用于 Let’s Encrypt 到期/账号通知；若不提供，使用 Certbot 的无邮箱注册参数并记录该决定。
3. **接入层**：确认域名是否直接解析到本 ECS，前面没有 CDN、SLB、WAF 或其他代理。若存在，需要额外在对应平台配置证书和 HTTP-01 回源规则。
4. **密钥类型**：推荐 ECDSA；若希望尽量少改现有部署检查，也可先使用 RSA，再单独优化公钥匹配逻辑。

## 4. 推荐技术方案

### 4.1 Certbot webroot

为两个 cert-name 分别申请：

- `aoti.apms.top`：至少包含 `aoti.apms.top`，是否加入 `www.aoti.apms.top` 由第 3 节决定；
- `www.apms.top`：包含 `www.apms.top` 和 `apms.top`。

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
2. 同步 `fullchain.pem` 和 `privkey.pem` 到对应 APMS 目录；
3. 校验证书链、私钥匹配和权限；
4. 执行 `nginx -t`；
5. 校验成功后 `systemctl reload nginx`；
6. 失败时输出明确错误到日志，不打印私钥或完整敏感内容。

日常检查命令：

```bash
sudo certbot certificates
sudo certbot renew --dry-run
systemctl list-timers | grep -i certbot
```

## 5. 实施任务与顺序

### 阶段 A：本地脚本与配置改造

- [ ] 修改 `deploy/apms-nginx.conf`：在两个正式域名的 80 server 中增加 `location ^~ /.well-known/acme-challenge/`，将原 301 跳转放入 `location /`，保持其他路径跳转语义不变。
- [ ] 确认 ACME location 不被静态资源正则或其他 location 抢占；`root`、`try_files` 和默认 `text/plain` 行为正确。
- [ ] 为 `build.sh` / `deploy.sh` 增加显式 `TLS_SOURCE=manual|letsencrypt`：
  - 默认 `manual`，保持旧机器和既有流程兼容；
  - 目标服务器使用 `letsencrypt` 时，`build.sh` 跳过 `.trae/CA` 上传；
  - `deploy.sh` 忽略并清理旧 `upload/ssl` 暂存目录，不覆盖 `/etc/nginx/ssl` 中由 Certbot 钩子维护的文件。
- [ ] 将证书/私钥匹配检查改为兼容 RSA 与 ECDSA 的公钥指纹比较。
- [ ] 所有 shell 变量使用 `${name}`，避免 `set -u` 与中文相邻导致 unbound variable；执行 `bash -n deploy/build.sh deploy/deploy.sh`。
- [ ] 本地检查 Nginx 配置 diff，确认除 ACME 验证和必要注释外，不改变业务路由。

### 阶段 B：服务器备份与预检

- [ ] 记录 Nginx、Certbot、操作系统版本和当前证书 SAN/issuer/有效期。
- [ ] 备份 `/etc/nginx/ssl/`、`/etc/letsencrypt/`（如已存在）和 `/etc/nginx/conf.d/apms.conf`。
- [ ] 执行 `sudo nginx -t`，确保变更前配置有效。
- [ ] 确认 80 端口公网可达，检查阿里云安全组和本机防火墙。
- [ ] 安装 Certbot 及所需 Nginx 插件；本方案只使用 webroot，不依赖插件自动改配置。

### 阶段 C：开放 ACME 验证路径

- [ ] 发布包含 ACME location 的 Nginx 配置。
- [ ] 创建 `/var/www/certbot`，确保 Nginx 可读、Certbot 可写。
- [ ] 在每个待签发域名的验证目录放置临时测试文件。
- [ ] 从公网请求 `http://<域名>/.well-known/acme-challenge/<测试文件>`，确认返回 200 而非 301。
- [ ] 确认业务 HTTP 跳转规则未变，删除临时测试文件。

### 阶段 D：staging 验证与正式签发

- [ ] 先对完整域名集合执行 Let’s Encrypt staging 或 dry-run 验证，避免频繁失败触发正式限额。
- [ ] staging 成功后正式申请两张证书；`www.aoti.apms.top` 仅在 DNS 已就绪时加入。
- [ ] 不删除或覆盖旧阿里云证书备份。
- [ ] 将新证书同步到 APMS 路径，保持 `fullchain.pem=644`、`privkey.pem=600`、目录权限符合最小暴露原则。
- [ ] 执行 `sudo nginx -t && sudo systemctl reload nginx`。

### 阶段 E：自动续签与发版防覆盖

- [ ] 安装并启用 deploy-hook，检查脚本权限为 root 可执行。
- [ ] 执行 `sudo certbot renew --dry-run`，确认模拟续签和钩子成功。
- [ ] 启用 Certbot timer 或配置唯一 cron，并确认下次运行时间。
- [ ] 在目标部署环境设置 `TLS_SOURCE=letsencrypt`。
- [ ] 清理远端旧 `/opt/apms/upload/ssl/` 暂存证书，避免下次部署误装。
- [ ] 做一次不更新业务产物的部署配置演练，确认 Nginx 配置发布后 ACME location 仍在、证书未被旧文件覆盖。

### 阶段 F：验收与记录

- [ ] 用浏览器和 `openssl s_client` 验证证书 issuer、SAN、有效期和证书链。
- [ ] 验证 `https://aoti.apms.top`、`https://www.apms.top`、`https://apms.top` 的登录页、静态资源和 `/prod-api/` 请求正常。
- [ ] 若启用 `www.aoti.apms.top`，验证其 DNS、证书和跳转。
- [ ] 验证 HTTP ACME 路径返回 200，其他 HTTP 路径仍按原规则跳转。
- [ ] 记录实际执行时间、cert-name、证书有效期、Certbot 版本、dry-run 结果和备份位置；不得记录私钥、Account Key 或 AccessKey。
- [ ] 将本文实现状态按证据更新为“代码已实现 / 已验证 / 已部署”，不得仅凭仓库修改写成生产已生效。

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

### 6.3 自动续签钩子失败

- 不删除 `/etc/letsencrypt/live/` 中已有证书；
- 保留当前 APMS 证书，先排查同步、权限或 `nginx -t` 错误；
- 必要时临时禁用 deploy-hook，避免每次续签重复 reload 失败；
- 证书到期前仍可手工同步并 reload。

## 7. 风险与注意事项

| 风险 | 影响 | 控制措施 |
|---|---|---|
| `www.aoti` 无 DNS | 整张包含该 SAN 的证书签发失败 | 先补 DNS，或从本轮域名集合移除 |
| 80 端口全站 301 | HTTP-01 校验失败 | ACME location 优先，公网测试文件必须 200 |
| 安全组/防火墙未放行 80 | 校验超时 | 申请前从外网验证，不只在服务器 curl localhost |
| 发版上传旧证书 | 新证书被覆盖、浏览器再次显示旧签发者 | `TLS_SOURCE=letsencrypt` + 清理 upload/ssl + 部署脚本守卫 |
| 下次发版覆盖 ACME location | 自动续签失败 | 将 ACME location 固化到仓库 Nginx 模板并做发布演练 |
| RSA 模数比较不适用于 ECDSA | 部署脚本误判公私钥不匹配 | 改为公钥指纹比较，或本轮继续 RSA |
| 同时启用 timer 和 cron | 重复检查/续签、日志混乱 | 只保留一种调度方式 |
| 前面存在 CDN/SLB | ECS 证书不是实际对外证书，HTTP 验证可能未回源 | 先确认接入层，再决定证书部署位置 |
| 续签成功但 Nginx 未 reload | 磁盘已更新、内存仍用旧证书 | 使用 deploy-hook，并以线上 `notAfter` 和 dry-run 验证 |

## 8. 完成定义

只有同时满足以下条件，才能标记本方案“已验证/已部署”：

- 线上证书由 Let’s Encrypt 签发，SAN 与确认的域名集合一致；
- HTTPS 页面、静态资源和 API 正常；
- HTTP-01 测试路径与原跳转行为均符合预期；
- `certbot renew --dry-run` 成功，续签后同步与 reload 钩子有明确成功证据；
- 下一次 APMS 配置发布不会恢复旧阿里云证书，也不会删除 ACME location；
- 备份位置和回滚步骤已记录；
- 文档状态、INDEX 和实际执行记录一致。

## 9. 参考资料

- Certbot 官方用户指南：Webroot、证书管理、Renewing certificates：<https://eff-certbot.readthedocs.io/en/stable/using.html>
- Let’s Encrypt 工作原理与 HTTP-01 挑战：<https://letsencrypt.org/how-it-works/>
- 仓库部署入口：`deploy/build.sh`、`deploy/deploy.sh`、`deploy/apms-nginx.conf`
