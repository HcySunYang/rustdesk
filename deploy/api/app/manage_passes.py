"""CLI utility to create, list, reissue, and revoke VibeRemote VIP access passes."""

from __future__ import annotations

import argparse
import os
import sys
import time

from sqlalchemy.exc import IntegrityError

from app.config import _is_placeholder, _validate_database_url
from app.db import (
    AccessPassAdminTargetError,
    AccessPassNotFoundError,
    AccountDisabledError,
    Database,
)
from app.security import (
    format_access_pass_code,
    generate_access_pass_code,
    hash_access_pass,
    mask_access_pass_code,
)


def _has_control_chars(value: str) -> bool:
    return any(ord(ch) < 32 or ord(ch) == 127 for ch in value)


def _open_db(database_url: str | None = None, vr_env: str | None = None) -> Database:
    env_val = (vr_env if vr_env is not None else os.environ.get("VR_ENV", "")).strip().lower()
    if env_val not in {"dev", "prod"}:
        raise ValueError("VR_ENV (or --env) must be set strictly to 'dev' or 'prod'")
    url = (database_url or os.environ.get("VR_DATABASE_URL", "")).strip()
    if not url:
        raise ValueError("VR_DATABASE_URL environment variable (or --database-url) is required")
    _validate_database_url(env_val, url)
    return Database(url, pool_size=1, max_overflow=0)


