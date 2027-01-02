#!/usr/bin/env bash
# APMS 每日线上 HTTPS 证书巡检。
# 直接 TLS 握手读取实际对外证书，不依赖 Certbot renew 的退出码。
# 退出码：0=全部正常；1=证书/探测问题；2=自身配置或依赖错误；
#         3=已启用外部告警但发送失败（TLS_ALERT_ENABLED=0 时不会因未发送返回 3）。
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

TLS_CHECK_CONFIG="${TLS_CHECK_CONFIG:-/etc/apms/tls-check.conf}"
if [ -f "${TLS_CHECK_CONFIG}" ]; then
    # shellcheck disable=SC1090
    . "${TLS_CHECK_CONFIG}"
fi

STATE_ROOT="${TLS_CHECK_STATE_ROOT:-/var/lib/apms-tls-check/state}"
CHECK_LOG="${TLS_CHECK_LOG:-/var/log/apms-tls-check.log}"
LETSENCRYPT_ROOT="${TLS_LETSENCRYPT_ROOT:-/etc/letsencrypt/live}"
RENEWED_GRACE_SECONDS="${TLS_RENEWED_GRACE_SECONDS:-86400}"
WARNING_SECONDS="${TLS_WARNING_SECONDS:-1209600}"   # 14 天
CRITICAL_SECONDS="${TLS_CRITICAL_SECONDS:-259200}"  # 3 天
ALERT_WARNING_INTERVAL="${TLS_ALERT_WARNING_INTERVAL:-86400}"
ALERT_CRITICAL_INTERVAL="${TLS_ALERT_CRITICAL_INTERVAL:-21600}"
TLS_CONNECT_TIMEOUT="${TLS_CONNECT_TIMEOUT:-10}"
TLS_VERIFY_CHAIN="${TLS_VERIFY_CHAIN:-1}"

# host|port|server_name|cert_name；host 是连接地址，server_name 是 SNI/校验域名。
# cert_name 用于和 /etc/letsencrypt/live/<cert_name> 比对；CDN/SLB 场景设 TLS_COMPARE_LIVE=0。
TLS_CHECK_TARGETS="${TLS_CHECK_TARGETS:-aoti.apms.top|443|aoti.apms.top|aoti.apms.top
www.apms.top|443|www.apms.top|www.apms.top
apms.top|443|apms.top|www.apms.top}"
TLS_COMPARE_LIVE="${TLS_COMPARE_LIVE:-1}"

ISSUES=0
DOMAIN_ISSUES=0
CONFIG_ERRORS=0
ALERT_FAILURES=0
RECOVERED_DOMAINS=""
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/apms-tls-check.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

mkdir -p "${STATE_ROOT}" 2>/dev/null || CONFIG_ERRORS=$((CONFIG_ERRORS + 1))
touch "${CHECK_LOG}" 2>/dev/null || true

check_log() {
    local line="[$(date '+%Y-%m-%d %H:%M:%S')] ${*}"
    printf '%s\n' "${line}"
    printf '%s\n' "${line}" 2>/dev/null >> "${CHECK_LOG}" || true
}

to_epoch() {
    local value="${1}" epoch=""
    if date -u -d "${value}" +%s >/dev/null 2>&1; then
        date -u -d "${value}" +%s
        return 0
    fi
    if date -u -j -f "%b %e %T %Y %Z" "${value}" +%s >/dev/null 2>&1; then
        date -u -j -f "%b %e %T %Y %Z" "${value}" +%s
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import sys,datetime; print(int(datetime.datetime.strptime(sys.argv[1], "%b %d %H:%M:%S %Y %Z").replace(tzinfo=datetime.timezone.utc).timestamp()))' "${value}" 2>/dev/null && return 0
    fi
    return 1
}

file_mtime_epoch() {
    local file="${1}"
    if stat -c %Y "${file}" >/dev/null 2>&1; then
        stat -c %Y "${file}"
    else
        stat -f %m "${file}" 2>/dev/null
    fi
}

safe_name() {
    printf '%s' "${1}" | tr -c 'A-Za-z0-9._-' '_'
}

