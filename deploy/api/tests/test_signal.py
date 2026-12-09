"""Unit and integration tests for VibeRemote WSS P2P signaling (/api/vr/signal)."""

from __future__ import annotations

import base64
import json
import sys
import time
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

API_ROOT = Path(__file__).resolve().parents[1]
if str(API_ROOT) not in sys.path:
    sys.path.insert(0, str(API_ROOT))

from app.config import load_settings  # noqa: E402
from app.main import create_app  # noqa: E402
from app.security import hash_token, normalize_cn_phone  # noqa: E402
from app.signal import MAX_MESSAGE_BYTES, SignalHub  # noqa: E402
from app.sms import StubSmsProvider  # noqa: E402

TEST_TOKEN_SECRET = "0123456789abcdef0123456789abcdef0123456789abcdef"
TEST_AES_KEY_B64 = base64.b64encode(b"B" * 32).decode("ascii")

ADMIN_PHONE = "13800138000"
USER_A_PHONE = "13900139011"
USER_B_PHONE = "13900139022"


class MutableClock:
    def __init__(self, initial: float = 1_728_000_000.0) -> None:
        self.now = initial

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


def make_env(db_url: str = "sqlite:///:memory:", **overrides: str) -> dict[str, str]:
    env = {
        "VR_ENV": "prod",
        "VR_API_HOST": "127.0.0.1",
        "VR_API_PORT": "8000",
        "VR_DATABASE_URL": db_url,
        "VR_DB_POOL_SIZE": "3",
        "VR_DB_MAX_OVERFLOW": "2",
        "VR_REGISTRATION_MODE": "open",
        "VR_ADMIN_PHONES": ADMIN_PHONE,
        "VR_DEFAULT_MAX_DEVICES": "8",
        "VR_ADMIN_MAX_DEVICES": "32",
        "VR_TOKEN_SECRET": TEST_TOKEN_SECRET,
        "VR_DATA_ENCRYPTION_KEY": TEST_AES_KEY_B64,
        "VR_TOKEN_TTL_SECONDS": "3600",
        "VR_SMS_ENABLED": "false",
        "VR_DEV_SMS_ALLOWLIST_PHONES": "",
        "VR_SMS_COOLDOWN_SECONDS": "1",
        "VR_SMS_PHONE_HOURLY_LIMIT": "100",
        "VR_SMS_PHONE_DAILY_LIMIT": "100",
        "VR_SMS_IP_MINUTE_LIMIT": "100",
        "VR_SMS_IP_DAILY_LIMIT": "500",
        "VR_SMS_IP_CAPTCHA_THRESHOLD": "500",
        "VR_SMS_DEVICE_DAILY_LIMIT": "100",
        "VR_SMS_DAILY_GLOBAL_CAP": "1000",
        "VR_TRUSTED_PROXY_CIDRS": "172.32.0.0/16",
        "VR_HEARTBEAT_TTL_SECONDS": "90",
        "VR_MAX_DEVICES": "128",
        "VR_LOG_LEVEL": "WARNING",
    }
    env.update(overrides)
    return env


def build_app(
    *,
    signal_hub: SignalHub | None = None,
    clock: MutableClock | None = None,
    **env_overrides: str,
) -> tuple[Any, StubSmsProvider, MutableClock]:
    clk = clock or MutableClock()
    stub = StubSmsProvider(time_fn=clk)
    cfg = load_settings(make_env(**env_overrides))
    app = create_app(cfg, sms_provider=stub, signal_hub=signal_hub, time_fn=clk)
    return app, stub, clk


def login_device(
    client: TestClient,
    stub: StubSmsProvider,
    clk: MutableClock,
    phone: str,
    device_id: str,
    *,
    device_uuid: str | None = None,
) -> dict[str, Any]:
    clk.advance(2)
    effective_uuid = device_uuid if device_uuid is not None else f"uuid-{device_id or 'empty'}"
    r_send = client.post(
        "/api/vr/auth/sms/send",
        json={"phone": phone, "scene": "login", "device_uuid": effective_uuid},
    )
    assert r_send.status_code == 200, r_send.text
    code = stub.last_code_for(normalize_cn_phone(phone), "login")
    assert code is not None
    r_login = client.post(
        "/api/vr/auth/sms/login",
        json={
            "phone": phone,
            "code": code,
            "id": device_id,
            "uuid": effective_uuid,
            "deviceInfo": {"os": "macOS 15.3", "type": "desktop", "name": f"Mac-{device_id}"},
        },
    )
    assert r_login.status_code == 200, r_login.text
    return r_login.json()


