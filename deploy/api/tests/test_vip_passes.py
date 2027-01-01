"""Comprehensive unit and integration tests for VIP passwordless access passes."""

from __future__ import annotations

import base64
import concurrent.futures
import logging
import sqlite3
import sys
import threading
import uuid
from pathlib import Path
from typing import Any

import pytest
from alembic import command as alembic_command
from alembic.config import Config as AlembicConfig
from fastapi.testclient import TestClient
from sqlalchemy import select, update
from starlette.websockets import WebSocketDisconnect

API_ROOT = Path(__file__).resolve().parents[1]
if str(API_ROOT) not in sys.path:
    sys.path.insert(0, str(API_ROOT))

from app.config import load_settings  # noqa: E402
from app.db import (  # noqa: E402
    AccessPassExhaustedError,
    Database,
)
from app.main import create_app  # noqa: E402
from app.manage_passes import main as manage_passes_main  # noqa: E402
from app.models import AccessPass, User  # noqa: E402
from app.security import (  # noqa: E402
    ACCESS_PASS_LENGTH,
    ACCESS_PASS_RE,
    AccessPassRateLimiter,
    format_access_pass_code,
    generate_access_pass_code,
    hash_access_pass,
    hash_token,
    mask_access_pass_code,
    normalize_access_pass_code,
    normalize_cn_phone,
)
from app.sms import StubSmsProvider  # noqa: E402

TEST_TOKEN_SECRET = "0123456789abcdef0123456789abcdef0123456789abcdef"
TEST_AES_KEY_B64 = base64.b64encode(b"V" * 32).decode("ascii")

ADMIN_PHONE = "13800138000"
USER_A_PHONE = "13900139001"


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
        "VR_REGISTRATION_MODE": "invite",
        "VR_ADMIN_PHONES": ADMIN_PHONE,
        "VR_DEFAULT_MAX_DEVICES": "5",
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
        "VR_LOG_LEVEL": "INFO",
    }
    env.update(overrides)
    return env


def build_test_app(
    *,
    db_url: str = "sqlite:///:memory:",
    clock: MutableClock | None = None,
    auto_create_tables: bool | None = None,
    **env_overrides: str,
) -> tuple[Any, StubSmsProvider, MutableClock]:
    clk = clock or MutableClock()
    stub = StubSmsProvider(time_fn=clk)
    cfg = load_settings(make_env(db_url, **env_overrides))
    app = create_app(
        cfg,
        sms_provider=stub,
        time_fn=clk,
        auto_create_tables=auto_create_tables,
    )
    return app, stub, clk


def auth_headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def ws_headers(token: str, device_id: str) -> dict[str, str]:
    return {
        "Authorization": f"Bearer {token}",
        "X-VR-Device-Id": device_id,
    }


def sms_login(
    client: TestClient,
    stub: StubSmsProvider,
    clk: MutableClock,
    phone: str,
    *,
    device_id: str = "900000001",
    device_uuid: str | None = None,
    device_name: str = "Admin-Mac",
    invite_code: str = "",
) -> dict[str, Any]:
    clk.advance(2)
    eff_uuid = device_uuid or f"u-{device_id}"
    send_body: dict[str, Any] = {
        "phone": phone,
        "scene": "login",
        "device_uuid": eff_uuid,
    }
    if invite_code:
        send_body["invite_code"] = invite_code
    r_send = client.post("/api/vr/auth/sms/send", json=send_body)
    assert r_send.status_code == 200, r_send.text
    otp = stub.last_code_for(normalize_cn_phone(phone), "login")
    assert otp is not None
    login_body: dict[str, Any] = {
        "phone": phone,
        "code": otp,
        "id": device_id,
        "uuid": eff_uuid,
        "deviceInfo": {"name": device_name, "os": "macOS 15.3", "version": "1.5.36"},
    }
    if invite_code:
        login_body["invite_code"] = invite_code
    r_login = client.post("/api/vr/auth/sms/login", json=login_body)
    assert r_login.status_code == 200, r_login.text
    return r_login.json()


def pass_login(
    client: TestClient,
    code: str,
    *,
    device_id: str = "500000001",
    device_uuid: str | None = None,
    device_name: str = "Boss-MacBook-Pro",
    headers: dict[str, str] | None = None,
) -> Any:
    eff_uuid = device_uuid if device_uuid is not None else f"u-{device_id}"
    return client.post(
        "/api/vr/auth/pass-login",
        json={
            "code": code,
            "id": device_id,
            "uuid": eff_uuid,
            "deviceInfo": {"name": device_name, "os": "macOS 15.3", "version": "1.5.36"},
        },
        headers=headers,
    )


