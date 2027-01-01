#!/usr/bin/env bash
# ============================================================
# APMS 本地构建 + 远程部署（本地执行）
# ------------------------------------------------------------
# 用法：
#   # 1. 从 pom.xml 读取 <apms.version>（推荐，pom 是版本真相源）
#   bash build.sh
#
#   # 2. 临时覆盖版本号（不建议，定版应改 pom）
#   bash build.sh --version 0.0.2-0917143015
#
#   # 3. 只构建不部署
#   bash build.sh --only-build
#
#   # 产品线（缺省 standard）：AI 版前端 + 远端以 ai 线启动
#   bash build.sh --edition ai
#   bash build.sh --only-build --edition ai
#
#   # 同域演示站（trial）：前端-only 独立支线，产物 dist-trial 单独 rsync 到
#   # 远端 trial-dist/，不打 jar、不走 deploy.sh、不碰正式 dist 与后端
#   bash build.sh --edition trial
#   bash build.sh --only-build --edition trial
#
#   # standard/ai 正式支线默认自动构建并分发 trial（UAT/生产同此行为）；
#   # 应急热修不需要演示站时显式跳过：
#   bash build.sh --skip-trial
#   bash build.sh --only-build --edition ai --skip-trial
#
# 这个脚本做的事：
#   (1) Maven clean package -DskipTests（注入 apms.version）
#   (2) Vue vite build
#   (3) ssh + scp 上传产物到远程 /opt/apms/upload/
#       （含 gitignore 目录里的 TLS 证书 .trae/CA/aoti/，私钥不入库）
#   (4) ssh 远程执行 deploy.sh
# ============================================================
set -euo pipefail

REMOTE_HOST="${REMOTE_HOST:-39.97.246.69}"
# deploy.sh 内部直接执行 systemctl/cp /etc/systemd/system/
# 需要 root 权限，因此默认 root。
#
# 生产安全加固（可选但推荐）：
#   1. 创建 deploy 账户 + SSH key，禁止密码登录
#   2. 配置 NOPASSWD sudoers 只放行必要命令：
#      /etc/sudoers.d/apms-deploy:
#        deploy ALL=(root) NOPASSWD: \
#          /usr/bin/systemctl stop apms-backend, \
#          /usr/bin/systemctl start apms-backend, \
#          /usr/bin/systemctl restart apms-backend, \
#          /usr/bin/systemctl status apms-backend, \
#          /usr/bin/systemctl daemon-reload, \
#          /usr/bin/systemctl reset-failed apms-backend, \
#          /usr/bin/cp, \
#          /usr/sbin/nginx, \
#          /usr/bin/mkdir, \
#          /usr/bin/chmod
#   3. 远端调用改成 sudo:
#      REMOTE_USER=deploy bash deploy/build.sh
#      (build.sh 内部 ssh 命令会自动加 sudo)
REMOTE_USER="${REMOTE_USER:-root}"
REMOTE_DIR="${REMOTE_DIR:-/opt/apms}"
# SSH 选项：默认强制验证 host key（生产安全）
# 开发期如果想临时跳过（⚠️ 仅内网/本地开发），执行：
#   KNOWN_HOSTS_FILE=/dev/null bash deploy/build.sh
SSH_OPTS=()
if [ "${KNOWN_HOSTS_FILE:-}" = "/dev/null" ]; then
    SSH_OPTS+=(-o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no)
fi
PROJECT_ROOT="$(cd "$(dirname "${0}")/.." && pwd)"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
log() { echo -e "${GREEN}[LOCAL]${NC} $(date '+%H:%M:%S') ${*}"; }
warn() { echo -e "${YELLOW}[WARN ]${NC} ${*}"; }
err()  { echo -e "${RED}[ERR  ]${NC} ${*}"; exit 1; }

