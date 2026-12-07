#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# VibeRemote (vr) 阿里云零侵入构建与部署脚本
#   - 默认 --dry-run 只读自检（静态隔离断言 + Compose 语法校验 + 共存探针预检）
#   - 显式传 --apply 时执行：
#       1) 静态隔离硬断言 + Compose 校验
#       2) 发布前共存业务只读探活与非 vr 容器基线采样
#       3) 本机 docker buildx --platform linux/amd64 打包 vr/{hbbs,hbbr,api,nginx}
#          并生成 SHA-256 校验密封包（零源码上云）
#       4) 仅上传至 /opt/vr 并使用 `docker compose -p vr --env-file .env.prod up -d`
#       5) 验活 vr 内网 /ready==200、公网 /health==200、公网 /ready==404
#       6) 发布后共存业务与非 vr 容器零影响核验 + 输出脱敏台账留证提示
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=deploy/lib/isolation-guard.sh disable=SC1091
source "${SCRIPT_DIR}/lib/isolation-guard.sh"
vr_load_local_config "${SCRIPT_DIR}"

COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"
ENV_FILE="$(vr_resolve_path "${REPO_ROOT}" "${VR_ENV_FILE:-deploy/.env.prod}")"
ENV_EXAMPLE_FILE="${SCRIPT_DIR}/.env.prod.example"

ECS_HOST="${VR_ECS_HOST:-<ECS_IP>}"
ECS_USER="${VR_ECS_USER:-deploy}"
SSH_KEY="$(vr_resolve_path "${REPO_ROOT}" "${VR_SSH_KEY:-deploy/keys/vr_deploy_ed25519}")"
KNOWN_HOSTS_FILE="$(vr_resolve_path "${REPO_ROOT}" "${VR_KNOWN_HOSTS:-deploy/known_hosts.local}")"
BASE_DOMAIN="${VR_BASE_DOMAIN:-example.com}"
SUBDOMAIN_RR="${VR_SUBDOMAIN_RR:-vr}"
VR_FQDN="${VR_DOMAIN:-${SUBDOMAIN_RR}.${BASE_DOMAIN}}"
VR_HEALTH_URL="${VR_HEALTH_URL:-https://${VR_FQDN}:9443/health}"

MODE="dry-run"
SKIP_COHOSTED_PROBE=false
RELEASE_TAG="vr-$(date -u +%Y%m%dT%H%M%SZ)"
WORK_DIR=""

cleanup_artifacts() {
    if [[ -n "${WORK_DIR}" && -d "${WORK_DIR}" ]]; then
        rm -rf "${WORK_DIR}"
    fi
}
trap cleanup_artifacts EXIT