# ======================================================================
# 1. Security Primitives & Admin Create (Zero Plaintext in DB)
# ======================================================================
def test_access_pass_crypto_primitives() -> None:
    raw = generate_access_pass_code()
    assert len(raw) == ACCESS_PASS_LENGTH
    assert ACCESS_PASS_RE.fullmatch(raw)

    formatted = format_access_pass_code(raw)
    assert len(formatted) == 19
    assert formatted.count("-") == 3
    assert normalize_access_pass_code(f"  {formatted.lower()}  ") == raw

    hint = mask_access_pass_code(raw)
    assert hint == f"{raw[:4]}-••••-{raw[-4:]}"
    assert raw[4:12] not in hint

    h1 = hash_access_pass(raw, TEST_TOKEN_SECRET)
    h2 = hash_access_pass(formatted.lower(), TEST_TOKEN_SECRET)
    assert h1 == h2 and len(h1) == 64


def test_admin_create_pass_stores_only_hash_and_hint_and_validates_inputs() -> None:
    app, stub, clk = build_test_app()
    with TestClient(app) as client:
        admin = sms_login(client, stub, clk, ADMIN_PHONE, device_id="900000001")
        admin_tok = admin["access_token"]

        # Input validation checks
        assert (
            client.post(
                "/api/vr/admin/passes",
                json={"display_name": "   "},
                headers=auth_headers(admin_tok),
            ).status_code
            == 400
        )
        assert (
            client.post(
                "/api/vr/admin/passes",
                json={"display_name": "Boss\nAdmin"},
                headers=auth_headers(admin_tok),
            ).status_code
            == 400
        )
        assert (
            client.post(
                "/api/vr/admin/passes",
                json={"display_name": "Boss", "max_uses": 51},
                headers=auth_headers(admin_tok),
            ).status_code
            == 400
        )
        assert (
            client.post(
                "/api/vr/admin/passes",
                json={"display_name": "Boss", "max_devices": 33},
                headers=auth_headers(admin_tok),
            ).status_code
            == 400
        )
        assert (
            client.post(
                "/api/vr/admin/passes",
                json={"display_name": "Boss", "expires_in_days": 366},
                headers=auth_headers(admin_tok),
            ).status_code
            == 400
        )
        assert (
            client.post(
                "/api/vr/admin/passes",
                json={"display_name": "Boss", "note": "bad\x00note"},
                headers=auth_headers(admin_tok),
            ).status_code
            == 400
        )

        # Valid creation with default max_devices = min(32, max(10, max_uses))
        r_create = client.post(
            "/api/vr/admin/passes",
            json={
                "display_name": "老板",
                "max_uses": 5,
                "expires_in_days": 14,
                "note": "家里 MBP + 公司 Mac mini",
            },
            headers=auth_headers(admin_tok),
        )
        assert r_create.status_code == 200, r_create.text
        data = r_create.json()
        raw_code = data["code"]
        formatted = data["formatted_code"]
        pass_item = data["pass"]

        assert len(raw_code) == 16
        assert formatted == format_access_pass_code(raw_code)
        assert data["activate_url"] == f"viberemote://activate?code={formatted}"
        assert pass_item["display_name"] == "老板"
        assert pass_item["code_hint"] == mask_access_pass_code(raw_code)
        assert pass_item["max_uses"] == 5
        assert pass_item["used_count"] == 0
        assert pass_item["remaining_uses"] == 5
        assert pass_item["max_devices"] == 10
        assert pass_item["bound_devices_count"] == 0
        assert pass_item["active_sessions_count"] == 0
        assert pass_item["user_status"] == "active"
        assert pass_item["revoked"] is False
        assert pass_item["expired"] is False
        assert pass_item["is_active"] is True

        # Inspect database directly: ZERO plaintext code anywhere, strict user flags
        db: Database = app.state.db
        with db._session_factory() as sess:
            ap = sess.get(AccessPass, pass_item["id"])
            assert ap is not None
            assert ap.pass_hash == hash_access_pass(raw_code, TEST_TOKEN_SECRET)
            assert raw_code not in ap.pass_hash
            assert raw_code not in ap.code_hint
            assert formatted not in ap.code_hint
            assert raw_code not in ap.note

            vip_user = sess.get(User, pass_item["user_id"])
            assert vip_user is not None
            assert vip_user.role == "user"
            assert vip_user.status == "active"
            assert vip_user.phone_e164_enc is None
            assert vip_user.phone_hmac is None
            assert vip_user.phone_masked == ""
            assert vip_user.onboarding_done is True
            assert vip_user.allow_passwordless is True
            assert vip_user.username.startswith("vip_")

        # Admin list endpoint reflects the created pass
        r_list = client.get("/api/vr/admin/passes", headers=auth_headers(admin_tok))
        assert r_list.status_code == 200
        listed = r_list.json()
        assert len(listed["passes"]) == 1
        assert listed["passes"][0]["id"] == pass_item["id"]
        assert raw_code not in r_list.text
        assert formatted not in r_list.text


