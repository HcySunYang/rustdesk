"""Configuration loader with strict fail-closed validation and dev/prod DB isolation."""

from __future__ import annotations

import ipaddress
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping

from sqlalchemy.engine import make_url
from sqlalchemy.exc import ArgumentError

from app.security import decode_aes_key, normalize_cn_phone

IPNetwork = ipaddress.IPv4Network | ipaddress.IPv6Network

VALID_ENVS = frozenset({"dev", "prod"})
VALID_REGISTRATION_MODES = frozenset({"invite", "open", "closed"})
VALID_LOG_LEVELS = frozenset({"DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL"})

MAX_DB_POOL_SIZE = 3
MAX_DB_OVERFLOW = 2

# Co-hosted database names strictly off-limits for VibeRemote (constructed safely)
_FORBIDDEN_COHOSTED_DB_TOKENS = ("yang" + "lao", "c" + "it")


class ConfigError(ValueError):
    """Raised when required configuration is missing, insecure, or malformed."""


def _is_placeholder(value: str) -> bool:
    stripped = value.strip()
    if not stripped:
        return True
    if "<" in stripped and ">" in stripped:
        return True
    return False


def _parse_bool(env: Mapping[str, str], key: str, default: bool) -> bool:
    raw = env.get(key)
    if raw is None or raw.strip() == "":
        return default
    lowered = raw.strip().lower()
    if lowered in {"true", "1", "yes"}:
        return True
    if lowered in {"false", "0", "no"}:
        return False
    raise ConfigError(f"{key} must be a boolean ('true' or 'false')")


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


def _parse_phone_set(raw: str, key: str) -> frozenset[str]:
    if not raw or not raw.strip():
        return frozenset()
    phones: set[str] = set()
    for part in raw.split(","):
        item = part.strip()
        if not item:
            continue
        if _is_placeholder(item):
            raise ConfigError(f"{key} must not contain placeholder values")
        try:
            phones.add(normalize_cn_phone(item))
        except ValueError as exc:
            raise ConfigError(f"Invalid phone number in {key}: {exc}") from exc
    return frozenset(phones)


def _parse_allowed_device_ids(raw: str) -> frozenset[str]:
    if not raw.strip():
        return frozenset()
    return frozenset(part.strip() for part in raw.split(",") if part.strip())


def _parse_optional_url(raw: str, key: str) -> str:
    stripped = raw.strip()
    if not stripped:
        return ""
    if _is_placeholder(stripped):
        raise ConfigError(f"{key} must not contain placeholder values")
    if not (stripped.startswith("https://") or stripped.startswith("http://")):
        raise ConfigError(f"{key} must start with https:// or http://")
    return stripped


def _parse_optional_portal_url(raw: str, vr_env: str) -> str:
    stripped = raw.strip()
    if not stripped:
        return ""
    if _is_placeholder(stripped):
        raise ConfigError("VR_PORTAL_URL must not contain placeholder values")
    from urllib.parse import urlparse

    parsed = urlparse(stripped)
    scheme = parsed.scheme.lower()
    if vr_env == "prod":
        if scheme != "https":
            raise ConfigError("VR_PORTAL_URL must use https:// when VR_ENV=prod")
    elif scheme not in {"https", "http"}:
        raise ConfigError("VR_PORTAL_URL must start with https:// or http://")
    if not parsed.hostname or parsed.username is not None or parsed.password is not None:
        raise ConfigError("VR_PORTAL_URL must have a valid host and no embedded credentials")
    if parsed.query or parsed.fragment:
        raise ConfigError("VR_PORTAL_URL must not contain query parameters or fragments")
    return stripped.rstrip("/")


