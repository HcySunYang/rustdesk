#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# VibeRemote (vr) 阿里云零侵入前置置备脚本（一次性幂等执行）
#   - 默认 --dry-run 只读核验（0 云端变更、0 本机写操作）
#   - 显式传 --apply 时，按顺序幂等完成：
#       1) Alidns A 记录: vr.<VR_BASE_DOMAIN> -> <VR_ECS_HOST>
#       2) ECS 安全组仅增量放行 vr 专属端口: 9443/tcp, 21115/tcp, 21116/tcp+udp, 21117/tcp
#       3) 本机独立受限 SSH 密钥 deploy/keys/vr_deploy_ed25519 (0600) 与带外核验 known_hosts.local
#       4) 目标 ECS 初始化 /opt/vr/{certs,data/hbbs,data/api,releases} 并幂等追加 SSH 公钥
#       5) 远端 /opt/vr/data/hbbs/ 预生成 RustDesk Ed25519 密钥对（仅打印公钥，绝不打印私钥）
#       6) acme.sh --dns dns_ali DNS-01 签发 ECC 证书（不占 80 端口）并同步至 /opt/vr/certs/
#       7) 生成或保留本机 0600 权限 deploy/.env.prod（自动填入 VR_RELAY_PUBLIC_KEY）
#   - 兼容共享宿主机（内置双项目只读守护）与独立新建轻量节点
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=lib/isolation-guard.sh
source "${SCRIPT_DIR}/lib/isolation-guard.sh"
vr_load_local_config "${SCRIPT_DIR}"

REGION_ID="${VR_CLOUD_REGION:-<ALIYUN_REGION>}"
ECS_INSTANCE_ID="${VR_ECS_INSTANCE_ID:-<ECS_INSTANCE_ID>}"
ECS_HOST="${VR_ECS_HOST:-<ECS_IP>}"
SG_ID="${VR_SG_ID:-<SG_ID>}"
ECS_USER="${VR_ECS_USER:-deploy}"

BASE_DOMAIN="${VR_BASE_DOMAIN:-example.com}"
SUBDOMAIN_RR="${VR_SUBDOMAIN_RR:-vr}"
VR_FQDN="${VR_DOMAIN:-${SUBDOMAIN_RR}.${BASE_DOMAIN}}"

SSH_KEY="$(vr_resolve_path "${REPO_ROOT}" "${VR_SSH_KEY:-deploy/keys/vr_deploy_ed25519}")"
KNOWN_HOSTS_FILE="$(vr_resolve_path "${REPO_ROOT}" "${VR_KNOWN_HOSTS:-deploy/known_hosts.local}")"
ENV_FILE="$(vr_resolve_path "${REPO_ROOT}" "${VR_ENV_FILE:-deploy/.env.prod}")"
ACME_BIN="${VR_ACME_BIN:-${HOME}/.acme.sh/acme.sh}"
ACME_CERT_DIR="${VR_ACME_CERT_DIR:-${HOME}/.acme.sh/${VR_FQDN}_ecc}"

DRY_RUN=true
SKIP_COHOSTED_PROBE=false

# vr 专属安全组入方向规则列表（协议:端口范围:描述）
readonly VR_SG_RULES=(
    "tcp:9443/9443:VibeRemote WSS and API TLS gateway"
    "tcp:21115/21115:VibeRemote hbbs NAT type test"
    "tcp:21116/21116:VibeRemote hbbs TCP hole punching"
    "udp:21116/21116:VibeRemote hbbs UDP registration"
    "tcp:21117/21117:VibeRemote hbbr relay"
)

usage() {
    cat <<'EOF'
用法: ./deploy/prepare-cloud.sh [选项]

选项:
  --dry-run              仅执行静态隔离断言与只读状态核验（默认，零副作用）
  --apply                幂等执行一次性阿里云 vr 前置资源置备（绝不触碰共存项目）
  --skip-cohosted-probe  仅限 --dry-run 离线自检时跳过公网共存业务探活
  -h, --help             显示帮助信息

配置来源:
  从 deploy/config.local.env.example 复制为 deploy/config.local.env（chmod 600）后填入真实参数。
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)             DRY_RUN=true; shift ;;
        --apply)               DRY_RUN=false; shift ;;
        --skip-cohosted-probe) SKIP_COHOSTED_PROBE=true; shift ;;
        -h|--help)             usage; exit 0 ;;
        *)                     echo "[FAIL] 未知参数: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [[ "${DRY_RUN}" == "false" && "${SKIP_COHOSTED_PROBE}" == "true" ]]; then
    vr_log_fail "--skip-cohosted-probe 仅允许在 --dry-run 离线自检时使用，--apply 禁止跳过共存业务守护！"