# ======================================================================
# 2. Multi-Device Redemption, Devices View, Connect-Ticket & Quota
# ======================================================================
def test_redeem_two_devices_independent_tokens_and_same_account_ticket() -> None:
    app, stub, clk = build_test_app()
    with TestClient(app) as client:
        admin = sms_login(client, stub, clk, ADMIN_PHONE, device_id="900000001")
        admin_tok = admin["access_token"]

        r_create = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "Alex", "max_uses": 5, "max_devices": 2},
            headers=auth_headers(admin_tok),
        )
        assert r_create.status_code == 200
        formatted = r_create.json()["formatted_code"]
        expected_uid = r_create.json()["pass"]["user_id"]

        # Redeem on Device 1 (lowercase with extra whitespace to test normalization)
        r_d1 = pass_login(
            client,
            f"  {formatted.lower()} ",
            device_id="500000001",
            device_name="Alex-MBP",
        )
        assert r_d1.status_code == 200, r_d1.text
        d1 = r_d1.json()
        assert d1["type"] == "access_token"
        assert d1["token_type"] == "Bearer"
        assert d1["expires_in"] == 3600
        assert d1["is_new_user"] is False
        assert d1["device_bound"] is True
        assert d1["device_quota_exceeded"] is False
        assert d1["user"]["uid"] == expected_uid
        assert d1["user"]["role"] == "user"
        assert d1["user"]["is_admin"] is False
        assert d1["user"]["masked_phone"] == ""
        assert d1["user"]["onboarding_done"] is True
        assert d1["user"]["bound_devices_count"] == 1

        # Redeem on Device 2
        r_d2 = pass_login(
            client,
            formatted,
            device_id="500000002",
            device_name="Alex-Mini",
        )
        assert r_d2.status_code == 200, r_d2.text
        d2 = r_d2.json()
        assert d2["user"]["uid"] == expected_uid
        assert d2["access_token"] != d1["access_token"]
        assert d2["device_bound"] is True
        assert d2["device_quota_exceeded"] is False
        assert d2["user"]["bound_devices_count"] == 2

        # Both devices visible in /api/vr/devices
        r_devs = client.get("/api/vr/devices", headers=auth_headers(d1["access_token"]))
        assert r_devs.status_code == 200
        dev_ids = {item["id"] for item in r_devs.json()["devices"]}
        assert dev_ids == {"500000001", "500000002"}

        # Same-account passwordless connect-ticket + verify-ticket works between dev1 and dev2
        r_ticket = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "500000001", "target_id": "500000002"},
            headers=auth_headers(d1["access_token"]),
        )
        assert r_ticket.status_code == 200, r_ticket.text
        ticket = r_ticket.json()["ticket"]

        r_verify = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket, "source_id": "500000001", "target_id": "500000002"},
            headers=auth_headers(d2["access_token"]),
        )
        assert r_verify.status_code == 200, r_verify.text
        assert r_verify.json()["ok"] is True
        assert r_verify.json()["uid"] == expected_uid

        # Device 3 exceeds max_devices=2 -> login STILL succeeds, device_bound=False, quota_exceeded=True
        r_d3 = pass_login(
            client,
            formatted,
            device_id="500000003",
            device_name="Alex-Air",
        )
        assert r_d3.status_code == 200, r_d3.text
        d3 = r_d3.json()
        assert d3["device_bound"] is False
        assert d3["device_quota_exceeded"] is True
        assert d3["user"]["bound_devices_count"] == 2

        # Admin list shows updated counts
        r_list = client.get("/api/vr/admin/passes", headers=auth_headers(admin_tok))
        item = r_list.json()["passes"][0]
        assert item["used_count"] == 3
        assert item["remaining_uses"] == 2
        assert item["bound_devices_count"] == 2
        assert item["active_sessions_count"] == 3


# ======================================================================
# 3. Strict Multi-Tenant Physical Isolation & Admin RBAC
# ======================================================================
def test_multi_tenant_isolation_and_non_admin_forbidden() -> None:
    app, stub, clk = build_test_app()
    with TestClient(app) as client:
        admin = sms_login(client, stub, clk, ADMIN_PHONE, device_id="900000001")
        admin_tok = admin["access_token"]

        # Create regular User A via invite code
        r_inv = client.post(
            "/api/vr/admin/invites",
            json={"max_uses": 1},
            headers=auth_headers(admin_tok),
        )
        inv_code = r_inv.json()["code"]
        user_a = sms_login(
            client,
            stub,
            clk,
            USER_A_PHONE,
            device_id="800000001",
            invite_code=inv_code,
        )
        user_a_tok = user_a["access_token"]

        # Admin creates VIP pass and VIP logs in on 500000010
        r_create = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "VIP-Guest", "max_uses": 3},
            headers=auth_headers(admin_tok),
        )
        pass_id = r_create.json()["pass"]["id"]
        vip = pass_login(client, r_create.json()["code"], device_id="500000010").json()
        vip_tok = vip["access_token"]

        # VIP cannot see Admin's or User A's devices
        vip_devs = {
            d["id"]
            for d in client.get("/api/vr/devices", headers=auth_headers(vip_tok)).json()["devices"]
        }
        assert vip_devs == {"500000010"}
        assert "900000001" not in vip_devs
        assert "800000001" not in vip_devs

        # Admin cannot see VIP's devices in /api/vr/devices
        admin_devs = {
            d["id"]
            for d in client.get("/api/vr/devices", headers=auth_headers(admin_tok)).json()["devices"]
        }
        assert admin_devs == {"900000001"}
        assert "500000010" not in admin_devs

        # VIP cannot issue connect-ticket to Admin's or User A's device
        for foreign_target in ("900000001", "800000001"):
            r_bad_ticket = client.post(
                "/api/vr/connect-ticket",
                json={"source_id": "500000010", "target_id": foreign_target},
                headers=auth_headers(vip_tok),
            )
            assert r_bad_ticket.status_code == 404

        # Neither VIP nor regular User A can access any /api/vr/admin/passes* endpoint
        for non_admin_tok in (vip_tok, user_a_tok):
            assert (
                client.get("/api/vr/admin/passes", headers=auth_headers(non_admin_tok)).status_code
                == 403
            )
            assert (
                client.post(
                    "/api/vr/admin/passes",
                    json={"display_name": "Sneaky"},
                    headers=auth_headers(non_admin_tok),
                ).status_code
                == 403
            )
            assert (
                client.post(
                    f"/api/vr/admin/passes/{pass_id}/reissue",
                    json={},
                    headers=auth_headers(non_admin_tok),
                ).status_code
                == 403
            )
            assert (
                client.delete(
                    f"/api/vr/admin/passes/{pass_id}",
                    headers=auth_headers(non_admin_tok),
                ).status_code
                == 403
            )

        # Unauthenticated calls return 401
        assert client.get("/api/vr/admin/passes").status_code == 401


