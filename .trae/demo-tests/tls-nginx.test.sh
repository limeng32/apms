#!/usr/bin/env bash
# 使用临时端口、自签证书和临时前缀验证 APMS Nginx ACME location 与原跳转。
# 有 nginx 时执行 5 项断言；无 nginx 时 SKIP，不读取/修改宿主 Nginx。
set -euo pipefail
REPO="$(cd "$(dirname "${0}")/../.." && pwd)"
if ! command -v nginx >/dev/null 2>&1; then
    echo 'SKIP nginx not installed'
    exit 0
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/apms-nginx-test.XXXXXX")"
NGINX_STARTED=0
cleanup() {
    if [ "${NGINX_STARTED}" -eq 1 ]; then nginx -p "${WORK}" -c "${WORK}/main.conf" -s stop >/dev/null 2>&1 || true; fi
    rm -rf "${WORK}"
}
trap cleanup EXIT
mkdir -p "${WORK}/ssl/aoti.apms.top" "${WORK}/ssl/www.apms.top" "${WORK}/logs" \
    "${WORK}/frontend/dist" "${WORK}/certbot/.well-known/acme-challenge"
for cert_name in aoti.apms.top www.apms.top; do
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "${WORK}/ssl/${cert_name}/privkey.pem" \
        -out "${WORK}/ssl/${cert_name}/fullchain.pem" -days 30 -subj "/CN=${cert_name}" >/dev/null 2>&1
done
printf 'probe-ok\n' > "${WORK}/certbot/.well-known/acme-challenge/probe"
printf '<html></html>' > "${WORK}/frontend/dist/index.html"
python3 - "${REPO}" "${WORK}" <<'PY'
import sys,pathlib
repo,d=pathlib.Path(sys.argv[1]),pathlib.Path(sys.argv[2])
s=(repo/'deploy/apms-nginx.conf').read_text()
s=s.replace('/etc/nginx/ssl',str(d/'ssl')).replace('/opt/apms/frontend/dist',str(d/'frontend/dist'))
s=s.replace('/var/www/certbot',str(d/'certbot')).replace('/var/log/nginx',str(d/'logs'))
s=s.replace('listen       80;','listen       18080;').replace('listen       [::]:80;','')
s=s.replace('listen       443 ssl;','listen       18443 ssl;').replace('listen       [::]:443 ssl;','')
(d/'main.conf').write_text(
    f'pid {d}/nginx.pid;\nevents {{ worker_connections 64; }}\nhttp {{\n'
    f' access_log off;\n error_log {d}/logs/error.log;\n'
    f' client_body_temp_path {d}/logs/client_body;\n proxy_temp_path {d}/logs/proxy;\n'
    f' fastcgi_temp_path {d}/logs/fastcgi;\n uwsgi_temp_path {d}/logs/uwsgi;\n'
    f' scgi_temp_path {d}/logs/scgi;\n{s}\n}}\n')
PY
if grep -Eq '^[[:space:]]*server_name[^;]*www\.aoti\.apms\.top' "${REPO}/deploy/apms-nginx.conf"; then
    echo 'FAIL www.aoti.apms.top must not be configured (no DNS/cert)' >&2
    exit 1
fi
echo 'PASS www.aoti.apms.top absent from Nginx server names'
nginx -t -p "${WORK}" -c "${WORK}/main.conf" >/dev/null 2>&1
echo 'PASS nginx -t with full APMS config and test certificates'
nginx -p "${WORK}" -c "${WORK}/main.conf"
NGINX_STARTED=1
sleep 0.5

code="$(curl -sS -o "${WORK}/acme.out" -w '%{http_code}' -H 'Host: aoti.apms.top' \
    http://127.0.0.1:18080/.well-known/acme-challenge/probe)"
[ "${code}" = 200 ] && [ "$(cat "${WORK}/acme.out")" = 'probe-ok' ] && echo 'PASS aoti ACME token returns 200'

loc="$(curl -sS -o /dev/null -D - -H 'Host: aoti.apms.top' http://127.0.0.1:18080/athlete \
    | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}')"
[ "${loc}" = 'https://aoti.apms.top/athlete' ] && echo 'PASS aoti other path keeps canonical 301'

code="$(curl -sS -o /dev/null -w '%{http_code}' -H 'Host: www.apms.top' \
    http://127.0.0.1:18080/.well-known/acme-challenge/probe)"
[ "${code}" = 200 ] && echo 'PASS www.apms.top ACME token returns 200'

loc="$(curl -sS -o /dev/null -D - -H 'Host: apms.top' http://127.0.0.1:18080/report \
    | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}')"
[ "${loc}" = 'https://apms.top/report' ] && echo 'PASS apex redirect preserves request host'

code="$(curl -sS -o /dev/null -w '%{http_code}' -H 'Host: aoti.apms.top' \
    http://127.0.0.1:18080/.well-known/acme-challenge/missing)"
[ "${code}" = 404 ] && echo 'PASS missing ACME token returns 404'