def ws_headers(token: str, device_id: str) -> dict[str, str]:
    return {
        "Authorization": f"Bearer {token}",
        "X-VR-Device-Id": device_id,
    }


def make_msg(
    msg_type: str,
    *,
    trace_id: str = "trace-001",
    from_device: str | None = None,
    to_device: str = "",
    payload: dict[str, Any] | None = None,
    ts_ms: int = 1765280000000,
) -> dict[str, Any]:
    msg: dict[str, Any] = {
        "v": 1,
        "type": msg_type,
        "trace_id": trace_id,
        "to_device": to_device,
        "ts_ms": ts_ms,
        "payload": {} if payload is None else payload,
    }
    if from_device is not None:
        msg["from_device"] = from_device
    return msg


# ======================================================================
# 1. Authentication & Device Binding Enforcement
# ======================================================================
def test_signal_auth_and_device_binding_rejections() -> None:
    app, stub, clk = build_app()
    with TestClient(app) as client:
        login_a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        token_a1 = login_a1["access_token"]

        # Missing Authorization header
        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                "/api/vr/signal", headers={"X-VR-Device-Id": "111222333"}
            ):
                pass
        assert exc_info.value.code == 1008

        # Invalid Bearer token
        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                "/api/vr/signal", headers=ws_headers("invalid-token-value", "111222333")
            ):
                pass
        assert exc_info.value.code == 1008

        # Missing X-VR-Device-Id
        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                "/api/vr/signal", headers={"Authorization": f"Bearer {token_a1}"}
            ):
                pass
        assert exc_info.value.code == 1008

        # Invalid X-VR-Device-Id format
        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                "/api/vr/signal", headers=ws_headers(token_a1, "x")
            ):
                pass
        assert exc_info.value.code == 1008

        # Mismatched session device_id (spoofing another device)
        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                "/api/vr/signal", headers=ws_headers(token_a1, "999888777")
            ):
                pass
        assert exc_info.value.code == 1008

        # Session with empty device_id: rejected for unbound device, accepted for bound device
        login_empty = login_device(client, stub, clk, USER_A_PHONE, "", device_uuid="uuid-web")
        token_empty = login_empty["access_token"]

        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                "/api/vr/signal", headers=ws_headers(token_empty, "444555666")
            ):
                pass
        assert exc_info.value.code == 1008

        with client.websocket_connect(
            "/api/vr/signal", headers=ws_headers(token_empty, "111222333")
        ) as ws:
            ws.send_text(json.dumps(make_msg("ping", trace_id="t-empty-ok")))
            resp = json.loads(ws.receive_text())
            assert resp["type"] == "pong"
            assert resp["to_device"] == "111222333"


def test_signal_rejects_disallowed_device_id_whitelist() -> None:
    app, stub, clk = build_app(VR_ALLOWED_DEVICE_IDS="111222333")
    with TestClient(app) as client:
        login_ok = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        login_blocked = login_device(client, stub, clk, USER_A_PHONE, "222333444")

        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_blocked["access_token"], "222333444"),
            ):
                pass
        assert exc_info.value.code == 1008

        with client.websocket_connect(
            "/api/vr/signal",
            headers=ws_headers(login_ok["access_token"], "111222333"),
        ) as ws:
            ws.send_text(json.dumps(make_msg("ping", trace_id="t-wl")))
            assert json.loads(ws.receive_text())["type"] == "pong"


