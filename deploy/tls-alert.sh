#!/usr/bin/env bash
# APMS TLS 告警公共函数：由 certbot-deploy-hook.sh / check-tls-expiry.sh source。
# 配置默认来自 /etc/apms/tls-alert.conf（root 600），绝不把 Webhook 写入 Git。
# 支持：generic / dingtalk / wecom 三种 JSON 文本消息；不读取或发送证书私钥。

if [ -z "${TLS_ALERT_LOADED:-}" ]; then
    TLS_ALERT_LOADED=1
    TLS_ALERT_CONFIG="${TLS_ALERT_CONFIG:-/etc/apms/tls-alert.conf}"
    if [ -f "${TLS_ALERT_CONFIG}" ]; then
        # shellcheck disable=SC1090
        . "${TLS_ALERT_CONFIG}"
    fi
    # 显式默认关闭：旧配置缺少该键时也不得意外请求外部 Webhook。
    TLS_ALERT_ENABLED="${TLS_ALERT_ENABLED:-0}"
    TLS_ALERT_FORMAT="${TLS_ALERT_FORMAT:-generic}"
    TLS_LOG_FILE="${TLS_LOG_FILE:-/var/log/apms-tls-alert.log}"
fi

tls_log() {
    local line
    line="[$(date '+%Y-%m-%d %H:%M:%S')] ${*}"
    printf '%s\n' "${line}"
    if [ -w "${TLS_LOG_FILE}" ] || [ ! -e "${TLS_LOG_FILE}" ]; then
        printf '%s\n' "${line}" 2>/dev/null >> "${TLS_LOG_FILE}" || true
    fi
}

tls_json_escape() {
    local value="${1:-}"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//$'\n'/\\n}"
    value="${value//$'\r'/\\r}"
    value="${value//$'\t'/\\t}"
    printf '%s' "${value}"
}

# 用法: tls_alert_send <level> <title> <message>
# 返回：0=已发送；1=已启用但配置/发送失败；2=主动关闭，未发送（不算发送故障）。
tls_alert_send() {
    local level="${1:-error}" title="${2:-TLS alert}" message="${3:-}"
    local host payload content response_file curl_rc
    case "${TLS_ALERT_ENABLED}" in
        0)
            tls_log "ALERT-DISABLED level=${level} title=${title}"
            return 2
            ;;
        1) ;;
        *)
            tls_log "ALERT-CONFIG-INVALID reason=TLS_ALERT_ENABLED-must-be-0-or-1 title=${title}"
            return 1
            ;;
    esac
    if [ -z "${TLS_ALERT_WEBHOOK:-}" ]; then
        tls_log "ALERT-NOT-CONFIGURED level=${level} title=${title}"
        return 1
    fi
    if ! command -v curl >/dev/null 2>&1; then
        tls_log "ALERT-SEND-FAILED reason=curl-missing title=${title}"
        return 1
    fi
    host="$(hostname 2>/dev/null || printf 'unknown')"
    content="[${level}] ${title}\n主机: ${host}\n${message}"
    case "${TLS_ALERT_FORMAT}" in
        dingtalk)
            payload="{\"msgtype\":\"text\",\"text\":{\"content\":\"$(tls_json_escape "${content}")\"}}"
            ;;
        wecom)
            payload="{\"msgtype\":\"text\",\"text\":{\"content\":\"$(tls_json_escape "${content}")\"}}"
            ;;
        generic)
            payload="{\"level\":\"$(tls_json_escape "${level}")\",\"title\":\"$(tls_json_escape "${title}")\",\"message\":\"$(tls_json_escape "${message}")\",\"host\":\"$(tls_json_escape "${host}")\"}"
            ;;
        *)
            tls_log "ALERT-SEND-FAILED reason=bad-format format=${TLS_ALERT_FORMAT}"
            return 1
            ;;
    esac
    # 不记录 URL 和完整响应体，避免 Webhook token 或敏感信息进入日志。
    response_file="$(mktemp "${TMPDIR:-/tmp}/apms-tls-alert.XXXXXX" 2>/dev/null || true)"
    if [ -z "${response_file}" ]; then
        tls_log "ALERT-SEND-FAILED reason=tempfile-failed title=${title}"
        return 1
    fi
    if curl -fsS --max-time 10 -H 'Content-Type: application/json' \
        --data-binary "${payload}" "${TLS_ALERT_WEBHOOK}" >"${response_file}" 2>/dev/null; then
        curl_rc=0
    else
        curl_rc=${?}
    fi
    if [ "${curl_rc}" -eq 0 ] && { [ "${TLS_ALERT_FORMAT}" = "dingtalk" ] || [ "${TLS_ALERT_FORMAT}" = "wecom" ]; }; then
        # 机器人可能 HTTP 200 但返回 errcode!=0；不能把这种情况记为送达。
        if python3 - "${response_file}" <<'PY' >/dev/null 2>&1
import json,sys
with open(sys.argv[1], encoding='utf-8') as f:
    data=json.load(f)
raise SystemExit(0 if int(data.get('errcode', 0)) == 0 else 1)
PY
        then :; else
            curl_rc=1
        fi
    fi
    rm -f "${response_file}" 2>/dev/null || true
    if [ "${curl_rc}" -eq 0 ]; then
        tls_log "ALERT-SENT level=${level} title=${title}"
        return 0
    fi
    tls_log "ALERT-SEND-FAILED level=${level} title=${title} reason=transport-or-provider-rejected"
    return 1
}