fi

run_cloud_assistant() {
    local script_content="$1"
    local b64_content invoke_id res_json status exit_code out_b64
    b64_content="$(printf '%s' "${script_content}" | base64 | tr -d '\n')"
    invoke_id="$(aliyun ecs RunCommand \
        --RegionId "${REGION_ID}" \
        --InstanceId.1 "${ECS_INSTANCE_ID}" \
        --Type RunShellScript \
        --ContentEncoding Base64 \
        --KeepCommand false \
        --Timeout 60 \
        --CommandContent "${b64_content}" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["InvokeId"])')"

    for _ in $(seq 1 30); do
        res_json="$(aliyun ecs DescribeInvocationResults \
            --RegionId "${REGION_ID}" \
            --InstanceId "${ECS_INSTANCE_ID}" \
            --InvokeId "${invoke_id}")"
        status="$(printf '%s' "${res_json}" | python3 -c 'import json,sys; rs=json.load(sys.stdin).get("Invocation",{}).get("InvocationResults",{}).get("InvocationResult",[]); print(rs[0].get("InvocationStatus","") if rs else "")')"
        if [[ "${status}" == "Finished" || "${status}" == "Success" || "${status}" == "Failed" || "${status}" == "Stopped" || "${status}" == "Timeout" || "${status}" == "Error" || "${status}" == "Aborted" ]]; then
            exit_code="$(printf '%s' "${res_json}" | python3 -c 'import json,sys; rs=json.load(sys.stdin).get("Invocation",{}).get("InvocationResults",{}).get("InvocationResult",[]); print(rs[0].get("ExitCode", -1) if rs else -1)')"
            out_b64="$(printf '%s' "${res_json}" | python3 -c 'import json,sys; rs=json.load(sys.stdin).get("Invocation",{}).get("InvocationResults",{}).get("InvocationResult",[]); print(rs[0].get("Output","") if rs else "")')"
            if [[ ( "${status}" != "Finished" && "${status}" != "Success" ) || "${exit_code}" != "0" ]]; then
                echo "[FAIL] Cloud Assistant 执行失败 (status=${status}, exit_code=${exit_code}):" >&2
                printf '%s' "${out_b64}" | base64 -d >&2 || true
                return 1
            fi
            printf '%s' "${out_b64}" | base64 -d
            return 0
        fi
        sleep 2
    done
    vr_log_fail "Cloud Assistant 命令超时（InvokeId=${invoke_id}）"
}

check_dns_a_record() {
    aliyun alidns DescribeDomainRecords \
        --DomainName "${BASE_DOMAIN}" \
        --RRKeyWord "${SUBDOMAIN_RR}" \
        | python3 -c '
import json, sys
rr = sys.argv[1]
data = json.load(sys.stdin)
for r in data.get("DomainRecords", {}).get("Record", []):
    if r.get("RR") == rr and r.get("Type") == "A":
        print(r.get("Value", ""))
        sys.exit(0)
print("")
' "${SUBDOMAIN_RR}"
}

check_sg_rule_exists() {
    local proto="$1"
    local port_range="$2"
    aliyun ecs DescribeSecurityGroupAttribute \
        --RegionId "${REGION_ID}" \
        --SecurityGroupId "${SG_ID}" \
        --Direction ingress \
        | python3 -c '
import json, sys
proto = sys.argv[1].lower()
port_range = sys.argv[2]
data = json.load(sys.stdin)
for p in data.get("Permissions", {}).get("Permission", []):
    if (
        p.get("Policy") == "Accept"
        and p.get("PortRange") == port_range
        and str(p.get("IpProtocol", "")).lower() == proto
    ):
        print("yes")
        sys.exit(0)
print("no")
' "${proto}" "${port_range}"
}