# ======================================================================
# 4. Concurrent Atomic Anti-Oversubscription (File SQLite WAL + 8 Threads)
# ======================================================================
def test_concurrent_redemption_atomic_anti_oversubscription(tmp_path: Path) -> None:
    db_file = tmp_path / "concurrent_vip.db"
    db_url = f"sqlite:///{db_file}"
    db = Database(db_url, auto_create_tables=True)
    try:
        raw_code = generate_access_pass_code()
        p_hash = hash_access_pass(raw_code, TEST_TOKEN_SECRET)
        created = db.create_vip_user_and_pass(
            display_name="RaceTest",
            pass_hash=p_hash,
            code_hint=mask_access_pass_code(raw_code),
            max_uses=2,
            max_devices=10,
            expires_at=db.now() + 86400,
            note="concurrency",
            created_by="admin-test",
        )

        n_threads = 8
        barrier = threading.Barrier(n_threads)

        def _worker(idx: int) -> str:
            barrier.wait()
            try:
                db.redeem_access_pass(
                    pass_hash=p_hash,
                    token_hash=hash_token(f"tok-{idx}-{uuid.uuid4()}", TEST_TOKEN_SECRET),
                    token_ttl_seconds=3600,
                    device_id=f"60000000{idx}",
                    device_uuid=f"uuid-race-{idx}",
                    device_name=f"Mac-{idx}",
                    os_name="macOS",
                    app_version="1.5.36",
                    client_ip="127.0.0.1",
                )
                return "OK"
            except AccessPassExhaustedError:
                return "PASS_EXHAUSTED"

        with concurrent.futures.ThreadPoolExecutor(max_workers=n_threads) as pool:
            futures = [pool.submit(_worker, i) for i in range(n_threads)]
            outcomes = [f.result() for f in futures]

        assert outcomes.count("OK") == 2
        assert outcomes.count("PASS_EXHAUSTED") == 6

        with db._session_factory() as sess:
            ap = sess.get(AccessPass, created["id"])
            assert ap is not None
            assert ap.used_count == 2
    finally:
        db.close()


