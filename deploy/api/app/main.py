"""VibeRemote isolated personal address book & heartbeat FastAPI application."""

from __future__ import annotations

import asyncio
import json
import logging
import re
from contextlib import asynccontextmanager
from typing import Any, Callable

from fastapi import FastAPI, Query, Request
from fastapi.responses import JSONResponse, PlainTextResponse

from app.config import Settings, load_settings
from app.db import Database, DeviceLimitExceededError
from app.security import (
    LoginRateLimiter,
    generate_access_token,
    hash_token,
    resolve_client_ip,
    verify_admin_credentials,
)

DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{3,64}$")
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

logger = logging.getLogger("vr.api")


class _RequestBodyError(Exception):
    def __init__(self, status_code: int, message: str) -> None:
        super().__init__(message)
        self.status_code = status_code
        self.message = message


def _truncate_str(value: Any, max_len: int) -> str:
    if value is None:
        return ""
    if not isinstance(value, str):
        value = str(value)
    return value[:max_len]


def _build_user_payload(username: str) -> dict[str, Any]:
    return {
        "name": username,
        "display_name": username,
        "avatar": "",
        "email": "",
        "note": "",
        "status": 1,
        "is_admin": True,
        "info": {
            "email_verification": False,
            "email_alarm_notification": False,
            "login_device_whitelist": [],
            "other": {},
        },
    }


