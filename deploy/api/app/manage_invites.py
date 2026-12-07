"""CLI utility to create, list, and revoke VibeRemote invite codes."""

from __future__ import annotations

import argparse
import os
import sys
import time

from sqlalchemy.exc import IntegrityError

from app.config import _validate_database_url
from app.db import Database
from app.security import format_invite_code, generate_invite_code, normalize_invite_code


def _open_db(database_url: str | None = None, vr_env: str | None = None) -> Database:
    env_val = (vr_env if vr_env is not None else os.environ.get("VR_ENV", "")).strip().lower()
    if env_val not in {"dev", "prod"}:
        raise ValueError("VR_ENV (or --env) must be set strictly to 'dev' or 'prod'")
    url = (database_url or os.environ.get("VR_DATABASE_URL", "")).strip()
    if not url:
        raise ValueError("VR_DATABASE_URL environment variable (or --database-url) is required")
    _validate_database_url(env_val, url)
    return Database(url, pool_size=1, max_overflow=0)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -m app.manage_invites",
        description="Manage VibeRemote invite codes.",
    )
    parser.add_argument(
        "--env",
        default=None,
        help="Target environment ('dev' or 'prod'; defaults to VR_ENV).",
    )
    parser.add_argument(
        "--database-url",
        default=None,
        help="Optional SQLAlchemy database URL override (defaults to VR_DATABASE_URL).",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_create = sub.add_parser("create", help="Generate one or more invite codes.")
    p_create.add_argument("--count", type=int, default=1, help="Number of codes to generate (1-100).")
    p_create.add_argument("--max-uses", type=int, default=1, help="Max redemptions per code (1-1000).")
    p_create.add_argument("--note", type=str, default="", help="Optional note (max 128 chars).")
    p_create.add_argument(
        "--expires-in-days",
        type=int,
        default=None,
        help="Optional expiration window in days.",
    )

    sub.add_parser("list", help="List all invite codes and their usage status.")

    p_revoke = sub.add_parser("revoke", help="Revoke an invite code immediately.")
    p_revoke.add_argument("code", type=str, help="Invite code to revoke (hyphens optional).")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        db = _open_db(args.database_url, args.env)
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    try:
        if args.command == "create":
            if not (1 <= args.count <= 100):
                print("Error: --count must be between 1 and 100", file=sys.stderr)
                return 2
            if not (1 <= args.max_uses <= 1000):
                print("Error: --max-uses must be between 1 and 1000", file=sys.stderr)
                return 2
            if args.expires_in_days is not None and not (1 <= args.expires_in_days <= 3650):
                print("Error: --expires-in-days must be between 1 and 3650", file=sys.stderr)
                return 2

            now = int(time.time())
            expires_at = (
                now + args.expires_in_days * 86400
                if args.expires_in_days is not None
                else None
            )
            note = args.note.strip()[:128]
            for _ in range(args.count):
                created = None
                for _attempt in range(5):
                    code = generate_invite_code(8)
                    try:
                        created = db.create_invite_code(
                            code=code,
                            max_uses=args.max_uses,
                            note=note,
                            created_by="cli",
                            expires_at=expires_at,
                        )
                        break
                    except IntegrityError:
                        continue
                if created is None:
                    print("Error: failed to generate unique invite code", file=sys.stderr)
                    return 1
                print(
                    f"{format_invite_code(created['code'])}  "
                    f"max_uses={created['max_uses']}  note={created['note']!r}"
                )
            return 0

        if args.command == "list":
            now = int(time.time())
            invites = db.list_invite_codes()
            if not invites:
                print("(no invite codes)")
                return 0
            for inv in invites:
                expired = inv["expires_at"] is not None and inv["expires_at"] <= now
                exhausted = inv["used_count"] >= inv["max_uses"]
                status = "active" if (not expired and not exhausted) else "inactive"
                print(
                    f"{format_invite_code(inv['code'])}  "
                    f"{inv['used_count']}/{inv['max_uses']}  "
                    f"status={status}  note={inv['note']!r}"
                )
            return 0

        if args.command == "revoke":
            norm = normalize_invite_code(args.code)
            if not norm:
                print("Error: invalid invite code", file=sys.stderr)
                return 2
            ok = db.revoke_invite_code(norm)
            if not ok:
                print(f"Error: invite code not found: {norm}", file=sys.stderr)
                return 1
            print(f"Revoked {format_invite_code(norm)}")
            return 0

        return 2
    finally:
        db.close()


if __name__ == "__main__":
    raise SystemExit(main())
