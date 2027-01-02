#!/usr/bin/env bash
# VibeRemote Android (arm64-v8a, API 28+) local cross-compilation & dev build script.
# Never modifies the global Flutter SDK, never runs flutter_rust_bridge_codegen,
# and never runs upstream flutter/build_android_deps.sh (isolates ~/vcpkg/installed-android).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

EXPECTED_FLUTTER_VERSION="3.44.9"
DEFAULT_VCPKG_BASELINE="9e593bb18ea69cc5095e012465dcd675a822ed0d"
EXPECTED_NDK_VERSION="28.2.13676358"
EXPECTED_COMPILE_SDK="36"
EXPECTED_BUILD_TOOLS="36.0.0"
ANDROID_MIN_API="28"
RUST_TARGET="aarch64-linux-android"
ANDROID_ABI="arm64-v8a"
MIN_RUST_MAJOR=1
MIN_RUST_MINOR=81
MIN_JAVA_MAJOR=17

# CLI flags
CHECK_ONLY=0
BUILD_MODE="debug"     # debug | release
SKIP_CARGO=0
SKIP_FLUTTER=0
RUN_TESTS=0
VIBE_ENV_FILE=""
NO_VIBE_ENV=0
DEFAULT_VIBE_ENV_FILE="${REPO_ROOT}/deploy/vibe-build.local.env"
LOADED_VIBE_ENV_FILE=""

usage() {
  cat <<'EOF'
Usage: scripts/build-android-dev.sh [options]

Preflight, cross-compile, build, or test VibeRemote for Android (arm64-v8a, API 28+).

Options:
  --check            Run environment, vcpkg NEON/isolation & anti-leakage preflight checks only
  --debug            Build in Debug mode (default)
  --release          Build in Release mode (uses debug signing fallback if key.properties absent)
  --skip-cargo       Skip `cargo ndk` build & libc++_shared.so copy
  --skip-flutter     Skip `flutter build apk`
  --test             Run Rust target check (`cargo ndk check`) and Flutter analyze/test
  --env-file <path>  Safely load allowlisted VR_* build env vars from file
  --no-vibe-env      Disable auto-loading deploy/vibe-build.local.env
  -h, --help         Show this help message

Notes:
  - Uses isolated zero-FFmpeg Android vcpkg manifest (`res/vcpkg-android/vcpkg.json`)
    installed into `$VCPKG_ROOT/installed-android` and symlinked at
    `$VCPKG_ROOT/installed/arm64-android` so `arm64-osx` and `arm64-ios` are untouched.
  - Verifies via NDK `llvm-nm` that `libvpx.a` contains ARMv8 NEON symbols (`vpx_.*_neon`).
  - Copies NDK `darwin-x86_64` sysroot `libc++_shared.so` alongside `libviberemote_core.so`.

Environment overrides (preserved if already set):
  VCPKG_ROOT        Path to pinned vcpkg checkout (default: $HOME/vcpkg)
  ANDROID_HOME      Path to Android SDK root (default: $HOME/Library/Android/sdk)
  ANDROID_NDK_HOME  Path to NDK r28c (default: $ANDROID_HOME/ndk/28.2.13676358)
  FLUTTER_ROOT      Path to Flutter SDK root (default: $HOME/development/flutter)
  JAVA_HOME         Path to JDK 17+ (auto-detected from Homebrew openjdk@17)
  LIBCLANG_PATH     Directory containing libclang.dylib (auto-detected from Homebrew llvm)
  VR_*              Compile-time VibeRemote defaults (auto-loaded from
                    deploy/vibe-build.local.env when present; shell overrides win)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY=1
      shift
      ;;
    --debug)
      BUILD_MODE="debug"
      shift
      ;;
    --release)
      BUILD_MODE="release"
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

if [[ -z "${JAVA_HOME:-}" ]]; then
  for candidate in \
    "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home" \
    "/usr/local/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"; do
    if [[ -x "${candidate}/bin/java" ]]; then
      export JAVA_HOME="${candidate}"
      break
    fi
  done
fi
if [[ -n "${JAVA_HOME:-}" ]]; then
  force_prepend_path "${JAVA_HOME}/bin"