# ======================================================================
# 5. Expiration, Exhaustion, Revocation, Disabled Account & Bad Format
# ======================================================================
def test_pass_login_error_states() -> None:
    app, stub, clk = build_test_app()
    with TestClient(app) as client:
        admin = sms_login(client, stub, clk, ADMIN_PHONE, device_id="900000001")
        admin_tok = admin["access_token"]

        # 5a. Invalid format & unknown valid-format code -> 400 INVALID_PASS
        r_short = pass_login(client, "SHORT", device_id="510000001")
        assert r_short.status_code == 400
        assert r_short.json()["error_code"] == "INVALID_PASS"

        r_unknown = pass_login(client, generate_access_pass_code(), device_id="510000001")
        assert r_unknown.status_code == 400
        assert r_unknown.json()["error_code"] == "INVALID_PASS"

        # 5b. Exhausted -> 400 PASS_EXHAUSTED
        r_exh = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "OneShot", "max_uses": 1, "expires_in_days": 7},
            headers=auth_headers(admin_tok),
        )
        exh_code = r_exh.json()["code"]
        assert pass_login(client, exh_code, device_id="510000002").status_code == 200
        r_exh_2 = pass_login(client, exh_code, device_id="510000003")
        assert r_exh_2.status_code == 400
        assert r_exh_2.json()["error_code"] == "PASS_EXHAUSTED"

        # 5c. Revoked -> 400 INVALID_PASS
        r_rev = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "RevokeMe", "max_uses": 5, "expires_in_days": 7},
            headers=auth_headers(admin_tok),
        )
        rev_id = r_rev.json()["pass"]["id"]
        rev_code = r_rev.json()["code"]
        assert (
            client.delete(
                f"/api/vr/admin/passes/{rev_id}",
                headers=auth_headers(admin_tok),
            ).status_code
            == 200
        )
        r_rev_login = pass_login(client, rev_code, device_id="510000004")
        assert r_rev_login.status_code == 400
        assert r_rev_login.json()["error_code"] == "INVALID_PASS"

        # 5d. Disabled account (even with unrevoked pass) -> uniform 400 INVALID_PASS
        r_dis = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "DisableMe", "max_uses": 5, "expires_in_days": 7},
            headers=auth_headers(admin_tok),
        )
        dis_uid = r_dis.json()["pass"]["user_id"]
        dis_code = r_dis.json()["code"]
        with app.state.db._session_factory() as sess:
            sess.execute(update(User).where(User.id == dis_uid).values(status="disabled"))
            sess.commit()
        r_dis_login = pass_login(client, dis_code, device_id="510000005")
        assert r_dis_login.status_code == 400
        assert r_dis_login.json()["error_code"] == "INVALID_PASS"

        # 5e. Expired -> 400 PASS_EXPIRED
        r_exp = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "ExpireMe", "max_uses": 5, "expires_in_days": 1},
            headers=auth_headers(admin_tok),
        )
        exp_code = r_exp.json()["code"]
        clk.advance(86400 + 10)
        r_exp_login = pass_login(client, exp_code, device_id="510000006")
        assert r_exp_login.status_code == 400
        assert r_exp_login.json()["error_code"] == "PASS_EXPIRED"


# ======================================================================
# 6. Reissue Pass for Same User (Disabled & Admin Guards)
# ======================================================================
def test_reissue_pass_lifecycle_and_guards() -> None:
    app, stub, clk = build_test_app()
    with TestClient(app) as client:
        admin = sms_login(client, stub, clk, ADMIN_PHONE, device_id="900000001")
        admin_tok = admin["access_token"]
        admin_uid = admin["user"]["uid"]

        r_create = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "Boss", "max_uses": 3, "note": "initial note"},
            headers=auth_headers(admin_tok),
        )
        pass_1_id = r_create.json()["pass"]["id"]
        pass_1_code = r_create.json()["code"]
        vip_uid = r_create.json()["pass"]["user_id"]

        # Redeem pass 1 on Device 1
        d1 = pass_login(client, pass_1_code, device_id="520000001").json()
        d1_tok = d1["access_token"]
        assert d1["user"]["uid"] == vip_uid

        # Reissue pass (omitting note -> inherits "initial note", revoke_previous=True)
        r_re = client.post(
            f"/api/vr/admin/passes/{pass_1_id}/reissue",
            json={"max_uses": 4, "expires_in_days": 30},
            headers=auth_headers(admin_tok),
        )
        assert r_re.status_code == 200, r_re.text
        pass_2_id = r_re.json()["pass"]["id"]
        pass_2_code = r_re.json()["code"]
        assert pass_2_id != pass_1_id
        assert r_re.json()["pass"]["user_id"] == vip_uid
        assert r_re.json()["pass"]["note"] == "initial note"
        assert r_re.json()["pass"]["bound_devices_count"] == 1
        assert r_re.json()["pass"]["active_sessions_count"] == 1

        # Old pass 1 is now atomically revoked
        r_old = pass_login(client, pass_1_code, device_id="520000002")
        assert r_old.status_code == 400
        assert r_old.json()["error_code"] == "INVALID_PASS"

        # Existing Device 1 session stays valid!
        assert client.get("/api/vr/me", headers=auth_headers(d1_tok)).status_code == 200

        # New pass 2 redeems into the SAME user_id on Device 2
        d2 = pass_login(client, pass_2_code, device_id="520000002").json()
        assert d2["user"]["uid"] == vip_uid
        assert d2["user"]["bound_devices_count"] == 2

        # Disable user via revoke_sessions=true -> reissue returns 409 ACCOUNT_DISABLED
        r_kill = client.delete(
            f"/api/vr/admin/passes/{pass_2_id}?revoke_sessions=true",
            headers=auth_headers(admin_tok),
        )
        assert r_kill.status_code == 200
        r_re_dis = client.post(
            f"/api/vr/admin/passes/{pass_2_id}/reissue",
            json={},
            headers=auth_headers(admin_tok),
        )
        assert r_re_dis.status_code == 409
        assert r_re_dis.json()["error_code"] == "ACCOUNT_DISABLED"

        # With reactivate_user=True -> succeeds and re-enables user
        r_re_ok = client.post(
            f"/api/vr/admin/passes/{pass_2_id}/reissue",
            json={"reactivate_user": True, "note": "reactivated"},
            headers=auth_headers(admin_tok),
        )
        assert r_re_ok.status_code == 200, r_re_ok.text
        assert r_re_ok.json()["pass"]["user_status"] == "active"
        assert r_re_ok.json()["pass"]["note"] == "reactivated"
        d3 = pass_login(client, r_re_ok.json()["code"], device_id="520000003")
        assert d3.status_code == 200
        assert d3.json()["user"]["uid"] == vip_uid

        # Missing pass_id -> 404 PASS_NOT_FOUND
        r_404 = client.post(
            "/api/vr/admin/passes/nonexistent-id/reissue",
            json={},
            headers=auth_headers(admin_tok),
        )
        assert r_404.status_code == 404
        assert r_404.json()["error_code"] == "PASS_NOT_FOUND"

        # Defense-in-depth: if an AccessPass row ever pointed at an admin user, reissue & revoke_sessions return 403
        admin_pass_id = str(uuid.uuid4())
        with app.state.db._session_factory() as sess:
            sess.add(
                AccessPass(
                    id=admin_pass_id,
                    pass_hash=hash_access_pass(generate_access_pass_code(), TEST_TOKEN_SECRET),
                    code_hint="AAAA-••••-BBBB",
                    user_id=admin_uid,
                    max_uses=1,
                    used_count=0,
                    note="tampered",
                    created_by="test",
                    created_at=app.state.db.now(),
                    expires_at=app.state.db.now() + 86400,
                    revoked_at=None,
                )
            )
            sess.commit()

        r_admin_re = client.post(
            f"/api/vr/admin/passes/{admin_pass_id}/reissue",
            json={},
            headers=auth_headers(admin_tok),
        )
        assert r_admin_re.status_code == 403
        assert r_admin_re.json()["error_code"] == "FORBIDDEN"

        r_admin_rev = client.delete(
            f"/api/vr/admin/passes/{admin_pass_id}?revoke_sessions=true",
            headers=auth_headers(admin_tok),
        )
        assert r_admin_rev.status_code == 403
        assert r_admin_rev.json()["error_code"] == "FORBIDDEN"


