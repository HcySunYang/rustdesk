#!/usr/bin/env bash
# VibeRemote macOS Apple Silicon local development build & preflight script.
# Mirrors build.py's macOS arm64 flow without touching upstream codegen.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

EXPECTED_FLUTTER_VERSION="3.44.9"
DEFAULT_VCPKG_BASELINE="9e593bb18ea69cc5095e012465dcd675a822ed0d"
MIN_RUST_MAJOR=1
MIN_RUST_MINOR=81

# CLI flags
CHECK_ONLY=0
BUILD_MODE="release"
SKIP_CARGO=0
SKIP_FLUTTER=0
RUN_TESTS=0
RUN_APP=0
VIBE_ENV_FILE=""
NO_VIBE_ENV=0
DEFAULT_VIBE_ENV_FILE="${REPO_ROOT}/deploy/vibe-build.local.env"
LOADED_VIBE_ENV_FILE=""

usage() {
  cat <<'EOF'
Usage: scripts/build-macos-dev.sh [options]

Build, test, or verify the VibeRemote macOS Apple Silicon (arm64) dev chain.

Options:
  --check            Run environment & repository preflight checks only, then exit
  --release          Build in Release mode (default)
  --debug            Build in Debug mode
  --skip-cargo       Skip `cargo build` (and Rust tests when combined with --test)
  --skip-flutter     Skip `flutter build macos` and app bundling (and Flutter tests with --test)
  --test             Run Rust unit tests (--lib + clipboard) and Flutter analyze/test
  --run              Launch the built macOS .app bundle after building
  --env-file <path>  Safely load allowlisted VR_* build env vars from file
  --no-vibe-env      Disable auto-loading deploy/vibe-build.local.env
  -h, --help         Show this help message

Environment overrides (preserved if already set):
  VCPKG_ROOT                Path to pinned vcpkg checkout (default: $HOME/vcpkg)
  FLUTTER_ROOT              Path to Flutter SDK root (default: $HOME/development/flutter)
  LIBCLANG_PATH             Directory containing libclang.dylib (auto-detected from Homebrew llvm)
  MACOSX_DEPLOYMENT_TARGET  macOS deployment target (default: 12.3)
  VR_*                      Compile-time VibeRemote defaults (auto-loaded from
                            deploy/vibe-build.local.env when present; shell overrides win)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY=1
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
    --run)
      RUN_APP=1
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

# Respect explicit FLUTTER_ROOT / CARGO_HOME if provided; otherwise discover standard locations.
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

# Ensure $HOME/.local/bin (e.g. native arm64 NASM 2.16.03) is discoverable and
# takes precedence over Homebrew NASM 3.x when $HOME/.local/bin/nasm exists.
if [[ -x "${LOCAL_BIN}/nasm" ]]; then
  force_prepend_path "${LOCAL_BIN}"
else
  prepend_path_if_missing "${LOCAL_BIN}"
fi
export PATH

export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg}"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-12.3}"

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

# .cargo/config.toml enables git-fetch-with-cli, which fails if git enforces
# safe.bareRepository=explicit on Cargo's internal ~/.cargo/git/db/* bare repos.
if [[ -z "${CARGO_NET_GIT_FETCH_WITH_CLI:-}" ]] && \
   [[ "$(git config --get safe.bareRepository 2>/dev/null || true)" == "explicit" ]]; then
  export CARGO_NET_GIT_FETCH_WITH_CLI=false
fi

# ---------------------------------------------------------------------------
# Preflight checks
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
    VR_ID_WHITELIST|VR_APPROVE_MODE|VR_VERIFICATION_METHOD|VR_ENABLE_TRUSTED_DEVICES)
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

    # Preserve explicit caller environment overrides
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
    VR_ID_WHITELIST VR_APPROVE_MODE VR_VERIFICATION_METHOD VR_ENABLE_TRUSTED_DEVICES; do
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

  local portal_state="unset"
  if [[ -n "${VR_PORTAL_URL:-}" ]]; then
    portal_state="configured"
  fi

  ok "VibeRemote build env active (source: ${src})"
  printf '       app=%s | server=%s | relay=%s | api=%s | portal_url=%s\n' \
    "${VR_APP_NAME:-<default: ${RESOLVED_PRODUCT_NAME}>}" \
    "${VR_RENDEZVOUS_SERVER:-<unset>}" \
    "${VR_RELAY_SERVER:-<unset>}" \
    "${VR_API_SERVER:-<unset>}" \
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

