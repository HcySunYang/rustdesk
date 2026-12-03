"""Configuration loader with strict fail-closed validation."""

from __future__ import annotations

import ipaddress
import os
from dataclasses import dataclass
from typing import Mapping

from app.security import validate_password_hash_format

IPNetwork = ipaddress.IPv4Network | ipaddress.IPv6Network

VALID_LOG_LEVELS = frozenset({"DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL"})


class ConfigError(ValueError):
    """Raised when required configuration is missing, insecure, or malformed."""


def _is_placeholder(value: str) -> bool:
    stripped = value.strip()
    if not stripped:
        return True
    if "<" in stripped and ">" in stripped:
        return True
    return False


def _parse_int(
    env: Mapping[str, str],
    key: str,
    default: int,
    *,
    min_value: int,
    max_value: int,
) -> int:
    raw = env.get(key)
    if raw is None or raw.strip() == "":
        return default
    try:
        value = int(raw.strip())
    except ValueError as exc:
        raise ConfigError(f"{key} must be an integer") from exc
    if value < min_value or value > max_value:
        raise ConfigError(f"{key} must be between {min_value} and {max_value}")
    return value


def _parse_cidrs(raw: str) -> tuple[IPNetwork, ...]:
    networks: list[IPNetwork] = []
    for part in raw.split(","):
        item = part.strip()
        if not item:
            continue
        try:
            networks.append(ipaddress.ip_network(item, strict=False))
        except ValueError as exc:
            raise ConfigError(f"Invalid CIDR in VR_TRUSTED_PROXY_CIDRS: {item}") from exc
    return tuple(networks)


def _parse_allowed_device_ids(raw: str) -> frozenset[str]:
    if not raw.strip():
        return frozenset()
    items = {part.strip() for part in raw.split(",") if part.strip()}
    return frozenset(items)


@dataclass(frozen=True)
class Settings:
    api_host: str
    api_port: int
    db_path: str
    allow_register: bool
    admin_username: str
    admin_password_hash: str
    token_secret: str
    token_ttl_seconds: int
    trusted_proxy_cidrs: tuple[IPNetwork, ...]
    heartbeat_ttl_seconds: int
    log_level: str
    max_devices: int
    allowed_device_ids: frozenset[str]
    login_rate_limit_max: int
    login_rate_limit_window_seconds: int


def load_settings(env: Mapping[str, str] | None = None) -> Settings:
    source = os.environ if env is None else env

    allow_register_raw = source.get("VR_ALLOW_REGISTER", "false").strip().lower()
    if allow_register_raw != "false":
        raise ConfigError(
            "VR_ALLOW_REGISTER must be strictly 'false' (public registration is prohibited)"
        )

    api_host = source.get("VR_API_HOST", "0.0.0.0").strip() or "0.0.0.0"
    api_port = _parse_int(source, "VR_API_PORT", 8000, min_value=1, max_value=65535)

    db_path = source.get("VR_DB_PATH", "/data/vr.db").strip()
    if not db_path:
        raise ConfigError("VR_DB_PATH must not be empty")

    admin_username = source.get("VR_ADMIN_USERNAME", "owner").strip()
    if not admin_username or len(admin_username) > 64 or _is_placeholder(admin_username):
        raise ConfigError("VR_ADMIN_USERNAME must be a non-empty username without placeholders")

    admin_password_hash = source.get("VR_ADMIN_PASSWORD_HASH", "").strip()
    if _is_placeholder(admin_password_hash):
        raise ConfigError("VR_ADMIN_PASSWORD_HASH is required and must not be a placeholder")
    try:
        validate_password_hash_format(admin_password_hash)
    except ValueError as exc:
        raise ConfigError(f"Invalid VR_ADMIN_PASSWORD_HASH: {exc}") from exc

    token_secret = source.get("VR_TOKEN_SECRET", "").strip()
    if _is_placeholder(token_secret) or len(token_secret) < 32:
        raise ConfigError(
            "VR_TOKEN_SECRET is required, must be at least 32 characters, and must not be a placeholder"
        )

    token_ttl_seconds = _parse_int(
        source, "VR_TOKEN_TTL_SECONDS", 2592000, min_value=60, max_value=315360000
    )

    trusted_proxy_raw = source.get("VR_TRUSTED_PROXY_CIDRS", "172.32.0.0/16")
    trusted_proxy_cidrs = _parse_cidrs(trusted_proxy_raw)

    heartbeat_ttl_seconds = _parse_int(
        source, "VR_HEARTBEAT_TTL_SECONDS", 90, min_value=5, max_value=86400
    )

    log_level = source.get("VR_LOG_LEVEL", "INFO").strip().upper() or "INFO"
    if log_level not in VALID_LOG_LEVELS:
        raise ConfigError(f"VR_LOG_LEVEL must be one of {sorted(VALID_LOG_LEVELS)}")

    max_devices = _parse_int(source, "VR_MAX_DEVICES", 64, min_value=1, max_value=10000)
    allowed_device_ids = _parse_allowed_device_ids(source.get("VR_ALLOWED_DEVICE_IDS", ""))

    login_rate_limit_max = _parse_int(
        source, "VR_LOGIN_RATE_LIMIT_MAX", 10, min_value=1, max_value=1000
    )
    login_rate_limit_window_seconds = _parse_int(
        source, "VR_LOGIN_RATE_LIMIT_WINDOW_SECONDS", 300, min_value=10, max_value=86400
    )

    return Settings(
        api_host=api_host,
        api_port=api_port,
        db_path=db_path,
        allow_register=False,
        admin_username=admin_username,
        admin_password_hash=admin_password_hash,
        token_secret=token_secret,
        token_ttl_seconds=token_ttl_seconds,
        trusted_proxy_cidrs=trusted_proxy_cidrs,
        heartbeat_ttl_seconds=heartbeat_ttl_seconds,
        log_level=log_level,
        max_devices=max_devices,
        allowed_device_ids=allowed_device_ids,
        login_rate_limit_max=login_rate_limit_max,
        login_rate_limit_window_seconds=login_rate_limit_window_seconds,
    )
