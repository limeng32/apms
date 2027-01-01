#!/usr/bin/env bash
# Certbot deploy-hook：把续期成功的当前证书原子同步到 APMS Nginx 路径。
# 安装：/etc/letsencrypt/renewal-hooks/deploy/apms.sh（root 700）
# 测试：certbot renew --dry-run --run-deploy-hooks
#
# 安全原则：先完整校验，再原子替换；nginx -t/reload 失败恢复上一版。
# 本脚本不打印私钥，不依赖 certbot renew 的退出码表达钩子成败。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${0}")" && pwd)"
TLS_ALERT_LIB="${TLS_ALERT_LIB:-}"
if [ -z "${TLS_ALERT_LIB}" ]; then
    if [ -f "${SCRIPT_DIR}/tls-alert.sh" ]; then
        TLS_ALERT_LIB="${SCRIPT_DIR}/tls-alert.sh"
    elif [ -f /usr/local/sbin/apms-tls-alert.sh ]; then
        TLS_ALERT_LIB="/usr/local/sbin/apms-tls-alert.sh"
    else
        TLS_ALERT_LIB="/usr/local/sbin/tls-alert.sh"
    fi
fi
# shellcheck source=tls-alert.sh
. "${TLS_ALERT_LIB}"
TLS_LOG_FILE="${TLS_DEPLOY_LOG:-/var/log/apms-certbot-deploy.log}"

SSL_TARGET_ROOT="${SSL_TARGET_ROOT:-/etc/nginx/ssl}"
DEPLOY_STATE_ROOT="${DEPLOY_STATE_ROOT:-/var/lib/apms-tls-deploy}"
if [ -z "${NGINX_BIN:-}" ]; then
    if [ -x /usr/sbin/nginx ]; then NGINX_BIN="/usr/sbin/nginx"; else NGINX_BIN="nginx"; fi
fi
if [ -z "${SYSTEMCTL_BIN:-}" ]; then
    if [ -x /usr/bin/systemctl ]; then SYSTEMCTL_BIN="/usr/bin/systemctl"
    elif [ -x /bin/systemctl ]; then SYSTEMCTL_BIN="/bin/systemctl"
    else SYSTEMCTL_BIN="systemctl"; fi
fi
NGINX_TEST_CMD="${NGINX_TEST_CMD:-${NGINX_BIN} -t}"
NGINX_RELOAD_CMD="${NGINX_RELOAD_CMD:-${SYSTEMCTL_BIN} reload nginx}"
RENEWED_LINEAGE="${RENEWED_LINEAGE:-}"
CERT_NAME="${RENEWED_LINEAGE##*/}"
SOURCE_CERT="${RENEWED_LINEAGE}/fullchain.pem"
SOURCE_KEY="${RENEWED_LINEAGE}/privkey.pem"
TARGET_DIR="${SSL_TARGET_ROOT}/${CERT_NAME}"
BACKUP_DIR="${DEPLOY_STATE_ROOT}/${CERT_NAME}/last-good"
TIMESTAMP="$(date '+%Y%m%d_%H%M%S')"
FAILED=0
FAILURE_REASON=""

fail() {
    FAILED=1
    FAILURE_REASON="${1}"
    tls_log "DEPLOY-FAILED cert=${CERT_NAME} reason=${1}"
}

run_root_cmd() {
    # 测试时可通过 NGINX_TEST_CMD/RELOAD 注入本地假命令；生产直接执行。
    bash -c "${1}"
}

if [ -z "${RENEWED_LINEAGE:-}" ] || [ ! -f "${SOURCE_CERT}" ] || [ ! -f "${SOURCE_KEY}" ]; then
    tls_log "DEPLOY-FAILED cert=${CERT_NAME:-unknown} reason=missing-renewed-files"
    tls_alert_send critical "证书部署失败" "cert=${CERT_NAME:-unknown}; reason=missing-renewed-files" || true
    exit 1
fi

SHA256_CMD="sha256sum"
command -v sha256sum >/dev/null 2>&1 || SHA256_CMD="shasum -a 256"
CERT_FP="$(openssl x509 -in "${SOURCE_CERT}" -noout -pubkey 2>/dev/null \
    | openssl pkey -pubin -outform DER 2>/dev/null | ${SHA256_CMD} | awk '{print $1}')"
KEY_FP="$(openssl pkey -in "${SOURCE_KEY}" -pubout -outform DER 2>/dev/null \
    | ${SHA256_CMD} | awk '{print $1}')"
if [ -z "${CERT_FP}" ] || [ "${CERT_FP}" != "${KEY_FP}" ]; then
    fail "certificate-key-mismatch"
