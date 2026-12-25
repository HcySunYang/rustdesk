#!/usr/bin/env bash
# VibeRemote iOS / iPadOS Cloud Signing, IPA packaging & TestFlight release pipeline.
# Defaults to read-only --dry-run preflight; --apply is required to archive, sign, export, and upload.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# CLI state
APPLY_MODE=0
DRY_RUN_EXPLICIT=0
REQUIRE_SIGNING=0
DO_BUILD_IN_DRY_RUN=0
SKIP_BUILD=0
NO_UPLOAD=0
CUSTOM_IPA_PATH=""
CUSTOM_APP_PATH=""
CUSTOM_EXPORT_OPTIONS=""
OUTPUT_DIR="${REPO_ROOT}/deploy/out"
VIBE_ENV_FILE=""
CONFIG_FILE="${REPO_ROOT}/deploy/config.local.env"
CONFIG_FILE_EXPLICIT=0
DEFAULT_VIBE_ENV_FILE="${REPO_ROOT}/deploy/vibe-build.local.env"

# Xcode & resolved signing state
PROJECT_DIR="${REPO_ROOT}/flutter/ios"
PROJECT_FILE="${PROJECT_DIR}/Runner.xcodeproj"
WORKSPACE_FILE="${PROJECT_DIR}/Runner.xcworkspace"
PBXPROJ_FILE="${PROJECT_FILE}/project.pbxproj"
APPINFO_XCCONFIG="${PROJECT_DIR}/Flutter/AppInfo.xcconfig"
DEBUG_XCCONFIG="${PROJECT_DIR}/Flutter/Debug.xcconfig"
RELEASE_XCCONFIG="${PROJECT_DIR}/Flutter/Release.xcconfig"
LOCAL_SIGNING_XCCONFIG="${PROJECT_DIR}/Flutter/LocalSigning.xcconfig"
EXPORT_OPTIONS_EXAMPLE="${PROJECT_DIR}/exportOptions.plist.example"
INFO_PLIST="${PROJECT_DIR}/Runner/Info.plist"
ENTITLEMENTS_FILE="${PROJECT_DIR}/Runner/Runner.entitlements"

EFFECTIVE_DISPLAY_NAME=""
EFFECTIVE_APP_NAME=""
EFFECTIVE_BUNDLE_ID=""
EFFECTIVE_TEAM_ID=""
EFFECTIVE_CODE_SIGN_STYLE=""
EFFECTIVE_URL_SCHEME=""
EFFECTIVE_ENTITLEMENTS=""
EFFECTIVE_DEPLOYMENT_TARGET=""
RESOLVED_ASC_KEY_PATH=""
APP_BUNDLE=""

# Cleanup tracking for ephemeral staging directories
WORK_TEMP_DIR=""

usage() {
  cat <<'EOF'
Usage: deploy/release-ios-testflight.sh [options]

Preflight, archive, Cloud Sign / export (.ipa), and upload VibeRemote for
iOS / iPadOS (arm64) to App Store Connect / TestFlight.

Modes:
  --dry-run                  Read-only preflight checks only (default; never archives
                             for distribution, signs with Apple Distribution, or uploads)
  --apply                    Execute full release Rust + iOS archive, Cloud Signing IPA
                             export, bundle verification, and TestFlight upload

Options:
  --require-signing          In --dry-run mode, treat missing LocalSigning.xcconfig,
                             placeholder Bundle ID, missing Team ID, or missing ASC
                             API Key (.p8 / Key ID / Issuer ID) as FAIL
  --build                    In --dry-run mode, run a local unsigned Release build first
                             (`scripts/build-ios-dev.sh --device --release`) and inspect
                             the resulting Runner.app bundle (no signing / no upload)
  --skip-build               In --apply mode, reuse an existing .ipa (`--ipa-path`) instead
                             of rebuilding from source
  --no-upload                In --apply mode, build/export signed .ipa + .sha256 into
                             --output-dir without uploading to App Store Connect
  --ipa-path <path>          Inspect (dry-run) or upload (--apply --skip-build) a specific .ipa
  --app-path <path>          Inspect a specific unsigned/built Runner.app bundle in dry-run
  --export-options <path>    Use a custom gitignored exportOptions plist instead of generating
                             an ephemeral automatic Cloud Signing plist from LocalSigning.xcconfig
  --output-dir <dir>         Output directory for .ipa and .sha256 (default: deploy/out)
  --env-file <path>          Optional allowlisted VR_* build env file for Rust core build
  --config <path>            Local Apple/release config file (default: deploy/config.local.env)
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN_EXPLICIT=1
      shift
      ;;
    --apply)
      APPLY_MODE=1
      shift
      ;;
    --require-signing)
      REQUIRE_SIGNING=1
      shift
      ;;
    --build)
      DO_BUILD_IN_DRY_RUN=1
      shift
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    --no-upload)
      NO_UPLOAD=1
      shift
      ;;
    --ipa-path)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --ipa-path requires a path argument" >&2
        usage >&2
        exit 2
      fi
      CUSTOM_IPA_PATH="$2"
      shift 2
      ;;
    --ipa-path=*)
      CUSTOM_IPA_PATH="${1#*=}"
      if [[ -z "$CUSTOM_IPA_PATH" ]]; then
        echo "ERROR: --ipa-path requires a non-empty path" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --app-path)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --app-path requires a path argument" >&2
        usage >&2
        exit 2
      fi
      CUSTOM_APP_PATH="$2"
      shift 2
      ;;
    --app-path=*)
      CUSTOM_APP_PATH="${1#*=}"
      if [[ -z "$CUSTOM_APP_PATH" ]]; then
        echo "ERROR: --app-path requires a non-empty path" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --export-options)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --export-options requires a path argument" >&2
        usage >&2
        exit 2
      fi
      CUSTOM_EXPORT_OPTIONS="$2"
      shift 2
      ;;
    --export-options=*)
      CUSTOM_EXPORT_OPTIONS="${1#*=}"
      if [[ -z "$CUSTOM_EXPORT_OPTIONS" ]]; then
        echo "ERROR: --export-options requires a non-empty path" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --output-dir)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --output-dir requires a directory argument" >&2
        usage >&2
        exit 2
      fi
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --output-dir=*)
      OUTPUT_DIR="${1#*=}"
      if [[ -z "$OUTPUT_DIR" ]]; then
        echo "ERROR: --output-dir requires a non-empty directory" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --env-file)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --env-file requires a file path argument" >&2
        usage >&2
        exit 2
      fi
      VIBE_ENV_FILE="$2"
      shift 2
      ;;
    --env-file=*)
      VIBE_ENV_FILE="${1#*=}"
      if [[ -z "$VIBE_ENV_FILE" ]]; then
        echo "ERROR: --env-file requires a non-empty file path" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --config)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --config requires a file path argument" >&2
        usage >&2
        exit 2
      fi
      CONFIG_FILE="$2"
      CONFIG_FILE_EXPLICIT=1
      shift 2
      ;;
    --config=*)
      CONFIG_FILE="${1#*=}"
      CONFIG_FILE_EXPLICIT=1
      if [[ -z "$CONFIG_FILE" ]]; then
        echo "ERROR: --config requires a non-empty file path" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$APPLY_MODE" -eq 1 && "$DRY_RUN_EXPLICIT" -eq 1 ]]; then
  echo "ERROR: --dry-run and --apply cannot be used together" >&2
  exit 2
