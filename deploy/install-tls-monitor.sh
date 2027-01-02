#!/usr/bin/env bash
# 安装 APMS Certbot deploy-hook、每日证书巡检和 systemd timer。
# 用法（服务器 root 或具备 sudo 的部署账户）：
#   sudo bash deploy/install-tls-monitor.sh
# 不申请证书、不修改 Nginx 配置、不切换 TLS_SOURCE；重复执行只更新脚本，不覆盖现有告警配置。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${0}")" && pwd)"
INSTALL_BIN="/usr/local/sbin"
CERTBOT_HOOK_DIR="/etc/letsencrypt/renewal-hooks/deploy"
APMS_ETC="/etc/apms"
SYSTEMD_DIR="/etc/systemd/system"

install -d -m 700 "${APMS_ETC}" "${CERTBOT_HOOK_DIR}" \
    /var/lib/apms-tls-check /var/lib/apms-tls-deploy
touch /var/log/apms-tls-check.log /var/log/apms-tls-alert.log /var/log/apms-certbot-deploy.log
chmod 600 /var/log/apms-tls-check.log /var/log/apms-tls-alert.log /var/log/apms-certbot-deploy.log
install -m 700 "${SCRIPT_DIR}/tls-alert.sh" "${INSTALL_BIN}/apms-tls-alert.sh"
install -m 700 "${SCRIPT_DIR}/certbot-deploy-hook.sh" "${INSTALL_BIN}/apms-certbot-deploy-hook.sh"
install -m 700 "${SCRIPT_DIR}/check-tls-expiry.sh" "${INSTALL_BIN}/apms-check-tls-expiry.sh"
install -m 700 "${SCRIPT_DIR}/certbot-deploy-hook.sh" "${CERTBOT_HOOK_DIR}/apms.sh"

# 脚本在同目录 source tls-alert.sh，因此巡检/钩子旁使用统一文件名副本。
install -m 700 "${SCRIPT_DIR}/tls-alert.sh" "${INSTALL_BIN}/tls-alert.sh"

if [ ! -f "${APMS_ETC}/tls-alert.conf" ]; then
    install -m 600 "${SCRIPT_DIR}/tls-alert.conf.example" "${APMS_ETC}/tls-alert.conf"
    echo "NOTICE: 已创建 ${APMS_ETC}/tls-alert.conf；TLS_ALERT_ENABLED=0 仅记录本地日志。需要外部通知时改为 1 并填写 TLS_ALERT_WEBHOOK。"
elif ! grep -q '^TLS_ALERT_ENABLED=' "${APMS_ETC}/tls-alert.conf"; then
    # 旧配置不覆盖 Webhook；仅追加显式安全默认值，避免升级后意外外发。
    printf '\n# 0=仅本地日志；1=启用下方 Webhook。\nTLS_ALERT_ENABLED="0"\n' \
        >> "${APMS_ETC}/tls-alert.conf"
    chmod 600 "${APMS_ETC}/tls-alert.conf"
    echo "NOTICE: 已为现有 ${APMS_ETC}/tls-alert.conf 追加 TLS_ALERT_ENABLED=0，原配置未覆盖。"
fi
if [ ! -f "${APMS_ETC}/tls-check.conf" ]; then
    install -m 600 "${SCRIPT_DIR}/tls-check.conf.example" "${APMS_ETC}/tls-check.conf"
    echo "NOTICE: 已创建 ${APMS_ETC}/tls-check.conf；当前直连 ECS 架构保持 TLS_COMPARE_LIVE=1。若以后接入 CDN/SLB，再改为 0 并在接入层核对证书。"
fi

install -m 644 "${SCRIPT_DIR}/tls-check.service" "${SYSTEMD_DIR}/apms-tls-check.service"
install -m 644 "${SCRIPT_DIR}/tls-check.timer" "${SYSTEMD_DIR}/apms-tls-check.timer"
systemctl daemon-reload
systemctl enable --now apms-tls-check.timer

echo "Installed. Next:"
echo "  1) 保持 TLS_ALERT_ENABLED=0 仅本地日志；需要通知时再改为 1 并配置 Webhook"
echo "     editor ${APMS_ETC}/tls-alert.conf"
echo "  2) /usr/local/sbin/apms-check-tls-expiry.sh; echo exit=\${?}  # 0=正常 1=证书异常 2=配置/依赖错误"
echo "  3) certbot renew --dry-run --run-deploy-hooks"
echo "  4) journalctl -u apms-tls-check.service -n 100 --no-pager"
