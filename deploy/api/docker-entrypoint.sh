#!/usr/bin/env bash
set -euo pipefail

# Strict umask so SQLite database and WAL files are created with 0600 permissions.
umask 077

readonly DEFAULT_UID="10001"
readonly DEFAULT_GID="10001"

API_HOST="${VR_API_HOST:-0.0.0.0}"
API_PORT="${VR_API_PORT:-8000}"
DB_PATH="${VR_DB_PATH:-/data/vr.db}"
DATA_DIR="$(dirname "${DB_PATH}")"

LOG_LEVEL_RAW="${VR_LOG_LEVEL:-INFO}"
LOG_LEVEL_LOWER="$(printf '%s' "${LOG_LEVEL_RAW}" | tr '[:upper:]' '[:lower:]')"
case "${LOG_LEVEL_LOWER}" in
    critical|error|warning|info|debug|trace) ;;
    *) LOG_LEVEL_LOWER="info" ;;
esac

UVICORN_CMD=(
    uvicorn
    app.main:create_app
    --factory
    --host "${API_HOST}"
    --port "${API_PORT}"
    --workers 1
    --log-level "${LOG_LEVEL_LOWER}"
    --no-server-header
)

# Already running as a non-root user (e.g. overridden via docker --user).
if [[ "$(id -u)" -ne 0 ]]; then
    mkdir -p "${DATA_DIR}"
    exec "${UVICORN_CMD[@]}"
fi

mkdir -p "${DATA_DIR}"
OWNER_UID="$(stat -c '%u' "${DATA_DIR}")"
OWNER_GID="$(stat -c '%g' "${DATA_DIR}")"

if [[ "${OWNER_UID}" != "0" ]]; then
    # Match host bind-mount owner (e.g. deploy:deploy 0750) or anonymous volume owner (10001:10001).
    if ! setpriv --reuid="${OWNER_UID}" --regid="${OWNER_GID}" --clear-groups test -w "${DATA_DIR}"; then
        printf '[FAIL] Data directory %s (owner %s:%s) is not writable after privilege drop.\n' \
            "${DATA_DIR}" "${OWNER_UID}" "${OWNER_GID}" >&2
        exit 1
    fi
    export HOME="/tmp"
    exec setpriv --reuid="${OWNER_UID}" --regid="${OWNER_GID}" --clear-groups "${UVICORN_CMD[@]}"
fi

# Data directory is owned by root (0:0). Prefer dropping to built-in non-root user (10001:10001).
if ! setpriv --reuid="${DEFAULT_UID}" --regid="${DEFAULT_GID}" --clear-groups test -w "${DATA_DIR}"; then
    chown "${DEFAULT_UID}:${DEFAULT_GID}" "${DATA_DIR}" 2>/dev/null || true
fi

if setpriv --reuid="${DEFAULT_UID}" --regid="${DEFAULT_GID}" --clear-groups test -w "${DATA_DIR}"; then
    export HOME="/tmp"
    exec setpriv --reuid="${DEFAULT_UID}" --regid="${DEFAULT_GID}" --clear-groups "${UVICORN_CMD[@]}"
fi

# Fallback only when filesystem blocks chown on a 0:0 mount (e.g. host desktop VM bind mount).
if test -w "${DATA_DIR}"; then
    printf '[WARN] Data directory %s is 0:0 and not writable by uid %s; running without privilege drop.\n' \
        "${DATA_DIR}" "${DEFAULT_UID}" >&2
    exec "${UVICORN_CMD[@]}"
fi

printf '[FAIL] Data directory %s is not writable.\n' "${DATA_DIR}" >&2
exit 1
