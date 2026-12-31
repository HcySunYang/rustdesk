#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# VibeRemote 门户官网与 macOS 安装包原子发布 + 秒级回滚脚本（Step P6）
#   - 100% 零触碰现有 ECS 宿主机、容器与既有共存生产项目
#   - 严格仅使用最小权限发布 profile（VR_PORTAL_RAM_PROFILE，默认 vr-portal-publisher）
#   - 默认 --dry-run 只读核验（校验 portal/dist、.dmg、.sha256、spctl 公证状态并打印计划）
#   - 显式传 --apply 时严格按原子顺序执行：
#       1) 前置共存业务与 vr /health 探活
#       2) 先上传不可变 releases/<dmg> & <.sha256> 与 assets/*（max-age=31536000, immutable）
#       3) 再上传根目录图标 favicon.svg & apple-touch-icon.png（max-age=86400）
#       4) 最后上传 releases/latest.json 与 index.html（max-age=60, must-revalidate）
#       5) 精确刷新 3 个短缓存 CDN URL（/、/index.html、/releases/latest.json）并轮询至 Complete
#       6) 复验 OSS 直连 HTTP 403 + 共存业务与 vr /health 均为 200 + 打印脱敏留证行
#   - 支持 --rollback <version>（零修改仓库文件，10 秒级原子回退至 OSS 已存历史版本）
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=deploy/lib/isolation-guard.sh
source "${SCRIPT_DIR}/lib/isolation-guard.sh"
vr_load_local_config "${SCRIPT_DIR}"

BASE_DOMAIN="${VR_BASE_DOMAIN:-example.com}"
OSS_BUCKET="${VR_PORTAL_OSS_BUCKET:-}"
OSS_ENDPOINT="${VR_PORTAL_OSS_ENDPOINT:-oss-cn-hangzhou.aliyuncs.com}"
CDN_DOMAIN="${VR_PORTAL_CDN_DOMAIN:-${VR_PORTAL_DOMAIN:-}}"
RAM_PROFILE="${VR_PORTAL_RAM_PROFILE:-vr-portal-publisher}"
USE_OSSUTIL="${VR_PORTAL_USE_OSSUTIL:-false}"
OSSUTIL_CONFIG="${VR_PORTAL_OSSUTIL_CONFIG:-}"
MIN_MACOS="${VR_PORTAL_MIN_MACOS:-macOS 12.3+}"

VR_FQDN="${VR_DOMAIN:-vr.${BASE_DOMAIN}}"
VR_HEALTH_URL="${VR_HEALTH_URL:-https://${VR_FQDN}:9443/health}"
PORTAL_DIST="${REPO_ROOT}/portal/dist"

readonly CACHE_IMMUTABLE="public, max-age=31536000, immutable"
readonly CACHE_ICON="public, max-age=86400"
readonly CACHE_SHORT="public, max-age=60, must-revalidate"
readonly MAX_WEBP_BYTES=358400

DRY_RUN=true
SKIP_COHOSTED_PROBE=false
ROLLBACK_VERSION=""
DMG_PATH_ARG=""
BUILD_NUMBER_ARG=""
NOTES_FILE_ARG=""
declare -a NOTE_ARGS=()
WORK_DIR=""

# 本地校验产出的发布元数据
VERIFIED_DMG_FILE=""
VERIFIED_SHA_FILE=""
VERIFIED_DMG_NAME=""
VERIFIED_VERSION=""
VERIFIED_BUILD_NUMBER="0"
BUILD_NUMBER_VERSION_MATCH=true
VERIFIED_NOTES_JSON="[]"
VERIFIED_SHA256=""
VERIFIED_SIZE_BYTES=""
VERIFIED_SIZE_LABEL=""
FALLBACK_VERSION_MATCH=true

cleanup_workdir() {
    if [[ -n "${WORK_DIR}" && -d "${WORK_DIR}" ]]; then
        rm -rf "${WORK_DIR}"
    fi
}
trap cleanup_workdir EXIT

usage() {
    cat <<'EOF'
用法: ./deploy/publish-portal.sh [选项]

选项:
  --dry-run              仅执行隔离断言、本地构建与安装包公证校验并打印发布计划（默认，零副作用）
  --apply                使用最小权限 RAM profile 执行原子上传与 CDN 精确刷新
  --rollback <version>   原子回滚至 OSS 已存在的不可变历史版本（如 1.5.3，严禁 latest）
  --dmg <path>           显式指定待发布 .dmg 路径（覆盖 VR_PORTAL_DMG_PATH）
  --build-number <N>     可选：显式指定正整数 buildNumber（复用历史 .dmg 仅更新官网文案时覆盖 pubspec 校验）
  --notes-file <path>    可选：从文本文件按行读取本次更新亮点写入 latest.json（忽略空行与 # 注释行，最多 8 条）
  --note <text>          可选：传入单条更新亮点（可重复指定，与 --notes-file 合并，单条 ≤ 120 字符）
  --skip-cohosted-probe  仅限 --dry-run 离线自检时跳过公网共存业务与 vr /health 探活
  -h, --help             显示帮助信息

配置来源:
  从 deploy/config.local.env.example 复制为 deploy/config.local.env（chmod 600）后填入真实 VR_PORTAL_* 参数。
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
        --rollback)
            [[ $# -ge 2 ]] || { echo "[FAIL] --rollback 需要指定版本号参数" >&2; exit 2; }
            ROLLBACK_VERSION="$2"
            shift 2
            ;;
        --dmg)
            [[ $# -ge 2 ]] || { echo "[FAIL] --dmg 需要指定 .dmg 文件路径" >&2; exit 2; }
            DMG_PATH_ARG="$2"
            shift 2
            ;;
        --build-number)
            [[ $# -ge 2 ]] || { echo "[FAIL] --build-number 需要指定正整数构建号" >&2; exit 2; }
            BUILD_NUMBER_ARG="$2"
            shift 2
            ;;
        --build-number=*)
            BUILD_NUMBER_ARG="${1#*=}"
            [[ -n "${BUILD_NUMBER_ARG}" ]] || { echo "[FAIL] --build-number 需要指定非空正整数构建号" >&2; exit 2; }
            shift
            ;;
        --notes-file)
            [[ $# -ge 2 ]] || { echo "[FAIL] --notes-file 需要指定文件路径" >&2; exit 2; }
            NOTES_FILE_ARG="$2"
            shift 2
            ;;
        --notes-file=*)
            NOTES_FILE_ARG="${1#*=}"
            [[ -n "${NOTES_FILE_ARG}" ]] || { echo "[FAIL] --notes-file 需要指定非空文件路径" >&2; exit 2; }
            shift
            ;;
        --note)
            [[ $# -ge 2 ]] || { echo "[FAIL] --note 需要指定更新说明文案" >&2; exit 2; }
            NOTE_ARGS+=("$2")
            shift 2
            ;;
        --note=*)
            NOTE_ARGS+=("${1#*=}")
            shift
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

file_size_bytes() {
    local f="$1"
    if stat -f '%z' "${f}" >/dev/null 2>&1; then
        stat -f '%z' "${f}"
    else
        stat -c '%s' "${f}"
    fi
}

format_size_label() {
    local bytes="$1"
    python3 - "${bytes}" <<'PY'
import sys
b = int(sys.argv[1])
mb = round(b / (1024 * 1024))
if mb < 1:
    kb = max(1, round(b / 1024))
    print(f"{kb} KB")
else:
    print(f"{mb} MB")
PY
}

mime_for_file() {
    local filepath="$1"
    local name
    name="$(basename "${filepath}")"
    case "${name}" in
        *.html)   printf 'text/html; charset=utf-8' ;;
        *.css)    printf 'text/css; charset=utf-8' ;;
        *.js)     printf 'application/javascript; charset=utf-8' ;;
        *.json)   printf 'application/json; charset=utf-8' ;;
        *.webp)   printf 'image/webp' ;;
        *.svg)    printf 'image/svg+xml' ;;
        *.png)    printf 'image/png' ;;
        *.jpg|*.jpeg) printf 'image/jpeg' ;;
        *.dmg)    printf 'application/x-apple-diskimage' ;;
        *.md)     printf 'text/markdown; charset=utf-8' ;;
        *.sha256) printf 'text/plain; charset=utf-8' ;;
        *)        printf 'application/octet-stream' ;;
    esac
}