# ======================================================================
# 7. Revoke Pass: revoke_sessions=false vs revoke_sessions=true + WS Kick
# ======================================================================
def test_revoke_pass_with_and_without_sessions_and_signal_ws_kick() -> None:
    app, stub, clk = build_test_app()
    with TestClient(app) as client:
        admin = sms_login(client, stub, clk, ADMIN_PHONE, device_id="900000001")
        admin_tok = admin["access_token"]

        # Create VIP user & two passes (using reissue with revoke_previous=False)
        r_c1 = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "SignalVIP", "max_uses": 5},
            headers=auth_headers(admin_tok),
        )
        p1_id = r_c1.json()["pass"]["id"]
        p1_code = r_c1.json()["code"]

        r_c2 = client.post(
            f"/api/vr/admin/passes/{p1_id}/reissue",
            json={"max_uses": 5, "revoke_previous": False},
            headers=auth_headers(admin_tok),
        )
        p2_id = r_c2.json()["pass"]["id"]
        p2_code = r_c2.json()["code"]

        # Redeem on two devices
        d1 = pass_login(client, p1_code, device_id="530000001").json()
        d2 = pass_login(client, p2_code, device_id="530000002").json()
        d1_tok = d1["access_token"]
        d2_tok = d2["access_token"]

        # 7a. DELETE ?revoke_sessions=false revokes ONLY p1, keeps sessions & p2 alive
        r_soft = client.delete(
            f"/api/vr/admin/passes/{p1_id}?revoke_sessions=false",
            headers=auth_headers(admin_tok),
        )
        assert r_soft.status_code == 200
        assert r_soft.json() == {"ok": True, "id": p1_id, "revoked_sessions": 0}
        assert client.get("/api/vr/me", headers=auth_headers(d1_tok)).status_code == 200
        assert client.get("/api/vr/me", headers=auth_headers(d2_tok)).status_code == 200
        assert pass_login(client, p1_code, device_id="530000003").status_code == 400

        # 7b. Open live /api/vr/signal WebSockets for both VIP devices, then revoke_sessions=true
        with (
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(d1_tok, "530000001"),
            ) as ws1,
            client.websocket_connect(
                "/api/vr/signal",
                headers=ws_headers(d2_tok, "530000002"),
            ) as ws2,
        ):
            assert client.get("/ready").json()["active_signal_connections"] == 2

            r_hard = client.delete(
                f"/api/vr/admin/passes/{p2_id}?revoke_sessions=true",
                headers=auth_headers(admin_tok),
            )
            assert r_hard.status_code == 200
            assert r_hard.json() == {"ok": True, "id": p2_id, "revoked_sessions": 2}

            # Both active WS connections are kicked immediately with 1008
            with pytest.raises(WebSocketDisconnect) as exc1:
                ws1.receive_text()
            assert exc1.value.code == 1008
            with pytest.raises(WebSocketDisconnect) as exc2:
                ws2.receive_text()
            assert exc2.value.code == 1008

        # Active sessions are now rejected with 401 and p2 is revoked
        assert client.get("/api/vr/me", headers=auth_headers(d1_tok)).status_code == 401
        assert client.get("/api/vr/me", headers=auth_headers(d2_tok)).status_code == 401
        assert pass_login(client, p2_code, device_id="530000004").status_code == 400
        assert client.get("/ready").json()["active_signal_connections"] == 0

        # Deleting missing pass -> 404
        r_missing = client.delete(
            "/api/vr/admin/passes/does-not-exist",
            headers=auth_headers(admin_tok),
        )
        assert r_missing.status_code == 404
        assert r_missing.json()["error_code"] == "PASS_NOT_FOUND"


