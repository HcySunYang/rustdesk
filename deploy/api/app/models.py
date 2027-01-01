"""SQLAlchemy 2.0 ORM models for VibeRemote v2 multi-user system (PostgreSQL 18 + SQLite)."""

from __future__ import annotations

from sqlalchemy import (
    BigInteger,
    Boolean,
    ForeignKey,
    Index,
    Integer,
    LargeBinary,
    String,
    Text,
)
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column


# SQLite requires INTEGER PRIMARY KEY for autoincrement; PostgreSQL uses BIGSERIAL (BigInteger).
_BigAutoInt = BigInteger().with_variant(Integer, "sqlite")


class Base(DeclarativeBase):
    """Declarative base for all VibeRemote database tables."""


class User(Base):
    __tablename__ = "users"

    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    username: Mapped[str] = mapped_column(String(64), nullable=False, unique=True)
    display_name: Mapped[str] = mapped_column(String(64), nullable=False)
    avatar_color: Mapped[str] = mapped_column(String(16), nullable=False, default="orbit")
    phone_e164_enc: Mapped[str | None] = mapped_column(Text, nullable=True)
    phone_hmac: Mapped[str | None] = mapped_column(String(64), nullable=True, unique=True)
    phone_masked: Mapped[str] = mapped_column(String(32), nullable=False, default="")
    role: Mapped[str] = mapped_column(String(16), nullable=False, default="user")
    status: Mapped[str] = mapped_column(String(16), nullable=False, default="active")
    max_devices: Mapped[int] = mapped_column(Integer, nullable=False, default=5)
    allow_passwordless: Mapped[bool] = mapped_column(Boolean, nullable=False, default=True)
    onboarding_done: Mapped[bool] = mapped_column(Boolean, nullable=False, default=False)
    created_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    updated_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    deleted_at: Mapped[int | None] = mapped_column(BigInteger, nullable=True)


class UserSession(Base):
    __tablename__ = "user_sessions"
    __table_args__ = (
        Index("idx_user_sessions_user_device", "user_id", "device_id", "revoked_at"),
        Index("idx_user_sessions_expires_at", "expires_at"),
    )

    token_hash: Mapped[str] = mapped_column(String(64), primary_key=True)
    user_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("users.id", ondelete="CASCADE"), nullable=False
    )
    device_id: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    device_uuid: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    device_name: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    os: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    app_version: Mapped[str] = mapped_column(String(32), nullable=False, default="")
    client_ip: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    created_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    last_seen_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    expires_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    revoked_at: Mapped[int | None] = mapped_column(BigInteger, nullable=True)


class UserDevice(Base):
    __tablename__ = "user_devices"
    __table_args__ = (Index("idx_user_devices_device_id", "device_id"),)

    user_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    device_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    alias: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    bound_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    last_active_at: Mapped[int] = mapped_column(BigInteger, nullable=False)


class Device(Base):
    __tablename__ = "devices"
    __table_args__ = (Index("idx_devices_last_heartbeat", "last_heartbeat_at"),)

    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    uuid: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    version: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    hostname: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    os_username: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    cpu: Mapped[str] = mapped_column(String(256), nullable=False, default="")
    memory: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    os: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    platform: Mapped[str] = mapped_column(String(32), nullable=False, default="")
    last_ip: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    active_conns_json: Mapped[str] = mapped_column(Text, nullable=False, default="[]")
    remote_sessions_json: Mapped[str] = mapped_column(
        Text, nullable=False, default="[]", server_default="[]"
    )
    pending_disconnect_json: Mapped[str] = mapped_column(
        Text, nullable=False, default="{}", server_default="{}"
    )
    sysinfo_reported: Mapped[int] = mapped_column(Integer, nullable=False, default=0)
    sysinfo_updated_at: Mapped[int] = mapped_column(BigInteger, nullable=False, default=0)
    last_heartbeat_at: Mapped[int] = mapped_column(BigInteger, nullable=False, default=0)
    created_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    updated_at: Mapped[int] = mapped_column(BigInteger, nullable=False)