oss_upload_file() {
    local local_path="$1"
    local object_key="$2"
    local cache_control="$3"
    local content_type meta
    content_type="$(mime_for_file "${local_path}")"
    meta="Content-Type:${content_type}#Cache-Control:${cache_control}"

    if [[ "${USE_OSSUTIL}" == "true" ]]; then
        local -a extra=()
        if [[ -n "${OSSUTIL_CONFIG}" ]]; then
            extra=(-c "${OSSUTIL_CONFIG}")
        fi
        ossutil cp "${local_path}" "oss://${OSS_BUCKET}/${object_key}" \
            -e "${OSS_ENDPOINT}" \
            -f \
            --meta "${meta}" \
            "${extra[@]}" >/dev/null
    else
        aliyun --profile "${RAM_PROFILE}" oss cp "${local_path}" "oss://${OSS_BUCKET}/${object_key}" \
            -e "${OSS_ENDPOINT}" \
            -f \
            --meta "${meta}" >/dev/null
    fi
}

parse_oss_ls_object_size() {
    local expected_uri="$1"
    python3 -c '
import re, sys

expected_uri = sys.argv[1]
# Match both aliyun oss ls and ossutil ls rows:
#   LastModifiedTime  Size(B)  StorageClass  ETAG  ObjectName
# Anchor strictly on the exact ObjectName URI to reject prefix-only matches (e.g. .dmg.sha256).
pattern = re.compile(r"^\S.+\s+(\d+)\s+\S+\s+\S+\s+" + re.escape(expected_uri) + r"$")
for raw in sys.stdin:
    line = raw.strip()
    if not line:
        continue
    m = pattern.match(line)
    if m:
        size = int(m.group(1))
        if size > 0:
            print(size)
            sys.exit(0)
        sys.exit(1)
sys.exit(1)
' "${expected_uri}"
}

oss_lookup_object_size() {
    local object_key="$1"
    local expected_uri="oss://${OSS_BUCKET}/${object_key}"
    local ls_out
    if [[ "${USE_OSSUTIL}" == "true" ]]; then
        local -a extra=()
        if [[ -n "${OSSUTIL_CONFIG}" ]]; then
            extra=(-c "${OSSUTIL_CONFIG}")
        fi
        ls_out="$(ossutil ls "${expected_uri}" -e "${OSS_ENDPOINT}" "${extra[@]}")" || return 1
    else
        ls_out="$(aliyun --profile "${RAM_PROFILE}" oss ls "${expected_uri}" -e "${OSS_ENDPOINT}")" || return 1
    fi
    printf '%s\n' "${ls_out}" | parse_oss_ls_object_size "${expected_uri}"
}

oss_download_file() {
    local object_key="$1"
    local local_path="$2"
    if [[ "${USE_OSSUTIL}" == "true" ]]; then
        local -a extra=()
        if [[ -n "${OSSUTIL_CONFIG}" ]]; then
            extra=(-c "${OSSUTIL_CONFIG}")
        fi
        ossutil cp "oss://${OSS_BUCKET}/${object_key}" "${local_path}" -e "${OSS_ENDPOINT}" -f "${extra[@]}" >/dev/null
    else
        aliyun --profile "${RAM_PROFILE}" oss cp "oss://${OSS_BUCKET}/${object_key}" "${local_path}" -e "${OSS_ENDPOINT}" -f >/dev/null
    fi
}

parse_pubspec_build_number() {
    local expected_version="${1:-}"
    local pubspec="${REPO_ROOT}/flutter/pubspec.yaml"

    if [[ -n "${BUILD_NUMBER_ARG}" ]]; then
        if [[ ! "${BUILD_NUMBER_ARG}" =~ ^[1-9][0-9]*$ ]]; then
            vr_log_fail "--build-number 必须为正整数（如 81），实际输入: ${BUILD_NUMBER_ARG}"
        fi
        BUILD_NUMBER_VERSION_MATCH=true
        VERIFIED_BUILD_NUMBER="${BUILD_NUMBER_ARG}"
        vr_log_ok "已采用显式指定的 --build-number=${VERIFIED_BUILD_NUMBER}。"
        return 0
    fi

    if [[ ! -f "${pubspec}" ]]; then
        BUILD_NUMBER_VERSION_MATCH=false
        VERIFIED_BUILD_NUMBER="0"
        if [[ "${DRY_RUN}" == "true" ]]; then
            vr_log_warn "未找到 ${pubspec}（dry-run 暂记 buildNumber=0）；执行 --apply 前请恢复文件或显式传入 --build-number <N>。"
            return 0
        fi
        vr_log_fail "未找到 ${pubspec}，无法校验 buildNumber！请显式传入 --build-number <N>。"
    fi

    local parsed pubspec_ver pubspec_build
    parsed="$(python3 - "${pubspec}" <<'PY'
import re, sys

pubspec_path = sys.argv[1]
try:
    with open(pubspec_path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if line.startswith("version:"):
                val = line.split(":", 1)[1].split("#", 1)[0].strip()
                m = re.match(r"^([0-9]+\.[0-9]+\.[0-9]+(?:[.-][A-Za-z0-9]+)?)(?:\+(\d+))?$", val)
                if m:
                    ver = m.group(1) or ""
                    build = m.group(2) or ""
                    print(f"{ver}\t{build}")
                    sys.exit(0)
                break
except Exception:
    pass
print("\t")
PY
)"
    IFS=$'\t' read -r pubspec_ver pubspec_build <<< "${parsed}"

    if [[ -n "${expected_version}" && "${pubspec_ver}" != "${expected_version}" ]]; then
        BUILD_NUMBER_VERSION_MATCH=false
        VERIFIED_BUILD_NUMBER="0"
        if [[ "${DRY_RUN}" == "true" ]]; then
            vr_log_warn "flutter/pubspec.yaml 版本（${pubspec_ver:-missing}+${pubspec_build:-missing}）与待发布安装包版本（${expected_version}）不一致（dry-run 暂记 buildNumber=0）；执行 --apply 前须同步 flutter/pubspec.yaml 或显式传入 --build-number <N>！"
            return 0
        fi
        vr_log_fail "flutter/pubspec.yaml 版本（${pubspec_ver:-missing}+${pubspec_build:-missing}）与待发布安装包版本（${expected_version}）不一致！请同步 flutter/pubspec.yaml 或显式传入 --build-number <N>。"
    fi

    if [[ ! "${pubspec_build}" =~ ^[1-9][0-9]*$ ]]; then
        BUILD_NUMBER_VERSION_MATCH=false
        VERIFIED_BUILD_NUMBER="0"
        if [[ "${DRY_RUN}" == "true" ]]; then
            vr_log_warn "flutter/pubspec.yaml 缺少合法正整数 +buildNumber（当前: ${pubspec_ver:-missing}+${pubspec_build:-missing}，dry-run 暂记 buildNumber=0）；执行 --apply 前须补齐或传入 --build-number <N>。"
            return 0
        fi
        vr_log_fail "flutter/pubspec.yaml 缺少合法正整数 +buildNumber（当前: ${pubspec_ver:-missing}+${pubspec_build:-missing}），请补齐或显式传入 --build-number <N>。"
    fi

    BUILD_NUMBER_VERSION_MATCH=true
    VERIFIED_BUILD_NUMBER="${pubspec_build}"
}

