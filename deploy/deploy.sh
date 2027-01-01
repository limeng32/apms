#!/usr/bin/env bash
# ============================================================
# APMS 生产环境部署脚本（远程执行）
# ------------------------------------------------------------
# 用法：
#   bash deploy.sh                 # 完整部署（默认）
#   bash deploy.sh start|startup   # 只启动
#   bash deploy.sh stop|shutdown   # 只停止
#   bash deploy.sh restart         # 重启
#   bash deploy.sh backup          # 每日定时备份（DB+附件+登录页JSON；滚动保留30天；供 crontab 调用，不停服）
#   bash deploy.sh deploy --skip-patch --version X.Y.Z
#   bash deploy.sh deploy --edition ai          # 指定产品线（通常由 build.sh 透传）
#
# 产品线 EDITION 取值优先级：命令行 --edition > /etc/apms/env.conf 的 EDITION > 缺省 standard。
# 确定的 EDITION 会幂等回写到 /etc/apms/env.conf 并注入 start-backend.sh（--app.edition），
# systemctl restart/宕机自启不漂移；部署失败回滚时恢复为部署前持久值。
#
# 运行目录: /opt/apms/
#   ├── APPID              (PID 文件)
#   ├── backend/apms.jar   (后端)
#   ├── backend/uploadPath (Druid 上传路径)
#   ├── config/application.yml  (运行时配置，自动生成)
#   ├── logs/stdout.log    (启动日志)
#   ├── env.conf          (可覆盖 DB/Redis/端口)
# ============================================================
set -euo pipefail

# ===== 颜色与日志 =====
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${GREEN}[INFO]${NC} $(date '+%H:%M:%S') ${*}"; }
info() { echo -e "${BLUE}[....]${NC} ${*}"; }
warn() { echo -e "${YELLOW}[WARN]${NC} ${*}"; }
err()  { echo -e "${RED}[ERR ]${NC} ${*}"; exit 1; }

# ===== 参数解析（第一个参数可能是子命令，也可能直接是 flag）=====
KNOWN_CMD="^(start|startup|stop|shutdown|restart|deploy|backup)$"
if [ -n "${1:-}" ] && [[ "${1}" =~ ${KNOWN_CMD} ]]; then
    CMD="${1}"; shift
else
    CMD="deploy"   # 默认完整部署，第一个参数保留给 flag 循环
fi
SKIP_PATCH=0
SKIP_CACHE=0
TARGET_VERSION=""
CLI_EDITION=""    # 命令行 --edition（解析早于 env.conf source；最终值在 source 后裁定）
CLI_TLS_SOURCE="" # 命令行 --tls-source（build.sh 显式覆盖，避免 sudo 不透传环境变量）
while [[ ${#} -gt 0 ]]; do
    case "${1}" in
        --skip-patch) SKIP_PATCH=1; shift ;;
        --skip-cache) SKIP_CACHE=1; shift ;;
        --version) TARGET_VERSION="${2}"; shift 2 ;;
        --edition) CLI_EDITION="${2}"; shift 2 ;;
        --tls-source) CLI_TLS_SOURCE="${2}"; shift 2 ;;
        --help|-h)   sed -n '2,35p' "${0}"; exit 0 ;;
        *)           err "未知参数: ${1}" ;;
    esac
done

# ===== 配置（唯一配置源 /etc/apms/env.conf，chmod 600；人工维护 DB/Redis/SMS）=====
ETC_ENV_CONF="/etc/apms/env.conf"
if [ -f "${ETC_ENV_CONF}" ]; then
    set -a; source "${ETC_ENV_CONF}"; set +a
else
    err "生产部署要求 ${ETC_ENV_CONF} 存在且 chmod 600，当前缺失 → 拒绝部署"
fi

# 这些变量允许 fallback（非敏感）
PROFILE="${PROFILE:-prod}"
APP_PORT="${APP_PORT:-10080}"
MGMT_PORT="${MGMT_PORT:-10081}"
DB_HOST="${DB_HOST:-localhost}"
DB_PORT="${DB_PORT:-3306}"
REDIS_HOST="${REDIS_HOST:-localhost}"
REDIS_PORT="${REDIS_PORT:-6379}"
REDIS_DB="${REDIS_DB:-0}"
BINDIR="${BINDIR:-/opt/apms}"
# 外网验证/结尾汇总用的公网入口；env.conf 可覆盖。必须给默认值，否则 set -u 下第 574 行会 unbound
PUBLIC_HOST="${PUBLIC_HOST:-39.97.246.69}"
# 证书来源：命令行 > env.conf > manual；letsencrypt 时禁止发版覆盖 Certbot 证书。
TLS_SOURCE="${CLI_TLS_SOURCE:-${TLS_SOURCE:-manual}}"
case "${TLS_SOURCE}" in
    manual|letsencrypt) ;;
    *) err "env.conf 非法 TLS_SOURCE=${TLS_SOURCE}（只允许 manual|letsencrypt）" ;;
esac

# 这些变量必须在 env.conf 里显式配置，缺失 → hard fail
[ -n "${DB_NAME}" ] || err "env.conf 缺失 DB_NAME，拒绝部署（禁止 fallback）"
[ -n "${DB_USER}" ] || err "env.conf 缺失 DB_USER，拒绝部署（禁止 fallback）"
[ -n "${DB_PASS}" ] || err "env.conf 缺失 DB_PASS，拒绝部署（禁止 fallback）"
# REDIS_PASS 可以留空（表示无密码），但变量必须显式声明
[ -n "${REDIS_PASS+x}" ] || err "env.conf 缺失 REDIS_PASS（可空但必须声明），拒绝部署"

# 阿里云短信：AK/SK 可空（留空=不启用短信登录，功能开关还受 sys_config 控制），但四个变量必须显式声明
[ -n "${SMS_ACCESS_KEY_ID+x}" ]     || err "env.conf 缺失 SMS_ACCESS_KEY_ID（可空但必须声明），拒绝部署"
[ -n "${SMS_ACCESS_KEY_SECRET+x}" ] || err "env.conf 缺失 SMS_ACCESS_KEY_SECRET（可空但必须声明），拒绝部署"
[ -n "${SMS_SIGN_NAME+x}" ]         || err "env.conf 缺失 SMS_SIGN_NAME（可空但必须声明），拒绝部署"
[ -n "${SMS_TEMPLATE_CODE+x}" ]     || err "env.conf 缺失 SMS_TEMPLATE_CODE（可空但必须声明），拒绝部署"
SMS_SIGN_NAME="${SMS_SIGN_NAME:-北京康耐特体育}"
SMS_TEMPLATE_CODE="${SMS_TEMPLATE_CODE:-SMS_512565975}"

# ===== 产品线裁定：命令行 > /etc/apms/env.conf > 缺省 standard =====
# CONF_EDITION 为 env.conf 持久值（回滚恢复依据）；EDITION 为本次部署最终线别
CONF_EDITION="${EDITION:-standard}"
EDITION="${CLI_EDITION:-${CONF_EDITION}}"
case "${EDITION}" in
    standard|ai) ;;
    *) err "非法 --edition: ${EDITION}（只允许 standard|ai）" ;;
esac

PIDFILE="${BINDIR}/APPID"
UPLOAD="${BINDIR}/upload"
BACKUP="${BINDIR}/backup"
LOGDIR="${BINDIR}/logs"
JARDIR="${BINDIR}/backend"
JAR="${JARDIR}/apms.jar"
FRONTIR="${BINDIR}/frontend"
CONFIGDIR="${BINDIR}/config"
PATCHES_UPLOAD="${UPLOAD}/patches"
PATCHES_LOCAL="${BINDIR}/patches"

# ⚠️ 关键：密码里可能有 !#$ 等特殊字符，必须用函数形式避免 bash 解释
# ${1+"${@}"} 兼容 macOS 自带 bash 3.2：set -u 下无参调用时裸 "${@}" 会报 unbound variable
mysql_cli() { mysql -h"${DB_HOST}" -P"${DB_PORT}" -u"${DB_USER}" --password="${DB_PASS}" "${DB_NAME}" ${1+"${@}"}; }
# mysqldump 必须指定 --databases "${DB_NAME}"，否则会尝试 dump 所有 DB（包括 mysql 系统库），可能权限不够失败
mysql_dump() { mysqldump -h"${DB_HOST}" -P"${DB_PORT}" -u"${DB_USER}" --password="${DB_PASS}" --single-transaction --no-tablespaces --triggers --databases "${DB_NAME}" ${1+"${@}"}; }

