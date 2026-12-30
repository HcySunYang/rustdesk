"""Add remote_sessions_json and pending_disconnect_json columns to devices table.

Revision ID: 0003_device_remote_sessions
Revises: 0002_vip_access_passes
Create Date: 2026-12-30 00:00:00
"""

from __future__ import annotations

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa

revision: str = "0003_device_remote_sessions"
down_revision: Union[str, None] = "0002_vip_access_passes"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column(
        "devices",
        sa.Column(
            "remote_sessions_json",
            sa.Text(),
            nullable=False,
            server_default="[]",
        ),
    )
    op.add_column(
        "devices",
        sa.Column(
            "pending_disconnect_json",
            sa.Text(),
            nullable=False,
            server_default="{}",
        ),
    )


def downgrade() -> None:
    with op.batch_alter_table("devices") as batch_op:
        batch_op.drop_column("pending_disconnect_json")
        batch_op.drop_column("remote_sessions_json")