collect_release_notes_json() {
    local resolved_notes_file=""
    if [[ -n "${NOTES_FILE_ARG}" ]]; then
        resolved_notes_file="$(vr_resolve_path "${REPO_ROOT}" "${NOTES_FILE_ARG}")"
        [[ -f "${resolved_notes_file}" ]] \
            || vr_log_fail "指定的 --notes-file 不存在或不是常规文件: ${NOTES_FILE_ARG}"
    fi
    python3 - "${resolved_notes_file}" "${NOTE_ARGS[@]+"${NOTE_ARGS[@]}"}" <<'PY'
import json, sys

notes_file = sys.argv[1]
cli_notes = sys.argv[2:]
notes = []

def add_note(raw: str) -> None:
    text = raw.strip()
    if not text:
        return
    if len(notes) >= 8:
        return
    notes.append(text[:120])

if notes_file:
    with open(notes_file, "r", encoding="utf-8") as f:
        for raw in f:
            stripped = raw.strip()
            if not stripped or stripped.startswith("#"):
                continue
            add_note(stripped)

for item in cli_notes:
    add_note(item)

print(json.dumps(notes, ensure_ascii=False))
PY
}

generate_latest_json() {
    local out_path="$1"
    local version="$2"
    local filename="$3"
    local size_bytes="$4"
    local size_label="$5"
    local sha256_hex="$6"
    local min_macos="$7"
    local build_number="${8:-0}"
    local release_notes_json="${9:-[]}"

    python3 - "${out_path}" "${version}" "${filename}" "${size_bytes}" "${size_label}" "${sha256_hex}" "${min_macos}" "${build_number}" "${release_notes_json}" <<'PY'
import datetime, json, sys

(
    out_path,
    version,
    filename,
    size_bytes,
    size_label,
    sha256_hex,
    min_macos,
    build_number,
    release_notes_json,
) = sys.argv[1:10]

raw_notes = json.loads(release_notes_json) if release_notes_json else []
if not isinstance(raw_notes, list):
    raise SystemExit("releaseNotes must be a JSON array")
notes = []
for item in raw_notes:
    text = str(item).strip()
    if not text:
        continue
    notes.append(text[:120])
    if len(notes) >= 8:
        break

payload = {
    "version": version,
    "buildNumber": int(build_number),
    "filename": filename,
    "url": f"/releases/{filename}",
    "sizeBytes": int(size_bytes),
    "sizeLabel": size_label,
    "sha256": sha256_hex,
    "minMacOS": min_macos,
    "publishedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "releaseNotes": notes,
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(payload, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY
}

refresh_cdn_short_cache_urls() {
    local refresh_paths
    refresh_paths="$(printf 'https://%s/\nhttps://%s/index.html\nhttps://%s/features.html\nhttps://%s/network.html\nhttps://%s/tailscale.html\nhttps://%s/tailscale-agent-guide.md\nhttps://%s/faq.html\nhttps://%s/releases/latest.json\nhttps://%s/legal/terms.html\nhttps://%s/legal/privacy.html\nhttps://%s/contact-wechat-qr.jpg' \
        "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}" "${CDN_DOMAIN}")"

    local refresh_json task_id
    refresh_json="$(aliyun --profile "${RAM_PROFILE}" cdn RefreshObjectCaches \
        --ObjectType File \
        --ObjectPath "${refresh_paths}")"
    task_id="$(printf '%s' "${refresh_json}" | python3 -c '
import json, sys
data = json.load(sys.stdin)
print(data.get("RefreshTaskId", ""))
')"
    [[ -n "${task_id}" ]] || vr_log_fail "CDN 刷新提交失败，未获取到 RefreshTaskId！"
    vr_log_ok "已提交 CDN 精确刷新（11 个短缓存 URL，TaskId=${task_id}），开始轮询至 Complete..."

    local task_json status
    for _ in $(seq 1 60); do
        task_json="$(aliyun --profile "${RAM_PROFILE}" cdn DescribeRefreshTasks --TaskId "${task_id}")"
        status="$(printf '%s' "${task_json}" | python3 -c '
import json, sys
tasks = json.load(sys.stdin).get("Tasks", {}).get("CDNTask", [])
if not tasks:
    print("")
    sys.exit(0)
statuses = [t.get("Status", "") for t in tasks]
if any(s == "Failed" for s in statuses):
    print("Failed")
elif all(s == "Complete" for s in statuses):
    print("Complete")
else:
    print(statuses[0])
')"
        if [[ "${status}" == "Complete" ]]; then
            vr_log_ok "CDN 精确刷新已完成（TaskId=${task_id}, Status=Complete）。"
            return 0
        elif [[ "${status}" == "Failed" ]]; then
            vr_log_fail "CDN 精确刷新失败（TaskId=${task_id}, Status=Failed）！"
        fi
        sleep 3
    done
    vr_log_fail "CDN 精确刷新轮询超时（TaskId=${task_id}，等待 180 秒仍未 Complete）！"
}

verify_oss_direct_403() {
    local code
    code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "https://${OSS_BUCKET}.${OSS_ENDPOINT}/index.html" 2>/dev/null || printf '000')"
    if [[ "${code}" != "403" ]]; then
        vr_log_fail "私有 OSS 直连校验失败：期望 HTTP 403，实际返回 HTTP ${code}！"
    fi
    vr_log_ok "私有 OSS 直连复验通过（https://<OSS_BUCKET>.${OSS_ENDPOINT}/index.html -> HTTP 403）。"
}

print_deployment_log_row() {
    local action="$1"
    local version="$2"
    local sha_short="$3"
    local ts
    ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '\n'
    printf '[INFO] 脱敏发布留证行（可直接追加至 docs/viberemote/infra/deployment-log.md）：\n'
    # shellcheck disable=SC2016
    printf '| %s | portal-%s | v%s (`%s…`) | OSS 403 · CDN 刷新 Complete · 共存项目与 vr /health 均 200 |\n' \
        "${ts}" "${action}" "${version}" "${sha_short}"
}