# ===== 参数 =====
VERSION=""
ONLY_BUILD=0
# 产品线：standard（缺省，前端零 AI 代码）| ai（含 AI 插件）| trial（同域演示站，前端-only 独立支线）；
# standard/ai 后端为单 jar，线别只影响前端构建与远端运行配置；trial 不打 jar、不走 deploy.sh 主链路
EDITION="standard"
# 细粒度构建开关（供 deploy-uat.sh 智能构建透传：纯切线别时只重建前端，不重打后端 jar）
SKIP_MAVEN=0
SKIP_FRONTEND=0
# 同域演示站 trial 默认随正式支线自动构建/分发；置 1 显式跳过（应急热修）
SKIP_TRIAL=0
DEPLOY_SKIP_ARGS=""    # 透传给远程 deploy.sh 的额外参数
while [[ ${#} -gt 0 ]]; do
    case "${1}" in
        --version) VERSION="${2}"; shift 2 ;;
        --edition) EDITION="${2}"; shift 2 ;;
        --only-build) ONLY_BUILD=1; shift ;;
        --skip-maven) SKIP_MAVEN=1; shift ;;
        --skip-frontend) SKIP_FRONTEND=1; shift ;;
        --skip-trial) SKIP_TRIAL=1; shift ;;
        --skip-patch) DEPLOY_SKIP_ARGS="${DEPLOY_SKIP_ARGS} --skip-patch"; shift ;;
        --skip-cache) DEPLOY_SKIP_ARGS="${DEPLOY_SKIP_ARGS} --skip-cache"; shift ;;
        *) err "未知参数: ${1}" ;;
    esac
done
case "${EDITION}" in
    standard|ai|trial) ;;
    *) err "未知 --edition: ${EDITION}（只允许 standard|ai|trial）" ;;
esac
# trial 支线必须实际构建前端，不允许 --skip-frontend（演示产物没有「沿用旧包」语义）
if [ "${EDITION}" = "trial" ] && [ "${SKIP_FRONTEND}" -eq 1 ]; then
    err "--edition trial 不支持 --skip-frontend：演示支线必须重新构建 dist-trial"
fi

# 版本号：优先 --version 参数，否则读 pom.xml <apms.version>
if [ -z "${VERSION}" ]; then
    VERSION=$(grep '<apms.version>' "${PROJECT_ROOT}/pom.xml" | head -1 | sed 's/.*<apms.version>\(.*\)<\/apms.version>.*/\1/')
    log "版本来自 pom.xml: ${VERSION}"
else
    log "版本来自 --version 参数: ${VERSION}"
fi
[ -z "${VERSION}" ] && err "无法确定版本号：pom.xml 没有 <apms.version> 也没传 --version"

cd "${PROJECT_ROOT}"

echo ""
echo "=========================================="
echo "  APMS Build → ${VERSION} (edition=${EDITION})"
echo "=========================================="
echo ""

# ===== Trial 构建（手工 --edition trial 支线与 standard/ai 正式支线共用）=====
# 固定 AI 全量 + 演示锁定 + base=/trial/，输出 dist-trial；不允许隐式跳过：
# node_modules 缺失、vite 失败、三件套自检不符一律 err 终止。
TRIAL_DIR="${PROJECT_ROOT}/ruoyi-ui/dist-trial"
build_trial_bundle() {
    log "Trial：构建同域演示站（固定 AI 全量 + 演示锁定 + base=/trial/）"

    # T1. Vite trial 构建（失败即终止，无隐式跳过）
    cd "${PROJECT_ROOT}/ruoyi-ui"
    [ -d node_modules ] || err "ruoyi-ui/node_modules 不存在，无法构建 trial 包。请先在 ruoyi-ui 执行 pnpm install"
    npx vite build --mode trial 2>&1 | tail -5 || err "Vite build (--mode trial) 失败，终止；未分发任何 trial 产物"
    cd "${PROJECT_ROOT}"

    # T2. 产物三件套自检：双标记 + 子路径 base（任一不符即终止，杜绝错包上线）
    local trial_edition trial_marker
    trial_edition=$(tr -d '[:space:]' < "${TRIAL_DIR}/edition.txt" 2>/dev/null || echo "")
    [ "${trial_edition}" = "ai" ] || err "dist-trial/edition.txt='${trial_edition}' 必须为 ai，拒绝继续"
    trial_marker=$(tr -d '[:space:]' < "${TRIAL_DIR}/trial.txt" 2>/dev/null || echo "")
    [ "${trial_marker}" = "trial" ] || err "dist-trial/trial.txt='${trial_marker}' 必须为 trial，拒绝继续"
    grep -q 'src="/trial/' "${TRIAL_DIR}/index.html" || err "dist-trial/index.html 资源未以 /trial/ 为 base，子路径部署会 404"
    log "  trial 自检通过: edition.txt=ai, trial.txt=trial, base=/trial/"
}

