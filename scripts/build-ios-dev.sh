#!/usr/bin/env bash
# VibeRemote iOS / iPadOS (arm64) local cross-compilation & dev build script.
# Never modifies the global Flutter SDK and never runs flutter_rust_bridge_codegen.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

EXPECTED_FLUTTER_VERSION="3.44.9"
DEFAULT_VCPKG_BASELINE="9e593bb18ea69cc5095e012465dcd675a822ed0d"
MIN_RUST_MAJOR=1
MIN_RUST_MINOR=81

# CLI flags
CHECK_ONLY=0
TARGET_KIND="device"   # device | simulator
BUILD_MODE=""          # resolved after arg parsing (device -> release, simulator -> debug)
SKIP_CARGO=0
SKIP_FLUTTER=0
RUN_TESTS=0
VIBE_ENV_FILE=""
NO_VIBE_ENV=0
DEFAULT_VIBE_ENV_FILE="${REPO_ROOT}/deploy/vibe-build.local.env"
LOADED_VIBE_ENV_FILE=""
RESOLVED_APP_NAME="VibeRemote"

usage() {
  cat <<'EOF'
Usage: scripts/build-ios-dev.sh [options]

Preflight, cross-compile, build, or test VibeRemote for iOS / iPadOS (arm64).

Options:
  --check            Run environment & repository preflight checks only, then exit
  --device           Target physical iOS / iPadOS arm64 device (default)
  --simulator        Target Apple Silicon iOS Simulator (debug mode; see note below)
  --release          Build in Release mode (default for --device)
  --debug            Build in Debug mode (default for --simulator)
  --skip-cargo       Skip `cargo build` (and Rust check when combined with --test)
  --skip-flutter     Skip `flutter build ios` (and Flutter analyze/test with --test)
  --test             Run Rust target check (`cargo check`) and Flutter analyze/test
  --env-file <path>  Safely load allowlisted VR_* build env vars from file
  --no-vibe-env      Disable auto-loading deploy/vibe-build.local.env
  -h, --help         Show this help message

Notes:
  - Physical device builds use Rust target `aarch64-apple-ios` and vcpkg triplet
    `arm64-ios` (`$VCPKG_ROOT/installed/arm64-ios`), built with `--no-codesign`.
  - To avoid clobbering macOS `ffmpeg:arm64-osx` in manifest mode, install
    `arm64-ios` into `$VCPKG_ROOT/installed-ios` and symlink it into
    `$VCPKG_ROOT/installed/arm64-ios` (exact command printed by `--check`).
  - Upstream `hwcodec`/`scrap` build scripts map `target_os = "ios"` to `arm64-ios`
    device archives; `--simulator` requires an Apple Silicon simulator static lib
    (pass `VR_RUST_LIB_PATH` with `--skip-cargo`) or use `--device --release`.

Environment overrides (preserved if already set):
  VCPKG_ROOT                  Path to pinned vcpkg checkout (default: $HOME/vcpkg)
  FLUTTER_ROOT                Path to Flutter SDK root (default: $HOME/development/flutter)
  LIBCLANG_PATH               Directory containing libclang.dylib (auto-detected from Homebrew llvm)
  IPHONEOS_DEPLOYMENT_TARGET  iOS deployment target (default: 15.0)
  VR_RUST_LIB_PATH            Optional override path to libviberemote_core.a
  VR_*                        Compile-time VibeRemote defaults (auto-loaded from
                              deploy/vibe-build.local.env when present; shell overrides win)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY=1
      shift
      ;;
    --device)
      TARGET_KIND="device"
      shift
      ;;
    --simulator)
      TARGET_KIND="simulator"
      shift
      ;;
    --release)
      BUILD_MODE="release"
      shift
      ;;
    --debug)
      BUILD_MODE="debug"
      shift
      ;;
    --skip-cargo)
      SKIP_CARGO=1
      shift
      ;;
    --skip-flutter)
      SKIP_FLUTTER=1
      shift
      ;;
    --test)
      RUN_TESTS=1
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
    --no-vibe-env)
      NO_VIBE_ENV=1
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