validate_semver_version() {
    local ver="$1"
    local label="$2"
    if [[ -z "${ver}" ]]; then
        vr_log_fail "${label} 不能为空。"
    fi
    if [[ "${ver}" == *\\* ]] || printf '%s' "${ver}" | grep -Eqi 'latest|/|\.\.'; then
        vr_log_fail "${label} 严禁包含 latest 或路径穿越字符: ${ver}"
    fi
    if ! printf '%s' "${ver}" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)?$'; then
        vr_log_fail "${label} 格式非法（期望如 1.5.3 或 1.5.3-rc1）: ${ver}"
    fi
}

verify_local_portal_and_dmg() {
    vr_log_info "=== 执行本地门户构建产物与 macOS 安装包严格校验 ==="

    # 1. 校验 portal/dist 结构、哈希资产、WebP 大小与内容红线
    [[ -s "${PORTAL_DIST}/index.html" ]] \
        || vr_log_fail "缺少门户构建产物: ${PORTAL_DIST}/index.html（请先在 portal/ 执行 npm run build）"
    [[ -s "${PORTAL_DIST}/features.html" ]] \
        || vr_log_fail "缺少门户构建产物: ${PORTAL_DIST}/features.html（请先在 portal/ 执行 npm run build）"
    [[ -s "${PORTAL_DIST}/network.html" ]] \
        || vr_log_fail "缺少门户构建产物: ${PORTAL_DIST}/network.html（请先在 portal/ 执行 npm run build）"
    [[ -s "${PORTAL_DIST}/tailscale.html" ]] \
        || vr_log_fail "缺少门户构建产物: ${PORTAL_DIST}/tailscale.html（请先在 portal/ 执行 npm run build）"
    [[ -s "${PORTAL_DIST}/tailscale-agent-guide.md" ]] \
        || vr_log_fail "缺少 Tailscale Agent 指南: ${PORTAL_DIST}/tailscale-agent-guide.md（请先在 portal/ 执行 npm run build）"
    [[ -s "${PORTAL_DIST}/faq.html" ]] \
        || vr_log_fail "缺少门户构建产物: ${PORTAL_DIST}/faq.html（请先在 portal/ 执行 npm run build）"
    [[ -d "${PORTAL_DIST}/assets" ]] \
        || vr_log_fail "缺少门户静态资产目录: ${PORTAL_DIST}/assets"
    [[ -s "${PORTAL_DIST}/favicon.svg" ]] \
        || vr_log_fail "缺少根目录图标: ${PORTAL_DIST}/favicon.svg"
    [[ -s "${PORTAL_DIST}/apple-touch-icon.png" ]] \
        || vr_log_fail "缺少 Apple Touch 图标: ${PORTAL_DIST}/apple-touch-icon.png"
    [[ -s "${PORTAL_DIST}/contact-wechat-qr.jpg" ]] \
        || vr_log_fail "缺少联系我们二维码: ${PORTAL_DIST}/contact-wechat-qr.jpg"
    [[ -s "${PORTAL_DIST}/legal/terms.html" ]] \
        || vr_log_fail "缺少法律协议页面: ${PORTAL_DIST}/legal/terms.html"
    [[ -s "${PORTAL_DIST}/legal/privacy.html" ]] \
        || vr_log_fail "缺少隐私政策页面: ${PORTAL_DIST}/legal/privacy.html"

    local css_count=0 js_count=0 webp_count=0
    local asset_file asset_name asset_size
    while IFS= read -r asset_file; do
        asset_name="$(basename "${asset_file}")"
        if [[ "${asset_name}" =~ ^[^.]+\.[A-Za-z0-9_-]+\.css$ ]]; then
            css_count=$((css_count + 1))
        elif [[ "${asset_name}" =~ ^[^.]+\.[A-Za-z0-9_-]+\.js$ ]]; then
            js_count=$((js_count + 1))
        elif [[ "${asset_name}" == *.webp ]]; then
            asset_size="$(file_size_bytes "${asset_file}")"
            if [[ "${asset_size}" -ge "${MAX_WEBP_BYTES}" ]]; then
                vr_log_fail "WebP 截图超过 350 KB（358400 B）限制: ${asset_name} (${asset_size} B)"
            fi
            webp_count=$((webp_count + 1))
            vr_log_ok "WebP 体积达标: ${asset_name} (${asset_size} B < ${MAX_WEBP_BYTES} B)"
        fi
    done < <(find "${PORTAL_DIST}/assets" -maxdepth 1 -type f | sort)

    [[ "${css_count}" -ge 1 ]] || vr_log_fail "portal/dist/assets/ 缺少带 content-hash 的 .css 文件！"
    [[ "${js_count}" -ge 1 ]] || vr_log_fail "portal/dist/assets/ 缺少带 content-hash 的 .js 文件！"
    [[ "${webp_count}" -ge 1 ]] || vr_log_fail "portal/dist/assets/ 至少须包含 1 张 .webp 截图（Portal v4 首页/功能页改用纯矢量精绘，network.html 保留 1 张），当前检测到 ${webp_count} 张！"

    # 扫描所有 HTML 页面与 assets/*.js：0 处 GitHub / RustDesk / fonts.googleapis
    local forbidden_hits=""
    local scan_targets=(
        "${PORTAL_DIST}/index.html"
        "${PORTAL_DIST}/features.html"
        "${PORTAL_DIST}/network.html"
        "${PORTAL_DIST}/tailscale.html"
        "${PORTAL_DIST}/tailscale-agent-guide.md"
        "${PORTAL_DIST}/faq.html"
        "${PORTAL_DIST}/legal/terms.html"
        "${PORTAL_DIST}/legal/privacy.html"
    )
    local js_file
    while IFS= read -r js_file; do
        scan_targets+=("${js_file}")
    done < <(find "${PORTAL_DIST}/assets" -maxdepth 1 -type f -name '*.js' | sort)

    forbidden_hits="$(grep -Eni 'github|rustdesk|fonts\.googleapis' "${scan_targets[@]}" || true)"
    if [[ -n "${forbidden_hits}" ]]; then
        vr_log_fail "门户产物触发内容红线（检测到 GitHub / RustDesk / fonts.googleapis 外链或词条）：\n${forbidden_hits}"
    fi
    vr_log_ok "portal/dist 校验通过（5 页 HTML + Agent MD · ${css_count} CSS · ${js_count} JS · ${webp_count} WebP · 0 违规词条）。"

    # 2. 校验 DMG 与 .sha256 存在及不可变文件名规范
    local dmg_rel="${DMG_PATH_ARG:-${VR_PORTAL_DMG_PATH:-deploy/out/VibeRemote-1.5.3-arm64.dmg}}"
    VERIFIED_DMG_FILE="$(vr_resolve_path "${REPO_ROOT}" "${dmg_rel}")"
    VERIFIED_SHA_FILE="${VERIFIED_DMG_FILE}.sha256"

    [[ -f "${VERIFIED_DMG_FILE}" ]] || vr_log_fail "缺少 macOS 安装包: ${VERIFIED_DMG_FILE}"
    [[ -f "${VERIFIED_SHA_FILE}" ]] || vr_log_fail "缺少安装包校验文件: ${VERIFIED_SHA_FILE}"

    VERIFIED_DMG_NAME="$(basename "${VERIFIED_DMG_FILE}")"
    if printf '%s' "${VERIFIED_DMG_NAME}" | grep -Eqi 'latest'; then
        vr_log_fail "严禁发布覆写型文件名（含 latest）: ${VERIFIED_DMG_NAME}"
    fi
    if [[ ! "${VERIFIED_DMG_NAME}" =~ ^VibeRemote-([0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)?)-arm64\.dmg$ ]]; then
        vr_log_fail "安装包文件名不符合不可变版本规范（VibeRemote-<ver>-arm64.dmg）: ${VERIFIED_DMG_NAME}"
    fi
    VERIFIED_VERSION="${BASH_REMATCH[1]}"
    vr_log_ok "不可变安装包文件名校验通过: ${VERIFIED_DMG_NAME}（version=${VERIFIED_VERSION}）"

    # 3. 校验 SHA-256 与 .sha256 文件严格一致（兼容 `<hash>  <name>` 与 `<hash> *<name>`）
    local parsed_sha recorded_hash recorded_name actual_hash
    parsed_sha="$(python3 - "${VERIFIED_SHA_FILE}" <<'PY'
import re, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    for raw in f:
        line = raw.strip()
        if not line:
            continue
        m = re.match(r'^([0-9a-fA-F]{64})(?:\s+\*?(.+))?$', line)
        if not m:
            sys.exit(2)
        h = m.group(1).lower()
        name = (m.group(2) or "").strip()
        print(f"{h}\t{name}")
        sys.exit(0)
sys.exit(1)
PY
)" || vr_log_fail "无法解析 SHA-256 校验文件（须包含合法 64 位十六进制哈希）: ${VERIFIED_SHA_FILE}"

    IFS=$'\t' read -r recorded_hash recorded_name <<< "${parsed_sha}"
    if [[ -n "${recorded_name}" && "$(basename "${recorded_name}")" != "${VERIFIED_DMG_NAME}" ]]; then
        vr_log_fail ".sha256 记录的文件名（${recorded_name}）与目标安装包（${VERIFIED_DMG_NAME}）不一致！"
    fi

    actual_hash="$(vr_compute_sha256 "${VERIFIED_DMG_FILE}" | awk '{print tolower($1)}')"
    if [[ "${actual_hash}" != "${recorded_hash}" ]]; then
        vr_log_fail "安装包 SHA-256 校验不匹配！实际=${actual_hash}，记录=${recorded_hash}"
    fi
    VERIFIED_SHA256="${actual_hash}"
    VERIFIED_SIZE_BYTES="$(file_size_bytes "${VERIFIED_DMG_FILE}")"
    VERIFIED_SIZE_LABEL="$(format_size_label "${VERIFIED_SIZE_BYTES}")"
    vr_log_ok "SHA-256 校验匹配: ${VERIFIED_SHA256:0:16}… (${VERIFIED_SIZE_BYTES} B / ${VERIFIED_SIZE_LABEL})"

    # 4. macOS Gatekeeper / 公证票据校验
    if [[ "$(uname -s)" == "Darwin" ]]; then
        vr_require_cmd spctl
        local spctl_out
        if ! spctl_out="$(spctl -a -t open --context context:primary-signature -vv "${VERIFIED_DMG_FILE}" 2>&1)"; then
            vr_log_fail "spctl 签名公证校验失败:\n${spctl_out}"
        fi
        if ! printf '%s' "${spctl_out}" | grep -Fq "Notarized Developer ID"; then
            vr_log_fail "spctl 输出未包含 Notarized Developer ID:\n${spctl_out}"
        fi
        vr_log_ok "macOS spctl 校验通过（Notarized Developer ID）。"

        if command -v xcrun >/dev/null 2>&1; then
            if ! xcrun stapler validate "${VERIFIED_DMG_FILE}" >/dev/null 2>&1; then
                vr_log_fail "xcrun stapler validate 失败：安装包未装订有效 Apple 公证票据！"
            fi
            vr_log_ok "macOS xcrun stapler validate 通过（公证票据已装订）。"
        fi
    else
        vr_log_warn "当前非 macOS 环境，跳过本地 spctl / stapler 校验。"
    fi

    # 5. 校验 portal/dist/index.html 内置 fallback .dmg 文件名与待发布版本一致
    local fallback_check
    fallback_check="$(python3 - "${PORTAL_DIST}/index.html" "${VERIFIED_DMG_NAME}" <<'PY'