# ===== Trial 独立支线：前端-only，不打 jar、不走 deploy.sh、不碰正式 dist 与后端 =====
if [ "${EDITION}" = "trial" ]; then
    build_trial_bundle

    if [ "${ONLY_BUILD}" -eq 1 ]; then
        log "✅ Trial build 完成 (--only-build)，产物位置：${TRIAL_DIR}/"
        exit 0
    fi

    # T3. 独立 rsync 到远端 frontend/trial-dist/（与正式 frontend/dist 并列；
    # --delete 只清理该目录，绝不触碰正式 upload/dist 与 deploy.sh 备份链路）
    REMOTE_TRIAL_DIR="${REMOTE_DIR}/frontend/trial-dist"
    log "Trial 分发：${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_TRIAL_DIR}/"
    ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" "mkdir -p '${REMOTE_TRIAL_DIR}'"
    RSYNC_SSH="ssh"
    [ "${KNOWN_HOSTS_FILE:-}" = "/dev/null" ] && \
        RSYNC_SSH="ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no"
    if rsync -avz --delete -e "${RSYNC_SSH}" \
        "${TRIAL_DIR}/" \
        "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_TRIAL_DIR}/"; then
        log "  trial 产物 rsync 完成"
    else
        err "trial rsync 失败，终止（未执行任何远端部署动作；正式站不受影响）"
    fi

    # T4. 不执行 deploy.sh：/trial/ 的 nginx location 已合入 deploy/apms-nginx.conf，
    # 随下次正式部署自动生效；本支线只负责把产物放到 alias 指向的目录
    log "✅ Trial 全流程完成 → ${VERSION}（未打 jar、未执行 deploy.sh、正式 dist 与后端零改动）"
    log "   提醒：aoti 443 server 块的 location ^~ /trial/ 已在 apms-nginx.conf（alias ${REMOTE_TRIAL_DIR}/），随正式部署 reload；说明见 deploy/nginx-trial.conf.sample"
    exit 0
fi

# ===== Step 1: Maven 后端（单 jar，与 Edition 无关；--skip-maven 时复用现有 jar）=====
JAR_FILE="${PROJECT_ROOT}/ruoyi-admin/target/apms.jar"
if [ "${SKIP_MAVEN}" -eq 1 ]; then
    log "Step 1: 跳过 Maven 后端构建 (--skip-maven)，复用现有 jar"
    [ -f "${JAR_FILE}" ] || err "指定 --skip-maven 但 ${JAR_FILE} 不存在，请先完整构建"
else
    log "Step 1: Maven 后端构建..."
    mvn clean package -DskipTests -q -Dapms.version="${VERSION}"
    [ -f "${JAR_FILE}" ] || err "jar 未生成"
fi
# 验证版本注入
INJECTED_VERSION=$(unzip -p "${JAR_FILE}" BOOT-INF/classes/version.properties 2>/dev/null | grep '^app.version=' | cut -d= -f2)
log "  jar: $(ls -lh "${JAR_FILE}" | awk '{print $5}')"
log "  版本注入验证: ${INJECTED_VERSION:-⚠️ 未注入}"

