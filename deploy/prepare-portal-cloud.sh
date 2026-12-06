#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# VibeRemote 门户官网（独立私有 OSS + 阿里云 CDN）一次性幂等置备脚本（Step P5）
#   - 100% 零触碰现有 ECS 宿主机、容器、安全组与既有共存生产项目
#   - 默认 --dry-run 只读核验（0 云端变更、0 本机写操作）
#   - 显式传 --apply 时，仅使用 VR_PORTAL_ADMIN_PROFILE 按顺序幂等完成：
#       1) 前置断言 + 共存业务及 vr /health 只读探活
#       2) 新建华东杭州独立私有 OSS Bucket（Standard / Private）并验证公网直连返回 403
#       3) 创建最小权限 RAM 发布子账号与策略（仅限该单一 Bucket + CDN 刷新）并写入本机 0600 profile
#       4) 接入阿里云 CDN 加速域名（私有 OSS 回源、Range、首页重写、Brotli/Gzip、TLS 1.2/1.3、HTTP/2、Referer、DNS-01 ECC 证书、强制 HTTPS 301）
#       5) 幂等配置 Alidns CNAME（仅操作 VR_PORTAL_SUBDOMAIN_RR，绝不触碰其他记录）
#       6) 后置探活核验 + 输出控制台防盗刷人工必配清单（用量封顶 + /releases/* 单 IP 限频）
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=deploy/lib/isolation-guard.sh
source "${SCRIPT_DIR}/lib/isolation-guard.sh"
vr_load_local_config "${SCRIPT_DIR}"

ADMIN_PROFILE="${VR_PORTAL_ADMIN_PROFILE:-default}"
BASE_DOMAIN="${VR_BASE_DOMAIN:-example.com}"
PORTAL_RR="${VR_PORTAL_SUBDOMAIN_RR:-}"
PORTAL_DOMAIN="${VR_PORTAL_DOMAIN:-}"
OSS_BUCKET="${VR_PORTAL_OSS_BUCKET:-}"
OSS_ENDPOINT="${VR_PORTAL_OSS_ENDPOINT:-oss-cn-hangzhou.aliyuncs.com}"
OSS_REGION="${VR_PORTAL_OSS_REGION:-cn-hangzhou}"
CDN_DOMAIN="${VR_PORTAL_CDN_DOMAIN:-${PORTAL_DOMAIN}}"
RAM_PROFILE="${VR_PORTAL_RAM_PROFILE:-vr-portal-publisher}"
RAM_USER="vr-portal-publisher"
RAM_POLICY_NAME="vr-portal-publisher-policy"
REFERER_ALLOW_EMPTY="${VR_PORTAL_REFERER_ALLOW_EMPTY:-on}"

VR_FQDN="${VR_DOMAIN:-vr.${BASE_DOMAIN}}"
VR_HEALTH_URL="${VR_HEALTH_URL:-https://${VR_FQDN}:9443/health}"
ACME_BIN="${VR_ACME_BIN:-${HOME}/.acme.sh/acme.sh}"
ACME_PORTAL_CERT_DIR="${VR_PORTAL_ACME_CERT_DIR:-${HOME}/.acme.sh/${CDN_DOMAIN}_ecc}"

DRY_RUN=true
SKIP_COHOSTED_PROBE=false

usage() {
    cat <<'EOF'
用法: ./deploy/prepare-portal-cloud.sh [选项]

选项:
  --dry-run              仅执行隔离断言与只读状态核验（默认，零副作用）
  --apply                幂等执行一次性门户 OSS + RAM + CDN + DNS 置备（零触碰现有 ECS）
  --skip-cohosted-probe  仅限 --dry-run 离线自检时跳过公网共存业务与 vr /health 探活
  -h, --help             显示帮助信息

配置来源:
  从 deploy/config.local.env.example 复制为 deploy/config.local.env（chmod 600）后填入真实 VR_PORTAL_* 参数。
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

probe_vr_health() {
    local phase="$1"
    local mode="${2:-apply}"

    if vr_is_placeholder_value "${VR_HEALTH_URL}"; then
        if [[ "${mode}" == "dry-run" ]]; then
            vr_log_todo "[${phase}] VR_HEALTH_URL 当前为占位地址，填写真实 deploy/config.local.env 后将自动执行 HTTP 200 校验。"
            return 0
        else
            vr_log_fail "[${phase}] VR_HEALTH_URL 仍为空或占位地址，请先在 deploy/config.local.env 中配置真实值。"
        fi
    fi

    local code
    code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "${VR_HEALTH_URL}" 2>/dev/null || printf '000')"
    if [[ "${code}" != "200" ]]; then
        vr_log_fail "[${phase}] VibeRemote (vr) 公网 /health 探活失败（HTTP ${code}），立即中止！"
    fi
    vr_log_ok "[${phase}] VibeRemote (vr) 公网 /health 只读探活通过（HTTP 200）。"
}