import re, sys
html_path, expected = sys.argv[1], sys.argv[2]
with open(html_path, "r", encoding="utf-8") as f:
    content = f.read()
found = sorted(set(re.findall(r'VibeRemote-[A-Za-z0-9._-]+-arm64\.dmg', content)))
if not found:
    print("MISSING")
elif found == [expected]:
    print("MATCH")
else:
    print("MISMATCH:" + ",".join(found))
PY
)"
    if [[ "${fallback_check}" == "MATCH" ]]; then
        FALLBACK_VERSION_MATCH=true
        vr_log_ok "portal/dist/index.html 内置 fallback 下载链接与待发布版本一致（${VERIFIED_DMG_NAME}）。"
    else
        FALLBACK_VERSION_MATCH=false
        if [[ "${DRY_RUN}" == "true" ]]; then
            vr_log_warn "portal/dist/index.html 内置 fallback 链接（${fallback_check}）与 ${VERIFIED_DMG_NAME} 不一致！执行 --apply 前必须重新构建匹配版本。"
        else
            vr_log_fail "portal/dist/index.html 内置 fallback 链接（${fallback_check}）与待发布安装包（${VERIFIED_DMG_NAME}）不一致，禁止发布！"
        fi
    fi
}

run_publish_dry_run() {
    verify_local_portal_and_dmg
    parse_pubspec_build_number "${VERIFIED_VERSION}"
    VERIFIED_NOTES_JSON="$(collect_release_notes_json)"
    local notes_count
    notes_count="$(python3 -c 'import json, sys; print(len(json.loads(sys.argv[1])))' "${VERIFIED_NOTES_JSON}")"
    vr_log_ok "发布元数据 V1.1 已就绪（buildNumber=${VERIFIED_BUILD_NUMBER}, releaseNotes=${notes_count} 条）。"

    if [[ "${SKIP_COHOSTED_PROBE}" == "false" ]]; then
        vr_probe_cohosted_health "DRY-RUN" "dry-run"
        probe_vr_health "DRY-RUN" "dry-run"
    else
        vr_log_info "[DRY-RUN] 已按 --skip-cohosted-probe 跳过公网探活。"
    fi

    local var_name var_val
    for var_name in VR_PORTAL_OSS_BUCKET VR_PORTAL_OSS_ENDPOINT VR_PORTAL_CDN_DOMAIN VR_PORTAL_RAM_PROFILE; do
        var_val="${!var_name:-}"
        if vr_is_placeholder_value "${var_val}"; then
            vr_log_todo "配置项 ${var_name} 尚未填写真实值（--apply 前需在 deploy/config.local.env 中补齐）。"
        else
            vr_log_ok "配置项 ${var_name} 已配置（<configured>）。"
        fi
    done

    if [[ "${USE_OSSUTIL}" == "true" ]]; then
        if command -v ossutil >/dev/null 2>&1; then
            vr_log_ok "上传后端: ossutil（已就绪）。"
        else
            vr_log_todo "上传后端配置为 ossutil 但本机未检测到 ossutil 命令。"
        fi
    else
        if command -v aliyun >/dev/null 2>&1 && check_aliyun_profile_exists "${RAM_PROFILE}"; then
            vr_log_ok "上传后端: aliyun oss（最小权限 profile=${RAM_PROFILE} 已就绪）。"
        else
            vr_log_todo "最小权限发布 profile（${RAM_PROFILE}）尚未就绪（请先执行 prepare-portal-cloud.sh --apply）。"
        fi
    fi

    vr_log_info "=== 原子发布执行计划（--apply 时将严格按以下顺序执行，零触碰现有 ECS）==="
    vr_log_info "  1) 前置探活: 共存生产业务 + vr /health 均须返回 HTTP 200"
    vr_log_info "  2) 上传不可变安装包（Cache-Control: ${CACHE_IMMUTABLE}）："
    vr_log_info "     - releases/${VERIFIED_DMG_NAME} ($(mime_for_file "${VERIFIED_DMG_FILE}"))"
    vr_log_info "     - releases/${VERIFIED_DMG_NAME}.sha256 ($(mime_for_file "${VERIFIED_SHA_FILE}"))"
    vr_log_info "  3) 上传不可变内容哈希前端资产（Cache-Control: ${CACHE_IMMUTABLE}）："
    local asset_file asset_name
    while IFS= read -r asset_file; do
        asset_name="$(basename "${asset_file}")"
        vr_log_info "     - assets/${asset_name} ($(mime_for_file "${asset_file}"))"
    done < <(find "${PORTAL_DIST}/assets" -maxdepth 1 -type f | sort)
    vr_log_info "  4) 上传根目录静态资源（Cache-Control: ${CACHE_ICON}）："
    vr_log_info "     - favicon.svg ($(mime_for_file "${PORTAL_DIST}/favicon.svg"))"
    vr_log_info "     - apple-touch-icon.png ($(mime_for_file "${PORTAL_DIST}/apple-touch-icon.png"))"
    vr_log_info "     - contact-wechat-qr.jpg ($(mime_for_file "${PORTAL_DIST}/contact-wechat-qr.jpg"))"
    vr_log_info "  5) 生成临时 releases/latest.json（v${VERIFIED_VERSION}+${VERIFIED_BUILD_NUMBER} / ${VERIFIED_SIZE_LABEL} / notes=${notes_count}）并按顺序上传短缓存入口（Cache-Control: ${CACHE_SHORT}）："
    vr_log_info "     - legal/terms.html (text/html; charset=utf-8)"
    vr_log_info "     - legal/privacy.html (text/html; charset=utf-8)"
    vr_log_info "     - features.html (text/html; charset=utf-8)"
    vr_log_info "     - network.html (text/html; charset=utf-8)"
    vr_log_info "     - tailscale.html (text/html; charset=utf-8)"
    vr_log_info "     - tailscale-agent-guide.md (text/markdown; charset=utf-8)"
    vr_log_info "     - faq.html (text/html; charset=utf-8)"
    vr_log_info "     - releases/latest.json (application/json; charset=utf-8)"
    vr_log_info "     - index.html (text/html; charset=utf-8)"
    vr_log_info "  6) 仅精确刷新 11 个 CDN 短缓存 URL 并轮询至 Complete："
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/index.html"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/features.html"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/network.html"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/tailscale.html"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/tailscale-agent-guide.md"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/faq.html"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/releases/latest.json"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/legal/terms.html"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/legal/privacy.html"
    vr_log_info "     - https://<VR_PORTAL_CDN_DOMAIN>/contact-wechat-qr.jpg"
    vr_log_info "  7) 后置校验: 私有 OSS 直连 HTTP 403 + 共存业务与 vr /health 均为 HTTP 200"

    if [[ "${FALLBACK_VERSION_MATCH}" == "false" ]]; then
        vr_log_warn "注意：当前 index.html 内置 fallback 与目标 .dmg 版本不一致，--apply 时会被硬拦截。"
    fi
    if [[ "${BUILD_NUMBER_VERSION_MATCH}" == "false" ]]; then
        vr_log_warn "注意：当前 flutter/pubspec.yaml 版本与目标 .dmg 不一致，--apply 时会被硬拦截（请同步 pubspec.yaml 或显式传入 --build-number <N>）。"
    fi
    vr_log_ok "publish-portal.sh --dry-run 预检通过（0 云端变更、0 本机写操作）。"
}