usage() {
    cat <<'EOF'
用法: ./deploy/deploy.sh [选项]

选项:
  --dry-run              仅执行静态隔离断言、Compose 校验与只读预检（默认，零副作用）
  --apply                执行本地 linux/amd64 交叉构建、SHA-256 上传与远端受控发布
  --tag <TAG>            显式指定本次发布的不可变镜像标签（默认: vr-YYYYMMDDTHHMMSSZ，禁止 latest）
  --skip-cohosted-probe  仅限 --dry-run 离线自检时跳过共存业务公网探活
  -h, --help             显示帮助信息

说明:
  回滚请使用独立脚本: ./deploy/rollback.sh --dry-run --to-tag <TAG>
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            MODE="dry-run"
            shift
            ;;
        --apply)
            MODE="apply"
            shift
            ;;
        --tag)
            [[ $# -ge 2 ]] || vr_log_fail "--tag 需要提供版本号参数"
            RELEASE_TAG="$2"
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

if [[ "${MODE}" == "apply" && "${SKIP_COHOSTED_PROBE}" == "true" ]]; then
    vr_log_fail "--skip-cohosted-probe 仅允许在 --dry-run 离线自检时使用，--apply 禁止跳过共存业务守护！"
fi

validate_compose_config() {
    if ! command -v docker >/dev/null 2>&1; then
        vr_log_warn "未检测到 docker CLI，跳过 docker compose config 校验。"
        return 0
    fi

    local check_env="${ENV_FILE}"
    local tmp_env=""
    if [[ ! -f "${check_env}" ]]; then
        if [[ "${MODE}" == "dry-run" ]]; then
            tmp_env="$(mktemp)"
            chmod 600 "${tmp_env}"
            cp "${ENV_EXAMPLE_FILE}" "${tmp_env}"
            check_env="${tmp_env}"
            vr_log_info "未检测到本地 deploy/.env.prod，dry-run 使用临时占位模板校验 Compose 配置。"
        else
            vr_log_fail "缺少生产配置文件: ${ENV_FILE}（请先运行 ./deploy/prepare-cloud.sh --apply）"
        fi
    fi

    # Compose v2 在 dry-run 下仅静态渲染校验（若 env_file .env.prod 尚不存在，用临时副本保证只读不落盘）
    local created_temp_prod=false
    if [[ "${MODE}" == "dry-run" && ! -f "${SCRIPT_DIR}/.env.prod" ]]; then
        # 通过临时工作目录复制 compose + 占位 .env.prod，绝不向仓库目录写入 .env.prod
        local tmp_dir
        tmp_dir="$(mktemp -d)"
        cp "${COMPOSE_FILE}" "${tmp_dir}/docker-compose.yml"
        cp "${check_env}" "${tmp_dir}/.env.prod"
        chmod 600 "${tmp_dir}/.env.prod"
        docker compose -p "${VR_COMPOSE_PROJECT}" -f "${tmp_dir}/docker-compose.yml" --env-file "${tmp_dir}/.env.prod" config -q \
            || { rm -rf "${tmp_dir}"; [[ -n "${tmp_env}" ]] && rm -f "${tmp_env}"; vr_log_fail "docker compose config 校验失败！"; }
        rm -rf "${tmp_dir}"
        created_temp_prod=true
    fi

    if [[ "${created_temp_prod}" == "false" ]]; then
        docker compose -p "${VR_COMPOSE_PROJECT}" -f "${COMPOSE_FILE}" --env-file "${check_env}" config -q \
            || { [[ -n "${tmp_env}" ]] && rm -f "${tmp_env}"; vr_log_fail "docker compose config 校验失败！"; }
    fi

    if [[ -n "${tmp_env}" ]]; then
        rm -f "${tmp_env}"
    fi
    vr_log_ok "docker compose config 静态渲染校验通过（project=${VR_COMPOSE_PROJECT}）。"
}

_read_env_prod_val() {
    local key="$1"
    local raw
    raw="$(grep -E "^${key}=" "${ENV_FILE}" | tail -n 1 | cut -d'=' -f2- || true)"
    raw="${raw%$'\r'}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    if [[ "${raw}" == \"*\" && "${raw}" == *\" ]]; then
        raw="${raw:1:${#raw}-2}"
    elif [[ "${raw}" == \'*\' && "${raw}" == *\' ]]; then
        raw="${raw:1:${#raw}-2}"
    fi
    printf '%s' "${raw}"
}

assert_env_prod_ready_for_apply() {
    [[ -f "${ENV_FILE}" ]] || vr_log_fail "缺少生产配置文件: ${ENV_FILE}"
    vr_assert_file_mode_0600 "${ENV_FILE}"

    local vr_env
    vr_env="$(_read_env_prod_val "VR_ENV")"
    if [[ "${vr_env}" != "prod" ]]; then
        vr_log_fail "${ENV_FILE} 中 VR_ENV 必须严格为 prod（当前: ${vr_env:-<空>}）！"
    fi

    local key val
    for key in VR_RELAY_HOST VR_RELAY_PUBLIC_KEY VR_DATABASE_URL VR_TOKEN_SECRET VR_DATA_ENCRYPTION_KEY; do
        val="$(_read_env_prod_val "${key}")"
        if vr_is_placeholder_value "${val}"; then
            vr_log_fail "${ENV_FILE} 中 ${key} 仍为空或占位符，请先填写真实生产值！"
        fi
    done

    local db_url db_url_lower f_yl f_c
    db_url="$(_read_env_prod_val "VR_DATABASE_URL")"
    if [[ "${db_url}" != postgresql* ]]; then
        vr_log_fail "${ENV_FILE} 中 VR_DATABASE_URL 必须以 postgresql 开头！"
    fi
    db_url_lower="$(printf '%s' "${db_url}" | tr '[:upper:]' '[:lower:]')"
    f_yl="yang""lao"
    f_c="c""it"
    if [[ "${db_url_lower}" == *"vr_dev"* || "${db_url_lower}" == *"${f_yl}"* || "${db_url_lower}" == *"${f_c}_prod"* ]]; then
        vr_log_fail "${ENV_FILE} 中 VR_DATABASE_URL 命中禁止库名（vr_dev 或共存项目生产库）！"
    fi

    local reg_mode
    reg_mode="$(_read_env_prod_val "VR_REGISTRATION_MODE")"
    case "${reg_mode}" in
        invite|open|closed) ;;
        *)
            vr_log_fail "${ENV_FILE} 中 VR_REGISTRATION_MODE 必须为 invite、open 或 closed（当前: ${reg_mode:-<空>}）！"
            ;;
    esac

    local dev_allowlist
    dev_allowlist="$(_read_env_prod_val "VR_DEV_SMS_ALLOWLIST_PHONES")"
    if [[ -n "${dev_allowlist}" ]]; then
        vr_log_fail "${ENV_FILE} 中 VR_DEV_SMS_ALLOWLIST_PHONES 在生产环境必须为空！"
    fi

    local sms_enabled_raw sms_enabled_lower
    sms_enabled_raw="$(_read_env_prod_val "VR_SMS_ENABLED")"
    sms_enabled_lower="$(printf '%s' "${sms_enabled_raw}" | tr '[:upper:]' '[:lower:]')"
    case "${sms_enabled_lower}" in
        ""|true|1|yes)
            for key in \
                VR_ALIYUN_ACCESS_KEY_ID \
                VR_ALIYUN_ACCESS_KEY_SECRET \
                VR_ALIYUN_SMS_SIGN_NAME \
                VR_ALIYUN_SMS_TPL_LOGIN \
                VR_ALIYUN_SMS_TPL_BIND \
                VR_ALIYUN_SMS_TPL_VERIFY; do
                val="$(_read_env_prod_val "${key}")"
                if vr_is_placeholder_value "${val}"; then
                    vr_log_fail "${ENV_FILE} 中已启用短信服务，${key} 仍为空或占位符！"
                fi
            done
            ;;
        false|0|no) ;;
        *)
            vr_log_fail "${ENV_FILE} 中 VR_SMS_ENABLED 必须为 true 或 false（当前: ${sms_enabled_raw}）！"
            ;;
    esac
}

