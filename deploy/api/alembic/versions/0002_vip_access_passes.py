"""Add access_passes table for admin-issued VIP passwordless access passes.

Revision ID: 0002_vip_access_passes
Revises: 0001_initial_user_system
Create Date: 2026-12-20 00:00:00
"""

from __future__ import annotations

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa

revision: str = "0002_vip_access_passes"
down_revision: Union[str, None] = "0001_initial_user_system"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        "access_passes",
        sa.Column("id", sa.String(length=36), primary_key=True),
        sa.Column("pass_hash", sa.String(length=64), nullable=False, unique=True),
        sa.Column("code_hint", sa.String(length=32), nullable=False),
        sa.Column(
            "user_id",
            sa.String(length=36),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("max_uses", sa.Integer(), nullable=False),
        sa.Column("used_count", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("note", sa.String(length=128), nullable=False, server_default=""),
        sa.Column("created_by", sa.String(length=64), nullable=False),
        sa.Column("created_at", sa.BigInteger(), nullable=False),
        sa.Column("expires_at", sa.BigInteger(), nullable=False),
        sa.Column("revoked_at", sa.BigInteger(), nullable=True),
    )
    op.create_index("idx_access_passes_user_id", "access_passes", ["user_id"])


def downgrade() -> None:
    op.drop_index("idx_access_passes_user_id", table_name="access_passes")
    op.drop_table("access_passes")