run_publish_apply() {
    vr_require_cmd aliyun
    vr_require_cmd python3
    vr_require_cmd curl
    if [[ "${USE_OSSUTIL}" == "true" ]]; then
        vr_require_cmd ossutil
    fi

    vr_assert_no_placeholder_config \
        VR_PORTAL_OSS_BUCKET \
        VR_PORTAL_OSS_ENDPOINT \
        VR_PORTAL_CDN_DOMAIN \
        VR_PORTAL_RAM_PROFILE

    check_aliyun_profile_exists "${RAM_PROFILE}" \
        || vr_log_fail "未找到最小权限发布 profile: ${RAM_PROFILE}，请先执行 prepare-portal-cloud.sh --apply。"

    verify_local_portal_and_dmg
    parse_pubspec_build_number "${VERIFIED_VERSION}"
    VERIFIED_NOTES_JSON="$(collect_release_notes_json)"

    vr_log_info "=== VibeRemote 门户官网原子发布（--apply · profile=${RAM_PROFILE}）==="

    # 1. 发布前守护探活
    vr_probe_cohosted_health "PRE-PORTAL-PUBLISH" "apply"
    probe_vr_health "PRE-PORTAL-PUBLISH" "apply"

    # 2. 先上传不可变安装包与校验文件
    vr_log_info "1/5 上传不可变安装包与 SHA-256 校验文件..."
    oss_upload_file "${VERIFIED_DMG_FILE}" "releases/${VERIFIED_DMG_NAME}" "${CACHE_IMMUTABLE}"
    oss_upload_file "${VERIFIED_SHA_FILE}" "releases/${VERIFIED_DMG_NAME}.sha256" "${CACHE_IMMUTABLE}"
    vr_log_ok "1/5 已上传 releases/${VERIFIED_DMG_NAME} 及 .sha256（immutable）。"

    # 3. 上传不可变哈希前端资产
    vr_log_info "2/5 上传不可变哈希前端资产（assets/*）..."
    local asset_file asset_name uploaded_assets=0
    while IFS= read -r asset_file; do
        asset_name="$(basename "${asset_file}")"
        oss_upload_file "${asset_file}" "assets/${asset_name}" "${CACHE_IMMUTABLE}"
        uploaded_assets=$((uploaded_assets + 1))
    done < <(find "${PORTAL_DIST}/assets" -maxdepth 1 -type f | sort)
    vr_log_ok "2/5 已上传 ${uploaded_assets} 个前端哈希资产（immutable）。"

    # 4. 上传根目录静态资源（图标 + 联系我们二维码）
    vr_log_info "3/5 上传根目录静态资源（favicon.svg / apple-touch-icon.png / contact-wechat-qr.jpg）..."
    oss_upload_file "${PORTAL_DIST}/favicon.svg" "favicon.svg" "${CACHE_ICON}"
    oss_upload_file "${PORTAL_DIST}/apple-touch-icon.png" "apple-touch-icon.png" "${CACHE_ICON}"
    oss_upload_file "${PORTAL_DIST}/contact-wechat-qr.jpg" "contact-wechat-qr.jpg" "${CACHE_ICON}"
    vr_log_ok "3/5 已上传根目录静态资源（max-age=86400）。"

    # 5. 生成临时 latest.json 并最后切换入口（先 latest.json，后 index.html）
    WORK_DIR="$(mktemp -d)"
    local latest_json_path="${WORK_DIR}/latest.json"
    generate_latest_json \
        "${latest_json_path}" \
        "${VERIFIED_VERSION}" \
        "${VERIFIED_DMG_NAME}" \
        "${VERIFIED_SIZE_BYTES}" \
        "${VERIFIED_SIZE_LABEL}" \
        "${VERIFIED_SHA256}" \
        "${MIN_MACOS}" \
        "${VERIFIED_BUILD_NUMBER}" \
        "${VERIFIED_NOTES_JSON}"

    vr_log_info "4/5 切换短缓存入口（legal/*.html -> 子页 HTML -> releases/latest.json -> index.html）..."
    oss_upload_file "${PORTAL_DIST}/legal/terms.html" "legal/terms.html" "${CACHE_SHORT}"
    oss_upload_file "${PORTAL_DIST}/legal/privacy.html" "legal/privacy.html" "${CACHE_SHORT}"
    oss_upload_file "${PORTAL_DIST}/features.html" "features.html" "${CACHE_SHORT}"
    oss_upload_file "${PORTAL_DIST}/network.html" "network.html" "${CACHE_SHORT}"
    oss_upload_file "${PORTAL_DIST}/tailscale.html" "tailscale.html" "${CACHE_SHORT}"
    oss_upload_file "${PORTAL_DIST}/tailscale-agent-guide.md" "tailscale-agent-guide.md" "${CACHE_SHORT}"
    oss_upload_file "${PORTAL_DIST}/faq.html" "faq.html" "${CACHE_SHORT}"
    oss_upload_file "${latest_json_path}" "releases/latest.json" "${CACHE_SHORT}"
    oss_upload_file "${PORTAL_DIST}/index.html" "index.html" "${CACHE_SHORT}"
    vr_log_ok "4/5 已原子切换 legal/*.html、4 张子页 HTML、tailscale-agent-guide.md、releases/latest.json 与 index.html（max-age=60, must-revalidate）。"

    # 6. 精确刷新 11 个短缓存 CDN URL
    vr_log_info "5/5 精确刷新 11 个短缓存 CDN URL..."
    refresh_cdn_short_cache_urls

    # 7. 后置校验
    verify_oss_direct_403
    vr_probe_cohosted_health "POST-PORTAL-PUBLISH" "apply"
    probe_vr_health "POST-PORTAL-PUBLISH" "apply"

    print_deployment_log_row "publish" "${VERIFIED_VERSION}" "${VERIFIED_SHA256:0:12}"
    vr_log_ok "publish-portal.sh --apply 原子发布全部完成（v${VERIFIED_VERSION}）。"
}