# ======================================================================
# 8. IP Sliding-Window Rate Limiter (10 Failures / 15 min + LRU Eviction)
# ======================================================================
def test_ip_sliding_window_rate_limit_and_lru_bound() -> None:
    clk = MutableClock()
    # Unit test LRU eviction bound
    limiter = AccessPassRateLimiter(
        window_seconds=900, max_failures=10, max_entries=3, time_fn=clk
    )
    limiter.record_failure("10.0.0.1")
    limiter.record_failure("10.0.0.2")
    limiter.record_failure("10.0.0.3")
    limiter.record_failure("10.0.0.4")
    assert len(limiter._failures) == 3
    assert "10.0.0.1" not in limiter._failures

    # Integration test on /api/vr/auth/pass-login
    app, stub, clk2 = build_test_app()
    with TestClient(app) as client:
        admin = sms_login(client, stub, clk2, ADMIN_PHONE, device_id="900000001")
        r_create = client.post(
            "/api/vr/admin/passes",
            json={"display_name": "RateTarget", "max_uses": 5},
            headers=auth_headers(admin["access_token"]),
        )
        valid_code = r_create.json()["code"]

        for i in range(10):
            r_fail = pass_login(client, generate_access_pass_code(), device_id=f"5400000{i:02d}")
            assert r_fail.status_code == 400
            assert r_fail.json()["error_code"] == "INVALID_PASS"

        # 11th attempt (even with a valid code!) is blocked with 429 RATE_LIMITED + retry_after
        r_blocked = pass_login(client, valid_code, device_id="540000099")
        assert r_blocked.status_code == 429
        body = r_blocked.json()
        assert body["error_code"] == "RATE_LIMITED"
        assert body["retry_after"] >= 1
        assert body["retry_after"] <= 900

        # Advancing clock past 15-minute window clears the block and allows login
        clk2.advance(901)
        r_ok = pass_login(client, valid_code, device_id="540000099")
        assert r_ok.status_code == 200, r_ok.text