# 同一域名/级别/原因/证书指纹在间隔内不重复发送；任一关键状态变化立即提醒。
report_issue() {
    local domain="${1}" level="${2}" reason="${3}" detail="${4}" fingerprint="${5:-unknown}"
    local safe key state now interval last=0 old_fp="" rc
    ISSUES=$((ISSUES + 1))
    DOMAIN_ISSUES=$((DOMAIN_ISSUES + 1))
    check_log "ISSUE domain=${domain} level=${level} reason=${reason} ${detail}"
    safe="$(safe_name "${domain}")"
    key="$(safe_name "${level}-${reason}")"
    state="${STATE_ROOT}/${safe}.${key}.state"
    now="$(date +%s)"
    if [ -f "${state}" ]; then
        last="$(head -1 "${state}" 2>/dev/null || printf '0')"
        old_fp="$(tail -1 "${state}" 2>/dev/null || true)"
        case "${last}" in ''|*[!0-9]*) last=0 ;; esac
    fi
    interval="${ALERT_WARNING_INTERVAL}"
    [ "${level}" = "critical" ] && interval="${ALERT_CRITICAL_INTERVAL}"
    if [ "${TLS_ALERT_ENABLED}" = "1" ] \
        && [ "${last}" -gt 0 ] && [ $((now - last)) -lt "${interval}" ] \
        && [ "${old_fp}" = "${fingerprint}" ]; then
        return 0
    fi
    tls_alert_send "${level}" "HTTPS 证书巡检：${domain}" "reason=${reason}; ${detail}"
    rc="${?}"
    if [ "${rc}" -eq 0 ]; then
        printf '%s\n%s\n' "${now}" "${fingerprint}" > "${state}" 2>/dev/null || true
    elif [ "${rc}" -eq 2 ]; then
        # 主动关闭外发：不写“已通知”状态，也不算告警故障；下次启用可立即提醒。
        rm -f "${state}" 2>/dev/null || true
    else
        ALERT_FAILURES=$((ALERT_FAILURES + 1))
    fi
}

clear_recovered() {
    local domain="${1}" safe found=0 f
    safe="$(safe_name "${domain}")"
    for f in "${STATE_ROOT}/${safe}".*.state; do
        [ -f "${f}" ] || continue
        rm -f "${f}" 2>/dev/null || true
        found=1
    done
    if [ "${found}" -eq 1 ]; then
        RECOVERED_DOMAINS="${RECOVERED_DOMAINS} ${domain}"
    fi
}

if ! command -v openssl >/dev/null 2>&1; then
    check_log "CONFIG-ERROR openssl-missing"
    tls_alert_send error "HTTPS 证书巡检失败" "reason=openssl-missing" || true
    exit 2
fi