run_rollback_dry_run() {
    validate_semver_version "${ROLLBACK_VERSION}" "--rollback 版本号"
    VERIFIED_NOTES_JSON="$(collect_release_notes_json)"

    local target_dmg="VibeRemote-${ROLLBACK_VERSION}-arm64.dmg"
    local target_sha="${target_dmg}.sha256"

    vr_log_info "=== VibeRemote 门户官网原子回滚预检（--dry-run --rollback ${ROLLBACK_VERSION}，零变更）==="

    if [[ "${SKIP_COHOSTED_PROBE}" == "false" ]]; then
        vr_probe_cohosted_health "DRY-RUN-ROLLBACK" "dry-run"
        probe_vr_health "DRY-RUN-ROLLBACK" "dry-run"
    else
        vr_log_info "[DRY-RUN-ROLLBACK] 已按 --skip-cohosted-probe 跳过公网探活。"
    fi

    local var_name var_val
    for var_name in VR_PORTAL_OSS_BUCKET VR_PORTAL_OSS_ENDPOINT VR_PORTAL_CDN_DOMAIN VR_PORTAL_RAM_PROFILE; do
        var_val="${!var_name:-}"
        if vr_is_placeholder_value "${var_val}"; then
            vr_log_todo "配置项 ${var_name} 尚未填写真实值（--apply 回滚前需在 deploy/config.local.env 中补齐）。"
        else
            vr_log_ok "配置项 ${var_name} 已配置（<configured>）。"
        fi
    done

    if [[ -s "${PORTAL_DIST}/index.html" ]]; then
        vr_log_ok "本地存在备用模板 portal/dist/index.html（--apply 将优先拉取云端 index.html 并在临时目录改写，绝不修改仓库跟踪文件）。"
    else
        vr_log_info "本地无 portal/dist/index.html，--apply 将直接从私有 OSS 拉取现有 index.html 并在临时目录改写。"
    fi

    vr_log_info "回滚执行计划（--apply --rollback ${ROLLBACK_VERSION}，仅使用最小权限 profile=${RAM_PROFILE}）："
    vr_log_info "  1) 前置探活: 共存生产业务 + vr /health 均须返回 HTTP 200"
    vr_log_info "  2) 核验 OSS 中已存在不可变对象 releases/${target_dmg} 与 releases/${target_sha}（任一缺失立即中止）"
    vr_log_info "  3) 通过 oss ls 读取 releases/${target_dmg} 对象大小（仅需 oss:ListObjects）并下载 releases/${target_sha} 校验 64 位 SHA-256"
    vr_log_info "  4) 在 mktemp 临时目录生成指向 v${ROLLBACK_VERSION} 的 latest.json，并改写 index.html 内置 fallback 链接为 /releases/${target_dmg}（零修改仓库文件）"
    vr_log_info "  5) 上传 releases/latest.json 与 index.html（Cache-Control: ${CACHE_SHORT}）"
    vr_log_info "  6) 精确刷新 3 个短缓存 CDN URL（/、/index.html、/releases/latest.json）并轮询至 Complete"
    vr_log_info "  7) 后置复验: 私有 OSS 直连 HTTP 403 + 共存业务与 vr /health 均为 HTTP 200"

    vr_log_ok "publish-portal.sh --dry-run --rollback ${ROLLBACK_VERSION} 预检通过（0 云端变更、0 本机写操作）。"
}