# ======================================================================
# 2. P0: Reject URL Query Tokens Even When Headers Are Valid
# ======================================================================
@pytest.mark.parametrize(
    "query_key",
    ["token", "TOKEN", "access_token", "Access_Token", "auth", "authorization", "jwt"],
)
def test_signal_rejects_url_query_token_even_with_valid_headers(query_key: str) -> None:
    app, stub, clk = build_app()
    with TestClient(app) as client:
        login_a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        token_a1 = login_a1["access_token"]

        with pytest.raises(WebSocketDisconnect) as exc_info:
            with client.websocket_connect(
                f"/api/vr/signal?{query_key}=leaked-secret",
                headers=ws_headers(token_a1, "111222333"),
            ):
                pass
        assert exc_info.value.code == 1008


# ======================================================================
# 3. Same-Account Bound Devices Bidirectional Forwarding + from_device
# ======================================================================
def test_signal_same_account_bidirectional_forwarding_and_from_device_enforcement() -> None:
    app, stub, clk = build_app()
    with TestClient(app) as client:
        login_a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        login_a2 = login_device(client, stub, clk, USER_A_PHONE, "222333444")

        with (
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_a1["access_token"], "111222333"),
            ) as ws1,
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_a2["access_token"], "222333444"),
            ) as ws2,
        ):
            # Forward all peer message types both directions
            for msg_type in (
                "nat_profile",
                "offer",
                "ice",
                "punch_plan",
                "punch_sync",
                "reject",
            ):
                ws1.send_text(
                    json.dumps(
                        make_msg(
                            msg_type,
                            trace_id=f"tr-{msg_type}",
                            from_device="111222333",
                            to_device="222333444",
                            payload={"kind": msg_type},
                        )
                    )
                )
                received = json.loads(ws2.receive_text())
                assert received["v"] == 1
                assert received["type"] == msg_type
                assert received["from_device"] == "111222333"
                assert received["to_device"] == "222333444"
                assert received["payload"] == {"kind": msg_type}

            # Reverse direction: omitted from_device is populated by server
            ws2.send_text(
                json.dumps(
                    make_msg(
                        "answer",
                        trace_id="tr-answer",
                        from_device=None,
                        to_device="111222333",
                        payload={"sdp": "webrtc://dummy"},
                    )
                )
            )
            ans = json.loads(ws1.receive_text())
            assert ans["type"] == "answer"
            assert ans["from_device"] == "222333444"
            assert ans["to_device"] == "111222333"

            # Spoofed from_device is rejected
            ws1.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-spoof",
                        from_device="999999999",
                        to_device="222333444",
                        payload={"sdp": "x"},
                    )
                )
            )
            rej = json.loads(ws1.receive_text())
            assert rej["type"] == "reject"
            assert rej["from_device"] == "server"
            assert rej["payload"]["reason"] == "invalid_from_device"

        # Now 222333444 is offline; 111222333 (same account) receives peer_offline
        with client.websocket_connect(
            "/api/vr/signal",
            headers=ws_headers(login_a1["access_token"], "111222333"),
        ) as ws1:
            ws1.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-off",
                        from_device="111222333",
                        to_device="222333444",
                        payload={"sdp": "x"},
                    )
                )
            )
            rej = json.loads(ws1.receive_text())
            assert rej["type"] == "reject"
            assert rej["payload"] == {"reason": "peer_offline", "peer_id": "222333444"}


# ======================================================================
# 4. Cross-Account Anti-Enumeration (forbidden whether online OR offline)
# ======================================================================
def test_signal_cross_account_forbidden_without_enumeration() -> None:
    app, stub, clk = build_app()
    with TestClient(app) as client:
        login_a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        login_b1 = login_device(client, stub, clk, USER_B_PHONE, "555666777")

        # Case 1: Target B is OFFLINE -> forbidden
        with client.websocket_connect(
            "/api/vr/signal",
            headers=ws_headers(login_a1["access_token"], "111222333"),
        ) as ws_a:
            ws_a.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-enum-offline",
                        from_device="111222333",
                        to_device="555666777",
                        payload={"sdp": "probe"},
                    )
                )
            )
            rej_offline = json.loads(ws_a.receive_text())
            assert rej_offline["type"] == "reject"
            assert rej_offline["payload"] == {"reason": "forbidden"}

            # Case 2: Target B is ONLINE -> identical forbidden response (no peer_offline/online leak!)
            with client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_b1["access_token"], "555666777"),
            ) as ws_b:
                ws_a.send_text(
                    json.dumps(
                        make_msg(
                            "offer",
                            trace_id="tr-enum-online",
                            from_device="111222333",
                            to_device="555666777",
                            payload={"sdp": "probe"},
                        )
                    )
                )
                rej_online = json.loads(ws_a.receive_text())
                assert rej_online["type"] == "reject"
                assert rej_online["payload"] == {"reason": "forbidden"}

                # Confirm target B received nothing (send ping to B to flush its queue)
                ws_b.send_text(json.dumps(make_msg("ping", trace_id="b-clean")))
                assert json.loads(ws_b.receive_text())["type"] == "pong"


