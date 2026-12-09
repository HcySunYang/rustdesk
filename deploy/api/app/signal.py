"""In-memory WebSocket P2P signaling hub for VibeRemote (/api/vr/signal)."""

from __future__ import annotations

import asyncio
import json
import logging
import re
import secrets
import time
from collections import OrderedDict
from dataclasses import dataclass, field
from typing import Any, Callable

from fastapi import FastAPI, WebSocket
from starlette.websockets import WebSocketDisconnect

from app.config import Settings
from app.db import Database
from app.security import hash_token

MAX_TOTAL_CONNECTIONS = 64
MAX_CONNECTIONS_PER_USER = 16
MAX_MESSAGE_BYTES = 16 * 1024
PING_INTERVAL_SECONDS = 45.0
IDLE_TIMEOUT_SECONDS = 90.0
SEND_TIMEOUT_SECONDS = 5.0
TICKET_SESSION_TTL_SECONDS = 60.0
MAX_TICKET_SESSIONS = 256
TRACE_ROUTE_TTL_SECONDS = 60.0
MAX_TRACE_ROUTES = 256

MAX_TRACE_ID_LEN = 64
CONNECT_TICKET_MIN_LEN = 16
CONNECT_TICKET_MAX_LEN = 128

SIGNAL_ROLE_HOST = "host"
SIGNAL_ROLE_CLIENT = "client"
ALLOWED_SIGNAL_ROLES = frozenset({SIGNAL_ROLE_HOST, SIGNAL_ROLE_CLIENT})

DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{3,64}$")

ALLOWED_MESSAGE_TYPES = frozenset(
    {
        "offer",
        "answer",
        "ice",
        "nat_profile",
        "punch_plan",
        "punch_sync",
        "reject",
        "ping",
        "pong",
    }
)
PEER_MESSAGE_TYPES = frozenset(
    {
        "offer",
        "answer",
        "ice",
        "nat_profile",
        "punch_plan",
        "punch_sync",
        "reject",
    }
)
FORBIDDEN_QUERY_TOKEN_KEYS = frozenset(
    {"token", "access_token", "auth", "authorization", "jwt"}
)

logger = logging.getLogger("vr.api.signal")


@dataclass
class _SignalConnection:
    conn_id: int
    websocket: WebSocket
    user_id: str
    device_id: str
    token_hash: str
    role: str
    last_activity: float
    send_lock: asyncio.Lock = field(default_factory=asyncio.Lock)


def _has_control_chars(value: str) -> bool:
    return any(ord(ch) < 32 or ord(ch) == 127 for ch in value)


def _extract_ws_bearer_token(websocket: WebSocket) -> str | None:
    auth = websocket.headers.get("authorization")
    if not auth:
        return None
    parts = auth.split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return None
    token = parts[1].strip()
    if not token or len(token) > 512:
        return None
    return token


def _has_forbidden_query_token(websocket: WebSocket) -> bool:
    return any(
        key.strip().lower() in FORBIDDEN_QUERY_TOKEN_KEYS
        for key in websocket.query_params.keys()
    )


def _make_envelope(
    *,
    msg_type: str,
    trace_id: str,
    from_device: str,
    to_device: str,
    ts_ms: int,
    payload: dict[str, Any],
) -> dict[str, Any]:
    return {
        "v": 1,
        "type": msg_type,
        "trace_id": trace_id,
        "from_device": from_device,
        "to_device": to_device,
        "ts_ms": ts_ms,
        "payload": payload,
    }


async def _safe_close(websocket: WebSocket, code: int, reason: str = "") -> None:
    try:
        await websocket.close(code=code, reason=reason)
    except Exception:
        pass


