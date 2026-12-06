#!/usr/bin/env bash
# ==============================================================================
# VibeRemote (vr) 共享隔离护栏与双项目只读守护库
#   - 强制硬锁定 /opt/vr、Compose 项目 vr、子网 172.32.0.0/16、端口 9443 & 21115–21117
#   - 严禁触碰同机共存生产项目（路径、容器、端口、网段、数据库）
#   - 兼容「共享阿里云 ECS（双项目只读基线守护）」与「全新独立轻量节点（0->0 通过）」
#   - 仅作为 library 被 deploy/*.sh source，不单独执行写操作
# ==============================================================================

# 防止重复 source
if [[ -n "${VR_ISOLATION_GUARD_LOADED:-}" ]]; then
    return 0
fi
VR_ISOLATION_GUARD_LOADED=1

# 强制锁定隔离常量（绝不允许外部配置覆盖）
readonly VR_DEPLOY_DIR="/opt/vr"
readonly VR_COMPOSE_PROJECT="vr"
readonly VR_EXPECTED_SUBDOMAIN_RR="vr"
readonly VR_MAX_TOTAL_MEM_MIB=576

vr_log_info() { printf '[INFO] %s\n' "$*"; }
vr_log_ok()   { printf '[ OK ] %s\n' "$*"; }
vr_log_warn() { printf '[WARN] %s\n' "$*"; }
vr_log_todo() { printf '[TODO] %s\n' "$*"; }
vr_log_fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

vr_require_cmd() {
    command -v "$1" >/dev/null 2>&1 || vr_log_fail "缺少必需命令: $1"
}