check_aliyun_profile_exists() {
    local profile_name="$1"
    local cfg_json="${HOME}/.aliyun/config.json"
    if [[ ! -f "${cfg_json}" ]]; then
        return 1
    fi
    python3 - "${cfg_json}" "${profile_name}" <<'PY'
import json, sys
cfg_path, target = sys.argv[1], sys.argv[2]
try:
    with open(cfg_path, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(1)
profiles = data.get("profiles", [])
sys.exit(0 if any(p.get("name") == target for p in profiles) else 1)
PY
}

check_oss_bucket_exists() {
    aliyun --profile "${ADMIN_PROFILE}" oss stat "oss://${OSS_BUCKET}" -e "${OSS_ENDPOINT}" >/dev/null 2>&1
}

check_oss_direct_403() {
    curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "https://${OSS_BUCKET}.${OSS_ENDPOINT}/" 2>/dev/null || printf '000'
}

check_ram_user_exists() {
    aliyun --profile "${ADMIN_PROFILE}" ram GetUser --UserName "${RAM_USER}" >/dev/null 2>&1
}

check_ram_policy_exists() {
    aliyun --profile "${ADMIN_PROFILE}" ram GetPolicy --PolicyType Custom --PolicyName "${RAM_POLICY_NAME}" >/dev/null 2>&1
}

check_ram_policy_attached() {
    local out
    out="$(aliyun --profile "${ADMIN_PROFILE}" ram ListPoliciesForUser --UserName "${RAM_USER}" 2>/dev/null || true)"
    [[ -n "${out}" ]] || return 1
    printf '%s' "${out}" | python3 -c '
import json, sys
target = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
policies = data.get("Policies", {}).get("Policy", [])
found = any(p.get("PolicyName") == target and p.get("PolicyType") == "Custom" for p in policies)
sys.exit(0 if found else 1)
' "${RAM_POLICY_NAME}"
}

build_ram_policy_document() {
    python3 - "${OSS_BUCKET}" <<'PY'
import json, sys
bucket = sys.argv[1]
doc = {
    "Version": "1",
    "Statement": [
        {
            "Effect": "Allow",
            "Action": [
                "oss:PutObject",
                "oss:GetObject",
                "oss:DeleteObject",
                "oss:ListObjects",
            ],
            "Resource": [
                f"acs:oss:*:*:{bucket}",
                f"acs:oss:*:*:{bucket}/*",
            ],
        },
        {
            "Effect": "Allow",
            "Action": [
                "cdn:RefreshObjectCaches",
                "cdn:DescribeRefreshTasks",
            ],
            "Resource": "*",
        },
    ],
}
print(json.dumps(doc, separators=(",", ":")))
PY
}

upsert_aliyun_ak_profile() {
    local cfg_json="$1"
    local profile_name="$2"
    local region_id="$3"
    local fallback_current="$4"

    python3 -c '
import json
import os
import sys
import tempfile

cfg_path, profile_name, region_id, fallback_current = sys.argv[1:5]
raw_in = sys.stdin.read().strip()
if not raw_in:
    raise SystemExit("empty credentials on stdin")

ak_id = ""
ak_secret = ""
if raw_in.startswith("{"):
    payload = json.loads(raw_in)
    ak_obj = payload.get("AccessKey", payload)
    ak_id = str(ak_obj.get("AccessKeyId") or ak_obj.get("access_key_id") or "").strip()
    ak_secret = str(ak_obj.get("AccessKeySecret") or ak_obj.get("access_key_secret") or "").strip()
else:
    lines = [ln.strip() for ln in raw_in.splitlines() if ln.strip()]
    if len(lines) >= 2:
        ak_id, ak_secret = lines[0], lines[1]

if not ak_id or not ak_secret:
    raise SystemExit("missing access_key_id or access_key_secret on stdin")

cfg_dir = os.path.dirname(os.path.abspath(cfg_path))
if not os.path.isdir(cfg_dir):
    os.makedirs(cfg_dir, mode=0o700, exist_ok=True)
    os.chmod(cfg_dir, 0o700)

if os.path.exists(cfg_path):
    with open(cfg_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise SystemExit("invalid aliyun config.json root object")
else:
    data = {"current": fallback_current, "profiles": [], "meta_path": ""}

# Strictly preserve existing "current"; only populate when absent/empty.
if not data.get("current"):
    data["current"] = fallback_current

profiles = data.get("profiles")
if not isinstance(profiles, list):
    profiles = []
    data["profiles"] = profiles

entry = {
    "name": profile_name,
    "mode": "AK",
    "access_key_id": ak_id,
    "access_key_secret": ak_secret,
    "region_id": region_id,
    "output_format": "json",
    "language": "en",
}

updated = False
for idx, existing in enumerate(profiles):
    if isinstance(existing, dict) and existing.get("name") == profile_name:
        profiles[idx] = entry
        updated = True
        break
if not updated:
    profiles.append(entry)

fd, tmp_path = tempfile.mkstemp(prefix=".config.json.", suffix=".tmp", dir=cfg_dir)
try:
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, cfg_path)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
' "${cfg_json}" "${profile_name}" "${region_id}" "${fallback_current}"
}

build_cdn_functions_json() {
    local cdn_domain="$1"
    local allow_empty="$2"

    python3 -c '
import json
import sys

domain, allow_empty = sys.argv[1], sys.argv[2]
raw = sys.stdin.read().strip()
existing_cfgs = []
if raw:
    try:
        data = json.loads(raw)
        existing_cfgs = data.get("DomainConfigs", {}).get("DomainConfig", []) or []
    except Exception:
        existing_cfgs = []

rewrite_state = "create"
rewrite_config_id = None
for cfg in existing_cfgs:
    if not isinstance(cfg, dict) or cfg.get("FunctionName") != "back_to_origin_url_rewrite":
        continue
    arg_list = cfg.get("FunctionArgs", {}).get("FunctionArg", []) or []
    arg_map = {a.get("ArgName"): a.get("ArgValue") for a in arg_list if isinstance(a, dict)}
    if arg_map.get("source_url") == "^/$":
        if arg_map.get("target_url") == "/index.html" and arg_map.get("flag") == "break":
            rewrite_state = "skip"
        else:
            rewrite_state = "update"
            rewrite_config_id = str(cfg.get("ConfigId", "")).strip() or None
        break

funcs = [
    {
        "functionName": "l2_oss_key",
        "functionArgs": [{"argName": "private_oss_auth", "argValue": "on"}],
    },
    {
        "functionName": "range",
        "functionArgs": [{"argName": "enable", "argValue": "on"}],
    },
    {
        "functionName": "brotli",
        "functionArgs": [{"argName": "enable", "argValue": "on"}],
    },
    {
        "functionName": "gzip",
        "functionArgs": [{"argName": "enable", "argValue": "on"}],
    },
    {
        "functionName": "https_tls_version",
        "functionArgs": [
            {"argName": "tls10", "argValue": "off"},
            {"argName": "tls11", "argValue": "off"},
            {"argName": "tls12", "argValue": "on"},
            {"argName": "tls13", "argValue": "on"},
        ],
    },
    {
        "functionName": "https_option",
        "functionArgs": [{"argName": "http2", "argValue": "on"}],
    },
    {
        "functionName": "referer_white_list_set",
        "functionArgs": [
            {"argName": "refer_domain_allow_list", "argValue": domain},
            {"argName": "allow_empty", "argValue": allow_empty},
        ],
    },
]

if rewrite_state != "skip":
    rewrite_fn = {
        "functionName": "back_to_origin_url_rewrite",
        "functionArgs": [
            {"argName": "source_url", "argValue": "^/$"},
            {"argName": "target_url", "argValue": "/index.html"},
            {"argName": "flag", "argValue": "break"},
            {"argName": "sequence", "argValue": "1"},
        ],
    }
    if rewrite_state == "update" and rewrite_config_id:
        rewrite_fn["configId"] = rewrite_config_id
    funcs.insert(2, rewrite_fn)

print(json.dumps(funcs, separators=(",", ":")))
' "${cdn_domain}" "${allow_empty}"
}

is_cdn_cert_up_to_date() {
    local cert_file="$1"

    python3 -c '
import json
import re
import sys

cert_file = sys.argv[1]
raw = sys.stdin.read().strip()
if not raw:
    sys.exit(1)


def extract_leaf_b64(pem_text: str) -> str:
    m = re.search(
        r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----",
        pem_text,
        re.DOTALL,
    )
    if not m:
        return ""
    return "".join(m.group(1).split())


try:
    data = json.loads(raw)
except Exception:
    sys.exit(1)

cert_infos = data.get("CertInfos", {}).get("CertInfo", []) or []
if not cert_infos:
    sys.exit(1)

first = cert_infos[0]
if str(first.get("ServerCertificateStatus", "")).lower() != "on":
    sys.exit(1)

remote_leaf = extract_leaf_b64(str(first.get("ServerCertificate", "")))
with open(cert_file, "r", encoding="utf-8") as f:
    local_leaf = extract_leaf_b64(f.read())

sys.exit(0 if (remote_leaf and local_leaf and remote_leaf == local_leaf) else 1)
' "${cert_file}"
}

upload_cdn_ssl_cert_rpc() {
    local cfg_json="$1"
    local profile_name="$2"
    local cdn_domain="$3"
    local cert_file="$4"
    local key_file="$5"

    python3 - "${cfg_json}" "${profile_name}" "${cdn_domain}" "${cert_file}" "${key_file}" <<'PY'
import base64
import datetime
import hashlib
import hmac
import json
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid


def percent_encode(val: str) -> str:
    return urllib.parse.quote(str(val), safe="-_.~")


def build_signed_rpc_post_body(params: dict, access_key_secret: str) -> str:
    canonical_query = "&".join(
        f"{percent_encode(k)}={percent_encode(v)}"
        for k, v in sorted(params.items(), key=lambda kv: kv[0])
    )
    string_to_sign = f"POST&{percent_encode('/')}&{percent_encode(canonical_query)}"
    signing_key = (access_key_secret + "&").encode("utf-8")
    digest = hmac.new(signing_key, string_to_sign.encode("utf-8"), hashlib.sha1).digest()
    signature = base64.b64encode(digest).decode("ascii")
    return f"{canonical_query}&Signature={percent_encode(signature)}"


def load_ak_profile(cfg_path: str, target_profile: str):
    with open(cfg_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    for prof in data.get("profiles", []):
        if isinstance(prof, dict) and prof.get("name") == target_profile:
            mode = prof.get("mode", "")
            if mode != "AK":
                raise SystemExit(f"profile {target_profile} mode must be AK, got {mode!r}")
            ak_id = str(prof.get("access_key_id", "")).strip()
            ak_secret = str(prof.get("access_key_secret", "")).strip()
            if not ak_id or not ak_secret:
                raise SystemExit(f"profile {target_profile} missing access_key_id or access_key_secret")
            return ak_id, ak_secret
    raise SystemExit(f"profile not found in config.json: {target_profile}")


def main() -> None:
    cfg_path, profile_name, cdn_domain, cert_file, key_file = sys.argv[1:6]
    ak_id, ak_secret = load_ak_profile(cfg_path, profile_name)

    with open(cert_file, "r", encoding="utf-8") as f:
        ssl_pub = f.read()
    with open(key_file, "r", encoding="utf-8") as f:
        ssl_pri = f.read()

    if "BEGIN CERTIFICATE" not in ssl_pub or "PRIVATE KEY" not in ssl_pri:
        raise SystemExit("invalid PEM content in cert_file or key_file")

    cert_hash8 = hashlib.sha256(ssl_pub.encode("utf-8")).hexdigest()[:8]
    cert_name = f"vr-portal-{cert_hash8}"

    params = {
        "Action": "SetCdnDomainSSLCertificate",
        "DomainName": cdn_domain,
        "SSLProtocol": "on",
        "CertType": "upload",
        "CertName": cert_name,
        "SSLPub": ssl_pub,
        "SSLPri": ssl_pri,
        "Format": "JSON",
        "Version": "2018-05-10",
        "AccessKeyId": ak_id,
        "SignatureMethod": "HMAC-SHA1",
        "Timestamp": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "SignatureVersion": "1.0",
        "SignatureNonce": uuid.uuid4().hex,
    }

    body_bytes = build_signed_rpc_post_body(params, ak_secret).encode("utf-8")
    req = urllib.request.Request(
        "https://cdn.aliyuncs.com/",
        data=body_bytes,
        headers={"Content-Type": "application/x-www-form-urlencoded; charset=utf-8"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            resp.read()
        print(cert_name)
    except urllib.error.HTTPError as exc:
        err_code = ""
        err_msg = ""
        try:
            err_payload = json.loads(exc.read().decode("utf-8", errors="replace"))
            err_code = str(err_payload.get("Code", ""))
            err_msg = str(err_payload.get("Message", ""))
        except Exception:
            err_msg = f"HTTP {exc.code}"
        if err_code == "CertificateContent.Duplicated":
            print(cert_name)
            sys.exit(10)
        sys.stderr.write(f"SetCdnDomainSSLCertificate failed ({err_code or exc.code}): {err_msg}\n")
        sys.exit(1)


if __name__ == "__main__":
    main()
PY
}

get_cdn_domain_detail() {
    aliyun --profile "${ADMIN_PROFILE}" cdn DescribeCdnDomainDetail --DomainName "${CDN_DOMAIN}" 2>/dev/null || true
}

extract_cdn_cname() {
    python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("")
    sys.exit(0)
print(data.get("GetDomainDetailModel", {}).get("Cname", ""))
'
}

get_alidns_record_for_portal_rr() {
    aliyun --profile "${ADMIN_PROFILE}" alidns DescribeDomainRecords \
        --DomainName "${BASE_DOMAIN}" \
        --RRKeyWord "${PORTAL_RR}" 2>/dev/null \
        | python3 -c '
import json, sys
rr = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    print("")
    sys.exit(0)
for rec in data.get("DomainRecords", {}).get("Record", []):
    if rec.get("RR") == rr:
        rid = rec.get("RecordId", "")
        rtype = rec.get("Type", "")
        rval = rec.get("Value", "")
        print(f"{rid}|{rtype}|{rval}")
        sys.exit(0)
print("")
' "${PORTAL_RR}"
}

print_console_anti_abuse_checklist() {
    printf '\n'
    printf '[ACTION REQUIRED] 正式对外推广前，请在阿里云 CDN 控制台人工完成以下 2 项防盗刷硬护栏：\n'
    printf '  1. CDN 控制台 -> 域名管理 -> <VR_PORTAL_CDN_DOMAIN> -> 流量限制 -> 用量封顶：\n'
    printf '     - 启用单小时 5 GB 与单日 20 GB 流量封顶 + 自动下线加速域名 + 短信/邮件告警通知；\n'
    printf '  2. CDN 控制台 -> 限流配置 / 单 IP QPS 限频：\n'
    printf '     - 对 /releases/* 路径配置单 IP 限频，防止外部下载站盗刷安装包带宽。\n'
}

run_dry_run_audit() {
    vr_log_info "=== VibeRemote 门户官网（OSS + CDN）前置只读核验（--dry-run，零变更）==="

    if [[ "${SKIP_COHOSTED_PROBE}" == "false" ]]; then
        vr_probe_cohosted_health "DRY-RUN" "dry-run"
        probe_vr_health "DRY-RUN" "dry-run"
    else
        vr_log_info "[DRY-RUN] 已按 --skip-cohosted-probe 跳过公网探活。"
    fi

    if [[ "${VR_LOCAL_CONFIG_LOADED:-false}" == "true" ]]; then
        vr_log_ok "本机配置 deploy/config.local.env 已加载（0600）。"
    else
        vr_log_todo "缺少 deploy/config.local.env（请从 deploy/config.local.env.example 复制并 chmod 600）。"
    fi

    local missing_portal_cfg=false
    local var_name var_val
    for var_name in \
        VR_BASE_DOMAIN \
        VR_PORTAL_ADMIN_PROFILE \
        VR_PORTAL_SUBDOMAIN_RR \
        VR_PORTAL_DOMAIN \
        VR_PORTAL_OSS_BUCKET \
        VR_PORTAL_OSS_ENDPOINT \
        VR_PORTAL_OSS_REGION \
        VR_PORTAL_CDN_DOMAIN \
        VR_PORTAL_RAM_PROFILE; do
        var_val="${!var_name:-}"
        if vr_is_placeholder_value "${var_val}"; then
            vr_log_todo "配置项 ${var_name} 尚未填写真实值（--apply 前需在 deploy/config.local.env 中补齐）。"
            missing_portal_cfg=true
        else
            vr_log_ok "配置项 ${var_name} 已配置（<configured>）。"
        fi
    done

    if [[ "${REFERER_ALLOW_EMPTY}" != "on" && "${REFERER_ALLOW_EMPTY}" != "off" ]]; then
        vr_log_fail "VR_PORTAL_REFERER_ALLOW_EMPTY 仅允许 on 或 off，当前值非法。"
    fi
    vr_log_ok "Referer 空来源策略已配置: VR_PORTAL_REFERER_ALLOW_EMPTY=${REFERER_ALLOW_EMPTY}"

    if command -v aliyun >/dev/null 2>&1; then
        vr_log_ok "本机 aliyun CLI 已就绪。"
        if check_aliyun_profile_exists "${ADMIN_PROFILE}"; then
            vr_log_ok "管理员置备 profile 已存在: ${ADMIN_PROFILE}"
        else
            vr_log_todo "未检测到管理员置备 profile: ${ADMIN_PROFILE}"
        fi
        if check_aliyun_profile_exists "${RAM_PROFILE}"; then
            vr_log_ok "最小权限发布 profile 已存在: ${RAM_PROFILE}"
        else
            vr_log_todo "最小权限发布 profile 尚未配置: ${RAM_PROFILE}（--apply 将自动创建并写入 0600 配置）"
        fi
    else
        vr_log_todo "未检测到 aliyun CLI（--apply 前请先安装并配置 ${ADMIN_PROFILE} profile）。"
    fi

    if [[ -x "${ACME_BIN}" ]]; then
        if ! vr_is_placeholder_value "${CDN_DOMAIN}" \
            && [[ -f "${ACME_PORTAL_CERT_DIR}/fullchain.cer" && -f "${ACME_PORTAL_CERT_DIR}/${CDN_DOMAIN}.key" ]]; then
            vr_log_ok "acme.sh 已就绪且本地已存在门户 ECC 证书。"
        else
            vr_log_todo "acme.sh 已就绪，--apply 将通过 --dns dns_ali DNS-01 签发门户 ECC 证书（零触碰 80 端口）。"
        fi
    else
        vr_log_todo "未检测到 acme.sh（${ACME_BIN}），--apply 签发门户 TLS 证书前请先安装并配置 Ali_Key / Ali_Secret。"
    fi

    # 仅在所有必需门户配置为非占位符且 aliyun CLI + 管理员 profile 可用时，执行只读云端状态查询
    if [[ "${missing_portal_cfg}" == "false" ]] \
        && command -v aliyun >/dev/null 2>&1 \
        && check_aliyun_profile_exists "${ADMIN_PROFILE}"; then
        vr_log_info "执行阿里云只读资源现状查询（profile=${ADMIN_PROFILE}）..."

        if check_oss_bucket_exists; then
            local direct_code
            direct_code="$(check_oss_direct_403)"
            if [[ "${direct_code}" == "403" ]]; then
                vr_log_ok "私有 OSS Bucket 已存在且公网直连返回 HTTP 403。"
            else
                vr_log_todo "OSS Bucket 已存在但公网直连返回 HTTP ${direct_code}（--apply 将强制锁定 Private ACL 并复验 403）。"
            fi
        else
            vr_log_todo "私有 OSS Bucket 尚未创建（--apply 将在 ${OSS_REGION} 创建 Standard/Private 桶）。"
        fi

        if check_ram_user_exists; then
            vr_log_ok "RAM 发布子账号已存在: ${RAM_USER}"
        else
            vr_log_todo "RAM 发布子账号尚未创建: ${RAM_USER}（--apply 将幂等创建）。"
        fi

        if check_ram_policy_exists; then
            if check_ram_policy_attached; then
                vr_log_ok "RAM 最小权限策略已存在并已绑定至 ${RAM_USER}: ${RAM_POLICY_NAME}"
            else
                vr_log_todo "RAM 最小权限策略已存在但尚未绑定至 ${RAM_USER}（--apply 将幂等绑定）。"
            fi
        else
            vr_log_todo "RAM 最小权限策略尚未创建: ${RAM_POLICY_NAME}（--apply 将幂等创建并绑定）。"
        fi

        local cdn_detail cdn_cname
        cdn_detail="$(get_cdn_domain_detail)"
        cdn_cname="$(printf '%s' "${cdn_detail}" | extract_cdn_cname)"
        if [[ -n "${cdn_cname}" ]]; then
            vr_log_ok "CDN 加速域名已接入（已分配 CNAME）。"
        else
            vr_log_todo "CDN 加速域名尚未接入（--apply 将接入并配置私有 OSS 回源、Range、TLS 1.2/1.3、HTTP/2、Referer 与强制 301）。"
        fi

        local dns_rec dns_type dns_val
        dns_rec="$(get_alidns_record_for_portal_rr || true)"
        if [[ -n "${dns_rec}" ]]; then
            IFS='|' read -r _ dns_type dns_val <<< "${dns_rec}"
            if [[ "${dns_type}" == "CNAME" && -n "${cdn_cname}" && "${dns_val}" == "${cdn_cname}" ]]; then
                vr_log_ok "Alidns CNAME 记录已就绪且与 CDN 分配值一致（RR=${PORTAL_RR}）。"
            elif [[ "${dns_type}" == "CNAME" ]]; then
                vr_log_todo "Alidns CNAME 记录已存在但与 CDN CNAME 未完全对齐（RR=${PORTAL_RR}，--apply 将幂等更新）。"
            else
                vr_log_warn "Alidns 已存在非 CNAME 记录（RR=${PORTAL_RR}, Type=${dns_type}），--apply 将拒绝覆盖以防误伤！"
            fi
        else
            vr_log_todo "Alidns CNAME 记录尚未创建（RR=${PORTAL_RR}，--apply 将幂等新增）。"
        fi
    else
        vr_log_info "跳过云端只读查询（部分 VR_PORTAL_* 仍为占位符或未就绪 aliyun CLI / 管理员 profile）。"
        vr_log_info "执行 --apply 时将按以下顺序幂等置备（100% 零触碰现有 ECS 与共存项目）："
        vr_log_info "  1) 前置探活校验共存生产业务与 vr /health 均返回 HTTP 200"
        vr_log_info "  2) 在 ${OSS_REGION} 创建独立私有 OSS Bucket（Standard + Private ACL）并核验公网直连 HTTP 403"
        vr_log_info "  3) 创建最小权限 RAM 子账号 ${RAM_USER} + 策略 ${RAM_POLICY_NAME} 并写入本机 0600 profile ${RAM_PROFILE}"
        vr_log_info "  4) 接入阿里云 CDN（私有 OSS 回源、Range、首页重写、Brotli/Gzip、TLS 1.2/1.3、HTTP/2、Referer、DNS-01 ECC 证书、强制 HTTPS 301）"
        vr_log_info "  5) 幂等配置 Alidns CNAME（仅操作门户子域 RR，绝不触碰其他记录）"
        vr_log_info "  6) 后置探活复核 + 输出控制台防盗刷人工必配清单"
    fi

    print_console_anti_abuse_checklist
    vr_log_ok "prepare-portal-cloud.sh --dry-run 核验完成（0 云端变更、0 本机写操作）。"
}

run_apply() {
    vr_require_cmd aliyun
    vr_require_cmd python3
    vr_require_cmd curl

    vr_assert_no_placeholder_config \
        VR_BASE_DOMAIN \
        VR_PORTAL_ADMIN_PROFILE \
        VR_PORTAL_SUBDOMAIN_RR \
        VR_PORTAL_DOMAIN \
        VR_PORTAL_OSS_BUCKET \
        VR_PORTAL_OSS_ENDPOINT \
        VR_PORTAL_OSS_REGION \
        VR_PORTAL_CDN_DOMAIN \
        VR_PORTAL_RAM_PROFILE

    if [[ "${REFERER_ALLOW_EMPTY}" != "on" && "${REFERER_ALLOW_EMPTY}" != "off" ]]; then
        vr_log_fail "VR_PORTAL_REFERER_ALLOW_EMPTY 必须为 on 或 off。"
    fi
    check_aliyun_profile_exists "${ADMIN_PROFILE}" \
        || vr_log_fail "未找到管理员置备 profile: ${ADMIN_PROFILE}，请先配置 aliyun CLI。"
    [[ -x "${ACME_BIN}" ]] || vr_log_fail "缺少 acme.sh: ${ACME_BIN}"

    vr_log_info "=== VibeRemote 门户官网（OSS + CDN）一次性幂等置备（--apply）==="

    # 1. 前置探活守护
    vr_probe_cohosted_health "PRE-PORTAL-PREPARE" "apply"
    probe_vr_health "PRE-PORTAL-PREPARE" "apply"

    # 2. 私有 OSS Bucket 幂等创建与 Private ACL 锁定
    if check_oss_bucket_exists; then
        vr_log_ok "1/5 私有 OSS Bucket 已存在，复验 Private ACL..."
    else
        aliyun --profile "${ADMIN_PROFILE}" oss mb "oss://${OSS_BUCKET}" \
            --acl private \
            --storage-class Standard \
            -e "${OSS_ENDPOINT}" >/dev/null
        vr_log_ok "1/5 已在 ${OSS_REGION} 创建独立私有 OSS Bucket（Standard / Private）。"
    fi

    aliyun --profile "${ADMIN_PROFILE}" oss set-acl "oss://${OSS_BUCKET}" private -b -e "${OSS_ENDPOINT}" >/dev/null

    local direct_code
    direct_code="$(check_oss_direct_403)"
    if [[ "${direct_code}" != "403" ]]; then
        vr_log_fail "1/5 私有 OSS Bucket 公网直连必须返回 HTTP 403，当前返回 HTTP ${direct_code}，立即中止！"
    fi
    vr_log_ok "1/5 私有 OSS Bucket 公网直连校验通过（HTTP 403，完全禁止公网直接读取）。"

    # 3. 最小权限 RAM 发布子账号与策略
    if check_ram_user_exists; then
        vr_log_ok "2/5 RAM 发布子账号已存在: ${RAM_USER}"
    else
        aliyun --profile "${ADMIN_PROFILE}" ram CreateUser \
            --UserName "${RAM_USER}" \
            --DisplayName "VibeRemote Portal Publisher" \
            --Comments "Least-privilege OSS and CDN refresher for VibeRemote portal" >/dev/null
        vr_log_ok "2/5 已创建 RAM 发布子账号: ${RAM_USER}"
    fi

    local policy_doc
    policy_doc="$(build_ram_policy_document)"
    if check_ram_policy_exists; then
        aliyun --profile "${ADMIN_PROFILE}" ram CreatePolicyVersion \
            --PolicyName "${RAM_POLICY_NAME}" \
            --PolicyDocument "${policy_doc}" \
            --SetAsDefault true \
            --RotateStrategy DeleteOldestNonDefaultVersionWhenLimitExceeded >/dev/null
        vr_log_ok "2/5 已幂等更新 RAM 最小权限策略默认版本: ${RAM_POLICY_NAME}"
    else
        aliyun --profile "${ADMIN_PROFILE}" ram CreatePolicy \
            --PolicyName "${RAM_POLICY_NAME}" \
            --PolicyDocument "${policy_doc}" \
            --Description "Least-privilege single-bucket OSS + CDN refresh for VibeRemote portal" >/dev/null
        vr_log_ok "2/5 已创建 RAM 最小权限策略: ${RAM_POLICY_NAME}"
    fi

    if check_ram_policy_attached; then
        vr_log_ok "2/5 RAM 策略已绑定至 ${RAM_USER}。"
    else
        aliyun --profile "${ADMIN_PROFILE}" ram AttachPolicyToUser \
            --PolicyType Custom \
            --PolicyName "${RAM_POLICY_NAME}" \
            --UserName "${RAM_USER}" >/dev/null
        vr_log_ok "2/5 已将策略 ${RAM_POLICY_NAME} 绑定至 ${RAM_USER}。"
    fi

    if check_aliyun_profile_exists "${RAM_PROFILE}"; then
        vr_log_ok "2/5 本机最小权限发布 profile 已存在，直接复用: ${RAM_PROFILE}"
    else
        local ak_json
        ak_json="$(aliyun --profile "${ADMIN_PROFILE}" ram CreateAccessKey --UserName "${RAM_USER}")"
        printf '%s' "${ak_json}" | upsert_aliyun_ak_profile \
            "${HOME}/.aliyun/config.json" \
            "${RAM_PROFILE}" \
            "${OSS_REGION}" \
            "${ADMIN_PROFILE}"
        unset ak_json
        vr_log_ok "2/5 已为 ${RAM_USER} 创建 AccessKey 并静默写入本机 profile: ${RAM_PROFILE}（零终端回显，已保留原 current profile）。"
    fi

    if [[ -f "${HOME}/.aliyun/config.json" ]]; then
        chmod 600 "${HOME}/.aliyun/config.json"
        vr_assert_file_mode_0600 "${HOME}/.aliyun/config.json"
    fi

    # 4. CDN 加速域名接入与安全/性能配置
    local cdn_detail cdn_cname
    cdn_detail="$(get_cdn_domain_detail)"
    cdn_cname="$(printf '%s' "${cdn_detail}" | extract_cdn_cname)"
    if [[ -n "${cdn_cname}" ]]; then
        vr_log_ok "3/5 CDN 加速域名已存在，继续幂等对齐功能配置..."
    else
        local sources_json
        sources_json="$(python3 - "${OSS_BUCKET}" "${OSS_ENDPOINT}" <<'PY'
import json, sys
bucket, ep = sys.argv[1], sys.argv[2]
print(json.dumps([{"content": f"{bucket}.{ep}", "type": "oss", "priority": "20", "port": 80, "weight": "15"}], separators=(",", ":")))
PY
)"
        aliyun --profile "${ADMIN_PROFILE}" cdn AddCdnDomain \
            --CdnType web \
            --DomainName "${CDN_DOMAIN}" \
            --Scope domestic \
            --Sources "${sources_json}" >/dev/null
        vr_log_ok "3/5 已提交 CDN 加速域名创建请求，等待域名记录就绪..."

        local attempt
        for attempt in $(seq 1 20); do
            sleep 3
            cdn_detail="$(get_cdn_domain_detail)"
            cdn_cname="$(printf '%s' "${cdn_detail}" | extract_cdn_cname)"
            if [[ -n "${cdn_cname}" ]]; then
                break
            fi
            vr_log_info "3/5 等待 CDN 分配 CNAME（第 ${attempt}/20 次轮询）..."
        done
        [[ -n "${cdn_cname}" ]] || vr_log_fail "3/5 等待 CDN 域名注册超时，请稍后重试。"
    fi

    # 4a. 幂等配置私有 OSS 回源、Range、首页重写、Brotli/Gzip、TLS 1.2/1.3、HTTP/2 与 Referer 白名单
    local existing_rewrite_json cdn_functions_json
    existing_rewrite_json="$(aliyun --profile "${ADMIN_PROFILE}" cdn DescribeCdnDomainConfigs \
        --DomainName "${CDN_DOMAIN}" \
        --FunctionNames back_to_origin_url_rewrite 2>/dev/null || true)"
    cdn_functions_json="$(printf '%s' "${existing_rewrite_json}" | build_cdn_functions_json "${CDN_DOMAIN}" "${REFERER_ALLOW_EMPTY}")"
    aliyun --profile "${ADMIN_PROFILE}" cdn BatchSetCdnDomainConfig \
        --DomainNames "${CDN_DOMAIN}" \
        --Functions "${cdn_functions_json}" >/dev/null
    vr_log_ok "3/5 CDN 源站与传输特性已幂等配置完成（私有 OSS 回源、Range、首页重写、Brotli/Gzip、TLS 1.2/1.3、HTTP/2、Referer）。"

    # 4b. 通过 acme.sh --dns dns_ali DNS-01 签发/复用 ECC 证书（零触碰 80 端口）并幂等上传至 CDN
    local cert_fullchain="${ACME_PORTAL_CERT_DIR}/fullchain.cer"
    local cert_key="${ACME_PORTAL_CERT_DIR}/${CDN_DOMAIN}.key"
    if [[ ! -f "${cert_fullchain}" || ! -f "${cert_key}" ]]; then
        "${ACME_BIN}" --issue --server letsencrypt --dns dns_ali -d "${CDN_DOMAIN}" --keylength ec-256
    fi
    [[ -f "${cert_fullchain}" && -f "${cert_key}" ]] \
        || vr_log_fail "3/5 未找到已签发的门户 ECC 证书或私钥文件！"

    local cert_info_json
    cert_info_json="$(aliyun --profile "${ADMIN_PROFILE}" cdn DescribeDomainCertificateInfo \
        --DomainName "${CDN_DOMAIN}" 2>/dev/null || true)"
    if printf '%s' "${cert_info_json}" | is_cdn_cert_up_to_date "${cert_fullchain}"; then
        vr_log_ok "3/5 CDN HTTPS 证书已是最新，跳过重复上传。"
    else
        local cert_name upload_rc=0
        cert_name="$(upload_cdn_ssl_cert_rpc \
            "${HOME}/.aliyun/config.json" \
            "${ADMIN_PROFILE}" \
            "${CDN_DOMAIN}" \
            "${cert_fullchain}" \
            "${cert_key}")" || upload_rc=$?
        if [[ "${upload_rc}" -eq 0 ]]; then
            vr_log_ok "3/5 已通过 HTTPS POST RPC 将 Let's Encrypt ECC 证书上传至 CDN（CertName=${cert_name}，零私钥命令行暴露）。"
        elif [[ "${upload_rc}" -eq 10 ]]; then
            cert_info_json="$(aliyun --profile "${ADMIN_PROFILE}" cdn DescribeDomainCertificateInfo \
                --DomainName "${CDN_DOMAIN}" 2>/dev/null || true)"
            if printf '%s' "${cert_info_json}" | is_cdn_cert_up_to_date "${cert_fullchain}"; then
                vr_log_ok "3/5 CDN HTTPS 证书内容已存在且已生效，跳过重复上传（CertName=${cert_name}）。"
            else
                vr_log_fail "3/5 阿里云返回 CertificateContent.Duplicated（该证书内容已存在于证书管理服务 CAS 中但未绑定至当前 CDN 域名），请在 CDN 控制台选择已有证书或重新签发证书后重试。"
            fi
        else
            vr_log_fail "3/5 上传门户 ECC 证书至 CDN 失败（exit=${upload_rc}）。"
        fi
    fi

    # 4c. 证书就绪后再开启强制 HTTPS 301 重定向
    local https_force_json='[{"functionName":"https_force","functionArgs":[{"argName":"enable","argValue":"on"},{"argName":"https_rewrite","argValue":"301"}]}]'
    aliyun --profile "${ADMIN_PROFILE}" cdn BatchSetCdnDomainConfig \
        --DomainNames "${CDN_DOMAIN}" \
        --Functions "${https_force_json}" >/dev/null
    vr_log_ok "3/5 已开启 CDN 强制 HTTPS 301 重定向。"

    # 5. Alidns CNAME 幂等配置（严格仅操作 PORTAL_RR，绝不触碰其他记录）
    local dns_rec dns_id dns_type dns_val
    dns_rec="$(get_alidns_record_for_portal_rr)"
    if [[ -z "${dns_rec}" ]]; then
        aliyun --profile "${ADMIN_PROFILE}" alidns AddDomainRecord \
            --DomainName "${BASE_DOMAIN}" \
            --RR "${PORTAL_RR}" \
            --Type CNAME \
            --Value "${cdn_cname}" \
            --TTL 600 >/dev/null
        vr_log_ok "4/5 已创建 Alidns CNAME 记录（RR=${PORTAL_RR} -> CDN）。"
    else
        IFS='|' read -r dns_id dns_type dns_val <<< "${dns_rec}"
        if [[ "${dns_type}" != "CNAME" ]]; then
            vr_log_fail "4/5 Alidns 记录 RR=${PORTAL_RR} 已存在且类型为 ${dns_type}（非 CNAME），拒绝覆盖，请人工核查！"
        fi
        if [[ "${dns_val}" == "${cdn_cname}" ]]; then
            vr_log_ok "4/5 Alidns CNAME 记录已存在且与 CDN 分配值一致（RR=${PORTAL_RR}）。"
        else
            aliyun --profile "${ADMIN_PROFILE}" alidns UpdateDomainRecord \
                --RecordId "${dns_id}" \
                --RR "${PORTAL_RR}" \
                --Type CNAME \
                --Value "${cdn_cname}" \
                --TTL 600 >/dev/null
            vr_log_ok "4/5 已更新 Alidns CNAME 记录指向当前 CDN（RR=${PORTAL_RR}）。"
        fi
    fi

    # 6. 后置双项目与 vr /health 核验
    vr_probe_cohosted_health "POST-PORTAL-PREPARE" "apply"
    probe_vr_health "POST-PORTAL-PREPARE" "apply"
    vr_log_ok "5/5 后置守护探活全部通过，既有共存项目与 vr 远控服务 100% 零影响。"

    print_console_anti_abuse_checklist
    vr_log_ok "prepare-portal-cloud.sh --apply 全部完成。"
}

main() {
    vr_assert_static_isolation "${SCRIPT_DIR}"
    vr_assert_portal_isolation "${SCRIPT_DIR}"
    vr_assert_local_secret_paths "${SCRIPT_DIR}" "${REPO_ROOT}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        run_dry_run_audit
    else
        run_apply
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