# ======================================================================
# 9. Alembic Migration 0001 -> 0002 -> 0001 -> 0002 Roundtrip
# ======================================================================
def test_alembic_0002_upgrade_downgrade_roundtrip(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("VR_ENV", "dev")
    db_file = tmp_path / "vip_alembic.db"
    db_url = f"sqlite:///{db_file}"

    alembic_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    alembic_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    alembic_cfg.set_main_option("sqlalchemy.url", db_url)

    def _tables_and_indexes() -> tuple[set[str], set[str]]:
        conn = sqlite3.connect(db_file)
        try:
            tables = {
                row[0]
                for row in conn.execute(
                    "SELECT name FROM sqlite_master WHERE type='table'"
                ).fetchall()
            }
            indexes = {
                row[0]
                for row in conn.execute(
                    "SELECT name FROM sqlite_master WHERE type='index'"
                ).fetchall()
            }
            return tables, indexes
        finally:
            conn.close()

    # Step 1: upgrade to 0001 only -> access_passes absent, /ready returns 503
    alembic_command.upgrade(alembic_cfg, "0001_initial_user_system")
    tables, indexes = _tables_and_indexes()
    assert "users" in tables
    assert "access_passes" not in tables
    assert "idx_access_passes_user_id" not in indexes

    app_0001, _, _ = build_test_app(db_url=db_url, auto_create_tables=False)
    with TestClient(app_0001) as c1:
        assert c1.get("/ready").status_code == 503

    # Step 2: upgrade to 0002 -> access_passes table & index present
    alembic_command.upgrade(alembic_cfg, "0002_vip_access_passes")
    tables, indexes = _tables_and_indexes()
    assert "access_passes" in tables
    assert "idx_access_passes_user_id" in indexes

    # Step 3: downgrade back to 0001 -> cleanly removed
    alembic_command.downgrade(alembic_cfg, "0001_initial_user_system")
    tables, indexes = _tables_and_indexes()
    assert "access_passes" not in tables
    assert "idx_access_passes_user_id" not in indexes

    # Step 4: upgrade back to head -> cleanly restored & /ready returns 200
    alembic_command.upgrade(alembic_cfg, "head")
    tables, indexes = _tables_and_indexes()
    assert "access_passes" in tables
    assert "idx_access_passes_user_id" in indexes

    app_head, _, _ = build_test_app(db_url=db_url, auto_create_tables=False)
    with TestClient(app_head) as c_head:
        assert c_head.get("/ready").status_code == 200


# ======================================================================
# 10. CLI manage_passes.py End-to-End Test
# ======================================================================
def test_manage_passes_cli_end_to_end(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    db_file = tmp_path / "cli_passes.db"
    db_url = f"sqlite:///{db_file}"

    # Fail-closed when VR_TOKEN_SECRET missing
    monkeypatch.setenv("VR_ENV", "dev")
    monkeypatch.setenv("VR_DATABASE_URL", db_url)
    monkeypatch.delenv("VR_TOKEN_SECRET", raising=False)
    rc_no_secret = manage_passes_main(["create", "--display-name", "CLI-Boss"])
    assert rc_no_secret == 1
    _ = capsys.readouterr()

    # Valid env
    monkeypatch.setenv("VR_TOKEN_SECRET", TEST_TOKEN_SECRET)

    # Create
    rc_create = manage_passes_main(
        [
            "create",
            "--display-name",
            "CLI-Boss",
            "--max-uses",
            "3",
            "--expires-in-days",
            "10",
            "--note",
            "from cli",
        ]
    )
    assert rc_create == 0
    out_create = capsys.readouterr().out
    kv: dict[str, str] = {}
    for line in out_create.strip().splitlines():
        k, v = line.split("=", 1)
        kv[k.strip()] = v.strip()
    assert kv["display_name"] == "CLI-Boss"
    assert kv["activate_url"] == f"viberemote://activate?code={kv['formatted_code']}"
    pass_id_1 = kv["id"]
    uid_1 = kv["user_id"]
    code_1 = kv["formatted_code"]

    # List (never shows plaintext code!)
    rc_list = manage_passes_main(["list"])
    assert rc_list == 0
    out_list = capsys.readouterr().out
    assert pass_id_1 in out_list
    assert "CLI-Boss" in out_list
    assert mask_access_pass_code(code_1) in out_list
    assert code_1 not in out_list

    # Redeem CLI-issued pass via HTTP API
    app, _, _ = build_test_app(db_url=db_url, VR_ENV="dev")
    with TestClient(app) as client:
        r_login = pass_login(client, code_1, device_id="550000001")
        assert r_login.status_code == 200, r_login.text
        assert r_login.json()["user"]["uid"] == uid_1

    # Reissue via CLI
    rc_reissue = manage_passes_main(["reissue", pass_id_1, "--max-uses", "2"])
    assert rc_reissue == 0
    out_re = capsys.readouterr().out
    re_kv = dict(line.split("=", 1) for line in out_re.strip().splitlines())
    pass_id_2 = re_kv["id"]
    assert re_kv["user_id"] == uid_1
    assert pass_id_2 != pass_id_1

    # Revoke via CLI with --revoke-sessions
    rc_revoke = manage_passes_main(["revoke", pass_id_2, "--revoke-sessions"])
    assert rc_revoke == 0
    out_rev = capsys.readouterr().out
    assert f"Revoked {pass_id_2}" in out_rev
    assert "revoked_sessions=1" in out_rev


# ======================================================================
# 11. Zero Plaintext Pass Code in Logs (Success & Failure)
# ======================================================================
def test_zero_plaintext_pass_code_in_logs(caplog: pytest.LogCaptureFixture) -> None:
    app, stub, clk = build_test_app()
    with caplog.at_level(logging.DEBUG, logger="vr.api"):
        with TestClient(app) as client:
            admin = sms_login(client, stub, clk, ADMIN_PHONE, device_id="900000001")
            admin_tok = admin["access_token"]

            r_create = client.post(
                "/api/vr/admin/passes",
                json={"display_name": "LogAudit", "max_uses": 1},
                headers=auth_headers(admin_tok),
            )
            raw_code = r_create.json()["code"]
            formatted_code = r_create.json()["formatted_code"]
            pass_id = r_create.json()["pass"]["id"]

            # Successful pass-login
            assert pass_login(client, formatted_code, device_id="560000001").status_code == 200
            # Exhausted pass-login failure
            assert pass_login(client, formatted_code, device_id="560000002").status_code == 400

            # Unknown valid-format pass-login failure
            bogus_raw = generate_access_pass_code()
            bogus_formatted = format_access_pass_code(bogus_raw)
            assert pass_login(client, bogus_formatted, device_id="560000003").status_code == 400

            # Malformed pass-login failure
            malformed_secret = "SUPERSECRET1234567890"
            assert pass_login(client, malformed_secret, device_id="560000004").status_code == 400

            # Reissue
            r_re = client.post(
                f"/api/vr/admin/passes/{pass_id}/reissue",
                json={},
                headers=auth_headers(admin_tok),
            )
            re_raw = r_re.json()["code"]
            re_formatted = r_re.json()["formatted_code"]

    combined_logs = "\n".join(rec.getMessage() for rec in caplog.records)
    for secret in (
        raw_code,
        formatted_code,
        bogus_raw,
        bogus_formatted,
        malformed_secret,
        re_raw,
        re_formatted,
    ):
        assert secret not in combined_logs
        assert secret.lower() not in combined_logs.lower()
