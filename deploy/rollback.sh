#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# VibeRemote (vr) 阿里云零侵入定向回滚脚本
#   - 默认 --dry-run 只读自检（静态隔离断言 + 目标 Tag 合法性校验 + 共存探针预检）
#   - 显式传 --apply --to-tag <TAG> 时执行：
#       1) 静态隔离硬断言
#       2) 回滚前共存业务只读探活与非 vr 容器基线采样
#       3) 校验目标 TAG 对应的 4 个 vr/* 镜像均存在于远端宿主机
#       4) 若存在 releases/<TAG>/docker-compose.yml 则同步恢复，原子切换 /opt/vr/.env.prod 中的 VR_IMAGE_TAG 并重启 docker compose -p vr
#       5) 验活 vr 内网 /ready==200、公网 /health==200、公网 /ready==404
#       6) 回滚后共存业务与非 vr 容器零影响核验 + 输出脱敏留证提示
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=lib/isolation-guard.sh
source "${SCRIPT_DIR}/lib/isolation-guard.sh"
vr_load_local_config "${SCRIPT_DIR}"

ECS_HOST="${VR_ECS_HOST:-<ECS_IP>}"
ECS_USER="${VR_ECS_USER:-deploy}"
SSH_KEY="$(vr_resolve_path "${REPO_ROOT}" "${VR_SSH_KEY:-deploy/keys/vr_deploy_ed25519}")"
KNOWN_HOSTS_FILE="$(vr_resolve_path "${REPO_ROOT}" "${VR_KNOWN_HOSTS:-deploy/known_hosts.local}")"
BASE_DOMAIN="${VR_BASE_DOMAIN:-example.com}"
SUBDOMAIN_RR="${VR_SUBDOMAIN_RR:-vr}"
VR_FQDN="${VR_DOMAIN:-${SUBDOMAIN_RR}.${BASE_DOMAIN}}"
VR_HEALTH_URL="${VR_HEALTH_URL:-https://${VR_FQDN}:9443/health}"

DRY_RUN=true
SKIP_COHOSTED_PROBE=false
TARGET_TAG=""

