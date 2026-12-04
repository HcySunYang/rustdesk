#!/usr/bin/env bash
# VibeRemote macOS Apple Developer ID signing, notarization & .dmg release pipeline.
# Defaults to read-only --dry-run preflight; --apply is required to sign, package, and notarize.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# CLI state
APPLY_MODE=0
DRY_RUN_EXPLICIT=0
REQUIRE_SIGNING=0
DO_BUILD_IN_DRY_RUN=0
SKIP_BUILD=0
CUSTOM_APP_PATH=""
OUTPUT_DIR="${REPO_ROOT}/deploy/out"
VIBE_ENV_FILE=""
CONFIG_FILE="${REPO_ROOT}/deploy/config.local.env"
CONFIG_FILE_EXPLICIT=0
DEFAULT_VIBE_ENV_FILE="${REPO_ROOT}/deploy/vibe-build.local.env"

# Xcode & resolved signing state
PROJECT_DIR="${REPO_ROOT}/flutter/macos"
PROJECT_FILE="${PROJECT_DIR}/Runner.xcodeproj"
PBXPROJ_FILE="${PROJECT_FILE}/project.pbxproj"
APPINFO_XCCONFIG="${PROJECT_DIR}/Runner/Configs/AppInfo.xcconfig"
LOCAL_SIGNING_XCCONFIG="${PROJECT_DIR}/Runner/Configs/LocalSigning.xcconfig"
INFO_PLIST="${PROJECT_DIR}/Runner/Info.plist"
ENTITLEMENTS_FILE="${PROJECT_DIR}/Runner/Release.entitlements"

EFFECTIVE_PRODUCT_NAME=""
EFFECTIVE_PRODUCT_MODULE_NAME=""
EFFECTIVE_BUNDLE_ID=""
EFFECTIVE_TEAM_ID=""
EFFECTIVE_HARDENED_RUNTIME=""
EFFECTIVE_ENTITLEMENTS=""
RESOLVED_SIGN_IDENTITY=""
NOTARY_MODE=""
RESOLVED_ASC_KEY_PATH=""
APP_BUNDLE=""

# Cleanup tracking for --apply staging / mount points
STAGE_DIR=""
MOUNT_DIR=""

usage() {
  cat <<'EOF'
Usage: deploy/release-macos-dmg.sh [options]

Preflight, build, Developer ID sign (inside-out), package (.dmg), notarize, and
staple VibeRemote for macOS Apple Silicon (arm64).

Modes:
  --dry-run            Read-only preflight checks only (default; never signs with
                       Developer ID, packages release .dmg, or submits to Apple)
  --apply              Execute full release build, Developer ID inside-out signing,
                       .dmg creation, Apple notarization, stapling, and spctl check

Options:
  --require-signing    In --dry-run mode, treat missing LocalSigning.xcconfig,
                       Developer ID certificate, or notarization credentials as FAIL
  --build              In --dry-run mode, run a local Release ad-hoc build first and
                       inspect the resulting .app bundle (no Developer ID / notary)
  --skip-build         Reuse an existing built .app bundle instead of rebuilding
  --app-path <path>    Inspect or package a specific .app bundle path
  --output-dir <dir>   Output directory for .dmg and .sha256 (default: deploy/out)
  --env-file <path>    Optional allowlisted VR_* build env file for Rust core build
  --config <path>      Local Apple/release config file (default: deploy/config.local.env)
  -h, --help           Show this help message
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

cleanup_resources() {
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1 || hdiutil detach -force "$MOUNT_DIR" >/dev/null 2>&1 || true
    rmdir "$MOUNT_DIR" 2>/dev/null || true
    MOUNT_DIR=""
  fi
  if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then
    rm -rf "$STAGE_DIR"
    STAGE_DIR=""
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
    VR_APPLE_TEAM_ID|VR_APPLE_BUNDLE_ID_PREFIX|VR_MACOS_SIGN_IDENTITY|\
    VR_NOTARY_PROFILE|VR_ASC_KEY_PATH|VR_ASC_KEY_ID|VR_ASC_ISSUER_ID)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

is_allowed_vibe_env_key() {
  case "$1" in
    VR_APP_NAME|VR_RENDEZVOUS_SERVER|VR_RELAY_SERVER|VR_API_SERVER|\
    VR_RS_PUB_KEY|VR_WS_PORT|VR_ALLOW_WEBSOCKET|VR_RELAY_FALLBACK_DELAY|\
    VR_ID_WHITELIST|VR_APPROVE_MODE|VR_VERIFICATION_METHOD|VR_ENABLE_TRUSTED_DEVICES)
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

    # Preserve explicit caller environment overrides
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
  export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-12.3}"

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
# Reusable plist / entitlements / bundle inspection helpers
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