# ======================================================================
# 5. Connect-Ticket Authorization (Non-Destructive + Return Traffic)
# ======================================================================
def test_signal_connect_ticket_non_destructive_and_return_traffic() -> None:
    app, stub, clk = build_app()
    with TestClient(app) as client:
        # User A logs in on 111222333 & 222333444, User B logs in on 555666777
        login_a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        login_a2 = login_device(client, stub, clk, USER_A_PHONE, "222333444")
        login_b1 = login_device(client, stub, clk, USER_B_PHONE, "555666777")

        # Issue a real same-account connect ticket via /api/vr/connect-ticket
        r_ticket = client.post(
            "/api/vr/connect-ticket",
            headers={"Authorization": f"Bearer {login_a1['access_token']}"},
            json={"source_id": "111222333", "target_id": "222333444"},
        )
        assert r_ticket.status_code == 200, r_ticket.text
        same_acct_ticket = r_ticket.json()["ticket"]

        # Also test a cross-account connect_ticket stored directly in DB to prove ticket path
        # works independently of same-account user_devices binding AND stays non-destructive.
        cross_ticket = "vr_cross_ticket_0123456789abcdef0123456789"
        cross_hash = hash_token(cross_ticket, TEST_TOKEN_SECRET)
        app.state.db.create_connect_ticket(
            ticket_hash=cross_hash,
            user_id=login_a1["user"]["uid"],
            source_id="111222333",
            target_id="555666777",
            ttl_seconds=45,
        )

        with (
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_a1["access_token"], "111222333"),
            ) as ws_a,
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_b1["access_token"], "555666777"),
            ) as ws_b,
        ):
            # Offer with valid cross-account ticket succeeds
            ws_a.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-ticket-1",
                        from_device="111222333",
                        to_device="555666777",
                        payload={"sdp": "offer-body", "connect_ticket": cross_ticket},
                    )
                )
            )
            got_offer = json.loads(ws_b.receive_text())
            assert got_offer["type"] == "offer"
            assert got_offer["from_device"] == "111222333"

            # Target B can reply answer & ice on the SAME trace_id without ticket
            ws_b.send_text(
                json.dumps(
                    make_msg(
                        "answer",
                        trace_id="tr-ticket-1",
                        from_device="555666777",
                        to_device="111222333",
                        payload={"sdp": "answer-body"},
                    )
                )
            )
            got_answer = json.loads(ws_a.receive_text())
            assert got_answer["type"] == "answer"
            assert got_answer["from_device"] == "555666777"

            # A can send follow-up trickle ice on same trace_id
            ws_a.send_text(
                json.dumps(
                    make_msg(
                        "ice",
                        trace_id="tr-ticket-1",
                        from_device="111222333",
                        to_device="555666777",
                        payload={"candidate": "cand-1"},
                    )
                )
            )
            got_ice = json.loads(ws_b.receive_text())
            assert got_ice["type"] == "ice"

            # Different trace_id without ticket is still forbidden!
            ws_b.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-ticket-other",
                        from_device="555666777",
                        to_device="111222333",
                        payload={"sdp": "unauth"},
                    )
                )
            )
            rej = json.loads(ws_b.receive_text())
            assert rej["type"] == "reject"
            assert rej["payload"] == {"reason": "forbidden"}

        # Verify non-destructive: cross_ticket still exists in DB
        assert app.state.db.has_valid_connect_ticket(
            ticket_hash=cross_hash,
            source_id="111222333",
            target_id="555666777",
        )

        # Verify same-account ticket passed over signaling is STILL consumable by /api/vr/verify-ticket
        with (
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_a1["access_token"], "111222333"),
            ) as ws_a1,
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(login_a2["access_token"], "222333444"),
            ) as ws_a2,
        ):
            ws_a1.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-same-ticket",
                        from_device="111222333",
                        to_device="222333444",
                        payload={"connect_ticket": same_acct_ticket},
                    )
                )
            )
            assert json.loads(ws_a2.receive_text())["type"] == "offer"

        r_verify = client.post(
            "/api/vr/verify-ticket",
            headers={"Authorization": f"Bearer {login_a2['access_token']}"},
            json={
                "ticket": same_acct_ticket,
                "source_id": "111222333",
                "target_id": "222333444",
            },
        )
        assert r_verify.status_code == 200, r_verify.text
        assert r_verify.json()["ok"] is True

        # Second verify must fail (single-use consumption preserved)
        r_verify_again = client.post(
            "/api/vr/verify-ticket",
            headers={"Authorization": f"Bearer {login_a2['access_token']}"},
            json={
                "ticket": same_acct_ticket,
                "source_id": "111222333",
                "target_id": "222333444",
            },
        )
        assert r_verify_again.status_code == 403

        # Advance past TTL -> expired cross_ticket is rejected with forbidden
        clk.advance(60)
        assert not app.state.db.has_valid_connect_ticket(
            ticket_hash=cross_hash,
            source_id="111222333",
            target_id="555666777",
        )
        with client.websocket_connect(
            "/api/vr/signal",
            headers=ws_headers(login_a1["access_token"], "111222333"),
        ) as ws_a:
            ws_a.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-expired",
                        from_device="111222333",
                        to_device="555666777",
                        payload={"connect_ticket": cross_ticket},
                    )
                )
            )
            rej_exp = json.loads(ws_a.receive_text())
            assert rej_exp["type"] == "reject"
            assert rej_exp["payload"] == {"reason": "forbidden"}


