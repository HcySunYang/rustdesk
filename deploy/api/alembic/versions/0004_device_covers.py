"""Create device_covers table for multi-tenant device cover images.

Revision ID: 0004_device_covers
Revises: 0003_device_remote_sessions
Create Date: 2027-01-01 00:00:00
"""

from __future__ import annotations

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa

revision: str = "0004_device_covers"
down_revision: Union[str, None] = "0003_device_remote_sessions"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        "device_covers",
        sa.Column("device_id", sa.String(length=64), nullable=False),
        sa.Column("cover_hash", sa.String(length=64), nullable=False),
        sa.Column("cover_source", sa.String(length=16), nullable=False),
        sa.Column("content_type", sa.String(length=32), nullable=False),
        sa.Column("size_bytes", sa.Integer(), nullable=False),
        sa.Column("image_bytes", sa.LargeBinary(), nullable=False),
        sa.Column("updated_at", sa.BigInteger(), nullable=False),
        sa.PrimaryKeyConstraint("device_id"),
    )


def downgrade() -> None:
    op.drop_table("device_covers")