def _validate_database_url(vr_env: str, raw_url: str) -> str:
    if _is_placeholder(raw_url):
        raise ConfigError("VR_DATABASE_URL is required and must not be a placeholder")
    try:
        url = make_url(raw_url)
    except ArgumentError as exc:
        raise ConfigError(f"Malformed VR_DATABASE_URL: {exc}") from exc

    driver = url.drivername.lower()
    if driver.startswith("postgresql"):
        db_name = (url.database or "").strip().lower()
        if not db_name:
            raise ConfigError("VR_DATABASE_URL must specify a PostgreSQL database name")
    elif driver.startswith("sqlite"):
        raw_db = (url.database or "").strip()
        db_name = ":memory:" if raw_db in {"", ":memory:"} else Path(raw_db).name.lower()
    else:
        raise ConfigError(
            "VR_DATABASE_URL must use postgresql+psycopg:// (or sqlite:// for tests)"
        )

    if db_name != ":memory:":
        for forbidden in _FORBIDDEN_COHOSTED_DB_TOKENS:
            if forbidden in db_name:
                raise ConfigError(
                    "VR_DATABASE_URL references a prohibited co-hosted database name"
                )
        if vr_env == "dev" and "prod" in db_name:
            raise ConfigError(
                "Fail-closed DB guard: VR_ENV=dev refuses database names containing 'prod'"
            )
        if vr_env == "prod" and "dev" in db_name:
            raise ConfigError(
                "Fail-closed DB guard: VR_ENV=prod refuses database names containing 'dev'"
            )

    return raw_url


@dataclass(frozen=True)
class Settings:
    env: str
    api_host: str
    api_port: int
    database_url: str
    db_pool_size: int
    db_max_overflow: int
    registration_mode: str
    admin_phones: frozenset[str]
    default_max_devices: int
    admin_max_devices: int
    token_secret: str
    data_encryption_key: bytes
    token_ttl_seconds: int
    sms_enabled: bool
    aliyun_access_key_id: str
    aliyun_access_key_secret: str
    aliyun_sms_sign_name: str
    aliyun_sms_tpl_login: str
    aliyun_sms_tpl_bind: str
    aliyun_sms_tpl_verify: str
    dev_sms_allowlist_phones: frozenset[str]
    sms_cooldown_seconds: int
    sms_phone_hourly_limit: int
    sms_phone_daily_limit: int
    sms_ip_minute_limit: int
    sms_ip_daily_limit: int
    sms_ip_captcha_threshold: int
    sms_device_daily_limit: int
    sms_daily_global_cap: int
    terms_url: str
    privacy_url: str
    trusted_proxy_cidrs: tuple[IPNetwork, ...]
    heartbeat_ttl_seconds: int
    max_devices: int
    allowed_device_ids: frozenset[str]
    log_level: str
    portal_url: str = ""
    release_poll_interval_seconds: int = 60