# ======================================================================
# 6. Oversized Frame (1009), Binary Frame (1003), Invalid Envelope
# ======================================================================
def test_signal_oversized_binary_and_invalid_envelope() -> None:
    app, stub, clk = build_app()
    with TestClient(app) as client:
        login_a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        headers = ws_headers(login_a1["access_token"], "111222333")

        # Invalid JSON and invalid envelope -> reject(invalid_envelope), connection stays open
        with client.websocket_connect("/api/vr/signal", headers=headers) as ws:
            ws.send_text("{not-json")
            r1 = json.loads(ws.receive_text())
            assert r1["type"] == "reject"
            assert r1["payload"]["reason"] == "invalid_envelope"

            ws.send_text(json.dumps({"v": 2, "type": "ping", "trace_id": "t1", "payload": {}}))
            r2 = json.loads(ws.receive_text())
            assert r2["type"] == "reject"
            assert r2["payload"]["reason"] == "invalid_envelope"

            # Oversized frame (> 16 KB) -> server closes with 1009
            big_payload = "x" * (MAX_MESSAGE_BYTES + 1)
            ws.send_text(big_payload)
            with pytest.raises(WebSocketDisconnect) as exc_info:
                ws.receive_text()
            assert exc_info.value.code == 1009

        # Binary frame -> server closes with 1003
        with client.websocket_connect("/api/vr/signal", headers=headers) as ws:
            ws.send_bytes(b"\x00\x01\x02\x03")
            with pytest.raises(WebSocketDisconnect) as exc_info:
                ws.receive_text()
            assert exc_info.value.code == 1003


