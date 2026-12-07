"""Idempotent migration tool: VibeRemote v1 SQLite (vr.db) -> v2 PostgreSQL / SQLAlchemy DB.

Usage:
    python scripts/migrate_v1_to_v2.py --sqlite-path /opt/vr/data/api/vr.db [--dry-run]

Environment variables required:
    VR_ENV, VR_DATABASE_URL, VR_ADMIN_PHONES, VR_TOKEN_SECRET, VR_DATA_ENCRYPTION_KEY
"""

from __future__ import annotations

import argparse
import json
import os
import secrets
import shutil
import sqlite3
import sys
import time
from pathlib import Path
from typing import Any

# Allow invoking as `python scripts/migrate_v1_to_v2.py` from deploy/api
_API_ROOT = Path(__file__).resolve().parents[1]
if str(_API_ROOT) not in sys.path:
    sys.path.insert(0, str(_API_ROOT))

from sqlalchemy import select  # noqa: E402

from app.config import ConfigError, _validate_database_url  # noqa: E402
from app.db import Database, normalize_platform  # noqa: E402
from app.models import AddressBook, Device, User, UserDevice  # noqa: E402
from app.security import (  # noqa: E402
    compute_phone_hmac,
    decode_aes_key,
    encrypt_phone,
    mask_phone,
    normalize_cn_phone,
)


def backup_sqlite_db(sqlite_path: Path) -> Path:
    """Create a timestamped backup of the v1 SQLite database before reading."""
    ts = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    backup_path = sqlite_path.with_name(f"{sqlite_path.name}.bak.{ts}")
    shutil.copy2(sqlite_path, backup_path)
    try:
        os.chmod(backup_path, 0o600)
    except OSError:
        pass
    return backup_path


