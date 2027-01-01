"""SQLAlchemy 2.0 persistence layer for VibeRemote v2 (PostgreSQL 18 + SQLite)."""

from __future__ import annotations

import hmac
import json
import os
import secrets
import time
import uuid
from pathlib import Path
from typing import Any, Callable, Iterable

import sqlalchemy as sa
from sqlalchemy import and_, delete, event, func, inspect, or_, select, update
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.engine import Engine, make_url
from sqlalchemy.exc import IntegrityError, SQLAlchemyError
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.models import (
    REQUIRED_TABLES,
    AccessPass,
    AddressBook,
    Base,
    ConnectTicket,
    Device,
    DeviceCover,
    InviteCode,
    SmsAuditLog,
    User,
    UserDevice,
    UserSession,
)

STALE_DEVICE_EVICTION_SECONDS = 30 * 86400
MAX_CONNECT_TICKETS_PER_USER = 64
MAX_REMOTE_SESSIONS_ITEMS = 16
MAX_REMOTE_SESSION_SCAN_ITEMS = 64
MAX_REMOTE_SESSION_PEER_ID_LEN = 64
MAX_REMOTE_SESSION_PEER_NAME_LEN = 64
MAX_REMOTE_SESSION_PLATFORM_LEN = 32
PENDING_DISCONNECT_TTL_SECONDS = 30
MAX_DEVICE_COVER_BYTES = 131_072
VALID_COVER_SOURCES = frozenset({"auto", "custom"})
ALLOWED_COVER_CONTENT_TYPES = frozenset({"image/jpeg", "image/webp", "image/png"})
_MAX_I32 = 2_147_483_647
_MAX_UNIX_TS = 9_999_999_999
AVATAR_COLORS = ("orbit", "aurora", "prism", "nebula", "cobalt", "jade")


def detect_cover_image_content_type(data: bytes) -> str | None:
    """Inspect magic bytes and return normalized MIME type for JPEG/WebP/PNG, else None."""
    if not data:
        return None
    if len(data) >= 3 and data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if len(data) >= 8 and data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return None


class DeviceLimitExceededError(Exception):
    """Raised when global device telemetry table is full and no stale row can be evicted."""


class AccountDisabledError(Exception):
    """Raised when a disabled user attempts to log in."""


class RegistrationClosedError(Exception):
    """Raised when new signup is attempted while registration_mode == 'closed'."""


class InviteRequiredError(Exception):
    """Raised when new signup is attempted in invite mode without an invite code."""


class InvalidInviteError(Exception):
    """Raised when an invite code is missing, exhausted, revoked, or expired."""


class DeviceQuotaExceededError(Exception):
    """Raised when a user attempts to bind more devices than user.max_devices."""


class PhoneAlreadyRegisteredError(Exception):
    """Raised when rebinding to a phone number already owned by another account."""


class DeviceOwnershipMismatchError(Exception):
    """Raised when a device_id is presented with a missing or mismatched hardware device_uuid."""


class DeviceNotBoundError(Exception):
    """Raised when a user attempts to operate on a device not bound to their account."""


class AccessPassNotFoundError(Exception):
    """Raised when an access pass or its target user does not exist."""


class AccessPassInvalidError(Exception):
    """Raised when an access pass is missing, revoked, disabled, or targets an invalid user."""


class AccessPassExpiredError(Exception):
    """Raised when an access pass has passed its expiration timestamp."""


class AccessPassExhaustedError(Exception):
    """Raised when an access pass has reached its maximum redemption count."""


class AccessPassAdminTargetError(Exception):
    """Raised when an access pass operation attempts to target an admin account."""


def normalize_platform(os_str: str) -> str:
    """Map RustDesk sysinfo `os` string to Flutter `kPeerPlatform*` constants."""
    raw = (os_str or "").strip()
    if not raw:
        return ""
    head = raw.split(" / ", 1)[0].strip().lower()
    lower = raw.lower()
    if head in {"macos", "mac os", "darwin"} or "macos" in lower or "mac os" in lower:
        return "Mac OS"
    if head in {"ios", "ipados"} or "ipados" in lower or head.startswith("ios"):
        return "iOS"
    if head == "windows" or "windows" in lower:
        return "Windows"
    if head == "android" or "android" in lower:
        return "Android"
    if head == "linux" or "linux" in lower:
        return "Linux"
    return ""


def _pick_avatar_color(user_id: str) -> str:
    idx = sum(ord(ch) for ch in user_id) % len(AVATAR_COLORS)
    return AVATAR_COLORS[idx]


def _user_to_dict(user: User) -> dict[str, Any]:
    return {
        "id": user.id,
        "username": user.username,
        "display_name": user.display_name,
        "avatar_color": user.avatar_color,
        "phone_e164_enc": user.phone_e164_enc,
        "phone_hmac": user.phone_hmac,
        "phone_masked": user.phone_masked,
        "role": user.role,
        "status": user.status,
        "max_devices": int(user.max_devices),
        "allow_passwordless": bool(user.allow_passwordless),
        "onboarding_done": bool(user.onboarding_done),
        "created_at": int(user.created_at),
        "updated_at": int(user.updated_at),
        "deleted_at": int(user.deleted_at) if user.deleted_at is not None else None,
    }


def _session_to_dict(sess: UserSession) -> dict[str, Any]:
    return {
        "token_hash": sess.token_hash,
        "user_id": sess.user_id,
        "device_id": sess.device_id,
        "device_uuid": sess.device_uuid,
        "device_name": sess.device_name,
        "os": sess.os,
        "app_version": sess.app_version,
        "client_ip": sess.client_ip,
        "created_at": int(sess.created_at),
        "last_seen_at": int(sess.last_seen_at),
        "expires_at": int(sess.expires_at),
        "revoked_at": int(sess.revoked_at) if sess.revoked_at is not None else None,
    }


def _clean_session_str(value: Any, max_len: int) -> str:
    if not isinstance(value, str):
        return ""
    bounded = value[: max_len * 4]
    cleaned = "".join(ch for ch in bounded if ord(ch) >= 32 and ord(ch) != 127).strip()
    return cleaned[:max_len]