main() {
    vr_assert_valid_image_tag "${RELEASE_TAG}"
    vr_assert_static_isolation "${SCRIPT_DIR}"
    vr_assert_local_secret_paths "${SCRIPT_DIR}" "${REPO_ROOT}"
    validate_compose_config

    if [[ "${MODE}" == "dry-run" ]]; then
        if [[ "${SKIP_COHOSTED_PROBE}" == "false" ]]; then
            vr_probe_cohosted_health "DRY-RUN" "dry-run"
        fi
        vr_log_info "发布计划（--apply 时执行）："
        vr_log_info "  - 目标目录: ${VR_DEPLOY_DIR} · Compose 项目: ${VR_COMPOSE_PROJECT} · 标签: ${RELEASE_TAG}"
        vr_log_info "  - 构建镜像: vr/hbbs:${RELEASE_TAG}, vr/hbbr:${RELEASE_TAG}, vr/api:${RELEASE_TAG}, vr/nginx:${RELEASE_TAG} (linux/amd64)"
        vr_log_info "  - 数据库迁移: docker compose -p ${VR_COMPOSE_PROJECT} -f ${VR_DEPLOY_DIR}/docker-compose.yml --env-file ${VR_DEPLOY_DIR}/.env.prod run --rm --no-deps api alembic -c /app/alembic.ini upgrade head"
        vr_log_info "  - 远端启动: docker compose -p ${VR_COMPOSE_PROJECT} -f ${VR_DEPLOY_DIR}/docker-compose.yml --env-file ${VR_DEPLOY_DIR}/.env.prod up -d --wait --remove-orphans"
        vr_log_ok "deploy.sh --dry-run 自检全部通过（0 构建、0 上传、0 远端变更）。"
        exit 0
    fi

    # --apply 前置强门禁
    vr_require_cmd docker
    vr_require_cmd ssh
    vr_require_cmd scp
    vr_require_cmd curl
    vr_require_cmd python3
    docker info >/dev/null 2>&1 || vr_log_fail "Docker daemon 未运行，请先启动 Docker Desktop。"

    vr_assert_no_placeholder_config VR_ECS_HOST VR_BASE_DOMAIN VR_DOMAIN
    assert_env_prod_ready_for_apply

    [[ -f "${SCRIPT_DIR}/api/Dockerfile" ]] \
        || vr_log_fail "缺少 ${SCRIPT_DIR}/api/Dockerfile（请先完成 Step 03 vr/api 实现后再执行 --apply）。"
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

    # 校验远端证书与 hbbs 密钥已就绪
    # shellcheck disable=SC2029
    ssh "${ssh_opts[@]}" "${remote}" \
        "test -s '${VR_DEPLOY_DIR}/certs/fullchain.pem' && test -s '${VR_DEPLOY_DIR}/certs/privkey.pem' && test -s '${VR_DEPLOY_DIR}/data/hbbs/id_ed25519'" \
        || vr_log_fail "远端 ${VR_DEPLOY_DIR}/certs/ 或 data/hbbs/id_ed25519 缺失！请先运行 ./deploy/prepare-cloud.sh --apply"

    # 1. 发布前双项目只读探活与非 vr 容器基线采样
    vr_probe_cohosted_health "PRE-DEPLOY" "apply"
    local non_vr_before non_vr_after
    non_vr_before="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"

    # 2. 本机交叉构建 linux/amd64 镜像并生成 SHA-256 密封包（零源码上云）
    WORK_DIR="$(mktemp -d)"
    vr_log_info "本地 buildx 交叉构建 linux/amd64 镜像（tag=${RELEASE_TAG}）..."

    local -a api_build_args=()
    if [[ -n "${VR_PIP_INDEX_URL:-}" ]]; then
        api_build_args+=(--build-arg "PIP_INDEX_URL=${VR_PIP_INDEX_URL}")
    fi

    docker buildx build --platform linux/amd64 --provenance=false --load \
        -t "vr/hbbs:${RELEASE_TAG}" "${SCRIPT_DIR}/hbbs"
    docker buildx build --platform linux/amd64 --provenance=false --load \
        -t "vr/hbbr:${RELEASE_TAG}" "${SCRIPT_DIR}/hbbr"
    docker buildx build --platform linux/amd64 --provenance=false --load \
        "${api_build_args[@]}" \
        -t "vr/api:${RELEASE_TAG}" "${SCRIPT_DIR}/api"
    docker buildx build --platform linux/amd64 --provenance=false --load \
        -t "vr/nginx:${RELEASE_TAG}" "${SCRIPT_DIR}/nginx"

    local bundle_file="${WORK_DIR}/vr-images-${RELEASE_TAG}.tar.gz"
    local sha_file="${WORK_DIR}/SHA256SUMS"
    vr_log_info "导出密封镜像包并计算 SHA-256..."
    docker save \
        "vr/hbbs:${RELEASE_TAG}" \
        "vr/hbbr:${RELEASE_TAG}" \
        "vr/api:${RELEASE_TAG}" \
        "vr/nginx:${RELEASE_TAG}" \
        | gzip -1 > "${bundle_file}"
    (cd "${WORK_DIR}" && vr_compute_sha256 "$(basename "${bundle_file}")" > "${sha_file}")

    # 生成带有本次 RELEASE_TAG 的暂存 env（0600，绝不留在 releases 目录）
    local staged_env="${WORK_DIR}/.env.prod"
    python3 - "${ENV_FILE}" "${staged_env}" "${RELEASE_TAG}" <<'PY'
import os, sys
src, dst, tag = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src, "r", encoding="utf-8") as f:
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
fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.writelines(out)
PY

    # 3. 上传密封包与编排文件至 /opt/vr/releases/<TAG>/
    local remote_release_dir="${VR_DEPLOY_DIR}/releases/${RELEASE_TAG}"
    vr_log_info "上传密封镜像包与编排文件至 ${VR_DEPLOY_DIR}..."
    # shellcheck disable=SC2029
    ssh "${ssh_opts[@]}" "${remote}" "mkdir -p '${remote_release_dir}' '${VR_DEPLOY_DIR}/certs' '${VR_DEPLOY_DIR}/data/hbbs' '${VR_DEPLOY_DIR}/data/api'"
    scp "${ssh_opts[@]}" "${bundle_file}" "${sha_file}" "${COMPOSE_FILE}" "${remote}:${remote_release_dir}/"
    # shellcheck disable=SC2029
    ssh "${ssh_opts[@]}" "${remote}" "umask 077 && cat > '${VR_DEPLOY_DIR}/.env.prod.tmp'" < "${staged_env}"

    # 4. 远端校验 SHA-256、加载镜像、原子更新 .env.prod 并仅启动 vr 项目
    vr_log_info "远端校验 SHA-256 并滚动启动 vr 服务栈..."
    ssh "${ssh_opts[@]}" "${remote}" bash -s -- "${VR_DEPLOY_DIR}" "${VR_COMPOSE_PROJECT}" "${RELEASE_TAG}" "${remote_release_dir}" <<'REMOTE'