# ===== Step 2: Vue 前端（按产品线构建；仅 --skip-frontend 可显式保留现有 dist）=====
DIST_DIR="${PROJECT_ROOT}/ruoyi-ui/dist"
# 生产 Trial URL 标记（与 .env.standard/.env.ai 提交值、deploy-uat.sh 检查保持同源，改动需三处同步）
readonly PROD_TRIAL_URL_MARKER="aoti.apms.top/trial"
if [ "${SKIP_FRONTEND}" -eq 1 ]; then
    log "Step 2: 跳过前端构建 (--skip-frontend)，保留现有 dist"
    [ -d "${DIST_DIR}/static/js" ] || err "--skip-frontend 但 ${DIST_DIR}/static/js 不存在，无可复用的前端产物，请去掉该参数完整构建"
    # 产物形态一致性闸（与 deploy-uat.sh 的强制重建检查对称，构建系统不重构）：
    # 同一 Edition 下生产（烘焙 aoti 生产 Trial URL）与 UAT（VITE_TRIAL_URL='/trial/'
    # 同域相对路径，无生产域名）是两种不同产物，时间戳/edition.txt 无法区分，
    # 复用错配会让环境间一键体验跳错入口。
    # 调用场景识别：deploy-uat.sh 以 VITE_TRIAL_URL='/trial/'（早期为空串）进程环境调本脚本；
    # 生产直连不设该变量。凡不含生产域名标记的一律按 UAT 上下文裁决。
    case "${VITE_TRIAL_URL:-}" in
        *"${PROD_TRIAL_URL_MARKER}"*)
            # 生产上下文：复用的 dist 必须已烘焙生产 Trial URL，否则疑似 UAT 产物或早于该特性的旧包
            if ! grep -rl "${PROD_TRIAL_URL_MARKER}" "${DIST_DIR}/static/js" >/dev/null 2>&1; then
                err "生产构建复用的 dist 未烘焙生产 VITE_TRIAL_URL（疑似 UAT/旧产物）；请去掉 --skip-frontend 完整构建后再发版"
            fi
            log "  生产产物形态校验通过：dist 已烘焙 Trial URL"
            ;;
        *)
            # UAT 上下文：复用的 dist 不得含生产 Trial URL（deploy-uat 已先做强制重建，此处为最后一道闸）
            if grep -rl "${PROD_TRIAL_URL_MARKER}" "${DIST_DIR}/static/js" >/dev/null 2>&1; then
                err "UAT 构建试图复用含生产 Trial URL 的 dist（疑似生产产物）；请去掉 --skip-frontend 完整重建"
            fi
            log "  UAT 产物形态校验通过：dist 不含生产 Trial URL"
            ;;
    esac
else
    log "Step 2: Vue 前端构建 (--mode ${EDITION})..."
    cd "${PROJECT_ROOT}/ruoyi-ui"
    # 不允许隐式跳过：node_modules 缺失或 vite 构建失败都直接终止——
    # 否则会静默沿用旧 dist（edition.txt 可能恰好同线而通过后续校验），导致「显示成功却上传旧前端」。
    [ -d node_modules ] || err "ruoyi-ui/node_modules 不存在，无法构建前端。请先在 ruoyi-ui 执行 pnpm install；如确需保留现有 dist，请显式传 --skip-frontend"
    npx vite build --mode "${EDITION}" 2>&1 | tail -5 || err "Vite build (--mode ${EDITION}) 失败，终止；未改动/未上传任何前端产物"
    cd "${PROJECT_ROOT}"

    # 前端线别自检：edition.txt 必须与入参一致；standard 产物中不允许出现 rpa 插件 URL 痕迹
    DIST_EDITION=$(tr -d '[:space:]' < "${DIST_DIR}/edition.txt" 2>/dev/null || echo "")
    [ "${DIST_EDITION}" = "${EDITION}" ] || err "dist/edition.txt='${DIST_EDITION}' 与 --edition ${EDITION} 不一致，拒绝继续"
    log "  dist 线别自检通过: edition.txt=${DIST_EDITION}"
    if [ "${EDITION}" = "standard" ]; then
        if grep -rl "apms/ai/rpa" "${DIST_DIR}/static/js" >/dev/null 2>&1; then
            err "standard 前端产物中检出 AI 代码（apms/ai/rpa），构建隔离失败"
        fi
        log "  standard 零 AI 代码校验通过"
    fi
fi

# ===== Step 2.5: 同域演示站 trial（正式支线默认自动；与 Edition 无关，固定 AI 全量）=====
# trial 与正式 dist 物理隔离、零真实请求，构建失败按 fail-closed 终止整条发布，
# 应急热修可用 --skip-trial 显式跳过（目标环境 trial 保留旧版本）。
if [ "${SKIP_TRIAL}" -eq 0 ]; then
    build_trial_bundle