fi

if [[ "$DO_BUILD_IN_DRY_RUN" -eq 1 && "$SKIP_BUILD" -eq 1 ]]; then
  echo "ERROR: --build and --skip-build cannot be used together" >&2
  exit 2
fi

if [[ "$APPLY_MODE" -eq 1 && "$SKIP_BUILD" -eq 1 && -z "$CUSTOM_IPA_PATH" ]]; then
  echo "ERROR: --apply --skip-build requires --ipa-path <path-to-.ipa>" >&2
  exit 2
fi

cleanup_resources() {
  if [[ -n "$WORK_TEMP_DIR" && -d "$WORK_TEMP_DIR" ]]; then
    rm -rf "$WORK_TEMP_DIR"
    WORK_TEMP_DIR=""
  fi
}

trap cleanup_resources EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---------------------------------------------------------------------------
# Logging & counters
# ---------------------------------------------------------------------------
FAILURES=0
WARNINGS=0

ok()   { printf '[OK]   %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; WARNINGS=$((WARNINGS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAILURES=$((FAILURES + 1)); }

signing_gate_issue() {
  local msg="$1"
  if [[ "$APPLY_MODE" -eq 1 || "$REQUIRE_SIGNING" -eq 1 ]]; then
    fail "$msg"
  else
    warn "$msg"
  fi
}

trim_whitespace() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

get_file_mode() {
  local path="$1"
  stat -f '%Lp' "$path" 2>/dev/null || stat -c '%a' "$path" 2>/dev/null || echo "unknown"
}

resolve_repo_path() {
  local path="$1"
  if [[ "$path" == /* ]]; then
    printf '%s' "$path"
  else
    printf '%s/%s' "$REPO_ROOT" "$path"
  fi
}

# ---------------------------------------------------------------------------
# Safe allowlisted env parsers (NEVER `source` external files)
# ---------------------------------------------------------------------------
is_allowed_config_key() {
  case "$1" in
    VR_APPLE_TEAM_ID|VR_APPLE_BUNDLE_ID_PREFIX|VR_IOS_BUNDLE_ID|VR_APPLE_APP_ID|\
    VR_ASC_KEY_PATH|VR_ASC_KEY_ID|VR_ASC_ISSUER_ID)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

is_allowed_vibe_env_key() {
  case "$1" in
    VR_APP_NAME|VR_RENDEZVOUS_SERVER|VR_RELAY_SERVER|VR_API_SERVER|VR_PORTAL_URL|\
    VR_RS_PUB_KEY|VR_WS_PORT|VR_ALLOW_WEBSOCKET|VR_RELAY_FALLBACK_DELAY|\
    VR_ID_WHITELIST|VR_APPROVE_MODE|VR_VERIFICATION_METHOD|VR_ENABLE_TRUSTED_DEVICES|\
    VR_P2P_SIGNAL_ENABLED)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

load_allowlisted_env_file() {
  local env_file="$1"
  local validator_fn="$2"
  local warn_unknown="$3"
  local file_mode raw_line line key val
  local re_dquote='^"([^"]*)"([[:space:]]*(#.*)?)?$'
  local re_squote="^'([^']*)'([[:space:]]*(#.*)?)?$"
  local re_inline_comment='^([^#]*[^[:space:]])[[:space:]]+#.*$'

  file_mode="$(get_file_mode "$env_file")"
  if [[ "$file_mode" != "600" && "$file_mode" != "400" ]]; then
    warn "Local config file ${env_file} has mode ${file_mode}; recommend: chmod 600 '${env_file}'"
  fi

  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    raw_line="${raw_line%$'\r'}"
    line="$(trim_whitespace "$raw_line")"
    [[ -z "$line" || "${line:0:1}" == "#" ]] && continue

    if [[ "$line" == export[[:space:]]* ]]; then
      line="$(trim_whitespace "${line#export}")"
    fi

    if [[ "$line" != *=* ]]; then
      if [[ "$warn_unknown" == "1" ]]; then
        warn "Ignoring malformed line in ${env_file} (missing '=')"
      fi
      continue
    fi

    key="$(trim_whitespace "${line%%=*}")"
    val="$(trim_whitespace "${line#*=}")"

    if ! "$validator_fn" "$key"; then
      if [[ "$warn_unknown" == "1" ]]; then
        warn "Ignoring non-allowlisted key '${key}' in ${env_file}"
      fi
      continue
    fi

    if [[ "$val" =~ $re_dquote ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ $re_squote ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" == \"* || "$val" == \'* ]]; then
      fail "Malformed quoted value for '${key}' in ${env_file}"
      continue
    elif [[ "$val" == "#"* ]]; then
      val=""
    elif [[ "$val" =~ $re_inline_comment ]]; then
      val="${BASH_REMATCH[1]}"
    fi

    if [[ -z "${!key+x}" ]]; then
      export "${key}=${val}"
    fi
  done < "$env_file"
}

init_local_configs() {
  local resolved_cfg
  resolved_cfg="$(resolve_repo_path "$CONFIG_FILE")"
  if [[ -f "$resolved_cfg" ]]; then
    load_allowlisted_env_file "$resolved_cfg" is_allowed_config_key 0
    ok "Loaded allowlisted Apple release keys from local config (values redacted)"
  elif [[ "$CONFIG_FILE_EXPLICIT" -eq 1 ]]; then
    fail "Specified --config file not found: ${resolved_cfg}"
  fi

  if [[ -n "$VIBE_ENV_FILE" ]]; then
    local resolved_vibe
    resolved_vibe="$(resolve_repo_path "$VIBE_ENV_FILE")"
    if [[ -f "$resolved_vibe" ]]; then
      load_allowlisted_env_file "$resolved_vibe" is_allowed_vibe_env_key 1
      ok "Loaded allowlisted VR_* build env from ${resolved_vibe}"
    else
      fail "Specified --env-file not found: ${resolved_vibe}"
    fi
  elif [[ -f "$DEFAULT_VIBE_ENV_FILE" ]]; then
    load_allowlisted_env_file "$DEFAULT_VIBE_ENV_FILE" is_allowed_vibe_env_key 1
    ok "Loaded allowlisted VR_* build env from deploy/vibe-build.local.env"
  fi
}

# ---------------------------------------------------------------------------
# Tool path setup for --apply builds
# ---------------------------------------------------------------------------
prepend_path_if_missing() {
  local dir="$1"
  [[ -d "$dir" ]] || return 0
  case ":${PATH}:" in
    *":${dir}:"*) ;;
    *) PATH="${dir}:${PATH}" ;;
  esac
}

force_prepend_path() {
  local dir="$1"
  [[ -d "$dir" ]] || return 0
  case ":${PATH}:" in
    "${dir}:"*) ;;
    *) PATH="${dir}:${PATH}" ;;
  esac
}

setup_build_environment() {
  local cargo_bin="${CARGO_HOME:-$HOME/.cargo}/bin"
  local local_bin="$HOME/.local/bin"
  local default_flutter_dir="$HOME/development/flutter"

  if [[ -n "${FLUTTER_ROOT:-}" ]]; then
    force_prepend_path "${FLUTTER_ROOT}/bin"
  else
    prepend_path_if_missing "${default_flutter_dir}/bin"
  fi

  if [[ -n "${CARGO_HOME:-}" ]]; then
    force_prepend_path "${cargo_bin}"
  else
    prepend_path_if_missing "${cargo_bin}"
  fi

  if [[ -x "${local_bin}/nasm" ]]; then
    force_prepend_path "${local_bin}"
  else
    prepend_path_if_missing "${local_bin}"
  fi
  export PATH

  export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg}"
  export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-15.0}"

  if [[ -z "${LIBCLANG_PATH:-}" ]]; then
    local candidate
    for candidate in \
      "/opt/homebrew/opt/llvm@20/lib" \
      "/opt/homebrew/opt/llvm/lib" \
      "/usr/local/opt/llvm@20/lib" \
      "/usr/local/opt/llvm/lib"; do
      if [[ -f "${candidate}/libclang.dylib" ]]; then
        export LIBCLANG_PATH="${candidate}"
        break
      fi
    done
  fi

  if [[ -z "${CARGO_NET_GIT_FETCH_WITH_CLI:-}" ]] && \
     [[ "$(git config --get safe.bareRepository 2>/dev/null || true)" == "explicit" ]]; then
    export CARGO_NET_GIT_FETCH_WITH_CLI=false
  fi
}

# ---------------------------------------------------------------------------
# Reusable plist, entitlements & bundle inspection helpers
# ---------------------------------------------------------------------------
check_strict_ats_plist() {
  local plist_path="$1"
  local label="$2"

  if ! plutil -lint "$plist_path" >/dev/null 2>&1; then
    fail "${label}: plutil -lint failed for ${plist_path}"
    return 1
  fi

  local ats_err
  if ! ats_err="$(python3 - "$plist_path" <<'PY'
import plistlib, sys

with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)

ats = data.get("NSAppTransportSecurity")
if ats is None:
    sys.exit(0)
if not isinstance(ats, dict):
    print("NSAppTransportSecurity is not a dictionary")
    sys.exit(1)

issues = []
if ats.get("NSAllowsArbitraryLoads") is True:
    issues.append("NSAllowsArbitraryLoads=true")
if ats.get("NSAllowsArbitraryLoadsInWebContent") is True:
    issues.append("NSAllowsArbitraryLoadsInWebContent=true")
if "NSExceptionDomains" in ats:
    issues.append("NSExceptionDomains present")

if issues:
    print(", ".join(issues))
    sys.exit(1)
PY
)"; then
    fail "${label}: strict ATS violation (${ats_err})"
    return 1
  fi
  ok "${label}: strict ATS verified (no NSAllowsArbitraryLoads / NSExceptionDomains)"
  return 0
}

check_ios_entitlements_file() {
  local ent_path="$1"
  local label="$2"

  if ! plutil -lint "$ent_path" >/dev/null 2>&1; then
    fail "${label}: plutil -lint failed for ${ent_path}"
    return 1
  fi

  local ent_err
  if ! ent_err="$(python3 - "$ent_path" <<'PY'
import plistlib, sys

with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)

if not isinstance(data, dict):
    print("entitlements root is not a dictionary")
    sys.exit(1)

forbidden = [
    "aps-environment",
    "com.apple.developer.networking.wifi-info",
    "get-task-allow",
]
issues = [k for k in forbidden if k in data]
if issues:
    print("forbidden entitlements present: " + ", ".join(issues))
    sys.exit(1)
PY
)"; then
    fail "${label}: entitlements validation failed (${ent_err})"
    return 1
  fi
  ok "${label}: iOS entitlements clean (no aps-environment / wifi-info / get-task-allow)"
  return 0
}

inspect_ios_app_bundle() {
  local bundle="$1"
  local expect_signed="$2"

  echo "==> Inspecting iOS app bundle: ${bundle}"
  if [[ ! -d "$bundle" ]]; then
    fail "iOS app bundle directory does not exist: ${bundle}"
    return 1
  fi

  local main_bin="${bundle}/Runner"
  if [[ -f "$main_bin" ]] && file -b "$main_bin" | grep -q 'Mach-O.*arm64'; then
    ok "iOS main executable present (Mach-O arm64): Runner"
  else
    fail "Missing or non-arm64 Mach-O executable: ${main_bin}"
  fi

  if [[ -d "${bundle}/Frameworks/Flutter.framework" && -d "${bundle}/Frameworks/App.framework" ]]; then
    ok "Embedded Flutter.framework and App.framework present"
  else
    fail "Missing Flutter.framework or App.framework inside ${bundle}/Frameworks"
  fi

  local bundle_plist="${bundle}/Info.plist"
  if [[ ! -f "$bundle_plist" ]]; then
    fail "Built iOS Info.plist missing: ${bundle_plist}"
    return 1
  fi

  check_strict_ats_plist "$bundle_plist" "Built iOS Info.plist" || true

  local plist_err
  if ! plist_err="$(python3 - "$bundle_plist" <<'PY'
import plistlib, sys

with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)

issues = []
bid = str(data.get("CFBundleIdentifier") or "").strip()
if not bid:
    issues.append("CFBundleIdentifier is empty")
elif "com.carriez" in bid.lower():
    issues.append("CFBundleIdentifier contains upstream com.carriez")

for name_key in ("CFBundleDisplayName", "CFBundleName"):
    val = str(data.get(name_key) or "").strip()
    if not val:
        issues.append(f"{name_key} is empty")
    elif "rustdesk" in val.lower():
        issues.append(f"{name_key} contains legacy RustDesk")

url_types = data.get("CFBundleURLTypes") or []
schemes = []
for entry in url_types:
    if not isinstance(entry, dict):
        continue
    url_name = str(entry.get("CFBundleURLName") or "")
    if "com.carriez" in url_name.lower():
        issues.append("CFBundleURLName contains upstream com.carriez")
    for s in entry.get("CFBundleURLSchemes") or []:
        schemes.append(str(s))

if not schemes:
    issues.append("CFBundleURLSchemes is empty")
elif any(s.lower() == "rustdesk" for s in schemes):
    issues.append("CFBundleURLSchemes contains legacy 'rustdesk'")

if not str(data.get("NSLocalNetworkUsageDescription") or "").strip():
    issues.append("NSLocalNetworkUsageDescription is missing")

if data.get("ITSAppUsesNonExemptEncryption") is not False:
    issues.append("ITSAppUsesNonExemptEncryption is not false")

if issues:
    print("; ".join(issues))
    sys.exit(1)
PY
)"; then
    fail "Built iOS Info.plist metadata check failed: ${plist_err}"
  else
    ok "Built iOS Info.plist metadata clean (VibeRemote branding, non-upstream Bundle ID & URL scheme, local network description)"
  fi

  if [[ "$expect_signed" == "1" ]]; then
    if [[ ! -f "${bundle}/embedded.mobileprovision" ]]; then
      fail "Signed iOS bundle missing embedded.mobileprovision"
    else
      ok "Signed iOS bundle contains embedded.mobileprovision"
    fi

    if [[ -n "$EFFECTIVE_BUNDLE_ID" ]]; then
      local bundle_bid
      bundle_bid="$(python3 - "$bundle_plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    print(str(plistlib.load(f).get("CFBundleIdentifier") or "").strip())
PY
)"
      if [[ "$bundle_bid" != "$EFFECTIVE_BUNDLE_ID" ]]; then
        fail "Signed iOS Info.plist CFBundleIdentifier does not match configured PRODUCT_BUNDLE_IDENTIFIER (values redacted)"
      else
        ok "Signed iOS Info.plist CFBundleIdentifier matches configured PRODUCT_BUNDLE_IDENTIFIER (redacted)"
      fi
    fi

    if codesign --verify --deep --strict "$bundle" >/dev/null 2>&1; then
      ok "Signed iOS bundle passes codesign --verify --deep --strict"
    else
      fail "Signed iOS bundle failed codesign --verify --deep --strict"
    fi

    local dv_out
    dv_out="$(codesign -dvv "$bundle" 2>&1 || true)"
    local sign_meta_ok=1
    if ! grep -q 'Authority=Apple Distribution:' <<<"$dv_out"; then
      fail "Signed iOS bundle Authority does not include 'Apple Distribution:'"
      sign_meta_ok=0
    fi
    if [[ -n "$EFFECTIVE_TEAM_ID" ]] && ! grep -Fq "TeamIdentifier=${EFFECTIVE_TEAM_ID}" <<<"$dv_out"; then
      fail "Signed iOS bundle TeamIdentifier does not match configured Apple Team ID (redacted)"
      sign_meta_ok=0
    fi
    if [[ -n "$EFFECTIVE_BUNDLE_ID" ]] && ! grep -Fq "Identifier=${EFFECTIVE_BUNDLE_ID}" <<<"$dv_out"; then
      fail "Signed iOS bundle Identifier does not match configured PRODUCT_BUNDLE_IDENTIFIER (redacted)"
      sign_meta_ok=0
    fi
    if [[ "$sign_meta_ok" -eq 1 ]]; then
      ok "Signed iOS bundle metadata verified (Apple Distribution, TeamIdentifier & Identifier match; values redacted)"
    fi

    local actual_entitlements ent_bin_err
    actual_entitlements="$(codesign -d --entitlements - --xml "$bundle" 2>/dev/null || true)"
    if ! ent_bin_err="$(python3 - "$actual_entitlements" <<'PY'
import plistlib, sys

raw = sys.argv[1].encode("utf-8", errors="surrogateescape")
idx = raw.find(b"<?xml")
if idx == -1:
    print("missing XML entitlements blob in codesign output")
    sys.exit(1)
try:
    data = plistlib.loads(raw[idx:])
except Exception as exc:
    print(f"invalid embedded entitlements plist: {exc}")
    sys.exit(1)

issues = []
if data.get("get-task-allow") is True:
    issues.append("get-task-allow=True (development-signed binary cannot be uploaded to TestFlight)")
if data.get("beta-reports-active") is not True:
    issues.append("beta-reports-active is not True (missing App Store / TestFlight distribution profile)")
for forbidden in ("aps-environment", "com.apple.developer.networking.wifi-info"):
    if forbidden in data:
        issues.append(f"unexpected entitlement {forbidden} present")

if issues:
    print("; ".join(issues))
    sys.exit(1)
PY
)"; then
      fail "Signed iOS binary entitlements check failed: ${ent_bin_err}"
    else
      ok "Signed iOS binary entitlements verified (beta-reports-active=true, get-task-allow!=true, no forbidden keys)"
    fi
  fi
}

inspect_ipa_archive() {
  local ipa_path="$1"
  local expect_signed="$2"

  echo "==> Inspecting IPA archive: ${ipa_path}"
  if [[ ! -f "$ipa_path" ]]; then
    fail "IPA archive does not exist: ${ipa_path}"
    return 1
  fi

  local extract_dir
  extract_dir="$(mktemp -d "${TMPDIR:-/tmp}/vr-ipa-inspect.XXXXXX")"
  if ! unzip -q "$ipa_path" -d "$extract_dir"; then
    rm -rf "$extract_dir"
    fail "Failed to unpack IPA archive: ${ipa_path}"
    return 1
  fi

  local payload_app=""
  payload_app="$(find "${extract_dir}/Payload" -maxdepth 1 -name '*.app' -print -quit 2>/dev/null || true)"
  if [[ -z "$payload_app" || ! -d "$payload_app" ]]; then
    rm -rf "$extract_dir"
    fail "IPA does not contain Payload/*.app: ${ipa_path}"
    return 1
  fi

  inspect_ios_app_bundle "$payload_app" "$expect_signed" || true
  rm -rf "$extract_dir"
}

read_pubspec_version() {
  python3 - "${REPO_ROOT}/flutter/pubspec.yaml" <<'PY'
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    for line in f:
        s = line.strip()
        if s.startswith("version:"):
            val = s.split(":", 1)[1].split("#", 1)[0].strip()
            print(val)
            sys.exit(0)
print("0.0.0+0")
PY
}

# ---------------------------------------------------------------------------
# Preflight checks (shared by --dry-run and --apply)
# ---------------------------------------------------------------------------
run_preflight() {
  local mode_label="DRY-RUN"
  if [[ "$APPLY_MODE" -eq 1 ]]; then
    mode_label="APPLY"
  elif [[ "$REQUIRE_SIGNING" -eq 1 ]]; then
    mode_label="DRY-RUN (--require-signing)"
  fi
  echo "==> VibeRemote iOS / iPadOS TestFlight release preflight [${mode_label}]"

  # 1. Host architecture & required tools
  local os_name arch_name
  os_name="$(uname -s)"
  arch_name="$(uname -m)"
  if [[ "$os_name" == "Darwin" && "$arch_name" == "arm64" ]]; then
    local macos_ver
    macos_ver="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
    ok "Host platform: macOS ${macos_ver} (${os_name}/${arch_name})"
  else
    fail "Expected macOS Apple Silicon (Darwin/arm64), got ${os_name}/${arch_name}"
  fi

  local tool
  local missing_tools=0
  for tool in xcodebuild xcrun plutil codesign security git shasum python3 file unzip; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      fail "Required tool missing: ${tool}"
      missing_tools=$((missing_tools + 1))
    fi
  done
  if [[ "$missing_tools" -eq 0 ]]; then
    ok "All required iOS release CLI tools present"
  fi

  local ios_sdk
  ios_sdk="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
  if [[ -n "$ios_sdk" && -d "$ios_sdk" ]]; then
    ok "Xcode iphoneos SDK available (${ios_sdk})"
  else
    fail "Xcode iphoneos SDK unavailable (install full Xcode)"
  fi

  if xcrun altool --version >/dev/null 2>&1; then
    ok "xcrun altool available for TestFlight upload"
  else
    fail "xcrun altool is unavailable (install full Xcode)"
  fi

  # 2. .gitignore secret-leak protection
  local ignore_path
  local ignore_failures=0
  for ignore_path in \
    "flutter/ios/Flutter/LocalSigning.xcconfig" \
    "flutter/ios/exportOptions.plist" \
    "flutter/ios/exportOptions.local.plist" \
    "deploy/config.local.env" \
    "deploy/vibe-build.local.env" \
    "deploy/secrets/asc_api_key.p8" \
    "deploy/out/probe.ipa" \
    "deploy/out/probe.xcarchive"; do
    if ! git -C "$REPO_ROOT" check-ignore --no-index -q "$ignore_path"; then
      fail ".gitignore does NOT ignore sensitive/output path: ${ignore_path}"
      ignore_failures=$((ignore_failures + 1))
    fi
  done
  if [[ "$ignore_failures" -eq 0 ]]; then
    ok ".gitignore protects iOS LocalSigning.xcconfig, exportOptions, .p8 secrets, and .ipa/.xcarchive outputs"
  fi

  local tracked_secret_file
  local tracked_secret_failures=0
  for tracked_secret_file in \
    "flutter/ios/Flutter/LocalSigning.xcconfig" \
    "flutter/ios/exportOptions.plist" \
    "flutter/ios/exportOptions.local.plist"; do
    if git -C "$REPO_ROOT" ls-files --error-unmatch "$tracked_secret_file" >/dev/null 2>&1 && \
       [[ -e "${REPO_ROOT}/${tracked_secret_file}" ]]; then
      fail "${tracked_secret_file} MUST NOT be tracked by Git"
      tracked_secret_failures=$((tracked_secret_failures + 1))
    fi
  done
  if [[ "$tracked_secret_failures" -eq 0 ]]; then
    ok "No local iOS signing or exportOptions secrets tracked in working tree"
  fi

  # 3. Xcode project & config de-branding / zero-hardcoding audit
  if [[ ! -f "$PBXPROJ_FILE" ]]; then
    fail "Missing iOS Xcode project file: ${PBXPROJ_FILE}"
  else
    local pbx_issues=0
    local banned_pat
    for banned_pat in \
      'HZF9JMC8YN' \
      'com\.carriez' \
      'DEVELOPMENT_TEAM =' \
      'PRODUCT_BUNDLE_IDENTIFIER =' \
      'CODE_SIGN_IDENTITY'; do
      if grep -Eq "$banned_pat" "$PBXPROJ_FILE"; then
        fail "iOS project.pbxproj still contains hardcoded signing/identity setting matching /${banned_pat}/"
        pbx_issues=$((pbx_issues + 1))
      fi
    done
    if [[ "$pbx_issues" -eq 0 ]]; then
      ok "iOS project.pbxproj free of hardcoded Team ID, Bundle ID, and CODE_SIGN_IDENTITY"
    fi
  fi

  if [[ ! -f "$APPINFO_XCCONFIG" ]]; then
    fail "Missing iOS AppInfo.xcconfig: ${APPINFO_XCCONFIG}"
  else
    local appinfo_issues=0
    if grep -qiE 'com\.carriez|HZF9JMC8YN' "$APPINFO_XCCONFIG"; then
      fail "iOS AppInfo.xcconfig still references upstream identity/team"
      appinfo_issues=$((appinfo_issues + 1))
    fi
    if grep -Eq '^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*[A-Za-z0-9]{10}([[:space:]]|$)' "$APPINFO_XCCONFIG"; then
      fail "iOS AppInfo.xcconfig contains a hardcoded 10-character DEVELOPMENT_TEAM"
      appinfo_issues=$((appinfo_issues + 1))
    fi
    if ! grep -Fq '#include? "LocalSigning.xcconfig"' "$APPINFO_XCCONFIG"; then
      fail 'iOS AppInfo.xcconfig missing #include? "LocalSigning.xcconfig"'
      appinfo_issues=$((appinfo_issues + 1))
    fi
    if [[ "$appinfo_issues" -eq 0 ]]; then
      ok "iOS AppInfo.xcconfig clean (no upstream ID, no Team ID, includes LocalSigning.xcconfig)"
    fi
  fi

  local cfg_inc
  for cfg_inc in "$DEBUG_XCCONFIG" "$RELEASE_XCCONFIG"; do
    if [[ ! -f "$cfg_inc" ]] || ! grep -Fq '#include "AppInfo.xcconfig"' "$cfg_inc"; then
      fail "$(basename "$cfg_inc") missing '#include \"AppInfo.xcconfig\"'"
    fi
  done
  ok "Debug.xcconfig and Release.xcconfig include AppInfo.xcconfig"

  if [[ ! -f "$EXPORT_OPTIONS_EXAMPLE" ]]; then
    fail "Missing exportOptions template: ${EXPORT_OPTIONS_EXAMPLE}"
  else
    if ! plutil -lint "$EXPORT_OPTIONS_EXAMPLE" >/dev/null 2>&1; then
      fail "exportOptions.plist.example failed plutil -lint"
    elif grep -qiE 'HZF9JMC8YN|com\.carriez|rustdesk' "$EXPORT_OPTIONS_EXAMPLE"; then
      fail "exportOptions.plist.example still contains upstream identifiers"
    elif grep -Eq '<string>[A-Z0-9]{10}</string>' "$EXPORT_OPTIONS_EXAMPLE"; then
      fail "exportOptions.plist.example contains a real 10-character Team ID"
    else
      ok "exportOptions.plist.example valid and free of upstream/real secrets"
    fi
  fi

  if [[ ! -f "$INFO_PLIST" ]]; then
    fail "Missing iOS Info.plist: ${INFO_PLIST}"
  else
    check_strict_ats_plist "$INFO_PLIST" "Source iOS Info.plist" || true
    local src_plist_err
    if ! src_plist_err="$(python3 - "$INFO_PLIST" <<'PY'
import plistlib, sys

with open(sys.argv[1], "rb") as f:
    raw_text = f.read().decode("utf-8", errors="replace")

issues = []
if "com.carriez" in raw_text.lower():
    issues.append("contains upstream com.carriez")
if "rustdesk" in raw_text.lower():
    issues.append("contains legacy RustDesk string")

with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)

if data.get("CFBundleDisplayName") != "$(VR_DISPLAY_NAME)":
    issues.append("CFBundleDisplayName is not $(VR_DISPLAY_NAME)")
if data.get("CFBundleName") != "$(VR_DISPLAY_NAME)":
    issues.append("CFBundleName is not $(VR_DISPLAY_NAME)")

url_types = data.get("CFBundleURLTypes") or []
found_scheme_var = False
found_name_var = False
for entry in url_types:
    if not isinstance(entry, dict):
        continue
    if entry.get("CFBundleURLName") == "$(PRODUCT_BUNDLE_IDENTIFIER)":
        found_name_var = True
    for s in entry.get("CFBundleURLSchemes") or []:
        if str(s) == "$(VR_URL_SCHEME)":
            found_scheme_var = True

if not found_name_var:
    issues.append("CFBundleURLName is not $(PRODUCT_BUNDLE_IDENTIFIER)")
if not found_scheme_var:
    issues.append("CFBundleURLSchemes does not use $(VR_URL_SCHEME)")

for req_key in (
    "NSLocalNetworkUsageDescription",
    "NSPhotoLibraryUsageDescription",
    "NSPhotoLibraryAddUsageDescription",
):
    if not str(data.get(req_key) or "").strip():
        issues.append(f"missing {req_key}")

if data.get("ITSAppUsesNonExemptEncryption") is not False:
    issues.append("ITSAppUsesNonExemptEncryption must be false")

if issues:
    print("; ".join(issues))
    sys.exit(1)
PY
)"; then
      fail "Source iOS Info.plist check failed: ${src_plist_err}"
    else
      ok "Source iOS Info.plist clean (uses \$(VR_DISPLAY_NAME), \$(PRODUCT_BUNDLE_IDENTIFIER), \$(VR_URL_SCHEME), bilingual permissions)"
    fi
  fi

  if [[ ! -f "$ENTITLEMENTS_FILE" ]]; then
    fail "Missing iOS Runner.entitlements: ${ENTITLEMENTS_FILE}"
  else
    check_ios_entitlements_file "$ENTITLEMENTS_FILE" "Source iOS Runner.entitlements" || true
  fi

  # Load local config & optional vibe build env before checking Xcode/signing alignment
  init_local_configs

  # 4. Effective Release build settings via xcodebuild -showBuildSettings
  local build_settings_out
  if build_settings_out="$(xcodebuild -project "$PROJECT_FILE" -target Runner -configuration Release -showBuildSettings 2>/dev/null)"; then
    local parsed_settings
    parsed_settings="$(printf '%s\n' "$build_settings_out" | python3 -c '
import sys

keys = [
    "VR_DISPLAY_NAME",
    "VR_APP_NAME",
    "VR_URL_SCHEME",
    "PRODUCT_BUNDLE_IDENTIFIER",
    "DEVELOPMENT_TEAM",
    "CODE_SIGN_STYLE",
    "CODE_SIGN_ENTITLEMENTS",
    "IPHONEOS_DEPLOYMENT_TARGET",
]
values = {k: "" for k in keys}
for line in sys.stdin:
    if " = " not in line:
        continue
    k, v = line.split(" = ", 1)
    k = k.strip()
    if k in values:
        values[k] = v.strip()

for k in keys:
    print(f"{k}\t{values[k]}")
')"
    local k v
    while IFS=$'\t' read -r k v; do
      case "$k" in
        VR_DISPLAY_NAME)            EFFECTIVE_DISPLAY_NAME="$v" ;;
        VR_APP_NAME)                EFFECTIVE_APP_NAME="$v" ;;
        VR_URL_SCHEME)              EFFECTIVE_URL_SCHEME="$v" ;;
        PRODUCT_BUNDLE_IDENTIFIER)  EFFECTIVE_BUNDLE_ID="$v" ;;
        DEVELOPMENT_TEAM)           EFFECTIVE_TEAM_ID="$v" ;;
        CODE_SIGN_STYLE)            EFFECTIVE_CODE_SIGN_STYLE="$v" ;;
        CODE_SIGN_ENTITLEMENTS)     EFFECTIVE_ENTITLEMENTS="$v" ;;
        IPHONEOS_DEPLOYMENT_TARGET) EFFECTIVE_DEPLOYMENT_TARGET="$v" ;;
      esac
    done <<< "$parsed_settings"

    if [[ "$EFFECTIVE_ENTITLEMENTS" == "Runner/Runner.entitlements" ]]; then
      ok "Xcode Release CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements"
    else
      fail "Xcode Release CODE_SIGN_ENTITLEMENTS is '${EFFECTIVE_ENTITLEMENTS}' (expected Runner/Runner.entitlements)"
    fi

    if [[ -n "$EFFECTIVE_DEPLOYMENT_TARGET" ]] && python3 -c '
import sys
ver = tuple(int(x) for x in sys.argv[1].split(".")[:2])
sys.exit(0 if ver >= (15, 0) else 1)
' "$EFFECTIVE_DEPLOYMENT_TARGET" 2>/dev/null; then
      ok "Xcode Release IPHONEOS_DEPLOYMENT_TARGET = ${EFFECTIVE_DEPLOYMENT_TARGET} (>= 15.0)"
    else
      fail "Xcode Release IPHONEOS_DEPLOYMENT_TARGET is '${EFFECTIVE_DEPLOYMENT_TARGET}' (expected >= 15.0)"
    fi

    if [[ -n "$EFFECTIVE_DISPLAY_NAME" && "$(printf '%s' "$EFFECTIVE_DISPLAY_NAME" | tr '[:upper:]' '[:lower:]')" != *rustdesk* ]]; then
      ok "Xcode Release VR_DISPLAY_NAME = ${EFFECTIVE_DISPLAY_NAME}"
    else
      fail "Xcode Release VR_DISPLAY_NAME is invalid: '${EFFECTIVE_DISPLAY_NAME}'"
    fi

    if [[ -n "$EFFECTIVE_URL_SCHEME" && "$(printf '%s' "$EFFECTIVE_URL_SCHEME" | tr '[:upper:]' '[:lower:]')" != "rustdesk" ]]; then
      ok "Xcode Release VR_URL_SCHEME = ${EFFECTIVE_URL_SCHEME}"
    else
      fail "Xcode Release VR_URL_SCHEME is invalid: '${EFFECTIVE_URL_SCHEME}'"
    fi

    if [[ -n "${VR_APP_NAME:-}" && -n "$EFFECTIVE_APP_NAME" && "${VR_APP_NAME}" != "${EFFECTIVE_APP_NAME}" ]]; then
      fail "VR_APP_NAME ('${VR_APP_NAME}') does not match Xcode VR_APP_NAME ('${EFFECTIVE_APP_NAME}')"
    fi
  else
    fail "xcodebuild -showBuildSettings failed for iOS Runner (Release)"
  fi

  # 5. Local signing & App Store Connect API Key readiness
  if [[ -f "$LOCAL_SIGNING_XCCONFIG" ]]; then
    local lsc_mode
    lsc_mode="$(get_file_mode "$LOCAL_SIGNING_XCCONFIG")"
    if [[ "$lsc_mode" != "600" && "$lsc_mode" != "400" ]]; then
      warn "iOS LocalSigning.xcconfig has mode ${lsc_mode}; recommend: chmod 600 '${LOCAL_SIGNING_XCCONFIG}'"
    fi
    ok "iOS LocalSigning.xcconfig present (mode ${lsc_mode})"
  else
    signing_gate_issue "iOS LocalSigning.xcconfig not found. Copy flutter/ios/Flutter/LocalSigning.xcconfig.example to flutter/ios/Flutter/LocalSigning.xcconfig, chmod 600, and fill your Apple Team ID & dedicated iOS Bundle ID."
  fi

  local bundle_id_lc
  bundle_id_lc="$(printf '%s' "$EFFECTIVE_BUNDLE_ID" | tr '[:upper:]' '[:lower:]')"
  if [[ -z "$EFFECTIVE_BUNDLE_ID" || "$EFFECTIVE_BUNDLE_ID" == "dev.viberemote.ios.local" || "$bundle_id_lc" == *example* || "$bundle_id_lc" == *com.carriez* ]]; then
    signing_gate_issue "Effective iOS PRODUCT_BUNDLE_IDENTIFIER is a placeholder or upstream default; configure a dedicated VibeRemote iOS Bundle ID in flutter/ios/Flutter/LocalSigning.xcconfig before --apply."
  else
    if [[ -n "${VR_IOS_BUNDLE_ID:-}" && "${EFFECTIVE_BUNDLE_ID}" != "${VR_IOS_BUNDLE_ID}" ]]; then
      signing_gate_issue "Effective iOS PRODUCT_BUNDLE_IDENTIFIER does not match VR_IOS_BUNDLE_ID in local config (values redacted)."
    else
      ok "Effective iOS PRODUCT_BUNDLE_IDENTIFIER configured (dedicated non-placeholder ID, redacted)"
    fi
  fi

  if [[ "$EFFECTIVE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
    if [[ -n "${VR_APPLE_TEAM_ID:-}" && "${EFFECTIVE_TEAM_ID}" != "${VR_APPLE_TEAM_ID}" ]]; then
      signing_gate_issue "Xcode iOS DEVELOPMENT_TEAM does not match VR_APPLE_TEAM_ID in local config (values redacted)."
    else
      ok "Effective iOS DEVELOPMENT_TEAM is a valid 10-character Apple Team ID (redacted)"
    fi
  else
    signing_gate_issue "Effective iOS DEVELOPMENT_TEAM is missing or invalid (must be a 10-character alphanumeric Apple Team ID in flutter/ios/Flutter/LocalSigning.xcconfig)."
  fi

  if [[ -n "$CUSTOM_EXPORT_OPTIONS" ]]; then
    local resolved_eo
    resolved_eo="$(resolve_repo_path "$CUSTOM_EXPORT_OPTIONS")"
    if [[ ! -f "$resolved_eo" ]]; then
      fail "Specified --export-options file not found: ${resolved_eo}"
    elif ! plutil -lint "$resolved_eo" >/dev/null 2>&1; then
      fail "Specified --export-options failed plutil -lint: ${resolved_eo}"
    else
      local rel_eo="${resolved_eo#"${REPO_ROOT}/"}"
      if [[ "$resolved_eo" == "${REPO_ROOT}/"* ]] && \
         git -C "$REPO_ROOT" ls-files --error-unmatch "$rel_eo" >/dev/null 2>&1; then
        fail "Specified --export-options file MUST NOT be tracked by Git: ${rel_eo}"
      else
        ok "Custom exportOptions plist valid and untracked"
      fi
    fi
  elif [[ "$(printf '%s' "${EFFECTIVE_CODE_SIGN_STYLE:-Automatic}" | tr '[:upper:]' '[:lower:]')" == "manual" ]]; then
    signing_gate_issue "CODE_SIGN_STYLE is Manual, which requires --export-options <gitignored-plist> with provisioningProfiles (or set CODE_SIGN_STYLE = Automatic in LocalSigning.xcconfig for Cloud Signing)."
  fi

  # App Store Connect API Key (required for Cloud Signing & TestFlight upload)
  local asc_key_candidate="${VR_ASC_KEY_PATH:-deploy/secrets/asc_api_key.p8}"
  local asc_key_abs
  asc_key_abs="$(resolve_repo_path "$asc_key_candidate")"
  if [[ -f "$asc_key_abs" ]]; then
    local key_mode
    key_mode="$(get_file_mode "$asc_key_abs")"
    if [[ "$key_mode" != "600" && "$key_mode" != "400" ]]; then
      signing_gate_issue "ASC API key ${asc_key_abs} has mode ${key_mode}; must be 600 or 400 (run: chmod 600 '${asc_key_abs}')"
    elif ! grep -q "BEGIN PRIVATE KEY" "$asc_key_abs"; then
      signing_gate_issue "ASC API key ${asc_key_abs} does not look like a valid PKCS#8 .p8 private key"
    elif [[ -n "${VR_ASC_KEY_ID:-}" && -n "${VR_ASC_ISSUER_ID:-}" ]]; then
      RESOLVED_ASC_KEY_PATH="$asc_key_abs"
      ok "App Store Connect API Key credentials configured (mode ${key_mode}, key/issuer redacted)"
    else
      signing_gate_issue "ASC API key file exists (mode ${key_mode}), but VR_ASC_KEY_ID or VR_ASC_ISSUER_ID is missing in deploy/config.local.env."
    fi
  else
    signing_gate_issue "App Store Connect API Key (.p8) not found at ${asc_key_abs}; place your 0600 .p8 key there and set VR_ASC_KEY_ID + VR_ASC_ISSUER_ID in deploy/config.local.env."
  fi

  # 6. Optional dry-run local Release build & artifact inspection
  if [[ "$APPLY_MODE" -eq 0 && "$DO_BUILD_IN_DRY_RUN" -eq 1 ]]; then
    echo "==> Running local unsigned iOS Release build (--dry-run --build; no Cloud Signing or TestFlight upload)"
    local build_cmd=("${REPO_ROOT}/scripts/build-ios-dev.sh" "--device" "--release")
    if [[ -n "$VIBE_ENV_FILE" ]]; then
      build_cmd+=("--env-file" "$(resolve_repo_path "$VIBE_ENV_FILE")")
    fi
    if ! "${build_cmd[@]}"; then
      fail "Local unsigned iOS Release build failed during --dry-run --build"
    fi
  fi

  if [[ "$APPLY_MODE" -eq 0 ]]; then
    if [[ -n "$CUSTOM_IPA_PATH" ]]; then
      inspect_ipa_archive "$(resolve_repo_path "$CUSTOM_IPA_PATH")" 0 || true
    else
      if [[ -n "$CUSTOM_APP_PATH" ]]; then
        APP_BUNDLE="$(resolve_repo_path "$CUSTOM_APP_PATH")"
      else
        APP_BUNDLE="${REPO_ROOT}/flutter/build/ios/iphoneos/Runner.app"
      fi
      if [[ -d "$APP_BUNDLE" ]]; then
        inspect_ios_app_bundle "$APP_BUNDLE" 0 || true
      elif [[ -n "$CUSTOM_APP_PATH" || "$DO_BUILD_IN_DRY_RUN" -eq 1 ]]; then
        fail "Expected iOS Runner.app bundle not found at ${APP_BUNDLE}"
      else
        warn "No built iOS Runner.app found at ${APP_BUNDLE}; run scripts/build-ios-dev.sh --device --release or pass --build / --app-path to inspect the bundle"
      fi
    fi
  elif [[ "$SKIP_BUILD" -eq 1 ]]; then
    inspect_ipa_archive "$(resolve_repo_path "$CUSTOM_IPA_PATH")" 1 || true
  fi

  echo "==> Preflight summary: ${FAILURES} failure(s), ${WARNINGS} warning(s)"
  if [[ "$FAILURES" -gt 0 ]]; then
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# --apply helpers (ONLY invoked with explicit --apply)
# ---------------------------------------------------------------------------
generate_ephemeral_export_options() {
  local dest_plist="$1"
  local signing_style_lc="automatic"
  if [[ "$(printf '%s' "${EFFECTIVE_CODE_SIGN_STYLE:-Automatic}" | tr '[:upper:]' '[:lower:]')" == "manual" ]]; then
    signing_style_lc="manual"
  fi
  python3 - "$dest_plist" "$EFFECTIVE_TEAM_ID" "$signing_style_lc" <<'PY'
import plistlib, sys

dest, team_id, signing_style = sys.argv[1], sys.argv[2], sys.argv[3]
payload = {
    "destination": "export",
    "manageAppVersionAndBuildNumber": False,
    "method": "app-store-connect",
    "signingStyle": signing_style,
    "stripSwiftSymbols": True,
    "teamID": team_id,
    "uploadSymbols": True,
}
with open(dest, "wb") as f:
    plistlib.dump(payload, f)
PY
  chmod 600 "$dest_plist"
}

build_and_export_ipa() {
  setup_build_environment
  cd "$REPO_ROOT"

  export VR_APP_NAME="${EFFECTIVE_APP_NAME:-VibeRemote}"
  echo "==> Building Rust iOS release static library (aarch64-apple-ios, VR_APP_NAME=${VR_APP_NAME})..."
  cargo build --locked --release --target aarch64-apple-ios --features flutter,hwcodec --lib

  local rust_lib="${REPO_ROOT}/target/aarch64-apple-ios/release/libviberemote_core.a"
  if [[ ! -s "$rust_lib" ]]; then
    echo "ERROR: Built Rust iOS static library missing or empty: ${rust_lib}" >&2
    exit 1
  fi

  echo "==> Preparing Flutter iOS Release workspace (pub get + config-only)..."
  (
    cd "${REPO_ROOT}/flutter"
    flutter pub get --enforce-lockfile
    flutter build ios --no-pub --release --config-only --no-codesign
  )

  WORK_TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vr-ios-release.XXXXXX")"
  chmod 700 "$WORK_TEMP_DIR"

  local export_plist=""
  if [[ -n "$CUSTOM_EXPORT_OPTIONS" ]]; then
    export_plist="$(resolve_repo_path "$CUSTOM_EXPORT_OPTIONS")"
  else
    export_plist="${WORK_TEMP_DIR}/exportOptions.plist"
    generate_ephemeral_export_options "$export_plist"
  fi

  local archive_path="${WORK_TEMP_DIR}/VibeRemote.xcarchive"
  local export_dir="${WORK_TEMP_DIR}/export"
  mkdir -p "$export_dir"

  echo "==> Archiving iOS Release app with Xcode Cloud Signing..."
  xcodebuild \
    -workspace "${WORKSPACE_FILE}" \
    -scheme Runner \
    -configuration Release \
    -sdk iphoneos \
    -destination "generic/platform=iOS" \
    -archivePath "${archive_path}" \
    -allowProvisioningUpdates \
    -authenticationKeyPath "${RESOLVED_ASC_KEY_PATH}" \
    -authenticationKeyID "${VR_ASC_KEY_ID}" \
    -authenticationKeyIssuerID "${VR_ASC_ISSUER_ID}" \
    "VR_RUST_LIB_PATH=${rust_lib}" \
    archive

  echo "==> Exporting signed TestFlight IPA..."
  xcodebuild \
    -exportArchive \
    -archivePath "${archive_path}" \
    -exportPath "${export_dir}" \
    -exportOptionsPlist "${export_plist}" \
    -allowProvisioningUpdates \
    -authenticationKeyPath "${RESOLVED_ASC_KEY_PATH}" \
    -authenticationKeyID "${VR_ASC_KEY_ID}" \
    -authenticationKeyIssuerID "${VR_ASC_ISSUER_ID}"

  local built_ipa
  built_ipa="$(find "$export_dir" -maxdepth 1 -name '*.ipa' -print -quit)"
  if [[ -z "$built_ipa" || ! -f "$built_ipa" ]]; then
    echo "ERROR: xcodebuild -exportArchive did not produce an .ipa in ${export_dir}" >&2
    exit 1
  fi

  local resolved_out_dir
  resolved_out_dir="$(resolve_repo_path "$OUTPUT_DIR")"
  mkdir -p "$resolved_out_dir"

  local app_ver
  app_ver="$(read_pubspec_version | tr '+' '-')"
  FINAL_IPA_PATH="${resolved_out_dir}/VibeRemote-${app_ver}-ios.ipa"
  cp -f "$built_ipa" "$FINAL_IPA_PATH"
  (
    cd "$resolved_out_dir"
    shasum -a 256 "$(basename "$FINAL_IPA_PATH")" > "$(basename "$FINAL_IPA_PATH").sha256"
  )

  FAILURES=0
  inspect_ipa_archive "$FINAL_IPA_PATH" 1
  if [[ "$FAILURES" -gt 0 ]]; then
    echo "ERROR: Exported IPA failed post-build verification" >&2
    exit 1
  fi
  ok "Exported signed IPA: ${FINAL_IPA_PATH}"
}

upload_ipa_to_testflight() {
  local ipa_file="$1"
  if [[ -z "$WORK_TEMP_DIR" || ! -d "$WORK_TEMP_DIR" ]]; then
    WORK_TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vr-ios-upload.XXXXXX")"
    chmod 700 "$WORK_TEMP_DIR"
  fi
  local keys_dir="${WORK_TEMP_DIR}/private_keys"
  mkdir -p "$keys_dir"
  chmod 700 "$keys_dir"
  ln -sfn "$RESOLVED_ASC_KEY_PATH" "${keys_dir}/AuthKey_${VR_ASC_KEY_ID}.p8"

  local ipa_meta ipa_bundle_id ipa_short_ver ipa_bundle_ver
  if ! ipa_meta="$(python3 - "$ipa_file" <<'PY'
import plistlib, sys, zipfile

with zipfile.ZipFile(sys.argv[1], "r") as zf:
    plist_names = [
        n for n in zf.namelist()
        if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2
    ]
    if not plist_names:
        sys.stderr.write("Payload/*.app/Info.plist not found in IPA\n")
        sys.exit(1)
    with zf.open(plist_names[0]) as f:
        data = plistlib.load(f)

bid = str(data.get("CFBundleIdentifier") or "").strip()
short_ver = str(data.get("CFBundleShortVersionString") or "").strip()
bundle_ver = str(data.get("CFBundleVersion") or "").strip()
if not (bid and short_ver and bundle_ver):
    sys.stderr.write("Missing CFBundleIdentifier / CFBundleShortVersionString / CFBundleVersion in IPA Info.plist\n")
    sys.exit(1)
print(f"{bid}\t{short_ver}\t{bundle_ver}")
PY
)"; then
    echo "ERROR: Failed to extract bundle metadata from IPA: ${ipa_file}" >&2
    exit 1
  fi
  IFS=$'\t' read -r ipa_bundle_id ipa_short_ver ipa_bundle_ver <<< "$ipa_meta"

  local altool_args=(
    --upload-package "$ipa_file"
    -t ios
    --bundle-id "$ipa_bundle_id"
    --bundle-version "$ipa_bundle_ver"
    --bundle-short-version-string "$ipa_short_ver"
    --api-key "${VR_ASC_KEY_ID}"
    --api-issuer "${VR_ASC_ISSUER_ID}"
  )
  if [[ -n "${VR_APPLE_APP_ID:-}" ]]; then
    altool_args+=(--apple-id "${VR_APPLE_APP_ID}")
  fi

  echo "==> Uploading IPA to App Store Connect / TestFlight (version=${ipa_short_ver} build=${ipa_bundle_ver})..."
  API_PRIVATE_KEYS_DIR="$keys_dir" xcrun altool "${altool_args[@]}"
  ok "Uploaded IPA to App Store Connect / TestFlight (check TestFlight internal group after processing)"
}

# ---------------------------------------------------------------------------
# Main entrypoint
# ---------------------------------------------------------------------------
run_preflight

if [[ "$APPLY_MODE" -eq 0 ]]; then
  exit 0
fi

FINAL_IPA_PATH=""
if [[ "$SKIP_BUILD" -eq 1 ]]; then
  FINAL_IPA_PATH="$(resolve_repo_path "$CUSTOM_IPA_PATH")"
else
  build_and_export_ipa
fi

if [[ "$NO_UPLOAD" -eq 0 ]]; then
  upload_ipa_to_testflight "$FINAL_IPA_PATH"
else
  ok "Skipping TestFlight upload (--no-upload). Signed IPA ready at: ${FINAL_IPA_PATH}"
fi
