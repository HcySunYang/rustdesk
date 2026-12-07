"""Alembic migration environment reading VR_DATABASE_URL from environment."""

from __future__ import annotations

import os
from logging.config import fileConfig

from alembic import context
from sqlalchemy import engine_from_config, pool

from app.config import _validate_database_url
from app.models import Base

config = context.config

if config.config_file_name is not None:
    fileConfig(config.config_file_name)

target_metadata = Base.metadata


def _get_database_url() -> str:
    raw_url = os.environ.get("VR_DATABASE_URL", "").strip()
    if not raw_url:
        raw_url = config.get_main_option("sqlalchemy.url", "").strip()
    if not raw_url:
        raise RuntimeError("VR_DATABASE_URL must be set to run Alembic migrations")

    vr_env = os.environ.get("VR_ENV", "").strip().lower()
    if vr_env not in {"dev", "prod"}:
        raise RuntimeError("VR_ENV must be set strictly to 'dev' or 'prod'")
    _validate_database_url(vr_env, raw_url)
    return raw_url


def run_migrations_offline() -> None:
    url = _get_database_url()
    context.configure(
        url=url,
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
    )
    with context.begin_transaction():
        context.run_migrations()


def run_migrations_online() -> None:
    url = _get_database_url()
    configuration = config.get_section(config.config_ini_section, {})
    configuration["sqlalchemy.url"] = url

    connectable = engine_from_config(
        configuration,
        prefix="sqlalchemy.",
        poolclass=pool.NullPool,
    )
    with connectable.connect() as connection:
        context.configure(connection=connection, target_metadata=target_metadata)
        with context.begin_transaction():
            context.run_migrations()


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