# ===== 登录页设计器配置（apms_login_config）JSON 专项备份/恢复 =====
# 全库 dump 之外，把两套设计器配置单独导出为「可直接在设计器导入 JSON」的文件；
# 部署 SQL 补丁后校验行状态，缺失/JSON 非法时从最近备份自动导回（完好则零覆盖）。
# 三元组：config_key|config_name|备份文件名
LC_PAIRS="default|默认配置|portal
showcase|展示站配置|showcase"

# 用法: login_config_backup <本次备份目录>
login_config_backup() {
    local bkdir="${1}" triple key slug file rows
    [ -d "${bkdir}" ] || return 0
    while IFS='|' read -r key _name slug; do
        [ -z "${key}" ] && continue
        file="${bkdir}/login-config-${slug}.json"
        rows="$(mysql_cli --raw -N -e "SELECT config_json FROM apms_login_config WHERE config_key='${key}' AND config_json IS NOT NULL AND config_json <> '';" 2>/dev/null || true)"
        if [ -n "${rows}" ]; then
            printf '%s' "${rows}" > "${file}"
            log "  登录页配置（${key}）已备份 → ${file} ($(wc -c < "${file}" | tr -d ' ') bytes)"
        fi
    done <<EOF
${LC_PAIRS}
EOF
}

# 用法: login_config_restore <本次备份目录>
# 仅在配置行缺失或 JSON 非法时恢复；优先本次备份，其次历史备份目录中最新一份
login_config_restore() {
    local bkdir="${1}" triple key cname slug tbl_exists state file hex
    tbl_exists="$(mysql_cli -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${DB_NAME}' AND table_name='apms_login_config';" 2>/dev/null || echo "0")"
    if [ "${tbl_exists}" != "1" ]; then
        warn "  apms_login_config 表不存在，跳过登录页配置恢复（应用补丁后将自动建表）"
        return 0
    fi
    while IFS='|' read -r key cname slug; do
        [ -z "${key}" ] && continue
        state="$(mysql_cli -N -e "SELECT CASE WHEN COUNT(*)=0 THEN 'missing' WHEN JSON_VALID(config_json) THEN 'ok' ELSE 'invalid' END FROM apms_login_config WHERE config_key='${key}';" 2>/dev/null || echo "dberr")"
        case "${state}" in
            ok)
                log "  登录页配置（${key}）完好，无需恢复"
                ;;
            missing|invalid)
                file=""
                if [ -s "${bkdir}/login-config-${slug}.json" ]; then
                    file="${bkdir}/login-config-${slug}.json"
                else
                    file="$(ls -t "${BACKUP}"/*/login-config-"${slug}".json 2>/dev/null | head -1)"
                fi
                if [ -z "${file}" ] || [ ! -s "${file}" ]; then
                    warn "  登录页配置（${key}）状态为 ${state}，但无历史备份可恢复（首次部署属正常，前端使用内置默认）"
                    continue
                fi
                # hex 导回彻底避开 JSON 中引号/中文/反斜杠的 shell 转义问题（xxd 缺失时 od 兜底）
                hex="$(xxd -p "${file}" 2>/dev/null | tr -d '\n' || od -An -v -tx1 "${file}" | tr -d ' \n')"
                [ -n "${hex}" ] || { warn "  无法编码备份文件 ${file}，跳过"; continue; }
                mysql_cli <<EOSQL
SET @j := CONVERT(UNHEX('${hex}') USING utf8mb4);
INSERT INTO apms_login_config (config_key, config_name, config_json, schema_ver, status, create_by, create_time)
VALUES ('${key}', '${cname}', @j, 1, '0', 'deploy-restore', NOW())
ON DUPLICATE KEY UPDATE config_json=VALUES(config_json), schema_ver=1, status='0', update_by='deploy-restore', update_time=NOW();
EOSQL
                log "  ✅ 登录页配置（${key}）已从 ${file} 恢复"
                ;;
            *)
                warn "  登录页配置（${key}）状态校验异常（${state}），跳过自动恢复"
                ;;
        esac
    done <<EOF
${LC_PAIRS}
EOF
}