if [[ "$NO_VIBE_ENV" -eq 1 && -n "$VIBE_ENV_FILE" ]]; then
  echo "ERROR: --env-file and --no-vibe-env cannot be used together" >&2
  exit 2
fi

if [[ -z "$BUILD_MODE" ]]; then
  if [[ "$TARGET_KIND" == "simulator" ]]; then
    BUILD_MODE="debug"
  else
    BUILD_MODE="release"
  fi
fi

if [[ "$TARGET_KIND" == "simulator" && "$BUILD_MODE" == "release" && "$SKIP_FLUTTER" -eq 0 && "$CHECK_ONLY" -eq 0 ]]; then
  echo "ERROR: Flutter does not support --release for iOS Simulator builds; use --simulator --debug or --device --release" >&2
  exit 2
fi

RUST_TARGET="aarch64-apple-ios"
SDK_NAME="iphoneos"
if [[ "$TARGET_KIND" == "simulator" ]]; then
  RUST_TARGET="aarch64-apple-ios-sim"
  SDK_NAME="iphonesimulator"
fi

# ---------------------------------------------------------------------------
# Tool path auto-discovery (never clobber explicit caller overrides)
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

CARGO_BIN="${CARGO_HOME:-$HOME/.cargo}/bin"
LOCAL_BIN="$HOME/.local/bin"
DEFAULT_FLUTTER_DIR="$HOME/development/flutter"

if [[ -n "${FLUTTER_ROOT:-}" ]]; then
  force_prepend_path "${FLUTTER_ROOT}/bin"
else
  prepend_path_if_missing "${DEFAULT_FLUTTER_DIR}/bin"
fi

if [[ -n "${CARGO_HOME:-}" ]]; then
  force_prepend_path "${CARGO_BIN}"
else
  prepend_path_if_missing "${CARGO_BIN}"
fi

if [[ -x "${LOCAL_BIN}/nasm" ]]; then
  force_prepend_path "${LOCAL_BIN}"
else
  prepend_path_if_missing "${LOCAL_BIN}"
fi
export PATH

export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg}"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-15.0}"

if [[ -z "${LIBCLANG_PATH:-}" ]]; then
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

# ---------------------------------------------------------------------------
# Logging & counters
# ---------------------------------------------------------------------------
FAILURES=0
WARNINGS=0

