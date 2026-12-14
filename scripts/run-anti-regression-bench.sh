#!/usr/bin/env bash
# VibeRemote Anti-Regression Benchmark Runner (Phase 1K · E0a · B4).
# Runs L1 (transport weak-network simulation) and/or L2 (IDE VideoToolbox codec
# quality & speed) Release benchmarks, assembles a strictly sanitized schema v1
# bundle, audits zero leaked sensitive data, and optionally compares against a
# locked baseline via scripts/check-anti-regression.py.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CHECKER_PY="${SCRIPT_DIR}/check-anti-regression.py"

ANCHOR_COMMIT_SHORT="025302011"
L1_TEST_TARGET="vibe_p2p::bench_l1_transport::bench_l1_transport_all_profiles"
L2_TEST_TARGET="platform::macos::bench_l2_codec::bench_l2_codec_all_profiles"

# CLI flags
RUN_L1=0
RUN_L2=0
EXPLICIT_ALL=0
TRIALS=3
OUT_PATH=""
COMPARE_BASELINE=""
WRITE_BASELINE=""
FORCE_OVERWRITE_BASELINE=0
L3_FILE=""
STRICT_MODE=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: scripts/run-anti-regression-bench.sh [options]

Run VibeRemote L1/L2 anti-regression Release benchmarks, assemble a sanitized
unified JSON bundle, and optionally verify against a locked baseline.

Options:
  --l1                        Run L1 transport weak-network simulation benchmark
  --l2                        Run L2 IDE VideoToolbox codec quality/speed benchmark
  --all                       Run both L1 and L2 (default when neither --l1/--l2 set)
  --trials <N>                Number of trials per profile/scenario (default: 3, range: 1..15)
  --out <path>                Write combined sanitized JSON bundle to <path>
  --compare <baseline.json>   Compare run against <baseline.json> via check-anti-regression.py
  --write-baseline <out.json> Write locked baseline JSON (refuses overwrite unless forced)
  --force-overwrite-baseline  Explicitly allow overwriting an existing --write-baseline file
  --l3-file <l3.json>         Include a sanitized L3 real-device JSON file in the bundle
  --strict                    Forward --strict to check-anti-regression.py when --compare is set
  --dry-run                   Print resolved environment and commands without running cargo
  -h, --help                  Show this help message

Exit codes:
  0  Run succeeded (and all gates PASS if --compare was supplied)
  1  Error or anti-regression hard gate FAILURE
  2  CLI usage error, OR HEVC_REALTIME_TIER_SHIFT inconclusive verdict from --compare
EOF
}

require_value() {
  local opt="$1"
  local val="${2:-}"
  if [[ -z "$val" ]]; then
    echo "ERROR: ${opt} requires a non-empty argument" >&2
    usage >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --l1)
      RUN_L1=1
      shift
      ;;
    --l2)
      RUN_L2=1
      shift
      ;;
    --all)
      EXPLICIT_ALL=1
      shift
      ;;
    --trials)
      require_value "$1" "${2:-}"
      TRIALS="$2"
      shift 2
      ;;
    --trials=*)
      TRIALS="${1#*=}"
      require_value "--trials" "${TRIALS}"
      shift
      ;;
    --out)
      require_value "$1" "${2:-}"
      OUT_PATH="$2"
      shift 2
      ;;
    --out=*)
      OUT_PATH="${1#*=}"
      require_value "--out" "${OUT_PATH}"
      shift
      ;;
    --compare)
      require_value "$1" "${2:-}"
      COMPARE_BASELINE="$2"
      shift 2
      ;;
    --compare=*)
      COMPARE_BASELINE="${1#*=}"
      require_value "--compare" "${COMPARE_BASELINE}"
      shift
      ;;
    --write-baseline)
      require_value "$1" "${2:-}"
      WRITE_BASELINE="$2"
      shift 2
      ;;
    --write-baseline=*)
      WRITE_BASELINE="${1#*=}"
      require_value "--write-baseline" "${WRITE_BASELINE}"
      shift
      ;;
    --force-overwrite-baseline)
      FORCE_OVERWRITE_BASELINE=1
      shift
      ;;
    --l3-file)
      require_value "$1" "${2:-}"
      L3_FILE="$2"
      shift 2
      ;;
    --l3-file=*)
      L3_FILE="${1#*=}"
      require_value "--l3-file" "${L3_FILE}"
      shift
      ;;
    --strict)
      STRICT_MODE=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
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