# ======================================================================
# 7. Ping/Pong Keepalive, /ready Count, Reconnect Replacement Race Safety
# ======================================================================
def test_signal_keepalive_ready_count_and_reconnect_replacement() -> None:
    hub = SignalHub(
        ping_interval_seconds=0.08,
        idle_timeout_seconds=0.22,
    )
    app, stub, clk = build_app(signal_hub=hub)
    with TestClient(app) as client:
        login_a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        headers = ws_headers(login_a1["access_token"], "111222333")

        r0 = client.get("/ready")
        assert r0.status_code == 200
        assert r0.json() == {"status": "ready", "active_signal_connections": 0}

        # Client ping -> server pong, and /ready reflects active_signal_connections
        with client.websocket_connect("/api/vr/signal", headers=headers) as ws1:
            assert client.get("/ready").json()["active_signal_connections"] == 1

            ws1.send_text(json.dumps(make_msg("ping", trace_id="hb-1")))
            pong = json.loads(ws1.receive_text())
            assert pong["type"] == "pong"
            assert pong["trace_id"] == "hb-1"
            assert pong["from_device"] == "server"
            assert pong["to_device"] == "111222333"

            # Reconnect for exact same device_id supersedes ws1 (4409) without decrementing ws2
            with client.websocket_connect("/api/vr/signal", headers=headers) as ws2:
                with pytest.raises(WebSocketDisconnect) as old_disc:
                    ws1.receive_text()
                assert old_disc.value.code == 4409

                # Give superseded handler a moment to run its finally block
                time.sleep(0.03)
                assert client.get("/ready").json()["active_signal_connections"] == 1

                # ws2 still works cleanly
                ws2.send_text(json.dumps(make_msg("ping", trace_id="hb-2")))
                assert json.loads(ws2.receive_text())["type"] == "pong"

                # Wait for server-initiated ping and reply pong to stay alive
                srv_ping = json.loads(ws2.receive_text())
                assert srv_ping["type"] == "ping"
                assert srv_ping["from_device"] == "server"
                ws2.send_text(
                    json.dumps(make_msg("pong", trace_id=srv_ping["trace_id"]))
                )

                # Stay silent until idle timeout closes connection with 1001
                with pytest.raises(WebSocketDisconnect) as idle_disc:
                    while True:
                        msg = json.loads(ws2.receive_text())
                        assert msg["type"] == "ping"
                assert idle_disc.value.code == 1001

        # After disconnect, active_signal_connections cleanly returns to 0
        time.sleep(0.03)
        assert client.get("/ready").json()["active_signal_connections"] == 0


# ======================================================================
# 8. Global Connection Cap & Per-User Connection Cap
# ======================================================================
def test_signal_global_and_per_user_connection_caps() -> None:
    hub = SignalHub(
        max_total_connections=3,
        max_connections_per_user=2,
    )
    app, stub, clk = build_app(signal_hub=hub)
    with TestClient(app) as client:
        a1 = login_device(client, stub, clk, USER_A_PHONE, "100000001")
        a2 = login_device(client, stub, clk, USER_A_PHONE, "100000002")
        a3 = login_device(client, stub, clk, USER_A_PHONE, "100000003")
        b1 = login_device(client, stub, clk, USER_B_PHONE, "200000001")
        b2 = login_device(client, stub, clk, USER_B_PHONE, "200000002")

        with (
            client.websocket_connect(
                "/api/vr/signal", headers=ws_headers(a1["access_token"], "100000001")
            ) as ws_a1,
            client.websocket_connect(
                "/api/vr/signal", headers=ws_headers(a2["access_token"], "100000002")
            ) as ws_a2,
        ):
            assert client.get("/ready").json()["active_signal_connections"] == 2

            # 3rd device for User A hits per-user cap (2) -> rejected
            with pytest.raises(WebSocketDisconnect) as per_user_exc:
                with client.websocket_connect(
                    "/api/vr/signal", headers=ws_headers(a3["access_token"], "100000003")
                ):
                    pass
            assert per_user_exc.value.code == 1013

            # User B device 1 brings total to global cap (3) -> accepted
            with client.websocket_connect(
                "/api/vr/signal", headers=ws_headers(b1["access_token"], "200000001")
            ):
                assert client.get("/ready").json()["active_signal_connections"] == 3

                # User B device 2 hits global cap (3) -> rejected
                with pytest.raises(WebSocketDisconnect) as global_exc:
                    with client.websocket_connect(
                        "/api/vr/signal", headers=ws_headers(b2["access_token"], "200000002")
                    ):
                        pass
                assert global_exc.value.code == 1013

                # Reconnecting the exact same (user_id, device_id) IS allowed even at cap!
                with client.websocket_connect(
                    "/api/vr/signal", headers=ws_headers(a1["access_token"], "100000001")
                ) as ws_a1_new:
                    with pytest.raises(WebSocketDisconnect) as sup_exc:
                        ws_a1.receive_text()
                    assert sup_exc.value.code == 4409
                    assert client.get("/ready").json()["active_signal_connections"] == 3
                    ws_a1_new.send_text(json.dumps(make_msg("ping", trace_id="cap-ok")))
                    assert json.loads(ws_a1_new.receive_text())["type"] == "pong"

                # Keep ws_a2 active until exit
                ws_a2.send_text(json.dumps(make_msg("ping", trace_id="a2-ok")))
                assert json.loads(ws_a2.receive_text())["type"] == "pong"

        time.sleep(0.03)
        assert client.get("/ready").json()["active_signal_connections"] == 0