def _is_valid_conn_id(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and 0 <= value <= _MAX_I32


def sanitize_remote_sessions(raw: Any) -> list[dict[str, Any]]:
    """Validate and sanitize optional heartbeat `remote_sessions` with strict field whitelist."""
    if not isinstance(raw, list):
        return []
    cleaned: list[dict[str, Any]] = []
    seen_conn_ids: set[int] = set()
    for entry in raw[:MAX_REMOTE_SESSION_SCAN_ITEMS]:
        if len(cleaned) >= MAX_REMOTE_SESSIONS_ITEMS:
            break
        if not isinstance(entry, dict):
            continue
        raw_cid = entry.get("conn_id")
        if not _is_valid_conn_id(raw_cid):
            continue
        conn_id = int(raw_cid)
        if conn_id in seen_conn_ids:
            continue
        seen_conn_ids.add(conn_id)

        raw_privacy = entry.get("privacy_mode")
        privacy_mode = raw_privacy if isinstance(raw_privacy, bool) else False

        raw_ts = entry.get("connected_at")
        if isinstance(raw_ts, int) and not isinstance(raw_ts, bool) and 0 <= raw_ts <= _MAX_UNIX_TS:
            connected_at = int(raw_ts)
        else:
            connected_at = 0

        cleaned.append(
            {
                "conn_id": conn_id,
                "peer_id": _clean_session_str(entry.get("peer_id"), MAX_REMOTE_SESSION_PEER_ID_LEN),
                "peer_name": _clean_session_str(
                    entry.get("peer_name"), MAX_REMOTE_SESSION_PEER_NAME_LEN
                ),
                "platform": _clean_session_str(
                    entry.get("platform"), MAX_REMOTE_SESSION_PLATFORM_LEN
                ),
                "privacy_mode": privacy_mode,
                "connected_at": connected_at,
            }
        )
    return cleaned


def _parse_remote_sessions_json(raw: str | None) -> list[dict[str, Any]]:
    if not raw or raw == "[]":
        return []
    try:
        parsed = json.loads(raw)
    except (TypeError, ValueError):
        return []
    return sanitize_remote_sessions(parsed)


def _parse_pending_disconnect_json(raw: str | None, now: int) -> tuple[bool, list[int]] | None:
    """Parse `pending_disconnect_json` and return `(disconnect_all, conn_ids)` if unexpired."""
    if not raw or raw == "{}":
        return None
    try:
        parsed = json.loads(raw)
    except (TypeError, ValueError):
        return None
    if not isinstance(parsed, dict) or not parsed:
        return None
    expires_at = parsed.get("expires_at")
    if not isinstance(expires_at, int) or isinstance(expires_at, bool) or expires_at <= now:
        return None
    raw_disconnect_all = parsed.get("disconnect_all")
    disconnect_all = raw_disconnect_all if isinstance(raw_disconnect_all, bool) else False
    raw_conn_ids = parsed.get("conn_ids")
    conn_ids: list[int] = []
    if isinstance(raw_conn_ids, list):
        for entry in raw_conn_ids[:MAX_REMOTE_SESSION_SCAN_ITEMS]:
            if _is_valid_conn_id(entry):
                conn_ids.append(int(entry))
    return disconnect_all, sorted(set(conn_ids))


def _device_to_dict(dev: Device) -> dict[str, Any]:
    try:
        conns = json.loads(dev.active_conns_json or "[]")
        if not isinstance(conns, list):
            conns = []
    except (TypeError, ValueError):
        conns = []
    return {
        "id": dev.id,
        "uuid": dev.uuid,
        "version": dev.version,
        "hostname": dev.hostname,
        "os_username": dev.os_username,
        "username": dev.os_username,
        "cpu": dev.cpu,
        "memory": dev.memory,
        "os": dev.os,
        "platform": dev.platform,
        "last_ip": dev.last_ip,
        "active_conns": [int(c) for c in conns if isinstance(c, int) and not isinstance(c, bool)],
        "remote_sessions": _parse_remote_sessions_json(dev.remote_sessions_json),
        "sysinfo_reported": int(dev.sysinfo_reported),
        "sysinfo_updated_at": int(dev.sysinfo_updated_at),
        "last_heartbeat_at": int(dev.last_heartbeat_at),
        "created_at": int(dev.created_at),
        "updated_at": int(dev.updated_at),
    }


def _invite_to_dict(inv: InviteCode) -> dict[str, Any]:
    return {
        "code": inv.code,
        "max_uses": int(inv.max_uses),
        "used_count": int(inv.used_count),
        "note": inv.note,
        "created_by": inv.created_by,
        "expires_at": int(inv.expires_at) if inv.expires_at is not None else None,
        "created_at": int(inv.created_at),
    }


def _access_pass_to_dict(
    ap: AccessPass,
    user: User,
    *,
    bound_devices_count: int,
    active_sessions_count: int,
    now: int,
) -> dict[str, Any]:
    max_uses = int(ap.max_uses)
    used_count = int(ap.used_count)
    remaining_uses = max(0, max_uses - used_count)
    revoked = ap.revoked_at is not None
    expired = int(ap.expires_at) <= now
    is_active = (
        not revoked
        and not expired
        and remaining_uses > 0
        and user.status == "active"
        and user.deleted_at is None
    )
    return {
        "id": ap.id,
        "user_id": ap.user_id,
        "display_name": user.display_name,
        "code_hint": ap.code_hint,
        "max_uses": max_uses,
        "used_count": used_count,
        "remaining_uses": remaining_uses,
        "max_devices": int(user.max_devices),
        "bound_devices_count": int(bound_devices_count),
        "active_sessions_count": int(active_sessions_count),
        "user_status": user.status,
        "note": ap.note,
        "created_at": int(ap.created_at),
        "expires_at": int(ap.expires_at),
        "revoked": revoked,
        "expired": expired,
        "is_active": is_active,
    }


def create_db_engine(
    database_url: str,
    *,
    pool_size: int = 3,
    max_overflow: int = 2,
) -> tuple[Engine, bool]:
    """Create a SQLAlchemy 2.0 Engine configured for PostgreSQL 18 or SQLite."""
    url = make_url(database_url)
    is_sqlite = url.drivername.startswith("sqlite")

    if is_sqlite:
        raw_db = (url.database or "").strip()
        is_memory = raw_db in {"", ":memory:"}
        if not is_memory:
            db_file = Path(raw_db)
            db_file.parent.mkdir(parents=True, exist_ok=True)
            engine = sa.create_engine(
                database_url,
                connect_args={"check_same_thread": False},
                future=True,
            )
        else:
            engine = sa.create_engine(
                database_url,
                connect_args={"check_same_thread": False},
                poolclass=StaticPool,
                future=True,
            )

        @event.listens_for(engine, "connect")
        def _set_sqlite_pragmas(dbapi_conn, _conn_record):
            cursor = dbapi_conn.cursor()
            cursor.execute("PRAGMA foreign_keys = ON;")
            cursor.execute("PRAGMA busy_timeout = 5000;")
            if not is_memory:
                cursor.execute("PRAGMA journal_mode = WAL;")
                cursor.execute("PRAGMA synchronous = NORMAL;")
            cursor.close()

        if not is_memory and os.path.exists(raw_db):
            try:
                os.chmod(raw_db, 0o600)
            except OSError:
                pass
        return engine, True

    if url.drivername.startswith("postgresql"):
        engine = sa.create_engine(
            database_url,
            pool_size=pool_size,
            max_overflow=max_overflow,
            pool_timeout=5,
            pool_pre_ping=True,
            pool_recycle=1800,
            connect_args={
                "connect_timeout": 5,
                "options": "-c statement_timeout=5000",
            },
            future=True,
        )
        return engine, False

    engine = sa.create_engine(
        database_url,
        pool_size=pool_size,
        max_overflow=max_overflow,
        pool_timeout=5,
        pool_pre_ping=True,
        pool_recycle=1800,
        future=True,
    )
    return engine, False


class Database:
    """SQLAlchemy 2.0 repository layer compatible with PostgreSQL 18 and SQLite."""

    def __init__(
        self,
        database_url: str,
        *,
        pool_size: int = 3,
        max_overflow: int = 2,
        max_devices: int = 50000,
        time_fn: Callable[[], float] | None = None,
        auto_create_tables: bool | None = None,
    ) -> None:
        self._database_url = database_url
        self._max_devices = max_devices
        self._time_fn = time.time if time_fn is None else time_fn
        self._engine, self._is_sqlite = create_db_engine(
            database_url,
            pool_size=pool_size,
            max_overflow=max_overflow,
        )
        self._session_factory = sessionmaker(
            bind=self._engine,
            expire_on_commit=False,
            class_=Session,
        )
        should_create = self._is_sqlite if auto_create_tables is None else auto_create_tables
        if should_create:
            Base.metadata.create_all(self._engine)
            if self._is_sqlite:
                url = make_url(database_url)
                raw_db = (url.database or "").strip()
                if raw_db and raw_db != ":memory:" and os.path.exists(raw_db):
                    try:
                        os.chmod(raw_db, 0o600)
                    except OSError:
                        pass

    @property
    def engine(self) -> Engine:
        return self._engine

    @property
    def is_sqlite(self) -> bool:
        return self._is_sqlite

    def now(self) -> int:
        return int(self._time_fn())

    def close(self) -> None:
        self._engine.dispose()

    def _upsert_stmt(self, model_cls: type[Base]):
        return sqlite_insert(model_cls) if self._is_sqlite else pg_insert(model_cls)

    def check_ready(self) -> bool:
        try:
            with self._engine.connect() as conn:
                val = conn.execute(sa.text("SELECT 1")).scalar()
                if val != 1:
                    return False
                tables = set(inspect(conn).get_table_names())
                return REQUIRED_TABLES.issubset(tables)
        except SQLAlchemyError:
            return False

    # ------------------------------------------------------------------
    # Users & SMS Login / Registration
    # ------------------------------------------------------------------
    def get_user_by_id(self, user_id: str) -> dict[str, Any] | None:
        with self._session_factory() as db_sess:
            user = db_sess.get(User, user_id)
            return _user_to_dict(user) if user is not None else None

    def get_user_by_phone_hmac(self, phone_hmac: str) -> dict[str, Any] | None:
        with self._session_factory() as db_sess:
            user = db_sess.scalar(select(User).where(User.phone_hmac == phone_hmac))
            return _user_to_dict(user) if user is not None else None

    def _verify_or_anchor_device_uuid(
        self,
        db_sess: Session,
        *,
        device_id: str,
        device_uuid: str,
        now: int,
        create_anchor: bool = True,
    ) -> bool:
        """Verify hardware `device_uuid` matches existing `devices.uuid`, or anchor it on first sight."""
        clean_id = device_id.strip()
        clean_uuid = device_uuid.strip()
        if not clean_id or not clean_uuid:
            return False

        existing_dev = db_sess.get(Device, clean_id)
        if existing_dev is not None:
            if existing_dev.uuid:
                return hmac.compare_digest(existing_dev.uuid, clean_uuid)
            existing_dev.uuid = clean_uuid
            existing_dev.updated_at = now
            return True

        if create_anchor:
            try:
                self._ensure_device_slot(db_sess, clean_id, now)
                db_sess.add(
                    Device(
                        id=clean_id,
                        uuid=clean_uuid,
                        version="",
                        hostname="",
                        os_username="",
                        cpu="",
                        memory="",
                        os="",
                        platform="",
                        last_ip="",
                        active_conns_json="[]",
                        remote_sessions_json="[]",
                        pending_disconnect_json="{}",
                        sysinfo_reported=0,
                        sysinfo_updated_at=0,
                        last_heartbeat_at=0,
                        created_at=now,
                        updated_at=now,
                    )
                )
            except DeviceLimitExceededError:
                pass
        return True

    def _bind_device_and_issue_session(
        self,
        db_sess: Session,
        user: User,
        *,
        now: int,
        token_hash: str,
        expires_at: int,
        device_id: str,
        device_uuid: str,
        device_name: str,
        os_name: str,
        app_version: str,
        client_ip: str,
    ) -> tuple[bool, bool, int]:
        """Bind device (respecting hardware UUID ownership & max_devices quota) and insert UserSession."""
        db_sess.execute(delete(UserSession).where(UserSession.expires_at <= now))

        device_bound = False
        device_quota_exceeded = False
        session_device_id = ""
        bound_count = int(
            db_sess.scalar(
                select(func.count()).select_from(UserDevice).where(UserDevice.user_id == user.id)
            )
            or 0
        )
        if device_id and device_uuid:
            ownership_ok = self._verify_or_anchor_device_uuid(
                db_sess,
                device_id=device_id,
                device_uuid=device_uuid,
                now=now,
                create_anchor=True,
            )
            if ownership_ok:
                session_device_id = device_id
                existing_ud = db_sess.get(UserDevice, (user.id, device_id))
                if existing_ud is not None:
                    existing_ud.last_active_at = now
                    device_bound = True
                elif bound_count < user.max_devices:
                    db_sess.add(
                        UserDevice(
                            user_id=user.id,
                            device_id=device_id,
                            alias=device_name,
                            bound_at=now,
                            last_active_at=now,
                        )
                    )
                    bound_count += 1
                    device_bound = True
                else:
                    device_quota_exceeded = True

        db_sess.add(
            UserSession(
                token_hash=token_hash,
                user_id=user.id,
                device_id=session_device_id,
                device_uuid=device_uuid,
                device_name=device_name,
                os=os_name,
                app_version=app_version,
                client_ip=client_ip,
                created_at=now,
                last_seen_at=now,
                expires_at=expires_at,
                revoked_at=None,
            )
        )
        return device_bound, device_quota_exceeded, bound_count

    def login_or_register_user(
        self,
        *,
        phone_hmac: str,
        phone_e164_enc: str,
        phone_masked: str,
        phone_last4: str,
        is_admin: bool,
        registration_mode: str,
        invite_code: str,
        default_max_devices: int,
        admin_max_devices: int,
        token_hash: str,
        token_ttl_seconds: int,
        device_id: str,
        device_uuid: str,
        device_name: str,
        os_name: str,
        app_version: str,
        client_ip: str,
    ) -> tuple[dict[str, Any], bool, bool, bool, int]:
        """Atomically authenticate or register a user, consume invite if needed, bind device, and issue session.

        Returns `(user_dict, is_new_user, device_bound, device_quota_exceeded, bound_count)`.
        """
        now = self.now()
        expires_at = now + token_ttl_seconds

        def _bind_and_issue(db_sess: Session, user: User) -> tuple[bool, bool, int]:
            return self._bind_device_and_issue_session(
                db_sess,
                user,
                now=now,
                token_hash=token_hash,
                expires_at=expires_at,
                device_id=device_id,
                device_uuid=device_uuid,
                device_name=device_name,
                os_name=os_name,
                app_version=app_version,
                client_ip=client_ip,
            )

        with self._session_factory() as db_sess:
            user = db_sess.scalar(select(User).where(User.phone_hmac == phone_hmac))
            if user is not None:
                if user.status == "disabled":
                    raise AccountDisabledError("Account is disabled")
                if user.status != "active":
                    raise AccountDisabledError("Account is not active")
                target_role = "admin" if is_admin else "user"
                target_max_devices = admin_max_devices if is_admin else default_max_devices
                if user.role != target_role or user.max_devices != target_max_devices:
                    user.role = target_role
                    user.max_devices = target_max_devices
                    user.updated_at = now
                device_bound, quota_exceeded, bound_count = _bind_and_issue(db_sess, user)
                db_sess.commit()
                return _user_to_dict(user), False, device_bound, quota_exceeded, bound_count

            # New user registration path
            if not is_admin:
                if registration_mode == "closed":
                    raise RegistrationClosedError("Registration is currently closed")
                if registration_mode == "invite":
                    if not invite_code:
                        raise InviteRequiredError("Invite code is required for new accounts")
                    res = db_sess.execute(
                        update(InviteCode)
                        .where(
                            and_(
                                InviteCode.code == invite_code,
                                InviteCode.used_count < InviteCode.max_uses,
                                or_(
                                    InviteCode.expires_at.is_(None),
                                    InviteCode.expires_at > now,
                                ),
                            )
                        )
                        .values(used_count=InviteCode.used_count + 1)
                    )
                    if res.rowcount != 1:
                        db_sess.rollback()
                        raise InvalidInviteError("Invite code is invalid, expired, or exhausted")

            user_id = f"vr_u_{secrets.token_hex(12)}"
            username = f"u_{secrets.token_hex(6)}"
            role = "admin" if is_admin else "user"
            max_dev = admin_max_devices if is_admin else default_max_devices
            new_user = User(
                id=user_id,
                username=username,
                display_name=f"Vibe_{phone_last4}",
                avatar_color=_pick_avatar_color(user_id),
                phone_e164_enc=phone_e164_enc,
                phone_hmac=phone_hmac,
                phone_masked=phone_masked,
                role=role,
                status="active",
                max_devices=max_dev,
                allow_passwordless=True,
                onboarding_done=False,
                created_at=now,
                updated_at=now,
                deleted_at=None,
            )
            db_sess.add(new_user)
            try:
                db_sess.flush()
            except IntegrityError:
                # Concurrent first-time signup race on UNIQUE(phone_hmac):
                # roll back (undoing any invite increment) and log into the existing row.
                db_sess.rollback()
                existing = db_sess.scalar(select(User).where(User.phone_hmac == phone_hmac))
                if existing is None:
                    raise
                if existing.status != "active":
                    raise AccountDisabledError("Account is disabled")
                target_role = "admin" if is_admin else "user"
                target_max_devices = admin_max_devices if is_admin else default_max_devices
                if existing.role != target_role or existing.max_devices != target_max_devices:
                    existing.role = target_role
                    existing.max_devices = target_max_devices
                    existing.updated_at = now
                device_bound, quota_exceeded, bound_count = _bind_and_issue(db_sess, existing)
                db_sess.commit()
                return _user_to_dict(existing), False, device_bound, quota_exceeded, bound_count

            device_bound, quota_exceeded, bound_count = _bind_and_issue(db_sess, new_user)
            db_sess.commit()
            return _user_to_dict(new_user), True, device_bound, quota_exceeded, bound_count

    def update_user_profile(
        self,
        user_id: str,
        *,
        display_name: str | None = None,
        allow_passwordless: bool | None = None,
        onboarding_done: bool | None = None,
        avatar_color: str | None = None,
        current_device_id: str = "",
        device_alias: str | None = None,
    ) -> dict[str, Any] | None:
        now = self.now()
        with self._session_factory() as db_sess:
            user = db_sess.get(User, user_id)
            if user is None or user.status != "active":
                return None
            changed = False
            if display_name is not None:
                user.display_name = display_name
                changed = True
            if allow_passwordless is not None:
                user.allow_passwordless = allow_passwordless
                changed = True
            if onboarding_done is not None:
                user.onboarding_done = onboarding_done
                changed = True
            if avatar_color is not None:
                user.avatar_color = avatar_color
                changed = True
            if changed:
                user.updated_at = now

            if device_alias is not None and current_device_id:
                ud = db_sess.get(UserDevice, (user_id, current_device_id))
                if ud is not None:
                    ud.alias = device_alias
                    ud.last_active_at = now

            db_sess.commit()
            return _user_to_dict(user)

    def update_user_phone(
        self,
        user_id: str,
        *,
        phone_e164_enc: str,
        phone_hmac: str,
        phone_masked: str,
        is_new_phone_admin: bool = False,
        default_max_devices: int = 5,
        admin_max_devices: int = 32,
        revoke_other_token_hash: str | None = None,
    ) -> dict[str, Any]:
        now = self.now()
        with self._session_factory() as db_sess:
            existing = db_sess.scalar(
                select(User).where(and_(User.phone_hmac == phone_hmac, User.id != user_id))
            )
            if existing is not None:
                raise PhoneAlreadyRegisteredError("Phone number is already registered")

            user = db_sess.get(User, user_id)
            if user is None or user.status != "active":
                raise AccountDisabledError("User not active")

            user.phone_e164_enc = phone_e164_enc
            user.phone_hmac = phone_hmac
            user.phone_masked = phone_masked
            user.role = "admin" if is_new_phone_admin else "user"
            user.max_devices = admin_max_devices if is_new_phone_admin else default_max_devices
            user.updated_at = now

            if revoke_other_token_hash is not None:
                db_sess.execute(
                    update(UserSession)
                    .where(
                        and_(
                            UserSession.user_id == user_id,
                            UserSession.token_hash != revoke_other_token_hash,
                            UserSession.revoked_at.is_(None),
                        )
                    )
                    .values(revoked_at=now)
                )
                db_sess.execute(delete(ConnectTicket).where(ConnectTicket.user_id == user_id))

            try:
                db_sess.commit()
            except IntegrityError as exc:
                db_sess.rollback()
                raise PhoneAlreadyRegisteredError("Phone number is already registered") from exc
            return _user_to_dict(user)

    def delete_user_account(self, user_id: str) -> bool:
        now = self.now()
        with self._session_factory() as db_sess:
            user = db_sess.get(User, user_id)
            if user is None or user.status == "deleted":
                return False

            bound_device_ids = list(
                db_sess.scalars(
                    select(UserDevice.device_id).where(UserDevice.user_id == user_id)
                ).all()
            )
            db_sess.execute(
                update(UserSession)
                .where(and_(UserSession.user_id == user_id, UserSession.revoked_at.is_(None)))
                .values(revoked_at=now)
            )
            db_sess.execute(delete(UserDevice).where(UserDevice.user_id == user_id))
            db_sess.execute(delete(AddressBook).where(AddressBook.user_id == user_id))
            db_sess.execute(delete(ConnectTicket).where(ConnectTicket.user_id == user_id))
            self._cleanup_orphan_device_covers(db_sess, bound_device_ids)

            user.status = "deleted"
            user.phone_e164_enc = None
            user.phone_hmac = None
            user.phone_masked = ""
            user.display_name = "已注销用户"
            user.deleted_at = now
            user.updated_at = now

            db_sess.commit()
            return True

    # ------------------------------------------------------------------
    # Sessions
    # ------------------------------------------------------------------
    def get_valid_session_with_user(
        self, token_hash: str
    ) -> tuple[dict[str, Any], dict[str, Any]] | None:
        now = self.now()
        with self._session_factory() as db_sess:
            sess = db_sess.get(UserSession, token_hash)
            if sess is None or sess.revoked_at is not None or sess.expires_at <= now:
                return None
            user = db_sess.get(User, sess.user_id)
            if user is None or user.status != "active":
                return None
            if now - int(sess.last_seen_at) >= 30:
                sess.last_seen_at = now
                if sess.device_id:
                    ud = db_sess.get(UserDevice, (user.id, sess.device_id))
                    if ud is not None:
                        ud.last_active_at = now
                db_sess.commit()
            return _session_to_dict(sess), _user_to_dict(user)

    def revoke_session(self, token_hash: str) -> bool:
        now = self.now()
        with self._session_factory() as db_sess:
            res = db_sess.execute(
                update(UserSession)
                .where(and_(UserSession.token_hash == token_hash, UserSession.revoked_at.is_(None)))
                .values(revoked_at=now)
            )
            db_sess.commit()
            return res.rowcount > 0

    def revoke_other_sessions(self, user_id: str, keep_token_hash: str) -> int:
        now = self.now()
        with self._session_factory() as db_sess:
            res = db_sess.execute(
                update(UserSession)
                .where(
                    and_(
                        UserSession.user_id == user_id,
                        UserSession.token_hash != keep_token_hash,
                        UserSession.revoked_at.is_(None),
                    )
                )
                .values(revoked_at=now)
            )
            db_sess.execute(delete(ConnectTicket).where(ConnectTicket.user_id == user_id))
            db_sess.commit()
            return int(res.rowcount or 0)

    def backfill_session_device_id(
        self,
        token_hash: str,
        device_id: str,
        *,
        device_uuid: str = "",
    ) -> bool:
        if not device_id:
            return False
        now = self.now()
        with self._session_factory() as db_sess:
            sess = db_sess.get(UserSession, token_hash)
            if sess is None or sess.revoked_at is not None or sess.device_id != "":
                return False
            effective_uuid = (device_uuid or sess.device_uuid or "").strip()
            if not self._verify_or_anchor_device_uuid(
                db_sess,
                device_id=device_id,
                device_uuid=effective_uuid,
                now=now,
                create_anchor=True,
            ):
                return False
            sess.device_id = device_id
            if not sess.device_uuid:
                sess.device_uuid = effective_uuid
            db_sess.commit()
            return True

    def has_active_session_for_device(self, user_id: str, device_id: str) -> bool:
        now = self.now()
        with self._session_factory() as db_sess:
            row = db_sess.scalar(
                select(UserSession.token_hash)
                .where(
                    and_(
                        UserSession.user_id == user_id,
                        UserSession.device_id == device_id,
                        UserSession.revoked_at.is_(None),
                        UserSession.expires_at > now,
                    )
                )
                .limit(1)
            )
            return row is not None

    # ------------------------------------------------------------------
    # Multi-Tenant User Devices
    # ------------------------------------------------------------------
    def count_user_devices(self, user_id: str) -> int:
        with self._session_factory() as db_sess:
            return int(
                db_sess.scalar(
                    select(func.count()).select_from(UserDevice).where(UserDevice.user_id == user_id)
                )
                or 0
            )

    def get_user_devices_map(self, user_id: str) -> dict[str, dict[str, Any]]:
        with self._session_factory() as db_sess:
            rows = db_sess.scalars(
                select(UserDevice).where(UserDevice.user_id == user_id)
            ).all()
            return {
                r.device_id: {
                    "user_id": r.user_id,
                    "device_id": r.device_id,
                    "alias": r.alias,
                    "bound_at": int(r.bound_at),
                    "last_active_at": int(r.last_active_at),
                }
                for r in rows
            }

    def bind_user_device(
        self,
        user_id: str,
        device_id: str,
        *,
        device_uuid: str = "",
        alias: str = "",
    ) -> tuple[int, int]:
        """Bind `device_id` to `user_id` respecting `user.max_devices` & hardware UUID ownership."""
        now = self.now()
        with self._session_factory() as db_sess:
            user = db_sess.get(User, user_id)
            if user is None or user.status != "active":
                raise AccountDisabledError("User not active")

            if not self._verify_or_anchor_device_uuid(
                db_sess,
                device_id=device_id,
                device_uuid=device_uuid,
                now=now,
                create_anchor=True,
            ):
                raise DeviceOwnershipMismatchError("Device ownership mismatch")

            existing = db_sess.get(UserDevice, (user_id, device_id))
            bound_count = int(
                db_sess.scalar(
                    select(func.count()).select_from(UserDevice).where(UserDevice.user_id == user_id)
                )
                or 0
            )
            if existing is not None:
                if alias:
                    existing.alias = alias
                existing.last_active_at = now
                db_sess.commit()
                return bound_count, int(user.max_devices)

            if bound_count >= user.max_devices:
                raise DeviceQuotaExceededError("Device quota exceeded")

            db_sess.add(
                UserDevice(
                    user_id=user_id,
                    device_id=device_id,
                    alias=alias,
                    bound_at=now,
                    last_active_at=now,
                )
            )
            db_sess.commit()
            return bound_count + 1, int(user.max_devices)

    def unbind_and_kick_device(self, user_id: str, device_id: str) -> tuple[bool, int]:
        """Atomically revoke all sessions and delete user_devices binding for `(user_id, device_id)`."""
        now = self.now()
        with self._session_factory() as db_sess:
            ud = db_sess.get(UserDevice, (user_id, device_id))
            revoked = db_sess.execute(
                update(UserSession)
                .where(
                    and_(
                        UserSession.user_id == user_id,
                        UserSession.device_id == device_id,
                        UserSession.revoked_at.is_(None),
                    )
                )
                .values(revoked_at=now)
            )
            revoked_count = int(revoked.rowcount or 0)
            if ud is None and revoked_count == 0:
                return False, 0

            if ud is not None:
                db_sess.delete(ud)
                db_sess.flush()

            db_sess.execute(
                delete(ConnectTicket).where(
                    and_(
                        ConnectTicket.user_id == user_id,
                        or_(
                            ConnectTicket.source_id == device_id,
                            ConnectTicket.target_id == device_id,
                        ),
                    )
                )
            )
            self._cleanup_orphan_device_covers(db_sess, (device_id,))
            db_sess.commit()
            return True, revoked_count

    def list_account_devices_view(
        self,
        user_id: str,
        *,
        current_device_id: str,
        heartbeat_ttl_seconds: int,
    ) -> tuple[list[dict[str, Any]], int, int]:
        """Return `(devices_list, bound_count, server_time)` for `GET /api/vr/me/devices`."""
        now = self.now()
        with self._session_factory() as db_sess:
            bound_rows = db_sess.scalars(
                select(UserDevice).where(UserDevice.user_id == user_id)
            ).all()
            bound_map = {r.device_id: r for r in bound_rows}

            active_sessions = db_sess.scalars(
                select(UserSession).where(
                    and_(
                        UserSession.user_id == user_id,
                        UserSession.revoked_at.is_(None),
                        UserSession.expires_at > now,
                    )
                )
            ).all()

            session_by_dev: dict[str, UserSession] = {}
            for s in active_sessions:
                if not s.device_id:
                    continue
                prev = session_by_dev.get(s.device_id)
                if prev is None or s.last_seen_at > prev.last_seen_at:
                    session_by_dev[s.device_id] = s

            all_dev_ids = set(bound_map.keys()) | set(session_by_dev.keys())
            telemetry_map: dict[str, Device] = {}
            if all_dev_ids:
                devs = db_sess.scalars(select(Device).where(Device.id.in_(all_dev_ids))).all()
                telemetry_map = {d.id: d for d in devs}

            items: list[dict[str, Any]] = []
            for dev_id in all_dev_ids:
                ud = bound_map.get(dev_id)
                sess = session_by_dev.get(dev_id)
                dev = telemetry_map.get(dev_id)
                last_hb = int(dev.last_heartbeat_at) if dev is not None else 0
                online = last_hb > 0 and (now - last_hb) <= heartbeat_ttl_seconds
                last_seen = max(
                    last_hb,
                    int(sess.last_seen_at) if sess is not None else 0,
                    int(ud.last_active_at) if ud is not None else 0,
                )
                os_str = (
                    dev.os
                    if dev is not None and dev.os
                    else (sess.os if sess is not None else "")
                )
                platform = (
                    dev.platform
                    if dev is not None and dev.platform
                    else normalize_platform(os_str)
                )
                hostname = (
                    dev.hostname
                    if dev is not None and dev.hostname
                    else (sess.device_name if sess is not None else "")
                )
                items.append(
                    {
                        "device_id": dev_id,
                        "alias": ud.alias if ud is not None else "",
                        "hostname": hostname,
                        "os": os_str,
                        "platform": platform,
                        "online": online,
                        "is_current": bool(current_device_id and dev_id == current_device_id),
                        "has_active_session": sess is not None,
                        "bound": ud is not None,
                        "last_seen_at": last_seen,
                        "bound_at": int(ud.bound_at) if ud is not None else 0,
                    }
                )

            items.sort(
                key=lambda d: (
                    not d["is_current"],
                    not d["online"],
                    -d["last_seen_at"],
                    d["device_id"],
                )
            )
            return items, len(bound_map), now

    # ------------------------------------------------------------------
    # Same-Account One-Time Connect Tickets
    # ------------------------------------------------------------------
    def create_connect_ticket(
        self,
        *,
        ticket_hash: str,
        user_id: str,
        source_id: str,
        target_id: str,
        ttl_seconds: int,
    ) -> None:
        now = self.now()
        expires_at = now + ttl_seconds
        with self._session_factory() as db_sess:
            db_sess.execute(delete(ConnectTicket).where(ConnectTicket.expires_at <= now))
            existing_hashes = list(
                db_sess.scalars(
                    select(ConnectTicket.ticket_hash)
                    .where(ConnectTicket.user_id == user_id)
                    .order_by(ConnectTicket.created_at.asc())
                ).all()
            )
            excess = len(existing_hashes) - MAX_CONNECT_TICKETS_PER_USER + 1
            if excess > 0:
                db_sess.execute(
                    delete(ConnectTicket).where(
                        ConnectTicket.ticket_hash.in_(existing_hashes[:excess])
                    )
                )
            db_sess.add(
                ConnectTicket(
                    ticket_hash=ticket_hash,
                    user_id=user_id,
                    source_id=source_id,
                    target_id=target_id,
                    created_at=now,
                    expires_at=expires_at,
                )
            )
            db_sess.commit()

    def has_valid_connect_ticket(
        self,
        *,
        ticket_hash: str,
        source_id: str,
        target_id: str,
    ) -> bool:
        """Read-only non-destructive check for an unexpired connect ticket."""
        now = self.now()
        with self._session_factory() as db_sess:
            row = db_sess.scalar(
                select(ConnectTicket.ticket_hash).where(
                    and_(
                        ConnectTicket.ticket_hash == ticket_hash,
                        ConnectTicket.source_id == source_id,
                        ConnectTicket.target_id == target_id,
                        ConnectTicket.expires_at > now,
                    )
                )
            )
            return row is not None

    def consume_connect_ticket(
        self,
        *,
        ticket_hash: str,
        user_id: str,
        source_id: str,
        target_id: str,
    ) -> bool:
        now = self.now()
        with self._session_factory() as db_sess:
            db_sess.execute(delete(ConnectTicket).where(ConnectTicket.expires_at <= now))
            res = db_sess.execute(
                delete(ConnectTicket).where(
                    and_(
                        ConnectTicket.ticket_hash == ticket_hash,
                        ConnectTicket.user_id == user_id,
                        ConnectTicket.source_id == source_id,
                        ConnectTicket.target_id == target_id,
                        ConnectTicket.expires_at > now,
                    )
                )
            )
            db_sess.commit()
            return res.rowcount == 1

    # ------------------------------------------------------------------
    # Multi-Tenant Address Book
    # ------------------------------------------------------------------
    def get_address_book(self, user_id: str) -> dict[str, Any]:
        with self._session_factory() as db_sess:
            row = db_sess.get(AddressBook, user_id)
            if row is None:
                return {"tags": [], "peers": [], "tag_colors": "{}"}
            parsed = json.loads(row.data_json)
            return {
                "tags": list(parsed.get("tags", [])),
                "peers": [dict(p) for p in parsed.get("peers", []) if isinstance(p, dict)],
                "tag_colors": parsed.get("tag_colors", "{}"),
            }

    def save_address_book(self, user_id: str, data_json: str) -> None:
        now = self.now()
        with self._session_factory() as db_sess:
            stmt = self._upsert_stmt(AddressBook).values(
                user_id=user_id,
                data_json=data_json,
                updated_at=now,
            )
            stmt = stmt.on_conflict_do_update(
                index_elements=["user_id"],
                set_={"data_json": data_json, "updated_at": now},
            )
            db_sess.execute(stmt)
            db_sess.commit()

    # ------------------------------------------------------------------
    # Global Device Telemetry Cache (NEVER exposed unscoped)
    # ------------------------------------------------------------------
    def _pinned_device_ids(self, db_sess: Session) -> set[str]:
        pinned: set[str] = set(db_sess.scalars(select(UserDevice.device_id)).all())
        ab_rows = db_sess.scalars(select(AddressBook.data_json)).all()
        for data_json in ab_rows:
            try:
                parsed = json.loads(data_json)
            except (TypeError, ValueError):
                continue
            peers = parsed.get("peers")
            if isinstance(peers, list):
                for peer in peers:
                    if isinstance(peer, dict):
                        pid = peer.get("id")
                        if isinstance(pid, str) and pid:
                            pinned.add(pid)
        return pinned

    def _ensure_device_slot(self, db_sess: Session, device_id: str, now: int) -> None:
        if db_sess.get(Device, device_id) is not None:
            return
        current_count = int(db_sess.scalar(select(func.count()).select_from(Device)) or 0)
        if current_count < self._max_devices:
            return

        pinned = self._pinned_device_ids(db_sess)
        if device_id in pinned:
            return

        stale_cutoff = now - STALE_DEVICE_EVICTION_SECONDS
        candidates = list(
            db_sess.scalars(
                select(Device.id)
                .where(and_(Device.last_heartbeat_at < stale_cutoff, Device.updated_at < stale_cutoff))
                .order_by(Device.last_heartbeat_at.asc(), Device.updated_at.asc())
            ).all()
        )
        to_evict = current_count - self._max_devices + 1
        evicted = [cid for cid in candidates if cid not in pinned][:to_evict]
        if evicted:
            db_sess.execute(delete(Device).where(Device.id.in_(evicted)))

        recheck = int(db_sess.scalar(select(func.count()).select_from(Device)) or 0)
        if recheck >= self._max_devices:
            raise DeviceLimitExceededError("Maximum device capacity reached")

    def upsert_sysinfo(
        self,
        *,
        device_id: str,
        device_uuid: str,
        version: str,
        hostname: str,
        username: str,
        cpu: str,
        memory: str,
        os_name: str,
        last_ip: str,
    ) -> None:
        now = self.now()
        platform = normalize_platform(os_name)
        with self._session_factory() as db_sess:
            existing_dev = db_sess.get(Device, device_id)
            if (
                existing_dev is not None
                and existing_dev.uuid
                and not hmac.compare_digest(existing_dev.uuid, device_uuid)
            ):
                raise DeviceOwnershipMismatchError("Device UUID mismatch")
            self._ensure_device_slot(db_sess, device_id, now)
            stmt = self._upsert_stmt(Device).values(
                id=device_id,
                uuid=device_uuid,
                version=version,
                hostname=hostname,
                os_username=username,
                cpu=cpu,
                memory=memory,
                os=os_name,
                platform=platform,
                last_ip=last_ip,
                active_conns_json="[]",
                remote_sessions_json="[]",
                pending_disconnect_json="{}",
                sysinfo_reported=1,
                sysinfo_updated_at=now,
                last_heartbeat_at=0,
                created_at=now,
                updated_at=now,
            )
            stmt = stmt.on_conflict_do_update(
                index_elements=["id"],
                set_={
                    "uuid": device_uuid,
                    "version": version,
                    "hostname": hostname,
                    "os_username": username,
                    "cpu": cpu,
                    "memory": memory,
                    "os": os_name,
                    "platform": platform,
                    "last_ip": last_ip,
                    "sysinfo_reported": 1,
                    "sysinfo_updated_at": now,
                    "updated_at": now,
                },
                where=or_(Device.uuid == "", Device.uuid == device_uuid),
            )
            res = db_sess.execute(stmt)
            if res.rowcount == 0:
                db_sess.rollback()
                raise DeviceOwnershipMismatchError("Device UUID mismatch")
            db_sess.commit()

    def upsert_heartbeat(
        self,
        *,
        device_id: str,
        device_uuid: str,
        active_conns: list[int],
        last_ip: str,
        remote_sessions: list[dict[str, Any]] | None = None,
    ) -> tuple[bool, list[int]]:
        """Persist device heartbeat + optional remote_sessions and atomically consume pending_disconnect."""
        now = self.now()
        conns_json = json.dumps(active_conns, separators=(",", ":"))
        sanitized_sessions: list[dict[str, Any]] | None = (
            sanitize_remote_sessions(remote_sessions) if remote_sessions is not None else None
        )
        insert_sessions_json = (
            json.dumps(sanitized_sessions, separators=(",", ":"), ensure_ascii=False)
            if sanitized_sessions is not None
            else "[]"
        )
        update_fields: dict[str, Any] = {
            "uuid": device_uuid,
            "last_ip": last_ip,
            "active_conns_json": conns_json,
            "last_heartbeat_at": now,
            "updated_at": now,
        }
        if sanitized_sessions is not None:
            update_fields["remote_sessions_json"] = insert_sessions_json
        elif not active_conns:
            update_fields["remote_sessions_json"] = "[]"

        with self._session_factory() as db_sess:
            existing_dev = db_sess.get(Device, device_id)
            if (
                existing_dev is not None
                and existing_dev.uuid
                and not hmac.compare_digest(existing_dev.uuid, device_uuid)
            ):
                raise DeviceOwnershipMismatchError("Device UUID mismatch")
            self._ensure_device_slot(db_sess, device_id, now)
            stmt = self._upsert_stmt(Device).values(
                id=device_id,
                uuid=device_uuid,
                version="",
                hostname="",
                os_username="",
                cpu="",
                memory="",
                os="",
                platform="",
                last_ip=last_ip,
                active_conns_json=conns_json,
                remote_sessions_json=insert_sessions_json,
                pending_disconnect_json="{}",
                sysinfo_reported=0,
                sysinfo_updated_at=0,
                last_heartbeat_at=now,
                created_at=now,
                updated_at=now,
            )
            stmt = stmt.on_conflict_do_update(
                index_elements=["id"],
                set_=update_fields,
                where=or_(Device.uuid == "", Device.uuid == device_uuid),
            )
            res = db_sess.execute(stmt)
            if res.rowcount == 0:
                db_sess.rollback()
                raise DeviceOwnershipMismatchError("Device UUID mismatch")

            row = db_sess.execute(
                select(
                    Device.sysinfo_reported,
                    Device.remote_sessions_json,
                    Device.pending_disconnect_json,
                ).where(Device.id == device_id)
            ).one()
            reported = int(row.sysinfo_reported)
            current_sessions_json = row.remote_sessions_json
            raw_pending_json = row.pending_disconnect_json

            disconnect_ids: list[int] = []
            if raw_pending_json and raw_pending_json != "{}":
                pending = _parse_pending_disconnect_json(raw_pending_json, now)
                db_sess.execute(
                    update(Device)
                    .where(Device.id == device_id)
                    .values(pending_disconnect_json="{}")
                )
                if pending is not None:
                    disconnect_all, pending_conn_ids = pending
                    merged_ids: set[int] = set(pending_conn_ids)
                    if disconnect_all:
                        active_remote = (
                            sanitized_sessions
                            if sanitized_sessions is not None
                            else _parse_remote_sessions_json(current_sessions_json)
                        )
                        for sess_item in active_remote:
                            merged_ids.add(int(sess_item["conn_id"]))
                    disconnect_ids = sorted(merged_ids)

            db_sess.commit()
            return bool(reported == 1), disconnect_ids

    def queue_device_disconnect_all(
        self,
        *,
        user_id: str,
        device_id: str,
        heartbeat_ttl_seconds: int,
        disconnect_ttl_seconds: int = PENDING_DISCONNECT_TTL_SECONDS,
    ) -> tuple[bool, bool, int]:
        """Queue a 30s-TTL disconnect-all command for a user-bound online device.

        Returns `(queued, online, session_count)`.
        Raises `DeviceNotBoundError` if `(user_id, device_id)` is not in `user_devices`.
        """
        now = self.now()
        with self._session_factory() as db_sess:
            ud = db_sess.get(UserDevice, (user_id, device_id))
            if ud is None:
                raise DeviceNotBoundError("Device is not bound to current user")

            dev_stmt = select(Device).where(Device.id == device_id)
            if not self._is_sqlite:
                dev_stmt = dev_stmt.with_for_update()
            dev = db_sess.scalar(dev_stmt)
            if dev is None:
                return False, False, 0

            last_hb = int(dev.last_heartbeat_at)
            online = last_hb > 0 and (now - last_hb) <= heartbeat_ttl_seconds
            if not online:
                return False, False, 0

            sessions = _parse_remote_sessions_json(dev.remote_sessions_json)
            merged_conn_ids: set[int] = {int(s["conn_id"]) for s in sessions}
            existing_pending = _parse_pending_disconnect_json(dev.pending_disconnect_json, now)
            if existing_pending is not None:
                _, prev_ids = existing_pending
                merged_conn_ids.update(prev_ids)

            payload = {
                "disconnect_all": True,
                "conn_ids": sorted(merged_conn_ids),
                "expires_at": now + disconnect_ttl_seconds,
            }
            dev.pending_disconnect_json = json.dumps(payload, separators=(",", ":"))
            dev.updated_at = now
            db_sess.commit()
            return True, True, len(sessions)

    def get_devices_map_for_ids(self, device_ids: Iterable[str]) -> dict[str, dict[str, Any]]:
        ids = {d for d in device_ids if d}
        if not ids:
            return {}
        with self._session_factory() as db_sess:
            rows = db_sess.scalars(select(Device).where(Device.id.in_(ids))).all()
            return {r.id: _device_to_dict(r) for r in rows}

    # ------------------------------------------------------------------
    # Device Covers (Multi-Tenant Isolated Storage)
    # ------------------------------------------------------------------
    def _cleanup_orphan_device_covers(
        self, db_sess: Session, device_ids: Iterable[str]
    ) -> int:
        """Delete `DeviceCover` rows for devices that no longer have any `UserDevice` binding."""
        ids = {d for d in device_ids if d}
        if not ids:
            return 0
        still_bound = set(
            db_sess.scalars(
                select(UserDevice.device_id)
                .where(UserDevice.device_id.in_(ids))
                .distinct()
            ).all()
        )
        orphan_ids = ids - still_bound
        if not orphan_ids:
            return 0
        res = db_sess.execute(
            delete(DeviceCover).where(DeviceCover.device_id.in_(orphan_ids))
        )
        return int(res.rowcount or 0)

    def is_device_bound(self, user_id: str, device_id: str) -> bool:
        with self._session_factory() as db_sess:
            return db_sess.get(UserDevice, (user_id, device_id)) is not None

    def get_device_covers_meta_for_ids(
        self, device_ids: Iterable[str]
    ) -> dict[str, dict[str, Any]]:
        """Return lightweight cover metadata (excluding image_bytes) for given device IDs."""
        ids = {d for d in device_ids if d}
        if not ids:
            return {}
        with self._session_factory() as db_sess:
            rows = db_sess.execute(
                select(
                    DeviceCover.device_id,
                    DeviceCover.cover_hash,
                    DeviceCover.cover_source,
                    DeviceCover.updated_at,
                ).where(DeviceCover.device_id.in_(ids))
            ).all()
            return {
                str(r.device_id): {
                    "cover_hash": str(r.cover_hash),
                    "cover_source": str(r.cover_source),
                    "updated_at": int(r.updated_at),
                }
                for r in rows
            }

    def upsert_device_cover(
        self,
        *,
        user_id: str,
        device_id: str,
        cover_hash: str,
        cover_source: str,
        content_type: str,
        image_bytes: bytes,
    ) -> dict[str, Any]:
        """Atomically store or update a bound device's cover image.

        Enforces `user_devices` ownership and preserves an existing `custom` cover
        against incoming `auto` reports.
        """
        if cover_source not in VALID_COVER_SOURCES:
            raise ValueError(f"Unsupported cover_source: {cover_source}")
        if content_type not in ALLOWED_COVER_CONTENT_TYPES:
            raise ValueError(f"Unsupported content_type: {content_type}")
        size_bytes = len(image_bytes)
        if size_bytes <= 0 or size_bytes > MAX_DEVICE_COVER_BYTES:
            raise ValueError(f"Invalid cover image size: {size_bytes}")

        for attempt in range(2):
            now = self.now()
            with self._session_factory() as db_sess:
                if db_sess.get(UserDevice, (user_id, device_id)) is None:
                    raise DeviceNotBoundError("Device is not bound to current user")

                stmt = select(DeviceCover).where(DeviceCover.device_id == device_id)
                if not self._is_sqlite:
                    stmt = stmt.with_for_update()
                existing = db_sess.scalar(stmt)

                if (
                    existing is not None
                    and existing.cover_source == "custom"
                    and cover_source == "auto"
                ):
                    return {
                        "status": "skipped_custom_preserved",
                        "cover_hash": existing.cover_hash,
                        "cover_source": existing.cover_source,
                        "updated_at": int(existing.updated_at),
                    }

                if existing is None:
                    db_sess.add(
                        DeviceCover(
                            device_id=device_id,
                            cover_hash=cover_hash,
                            cover_source=cover_source,
                            content_type=content_type,
                            size_bytes=size_bytes,
                            image_bytes=image_bytes,
                            updated_at=now,
                        )
                    )
                    try:
                        db_sess.commit()
                    except IntegrityError:
                        db_sess.rollback()
                        if attempt == 0:
                            continue
                        raise
                else:
                    existing.cover_hash = cover_hash
                    existing.cover_source = cover_source
                    existing.content_type = content_type
                    existing.size_bytes = size_bytes
                    existing.image_bytes = image_bytes
                    existing.updated_at = now
                    db_sess.commit()

                return {
                    "status": "ok",
                    "cover_hash": cover_hash,
                    "cover_source": cover_source,
                    "updated_at": now,
                }

        raise RuntimeError("Failed to upsert device cover after retry")

    def get_device_cover(self, *, user_id: str, device_id: str) -> dict[str, Any] | None:
        """Return full cover payload for a user-bound device, or None if no cover exists."""
        with self._session_factory() as db_sess:
            if db_sess.get(UserDevice, (user_id, device_id)) is None:
                raise DeviceNotBoundError("Device is not bound to current user")
            row = db_sess.get(DeviceCover, device_id)
            if row is None:
                return None
            return {
                "device_id": row.device_id,
                "cover_hash": row.cover_hash,
                "cover_source": row.cover_source,
                "content_type": row.content_type,
                "size_bytes": int(row.size_bytes),
                "image_bytes": bytes(row.image_bytes),
                "updated_at": int(row.updated_at),
            }

    def delete_device_cover(self, *, user_id: str, device_id: str) -> bool:
        """Delete a user-bound device's cover record (idempotent)."""
        with self._session_factory() as db_sess:
            if db_sess.get(UserDevice, (user_id, device_id)) is None:
                raise DeviceNotBoundError("Device is not bound to current user")
            res = db_sess.execute(
                delete(DeviceCover).where(DeviceCover.device_id == device_id)
            )
            db_sess.commit()
            return bool(res.rowcount)

    # ------------------------------------------------------------------
    # SMS Audit Logs & Anti-Abuse Counters
    # ------------------------------------------------------------------
    def reserve_sms_send_audit(
        self,
        *,
        phone_hmac: str,
        scene: str,
        client_ip: str,
        device_uuid: str = "",
        out_id: str = "",
    ) -> int:
        now = self.now()
        with self._session_factory() as db_sess:
            row = SmsAuditLog(
                phone_hmac=phone_hmac,
                scene=scene,
                action="send",
                client_ip=client_ip,
                device_uuid=device_uuid,
                out_id=out_id,
                provider_code="PENDING",
                created_at=now,
            )
            db_sess.add(row)
            db_sess.commit()
            return int(row.id)

    def finalize_sms_send_audit(
        self,
        audit_id: int,
        *,
        out_id: str,
        provider_code: str,
    ) -> None:
        with self._session_factory() as db_sess:
            db_sess.execute(
                update(SmsAuditLog)
                .where(SmsAuditLog.id == audit_id)
                .values(out_id=out_id, provider_code=provider_code[:64])
            )
            db_sess.commit()

    def fail_sms_send_audit(
        self,
        audit_id: int,
        *,
        provider_code: str,
    ) -> None:
        with self._session_factory() as db_sess:
            db_sess.execute(
                update(SmsAuditLog)
                .where(SmsAuditLog.id == audit_id)
                .values(action="send_failed", provider_code=provider_code[:64])
            )
            db_sess.commit()

    def record_sms_audit(
        self,
        *,
        phone_hmac: str,
        scene: str,
        action: str,
        client_ip: str,
        device_uuid: str = "",
        out_id: str = "",
        provider_code: str = "",
    ) -> None:
        now = self.now()
        with self._session_factory() as db_sess:
            db_sess.add(
                SmsAuditLog(
                    phone_hmac=phone_hmac,
                    scene=scene,
                    action=action,
                    client_ip=client_ip,
                    device_uuid=device_uuid,
                    out_id=out_id,
                    provider_code=provider_code,
                    created_at=now,
                )
            )
            db_sess.commit()

    def get_sms_send_stats(
        self,
        *,
        phone_hmac: str,
        client_ip: str,
        device_uuid: str,
        now: int,
    ) -> dict[str, Any]:
        day_start = now - (now % 86400)
        hour_start = now - 3600
        ten_min_start = now - 600
        min_start = now - 60

        with self._session_factory() as db_sess:
            last_phone_send = db_sess.scalar(
                select(func.max(SmsAuditLog.created_at)).where(
                    and_(SmsAuditLog.phone_hmac == phone_hmac, SmsAuditLog.action == "send")
                )
            )
            phone_hourly_ts = list(
                db_sess.scalars(
                    select(SmsAuditLog.created_at)
                    .where(
                        and_(
                            SmsAuditLog.phone_hmac == phone_hmac,
                            SmsAuditLog.action == "send",
                            SmsAuditLog.created_at > hour_start,
                        )
                    )
                    .order_by(SmsAuditLog.created_at.asc())
                ).all()
            )
            phone_daily_count = int(
                db_sess.scalar(
                    select(func.count())
                    .select_from(SmsAuditLog)
                    .where(
                        and_(
                            SmsAuditLog.phone_hmac == phone_hmac,
                            SmsAuditLog.action == "send",
                            SmsAuditLog.created_at >= day_start,
                        )
                    )
                )
                or 0
            )
            ip_min_ts = list(
                db_sess.scalars(
                    select(SmsAuditLog.created_at)
                    .where(
                        and_(
                            SmsAuditLog.client_ip == client_ip,
                            SmsAuditLog.action == "send",
                            SmsAuditLog.created_at > min_start,
                        )
                    )
                    .order_by(SmsAuditLog.created_at.asc())
                ).all()
            )
            ip_10m_count = int(
                db_sess.scalar(
                    select(func.count())
                    .select_from(SmsAuditLog)
                    .where(
                        and_(
                            SmsAuditLog.client_ip == client_ip,
                            SmsAuditLog.action == "send",
                            SmsAuditLog.created_at > ten_min_start,
                        )
                    )
                )
                or 0
            )
            ip_daily_count = int(
                db_sess.scalar(
                    select(func.count())
                    .select_from(SmsAuditLog)
                    .where(
                        and_(
                            SmsAuditLog.client_ip == client_ip,
                            SmsAuditLog.action == "send",
                            SmsAuditLog.created_at >= day_start,
                        )
                    )
                )
                or 0
            )
            device_daily_count = 0
            if device_uuid:
                device_daily_count = int(
                    db_sess.scalar(
                        select(func.count())
                        .select_from(SmsAuditLog)
                        .where(
                            and_(
                                SmsAuditLog.device_uuid == device_uuid,
                                SmsAuditLog.action == "send",
                                SmsAuditLog.created_at >= day_start,
                            )
                        )
                    )
                    or 0
                )
            global_daily_count = int(
                db_sess.scalar(
                    select(func.count())
                    .select_from(SmsAuditLog)
                    .where(
                        and_(
                            SmsAuditLog.action == "send",
                            SmsAuditLog.created_at >= day_start,
                        )
                    )
                )
                or 0
            )

        return {
            "day_start": day_start,
            "last_phone_send_at": int(last_phone_send) if last_phone_send is not None else None,
            "phone_hourly_timestamps": [int(t) for t in phone_hourly_ts],
            "phone_daily_count": phone_daily_count,
            "ip_minute_timestamps": [int(t) for t in ip_min_ts],
            "ip_10m_count": ip_10m_count,
            "ip_daily_count": ip_daily_count,
            "device_daily_count": device_daily_count,
            "global_daily_count": global_daily_count,
        }

    def get_recent_send_out_id(
        self,
        *,
        phone_hmac: str,
        scene: str,
        now: int,
        valid_seconds: int = 300,
    ) -> str | None:
        cutoff = now - valid_seconds
        with self._session_factory() as db_sess:
            row = db_sess.scalar(
                select(SmsAuditLog.out_id)
                .where(
                    and_(
                        SmsAuditLog.phone_hmac == phone_hmac,
                        SmsAuditLog.scene == scene,
                        SmsAuditLog.action == "send",
                        SmsAuditLog.provider_code != "PENDING",
                        SmsAuditLog.created_at >= cutoff,
                    )
                )
                .order_by(SmsAuditLog.created_at.desc(), SmsAuditLog.id.desc())
                .limit(1)
            )
            if not row:
                return None
            consumed = db_sess.scalar(
                select(SmsAuditLog.id)
                .where(
                    and_(
                        SmsAuditLog.phone_hmac == phone_hmac,
                        SmsAuditLog.scene == scene,
                        SmsAuditLog.action == "verify_ok",
                        SmsAuditLog.created_at >= cutoff,
                        SmsAuditLog.out_id == row,
                    )
                )
                .limit(1)
            )
            return None if consumed is not None else str(row)

    def get_otp_fail_timestamps(
        self,
        *,
        phone_hmac: str,
        scene: str,
        now: int,
        window_seconds: int = 900,
    ) -> list[int]:
        window_start = now - window_seconds
        with self._session_factory() as db_sess:
            last_ok = db_sess.scalar(
                select(func.max(SmsAuditLog.created_at)).where(
                    and_(
                        SmsAuditLog.phone_hmac == phone_hmac,
                        SmsAuditLog.scene == scene,
                        SmsAuditLog.action == "verify_ok",
                        SmsAuditLog.created_at >= window_start,
                    )
                )
            )
            effective_start = max(window_start, int(last_ok)) if last_ok is not None else window_start
            rows = db_sess.scalars(
                select(SmsAuditLog.created_at)
                .where(
                    and_(
                        SmsAuditLog.phone_hmac == phone_hmac,
                        SmsAuditLog.scene == scene,
                        SmsAuditLog.action == "verify_fail",
                        SmsAuditLog.created_at > effective_start,
                    )
                )
                .order_by(SmsAuditLog.created_at.asc())
            ).all()
            return [int(t) for t in rows]

    # ------------------------------------------------------------------
    # Invite Codes
    # ------------------------------------------------------------------
    def is_invite_valid(self, code: str) -> bool:
        if not code:
            return False
        now = self.now()
        with self._session_factory() as db_sess:
            row = db_sess.scalar(
                select(InviteCode.code).where(
                    and_(
                        InviteCode.code == code,
                        InviteCode.used_count < InviteCode.max_uses,
                        or_(
                            InviteCode.expires_at.is_(None),
                            InviteCode.expires_at > now,
                        ),
                    )
                )
            )
            return row is not None

    def create_invite_code(
        self,
        *,
        code: str,
        max_uses: int = 1,
        note: str = "",
        created_by: str | None = None,
        expires_at: int | None = None,
    ) -> dict[str, Any]:
        now = self.now()
        with self._session_factory() as db_sess:
            inv = InviteCode(
                code=code,
                max_uses=max_uses,
                used_count=0,
                note=note,
                created_by=created_by,
                expires_at=expires_at,
                created_at=now,
            )
            db_sess.add(inv)
            db_sess.commit()
            return _invite_to_dict(inv)

    def list_invite_codes(self) -> list[dict[str, Any]]:
        with self._session_factory() as db_sess:
            rows = db_sess.scalars(
                select(InviteCode).order_by(InviteCode.created_at.desc(), InviteCode.code.asc())
            ).all()
            return [_invite_to_dict(r) for r in rows]

    def revoke_invite_code(self, code: str) -> bool:
        now = self.now()
        with self._session_factory() as db_sess:
            inv = db_sess.get(InviteCode, code)
            if inv is None:
                return False
            inv.expires_at = now
            inv.max_uses = inv.used_count
            db_sess.commit()
            return True

    # ------------------------------------------------------------------
    # Admin-Issued VIP Access Passes
    # ------------------------------------------------------------------
    def _count_user_devices_and_active_sessions(
        self,
        db_sess: Session,
        user_id: str,
        now: int,
    ) -> tuple[int, int]:
        bound_devices_count = int(
            db_sess.scalar(
                select(func.count()).select_from(UserDevice).where(UserDevice.user_id == user_id)
            )
            or 0
        )
        active_sessions_count = int(
            db_sess.scalar(
                select(func.count())
                .select_from(UserSession)
                .where(
                    and_(
                        UserSession.user_id == user_id,
                        UserSession.revoked_at.is_(None),
                        UserSession.expires_at > now,
                    )
                )
            )
            or 0
        )
        return bound_devices_count, active_sessions_count

    def create_vip_user_and_pass(
        self,
        *,
        display_name: str,
        pass_hash: str,
        code_hint: str,
        max_uses: int,
        max_devices: int,
        expires_at: int,
        note: str,
        created_by: str,
    ) -> dict[str, Any]:
        """Atomically create a phone-less VIP user (role='user') and an AccessPass."""
        now = self.now()
        user_id = str(uuid.uuid4())
        pass_id = str(uuid.uuid4())
        username = f"vip_{uuid.uuid4().hex[:12]}"

        with self._session_factory() as db_sess:
            user = User(
                id=user_id,
                username=username,
                display_name=display_name,
                avatar_color="orbit",
                phone_e164_enc=None,
                phone_hmac=None,
                phone_masked="",
                role="user",
                status="active",
                max_devices=max_devices,
                allow_passwordless=True,
                onboarding_done=True,
                created_at=now,
                updated_at=now,
                deleted_at=None,
            )
            ap = AccessPass(
                id=pass_id,
                pass_hash=pass_hash,
                code_hint=code_hint,
                user_id=user_id,
                max_uses=max_uses,
                used_count=0,
                note=note,
                created_by=created_by,
                created_at=now,
                expires_at=expires_at,
                revoked_at=None,
            )
            db_sess.add(user)
            try:
                db_sess.flush()
                db_sess.add(ap)
                db_sess.commit()
            except IntegrityError:
                db_sess.rollback()
                raise
            return _access_pass_to_dict(
                ap,
                user,
                bound_devices_count=0,
                active_sessions_count=0,
                now=now,
            )

    def list_access_passes(self, limit: int = 200) -> list[dict[str, Any]]:
        """List access passes joined with target user, bound device counts, and active session counts."""
        now = self.now()
        with self._session_factory() as db_sess:
            rows = db_sess.execute(
                select(AccessPass, User)
                .join(User, AccessPass.user_id == User.id)
                .order_by(AccessPass.created_at.desc(), AccessPass.id.desc())
                .limit(limit)
            ).all()
            if not rows:
                return []

            user_ids = list({ap.user_id for ap, _u in rows})
            bound_map: dict[str, int] = {
                str(uid): int(cnt)
                for uid, cnt in db_sess.execute(
                    select(UserDevice.user_id, func.count())
                    .where(UserDevice.user_id.in_(user_ids))
                    .group_by(UserDevice.user_id)
                ).all()
            }
            active_sess_map: dict[str, int] = {
                str(uid): int(cnt)
                for uid, cnt in db_sess.execute(
                    select(UserSession.user_id, func.count())
                    .where(
                        and_(
                            UserSession.user_id.in_(user_ids),
                            UserSession.revoked_at.is_(None),
                            UserSession.expires_at > now,
                        )
                    )
                    .group_by(UserSession.user_id)
                ).all()
            }

            return [
                _access_pass_to_dict(
                    ap,
                    user,
                    bound_devices_count=bound_map.get(ap.user_id, 0),
                    active_sessions_count=active_sess_map.get(ap.user_id, 0),
                    now=now,
                )
                for ap, user in rows
            ]

    def reissue_access_pass(
        self,
        pass_id: str,
        *,
        new_pass_hash: str,
        new_code_hint: str,
        max_uses: int,
        expires_at: int,
        note: str | None,
        created_by: str,
        revoke_previous: bool = True,
        reactivate_user: bool = False,
    ) -> dict[str, Any]:
        """Atomically issue a new AccessPass for the same VIP user (optionally revoking previous passes)."""
        now = self.now()
        with self._session_factory() as db_sess:
            old_pass = db_sess.get(AccessPass, pass_id)
            if old_pass is None:
                raise AccessPassNotFoundError("Access pass not found")
            user = db_sess.get(User, old_pass.user_id)
            if user is None or user.deleted_at is not None or user.status == "deleted":
                raise AccessPassNotFoundError("Target user not found")
            if user.role == "admin":
                raise AccessPassAdminTargetError("Cannot issue access passes for admin accounts")
            if user.status != "active":
                if reactivate_user:
                    user.status = "active"
                    user.updated_at = now
                else:
                    raise AccountDisabledError("Target account is disabled")

            if revoke_previous:
                db_sess.execute(
                    update(AccessPass)
                    .where(
                        and_(
                            AccessPass.user_id == user.id,
                            AccessPass.revoked_at.is_(None),
                        )
                    )
                    .values(revoked_at=now)
                )

            effective_note = old_pass.note if note is None else note
            new_pass = AccessPass(
                id=str(uuid.uuid4()),
                pass_hash=new_pass_hash,
                code_hint=new_code_hint,
                user_id=user.id,
                max_uses=max_uses,
                used_count=0,
                note=effective_note,
                created_by=created_by,
                created_at=now,
                expires_at=expires_at,
                revoked_at=None,
            )
            db_sess.add(new_pass)
            try:
                db_sess.commit()
            except IntegrityError:
                db_sess.rollback()
                raise

            bound_devices_count, active_sessions_count = (
                self._count_user_devices_and_active_sessions(db_sess, user.id, now)
            )
            return _access_pass_to_dict(
                new_pass,
                user,
                bound_devices_count=bound_devices_count,
                active_sessions_count=active_sessions_count,
                now=now,
            )

    def revoke_access_pass(
        self,
        pass_id: str,
        *,
        revoke_sessions: bool = False,
    ) -> tuple[bool, str | None, int]:
        """Revoke an access pass; if `revoke_sessions=True`, revoke all passes & sessions and disable user."""
        now = self.now()
        with self._session_factory() as db_sess:
            ap = db_sess.get(AccessPass, pass_id)
            if ap is None:
                return False, None, 0
            user = db_sess.get(User, ap.user_id)
            if revoke_sessions:
                if user is not None and user.role == "admin":
                    raise AccessPassAdminTargetError(
                        "Cannot revoke sessions of an admin account via access passes"
                    )
                db_sess.execute(
                    update(AccessPass)
                    .where(
                        and_(
                            AccessPass.user_id == ap.user_id,
                            AccessPass.revoked_at.is_(None),
                        )
                    )
                    .values(revoked_at=now)
                )
                sess_res = db_sess.execute(
                    update(UserSession)
                    .where(
                        and_(
                            UserSession.user_id == ap.user_id,
                            UserSession.revoked_at.is_(None),
                        )
                    )
                    .values(revoked_at=now)
                )
                revoked_sessions_count = int(sess_res.rowcount or 0)
                db_sess.execute(delete(ConnectTicket).where(ConnectTicket.user_id == ap.user_id))
                if user is not None and user.status != "deleted":
                    user.status = "disabled"
                    user.updated_at = now
                db_sess.commit()
                return True, ap.user_id, revoked_sessions_count

            if ap.revoked_at is None:
                ap.revoked_at = now
            db_sess.commit()
            return True, ap.user_id, 0

    def redeem_access_pass(
        self,
        *,
        pass_hash: str,
        token_hash: str,
        token_ttl_seconds: int,
        device_id: str,
        device_uuid: str,
        device_name: str,
        os_name: str,
        app_version: str,
        client_ip: str,
    ) -> tuple[dict[str, Any], bool, bool, int]:
        """Atomically redeem an access pass, bind device (within quota), and issue a fresh UserSession.

        Returns `(user_dict, device_bound, device_quota_exceeded, bound_count)`.
        """
        now = self.now()
        expires_at = now + token_ttl_seconds

        with self._session_factory() as db_sess:
            # Execute the conditional atomic UPDATE first so SQLite acquires a write lock
            # immediately (respecting busy_timeout) and PostgreSQL takes a row lock without TOCTOU.
            res = db_sess.execute(
                update(AccessPass)
                .where(
                    and_(
                        AccessPass.pass_hash == pass_hash,
                        AccessPass.revoked_at.is_(None),
                        AccessPass.used_count < AccessPass.max_uses,
                        AccessPass.expires_at > now,
                    )
                )
                .values(used_count=AccessPass.used_count + 1)
            )
            if res.rowcount != 1:
                ap = db_sess.scalar(
                    select(AccessPass).where(AccessPass.pass_hash == pass_hash)
                )
                if ap is None or not hmac.compare_digest(ap.pass_hash, pass_hash):
                    db_sess.rollback()
                    raise AccessPassInvalidError("Invalid access pass")
                if ap.revoked_at is not None:
                    db_sess.rollback()
                    raise AccessPassInvalidError("Access pass revoked")
                user = db_sess.get(User, ap.user_id)
                if (
                    user is None
                    or user.deleted_at is not None
                    or user.status != "active"
                    or user.role == "admin"
                ):
                    db_sess.rollback()
                    raise AccessPassInvalidError("Target account unavailable")
                if int(ap.expires_at) <= now:
                    db_sess.rollback()
                    raise AccessPassExpiredError("Access pass expired")
                if int(ap.used_count) >= int(ap.max_uses):
                    db_sess.rollback()
                    raise AccessPassExhaustedError("Access pass exhausted")
                db_sess.rollback()
                raise AccessPassInvalidError("Invalid access pass")

            ap = db_sess.scalar(
                select(AccessPass).where(AccessPass.pass_hash == pass_hash)
            )
            if ap is None or not hmac.compare_digest(ap.pass_hash, pass_hash):
                db_sess.rollback()
                raise AccessPassInvalidError("Invalid access pass")
            user = db_sess.get(User, ap.user_id)
            if (
                user is None
                or user.deleted_at is not None
                or user.status != "active"
                or user.role == "admin"
            ):
                db_sess.rollback()
                raise AccessPassInvalidError("Target account unavailable")

            device_bound, quota_exceeded, bound_count = self._bind_device_and_issue_session(
                db_sess,
                user,
                now=now,
                token_hash=token_hash,
                expires_at=expires_at,
                device_id=device_id,
                device_uuid=device_uuid,
                device_name=device_name,
                os_name=os_name,
                app_version=app_version,
                client_ip=client_ip,
            )
            db_sess.commit()
            return _user_to_dict(user), device_bound, quota_exceeded, bound_count
