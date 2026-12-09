#!/usr/bin/env bash
set -euo pipefail

# Strict umask so any local files (e.g. optional SQLite DB) are created with 0600 permissions.
umask 077

readonly DEFAULT_UID="10001"
readonly DEFAULT_GID="10001"

# Support one-off admin/migration commands (e.g. `alembic upgrade head`, `python -m app.manage_invites`,
# or `python scripts/migrate_v1_to_v2.py --sqlite-path /data/vr.db`).
if [[ $# -gt 0 ]]; then
    if [[ "$(id -u)" -ne 0 ]]; then
        exec "$@"
    fi
    RUN_UID="${DEFAULT_UID}"
    RUN_GID="${DEFAULT_GID}"
    if [[ -d /data ]]; then
        DATA_UID="$(stat -c '%u' /data)"
        DATA_GID="$(stat -c '%g' /data)"
        if [[ "${DATA_UID}" != "0" ]]; then
            RUN_UID="${DATA_UID}"
            RUN_GID="${DATA_GID}"
        fi
    fi
    export HOME="/tmp"
    exec setpriv --reuid="${RUN_UID}" --regid="${RUN_GID}" --clear-groups "$@"
fi

API_HOST="${VR_API_HOST:-0.0.0.0}"
API_PORT="${VR_API_PORT:-8000}"
DATABASE_URL="${VR_DATABASE_URL:-}"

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
    --ws-max-size 20480
    --ws-max-queue 16
)

# PostgreSQL mode: no local /data write dependency; drop directly to non-root 10001:10001.
if [[ "${DATABASE_URL}" == postgresql* ]]; then
    if [[ "$(id -u)" -ne 0 ]]; then
        exec "${UVICORN_CMD[@]}"
    fi
    export HOME="/tmp"
    exec setpriv --reuid="${DEFAULT_UID}" --regid="${DEFAULT_GID}" --clear-groups "${UVICORN_CMD[@]}"
fi

# SQLite mode (offline / local file DB): resolve data directory from URL or VR_DB_PATH.
SQLITE_PATH="${VR_DB_PATH:-/data/vr.db}"
if [[ "${DATABASE_URL}" == sqlite:////* ]]; then
    SQLITE_PATH="/${DATABASE_URL#sqlite:////}"
elif [[ "${DATABASE_URL}" == sqlite:///* ]]; then
    SQLITE_PATH="${DATABASE_URL#sqlite:///}"
fi

if [[ "${SQLITE_PATH}" == ":memory:" ]]; then
    if [[ "$(id -u)" -ne 0 ]]; then
        exec "${UVICORN_CMD[@]}"
    fi
    export HOME="/tmp"
    exec setpriv --reuid="${DEFAULT_UID}" --regid="${DEFAULT_GID}" --clear-groups "${UVICORN_CMD[@]}"
fi

DATA_DIR="$(dirname "${SQLITE_PATH}")"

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
