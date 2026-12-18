#!/usr/bin/env bash
# Generate Apple-signed ("--mode anyone") idempotent Focus On/Off .shortcut files
# for VibeRemote Desk Sync. Requires only standard macOS `plutil` and `/usr/bin/shortcuts`.
# Zero developer private keys, zero Apple ID / personal data embedded.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

OUTPUT_DIR="${REPO_ROOT}/target/desk-sync-shortcuts"
VERIFY_ONLY=0

SHORTCUT_ON_NAME="VibeRemote Focus On.shortcut"
SHORTCUT_OFF_NAME="VibeRemote Focus Off.shortcut"

usage() {
  cat <<'EOF'
Usage: scripts/build-desk-sync-shortcuts.sh [options]

Build and verify pre-signed macOS Shortcuts files for VibeRemote Desk Sync:
  - VibeRemote Focus On.shortcut   (Turn Do Not Disturb On until Turned Off)
  - VibeRemote Focus Off.shortcut  (Turn Do Not Disturb Off)

Options:
  --output-dir <dir>  Output directory for signed .shortcut files
                      (default: target/desk-sync-shortcuts)
  --verify-only       Verify existing .shortcut files in --output-dir without rebuilding
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output-dir)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "ERROR: --output-dir requires a directory path" >&2
        usage >&2
        exit 2
      fi
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --output-dir=*)
      OUTPUT_DIR="${1#*=}"
      if [[ -z "$OUTPUT_DIR" ]]; then
        echo "ERROR: --output-dir requires a non-empty path" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --verify-only)
      VERIFY_ONLY=1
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

verify_signed_shortcut() {
  local file_path="$1"
  local label="$2"

  if [[ ! -s "$file_path" ]]; then
    echo "ERROR: Missing or empty shortcut file: ${file_path}" >&2
    return 1
  fi

  local magic_hex
  magic_hex="$(head -c 4 "$file_path" | xxd -p)"
  if [[ "$magic_hex" != "41454131" ]]; then
    echo "ERROR: ${label} does not start with AEA1 header (got 0x${magic_hex})" >&2
    return 1
  fi

  local extracted
  extracted="$(strings "$file_path")"

  if ! printf '%s\n' "$extracted" | grep -q "Apple Root CA"; then
    echo "ERROR: ${label} is missing Apple public CA chain" >&2
    return 1
  fi

  if printf '%s\n' "$extracted" | grep -Eqi "PRIVATE KEY|BEGIN RSA|BEGIN EC|BEGIN OPENSSH|Developer ID"; then
    echo "ERROR: ${label} failed zero-private-key audit" >&2
    return 1
  fi

  if printf '%s\n' "$extracted" | grep -Eq "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"; then
    echo "ERROR: ${label} failed zero-email / Apple-ID audit" >&2
    return 1
  fi

  local file_mode
  file_mode="$(stat -f '%Lp' "$file_path" 2>/dev/null || stat -c '%a' "$file_path" 2>/dev/null || echo "unknown")"
  if [[ "$file_mode" != "644" ]]; then
    echo "ERROR: ${label} has mode ${file_mode} (expected 644 for .app bundle resources)" >&2
    return 1
  fi

  local size_bytes
  size_bytes="$(stat -f '%z' "$file_path" 2>/dev/null || wc -c < "$file_path" | tr -d ' ')"
  printf '[OK]   Verified %s (%s bytes, mode %s, AEA1, zero private keys)\n' "$label" "$size_bytes" "$file_mode"
}

if [[ "$VERIFY_ONLY" -eq 1 ]]; then
  verify_signed_shortcut "${OUTPUT_DIR}/${SHORTCUT_ON_NAME}" "${SHORTCUT_ON_NAME}"
  verify_signed_shortcut "${OUTPUT_DIR}/${SHORTCUT_OFF_NAME}" "${SHORTCUT_OFF_NAME}"
  exit 0
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: build-desk-sync-shortcuts.sh requires macOS (Darwin)" >&2
  exit 1
fi

if [[ ! -x "/usr/bin/plutil" ]]; then
  echo "ERROR: /usr/bin/plutil not found" >&2
  exit 1
fi

if [[ ! -x "/usr/bin/shortcuts" ]]; then
  echo "ERROR: /usr/bin/shortcuts not found (macOS 12+ required)" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vibe-desk-sync-shortcuts.XXXXXX")"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