async def _parse_json_object(
    request: Request,
    *,
    max_bytes: int = MAX_JSON_BODY_BYTES,
    allow_empty: bool = False,
) -> dict[str, Any]:
    body = await request.body()
    if len(body) > max_bytes:
        raise _RequestBodyError(413, "Payload too large")
    if not body or not body.strip():
        if allow_empty:
            return {}
        raise _RequestBodyError(400, "Invalid JSON payload")
    try:
        parsed = json.loads(body.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise _RequestBodyError(400, "Invalid JSON payload") from exc
    if not isinstance(parsed, dict):
        raise _RequestBodyError(400, "Invalid JSON payload")
    return parsed


def _validate_device_identity(payload: dict[str, Any]) -> tuple[str, str]:
    raw_id = payload.get("id")
    raw_uuid = payload.get("uuid")
    if not isinstance(raw_id, str) or not DEVICE_ID_RE.fullmatch(raw_id):
        raise _RequestBodyError(400, "Invalid device id")
    if not isinstance(raw_uuid, str):
        raise _RequestBodyError(400, "Invalid device uuid")
    device_uuid = raw_uuid.strip()
    if not device_uuid or len(device_uuid) > 128:
        raise _RequestBodyError(400, "Invalid device uuid")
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
    time_fn: Callable[[], float] | None = None,
    monotonic_fn: Callable[[], float] | None = None,
) -> FastAPI:
    cfg = load_settings() if settings is None else settings

    logging.basicConfig(
        level=getattr(logging, cfg.log_level, logging.INFO),
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    logger.setLevel(getattr(logging, cfg.log_level, logging.INFO))

    db = Database(cfg.db_path, max_devices=cfg.max_devices, time_fn=time_fn)
    rate_limiter = LoginRateLimiter(
        max_failures=cfg.login_rate_limit_max,
        window_seconds=cfg.login_rate_limit_window_seconds,
        monotonic_fn=monotonic_fn,
    )

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        _app.state.kdf_semaphore = asyncio.Semaphore(1)
        logger.info(
            "vr/api started (user=%s, heartbeat_ttl=%ds, max_devices=%d)",
            cfg.admin_username,
            cfg.heartbeat_ttl_seconds,
            cfg.max_devices,
        )
        try:
            yield
        finally:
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
    app.state.rate_limiter = rate_limiter
    app.state.kdf_semaphore = None

    @app.middleware("http")
    async def security_headers_middleware(request: Request, call_next):
        response = await call_next(request)
        if request.url.path.startswith("/api/"):
            response.headers.setdefault("Cache-Control", "no-store")
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        return response

    @app.exception_handler(_RequestBodyError)
    async def handle_body_error(_request: Request, exc: _RequestBodyError) -> JSONResponse:
        return JSONResponse(status_code=exc.status_code, content={"error": exc.message})

    @app.exception_handler(Exception)
    async def handle_unexpected_error(_request: Request, _exc: Exception) -> JSONResponse:
        logger.error("Unhandled internal error during request processing")
        return JSONResponse(status_code=500, content={"error": "Internal server error"})

    def get_client_ip(request: Request) -> str:
        direct_host = request.client.host if request.client else None
        return resolve_client_ip(
            direct_host,
            request.headers.get("x-real-ip"),
            cfg.trusted_proxy_cidrs,
        )

    def authenticate(request: Request) -> tuple[str, dict[str, Any]] | None:
        token = _extract_bearer_token(request)
        if token is None:
            return None
        token_hash = hash_token(token, cfg.token_secret)
        session = db.get_valid_session(token_hash)
        if session is None:
            return None
        return token_hash, session

    def unauthorized_response() -> JSONResponse:
        return JSONResponse(status_code=401, content={"error": "Unauthorized"})

    def check_device_whitelist(device_id: str) -> JSONResponse | None:
        if cfg.allowed_device_ids and device_id not in cfg.allowed_device_ids:
            return JSONResponse(status_code=403, content={"error": "Device ID is not allowed"})
        return None

    # ------------------------------------------------------------------
    # 1. Health & Readiness
    # ------------------------------------------------------------------
    @app.get("/health")
    async def health() -> dict[str, str]:
        return {"status": "ok"}

    @app.get("/ready")
    async def ready() -> JSONResponse:
        if db.check_ready():
            return JSONResponse(status_code=200, content={"status": "ready"})
        return JSONResponse(status_code=503, content={"status": "not_ready"})

    # ------------------------------------------------------------------
    # 2. Authentication & Session
    # ------------------------------------------------------------------
    @app.get("/api/login-options")
    async def login_options() -> list[str]:
        return []

    @app.post("/api/login")
    async def login(request: Request) -> JSONResponse:
        client_ip = get_client_ip(request)
        if rate_limiter.is_limited(client_ip):
            logger.warning("Login rate limited for client_ip=%s", client_ip)
            return JSONResponse(
                status_code=429,
                content={"error": "Too many login attempts, please retry later"},
            )

        payload = await _parse_json_object(request)
        raw_username = payload.get("username")
        raw_password = payload.get("password")
        username = raw_username if isinstance(raw_username, str) else ""
        password = raw_password if isinstance(raw_password, str) else ""

        kdf_semaphore = app.state.kdf_semaphore
        if kdf_semaphore is None:
            kdf_semaphore = asyncio.Semaphore(1)
            app.state.kdf_semaphore = kdf_semaphore

        async with kdf_semaphore:
            if rate_limiter.is_limited(client_ip):
                logger.warning("Login rate limited for client_ip=%s", client_ip)
                return JSONResponse(
                    status_code=429,
                    content={"error": "Too many login attempts, please retry later"},
                )
            authenticated = await asyncio.to_thread(
                verify_admin_credentials,
                username,
                password,
                cfg.admin_username,
                cfg.admin_password_hash,
            )
            if not authenticated:
                failures = rate_limiter.record_failure(client_ip)
                logger.warning("Failed login attempt from client_ip=%s (count=%d)", client_ip, failures)
                return JSONResponse(
                    status_code=401,
                    content={"error": "Invalid username or password"},
                )
            rate_limiter.reset(client_ip)

        access_token = generate_access_token()
        token_hash = hash_token(access_token, cfg.token_secret)

        device_id = _truncate_str(payload.get("id"), 64)
        device_uuid = _truncate_str(payload.get("uuid"), 128)
        raw_device_info = payload.get("deviceInfo")
        if isinstance(raw_device_info, dict):
            sanitized_info = {
                "os": _truncate_str(raw_device_info.get("os"), 64),
                "type": _truncate_str(raw_device_info.get("type"), 32),
                "name": _truncate_str(raw_device_info.get("name"), 128),
            }
        else:
            sanitized_info = {}

        db.create_session(
            token_hash=token_hash,
            username=cfg.admin_username,
            device_id=device_id,
            device_uuid=device_uuid,
            device_info_json=json.dumps(sanitized_info, separators=(",", ":")),
            ttl_seconds=cfg.token_ttl_seconds,
        )
        logger.info("Successful login from client_ip=%s device_id=%s", client_ip, device_id or "-")
        return JSONResponse(
            status_code=200,
            content={
                "access_token": access_token,
                "type": "access_token",
                "user": _build_user_payload(cfg.admin_username),
            },
        )

    @app.post("/api/currentUser")
    async def current_user(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        token_hash, session = auth
        if not session.get("device_id"):
            try:
                payload = await _parse_json_object(request, allow_empty=True)
            except _RequestBodyError:
                payload = {}
            raw_id = payload.get("id")
            if isinstance(raw_id, str) and DEVICE_ID_RE.fullmatch(raw_id):
                db.backfill_session_device_id(token_hash, raw_id)
        return JSONResponse(status_code=200, content=_build_user_payload(cfg.admin_username))

    @app.post("/api/logout")
    async def logout(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        token_hash, _session = auth
        db.delete_session(token_hash)
        return JSONResponse(status_code=200, content={})

    @app.post("/api/register")
    @app.post("/api/signup")
    @app.post("/api/users/register")
    async def registration_disabled() -> JSONResponse:
        return JSONResponse(
            status_code=403,
            content={"error": "Public registration is disabled"},
        )

    # ------------------------------------------------------------------
    # 3. LegacyAb Personal Address Book
    # ------------------------------------------------------------------
    @app.post("/api/ab/personal")
    async def ab_personal(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        return JSONResponse(status_code=404, content={"error": "Legacy address book mode"})

    def _get_enriched_ab_response() -> JSONResponse:
        ab = db.get_address_book(cfg.admin_username)
        devices_map = db.get_devices_map()
        enriched_peers: list[dict[str, Any]] = []
        for peer in ab["peers"]:
            item = dict(peer)
            dev = devices_map.get(str(item.get("id", "")))
            if dev is not None:
                if not item.get("hostname") and dev["hostname"]:
                    item["hostname"] = dev["hostname"]
                if not item.get("username") and dev["username"]:
                    item["username"] = dev["username"]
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
    async def get_ab(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        return _get_enriched_ab_response()

    @app.post("/api/ab")
    async def post_ab(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        payload = await _parse_json_object(request)
        try:
            canonical_json = _validate_and_normalize_ab(payload.get("data"))
        except ValueError:
            return JSONResponse(
                status_code=400,
                content={"error": "Invalid address book payload"},
            )
        db.save_address_book(cfg.admin_username, canonical_json)
        return JSONResponse(status_code=200, content={})

    # ------------------------------------------------------------------
    # 4. Read-only Group Compatibility Endpoints
    # ------------------------------------------------------------------
    @app.get("/api/device-group/accessible")
    async def device_group_accessible(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        return JSONResponse(status_code=200, content={"total": 0, "data": []})

    @app.get("/api/users")
    async def list_users(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        return JSONResponse(
            status_code=200,
            content={"total": 1, "data": [_build_user_payload(cfg.admin_username)]},
        )

    @app.get("/api/peers")
    async def list_peers(
        request: Request,
        current: int = Query(default=1, ge=1),
        pageSize: int = Query(default=100, ge=1, le=500),
    ) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        devices = db.list_devices()
        total = len(devices)
        start = (current - 1) * pageSize
        page_slice = devices[start : start + pageSize]
        data = [
            {
                "id": dev["id"],
                "info": {
                    "username": dev["username"],
                    "os": dev["os"],
                    "device_name": dev["hostname"],
                },
                "status": 1,
                "user": cfg.admin_username,
                "user_name": cfg.admin_username,
                "device_group_name": "",
                "note": "",
            }
            for dev in page_slice
        ]
        return JSONResponse(status_code=200, content={"total": total, "data": data})

    # ------------------------------------------------------------------
    # 5. Device Sysinfo, Heartbeat & Audit (src/hbbs_http/sync.rs)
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
            db.upsert_sysinfo(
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
        except DeviceLimitExceededError:
            return JSONResponse(status_code=429, content={"error": "Device limit exceeded"})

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

        client_ip = get_client_ip(request)
        try:
            has_sysinfo = db.upsert_heartbeat(
                device_id=device_id,
                device_uuid=device_uuid,
                active_conns=active_conns,
                last_ip=client_ip,
            )
        except DeviceLimitExceededError:
            return JSONResponse(status_code=429, content={"error": "Device limit exceeded"})

        if not has_sysinfo:
            return JSONResponse(status_code=200, content={"sysinfo": 1})
        return JSONResponse(status_code=200, content={"modified_at": 0})

    @app.post("/api/audit")
    @app.post("/api/audit/{typ}")
    async def post_audit(request: Request, typ: str = ""):
        _ = typ
        body = await request.body()
        if len(body) > MAX_AUDIT_BODY_BYTES:
            return JSONResponse(status_code=413, content={"error": "Payload too large"})
        return PlainTextResponse("", status_code=200)

    # ------------------------------------------------------------------
    # 6. VibeRemote Presence Extension Endpoints
    # ------------------------------------------------------------------
    def _is_online(last_heartbeat_at: int, now: int) -> bool:
        return last_heartbeat_at > 0 and (now - last_heartbeat_at) <= cfg.heartbeat_ttl_seconds

    @app.get("/api/vr/devices")
    async def vr_devices(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        now = db.now()
        ab = db.get_address_book(cfg.admin_username)
        devices_map = db.get_devices_map()

        ab_peers_map: dict[str, dict[str, Any]] = {}
        for peer in ab["peers"]:
            pid = str(peer.get("id", ""))
            if pid:
                ab_peers_map[pid] = peer

        all_ids = set(ab_peers_map.keys()) | set(devices_map.keys())
        result: list[dict[str, Any]] = []
        for dev_id in all_ids:
            peer = ab_peers_map.get(dev_id)
            dev = devices_map.get(dev_id)
            last_hb = int(dev["last_heartbeat_at"]) if dev else 0
            online = _is_online(last_hb, now)

            peer_tags = peer.get("tags", []) if peer else []
            tags = [str(t) for t in peer_tags] if isinstance(peer_tags, list) else []

            result.append(
                {
                    "id": dev_id,
                    "in_address_book": peer is not None,
                    "online": online,
                    "last_heartbeat_at": last_hb,
                    "active_conns": list(dev["active_conns"]) if dev else [],
                    "alias": str(peer.get("alias", "")) if peer else "",
                    "hostname": (
                        str(peer.get("hostname", ""))
                        if peer and peer.get("hostname")
                        else (dev["hostname"] if dev else "")
                    ),
                    "username": (
                        str(peer.get("username", ""))
                        if peer and peer.get("username")
                        else (dev["username"] if dev else "")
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
                }
            )

        result.sort(key=lambda d: (not d["in_address_book"], not d["online"], d["id"]))
        return JSONResponse(
            status_code=200,
            content={
                "devices": result,
                "ttl_seconds": cfg.heartbeat_ttl_seconds,
                "server_time": now,
            },
        )

    @app.post("/api/vr/devices/online")
    async def vr_devices_online(request: Request) -> JSONResponse:
        if authenticate(request) is None:
            return unauthorized_response()
        payload = await _parse_json_object(request)
        raw_ids = payload.get("ids")
        if not isinstance(raw_ids, list) or len(raw_ids) > MAX_ONLINE_QUERY_IDS:
            return JSONResponse(status_code=400, content={"error": "Invalid ids payload"})

        deduped_ids: list[str] = []
        seen: set[str] = set()
        for item in raw_ids:
            if not isinstance(item, str) or not item.strip() or len(item) > 128:
                return JSONResponse(status_code=400, content={"error": "Invalid ids payload"})
            if item not in seen:
                seen.add(item)
                deduped_ids.append(item)

        now = db.now()
        devices_map = db.get_devices_map()
        online: list[str] = []
        offline: list[str] = []
        for dev_id in deduped_ids:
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

    # ------------------------------------------------------------------
    # 7. Same-Account One-Time Connect Ticket (UU-style passwordless connect)
    # ------------------------------------------------------------------
    @app.post("/api/vr/connect-ticket")
    async def vr_connect_ticket(request: Request) -> JSONResponse:
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _token_hash, session = auth

        payload = await _parse_json_object(request)
        raw_source = payload.get("source_id")
        raw_target = payload.get("target_id")
        if (
            not isinstance(raw_source, str)
            or not DEVICE_ID_RE.fullmatch(raw_source)
            or not isinstance(raw_target, str)
            or not DEVICE_ID_RE.fullmatch(raw_target)
        ):
            return JSONResponse(status_code=400, content={"error": "Invalid device id"})
        if raw_source == raw_target:
            return JSONResponse(
                status_code=400,
                content={"error": "source_id and target_id must differ"},
            )

        session_device_id = str(session.get("device_id") or "")
        if session_device_id != raw_source:
            return JSONResponse(status_code=403, content={"error": "Source device mismatch"})

        username = str(session["username"])
        if not db.has_active_session_for_device(username, raw_target):
            return JSONResponse(
                status_code=404,
                content={"error": "Target device is not logged in under the same account"},
            )

        ticket = generate_access_token()
        ticket_hash = hash_token(ticket, cfg.token_secret)
        db.create_connect_ticket(
            ticket_hash=ticket_hash,
            username=username,
            source_id=raw_source,
            target_id=raw_target,
            ttl_seconds=CONNECT_TICKET_TTL_SECONDS,
        )
        logger.info(
            "Issued same-account connect ticket source_id=%s target_id=%s",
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
        auth = authenticate(request)
        if auth is None:
            return unauthorized_response()
        _token_hash, session = auth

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
            return JSONResponse(
                status_code=400,
                content={"ok": False, "error": "Invalid ticket verification payload"},
            )

        session_device_id = str(session.get("device_id") or "")
        if session_device_id != raw_target:
            return JSONResponse(
                status_code=403,
                content={"ok": False, "error": "Target device mismatch"},
            )

        username = str(session["username"])
        ticket_hash = hash_token(raw_ticket, cfg.token_secret)
        valid = db.consume_connect_ticket(
            ticket_hash=ticket_hash,
            username=username,
            source_id=raw_source,
            target_id=raw_target,
        )
        if not valid:
            logger.warning(
                "Rejected connect ticket source_id=%s target_id=%s",
                raw_source,
                raw_target,
            )
            return JSONResponse(
                status_code=403,
                content={"ok": False, "error": "Invalid or expired connect ticket"},
            )

        logger.info(
            "Verified same-account connect ticket source_id=%s target_id=%s",
            raw_source,
            raw_target,
        )
        return JSONResponse(
            status_code=200,
            content={"ok": True, "username": username},
        )

    return app