ensure_local_env_prod() {
    local relay_pub_key="$1"
    if [[ -f "${ENV_FILE}" ]]; then
        chmod 600 "${ENV_FILE}"
        if grep -Eq '^VR_RELAY_PUBLIC_KEY=(<.*>)?[[:space:]]*$' "${ENV_FILE}"; then
            python3 - "${ENV_FILE}" "${relay_pub_key}" <<'PY'
import os, sys
env_path, pub_key = sys.argv[1], sys.argv[2]
with open(env_path, "r", encoding="utf-8") as f:
    lines = f.readlines()
out = []
replaced = False
for line in lines:
    if line.startswith("VR_RELAY_PUBLIC_KEY="):
        out.append(f"VR_RELAY_PUBLIC_KEY={pub_key}\n")
        replaced = True
    else:
        out.append(line)
if not replaced:
    out.append(f"VR_RELAY_PUBLIC_KEY={pub_key}\n")
tmp = env_path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.writelines(out)
os.replace(tmp, env_path)
PY
            vr_log_ok "已向已有 deploy/.env.prod 补充 VR_RELAY_PUBLIC_KEY（保持 0600 权限）。"
        else
            vr_log_ok "保留已有 deploy/.env.prod（0600 权限，未覆盖既有配置）。"
        fi
        return 0
    fi

    local token_secret
    token_secret="$(openssl rand -hex 32)"
    umask 077
    cat > "${ENV_FILE}" <<EOF
VR_IMAGE_TAG=v0.1.0
VR_RELAY_HOST=${VR_FQDN}
VR_RELAY_PUBLIC_KEY=${relay_pub_key}
VR_API_HOST=0.0.0.0
VR_API_PORT=8000
VR_DB_PATH=/data/vr.db
VR_ALLOW_REGISTER=false
VR_ADMIN_USERNAME=owner
# 若哈希含 $ 符号（如 Argon2 / PHC 格式），必须用单引号包裹以防 Docker Compose 变量插值
VR_ADMIN_PASSWORD_HASH='<SET_PASSWORD_HASH_BEFORE_FIRST_DEPLOY>'
VR_TOKEN_SECRET=${token_secret}
VR_TOKEN_TTL_SECONDS=2592000
VR_TRUSTED_PROXY_CIDRS=172.32.0.0/16
VR_HEARTBEAT_TTL_SECONDS=90
VR_LOG_LEVEL=INFO
EOF
    chmod 600 "${ENV_FILE}"
    vr_log_ok "已生成 0600 权限 deploy/.env.prod（请补充 VR_ADMIN_PASSWORD_HASH 后再执行 deploy.sh --apply）。"
}