if [[ "${EXPLICIT_ALL}" -eq 1 ]] || [[ "${RUN_L1}" -eq 0 && "${RUN_L2}" -eq 0 ]]; then
  RUN_L1=1
  RUN_L2=1
fi

if [[ ! "${TRIALS}" =~ ^[0-9]+$ ]] || [[ "${TRIALS}" -lt 1 ]] || [[ "${TRIALS}" -gt 15 ]]; then
  echo "ERROR: --trials must be an integer in 1..15 (got '${TRIALS}')" >&2
  exit 2
fi

if [[ -n "${WRITE_BASELINE}" && -e "${WRITE_BASELINE}" && "${FORCE_OVERWRITE_BASELINE}" -ne 1 ]]; then
  echo "ERROR: Baseline file already exists: ${WRITE_BASELINE}" >&2
  echo "       Refusing to overwrite locked baseline without --force-overwrite-baseline." >&2
  exit 1
fi

if [[ -n "${COMPARE_BASELINE}" && ! -f "${COMPARE_BASELINE}" ]]; then
  echo "ERROR: --compare baseline file not found: ${COMPARE_BASELINE}" >&2
  exit 1
fi

if [[ -n "${L3_FILE}" && ! -f "${L3_FILE}" ]]; then
  echo "ERROR: --l3-file not found: ${L3_FILE}" >&2
  exit 1
fi

if [[ ! -f "${CHECKER_PY}" ]]; then
  echo "ERROR: Gate comparator not found: ${CHECKER_PY}" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Tool path & macOS build env discovery (aligned with scripts/build-macos-dev.sh)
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

if [[ -z "${CARGO_NET_GIT_FETCH_WITH_CLI:-}" ]] && \
   [[ "$(git -C "${REPO_ROOT}" config --get safe.bareRepository 2>/dev/null || true)" == "explicit" ]]; then
  export CARGO_NET_GIT_FETCH_WITH_CLI=false
fi

# Never let a stray caller VR_BENCH_PROFILES filter drop canonical profiles.
unset VR_BENCH_PROFILES

for tool in cargo python3 git; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "ERROR: Required tool not found in PATH: ${tool}" >&2
    exit 1
  fi
done

# ---------------------------------------------------------------------------
# Collect strictly sanitized environment metadata (ZERO usernames/hosts/IPs/paths)
# ---------------------------------------------------------------------------
detect_app_version() {
  local pubspec="${REPO_ROOT}/flutter/pubspec.yaml"
  if [[ -f "${pubspec}" ]]; then
    local ver
    ver="$(awk '/^version:[[:space:]]*/ { sub(/^version:[[:space:]]*/, ""); gsub(/[[:space:]]+$/, ""); print; exit }' "${pubspec}")"
    if [[ -n "${ver}" ]]; then
      printf '%s' "${ver}"
      return 0
    fi
  fi
  printf 'unknown'
}

APP_VERSION="$(detect_app_version)"
GIT_COMMIT_SHORT="$(git -C "${REPO_ROOT}" rev-parse --short=9 HEAD 2>/dev/null || printf 'unknown')"
RAW_UNAME_S="$(uname -s)"
if [[ "${RAW_UNAME_S}" == "Darwin" ]]; then
  OS_NAME="macOS"
  MACOS_VERSION="$(sw_vers -productVersion 2>/dev/null || printf 'unknown')"
  CHIP_MODEL="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || printf 'Apple Silicon')"
else
  OS_NAME="${RAW_UNAME_S}"
  MACOS_VERSION="n/a"
  CHIP_MODEL="unknown"
fi
ARCH_NAME="$(uname -m)"

ACTIVE_LAYERS_LIST=()
if [[ "${RUN_L1}" -eq 1 ]]; then
  ACTIVE_LAYERS_LIST+=("l1")
fi
if [[ "${RUN_L2}" -eq 1 ]]; then
  ACTIVE_LAYERS_LIST+=("l2")
fi
if [[ -n "${L3_FILE}" ]]; then
  ACTIVE_LAYERS_LIST+=("l3")
fi
ACTIVE_LAYERS="$(IFS=,; printf '%s' "${ACTIVE_LAYERS_LIST[*]}")"

