#!/usr/bin/env bash
# Convert 3 raw macOS screenshots (PNG/JPG) into Retina WebP assets (< 150 KB each)
# for the VibeRemote Portal Hero deck (portal/src/assets/shots/).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${REPO_ROOT}/portal/src/assets/shots"
MAX_WIDTH=1480
MAX_BYTES=$((150 * 1024))

usage() {
  cat <<'EOF'
Usage: scripts/prepare-portal-shots.sh <devices_img> <connected_img> <pip_img>

Converts 3 sanitized macOS screenshots into WebP assets (< 150 KB each):
  portal/src/assets/shots/hero-devices.webp
  portal/src/assets/shots/hero-connected.webp
  portal/src/assets/shots/hero-pip.webp
EOF
}

if [[ $# -ne 3 ]]; then
  usage >&2
  exit 2
fi

if ! command -v cwebp >/dev/null 2>&1; then
  echo "ERROR: cwebp not found. Install via: brew install webp" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"

convert_one() {
  local src="$1"
  local dest_name="$2"
  local dest="${OUT_DIR}/${dest_name}"

  if [[ ! -f "${src}" ]]; then
    echo "ERROR: input image not found: ${src}" >&2
    exit 1
  fi

  local quality
  for quality in 84 78 72 65 58 50; do
    cwebp -quiet -q "${quality}" -m 6 -resize "${MAX_WIDTH}" 0 "${src}" -o "${dest}"
    local bytes
    bytes="$(wc -c < "${dest}" | tr -d ' ')"
    if [[ "${bytes}" -le "${MAX_BYTES}" ]]; then
      local kb=$(( (bytes + 1023) / 1024 ))
      echo "[OK] ${dest_name}: ${kb} KB (q=${quality}, max_w=${MAX_WIDTH})"
      return 0
    fi
  done

  local final_bytes
  final_bytes="$(wc -c < "${dest}" | tr -d ' ')"
  echo "[WARN] ${dest_name}: $(( (final_bytes + 1023) / 1024 )) KB (> 150 KB even at q=50); consider cropping or simpler wallpaper" >&2
}

convert_one "$1" "hero-devices.webp"
convert_one "$2" "hero-connected.webp"
convert_one "$3" "hero-pip.webp"

echo "==> Portal Hero WebP shots ready in ${OUT_DIR}"
