#!/usr/bin/env bash
# APMS TLS 运维脚本本地回归：临时 CA、临时 TLS 服务和本地 Webhook，不访问生产。
# 运行：bash .trae/demo-tests/tls-scripts.test.sh
set -euo pipefail
REPO="$(cd "$(dirname "${0}")/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/apms-tls-test.XXXXXX")"
if [ "${KEEP_WORK:-0}" != "1" ]; then trap 'rm -rf "${WORK}"' EXIT; else echo "WORK=${WORK}"; fi
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "${1}"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "${1}"; }
assert_eq() { if [ "${1}" = "${2}" ]; then ok "${3}"; else bad "${3} (actual=${1} expected=${2})"; fi; }
assert_contains() { if grep -q "${2}" "${1}"; then ok "${3}"; else bad "${3} (missing ${2} in ${1})"; fi; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "${WORK}/ca.key" -out "${WORK}/ca.crt" \
  -days 3650 -subj '/CN=APMS Test CA' >/dev/null 2>&1
make_cert() {
  local name="${1}" days="${2}" cn="${3}"
  openssl req -newkey rsa:2048 -nodes -keyout "${WORK}/${name}.key" -out "${WORK}/${name}.csr" \
    -subj "/CN=${cn}" >/dev/null 2>&1
  printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\n' "${cn}" > "${WORK}/${name}.ext"
  openssl x509 -req -in "${WORK}/${name}.csr" -CA "${WORK}/ca.crt" -CAkey "${WORK}/ca.key" \
    -CAcreateserial -out "${WORK}/${name}.crt" -days "${days}" -extfile "${WORK}/${name}.ext" >/dev/null 2>&1
}

# ---------- deploy-hook ----------
HOOK_ROOT="${WORK}/hook"
mkdir -p "${HOOK_ROOT}/source/example.com" "${HOOK_ROOT}/ssl/example.com" "${HOOK_ROOT}/state" "${HOOK_ROOT}/bin"
make_cert old 300 example.com
make_cert new 90 example.com
cp "${WORK}/old.crt" "${HOOK_ROOT}/ssl/example.com/fullchain.pem"
cp "${WORK}/old.key" "${HOOK_ROOT}/ssl/example.com/privkey.pem"
cp "${WORK}/old.crt" "${HOOK_ROOT}/source/example.com/fullchain.pem"
cp "${WORK}/old.key" "${HOOK_ROOT}/source/example.com/privkey.pem"
printf '#!/usr/bin/env bash\nexit 0\n' > "${HOOK_ROOT}/bin/nginx-ok"
printf '#!/usr/bin/env bash\nexit 0\n' > "${HOOK_ROOT}/bin/reload-ok"
chmod +x "${HOOK_ROOT}/bin/"*
printf '#!/usr/bin/env bash\nmarker="%s/nginx-fail-count"\nn=0; [ -f "${marker}" ] && n=$(cat "${marker}"); n=$((n+1)); echo "${n}" > "${marker}"; [ "${n}" -eq 1 ] && exit 1; exit 0\n' "${HOOK_ROOT}" > "${HOOK_ROOT}/bin/nginx-fail"
chmod +x "${HOOK_ROOT}/bin/nginx-fail"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$(date +%%s)" >> "%s/reload-count"\n' "${HOOK_ROOT}" > "${HOOK_ROOT}/bin/reload-count"
chmod +x "${HOOK_ROOT}/bin/reload-count"

ALERT_CONF="${WORK}/alert.conf"
cat > "${ALERT_CONF}" <<EOF
TLS_ALERT_FORMAT="generic"
TLS_ALERT_WEBHOOK=""
TLS_LOG_FILE="${WORK}/alerts.log"
EOF

run_hook() {
  local lineage="${1}" test_cmd="${2}" reload_cmd="${3}"
  RENEWED_LINEAGE="${lineage}" \
  TLS_ALERT_CONFIG="${ALERT_CONF}" \
  TLS_DEPLOY_LOG="${WORK}/deploy.log" \
  SSL_TARGET_ROOT="${HOOK_ROOT}/ssl" \
  DEPLOY_STATE_ROOT="${HOOK_ROOT}/state" \
  NGINX_TEST_CMD="${test_cmd}" \
  NGINX_RELOAD_CMD="${reload_cmd}" \
  bash "${REPO}/deploy/certbot-deploy-hook.sh"
}

if run_hook "${HOOK_ROOT}/source/example.com" "${HOOK_ROOT}/bin/nginx-ok" "${HOOK_ROOT}/bin/reload-ok" > "${WORK}/hook-ok.out" 2>&1; then
  ok "hook: valid old cert deployment succeeds"
else bad "hook: valid old cert deployment unexpectedly failed"; cat "${WORK}/hook-ok.out"; fi

cp "${WORK}/new.crt" "${HOOK_ROOT}/source/example.com/fullchain.pem"
cp "${WORK}/new.key" "${HOOK_ROOT}/source/example.com/privkey.pem"
if run_hook "${HOOK_ROOT}/source/example.com" "${HOOK_ROOT}/bin/nginx-ok" "${HOOK_ROOT}/bin/reload-count" > "${WORK}/hook-new.out" 2>&1; then
  ok "hook: renewed cert deployment succeeds"
else bad "hook: renewed cert deployment failed"; cat "${WORK}/hook-new.out"; fi
cmp -s "${WORK}/new.crt" "${HOOK_ROOT}/ssl/example.com/fullchain.pem" && ok "hook: new fullchain installed" || bad "hook: fullchain mismatch"
cmp -s "${WORK}/new.key" "${HOOK_ROOT}/ssl/example.com/privkey.pem" && ok "hook: new key installed" || bad "hook: key mismatch"
assert_eq "$(wc -l < "${HOOK_ROOT}/reload-count" | tr -d ' ')" "1" "hook: reload called once"

make_cert other 90 example.com
cp "${WORK}/other.crt" "${HOOK_ROOT}/source/example.com/fullchain.pem"
before_cert="$(shasum -a 256 "${HOOK_ROOT}/ssl/example.com/fullchain.pem" | awk '{print $1}')"
if run_hook "${HOOK_ROOT}/source/example.com" "${HOOK_ROOT}/bin/nginx-ok" "${HOOK_ROOT}/bin/reload-ok" > "${WORK}/hook-mismatch.out" 2>&1; then
  bad "hook: mismatch should fail"
else ok "hook: mismatch rejected nonzero"; fi
after_cert="$(shasum -a 256 "${HOOK_ROOT}/ssl/example.com/fullchain.pem" | awk '{print $1}')"
assert_eq "${after_cert}" "${before_cert}" "hook: mismatch leaves production cert untouched"
assert_contains "${WORK}/hook-mismatch.out" "certificate-key-mismatch" "hook: mismatch reason logged"

cp "${WORK}/new.crt" "${HOOK_ROOT}/source/example.com/fullchain.pem"
cp "${WORK}/new.key" "${HOOK_ROOT}/source/example.com/privkey.pem"
run_hook "${HOOK_ROOT}/source/example.com" "${HOOK_ROOT}/bin/nginx-ok" "${HOOK_ROOT}/bin/reload-ok" >/dev/null 2>&1
make_cert newer 90 example.com
cp "${WORK}/newer.crt" "${HOOK_ROOT}/source/example.com/fullchain.pem"
cp "${WORK}/newer.key" "${HOOK_ROOT}/source/example.com/privkey.pem"
if run_hook "${HOOK_ROOT}/source/example.com" "${HOOK_ROOT}/bin/nginx-fail" "${HOOK_ROOT}/bin/reload-ok" > "${WORK}/hook-rollback.out" 2>&1; then
  bad "hook: nginx failure should fail"
else ok "hook: nginx failure returns nonzero"; fi
assert_contains "${WORK}/hook-rollback.out" "DEPLOY-ROLLBACK-OK" "hook: rollback succeeded"
cmp -s "${WORK}/new.crt" "${HOOK_ROOT}/ssl/example.com/fullchain.pem" && ok "hook: previous fullchain restored" || bad "hook: previous fullchain not restored"
cmp -s "${WORK}/new.key" "${HOOK_ROOT}/ssl/example.com/privkey.pem" && ok "hook: previous key restored" || bad "hook: previous key not restored"

# ---------- expiry checker via local TLS server ----------
cat > "${WORK}/tls_server.py" <<'PY'
import ssl,sys,socket
cert,key,port=sys.argv[1],sys.argv[2],int(sys.argv[3])
ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(cert,key)
s=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
s.bind(('127.0.0.1',port));s.listen(20)
while True:
    try:
        c,a=s.accept()
        try:
            t=ctx.wrap_socket(c,server_side=True)
            t.recv(4096);t.close()
        except Exception:
            c.close()
    except Exception:
        pass
PY
start_tls_server() {
  local cert="${1}" key="${2}" port="${3}" attempt
  python3 "${WORK}/tls_server.py" "${cert}" "${key}" "${port}" >"${WORK}/tls-server.log" 2>&1 &
  SERVER_PID=$!
  for attempt in {1..30}; do
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then cat "${WORK}/tls-server.log" >&2; return 1; fi
    if openssl s_client -connect "127.0.0.1:${port}" -servername example.com </dev/null >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.1
  done
  printf 'TLS server did not become ready on port %s\n' "${port}" >&2
  cat "${WORK}/tls-server.log" >&2
  return 1
}
stop_tls_server() { kill "${1}" 2>/dev/null || true; wait "${1}" 2>/dev/null || true; }

CHECK_ROOT="${WORK}/check"
mkdir -p "${CHECK_ROOT}/state" "${CHECK_ROOT}/live/example.com"
WEBHOOK_LOG="${WORK}/webhooks.jsonl"
cat > "${WORK}/webhook.conf" <<EOF
TLS_ALERT_ENABLED="1"
TLS_ALERT_FORMAT="generic"
TLS_ALERT_WEBHOOK="http://127.0.0.1:18999/hook"
TLS_LOG_FILE="${WORK}/alerts.log"
EOF
cat > "${WORK}/webhook-disabled.conf" <<EOF
TLS_ALERT_ENABLED="0"
TLS_ALERT_FORMAT="generic"
TLS_ALERT_WEBHOOK="http://127.0.0.1:18999/hook"
TLS_LOG_FILE="${WORK}/alerts-disabled.log"
EOF
python3 - <<PY >"${WORK}/http.log" 2>&1 &
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        n=int(self.headers.get('Content-Length','0'))
        body=self.rfile.read(n)
        with open('${WEBHOOK_LOG}','ab') as f: f.write(body+b'\n')
        self.send_response(204); self.end_headers()
    def log_message(self,*a): pass
HTTPServer(('127.0.0.1',18999),H).serve_forever()
PY
HTTP_PID=$!
trap 'kill "${HTTP_PID}" 2>/dev/null || true; if [ "${KEEP_WORK:-0}" != "1" ]; then rm -rf "${WORK}"; fi' EXIT
sleep 0.5

run_check() {
  local port="${1}" verify="${2}" compare="${3}" alert_config="${4:-${WORK}/webhook.conf}"
  TLS_ALERT_CONFIG="${alert_config}" \
  TLS_CHECK_CONFIG="/dev/null" \
  TLS_CHECK_STATE_ROOT="${CHECK_ROOT}/state" \
  TLS_CHECK_LOG="${CHECK_ROOT}/check.log" \
  TLS_LETSENCRYPT_ROOT="${CHECK_ROOT}/live" \
  TLS_COMPARE_LIVE="${compare}" \
  TLS_VERIFY_CHAIN="${verify}" \
  TLS_CONNECT_TIMEOUT=3 \
  TLS_RENEWED_GRACE_SECONDS=0 \
  TLS_CHECK_TARGETS="127.0.0.1|${port}|example.com|example.com" \
  bash "${REPO}/deploy/check-tls-expiry.sh"
}

PORT=19443
start_tls_server "${WORK}/new.crt" "${WORK}/new.key" "${PORT}"; PID="${SERVER_PID}"
if run_check "${PORT}" 0 0 > "${CHECK_ROOT}/pass.out" 2>&1; then ok "check: valid 90d cert passes"; else bad "check: valid cert failed"; cat "${CHECK_ROOT}/pass.out"; fi
stop_tls_server "${PID}"

make_cert days13 13 example.com
start_tls_server "${WORK}/days13.crt" "${WORK}/days13.key" "${PORT}"; PID="${SERVER_PID}"
if run_check "${PORT}" 0 0 > "${CHECK_ROOT}/warn.out" 2>&1; then bad "check: 13d should be issue"; else assert_eq "${?}" "1" "check: 13d exits 1"; fi
assert_contains "${CHECK_ROOT}/warn.out" "certificate-expiring-soon" "check: 13d warning reason"
sleep 0.3
[ -s "${WEBHOOK_LOG}" ] && ok "check: warning webhook delivered" || bad "check: warning webhook missing"
before_lines="$(wc -l < "${WEBHOOK_LOG}" | tr -d ' ')"
run_check "${PORT}" 0 0 >/dev/null 2>&1 || true
after_lines="$(wc -l < "${WEBHOOK_LOG}" | tr -d ' ')"
assert_eq "${after_lines}" "${before_lines}" "check: repeated warning deduplicated"
stop_tls_server "${PID}"

make_cert days2 2 example.com
start_tls_server "${WORK}/days2.crt" "${WORK}/days2.key" "${PORT}"; PID="${SERVER_PID}"
run_check "${PORT}" 0 0 > "${CHECK_ROOT}/critical.out" 2>&1 || true
assert_contains "${CHECK_ROOT}/critical.out" "level=critical reason=certificate-expiring-soon" "check: 2d critical"
stop_tls_server "${PID}"

cp "${WORK}/new.crt" "${CHECK_ROOT}/live/example.com/fullchain.pem"
touch -t 200001010000 "${CHECK_ROOT}/live/example.com/fullchain.pem"
start_tls_server "${WORK}/old.crt" "${WORK}/old.key" "${PORT}"; PID="${SERVER_PID}"
run_check "${PORT}" 0 1 > "${CHECK_ROOT}/undeployed.out" 2>&1 || true
assert_contains "${CHECK_ROOT}/undeployed.out" "renewed-cert-not-deployed" "check: renewed-but-undeployed detected"
stop_tls_server "${PID}"

make_cert days15 15 example.com
start_tls_server "${WORK}/days15.crt" "${WORK}/days15.key" "${PORT}"; PID="${SERVER_PID}"
if run_check "${PORT}" 0 0 > "${CHECK_ROOT}/safe15.out" 2>&1; then ok "check: 15d passes threshold"; else bad "check: 15d should pass"; cat "${CHECK_ROOT}/safe15.out"; fi
stop_tls_server "${PID}"

make_cert expired 0 example.com
# LibreSSL/OpenSSL 允许 notBefore=notAfter=当前秒；等待超过 1 秒，确保巡检时严格处于过期状态。
sleep 1.1
start_tls_server "${WORK}/expired.crt" "${WORK}/expired.key" "${PORT}"; PID="${SERVER_PID}"
run_check "${PORT}" 0 0 > "${CHECK_ROOT}/expired.out" 2>&1 || true
assert_contains "${CHECK_ROOT}/expired.out" "reason=certificate-expired" "check: expired cert detected"
stop_tls_server "${PID}"

: > "${WEBHOOK_LOG}"
cp "${WORK}/new.crt" "${CHECK_ROOT}/live/example.com/fullchain.pem"
start_tls_server "${WORK}/new.crt" "${WORK}/new.key" "${PORT}"; PID="${SERVER_PID}"
if run_check "${PORT}" 0 1 > "${CHECK_ROOT}/recover.out" 2>&1; then ok "check: recovered state passes"; else bad "check: recovery failed"; cat "${CHECK_ROOT}/recover.out"; fi
sleep 0.3
assert_contains "${WEBHOOK_LOG}" "已恢复" "check: recovery webhook delivered"
stop_tls_server "${PID}"

# 显式关闭外发：异常仍返回 1，仅本地记录，不调用 Webhook、不写已通知状态。
: > "${WEBHOOK_LOG}"
start_tls_server "${WORK}/days13.crt" "${WORK}/days13.key" "${PORT}"; PID="${SERVER_PID}"
if run_check "${PORT}" 0 0 "${WORK}/webhook-disabled.conf" > "${CHECK_ROOT}/disabled.out" 2>&1; then
  bad "check: alert-disabled certificate issue should exit 1"
else
  assert_eq "${?}" "1" "check: alert-disabled preserves issue exit code"
fi
assert_contains "${CHECK_ROOT}/disabled.out" "ALERT-DISABLED" "check: alert-disabled writes local log"
assert_eq "$(wc -l < "${WEBHOOK_LOG}" | tr -d ' ')" "0" "check: alert-disabled sends no webhook"
if compgen -G "${CHECK_ROOT}/state/example.com.*.state" >/dev/null; then
  bad "check: alert-disabled does not persist notified state"
else
  ok "check: alert-disabled leaves no notified state"
fi
stop_tls_server "${PID}"

cat > "${WORK}/webhook-legacy.conf" <<EOF
TLS_ALERT_FORMAT="generic"
TLS_ALERT_WEBHOOK="http://127.0.0.1:18999/hook"
TLS_LOG_FILE="${WORK}/alerts-legacy.log"
EOF
if TLS_ALERT_CONFIG="${WORK}/webhook-legacy.conf" bash -c '. "${1}"; tls_alert_send error legacy-default-test' _ "${REPO}/deploy/tls-alert.sh" > "${WORK}/legacy.out" 2>&1; then
  bad "alert: legacy config without switch should not send"
else
  assert_eq "${?}" "2" "alert: missing TLS_ALERT_ENABLED defaults to disabled"
fi

kill "${HTTP_PID}" 2>/dev/null || true
wait "${HTTP_PID}" 2>/dev/null || true
printf '\nTLS tests: %s passed, %s failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
