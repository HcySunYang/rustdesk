#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# VibeRemote (vr) TLS 证书独立同步与热重载脚本（供 acme.sh --reloadcmd 调用）
#   - 默认 --dry-run 只读核验（零副作用）
#   - 显式传 --apply 时，仅原子写入 /opt/vr/certs/{fullchain,privkey}.pem
#   - 仅当 vr 项目的 nginx 容器运行时热重载该容器（docker compose -p vr）
#   - 严禁触碰 80/443/8443 或宿主机其他项目的证书与容器
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=lib/isolation-guard.sh
source "${SCRIPT_DIR}/lib/isolation-guard.sh"
vr_load_local_config "${SCRIPT_DIR}"

BASE_DOMAIN="${VR_BASE_DOMAIN:-example.com}"
SUBDOMAIN_RR="${VR_SUBDOMAIN_RR:-vr}"
VR_FQDN="${VR_DOMAIN:-${SUBDOMAIN_RR}.${BASE_DOMAIN}}"
ACME_DIR="${VR_ACME_CERT_DIR:-${HOME}/.acme.sh/${VR_FQDN}_ecc}"

ECS_HOST="${VR_ECS_HOST:-<ECS_IP>}"
ECS_USER="${VR_ECS_USER:-deploy}"
SSH_KEY="$(vr_resolve_path "${REPO_ROOT}" "${VR_SSH_KEY:-deploy/keys/vr_deploy_ed25519}")"
KNOWN_HOSTS_FILE="$(vr_resolve_path "${REPO_ROOT}" "${VR_KNOWN_HOSTS:-deploy/known_hosts.local}")"

DRY_RUN=true

usage() {
    cat <<'EOF'
用法: ./deploy/deploy-cert-to-ecs.sh [选项]

选项:
  --dry-run    仅执行静态隔离断言与本地证书路径只读检查（默认，零副作用）
  --apply      原子推送证书至 /opt/vr/certs/ 并仅热重载 vr 项目 nginx 容器
  -h, --help   显示帮助信息
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=true; shift ;;
        --apply)   DRY_RUN=false; shift ;;
        -h|--help) usage; exit 0 ;;
        *)         echo "[FAIL] 未知参数: $1" >&2; usage >&2; exit 2 ;;
    esac
done

main() {
    vr_assert_static_isolation "${SCRIPT_DIR}"
    vr_assert_local_secret_paths "${SCRIPT_DIR}" "${REPO_ROOT}"

    local cert_file="${ACME_DIR}/fullchain.cer"
    local key_file="${ACME_DIR}/${VR_FQDN}.key"

    if [[ "${DRY_RUN}" == "true" ]]; then
        vr_log_info "=== VibeRemote (vr) 证书同步只读自检（--dry-run，零变更）==="
        if [[ -f "${cert_file}" ]]; then
            vr_log_ok "本地证书链已就绪: ${cert_file}"
        else
            vr_log_todo "本地证书链尚未生成: ${cert_file}"
        fi
        if [[ -f "${key_file}" ]]; then
            vr_log_ok "本地证书私钥已就绪: ${key_file}"
        else
            vr_log_todo "本地证书私钥尚未生成: ${key_file}"
        fi
        vr_log_info "目标路径锁定: ${VR_DEPLOY_DIR}/certs/{fullchain.pem,privkey.pem}"
        vr_log_info "重载作用域锁定: docker compose -p ${VR_COMPOSE_PROJECT} -f ${VR_DEPLOY_DIR}/docker-compose.yml exec -T nginx nginx -s reload"
        vr_log_ok "deploy-cert-to-ecs.sh --dry-run 自检完成（0 远端变更）。"
        exit 0
    fi

    vr_require_cmd ssh
    vr_require_cmd scp
    vr_require_cmd curl
    vr_assert_no_placeholder_config VR_ECS_HOST VR_BASE_DOMAIN VR_DOMAIN

    [[ -f "${cert_file}" ]] || vr_log_fail "证书链缺失: ${cert_file}"
    [[ -f "${key_file}" ]] || vr_log_fail "证书私钥缺失: ${key_file}"
    [[ -f "${SSH_KEY}" ]] || vr_log_fail "部署私钥缺失: ${SSH_KEY}"
    [[ -s "${KNOWN_HOSTS_FILE}" ]] || vr_log_fail "known_hosts 缺失: ${KNOWN_HOSTS_FILE}"

    chmod 600 "${key_file}"

    local -a ssh_opts=(
        -i "${SSH_KEY}"
        -o "StrictHostKeyChecking=yes"
        -o "UserKnownHostsFile=${KNOWN_HOSTS_FILE}"
        -o "IdentitiesOnly=yes"
        -o "ConnectTimeout=10"
    )
    local remote="${ECS_USER}@${ECS_HOST}"

    vr_probe_cohosted_health "PRE-CERT-SYNC" "apply"
    local non_vr_before non_vr_after
    non_vr_before="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"

    # shellcheck disable=SC2029
    ssh "${ssh_opts[@]}" "${remote}" "mkdir -p '${VR_DEPLOY_DIR}/certs'"
    scp "${ssh_opts[@]}" "${cert_file}" "${remote}:${VR_DEPLOY_DIR}/certs/fullchain.pem.tmp"
    scp "${ssh_opts[@]}" -p "${key_file}" "${remote}:${VR_DEPLOY_DIR}/certs/privkey.pem.tmp"

    ssh "${ssh_opts[@]}" "${remote}" bash -s -- "${VR_DEPLOY_DIR}" "${VR_COMPOSE_PROJECT}" <<'REMOTE'
set -euo pipefail
deploy_dir="$1"
project="$2"
chmod 644 "${deploy_dir}/certs/fullchain.pem.tmp"
chmod 600 "${deploy_dir}/certs/privkey.pem.tmp"
mv -f "${deploy_dir}/certs/fullchain.pem.tmp" "${deploy_dir}/certs/fullchain.pem"
mv -f "${deploy_dir}/certs/privkey.pem.tmp" "${deploy_dir}/certs/privkey.pem"
if [[ -f "${deploy_dir}/docker-compose.yml" && -f "${deploy_dir}/.env.prod" ]] \
    && docker compose -p "${project}" -f "${deploy_dir}/docker-compose.yml" --env-file "${deploy_dir}/.env.prod" ps --status running --services 2>/dev/null | grep -qx 'nginx'; then
    docker compose -p "${project}" -f "${deploy_dir}/docker-compose.yml" --env-file "${deploy_dir}/.env.prod" exec -T nginx nginx -t
    docker compose -p "${project}" -f "${deploy_dir}/docker-compose.yml" --env-file "${deploy_dir}/.env.prod" exec -T nginx nginx -s reload
    echo '[INFO] vr/nginx 已热重载最新证书。'
else
    echo "[INFO] 证书已落盘 ${deploy_dir}/certs/（vr/nginx 尚未运行，首次 deploy 时自动加载）。"
fi
REMOTE

    non_vr_after="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"
    vr_assert_non_vr_containers_unchanged "POST-CERT-SYNC" "${non_vr_before}" "${non_vr_after}"
    vr_probe_cohosted_health "POST-CERT-SYNC" "apply"

    vr_log_ok "${VR_FQDN} 证书已安全同步至 ${VR_DEPLOY_DIR}/certs/（共存项目零变化）。"
}

main "$@"