fi
if ! openssl x509 -in "${SOURCE_CERT}" -noout -checkend 0 >/dev/null 2>&1; then
    fail "source-certificate-expired-or-invalid"
fi

if [ "${FAILED}" -eq 0 ]; then
    mkdir -p "${TARGET_DIR}" "${BACKUP_DIR}" || fail "create-target-directory-failed"
    chmod 700 "${TARGET_DIR}" 2>/dev/null || true
fi

# 保留上一版完整证书/私钥，供 nginx -t/reload 失败时回滚。
HAD_OLD=0
if [ "${FAILED}" -eq 0 ] && [ -f "${TARGET_DIR}/fullchain.pem" ] && [ -f "${TARGET_DIR}/privkey.pem" ]; then
    cp -p "${TARGET_DIR}/fullchain.pem" "${BACKUP_DIR}/fullchain.pem" \
        && cp -p "${TARGET_DIR}/privkey.pem" "${BACKUP_DIR}/privkey.pem" \
        && HAD_OLD=1 || fail "backup-old-certificate-failed"
fi

TMP_CERT="${TARGET_DIR}/.fullchain.${TIMESTAMP}.tmp"
TMP_KEY="${TARGET_DIR}/.privkey.${TIMESTAMP}.tmp"
if [ "${FAILED}" -eq 0 ]; then
    if ! cp "${SOURCE_CERT}" "${TMP_CERT}" || ! cp "${SOURCE_KEY}" "${TMP_KEY}"; then
        fail "copy-to-staging-failed"
        rm -f "${TMP_CERT}" "${TMP_KEY}" 2>/dev/null || true
    else
        chmod 644 "${TMP_CERT}" && chmod 600 "${TMP_KEY}" || fail "staging-permission-failed"
    fi
fi

if [ "${FAILED}" -eq 0 ]; then
    # 同目录 mv 为原子替换；先 cert 后 key 的极短窗口不会被 reload 并发读取。
    mv -f "${TMP_CERT}" "${TARGET_DIR}/fullchain.pem" \
        && mv -f "${TMP_KEY}" "${TARGET_DIR}/privkey.pem" \
        || fail "atomic-replace-failed"
fi

if [ "${FAILED}" -eq 0 ]; then
    if ! run_root_cmd "${NGINX_TEST_CMD}"; then
        fail "nginx-config-test-failed"
    elif ! run_root_cmd "${NGINX_RELOAD_CMD}"; then
        fail "nginx-reload-failed"
    fi
fi

# 替换后失败：恢复上一版并再次校验/reload；替换前失败则原文件未被改动。
if [ "${FAILED}" -ne 0 ] && [ "${HAD_OLD}" -eq 1 ] \
    && [ -f "${BACKUP_DIR}/fullchain.pem" ] && [ -f "${BACKUP_DIR}/privkey.pem" ]; then
    tls_log "DEPLOY-ROLLBACK cert=${CERT_NAME} reason=${FAILURE_REASON}"
    ROLLBACK_OK=0
    if cp -p "${BACKUP_DIR}/fullchain.pem" "${TARGET_DIR}/fullchain.pem" \
        && cp -p "${BACKUP_DIR}/privkey.pem" "${TARGET_DIR}/privkey.pem" \
        && chmod 644 "${TARGET_DIR}/fullchain.pem" \
        && chmod 600 "${TARGET_DIR}/privkey.pem" \
        && run_root_cmd "${NGINX_TEST_CMD}" \
        && run_root_cmd "${NGINX_RELOAD_CMD}"; then
        ROLLBACK_OK=1
    fi
    if [ "${ROLLBACK_OK}" -eq 1 ]; then
        tls_log "DEPLOY-ROLLBACK-OK cert=${CERT_NAME}"
        # 已恢复上一版且 nginx 校验/reload 成功：本次没有留下半更新，但仍以非零退出
        # 告知 Certbot/运维本次新证书部署失败，同时保留即时告警。
        FAILURE_REASON="${FAILURE_REASON};rolled-back-to-last-good"
    else
        tls_log "DEPLOY-ROLLBACK-FAILED cert=${CERT_NAME} reason=restore-or-reload-failed"
        FAILURE_REASON="${FAILURE_REASON};rollback-failed"
    fi
fi

rm -f "${TMP_CERT}" "${TMP_KEY}" 2>/dev/null || true

if [ "${FAILED}" -ne 0 ]; then
    tls_alert_send critical "证书部署失败" \
        "cert=${CERT_NAME}; reason=${FAILURE_REASON}; action=检查 /var/log/apms-certbot-deploy.log 并立即修复" || true
    exit 1
fi

tls_log "DEPLOY-OK cert=${CERT_NAME} fingerprint=${CERT_FP}"
exit 0