usage() {
    cat <<'EOF'
用法: ./deploy/rollback.sh --to-tag <TAG> [选项]

选项:
  --to-tag <TAG>         目标回滚镜像版本标签（必需，禁止 latest）
  --dry-run              仅执行静态隔离断言、标签校验与只读预检（默认，零副作用）
  --apply                执行远端 vr 服务栈定向回滚与双项目零影响校验
  --skip-cohosted-probe  仅限 --dry-run 离线自检时跳过共存业务公网探活
  -h, --help             显示帮助信息
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --apply)
            DRY_RUN=false
            shift
            ;;
        --to-tag)
            [[ $# -ge 2 ]] || vr_log_fail "--to-tag 需要提供版本标签参数"
            TARGET_TAG="$2"
            shift 2
            ;;
        --skip-cohosted-probe)
            SKIP_COHOSTED_PROBE=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "[FAIL] 未知参数: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ "${DRY_RUN}" == "false" && "${SKIP_COHOSTED_PROBE}" == "true" ]]; then
    vr_log_fail "--skip-cohosted-probe 仅允许在 --dry-run 离线自检时使用，--apply 禁止跳过共存业务守护！"
fi

main() {
    vr_assert_valid_image_tag "${TARGET_TAG}"
    vr_assert_static_isolation "${SCRIPT_DIR}"
    vr_assert_local_secret_paths "${SCRIPT_DIR}" "${REPO_ROOT}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        if [[ "${SKIP_COHOSTED_PROBE}" == "false" ]]; then
            vr_probe_cohosted_health "DRY-RUN" "dry-run"
        fi
        vr_log_info "回滚计划（--apply 时执行）："
        vr_log_info "  - 目标目录: ${VR_DEPLOY_DIR} · Compose 项目: ${VR_COMPOSE_PROJECT}"
        vr_log_info "  - 目标标签: ${TARGET_TAG}（校验 vr/{hbbs,hbbr,api,nginx}:${TARGET_TAG} 均存在）"
        vr_log_info "  - 执行命令: docker compose -p ${VR_COMPOSE_PROJECT} -f ${VR_DEPLOY_DIR}/docker-compose.yml --env-file ${VR_DEPLOY_DIR}/.env.prod up -d --wait --remove-orphans"
        vr_log_ok "rollback.sh --dry-run 自检全部通过（0 远端变更）。"
        exit 0
    fi

    vr_require_cmd ssh
    vr_require_cmd curl
    vr_assert_no_placeholder_config VR_ECS_HOST VR_BASE_DOMAIN VR_DOMAIN
    [[ -f "${SSH_KEY}" ]] || vr_log_fail "缺少部署私钥: ${SSH_KEY}"
    [[ -s "${KNOWN_HOSTS_FILE}" ]] || vr_log_fail "缺少带外核验 known_hosts: ${KNOWN_HOSTS_FILE}"

    local -a ssh_opts=(
        -i "${SSH_KEY}"
        -o "StrictHostKeyChecking=yes"
        -o "UserKnownHostsFile=${KNOWN_HOSTS_FILE}"
        -o "IdentitiesOnly=yes"
        -o "ConnectTimeout=10"
    )
    local remote="${ECS_USER}@${ECS_HOST}"

    # 1. 回滚前双项目只读探活与非 vr 容器基线采样
    vr_probe_cohosted_health "PRE-ROLLBACK" "apply"
    local non_vr_before non_vr_after
    non_vr_before="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"

    # 2. 远端确认目标镜像全部存在、原子更新 VR_IMAGE_TAG 并仅重启 vr 项目
    vr_log_info "远端执行 vr 服务栈回滚至 tag=${TARGET_TAG}..."
    ssh "${ssh_opts[@]}" "${remote}" bash -s -- "${VR_DEPLOY_DIR}" "${VR_COMPOSE_PROJECT}" "${TARGET_TAG}" <<'REMOTE'
set -euo pipefail
deploy_dir="$1"
project="$2"
target_tag="$3"
for svc in hbbs hbbr api nginx; do
    docker image inspect "vr/${svc}:${target_tag}" >/dev/null 2>&1 \
        || { echo "[FAIL] 远端缺少回滚镜像: vr/${svc}:${target_tag}" >&2; exit 1; }
done
if [[ -f "${deploy_dir}/releases/${target_tag}/docker-compose.yml" ]]; then
    cp "${deploy_dir}/releases/${target_tag}/docker-compose.yml" "${deploy_dir}/docker-compose.yml"
    echo "[INFO] 已恢复归档编排文件: ${deploy_dir}/releases/${target_tag}/docker-compose.yml"
fi
test -f "${deploy_dir}/docker-compose.yml" || { echo "[FAIL] 缺少 ${deploy_dir}/docker-compose.yml" >&2; exit 1; }
test -f "${deploy_dir}/.env.prod" || { echo "[FAIL] 缺少 ${deploy_dir}/.env.prod" >&2; exit 1; }
python3 - "${deploy_dir}/.env.prod" "${target_tag}" <<'PY'
import os, sys
env_path, tag = sys.argv[1], sys.argv[2]
with open(env_path, "r", encoding="utf-8") as f:
    lines = f.readlines()
out = []
replaced = False
for line in lines:
    if line.startswith("VR_IMAGE_TAG="):
        out.append(f"VR_IMAGE_TAG={tag}\n")
        replaced = True
    else:
        out.append(line)
if not replaced:
    out.insert(0, f"VR_IMAGE_TAG={tag}\n")
tmp = env_path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.writelines(out)
os.replace(tmp, env_path)
PY
cd "${deploy_dir}"
docker compose -p "${project}" -f "${deploy_dir}/docker-compose.yml" --env-file "${deploy_dir}/.env.prod" up -d --wait --remove-orphans
REMOTE

    # 3. 回滚后验活 vr 与共存项目零影响核验
    vr_verify_vr_endpoints "${remote}" "${VR_HEALTH_URL}" "${ssh_opts[@]}"
    vr_probe_cohosted_health "POST-ROLLBACK" "apply"
    non_vr_after="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"
    vr_assert_non_vr_containers_unchanged "POST-ROLLBACK" "${non_vr_before}" "${non_vr_after}"

    local ts_utc
    ts_utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    vr_log_ok "回滚完成（to-tag=${TARGET_TAG}）。请将以下脱敏记录追加至 docs/viberemote/infra/deployment-log.md："
    # shellcheck disable=SC2016
    printf '  | %s | rollback | `%s` | vr /health=200 & /ready=404; 共存项目零变化 |\n' "${ts_utc}" "${TARGET_TAG}"
}

main "$@"