class SignalHub:
    """Bounded, in-memory WebSocket signaling registry (zero DB writes, zero history)."""

    def __init__(
        self,
        *,
        max_total_connections: int = MAX_TOTAL_CONNECTIONS,
        max_connections_per_user: int = MAX_CONNECTIONS_PER_USER,
        max_message_bytes: int = MAX_MESSAGE_BYTES,
        ping_interval_seconds: float = PING_INTERVAL_SECONDS,
        idle_timeout_seconds: float = IDLE_TIMEOUT_SECONDS,
        send_timeout_seconds: float = SEND_TIMEOUT_SECONDS,
        ticket_session_ttl_seconds: float = TICKET_SESSION_TTL_SECONDS,
        max_ticket_sessions: int = MAX_TICKET_SESSIONS,
        time_fn: Callable[[], float] | None = None,
        monotonic_fn: Callable[[], float] | None = None,
    ) -> None:
        self.max_total_connections = max_total_connections
        self.max_connections_per_user = max_connections_per_user
        self.max_message_bytes = max_message_bytes
        self.ping_interval_seconds = float(ping_interval_seconds)
        self.idle_timeout_seconds = float(idle_timeout_seconds)
        self.send_timeout_seconds = float(send_timeout_seconds)
        self.ticket_session_ttl_seconds = float(ticket_session_ttl_seconds)
        self.max_ticket_sessions = max_ticket_sessions
        self._time_fn = time.time if time_fn is None else time_fn
        self._monotonic_fn = time.monotonic if monotonic_fn is None else monotonic_fn

        self._host_connections: dict[str, _SignalConnection] = {}
        self._client_connections: dict[int, _SignalConnection] = {}
        self._ticket_sessions: OrderedDict[tuple[str, frozenset[str]], float] = OrderedDict()
        self._trace_routes: OrderedDict[
            tuple[str, str, str], tuple[_SignalConnection, float]
        ] = OrderedDict()
        self._next_conn_id = 1

    @property
    def active_count(self) -> int:
        return len(self._host_connections) + len(self._client_connections)

    def next_conn_id(self) -> int:
        cid = self._next_conn_id
        self._next_conn_id += 1
        return cid

    def now_ms(self) -> int:
        return int(float(self._time_fn()) * 1000)

    def now_monotonic(self) -> float:
        return float(self._monotonic_fn())

    def _all_connections(self) -> list[_SignalConnection]:
        return list(self._host_connections.values()) + list(self._client_connections.values())

    def _user_connection_count(self, user_id: str) -> int:
        return sum(1 for c in self._all_connections() if c.user_id == user_id)

    def can_accept(
        self,
        user_id: str,
        device_id: str,
        *,
        role: str = SIGNAL_ROLE_HOST,
    ) -> bool:
        if role == SIGNAL_ROLE_HOST:
            existing = self._host_connections.get(device_id)
            if existing is not None and existing.user_id == user_id:
                return True
        if self.active_count >= self.max_total_connections:
            return False
        if self._user_connection_count(user_id) >= self.max_connections_per_user:
            return False
        return True

    def register(
        self,
        conn: _SignalConnection,
    ) -> tuple[bool, _SignalConnection | None]:
        """Atomically register a connection; returns `(accepted, superseded_conn)`."""
        if not self.can_accept(conn.user_id, conn.device_id, role=conn.role):
            return False, None
        if conn.role == SIGNAL_ROLE_HOST:
            old_conn = self._host_connections.get(conn.device_id)
            self._host_connections[conn.device_id] = conn
            return True, old_conn
        self._client_connections[conn.conn_id] = conn
        return True, None

    def unregister(self, conn: _SignalConnection) -> None:
        """Remove `conn` only if it is still the exact registered instance."""
        if conn.role == SIGNAL_ROLE_HOST:
            if self._host_connections.get(conn.device_id) is conn:
                del self._host_connections[conn.device_id]
        else:
            if self._client_connections.get(conn.conn_id) is conn:
                del self._client_connections[conn.conn_id]
            stale_keys = [
                k for k, (c, _exp) in self._trace_routes.items() if c is conn
            ]
            for key in stale_keys:
                self._trace_routes.pop(key, None)

    def get_host_connection(self, device_id: str) -> _SignalConnection | None:
        return self._host_connections.get(device_id)

    def _prune_trace_routes(self, now_mono: float) -> None:
        expired = [k for k, (_c, exp) in self._trace_routes.items() if exp <= now_mono]
        for key in expired:
            del self._trace_routes[key]
        while len(self._trace_routes) >= MAX_TRACE_ROUTES:
            self._trace_routes.popitem(last=False)

    def record_client_trace(
        self,
        trace_id: str,
        client_conn: _SignalConnection,
        host_device_id: str,
    ) -> None:
        now_mono = self.now_monotonic()
        self._prune_trace_routes(now_mono)
        key = (trace_id, client_conn.device_id, host_device_id)
        self._trace_routes[key] = (client_conn, now_mono + TRACE_ROUTE_TTL_SECONDS)
        self._trace_routes.move_to_end(key)

    def resolve_target(
        self,
        sender_conn: _SignalConnection,
        trace_id: str,
        to_device: str,
    ) -> _SignalConnection | None:
        """Resolve destination connection by role & trace_id (backward-compatible with host-only)."""
        if sender_conn.role == SIGNAL_ROLE_CLIENT:
            self.record_client_trace(trace_id, sender_conn, to_device)
            return self._host_connections.get(to_device)

        # Host replying to a transient client's trace_id: route directly to that client socket.
        route_key = (trace_id, to_device, sender_conn.device_id)
        entry = self._trace_routes.get(route_key)
        if entry is not None:
            client_conn, exp = entry
            if (
                exp > self.now_monotonic()
                and self._client_connections.get(client_conn.conn_id) is client_conn
            ):
                return client_conn
            self._trace_routes.pop(route_key, None)

        return self._host_connections.get(to_device)

    def _prune_ticket_sessions(self, now_mono: float) -> None:
        expired = [k for k, exp in self._ticket_sessions.items() if exp <= now_mono]
        for key in expired:
            del self._ticket_sessions[key]
        while len(self._ticket_sessions) >= self.max_ticket_sessions:
            self._ticket_sessions.popitem(last=False)

    def record_ticket_session(self, trace_id: str, peer_a: str, peer_b: str) -> None:
        now_mono = self.now_monotonic()
        self._prune_ticket_sessions(now_mono)
        key = (trace_id, frozenset((peer_a, peer_b)))
        self._ticket_sessions[key] = now_mono + self.ticket_session_ttl_seconds
        self._ticket_sessions.move_to_end(key)

    def has_active_ticket_session(self, trace_id: str, peer_a: str, peer_b: str) -> bool:
        now_mono = self.now_monotonic()
        key = (trace_id, frozenset((peer_a, peer_b)))
        exp = self._ticket_sessions.get(key)
        if exp is None:
            return False
        if exp <= now_mono:
            self._ticket_sessions.pop(key, None)
            return False
        return True

    async def send_json(self, conn: _SignalConnection, envelope: dict[str, Any]) -> bool:
        text = json.dumps(envelope, separators=(",", ":"), ensure_ascii=False)
        async with conn.send_lock:
            try:
                await asyncio.wait_for(
                    conn.websocket.send_text(text),
                    timeout=self.send_timeout_seconds,
                )
                return True
            except Exception:
                return False

    async def disconnect_session(self, token_hash: str) -> int:
        targets = [c for c in self._all_connections() if c.token_hash == token_hash]
        for conn in targets:
            self.unregister(conn)
            await _safe_close(conn.websocket, code=1008, reason="session_revoked")
        return len(targets)

    async def disconnect_user(
        self,
        user_id: str,
        *,
        keep_token_hash: str | None = None,
    ) -> int:
        targets = [
            c
            for c in self._all_connections()
            if c.user_id == user_id
            and (keep_token_hash is None or c.token_hash != keep_token_hash)
        ]
        for conn in targets:
            self.unregister(conn)
            await _safe_close(conn.websocket, code=1008, reason="session_revoked")
        return len(targets)

    async def disconnect_device(self, user_id: str, device_id: str) -> int:
        targets = [
            c
            for c in self._all_connections()
            if c.user_id == user_id and c.device_id == device_id
        ]
        for conn in targets:
            self.unregister(conn)
            await _safe_close(conn.websocket, code=1008, reason="session_revoked")
        return len(targets)

    async def close_all(self, code: int = 1001, reason: str = "server_shutdown") -> None:
        conns = self._all_connections()
        self._host_connections.clear()
        self._client_connections.clear()
        self._ticket_sessions.clear()
        self._trace_routes.clear()
        for conn in conns:
            await _safe_close(conn.websocket, code=code, reason=reason)