run_dry_run_audit() {
    vr_log_info "=== VibeRemote (vr) 云端与本机前置只读核验（--dry-run，零变更）==="

    if [[ "${SKIP_COHOSTED_PROBE}" == "false" ]]; then
        vr_probe_cohosted_health "DRY-RUN" "dry-run"
    fi

    if [[ "${VR_LOCAL_CONFIG_LOADED:-false}" == "true" ]]; then
        vr_log_ok "本机配置 deploy/config.local.env 已存在（0600）。"
    else
        vr_log_todo "缺少 deploy/config.local.env（请从 deploy/config.local.env.example 复制并 chmod 600）。"
    fi

    if [[ -f "${SSH_KEY}" ]]; then
        vr_log_ok "本机独立部署私钥已存在（0600）: ${SSH_KEY}"
    else
        vr_log_todo "本机独立部署私钥尚未生成（--apply 将生成 ${SSH_KEY}，绝不复用他项目密钥）。"
    fi

    if [[ -s "${KNOWN_HOSTS_FILE}" ]]; then
        vr_log_ok "带外核验主机指纹文件已存在: ${KNOWN_HOSTS_FILE}"
    else
        vr_log_todo "缺少主机指纹文件 ${KNOWN_HOSTS_FILE}（--apply 将通过 Cloud Assistant 采集并写入）。"
    fi

    if [[ -f "${ENV_FILE}" ]]; then
        vr_log_ok "本机生产环境文件已存在（0600）: ${ENV_FILE}"
    else
        vr_log_todo "缺少 deploy/.env.prod（--apply 将基于模板初始化 0600 文件并填入 hbbs 公钥）。"
    fi

    if [[ -x "${ACME_BIN}" ]]; then
        if [[ -f "${ACME_CERT_DIR}/fullchain.cer" && -f "${ACME_CERT_DIR}/${VR_FQDN}.key" ]]; then
            vr_log_ok "acme.sh 已就绪且本地已存在 ECC 证书目录: ${ACME_CERT_DIR}"
        else
            vr_log_todo "acme.sh 已就绪，--apply 将通过 --dns dns_ali DNS-01 签发 ${VR_FQDN} ECC 证书（不占 80 端口）。"
        fi
    else
        vr_log_todo "未检测到 ${ACME_BIN}（--apply 签发 TLS 证书前请先安装 acme.sh 并配置 Ali_Key / Ali_Secret）。"
    fi

    # 若已填写有效阿里云参数且安装 aliyun CLI，执行纯只读云端检查；否则仅输出计划
    if ! vr_is_placeholder_value "${REGION_ID}" \
        && ! vr_is_placeholder_value "${SG_ID}" \
        && ! vr_is_placeholder_value "${BASE_DOMAIN}" \
        && ! vr_is_placeholder_value "${ECS_HOST}" \
        && command -v aliyun >/dev/null 2>&1; then
        local dns_val
        dns_val="$(check_dns_a_record || true)"
        if [[ "${dns_val}" == "${ECS_HOST}" ]]; then
            vr_log_ok "Alidns A 记录已就绪: ${VR_FQDN} -> <configured>"
        else
            vr_log_todo "Alidns A 记录缺失或未对齐（--apply 将幂等配置 ${VR_FQDN}）。"
        fi

        local rule proto port_range desc exists
        for rule in "${VR_SG_RULES[@]}"; do
            IFS=':' read -r proto port_range desc <<< "${rule}"
            exists="$(check_sg_rule_exists "${proto}" "${port_range}" || printf 'no')"
            if [[ "${exists}" == "yes" ]]; then
                vr_log_ok "安全组入方向规则已存在: ${proto} ${port_range} (${desc})"
            else
                vr_log_todo "安全组待增量新增规则: ${proto} ${port_range} (${desc})"
            fi
        done
    else
        vr_log_info "云端只读查询跳过（未填写完整 deploy/config.local.env 或未安装 aliyun CLI）。"
        vr_log_info "执行 --apply 时将幂等置备以下 7 项（绝不触碰共存项目）："
        vr_log_info "  1) Alidns A 记录: ${VR_FQDN} -> <VR_ECS_HOST>"
        vr_log_info "  2) 安全组仅增量放行: 9443/tcp, 21115/tcp, 21116/tcp, 21116/udp, 21117/tcp"
        vr_log_info "  3) 本机独立密钥: ${SSH_KEY} (0600) + ${KNOWN_HOSTS_FILE}"
        vr_log_info "  4) 远端初始化目录: ${VR_DEPLOY_DIR}/{certs,data/hbbs,data/api,releases}"
        vr_log_info "  5) 远端预生成 hbbs Ed25519 密钥对（仅打印公钥，绝不打印私钥）"
        vr_log_info "  6) acme.sh --dns dns_ali DNS-01 签发 ECC 证书并同步至 ${VR_DEPLOY_DIR}/certs/"
        vr_log_info "  7) 本机初始化 0600 权限 ${ENV_FILE}"
    fi

    vr_log_ok "prepare-cloud.sh --dry-run 核验完成（0 云端变更、0 本机写操作）。"
}

