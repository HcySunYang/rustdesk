"""VibeRemote v2 multi-user SMS auth, address book & heartbeat FastAPI application."""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import logging
import re
import secrets
from contextlib import asynccontextmanager
from typing import Any, Callable

from fastapi import FastAPI, Query, Request
from fastapi.responses import JSONResponse, PlainTextResponse, Response
from sqlalchemy.exc import IntegrityError

from app.config import Settings, load_settings
from app.release_cache import ReleaseCache, ReleaseFetcher
from app.signal import SignalHub, register_signal_routes
from app.db import (
    ALLOWED_COVER_CONTENT_TYPES,
    AccessPassAdminTargetError,
    AccessPassExhaustedError,
    AccessPassExpiredError,
    AccessPassInvalidError,
    AccessPassNotFoundError,
    AccountDisabledError,
    Database,
    DeviceLimitExceededError,
    DeviceNotBoundError,
    DeviceOwnershipMismatchError,
    DeviceQuotaExceededError,
    InvalidInviteError,
    InviteRequiredError,
    MAX_DEVICE_COVER_BYTES,
    PENDING_DISCONNECT_TTL_SECONDS,
    PhoneAlreadyRegisteredError,
    RegistrationClosedError,
    VALID_COVER_SOURCES,
    detect_cover_image_content_type,
    sanitize_remote_sessions,
)
from app.security import (
    ACCESS_PASS_RE,
    AccessPassRateLimiter,
    RebindTicketStore,
    SliderCaptchaStore,
    compute_phone_hmac,
    decrypt_phone,
    encrypt_phone,
    format_access_pass_code,
    format_invite_code,
    generate_access_pass_code,
    generate_access_token,
    generate_invite_code,
    hash_access_pass,
    hash_token,
    mask_access_pass_code,
    mask_phone,
    normalize_access_pass_code,
    normalize_cn_phone,
    normalize_invite_code,
    resolve_client_ip,
)
from app.sms import (
    SMS_CODE_LENGTH,
    SMS_VALID_TIME_SECONDS,
    AliyunPnvsSmsProvider,
    DisabledSmsProvider,
    SmsProvider,
)

DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{3,64}$")
OTP_CODE_RE = re.compile(r"^\d{6}$")
AVATAR_COLOR_RE = re.compile(r"^[A-Za-z0-9_-]{1,16}$")

VALID_SMS_SCENES = frozenset({"login", "bind_old", "bind_new", "delete_account"})

MAX_JSON_BODY_BYTES = 262_144
MAX_AUDIT_BODY_BYTES = 65_536
MAX_AB_DATA_CHARS = 262_144
MAX_AB_TAGS = 512
MAX_AB_PEERS = 1024
MAX_ONLINE_QUERY_IDS = 512
MAX_CONNS_ITEMS = 64

CONNECT_TICKET_TTL_SECONDS = 45
CONNECT_TICKET_MIN_LEN = 16
CONNECT_TICKET_MAX_LEN = 128

OTP_MAX_FAILURES = 5
OTP_LOCKOUT_WINDOW_SECONDS = 900

MAX_PHONE_LOCKS = 4096

logger = logging.getLogger("vr.api")


class _RequestBodyError(Exception):
    def __init__(self, status_code: int, message: str, error_code: str = "INVALID_REQUEST") -> None:
        super().__init__(message)
        self.status_code = status_code
        self.message = message
        self.error_code = error_code