def _read_v1_sqlite(sqlite_path: Path) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Read `address_book` and `devices` rows from a v1 SQLite DB."""
    conn = sqlite3.connect(f"file:{sqlite_path}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    try:
        tables = {
            row["name"]
            for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
        }
        ab_rows: list[dict[str, Any]] = []
        if "address_book" in tables:
            ab_rows = [
                dict(r)
                for r in conn.execute(
                    "SELECT username, data_json, updated_at FROM address_book"
                ).fetchall()
            ]
        device_rows: list[dict[str, Any]] = []
        if "devices" in tables:
            device_rows = [dict(r) for r in conn.execute("SELECT * FROM devices").fetchall()]
        return ab_rows, device_rows
    finally:
        conn.close()


def _merge_address_books(ab_rows: list[dict[str, Any]]) -> dict[str, Any] | None:
    if not ab_rows:
        return None
    tags: list[str] = []
    seen_tags: set[str] = set()
    peers_by_id: dict[str, dict[str, Any]] = {}
    tag_colors: dict[str, Any] = {}

    for row in ab_rows:
        try:
            parsed = json.loads(row.get("data_json") or "{}")
        except ValueError:
            continue
        for tag in parsed.get("tags", []):
            if isinstance(tag, str) and tag not in seen_tags:
                seen_tags.add(tag)
                tags.append(tag)
        for peer in parsed.get("peers", []):
            if isinstance(peer, dict) and isinstance(peer.get("id"), str) and peer["id"]:
                peers_by_id[peer["id"]] = dict(peer)
        raw_colors = parsed.get("tag_colors", "{}")
        if isinstance(raw_colors, str):
            try:
                raw_colors = json.loads(raw_colors)
            except ValueError:
                raw_colors = {}
        if isinstance(raw_colors, dict):
            tag_colors.update(raw_colors)

    return {
        "tags": tags,
        "peers": list(peers_by_id.values()),
        "tag_colors": json.dumps(tag_colors, separators=(",", ":"), ensure_ascii=False),
    }


def migrate_v1_to_v2(
    *,
    sqlite_path: Path,
    database_url: str,
    admin_phone: str,
    token_secret: str,
    data_encryption_key: bytes,
    admin_max_devices: int = 32,
    vr_env: str = "",
    dry_run: bool = False,
) -> dict[str, Any]:
    env_val = (vr_env or "").strip().lower()
    if env_val not in {"dev", "prod"}:
        raise ConfigError("VR_ENV must be set strictly to 'dev' or 'prod'")

    if not sqlite_path.is_file():
        raise FileNotFoundError(f"v1 SQLite database not found: {sqlite_path}")

    _validate_database_url(env_val, database_url)
    digits = normalize_cn_phone(admin_phone)
    phone_hmac = compute_phone_hmac(digits, token_secret)
    phone_masked = mask_phone(digits)
    phone_e164_enc = encrypt_phone(f"+86{digits}", data_encryption_key)

    backup_path: Path | None = None
    if not dry_run:
        backup_path = backup_sqlite_db(sqlite_path)

    ab_rows, device_rows = _read_v1_sqlite(sqlite_path)
    merged_ab = _merge_address_books(ab_rows)

    summary: dict[str, Any] = {
        "dry_run": dry_run,
        "backup_path": str(backup_path) if backup_path else None,
        "admin_phone_masked": phone_masked,
        "v1_address_book_rows": len(ab_rows),
        "v1_devices_rows": len(device_rows),
        "migrated_devices": 0,
        "bound_user_devices": 0,
        "address_book_migrated": False,
        "admin_user_id": None,
    }

    if dry_run:
        summary["migrated_devices"] = len(device_rows)
        summary["bound_user_devices"] = len(device_rows)
        summary["address_book_migrated"] = merged_ab is not None
        return summary

    db = Database(database_url, pool_size=1, max_overflow=0)
    now = int(time.time())
    try:
        with db._session_factory() as sess:
            admin = sess.scalar(select(User).where(User.phone_hmac == phone_hmac))
            if admin is None:
                admin = User(
                    id=f"vr_u_{secrets.token_hex(12)}",
                    username=f"u_{secrets.token_hex(6)}",
                    display_name=f"Owner_{digits[-4:]}",
                    avatar_color="orbit",
                    phone_e164_enc=phone_e164_enc,
                    phone_hmac=phone_hmac,
                    phone_masked=phone_masked,
                    role="admin",
                    status="active",
                    max_devices=admin_max_devices,
                    allow_passwordless=True,
                    onboarding_done=True,
                    created_at=now,
                    updated_at=now,
                    deleted_at=None,
                )
                sess.add(admin)
                sess.flush()
            else:
                admin.role = "admin"
                admin.max_devices = max(int(admin.max_devices), admin_max_devices)
                admin.updated_at = now

            summary["admin_user_id"] = admin.id

            # Migrate address_book (lossless idempotent merge: existing v2 entries win over v1)
            if merged_ab is not None:
                ab_json = json.dumps(merged_ab, separators=(",", ":"), ensure_ascii=False)
                existing_ab = sess.get(AddressBook, admin.id)
                if existing_ab is None:
                    sess.add(AddressBook(user_id=admin.id, data_json=ab_json, updated_at=now))
                else:
                    combined_ab = _merge_address_books(
                        [{"data_json": ab_json}, {"data_json": existing_ab.data_json}]
                    )
                    if combined_ab is not None:
                        existing_ab.data_json = json.dumps(
                            combined_ab, separators=(",", ":"), ensure_ascii=False
                        )
                        existing_ab.updated_at = now
                summary["address_book_migrated"] = True

            # Build alias lookup from merged address_book peers
            peer_aliases: dict[str, str] = {}
            if merged_ab is not None:
                for p in merged_ab.get("peers", []):
                    pid = str(p.get("id", ""))
                    if pid and p.get("alias"):
                        peer_aliases[pid] = str(p["alias"])[:128]

            # Migrate devices telemetry & bind each to admin's user_devices (idempotent)
            migrated_devs = 0
            bound_devs = 0
            for d in device_rows:
                dev_id = str(d.get("id") or "").strip()
                if not dev_id:
                    continue
                os_name = str(d.get("os") or "")[:128]
                platform = str(d.get("platform") or "")[:32] or normalize_platform(os_name)
                existing_dev = sess.get(Device, dev_id)
                if existing_dev is None:
                    sess.add(
                        Device(
                            id=dev_id,
                            uuid=str(d.get("uuid") or "")[:128],
                            version=str(d.get("version") or "")[:64],
                            hostname=str(d.get("hostname") or "")[:128],
                            os_username=str(d.get("username") or d.get("os_username") or "")[:128],
                            cpu=str(d.get("cpu") or "")[:256],
                            memory=str(d.get("memory") or "")[:64],
                            os=os_name,
                            platform=platform,
                            last_ip=str(d.get("last_ip") or "")[:64],
                            active_conns_json=str(d.get("active_conns_json") or "[]"),
                            sysinfo_reported=int(d.get("sysinfo_reported") or 0),
                            sysinfo_updated_at=int(d.get("sysinfo_updated_at") or 0),
                            last_heartbeat_at=int(d.get("last_heartbeat_at") or 0),
                            created_at=int(d.get("created_at") or now),
                            updated_at=int(d.get("updated_at") or now),
                        )
                    )
                    migrated_devs += 1

                existing_ud = sess.get(UserDevice, (admin.id, dev_id))
                if existing_ud is None:
                    alias = peer_aliases.get(dev_id) or str(d.get("hostname") or "")[:128]
                    sess.add(
                        UserDevice(
                            user_id=admin.id,
                            device_id=dev_id,
                            alias=alias,
                            bound_at=int(d.get("created_at") or now),
                            last_active_at=int(d.get("last_heartbeat_at") or now),
                        )
                    )
                    bound_devs += 1

            sess.commit()
            summary["migrated_devices"] = migrated_devs
            summary["bound_user_devices"] = bound_devs
    finally:
        db.close()

    return summary


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Idempotently migrate VibeRemote v1 SQLite vr.db to v2 multi-user database."
    )
    parser.add_argument(
        "--sqlite-path",
        required=True,
        type=Path,
        help="Path to the v1 SQLite vr.db file.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Inspect v1 database and print migration plan without writing to target DB.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    vr_env = os.environ.get("VR_ENV", "").strip().lower()
    if vr_env not in {"dev", "prod"}:
        print("Error: VR_ENV must be set strictly to 'dev' or 'prod'", file=sys.stderr)
        return 1
    database_url = os.environ.get("VR_DATABASE_URL", "").strip()
    admin_phones_raw = os.environ.get("VR_ADMIN_PHONES", "").strip()
    token_secret = os.environ.get("VR_TOKEN_SECRET", "").strip()
    enc_key_b64 = os.environ.get("VR_DATA_ENCRYPTION_KEY", "").strip()
    admin_max_devices = int(os.environ.get("VR_ADMIN_MAX_DEVICES", "32"))

    first_phone = next((p.strip() for p in admin_phones_raw.split(",") if p.strip()), "")
    if not first_phone:
        print("Error: VR_ADMIN_PHONES must specify at least one admin phone number", file=sys.stderr)
        return 1
    if not database_url or not token_secret or not enc_key_b64:
        print(
            "Error: VR_DATABASE_URL, VR_TOKEN_SECRET, and VR_DATA_ENCRYPTION_KEY are required",
            file=sys.stderr,
        )
        return 1

    try:
        key_bytes = decode_aes_key(enc_key_b64)
        summary = migrate_v1_to_v2(
            sqlite_path=args.sqlite_path,
            database_url=database_url,
            admin_phone=first_phone,
            token_secret=token_secret,
            data_encryption_key=key_bytes,
            admin_max_devices=admin_max_devices,
            vr_env=vr_env,
            dry_run=args.dry_run,
        )
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