ok()   { printf '[OK]   %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; WARNINGS=$((WARNINGS + 1)); }
fail() { printf '[FAIL] %s\n' "$1" >&2; FAILURES=$((FAILURES + 1)); }

# ---------------------------------------------------------------------------
# Safe VibeRemote build env loader (allowlisted VR_* keys only; never `source`)
# ---------------------------------------------------------------------------
trim_whitespace() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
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

load_vibe_env_file() {
  local env_file="$1"
  local file_mode raw_line line key val
  local re_dquote='^"([^"]*)"([[:space:]]*(#.*)?)?$'
  local re_squote="^'([^']*)'([[:space:]]*(#.*)?)?$"
  local re_inline_comment='^([^#]*[^[:space:]])[[:space:]]+#.*$'

  file_mode="$(stat -f '%Lp' "$env_file" 2>/dev/null || stat -c '%a' "$env_file" 2>/dev/null || echo "unknown")"
  if [[ "$file_mode" != "600" && "$file_mode" != "400" ]]; then
    warn "Build env file ${env_file} has mode ${file_mode}; recommend: chmod 600 '${env_file}'"
  fi

  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    raw_line="${raw_line%$'\r'}"
    line="$(trim_whitespace "$raw_line")"
    [[ -z "$line" || "${line:0:1}" == "#" ]] && continue

    if [[ "$line" == export[[:space:]]* ]]; then
      line="$(trim_whitespace "${line#export}")"
    fi

    if [[ "$line" != *=* ]]; then
      warn "Ignoring malformed line in ${env_file} (missing '=')"
      continue
    fi

    key="$(trim_whitespace "${line%%=*}")"
    val="$(trim_whitespace "${line#*=}")"

    if ! is_allowed_vibe_env_key "$key"; then
      warn "Ignoring non-allowlisted key '${key}' in ${env_file}"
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

  LOADED_VIBE_ENV_FILE="$env_file"
}

has_any_vibe_env() {
  local k
  for k in \
    VR_APP_NAME VR_RENDEZVOUS_SERVER VR_RELAY_SERVER VR_API_SERVER VR_PORTAL_URL \
    VR_RS_PUB_KEY VR_WS_PORT VR_ALLOW_WEBSOCKET VR_RELAY_FALLBACK_DELAY \
    VR_ID_WHITELIST VR_APPROVE_MODE VR_VERIFICATION_METHOD VR_ENABLE_TRUSTED_DEVICES \
    VR_P2P_SIGNAL_ENABLED; do
    if [[ -n "${!k:-}" ]]; then
      return 0
    fi
  done
  return 1
}

count_csv_entries() {
  local csv="$1"
  local count=0
  local item trimmed
  local IFS=','
  read -r -a _parts <<< "$csv"
  for item in "${_parts[@]+"${_parts[@]}"}"; do
    trimmed="$(trim_whitespace "$item")"
    if [[ -n "$trimmed" ]]; then
      count=$((count + 1))
    fi
  done
  printf '%d' "$count"
}

resolve_ios_app_name() {
  local result="VibeRemote"
  local cfg raw_line line key val
  for cfg in \
    "${REPO_ROOT}/flutter/ios/Flutter/AppInfo.xcconfig" \
    "${REPO_ROOT}/flutter/ios/Flutter/LocalSigning.xcconfig"; do
    [[ -f "$cfg" ]] || continue
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
      raw_line="${raw_line%$'\r'}"
      line="${raw_line%%//*}"
      line="$(trim_whitespace "$line")"
      [[ -z "$line" || "$line" != *=* ]] && continue
      key="$(trim_whitespace "${line%%=*}")"
      if [[ "$key" == "VR_APP_NAME" || "$key" == "VR_DISPLAY_NAME" ]]; then
        val="$(trim_whitespace "${line#*=}")"
        if [[ "$val" == \"*\" && ${#val} -ge 2 ]]; then
          val="${val:1:${#val}-2}"
        fi
        if [[ -n "$val" ]]; then
          result="$val"
        fi
      fi
    done < "$cfg"
  done
  printf '%s' "$result"
}

print_vibe_env_summary() {
  local src="environment"
  if [[ -n "$LOADED_VIBE_ENV_FILE" ]]; then
    src="$LOADED_VIBE_ENV_FILE"
  fi

  local key_state="<unset>"
  if [[ -n "${VR_RS_PUB_KEY:-}" ]]; then
    key_state="<set (redacted)>"
  fi

  local wl_state="<unset>"
  if [[ -n "${VR_ID_WHITELIST:-}" ]]; then
    local wl_count
    wl_count="$(count_csv_entries "${VR_ID_WHITELIST}")"
    wl_state="<set (${wl_count} entries, redacted)>"
  fi

  local server_state="<unset>"
  [[ -n "${VR_RENDEZVOUS_SERVER:-}" ]] && server_state="<configured>"
  local relay_state="<unset>"
  [[ -n "${VR_RELAY_SERVER:-}" ]] && relay_state="<configured>"
  local api_state="<unset>"
  [[ -n "${VR_API_SERVER:-}" ]] && api_state="<configured>"
  local portal_state="<unset>"
  [[ -n "${VR_PORTAL_URL:-}" ]] && portal_state="<configured>"

  ok "VibeRemote build env active (source: ${src})"
  printf '       app=%s | server=%s | relay=%s | api=%s | portal=%s\n' \
    "${VR_APP_NAME:-<default: ${RESOLVED_APP_NAME}>}" \
    "$server_state" \
    "$relay_state" \
    "$api_state" \
    "$portal_state"
  printf '       ws=%s (port=%s) | relay_delay=%s | approve=%s | verify=%s | trusted=%s\n' \
    "${VR_ALLOW_WEBSOCKET:-N}" \
    "${VR_WS_PORT:-<default: 9443>}" \
    "${VR_RELAY_FALLBACK_DELAY:-<default: 1>}" \
    "${VR_APPROVE_MODE:-<default: password>}" \
    "${VR_VERIFICATION_METHOD:-<default: use-permanent-password>}" \
    "${VR_ENABLE_TRUSTED_DEVICES:-<default: Y>}"
  printf '       rs_pub_key=%s | id_whitelist=%s\n' \
    "$key_state" \
    "$wl_state"
}

init_vibe_build_env() {
  RESOLVED_APP_NAME="$(resolve_ios_app_name)"

  if [[ -n "$VIBE_ENV_FILE" ]]; then
    if [[ ! -f "$VIBE_ENV_FILE" ]]; then
      fail "Specified --env-file not found: ${VIBE_ENV_FILE}"
      return 0
    fi
    load_vibe_env_file "$VIBE_ENV_FILE"
  elif [[ "$NO_VIBE_ENV" -eq 0 && -f "$DEFAULT_VIBE_ENV_FILE" ]]; then
    load_vibe_env_file "$DEFAULT_VIBE_ENV_FILE"
  fi

  local had_explicit_env=0
  if [[ -n "$LOADED_VIBE_ENV_FILE" ]] || has_any_vibe_env; then
    had_explicit_env=1
  fi

  local auto_synced_app_name=0
  if [[ -n "${VR_APP_NAME:-}" ]]; then
    if [[ "${VR_APP_NAME}" != "${RESOLVED_APP_NAME}" ]]; then
      warn "VR_APP_NAME ('${VR_APP_NAME}') differs from iOS xcconfig app name ('${RESOLVED_APP_NAME}')"
    fi
  elif [[ "$NO_VIBE_ENV" -eq 0 || "$SKIP_FLUTTER" -eq 0 ]]; then
    export VR_APP_NAME="${RESOLVED_APP_NAME}"
    auto_synced_app_name=1
  fi

  if [[ "$had_explicit_env" -eq 1 ]]; then
    print_vibe_env_summary
  elif [[ "$auto_synced_app_name" -eq 1 ]]; then
    ok "Aligned Rust VR_APP_NAME with iOS xcconfig: ${VR_APP_NAME}"
  fi
}

read_expected_vcpkg_baseline() {
  local vcpkg_json="${REPO_ROOT}/vcpkg.json"
  if [[ -f "$vcpkg_json" ]] && command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        data = json.load(f)
    print(data["vcpkg-configuration"]["default-registry"]["baseline"])
except Exception:
    print(sys.argv[2])
' "$vcpkg_json" "$DEFAULT_VCPKG_BASELINE"
  else
    printf '%s\n' "$DEFAULT_VCPKG_BASELINE"
  fi
}

run_preflight() {
  echo "==> Running VibeRemote iOS / iPadOS preflight checks (target=${TARGET_KIND}, mode=${BUILD_MODE})"

  # 1. Host platform: macOS Apple Silicon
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

  # 2. Xcode & iOS SDK
  if command -v xcodebuild >/dev/null 2>&1 && command -v xcrun >/dev/null 2>&1; then
    local xcode_ver sdk_path
    xcode_ver="$(xcodebuild -version 2>/dev/null | head -n 1 || echo "unknown")"
    sdk_path="$(xcrun --sdk "${SDK_NAME}" --show-sdk-path 2>/dev/null || true)"
    if [[ -n "$sdk_path" && -d "$sdk_path" ]]; then
      ok "Xcode & ${SDK_NAME} SDK: ${xcode_ver} (${sdk_path})"
    else
      fail "Xcode ${SDK_NAME} SDK not found (install Xcode and run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer)"
    fi
  else
    fail "Xcode CLI tools (xcodebuild / xcrun) not found"
  fi

  # 3. Rust >= 1.81 & target installed
  if command -v rustc >/dev/null 2>&1 && command -v cargo >/dev/null 2>&1; then
    local rustc_ver semver rust_major rust_minor
    rustc_ver="$(rustc --version)"
    semver="$(printf '%s\n' "$rustc_ver" | awk '{print $2}')"
    rust_major="$(printf '%s\n' "$semver" | cut -d. -f1)"
    rust_minor="$(printf '%s\n' "$semver" | cut -d. -f2)"
    if [[ "$rust_major" =~ ^[0-9]+$ && "$rust_minor" =~ ^[0-9]+$ ]] && \
       (( rust_major > MIN_RUST_MAJOR || (rust_major == MIN_RUST_MAJOR && rust_minor >= MIN_RUST_MINOR) )); then
      ok "Rust toolchain: ${rustc_ver} ($(command -v rustc))"
    else
      fail "Rust >= ${MIN_RUST_MAJOR}.${MIN_RUST_MINOR} required, found: ${rustc_ver}"
    fi

    if command -v rustup >/dev/null 2>&1; then
      if rustup target list --installed 2>/dev/null | grep -Fxq "${RUST_TARGET}"; then
        ok "Rust iOS target installed: ${RUST_TARGET}"
      elif [[ "$SKIP_CARGO" -eq 0 || "$CHECK_ONLY" -eq 1 ]]; then
        fail "Rust target '${RUST_TARGET}' is not installed. Run: rustup target add ${RUST_TARGET}"
      else
        warn "Rust target '${RUST_TARGET}' is not installed (skipped because --skip-cargo is set)"
      fi
    else
      warn "rustup not found on PATH; cannot verify installed target '${RUST_TARGET}'"
    fi
  else
    fail "Rust toolchain (rustc/cargo) not found; install Rust >= ${MIN_RUST_MAJOR}.${MIN_RUST_MINOR} via rustup"
  fi

  # 4. NASM 2.x (reject NASM 3.x)
  if command -v nasm >/dev/null 2>&1; then
    local nasm_path nasm_ver nasm_semver nasm_major
    nasm_path="$(command -v nasm)"
    if nasm_ver="$("$nasm_path" --version 2>&1)"; then
      nasm_semver="$(printf '%s\n' "$nasm_ver" | awk '/NASM version/ {print $3; exit}')"
      nasm_major="$(printf '%s\n' "$nasm_semver" | cut -d. -f1)"
      if [[ "$nasm_major" == "2" ]]; then
        ok "NASM: ${nasm_ver} (${nasm_path})"
      elif [[ "$nasm_major" == "3" ]]; then
        fail "NASM 3.x detected (${nasm_ver} at ${nasm_path}). NASM 3.x is incompatible with aom/libvpx; install NASM 2.16.03 into \$HOME/.local/bin/nasm."
      else
        fail "Expected NASM 2.x, found '${nasm_ver}' at ${nasm_path}"
      fi
    else
      fail "nasm at ${nasm_path} failed to execute (${nasm_ver})"
    fi
  else
    fail "NASM 2.x not found; install native arm64 NASM 2.16.03 into \$HOME/.local/bin/nasm"
  fi

  # 5. Required CLI tools
  local tool tool_path
  for tool in pkg-config pod cmake python3 plutil; do
    if tool_path="$(command -v "$tool" 2>/dev/null)"; then
      ok "Tool ${tool}: ${tool_path}"
    else
      fail "Required tool missing: ${tool}"
    fi
  done

  # 6. LIBCLANG_PATH (for bindgen / hwcodec)
  if [[ -n "${LIBCLANG_PATH:-}" && -f "${LIBCLANG_PATH}/libclang.dylib" ]]; then
    ok "LIBCLANG_PATH: ${LIBCLANG_PATH}"
  else
    fail "LIBCLANG_PATH not set or missing libclang.dylib (install Homebrew llvm@20 or export LIBCLANG_PATH)"
  fi

  # 7. Flutter SDK & CocoaPods mode
  if [[ "$CHECK_ONLY" -eq 1 || "$SKIP_FLUTTER" -eq 0 ]]; then
    if command -v flutter >/dev/null 2>&1; then
      local flutter_path flutter_ver flutter_config_json swiftpm_state
      flutter_path="$(command -v flutter)"
      flutter_ver="$(flutter --version --machine 2>/dev/null | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin).get("frameworkVersion", ""))
except Exception:
    pass
' 2>/dev/null || true)"
      if [[ -z "$flutter_ver" ]]; then
        flutter_ver="$(flutter --version 2>/dev/null | awk 'NR==1 {print $2}')"
      fi
      if [[ "$flutter_ver" == "$EXPECTED_FLUTTER_VERSION" ]]; then
        ok "Flutter SDK: ${flutter_ver} (${flutter_path})"
      else
        warn "Flutter SDK version is '${flutter_ver:-unknown}' (expected ${EXPECTED_FLUTTER_VERSION}) at ${flutter_path}"
      fi

      flutter_config_json="$(flutter config --machine 2>/dev/null || true)"
      swiftpm_state="$(printf '%s' "$flutter_config_json" | python3 -c '
import json, sys
try:
    cfg = json.load(sys.stdin)
    val = cfg.get("enable-swift-package-manager")
    if val is False:
        print("disabled")
    elif val is True:
        print("enabled")
    else:
        print("unset")
except Exception:
    print("unknown")
' 2>/dev/null || echo "unknown")"
      if [[ "$swiftpm_state" == "disabled" ]]; then
        ok "Flutter SwiftPM: disabled (CocoaPods mode active)"
      else
        warn "Flutter SwiftPM is '${swiftpm_state}'. Run: flutter config --no-enable-swift-package-manager"
      fi
    else
      fail "Flutter SDK not found (expected ${EXPECTED_FLUTTER_VERSION} at \${FLUTTER_ROOT:-\$HOME/development/flutter}/bin)"
    fi
  fi

  # 8. vcpkg pinned commit & arm64-ios libraries (non-destructive coexistence with arm64-osx)
  local expected_vcpkg_commit
  expected_vcpkg_commit="$(read_expected_vcpkg_baseline)"
  if [[ -x "${VCPKG_ROOT}/vcpkg" ]]; then
    local actual_vcpkg_commit
    actual_vcpkg_commit="$(git -C "${VCPKG_ROOT}" rev-parse HEAD 2>/dev/null || echo "unknown")"
    if [[ "$actual_vcpkg_commit" == "$expected_vcpkg_commit" ]]; then
      ok "vcpkg commit: ${actual_vcpkg_commit} (${VCPKG_ROOT})"
    else
      fail "vcpkg HEAD (${actual_vcpkg_commit}) does not match vcpkg.json baseline (${expected_vcpkg_commit}). Run: git -C \"${VCPKG_ROOT}\" checkout ${expected_vcpkg_commit} && \"${VCPKG_ROOT}/bootstrap-vcpkg.sh\" -disableMetrics"
    fi
  else
    fail "vcpkg not found or not bootstrapped at ${VCPKG_ROOT}"
  fi

  local ios_vcpkg_lib="${VCPKG_ROOT}/installed/arm64-ios/lib"
  local missing_ios_libs=()
  local req_lib
  for req_lib in libvpx.a libaom.a libyuv.a libopus.a libavcodec.a libavformat.a libavutil.a; do
    if [[ ! -f "${ios_vcpkg_lib}/${req_lib}" ]]; then
      missing_ios_libs+=("${req_lib}")
    fi
  done
  if [[ "${#missing_ios_libs[@]}" -eq 0 ]]; then
    ok "vcpkg arm64-ios libraries present: ${VCPKG_ROOT}/installed/arm64-ios"
  else
    fail "vcpkg arm64-ios libraries missing (${missing_ios_libs[*]}) at ${ios_vcpkg_lib}. Install without clobbering arm64-osx: \"${VCPKG_ROOT}/vcpkg\" install --triplet arm64-ios --x-install-root=\"${VCPKG_ROOT}/installed-ios\" && ln -sfn \"${VCPKG_ROOT}/installed-ios/arm64-ios\" \"${VCPKG_ROOT}/installed/arm64-ios\""
  fi

  if [[ -d "${VCPKG_ROOT}/installed/arm64-osx/lib" && ! -f "${VCPKG_ROOT}/installed/arm64-osx/lib/libavcodec.a" ]]; then
    warn "macOS ffmpeg (libavcodec.a) missing under ${VCPKG_ROOT}/installed/arm64-osx/lib; restore with: \"${VCPKG_ROOT}/vcpkg\" install --triplet arm64-osx --x-install-root=\"${VCPKG_ROOT}/installed\""
  fi

  # 9. libs/hbb_common submodule
  if [[ -f "${REPO_ROOT}/libs/hbb_common/Cargo.toml" ]]; then
    ok "Submodule libs/hbb_common initialized"
  else
    fail "Submodule libs/hbb_common not initialized. Run: git submodule update --init --recursive libs/hbb_common"
  fi

  # 10. Six gitignored Flutter-Rust-Bridge baseline files (NEVER auto-run codegen)
  local missing_bridges=0
  local bridge_file
  for bridge_file in \
    "src/bridge_generated.rs" \
    "src/bridge_generated.io.rs" \
    "flutter/lib/generated_bridge.dart" \
    "flutter/lib/generated_bridge.freezed.dart" \
    "flutter/macos/Runner/bridge_generated.h" \
    "flutter/ios/Runner/bridge_generated.h"; do
    if [[ ! -f "${REPO_ROOT}/${bridge_file}" ]]; then
      fail "Missing gitignored bridge file: ${bridge_file}"
      missing_bridges=$((missing_bridges + 1))
    fi
  done
  if [[ "$missing_bridges" -eq 0 ]]; then
    ok "All 6 Flutter-Rust-Bridge baseline files present"
  else
    cat >&2 <<'EOF'
       Do NOT run flutter_rust_bridge_codegen locally.
       Download the official `bridge-artifact-flutter-3.44` artifact from upstream
       RustDesk GitHub Actions (`bridge.yml`) and unpack it into the repo root.
EOF
  fi

  # 11. iOS Xcode configuration hygiene
  local ios_cfg_ok=1
  for cfg_file in \
    "${REPO_ROOT}/flutter/ios/Flutter/AppInfo.xcconfig" \
    "${REPO_ROOT}/flutter/ios/Runner/Info.plist" \
    "${REPO_ROOT}/flutter/ios/Runner/Runner.entitlements"; do
    if [[ ! -f "$cfg_file" ]]; then
      fail "Missing required iOS configuration file: ${cfg_file}"
      ios_cfg_ok=0
    fi
  done
  if [[ "$ios_cfg_ok" -eq 1 ]]; then
    if plutil -lint "${REPO_ROOT}/flutter/ios/Runner/Info.plist" >/dev/null 2>&1 && \
       plutil -lint "${REPO_ROOT}/flutter/ios/Runner/Runner.entitlements" >/dev/null 2>&1; then
      ok "iOS Xcode configs valid (AppInfo.xcconfig, Info.plist, Runner.entitlements)"
    else
      fail "plutil -lint failed on flutter/ios/Runner/Info.plist or Runner.entitlements"
    fi
  fi

  # 12. Optional VibeRemote compile-time build env
  init_vibe_build_env

  echo "==> Preflight summary: ${FAILURES} failure(s), ${WARNINGS} warning(s)"
  if [[ "$FAILURES" -gt 0 ]]; then
    exit 1
  fi
}

run_preflight

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  exit 0
fi

cd "${REPO_ROOT}"

CARGO_PROFILE_FLAG=""
if [[ "$BUILD_MODE" == "release" ]]; then
  CARGO_PROFILE_FLAG="--release"
fi

DEFAULT_RUST_LIB="${REPO_ROOT}/target/${RUST_TARGET}/${BUILD_MODE}/libviberemote_core.a"
EFFECTIVE_RUST_LIB="${VR_RUST_LIB_PATH:-${DEFAULT_RUST_LIB}}"

echo "==> Target: ${TARGET_KIND} (${RUST_TARGET}) | Mode: ${BUILD_MODE} | Deployment target: iOS ${IPHONEOS_DEPLOYMENT_TARGET}"

# ---------------------------------------------------------------------------
# Step 1: Rust iOS static library build
# ---------------------------------------------------------------------------
if [[ "$SKIP_CARGO" -eq 0 ]]; then
  if [[ "$TARGET_KIND" == "simulator" ]]; then
    echo "ERROR: Upstream scrap/hwcodec link arm64-ios (iphoneos) vcpkg archives for target_os=\"ios\"." >&2
    echo "       For simulator UI builds, provide an iphonesimulator static lib via VR_RUST_LIB_PATH with --skip-cargo," >&2
    echo "       or build for physical device with: scripts/build-ios-dev.sh --device --release" >&2
    exit 1
  fi
  echo "==> Building Rust iOS static library (${RUST_TARGET}, ${BUILD_MODE})..."
  if [[ -n "$CARGO_PROFILE_FLAG" ]]; then
    cargo build --locked --target "${RUST_TARGET}" --features flutter,hwcodec "${CARGO_PROFILE_FLAG}" --lib
  else
    cargo build --locked --target "${RUST_TARGET}" --features flutter,hwcodec --lib
  fi
  if [[ ! -s "${EFFECTIVE_RUST_LIB}" ]]; then
    echo "ERROR: Expected Rust static library missing or empty: ${EFFECTIVE_RUST_LIB}" >&2
    exit 1
  fi
  ok "Built Rust static library: ${EFFECTIVE_RUST_LIB}"
else
  echo "==> Skipping cargo build (--skip-cargo)"
  if [[ "$SKIP_FLUTTER" -eq 0 && ! -s "${EFFECTIVE_RUST_LIB}" ]]; then
    echo "ERROR: Rust static library not found at ${EFFECTIVE_RUST_LIB}; build it first or set VR_RUST_LIB_PATH" >&2
    exit 1
  fi
fi

# ---------------------------------------------------------------------------
# Step 2: Flutter iOS build (--no-codesign for dev verification)
# ---------------------------------------------------------------------------
if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
  echo "==> Building Flutter iOS app (${TARGET_KIND}, ${BUILD_MODE}, --no-codesign)..."
  (
    cd "${REPO_ROOT}/flutter"
    flutter pub get --enforce-lockfile
    if [[ "$TARGET_KIND" == "simulator" ]]; then
      FLUTTER_XCODE_VR_RUST_LIB_PATH="${EFFECTIVE_RUST_LIB}" \
        flutter build ios --no-pub --simulator --debug
    else
      FLUTTER_XCODE_VR_RUST_LIB_PATH="${EFFECTIVE_RUST_LIB}" \
        flutter build ios --no-pub --no-codesign "--${BUILD_MODE}"
    fi
  )

  if [[ "$TARGET_KIND" == "simulator" ]]; then
    APP_BUNDLE="${REPO_ROOT}/flutter/build/ios/iphonesimulator/Runner.app"
  else
    APP_BUNDLE="${REPO_ROOT}/flutter/build/ios/iphoneos/Runner.app"
  fi
  if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "ERROR: Built iOS app bundle not found at ${APP_BUNDLE}" >&2
    exit 1
  fi
  ok "Built iOS app bundle: ${APP_BUNDLE}"
else
  echo "==> Skipping Flutter iOS build (--skip-flutter)"
fi

# ---------------------------------------------------------------------------
# Step 3: Optional checks & tests (--test)
# ---------------------------------------------------------------------------
if [[ "$RUN_TESTS" -eq 1 ]]; then
  if [[ "$SKIP_CARGO" -eq 0 && "$TARGET_KIND" == "device" ]]; then
    echo "==> Running Rust iOS cross-target check (${RUST_TARGET})..."
    cargo check --offline --target "${RUST_TARGET}" --features flutter,hwcodec --lib
  fi

  if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
    echo "==> Running Flutter analyze (lib/) and unit tests..."
    (
      cd "${REPO_ROOT}/flutter"
      flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings lib
      flutter test --no-pub --timeout 60s
    )
  fi
fi