else
    warn "已指定 --skip-trial：本次不构建/不分发同域演示站，目标环境 trial 保留现有版本"
fi

if [ "${ONLY_BUILD}" -eq 1 ]; then
    log "✅ Build 完成 (--only-build)，产物位置："
    echo "  ${JAR_FILE}"
    echo "  ${PROJECT_ROOT}/ruoyi-ui/dist/"
    [ "${SKIP_TRIAL}" -eq 0 ] && echo "  ${TRIAL_DIR}/"
    exit 0
fi

# ===== Step 3: 准备上传目录 =====
log "Step 3: 上传到 ${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/"
ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" "mkdir -p ${REMOTE_DIR}/upload/patches"

# 3a. 上传 jar
scp "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${JAR_FILE}" "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/apms.jar" >/dev/null 2>&1

# 3b. 上传前端 dist
if [ -d "${PROJECT_ROOT}/ruoyi-ui/dist" ]; then
    ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" \
        "${REMOTE_USER}@${REMOTE_HOST}" \
        "rm -rf '${REMOTE_DIR}/upload/dist' && mkdir -p '${REMOTE_DIR}/upload/dist'"

    if command -v rsync >/dev/null 2>&1; then
        RSYNC_SSH="ssh"
        [ "${KNOWN_HOSTS_FILE:-}" = "/dev/null" ] && \
            RSYNC_SSH="ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no"

        if rsync -avz -e "${RSYNC_SSH}" \
            "${PROJECT_ROOT}/ruoyi-ui/dist/" \
            "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/dist/"; then
            log "  前端 rsync 完成"
        else
            warn "  rsync 失败，回退 scp"
            scp -r "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" \
                "${PROJECT_ROOT}/ruoyi-ui/dist/"* \
                "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/dist/"
        fi
    else
        scp -r "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" \
            "${PROJECT_ROOT}/ruoyi-ui/dist/"* \
            "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/dist/"
    fi
fi

# 3b-2. 上传同域演示站 dist-trial（与正式 dist 物理隔离，直传 nginx alias 目录，
# 不经 upload/dist 与远端 deploy.sh；--delete 只清理 trial-dist，绝不触碰正式 dist）。
# 走到这里的都是完整发布（--only-build 已在 Step 2.5 后退出）。
if [ "${SKIP_TRIAL}" -eq 0 ]; then
    [ -d "${TRIAL_DIR}" ] || err "trial 产物目录缺失：${TRIAL_DIR}（Step 2.5 构建应已生成）"
    REMOTE_TRIAL_DIR="${REMOTE_DIR}/frontend/trial-dist"
    log "Trial 分发：${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_TRIAL_DIR}/"
    ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" "mkdir -p '${REMOTE_TRIAL_DIR}'"
    RSYNC_SSH="ssh"
    [ "${KNOWN_HOSTS_FILE:-}" = "/dev/null" ] && \
        RSYNC_SSH="ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no"
    if rsync -avz --delete -e "${RSYNC_SSH}" \
        "${TRIAL_DIR}/" \
        "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_TRIAL_DIR}/"; then
        log "  trial 产物 rsync 完成"
    else
        err "trial rsync 失败，终止（正式发布一并中止；正式 dist 已传 upload 但远端尚未切流，重跑本脚本即可）"
    fi
fi

# 3c. 上传 deploy 配置文件（含 apms-backend.service，首次部署必须）
for f in apms-nginx.conf apms-backend.service; do
    if [ -f "${PROJECT_ROOT}/deploy/${f}" ]; then
        scp "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${PROJECT_ROOT}/deploy/${f}" "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/${f}" >/dev/null 2>&1
    fi
done