echo "== VibeRemote Anti-Regression Benchmark Runner =="
echo "  App Version : ${APP_VERSION} (commit ${GIT_COMMIT_SHORT}, anchor ${ANCHOR_COMMIT_SHORT})"
echo "  Environment : ${OS_NAME} ${MACOS_VERSION} (${ARCH_NAME}, ${CHIP_MODEL})"
echo "  Layers      : ${ACTIVE_LAYERS} (trials=${TRIALS}, profile=release)"
echo "  VCPKG_ROOT  : $([[ -d "${VCPKG_ROOT}" ]] && echo "present" || echo "missing")"
echo "  LIBCLANG    : $([[ -n "${LIBCLANG_PATH:-}" ]] && echo "present" || echo "unset")"

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo ""
  echo "[DRY-RUN] Planned commands:"
  if [[ "${RUN_L1}" -eq 1 ]]; then
    echo "  VR_BENCH_OUT=<tmp>/l1.json VR_BENCH_TRIALS=${TRIALS} cargo test --offline --release --lib ${L1_TEST_TARGET} -- --exact --ignored --nocapture"
  fi
  if [[ "${RUN_L2}" -eq 1 ]]; then
    echo "  VR_BENCH_OUT=<tmp>/l2.json VR_BENCH_TRIALS=${TRIALS} cargo test --offline --release --lib ${L2_TEST_TARGET} -- --exact --ignored --nocapture"
  fi
  echo "  assemble sanitized schema_version=1 bundle (meta + ${ACTIVE_LAYERS})"
  echo "  python3 scripts/check-anti-regression.py --audit-sanitization <tmp>/bundle.json"
  if [[ -n "${OUT_PATH}" ]]; then
    echo "  write bundle -> ${OUT_PATH}"
  fi
  if [[ -n "${WRITE_BASELINE}" ]]; then
    echo "  write locked baseline -> ${WRITE_BASELINE}"
  fi
  if [[ -n "${COMPARE_BASELINE}" ]]; then
    echo "  python3 scripts/check-anti-regression.py --baseline ${COMPARE_BASELINE} --current <tmp>/bundle.json --layers ${ACTIVE_LAYERS}$([[ "${STRICT_MODE}" -eq 1 ]] && echo " --strict" || true)"
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# Workspace temp directory with guaranteed cleanup
# ---------------------------------------------------------------------------
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vr-anti-reg-bench.XXXXXX")"
# shellcheck disable=SC2329
cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" ]]; then
    rm -rf "${TMP_DIR}"
  fi
}
trap cleanup EXIT INT TERM

L1_TMP="${TMP_DIR}/l1.json"
L2_TMP="${TMP_DIR}/l2.json"
BUNDLE_TMP="${TMP_DIR}/bundle.json"

if [[ "${RUN_L1}" -eq 1 ]]; then
  echo ""
  echo "[RUN] L1 transport weak-network simulation (trials=${TRIALS}, release)..."
  (
    cd "${REPO_ROOT}"
    VR_BENCH_OUT="${L1_TMP}" \
    VR_BENCH_TRIALS="${TRIALS}" \
      cargo test --offline --release --lib "${L1_TEST_TARGET}" -- --exact --ignored --nocapture
  )
  if [[ ! -s "${L1_TMP}" ]]; then
    echo "ERROR: L1 benchmark did not produce ${L1_TMP}" >&2
    exit 1
  fi
fi

if [[ "${RUN_L2}" -eq 1 ]]; then
  echo ""
  echo "[RUN] L2 IDE VideoToolbox codec quality & speed (trials=${TRIALS}, release)..."
  (
    cd "${REPO_ROOT}"
    VR_BENCH_OUT="${L2_TMP}" \
    VR_BENCH_TRIALS="${TRIALS}" \
      cargo test --offline --release --lib "${L2_TEST_TARGET}" -- --exact --ignored --nocapture
  )
  if [[ ! -s "${L2_TMP}" ]]; then
    echo "ERROR: L2 benchmark did not produce ${L2_TMP}" >&2
    exit 1
  fi
fi