# ===== flush_redis_keep: 选择性清 Redis（发版不再踢用户）=====
# 删除目标 DB 内全部 key，但保留指定前缀的 key（RuoYi 登录态前缀 login_tokens:）。
# 依赖调用点已装配的全局 REDIS_ARGS / REDIS_DB。SCAN 快照落临时文件后分批 DEL（每批
# 500；--scan 按行输出，DEL 入参用 printf 转 NUL + xargs -0 兼容含空格的 key；
# RuoYi key 仅含冒号/字母数字/中文，不含换行），避免 KEYS/FLUSHDB 阻塞与误删。
# 输出 "<保留数> <删除数>"；SCAN 失败返回非 0，调用方按「未做任何变更」处理。
flush_redis_keep() {
    local prefix="${1}" key scan_file
    local kept=0 removed=0 i out
    local -a del_keys=()
    scan_file="$(mktemp -t apmsrediskey.XXXXXX)" || return 1
    if ! redis-cli ${REDIS_ARGS} -n "${REDIS_DB}" --scan > "${scan_file}" 2>/dev/null; then
        rm -f "${scan_file}"; return 1
    fi
    while IFS= read -r key; do
        [ -z "${key}" ] && continue
        case "${key}" in
            "${prefix}"*) kept=$((kept + 1)) ;;
            *)         del_keys+=("${key}") ;;
        esac
    done < "${scan_file}"
    rm -f "${scan_file}"
    for ((i = 0; i < ${#del_keys[@]}; i += 500)); do
        out=$(printf '%s\0' "${del_keys[@]:i:500}" \
            | xargs -0 redis-cli ${REDIS_ARGS} -n "${REDIS_DB}" DEL 2>/dev/null) || return 1
        removed=$((removed + ${out:-0}))
    done
    echo "${kept} ${removed}"
}

# ===== do_stop: systemd 停止 =====
do_stop() {
    log "停止后端 (systemd service: apms-backend)..."

    # 用 systemctl cat 判断单元是否被识别（无管道）。
    # 切勿用 `systemctl list-unit-files | grep -q`：set -o pipefail 下 grep -q 提前
    # 退出会让上游 systemctl 收到 SIGPIPE(141)，导致服务明明存在却被误判为不存在。
    if ! systemctl cat apms-backend.service >/dev/null 2>&1; then
        warn "systemd 未识别 apms-backend.service，回退按端口停止"
        # 兜底：按端口杀（macOS lsof / Linux ss）
        PIDS=""
        if command -v lsof >/dev/null 2>&1; then
            PIDS=$(lsof -tiTCP:"${APP_PORT}" -sTCP:LISTEN 2>/dev/null || true)
        fi
        if [ -z "${PIDS}" ] && command -v ss >/dev/null 2>&1; then
            PIDS=$(ss -tlnp 2>/dev/null | grep ":${APP_PORT} " | grep -oP 'pid=\K[0-9]+' | head -1 || true)
        fi
        if [ -n "${PIDS}" ]; then
            warn "  端口 ${APP_PORT} 仍被占用 (PID=${PIDS})，强制 kill..."
            kill -9 ${PIDS} 2>/dev/null || true
        fi
        rm -f "${PIDFILE}"
        return 0
    fi

    systemctl stop apms-backend 2>/dev/null
    # 等 15s 优雅退出
    for i in $(seq 1 15); do
        STATE=$(systemctl is-active apms-backend 2>/dev/null || echo "inactive")
        if [ "${STATE}" = "inactive" ] || [ "${STATE}" = "failed" ]; then
            rm -f "${PIDFILE}"
            log "  ✅ 已停止 (state=${STATE})"
            return 0
        fi
        sleep 1
    done
    # 兜底 kill
    PIDS=$(systemctl show apms-backend.service -p MainPID --value 2>/dev/null || echo "")
    if [ -n "${PIDS}" ] && [ "${PIDS}" != "0" ]; then
        warn "  超时，强制 kill ${PIDS}"
        kill -9 "${PIDS}" 2>/dev/null
        systemctl reset-failed apms-backend 2>/dev/null
    fi
    rm -f "${PIDFILE}"
    log "  ✅ 已停止"
}

# ===== 找 Java 17（优先显式路径，fallback 到 PATH）=====
find_java17() {
    local -a CANDIDATES=(
        /usr/lib/jvm/java-17-openjdk/bin/java
        /usr/lib/jvm/java-17/bin/java
        /usr/lib/jvm/jre-17-openjdk/bin/java
        /opt/java/bin/java
    )
    for c in "${CANDIDATES[@]}"; do
        if [ -x "${c}" ] && "${c}" -version 2>&1 | grep -qE '"17\.|"21\.'; then
            echo "${c}"; return 0
        fi
    done
    # fallback: PATH 里找版本 ≥17 的
    local path_java
    path_java=$(command -v java 2>/dev/null || echo "")
    if [ -n "${path_java}" ] && "${path_java}" -version 2>&1 | grep -qE '"(1[7-9]|2[0-9])\.'; then
        echo "${path_java}"; return 0
    fi
    return 1
}

# ===== rollback: 恢复上一版产物 + 重启 =====
# 由 Step 4 在替换产物前备份到 ${BKDIR}（定义在部署流程里）
ROLLBACK_DIR="${ROLLBACK_DIR:-}"   # 部署流程里 Step 2 会设置 BKDIR，这里用它
rollback() {
    local FAIL_REASON="${1}"
    echo ""
    warn "╔══════════════════════════════════════════════════════╗"
    warn "║  ❌ 部署失败: ${FAIL_REASON}"
    warn "║  🔄  自动回滚到上一版本..."
    warn "╚══════════════════════════════════════════════════════╝"
    echo ""

    # 1. 停服务
    do_stop || warn "do_stop 失败，继续回滚"

    # 2. 找备份目录（Step 2 写的）
    local LAST_BK
    LAST_BK=$(ls -dt "${BACKUP}"/*/ 2>/dev/null | head -1)
    if [ -z "${LAST_BK}" ] || [ ! -d "${LAST_BK}" ]; then
        err "❌ 无可用备份目录，无法自动回滚！手动处理：systemctl reset-failed apms-backend"
        return 1
    fi
    log "回滚源: ${LAST_BK}"

    # 3. 恢复 jar
    if [ -f "${LAST_BK}/apms.jar" ]; then
        cp -f "${LAST_BK}/apms.jar" "${JAR}"
        log "  ✅ 恢复 jar"
    else
        warn "  ⚠️  备份目录无 jar，跳过"
    fi

    # 4. 恢复 dist
    if [ -d "${LAST_BK}/dist_old" ]; then
        rm -rf "${FRONTIR}/dist"
        cp -a "${LAST_BK}/dist_old" "${FRONTIR}/dist"
        log "  ✅ 恢复 dist"
    else
        warn "  ⚠️  备份目录无 dist，跳过"
    fi

    # 4.5 恢复产品线持久值：保证回滚后 systemd 读到的 EDITION 与旧产物成对
    restore_edition_env_conf

    # 5. 重启
    log "  重启 systemd..."
    systemctl reset-failed apms-backend 2>/dev/null
    systemctl start apms-backend 2>/dev/null || err "回滚后 systemctl start 失败"

    # 6. 健康检查（给回滚版本一个机会）
    local RB_OK=0
    for i in $(seq 1 30); do
        if curl -s -o /dev/null -w "%{http_code}" "http://localhost:${MGMT_PORT}/health" --max-time 3 2>/dev/null | grep -q "200"; then
            RB_OK=1
            break
        fi
        sleep 2
    done

    echo ""
    if [ "${RB_OK}" -eq 1 ]; then
        warn "  ✅ 回滚完成，旧版本已就绪（${LAST_BK}）"
    else
        warn "  ❌ 回滚后旧版本也不健康！需要人工介入"
        warn "  日志: tail -f ${LOGDIR}/stdout.log"
        warn "  DB 备份还在: ${LAST_BK}/db.sql.gz"
    fi
    return 1   # 无论回滚成功与否，部署都是 fail
}

# ===== Edition 持久化与线别校验（systemd 重启不漂移；失败可回滚）=====
# 把给定线别幂等写入 /etc/apms/env.conf 的 EDITION= 行（其他行原样保留，chmod 600）
persist_edition_env_conf() {
    local target_edition="${1}"
    if grep -q '^EDITION=' "${ETC_ENV_CONF}"; then
        sed -i "s|^EDITION=.*|EDITION=${target_edition}|" "${ETC_ENV_CONF}"
    else
        echo "EDITION=${target_edition}" >> "${ETC_ENV_CONF}"
    fi
    chmod 600 "${ETC_ENV_CONF}"
}

# 回滚用：恢复为 env.conf 部署前持久值（CONF_EDITION，缺省 standard）
restore_edition_env_conf() {
    persist_edition_env_conf "${CONF_EDITION}"
    log "  运行线别已恢复为部署前持久值: EDITION=${CONF_EDITION}"
}

# 管理端口 /health 与目标线别双向校验：ai 必有 ai 组件且 edition=ai；standard 必无 ai 块
verify_edition_health() {
    local body
    body=$(curl -s --max-time 5 "http://localhost:${MGMT_PORT}/health" 2>/dev/null || echo "")
    [ -n "${body}" ] || return 1
    if [ "${EDITION}" = "ai" ]; then
        echo "${body}" | grep -Eq '"ai"[[:space:]]*:[[:space:]]*\{' || return 1
        echo "${body}" | grep -Eq '"edition"[[:space:]]*:[[:space:]]*"ai"' || return 1
    else
        echo "${body}" | grep -q '"ai"' && return 1
    fi
    return 0
}

# ===== do_start: systemd 启动 =====
do_start() {
    JAVA_BIN=$(find_java17) || err "找不到 Java 17，请安装 /usr/lib/jvm/java-17-openjdk"
    log "Java: ${JAVA_BIN} ($("${JAVA_BIN}" -version 2>&1 | head -1))"
    [ -f "${JAR}" ] || err "jar 不存在: ${JAR}"

    # 唯一配置源是 /etc/apms/env.conf（含人工维护的 DB/Redis/SMS）。
    # 不再向 ${BINDIR} 写 env.conf 副本：start-backend.sh 直接 source /etc 那份。
    # 这里只把探测到的 JAVA_BIN 与本次产品线 EDITION 幂等写回 /etc（其他行原样保留），
    # 并清理旧版本遗留在 ${BINDIR}/env.conf 的运行态副本（含密钥，收敛为单份）。
    if grep -q '^JAVA_BIN=' "${ETC_ENV_CONF}"; then
        sed -i "s|^JAVA_BIN=.*|JAVA_BIN=${JAVA_BIN}|" "${ETC_ENV_CONF}"
    else
        echo "JAVA_BIN=${JAVA_BIN}" >> "${ETC_ENV_CONF}"
    fi
    persist_edition_env_conf "${EDITION}"
    chmod 600 "${ETC_ENV_CONF}"
    log "${ETC_ENV_CONF} 已确保 JAVA_BIN / EDITION=${EDITION} (chmod 600)"
    if [ -f "${BINDIR}/env.conf" ]; then
        rm -f "${BINDIR}/env.conf"
        log "  已移除旧运行态副本 ${BINDIR}/env.conf（配置统一收敛到 /etc/apms/）"
    fi

    # 生成 start-backend.sh（systemd ExecStart 调这个）
    cat > "${BINDIR}/start-backend.sh" <<'STARTSH'
#!/usr/bin/env bash
set -e
BINDIR="$(cd "$(dirname "$0")" && pwd)"
# 唯一配置源：/etc/apms/env.conf（chmod 600，人工维护 DB/Redis/SMS；deploy.sh 幂等回写 JAVA_BIN）
ETC_ENV_CONF="/etc/apms/env.conf"
[ -f "$ETC_ENV_CONF" ] || { echo "❌ 缺失配置文件 $ETC_ENV_CONF" >&2; exit 1; }
# shellcheck disable=SC1091
set -a; source "$ETC_ENV_CONF"; set +a
# JAVA_BIN 通常由 deploy.sh 写入 /etc/apms/env.conf；缺失时按常见路径兜底探测 17+
if [ -z "${JAVA_BIN:-}" ]; then
  for c in /usr/lib/jvm/java-17-openjdk/bin/java /usr/lib/jvm/java-17/bin/java \
           /usr/lib/jvm/jre-17-openjdk/bin/java /opt/java/bin/java; do
    if [ -x "$c" ]; then JAVA_BIN="$c"; break; fi
  done
  [ -z "${JAVA_BIN:-}" ] && JAVA_BIN="$(command -v java 2>/dev/null || true)"
fi
[ -n "${JAVA_BIN:-}" ] && [ -x "$JAVA_BIN" ] || { echo "❌ 找不到 Java 17（请在 $ETC_ENV_CONF 配置 JAVA_BIN）" >&2; exit 1; }
JAR="$BINDIR/backend/apms.jar"
LOGDIR="$BINDIR/logs"
mkdir -p "$LOGDIR"
exec "$JAVA_BIN" \
  -Xms256m -Xmx512m \
  -DLOG_PATH="$LOGDIR" \
  -Druoyi.profile="$BINDIR/backend/uploadPath" \
  -jar "$JAR" \
  --spring.profiles.active=druid,"${PROFILE}" \
  --spring.config.additional-location=optional:file:"$BINDIR/config"/ \
  --app.edition="${EDITION:-standard}" \
  --server.port="${APP_PORT}" \
  --management.server.port="${MGMT_PORT}" \
  "--spring.datasource.druid.master.url=jdbc:mysql://${DB_HOST}:${DB_PORT}/${DB_NAME}?useUnicode=true&characterEncoding=utf8&zeroDateTimeBehavior=convertToNull&useSSL=true&serverTimezone=GMT%2B8" \
  --spring.datasource.druid.master.username="${DB_USER}" \
  "--spring.datasource.druid.master.password=${DB_PASS}" \
  --spring.data.redis.database="${REDIS_DB}" \
  --spring.data.redis.host="${REDIS_HOST}" \
  --spring.data.redis.port="${REDIS_PORT}" \
  "--spring.data.redis.password=${REDIS_PASS}" \
  >> "$LOGDIR/stdout.log" 2>&1
STARTSH
    chmod +x "${BINDIR}/start-backend.sh"
    log "start-backend.sh 已生成"

    # 同步 service 文件（唯一来源：build.sh 上传的 upload/apms-backend.service）
    local SERVICE_TARGET="/etc/systemd/system/apms-backend.service"
    if [ -f "${UPLOAD}/apms-backend.service" ]; then
        cp -f "${UPLOAD}/apms-backend.service" "${SERVICE_TARGET}"
    else
        err "❌ 缺少 apms-backend.service（${UPLOAD}/ 下未找到）"
    fi
    systemctl daemon-reload

    log "启动后端 (profile=${PROFILE}, port=${APP_PORT})..."
    echo ""
    echo "=========================================="
    echo "  APMS Start (systemd)"
    echo "  service:  apms-backend"
    echo "  profile:  ${PROFILE}"
    echo "  edition:  ${EDITION}（持久值 ${CONF_EDITION}）"
    echo "  port:     ${APP_PORT} (mgmt: ${MGMT_PORT})"
    echo "=========================================="

    systemctl reset-failed apms-backend 2>/dev/null
    systemctl start apms-backend || err "systemctl start 失败"

    # 健康检查（90s）
    HEALTHY=0
    for i in $(seq 1 45); do
        CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${MGMT_PORT}/health" 2>/dev/null || echo "000")
        if [ "${CODE}" = "200" ]; then
            log "  ✅ 就绪 (第 ${i} 次轮询, health=200)"
            HEALTHY=1
            break
        fi
        # systemd 层面检查服务是否还活着（替代旧的 kill -0 ${PID}）
        if ! systemctl is-active --quiet apms-backend 2>/dev/null; then
            echo ""
            warn "  ❌ systemd 服务已退出!"
            warn "  日志: journalctl -u apms-backend -n 50 --no-pager"
            rollback "systemd 服务异常退出"
            exit 1
        fi
        sleep 2
    done

    if [ "${HEALTHY}" -ne 1 ]; then
        echo ""
        warn "❌ 90s 内未就绪"
        warn "日志: tail -f ${LOGDIR}/stdout.log"
        echo ""
        rollback "健康检查超时 (MGMT_PORT=${MGMT_PORT})"
        exit 1
    fi

    # 业务端口门禁（30s）：management 独立端口（actuator 子上下文）可能早于业务
    # Tomcat 连接器就绪。只确认 10081 就放行，nginx 会立刻接到 connect refused（502），
    # 真实事故 2026-10-10：health 已 200、业务端口晚数秒，外网验证误判回滚。
    APP_PORT_READY=0
    for i in $(seq 1 15); do
        if (exec 3<>/dev/tcp/127.0.0.1/"${APP_PORT}") 2>/dev/null; then
            APP_PORT_READY=1
            exec 3>&- 3<&-
            log "  ✅ 业务端口 ${APP_PORT} 已接受连接 (第 ${i} 次轮询)"
            break
        fi
        sleep 2
    done
    if [ "${APP_PORT_READY}" -ne 1 ]; then
        warn "  ⚠️ 业务端口 ${APP_PORT} 30s 内未接受连接（mgmt 已就绪），继续由外网验证重试判定"
    fi

    # 运行线别校验：/health 的 ai 块必须与本次 EDITION 一致，不一致直接回滚（恢复 env.conf 持久值）
    if ! verify_edition_health; then
        rollback "运行线别与 EDITION=${EDITION} 不一致（/health 线别校验失败）"
        exit 1
    fi
    log "  ✅ 运行线别校验通过: ${EDITION}"
    echo ""
}

# ===== do_restart =====
do_restart() {
    do_stop
    sleep 1
    do_start
}

# ===== do_daily_backup: 每日定时备份（crontab 调用；不停服，业务可正常写入）=====
# 内容：DB 全量 dump（校验逻辑与部署 Step 2 一致）+ 附件 uploadPath 打包
#       + 登录页设计器 JSON 单导出；存 ${BACKUP}/daily/<时间戳>/（与发版备份隔离，
#       prune_old_backups 只扫一层 YYYYMMDD_HHMMSS 目录，不触碰 daily/）
# 保留：滚动 ${DAILY_BACKUP_KEEP_DAYS:-30} 天，按目录 mtime 清理
# cron 示例（用户自行安装到生产 crontab）：
#   30 3 * * * /bin/bash /opt/apms/deploy.sh backup >> /opt/apms/logs/backup.log 2>&1
do_daily_backup() {
    local keep_days="${DAILY_BACKUP_KEEP_DAYS:-30}"
    local daily_root="${BACKUP}/daily"
    local ts bkdir tmp ok try
    ts=$(date '+%Y%m%d_%H%M%S')
    bkdir="${daily_root}/${ts}"
    mkdir -p "${bkdir}"

    log "每日备份开始 → ${bkdir}"

    # --- DB dump：临时文件 + gzip 完整性 + 解压体积 ≥10KB 校验 + 原子改名，失败重试 3 次 ---
    tmp="${bkdir}/db.sql.gz.tmp"
    ok=0
    for try in 1 2 3; do
        : > "${tmp}"
        if mysql_dump 2>"${bkdir}/dump.err.log" | gzip > "${tmp}" \
           && gzip -t "${tmp}" \
           && [ "$(gzip -dc "${tmp}" 2>/dev/null | wc -c | tr -d ' ')" -ge 10240 ]; then
            ok=1; break
        fi
        if [ "${try}" -lt 3 ]; then
            warn "  第 ${try} 次备份失败，3s 后重试..."
            sleep 3
        fi
    done
    if [ "${ok}" -eq 1 ]; then
        mv "${tmp}" "${bkdir}/db.sql.gz"
        rm -f "${bkdir}/dump.err.log"
        log "  ✅ DB 备份完成 ($(du -h "${bkdir}/db.sql.gz" | cut -f1))"
    else
        grep -v -F 'Using a password on the command line interface can be insecure' "${bkdir}/dump.err.log" 2>/dev/null | tail -5 | sed 's/^/    mysqldump: /' || true
        rm -rf -- "${bkdir}"
        err "❌ 每日 DB 备份失败（3 次均失败），已清理 ${bkdir}（cron 日志可查原因）"
    fi

    # --- 登录页设计器配置 JSON 单导出（与发版备份同款；失败不影响 DB 备份成果）---
    login_config_backup "${bkdir}" || warn "  ⚠️ 登录页配置 JSON 备份失败（不影响 DB 备份）"

    # --- 附件 uploadPath 打包（目录存在才打包，保结构可整目录恢复）---
    if [ -d "${JARDIR}/uploadPath" ]; then
        if tar -czf "${bkdir}/uploadPath.tar.gz" -C "${JARDIR}" uploadPath; then
            log "  ✅ 附件备份完成 ($(du -h "${bkdir}/uploadPath.tar.gz" | cut -f1))"
        else
            warn "  ⚠️ 附件打包失败（DB 备份不受影响）"
            rm -f "${bkdir}/uploadPath.tar.gz"
        fi
    fi

    # --- 滚动清理：删除 mtime 超过保留期的 daily 备份目录 ---
    local old
    while IFS= read -r old; do
        [ -z "${old}" ] && continue
        rm -rf -- "${old}" 2>/dev/null \
            && log "  🧹 清理过期每日备份 ${old}" \
            || warn "  ⚠️ 无法删除过期每日备份 ${old}"
    done < <(find "${daily_root}" -mindepth 1 -maxdepth 1 -type d -mtime +"${keep_days}" 2>/dev/null || true)

    log "每日备份完成"
}

# ===== 子命令 dispatch =====
case "${CMD}" in
    start|startup)   do_start; exit 0 ;;
    stop|shutdown)   do_stop;  exit 0 ;;
    restart)         do_restart; exit 0 ;;
    backup)          do_daily_backup; exit 0 ;;
    deploy|"")       : ;;  # 走下面的完整部署流程
    *)               err "未知子命令: ${CMD} (可用: start|stop|restart|deploy|backup)" ;;
esac

# ===== 版本号推导 =====
if [ -z "${TARGET_VERSION}" ]; then
    # 从 jar 的 version.properties 读取
    if [ -f "${UPLOAD}/apms.jar" ]; then
        TARGET_VERSION=$(unzip -p "${UPLOAD}/apms.jar" BOOT-INF/classes/version.properties 2>/dev/null | grep '^app.version=' | cut -d= -f2 || echo "unknown")
    fi
fi
if [ -z "${TARGET_VERSION}" ]; then
    TARGET_VERSION="0.0.0-$(date '+%m%d%H%M%S')"
fi
log "目标版本: ${BLUE}${TARGET_VERSION}${NC}"

echo ""
info "=========================================="
info "  APMS Deploy → ${TARGET_VERSION}"
info "=========================================="
echo ""

# ===== Step 0: 前置检查 =====
log "Step 0: 前置检查..."
command -v mysql  >/dev/null 2>&1 || err "mysql 客户端未安装"
command -v mysqldump >/dev/null 2>&1 || err "mysqldump 未安装"
command -v curl   >/dev/null 2>&1 || warn "curl 未安装，健康检查可能跳过"
command -v redis-cli >/dev/null 2>&1 || warn "redis-cli 未安装，将跳过缓存清理"
[ -f "${UPLOAD}/apms.jar" ] || err "找不到 ${UPLOAD}/apms.jar"

mkdir -p "${JARDIR}" "${FRONTIR}" "${LOGDIR}" "${BACKUP}" "${PATCHES_LOCAL}"
# uploadPath 必须存在（Druid 上传路径）
mkdir -p "${JARDIR}/uploadPath"

# 读 Redis 里的已运行版本号（用于 Step 6 决定是否清缓存）
REDIS_ARGS="-h ${REDIS_HOST} -p ${REDIS_PORT}"
[ -n "${REDIS_PASS}" ] && REDIS_ARGS="${REDIS_ARGS} -a ${REDIS_PASS}"
REDIS_OLD_VERSION=""
if command -v redis-cli >/dev/null 2>&1; then
    REDIS_OLD_VERSION=$(redis-cli ${REDIS_ARGS} -n "${REDIS_DB}" GET "apms:version" 2>/dev/null || echo "")
fi

# ===== Step 0.5: 停服前预检（产物完整性 + 前后端线别；在任何停服/SQL/产物变更前拦截打包错误）=====
# 生产 upload 是唯一新产物源：有 upload/dist → 其 edition.txt 必须 == EDITION；
# 无 upload/dist → 沿用服务器现有前端，冲突/切线无标记即拒绝。不通过只 err，现场零影响。
PROD_CURRENT_DIST_EDITION=""
[ -f "${FRONTIR}/dist/edition.txt" ] && \
    PROD_CURRENT_DIST_EDITION=$(tr -d '[:space:]' < "${FRONTIR}/dist/edition.txt" 2>/dev/null || echo "")
if [ -d "${UPLOAD}/dist" ]; then
    PROD_UPLOAD_DIST_EDITION=$(tr -d '[:space:]' < "${UPLOAD}/dist/edition.txt" 2>/dev/null || echo "")
    if [ "${PROD_UPLOAD_DIST_EDITION}" != "${EDITION}" ]; then
        err "停服前预检失败：upload/dist/edition.txt='${PROD_UPLOAD_DIST_EDITION:-缺失}' 与目标 ${EDITION} 不一致。
    未停服、未执行 SQL、未替换任何产物。请用 build.sh --edition ${EDITION} 构建并随包上传对应前端。"
    fi
    log "  前端预检通过（来源=upload，edition=${PROD_UPLOAD_DIST_EDITION}）"
else
    if [ -n "${PROD_CURRENT_DIST_EDITION}" ] && [ "${PROD_CURRENT_DIST_EDITION}" != "${EDITION}" ]; then
        err "停服前预检失败：服务器现有前端 ${PROD_CURRENT_DIST_EDITION} 与目标 ${EDITION} 冲突，且未随包上传对应线别 dist。
    未停服、未执行 SQL。切线部署必须用 build.sh --edition ${EDITION} 完整发版。"
    fi
    if [ -z "${PROD_CURRENT_DIST_EDITION}" ] && [ -d "${FRONTIR}/dist" ] && [ "${EDITION}" != "${CONF_EDITION}" ]; then
        err "停服前预检失败：检测到切线（${CONF_EDITION} → ${EDITION}），但现有前端无线别标记且未随包上传新 dist。
    未停服、未执行 SQL。请用 build.sh --edition ${EDITION} 完整发版。"
    fi
    warn "  前端预检通过（无 upload/dist，沿用现有前端 edition=${PROD_CURRENT_DIST_EDITION:-无标记}）；仅建议同线后端升级"
fi

# ===== 备份保留策略 =====
# 规则：保留"每天的第一个备份" + "最新一次备份"，其余删除。
# 仅处理形如 YYYYMMDD_HHMMSS 的备份目录（目录名即时间戳，字典序=时间序）。
# 最新备份就是本次部署的回滚点，恒在保留集合内，绝不删除。
# 产物瘦身：jar/dist 每份 100M+，是备份目录磁盘大头——历史备份目录不再
# 保留 apms.jar / dist_old，仅最新备份（= 本次部署回滚点）保留完整产物；
# 历史目录只留 db.sql.gz、登录页配置 JSON、nginx-ssl 等小文件。
prune_old_backups() {
    local all name d latest="" keep="" prev_date=""
    all=$(find "${BACKUP}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null \
          | grep -E '^[0-9]{8}_[0-9]{6}$' | sort || true)
    [ -z "${all}" ] && return 0

    # 每天取最早一个；循环走完 latest 即最新一个
    while IFS= read -r name; do
        [ -z "${name}" ] && continue
        d="${name%%_*}"
        if [ "${d}" != "${prev_date}" ]; then
            keep="${keep} ${name}"
            prev_date="${d}"
        fi
        latest="${name}"
    done <<< "${all}"

    # 确保最新一个在保留集合（它可能同时是当天第一个，也可能不是）
    case " ${keep} " in
        *" ${latest} "*) ;;
        *) keep="${keep} ${latest}" ;;
    esac

    while IFS= read -r name; do
        [ -z "${name}" ] && continue
        case " ${keep} " in
            *" ${name} "*) ;;
            *) rm -rf -- "${BACKUP}/${name}" 2>/dev/null \
                && log "  🧹 清理过期备份 ${name}" \
                || warn "  ⚠️ 无法删除过期备份 ${name}" ;;
        esac
    done <<< "${all}"

    # 保留集合内的历史目录（非最新）剥离 jar/dist 产物，只留小文件
    # keep 是空格分隔串，目录名（时间戳）无空格，按词展开安全
    for name in ${keep}; do
        [ "${name}" = "${latest}" ] && continue
        for artifact in apms.jar dist_old; do
            if [ -e "${BACKUP}/${name}/${artifact}" ]; then
                rm -rf -- "${BACKUP}/${name}/${artifact}" 2>/dev/null \
                    && log "  🧹 剥离历史产物 ${name}/${artifact}" \
                    || warn "  ⚠️ 无法剥离历史产物 ${name}/${artifact}"
            fi
        done
    done
}

# ===== Step 1: 停服务 =====
do_stop

# ===== Step 2: 全量备份（DB + 产物）=====
BACKUP_TS=$(date '+%Y%m%d_%H%M%S')
BKDIR="${BACKUP}/${BACKUP_TS}"
mkdir -p "${BKDIR}"

log "Step 2: 数据库备份 → ${BKDIR}/db.sql.gz"
# 先写临时文件，成功且通过非空+gzip 完整性校验后再原子改名。
# 保证不变量：backup/<时间戳>/ 一旦存在，其 db.sql.gz 必然完整可解压（prune 无需再判合法性）。
# 瞬态失败（连接抖动/系统高负载）重试 3 次；mysqldump stderr 落文件，失败时打印原因
DB_BACKUP_TMP="${BKDIR}/db.sql.gz.tmp"
DB_DUMP_ERR="${BKDIR}/dump.err.log"
DB_BACKUP_OK=0
for DB_BACKUP_TRY in 1 2 3; do
    : > "${DB_BACKUP_TMP}"
    : > "${DB_DUMP_ERR}"
    if mysql_dump 2>"${DB_DUMP_ERR}" | gzip > "${DB_BACKUP_TMP}" \
       && gzip -t "${DB_BACKUP_TMP}" \
       && [ "$(gzip -dc "${DB_BACKUP_TMP}" 2>/dev/null | wc -c | tr -d ' ')" -ge 10240 ]; then
        DB_BACKUP_OK=1
        break
    fi
    if [ "${DB_BACKUP_TRY}" -lt 3 ]; then
        warn "  第 ${DB_BACKUP_TRY} 次备份失败，3s 后重试..."
        sleep 3
    fi
done
if [ "${DB_BACKUP_OK}" -eq 1 ]; then
    mv "${DB_BACKUP_TMP}" "${BKDIR}/db.sql.gz"
    rm -f "${DB_DUMP_ERR}"
    log "  ✅ DB 备份完成 ($(du -h "${BKDIR}/db.sql.gz" | cut -f1))"
else
    grep -v -F 'Using a password on the command line interface can be insecure' "${DB_DUMP_ERR}" 2>/dev/null | tail -5 | sed 's/^/    mysqldump: /' || true
    rm -rf -- "${BKDIR}"
    err "❌ DB 备份失败（3 次均失败），已清理无效备份目录，终止部署（P0 数据安全：无完整备份不允许执行 SQL patch）"
fi

# 登录页设计器配置：单导出两份可直接导入的 JSON（运营手工数据，额外留档）
log "  登录页设计器配置 JSON 备份..."
login_config_backup "${BKDIR}"

log "  备份当前产物..."
[ -f "${JARDIR}/apms.jar" ] && cp "${JARDIR}/apms.jar" "${BKDIR}/apms.jar" || true
[ -d "${FRONTIR}/dist" ] && cp -a "${FRONTIR}/dist" "${BKDIR}/dist_old" || true

# 应用备份保留策略：本次备份已落盘（=最新），清理每天非首个且非最新的旧备份
prune_old_backups

# ===== Step 3: 应用 SQL Patches（Flyway-lite）=====
if [ "${SKIP_PATCH}" -eq 1 ]; then
    warn "Step 3: 跳过 SQL patch (--skip-patch)"
else
    log "Step 3: 应用增量 SQL patches..."

    # 3a. 确保 apms_db_version 表存在（首次部署没有）
    HAS_VERSION_TABLE=$(mysql_cli -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${DB_NAME}' AND table_name='apms_db_version';" 2>/dev/null || echo "0")
    if [ "${HAS_VERSION_TABLE}" = "0" ]; then
        warn "  apms_db_version 表不存在，执行初始化..."
        if [ -f "${PATCHES_UPLOAD}/000-init-version-table.sql" ]; then
            mysql_cli < "${PATCHES_UPLOAD}/000-init-version-table.sql" 2>&1 | tail -3
            log "  ✅ 版本表初始化完成（基线 v0.0.1）"
        else
            # 内联兜底：直接建表 + 插入基线
            mysql_cli << 'EOSQL' 2>&1 | tail -3
CREATE TABLE IF NOT EXISTS apms_db_version (
    id BIGINT NOT NULL AUTO_INCREMENT,
    patch_name VARCHAR(128) NOT NULL,
    version VARCHAR(32) NOT NULL,
    checksum VARCHAR(64) DEFAULT NULL,
    description VARCHAR(256) DEFAULT NULL,
    applied_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    applied_by VARCHAR(64) DEFAULT 'deploy.sh',
    execution_ms INT DEFAULT NULL,
    PRIMARY KEY (id),
    UNIQUE KEY uk_patch_name (patch_name)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='APMS 数据库版本';
INSERT INTO apms_db_version (patch_name, version, description)
SELECT 'init-v0.0.1', '0.0.1', '基线：存量 23 张表 + 种子数据'
FROM DUAL WHERE NOT EXISTS (SELECT 1 FROM apms_db_version WHERE patch_name='init-v0.0.1');
EOSQL
            log "  ✅ 版本表兜底初始化完成"
        fi
    fi

    # 3b. 同步 patches 到本地目录
    if [ -d "${PATCHES_UPLOAD}" ]; then
        cp -f "${PATCHES_UPLOAD}"/*.sql "${PATCHES_LOCAL}/" 2>/dev/null || true
    fi

    # 3c. 找出已应用的 patch（去重集合）
    declare -A APPLIED
    while IFS= read -r pname; do
        [ -n "${pname}" ] && APPLIED["${pname}"]=1
    done < <(mysql_cli -N -e "SELECT patch_name FROM apms_db_version;" 2>/dev/null)
    log "  已应用 patches: ${#APPLIED[@]} 个"

    # 3d. 逐个应用未执行的 patch
    APPLIED_COUNT=0
    if [ -d "${PATCHES_LOCAL}" ]; then
        for patch in $(ls "${PATCHES_LOCAL}"/*.sql 2>/dev/null | sort); do
            pname=$(basename "${patch}")
            # 跳过初始化脚本（已在上面处理）
            [[ "${pname}" == "000-init-version-table.sql" ]] && continue
            # 跳过已应用
            [ -n "${APPLIED[${pname}]:-}" ] && continue

            # 从文件名解析版本号：patch-{version}-{timestamp}.sql
            pversion=$(echo "${pname}" | sed 's/^patch-//; s/-[0-9]\{12\}\.sql$//')
            pdesc=$(head -5 "${patch}" | grep -E '^-- .*变更|^-- Description|^-- 描述' | head -1 | sed 's/^-- *//' || echo "")
            checksum=$(sha256sum "${patch}" | awk '{print $1}')

            log "  ▶ 应用 ${pname} (v${pversion})..."
            START_MS=$(($(date +%s%N)/1000000))
            PATCH_LOG=$(mktemp /tmp/apms-patch.XXXXXX.log)
            # 显式取 mysql 退出码：输出落临时文件、不经过管道，杜绝任何吞错可能
            set +e
            mysql_cli < "${patch}" >"${PATCH_LOG}" 2>&1
            PATCH_RC=${?}
            set -e
            if [ "${PATCH_RC}" -eq 0 ]; then
                END_MS=$(($(date +%s%N)/1000000))
                ELAPSED=$((END_MS - START_MS))
                mysql_cli -e "INSERT INTO apms_db_version (patch_name, version, checksum, description, applied_by, execution_ms) VALUES ('${pname}', '${pversion}', '${checksum}', '$(echo "${pdesc}" | sed "s/'//g")', 'deploy.sh', ${ELAPSED});" 2>/dev/null \
                    || warn "    ⚠️ 版本记录写入失败（patch 幂等，下次部署会安全重跑）"
                APPLIED_COUNT=$((APPLIED_COUNT + 1))
                log "    ✅ 成功 (${ELAPSED}ms)"
            else
                # 此刻处于"已停服、尚未替换 jar/dist"阶段：旧版本仍在 ${JARDIR}，先拉起保可用
                echo -e "${RED}    ❌ ${pname} 执行失败 (mysql rc=${PATCH_RC})，输出末尾：${NC}"
                tail -15 "${PATCH_LOG}" | sed 's/^/      /'
                echo -e "${YELLOW}    🩺 旧产物未改动，尝试立即拉起旧版本以恢复线上服务...${NC}"
                if systemctl start apms-backend 2>/dev/null && sleep 3 && systemctl is-active --quiet apms-backend; then
                    warn "    ✅ 旧版本已重新拉起（active）；DB 备份: ${BKDIR}/db.sql.gz"
                else
                    warn "    ⚠️ 旧版本未能确认 active，请立即人工: systemctl status apms-backend"
                fi
                rm -f "${PATCH_LOG}"
                err "🛑 SQL patch 失败 → 已中止部署（jar/dist 未替换、版本未记录）。修正 patch 后重跑即可"
            fi
            rm -f "${PATCH_LOG}"
        done
    fi
    log "  ✅ SQL patches: ${APPLIED_COUNT} 个新 patch 已应用"
fi

# 登录页设计器配置：缺失/JSON 非法时从备份自动导回（完好零覆盖；此时处于停服窗口，启动前就位）
log "Step 3.5: 校验并按需恢复登录页设计器配置..."
login_config_restore "${BKDIR}"

# ===== Step 4: 替换产物 =====
log "Step 4: 替换产物..."

# 前端线别预检（必须在替换任何产物之前；防止「未上传新 dist → 静默沿用旧线别 dist」错配）：
#   ① 上传了 upload/dist：其 edition.txt 必须存在且 == EDITION，否则拒绝（产物不合规/拿错线）；
#   ② 未上传 upload/dist：沿用服务器现有前端，其 edition.txt 必须与 EDITION 不冲突——
#      有标记且不同 = 明确错配（如切线 ai 但现场仍是 standard dist）→ 拒绝；
#      无标记（早于线别特性的旧 dist）：仅在「非切线」（EDITION 与上次成功线别一致）时警告放行，切线拒绝；
#      无前端目录：不构成错配，警告放行（纯后端/首次部署）。
CURRENT_DIST_EDITION=""
if [ -f "${FRONTIR}/dist/edition.txt" ]; then
    CURRENT_DIST_EDITION=$(tr -d '[:space:]' < "${FRONTIR}/dist/edition.txt" 2>/dev/null || echo "")
fi

if [ -d "${UPLOAD}/dist" ]; then
    FRONT_SOURCE="upload"
    UPLOAD_DIST_EDITION=$(tr -d '[:space:]' < "${UPLOAD}/dist/edition.txt" 2>/dev/null || echo "")
    if [ "${UPLOAD_DIST_EDITION}" != "${EDITION}" ]; then
        rollback "前端产物线别不匹配（upload/dist/edition.txt='${UPLOAD_DIST_EDITION:-缺失}'，本次 EDITION=${EDITION}）；切线部署必须用 build.sh --edition ${EDITION} 构建并随包上传对应 dist"
        exit 1
    fi
    EFFECTIVE_DIST_EDITION="${UPLOAD_DIST_EDITION}"
else
    FRONT_SOURCE="existing"
    EFFECTIVE_DIST_EDITION="${CURRENT_DIST_EDITION}"
    if [ -n "${EFFECTIVE_DIST_EDITION}" ] && [ "${EFFECTIVE_DIST_EDITION}" != "${EDITION}" ]; then
        rollback "服务器现有前端线别 ${EFFECTIVE_DIST_EDITION} 与本次 EDITION=${EDITION} 冲突，且本次未上传对应线别 dist；请用 build.sh --edition ${EDITION} 完整发版"
        exit 1
    fi
    if [ -z "${EFFECTIVE_DIST_EDITION}" ] && [ -d "${FRONTIR}/dist" ] && [ "${EDITION}" != "${CONF_EDITION}" ]; then
        rollback "检测到切线部署（${CONF_EDITION} → ${EDITION}），但服务器现有前端无线别标记（早于线别特性的旧产物）且未上传新 dist，无法保证前后端同线；请用 build.sh --edition ${EDITION} 完整发版"
        exit 1
    fi
fi
log "  前端线别预检通过（来源=${FRONT_SOURCE}，生效 edition=${EFFECTIVE_DIST_EDITION:-无前端}，目标=${EDITION}）"
[ "${FRONT_SOURCE}" = "existing" ] && warn "  本次未上传 dist，沿用服务器现有前端（edition=${CURRENT_DIST_EDITION:-无标记}）；仅建议用于同线后端升级"

cp -f "${UPLOAD}/apms.jar" "${JARDIR}/apms.jar"
log "  jar: $(ls -lh "${JARDIR}/apms.jar" | awk '{print $5}')"

if [ "${FRONT_SOURCE}" = "upload" ]; then
    rm -rf "${FRONTIR}/dist"
    cp -a "${UPLOAD}/dist" "${FRONTIR}/dist"
    log "  前端: $(find "${FRONTIR}/dist" -type f | wc -l) files（edition=${EFFECTIVE_DIST_EDITION}）"
fi

# ===== Step 4.5: 生成外部运行时 yml =====
# 关键：用扁平属性名只覆盖叶子节点，不能用嵌套结构（会整体替换 jar 内 application-druid.yml 的 druid 配置树）
log "Step 4.5: 生成外部运行时配置..."
CONFIGDIR="${BINDIR}/config"
mkdir -p "${CONFIGDIR}"
cat > "${CONFIGDIR}/application.yml" <<EOF
# APMS PROD 运行时配置（deploy.sh 自动生成，改 env.conf 后重跑即更新）
server.port: ${APP_PORT}
management.server.port: ${MGMT_PORT}

# 数据源 — 扁平属性只覆盖叶子，保留 jar 内 druid.yml 的连接池完整配置
spring.datasource.druid.master.url: jdbc:mysql://${DB_HOST}:${DB_PORT}/${DB_NAME}?useUnicode=true&characterEncoding=utf8&zeroDateTimeBehavior=convertToNull&useSSL=true&serverTimezone=GMT%2B8
spring.datasource.druid.master.username: ${DB_USER}
spring.datasource.druid.master.password: "${DB_PASS}"

# Redis — 同理扁平覆盖
spring.data.redis.database: ${REDIS_DB}
spring.data.redis.host: ${REDIS_HOST}
spring.data.redis.port: ${REDIS_PORT}
spring.data.redis.password: "${REDIS_PASS}"

# 阿里云短信 — AK/SK 由 env.conf 注入；留空时发短信接口报错（不阻断启动），功能另受 sys_config 开关控制
apms.sms.access-key-id: ${SMS_ACCESS_KEY_ID}
apms.sms.access-key-secret: "${SMS_ACCESS_KEY_SECRET}"
apms.sms.sign-name: ${SMS_SIGN_NAME}
apms.sms.template-code: ${SMS_TEMPLATE_CODE}
EOF
# 内含 DB/Redis 密码与短信 AK/SK：仅运行账号可读，禁止同机其他用户读取
chmod 600 "${CONFIGDIR}/application.yml"
log "  ✅ ${CONFIGDIR}/application.yml (权限 600)"

# ===== Step 5: Nginx + TLS 证书 =====
log "Step 5: 部署 Nginx..."
NGINX_CONF_TARGET="/etc/nginx/conf.d/apms.conf"
SSL_STAGE_ROOT="${UPLOAD}/ssl"
SSL_TARGET_ROOT="/etc/nginx/ssl"

# 5a. 安装 TLS 证书（多域名，遍历暂存目录 upload/ssl/<域名>/）
# 每个暂存子目录名 = 证书主域名，目录内必须含 fullchain.pem + privkey.pem。
# build.sh 从 gitignore 的 .trae/CA/ 上传；暂存区为空则保留服务器现有证书（常规发版）。
SSL_STAGE_FOUND=0
if [ "${TLS_SOURCE}" = "letsencrypt" ]; then
    if [ -d "${SSL_STAGE_ROOT}" ]; then
        sudo mkdir -p "${BKDIR}/upload-ssl"
        sudo mv "${SSL_STAGE_ROOT}" "${BKDIR}/upload-ssl/ssl"
        log "  TLS_SOURCE=letsencrypt：旧 upload/ssl 已移出暂存区并备份到 ${BKDIR}/upload-ssl/ssl"
    fi
    info "  TLS_SOURCE=letsencrypt：保留 /etc/nginx/ssl 现有证书，由 Certbot deploy-hook 同步"
elif [ -d "${SSL_STAGE_ROOT}" ]; then
    for stage_dir in "${SSL_STAGE_ROOT}"/*/; do
        [ -d "${stage_dir}" ] || continue
        SSL_DOMAIN="$(basename "${stage_dir}")"
        STAGE_CERT="${stage_dir}fullchain.pem"
        STAGE_KEY="${stage_dir}privkey.pem"
        SSL_TARGET="${SSL_TARGET_ROOT}/${SSL_DOMAIN}"
        [ -f "${STAGE_CERT}" ] || err "${SSL_DOMAIN} 暂存目录缺少 fullchain.pem，终止部署"
        [ -f "${STAGE_KEY}" ]  || err "${SSL_DOMAIN} 暂存目录缺少 privkey.pem，终止部署"
        SSL_STAGE_FOUND=1

        log "  安装 TLS 证书 ${SSL_DOMAIN} → ${SSL_TARGET}"
        # 公私钥必须配对：比较 SubjectPublicKeyInfo 的 SHA-256 指纹，兼容 RSA/ECDSA。
        # 不使用 openssl rsa -modulus，避免 Let's Encrypt ECDSA 证书被误判。
        SHA256_CMD="sha256sum"
        command -v sha256sum >/dev/null 2>&1 || SHA256_CMD="shasum -a 256"
        CERT_PUB_FP=$(openssl x509 -in "${STAGE_CERT}" -noout -pubkey 2>/dev/null \
            | openssl pkey -pubin -outform DER 2>/dev/null | ${SHA256_CMD} | awk '{print $1}')
        KEY_PUB_FP=$(openssl pkey -in "${STAGE_KEY}" -pubout -outform DER 2>/dev/null \
            | ${SHA256_CMD} | awk '{print $1}')
        [ -n "${CERT_PUB_FP}" ] && [ "${CERT_PUB_FP}" = "${KEY_PUB_FP}" ] \
            || err "${SSL_DOMAIN} 证书与私钥公钥不匹配，终止部署（未改动现网证书）"

        # 到期预警（不阻断：30 天内到期提示续签，已过期更要提示）
        CERT_END=$(openssl x509 -noout -enddate -in "${STAGE_CERT}" | cut -d= -f2)
        if openssl x509 -checkend 2592000 -noout -in "${STAGE_CERT}" >/dev/null 2>&1; then
            log "  ${SSL_DOMAIN} 证书有效期正常（到期：${CERT_END}）"
        elif openssl x509 -checkend 0 -noout -in "${STAGE_CERT}" >/dev/null 2>&1; then
            warn "  ⚠️ ${SSL_DOMAIN} 证书 30 天内到期（${CERT_END}），请尽快续签"
        else
            warn "  ⚠️ ${SSL_DOMAIN} 证书已过期（${CERT_END}），浏览器将告警，请立即续签"
        fi

        sudo mkdir -p "${SSL_TARGET}"
        sudo chmod 700 "${SSL_TARGET}"
        # 旧证书备份进本次备份目录（续签翻车可手工恢复）
        if [ -f "${SSL_TARGET}/fullchain.pem" ]; then
            sudo mkdir -p "${BKDIR}/nginx-ssl/${SSL_DOMAIN}"
            sudo cp -a "${SSL_TARGET}/." "${BKDIR}/nginx-ssl/${SSL_DOMAIN}/" 2>/dev/null || true
        fi
        sudo cp -f "${STAGE_CERT}" "${SSL_TARGET}/fullchain.pem"
        sudo cp -f "${STAGE_KEY}" "${SSL_TARGET}/privkey.pem"
        sudo chmod 644 "${SSL_TARGET}/fullchain.pem"
        sudo chmod 600 "${SSL_TARGET}/privkey.pem"
        log "  ✅ ${SSL_DOMAIN} 证书已安装（旧证书备份：${BKDIR}/nginx-ssl/${SSL_DOMAIN}/）"
    done
fi
[ "${SSL_STAGE_FOUND}" -eq 1 ] || info "  暂存区无 TLS 证书，保留服务器现有证书（${SSL_TARGET_ROOT}/）"

# 5b. 更新 Nginx 配置：先备份现网配置，nginx -t 失败自动恢复，绝不断 80 端口服务
if [ -f "${UPLOAD}/apms-nginx.conf" ]; then
    [ -f "${NGINX_CONF_TARGET}" ] && sudo cp -a "${NGINX_CONF_TARGET}" "${BKDIR}/apms.conf.old"
    sudo cp -f "${UPLOAD}/apms-nginx.conf" "${NGINX_CONF_TARGET}"
    if sudo nginx -t; then
        sudo systemctl reload nginx
        log "  ✅ Nginx reloaded"
    else
        if [ -f "${BKDIR}/apms.conf.old" ]; then
            sudo cp -f "${BKDIR}/apms.conf.old" "${NGINX_CONF_TARGET}"
            sudo nginx -t && sudo systemctl reload nginx || true
            warn "  新配置 nginx -t 失败，已恢复旧配置并 reload（旧配置：${BKDIR}/apms.conf.old）"
        fi
        err "Nginx 配置校验失败，终止部署（现网配置已恢复原状）"
    fi
fi

# ===== Step 6: 清 Redis 缓存（版本驱动）=====
# 逻辑: 对比 Redis 中记录的旧版本 vs 本次部署的新版本
#       不一样 → 选择性清理：删除 dict/config 等旧版本缓存，但保留 login_tokens:*
#                登录态（发版不踢在线用户），随后写入新版本号
#       一样   → 跳过（幂等，比如 --skip-patch 或纯前端迭代）
if [ "${SKIP_CACHE}" -eq 1 ]; then
    warn "Step 6: 跳过 Redis 清缓存 (--skip-cache)"
elif [ "${REDIS_OLD_VERSION}" != "${TARGET_VERSION}" ]; then
    log "Step 6: 版本变更 → 选择性清 Redis 缓存 (旧=${REDIS_OLD_VERSION:-<空>} → 新=${TARGET_VERSION}，保留 login_tokens 登录态)"
    if command -v redis-cli >/dev/null 2>&1; then
        # -n 指定 DB index，避免误清其他 DB；只删非登录态 key，不用 FLUSHDB
        if flush_result="$(flush_redis_keep "login_tokens:")"; then
            kept_n="$(echo "${flush_result}" | awk '{print $1}')"
            removed_n="$(echo "${flush_result}" | awk '{print $2}')"
            redis-cli ${REDIS_ARGS} -n "${REDIS_DB}" SET "apms:version" "${TARGET_VERSION}" 2>/dev/null || true
            log "  ✅ Redis DB ${REDIS_DB}: 删除 ${removed_n} 个旧缓存 key，保留 ${kept_n} 个登录态 key；SET apms:version=${TARGET_VERSION}"
        else
            warn "  Redis 选择性清理失败，可能密码不对或 Redis 未启动（未执行 FLUSHDB，登录态与缓存均保持原状）"
        fi
    else
        warn "  redis-cli 未安装，跳过缓存清理"
    fi
else
    log "Step 6: 跳过 Redis 清缓存 (版本未变: ${TARGET_VERSION})"
fi

# ===== Step 7: 启动后端 =====
do_start

# ===== Step 8: 外网验证 =====
# wait_http_200 <url>：外网探测轮询（8 次 × 3s，约 24s 窗口）。
# 必须重试，不能单次判决：后端重启窗口内真实用户流量会让 nginx 对上游产生
# connect refused 熔断（默认 fail_timeout=10s，熔断期内探测直接收到 502
# "no live upstreams"，nginx 根本不会转发）——此时应用其实已就绪。
# 真实事故 2026-10-10：16:20:31 应用 Started，16:20:33 单次探测 502，健康版本被误回滚。
# stdout 输出最后一次 HTTP code；返回 0=曾拿到 200，1=始终未拿到。
wait_http_200() {
    local wait_url="${1}" wait_attempt wait_code="000"
    for ((wait_attempt = 1; wait_attempt <= 8; wait_attempt++)); do
        wait_code=$(curl -s -o /dev/null -w "%{http_code}" "${wait_url}" --max-time 5 2>/dev/null || echo "000")
        [ "${wait_code}" = "200" ] && break
        sleep 3
    done
    echo "${wait_code}"
    [ "${wait_code}" = "200" ]
}

FAIL_EXTERNAL=0
if command -v curl >/dev/null 2>&1 && [ -n "${PUBLIC_HOST}" ]; then
    log "Step 8: 外网验证（每个入口最多重试约 24s，容忍 nginx 上游熔断窗口）..."

    PUBLIC_CODE=$(wait_http_200 "http://${PUBLIC_HOST}/") || true
    log "  http://${PUBLIC_HOST}/ → HTTP ${PUBLIC_CODE}"
    if [ "${PUBLIC_CODE}" != "200" ]; then
        warn "  ⚠️  首页重试后仍非 200 (HTTP ${PUBLIC_CODE})"
        FAIL_EXTERNAL=1
    fi
    API_CODE=$(wait_http_200 "http://${PUBLIC_HOST}/prod-api/captchaImage") || true
    log "  http://${PUBLIC_HOST}/prod-api/captchaImage → HTTP ${API_CODE}"
    if [ "${API_CODE}" != "200" ]; then
        warn "  ⚠️  API 重试后仍非 200 (HTTP ${API_CODE})"
        FAIL_EXTERNAL=1
    fi
fi

# HTTPS 域名验证：逐套证书验证主域名。仅告警不回滚——DNS/云厂商发夹网络问题与本次产物无关
if command -v curl >/dev/null 2>&1 && [ -d "${SSL_TARGET_ROOT}" ]; then
    log "  HTTPS 验证..."
    for cert_dir in "${SSL_TARGET_ROOT}"/*/; do
        [ -d "${cert_dir}" ] || continue
        SSL_VHOST="$(basename "${cert_dir}")"
        HTTPS_CODE=$(wait_http_200 "https://${SSL_VHOST}/") || true
        log "  https://${SSL_VHOST}/ → HTTP ${HTTPS_CODE}"
        if [ "${HTTPS_CODE}" != "200" ]; then
            warn "  ⚠️  https://${SSL_VHOST}/ 重试后仍非 200 (HTTP ${HTTPS_CODE})，检查证书/443 监听/DNS 解析"
        fi
    done
fi

if [ "${FAIL_EXTERNAL}" -eq 1 ]; then
    rollback "外网验证失败 (首页/API 非 200)"
    exit 1
fi

# ===== 完成 =====
echo ""
info "=========================================="
info "  ✅ 部署完成 → ${TARGET_VERSION}"
info "=========================================="
echo ""
info "  外网:    http://${PUBLIC_HOST}/"
for cert_dir in /etc/nginx/ssl/*/; do
    [ -d "${cert_dir}" ] || continue
    info "  HTTPS:   https://$(basename "${cert_dir}")/"
done
info "  API:     http://localhost:${APP_PORT}/apms/version"
info "  Health:  http://localhost:${MGMT_PORT}/health"
info "  Profile: ${PROFILE}"
info "  日志:    tail -f ${LOGDIR}/stdout.log"
info "  状态:    systemctl status apms-backend"
info "  回滚:    # 如有问题"
info "           cp ${BKDIR}/apms.jar ${JARDIR}/"
info "           systemctl restart apms-backend"
echo ""