# 3d. 上传 TLS 证书与私钥（多域名，列表驱动）
# 安全约束：证书目录在 .gitignore 内（.trae/CA/），私钥只经 scp 直传，绝不入库。
# 每行格式：证书域名|本地 fullchain 路径|本地私钥路径
#   - pem/key 都在：必须传成功，否则中止（防止续签后新配置引用了服务器上不存在的证书）
#   - pem/key 都缺：仅告警跳过，服务器已有证书时常规发版不受影响；新机器首装会在远端
#     deploy.sh 的 nginx -t 处明确失败
#   - 只缺一个：残缺状态直接中止，杜绝半套证书上线
# manual 续签流程：替换本地 pem/key → 正常跑 build.sh，远端校验公私钥匹配并安装 reload。
# 新增域名：在数组里加一行，并在 apms-nginx.conf 增加引用该证书的 server 块。
# TLS_SOURCE 以远端 /etc/apms/env.conf 为持久配置；本机同名环境变量仅用于显式覆盖。
# manual（默认）：保持原有本地 .trae/CA 上传流程；
# letsencrypt：由服务器 Certbot deploy-hook 维护 /etc/nginx/ssl，禁止本地上传旧证书覆盖。
TLS_SOURCE="${TLS_SOURCE:-}"
if [ -z "${TLS_SOURCE}" ]; then
    # 文件缺失/加载失败/SSH 失败必须中止：若误回退 manual，可能上传旧证书并覆盖自动续签结果。
    if ! TLS_SOURCE="$(ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" \
        "if [ ! -f /etc/apms/env.conf ]; then exit 85; fi; . /etc/apms/env.conf >/dev/null 2>&1 || exit 86; printf '%s' \"\${TLS_SOURCE:-manual}\"" \
        2>/dev/null)"; then
        err "无法读取或加载远端 /etc/apms/env.conf；拒绝继续，避免误上传旧证书（如确认要手工证书，可显式 TLS_SOURCE=manual）"
    fi
    [ -n "${TLS_SOURCE}" ] || err "远端 TLS_SOURCE 为空；拒绝继续（可显式 TLS_SOURCE=manual 或 letsencrypt）"
fi
case "${TLS_SOURCE}" in
    manual|letsencrypt) ;;
    *) err "非法 TLS_SOURCE=${TLS_SOURCE}（只允许 manual|letsencrypt）" ;;
esac
log "TLS 证书来源：${TLS_SOURCE}"

SSL_CERT_SPECS=(
    "aoti.apms.top|${PROJECT_ROOT}/.trae/CA/aoti/aoti.apms.top.pem|${PROJECT_ROOT}/.trae/CA/aoti/aoti.apms.top.key"
    "www.apms.top|${PROJECT_ROOT}/.trae/CA/www/www.apms.top.pem|${PROJECT_ROOT}/.trae/CA/www/www.apms.top.key"
)
if [ "${TLS_SOURCE}" = "letsencrypt" ]; then
    log "  跳过 .trae/CA 上传：证书由服务器 Certbot 自动续签和部署"
fi
for spec in "${SSL_CERT_SPECS[@]}"; do
    if [ "${TLS_SOURCE}" = "letsencrypt" ]; then
        continue
    fi
    SSL_DOMAIN="${spec%%|*}"
    REST="${spec#*|}"
    SSL_LOCAL_PEM="${REST%%|*}"
    SSL_LOCAL_KEY="${REST#*|}"
    SSL_REMOTE_DIR="${REMOTE_DIR}/upload/ssl/${SSL_DOMAIN}"

    if [ ! -f "${SSL_LOCAL_PEM}" ] && [ ! -f "${SSL_LOCAL_KEY}" ]; then
        warn "  本地无 TLS 证书 ${SSL_DOMAIN}（${SSL_LOCAL_PEM}），跳过：依赖服务器现有证书；换新机器首装前必须先备齐"
        continue
    fi
    [ -f "${SSL_LOCAL_PEM}" ] || err "${SSL_DOMAIN} 只有私钥没有 fullchain（${SSL_LOCAL_PEM}），拒绝半套证书上线"
    [ -f "${SSL_LOCAL_KEY}" ] || err "${SSL_DOMAIN} 只有 fullchain 没有私钥（${SSL_LOCAL_KEY}），拒绝半套证书上线"

    log "  上传 TLS 证书 ${SSL_DOMAIN}..."
    ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" "mkdir -p '${SSL_REMOTE_DIR}'"
    scp "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${SSL_LOCAL_PEM}" \
        "${REMOTE_USER}@${REMOTE_HOST}:${SSL_REMOTE_DIR}/fullchain.pem" >/dev/null 2>&1 \
        || err "TLS 证书 ${SSL_DOMAIN}（fullchain）上传失败，已中止发布"
    scp "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${SSL_LOCAL_KEY}" \
        "${REMOTE_USER}@${REMOTE_HOST}:${SSL_REMOTE_DIR}/privkey.pem" >/dev/null 2>&1 \
        || err "TLS 私钥 ${SSL_DOMAIN}（privkey）上传失败，已中止发布"
    # 私钥暂存落地即收权，不等待远端 deploy
    ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" \
        "chmod 644 '${SSL_REMOTE_DIR}/fullchain.pem' && chmod 600 '${SSL_REMOTE_DIR}/privkey.pem'"
    log "  ${SSL_DOMAIN} 证书暂存完成（远端 deploy.sh 安装到 /etc/nginx/ssl/${SSL_DOMAIN}/）"