class AddressBook(Base):
    __tablename__ = "address_books"

    user_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    data_json: Mapped[str] = mapped_column(Text, nullable=False)
    updated_at: Mapped[int] = mapped_column(BigInteger, nullable=False)


class ConnectTicket(Base):
    __tablename__ = "connect_tickets"
    __table_args__ = (Index("idx_connect_tickets_expires", "expires_at"),)

    ticket_hash: Mapped[str] = mapped_column(String(64), primary_key=True)
    user_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("users.id", ondelete="CASCADE"), nullable=False
    )
    source_id: Mapped[str] = mapped_column(String(64), nullable=False)
    target_id: Mapped[str] = mapped_column(String(64), nullable=False)
    created_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    expires_at: Mapped[int] = mapped_column(BigInteger, nullable=False)


class SmsAuditLog(Base):
    __tablename__ = "sms_audit_logs"
    __table_args__ = (
        Index("idx_sms_audit_phone_time", "phone_hmac", "action", "created_at"),
        Index("idx_sms_audit_ip_time", "client_ip", "action", "created_at"),
        Index("idx_sms_audit_device_time", "device_uuid", "action", "created_at"),
        Index("idx_sms_audit_day_action", "action", "created_at"),
    )

    id: Mapped[int] = mapped_column(_BigAutoInt, primary_key=True, autoincrement=True)
    phone_hmac: Mapped[str] = mapped_column(String(64), nullable=False)
    scene: Mapped[str] = mapped_column(String(24), nullable=False)
    action: Mapped[str] = mapped_column(String(16), nullable=False)
    client_ip: Mapped[str] = mapped_column(String(64), nullable=False)
    device_uuid: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    out_id: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    provider_code: Mapped[str] = mapped_column(String(64), nullable=False, default="")
    created_at: Mapped[int] = mapped_column(BigInteger, nullable=False)


class InviteCode(Base):
    __tablename__ = "invite_codes"

    code: Mapped[str] = mapped_column(String(32), primary_key=True)
    max_uses: Mapped[int] = mapped_column(Integer, nullable=False, default=1)
    used_count: Mapped[int] = mapped_column(Integer, nullable=False, default=0)
    note: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    created_by: Mapped[str | None] = mapped_column(String(36), nullable=True)
    expires_at: Mapped[int | None] = mapped_column(BigInteger, nullable=True)
    created_at: Mapped[int] = mapped_column(BigInteger, nullable=False)


class AccessPass(Base):
    __tablename__ = "access_passes"
    __table_args__ = (Index("idx_access_passes_user_id", "user_id"),)

    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    pass_hash: Mapped[str] = mapped_column(String(64), nullable=False, unique=True)
    code_hint: Mapped[str] = mapped_column(String(32), nullable=False)
    user_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("users.id", ondelete="CASCADE"), nullable=False
    )
    max_uses: Mapped[int] = mapped_column(Integer, nullable=False)
    used_count: Mapped[int] = mapped_column(Integer, nullable=False, default=0)
    note: Mapped[str] = mapped_column(String(128), nullable=False, default="")
    created_by: Mapped[str] = mapped_column(String(64), nullable=False)
    created_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    expires_at: Mapped[int] = mapped_column(BigInteger, nullable=False)
    revoked_at: Mapped[int | None] = mapped_column(BigInteger, nullable=True)


class DeviceCover(Base):
    __tablename__ = "device_covers"

    device_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    cover_hash: Mapped[str] = mapped_column(String(64), nullable=False)
    cover_source: Mapped[str] = mapped_column(String(16), nullable=False)
    content_type: Mapped[str] = mapped_column(String(32), nullable=False)
    size_bytes: Mapped[int] = mapped_column(Integer, nullable=False)
    image_bytes: Mapped[bytes] = mapped_column(LargeBinary, nullable=False)
    updated_at: Mapped[int] = mapped_column(BigInteger, nullable=False)


REQUIRED_TABLES = frozenset(Base.metadata.tables.keys())