# ---------------------------------------------------------------------------
# Assemble unified schema_version=1 bundle (strict stdlib Python, zero PII)
# ---------------------------------------------------------------------------
python3 - \
  "${BUNDLE_TMP}" \
  "${APP_VERSION}" \
  "${GIT_COMMIT_SHORT}" \
  "${ANCHOR_COMMIT_SHORT}" \
  "${OS_NAME}" \
  "${MACOS_VERSION}" \
  "${ARCH_NAME}" \
  "${CHIP_MODEL}" \
  "$([[ "${RUN_L1}" -eq 1 ]] && printf '%s' "${L1_TMP}" || true)" \
  "$([[ "${RUN_L2}" -eq 1 ]] && printf '%s' "${L2_TMP}" || true)" \
  "${L3_FILE}" <<'PYEOF'
import datetime
import json
import math
import pathlib
import sys


def reject_const(c: str):
    raise ValueError(f"Non-finite JSON constant: {c}")


ALLOWED_LAYERS = {
    "L1": {"L1", "l1", "l1_transport"},
    "L2": {"L2", "l2", "l2_codec"},
    "L3": {"L3", "l3"},
}


def load_opt(path_str: str, expected_layer: str):
    if not path_str:
        return None
    raw = pathlib.Path(path_str).read_text(encoding="utf-8")
    obj = json.loads(raw, parse_constant=reject_const)
    if not isinstance(obj, dict):
        raise ValueError(f"{expected_layer} report must be a JSON object")
    layer_val = obj.get("layer")
    if obj.get("schema_version") != 1 or not isinstance(layer_val, str) or layer_val not in ALLOWED_LAYERS[expected_layer]:
        raise ValueError(
            f"{expected_layer} report schema mismatch: "
            f"schema_version={obj.get('schema_version')!r}, layer={layer_val!r}"
        )
    return obj


(
    out_path,
    app_version,
    git_commit_short,
    anchor_commit_short,
    os_name,
    macos_version,
    arch_name,
    chip_model,
    l1_path,
    l2_path,
    l3_path,
) = sys.argv[1:12]

generated_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

bundle = {
    "schema_version": 1,
    "kind": "viberemote_anti_regression_benchmark",
    "meta": {
        "app_version": app_version,
        "git_commit_short": git_commit_short,
        "anchor_commit_short": anchor_commit_short,
        "generated_at_utc": generated_at,
        "os": os_name,
        "macos_version": macos_version,
        "arch": arch_name,
        "chip_model": chip_model,
        "build_profile": "release",
    },
    "l1": load_opt(l1_path, "L1"),
    "l2": load_opt(l2_path, "L2"),
    "l3": load_opt(l3_path, "L3"),
}

pathlib.Path(out_path).write_text(
    json.dumps(bundle, indent=2, ensure_ascii=False, allow_nan=False) + "\n",
    encoding="utf-8",
)
PYEOF

echo ""
echo "[AUDIT] Running sanitization check on assembled bundle..."
python3 "${CHECKER_PY}" --audit-sanitization "${BUNDLE_TMP}"

write_target() {
  local dest="$1"
  local dest_dir
  dest_dir="$(dirname "${dest}")"
  mkdir -p "${dest_dir}"
  cp "${BUNDLE_TMP}" "${dest}.tmp.$$"
  mv -f "${dest}.tmp.$$" "${dest}"
}

if [[ -n "${OUT_PATH}" ]]; then
  write_target "${OUT_PATH}"
  echo "[OK]   Wrote combined benchmark bundle: ${OUT_PATH}"
fi

if [[ -n "${WRITE_BASELINE}" ]]; then
  write_target "${WRITE_BASELINE}"
  echo "[OK]   Wrote locked baseline JSON: ${WRITE_BASELINE}"
fi

if [[ -n "${COMPARE_BASELINE}" ]]; then
  echo ""
  echo "[GATE] Comparing against baseline: ${COMPARE_BASELINE} (layers=${ACTIVE_LAYERS})"
  COMPARE_ARGS=(
    "${CHECKER_PY}"
    "--baseline" "${COMPARE_BASELINE}"
    "--current" "${BUNDLE_TMP}"
    "--layers" "${ACTIVE_LAYERS}"
  )
  if [[ "${STRICT_MODE}" -eq 1 ]]; then
    COMPARE_ARGS+=("--strict")
  fi
  gate_rc=0
  python3 "${COMPARE_ARGS[@]}" || gate_rc=$?
  exit "${gate_rc}"
fi

exit 0