fi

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

export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
export ANDROID_SDK_ROOT="${ANDROID_HOME}"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_HOME}/ndk/${EXPECTED_NDK_VERSION}}"
prepend_path_if_missing "${ANDROID_HOME}/platform-tools"
prepend_path_if_missing "${ANDROID_HOME}/cmdline-tools/latest/bin"
export PATH

export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg}"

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

NDK_PREBUILT_DIR="${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/darwin-x86_64"
NDK_SYSROOT="${NDK_PREBUILT_DIR}/sysroot"
NDK_LLVM_NM="${NDK_PREBUILT_DIR}/bin/llvm-nm"
NDK_LIBCPP_SHARED="${NDK_SYSROOT}/usr/lib/aarch64-linux-android/libc++_shared.so"

if [[ -z "${BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android:-}" && -d "${NDK_SYSROOT}" ]]; then
  export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=${NDK_SYSROOT} -I${NDK_SYSROOT}/usr/include/aarch64-linux-android"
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

init_vibe_build_env() {
  if [[ -n "$VIBE_ENV_FILE" ]]; then
    if [[ ! -f "$VIBE_ENV_FILE" ]]; then
      fail "Specified --env-file not found: ${VIBE_ENV_FILE}"
      return 0
    fi
    load_vibe_env_file "$VIBE_ENV_FILE"
  elif [[ "$NO_VIBE_ENV" -eq 0 && -f "$DEFAULT_VIBE_ENV_FILE" ]]; then
    load_vibe_env_file "$DEFAULT_VIBE_ENV_FILE"
  fi

  if [[ -z "${VR_APP_NAME:-}" ]]; then
    export VR_APP_NAME="VibeRemote"
  fi

  if [[ -n "$LOADED_VIBE_ENV_FILE" ]]; then
    ok "VibeRemote build env active (source: ${LOADED_VIBE_ENV_FILE}, values redacted)"
  else
    ok "VibeRemote build env: default (${VR_APP_NAME})"
  fi
}