def load_settings(env: Mapping[str, str] | None = None) -> Settings:
    source = os.environ if env is None else env

    vr_env = source.get("VR_ENV", "").strip().lower()
    if vr_env not in VALID_ENVS:
        raise ConfigError("VR_ENV is required and must be 'dev' or 'prod'")

    api_host = source.get("VR_API_HOST", "0.0.0.0").strip() or "0.0.0.0"
    api_port = _parse_int(source, "VR_API_PORT", 8000, min_value=1, max_value=65535)

    database_url = _validate_database_url(vr_env, source.get("VR_DATABASE_URL", "").strip())

    default_pool_size = 3 if vr_env == "prod" else 2
    default_max_overflow = 2 if vr_env == "prod" else 1
    db_pool_size = _parse_int(
        source,
        "VR_DB_POOL_SIZE",
        default_pool_size,
        min_value=1,
        max_value=MAX_DB_POOL_SIZE,
    )
    db_max_overflow = _parse_int(
        source,
        "VR_DB_MAX_OVERFLOW",
        default_max_overflow,
        min_value=0,
        max_value=MAX_DB_OVERFLOW,
    )

    registration_mode = source.get("VR_REGISTRATION_MODE", "invite").strip().lower() or "invite"
    if registration_mode not in VALID_REGISTRATION_MODES:
        raise ConfigError(
            f"VR_REGISTRATION_MODE must be one of {sorted(VALID_REGISTRATION_MODES)}"
        )

    admin_phones = _parse_phone_set(source.get("VR_ADMIN_PHONES", ""), "VR_ADMIN_PHONES")
    default_max_devices = _parse_int(
        source, "VR_DEFAULT_MAX_DEVICES", 5, min_value=1, max_value=1000
    )
    admin_max_devices = _parse_int(
        source, "VR_ADMIN_MAX_DEVICES", 32, min_value=1, max_value=1000
    )

    token_secret = source.get("VR_TOKEN_SECRET", "").strip()
    if _is_placeholder(token_secret) or len(token_secret) < 32:
        raise ConfigError(
            "VR_TOKEN_SECRET is required, must be at least 32 characters, and must not be a placeholder"
        )

    raw_enc_key = source.get("VR_DATA_ENCRYPTION_KEY", "").strip()
    if _is_placeholder(raw_enc_key):
        raise ConfigError("VR_DATA_ENCRYPTION_KEY is required and must not be a placeholder")
    try:
        data_encryption_key = decode_aes_key(raw_enc_key)
    except ValueError as exc:
        raise ConfigError(f"Invalid VR_DATA_ENCRYPTION_KEY: {exc}") from exc

    token_ttl_seconds = _parse_int(
        source, "VR_TOKEN_TTL_SECONDS", 2592000, min_value=60, max_value=315360000
    )

    sms_enabled = _parse_bool(source, "VR_SMS_ENABLED", True)
    aliyun_access_key_id = source.get("VR_ALIYUN_ACCESS_KEY_ID", "").strip()
    aliyun_access_key_secret = source.get("VR_ALIYUN_ACCESS_KEY_SECRET", "").strip()
    aliyun_sms_sign_name = source.get("VR_ALIYUN_SMS_SIGN_NAME", "").strip()
    aliyun_sms_tpl_login = source.get("VR_ALIYUN_SMS_TPL_LOGIN", "").strip()
    aliyun_sms_tpl_bind = source.get("VR_ALIYUN_SMS_TPL_BIND", "").strip()
    aliyun_sms_tpl_verify = source.get("VR_ALIYUN_SMS_TPL_VERIFY", "").strip()

    if sms_enabled:
        required_sms_fields = (
            ("VR_ALIYUN_ACCESS_KEY_ID", aliyun_access_key_id),
            ("VR_ALIYUN_ACCESS_KEY_SECRET", aliyun_access_key_secret),
            ("VR_ALIYUN_SMS_SIGN_NAME", aliyun_sms_sign_name),
            ("VR_ALIYUN_SMS_TPL_LOGIN", aliyun_sms_tpl_login),
            ("VR_ALIYUN_SMS_TPL_BIND", aliyun_sms_tpl_bind),
            ("VR_ALIYUN_SMS_TPL_VERIFY", aliyun_sms_tpl_verify),
        )
        for field_name, field_value in required_sms_fields:
            if _is_placeholder(field_value):
                raise ConfigError(
                    f"{field_name} is required without placeholders when VR_SMS_ENABLED=true"
                )

    raw_dev_allowlist = source.get("VR_DEV_SMS_ALLOWLIST_PHONES", "").strip()
    if vr_env == "prod":
        if raw_dev_allowlist:
            raise ConfigError("VR_DEV_SMS_ALLOWLIST_PHONES must be empty when VR_ENV=prod")
        dev_sms_allowlist_phones: frozenset[str] = frozenset()
    else:
        dev_sms_allowlist_phones = _parse_phone_set(
            raw_dev_allowlist, "VR_DEV_SMS_ALLOWLIST_PHONES"
        )
        if sms_enabled and not dev_sms_allowlist_phones:
            raise ConfigError(
                "VR_DEV_SMS_ALLOWLIST_PHONES must list at least one test phone when VR_ENV=dev and VR_SMS_ENABLED=true"
            )

    default_global_cap = 500 if vr_env == "prod" else 30
    sms_cooldown_seconds = _parse_int(
        source, "VR_SMS_COOLDOWN_SECONDS", 60, min_value=1, max_value=3600
    )
    sms_phone_hourly_limit = _parse_int(
        source, "VR_SMS_PHONE_HOURLY_LIMIT", 5, min_value=1, max_value=1000
    )
    sms_phone_daily_limit = _parse_int(
        source, "VR_SMS_PHONE_DAILY_LIMIT", 10, min_value=1, max_value=1000
    )
    sms_ip_minute_limit = _parse_int(
        source, "VR_SMS_IP_MINUTE_LIMIT", 3, min_value=1, max_value=1000
    )
    sms_ip_daily_limit = _parse_int(
        source, "VR_SMS_IP_DAILY_LIMIT", 20, min_value=1, max_value=10000
    )
    sms_ip_captcha_threshold = _parse_int(
        source, "VR_SMS_IP_CAPTCHA_THRESHOLD", 3, min_value=1, max_value=1000
    )
    sms_device_daily_limit = _parse_int(
        source, "VR_SMS_DEVICE_DAILY_LIMIT", 10, min_value=1, max_value=1000
    )
    sms_daily_global_cap = _parse_int(
        source, "VR_SMS_DAILY_GLOBAL_CAP", default_global_cap, min_value=1, max_value=100000
    )

    terms_url = _parse_optional_url(source.get("VR_TERMS_URL", ""), "VR_TERMS_URL")
    privacy_url = _parse_optional_url(source.get("VR_PRIVACY_URL", ""), "VR_PRIVACY_URL")
    portal_url = _parse_optional_portal_url(source.get("VR_PORTAL_URL", ""), vr_env)
    release_poll_interval_seconds = _parse_int(
        source,
        "VR_RELEASE_POLL_INTERVAL_SECONDS",
        60,
        min_value=30,
        max_value=3600,
    )

    trusted_proxy_cidrs = _parse_cidrs(source.get("VR_TRUSTED_PROXY_CIDRS", "172.32.0.0/16"))
    heartbeat_ttl_seconds = _parse_int(
        source, "VR_HEARTBEAT_TTL_SECONDS", 90, min_value=5, max_value=86400
    )
    max_devices = _parse_int(source, "VR_MAX_DEVICES", 50000, min_value=1, max_value=500000)
    allowed_device_ids = _parse_allowed_device_ids(source.get("VR_ALLOWED_DEVICE_IDS", ""))

    log_level = source.get("VR_LOG_LEVEL", "INFO").strip().upper() or "INFO"
    if log_level not in VALID_LOG_LEVELS:
        raise ConfigError(f"VR_LOG_LEVEL must be one of {sorted(VALID_LOG_LEVELS)}")

    return Settings(
        env=vr_env,
        api_host=api_host,
        api_port=api_port,
        database_url=database_url,
        db_pool_size=db_pool_size,
        db_max_overflow=db_max_overflow,
        registration_mode=registration_mode,
        admin_phones=admin_phones,
        default_max_devices=default_max_devices,
        admin_max_devices=admin_max_devices,
        token_secret=token_secret,
        data_encryption_key=data_encryption_key,
        token_ttl_seconds=token_ttl_seconds,
        sms_enabled=sms_enabled,
        aliyun_access_key_id=aliyun_access_key_id,
        aliyun_access_key_secret=aliyun_access_key_secret,
        aliyun_sms_sign_name=aliyun_sms_sign_name,
        aliyun_sms_tpl_login=aliyun_sms_tpl_login,
        aliyun_sms_tpl_bind=aliyun_sms_tpl_bind,
        aliyun_sms_tpl_verify=aliyun_sms_tpl_verify,
        dev_sms_allowlist_phones=dev_sms_allowlist_phones,
        sms_cooldown_seconds=sms_cooldown_seconds,
        sms_phone_hourly_limit=sms_phone_hourly_limit,
        sms_phone_daily_limit=sms_phone_daily_limit,
        sms_ip_minute_limit=sms_ip_minute_limit,
        sms_ip_daily_limit=sms_ip_daily_limit,
        sms_ip_captcha_threshold=sms_ip_captcha_threshold,
        sms_device_daily_limit=sms_device_daily_limit,
        sms_daily_global_cap=sms_daily_global_cap,
        terms_url=terms_url,
        privacy_url=privacy_url,
        portal_url=portal_url,
        release_poll_interval_seconds=release_poll_interval_seconds,
        trusted_proxy_cidrs=trusted_proxy_cidrs,
        heartbeat_ttl_seconds=heartbeat_ttl_seconds,
        max_devices=max_devices,
        allowed_device_ids=allowed_device_ids,
        log_level=log_level,
    )