resolve_xcode_product_name() {
  local result="VibeRemote"
  local cfg raw_line line key val
  for cfg in \
    "${REPO_ROOT}/flutter/macos/Runner/Configs/AppInfo.xcconfig" \
    "${REPO_ROOT}/flutter/macos/Runner/Configs/LocalSigning.xcconfig"; do
    [[ -f "$cfg" ]] || continue
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
      raw_line="${raw_line%$'\r'}"
      line="${raw_line%%//*}"
      line="$(trim_whitespace "$line")"
      [[ -z "$line" || "$line" != *=* ]] && continue
      key="$(trim_whitespace "${line%%=*}")"
      if [[ "$key" == "PRODUCT_NAME" ]]; then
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

resolve_app_bundle_path() {
  local products_dir="${REPO_ROOT}/flutter/build/macos/Build/Products/${PRODUCTS_SUBDIR}"
  local app_filename_file="${REPO_ROOT}/flutter/macos/Flutter/ephemeral/.app_filename"
  local app_filename=""
  if [[ -f "$app_filename_file" ]]; then
    app_filename="$(trim_whitespace "$(head -n 1 "$app_filename_file" 2>/dev/null || true)")"
    if [[ -n "$app_filename" && "$app_filename" != */* && "$app_filename" == *.app ]]; then
      printf '%s/%s' "$products_dir" "$app_filename"
      return 0
    fi
  fi
  printf '%s/%s.app' "$products_dir" "$RESOLVED_PRODUCT_NAME"
}

RESOLVED_PRODUCT_NAME="VibeRemote"

init_vibe_build_env() {
  RESOLVED_PRODUCT_NAME="$(resolve_xcode_product_name)"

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
    if [[ "${VR_APP_NAME}" != "${RESOLVED_PRODUCT_NAME}" ]]; then
      warn "VR_APP_NAME ('${VR_APP_NAME}') differs from Xcode PRODUCT_NAME ('${RESOLVED_PRODUCT_NAME}'); bundled macOS service IPC auth requires them to match"
    fi
  elif [[ "$NO_VIBE_ENV" -eq 0 || "$SKIP_FLUTTER" -eq 0 ]]; then
    export VR_APP_NAME="${RESOLVED_PRODUCT_NAME}"
    auto_synced_app_name=1
  fi

  if [[ "$had_explicit_env" -eq 1 ]]; then
    print_vibe_env_summary
  elif [[ "$auto_synced_app_name" -eq 1 ]]; then
    ok "Aligned Rust VR_APP_NAME with Xcode PRODUCT_NAME: ${VR_APP_NAME}"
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
  echo "==> Running VibeRemote macOS Apple Silicon preflight checks"

  # 1. Platform: Darwin + arm64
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

  # 2. Rust >= 1.81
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
  else
    fail "Rust toolchain (rustc/cargo) not found; install Rust 1.81.0 via rustup"
  fi

  # 3. NASM 2.x (reject NASM 3.x or non-runnable x86_64 binary)
  if command -v nasm >/dev/null 2>&1; then
    local nasm_path nasm_ver nasm_semver nasm_major
    nasm_path="$(command -v nasm)"
    if nasm_ver="$("$nasm_path" --version 2>&1)"; then
      nasm_semver="$(printf '%s\n' "$nasm_ver" | awk '/NASM version/ {print $3; exit}')"
      nasm_major="$(printf '%s\n' "$nasm_semver" | cut -d. -f1)"
      if [[ "$nasm_major" == "2" ]]; then
        ok "NASM: ${nasm_ver} (${nasm_path})"
      elif [[ "$nasm_major" == "3" ]]; then
        fail "NASM 3.x detected (${nasm_ver} at ${nasm_path}). NASM 3.x is incompatible with aom/libvpx; install NASM 2.16.03 into \$HOME/.local/bin/nasm instead of 'brew install nasm'."
      else
        fail "Expected NASM 2.x, found '${nasm_ver}' at ${nasm_path}"
      fi
    else
      fail "nasm at ${nasm_path} failed to execute (${nasm_ver}). On Apple Silicon without Rosetta 2, build native arm64 NASM 2.16.03 from official source tarball."
    fi
  else
    fail "NASM 2.x not found; install native arm64 NASM 2.16.03 into \$HOME/.local/bin/nasm (do NOT use 'brew install nasm' 3.x)"
  fi

  # 4. pkg-config, pod, cmake, python3
  local tool tool_path
  for tool in pkg-config pod cmake python3; do
    if tool_path="$(command -v "$tool" 2>/dev/null)"; then
      ok "Tool ${tool}: ${tool_path}"
    else
      fail "Required tool missing: ${tool}"
    fi
  done

  # 5. LIBCLANG_PATH (for bindgen / hwcodec)
  if [[ -n "${LIBCLANG_PATH:-}" && -f "${LIBCLANG_PATH}/libclang.dylib" ]]; then
    ok "LIBCLANG_PATH: ${LIBCLANG_PATH}"
  else
    fail "LIBCLANG_PATH not set or missing libclang.dylib (install Homebrew llvm@20 or export LIBCLANG_PATH)"
  fi

  # 6. Flutter SDK (required in --check or when Flutter build/tests are enabled)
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
        warn "Flutter SwiftPM is '${swiftpm_state}'. Flutter 3.44 enables SwiftPM by default; run: flutter config --no-enable-swift-package-manager"
      fi
    else
      fail "Flutter SDK not found (expected ${EXPECTED_FLUTTER_VERSION} at \${FLUTTER_ROOT:-\$HOME/development/flutter}/bin)"
    fi
  fi

  # 7. vcpkg checkout, pinned commit, and arm64-osx installed root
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

  if [[ -d "${VCPKG_ROOT}/installed/arm64-osx/lib" ]] && \
     [[ -n "$(ls -A "${VCPKG_ROOT}/installed/arm64-osx/lib" 2>/dev/null)" ]]; then
    ok "vcpkg installed triplet: ${VCPKG_ROOT}/installed/arm64-osx"
  else
    fail "vcpkg arm64-osx libraries missing at ${VCPKG_ROOT}/installed/arm64-osx. Run: \"${VCPKG_ROOT}/vcpkg\" install --triplet arm64-osx --x-install-root=\"${VCPKG_ROOT}/installed\""
  fi

  # 8. libs/hbb_common submodule
  if [[ -f "${REPO_ROOT}/libs/hbb_common/Cargo.toml" ]]; then
    ok "Submodule libs/hbb_common initialized"
  else
    fail "Submodule libs/hbb_common not initialized. Run: git submodule update --init --recursive libs/hbb_common"
  fi

  # 9. Six gitignored Flutter-Rust-Bridge files (NEVER auto-run codegen)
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

  # 10. Optional VibeRemote compile-time build env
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

# ---------------------------------------------------------------------------
# Feature resolution (single source of truth: build.py)
# ---------------------------------------------------------------------------
cd "${REPO_ROOT}"
FEATURES="$(./build.py --flutter --hwcodec --unix-file-copy-paste --screencapturekit --print-features)"
if [[ -z "$FEATURES" ]]; then
  echo "ERROR: build.py --print-features returned an empty feature list" >&2
  exit 1
fi
echo "==> Mode: ${BUILD_MODE} | Deployment target: macOS ${MACOSX_DEPLOYMENT_TARGET} | Features: ${FEATURES}"

CARGO_PROFILE_FLAG=""
PRODUCTS_SUBDIR="Debug"
if [[ "$BUILD_MODE" == "release" ]]; then
  CARGO_PROFILE_FLAG="--release"
  PRODUCTS_SUBDIR="Release"
fi

TARGET_DIR="${REPO_ROOT}/target/${BUILD_MODE}"
RELEASE_DIR="${REPO_ROOT}/target/release"
RESTORE_STAGE_DIR=""
RELEASE_DIR_CREATED=0

cleanup_debug_stage() {
  if [[ -n "$RESTORE_STAGE_DIR" && -d "$RESTORE_STAGE_DIR" ]]; then
    local f
    for f in libviberemote_core.dylib; do
      if [[ -f "${RESTORE_STAGE_DIR}/${f}" ]]; then
        mv -f "${RESTORE_STAGE_DIR}/${f}" "${RELEASE_DIR}/${f}"
      else
        rm -f "${RELEASE_DIR}/${f}"
      fi
    done
    rm -rf "$RESTORE_STAGE_DIR"
    RESTORE_STAGE_DIR=""
    if [[ "$RELEASE_DIR_CREATED" -eq 1 ]]; then
      rmdir "${RELEASE_DIR}" 2>/dev/null || true
      RELEASE_DIR_CREATED=0
    fi
  fi
}

trap cleanup_debug_stage EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---------------------------------------------------------------------------
# Step 1: Rust core build
# ---------------------------------------------------------------------------
if [[ "$SKIP_CARGO" -eq 0 ]]; then
  echo "==> Building Rust core (${BUILD_MODE})..."
  if [[ -n "$CARGO_PROFILE_FLAG" ]]; then
    cargo build --locked --features "${FEATURES}" "${CARGO_PROFILE_FLAG}"
  else
    cargo build --locked --features "${FEATURES}"
  fi
else
  echo "==> Skipping cargo build (--skip-cargo)"
  if [[ ! -f "${TARGET_DIR}/libviberemote_core.dylib" ]]; then
    echo "ERROR: ${TARGET_DIR}/libviberemote_core.dylib not found; re-run without --skip-cargo." >&2
    exit 1
  fi
fi

# ---------------------------------------------------------------------------
# Step 2: Flutter macOS build & service bundling
# ---------------------------------------------------------------------------
APP_BUNDLE="${REPO_ROOT}/flutter/build/macos/Build/Products/${PRODUCTS_SUBDIR}/${RESOLVED_PRODUCT_NAME}.app"
ENTITLEMENTS_FILE="${REPO_ROOT}/flutter/macos/Runner/Release.entitlements"
if [[ "$BUILD_MODE" == "debug" ]]; then
  ENTITLEMENTS_FILE="${REPO_ROOT}/flutter/macos/Runner/DebugProfile.entitlements"
fi

if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
  if [[ ! -f "${ENTITLEMENTS_FILE}" ]]; then
    echo "ERROR: Entitlements file not found: ${ENTITLEMENTS_FILE}" >&2
    exit 1
  fi

  if [[ "$BUILD_MODE" == "debug" ]]; then
    # Runner.xcodeproj hardcodes ../../target/release/libviberemote_core.dylib in PBXFileReference
    # for both Frameworks and Embed Libraries across all configurations (Debug/Profile/Release).
    # Temporarily stage target/debug/libviberemote_core.dylib only for the Xcode build and always
    # restore any pre-existing target/release dylib (preserving mtime) afterward so Cargo/build.py
    # release caches are never poisoned.
    mkdir -p "${REPO_ROOT}/target"
    RESTORE_STAGE_DIR="$(mktemp -d "${REPO_ROOT}/target/.debug-stage-backup.XXXXXX")"
    if [[ ! -d "${RELEASE_DIR}" ]]; then
      mkdir -p "${RELEASE_DIR}"
      RELEASE_DIR_CREATED=1
    fi
    for f in libviberemote_core.dylib; do
      if [[ -f "${RELEASE_DIR}/${f}" ]]; then
        mv -f "${RELEASE_DIR}/${f}" "${RESTORE_STAGE_DIR}/${f}"
      fi
    done
    cp -f "${TARGET_DIR}/libviberemote_core.dylib" "${RELEASE_DIR}/libviberemote_core.dylib"
    echo "==> Temporarily staged debug dylib for Xcode Embed Libraries (will restore target/release afterward)"
  fi

  echo "==> Building Flutter macOS app (${BUILD_MODE}, arm64, product=${RESOLVED_PRODUCT_NAME})..."
  (
    cd "${REPO_ROOT}/flutter"
    flutter pub get --enforce-lockfile
    # Local unsigned/ad-hoc dev builds disable Hardened Runtime Library Validation and pin
    # ad-hoc manual signing via xcodebuild overrides (keeping project.pbxproj's Hardened Runtime
    # and LocalSigning.xcconfig's PRODUCT_NAME/PRODUCT_BUNDLE_IDENTIFIER intact for Step 07
    # Developer ID signing) so dyld accepts ad-hoc signed frameworks on Apple Silicon even when
    # LocalSigning.xcconfig points to a Developer ID Application identity.
    FLUTTER_XCODE_ARCHS=arm64 \
    FLUTTER_XCODE_ONLY_ACTIVE_ARCH=YES \
    FLUTTER_XCODE_ENABLE_HARDENED_RUNTIME=NO \
    FLUTTER_XCODE_CODE_SIGN_STYLE=Manual \
    FLUTTER_XCODE_CODE_SIGN_IDENTITY=- \
    FLUTTER_XCODE_DEVELOPMENT_TEAM='' \
      flutter build macos --no-pub "--${BUILD_MODE}"
  )

  # Restore target/release immediately after Xcode copies the dylib into the app bundle.
  cleanup_debug_stage

  APP_BUNDLE="$(resolve_app_bundle_path)"
  if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "ERROR: Built app bundle not found at ${APP_BUNDLE}" >&2
    exit 1
  fi

  if [[ ! -f "${TARGET_DIR}/service" ]]; then
    echo "ERROR: ${TARGET_DIR}/service not found; cannot bundle service into ${APP_BUNDLE}" >&2
    exit 1
  fi
  cp -f "${TARGET_DIR}/service" "${APP_BUNDLE}/Contents/MacOS/service"
  chmod +x "${APP_BUNDLE}/Contents/MacOS/service"
  if [[ -x "${REPO_ROOT}/scripts/build-desk-sync-shortcuts.sh" ]]; then
    echo "==> Bundling pre-signed Desk Sync Focus shortcuts into Contents/Resources/shortcuts..."
    "${REPO_ROOT}/scripts/build-desk-sync-shortcuts.sh" \
      --output-dir "${APP_BUNDLE}/Contents/Resources/shortcuts"
  fi
  # Re-seal ad-hoc signature after bundling service & shortcuts into the app bundle (inside-out,
  # never --deep) while explicitly preserving the configuration's entitlements plist.
  codesign --force --sign - "${APP_BUNDLE}/Contents/MacOS/service"
  codesign --force --sign - --entitlements "${ENTITLEMENTS_FILE}" "${APP_BUNDLE}"
  echo "==> Built app bundle: ${APP_BUNDLE}"
else
  echo "==> Skipping Flutter macOS build (--skip-flutter)"
  APP_BUNDLE="$(resolve_app_bundle_path)"
fi

# ---------------------------------------------------------------------------
# Step 3: Optional tests (--test)
# ---------------------------------------------------------------------------
if [[ "$RUN_TESTS" -eq 1 ]]; then
  if [[ "$SKIP_CARGO" -eq 0 ]]; then
    echo "==> Running Rust unit tests (${BUILD_MODE})..."
    if [[ -n "$CARGO_PROFILE_FLAG" ]]; then
      cargo test --locked "${CARGO_PROFILE_FLAG}" --lib --features "${FEATURES}"
      cargo test --locked "${CARGO_PROFILE_FLAG}" -p clipboard --features unix-file-copy-paste
    else
      cargo test --locked --lib --features "${FEATURES}"
      cargo test --locked -p clipboard --features unix-file-copy-paste
    fi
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

# ---------------------------------------------------------------------------
# Step 4: Optional launch (--run)
# ---------------------------------------------------------------------------
if [[ "$RUN_APP" -eq 1 ]]; then
  if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "ERROR: App bundle not found at ${APP_BUNDLE}" >&2
    exit 1
  fi
  echo "==> Launching ${APP_BUNDLE}..."
  open "${APP_BUNDLE}"
fi