run_apply() {
    vr_require_cmd aliyun
    vr_require_cmd python3
    vr_require_cmd ssh-keygen
    vr_require_cmd ssh
    vr_require_cmd scp
    vr_require_cmd openssl
    vr_require_cmd curl

    vr_assert_no_placeholder_config \
        VR_CLOUD_REGION VR_ECS_INSTANCE_ID VR_ECS_HOST VR_SG_ID VR_BASE_DOMAIN VR_DOMAIN
    [[ -x "${ACME_BIN}" ]] || vr_log_fail "缺少 acme.sh: ${ACME_BIN}"

    vr_log_info "=== VibeRemote (vr) 阿里云零侵入前置置备（--apply）==="
    vr_probe_cohosted_health "PRE-PREPARE" "apply"

    # 1. Alidns A 记录幂等配置
    local dns_val
    dns_val="$(check_dns_a_record)"
    if [[ "${dns_val}" == "${ECS_HOST}" ]]; then
        vr_log_ok "1/7 Alidns A 记录已存在: ${VR_FQDN}"
    elif [[ -z "${dns_val}" ]]; then
        aliyun alidns AddDomainRecord \
            --DomainName "${BASE_DOMAIN}" \
            --RR "${SUBDOMAIN_RR}" \
            --Type A \
            --Value "${ECS_HOST}" \
            --TTL 600 >/dev/null
        vr_log_ok "1/7 已创建 Alidns A 记录: ${VR_FQDN}"
    else
        vr_log_fail "1/7 Alidns A 记录 ${VR_FQDN} 已指向其他地址，为防误改请人工核实后处理。"
    fi

    # 2. 安全组仅增量放行 vr 专属入方向端口（绝不修改/删除任何既有规则）
    local rule proto port_range desc exists
    for rule in "${VR_SG_RULES[@]}"; do
        IFS=':' read -r proto port_range desc <<< "${rule}"
        exists="$(check_sg_rule_exists "${proto}" "${port_range}")"
        if [[ "${exists}" == "yes" ]]; then
            vr_log_ok "2/7 安全组规则已存在: ${proto} ${port_range}"
        else
            aliyun ecs AuthorizeSecurityGroup \
                --RegionId "${REGION_ID}" \
                --SecurityGroupId "${SG_ID}" \
                --IpProtocol "${proto}" \
                --PortRange "${port_range}" \
                --SourceCidrIp "0.0.0.0/0" \
                --Policy Accept \
                --Priority 10 \
                --Description "${desc}" >/dev/null
            vr_log_ok "2/7 已增量放行安全组规则: ${proto} ${port_range}"
        fi
    done

    # 3. 本机独立受限 SSH 密钥
    mkdir -p "$(dirname "${SSH_KEY}")"
    chmod 700 "$(dirname "${SSH_KEY}")"
    if [[ ! -f "${SSH_KEY}" ]]; then
        umask 077
        ssh-keygen -t ed25519 -N "" -C "vr-deploy" -f "${SSH_KEY}" >/dev/null
        chmod 600 "${SSH_KEY}"
        chmod 644 "${SSH_KEY}.pub"
        vr_log_ok "3/7 已生成独立部署私钥: ${SSH_KEY} (0600)"
    else
        chmod 600 "${SSH_KEY}"
        vr_log_ok "3/7 复用已有独立部署私钥: ${SSH_KEY} (0600)"
    fi
    local pub_ssh_key
    pub_ssh_key="$(cat "${SSH_KEY}.pub")"

    # 4. 通过 Cloud Assistant 幂等初始化 /opt/vr 目录、授权 SSH 公钥并返回主机指纹（严格零触碰他项目）
    local init_script host_keys
    init_script=$(cat <<REMOTE_EOF
set -euo pipefail
DEPLOY_USER='${ECS_USER}'
REMOTE_DIR='${VR_DEPLOY_DIR}'
PUB_KEY='${pub_ssh_key}'

id -u "\${DEPLOY_USER}" >/dev/null 2>&1 || { echo "缺少受限账号 \${DEPLOY_USER}" >&2; exit 1; }
HOME_DIR="\$(getent passwd "\${DEPLOY_USER}" | cut -d: -f6)"

mkdir -p "\${REMOTE_DIR}/certs" "\${REMOTE_DIR}/data/hbbs" "\${REMOTE_DIR}/data/api" "\${REMOTE_DIR}/releases"
chown -R "\${DEPLOY_USER}:\${DEPLOY_USER}" "\${REMOTE_DIR}"
chmod 750 "\${REMOTE_DIR}" "\${REMOTE_DIR}/certs" "\${REMOTE_DIR}/data" "\${REMOTE_DIR}/data/hbbs" "\${REMOTE_DIR}/data/api"

mkdir -p "\${HOME_DIR}/.ssh"
chmod 700 "\${HOME_DIR}/.ssh"
touch "\${HOME_DIR}/.ssh/authorized_keys"
chmod 600 "\${HOME_DIR}/.ssh/authorized_keys"
if ! grep -Fqx "\${PUB_KEY}" "\${HOME_DIR}/.ssh/authorized_keys"; then
    printf '%s\n' "\${PUB_KEY}" >> "\${HOME_DIR}/.ssh/authorized_keys"
fi
chown -R "\${DEPLOY_USER}:\${DEPLOY_USER}" "\${HOME_DIR}/.ssh"

for pub in /etc/ssh/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ecdsa_key.pub /etc/ssh/ssh_host_rsa_key.pub; do
    if [ -f "\${pub}" ]; then
        awk -v h='${ECS_HOST}' '{print h " " \$1 " " \$2}' "\${pub}"
    fi
done
REMOTE_EOF
)
    host_keys="$(run_cloud_assistant "${init_script}")"
    umask 077
    printf '%s\n' "${host_keys}" > "${KNOWN_HOSTS_FILE}"
    chmod 600 "${KNOWN_HOSTS_FILE}"
    vr_log_ok "4/7 已幂等初始化远端 ${VR_DEPLOY_DIR} 并写入带外核验主机指纹: ${KNOWN_HOSTS_FILE}"

    local -a ssh_opts=(
        -i "${SSH_KEY}"
        -o "StrictHostKeyChecking=yes"
        -o "UserKnownHostsFile=${KNOWN_HOSTS_FILE}"
        -o "IdentitiesOnly=yes"
        -o "ConnectTimeout=10"
    )
    local remote="${ECS_USER}@${ECS_HOST}"

    # 记录非 vr 容器基线（确保置备过程零触碰）
    local non_vr_before non_vr_after
    non_vr_before="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"

    # 5. 远端 /opt/vr/data/hbbs/ 幂等预生成 RustDesk Ed25519 密钥对（仅打印公钥，绝不打印私钥）
    local relay_pub_key
    # shellcheck disable=SC2029
    relay_pub_key="$(ssh "${ssh_opts[@]}" "${remote}" "python3 - '${VR_DEPLOY_DIR}/data/hbbs'" <<'PY'
import base64, os, subprocess, sys

hbbs_dir = sys.argv[1]
priv_path = os.path.join(hbbs_dir, "id_ed25519")
pub_path = os.path.join(hbbs_dir, "id_ed25519.pub")

if os.path.isfile(priv_path) and os.path.isfile(pub_path):
    os.chmod(priv_path, 0o600)
    with open(pub_path, "r", encoding="utf-8") as f:
        print(f.read().strip())
    sys.exit(0)

pkcs8 = subprocess.check_output(["openssl", "genpkey", "-algorithm", "ed25519", "-outform", "DER"])
spki = subprocess.check_output(
    ["openssl", "pkey", "-inform", "DER", "-pubout", "-outform", "DER"],
    input=pkcs8,
)
if len(pkcs8) != 48 or pkcs8[:16] != bytes.fromhex("302e020100300506032b657004220420"):
    raise RuntimeError("Unexpected Ed25519 PKCS#8 DER header")
if len(spki) != 44 or spki[:12] != bytes.fromhex("302a300506032b6570032100"):
    raise RuntimeError("Unexpected Ed25519 SPKI DER header")

seed = pkcs8[16:]
pub = spki[12:]
sk_b64 = base64.b64encode(seed + pub).decode("ascii")
pk_b64 = base64.b64encode(pub).decode("ascii")

priv_tmp = priv_path + ".tmp"
fd = os.open(priv_tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(sk_b64)
os.replace(priv_tmp, priv_path)

pub_tmp = pub_path + ".tmp"
fd_pub = os.open(pub_tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
with os.fdopen(fd_pub, "w", encoding="utf-8") as f:
    f.write(pk_b64)
os.replace(pub_tmp, pub_path)

# 仅输出公钥，绝不输出私钥
print(pk_b64)
PY
)"
    [[ -n "${relay_pub_key}" ]] || vr_log_fail "5/7 预生成或读取 hbbs Ed25519 公钥失败！"
    vr_log_ok "5/7 远端 hbbs Ed25519 密钥对已就绪（私钥已 0600 落盘且不输出）；Public Key = ${relay_pub_key}"

    # 6. 使用 acme.sh --server letsencrypt --dns dns_ali DNS-01 签发 ECC 证书（不占 80 端口）并推送至 /opt/vr/certs/
    if [[ ! -f "${ACME_CERT_DIR}/fullchain.cer" || ! -f "${ACME_CERT_DIR}/${VR_FQDN}.key" ]]; then
        "${ACME_BIN}" --issue --server letsencrypt --dns dns_ali -d "${VR_FQDN}" --keylength ec-256 \
            --reloadcmd "${SCRIPT_DIR}/deploy-cert-to-ecs.sh --apply"
    fi
    "${SCRIPT_DIR}/deploy-cert-to-ecs.sh" --apply
    vr_log_ok "6/7 TLS ECC 证书已签发并同步至 ${VR_DEPLOY_DIR}/certs/"

    # 7. 初始化或更新本机 0600 deploy/.env.prod
    ensure_local_env_prod "${relay_pub_key}"

    # 核验宿主机共存项目零变化
    non_vr_after="$(vr_snapshot_non_vr_containers "${remote}" "${ssh_opts[@]}")"
    vr_assert_non_vr_containers_unchanged "POST-PREPARE" "${non_vr_before}" "${non_vr_after}"
    vr_probe_cohosted_health "POST-PREPARE" "apply"

    vr_log_ok "prepare-cloud.sh --apply 全部完成且共存项目 100% 零影响。"
}

main() {
    vr_assert_static_isolation "${SCRIPT_DIR}"
    vr_assert_local_secret_paths "${SCRIPT_DIR}" "${REPO_ROOT}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        run_dry_run_audit
    else
        run_apply
    fi
}

main "$@"