vr_resolve_path() {
    local repo_root="$1"
    local p="$2"
    if [[ -z "${p}" ]]; then
        printf ''
    elif [[ "${p}" == /* ]]; then
        printf '%s' "${p}"
    else
        printf '%s/%s' "${repo_root}" "${p}"
    fi
}

vr_compute_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        shasum -a 256 "$@"
    fi
}

vr_file_mode() {
    local f="$1"
    if stat -f '%Lp' "${f}" >/dev/null 2>&1; then
        stat -f '%Lp' "${f}"
    else
        stat -c '%a' "${f}"
    fi
}

vr_assert_file_mode_0600() {
    local f="$1"
    [[ -f "${f}" ]] || return 0
    local mode
    mode="$(vr_file_mode "${f}")"
    if [[ "${mode}" != "600" && "${mode}" != "400" ]]; then
        vr_log_fail "敏感文件权限过宽（必须为 0600 或 0400）: ${f}（当前 ${mode}），请执行: chmod 600 '${f}'"
    fi
}

vr_load_local_config() {
    local deploy_dir="$1"
    local cfg_file="${VR_CONFIG_FILE:-${deploy_dir}/config.local.env}"
    if [[ -f "${cfg_file}" ]]; then
        vr_assert_file_mode_0600 "${cfg_file}"
        # shellcheck disable=SC1090
        source "${cfg_file}"
        export VR_LOCAL_CONFIG_LOADED=true
    else
        export VR_LOCAL_CONFIG_LOADED=false
    fi
}

vr_is_placeholder_value() {
    local val="${1:-}"
    if [[ -z "${val}" ]]; then
        return 0
    fi
    case "${val}" in
        *"<"*">"*|*"example.com"*|*"EXAMPLE.COM"*)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

vr_assert_no_placeholder_config() {
    local name val
    for name in "$@"; do
        val="${!name:-}"
        if vr_is_placeholder_value "${val}"; then
            vr_log_fail "配置项 ${name} 仍为空或占位符，请先在 deploy/config.local.env（0600）或 deploy/.env.prod（0600）中填写真实值。"
        fi
    done
}

vr_assert_valid_image_tag() {
    local tag="${1:-}"
    if [[ -z "${tag}" ]]; then
        vr_log_fail "镜像标签不能为空。"
    fi
    if [[ "${tag}" == "latest" ]]; then
        vr_log_fail "严禁使用 latest 标签，必须指定可回滚版本标签（如 v0.1.0 或 vr-YYYYMMDDTHHMMSSZ）。"
    fi
    if ! printf '%s' "${tag}" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'; then
        vr_log_fail "镜像标签格式非法: ${tag}（仅允许字母、数字、点、下划线、连字符）"
    fi
}

vr_assert_local_secret_paths() {
    local deploy_dir="$1"
    local repo_root="$2"

    # 分片构造他项目特征词，避免被自身静态扫描误伤
    local p_yl="yang""lao"
    local p_cit_dir="/opt/""cit"
    local p_cit_key="cit""_deploy"
    local p_sn="Sunny""Nest"
    local p_yl_dir="/opt/${p_yl}"

    local cfg_file="${VR_CONFIG_FILE:-${deploy_dir}/config.local.env}"
    local env_file
    env_file="$(vr_resolve_path "${repo_root}" "${VR_ENV_FILE:-deploy/.env.prod}")"
    local ssh_key
    ssh_key="$(vr_resolve_path "${repo_root}" "${VR_SSH_KEY:-deploy/keys/vr_deploy_ed25519}")"
    local known_hosts
    known_hosts="$(vr_resolve_path "${repo_root}" "${VR_KNOWN_HOSTS:-deploy/known_hosts.local}")"

    local p
    for p in "${cfg_file}" "${env_file}" "${ssh_key}" "${known_hosts}"; do
        if printf '%s' "${p}" | grep -Eqi "${p_yl_dir}|${p_cit_dir}|${p_yl}|${p_cit_key}|${p_sn}"; then
            vr_log_fail "本地凭据路径指向禁止的他项目路径: ${p}"
        fi
    done

    vr_assert_file_mode_0600 "${cfg_file}"
    vr_assert_file_mode_0600 "${env_file}"
    vr_assert_file_mode_0600 "${ssh_key}"
}

vr_assert_static_isolation() {
    local deploy_dir="$1"
    local compose_file="${deploy_dir}/docker-compose.yml"
    local nginx_conf="${deploy_dir}/nginx/nginx.conf"

    vr_log_info "执行 VibeRemote (vr) 静态隔离硬断言..."

    # 1. 硬锁定命名空间常量
    [[ "${VR_DEPLOY_DIR}" == "/opt/vr" ]] \
        || vr_log_fail "VR_DEPLOY_DIR 必须严格等于 /opt/vr，当前: ${VR_DEPLOY_DIR}"
    [[ "${VR_COMPOSE_PROJECT}" == "vr" ]] \
        || vr_log_fail "VR_COMPOSE_PROJECT 必须严格等于 vr，当前: ${VR_COMPOSE_PROJECT}"
    if [[ -n "${VR_SUBDOMAIN_RR:-}" && "${VR_SUBDOMAIN_RR}" != "${VR_EXPECTED_SUBDOMAIN_RR}" ]]; then
        vr_log_fail "VR_SUBDOMAIN_RR 必须严格等于 ${VR_EXPECTED_SUBDOMAIN_RR}，当前: ${VR_SUBDOMAIN_RR}"
    fi

    # 分片构造禁止引用的共存项目特征词，确保本护栏文件自身不触发误报
    local f_yl="yang""lao"
    local f_cit="c""it"
    local f_album="album""studio_app"
    local f_subnet_yl='172\.28\.'
    local f_subnet_cit='172\.30\.'
    local forbidden_project_re="(/opt/${f_yl}|/opt/${f_cit}|${f_yl}_prod|${f_cit}_prod|${f_album}|${f_cit}_app|${f_yl}/|${f_cit}/)"

    # 2. 校验 deploy/docker-compose.yml
    [[ -f "${compose_file}" ]] || vr_log_fail "缺少编排文件: ${compose_file}"

    grep -Eq '^[[:space:]]*name:[[:space:]]*vr[[:space:]]*$' "${compose_file}" \
        || vr_log_fail "docker-compose.yml 必须声明 name: vr"

    if grep -Eq '(["'\''[:space:]]|^)(80|443|8443):' "${compose_file}"; then
        vr_log_fail "docker-compose.yml 严禁映射 80 / 443 / 8443 宿主机端口！"
    fi
    if grep -Eq "(${f_subnet_yl}|${f_subnet_cit})" "${compose_file}"; then
        vr_log_fail "docker-compose.yml 严禁引用 172.28.* 或 172.30.* 网段！"
    fi
    if grep -Eqi "${forbidden_project_re}" "${compose_file}"; then
        vr_log_fail "docker-compose.yml 检测到禁止的共存项目引用！"
    fi
    if grep -Eq ':latest([[:space:]"'\'']|$)' "${compose_file}"; then
        vr_log_fail "docker-compose.yml 严禁使用 :latest 镜像标签！"
    fi

    local req_pattern
    for req_pattern in '"9443:9443/tcp"' '"21115:21115/tcp"' '"21116:21116/tcp"' '"21116:21116/udp"' '"21117:21117/tcp"' '172.32.0.0/16' 'driver: json-file' 'max-size:' 'max-file:'; do
        grep -Fq "${req_pattern}" "${compose_file}" \
            || vr_log_fail "docker-compose.yml 缺少必需声明: ${req_pattern}"
    done

    # 校验 hbbs / hbbr 均启用 -k 验签，且 hbbr 不挂载只读密钥目录
    grep -Eq '"hbbs".*"-k",[[:space:]]*"_"' "${compose_file}" \
        || vr_log_fail "docker-compose.yml 中 hbbs 必须启用 -k _ 强制公钥验签！"
    grep -Eq '"hbbr".*"-k",[[:space:]]*"\$\{VR_RELAY_PUBLIC_KEY' "${compose_file}" \
        || vr_log_fail "docker-compose.yml 中 hbbr 必须通过 -k \${VR_RELAY_PUBLIC_KEY:?required} 强制公钥验签！"
    if grep -Eq '\./data/hbbs:.*:ro' "${compose_file}"; then
        vr_log_fail "docker-compose.yml 严禁将 ./data/hbbs 以 :ro 只读挂载给 hbbr！"
    fi

    # 校验四容器总内存硬上限 <= 576m
    local total_mem_mib
    total_mem_mib="$(awk '
        /^[[:space:]]*mem_limit:[[:space:]]*/ {
            val = $2
            gsub(/["'\'']/, "", val)
            if (val ~ /[gG]$/) {
                sub(/[gG]$/, "", val)
                sum += val * 1024
            } else if (val ~ /[mM]$/) {
                sub(/[mM]$/, "", val)
                sum += val
            } else {
                sum += 999999
            }
            count++
        }
        END {
            if (count < 4) {
                print -1
            } else {
                printf "%d", sum
            }
        }
    ' "${compose_file}")"
    if [[ "${total_mem_mib}" -lt 1 || "${total_mem_mib}" -gt "${VR_MAX_TOTAL_MEM_MIB}" ]]; then
        vr_log_fail "docker-compose.yml 总内存上限校验失败（须 4 服务均设 mem_limit 且总和 <= ${VR_MAX_TOTAL_MEM_MIB}m，当前: ${total_mem_mib}m）"
    fi

    # 3. 校验 deploy/nginx/nginx.conf
    [[ -f "${nginx_conf}" ]] || vr_log_fail "缺少 Nginx 配置: ${nginx_conf}"
    if grep -Eq '^[[:space:]]*listen[[:space:]]+(80|443|8443)([[:space:];]|$)' "${nginx_conf}"; then
        vr_log_fail "nginx.conf 严禁监听 80 / 443 / 8443 端口！"
    fi
    if grep -Eq "(${f_subnet_yl}|${f_subnet_cit})" "${nginx_conf}"; then
        vr_log_fail "nginx.conf 严禁引用 172.28.* 或 172.30.* 网段！"
    fi
    if grep -Eqi "${forbidden_project_re}" "${nginx_conf}"; then
        vr_log_fail "nginx.conf 检测到禁止的共存项目引用！"
    fi
    grep -Eq '^[[:space:]]*listen[[:space:]]+9443[[:space:]]+ssl;' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须监听 9443 ssl;"
    grep -Fq 'server_tokens off;' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须开启 server_tokens off;"
    grep -Fq 'location = /ready' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须显式配置 location = /ready 返回 404"
    grep -Fq 'location = /health' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须配置 location = /health"
    grep -Fq 'location = /ws/id' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须配置 location = /ws/id"
    grep -Fq 'location = /ws/relay' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须配置 location = /ws/relay"
    grep -Fq 'location /api/' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须配置 location /api/"
    grep -Fq 'proxy_read_timeout 180s;' "${nginx_conf}" \
        || vr_log_fail "nginx.conf WebSocket 代理必须配置 proxy_read_timeout 180s;"
    grep -Fq 'proxy_buffering off;' "${nginx_conf}" \
        || vr_log_fail "nginx.conf WebSocket 代理必须配置 proxy_buffering off;"
    # shellcheck disable=SC2016
    grep -Fq 'proxy_set_header X-Real-IP $remote_addr;' "${nginx_conf}" \
        || vr_log_fail "nginx.conf 必须显式覆写 proxy_set_header X-Real-IP \$remote_addr;"

    # 4. 校验 Dockerfile 禁止 :latest
    local df
    for df in "${deploy_dir}/hbbs/Dockerfile" "${deploy_dir}/hbbr/Dockerfile" "${deploy_dir}/api/Dockerfile" "${deploy_dir}/nginx/Dockerfile"; do
        [[ -f "${df}" ]] || vr_log_fail "缺少 Dockerfile: ${df}"
        if grep -Eq '^[[:space:]]*FROM[[:space:]]+.*:latest([[:space:]]|$)' "${df}"; then
            vr_log_fail "Dockerfile 严禁使用 :latest 基础镜像: ${df}"
        fi
    done

    # 5. 校验所有 deploy 脚本不含无项目过滤的 docker prune，且非护栏脚本不含共存项目写引用
    local banned_prune_sys="docker ""system"" prune"
    local banned_prune_net="docker ""network"" prune"
    local banned_prune_vol="docker ""volume"" prune"
    local sh_file
    while IFS= read -r sh_file; do
        if grep -Fq "${banned_prune_sys}" "${sh_file}" \
            || grep -Fq "${banned_prune_net}" "${sh_file}" \
            || grep -Fq "${banned_prune_vol}" "${sh_file}"; then
            vr_log_fail "脚本严禁包含无过滤全局 docker prune 命令: ${sh_file}"
        fi
        if [[ "$(basename "${sh_file}")" != "isolation-guard.sh" ]]; then
            if grep -Eqi "${forbidden_project_re}" "${sh_file}"; then
                vr_log_fail "脚本检测到禁止的共存项目路径/库引用: ${sh_file}"
            fi
        fi
    done < <(find "${deploy_dir}" -maxdepth 2 -type f -name '*.sh' | sort)

    vr_log_ok "静态隔离硬断言全部通过（/opt/vr · 项目 vr · 网桥 172.32.0.0/16 · 总内存 ${total_mem_mib}m/${VR_MAX_TOTAL_MEM_MIB}m · 0 禁碰项）。"
}

vr_probe_cohosted_health() {
    local phase="$1"
    local mode="${2:-apply}"
    local probes_csv="${VR_COHOSTED_PROBES:-}"

    if [[ -z "${probes_csv}" ]]; then
        vr_log_info "[${phase}] 未配置 VR_COHOSTED_PROBES（独立轻量节点模式），跳过共存业务公网探活。"
        return 0
    fi

    local old_ifs="${IFS}"
    IFS=','
    local -a probes=()
    read -r -a probes <<< "${probes_csv}"
    IFS="${old_ifs}"

    local raw_url url code
    for raw_url in "${probes[@]}"; do
        url="$(printf '%s' "${raw_url}" | tr -d '[:space:]')"
        [[ -n "${url}" ]] || continue

        if vr_is_placeholder_value "${url}"; then
            if [[ "${mode}" == "dry-run" ]]; then
                vr_log_todo "[${phase}] 共存业务只读探针当前为占位地址（${url}），填写真实 deploy/config.local.env 后将自动执行 HTTP 200 校验。"
                continue
            else
                vr_log_fail "[${phase}] VR_COHOSTED_PROBES 包含占位地址（${url}）；若为独立节点请置空 VR_COHOSTED_PROBES=\"\"，若为共享机请填写真实 /health 地址。"
            fi
        fi

        code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "${url}" 2>/dev/null || printf '000')"
        if [[ "${code}" != "200" ]]; then
            vr_log_fail "[${phase}] 共存生产业务只读探活失败（HTTP ${code}）: ${url}，立即中止！"
        fi
        vr_log_ok "[${phase}] 共存生产业务只读探活通过（HTTP 200）: ${url}"
    done
}

# 对目标宿主机上全部「非 vr」运行中容器采样只读基线（Name|Image|StartedAt）
#   - 共享宿主机上自动完整覆盖同机全部共存生产项目（YangLao、SunnyNest/CIT 及其他业务）
#   - 独立全新节点上无共存容器时返回空串，前后 0 -> 0 同样校验通过
vr_snapshot_non_vr_containers() {
    local ssh_remote="$1"
    shift
    local -a ssh_opts=("$@")

    ssh "${ssh_opts[@]}" "${ssh_remote}" 'bash -s' <<'REMOTE'
set -euo pipefail
ids="$(docker ps --format '{{.ID}} {{.Label "com.docker.compose.project"}}' 2>/dev/null | awk '$2 != "vr" {print $1}')"
if [ -n "${ids}" ]; then
    # shellcheck disable=SC2086
    docker inspect --format '{{.Name}}|{{.Image}}|{{.State.StartedAt}}' ${ids} | sort
fi
REMOTE
}

vr_assert_non_vr_containers_unchanged() {
    local phase="$1"
    local before="$2"
    local after="$3"

    local count_before=0
    local count_after=0
    if [[ -n "${before}" ]]; then
        count_before="$(printf '%s\n' "${before}" | wc -l | tr -d '[:space:]')"
    fi
    if [[ -n "${after}" ]]; then
        count_after="$(printf '%s\n' "${after}" | wc -l | tr -d '[:space:]')"
    fi

    if [[ "${before}" != "${after}" ]]; then
        vr_log_fail "[${phase}] 检测到宿主机非 vr 容器基线发生变化（before=${count_before}, after=${count_after}），请立即人工核查！"
    fi
    vr_log_ok "[${phase}] 宿主机非 vr 容器基线 100% 零变化（观察到 ${count_before} -> ${count_after} 个共存容器）。"
}

vr_verify_vr_endpoints() {
    local ssh_remote="$1"
    local health_url="$2"
    shift 2
    local -a ssh_opts=("$@")
    local ready_public_url="${health_url%/health}/ready"

    vr_log_info "校验 vr/api 容器内网就绪探针（/ready）..."
    ssh "${ssh_opts[@]}" "${ssh_remote}" bash -s -- "${VR_COMPOSE_PROJECT}" "${VR_DEPLOY_DIR}" <<'REMOTE' \
        || vr_log_fail "vr/api 内部 /ready 探活失败！"
set -euo pipefail
project="$1"
deploy_dir="$2"
docker compose -p "${project}" -f "${deploy_dir}/docker-compose.yml" --env-file "${deploy_dir}/.env.prod" \
    exec -T api curl -fsS http://localhost:8000/ready >/dev/null
REMOTE

    vr_log_info "校验 vr 公网 /health 与公网 /ready 封禁..."
    local health_code ready_code
    health_code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "${health_url}" 2>/dev/null || printf '000')"
    [[ "${health_code}" == "200" ]] \
        || vr_log_fail "vr 公网 /health 探活失败（HTTP ${health_code}）: ${health_url}"

    ready_code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "${ready_public_url}" 2>/dev/null || printf '000')"
    [[ "${ready_code}" == "404" ]] \
        || vr_log_fail "vr 公网 /ready 必须返回 404，当前 HTTP ${ready_code}: ${ready_public_url}"

    vr_log_ok "vr 端点验活通过（内网 /ready=200，公网 /health=200，公网 /ready=404）。"
}

vr_assert_portal_isolation() {
    local deploy_dir="$1"

    vr_log_info "执行 VibeRemote 门户官网（OSS + CDN）静态与配置隔离断言..."

    # 分片构造禁止命令与共存项目特征词，避免本护栏文件自身触发误报
    local cmd_ssh="s""sh "
    local cmd_scp="s""cp "
    local cmd_docker="doc""ker "
    local f_yl="yang""lao"
    local f_cit="c""it"
    local f_album="album""studio"
    local f_sn="sunny""nest"
    local forbidden_portal_tokens_re="(${f_yl}|${f_cit}|${f_album}|${f_sn})"

    local portal_script
    for portal_script in "${deploy_dir}/prepare-portal-cloud.sh" "${deploy_dir}/publish-portal.sh"; do
        [[ -f "${portal_script}" ]] || continue
        if grep -Fq "${cmd_ssh}" "${portal_script}" \
            || grep -Fq "${cmd_scp}" "${portal_script}" \
            || grep -Fq "${cmd_docker}" "${portal_script}"; then
            vr_log_fail "门户脚本严禁包含 ECS 远端/容器操作命令（ssh/scp/docker）: ${portal_script}"
        fi
        if grep -Eq '(^|["'\''[:space:]])(80|443|8443):' "${portal_script}"; then
            vr_log_fail "门户脚本严禁包含宿主机端口绑定（80:/443:/8443:）: ${portal_script}"
        fi
    done

    # 校验 OSS Bucket 命名与共存项目硬隔离（非空且非占位符时生效）
    local portal_bucket="${VR_PORTAL_OSS_BUCKET:-}"
    if [[ -n "${portal_bucket}" ]] && ! vr_is_placeholder_value "${portal_bucket}"; then
        if ! printf '%s' "${portal_bucket}" | grep -Eq '^vr-portal-[a-z0-9][a-z0-9-]{1,48}$'; then
            vr_log_fail "VR_PORTAL_OSS_BUCKET 必须以 vr-portal- 开头并匹配 ^vr-portal-[a-z0-9][a-z0-9-]{1,48}\$（严禁复用既有桶）"
        fi
        if printf '%s' "${portal_bucket}" | grep -Eqi "${forbidden_portal_tokens_re}"; then
            vr_log_fail "VR_PORTAL_OSS_BUCKET 严禁包含共存项目标识词！"
        fi
    fi

    # 校验门户子域 RR（严禁冲突 vr / cit / www / @）
    local portal_rr="${VR_PORTAL_SUBDOMAIN_RR:-}"
    if [[ -n "${portal_rr}" ]] && ! vr_is_placeholder_value "${portal_rr}"; then
        if [[ "${portal_rr}" == "vr" || "${portal_rr}" == "${f_cit}" || "${portal_rr}" == "www" || "${portal_rr}" == "@" ]]; then
            vr_log_fail "VR_PORTAL_SUBDOMAIN_RR 严禁使用保留或冲突子域（vr/cit/www/@）: ${portal_rr}"
        fi
        if ! printf '%s' "${portal_rr}" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$'; then
            vr_log_fail "VR_PORTAL_SUBDOMAIN_RR 格式非法: ${portal_rr}"
        fi
    fi

    # 校验门户域名与根域及 vr 远控域零冲突
    local base_domain_lc="" vr_domain_lc="" portal_domain_lc="" portal_cdn_lc=""
    if [[ -n "${VR_BASE_DOMAIN:-}" ]] && ! vr_is_placeholder_value "${VR_BASE_DOMAIN}"; then
        base_domain_lc="$(printf '%s' "${VR_BASE_DOMAIN}" | tr '[:upper:]' '[:lower:]')"
    fi
    if [[ -n "${VR_DOMAIN:-}" ]] && ! vr_is_placeholder_value "${VR_DOMAIN}"; then
        vr_domain_lc="$(printf '%s' "${VR_DOMAIN}" | tr '[:upper:]' '[:lower:]')"
    elif [[ -n "${base_domain_lc}" ]]; then
        vr_domain_lc="vr.${base_domain_lc}"
    fi

    if [[ -n "${VR_PORTAL_DOMAIN:-}" ]] && ! vr_is_placeholder_value "${VR_PORTAL_DOMAIN}"; then
        portal_domain_lc="$(printf '%s' "${VR_PORTAL_DOMAIN}" | tr '[:upper:]' '[:lower:]')"
        if [[ -n "${base_domain_lc}" && "${portal_domain_lc}" == "${base_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_DOMAIN 严禁与 VR_BASE_DOMAIN 相同！"
        fi
        if [[ -n "${base_domain_lc}" && "${portal_domain_lc}" == "www.${base_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_DOMAIN 严禁与 www.<VR_BASE_DOMAIN> 相同！"
        fi
        if [[ -n "${base_domain_lc}" && "${portal_domain_lc}" == "${f_cit}.${base_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_DOMAIN 严禁与共存项目子域相同！"
        fi
        if [[ -n "${vr_domain_lc}" && "${portal_domain_lc}" == "${vr_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_DOMAIN 严禁与 VR_DOMAIN 相同！"
        fi
    fi

    if [[ -n "${VR_PORTAL_CDN_DOMAIN:-}" ]] && ! vr_is_placeholder_value "${VR_PORTAL_CDN_DOMAIN}"; then
        portal_cdn_lc="$(printf '%s' "${VR_PORTAL_CDN_DOMAIN}" | tr '[:upper:]' '[:lower:]')"
        if [[ -n "${base_domain_lc}" && "${portal_cdn_lc}" == "${base_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_CDN_DOMAIN 严禁与 VR_BASE_DOMAIN 相同！"
        fi
        if [[ -n "${base_domain_lc}" && "${portal_cdn_lc}" == "www.${base_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_CDN_DOMAIN 严禁与 www.<VR_BASE_DOMAIN> 相同！"
        fi
        if [[ -n "${base_domain_lc}" && "${portal_cdn_lc}" == "${f_cit}.${base_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_CDN_DOMAIN 严禁与共存项目子域相同！"
        fi
        if [[ -n "${vr_domain_lc}" && "${portal_cdn_lc}" == "${vr_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_CDN_DOMAIN 严禁与 VR_DOMAIN 相同！"
        fi
    fi

    # 当子域 RR 与根域均为真实值时，强校验门户域名及 CDN 域名与之严格一致
    local portal_rr_lc=""
    if [[ -n "${portal_rr}" ]] && ! vr_is_placeholder_value "${portal_rr}"; then
        portal_rr_lc="$(printf '%s' "${portal_rr}" | tr '[:upper:]' '[:lower:]')"
    fi
    if [[ -n "${portal_rr_lc}" && -n "${base_domain_lc}" ]]; then
        if [[ "${portal_domain_lc}" != "${portal_rr_lc}.${base_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_DOMAIN 必须严格等于 \${VR_PORTAL_SUBDOMAIN_RR}.\${VR_BASE_DOMAIN}！"
        fi
        if [[ -n "${portal_cdn_lc}" && "${portal_cdn_lc}" != "${portal_domain_lc}" ]]; then
            vr_log_fail "VR_PORTAL_CDN_DOMAIN 必须严格等于 VR_PORTAL_DOMAIN！"
        fi
    elif [[ -n "${portal_domain_lc}" && -n "${portal_cdn_lc}" && "${portal_cdn_lc}" != "${portal_domain_lc}" ]]; then
        vr_log_fail "VR_PORTAL_CDN_DOMAIN 必须严格等于 VR_PORTAL_DOMAIN！"
    fi

    # 校验 OSS Endpoint 格式
    local portal_ep="${VR_PORTAL_OSS_ENDPOINT:-}"
    if [[ -n "${portal_ep}" ]] && ! vr_is_placeholder_value "${portal_ep}"; then
        if ! printf '%s' "${portal_ep}" | grep -Eq '^oss-[a-z0-9-]+\.aliyuncs\.com$'; then
            vr_log_fail "VR_PORTAL_OSS_ENDPOINT 格式非法（必须匹配 ^oss-[a-z0-9-]+\\.aliyuncs\\.com\$）"
        fi
    fi

    # 校验最小权限分离：RAM 发布 profile 不得与管理员置备 profile 相同
    local admin_profile="${VR_PORTAL_ADMIN_PROFILE:-}"
    local ram_profile="${VR_PORTAL_RAM_PROFILE:-}"
    if [[ -n "${ram_profile}" && -n "${admin_profile}" ]] \
        && ! vr_is_placeholder_value "${ram_profile}" \
        && ! vr_is_placeholder_value "${admin_profile}"; then
        if [[ "${ram_profile}" == "${admin_profile}" ]]; then
            vr_log_fail "VR_PORTAL_RAM_PROFILE（${ram_profile}）严禁与 VR_PORTAL_ADMIN_PROFILE 相同，必须执行最小权限分离！"
        fi
    fi

    vr_log_ok "门户官网（OSS + CDN）隔离断言全部通过（0 ECS 触碰 · 独立 Bucket/子域 · 最小权限分离）。"
}