# ======================================================================
# 9. Continuous Session Revocation, Expiry & Account Disable Enforcement (P1-3)
# ======================================================================
def test_signal_revoked_on_logout_and_revoke_others() -> None:
    app, stub, clk = build_app()
    with TestClient(app) as client:
        a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        a2 = login_device(client, stub, clk, USER_A_PHONE, "222333444")

        with (
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(a1["access_token"], "111222333"),
            ) as ws_a1,
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(a2["access_token"], "222333444"),
            ) as ws_a2,
        ):
            assert client.get("/ready").json()["active_signal_connections"] == 2

            # Proactive kick on POST /api/logout
            r_logout = client.post(
                "/api/logout",
                headers={"Authorization": f"Bearer {a1['access_token']}"},
            )
            assert r_logout.status_code == 200
            with pytest.raises(WebSocketDisconnect) as disc_a1:
                ws_a1.receive_text()
            assert disc_a1.value.code == 1008

            # Device a2 remains alive until its own session is revoked
            ws_a2.send_text(json.dumps(make_msg("ping", trace_id="a2-alive")))
            assert json.loads(ws_a2.receive_text())["type"] == "pong"


def test_signal_rejects_expired_and_disabled_session_mid_connection() -> None:
    hub = SignalHub(ping_interval_seconds=0.06, idle_timeout_seconds=1.0)
    app, stub, clk = build_app(signal_hub=hub)
    with TestClient(app) as client:
        a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        a2 = login_device(client, stub, clk, USER_A_PHONE, "222333444")

        # Case 1: Token expires mid-connection -> peer message immediately closes with 1008
        with (
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(a1["access_token"], "111222333"),
            ) as ws_a1,
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(a2["access_token"], "222333444"),
            ) as ws_a2,
        ):
            # Advance clock past token TTL (3600s)
            clk.advance(4000)
            ws_a1.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-expired",
                        from_device="111222333",
                        to_device="222333444",
                        payload={"sdp": "should-not-forward"},
                    )
                )
            )
            with pytest.raises(WebSocketDisconnect) as exp_disc:
                ws_a1.receive_text()
            assert exp_disc.value.code == 1008

            # ws_a2's ping cycle also catches expiry and closes with 1008 without receiving the offer
            with pytest.raises(WebSocketDisconnect) as ping_disc:
                ws_a2.receive_text()
            assert ping_disc.value.code == 1008

        # Case 2: Account disabled directly in DB -> peer message closes with 1008
        b1 = login_device(client, stub, clk, USER_B_PHONE, "555666777")
        b2 = login_device(client, stub, clk, USER_B_PHONE, "555666888")
        with (
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(b1["access_token"], "555666777"),
            ) as ws_b1,
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(b2["access_token"], "555666888"),
            ) as ws_b2,
        ):
            from sqlalchemy import update as sa_update
            from app.models import User as UserModel

            with app.state.db._session_factory() as sess:
                sess.execute(
                    sa_update(UserModel)
                    .where(UserModel.id == b1["user"]["uid"])
                    .values(status="disabled")
                )
                sess.commit()

            ws_b1.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="tr-disabled",
                        from_device="555666777",
                        to_device="555666888",
                        payload={"sdp": "blocked"},
                    )
                )
            )
            with pytest.raises(WebSocketDisconnect) as dis_disc:
                ws_b1.receive_text()
            assert dis_disc.value.code == 1008