done

# 3e. 上传 patches（增量）
# 生产安全：patches 上传失败必须中止，防止"漏传 SQL patch 却照常发布"导致库结构落后于代码
if [ -d "${PROJECT_ROOT}/patches" ] && [ "$(ls -A "${PROJECT_ROOT}/patches/"*.sql 2>/dev/null | wc -l)" -gt 0 ]; then
    RSYNC_SSH="ssh"
    [ "${KNOWN_HOSTS_FILE:-}" = "/dev/null" ] && RSYNC_SSH="ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no"
    LOCAL_PATCH_CNT=$(ls "${PROJECT_ROOT}/patches/"*.sql 2>/dev/null | wc -l | tr -d '[:space:]')

    if rsync -az -e "${RSYNC_SSH}" "${PROJECT_ROOT}/patches/" \
        "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/patches/" >/dev/null 2>&1; then
        log "  patches rsync 完成"
    else
        warn "  rsync 失败/不可用，回退 scp..."
        scp -r "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${PROJECT_ROOT}/patches/"*.sql \
            "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/upload/patches/" >/dev/null 2>&1 \
            || err "patches 上传失败（rsync/scp 均失败），已中止发布以避免漏执行 SQL patch"
    fi

    # 远端校验：upload/patches 下 .sql 数量必须与本地一致，不一致立即中止
    REMOTE_PATCH_CNT=$(ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" \
        "ls ${REMOTE_DIR}/upload/patches/*.sql 2>/dev/null | wc -l" 2>/dev/null | tr -d '[:space:]')
    if [ "${REMOTE_PATCH_CNT:-0}" != "${LOCAL_PATCH_CNT}" ]; then
        err "patches 校验失败：本地 ${LOCAL_PATCH_CNT} 个，远端 ${REMOTE_PATCH_CNT:-?} 个，已中止发布"
    fi
    log "  patches 校验通过（远端 ${REMOTE_PATCH_CNT} / 本地 ${LOCAL_PATCH_CNT}）"
fi

log "  ✅ 上传完成"

# ===== Step 4: 远程执行 deploy.sh =====
log "Step 4: 远程执行 deploy.sh --version ${VERSION} --edition ${EDITION} ${DEPLOY_SKIP_ARGS}"
scp "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${PROJECT_ROOT}/deploy/deploy.sh" "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR}/deploy.sh" >/dev/null 2>&1

# 非 root 用户自动加 sudo（需要 NOPASSWD sudoers 配置）
REMOTE_SUDO=""
[ "${REMOTE_USER}" != "root" ] && REMOTE_SUDO="sudo"

# Edition 必须显式透传：否则远端可能按 env.conf 的旧线别启动，与本次构建的 dist 错配
ssh "${SSH_OPTS[@]+"${SSH_OPTS[@]}"}" "${REMOTE_USER}@${REMOTE_HOST}" \
    "${REMOTE_SUDO} bash ${REMOTE_DIR}/deploy.sh --version ${VERSION} --edition ${EDITION} --tls-source ${TLS_SOURCE} ${DEPLOY_SKIP_ARGS}"

echo ""
log "=========================================="
log "  ✅ 全流程完成 → ${VERSION} (edition=${EDITION})"
log "=========================================="
echo ""