class _KeyedAsyncLockPool:
    """Bounded per-key asyncio.Lock pool to serialize per-phone operations (L0 anti-TOCTOU)."""

    def __init__(self, max_keys: int = MAX_PHONE_LOCKS) -> None:
        self._max_keys = max_keys
        self._locks: dict[str, asyncio.Lock] = {}

    def get(self, key: str) -> asyncio.Lock:
        lock = self._locks.get(key)
        if lock is not None:
            return lock
        if len(self._locks) >= self._max_keys:
            removable = [k for k, lk in self._locks.items() if not lk.locked()]
            for k in removable[: max(1, len(self._locks) // 4)]:
                self._locks.pop(k, None)
        lock = asyncio.Lock()
        self._locks[key] = lock
        return lock


def _error_response(
    status_code: int,
    message: str,
    error_code: str,
    *,
    retry_after: int | None = None,
    extra: dict[str, Any] | None = None,
) -> JSONResponse:
    content: dict[str, Any] = {
        "error": message,
        "error_code": error_code,
    }
    if retry_after is not None:
        content["retry_after"] = max(1, int(retry_after))
    if extra:
        content.update(extra)
    return JSONResponse(status_code=status_code, content=content)


def _truncate_str(value: Any, max_len: int) -> str:
    if value is None:
        return ""
    if not isinstance(value, str):
        value = str(value)
    return value[:max_len]


def _has_control_chars(value: str) -> bool:
    return any(ord(ch) < 32 or ord(ch) == 127 for ch in value)


def _if_none_match_matches(header_value: str | None, cover_hash: str) -> bool:
    """Evaluate HTTP If-None-Match against a hex SHA-256 ETag value."""
    if not header_value or not cover_hash:
        return False
    for raw_part in header_value.split(","):
        candidate = raw_part.strip()
        if not candidate:
            continue
        if candidate == "*":
            return True
        if candidate.startswith("W/") or candidate.startswith("w/"):
            candidate = candidate[2:].strip()
        if len(candidate) >= 2 and candidate[0] == '"' and candidate[-1] == '"':
            candidate = candidate[1:-1]
        if hmac.compare_digest(candidate, cover_hash):
            return True
    return False


async def _read_bounded_binary_body(request: Request, max_bytes: int) -> bytes:
    """Stream request body into memory while enforcing a hard byte limit."""
    raw_content_length = request.headers.get("content-length")
    if raw_content_length is not None:
        try:
            declared = int(raw_content_length.strip())
        except ValueError:
            declared = -1
        if declared > max_bytes:
            raise _RequestBodyError(
                413,
                f"Cover image exceeds {max_bytes} bytes limit",
                "COVER_IMAGE_TOO_LARGE",
            )

    buf = bytearray()
    async for chunk in request.stream():
        if not chunk:
            continue
        if len(buf) + len(chunk) > max_bytes:
            raise _RequestBodyError(
                413,
                f"Cover image exceeds {max_bytes} bytes limit",
                "COVER_IMAGE_TOO_LARGE",
            )
        buf.extend(chunk)
    return bytes(buf)


def _build_user_payload(
    user: dict[str, Any],
    bound_devices_count: int,
    *,
    effective_admin: bool | None = None,
) -> dict[str, Any]:
    is_admin = (user["role"] == "admin") if effective_admin is None else bool(effective_admin)
    return {
        "uid": user["id"],
        "name": user["username"],
        "display_name": user["display_name"],
        "masked_phone": user["phone_masked"],
        "avatar": "",
        "avatar_color": user["avatar_color"],
        "role": "admin" if is_admin else "user",
        "status": 1 if user["status"] == "active" else 0,
        "is_admin": is_admin,
        "max_devices": int(user["max_devices"]),
        "bound_devices_count": int(bound_devices_count),
        "allow_passwordless": bool(user["allow_passwordless"]),
        "onboarding_done": bool(user["onboarding_done"]),
        "info": {
            "email_verification": False,
            "email_alarm_notification": False,
            "login_device_whitelist": [],
            "other": {},
        },
    }


def _format_invite_item(inv: dict[str, Any], now: int) -> dict[str, Any]:
    expires_at = inv["expires_at"]
    used_count = int(inv["used_count"])
    max_uses = int(inv["max_uses"])
    expired = expires_at is not None and expires_at <= now
    exhausted = used_count >= max_uses
    revoked = bool(expired and exhausted)
    return {
        "code": inv["code"],
        "formatted_code": format_invite_code(inv["code"]),
        "max_uses": max_uses,
        "used_count": used_count,
        "remaining_uses": max(0, max_uses - used_count),
        "note": inv["note"],
        "created_by": inv["created_by"],
        "expires_at": expires_at,
        "revoked": revoked,
        "expired": expired,
        "is_active": (not expired and not exhausted),
        "created_at": int(inv["created_at"]),
    }


async def _parse_json_object(
    request: Request,
    *,
    max_bytes: int = MAX_JSON_BODY_BYTES,
    allow_empty: bool = False,
) -> dict[str, Any]:
    body = await request.body()
    if len(body) > max_bytes:
        raise _RequestBodyError(413, "Payload too large", "PAYLOAD_TOO_LARGE")
    if not body or not body.strip():
        if allow_empty:
            return {}
        raise _RequestBodyError(400, "Invalid JSON payload", "INVALID_JSON")
    try:
        parsed = json.loads(body.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise _RequestBodyError(400, "Invalid JSON payload", "INVALID_JSON") from exc
    if not isinstance(parsed, dict):
        raise _RequestBodyError(400, "Invalid JSON payload", "INVALID_JSON")
    return parsed


def _validate_device_identity(payload: dict[str, Any]) -> tuple[str, str]:
    raw_id = payload.get("id")
    raw_uuid = payload.get("uuid")
    if not isinstance(raw_id, str) or not DEVICE_ID_RE.fullmatch(raw_id):
        raise _RequestBodyError(400, "Invalid device id", "INVALID_DEVICE_ID")
    if not isinstance(raw_uuid, str):
        raise _RequestBodyError(400, "Invalid device uuid", "INVALID_DEVICE_UUID")
    device_uuid = raw_uuid.strip()
    if not device_uuid or len(device_uuid) > 128:
        raise _RequestBodyError(400, "Invalid device uuid", "INVALID_DEVICE_UUID")
    return raw_id, device_uuid


def _validate_and_normalize_ab(data_raw: Any) -> str:
    if not isinstance(data_raw, str) or len(data_raw) > MAX_AB_DATA_CHARS:
        raise ValueError("data must be a bounded JSON string")
    try:
        inner = json.loads(data_raw)
    except ValueError as exc:
        raise ValueError("data must be valid JSON") from exc
    if not isinstance(inner, dict):
        raise ValueError("address book root must be a JSON object")

    tags = inner.get("tags", [])
    if not isinstance(tags, list) or len(tags) > MAX_AB_TAGS:
        raise ValueError("tags must be a list")
    normalized_tags: list[str] = []
    for tag in tags:
        if not isinstance(tag, str) or len(tag) > 128:
            raise ValueError("each tag must be a short string")
        normalized_tags.append(tag)

    peers = inner.get("peers", [])
    if not isinstance(peers, list) or len(peers) > MAX_AB_PEERS:
        raise ValueError("peers must be a list")
    normalized_peers: list[dict[str, Any]] = []
    for peer in peers:
        if not isinstance(peer, dict):
            raise ValueError("each peer must be an object")
        pid = peer.get("id")
        if not isinstance(pid, str) or not pid.strip() or len(pid) > 128:
            raise ValueError("each peer must have a non-empty string id")
        normalized_peers.append(dict(peer))

    raw_tag_colors = inner.get("tag_colors", "{}")
    if isinstance(raw_tag_colors, str):
        try:
            parsed_colors = json.loads(raw_tag_colors)
        except ValueError as exc:
            raise ValueError("tag_colors string must be valid JSON") from exc
        if not isinstance(parsed_colors, dict):
            raise ValueError("tag_colors must decode to an object")
        tag_colors_str = json.dumps(parsed_colors, separators=(",", ":"), ensure_ascii=False)
    elif isinstance(raw_tag_colors, dict):
        tag_colors_str = json.dumps(raw_tag_colors, separators=(",", ":"), ensure_ascii=False)
    else:
        raise ValueError("tag_colors must be a JSON object or JSON object string")

    canonical = {
        "tags": normalized_tags,
        "peers": normalized_peers,
        "tag_colors": tag_colors_str,
    }
    return json.dumps(canonical, separators=(",", ":"), ensure_ascii=False)


def _extract_bearer_token(request: Request) -> str | None:
    auth = request.headers.get("authorization")
    if not auth:
        return None
    parts = auth.split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return None
    token = parts[1].strip()
    if not token or len(token) > 512:
        return None
    return token


def create_app(
    settings: Settings | None = None,
    *,
    sms_provider: SmsProvider | None = None,
    release_fetcher: ReleaseFetcher | None = None,
    signal_hub: SignalHub | None = None,
    time_fn: Callable[[], float] | None = None,
    auto_create_tables: bool | None = None,
) -> FastAPI:
    cfg = load_settings() if settings is None else settings

    logging.basicConfig(
        level=getattr(logging, cfg.log_level, logging.INFO),
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    logger.setLevel(getattr(logging, cfg.log_level, logging.INFO))

    db = Database(
        cfg.database_url,
        pool_size=cfg.db_pool_size,
        max_overflow=cfg.db_max_overflow,
        max_devices=cfg.max_devices,
        time_fn=time_fn,
        auto_create_tables=auto_create_tables,
    )

    if sms_provider is not None:
        provider: SmsProvider = sms_provider
    elif cfg.sms_enabled:
        provider = AliyunPnvsSmsProvider(cfg)
    else:
        provider = DisabledSmsProvider()

    captcha_store = SliderCaptchaStore(cfg.token_secret, time_fn=time_fn)
    rebind_store = RebindTicketStore(cfg.token_secret, time_fn=time_fn)
    pass_rate_limiter = AccessPassRateLimiter(time_fn=time_fn)
    release_cache = ReleaseCache(
        cfg.portal_url,
        poll_interval_seconds=cfg.release_poll_interval_seconds,
        fetcher=release_fetcher,
    )
    hub = SignalHub(time_fn=time_fn) if signal_hub is None else signal_hub
    phone_locks = _KeyedAsyncLockPool()
    quota_lock = asyncio.Lock()
    admin_phone_hmacs = frozenset(
        compute_phone_hmac(p, cfg.token_secret) for p in cfg.admin_phones
    )

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        logger.info(
            "vr/api started (env=%s, registration_mode=%s, sms_enabled=%s, heartbeat_ttl=%ds, release_cache=%s)",
            cfg.env,
            cfg.registration_mode,
            cfg.sms_enabled,
            cfg.heartbeat_ttl_seconds,
            release_cache.enabled,
        )
        release_cache.start()
        try:
            yield
        finally:
            await hub.close_all()
            await release_cache.stop()
            db.close()

    app = FastAPI(
        title="vr-api",
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
        lifespan=lifespan,
    )
    app.state.settings = cfg
    app.state.db = db
    app.state.sms_provider = provider
    app.state.captcha_store = captcha_store
    app.state.rebind_store = rebind_store
    app.state.pass_rate_limiter = pass_rate_limiter
    app.state.release_cache = release_cache
    app.state.signal_hub = hub

    @app.middleware("http")
    async def security_headers_middleware(request: Request, call_next):
        response = await call_next(request)
        if request.url.path.startswith("/api/"):
            response.headers.setdefault("Cache-Control", "no-store")
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        return response

    @app.exception_handler(_RequestBodyError)
    async def handle_body_error(_request: Request, exc: _RequestBodyError) -> JSONResponse:
        return _error_response(exc.status_code, exc.message, exc.error_code)

    @app.exception_handler(Exception)
    async def handle_unexpected_error(_request: Request, _exc: Exception) -> JSONResponse:
        logger.error("Unhandled internal error during request processing")
        return _error_response(500, "Internal server error", "INTERNAL_ERROR")

    def get_client_ip(request: Request) -> str:
        direct_host = request.client.host if request.client else None
        return resolve_client_ip(
            direct_host,
            request.headers.get("x-real-ip"),
            cfg.trusted_proxy_cidrs,
        )

    def _is_effective_admin(user: dict[str, Any]) -> bool:
        return (
            user.get("role") == "admin"
            and user.get("phone_hmac") in admin_phone_hmacs
        )

    def build_user_payload(user: dict[str, Any], bound_devices_count: int) -> dict[str, Any]:
        return _build_user_payload(
            user,
            bound_devices_count,
            effective_admin=_is_effective_admin(user),
        )

    def authenticate(request: Request) -> tuple[str, dict[str, Any], dict[str, Any]] | None:
        token = _extract_bearer_token(request)
        if token is None:
            return None
        token_hash = hash_token(token, cfg.token_secret)
        result = db.get_valid_session_with_user(token_hash)
        if result is None:
            return None
        session_dict, user_dict = result
        return token_hash, session_dict, user_dict

    async def authenticate_async(
        request: Request,
    ) -> tuple[str, dict[str, Any], dict[str, Any]] | None:
        return await asyncio.to_thread(authenticate, request)

    def unauthorized_response() -> JSONResponse:
        return _error_response(401, "Unauthorized", "UNAUTHORIZED")

    def forbidden_response(message: str = "Forbidden", code: str = "FORBIDDEN") -> JSONResponse:
        return _error_response(403, message, code)

    def check_device_whitelist(device_id: str) -> JSONResponse | None:
        if cfg.allowed_device_ids and device_id not in cfg.allowed_device_ids:
            return _error_response(403, "Device ID is not allowed", "DEVICE_NOT_ALLOWED")
        return None

    def decrypt_user_phone_digits(user: dict[str, Any]) -> str | None:
        enc = user.get("phone_e164_enc")
        if not enc:
            return None
        try:
            e164 = decrypt_phone(enc, cfg.data_encryption_key)
            return normalize_cn_phone(e164)
        except ValueError:
            logger.error("Failed to decrypt phone_e164_enc for uid=%s", user["id"])
            return None

    async def verify_otp_or_error(
        *,
        phone_digits: str,
        phone_hmac: str,
        code: str,
        scene: str,
        client_ip: str,
        device_uuid: str = "",
    ) -> JSONResponse | None:
        if not isinstance(code, str) or not OTP_CODE_RE.fullmatch(code.strip()):
            return _error_response(400, "请输入 6 位数字验证码", "INVALID_CODE")
        clean_code = code.strip()
        now = db.now()

        fail_timestamps = await asyncio.to_thread(
            db.get_otp_fail_timestamps,
            phone_hmac=phone_hmac,
            scene=scene,
            now=now,
            window_seconds=OTP_LOCKOUT_WINDOW_SECONDS,
        )
        if len(fail_timestamps) >= OTP_MAX_FAILURES:
            oldest_relevant = fail_timestamps[-OTP_MAX_FAILURES]
            retry_after = max(1, oldest_relevant + OTP_LOCKOUT_WINDOW_SECONDS - now)
            return _error_response(
                429,
                "验证码错误次数过多，请 15 分钟后再试",
                "OTP_LOCKED",
                retry_after=retry_after,
            )

        out_id = await asyncio.to_thread(
            db.get_recent_send_out_id,
            phone_hmac=phone_hmac,
            scene=scene,
            now=now,
            valid_seconds=SMS_VALID_TIME_SECONDS,
        )
        if not out_id:
            await asyncio.to_thread(
                db.record_sms_audit,
                phone_hmac=phone_hmac,
                scene=scene,
                action="verify_fail",
                client_ip=client_ip,
                device_uuid=device_uuid,
                out_id="",
                provider_code="NO_ACTIVE_SEND",
            )
            return _error_response(
                400,
                "验证码不正确或已过期，请检查后重新输入",
                "INVALID_OTP",
            )
        try:
            verify_res = await provider.verify_code(
                phone_digits=phone_digits,
                code=clean_code,
                scene=scene,
                out_id=out_id,
            )
        except Exception:
            logger.warning(
                "SMS verify provider error phone=%s scene=%s",
                mask_phone(phone_digits),
                scene,
            )
            return _error_response(
                503,
                "短信验证服务暂时不可用，请稍后重试",
                "SMS_PROVIDER_ERROR",
            )

        if not verify_res.valid:
            await asyncio.to_thread(
                db.record_sms_audit,
                phone_hmac=phone_hmac,
                scene=scene,
                action="verify_fail",
                client_ip=client_ip,
                device_uuid=device_uuid,
                out_id=out_id or "",
                provider_code=verify_res.provider_code[:64],
            )
            return _error_response(
                400,
                "验证码不正确或已过期，请检查后重新输入",
                "INVALID_OTP",
            )

        await asyncio.to_thread(
            db.record_sms_audit,
            phone_hmac=phone_hmac,
            scene=scene,
            action="verify_ok",
            client_ip=client_ip,
            device_uuid=device_uuid,
            out_id=out_id or "",
            provider_code=verify_res.provider_code[:64],
        )
        return None

    # ------------------------------------------------------------------
    # 1. Health & Readiness
    # ------------------------------------------------------------------
    @app.get("/health")
    async def health() -> dict[str, str]:
        return {"status": "ok"}

    @app.get("/ready")
    def ready() -> JSONResponse:
        if db.check_ready():
            return JSONResponse(
                status_code=200,
                content={
                    "status": "ready",
                    "active_signal_connections": hub.active_count,
                },
            )
        return JSONResponse(status_code=503, content={"status": "not_ready"})

    # ------------------------------------------------------------------
    # 2. Legacy Password Auth Disabled + Login Options Compatibility
    # ------------------------------------------------------------------
    @app.get("/api/login-options")
    async def login_options() -> list[str]:
        return []

    @app.post("/api/login")
    async def legacy_password_login() -> JSONResponse:
        return _error_response(
            403,
            "Password login is disabled; please use SMS login",
            "PASSWORD_LOGIN_DISABLED",
        )

    @app.post("/api/register")
    @app.post("/api/signup")
    @app.post("/api/users/register")
    async def legacy_registration_disabled() -> JSONResponse:
        return _error_response(
            403,
            "Password registration is disabled; please use SMS login",
            "PASSWORD_LOGIN_DISABLED",
        )

    # ------------------------------------------------------------------
    # 3. SMS Auth Endpoints (/api/vr/auth/*)
    # ------------------------------------------------------------------
    @app.get("/api/vr/auth/config")
    async def vr_auth_config() -> JSONResponse:
        return JSONResponse(
            status_code=200,
            content={
                "sms_enabled": cfg.sms_enabled,
                "registration_mode": cfg.registration_mode,
                "invite_required_for_signup": cfg.registration_mode == "invite",
                "code_length": SMS_CODE_LENGTH,
                "cooldown_seconds": cfg.sms_cooldown_seconds,
                "terms_url": cfg.terms_url,
                "privacy_url": cfg.privacy_url,
            },
        )

    @app.post("/api/vr/auth/captcha")
    async def vr_auth_captcha() -> JSONResponse:
        challenge = captcha_store.create_challenge()
        return JSONResponse(
            status_code=200,
            content={
                "challenge_id": challenge.challenge_id,
                "target_ratio": challenge.target_ratio,
                "expires_in": challenge.expires_in,
            },
        )

    @app.post("/api/vr/auth/sms/send")
    async def vr_auth_sms_send(request: Request) -> JSONResponse:
        payload = await _parse_json_object(request)
        scene = str(payload.get("scene") or "login").strip().lower()
        if scene not in VALID_SMS_SCENES:
            return _error_response(400, "Invalid SMS scene", "INVALID_SCENE")

        device_uuid = _truncate_str(payload.get("device_uuid"), 128).strip()
        raw_invite = payload.get("invite_code")
        norm_invite = normalize_invite_code(raw_invite) if isinstance(raw_invite, str) else ""
        captcha_payload = payload.get("captcha")
        client_ip = get_client_ip(request)

        current_user: dict[str, Any] | None = None
        if scene in {"bind_old", "delete_account"}:
            auth = await authenticate_async(request)
            if auth is None:
                return unauthorized_response()
            _tok, _sess, current_user = auth
            # Strictly IGNORE request phone; decrypt current user's bound phone!
            phone_digits = decrypt_user_phone_digits(current_user)
            if phone_digits is None:
                return _error_response(400, "No bound phone number found", "PHONE_NOT_BOUND")
        elif scene == "bind_new":
            auth = await authenticate_async(request)
            if auth is None:
                return unauthorized_response()
            _tok, _sess, current_user = auth
            try:
                phone_digits = normalize_cn_phone(str(payload.get("phone") or ""))
            except ValueError:
                return _error_response(400, "请输入正确的 11 位中国大陆手机号", "INVALID_PHONE")
        else:
            # scene == "login"
            try:
                phone_digits = normalize_cn_phone(str(payload.get("phone") or ""))
            except ValueError:
                return _error_response(400, "请输入正确的 11 位中国大陆手机号", "INVALID_PHONE")

        phone_hmac = compute_phone_hmac(phone_digits, cfg.token_secret)
        masked = mask_phone(phone_digits)

        # L0: Per-phone serialization lock (eliminates same-phone concurrent bypass)
        async with phone_locks.get(phone_hmac):
            if scene == "bind_new":
                existing = await asyncio.to_thread(db.get_user_by_phone_hmac, phone_hmac)
                if existing is not None:
                    return _error_response(
                        409,
                        "该手机号已被其他账号绑定",
                        "PHONE_ALREADY_REGISTERED",
                    )

            # Dev-only SMS allowlist guard (fail-closed before calling Aliyun)
            if cfg.env == "dev" and (cfg.sms_enabled or cfg.dev_sms_allowlist_phones):
                if phone_digits not in cfg.dev_sms_allowlist_phones:
                    return _error_response(
                        403,
                        "开发环境仅允许向测试白名单手机号发送真实短信",
                        "DEV_PHONE_NOT_ALLOWED",
                    )

            # Invite / registration gating (BEFORE calling Aliyun to save SMS cost!)
            if scene == "login":
                existing = await asyncio.to_thread(db.get_user_by_phone_hmac, phone_hmac)
                if existing is not None:
                    if existing["status"] == "disabled":
                        return _error_response(403, "账号已被停用", "ACCOUNT_DISABLED")
                elif phone_digits not in cfg.admin_phones:
                    if cfg.registration_mode == "closed":
                        return _error_response(
                            403,
                            "当前暂未开放新用户注册",
                            "REGISTRATION_CLOSED",
                        )
                    if cfg.registration_mode == "invite":
                        if not norm_invite:
                            return _error_response(
                                403,
                                "内测期间新用户注册需填写邀请码",
                                "INVITE_REQUIRED",
                            )
                        if not await asyncio.to_thread(db.is_invite_valid, norm_invite):
                            return _error_response(
                                403,
                                "邀请码无效、已过期或已用尽",
                                "INVALID_INVITE",
                            )

            reserved_out_id = f"vr_{cfg.env}_{secrets.token_hex(8)}"
            # Cross-phone atomic quota check + pre-reservation (released BEFORE network I/O)
            async with quota_lock:
                now = db.now()
                stats = await asyncio.to_thread(
                    db.get_sms_send_stats,
                    phone_hmac=phone_hmac,
                    client_ip=client_ip,
                    device_uuid=device_uuid,
                    now=now,
                )

                # L4: Global daily budget circuit breaker
                global_daily = stats["global_daily_count"]
                if global_daily >= cfg.sms_daily_global_cap:
                    logger.error(
                        "SMS global daily cap reached (%d/%d)",
                        global_daily,
                        cfg.sms_daily_global_cap,
                    )
                    return _error_response(
                        503,
                        "今日短信服务已达安全上限，请明日再试",
                        "SMS_BUDGET_EXCEEDED",
                    )
                if global_daily >= int(cfg.sms_daily_global_cap * 0.8):
                    logger.warning(
                        "SMS global daily usage >= 80%% (%d/%d)",
                        global_daily,
                        cfg.sms_daily_global_cap,
                    )

                # L1: Per-phone cooldown, hourly, daily
                last_send = stats["last_phone_send_at"]
                if last_send is not None and (now - last_send) < cfg.sms_cooldown_seconds:
                    retry_after = cfg.sms_cooldown_seconds - (now - last_send)
                    return _error_response(
                        429,
                        f"发送过于频繁，请 {retry_after} 秒后重试",
                        "SMS_COOLDOWN",
                        retry_after=retry_after,
                    )

                hourly_ts: list[int] = stats["phone_hourly_timestamps"]
                if len(hourly_ts) >= cfg.sms_phone_hourly_limit:
                    oldest = hourly_ts[0]
                    retry_after = max(1, oldest + 3600 - now)
                    return _error_response(
                        429,
                        "当前手机号每小时获取验证码次数已达上限，请稍后再试",
                        "SMS_PHONE_HOURLY_LIMIT",
                        retry_after=retry_after,
                    )

                if stats["phone_daily_count"] >= cfg.sms_phone_daily_limit:
                    retry_after = max(1, (stats["day_start"] + 86400) - now)
                    return _error_response(
                        429,
                        "当前手机号今日获取验证码次数已达上限",
                        "SMS_PHONE_DAILY_LIMIT",
                        retry_after=retry_after,
                    )

                # L2: Per-IP minute, daily & 10-minute captcha escalation
                ip_min_ts: list[int] = stats["ip_minute_timestamps"]
                if len(ip_min_ts) >= cfg.sms_ip_minute_limit:
                    oldest = ip_min_ts[0]
                    retry_after = max(1, oldest + 60 - now)
                    return _error_response(
                        429,
                        "操作过于频繁，请稍后再试",
                        "SMS_IP_MINUTE_LIMIT",
                        retry_after=retry_after,
                    )

                if stats["ip_daily_count"] >= cfg.sms_ip_daily_limit:
                    retry_after = max(1, (stats["day_start"] + 86400) - now)
                    return _error_response(
                        429,
                        "当前网络今日获取验证码次数已达上限",
                        "SMS_IP_DAILY_LIMIT",
                        retry_after=retry_after,
                    )

                if stats["ip_10m_count"] >= cfg.sms_ip_captcha_threshold:
                    captcha_ok = False
                    if isinstance(captcha_payload, dict):
                        captcha_ok = captcha_store.verify_and_consume(
                            challenge_id=captcha_payload.get("challenge_id"),
                            ratio=captcha_payload.get("ratio"),
                            duration_ms=captcha_payload.get("duration_ms"),
                        )
                    if not captcha_ok:
                        return _error_response(
                            428,
                            "请先完成滑块安全验证",
                            "CAPTCHA_REQUIRED",
                        )

                # L3: Per-device daily limit
                if device_uuid and stats["device_daily_count"] >= cfg.sms_device_daily_limit:
                    retry_after = max(1, (stats["day_start"] + 86400) - now)
                    return _error_response(
                        429,
                        "当前设备今日获取验证码次数已达上限",
                        "SMS_DEVICE_DAILY_LIMIT",
                        retry_after=retry_after,
                    )

                audit_id = await asyncio.to_thread(
                    db.reserve_sms_send_audit,
                    phone_hmac=phone_hmac,
                    scene=scene,
                    client_ip=client_ip,
                    device_uuid=device_uuid,
                    out_id=reserved_out_id,
                )

            # Send SMS via provider AFTER releasing quota_lock
            try:
                send_res = await provider.send_code(
                    phone_digits=phone_digits,
                    scene=scene,
                    out_id=reserved_out_id,
                )
            except BaseException as exc:
                await asyncio.to_thread(
                    db.fail_sms_send_audit,
                    audit_id,
                    provider_code="PROVIDER_EXCEPTION",
                )
                if not isinstance(exc, Exception):
                    raise
                logger.warning(
                    "SMS send provider exception phone=%s hmac=%s scene=%s",
                    masked,
                    phone_hmac[:8],
                    scene,
                )
                return _error_response(
                    503,
                    "短信发送服务暂时不可用，请稍后重试",
                    "SMS_PROVIDER_ERROR",
                )

            if not send_res.ok:
                await asyncio.to_thread(
                    db.fail_sms_send_audit,
                    audit_id,
                    provider_code=send_res.provider_code[:64] or "PROVIDER_ERROR",
                )
                logger.warning(
                    "SMS send failed phone=%s hmac=%s scene=%s provider_code=%s",
                    masked,
                    phone_hmac[:8],
                    scene,
                    send_res.provider_code,
                )
                return _error_response(
                    503,
                    "短信发送失败，请稍后重试",
                    "SMS_PROVIDER_ERROR",
                )

            await asyncio.to_thread(
                db.finalize_sms_send_audit,
                audit_id,
                out_id=reserved_out_id,
                provider_code=send_res.provider_code[:64],
            )
            logger.info(
                "SMS sent phone=%s hmac=%s scene=%s ip=%s",
                masked,
                phone_hmac[:8],
                scene,
                client_ip,
            )

        return JSONResponse(
            status_code=200,
            content={
                "ok": True,
                "masked_phone": masked,
                "cooldown_seconds": cfg.sms_cooldown_seconds,
                "valid_seconds": SMS_VALID_TIME_SECONDS,
            },
        )

    @app.post("/api/vr/auth/sms/login")
    async def vr_auth_sms_login(request: Request) -> JSONResponse:
        payload = await _parse_json_object(request)
        try:
            phone_digits = normalize_cn_phone(str(payload.get("phone") or ""))
        except ValueError:
            return _error_response(400, "请输入正确的 11 位中国大陆手机号", "INVALID_PHONE")

        code = payload.get("code")
        if not isinstance(code, str) or not OTP_CODE_RE.fullmatch(code.strip()):
            return _error_response(400, "请输入 6 位数字验证码", "INVALID_CODE")

        raw_invite = payload.get("invite_code")
        norm_invite = normalize_invite_code(raw_invite) if isinstance(raw_invite, str) else ""

        raw_id = payload.get("id")
        device_id = raw_id if isinstance(raw_id, str) and DEVICE_ID_RE.fullmatch(raw_id) else ""
        device_uuid = _truncate_str(payload.get("uuid"), 128).strip()
        raw_device_info = payload.get("deviceInfo")
        if isinstance(raw_device_info, dict):
            device_name = _truncate_str(raw_device_info.get("name"), 128).strip()
            os_name = _truncate_str(raw_device_info.get("os"), 64).strip()
            app_version = _truncate_str(
                raw_device_info.get("version") or payload.get("version"), 32
            ).strip()
        else:
            device_name = ""
            os_name = ""
            app_version = _truncate_str(payload.get("version"), 32).strip()

        client_ip = get_client_ip(request)
        phone_hmac = compute_phone_hmac(phone_digits, cfg.token_secret)
        masked = mask_phone(phone_digits)
        is_admin = phone_digits in cfg.admin_phones

        async with phone_locks.get(phone_hmac):
            existing = await asyncio.to_thread(db.get_user_by_phone_hmac, phone_hmac)
            if existing is not None and existing["status"] == "disabled":
                return _error_response(403, "账号已被停用", "ACCOUNT_DISABLED")

            otp_err = await verify_otp_or_error(
                phone_digits=phone_digits,
                phone_hmac=phone_hmac,
                code=code,
                scene="login",
                client_ip=client_ip,
                device_uuid=device_uuid,
            )
            if otp_err is not None:
                return otp_err

            access_token = generate_access_token()
            token_hash = hash_token(access_token, cfg.token_secret)
            phone_e164_enc = encrypt_phone(f"+86{phone_digits}", cfg.data_encryption_key)

            try:
                user, is_new_user, device_bound, quota_exceeded, bound_count = (
                    await asyncio.to_thread(
                        db.login_or_register_user,
                        phone_hmac=phone_hmac,
                        phone_e164_enc=phone_e164_enc,
                        phone_masked=masked,
                        phone_last4=phone_digits[-4:],
                        is_admin=is_admin,
                        registration_mode=cfg.registration_mode,
                        invite_code=norm_invite,
                        default_max_devices=cfg.default_max_devices,
                        admin_max_devices=cfg.admin_max_devices,
                        token_hash=token_hash,
                        token_ttl_seconds=cfg.token_ttl_seconds,
                        device_id=device_id,
                        device_uuid=device_uuid,
                        device_name=device_name,
                        os_name=os_name,
                        app_version=app_version,
                        client_ip=client_ip,
                    )
                )
            except AccountDisabledError:
                return _error_response(403, "账号已被停用", "ACCOUNT_DISABLED")
            except RegistrationClosedError:
                return _error_response(403, "当前暂未开放新用户注册", "REGISTRATION_CLOSED")
            except InviteRequiredError:
                return _error_response(403, "内测期间新用户注册需填写邀请码", "INVITE_REQUIRED")
            except InvalidInviteError:
                return _error_response(403, "邀请码无效、已过期或已用尽", "INVALID_INVITE")

        logger.info(
            "SMS login success uid=%s new=%s device_id=%s ip=%s",
            user["id"],
            is_new_user,
            device_id or "-",
            client_ip,
        )
        return JSONResponse(
            status_code=200,
            content={
                "access_token": access_token,
                "type": "access_token",
                "is_new_user": is_new_user,
                "device_bound": device_bound,
                "device_quota_exceeded": quota_exceeded,
                "user": build_user_payload(user, bound_count),
            },
        )

    @app.post("/api/vr/auth/pass-login")
    async def vr_auth_pass_login(request: Request) -> JSONResponse:
        client_ip = get_client_ip(request)
        retry_after = pass_rate_limiter.check_blocked(client_ip)
        if retry_after is not None:
            return _error_response(
                429,
                "尝试过于频繁，请稍后再试",
                "RATE_LIMITED",
                retry_after=retry_after,
            )

        payload = await _parse_json_object(request)
        raw_code = payload.get("code")
        norm_code = normalize_access_pass_code(raw_code) if isinstance(raw_code, str) else ""
        if not ACCESS_PASS_RE.fullmatch(norm_code):
            pass_rate_limiter.record_failure(client_ip)
            logger.warning("Pass login rejected reason=invalid_format ip=%s", client_ip)
            return _error_response(400, "通行码无效或已失效", "INVALID_PASS")

        raw_id = payload.get("id")
        device_id = raw_id if isinstance(raw_id, str) and DEVICE_ID_RE.fullmatch(raw_id) else ""
        device_uuid = _truncate_str(payload.get("uuid"), 128).strip()
        raw_device_info = payload.get("deviceInfo")
        if isinstance(raw_device_info, dict):
            device_name = _truncate_str(raw_device_info.get("name"), 128).strip()
            os_name = _truncate_str(raw_device_info.get("os"), 64).strip()
            app_version = _truncate_str(
                raw_device_info.get("version") or payload.get("version"), 32
            ).strip()
        else:
            device_name = ""
            os_name = ""
            app_version = _truncate_str(payload.get("version"), 32).strip()

        pass_hash = hash_access_pass(norm_code, cfg.token_secret)
        access_token = generate_access_token()
        token_hash = hash_token(access_token, cfg.token_secret)

        try:
            user, device_bound, quota_exceeded, bound_count = await asyncio.to_thread(
                db.redeem_access_pass,
                pass_hash=pass_hash,
                token_hash=token_hash,
                token_ttl_seconds=cfg.token_ttl_seconds,
                device_id=device_id,
                device_uuid=device_uuid,
                device_name=device_name,
                os_name=os_name,
                app_version=app_version,
                client_ip=client_ip,
            )
        except AccessPassInvalidError:
            pass_rate_limiter.record_failure(client_ip)
            logger.warning(
                "Pass login rejected reason=invalid device_id=%s ip=%s",
                device_id or "-",
                client_ip,
            )
            return _error_response(400, "通行码无效或已失效", "INVALID_PASS")
        except AccessPassExpiredError:
            pass_rate_limiter.record_failure(client_ip)
            logger.warning(
                "Pass login rejected reason=expired device_id=%s ip=%s",
                device_id or "-",
                client_ip,
            )
            return _error_response(400, "通行码已过有效期，请联系站长补发", "PASS_EXPIRED")
        except AccessPassExhaustedError:
            pass_rate_limiter.record_failure(client_ip)
            logger.warning(
                "Pass login rejected reason=exhausted device_id=%s ip=%s",
                device_id or "-",
                client_ip,
            )
            return _error_response(400, "通行码激活次数已用完，请联系站长补发", "PASS_EXHAUSTED")

        logger.info(
            "Pass login success uid=%s device_id=%s ip=%s",
            user["id"],
            device_id or "-",
            client_ip,
        )
        return JSONResponse(
            status_code=200,
            content={
                "access_token": access_token,
                "type": "access_token",
                "token_type": "Bearer",
                "expires_in": cfg.token_ttl_seconds,
                "is_new_user": False,
                "device_bound": device_bound,
                "device_quota_exceeded": quota_exceeded,
                "user": build_user_payload(user, bound_count),
            },
        )

    # ------------------------------------------------------------------
    # 4. Account Center (/api/vr/me/*)
    # ------------------------------------------------------------------
    @app.get("/api/vr/me")
    def vr_me_get(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth
        bound_count = db.count_user_devices(user["id"])
        return JSONResponse(
            status_code=200,
            content={
                "user": build_user_payload(user, bound_count),
                "current_device_id": session["device_id"],
            },
        )

    @app.patch("/api/vr/me")
    @app.put("/api/vr/me")
    async def vr_me_update(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth
        payload = await _parse_json_object(request)

        display_name: str | None = None
        if "display_name" in payload:
            raw_dn = payload["display_name"]
            if not isinstance(raw_dn, str):
                return _error_response(400, "昵称格式无效", "INVALID_DISPLAY_NAME")
            cleaned = raw_dn.strip()
            if len(cleaned) < 2 or len(cleaned) > 24 or _has_control_chars(cleaned):
                return _error_response(
                    400,
                    "昵称长度须为 2–24 个字符且不含控制字符",
                    "INVALID_DISPLAY_NAME",
                )
            display_name = cleaned

        allow_passwordless: bool | None = None
        if "allow_passwordless" in payload:
            raw_pwl = payload["allow_passwordless"]
            if not isinstance(raw_pwl, bool):
                return _error_response(400, "allow_passwordless must be boolean", "INVALID_FIELD")
            allow_passwordless = raw_pwl

        onboarding_done: bool | None = None
        if "onboarding_done" in payload:
            raw_ob = payload["onboarding_done"]
            if not isinstance(raw_ob, bool):
                return _error_response(400, "onboarding_done must be boolean", "INVALID_FIELD")
            onboarding_done = raw_ob

        avatar_color: str | None = None
        if "avatar_color" in payload:
            raw_color = payload["avatar_color"]
            if not isinstance(raw_color, str) or not AVATAR_COLOR_RE.fullmatch(raw_color.strip()):
                return _error_response(400, "Invalid avatar_color", "INVALID_FIELD")
            avatar_color = raw_color.strip()

        device_alias: str | None = None
        if "device_alias" in payload:
            raw_alias = payload["device_alias"]
            if not isinstance(raw_alias, str):
                return _error_response(400, "Invalid device_alias", "INVALID_FIELD")
            cleaned_alias = raw_alias.strip()
            if len(cleaned_alias) > 64 or _has_control_chars(cleaned_alias):
                return _error_response(400, "Invalid device_alias", "INVALID_FIELD")
            device_alias = cleaned_alias

        updated = await asyncio.to_thread(
            db.update_user_profile,
            user["id"],
            display_name=display_name,
            allow_passwordless=allow_passwordless,
            onboarding_done=onboarding_done,
            avatar_color=avatar_color,
            current_device_id=session["device_id"],
            device_alias=device_alias,
        )
        if updated is None:
            return unauthorized_response()
        bound_count = await asyncio.to_thread(db.count_user_devices, updated["id"])
        return JSONResponse(
            status_code=200,
            content={
                "user": build_user_payload(updated, bound_count),
                "current_device_id": session["device_id"],
            },
        )

    @app.get("/api/vr/me/devices")
    def vr_me_devices(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth
        devices, bound_count, server_time = db.list_account_devices_view(
            user["id"],
            current_device_id=session["device_id"],
            heartbeat_ttl_seconds=cfg.heartbeat_ttl_seconds,
        )
        return JSONResponse(
            status_code=200,
            content={
                "devices": devices,
                "max_devices": int(user["max_devices"]),
                "bound_count": bound_count,
                "server_time": server_time,
            },
        )

    @app.post("/api/vr/me/devices/bind")
    async def vr_me_devices_bind(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        token_hash, session, user = auth
        payload = await _parse_json_object(request, allow_empty=True)

        target_device_id = session["device_id"]
        raw_uuid = payload.get("uuid")
        req_uuid = _truncate_str(raw_uuid, 128).strip() if isinstance(raw_uuid, str) else ""
        effective_uuid = str(session.get("device_uuid") or "").strip() or req_uuid

        req_dev_id = payload.get("device_id")
        if req_dev_id is not None:
            if not isinstance(req_dev_id, str) or not DEVICE_ID_RE.fullmatch(req_dev_id):
                return _error_response(400, "Invalid device_id", "INVALID_DEVICE_ID")
            if target_device_id and req_dev_id != target_device_id:
                return _error_response(
                    403,
                    "Can only bind current session device",
                    "DEVICE_MISMATCH",
                )
            if not target_device_id:
                backfilled = await asyncio.to_thread(
                    db.backfill_session_device_id,
                    token_hash,
                    req_dev_id,
                    device_uuid=effective_uuid,
                )
                if not backfilled:
                    return _error_response(
                        403,
                        "Device ownership verification failed",
                        "DEVICE_OWNERSHIP_MISMATCH",
                    )
                target_device_id = req_dev_id

        if not target_device_id or not DEVICE_ID_RE.fullmatch(target_device_id):
            return _error_response(
                400,
                "Current session has no valid device_id",
                "INVALID_DEVICE_ID",
            )

        alias = ""
        if "alias" in payload and isinstance(payload["alias"], str):
            cleaned_alias = payload["alias"].strip()
            if len(cleaned_alias) > 64 or _has_control_chars(cleaned_alias):
                return _error_response(400, "Invalid alias", "INVALID_FIELD")
            alias = cleaned_alias
        elif session.get("device_name"):
            alias = str(session["device_name"])[:64]

        try:
            bound_count, max_devices = await asyncio.to_thread(
                db.bind_user_device,
                user["id"],
                target_device_id,
                device_uuid=effective_uuid,
                alias=alias,
            )
        except DeviceOwnershipMismatchError:
            return _error_response(
                403,
                "Device ownership verification failed",
                "DEVICE_OWNERSHIP_MISMATCH",
            )
        except DeviceQuotaExceededError:
            return _error_response(
                409,
                f"已达设备绑定上限（{user['max_devices']}/{user['max_devices']}），请先移除旧设备",
                "DEVICE_QUOTA_EXCEEDED",
            )

        return JSONResponse(
            status_code=200,
            content={
                "ok": True,
                "device_id": target_device_id,
                "bound_count": bound_count,
                "max_devices": max_devices,
            },
        )

    @app.delete("/api/vr/me/devices/{device_id}")
    async def vr_me_devices_delete(request: Request, device_id: str) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth

        if not DEVICE_ID_RE.fullmatch(device_id):
            return _error_response(400, "Invalid device_id", "INVALID_DEVICE_ID")
        if session["device_id"] and device_id == session["device_id"]:
            return _error_response(
                400,
                "不能移除当前本机，请使用退出登录",
                "CANNOT_REMOVE_CURRENT_DEVICE",
            )

        existed, revoked_sessions = await asyncio.to_thread(
            db.unbind_and_kick_device, user["id"], device_id
        )
        if not existed:
            return _error_response(404, "设备不存在或不属于当前账号", "DEVICE_NOT_FOUND")

        await hub.disconnect_device(user["id"], device_id)
        logger.info(
            "User uid=%s removed device_id=%s revoked_sessions=%d",
            user["id"],
            device_id,
            revoked_sessions,
        )
        return JSONResponse(
            status_code=200,
            content={
                "ok": True,
                "device_id": device_id,
                "revoked_sessions": revoked_sessions,
            },
        )

    @app.post("/api/vr/me/sessions/revoke-others")
    async def vr_me_revoke_others(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        token_hash, _session, user = auth
        revoked_count = await asyncio.to_thread(
            db.revoke_other_sessions, user["id"], token_hash
        )
        await hub.disconnect_user(user["id"], keep_token_hash=token_hash)
        logger.info("User uid=%s revoked %d other sessions", user["id"], revoked_count)
        return JSONResponse(
            status_code=200,
            content={"ok": True, "revoked_count": revoked_count},
        )

    @app.post("/api/vr/me/phone/verify-old")
    async def vr_me_phone_verify_old(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth
        payload = await _parse_json_object(request)
        code = payload.get("code")
        phone_digits = decrypt_user_phone_digits(user)
        if phone_digits is None:
            return _error_response(400, "No bound phone number found", "PHONE_NOT_BOUND")

        phone_hmac = compute_phone_hmac(phone_digits, cfg.token_secret)
        client_ip = get_client_ip(request)
        async with phone_locks.get(phone_hmac):
            otp_err = await verify_otp_or_error(
                phone_digits=phone_digits,
                phone_hmac=phone_hmac,
                code=code if isinstance(code, str) else "",
                scene="bind_old",
                client_ip=client_ip,
                device_uuid=session["device_uuid"],
            )
            if otp_err is not None:
                return otp_err

        ticket, expires_in = rebind_store.issue(user["id"])
        return JSONResponse(
            status_code=200,
            content={"rebind_ticket": ticket, "expires_in": expires_in},
        )

    @app.post("/api/vr/me/phone/change")
    async def vr_me_phone_change(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        token_hash, session, user = auth
        payload = await _parse_json_object(request)

        rebind_ticket = payload.get("rebind_ticket")
        if not isinstance(rebind_ticket, str) or not rebind_store.is_valid(rebind_ticket, user["id"]):
            return _error_response(
                400,
                "换绑凭证无效或已过期，请重新验证原手机号",
                "INVALID_REBIND_TICKET",
            )

        raw_new_phone = payload.get("new_phone") or payload.get("phone")
        try:
            new_digits = normalize_cn_phone(str(raw_new_phone or ""))
        except ValueError:
            return _error_response(400, "请输入正确的 11 位中国大陆手机号", "INVALID_PHONE")

        code = payload.get("code")
        revoke_others = bool(payload.get("revoke_others", False))
        new_phone_hmac = compute_phone_hmac(new_digits, cfg.token_secret)
        client_ip = get_client_ip(request)

        async with phone_locks.get(new_phone_hmac):
            existing = await asyncio.to_thread(db.get_user_by_phone_hmac, new_phone_hmac)
            if existing is not None:
                return _error_response(
                    409,
                    "该手机号已被其他账号绑定",
                    "PHONE_ALREADY_REGISTERED",
                )

            otp_err = await verify_otp_or_error(
                phone_digits=new_digits,
                phone_hmac=new_phone_hmac,
                code=code if isinstance(code, str) else "",
                scene="bind_new",
                client_ip=client_ip,
                device_uuid=session["device_uuid"],
            )
            if otp_err is not None:
                return otp_err

            if not rebind_store.consume(rebind_ticket, user["id"]):
                return _error_response(
                    400,
                    "换绑凭证无效或已使用",
                    "INVALID_REBIND_TICKET",
                )

            new_enc = encrypt_phone(f"+86{new_digits}", cfg.data_encryption_key)
            new_masked = mask_phone(new_digits)
            try:
                updated_user = await asyncio.to_thread(
                    db.update_user_phone,
                    user["id"],
                    phone_e164_enc=new_enc,
                    phone_hmac=new_phone_hmac,
                    phone_masked=new_masked,
                    is_new_phone_admin=(new_digits in cfg.admin_phones),
                    default_max_devices=cfg.default_max_devices,
                    admin_max_devices=cfg.admin_max_devices,
                    revoke_other_token_hash=token_hash if revoke_others else None,
                )
            except PhoneAlreadyRegisteredError:
                return _error_response(
                    409,
                    "该手机号已被其他账号绑定",
                    "PHONE_ALREADY_REGISTERED",
                )

        if revoke_others:
            await hub.disconnect_user(user["id"], keep_token_hash=token_hash)
        bound_count = await asyncio.to_thread(db.count_user_devices, updated_user["id"])
        logger.info("User uid=%s rebound phone to %s", updated_user["id"], new_masked)
        return JSONResponse(
            status_code=200,
            content={
                "ok": True,
                "masked_phone": new_masked,
                "user": build_user_payload(updated_user, bound_count),
            },
        )

    @app.post("/api/vr/me/delete")
    async def vr_me_delete(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth
        payload = await _parse_json_object(request)

        if payload.get("confirm") != "DELETE":
            return _error_response(400, "请输入确认口令 DELETE", "CONFIRM_REQUIRED")

        phone_digits = decrypt_user_phone_digits(user)
        if phone_digits is None:
            return _error_response(400, "No bound phone number found", "PHONE_NOT_BOUND")

        phone_hmac = compute_phone_hmac(phone_digits, cfg.token_secret)
        code = payload.get("code")
        client_ip = get_client_ip(request)

        async with phone_locks.get(phone_hmac):
            otp_err = await verify_otp_or_error(
                phone_digits=phone_digits,
                phone_hmac=phone_hmac,
                code=code if isinstance(code, str) else "",
                scene="delete_account",
                client_ip=client_ip,
                device_uuid=session["device_uuid"],
            )
            if otp_err is not None:
                return otp_err

            await asyncio.to_thread(db.delete_user_account, user["id"])

        await hub.disconnect_user(user["id"])
        logger.info("User uid=%s completed self-service account deletion", user["id"])
        return JSONResponse(status_code=200, content={"ok": True})

    # ------------------------------------------------------------------
    # 5. Admin Invite Endpoints (/api/vr/admin/invites)
    # ------------------------------------------------------------------
    def require_admin(request: Request) -> tuple[dict[str, Any], JSONResponse | None]:
        auth = authenticate(request)
        if auth is None:
            return {}, unauthorized_response()
        _tok, _sess, user = auth
        if not _is_effective_admin(user):
            return {}, forbidden_response("Admin privileges required", "FORBIDDEN")
        return user, None

    async def require_admin_async(
        request: Request,
    ) -> tuple[dict[str, Any], JSONResponse | None]:
        return await asyncio.to_thread(require_admin, request)

    @app.get("/api/vr/admin/invites")
    def vr_admin_list_invites(request: Request) -> JSONResponse:
        _admin, err = require_admin(request)
        if err is not None:
            return err
        now = db.now()
        rows = db.list_invite_codes()
        return JSONResponse(
            status_code=200,
            content={
                "invites": [_format_invite_item(r, now) for r in rows],
                "server_time": now,
            },
        )

    @app.post("/api/vr/admin/invites")
    async def vr_admin_create_invite(request: Request) -> JSONResponse:
        admin, err = await require_admin_async(request)
        if err is not None:
            return err
        payload = await _parse_json_object(request, allow_empty=True)

        max_uses = payload.get("max_uses", 1)
        if not isinstance(max_uses, int) or isinstance(max_uses, bool) or not (1 <= max_uses <= 1000):
            return _error_response(400, "max_uses must be an integer between 1 and 1000", "INVALID_FIELD")

        note = _truncate_str(payload.get("note", ""), 128).strip()
        if _has_control_chars(note):
            return _error_response(400, "Invalid note", "INVALID_FIELD")

        expires_in_days = payload.get("expires_in_days")
        expires_at: int | None = None
        if expires_in_days is not None:
            if (
                not isinstance(expires_in_days, int)
                or isinstance(expires_in_days, bool)
                or not (1 <= expires_in_days <= 3650)
            ):
                return _error_response(
                    400,
                    "expires_in_days must be an integer between 1 and 3650",
                    "INVALID_FIELD",
                )
            expires_at = db.now() + expires_in_days * 86400

        created: dict[str, Any] | None = None
        for _ in range(5):
            code = generate_invite_code(8)
            try:
                created = await asyncio.to_thread(
                    db.create_invite_code,
                    code=code,
                    max_uses=max_uses,
                    note=note,
                    created_by=admin["id"],
                    expires_at=expires_at,
                )
                break
            except IntegrityError:
                continue

        if created is None:
            return _error_response(500, "Failed to allocate invite code", "INVITE_GENERATION_FAILED")

        formatted = _format_invite_item(created, db.now())
        return JSONResponse(
            status_code=200,
            content={
                "invite": formatted,
                "code": formatted["code"],
                "formatted_code": formatted["formatted_code"],
            },
        )

    @app.delete("/api/vr/admin/invites/{code}")
    def vr_admin_revoke_invite(request: Request, code: str) -> JSONResponse:
        _admin, err = require_admin(request)
        if err is not None:
            return err
        norm = normalize_invite_code(code)
        if not norm:
            return _error_response(400, "Invalid invite code", "INVALID_INVITE")
        ok = db.revoke_invite_code(norm)
        if not ok:
            return _error_response(404, "Invite code not found", "INVITE_NOT_FOUND")
        return JSONResponse(status_code=200, content={"ok": True, "code": norm})

    @app.post("/api/vr/admin/release-refresh")
    async def vr_admin_release_refresh(request: Request) -> JSONResponse:
        _admin, err = await require_admin_async(request)
        if err is not None:
            return err
        if not release_cache.enabled:
            return JSONResponse(
                status_code=200,
                content={"ok": True, "enabled": False, "latest_release": None},
            )
        latest = await release_cache.refresh_once()
        return JSONResponse(
            status_code=200,
            content={"ok": True, "enabled": True, "latest_release": latest},
        )

    # ------------------------------------------------------------------
    # 5b. Admin VIP Access Pass Endpoints (/api/vr/admin/passes*)
    # ------------------------------------------------------------------
    @app.get("/api/vr/admin/passes")
    async def vr_admin_list_passes(request: Request) -> JSONResponse:
        _admin, err = await require_admin_async(request)
        if err is not None:
            return err
        now = db.now()
        passes = await asyncio.to_thread(db.list_access_passes, 200)
        return JSONResponse(
            status_code=200,
            content={
                "passes": passes,
                "server_time": now,
            },
        )

    @app.post("/api/vr/admin/passes")
    async def vr_admin_create_pass(request: Request) -> JSONResponse:
        admin, err = await require_admin_async(request)
        if err is not None:
            return err
        payload = await _parse_json_object(request)

        raw_dn = payload.get("display_name")
        if not isinstance(raw_dn, str):
            return _error_response(400, "对方称呼不能为空", "INVALID_DISPLAY_NAME")
        display_name = raw_dn.strip()
        if len(display_name) < 1 or len(display_name) > 24 or _has_control_chars(display_name):
            return _error_response(
                400,
                "对方称呼须为 1–24 个字符且不含控制字符",
                "INVALID_DISPLAY_NAME",
            )

        max_uses = payload.get("max_uses", 5)
        if not isinstance(max_uses, int) or isinstance(max_uses, bool) or not (1 <= max_uses <= 50):
            return _error_response(
                400, "max_uses must be an integer between 1 and 50", "INVALID_FIELD"
            )

        raw_max_devices = payload.get("max_devices")
        if raw_max_devices is None:
            max_devices = min(32, max(10, max_uses))
        elif (
            not isinstance(raw_max_devices, int)
            or isinstance(raw_max_devices, bool)
            or not (1 <= raw_max_devices <= 32)
        ):
            return _error_response(
                400, "max_devices must be an integer between 1 and 32", "INVALID_FIELD"
            )
        else:
            max_devices = raw_max_devices

        expires_in_days = payload.get("expires_in_days", 14)
        if (
            not isinstance(expires_in_days, int)
            or isinstance(expires_in_days, bool)
            or not (1 <= expires_in_days <= 365)
        ):
            return _error_response(
                400,
                "expires_in_days must be an integer between 1 and 365",
                "INVALID_FIELD",
            )

        raw_note = payload.get("note", "")
        if raw_note is None:
            note = ""
        elif not isinstance(raw_note, str):
            return _error_response(400, "Invalid note", "INVALID_FIELD")
        else:
            note = raw_note.strip()
            if len(note) > 128 or _has_control_chars(note):
                return _error_response(400, "Invalid note", "INVALID_FIELD")

        expires_at = db.now() + expires_in_days * 86400
        created: dict[str, Any] | None = None
        raw_code = ""
        for _ in range(5):
            raw_code = generate_access_pass_code()
            pass_hash = hash_access_pass(raw_code, cfg.token_secret)
            code_hint = mask_access_pass_code(raw_code)
            try:
                created = await asyncio.to_thread(
                    db.create_vip_user_and_pass,
                    display_name=display_name,
                    pass_hash=pass_hash,
                    code_hint=code_hint,
                    max_uses=max_uses,
                    max_devices=max_devices,
                    expires_at=expires_at,
                    note=note,
                    created_by=admin["id"],
                )
                break
            except IntegrityError:
                continue

        if created is None:
            return _error_response(
                500, "Failed to allocate access pass", "PASS_GENERATION_FAILED"
            )

        formatted = format_access_pass_code(raw_code)
        logger.info(
            "Admin uid=%s created access pass id=%s target_uid=%s max_uses=%d",
            admin["id"],
            created["id"],
            created["user_id"],
            max_uses,
        )
        return JSONResponse(
            status_code=200,
            content={
                "pass": created,
                "code": raw_code,
                "formatted_code": formatted,
                "activate_url": f"viberemote://activate?code={formatted}",
            },
        )

    @app.post("/api/vr/admin/passes/{pass_id}/reissue")
    async def vr_admin_reissue_pass(request: Request, pass_id: str) -> JSONResponse:
        admin, err = await require_admin_async(request)
        if err is not None:
            return err
        payload = await _parse_json_object(request, allow_empty=True)

        max_uses = payload.get("max_uses", 3)
        if not isinstance(max_uses, int) or isinstance(max_uses, bool) or not (1 <= max_uses <= 50):
            return _error_response(
                400, "max_uses must be an integer between 1 and 50", "INVALID_FIELD"
            )

        expires_in_days = payload.get("expires_in_days", 14)
        if (
            not isinstance(expires_in_days, int)
            or isinstance(expires_in_days, bool)
            or not (1 <= expires_in_days <= 365)
        ):
            return _error_response(
                400,
                "expires_in_days must be an integer between 1 and 365",
                "INVALID_FIELD",
            )

        note: str | None = None
        if "note" in payload and payload["note"] is not None:
            raw_note = payload["note"]
            if not isinstance(raw_note, str):
                return _error_response(400, "Invalid note", "INVALID_FIELD")
            cleaned_note = raw_note.strip()
            if len(cleaned_note) > 128 or _has_control_chars(cleaned_note):
                return _error_response(400, "Invalid note", "INVALID_FIELD")
            note = cleaned_note

        revoke_previous = payload.get("revoke_previous", True)
        if not isinstance(revoke_previous, bool):
            return _error_response(400, "revoke_previous must be boolean", "INVALID_FIELD")

        reactivate_user = payload.get("reactivate_user", False)
        if not isinstance(reactivate_user, bool):
            return _error_response(400, "reactivate_user must be boolean", "INVALID_FIELD")

        expires_at = db.now() + expires_in_days * 86400
        created: dict[str, Any] | None = None
        raw_code = ""
        for _ in range(5):
            raw_code = generate_access_pass_code()
            new_pass_hash = hash_access_pass(raw_code, cfg.token_secret)
            new_code_hint = mask_access_pass_code(raw_code)
            try:
                created = await asyncio.to_thread(
                    db.reissue_access_pass,
                    pass_id,
                    new_pass_hash=new_pass_hash,
                    new_code_hint=new_code_hint,
                    max_uses=max_uses,
                    expires_at=expires_at,
                    note=note,
                    created_by=admin["id"],
                    revoke_previous=revoke_previous,
                    reactivate_user=reactivate_user,
                )
                break
            except IntegrityError:
                continue
            except AccessPassNotFoundError:
                return _error_response(404, "通行码不存在", "PASS_NOT_FOUND")
            except AccountDisabledError:
                return _error_response(
                    409,
                    "该专属账号已停用，如需补发请显式重新启用账号",
                    "ACCOUNT_DISABLED",
                )
            except AccessPassAdminTargetError:
                return _error_response(
                    403,
                    "不允许为管理员账号签发免登录通行码",
                    "FORBIDDEN",
                )

        if created is None:
            return _error_response(
                500, "Failed to allocate access pass", "PASS_GENERATION_FAILED"
            )

        formatted = format_access_pass_code(raw_code)
        logger.info(
            "Admin uid=%s reissued access pass old_id=%s new_id=%s target_uid=%s",
            admin["id"],
            pass_id,
            created["id"],
            created["user_id"],
        )
        return JSONResponse(
            status_code=200,
            content={
                "pass": created,
                "code": raw_code,
                "formatted_code": formatted,
                "activate_url": f"viberemote://activate?code={formatted}",
            },
        )

    @app.delete("/api/vr/admin/passes/{pass_id}")
    async def vr_admin_revoke_pass(
        request: Request,
        pass_id: str,
        revoke_sessions: bool = Query(default=False),
    ) -> JSONResponse:
        admin, err = await require_admin_async(request)
        if err is not None:
            return err
        try:
            found, user_id, revoked_sessions = await asyncio.to_thread(
                db.revoke_access_pass,
                pass_id,
                revoke_sessions=revoke_sessions,
            )
        except AccessPassAdminTargetError:
            return _error_response(
                403,
                "不允许通过通行码接口操作管理员账号",
                "FORBIDDEN",
            )

        if not found:
            return _error_response(404, "通行码不存在", "PASS_NOT_FOUND")

        if revoke_sessions and user_id:
            await hub.disconnect_user(user_id)

        logger.info(
            "Admin uid=%s revoked access pass id=%s target_uid=%s revoke_sessions=%s revoked_sessions=%d",
            admin["id"],
            pass_id,
            user_id or "-",
            revoke_sessions,
            revoked_sessions,
        )
        return JSONResponse(
            status_code=200,
            content={
                "ok": True,
                "id": pass_id,
                "revoked_sessions": revoked_sessions,
            },
        )

    # ------------------------------------------------------------------
    # 6. Multi-Tenant Upgraded Legacy Endpoints (Spec §8.2)
    # ------------------------------------------------------------------
    @app.post("/api/currentUser")
    async def current_user(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        token_hash, session, user = auth
        if not session.get("device_id"):
            try:
                payload = await _parse_json_object(request, allow_empty=True)
            except _RequestBodyError:
                payload = {}
            raw_id = payload.get("id")
            raw_uuid = payload.get("uuid")
            req_uuid = _truncate_str(raw_uuid, 128).strip() if isinstance(raw_uuid, str) else ""
            if isinstance(raw_id, str) and DEVICE_ID_RE.fullmatch(raw_id):
                await asyncio.to_thread(
                    db.backfill_session_device_id,
                    token_hash,
                    raw_id,
                    device_uuid=req_uuid,
                )
        bound_count = await asyncio.to_thread(db.count_user_devices, user["id"])
        return JSONResponse(status_code=200, content=build_user_payload(user, bound_count))

    @app.post("/api/logout")
    async def logout(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        token_hash, _session, _user = auth
        await asyncio.to_thread(db.revoke_session, token_hash)
        await hub.disconnect_session(token_hash)
        return JSONResponse(status_code=200, content={})

    @app.post("/api/ab/personal")
    def ab_personal(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        return _error_response(404, "Legacy address book mode", "LEGACY_AB_MODE")

    def _get_enriched_ab_response(user_id: str) -> JSONResponse:
        ab = db.get_address_book(user_id)
        ud_map = db.get_user_devices_map(user_id)
        bound_peer_ids = [
            str(p.get("id", ""))
            for p in ab["peers"]
            if str(p.get("id", "")) in ud_map
        ]
        devices_map = db.get_devices_map_for_ids(bound_peer_ids)
        enriched_peers: list[dict[str, Any]] = []
        for peer in ab["peers"]:
            item = dict(peer)
            pid = str(item.get("id", ""))
            dev = devices_map.get(pid) if pid in ud_map else None
            if dev is not None:
                if not item.get("hostname") and dev["hostname"]:
                    item["hostname"] = dev["hostname"]
                if not item.get("username") and dev["os_username"]:
                    item["username"] = dev["os_username"]
                if not item.get("platform") and dev["platform"]:
                    item["platform"] = dev["platform"]
            enriched_peers.append(item)

        ab_payload = {
            "tags": ab["tags"],
            "peers": enriched_peers,
            "tag_colors": ab["tag_colors"],
        }
        return JSONResponse(
            status_code=200,
            content={
                "data": json.dumps(ab_payload, separators=(",", ":"), ensure_ascii=False),
                "licensed_devices": 0,
            },
        )

    @app.get("/api/ab")
    @app.post("/api/ab/get")
    def get_ab(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth
        return _get_enriched_ab_response(user["id"])

    @app.post("/api/ab")
    async def post_ab(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth
        payload = await _parse_json_object(request)
        try:
            canonical_json = _validate_and_normalize_ab(payload.get("data"))
        except ValueError:
            return _error_response(400, "Invalid address book payload", "INVALID_AB_PAYLOAD")
        await asyncio.to_thread(db.save_address_book, user["id"], canonical_json)
        return JSONResponse(status_code=200, content={})

    @app.get("/api/device-group/accessible")
    def device_group_accessible(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        return JSONResponse(status_code=200, content={"total": 0, "data": []})

    @app.get("/api/users")
    def list_users(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth
        bound_count = db.count_user_devices(user["id"])
        return JSONResponse(
            status_code=200,
            content={"total": 1, "data": [build_user_payload(user, bound_count)]},
        )

    @app.get("/api/peers")
    def list_peers(
        request: Request,
        current: int = Query(default=1, ge=1),
        pageSize: int = Query(default=100, ge=1, le=500),
    ) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth

        ud_map = db.get_user_devices_map(user["id"])
        dev_ids = sorted(ud_map.keys())
        telemetry = db.get_devices_map_for_ids(dev_ids)

        ordered = sorted(
            dev_ids,
            key=lambda did: (
                -(int(telemetry[did]["last_heartbeat_at"]) if did in telemetry else 0),
                did,
            ),
        )
        total = len(ordered)
        start = (current - 1) * pageSize
        page_ids = ordered[start : start + pageSize]
        data = []
        for did in page_ids:
            dev = telemetry.get(did)
            ud = ud_map[did]
            data.append(
                {
                    "id": did,
                    "info": {
                        "username": dev["os_username"] if dev else "",
                        "os": dev["os"] if dev else "",
                        "device_name": (dev["hostname"] if dev and dev["hostname"] else ud["alias"]),
                    },
                    "status": 1,
                    "user": user["username"],
                    "user_name": user["display_name"],
                    "device_group_name": "",
                    "note": ud["alias"],
                }
            )
        return JSONResponse(status_code=200, content={"total": total, "data": data})

    # ------------------------------------------------------------------
    # 7. Unauthenticated Device Telemetry (src/hbbs_http/sync.rs)
    # ------------------------------------------------------------------
    @app.post("/api/sysinfo")
    async def post_sysinfo(request: Request):
        payload = await _parse_json_object(request)
        device_id, device_uuid = _validate_device_identity(payload)
        denied = check_device_whitelist(device_id)
        if denied is not None:
            return denied

        client_ip = get_client_ip(request)
        try:
            await asyncio.to_thread(
                db.upsert_sysinfo,
                device_id=device_id,
                device_uuid=device_uuid,
                version=_truncate_str(payload.get("version"), 64),
                hostname=_truncate_str(payload.get("hostname"), 128),
                username=_truncate_str(payload.get("username"), 128),
                cpu=_truncate_str(payload.get("cpu"), 256),
                memory=_truncate_str(payload.get("memory"), 64),
                os_name=_truncate_str(payload.get("os"), 128),
                last_ip=client_ip,
            )
        except DeviceOwnershipMismatchError:
            return _error_response(
                403,
                "Device ownership verification failed",
                "DEVICE_OWNERSHIP_MISMATCH",
            )
        except DeviceLimitExceededError:
            return _error_response(429, "Device limit exceeded", "DEVICE_LIMIT_EXCEEDED")

        return PlainTextResponse("SYSINFO_UPDATED", status_code=200)

    @app.post("/api/sysinfo_ver")
    async def post_sysinfo_ver() -> PlainTextResponse:
        return PlainTextResponse("1", status_code=200)

    @app.post("/api/heartbeat")
    async def post_heartbeat(request: Request) -> JSONResponse:
        payload = await _parse_json_object(request)
        device_id, device_uuid = _validate_device_identity(payload)
        denied = check_device_whitelist(device_id)
        if denied is not None:
            return denied

        raw_conns = payload.get("conns")
        active_conns: list[int] = []
        if isinstance(raw_conns, list):
            for entry in raw_conns[:MAX_CONNS_ITEMS]:
                if isinstance(entry, int) and not isinstance(entry, bool):
                    active_conns.append(entry)

        remote_sessions: list[dict[str, Any]] | None = None
        if "remote_sessions" in payload and isinstance(payload["remote_sessions"], list):
            remote_sessions = sanitize_remote_sessions(payload["remote_sessions"])

        client_ip = get_client_ip(request)
        try:
            has_sysinfo, disconnect_ids = await asyncio.to_thread(
                db.upsert_heartbeat,
                device_id=device_id,
                device_uuid=device_uuid,
                active_conns=active_conns,
                last_ip=client_ip,
                remote_sessions=remote_sessions,
            )
        except DeviceOwnershipMismatchError:
            return _error_response(
                403,
                "Device ownership verification failed",
                "DEVICE_OWNERSHIP_MISMATCH",
            )
        except DeviceLimitExceededError:
            return _error_response(429, "Device limit exceeded", "DEVICE_LIMIT_EXCEEDED")

        resp_content: dict[str, Any] = {"sysinfo": 1} if not has_sysinfo else {"modified_at": 0}
        if disconnect_ids:
            resp_content["disconnect"] = disconnect_ids
        return JSONResponse(status_code=200, content=resp_content)

    @app.post("/api/audit")
    @app.post("/api/audit/{typ}")
    async def post_audit(request: Request, typ: str = ""):
        _ = typ
        body = await request.body()
        if len(body) > MAX_AUDIT_BODY_BYTES:
            return _error_response(413, "Payload too large", "PAYLOAD_TOO_LARGE")
        return PlainTextResponse("", status_code=200)

    # ------------------------------------------------------------------
    # 8. Multi-Tenant VibeRemote Presence Endpoints
    # ------------------------------------------------------------------
    def _is_online(last_heartbeat_at: int, now: int) -> bool:
        return last_heartbeat_at > 0 and (now - last_heartbeat_at) <= cfg.heartbeat_ttl_seconds

    @app.get("/api/vr/devices")
    def vr_devices(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth

        now = db.now()
        ab = db.get_address_book(user["id"])
        ud_map = db.get_user_devices_map(user["id"])

        ab_peers_map: dict[str, dict[str, Any]] = {}
        for peer in ab["peers"]:
            pid = str(peer.get("id", ""))
            if pid:
                ab_peers_map[pid] = peer

        # STRICT multi-tenant scope: only fetch global `devices` telemetry & covers for user-bound devices!
        visible_ids = set(ud_map.keys()) | set(ab_peers_map.keys())
        devices_map = db.get_devices_map_for_ids(ud_map.keys())
        covers_meta_map = db.get_device_covers_meta_for_ids(ud_map.keys())

        result: list[dict[str, Any]] = []
        for dev_id in visible_ids:
            peer = ab_peers_map.get(dev_id)
            ud = ud_map.get(dev_id)
            dev = devices_map.get(dev_id) if ud is not None else None
            cover_meta = covers_meta_map.get(dev_id) if ud is not None else None
            last_hb = int(dev["last_heartbeat_at"]) if dev else 0
            online = _is_online(last_hb, now) if ud is not None else False

            peer_tags = peer.get("tags", []) if peer else []
            tags = [str(t) for t in peer_tags] if isinstance(peer_tags, list) else []

            alias = ""
            if peer and peer.get("alias"):
                alias = str(peer["alias"])
            elif ud and ud.get("alias"):
                alias = str(ud["alias"])

            result.append(
                {
                    "id": dev_id,
                    "bound": ud is not None,
                    "in_address_book": peer is not None,
                    "online": online,
                    "last_heartbeat_at": last_hb,
                    "active_conns": list(dev["active_conns"]) if (dev and online) else [],
                    "remote_sessions": list(dev["remote_sessions"]) if (dev and online) else [],
                    "alias": alias,
                    "hostname": (
                        str(peer.get("hostname", ""))
                        if peer and peer.get("hostname")
                        else (dev["hostname"] if dev else "")
                    ),
                    "username": (
                        str(peer.get("username", ""))
                        if peer and peer.get("username")
                        else (dev["os_username"] if dev else "")
                    ),
                    "platform": (
                        str(peer.get("platform", ""))
                        if peer and peer.get("platform")
                        else (dev["platform"] if dev else "")
                    ),
                    "os": dev["os"] if dev else "",
                    "cpu": dev["cpu"] if dev else "",
                    "memory": dev["memory"] if dev else "",
                    "version": dev["version"] if dev else "",
                    "tags": tags,
                    "cover_hash": cover_meta["cover_hash"] if cover_meta else "",
                    "cover_source": cover_meta["cover_source"] if cover_meta else "",
                    "cover_updated_at": int(cover_meta["updated_at"]) if cover_meta else 0,
                }
            )

        result.sort(
            key=lambda d: (not d["bound"], not d["in_address_book"], not d["online"], d["id"])
        )
        response_payload: dict[str, Any] = {
            "devices": result,
            "ttl_seconds": cfg.heartbeat_ttl_seconds,
            "server_time": now,
        }
        latest_release = release_cache.snapshot()
        if latest_release is not None:
            response_payload["latest_release"] = latest_release
        return JSONResponse(
            status_code=200,
            content=response_payload,
        )

    @app.post("/api/vr/devices/online")
    async def vr_devices_online(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth

        payload = await _parse_json_object(request)
        raw_ids = payload.get("ids")
        if not isinstance(raw_ids, list) or len(raw_ids) > MAX_ONLINE_QUERY_IDS:
            return _error_response(400, "Invalid ids payload", "INVALID_IDS")

        deduped_ids: list[str] = []
        seen: set[str] = set()
        for item in raw_ids:
            if not isinstance(item, str) or not item.strip() or len(item) > 128:
                return _error_response(400, "Invalid ids payload", "INVALID_IDS")
            if item not in seen:
                seen.add(item)
                deduped_ids.append(item)

        # STRICT multi-tenant anti-enumeration: ONLY devices bound to user can report online
        ud_map = await asyncio.to_thread(db.get_user_devices_map, user["id"])
        visible_ids = set(ud_map.keys())

        query_visible = [did for did in deduped_ids if did in visible_ids]
        devices_map = await asyncio.to_thread(db.get_devices_map_for_ids, query_visible)

        now = db.now()
        online: list[str] = []
        offline: list[str] = []
        for dev_id in deduped_ids:
            if dev_id not in visible_ids:
                offline.append(dev_id)
                continue
            dev = devices_map.get(dev_id)
            last_hb = int(dev["last_heartbeat_at"]) if dev else 0
            if _is_online(last_hb, now):
                online.append(dev_id)
            else:
                offline.append(dev_id)

        return JSONResponse(
            status_code=200,
            content={
                "online": online,
                "offline": offline,
                "ttl_seconds": cfg.heartbeat_ttl_seconds,
                "server_time": now,
            },
        )

    @app.post("/api/vr/devices/{device_id}/disconnect-all")
    async def vr_device_disconnect_all(request: Request, device_id: str) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth

        if not DEVICE_ID_RE.fullmatch(device_id):
            return _error_response(400, "Invalid device_id", "INVALID_DEVICE_ID")

        try:
            queued, online, session_count = await asyncio.to_thread(
                db.queue_device_disconnect_all,
                user_id=user["id"],
                device_id=device_id,
                heartbeat_ttl_seconds=cfg.heartbeat_ttl_seconds,
                disconnect_ttl_seconds=PENDING_DISCONNECT_TTL_SECONDS,
            )
        except DeviceNotBoundError:
            return _error_response(
                403,
                "Device is not bound to current account",
                "DEVICE_NOT_BOUND",
            )

        logger.info(
            "User uid=%s disconnect-all device_id=%s online=%s queued=%s session_count=%d",
            user["id"],
            device_id,
            online,
            queued,
            session_count,
        )
        return JSONResponse(
            status_code=200,
            content={
                "ok": True,
                "queued": queued,
                "online": online,
                "session_count": session_count,
            },
        )

    # ------------------------------------------------------------------
    # 8b. Device Cover Images (Multi-Tenant Isolated + ETag Caching)
    # ------------------------------------------------------------------
    @app.put("/api/vr/devices/{device_id}/cover")
    async def vr_device_cover_put(
        request: Request,
        device_id: str,
        source: str = Query(default="auto"),
    ) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth

        if not DEVICE_ID_RE.fullmatch(device_id):
            return _error_response(400, "Invalid device_id", "INVALID_DEVICE_ID")

        normalized_source = source.strip().lower()
        if normalized_source not in VALID_COVER_SOURCES:
            return _error_response(
                400,
                "source must be 'auto' or 'custom'",
                "INVALID_COVER_SOURCE",
            )

        is_bound = await asyncio.to_thread(db.is_device_bound, user["id"], device_id)
        if not is_bound:
            return _error_response(
                403,
                "Device is not bound to current account",
                "DEVICE_NOT_BOUND",
            )

        raw_ct = (request.headers.get("content-type") or "").split(";", 1)[0].strip().lower()
        if raw_ct and raw_ct not in ALLOWED_COVER_CONTENT_TYPES:
            return _error_response(
                400,
                "Unsupported cover Content-Type; expected image/jpeg, image/webp, or image/png",
                "UNSUPPORTED_COVER_FORMAT",
            )

        try:
            body = await _read_bounded_binary_body(request, MAX_DEVICE_COVER_BYTES)
        except _RequestBodyError as exc:
            return _error_response(exc.status_code, exc.message, exc.error_code)

        if not body:
            return _error_response(400, "Cover image body cannot be empty", "EMPTY_COVER_IMAGE")

        detected_ct = detect_cover_image_content_type(body)
        if detected_ct is None:
            return _error_response(
                400,
                "Invalid image magic bytes; only JPEG, WebP, and PNG are allowed",
                "INVALID_COVER_IMAGE",
            )
        if raw_ct and raw_ct != detected_ct:
            return _error_response(
                400,
                "Content-Type does not match image magic bytes",
                "COVER_CONTENT_TYPE_MISMATCH",
            )

        cover_hash = hashlib.sha256(body).hexdigest()
        try:
            result = await asyncio.to_thread(
                db.upsert_device_cover,
                user_id=user["id"],
                device_id=device_id,
                cover_hash=cover_hash,
                cover_source=normalized_source,
                content_type=detected_ct,
                image_bytes=body,
            )
        except DeviceNotBoundError:
            return _error_response(
                403,
                "Device is not bound to current account",
                "DEVICE_NOT_BOUND",
            )

        if result["status"] == "skipped_custom_preserved":
            return JSONResponse(
                status_code=200,
                content={
                    "status": "skipped_custom_preserved",
                    "cover_hash": result["cover_hash"],
                },
            )

        return JSONResponse(
            status_code=200,
            content={
                "status": "ok",
                "cover_hash": result["cover_hash"],
                "cover_source": result["cover_source"],
                "updated_at": result["updated_at"],
            },
        )

    @app.get("/api/vr/devices/{device_id}/cover")
    async def vr_device_cover_get(request: Request, device_id: str) -> Response:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth

        if not DEVICE_ID_RE.fullmatch(device_id):
            return _error_response(400, "Invalid device_id", "INVALID_DEVICE_ID")

        try:
            cover = await asyncio.to_thread(
                db.get_device_cover,
                user_id=user["id"],
                device_id=device_id,
            )
        except DeviceNotBoundError:
            return _error_response(
                403,
                "Device is not bound to current account",
                "DEVICE_NOT_BOUND",
            )

        if cover is None:
            return _error_response(404, "Device cover not found", "COVER_NOT_FOUND")

        etag = f'"{cover["cover_hash"]}"'
        cache_headers = {
            "ETag": etag,
            "Cache-Control": "private, max-age=86400",
            "X-Content-Type-Options": "nosniff",
        }
        if _if_none_match_matches(request.headers.get("if-none-match"), cover["cover_hash"]):
            return Response(status_code=304, headers=cache_headers)

        return Response(
            content=cover["image_bytes"],
            status_code=200,
            media_type=cover["content_type"],
            headers=cache_headers,
        )

    @app.delete("/api/vr/devices/{device_id}/cover")
    async def vr_device_cover_delete(request: Request, device_id: str) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, _sess, user = auth

        if not DEVICE_ID_RE.fullmatch(device_id):
            return _error_response(400, "Invalid device_id", "INVALID_DEVICE_ID")

        try:
            await asyncio.to_thread(
                db.delete_device_cover,
                user_id=user["id"],
                device_id=device_id,
            )
        except DeviceNotBoundError:
            return _error_response(
                403,
                "Device is not bound to current account",
                "DEVICE_NOT_BOUND",
            )

        return JSONResponse(status_code=200, content={"status": "deleted"})

    # ------------------------------------------------------------------
    # 9. Same-Account One-Time Connect Ticket (100% src/vibe_auth.rs compatible)
    # ------------------------------------------------------------------
    @app.post("/api/vr/connect-ticket")
    async def vr_connect_ticket(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth

        payload = await _parse_json_object(request)
        raw_source = payload.get("source_id")
        raw_target = payload.get("target_id")
        if (
            not isinstance(raw_source, str)
            or not DEVICE_ID_RE.fullmatch(raw_source)
            or not isinstance(raw_target, str)
            or not DEVICE_ID_RE.fullmatch(raw_target)
        ):
            return _error_response(400, "Invalid device id", "INVALID_DEVICE_ID")
        if raw_source == raw_target:
            return _error_response(
                400,
                "source_id and target_id must differ",
                "SAME_DEVICE_ID",
            )

        if str(session.get("device_id") or "") != raw_source:
            return _error_response(403, "Source device mismatch", "SOURCE_DEVICE_MISMATCH")

        if not user["allow_passwordless"]:
            return _error_response(
                403,
                "Passwordless same-account connect is disabled",
                "PASSWORDLESS_DISABLED",
            )

        if not await asyncio.to_thread(
            db.has_active_session_for_device, user["id"], raw_target
        ):
            return _error_response(
                404,
                "Target device is not logged in under the same account",
                "TARGET_NOT_LOGGED_IN",
            )

        ticket = generate_access_token()
        ticket_hash = hash_token(ticket, cfg.token_secret)
        await asyncio.to_thread(
            db.create_connect_ticket,
            ticket_hash=ticket_hash,
            user_id=user["id"],
            source_id=raw_source,
            target_id=raw_target,
            ttl_seconds=CONNECT_TICKET_TTL_SECONDS,
        )
        logger.info(
            "Issued same-account connect ticket uid=%s source_id=%s target_id=%s",
            user["id"],
            raw_source,
            raw_target,
        )
        return JSONResponse(
            status_code=200,
            content={
                "ticket": ticket,
                "expires_in": CONNECT_TICKET_TTL_SECONDS,
            },
        )

    @app.post("/api/vr/verify-ticket")
    async def vr_verify_ticket(request: Request) -> JSONResponse:
        auth = await authenticate_async(request)
        if auth is None:
            return unauthorized_response()
        _tok, session, user = auth

        payload = await _parse_json_object(request)
        raw_ticket = payload.get("ticket")
        raw_source = payload.get("source_id")
        raw_target = payload.get("target_id")
        if (
            not isinstance(raw_ticket, str)
            or not (CONNECT_TICKET_MIN_LEN <= len(raw_ticket) <= CONNECT_TICKET_MAX_LEN)
            or not isinstance(raw_source, str)
            or not DEVICE_ID_RE.fullmatch(raw_source)
            or not isinstance(raw_target, str)
            or not DEVICE_ID_RE.fullmatch(raw_target)
        ):
            return _error_response(
                400,
                "Invalid ticket verification payload",
                "INVALID_TICKET_PAYLOAD",
                extra={"ok": False},
            )

        if str(session.get("device_id") or "") != raw_target:
            return _error_response(
                403,
                "Target device mismatch",
                "TARGET_DEVICE_MISMATCH",
                extra={"ok": False},
            )

        if not user["allow_passwordless"]:
            return _error_response(
                403,
                "Passwordless same-account connect is disabled",
                "PASSWORDLESS_DISABLED",
                extra={"ok": False},
            )

        if not await asyncio.to_thread(
            db.has_active_session_for_device, user["id"], raw_source
        ):
            return _error_response(
                403,
                "Source device session is no longer active",
                "SOURCE_SESSION_INACTIVE",
                extra={"ok": False},
            )

        ticket_hash = hash_token(raw_ticket, cfg.token_secret)
        valid = await asyncio.to_thread(
            db.consume_connect_ticket,
            ticket_hash=ticket_hash,
            user_id=user["id"],
            source_id=raw_source,
            target_id=raw_target,
        )
        if not valid:
            logger.warning(
                "Rejected connect ticket uid=%s source_id=%s target_id=%s",
                user["id"],
                raw_source,
                raw_target,
            )
            return _error_response(
                403,
                "Invalid or expired connect ticket",
                "INVALID_TICKET",
                extra={"ok": False},
            )

        logger.info(
            "Verified same-account connect ticket uid=%s source_id=%s target_id=%s",
            user["id"],
            raw_source,
            raw_target,
        )
        return JSONResponse(
            status_code=200,
            content={"ok": True, "username": user["username"], "uid": user["id"]},
        )

    register_signal_routes(app, cfg=cfg, db=db, hub=hub)

    return app