run_rollback_apply() {
    validate_semver_version "${ROLLBACK_VERSION}" "--rollback 版本号"
    VERIFIED_NOTES_JSON="$(collect_release_notes_json)"

    vr_require_cmd aliyun
    vr_require_cmd python3
    vr_require_cmd curl
    if [[ "${USE_OSSUTIL}" == "true" ]]; then
        vr_require_cmd ossutil
    fi

    vr_assert_no_placeholder_config \
        VR_PORTAL_OSS_BUCKET \
        VR_PORTAL_OSS_ENDPOINT \
        VR_PORTAL_CDN_DOMAIN \
        VR_PORTAL_RAM_PROFILE

    check_aliyun_profile_exists "${RAM_PROFILE}" \
        || vr_log_fail "未找到最小权限发布 profile: ${RAM_PROFILE}，无法执行回滚。"

    local target_dmg="VibeRemote-${ROLLBACK_VERSION}-arm64.dmg"
    local target_sha="${target_dmg}.sha256"

    vr_log_info "=== VibeRemote 门户官网原子回滚（--apply --rollback ${ROLLBACK_VERSION} · profile=${RAM_PROFILE}）==="

    # 1. 回滚前探活
    vr_probe_cohosted_health "PRE-PORTAL-ROLLBACK" "apply"
    probe_vr_health "PRE-PORTAL-ROLLBACK" "apply"

    # 2. 强校验目标版本 .dmg 与 .sha256 均已存在于 OSS（仅需 oss:ListObjects，fail closed）
    local target_size_bytes target_size_label
    target_size_bytes="$(oss_lookup_object_size "releases/${target_dmg}")" \
        || vr_log_fail "OSS 中不存在目标回滚安装包 releases/${target_dmg} 或无法解析对象大小，拒绝回滚！"
    oss_lookup_object_size "releases/${target_sha}" >/dev/null \
        || vr_log_fail "OSS 中不存在目标回滚校验文件 releases/${target_sha}，拒绝回滚！"
    target_size_label="$(format_size_label "${target_size_bytes}")"
    vr_log_ok "1/5 已确认 OSS 存在不可变目标版本 releases/${target_dmg}（${target_size_bytes} B / ${target_size_label}）与 .sha256。"

    WORK_DIR="$(mktemp -d)"
    local tmp_sha="${WORK_DIR}/${target_sha}"
    oss_download_file "releases/${target_sha}" "${tmp_sha}"

    local target_sha256
    target_sha256="$(python3 - "${tmp_sha}" "${target_dmg}" <<'PY'
import os, re, sys
sha_path, expected_name = sys.argv[1], sys.argv[2]
with open(sha_path, "r", encoding="utf-8") as f:
    for raw in f:
        line = raw.strip()
        if not line:
            continue
        m = re.match(r'^([0-9a-fA-F]{64})(?:\s+\*?(.+))?$', line)
        if not m:
            sys.exit(2)
        h = m.group(1).lower()
        name = (m.group(2) or "").strip()
        if name and os.path.basename(name) != expected_name:
            sys.exit(3)
        print(h)
        sys.exit(0)
sys.exit(1)
PY
)" || vr_log_fail "OSS 中的 releases/${target_sha} 校验格式非法或文件名不匹配！"
    vr_log_ok "2/5 已读取目标版本元数据（size=${target_size_bytes} B / ${target_size_label}, sha256=${target_sha256:0:16}…）。"

    # 3. 在临时目录生成 latest.json 并改写 index.html（绝不修改仓库跟踪文件）
    local base_index="${WORK_DIR}/index.base.html"
    local rollback_index="${WORK_DIR}/index.html"
    local rollback_latest="${WORK_DIR}/latest.json"

    if ! oss_download_file "index.html" "${base_index}"; then
        if [[ -s "${PORTAL_DIST}/index.html" ]]; then
            cp "${PORTAL_DIST}/index.html" "${base_index}"
        else
            vr_log_fail "无法从 OSS 下载当前 index.html 且本地缺少 portal/dist/index.html，中止回滚！"
        fi
    fi

    python3 - "${base_index}" "${rollback_index}" "${ROLLBACK_VERSION}" "${target_dmg}" "${target_size_label}" <<'PY'
import re, sys
src_path, dst_path, ver, target_dmg, size_label = sys.argv[1:6]
with open(src_path, "r", encoding="utf-8") as f:
    html = f.read()

dmg_re = re.compile(r'VibeRemote-[0-9]+\.[0-9]+\.[0-9]+(?:[.-][A-Za-z0-9]+)?-arm64\.dmg')
if not dmg_re.search(html):
    raise SystemExit("index.html 中未找到可替换的 VibeRemote-*-arm64.dmg 链接")

html = dmg_re.sub(target_dmg, html)
html = re.sub(
    r'(<[^>]*data-release-version[^>]*>)[^<]*(</)',
    rf'\g<1>v{ver}\g<2>',
    html,
)
html = re.sub(
    r'(<[^>]*data-release-size[^>]*>)[^<]*(</)',
    rf'\g<1>{size_label}\g<2>',
    html,
)

with open(dst_path, "w", encoding="utf-8") as f:
    f.write(html)
PY

    generate_latest_json \
        "${rollback_latest}" \
        "${ROLLBACK_VERSION}" \
        "${target_dmg}" \
        "${target_size_bytes}" \
        "${target_size_label}" \
        "${target_sha256}" \
        "${MIN_MACOS}" \
        "0" \
        "${VERIFIED_NOTES_JSON}"
    vr_log_ok "3/5 已在临时目录生成回滚版 latest.json 与 index.html（零修改仓库文件）。"

    # 4. 上传两个短缓存入口文件
    oss_upload_file "${rollback_latest}" "releases/latest.json" "${CACHE_SHORT}"
    oss_upload_file "${rollback_index}" "index.html" "${CACHE_SHORT}"
    vr_log_ok "4/5 已原子上传回滚版 releases/latest.json 与 index.html（max-age=60, must-revalidate）。"

    # 5. 精确刷新 3 个短缓存 CDN URL 并复验
    refresh_cdn_short_cache_urls
    verify_oss_direct_403
    vr_probe_cohosted_health "POST-PORTAL-ROLLBACK" "apply"
    probe_vr_health "POST-PORTAL-ROLLBACK" "apply"

    print_deployment_log_row "rollback" "${ROLLBACK_VERSION}" "${target_sha256:0:12}"
    vr_log_ok "publish-portal.sh --apply --rollback ${ROLLBACK_VERSION} 原子回滚完成。"
}

main() {
    vr_assert_static_isolation "${SCRIPT_DIR}"
    vr_assert_portal_isolation "${SCRIPT_DIR}"
    vr_assert_local_secret_paths "${SCRIPT_DIR}" "${REPO_ROOT}"

    if [[ -n "${ROLLBACK_VERSION}" ]]; then
        if [[ "${DRY_RUN}" == "true" ]]; then
            run_rollback_dry_run
        else
            run_rollback_apply
        fi
    else
        if [[ "${DRY_RUN}" == "true" ]]; then
            run_publish_dry_run
        else
            run_publish_apply
        fi
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
