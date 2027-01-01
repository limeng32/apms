#!/usr/bin/env bash
# APMS Let's Encrypt 首次签发引导（默认只做预检，不申请、不改 Nginx）。
# 正式执行：
#   sudo certbot certonly --webroot -w /var/www/certbot ...  # 或本脚本 --issue
# 本脚本不读取/保存 Cloud DNS 凭据，不修改 DNS。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${0}")" && pwd)"
# shellcheck source=tls-alert.sh
. "${SCRIPT_DIR}/tls-alert.sh"

ACME_WEBROOT="${ACME_WEBROOT:-/var/www/certbot}"
LETSENCRYPT_ROOT="${LETSENCRYPT_ROOT:-/etc/letsencrypt/live}"
SSL_TARGET_ROOT="${SSL_TARGET_ROOT:-/etc/nginx/ssl}"
CERTBOT_BIN="${CERTBOT_BIN:-certbot}"
# 域名已确认：证书 B 只包含 aoti.apms.top；www.aoti.apms.top 无实际需求，不加 DNS、不申请。
AOTI_DOMAINS="${AOTI_DOMAINS:-aoti.apms.top}"
WWW_DOMAINS="${WWW_DOMAINS:-www.apms.top apms.top}"
CERTBOT_EMAIL="${CERTBOT_EMAIL:-}"
ISSUE=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
用法：bash deploy/setup-letsencrypt.sh [--issue] [--staging]
  无参数       只检查命令、DNS 和 HTTP-01 测试路径，不签发
  --issue      执行正式签发并同步到 /etc/nginx/ssl（会 reload nginx）
  --staging    配合 --issue 使用 Let's Encrypt staging，仅验证流程，不切换生产证书
环境变量：AOTI_DOMAINS / WWW_DOMAINS / CERTBOT_EMAIL / ACME_WEBROOT
USAGE
}

while [ "${#}" -gt 0 ]; do
    case "${1}" in
        --issue) ISSUE=1 ;;
        --staging) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知参数：${1}" >&2; usage; exit 2 ;;
    esac
    shift
done

require_cmd() {
    command -v "${1}" >/dev/null 2>&1 || { echo "缺少命令：${1}" >&2; exit 1; }
}

check_domains_http() {
    local domain probe body code token
    token="apms-preflight-$(date +%s)"
    if ! mkdir -p "${ACME_WEBROOT}/.well-known/acme-challenge" \
        || ! printf '%s\n' "${token}" > "${ACME_WEBROOT}/.well-known/acme-challenge/${token}"; then
        echo "FAIL 无法写入 ${ACME_WEBROOT}；请使用具备权限的账户（通常为 sudo），或设置可写的 ACME_WEBROOT。" >&2
        return 1
    fi
    chmod 644 "${ACME_WEBROOT}/.well-known/acme-challenge/${token}"
    for domain in ${1+"${@}"}; do
        # 这里从本机访问公网域名，同时验证 DNS、安全组和 Nginx ACME location。
        body="$(curl -fsS --max-time 15 "http://${domain}/.well-known/acme-challenge/${token}" 2>/dev/null || true)"
        if [ "${body}" != "${token}" ]; then
            echo "FAIL ${domain}：HTTP-01 测试文件未按 200 返回；请检查 DNS/安全组/80 端口/ACME location（不要继续签发）" >&2
            rm -f "${ACME_WEBROOT}/.well-known/acme-challenge/${token}"
            return 1
        fi
        echo "PASS ${domain} HTTP-01 webroot"
    done
    rm -f "${ACME_WEBROOT}/.well-known/acme-challenge/${token}"
}

issue_cert() {
    local cert_name="${1}" domains="${2}" domain_args=() email_args=() domain
    for domain in ${domains}; do domain_args+=(-d "${domain}"); done
    if [ -n "${CERTBOT_EMAIL}" ]; then email_args=(--email "${CERTBOT_EMAIL}"); else email_args=(--register-unsafely-without-email); fi
    if [ "${DRY_RUN}" -eq 1 ]; then
        cert_name="${cert_name}-staging"
        echo "== STAGING 申请 ${cert_name}: ${domains} =="
        "${CERTBOT_BIN}" certonly --staging --webroot -w "${ACME_WEBROOT}" \
            --non-interactive --agree-tos "${email_args[@]}" \
            --cert-name "${cert_name}" "${domain_args[@]}"
        echo "STAGING 申请成功：${cert_name}；不切换 Nginx 生产证书。"
        return 0
    fi
    echo "== 正式申请 ${cert_name}: ${domains} =="
    "${CERTBOT_BIN}" certonly --webroot -w "${ACME_WEBROOT}" \
        --non-interactive --agree-tos "${email_args[@]}" \
        --cert-name "${cert_name}" "${domain_args[@]}"

    # 复用 deploy-hook 的原子校验/备份/reload 逻辑；dry-run 标志不影响正式 lineage。
    RENEWED_LINEAGE="${LETSENCRYPT_ROOT}/${cert_name}" \
        SSL_TARGET_ROOT="${SSL_TARGET_ROOT}" \
        bash "${SCRIPT_DIR}/certbot-deploy-hook.sh"
}

require_cmd curl
require_cmd openssl
if [ "${ISSUE}" -eq 1 ]; then require_cmd "${CERTBOT_BIN}"; fi
check_domains_http ${AOTI_DOMAINS} ${WWW_DOMAINS}

if [ "${ISSUE}" -eq 0 ]; then
    echo "预检完成。确认域名集合后使用 --issue --staging，再使用 --issue 正式签发。"
    exit 0
fi

issue_cert "aoti.apms.top" "${AOTI_DOMAINS}"
issue_cert "www.apms.top" "${WWW_DOMAINS}"
"${CERTBOT_BIN}" renew --dry-run --run-deploy-hooks
echo "签发与钩子验收完成；请继续运行每日巡检并核对线上证书指纹。"