check_release_entitlements_xml() {
  local source_label="$1"
  local xml_input="$2"

  local ent_err
  if ! ent_err="$(python3 - "$xml_input" <<'PY'
import plistlib, sys

raw = sys.argv[1].encode("utf-8", errors="surrogateescape")
idx = raw.find(b"<?xml")
if idx != -1:
    raw = raw[idx:]

try:
    data = plistlib.loads(raw)
except Exception as exc:
    print(f"invalid entitlements plist: {exc}")
    sys.exit(1)

required = {
    "com.apple.security.app-sandbox": False,
    "com.apple.security.cs.allow-jit": True,
    "com.apple.security.device.audio-input": True,
    "com.apple.security.network.client": True,
}
forbidden_true = [
    "com.apple.security.get-task-allow",
    "com.apple.security.cs.disable-library-validation",
]

issues = []
for key, expected in required.items():
    actual = data.get(key)
    if actual is not expected:
        issues.append(f"{key}={actual!r} (expected {expected!r})")

for key in forbidden_true:
    if data.get(key) is True:
        issues.append(f"forbidden entitlement {key}=True")

if issues:
    print("; ".join(issues))
    sys.exit(1)
PY
)"; then
    fail "${source_label}: entitlements validation failed (${ent_err})"
    return 1
  fi
  ok "${source_label}: Release entitlements verified (non-sandbox, JIT, audio-input, network.client; no get-task-allow / disable-library-validation)"
  return 0
}

inspect_app_bundle() {
  local bundle="$1"
  local product_name="$2"
  local verify_codesign="$3"

  echo "==> Inspecting app bundle: ${bundle}"
  if [[ ! -d "$bundle" ]]; then
    fail "App bundle directory does not exist: ${bundle}"
    return 1
  fi

  local main_bin="${bundle}/Contents/MacOS/${product_name}"
  if [[ -x "$main_bin" ]] && file -b "$main_bin" | grep -q 'Mach-O'; then
    ok "Bundle main executable present (Mach-O): Contents/MacOS/${product_name}"
  else
    fail "Missing or invalid main Mach-O executable: ${main_bin}"
  fi

  local service_bin="${bundle}/Contents/MacOS/service"
  if [[ -x "$service_bin" ]] && file -b "$service_bin" | grep -q 'Mach-O'; then
    ok "Bundle service binary present (Mach-O): Contents/MacOS/service"
  else
    fail "Missing or invalid bundled service binary: ${service_bin}"
  fi

  local bundle_plist="${bundle}/Contents/Info.plist"
  if [[ ! -f "$bundle_plist" ]]; then
    fail "Bundle Info.plist missing: ${bundle_plist}"
    return 1
  fi

  check_strict_ats_plist "$bundle_plist" "Built Info.plist" || true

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

if issues:
    print("; ".join(issues))
    sys.exit(1)
PY
)"; then
    fail "Built Info.plist metadata check failed: ${plist_err}"
  else
    ok "Built Info.plist metadata clean (non-upstream CFBundleIdentifier & CFBundleURLSchemes)"
  fi

  if [[ "$verify_codesign" == "1" ]]; then
    if codesign --verify --deep --strict "$bundle" >/dev/null 2>&1; then
      ok "Existing bundle passes codesign --verify --deep --strict"
    else
      fail "Existing bundle failed codesign --verify --deep --strict: ${bundle}"
    fi
  fi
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
  echo "==> VibeRemote macOS DMG release preflight [${mode_label}]"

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
  for tool in codesign spctl xcrun hdiutil plutil xcodebuild security git ditto shasum python3 file; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      fail "Required tool missing: ${tool}"
      missing_tools=$((missing_tools + 1))
    fi
  done
  if [[ "$missing_tools" -eq 0 ]]; then
    ok "All required macOS release CLI tools present"
  fi

  if xcrun notarytool --version >/dev/null 2>&1; then
    ok "xcrun notarytool available"
  else
    fail "xcrun notarytool is unavailable (install Xcode Command Line Tools / Xcode)"
  fi

  local stapler_bin
  stapler_bin="$(xcrun --find stapler 2>/dev/null || true)"
  if [[ -n "$stapler_bin" && -x "$stapler_bin" ]]; then
    ok "xcrun stapler available (${stapler_bin})"
  else
    fail "xcrun stapler is unavailable (install Xcode Command Line Tools / Xcode)"
  fi

  # 2. .gitignore secret-leak protection
  local ignore_path
  local ignore_failures=0
  for ignore_path in \
    "flutter/macos/Runner/Configs/LocalSigning.xcconfig" \
    "deploy/config.local.env" \
    "deploy/vibe-build.local.env" \
    "deploy/out/probe.dmg" \
    "deploy/secrets/asc_api_key.p8" \
    "deploy/out/probe.notary.zip"; do
    if ! git -C "$REPO_ROOT" check-ignore -q "$ignore_path"; then
      fail ".gitignore does NOT ignore sensitive/output path: ${ignore_path}"
      ignore_failures=$((ignore_failures + 1))
    fi
  done
  if [[ "$ignore_failures" -eq 0 ]]; then
    ok ".gitignore protects LocalSigning.xcconfig, local env files, .p8 secrets, and .dmg/.notary.zip outputs"
  fi

  if git -C "$REPO_ROOT" ls-files --error-unmatch "flutter/macos/Runner/Configs/LocalSigning.xcconfig" >/dev/null 2>&1; then
    fail "flutter/macos/Runner/Configs/LocalSigning.xcconfig MUST NOT be tracked by Git"
  else
    ok "LocalSigning.xcconfig is untracked by Git"
  fi

  # 3. Xcode project & config no-hardcoding & security checks
  if [[ ! -f "$PBXPROJ_FILE" ]]; then
    fail "Missing Xcode project file: ${PBXPROJ_FILE}"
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
        fail "project.pbxproj still contains hardcoded signing/identity setting matching /${banned_pat}/"
        pbx_issues=$((pbx_issues + 1))
      fi
    done
    if [[ "$pbx_issues" -eq 0 ]]; then
      ok "project.pbxproj free of hardcoded Team ID, Bundle ID, and CODE_SIGN_IDENTITY"
    fi
  fi

  if [[ ! -f "$APPINFO_XCCONFIG" ]]; then
    fail "Missing AppInfo.xcconfig: ${APPINFO_XCCONFIG}"
  else
    local appinfo_issues=0
    if grep -qi 'com\.carriez' "$APPINFO_XCCONFIG"; then
      fail "AppInfo.xcconfig still references com.carriez"
      appinfo_issues=$((appinfo_issues + 1))
    fi
    if grep -Eq '^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*[A-Za-z0-9]{10}([[:space:]]|$)' "$APPINFO_XCCONFIG"; then
      fail "AppInfo.xcconfig contains a hardcoded 10-character DEVELOPMENT_TEAM"
      appinfo_issues=$((appinfo_issues + 1))
    fi
    if ! grep -Fq '#include? "LocalSigning.xcconfig"' "$APPINFO_XCCONFIG"; then
      fail 'AppInfo.xcconfig missing #include? "LocalSigning.xcconfig"'
      appinfo_issues=$((appinfo_issues + 1))
    fi
    if [[ "$appinfo_issues" -eq 0 ]]; then
      ok "AppInfo.xcconfig clean (no upstream ID, no Team ID, includes LocalSigning.xcconfig)"
    fi
  fi

  if [[ ! -f "$INFO_PLIST" ]]; then
    fail "Missing Info.plist: ${INFO_PLIST}"
  else
    check_strict_ats_plist "$INFO_PLIST" "Source Info.plist" || true
    local src_plist_err
    if ! src_plist_err="$(python3 - "$INFO_PLIST" <<'PY'