set -euo pipefail
deploy_dir="$1"
project="$2"
release_tag="$3"
release_dir="$4"
trap 'rm -f "${deploy_dir}/.env.prod.tmp"' EXIT
cd "${release_dir}"
sha256sum -c SHA256SUMS
if [[ -f "${deploy_dir}/.env.prod" ]]; then
    prev_tag="$(grep -E '^VR_IMAGE_TAG=' "${deploy_dir}/.env.prod" | tail -n 1 | cut -d'=' -f2- | tr -d '[:space:]')"
    if [[ -n "${prev_tag}" && "${prev_tag}" != "${release_tag}" ]]; then
        printf '%s\n' "${prev_tag}" > "${deploy_dir}/.previous_tag"
    fi
fi
gunzip -c "vr-images-${release_tag}.tar.gz" | docker load
cp "${release_dir}/docker-compose.yml" "${deploy_dir}/docker-compose.yml"
chmod 600 "${deploy_dir}/.env.prod.tmp"
mv -f "${deploy_dir}/.env.prod.tmp" "${deploy_dir}/.env.prod"
cd "${deploy_dir}"
docker compose -p "${project}" -f "${deploy_dir}/docker-compose.yml" --env-file "${deploy_dir}/.env.prod" run -T --rm --no-deps api alembic -c /app/alembic.ini upgrade head </dev/null
docker compose -p "${project}" -f "${deploy_dir}/docker-compose.yml" --env-file "${deploy_dir}/.env.prod" up -d --wait --remove-orphans </dev/null
rm -f "${release_dir}/vr-images-${release_tag}.tar.gz"
REMOTE

    # 5. 发布后验活 vr 与共存项目零影响核验
    vr_verify_vr_endpoints "${remote}" "${VR_HEALTH_URL}" "${ssh_opts[@]}"
    vr_probe_cohosted_health "POST-DEPLOY" "apply"
    non_vr_after="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"
    vr_assert_non_vr_containers_unchanged "POST-DEPLOY" "${non_vr_before}" "${non_vr_after}"

    # 6. 输出脱敏台账留证提示
    local ts_utc
    ts_utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    vr_log_ok "发布完成（tag=${RELEASE_TAG}）。请将以下脱敏记录追加至 docs/viberemote/infra/deployment-log.md："
    # shellcheck disable=SC2016
    printf '  | %s | deploy | `%s` | vr /health=200 & /ready=404; 共存项目零变化 |\n' "${ts_utc}" "${RELEASE_TAG}"
}

main "$@"
