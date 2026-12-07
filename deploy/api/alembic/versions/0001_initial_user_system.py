"""Initial VibeRemote v2 multi-user system schema (8 tables).

Revision ID: 0001_initial_user_system
Revises:
Create Date: 2026-12-07 00:00:00
"""

from __future__ import annotations

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa

revision: str = "0001_initial_user_system"
down_revision: Union[str, None] = None
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

_BigAutoInt = sa.BigInteger().with_variant(sa.Integer(), "sqlite")


def upgrade() -> None:
    op.create_table(
        "users",
        sa.Column("id", sa.String(length=36), primary_key=True),
        sa.Column("username", sa.String(length=64), nullable=False, unique=True),
        sa.Column("display_name", sa.String(length=64), nullable=False),
        sa.Column("avatar_color", sa.String(length=16), nullable=False, server_default="orbit"),
        sa.Column("phone_e164_enc", sa.Text(), nullable=True),
        sa.Column("phone_hmac", sa.String(length=64), nullable=True, unique=True),
        sa.Column("phone_masked", sa.String(length=32), nullable=False, server_default=""),
        sa.Column("role", sa.String(length=16), nullable=False, server_default="user"),
        sa.Column("status", sa.String(length=16), nullable=False, server_default="active"),
        sa.Column("max_devices", sa.Integer(), nullable=False, server_default="5"),
        sa.Column("allow_passwordless", sa.Boolean(), nullable=False, server_default=sa.true()),
        sa.Column("onboarding_done", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.Column("created_at", sa.BigInteger(), nullable=False),
        sa.Column("updated_at", sa.BigInteger(), nullable=False),
        sa.Column("deleted_at", sa.BigInteger(), nullable=True),
    )

    op.create_table(
        "user_sessions",
        sa.Column("token_hash", sa.String(length=64), primary_key=True),
        sa.Column(
            "user_id",
            sa.String(length=36),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("device_id", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("device_uuid", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("device_name", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("os", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("app_version", sa.String(length=32), nullable=False, server_default=""),
        sa.Column("client_ip", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("created_at", sa.BigInteger(), nullable=False),
        sa.Column("last_seen_at", sa.BigInteger(), nullable=False),
        sa.Column("expires_at", sa.BigInteger(), nullable=False),
        sa.Column("revoked_at", sa.BigInteger(), nullable=True),
    )
    op.create_index(
        "idx_user_sessions_user_device",
        "user_sessions",
        ["user_id", "device_id", "revoked_at"],
    )
    op.create_index("idx_user_sessions_expires_at", "user_sessions", ["expires_at"])

    op.create_table(
        "user_devices",
        sa.Column(
            "user_id",
            sa.String(length=36),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("device_id", sa.String(length=64), primary_key=True),
        sa.Column("alias", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("bound_at", sa.BigInteger(), nullable=False),
        sa.Column("last_active_at", sa.BigInteger(), nullable=False),
    )
    op.create_index("idx_user_devices_device_id", "user_devices", ["device_id"])

    op.create_table(
        "devices",
        sa.Column("id", sa.String(length=64), primary_key=True),
        sa.Column("uuid", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("version", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("hostname", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("os_username", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("cpu", sa.String(length=256), nullable=False, server_default=""),
        sa.Column("memory", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("os", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("platform", sa.String(length=32), nullable=False, server_default=""),
        sa.Column("last_ip", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("active_conns_json", sa.Text(), nullable=False, server_default="[]"),
        sa.Column("sysinfo_reported", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("sysinfo_updated_at", sa.BigInteger(), nullable=False, server_default="0"),
        sa.Column("last_heartbeat_at", sa.BigInteger(), nullable=False, server_default="0"),
        sa.Column("created_at", sa.BigInteger(), nullable=False),
        sa.Column("updated_at", sa.BigInteger(), nullable=False),
    )
    op.create_index("idx_devices_last_heartbeat", "devices", ["last_heartbeat_at"])

    op.create_table(
        "address_books",
        sa.Column(
            "user_id",
            sa.String(length=36),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("data_json", sa.Text(), nullable=False),
        sa.Column("updated_at", sa.BigInteger(), nullable=False),
    )

    op.create_table(
        "connect_tickets",
        sa.Column("ticket_hash", sa.String(length=64), primary_key=True),
        sa.Column(
            "user_id",
            sa.String(length=36),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("source_id", sa.String(length=64), nullable=False),
        sa.Column("target_id", sa.String(length=64), nullable=False),
        sa.Column("created_at", sa.BigInteger(), nullable=False),
        sa.Column("expires_at", sa.BigInteger(), nullable=False),
    )
    op.create_index("idx_connect_tickets_expires", "connect_tickets", ["expires_at"])

    op.create_table(
        "sms_audit_logs",
        sa.Column("id", _BigAutoInt, primary_key=True, autoincrement=True),
        sa.Column("phone_hmac", sa.String(length=64), nullable=False),
        sa.Column("scene", sa.String(length=24), nullable=False),
        sa.Column("action", sa.String(length=16), nullable=False),
        sa.Column("client_ip", sa.String(length=64), nullable=False),
        sa.Column("device_uuid", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("out_id", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("provider_code", sa.String(length=64), nullable=False, server_default=""),
        sa.Column("created_at", sa.BigInteger(), nullable=False),
    )
    op.create_index(
        "idx_sms_audit_phone_time",
        "sms_audit_logs",
        ["phone_hmac", "action", "created_at"],
    )
    op.create_index(
        "idx_sms_audit_ip_time",
        "sms_audit_logs",
        ["client_ip", "action", "created_at"],
    )
    op.create_index(
        "idx_sms_audit_device_time",
        "sms_audit_logs",
        ["device_uuid", "action", "created_at"],
    )
    op.create_index(
        "idx_sms_audit_day_action",
        "sms_audit_logs",
        ["action", "created_at"],
    )

    op.create_table(
        "invite_codes",
        sa.Column("code", sa.String(length=32), primary_key=True),
        sa.Column("max_uses", sa.Integer(), nullable=False, server_default="1"),
        sa.Column("used_count", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("note", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("created_by", sa.String(length=36), nullable=True),
        sa.Column("expires_at", sa.BigInteger(), nullable=True),
        sa.Column("created_at", sa.BigInteger(), nullable=False),
    )


def downgrade() -> None:
    op.drop_table("invite_codes")
    op.drop_index("idx_sms_audit_day_action", table_name="sms_audit_logs")
    op.drop_index("idx_sms_audit_device_time", table_name="sms_audit_logs")
    op.drop_index("idx_sms_audit_ip_time", table_name="sms_audit_logs")
    op.drop_index("idx_sms_audit_phone_time", table_name="sms_audit_logs")
    op.drop_table("sms_audit_logs")
    op.drop_index("idx_connect_tickets_expires", table_name="connect_tickets")
    op.drop_table("connect_tickets")
    op.drop_table("address_books")
    op.drop_index("idx_devices_last_heartbeat", table_name="devices")
    op.drop_table("devices")
    op.drop_index("idx_user_devices_device_id", table_name="user_devices")
    op.drop_table("user_devices")
    op.drop_index("idx_user_sessions_expires_at", table_name="user_sessions")
    op.drop_index("idx_user_sessions_user_device", table_name="user_sessions")
    op.drop_table("user_sessions")
    op.drop_table("users")
