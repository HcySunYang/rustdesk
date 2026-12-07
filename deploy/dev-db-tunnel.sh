#!/usr/bin/env bash
# ==============================================================================
# VibeRemote (vr) · Local Dev SSH Tunnel to Aliyun RDS PostgreSQL 18 (vr_dev)
#
# Keeps RDS strictly VPC-intranet-only (never expose RDS to public internet).
# Reads host/SSH settings from gitignored `deploy/config.local.env` and
# RDS internal host from gitignored `deploy/.env.dev`.
# ==============================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="${ROOT_DIR}/deploy/config.local.env"
DEV_ENV_FILE="${ROOT_DIR}/deploy/.env.dev"
LOCAL_PORT="${VR_DEV_TUNNEL_PORT:-15432}"

if [[ ! -f "${CONFIG_FILE}" ]]; then
  echo "ERROR: Missing ${CONFIG_FILE}. Copy from deploy/config.local.env.example first." >&2
  exit 1
fi
if [[ ! -f "${DEV_ENV_FILE}" ]]; then
  echo "ERROR: Missing ${DEV_ENV_FILE}. Run M1 provisioning first." >&2
  exit 1
fi

# shellcheck disable=SC1090
source "${CONFIG_FILE}"

# Parse .env.dev as KEY=VALUE (not bash source) so URLs containing '&'
# (e.g. ?sslmode=require&gssencmode=disable) never break the shell.
while IFS= read -r line || [[ -n "${line}" ]]; do
  line="${line#"${line%%[![:space:]]*}"}"
  [[ -z "${line}" || "${line}" == \#* ]] && continue
  key="${line%%=*}"
  val="${line#*=}"
  val="${val%$'\r'}"
  # Strip optional matching single/double quotes
  if [[ "${val}" == \"*\" && "${val}" == *\" ]]; then
    val="${val:1:${#val}-2}"
  elif [[ "${val}" == \'*\' && "${val}" == *\' ]]; then
    val="${val:1:${#val}-2}"
  fi
  case "${key}" in
    VR_RDS_INTERNAL_HOST) VR_RDS_INTERNAL_HOST="${val}" ;;
    VR_RDS_INTERNAL_PORT) VR_RDS_INTERNAL_PORT="${val}" ;;
  esac
done < "${DEV_ENV_FILE}"

: "${VR_ECS_HOST:?VR_ECS_HOST required in config.local.env}"
: "${VR_ECS_USER:?VR_ECS_USER required in config.local.env}"
: "${VR_SSH_KEY:?VR_SSH_KEY required in config.local.env}"
: "${VR_KNOWN_HOSTS:?VR_KNOWN_HOSTS required in config.local.env}"
: "${VR_RDS_INTERNAL_HOST:?VR_RDS_INTERNAL_HOST required in .env.dev}"
if [[ "${VR_RDS_INTERNAL_HOST}" == *"<"*">"* ]]; then
  echo "ERROR: VR_RDS_INTERNAL_HOST in ${DEV_ENV_FILE} still contains a placeholder value." >&2
  exit 1
fi
VR_RDS_INTERNAL_PORT="${VR_RDS_INTERNAL_PORT:-5432}"

SSH_KEY_PATH="${ROOT_DIR}/${VR_SSH_KEY}"
KNOWN_HOSTS_PATH="${ROOT_DIR}/${VR_KNOWN_HOSTS}"

echo "[vr-dev-tunnel] Forwarding 127.0.0.1:${LOCAL_PORT} -> VPC RDS (vr_dev):${VR_RDS_INTERNAL_PORT} via ECS"
echo "[vr-dev-tunnel] Press Ctrl-C to stop."

exec ssh \
  -N \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 \
  -o ServerAliveCountMax=3 \
  -o StrictHostKeyChecking=yes \
  -o UserKnownHostsFile="${KNOWN_HOSTS_PATH}" \
  -i "${SSH_KEY_PATH}" \
  -L "127.0.0.1:${LOCAL_PORT}:${VR_RDS_INTERNAL_HOST}:${VR_RDS_INTERNAL_PORT}" \
  "${VR_ECS_USER}@${VR_ECS_HOST}"