def _resolve_token_secret(token_secret: str | None = None) -> str:
    secret = (
        token_secret if token_secret is not None else os.environ.get("VR_TOKEN_SECRET", "")
    ).strip()
    if _is_placeholder(secret) or len(secret) < 32:
        raise ValueError(
            "VR_TOKEN_SECRET environment variable (or --token-secret) must be set, "
            "at least 32 characters, and not a placeholder"
        )
    return secret


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -m app.manage_passes",
        description="Manage VibeRemote VIP passwordless access passes.",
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
    parser.add_argument(
        "--token-secret",
        default=None,
        help="Optional token secret override (defaults to VR_TOKEN_SECRET).",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_create = sub.add_parser(
        "create", help="Create a new VIP account and issue a one-time access pass."
    )
    p_create.add_argument(
        "--display-name",
        type=str,
        required=True,
        help="Display name for the VIP user (1-24 chars).",
    )
    p_create.add_argument(
        "--max-uses",
        type=int,
        default=5,
        help="Max device activations for this pass (1-50, default 5).",
    )
    p_create.add_argument(
        "--max-devices",
        type=int,
        default=None,
        help="Max bound devices for the VIP account (1-32, default min(32, max(10, max_uses))).",
    )
    p_create.add_argument(
        "--expires-in-days",
        type=int,
        default=14,
        help="Validity period in days (1-365, default 14).",
    )
    p_create.add_argument(
        "--note",
        type=str,
        default="",
        help="Optional note (max 128 chars).",
    )

    sub.add_parser("list", help="List all VIP access passes and their usage status.")

    p_reissue = sub.add_parser(
        "reissue", help="Issue a fresh access pass for the same VIP account."
    )
    p_reissue.add_argument("pass_id", type=str, help="Existing access pass ID.")
    p_reissue.add_argument(
        "--max-uses",
        type=int,
        default=3,
        help="Max device activations for the new pass (1-50, default 3).",
    )
    p_reissue.add_argument(
        "--expires-in-days",
        type=int,
        default=14,
        help="Validity period in days (1-365, default 14).",
    )
    p_reissue.add_argument(
        "--note",
        type=str,
        default=None,
        help="Optional replacement note (defaults to previous pass note).",
    )
    p_reissue.add_argument(
        "--keep-previous",
        action="store_true",
        default=False,
        help="Do not revoke existing passes for this user.",
    )
    p_reissue.add_argument(
        "--reactivate-user",
        action="store_true",
        default=False,
        help="Reactivate the target user if currently disabled.",
    )

    p_revoke = sub.add_parser("revoke", help="Revoke an access pass immediately.")
    p_revoke.add_argument("pass_id", type=str, help="Access pass ID to revoke.")
    p_revoke.add_argument(
        "--revoke-sessions",
        action="store_true",
        default=False,
        help="Also revoke all passes & active sessions and disable the VIP user.",
    )

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        secret: str | None = None
        if args.command in {"create", "reissue"} or args.token_secret is not None:
            secret = _resolve_token_secret(args.token_secret)
        db = _open_db(args.database_url, args.env)
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    try:
        if args.command == "create":
            assert secret is not None
            display_name = args.display_name.strip()
            if not (1 <= len(display_name) <= 24) or _has_control_chars(display_name):
                print(
                    "Error: --display-name must be 1-24 characters without control characters",
                    file=sys.stderr,
                )
                return 2
            if not (1 <= args.max_uses <= 50):
                print("Error: --max-uses must be between 1 and 50", file=sys.stderr)
                return 2
            max_devices = (
                min(32, max(10, args.max_uses))
                if args.max_devices is None
                else args.max_devices
            )
            if not (1 <= max_devices <= 32):
                print("Error: --max-devices must be between 1 and 32", file=sys.stderr)
                return 2
            if not (1 <= args.expires_in_days <= 365):
                print("Error: --expires-in-days must be between 1 and 365", file=sys.stderr)
                return 2
            note = args.note.strip()
            if len(note) > 128 or _has_control_chars(note):
                print(
                    "Error: --note must be <= 128 characters without control characters",
                    file=sys.stderr,
                )
                return 2

            now = int(time.time())
            expires_at = now + args.expires_in_days * 86400
            created = None
            raw_code = ""
            for _attempt in range(5):
                raw_code = generate_access_pass_code()
                try:
                    created = db.create_vip_user_and_pass(
                        display_name=display_name,
                        pass_hash=hash_access_pass(raw_code, secret),
                        code_hint=mask_access_pass_code(raw_code),
                        max_uses=args.max_uses,
                        max_devices=max_devices,
                        expires_at=expires_at,
                        note=note,
                        created_by="cli",
                    )
                    break
                except IntegrityError:
                    continue

            if created is None:
                print("Error: failed to generate unique access pass", file=sys.stderr)
                return 1

            formatted = format_access_pass_code(raw_code)
            activate_url = f"viberemote://activate?code={formatted}"
            print(f"id={created['id']}")
            print(f"user_id={created['user_id']}")
            print(f"display_name={created['display_name']}")
            print(f"formatted_code={formatted}")
            print(f"activate_url={activate_url}")
            return 0

        if args.command == "list":
            passes = db.list_access_passes()
            if not passes:
                print("(no access passes)")
                return 0
            for item in passes:
                status = (
                    "active"
                    if item["is_active"]
                    else (
                        "revoked"
                        if item["revoked"]
                        else (
                            "expired"
                            if item["expired"]
                            else ("exhausted" if item["remaining_uses"] == 0 else item["user_status"])
                        )
                    )
                )
                print(
                    f"{item['id']}  user={item['user_id']}  "
                    f"name={item['display_name']!r}  hint={item['code_hint']}  "
                    f"uses={item['used_count']}/{item['max_uses']}  "
                    f"devices={item['bound_devices_count']}/{item['max_devices']}  "
                    f"sessions={item['active_sessions_count']}  "
                    f"status={status}  note={item['note']!r}"
                )
            return 0

        if args.command == "reissue":
            assert secret is not None
            if not (1 <= args.max_uses <= 50):
                print("Error: --max-uses must be between 1 and 50", file=sys.stderr)
                return 2
            if not (1 <= args.expires_in_days <= 365):
                print("Error: --expires-in-days must be between 1 and 365", file=sys.stderr)
                return 2
            note: str | None = None
            if args.note is not None:
                cleaned_note = args.note.strip()
                if len(cleaned_note) > 128 or _has_control_chars(cleaned_note):
                    print(
                        "Error: --note must be <= 128 characters without control characters",
                        file=sys.stderr,
                    )
                    return 2
                note = cleaned_note

            now = int(time.time())
            expires_at = now + args.expires_in_days * 86400
            created = None
            raw_code = ""
            for _attempt in range(5):
                raw_code = generate_access_pass_code()
                try:
                    created = db.reissue_access_pass(
                        args.pass_id,
                        new_pass_hash=hash_access_pass(raw_code, secret),
                        new_code_hint=mask_access_pass_code(raw_code),
                        max_uses=args.max_uses,
                        expires_at=expires_at,
                        note=note,
                        created_by="cli",
                        revoke_previous=not args.keep_previous,
                        reactivate_user=args.reactivate_user,
                    )
                    break
                except IntegrityError:
                    continue
                except AccessPassNotFoundError:
                    print(f"Error: access pass not found: {args.pass_id}", file=sys.stderr)
                    return 1
                except AccountDisabledError:
                    print(
                        "Error: target account is disabled (pass --reactivate-user to re-enable)",
                        file=sys.stderr,
                    )
                    return 1
                except AccessPassAdminTargetError:
                    print("Error: cannot reissue access pass for admin account", file=sys.stderr)
                    return 1

            if created is None:
                print("Error: failed to generate unique access pass", file=sys.stderr)
                return 1

            formatted = format_access_pass_code(raw_code)
            activate_url = f"viberemote://activate?code={formatted}"
            print(f"id={created['id']}")
            print(f"user_id={created['user_id']}")
            print(f"display_name={created['display_name']}")
            print(f"formatted_code={formatted}")
            print(f"activate_url={activate_url}")
            return 0

        if args.command == "revoke":
            try:
                found, _user_id, revoked_sessions = db.revoke_access_pass(
                    args.pass_id,
                    revoke_sessions=args.revoke_sessions,
                )
            except AccessPassAdminTargetError:
                print("Error: cannot revoke admin sessions via access pass CLI", file=sys.stderr)
                return 1
            if not found:
                print(f"Error: access pass not found: {args.pass_id}", file=sys.stderr)
                return 1
            print(f"Revoked {args.pass_id} (revoked_sessions={revoked_sessions})")
            return 0

        return 2
    finally:
        db.close()


if __name__ == "__main__":
    raise SystemExit(main())