def register_signal_routes(
    app: FastAPI,
    *,
    cfg: Settings,
    db: Database,
    hub: SignalHub,
) -> None:
    """Mount `/api/vr/signal` WebSocket signaling route onto the FastAPI application."""

    async def _send_reject(
        conn: _SignalConnection,
        *,
        trace_id: str,
        reason: str,
        extra: dict[str, Any] | None = None,
    ) -> bool:
        payload: dict[str, Any] = {"reason": reason}
        if extra:
            payload.update(extra)
        return await hub.send_json(
            conn,
            _make_envelope(
                msg_type="reject",
                trace_id=trace_id,
                from_device="server",
                to_device=conn.device_id,
                ts_ms=hub.now_ms(),
                payload=payload,
            ),
        )

    def _is_session_active(token_hash: str, expected_user_id: str) -> bool:
        res = db.get_valid_session_with_user(token_hash)
        if res is None:
            return False
        _sess, usr = res
        return str(usr["id"]) == expected_user_id

    def _check_session_and_devices(
        token_hash: str,
        expected_user_id: str,
    ) -> tuple[bool, dict[str, dict[str, Any]]]:
        if not _is_session_active(token_hash, expected_user_id):
            return False, {}
        return True, db.get_user_devices_map(expected_user_id)

    @app.websocket("/api/vr/signal")
    async def vr_signal(websocket: WebSocket) -> None:
        # P0: Reject any token passed in URL query string BEFORE accepting
        if _has_forbidden_query_token(websocket):
            logger.warning("Rejected signal WS carrying token in URL query string")
            await _safe_close(websocket, code=1008, reason="query_token_forbidden")
            return

        token = _extract_ws_bearer_token(websocket)
        raw_device_id = (websocket.headers.get("x-vr-device-id") or "").strip()
        if token is None or not DEVICE_ID_RE.fullmatch(raw_device_id):
            await _safe_close(websocket, code=1008, reason="unauthorized")
            return

        raw_role = (websocket.headers.get("x-vr-signal-role") or "").strip().lower()
        role = raw_role if raw_role else SIGNAL_ROLE_HOST
        if role not in ALLOWED_SIGNAL_ROLES:
            await _safe_close(websocket, code=1008, reason="invalid_role")
            return

        if cfg.allowed_device_ids and raw_device_id not in cfg.allowed_device_ids:
            await _safe_close(websocket, code=1008, reason="device_not_allowed")
            return

        token_hash = hash_token(token, cfg.token_secret)
        auth_res = await asyncio.to_thread(db.get_valid_session_with_user, token_hash)
        if auth_res is None:
            await _safe_close(websocket, code=1008, reason="unauthorized")
            return

        session_dict, user_dict = auth_res
        user_id = str(user_dict["id"])
        session_device_id = str(session_dict.get("device_id") or "")

        # Device binding check: prevent spoofing another device_id
        if session_device_id:
            if session_device_id != raw_device_id:
                logger.warning(
                    "Rejected signal WS device_id mismatch uid=%s",
                    user_id,
                )
                await _safe_close(websocket, code=1008, reason="device_mismatch")
                return
        else:
            ud_map = await asyncio.to_thread(db.get_user_devices_map, user_id)
            if raw_device_id not in ud_map:
                logger.warning(
                    "Rejected signal WS unbound device uid=%s",
                    user_id,
                )
                await _safe_close(websocket, code=1008, reason="device_unbound")
                return

        # Pre-check capacity before completing WebSocket handshake
        if not hub.can_accept(user_id, raw_device_id, role=role):
            logger.warning(
                "Rejected signal WS capacity reached uid=%s active=%d",
                user_id,
                hub.active_count,
            )
            await _safe_close(websocket, code=1013, reason="capacity_exceeded")
            return

        await websocket.accept()

        now_mono = hub.now_monotonic()
        conn = _SignalConnection(
            conn_id=hub.next_conn_id(),
            websocket=websocket,
            user_id=user_id,
            device_id=raw_device_id,
            token_hash=token_hash,
            role=role,
            last_activity=now_mono,
        )
        accepted, old_conn = hub.register(conn)
        if not accepted:
            await _safe_close(websocket, code=1013, reason="capacity_exceeded")
            return

        if old_conn is not None:
            await _safe_close(old_conn.websocket, code=4409, reason="superseded")

        logger.debug(
            "Signal WS connected uid=%s device_id=%s role=%s active=%d",
            user_id,
            raw_device_id,
            role,
            hub.active_count,
        )

        last_ping_sent = now_mono
        try:
            while True:
                now_mono = hub.now_monotonic()
                idle_remaining = (conn.last_activity + hub.idle_timeout_seconds) - now_mono
                if idle_remaining <= 0:
                    await _safe_close(websocket, code=1001, reason="idle_timeout")
                    break

                ping_due_at = (
                    max(conn.last_activity, last_ping_sent) + hub.ping_interval_seconds
                )
                ping_remaining = ping_due_at - now_mono
                wait_timeout = max(0.01, min(idle_remaining, max(0.0, ping_remaining)))

                try:
                    event = await asyncio.wait_for(websocket.receive(), timeout=wait_timeout)
                except asyncio.TimeoutError:
                    now_mono = hub.now_monotonic()
                    if (now_mono - conn.last_activity) >= hub.idle_timeout_seconds:
                        await _safe_close(websocket, code=1001, reason="idle_timeout")
                        break
                    if (
                        now_mono - max(conn.last_activity, last_ping_sent)
                    ) >= hub.ping_interval_seconds:
                        # P1-3: Re-verify session/user validity on every ping cycle
                        still_valid = await asyncio.to_thread(
                            _is_session_active, conn.token_hash, conn.user_id
                        )
                        if not still_valid:
                            await _safe_close(websocket, code=1008, reason="session_revoked")
                            break
                        ping_env = _make_envelope(
                            msg_type="ping",
                            trace_id=f"srv-{secrets.token_hex(6)}",
                            from_device="server",
                            to_device=conn.device_id,
                            ts_ms=hub.now_ms(),
                            payload={},
                        )
                        if not await hub.send_json(conn, ping_env):
                            await _safe_close(websocket, code=1001, reason="ping_send_failed")
                            break
                        last_ping_sent = now_mono
                    continue
                except WebSocketDisconnect:
                    break

                ev_type = event.get("type")
                if ev_type == "websocket.disconnect":
                    break
                if ev_type != "websocket.receive":
                    continue

                if event.get("bytes") is not None:
                    await _safe_close(websocket, code=1003, reason="binary_not_supported")
                    break

                raw_text = event.get("text")
                if not isinstance(raw_text, str):
                    await _safe_close(websocket, code=1003, reason="invalid_frame")
                    break

                if len(raw_text.encode("utf-8")) > hub.max_message_bytes:
                    await _safe_close(websocket, code=1009, reason="message_too_big")
                    break

                conn.last_activity = hub.now_monotonic()

                try:
                    data = json.loads(raw_text)
                except ValueError:
                    await _send_reject(conn, trace_id="", reason="invalid_envelope")
                    continue

                if not isinstance(data, dict):
                    await _send_reject(conn, trace_id="", reason="invalid_envelope")
                    continue

                version = data.get("v")
                msg_type = data.get("type")
                trace_id = data.get("trace_id")
                payload = data.get("payload")
                raw_ts = data.get("ts_ms")

                if (
                    not (isinstance(version, int) and not isinstance(version, bool) and version == 1)
                    or not isinstance(msg_type, str)
                    or msg_type not in ALLOWED_MESSAGE_TYPES
                    or not isinstance(trace_id, str)
                    or not trace_id.strip()
                    or len(trace_id) > MAX_TRACE_ID_LEN
                    or _has_control_chars(trace_id)
                    or not isinstance(payload, dict)
                ):
                    safe_trace = (
                        trace_id
                        if isinstance(trace_id, str)
                        and len(trace_id) <= MAX_TRACE_ID_LEN
                        and not _has_control_chars(trace_id)
                        else ""
                    )
                    await _send_reject(conn, trace_id=safe_trace, reason="invalid_envelope")
                    continue

                if raw_ts is None:
                    ts_ms = hub.now_ms()
                elif isinstance(raw_ts, int) and not isinstance(raw_ts, bool):
                    ts_ms = raw_ts
                else:
                    await _send_reject(conn, trace_id=trace_id, reason="invalid_envelope")
                    continue

                if msg_type == "ping":
                    pong_env = _make_envelope(
                        msg_type="pong",
                        trace_id=trace_id,
                        from_device="server",
                        to_device=conn.device_id,
                        ts_ms=hub.now_ms(),
                        payload={},
                    )
                    await hub.send_json(conn, pong_env)
                    continue

                if msg_type == "pong":
                    continue

                # Peer-to-peer signaling messages
                to_device = data.get("to_device")
                if (
                    not isinstance(to_device, str)
                    or not DEVICE_ID_RE.fullmatch(to_device)
                    or to_device == conn.device_id
                ):
                    await _send_reject(conn, trace_id=trace_id, reason="invalid_to_device")
                    continue

                raw_from = data.get("from_device")
                if raw_from is not None and raw_from != "":
                    if not isinstance(raw_from, str) or raw_from != conn.device_id:
                        await _send_reject(conn, trace_id=trace_id, reason="invalid_from_device")
                        continue

                # P0/P1-3 Anti-Probing + Continuous Revocation Check:
                # Re-verify session/user validity & bound devices BEFORE checking target online status.
                session_ok, ud_map = await asyncio.to_thread(
                    _check_session_and_devices, conn.token_hash, conn.user_id
                )
                if not session_ok:
                    await _safe_close(websocket, code=1008, reason="session_revoked")
                    break
                same_account_bound = (
                    conn.device_id in ud_map and to_device in ud_map
                )

                auth_mode: str | None = None
                if same_account_bound:
                    auth_mode = "same_account"

                # Check ticket authorization (also allowed as fallback or cross-account grant)
                raw_ticket = payload.get("connect_ticket")
                if auth_mode is None and isinstance(raw_ticket, str):
                    if CONNECT_TICKET_MIN_LEN <= len(raw_ticket) <= CONNECT_TICKET_MAX_LEN:
                        ticket_hash = hash_token(raw_ticket, cfg.token_secret)
                        ticket_ok = await asyncio.to_thread(
                            db.has_valid_connect_ticket,
                            ticket_hash=ticket_hash,
                            source_id=conn.device_id,
                            target_id=to_device,
                        )
                        if ticket_ok:
                            hub.record_ticket_session(trace_id, conn.device_id, to_device)
                            auth_mode = "ticket"

                if auth_mode is None and hub.has_active_ticket_session(
                    trace_id, conn.device_id, to_device
                ):
                    auth_mode = "ticket_session"

                if auth_mode is None:
                    await _send_reject(conn, trace_id=trace_id, reason="forbidden")
                    continue

                target_conn = hub.resolve_target(conn, trace_id, to_device)
                if target_conn is None:
                    await _send_reject(
                        conn,
                        trace_id=trace_id,
                        reason="peer_offline",
                        extra={"peer_id": to_device},
                    )
                    continue

                # If authorized solely via same-account binding, verify live target belongs to same user
                if auth_mode == "same_account" and target_conn.user_id != conn.user_id:
                    ticket_override = False
                    if isinstance(raw_ticket, str) and (
                        CONNECT_TICKET_MIN_LEN <= len(raw_ticket) <= CONNECT_TICKET_MAX_LEN
                    ):
                        ticket_hash = hash_token(raw_ticket, cfg.token_secret)
                        ticket_override = await asyncio.to_thread(
                            db.has_valid_connect_ticket,
                            ticket_hash=ticket_hash,
                            source_id=conn.device_id,
                            target_id=to_device,
                        )
                        if ticket_override:
                            hub.record_ticket_session(trace_id, conn.device_id, to_device)
                    if not ticket_override and not hub.has_active_ticket_session(
                        trace_id, conn.device_id, to_device
                    ):
                        await _send_reject(conn, trace_id=trace_id, reason="forbidden")
                        continue

                forwarded = _make_envelope(
                    msg_type=msg_type,
                    trace_id=trace_id,
                    from_device=conn.device_id,
                    to_device=to_device,
                    ts_ms=ts_ms,
                    payload=payload,
                )
                delivered = await hub.send_json(target_conn, forwarded)
                if not delivered:
                    await _send_reject(
                        conn,
                        trace_id=trace_id,
                        reason="peer_offline",
                        extra={"peer_id": to_device},
                    )
        finally:
            hub.unregister(conn)
            logger.debug(
                "Signal WS disconnected uid=%s device_id=%s active=%d",
                user_id,
                raw_device_id,
                hub.active_count,
            )