NOW_EPOCH="$(date +%s)"
while IFS='|' read -r connect_host port server_name cert_name; do
    [ -n "${connect_host:-}" ] || continue
    port="${port:-443}"
    server_name="${server_name:-${connect_host}}"
    cert_name="${cert_name:-${server_name}}"
    DOMAIN_ISSUES=0
    PEM_FILE="${TMP_DIR}/${server_name}.pem"
    ERR_FILE="${TMP_DIR}/${server_name}.err"

    S_CLIENT_OPTS=(-connect "${connect_host}:${port}" -servername "${server_name}" -showcerts)
    if [ "${TLS_VERIFY_CHAIN}" = "1" ]; then
        S_CLIENT_OPTS+=(-verify_return_error)
        # 较新的 OpenSSL 支持 -verify_hostname；LibreSSL（macOS 自带）不支持时，
        # 仍保留证书链 Verify return code 检查，并由证书 SAN 日志辅助核对域名。
        if openssl s_client -help 2>&1 | grep -q -- '-verify_hostname'; then
            S_CLIENT_OPTS+=(-verify_hostname "${server_name}")
        fi
    fi
    # openssl 非零退出也可能已输出叶子证书，因此始终先保存输出再判断。
    if command -v timeout >/dev/null 2>&1; then
        timeout "${TLS_CONNECT_TIMEOUT}" openssl s_client "${S_CLIENT_OPTS[@]}" \
            </dev/null > "${PEM_FILE}" 2>"${ERR_FILE}" || true
    else
        # macOS 测试机没有 GNU timeout，且 LibreSSL 参数集较旧；保持最小兼容参数。
        openssl s_client "${S_CLIENT_OPTS[@]}" \
            </dev/null > "${PEM_FILE}" 2>"${ERR_FILE}" || true
    fi

    if ! openssl x509 -in "${PEM_FILE}" -noout -enddate >/dev/null 2>&1; then
        report_issue "${server_name}" critical "tls-handshake-failed" \
            "connect=${connect_host}:${port}; 未取得有效证书" "no-cert-${connect_host}:${port}"
        continue
    fi

    ONLINE_FP="$(openssl x509 -in "${PEM_FILE}" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2-)"
    END_TEXT="$(openssl x509 -in "${PEM_FILE}" -noout -enddate 2>/dev/null | cut -d= -f2-)"
    END_EPOCH="$(to_epoch "${END_TEXT}" || true)"
    DAYS_LEFT="unknown"
    if [ -n "${END_EPOCH}" ]; then
        SECONDS_LEFT=$((END_EPOCH - NOW_EPOCH))
        DAYS_LEFT=$((SECONDS_LEFT / 86400))
        if [ "${SECONDS_LEFT}" -lt 0 ]; then
            report_issue "${server_name}" critical "certificate-expired" "notAfter=${END_TEXT}; days=${DAYS_LEFT}" "${ONLINE_FP}"
        elif [ "${SECONDS_LEFT}" -lt "${CRITICAL_SECONDS}" ]; then
            report_issue "${server_name}" critical "certificate-expiring-soon" "notAfter=${END_TEXT}; days=${DAYS_LEFT}" "${ONLINE_FP}"
        elif [ "${SECONDS_LEFT}" -lt "${WARNING_SECONDS}" ]; then
            report_issue "${server_name}" warning "certificate-expiring-soon" "notAfter=${END_TEXT}; days=${DAYS_LEFT}" "${ONLINE_FP}"
        fi
    else
        CONFIG_ERRORS=$((CONFIG_ERRORS + 1))
        report_issue "${server_name}" error "expiry-parse-failed" "notAfter=${END_TEXT}" "${ONLINE_FP}"
    fi

    if [ "${TLS_VERIFY_CHAIN}" = "1" ]; then
        VERIFY_CODE="$(sed -n 's/.*Verify return code: \([0-9][0-9]*\).*/\1/p' "${PEM_FILE}" | tail -1)"
        if [ -n "${VERIFY_CODE}" ] && [ "${VERIFY_CODE}" != "0" ]; then
            report_issue "${server_name}" critical "certificate-chain-or-hostname-invalid" \
                "verify_code=${VERIFY_CODE}; days=${DAYS_LEFT}" "${ONLINE_FP}"
        elif [ -z "${VERIFY_CODE}" ]; then
            report_issue "${server_name}" warning "verify-status-unknown" "无法从 s_client 输出确认证书链状态" "${ONLINE_FP}"
        fi
    fi

    LIVE_CERT="${LETSENCRYPT_ROOT}/${cert_name}/fullchain.pem"
    if [ "${TLS_COMPARE_LIVE}" = "1" ] && [ -f "${LIVE_CERT}" ]; then
        LIVE_FP="$(openssl x509 -in "${LIVE_CERT}" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2-)"
        LIVE_MTIME="$(file_mtime_epoch "${LIVE_CERT}" || printf '0')"
        case "${LIVE_MTIME}" in ''|*[!0-9]*) LIVE_MTIME=0 ;; esac
        if [ -n "${LIVE_FP}" ] && [ -n "${ONLINE_FP}" ] && [ "${LIVE_FP}" != "${ONLINE_FP}" ] \
            && [ $((NOW_EPOCH - LIVE_MTIME)) -gt "${RENEWED_GRACE_SECONDS}" ]; then
            report_issue "${server_name}" critical "renewed-cert-not-deployed" \
                "cert=${cert_name}; live 与线上指纹不一致且超过 ${RENEWED_GRACE_SECONDS}s 宽限期" \
                "${ONLINE_FP}|live=${LIVE_FP}"
        fi
    fi

    if [ "${DOMAIN_ISSUES}" -eq 0 ]; then
        clear_recovered "${server_name}"
    fi
    check_log "OK domain=${server_name} days=${DAYS_LEFT} fingerprint=${ONLINE_FP:-unknown}"
done <<EOF
${TLS_CHECK_TARGETS}
EOF

if [ "${ISSUES}" -eq 0 ] && [ -n "${RECOVERED_DOMAINS}" ]; then
    tls_alert_send info "HTTPS 证书巡检已恢复" "recovered:${RECOVERED_DOMAINS}"
    rc="${?}"
    if [ "${rc}" -ne 0 ] && [ "${rc}" -ne 2 ]; then
        ALERT_FAILURES=$((ALERT_FAILURES + 1))
    fi
fi

if [ "${ALERT_FAILURES}" -gt 0 ]; then
    check_log "ALERT-DELIVERY-FAILED count=${ALERT_FAILURES}"
    exit 3
fi
if [ "${CONFIG_ERRORS}" -gt 0 ]; then
    exit 2
fi
if [ "${ISSUES}" -gt 0 ]; then
    exit 1
fi
check_log "PASS all targets"
exit 0