import plistlib, sys

with open(sys.argv[1], "rb") as f:
    raw_text = f.read().decode("utf-8", errors="replace")

issues = []
if "com.carriez" in raw_text.lower():
    issues.append("contains upstream com.carriez")

with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)

url_types = data.get("CFBundleURLTypes") or []
found_scheme_var = False
found_name_var = False
for entry in url_types:
    if not isinstance(entry, dict):
        continue
    if entry.get("CFBundleURLName") == "$(PRODUCT_BUNDLE_IDENTIFIER)":
        found_name_var = True
    for s in entry.get("CFBundleURLSchemes") or []:
        s_str = str(s)
        if s_str.lower() == "rustdesk":
            issues.append("hardcoded legacy URL scheme 'rustdesk'")
        if s_str == "$(VR_URL_SCHEME)":
            found_scheme_var = True

if not found_name_var:
    issues.append("CFBundleURLName is not $(PRODUCT_BUNDLE_IDENTIFIER)")
if not found_scheme_var:
    issues.append("CFBundleURLSchemes does not use $(VR_URL_SCHEME)")

if issues:
    print("; ".join(issues))
    sys.exit(1)
PY
)"; then
      fail "Source Info.plist check failed: ${src_plist_err}"
    else
      ok "Source Info.plist uses \$(PRODUCT_BUNDLE_IDENTIFIER) & \$(VR_URL_SCHEME) with no legacy rustdesk/com.carriez"
    fi
  fi

  if [[ ! -f "$ENTITLEMENTS_FILE" ]]; then
    fail "Missing Release.entitlements: ${ENTITLEMENTS_FILE}"
  else
    if ! plutil -lint "$ENTITLEMENTS_FILE" >/dev/null 2>&1; then
      fail "Release.entitlements failed plutil -lint"
    else
      local ent_content
      ent_content="$(cat "$ENTITLEMENTS_FILE")"
      check_release_entitlements_xml "Source Release.entitlements" "$ent_content" || true
    fi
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
    "ENABLE_HARDENED_RUNTIME",
    "CODE_SIGN_ENTITLEMENTS",
    "PRODUCT_MODULE_NAME",
    "PRODUCT_NAME",
    "PRODUCT_BUNDLE_IDENTIFIER",
    "DEVELOPMENT_TEAM",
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
        ENABLE_HARDENED_RUNTIME)   EFFECTIVE_HARDENED_RUNTIME="$v" ;;
        CODE_SIGN_ENTITLEMENTS)    EFFECTIVE_ENTITLEMENTS="$v" ;;
        PRODUCT_MODULE_NAME)       EFFECTIVE_PRODUCT_MODULE_NAME="$v" ;;
        PRODUCT_NAME)              EFFECTIVE_PRODUCT_NAME="$v" ;;
        PRODUCT_BUNDLE_IDENTIFIER) EFFECTIVE_BUNDLE_ID="$v" ;;
        DEVELOPMENT_TEAM)          EFFECTIVE_TEAM_ID="$v" ;;
      esac
    done <<< "$parsed_settings"

    if [[ "$EFFECTIVE_HARDENED_RUNTIME" == "YES" ]]; then
      ok "Xcode Release ENABLE_HARDENED_RUNTIME = YES"
    else
      fail "Xcode Release ENABLE_HARDENED_RUNTIME is '${EFFECTIVE_HARDENED_RUNTIME}' (expected YES)"
    fi

    if [[ "$EFFECTIVE_ENTITLEMENTS" == "Runner/Release.entitlements" ]]; then
      ok "Xcode Release CODE_SIGN_ENTITLEMENTS = Runner/Release.entitlements"
    else
      fail "Xcode Release CODE_SIGN_ENTITLEMENTS is '${EFFECTIVE_ENTITLEMENTS}' (expected Runner/Release.entitlements)"
    fi

    if [[ "$EFFECTIVE_PRODUCT_MODULE_NAME" == "VibeRemote" ]]; then
      ok "Xcode Release PRODUCT_MODULE_NAME = VibeRemote (matches MainMenu.xib)"
    else
      fail "Xcode Release PRODUCT_MODULE_NAME is '${EFFECTIVE_PRODUCT_MODULE_NAME}' (expected VibeRemote)"
    fi

    if [[ -n "$EFFECTIVE_PRODUCT_NAME" ]]; then
      ok "Xcode Release PRODUCT_NAME = ${EFFECTIVE_PRODUCT_NAME}"
    else
      fail "Xcode Release PRODUCT_NAME is empty"
    fi

    if [[ -n "${VR_APP_NAME:-}" ]]; then
      if [[ "${VR_APP_NAME}" == "${EFFECTIVE_PRODUCT_NAME}" ]]; then
        ok "VR_APP_NAME matches Xcode PRODUCT_NAME (${EFFECTIVE_PRODUCT_NAME})"
      else
        fail "VR_APP_NAME ('${VR_APP_NAME}') does not match Xcode PRODUCT_NAME ('${EFFECTIVE_PRODUCT_NAME}'); bundled macOS service IPC auth will fail"
      fi
    fi
  else
    fail "xcodebuild -showBuildSettings failed for Runner (Release)"
  fi

  # 5. Local signing & notarization credential readiness
  if [[ -f "$LOCAL_SIGNING_XCCONFIG" ]]; then
    local lsc_mode
    lsc_mode="$(get_file_mode "$LOCAL_SIGNING_XCCONFIG")"
    if [[ "$lsc_mode" != "600" && "$lsc_mode" != "400" ]]; then
      warn "LocalSigning.xcconfig has mode ${lsc_mode}; recommend: chmod 600 '${LOCAL_SIGNING_XCCONFIG}'"
    fi
    ok "LocalSigning.xcconfig present (mode ${lsc_mode})"
  else
    signing_gate_issue "LocalSigning.xcconfig not found. Copy flutter/macos/Runner/Configs/LocalSigning.xcconfig.example to flutter/macos/Runner/Configs/LocalSigning.xcconfig, chmod 600, and fill your Apple Team ID & dedicated Bundle ID."
  fi

  local bundle_id_lc
  bundle_id_lc="$(printf '%s' "$EFFECTIVE_BUNDLE_ID" | tr '[:upper:]' '[:lower:]')"
  if [[ -z "$EFFECTIVE_BUNDLE_ID" || "$EFFECTIVE_BUNDLE_ID" == "dev.viberemote.app.local" || "$bundle_id_lc" == *example* || "$bundle_id_lc" == *com.carriez* ]]; then
    signing_gate_issue "Effective PRODUCT_BUNDLE_IDENTIFIER is a placeholder or upstream default; configure a dedicated VibeRemote Bundle ID in LocalSigning.xcconfig before --apply."
  else
    ok "Effective PRODUCT_BUNDLE_IDENTIFIER configured (dedicated non-placeholder ID)"
  fi

  local team_id_valid=0
  if [[ "$EFFECTIVE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
    team_id_valid=1
    if [[ -n "${VR_APPLE_TEAM_ID:-}" && "${EFFECTIVE_TEAM_ID}" != "${VR_APPLE_TEAM_ID}" ]]; then
      signing_gate_issue "Xcode DEVELOPMENT_TEAM does not match VR_APPLE_TEAM_ID in local config (values redacted)."
    else
      ok "Effective DEVELOPMENT_TEAM is a valid 10-character Apple Team ID (redacted)"
    fi
  else
    signing_gate_issue "Effective DEVELOPMENT_TEAM is missing or invalid (must be a 10-character alphanumeric Apple Team ID in LocalSigning.xcconfig)."
  fi

  # Resolve Developer ID Application certificate from Keychain without printing personal/cert details
  local identities_raw identity_resolution
  identities_raw="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  identity_resolution="$(printf '%s\n' "$identities_raw" | python3 -c '
import re, sys

explicit = sys.argv[1].strip()
team_id = sys.argv[2].strip()
team_valid = sys.argv[3] == "1"

pattern = re.compile(r"^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+\"(Developer ID Application:[^\"]+)\"")
certs = []
for line in sys.stdin:
    m = pattern.match(line)
    if m:
        certs.append((m.group(1).upper(), m.group(2)))

if explicit:
    exp_upper = explicit.upper()
    if re.fullmatch(r"[0-9A-F]{40}", exp_upper):
        matches = [c for c in certs if c[0] == exp_upper]
    else:
        exact = [c for c in certs if c[1] == explicit]
        matches = exact if exact else [c for c in certs if explicit in c[1]]
    if len(matches) == 1:
        print(f"OK\t{matches[0][0]}\texplicit")
    elif len(matches) == 0:
        print("NONE\t\texplicit")
    else:
        print(f"MULTI\t{len(matches)}\texplicit")
elif team_valid:
    suffix = f"({team_id})"
    matches = [c for c in certs if suffix in c[1]]
    if len(matches) == 1:
        print(f"OK\t{matches[0][0]}\tteam")
    elif len(matches) == 0:
        print("NONE\t\tteam")
    else:
        print(f"MULTI\t{len(matches)}\tteam")
else:
    print(f"UNCONFIGURED\t{len(certs)}\tnone")
' "${VR_MACOS_SIGN_IDENTITY:-}" "$EFFECTIVE_TEAM_ID" "$team_id_valid")"
  local id_status id_val id_mode
  IFS=$'\t' read -r id_status id_val id_mode <<< "$identity_resolution"
  case "$id_status" in
    OK)
      RESOLVED_SIGN_IDENTITY="$id_val"
      ok "Matched unique 'Developer ID Application' certificate in Keychain (mode=${id_mode}, hash redacted)"
      ;;
    NONE)
      signing_gate_issue "No matching valid 'Developer ID Application' certificate found in Keychain (mode=${id_mode}). Import your Developer ID Application certificate or set VR_MACOS_SIGN_IDENTITY in deploy/config.local.env."
      ;;
    MULTI)
      signing_gate_issue "Multiple (${id_val}) 'Developer ID Application' certificates matched; set an unambiguous VR_MACOS_SIGN_IDENTITY (SHA-1 or exact common name) in deploy/config.local.env."
      ;;
    *)
      signing_gate_issue "Developer ID Application certificate not yet matched (configure DEVELOPMENT_TEAM in LocalSigning.xcconfig or VR_MACOS_SIGN_IDENTITY in deploy/config.local.env)."
      ;;
  esac

  # Check Apple notarization credentials (Method A: notarytool keychain profile, Method B: ASC API key)
  if [[ -n "${VR_NOTARY_PROFILE:-}" ]]; then
    NOTARY_MODE="profile"
    ok "Notarization credentials configured via keychain profile (VR_NOTARY_PROFILE, value redacted)"
  else
    local asc_key_candidate="${VR_ASC_KEY_PATH:-deploy/secrets/asc_api_key.p8}"
    local asc_key_abs
    asc_key_abs="$(resolve_repo_path "$asc_key_candidate")"
    if [[ -f "$asc_key_abs" && -n "${VR_ASC_KEY_ID:-}" && -n "${VR_ASC_ISSUER_ID:-}" ]]; then
      local key_mode
      key_mode="$(get_file_mode "$asc_key_abs")"
      if [[ "$key_mode" != "600" && "$key_mode" != "400" ]]; then
        signing_gate_issue "ASC API key ${asc_key_abs} has mode ${key_mode}; must be 600 or 400 (run: chmod 600 '${asc_key_abs}')"
      else
        NOTARY_MODE="api_key"
        RESOLVED_ASC_KEY_PATH="$asc_key_abs"
        ok "Notarization credentials configured via App Store Connect API Key (mode ${key_mode}, values redacted)"
      fi
    else
      signing_gate_issue "Notarization credentials not configured. Either set VR_NOTARY_PROFILE (after 'xcrun notarytool store-credentials') OR provide VR_ASC_KEY_PATH (0600 .p8) + VR_ASC_KEY_ID + VR_ASC_ISSUER_ID in deploy/config.local.env."
    fi
  fi

  # 6. Optional dry-run local Release build & existing .app inspection
  local product_for_path="${EFFECTIVE_PRODUCT_NAME:-VibeRemote}"
  if [[ "$APPLY_MODE" -eq 0 && "$DO_BUILD_IN_DRY_RUN" -eq 1 ]]; then
    echo "==> Running local Release ad-hoc build (--dry-run --build; no Developer ID signing or notarization)"
    local build_cmd=("${REPO_ROOT}/scripts/build-macos-dev.sh" "--release")
    if [[ -n "$VIBE_ENV_FILE" ]]; then
      build_cmd+=("--env-file" "$(resolve_repo_path "$VIBE_ENV_FILE")")
    fi
    if ! "${build_cmd[@]}"; then
      fail "Local Release build failed during --dry-run --build"
    fi
  fi

  if [[ -n "$CUSTOM_APP_PATH" ]]; then
    APP_BUNDLE="$(resolve_repo_path "$CUSTOM_APP_PATH")"
  else
    APP_BUNDLE="${REPO_ROOT}/flutter/build/macos/Build/Products/Release/${product_for_path}.app"
  fi

  if [[ "$APPLY_MODE" -eq 0 ]]; then
    if [[ -d "$APP_BUNDLE" ]]; then
      inspect_app_bundle "$APP_BUNDLE" "$product_for_path" 1 || true
    elif [[ -n "$CUSTOM_APP_PATH" || "$DO_BUILD_IN_DRY_RUN" -eq 1 ]]; then
      fail "Expected .app bundle not found at ${APP_BUNDLE}"
    else
      warn "No built Release .app found at ${APP_BUNDLE}; run scripts/build-macos-dev.sh --release or pass --build / --app-path to inspect the bundle"
    fi
  elif [[ "$SKIP_BUILD" -eq 1 ]]; then
    if [[ -d "$APP_BUNDLE" ]]; then
      inspect_app_bundle "$APP_BUNDLE" "$product_for_path" 0 || true
    else
      fail "--skip-build specified, but .app bundle not found at ${APP_BUNDLE}"
    fi
  fi

  echo "==> Preflight summary: ${FAILURES} failure(s), ${WARNINGS} warning(s)"
  if [[ "$FAILURES" -gt 0 ]]; then
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# --apply helpers
# ---------------------------------------------------------------------------
build_release_app() {
  setup_build_environment
  cd "$REPO_ROOT"

  export VR_APP_NAME="${EFFECTIVE_PRODUCT_NAME}"

  local features
  features="$(./build.py --flutter --hwcodec --unix-file-copy-paste --screencapturekit --print-features)"
  if [[ -z "$features" ]]; then
    echo "ERROR: build.py --print-features returned an empty feature list" >&2
    exit 1
  fi
  echo "==> Building Rust core (release, VR_APP_NAME=${VR_APP_NAME}, features=${features})..."
  cargo build --locked --release --features "${features}"
  cp -f "${REPO_ROOT}/target/release/liblibrustdesk.dylib" "${REPO_ROOT}/target/release/librustdesk.dylib"

  echo "==> Building Flutter macOS Release app (arm64, Hardened Runtime=YES)..."
  (
    cd "${REPO_ROOT}/flutter"
    flutter pub get --enforce-lockfile
    FLUTTER_XCODE_ARCHS=arm64 \
    FLUTTER_XCODE_ONLY_ACTIVE_ARCH=YES \
    FLUTTER_XCODE_ENABLE_HARDENED_RUNTIME=YES \
    FLUTTER_XCODE_CODE_SIGN_STYLE=Manual \
    FLUTTER_XCODE_CODE_SIGN_IDENTITY="${RESOLVED_SIGN_IDENTITY}" \
    FLUTTER_XCODE_DEVELOPMENT_TEAM="${EFFECTIVE_TEAM_ID}" \
      flutter build macos --no-pub --release
  )

  local app_filename_file="${REPO_ROOT}/flutter/macos/Flutter/ephemeral/.app_filename"
  if [[ -z "$CUSTOM_APP_PATH" && -f "$app_filename_file" ]]; then
    local app_filename
    app_filename="$(trim_whitespace "$(head -n 1 "$app_filename_file" 2>/dev/null || true)")"
    if [[ -n "$app_filename" && "$app_filename" != */* && "$app_filename" == *.app ]]; then
      APP_BUNDLE="${REPO_ROOT}/flutter/build/macos/Build/Products/Release/${app_filename}"
    fi
  fi

  if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "ERROR: Built Release .app not found at ${APP_BUNDLE}" >&2
    exit 1
  fi

  if [[ ! -f "${REPO_ROOT}/target/release/service" ]]; then
    echo "ERROR: ${REPO_ROOT}/target/release/service not found" >&2
    exit 1
  fi
  cp -f "${REPO_ROOT}/target/release/service" "${APP_BUNDLE}/Contents/MacOS/service"
  chmod +x "${APP_BUNDLE}/Contents/MacOS/service"

  FAILURES=0
  inspect_app_bundle "$APP_BUNDLE" "$EFFECTIVE_PRODUCT_NAME" 0
  if [[ "$FAILURES" -gt 0 ]]; then
    echo "ERROR: Newly built .app bundle failed structural/metadata checks" >&2
    exit 1
  fi
}

sign_app_inside_out() {
  local bundle="$1"
  local identity="$2"
  local entitlements="$3"
  local main_exec_name="$4"
  local sign_args=(--force --options runtime --timestamp --sign "$identity")

  echo "==> Signing app bundle inside-out with Developer ID Application (no --deep)..."

  local frameworks_path="${bundle}/Contents/Frameworks"
  if [[ -d "$frameworks_path" ]]; then
    local code framework
    while IFS= read -r -d '' code; do
      if file -b "$code" | grep -q 'Mach-O'; then
        codesign "${sign_args[@]}" "$code"
      fi
    done < <(find "$frameworks_path" -type f -print0)

    while IFS= read -r -d '' framework; do
      codesign "${sign_args[@]}" "$framework"
    done < <(find "$frameworks_path" -depth -type d -name '*.framework' -print0)
  fi

  local macos_dir="${bundle}/Contents/MacOS"
  if [[ -d "$macos_dir" ]]; then
    local bin_file
    while IFS= read -r -d '' bin_file; do
      if [[ "$(basename "$bin_file")" == "$main_exec_name" ]]; then
        continue
      fi
      if file -b "$bin_file" | grep -q 'Mach-O'; then
        codesign "${sign_args[@]}" "$bin_file"
      fi
    done < <(find "$macos_dir" -maxdepth 1 -type f -print0)
  fi

  codesign "${sign_args[@]}" --generate-entitlement-der \
    --entitlements "$entitlements" "$bundle"

  echo "==> Verifying signed .app bundle..."
  codesign --verify --deep --strict --verbose=2 "$bundle"

  local dv_out
  dv_out="$(codesign -dvv "$bundle" 2>&1)"
  if ! printf '%s\n' "$dv_out" | grep -q 'Authority=Developer ID Application:'; then
    echo "ERROR: Signed app Authority does not include 'Developer ID Application:'" >&2
    exit 1
  fi
  if ! printf '%s\n' "$dv_out" | grep -Fq "TeamIdentifier=${EFFECTIVE_TEAM_ID}"; then
    echo "ERROR: Signed app TeamIdentifier does not match configured Apple Team ID" >&2
    exit 1
  fi
  if ! printf '%s\n' "$dv_out" | grep -Fq "Identifier=${EFFECTIVE_BUNDLE_ID}"; then
    echo "ERROR: Signed app Identifier does not match configured PRODUCT_BUNDLE_IDENTIFIER" >&2
    exit 1
  fi
  if ! printf '%s\n' "$dv_out" | grep -Eq '^CodeDirectory .*flags=.*\(runtime\)'; then
    echo "ERROR: Signed app is missing Hardened Runtime flag" >&2
    exit 1
  fi
  ok "Signed .app metadata verified (Developer ID Application, Hardened Runtime, TeamIdentifier & Identifier match)"

  local actual_entitlements
  actual_entitlements="$(codesign -d --entitlements - --xml "$bundle" 2>/dev/null)"
  FAILURES=0
  check_release_entitlements_xml "Signed .app entitlements" "$actual_entitlements"
  if [[ "$FAILURES" -gt 0 ]]; then
    exit 1
  fi
}

package_notarize_and_verify_dmg() {
  local bundle="$1"
  local identity="$2"
  local product_name="$3"

  local app_version
  app_version="$(plutil -extract CFBundleShortVersionString raw "${bundle}/Contents/Info.plist" 2>/dev/null || echo "0.0.0")"
  app_version="$(trim_whitespace "$app_version")"
  [[ -n "$app_version" ]] || app_version="0.0.0"

  local out_dir_abs
  out_dir_abs="$(resolve_repo_path "$OUTPUT_DIR")"
  mkdir -p "$out_dir_abs"

  local dmg_name="${product_name}-${app_version}-arm64.dmg"
  local dmg_path="${out_dir_abs}/${dmg_name}"

  STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/viberemote-dmg-stage.XXXXXX")"
  echo "==> Staging .dmg content for ${product_name} ${app_version}..."
  ditto "$bundle" "${STAGE_DIR}/${product_name}.app"
  ln -s /Applications "${STAGE_DIR}/Applications"

  echo "==> Creating UDZO .dmg at ${dmg_path}..."
  hdiutil create \
    -volname "${product_name} ${app_version}" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$dmg_path"

  rm -rf "$STAGE_DIR"
  STAGE_DIR=""

  echo "==> Signing and verifying .dmg..."
  codesign --force --timestamp --sign "$identity" "$dmg_path"
  codesign --verify --strict --verbose=2 "$dmg_path"

  local notary_auth_args=()
  if [[ "$NOTARY_MODE" == "profile" ]]; then
    notary_auth_args=(--keychain-profile "$VR_NOTARY_PROFILE")
  elif [[ "$NOTARY_MODE" == "api_key" ]]; then
    notary_auth_args=(--key "$RESOLVED_ASC_KEY_PATH" --key-id "$VR_ASC_KEY_ID" --issuer "$VR_ASC_ISSUER_ID")
  else
    echo "ERROR: Notarization mode not initialized" >&2
    exit 1
  fi

  echo "==> Submitting .dmg to Apple notarization service (--wait)..."
  local notary_json notary_rc=0
  notary_json="$(xcrun notarytool submit "$dmg_path" "${notary_auth_args[@]}" --wait --output-format json)" || notary_rc=$?

  local parsed_notary notary_status notary_id
  parsed_notary="$(printf '%s\n' "$notary_json" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    status = data.get("status", "")
    sub_id = data.get("id", "")
    print(f"{status}\t{sub_id}")
except Exception:
    print("\t")
')"
  IFS=$'\t' read -r notary_status notary_id <<< "$parsed_notary"

  if [[ "$notary_rc" -ne 0 || "$notary_status" != "Accepted" ]]; then
    echo "ERROR: Apple notarization failed (status=${notary_status:-unknown}, submission_id=${notary_id:-none})" >&2
    if [[ -n "$notary_id" ]]; then
      echo "==> Fetching notarization log for submission ${notary_id}:" >&2
      xcrun notarytool log "$notary_id" "${notary_auth_args[@]}" >&2 || true
    fi
    exit 1
  fi
  ok "Apple notarization accepted (submission_id=${notary_id})"

  echo "==> Stapling and validating notarization ticket..."
  xcrun stapler staple "$dmg_path"
  xcrun stapler validate "$dmg_path"

  echo "==> Verifying Gatekeeper (spctl) on .dmg..."
  spctl -a -t open --context context:primary-signature -vv "$dmg_path"

  echo "==> Mounting .dmg read-only to verify inner .app signature & Gatekeeper..."
  MOUNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/viberemote-dmg-mount.XXXXXX")"
  hdiutil attach "$dmg_path" -readonly -nobrowse -mountpoint "$MOUNT_DIR" >/dev/null
  local mounted_app="${MOUNT_DIR}/${product_name}.app"
  codesign --verify --deep --strict --verbose=2 "$mounted_app"
  spctl -a -t exec -vv "$mounted_app"
  hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1 || { sleep 1; hdiutil detach -force "$MOUNT_DIR" >/dev/null; }
  rmdir "$MOUNT_DIR" 2>/dev/null || true
  MOUNT_DIR=""

  (
    cd "$out_dir_abs"
    shasum -a 256 "$dmg_name" > "${dmg_name}.sha256"
  )

  ok "Release DMG verified and ready: ${dmg_path}"
  ok "SHA-256 checksum written: ${dmg_path}.sha256"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
run_preflight

if [[ "$APPLY_MODE" -eq 0 ]]; then
  echo "==> Dry-run preflight passed. Re-run with --apply when ready to sign, package, and notarize."
  exit 0
fi

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  build_release_app
fi

sign_app_inside_out \
  "$APP_BUNDLE" \
  "$RESOLVED_SIGN_IDENTITY" \
  "$ENTITLEMENTS_FILE" \
  "$EFFECTIVE_PRODUCT_NAME"

package_notarize_and_verify_dmg \
  "$APP_BUNDLE" \
  "$RESOLVED_SIGN_IDENTITY" \
  "$EFFECTIVE_PRODUCT_NAME"