# ======================================================================
# 10. Role Isolation (`host` vs concurrent `client`) & Trace Routing (P2-2)
# ======================================================================
def test_signal_host_and_multiple_clients_coexist_without_4409_kick(tmp_path: Path) -> None:
    app, stub, clk = build_app(db_url=f"sqlite:///{tmp_path / 'signal_roles.db'}")
    with TestClient(app) as client:
        a1 = login_device(client, stub, clk, USER_A_PHONE, "111222333")
        a2 = login_device(client, stub, clk, USER_A_PHONE, "222333444")

        # Invalid role header is rejected before accept
        bad_role_headers = {**ws_headers(a1["access_token"], "111222333"), "X-VR-Signal-Role": "admin"}
        with pytest.raises(WebSocketDisconnect) as bad_exc:
            with client.websocket_connect("/api/vr/signal", headers=bad_role_headers):
                pass
        assert bad_exc.value.code == 1008

        host_a_headers = {**ws_headers(a1["access_token"], "111222333"), "X-VR-Signal-Role": "host"}
        cli_a_headers = {**ws_headers(a1["access_token"], "111222333"), "X-VR-Signal-Role": "client"}
        host_b_headers = {**ws_headers(a2["access_token"], "222333444"), "X-VR-Signal-Role": "host"}

        with (
            client.websocket_connect("/api/vr/signal", headers=host_a_headers) as ws_host_a,
            client.websocket_connect("/api/vr/signal", headers=host_b_headers) as ws_host_b,
            client.websocket_connect("/api/vr/signal", headers=cli_a_headers) as ws_cli_1,
            client.websocket_connect("/api/vr/signal", headers=cli_a_headers) as ws_cli_2,
        ):
            # Host A + Host B + 2 concurrent Client A sessions coexist cleanly (no 4409!)
            assert client.get("/ready").json()["active_signal_connections"] == 4

            # Host A is still alive (not superseded by Client A!)
            ws_host_a.send_text(json.dumps(make_msg("ping", trace_id="host-a-alive")))
            assert json.loads(ws_host_a.receive_text())["type"] == "pong"

            # Client 1 and Client 2 concurrently send offers with distinct trace_ids to Host B
            ws_cli_1.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="trace-win-1",
                        from_device="111222333",
                        to_device="222333444",
                        payload={"sdp": "offer-1"},
                    )
                )
            )
            ws_cli_2.send_text(
                json.dumps(
                    make_msg(
                        "offer",
                        trace_id="trace-win-2",
                        from_device="111222333",
                        to_device="222333444",
                        payload={"sdp": "offer-2"},
                    )
                )
            )

            got1 = json.loads(ws_host_b.receive_text())
            got2 = json.loads(ws_host_b.receive_text())
            assert {got1["trace_id"], got2["trace_id"]} == {"trace-win-1", "trace-win-2"}

            # Host B replies answer for each trace_id -> routed back to the exact originating client!
            ws_host_b.send_text(
                json.dumps(
                    make_msg(
                        "answer",
                        trace_id="trace-win-2",
                        from_device="222333444",
                        to_device="111222333",
                        payload={"sdp": "answer-2"},
                    )
                )
            )
            ws_host_b.send_text(
                json.dumps(
                    make_msg(
                        "answer",
                        trace_id="trace-win-1",
                        from_device="222333444",
                        to_device="111222333",
                        payload={"sdp": "answer-1"},
                    )
                )
            )

            ans2 = json.loads(ws_cli_2.receive_text())
            ans1 = json.loads(ws_cli_1.receive_text())
            assert ans2["trace_id"] == "trace-win-2"
            assert ans2["payload"] == {"sdp": "answer-2"}
            assert ans1["trace_id"] == "trace-win-1"
            assert ans1["payload"] == {"sdp": "answer-1"}

            # Host A did not receive client answers (no cross-talk!)
            ws_host_a.send_text(json.dumps(make_msg("ping", trace_id="host-a-clean")))
            assert json.loads(ws_host_a.receive_text())["type"] == "pong"