write_focus_on_xml() {
  local dest="$1"
  cat > "$dest" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>WFWorkflowActions</key>
	<array>
		<dict>
			<key>WFWorkflowActionIdentifier</key>
			<string>is.workflow.actions.dnd.set</string>
			<key>WFWorkflowActionParameters</key>
			<dict>
				<key>AssertionType</key>
				<string>Turned Off</string>
				<key>Enabled</key>
				<integer>1</integer>
				<key>FocusModes</key>
				<dict>
					<key>DisplayString</key>
					<string>Do Not Disturb</string>
					<key>Identifier</key>
					<string>com.apple.donotdisturb.mode.default</string>
				</dict>
				<key>UUID</key>
				<string>8D8F74A1-3F5B-4B9E-8C2A-111111111101</string>
			</dict>
		</dict>
	</array>
	<key>WFWorkflowClientVersion</key>
	<string>1146.16</string>
	<key>WFWorkflowHasShortcutInputVariables</key>
	<false/>
	<key>WFWorkflowIcon</key>
	<dict>
		<key>WFWorkflowIconGlyphNumber</key>
		<integer>59746</integer>
		<key>WFWorkflowIconStartColor</key>
		<integer>2071128575</integer>
	</dict>
	<key>WFWorkflowImportQuestions</key>
	<array/>
	<key>WFWorkflowInputContentItemClasses</key>
	<array/>
	<key>WFWorkflowMinimumClientVersion</key>
	<integer>1113</integer>
	<key>WFWorkflowMinimumClientVersionString</key>
	<string>1113</string>
	<key>WFWorkflowTypes</key>
	<array/>
</dict>
</plist>
EOF
}

write_focus_off_xml() {
  local dest="$1"
  cat > "$dest" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>WFWorkflowActions</key>
	<array>
		<dict>
			<key>WFWorkflowActionIdentifier</key>
			<string>is.workflow.actions.dnd.set</string>
			<key>WFWorkflowActionParameters</key>
			<dict>
				<key>Enabled</key>
				<integer>0</integer>
				<key>FocusModes</key>
				<dict>
					<key>DisplayString</key>
					<string>Do Not Disturb</string>
					<key>Identifier</key>
					<string>com.apple.donotdisturb.mode.default</string>
				</dict>
				<key>UUID</key>
				<string>8D8F74A1-3F5B-4B9E-8C2A-111111111102</string>
			</dict>
		</dict>
	</array>
	<key>WFWorkflowClientVersion</key>
	<string>1146.16</string>
	<key>WFWorkflowHasShortcutInputVariables</key>
	<false/>
	<key>WFWorkflowIcon</key>
	<dict>
		<key>WFWorkflowIconGlyphNumber</key>
		<integer>59746</integer>
		<key>WFWorkflowIconStartColor</key>
		<integer>4271458815</integer>
	</dict>
	<key>WFWorkflowImportQuestions</key>
	<array/>
	<key>WFWorkflowInputContentItemClasses</key>
	<array/>
	<key>WFWorkflowMinimumClientVersion</key>
	<integer>1113</integer>
	<key>WFWorkflowMinimumClientVersionString</key>
	<string>1113</string>
	<key>WFWorkflowTypes</key>
	<array/>
</dict>
</plist>
EOF
}

build_and_sign() {
  local xml_file="$1"
  local raw_bin="$2"
  local out_file="$3"
  local label="$4"

  /usr/bin/plutil -lint "$xml_file" >/dev/null
  /usr/bin/plutil -convert binary1 -o "$raw_bin" "$xml_file"
  /usr/bin/shortcuts sign --mode anyone --input "$raw_bin" --output "$out_file"
  chmod 0644 "$out_file"
  verify_signed_shortcut "$out_file" "$label"
}

mkdir -p "$OUTPUT_DIR"

write_focus_on_xml "${WORK_DIR}/on.xml.plist"
write_focus_off_xml "${WORK_DIR}/off.xml.plist"

build_and_sign \
  "${WORK_DIR}/on.xml.plist" \
  "${WORK_DIR}/on.raw.shortcut" \
  "${OUTPUT_DIR}/${SHORTCUT_ON_NAME}" \
  "${SHORTCUT_ON_NAME}"

build_and_sign \
  "${WORK_DIR}/off.xml.plist" \
  "${WORK_DIR}/off.raw.shortcut" \
  "${OUTPUT_DIR}/${SHORTCUT_OFF_NAME}" \
  "${SHORTCUT_OFF_NAME}"

echo "==> Desk Sync pre-signed shortcuts ready in: ${OUTPUT_DIR}"