read_expected_vcpkg_baseline() {
  local vcpkg_json="${REPO_ROOT}/res/vcpkg-android/vcpkg.json"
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
  echo "==> Running VibeRemote Android (${ANDROID_ABI}, API ${ANDROID_MIN_API}+) preflight checks (mode=${BUILD_MODE})"

  # 1. Host platform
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

  # 2. Java >= 17
  if command -v java >/dev/null 2>&1; then
    local java_ver_line java_major
    java_ver_line="$(java -version 2>&1 | head -n 1 || true)"
    java_major="$(printf '%s' "$java_ver_line" | sed -E 's/.*"([0-9]+).*/\1/' || true)"
    if [[ "$java_major" =~ ^[0-9]+$ ]] && (( java_major >= MIN_JAVA_MAJOR )); then
      ok "Java toolchain: ${java_ver_line} (JAVA_HOME=${JAVA_HOME:-<default>})"
    else
      fail "Java >= ${MIN_JAVA_MAJOR} required, found: ${java_ver_line}"
    fi
  else
    fail "Java >= ${MIN_JAVA_MAJOR} not found; install Homebrew openjdk@17"
  fi

  # 3. Rust >= 1.81, aarch64-linux-android target & cargo-ndk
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

    if command -v rustup >/dev/null 2>&1 && rustup target list --installed 2>/dev/null | grep -Fxq "${RUST_TARGET}"; then
      ok "Rust Android target installed: ${RUST_TARGET}"
    else
      fail "Rust target '${RUST_TARGET}' is not installed. Run: rustup target add ${RUST_TARGET}"
    fi
  else
    fail "Rust toolchain (rustc/cargo) not found"
  fi

  if command -v cargo-ndk >/dev/null 2>&1; then
    ok "cargo-ndk: $(cargo-ndk --version 2>/dev/null || echo present) ($(command -v cargo-ndk))"
  else
    fail "cargo-ndk not found. Run: cargo install --registry crates-io cargo-ndk --version 3.5.4 --locked"
  fi

  # 4. Required CLI tools (including perl for openssl-src & libvpx ads2gas.pl)
  local tool tool_path
  for tool in perl pkg-config cmake python3; do
    if tool_path="$(command -v "$tool" 2>/dev/null)"; then
      ok "Tool ${tool}: ${tool_path}"
    else
      fail "Required tool missing: ${tool}"
    fi
  done

  # 5. NASM 2.x (reject NASM 3.x)
  if command -v nasm >/dev/null 2>&1; then
    local nasm_path nasm_ver nasm_semver nasm_major
    nasm_path="$(command -v nasm)"
    if nasm_ver="$("$nasm_path" --version 2>&1)"; then
      nasm_semver="$(printf '%s\n' "$nasm_ver" | awk '/NASM version/ {print $3; exit}')"
      nasm_major="$(printf '%s\n' "$nasm_semver" | cut -d. -f1)"
      if [[ "$nasm_major" == "2" ]]; then
        ok "NASM: ${nasm_ver} (${nasm_path})"
      else
        fail "Expected NASM 2.x, found '${nasm_ver}' at ${nasm_path}"
      fi
    else
      fail "nasm failed to execute at ${nasm_path}"
    fi
  else
    fail "NASM 2.x not found; install native arm64 NASM 2.16.03 into \$HOME/.local/bin/nasm"
  fi

  # 6. LIBCLANG_PATH
  if [[ -n "${LIBCLANG_PATH:-}" && -f "${LIBCLANG_PATH}/libclang.dylib" ]]; then
    ok "LIBCLANG_PATH: ${LIBCLANG_PATH}"
  else
    fail "LIBCLANG_PATH not set or missing libclang.dylib (install Homebrew llvm@20)"
  fi

  # 7. Android SDK 36, Build-Tools 36.0.0 & NDK r28c (darwin-x86_64 prebuilt)
  if [[ -d "${ANDROID_HOME}/platforms/android-${EXPECTED_COMPILE_SDK}" ]]; then
    ok "Android SDK platform: android-${EXPECTED_COMPILE_SDK} (${ANDROID_HOME})"
  else
    fail "Android SDK platform android-${EXPECTED_COMPILE_SDK} missing. Run: sdkmanager --install 'platforms;android-${EXPECTED_COMPILE_SDK}'"
  fi

  if [[ -d "${ANDROID_HOME}/build-tools/${EXPECTED_BUILD_TOOLS}" ]]; then
    ok "Android Build-Tools: ${EXPECTED_BUILD_TOOLS}"
  else
    fail "Android Build-Tools ${EXPECTED_BUILD_TOOLS} missing. Run: sdkmanager --install 'build-tools;${EXPECTED_BUILD_TOOLS}'"
  fi

  if [[ -d "${ANDROID_NDK_HOME}" && -x "${NDK_LLVM_NM}" && -f "${NDK_LIBCPP_SHARED}" ]]; then
    ok "Android NDK r28c: ${ANDROID_NDK_HOME} (darwin-x86_64 llvm-nm & libc++_shared.so ready)"
  else
    fail "Android NDK ${EXPECTED_NDK_VERSION} missing or incomplete at ${ANDROID_NDK_HOME}. Run: sdkmanager --install 'ndk;${EXPECTED_NDK_VERSION}'"
  fi

  # 8. Flutter SDK
  if [[ "$CHECK_ONLY" -eq 1 || "$SKIP_FLUTTER" -eq 0 ]]; then
    if command -v flutter >/dev/null 2>&1; then
      local flutter_path flutter_ver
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
    else
      fail "Flutter SDK not found (expected ${EXPECTED_FLUTTER_VERSION} at \${FLUTTER_ROOT:-\$HOME/development/flutter}/bin)"
    fi
  fi

  # 9. Isolated vcpkg (installed-android symlink, zero FFmpeg, NEON symbols in libvpx.a, macOS/iOS intact)
  local expected_vcpkg_commit
  expected_vcpkg_commit="$(read_expected_vcpkg_baseline)"
  if [[ -x "${VCPKG_ROOT}/vcpkg" ]]; then
    local actual_vcpkg_commit
    actual_vcpkg_commit="$(git -C "${VCPKG_ROOT}" rev-parse HEAD 2>/dev/null || echo "unknown")"
    if [[ "$actual_vcpkg_commit" == "$expected_vcpkg_commit" ]]; then
      ok "vcpkg commit: ${actual_vcpkg_commit} (${VCPKG_ROOT})"
    else
      fail "vcpkg HEAD (${actual_vcpkg_commit}) does not match res/vcpkg-android/vcpkg.json baseline (${expected_vcpkg_commit})"
    fi
  else
    fail "vcpkg not found or not bootstrapped at ${VCPKG_ROOT}"
  fi

  local android_vcpkg_link="${VCPKG_ROOT}/installed/arm64-android"
  local android_vcpkg_real="${VCPKG_ROOT}/installed-android/arm64-android"
  local android_vcpkg_lib="${android_vcpkg_link}/lib"

  if [[ -L "${android_vcpkg_link}" && -d "${android_vcpkg_real}" ]]; then
    local link_target
    link_target="$(readlink "${android_vcpkg_link}")"
    if [[ "${link_target}" == "${android_vcpkg_real}" ]]; then
      ok "vcpkg isolation: ${android_vcpkg_link} -> ${link_target}"
    else
      fail "vcpkg isolation mismatch: ${android_vcpkg_link} points to '${link_target}', expected '${android_vcpkg_real}'"
    fi
  else
    fail "Isolated vcpkg arm64-android symlink missing at ${android_vcpkg_link}. Install via: ANDROID_NDK_HOME='${ANDROID_NDK_HOME}' '${VCPKG_ROOT}/vcpkg' install --x-manifest-root='${REPO_ROOT}/res/vcpkg-android' --triplet arm64-android --x-install-root='${VCPKG_ROOT}/installed-android' && ln -sfn '${android_vcpkg_real}' '${android_vcpkg_link}'"
  fi

  local missing_libs=()
  local req_lib
  for req_lib in libvpx.a libaom.a libyuv.a libopus.a; do
    if [[ ! -f "${android_vcpkg_lib}/${req_lib}" ]]; then
      missing_libs+=("${req_lib}")
    fi
  done
  if [[ "${#missing_libs[@]}" -eq 0 ]]; then
    ok "vcpkg arm64-android static libs present: libvpx.a, libaom.a, libyuv.a, libopus.a"
  else
    fail "vcpkg arm64-android static libs missing (${missing_libs[*]}) at ${android_vcpkg_lib}"
  fi

  # Zero FFmpeg invariant on Android
  local ffmpeg_leaks=()
  local ff_lib
  for ff_lib in libavcodec.a libavformat.a libavutil.a libswscale.a; do
    if [[ -f "${android_vcpkg_lib}/${ff_lib}" ]]; then
      ffmpeg_leaks+=("${ff_lib}")
    fi
  done
  if [[ "${#ffmpeg_leaks[@]}" -eq 0 ]]; then
    ok "Zero-FFmpeg invariant verified under ${android_vcpkg_lib}"
  else
    fail "Unexpected FFmpeg archives found in arm64-android vcpkg root (${ffmpeg_leaks[*]}). Rebuild with res/vcpkg-android/vcpkg.json"
  fi

  # ARMv8 NEON symbol check via NDK llvm-nm
  if [[ -f "${android_vcpkg_lib}/libvpx.a" && -x "${NDK_LLVM_NM}" ]]; then
    local neon_count
    neon_count="$("${NDK_LLVM_NM}" "${android_vcpkg_lib}/libvpx.a" 2>/dev/null | grep -Ec ' T vpx_.*_neon' || true)"
    if [[ "${neon_count}" =~ ^[0-9]+$ ]] && (( neon_count > 0 )); then
      ok "libvpx.a ARMv8 NEON verified via llvm-nm (${neon_count} vpx_*_neon symbols)"
    else
      fail "libvpx.a contains ZERO vpx_*_neon symbols! Ensure res/vcpkg/libvpx/portfile.cmake builds arm64-android-gcc with NEON enabled"
    fi
  fi

  # Verify macOS & iOS vcpkg roots were NOT clobbered
  if [[ -f "${VCPKG_ROOT}/installed/arm64-osx/lib/libavcodec.a" ]]; then
    ok "macOS vcpkg intact: ${VCPKG_ROOT}/installed/arm64-osx"
  else
    warn "macOS vcpkg arm64-osx libavcodec.a not found under ${VCPKG_ROOT}/installed/arm64-osx/lib"
  fi
  if [[ -f "${VCPKG_ROOT}/installed/arm64-ios/lib/libavcodec.a" ]]; then
    ok "iOS vcpkg intact: ${VCPKG_ROOT}/installed/arm64-ios"
  else
    warn "iOS vcpkg arm64-ios libavcodec.a not found under ${VCPKG_ROOT}/installed/arm64-ios/lib"
  fi

  # 10. Submodule & FRB baseline files
  if [[ -f "${REPO_ROOT}/libs/hbb_common/Cargo.toml" ]]; then
    ok "Submodule libs/hbb_common initialized"
  else
    fail "Submodule libs/hbb_common not initialized"
  fi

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
  fi

  # 11. Android skeleton hygiene & anti-leakage checks
  local tracked_secrets
  tracked_secrets="$(git -C "${REPO_ROOT}" ls-files | grep -E '(^|/)key\.properties$|\.jks$|\.keystore$' || true)"
  if [[ -z "${tracked_secrets}" ]]; then
    ok "Anti-leakage check: zero tracked key.properties / .jks / .keystore files in Git"
  else
    fail "Anti-leakage violation: secret signing files tracked in Git: ${tracked_secrets}"
  fi

  if [[ -f "${REPO_ROOT}/flutter/android/key.properties" ]]; then
    local kp_mode
    kp_mode="$(stat -f '%Lp' "${REPO_ROOT}/flutter/android/key.properties" 2>/dev/null || stat -c '%a' "${REPO_ROOT}/flutter/android/key.properties" 2>/dev/null || echo unknown)"
    if [[ "$kp_mode" != "600" && "$kp_mode" != "400" ]]; then
      warn "flutter/android/key.properties has mode ${kp_mode}; recommend: chmod 600 flutter/android/key.properties"
    else
      ok "Local key.properties present with secure mode ${kp_mode}"
    fi
  else
    ok "No local key.properties (using default applicationId=dev.viberemote.android.local + debug signing fallback)"
  fi

  local manifest="${REPO_ROOT}/flutter/android/app/src/main/AndroidManifest.xml"
  local app_gradle="${REPO_ROOT}/flutter/android/app/build.gradle"
  local net_sec="${REPO_ROOT}/flutter/android/app/src/main/res/xml/network_security_config.xml"
  local file_paths="${REPO_ROOT}/flutter/android/app/src/main/res/xml/file_paths.xml"

  for cfg in "${manifest}" "${app_gradle}" "${net_sec}" "${file_paths}" "${REPO_ROOT}/flutter/android/key.properties.example"; do
    if [[ ! -f "$cfg" ]]; then
      fail "Missing required Android config file: ${cfg}"
    fi
  done

  if grep -Eq 'FOREGROUND_SERVICE_MICROPHONE|BootReceiver|package="com\.carriez' "${manifest}"; then
    fail "AndroidManifest.xml contains forbidden microphone FGS, BootReceiver, or legacy package= attribute"
  else
    ok "AndroidManifest.xml hygiene verified (no microphone FGS, no BootReceiver, no package=)"
  fi

  if grep -Eq 'com\.google\.protobuf|XXPermissions|androidsvg|jcenter' "${app_gradle}" "${REPO_ROOT}/flutter/android/build.gradle"; then
    fail "Android Gradle files still reference forbidden protobuf / XXPermissions / androidsvg / jcenter"
  else
    ok "Android Gradle hygiene verified (zero protobuf / XXPermissions / androidsvg / jcenter)"
  fi

  # 12. Optional VibeRemote build env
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

JNILIBS_DIR="${REPO_ROOT}/flutter/android/app/src/main/jniLibs"
ABI_DIR="${JNILIBS_DIR}/${ANDROID_ABI}"

# ---------------------------------------------------------------------------
# Step 1: Rust Android shared library build + libc++_shared.so copy
# ---------------------------------------------------------------------------
if [[ "$SKIP_CARGO" -eq 0 ]]; then
  echo "==> Building Rust Android shared library (${RUST_TARGET}, API ${ANDROID_MIN_API}, ${BUILD_MODE})..."
  mkdir -p "${ABI_DIR}"
  # Ensure autotools-based C crates (e.g. libsodium-sys) use NDK ELF binutils
  # instead of macOS Mach-O /usr/bin/ranlib (which produces an empty 96-byte archive).
  export AR="${NDK_PREBUILT_DIR}/bin/llvm-ar"
  export RANLIB="${NDK_PREBUILT_DIR}/bin/llvm-ranlib"
  export STRIP="${NDK_PREBUILT_DIR}/bin/llvm-strip"
  export NM="${NDK_PREBUILT_DIR}/bin/llvm-nm"
  if [[ "$BUILD_MODE" == "release" ]]; then
    cargo ndk -t "${ANDROID_ABI}" -p "${ANDROID_MIN_API}" -o "${JNILIBS_DIR}" \
      build --offline --locked --features flutter --release --lib
  else
    cargo ndk -t "${ANDROID_ABI}" -p "${ANDROID_MIN_API}" -o "${JNILIBS_DIR}" \
      build --offline --locked --features flutter --lib
  fi

  if [[ ! -s "${ABI_DIR}/libviberemote_core.so" ]]; then
    echo "ERROR: Expected libviberemote_core.so missing at ${ABI_DIR}/libviberemote_core.so" >&2
    exit 1
  fi

  undef_native="$("${NDK_LLVM_NM}" -D -u "${ABI_DIR}/libviberemote_core.so" 2>/dev/null | grep -E ' U (sodium_|crypto_box_|crypto_secretbox_|crypto_sign_|crypto_generichash_|vpx_|aom_|opus_)' || true)"
  if [[ -n "${undef_native}" ]]; then
    echo "ERROR: libviberemote_core.so has unresolved static codec/crypto symbols:" >&2
    printf '%s\n' "${undef_native}" >&2
    exit 1
  fi

  cp -f "${NDK_LIBCPP_SHARED}" "${ABI_DIR}/libc++_shared.so"
  ok "Built ${ABI_DIR}/libviberemote_core.so (all static crypto/codec symbols resolved) and copied libc++_shared.so"
else
  echo "==> Skipping cargo ndk build (--skip-cargo)"
fi

# ---------------------------------------------------------------------------
# Step 2: Flutter Android arm64-v8a APK build
# ---------------------------------------------------------------------------
if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
  echo "==> Building Flutter Android APK (${ANDROID_ABI}, ${BUILD_MODE})..."
  (
    cd "${REPO_ROOT}/flutter"
    flutter pub get --enforce-lockfile
    flutter build apk --no-pub --target-platform android-arm64 "--${BUILD_MODE}"
  )
  APK_PATH="${REPO_ROOT}/flutter/build/app/outputs/flutter-apk/app-${BUILD_MODE}.apk"
  if [[ ! -s "${APK_PATH}" ]]; then
    echo "ERROR: Expected APK missing at ${APK_PATH}" >&2
    exit 1
  fi
  ok "Built Android APK: ${APK_PATH}"
else
  echo "==> Skipping Flutter APK build (--skip-flutter)"
fi

# ---------------------------------------------------------------------------
# Step 3: Optional checks & tests (--test)
# ---------------------------------------------------------------------------
if [[ "$RUN_TESTS" -eq 1 ]]; then
  if [[ "$SKIP_CARGO" -eq 0 ]]; then
    echo "==> Running Rust Android cross-target check (${RUST_TARGET})..."
    cargo ndk -t "${ANDROID_ABI}" -p "${ANDROID_MIN_API}" \
      check --offline --features flutter --lib
  fi

  if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
    echo "==> Running Flutter analyze and unit tests..."
    (
      cd "${REPO_ROOT}/flutter"
      flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings lib
      flutter test --no-pub --timeout 60s
    )
  fi
fi
