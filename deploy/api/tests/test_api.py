"""Comprehensive unit and integration tests for VibeRemote v2 multi-user SMS auth API."""

from __future__ import annotations

import asyncio
import base64
import json
import sqlite3
import sys
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import httpx
import pytest
from alembic import command as alembic_command
from alembic.config import Config as AlembicConfig
from fastapi.testclient import TestClient
from sqlalchemy import update

API_ROOT = Path(__file__).resolve().parents[1]
if str(API_ROOT) not in sys.path:
    sys.path.insert(0, str(API_ROOT))

from app.config import ConfigError, load_settings  # noqa: E402
from app.main import create_app  # noqa: E402
from app.manage_invites import main as manage_invites_main  # noqa: E402
from app.models import User  # noqa: E402
from app.security import (  # noqa: E402
    compute_phone_hmac,
    decrypt_phone,
    encrypt_phone,
    mask_phone,
    normalize_cn_phone,
    resolve_client_ip,
)
from app.sms import StubSmsProvider, parse_pnvs_verify_response  # noqa: E402
from scripts.migrate_v1_to_v2 import main as migrate_v1_main, migrate_v1_to_v2  # noqa: E402

TEST_TOKEN_SECRET = "0123456789abcdef0123456789abcdef0123456789abcdef"
TEST_AES_KEY_BYTES = b"A" * 32
TEST_AES_KEY_B64 = base64.b64encode(TEST_AES_KEY_BYTES).decode("ascii")

ADMIN_PHONE = "13800138000"
USER_A_PHONE = "13900139001"
USER_B_PHONE = "13900139002"
USER_C_PHONE = "13900139003"


class MutableClock:
    def __init__(self, initial: float = 1_728_000_000.0) -> None:
        # Exact UTC day boundary (multiple of 86400) for deterministic daily tests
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
        "VR_SMS_COOLDOWN_SECONDS": "60",
        "VR_SMS_PHONE_HOURLY_LIMIT": "5",
        "VR_SMS_PHONE_DAILY_LIMIT": "10",
        "VR_SMS_IP_MINUTE_LIMIT": "3",
        "VR_SMS_IP_DAILY_LIMIT": "20",
        "VR_SMS_IP_CAPTCHA_THRESHOLD": "3",
        "VR_SMS_DEVICE_DAILY_LIMIT": "10",
        "VR_SMS_DAILY_GLOBAL_CAP": "500",
        "VR_TERMS_URL": "https://viberemote.example.com/legal/terms",
        "VR_PRIVACY_URL": "https://viberemote.example.com/legal/privacy",
        "VR_TRUSTED_PROXY_CIDRS": "172.32.0.0/16",
        "VR_HEARTBEAT_TTL_SECONDS": "90",
        "VR_MAX_DEVICES": "64",
        "VR_LOG_LEVEL": "WARNING",
    }
    env.update(overrides)
    return env


def build_test_app(
    *,
    db_url: str = "sqlite:///:memory:",
    clock: MutableClock | None = None,
    sms_provider: StubSmsProvider | None = None,
    **env_overrides: str,
) -> tuple[Any, StubSmsProvider, MutableClock]:
    clk = clock or MutableClock()
    stub = sms_provider or StubSmsProvider(time_fn=clk)
    cfg = load_settings(make_env(db_url, **env_overrides))
    app = create_app(cfg, sms_provider=stub, time_fn=clk)
    return app, stub, clk


def sms_login_flow(
    client: TestClient,
    stub: StubSmsProvider,
    phone: str,
    *,
    device_id: str = "111222333",
    device_uuid: str | None = None,
    device_name: str = "MacBook-Pro",
    invite_code: str = "",
    headers: dict[str, str] | None = None,
) -> dict[str, Any]:
    effective_uuid = (
        device_uuid
        if device_uuid is not None
        else (f"u-{device_id}" if device_id else "uuid-dev-1")
    )
    send_body: dict[str, Any] = {
        "phone": phone,
        "scene": "login",
        "device_uuid": effective_uuid,
    }
    if invite_code:
        send_body["invite_code"] = invite_code
    r_send = client.post("/api/vr/auth/sms/send", json=send_body, headers=headers)
    assert r_send.status_code == 200, f"send failed: {r_send.status_code} {r_send.text}"
    code = stub.last_code_for(normalize_cn_phone(phone), "login")
    assert code is not None

    login_body: dict[str, Any] = {
        "phone": phone,
        "code": code,
        "id": device_id,
        "uuid": effective_uuid,
        "deviceInfo": {"os": "macOS 15.3", "type": "desktop", "name": device_name},
    }
    if invite_code:
        login_body["invite_code"] = invite_code
    r_login = client.post("/api/vr/auth/sms/login", json=login_body, headers=headers)
    assert r_login.status_code == 200, f"login failed: {r_login.status_code} {r_login.text}"
    return r_login.json()


def auth_headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


# ======================================================================
# 1. Fail-Closed Startup Configuration Validation
# ======================================================================
def test_config_fail_closed_env_and_db_isolation() -> None:
    with pytest.raises(ConfigError, match="VR_ENV"):
        load_settings(make_env(VR_ENV="staging"))

    # dev must reject prod / co-hosted DB names
    for bad_db in (
        "postgresql+psycopg://u:p@127.0.0.1:5432/vr_prod",
        "postgresql+psycopg://u:p@127.0.0.1:5432/yanglao_dev",
        "postgresql+psycopg://u:p@127.0.0.1:5432/cit_prod",
    ):
        with pytest.raises(ConfigError):
            load_settings(make_env(bad_db, VR_ENV="dev"))

    # prod must reject dev / co-hosted DB names
    for bad_db in (
        "postgresql+psycopg://u:p@127.0.0.1:5432/vr_dev",
        "postgresql+psycopg://u:p@127.0.0.1:5432/yanglao_prod",
        "postgresql+psycopg://u:p@127.0.0.1:5432/cit_prod",
    ):
        with pytest.raises(ConfigError):
            load_settings(make_env(bad_db, VR_ENV="prod"))

    cfg_dev = load_settings(
        make_env("postgresql+psycopg://vr_dev_app:pw@127.0.0.1:15432/vr_dev", VR_ENV="dev")
    )
    assert cfg_dev.env == "dev"
    cfg_prod = load_settings(
        make_env("postgresql+psycopg://vr_app:pw@10.0.0.1:5432/vr_prod", VR_ENV="prod")
    )
    assert cfg_prod.env == "prod"


def test_config_fail_closed_pool_caps_secrets_and_sms() -> None:
    with pytest.raises(ConfigError, match="VR_DB_POOL_SIZE"):
        load_settings(make_env(VR_DB_POOL_SIZE="4"))

    with pytest.raises(ConfigError, match="VR_DB_MAX_OVERFLOW"):
        load_settings(make_env(VR_DB_MAX_OVERFLOW="3"))

    with pytest.raises(ConfigError, match="VR_TOKEN_SECRET"):
        load_settings(make_env(VR_TOKEN_SECRET="short"))

    with pytest.raises(ConfigError, match="VR_DATA_ENCRYPTION_KEY"):
        load_settings(make_env(VR_DATA_ENCRYPTION_KEY=base64.b64encode(b"short").decode()))

    with pytest.raises(ConfigError, match="VR_ADMIN_PHONES"):
        load_settings(make_env(VR_ADMIN_PHONES="12345"))

    with pytest.raises(ConfigError, match="VR_DEV_SMS_ALLOWLIST_PHONES"):
        load_settings(make_env(VR_ENV="prod", VR_DEV_SMS_ALLOWLIST_PHONES=ADMIN_PHONE))

    with pytest.raises(ConfigError, match="VR_ALIYUN_ACCESS_KEY_ID"):
        load_settings(make_env(VR_SMS_ENABLED="true", VR_ALIYUN_ACCESS_KEY_ID="<RAM_AK_ID>"))


# ======================================================================
# 2. Crypto, Phone Privacy & PNVS Response Strictness
# ======================================================================
def test_phone_crypto_and_pnvs_verify_parser() -> None:
    assert normalize_cn_phone("+86 138-0013-8000") == "13800138000"
    assert mask_phone("13800138000") == "138****8000"
    with pytest.raises(ValueError):
        normalize_cn_phone("12800138000")

    enc1 = encrypt_phone("+8613800138000", TEST_AES_KEY_BYTES)
    enc2 = encrypt_phone("+8613800138000", TEST_AES_KEY_BYTES)
    assert enc1 != enc2  # random 12-byte nonce
    assert decrypt_phone(enc1, TEST_AES_KEY_BYTES) == "+8613800138000"
    with pytest.raises(ValueError):
        decrypt_phone(enc1, b"B" * 32)

    h1 = compute_phone_hmac("13800138000", TEST_TOKEN_SECRET)
    h2 = compute_phone_hmac("+86 138 0013 8000", TEST_TOKEN_SECRET)
    assert h1 == h2 and len(h1) == 64

    # Strict PNVS response verification
    ok_pass = SimpleNamespace(
        body=SimpleNamespace(code="OK", model=SimpleNamespace(verify_result="PASS"))
    )
    ok_unknown = SimpleNamespace(
        body=SimpleNamespace(code="OK", model=SimpleNamespace(verify_result="UNKNOWN"))
    )
    ok_no_model = SimpleNamespace(body=SimpleNamespace(code="OK", model=None))
    err_resp = SimpleNamespace(
        body=SimpleNamespace(code="isv.BUSINESS_LIMIT_CONTROL", model=None)
    )

    assert parse_pnvs_verify_response(ok_pass).valid is True
    assert parse_pnvs_verify_response(ok_unknown).valid is False
    assert parse_pnvs_verify_response(ok_no_model).valid is False
    assert parse_pnvs_verify_response(err_resp).valid is False


# ======================================================================
# 3. Health, Ready, Alembic Migration & Legacy Login Disabled
# ======================================================================
def test_alembic_upgrade_and_health_ready_legacy_login(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("VR_ENV", "dev")
    db_file = tmp_path / "alembic_test.db"
    db_url = f"sqlite:///{db_file}"

    alembic_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    alembic_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    alembic_cfg.set_main_option("sqlalchemy.url", db_url)
    alembic_command.upgrade(alembic_cfg, "head")

    app, _stub, _clk = build_test_app(db_url=db_url)
    with TestClient(app) as client:
        assert client.get("/health").json() == {"status": "ok"}
        assert client.get("/ready").status_code == 200
        assert client.get("/api/login-options").json() == []

        r_legacy = client.post("/api/login", json={"username": "owner", "password": "secret"})
        assert r_legacy.status_code == 403
        assert r_legacy.json()["error_code"] == "PASSWORD_LOGIN_DISABLED"

        r_cfg = client.get("/api/vr/auth/config")
        assert r_cfg.status_code == 200
        cfg_json = r_cfg.json()
        assert cfg_json["registration_mode"] == "invite"
        assert cfg_json["invite_required_for_signup"] is True
        assert cfg_json["code_length"] == 6
        assert cfg_json["cooldown_seconds"] == 60


# ======================================================================
# 4. Invite Mode, Admin Exemption, Atomic Redemption & Registration Modes
# ======================================================================
def test_invite_gating_admin_exemption_and_disabled_user() -> None:
    app, stub, clk = build_test_app()
    with TestClient(app) as client:
        # New regular user without invite -> 403 INVITE_REQUIRED and ZERO SMS sent
        r1 = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE, "scene": "login"})
        assert r1.status_code == 403
        assert r1.json()["error_code"] == "INVITE_REQUIRED"
        assert len(stub.sent_messages) == 0

        # New regular user with invalid invite -> 403 INVALID_INVITE and ZERO SMS sent
        r2 = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_A_PHONE, "scene": "login", "invite_code": "BAD-CODE"},
        )
        assert r2.status_code == 403
        assert r2.json()["error_code"] == "INVALID_INVITE"
        assert len(stub.sent_messages) == 0

        # Admin phone is exempt from invite code and auto-created as role='admin', max_devices=32
        admin_data = sms_login_flow(client, stub, ADMIN_PHONE, device_id="900000001")
        assert admin_data["is_new_user"] is True
        assert admin_data["user"]["role"] == "admin"
        assert admin_data["user"]["is_admin"] is True
        assert admin_data["user"]["max_devices"] == 32
        admin_tok = admin_data["access_token"]

        # Admin creates a 1-use invite code
        r_inv = client.post(
            "/api/vr/admin/invites",
            json={"max_uses": 1, "note": "Friend A", "expires_in_days": 7},
            headers=auth_headers(admin_tok),
        )
        assert r_inv.status_code == 200
        formatted_code = r_inv.json()["formatted_code"]
        raw_code = r_inv.json()["code"]
        assert "-" in formatted_code and len(raw_code) == 8

        # User A signs up using lowercase hyphenated invite code
        clk.advance(70)
        a_data = sms_login_flow(
            client,
            stub,
            USER_A_PHONE,
            device_id="100000001",
            invite_code=formatted_code.lower(),
        )
        assert a_data["is_new_user"] is True
        assert a_data["user"]["role"] == "user"
        assert a_data["user"]["max_devices"] == 5

        # Regular user cannot call admin invite endpoints
        assert (
            client.get(
                "/api/vr/admin/invites", headers=auth_headers(a_data["access_token"])
            ).status_code
            == 403
        )

        # User B trying the same exhausted 1-use invite gets 403 INVALID_INVITE with no SMS sent
        sent_before = len(stub.sent_messages)
        r_b = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_B_PHONE, "scene": "login", "invite_code": raw_code},
        )
        assert r_b.status_code == 403
        assert r_b.json()["error_code"] == "INVALID_INVITE"
        assert len(stub.sent_messages) == sent_before

        # Existing User A can log in again WITHOUT any invite code
        clk.advance(70)
        a_again = sms_login_flow(client, stub, USER_A_PHONE, device_id="100000002")
        assert a_again["is_new_user"] is False

        # Disabled user is blocked with 403 ACCOUNT_DISABLED (zero SMS sent)
        with app.state.db._session_factory() as sess:
            sess.execute(
                update(User).where(User.id == a_data["user"]["uid"]).values(status="disabled")
            )
            sess.commit()
        sent_before_dis = len(stub.sent_messages)
        r_dis = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE, "scene": "login"})
        assert r_dis.status_code == 403
        assert r_dis.json()["error_code"] == "ACCOUNT_DISABLED"
        assert len(stub.sent_messages) == sent_before_dis
        assert client.get("/api/vr/me", headers=auth_headers(a_again["access_token"])).status_code == 401


def test_atomic_concurrent_invite_redemption_and_same_phone_signup_race(tmp_path: Path) -> None:
    db_url = f"sqlite:///{tmp_path / 'race.db'}"
    clk = MutableClock()
    stub = StubSmsProvider(time_fn=clk, fixed_code="123456")
    app, stub, clk = build_test_app(db_url=db_url, clock=clk, sms_provider=stub)

    async def _run() -> None:
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
            # Admin login + create 1-use invite
            r_s = await ac.post("/api/vr/auth/sms/send", json={"phone": ADMIN_PHONE, "scene": "login"})
            assert r_s.status_code == 200
            r_l = await ac.post(
                "/api/vr/auth/sms/login",
                json={"phone": ADMIN_PHONE, "code": "123456", "id": "900000001"},
            )
            admin_tok = r_l.json()["access_token"]
            r_inv = await ac.post(
                "/api/vr/admin/invites",
                json={"max_uses": 1, "note": "single-use"},
                headers=auth_headers(admin_tok),
            )
            code = r_inv.json()["code"]

            # Both User A and User B pass /sms/send before either logs in
            clk.advance(70)
            r_sa = await ac.post(
                "/api/vr/auth/sms/send",
                json={"phone": USER_A_PHONE, "scene": "login", "invite_code": code},
            )
            r_sb = await ac.post(
                "/api/vr/auth/sms/send",
                json={"phone": USER_B_PHONE, "scene": "login", "invite_code": code},
            )
            assert r_sa.status_code == 200 and r_sb.status_code == 200

            # Race login concurrently with the single-use invite -> exactly 1 succeeds, 1 fails 403
            res_a, res_b = await asyncio.gather(
                ac.post(
                    "/api/vr/auth/sms/login",
                    json={
                        "phone": USER_A_PHONE,
                        "code": "123456",
                        "invite_code": code,
                        "id": "200000001",
                    },
                ),
                ac.post(
                    "/api/vr/auth/sms/login",
                    json={
                        "phone": USER_B_PHONE,
                        "code": "123456",
                        "invite_code": code,
                        "id": "200000002",
                    },
                ),
            )
            statuses = sorted([res_a.status_code, res_b.status_code])
            assert statuses == [200, 403], f"Expected [200, 403], got {statuses}"
            failed = res_a if res_a.status_code == 403 else res_b
            assert failed.json()["error_code"] == "INVALID_INVITE"

    asyncio.run(_run())


def test_registration_modes_open_and_closed() -> None:
    app_open, stub_open, _ = build_test_app(VR_REGISTRATION_MODE="open")
    with TestClient(app_open) as client:
        assert client.get("/api/vr/auth/config").json()["invite_required_for_signup"] is False
        res = sms_login_flow(client, stub_open, USER_A_PHONE, device_id="300000001")
        assert res["is_new_user"] is True

    app_closed, stub_closed, _ = build_test_app(VR_REGISTRATION_MODE="closed")
    with TestClient(app_closed) as client:
        r_new = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE, "scene": "login"})
        assert r_new.status_code == 403
        assert r_new.json()["error_code"] == "REGISTRATION_CLOSED"
        assert len(stub_closed.sent_messages) == 0

        admin_res = sms_login_flow(client, stub_closed, ADMIN_PHONE, device_id="900000001")
        assert admin_res["user"]["role"] == "admin"


# ======================================================================
# 5. 5-Layer SMS Anti-Abuse + L0 Lock + Dev Allowlist + OTP Lockout
# ======================================================================
def test_l0_concurrent_send_lock_prevents_toctou() -> None:
    clk = MutableClock()
    stub = StubSmsProvider(time_fn=clk, send_delay_seconds=0.05)
    app, stub, _ = build_test_app(
        clock=clk,
        sms_provider=stub,
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="20",
        VR_SMS_IP_CAPTCHA_THRESHOLD="20",
    )

    async def _run() -> None:
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
            responses = await asyncio.gather(
                *[
                    ac.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE, "scene": "login"})
                    for _ in range(5)
                ]
            )
            ok_count = sum(1 for r in responses if r.status_code == 200)
            limited_count = sum(
                1
                for r in responses
                if r.status_code == 429 and r.json()["error_code"] == "SMS_COOLDOWN"
            )
            assert ok_count == 1
            assert limited_count == 4
            assert len(stub.sent_messages) == 1

    asyncio.run(_run())


def test_l1_phone_cooldown_hourly_and_daily_limits() -> None:
    app, _stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_COOLDOWN_SECONDS="60",
        VR_SMS_PHONE_HOURLY_LIMIT="5",
        VR_SMS_PHONE_DAILY_LIMIT="10",
        VR_SMS_IP_MINUTE_LIMIT="100",
        VR_SMS_IP_DAILY_LIMIT="100",
        VR_SMS_IP_CAPTCHA_THRESHOLD="100",
        VR_SMS_DEVICE_DAILY_LIMIT="100",
    )
    with TestClient(app) as client:
        assert client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE}).status_code == 200
        clk.advance(10)
        r_cd = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE})
        assert r_cd.status_code == 429
        assert r_cd.json()["error_code"] == "SMS_COOLDOWN"
        assert r_cd.json()["retry_after"] == 50

        for _ in range(4):
            clk.advance(65)
            assert client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE}).status_code == 200

        clk.advance(65)
        r_hr = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE})
        assert r_hr.status_code == 429
        assert r_hr.json()["error_code"] == "SMS_PHONE_HOURLY_LIMIT"
        assert r_hr.json()["retry_after"] > 0

        clk.advance(3700)
        for _ in range(5):
            assert client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE}).status_code == 200
            clk.advance(65)

        clk.advance(3700)
        r_day = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE})
        assert r_day.status_code == 429
        assert r_day.json()["error_code"] == "SMS_PHONE_DAILY_LIMIT"


def test_l2_ip_limits_captcha_and_spoof_protection() -> None:
    cfg = load_settings(make_env(VR_TRUSTED_PROXY_CIDRS="172.32.0.0/16"))
    assert resolve_client_ip("172.32.0.5", "203.0.113.10", cfg.trusted_proxy_cidrs) == "203.0.113.10"
    assert resolve_client_ip("198.51.100.7", "203.0.113.10", cfg.trusted_proxy_cidrs) == "198.51.100.7"

    app, _stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="3",
        VR_SMS_IP_DAILY_LIMIT="5",
        VR_SMS_IP_CAPTCHA_THRESHOLD="3",
        VR_SMS_PHONE_HOURLY_LIMIT="20",
        VR_SMS_PHONE_DAILY_LIMIT="20",
    )
    phones = [f"1390013901{i}" for i in range(6)]
    # Untrusted peer spoofing different X-Real-IP headers must still be limited on its direct IP!
    with TestClient(app, client=("198.51.100.9", 50000)) as client:
        for i in range(3):
            r = client.post(
                "/api/vr/auth/sms/send",
                json={"phone": phones[i]},
                headers={"X-Real-IP": f"1.2.3.{i + 1}"},
            )
            assert r.status_code == 200

        r_min = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": phones[3]},
            headers={"X-Real-IP": "9.9.9.9"},
        )
        assert r_min.status_code == 429
        assert r_min.json()["error_code"] == "SMS_IP_MINUTE_LIMIT"

        clk.advance(65)
        r_cap = client.post("/api/vr/auth/sms/send", json={"phone": phones[3]})
        assert r_cap.status_code == 428
        assert r_cap.json()["error_code"] == "CAPTCHA_REQUIRED"

        ch1 = client.post("/api/vr/auth/captcha").json()
        r_fast = client.post(
            "/api/vr/auth/sms/send",
            json={
                "phone": phones[3],
                "captcha": {
                    "challenge_id": ch1["challenge_id"],
                    "ratio": ch1["target_ratio"],
                    "duration_ms": 50,
                },
            },
        )
        assert r_fast.status_code == 428

        ch2 = client.post("/api/vr/auth/captcha").json()
        r_ok = client.post(
            "/api/vr/auth/sms/send",
            json={
                "phone": phones[3],
                "captcha": {
                    "challenge_id": ch2["challenge_id"],
                    "ratio": ch2["target_ratio"] + 0.02,
                    "duration_ms": 420,
                },
            },
        )
        assert r_ok.status_code == 200

        # Replay of ch2 fails
        r_replay = client.post(
            "/api/vr/auth/sms/send",
            json={
                "phone": phones[4],
                "captcha": {
                    "challenge_id": ch2["challenge_id"],
                    "ratio": ch2["target_ratio"],
                    "duration_ms": 420,
                },
            },
        )
        assert r_replay.status_code == 428

        ch3 = client.post("/api/vr/auth/captcha").json()
        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={
                    "phone": phones[4],
                    "captcha": {
                        "challenge_id": ch3["challenge_id"],
                        "ratio": ch3["target_ratio"],
                        "duration_ms": 300,
                    },
                },
            ).status_code
            == 200
        )
        clk.advance(65)
        r_daily = client.post("/api/vr/auth/sms/send", json={"phone": phones[5]})
        assert r_daily.status_code == 429
        assert r_daily.json()["error_code"] == "SMS_IP_DAILY_LIMIT"


def test_l3_device_daily_l4_global_cap_and_dev_allowlist() -> None:
    app, _stub, _clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_DEVICE_DAILY_LIMIT="2",
        VR_SMS_DAILY_GLOBAL_CAP="3",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": "13900139021", "device_uuid": "dev-A"},
            ).status_code
            == 200
        )
        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": "13900139022", "device_uuid": "dev-A"},
            ).status_code
            == 200
        )
        r_l3 = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": "13900139023", "device_uuid": "dev-A"},
        )
        assert r_l3.status_code == 429
        assert r_l3.json()["error_code"] == "SMS_DEVICE_DAILY_LIMIT"

        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": "13900139023", "device_uuid": "dev-B"},
            ).status_code
            == 200
        )
        r_l4 = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": "13900139024", "device_uuid": "dev-C"},
        )
        assert r_l4.status_code == 503
        assert r_l4.json()["error_code"] == "SMS_BUDGET_EXCEEDED"

    app_dev, stub_dev, _ = build_test_app(
        VR_ENV="dev",
        VR_REGISTRATION_MODE="open",
        VR_DEV_SMS_ALLOWLIST_PHONES=ADMIN_PHONE,
    )
    with TestClient(app_dev) as client:
        r_blocked = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE})
        assert r_blocked.status_code == 403
        assert r_blocked.json()["error_code"] == "DEV_PHONE_NOT_ALLOWED"
        assert len(stub_dev.sent_messages) == 0

        r_ok = client.post("/api/vr/auth/sms/send", json={"phone": ADMIN_PHONE})
        assert r_ok.status_code == 200
        assert len(stub_dev.sent_messages) == 1


def test_otp_five_failures_lockout_for_15_minutes() -> None:
    app, stub, clk = build_test_app(VR_REGISTRATION_MODE="open")
    with TestClient(app) as client:
        assert client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE}).status_code == 200
        real_code = stub.last_code_for(USER_A_PHONE, "login")
        wrong_code = "000000" if real_code != "000000" else "999999"

        for _ in range(5):
            r = client.post(
                "/api/vr/auth/sms/login",
                json={"phone": USER_A_PHONE, "code": wrong_code},
            )
            assert r.status_code == 400
            assert r.json()["error_code"] == "INVALID_OTP"

        r_lock = client.post(
            "/api/vr/auth/sms/login",
            json={"phone": USER_A_PHONE, "code": real_code},
        )
        assert r_lock.status_code == 429
        assert r_lock.json()["error_code"] == "OTP_LOCKED"
        assert r_lock.json()["retry_after"] > 0

        clk.advance(905)
        res = sms_login_flow(client, stub, USER_A_PHONE, device_id="100000009")
        assert res["access_token"]


# ======================================================================
# 6. Multi-Tenant Isolation & Same-Account Connect Tickets (P0)
# ======================================================================
def test_multi_tenant_isolation_and_connect_tickets() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a1 = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="A-Mac1")
        clk.advance(65)
        a2 = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111112", device_name="A-Mac2")
        b1 = sms_login_flow(client, stub, USER_B_PHONE, device_id="222222221", device_name="B-Mac1")
        clk.advance(65)
        b2 = sms_login_flow(client, stub, USER_B_PHONE, device_id="222222222", device_name="B-Mac2")

        tok_a1, tok_a2 = a1["access_token"], a2["access_token"]
        tok_b1, tok_b2 = b1["access_token"], b2["access_token"]

        for did, host in (
            ("111111111", "A-Mac1"),
            ("111111112", "A-Mac2"),
            ("222222221", "B-Mac1"),
            ("222222222", "B-Mac2"),
            ("333333331", "Stranger-Mac"),
        ):
            r_hb1 = client.post("/api/heartbeat", json={"id": did, "uuid": f"u-{did}", "conns": []})
            assert r_hb1.json() == {"sysinfo": 1}
            r_si = client.post(
                "/api/sysinfo",
                json={
                    "id": did,
                    "uuid": f"u-{did}",
                    "hostname": host,
                    "username": "dev",
                    "os": "macOS / 15.3",
                },
            )
            assert r_si.status_code == 200 and r_si.text == "SYSINFO_UPDATED"
            r_hb2 = client.post("/api/heartbeat", json={"id": did, "uuid": f"u-{did}", "conns": [1]})
            assert r_hb2.json() == {"modified_at": 0}

        client.post(
            "/api/ab",
            json={
                "data": json.dumps(
                    {"tags": ["work"], "peers": [{"id": "444444441", "alias": "A-Peer"}]}
                )
            },
            headers=auth_headers(tok_a1),
        )
        client.post(
            "/api/ab",
            json={
                "data": json.dumps(
                    {"tags": ["home"], "peers": [{"id": "555555551", "alias": "B-Peer"}]}
                )
            },
            headers=auth_headers(tok_b1),
        )

        a_devs = {
            d["id"]
            for d in client.get("/api/vr/devices", headers=auth_headers(tok_a1)).json()["devices"]
        }
        b_devs = {
            d["id"]
            for d in client.get("/api/vr/devices", headers=auth_headers(tok_b1)).json()["devices"]
        }
        assert a_devs == {"111111111", "111111112", "444444441"}
        assert b_devs == {"222222221", "222222222", "555555551"}
        assert "333333331" not in a_devs and "333333331" not in b_devs

        ab_a = json.loads(client.get("/api/ab", headers=auth_headers(tok_a1)).json()["data"])
        assert [p["id"] for p in ab_a["peers"]] == ["444444441"]
        peers_a = {
            p["id"] for p in client.get("/api/peers", headers=auth_headers(tok_a1)).json()["data"]
        }
        assert peers_a == {"111111111", "111111112"}
        users_a = client.get("/api/users", headers=auth_headers(tok_a1)).json()
        assert users_a["total"] == 1 and users_a["data"][0]["uid"] == a1["user"]["uid"]

        r_on = client.post(
            "/api/vr/devices/online",
            json={"ids": ["111111111", "222222221", "333333331"]},
            headers=auth_headers(tok_a1),
        )
        assert r_on.status_code == 200
        assert r_on.json()["online"] == ["111111111"]
        assert set(r_on.json()["offline"]) == {"222222221", "333333331"}

        assert (
            client.delete("/api/vr/me/devices/222222221", headers=auth_headers(tok_a1)).status_code
            == 404
        )
        assert client.get("/api/vr/me", headers=auth_headers(tok_b1)).status_code == 200

        r_cross = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "111111111", "target_id": "222222221"},
            headers=auth_headers(tok_a1),
        )
        assert r_cross.status_code == 404

        r_tkt = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "111111111", "target_id": "111111112"},
            headers=auth_headers(tok_a1),
        )
        assert r_tkt.status_code == 200
        ticket = r_tkt.json()["ticket"]

        assert (
            client.post(
                "/api/vr/verify-ticket",
                json={"ticket": ticket, "source_id": "111111111", "target_id": "222222222"},
                headers=auth_headers(tok_b2),
            ).status_code
            == 403
        )

        r_ver = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket, "source_id": "111111111", "target_id": "111111112"},
            headers=auth_headers(tok_a2),
        )
        assert r_ver.status_code == 200 and r_ver.json()["ok"] is True

        r_replay = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket, "source_id": "111111111", "target_id": "111111112"},
            headers=auth_headers(tok_a2),
        )
        assert r_replay.status_code == 403 and r_replay.json()["ok"] is False

        # Disable allow_passwordless via PUT /api/vr/me -> connect-ticket returns 403
        r_put = client.put(
            "/api/vr/me",
            json={"allow_passwordless": False, "display_name": "Alice", "device_alias": "Work-MBP"},
            headers=auth_headers(tok_a1),
        )
        assert r_put.status_code == 200
        assert r_put.json()["user"]["allow_passwordless"] is False
        assert r_put.json()["user"]["display_name"] == "Alice"

        r_disabled = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "111111111", "target_id": "111111112"},
            headers=auth_headers(tok_a1),
        )
        assert r_disabled.status_code == 403
        assert r_disabled.json()["error_code"] == "PASSWORDLESS_DISABLED"

        # Re-enable via PATCH /api/vr/me -> kick A2 -> A2 token immediately 401 & ticket 404
        assert (
            client.patch(
                "/api/vr/me", json={"allow_passwordless": True}, headers=auth_headers(tok_a1)
            ).status_code
            == 200
        )
        r_kick = client.delete("/api/vr/me/devices/111111112", headers=auth_headers(tok_a1))
        assert r_kick.status_code == 200 and r_kick.json()["revoked_sessions"] == 1
        assert client.get("/api/vr/me", headers=auth_headers(tok_a2)).status_code == 401
        assert (
            client.post(
                "/api/vr/connect-ticket",
                json={"source_id": "111111111", "target_id": "111111112"},
                headers=auth_headers(tok_a1),
            ).status_code
            == 404
        )


# ======================================================================
# 7. Account Lifecycle: Quota, Revoke-Others, Rebind Phone & Self-Delete
# ======================================================================
def test_device_quota_bind_revoke_others_and_logout() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_DEFAULT_MAX_DEVICES="2",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        d1 = sms_login_flow(client, stub, USER_A_PHONE, device_id="700000001", device_name="M1")
        clk.advance(65)
        d2 = sms_login_flow(client, stub, USER_A_PHONE, device_id="700000002", device_name="M2")
        clk.advance(65)
        d3 = sms_login_flow(client, stub, USER_A_PHONE, device_id="700000003", device_name="M3")

        assert d1["device_bound"] is True and d1["device_quota_exceeded"] is False
        assert d2["device_bound"] is True and d2["device_quota_exceeded"] is False
        assert d3["device_bound"] is False and d3["device_quota_exceeded"] is True

        r_bind_fail = client.post(
            "/api/vr/me/devices/bind", json={}, headers=auth_headers(d3["access_token"])
        )
        assert r_bind_fail.status_code == 409
        assert r_bind_fail.json()["error_code"] == "DEVICE_QUOTA_EXCEEDED"

        r_self = client.delete(
            "/api/vr/me/devices/700000001", headers=auth_headers(d1["access_token"])
        )
        assert r_self.status_code == 400
        assert r_self.json()["error_code"] == "CANNOT_REMOVE_CURRENT_DEVICE"

        assert (
            client.delete(
                "/api/vr/me/devices/700000002", headers=auth_headers(d1["access_token"])
            ).status_code
            == 200
        )
        r_bind_ok = client.post(
            "/api/vr/me/devices/bind",
            json={"alias": "M3-Studio"},
            headers=auth_headers(d3["access_token"]),
        )
        assert r_bind_ok.status_code == 200 and r_bind_ok.json()["bound_count"] == 2

        me_devs = client.get("/api/vr/me/devices", headers=auth_headers(d1["access_token"])).json()
        assert me_devs["bound_count"] == 2 and me_devs["max_devices"] == 2

        r_rev = client.post(
            "/api/vr/me/sessions/revoke-others", headers=auth_headers(d1["access_token"])
        )
        assert r_rev.status_code == 200 and r_rev.json()["revoked_count"] == 1
        assert client.get("/api/vr/me", headers=auth_headers(d3["access_token"])).status_code == 401
        assert client.get("/api/vr/me", headers=auth_headers(d1["access_token"])).status_code == 200

        assert client.post("/api/logout", headers=auth_headers(d1["access_token"])).status_code == 200
        assert client.get("/api/vr/me", headers=auth_headers(d1["access_token"])).status_code == 401


def test_phone_rebind_two_step_and_account_deletion_re_registration() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="800000001")
        b = sms_login_flow(client, stub, USER_B_PHONE, device_id="800000002")
        tok_a = a["access_token"]
        old_uid = a["user"]["uid"]

        clk.advance(65)
        # Step 1: bind_old IGNORES request body phone and sends to User A's decrypted bound phone
        r_old_send = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_C_PHONE, "scene": "bind_old"},
            headers=auth_headers(tok_a),
        )
        assert r_old_send.status_code == 200
        assert r_old_send.json()["masked_phone"] == mask_phone(USER_A_PHONE)
        old_code = stub.last_code_for(USER_A_PHONE, "bind_old")
        assert old_code is not None

        r_ver_old = client.post(
            "/api/vr/me/phone/verify-old",
            json={"code": old_code},
            headers=auth_headers(tok_a),
        )
        assert r_ver_old.status_code == 200
        rebind_ticket = r_ver_old.json()["rebind_ticket"]

        # Step 2a: bind_new rejects already-registered phone B with 409
        r_conflict = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_B_PHONE, "scene": "bind_new"},
            headers=auth_headers(tok_a),
        )
        assert r_conflict.status_code == 409
        assert r_conflict.json()["error_code"] == "PHONE_ALREADY_REGISTERED"

        # Step 2b: bind_new to unused phone C succeeds
        r_new_send = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_C_PHONE, "scene": "bind_new"},
            headers=auth_headers(tok_a),
        )
        assert r_new_send.status_code == 200
        new_code = stub.last_code_for(USER_C_PHONE, "bind_new")
        assert new_code is not None

        r_change = client.post(
            "/api/vr/me/phone/change",
            json={"rebind_ticket": rebind_ticket, "new_phone": USER_C_PHONE, "code": new_code},
            headers=auth_headers(tok_a),
        )
        assert r_change.status_code == 200
        assert r_change.json()["masked_phone"] == mask_phone(USER_C_PHONE)

        # Self-service account deletion (ignores request phone, requires confirm == "DELETE")
        clk.advance(65)
        r_del_send = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_B_PHONE, "scene": "delete_account"},
            headers=auth_headers(tok_a),
        )
        assert r_del_send.status_code == 200
        assert r_del_send.json()["masked_phone"] == mask_phone(USER_C_PHONE)
        del_code = stub.last_code_for(USER_C_PHONE, "delete_account")
        assert del_code is not None

        assert (
            client.post(
                "/api/vr/me/delete",
                json={"code": del_code, "confirm": "NO"},
                headers=auth_headers(tok_a),
            ).status_code
            == 400
        )

        r_del = client.post(
            "/api/vr/me/delete",
            json={"code": del_code, "confirm": "DELETE"},
            headers=auth_headers(tok_a),
        )
        assert r_del.status_code == 200
        assert client.get("/api/vr/me", headers=auth_headers(tok_a)).status_code == 401

        # Re-registering with freed phone creates a brand-new UID
        clk.advance(65)
        reborn = sms_login_flow(client, stub, USER_C_PHONE, device_id="800000099")
        assert reborn["is_new_user"] is True
        assert reborn["user"]["uid"] != old_uid
        assert b["access_token"]


# ======================================================================
# 8. Admin Invite Revoke, manage_invites CLI & v1->v2 Migration
# ======================================================================
def test_admin_invite_revoke_and_cli(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    db_url = f"sqlite:///{tmp_path / 'invites.db'}"
    app, stub, _clk = build_test_app(db_url=db_url)
    with TestClient(app) as client:
        admin = sms_login_flow(client, stub, ADMIN_PHONE, device_id="900000001")
        tok = admin["access_token"]
        r_inv = client.post(
            "/api/vr/admin/invites",
            json={"max_uses": 5, "note": "team"},
            headers=auth_headers(tok),
        )
        code = r_inv.json()["code"]
        assert (
            client.delete(f"/api/vr/admin/invites/{code}", headers=auth_headers(tok)).status_code
            == 200
        )

        r_send = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_A_PHONE, "scene": "login", "invite_code": code},
        )
        assert r_send.status_code == 403 and r_send.json()["error_code"] == "INVALID_INVITE"

    assert (
        manage_invites_main(
            [
                "--env",
                "dev",
                "--database-url",
                db_url,
                "create",
                "--count",
                "2",
                "--max-uses",
                "3",
                "--note",
                "cli",
            ]
        )
        == 0
    )
    out = capsys.readouterr().out.strip().splitlines()
    assert len(out) == 2
    first_code = out[0].split()[0]

    assert manage_invites_main(["--env", "dev", "--database-url", db_url, "list"]) == 0
    assert first_code in capsys.readouterr().out

    assert (
        manage_invites_main(["--env", "dev", "--database-url", db_url, "revoke", first_code]) == 0
    )
    assert "Revoked" in capsys.readouterr().out


def test_migrate_v1_sqlite_to_v2_idempotent(tmp_path: Path) -> None:
    v1_db = tmp_path / "vr.db"
    conn = sqlite3.connect(v1_db)
    conn.executescript(
        """
        CREATE TABLE address_book (
            username TEXT PRIMARY KEY,
            data_json TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE devices (
            id TEXT PRIMARY KEY,
            uuid TEXT NOT NULL DEFAULT '',
            version TEXT NOT NULL DEFAULT '',
            hostname TEXT NOT NULL DEFAULT '',
            username TEXT NOT NULL DEFAULT '',
            cpu TEXT NOT NULL DEFAULT '',
            memory TEXT NOT NULL DEFAULT '',
            os TEXT NOT NULL DEFAULT '',
            platform TEXT NOT NULL DEFAULT '',
            last_ip TEXT NOT NULL DEFAULT '',
            active_conns_json TEXT NOT NULL DEFAULT '[]',
            sysinfo_reported INTEGER NOT NULL DEFAULT 0,
            sysinfo_updated_at INTEGER NOT NULL DEFAULT 0,
            last_heartbeat_at INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        """
    )
    ab_json = json.dumps(
        {
            "tags": ["office"],
            "peers": [{"id": "123456789", "alias": "Work-Mac"}],
            "tag_colors": "{}",
        }
    )
    conn.execute("INSERT INTO address_book VALUES ('owner', ?, 1700000000)", (ab_json,))
    conn.execute(
        """
        INSERT INTO devices (id, uuid, hostname, username, os, platform, sysinfo_reported,
                             last_heartbeat_at, created_at, updated_at)
        VALUES ('123456789', 'u-1', 'Work-MBP', 'alice', 'macOS / 15.2', 'Mac OS', 1,
                1700000100, 1700000000, 1700000100)
        """
    )
    conn.commit()
    conn.close()

    v2_url = f"sqlite:///{tmp_path / 'v2_prod.db'}"

    dry = migrate_v1_to_v2(
        sqlite_path=v1_db,
        database_url=v2_url,
        admin_phone=ADMIN_PHONE,
        token_secret=TEST_TOKEN_SECRET,
        data_encryption_key=TEST_AES_KEY_BYTES,
        vr_env="prod",
        dry_run=True,
    )
    assert dry["dry_run"] is True and dry["backup_path"] is None and dry["migrated_devices"] == 1

    res1 = migrate_v1_to_v2(
        sqlite_path=v1_db,
        database_url=v2_url,
        admin_phone=ADMIN_PHONE,
        token_secret=TEST_TOKEN_SECRET,
        data_encryption_key=TEST_AES_KEY_BYTES,
        vr_env="prod",
        dry_run=False,
    )
    assert res1["backup_path"] is not None and Path(res1["backup_path"]).is_file()
    assert res1["migrated_devices"] == 1 and res1["bound_user_devices"] == 1
    assert res1["address_book_migrated"] is True

    # Idempotent re-run must preserve v2 address_book additions/edits (P2-1 lossless merge)
    clk = MutableClock()
    app_pre, stub_pre, _ = build_test_app(db_url=v2_url, clock=clk)
    with TestClient(app_pre) as client:
        admin_pre = sms_login_flow(client, stub_pre, ADMIN_PHONE, device_id="999999998")
        v2_ab = json.dumps(
            {
                "tags": ["office", "home-v2"],
                "peers": [
                    {"id": "123456789", "alias": "Work-Mac-v2"},
                    {"id": "777888999", "alias": "Home-Studio-v2"},
                ],
                "tag_colors": "{}",
            }
        )
        assert (
            client.post(
                "/api/ab",
                json={"data": v2_ab},
                headers=auth_headers(admin_pre["access_token"]),
            ).status_code
            == 200
        )

    res2 = migrate_v1_to_v2(
        sqlite_path=v1_db,
        database_url=v2_url,
        admin_phone=ADMIN_PHONE,
        token_secret=TEST_TOKEN_SECRET,
        data_encryption_key=TEST_AES_KEY_BYTES,
        vr_env="prod",
        dry_run=False,
    )
    assert res2["admin_user_id"] == res1["admin_user_id"]
    assert res2["migrated_devices"] == 0 and res2["bound_user_devices"] == 0

    clk.advance(65)
    app, stub, _ = build_test_app(db_url=v2_url, clock=clk)
    with TestClient(app) as client:
        admin = sms_login_flow(client, stub, ADMIN_PHONE, device_id="999999999")
        assert admin["is_new_user"] is False
        devs = client.get("/api/vr/devices", headers=auth_headers(admin["access_token"])).json()[
            "devices"
        ]
        assert "123456789" in {d["id"] for d in devs}
        ab_after = json.loads(
            client.get("/api/ab", headers=auth_headers(admin["access_token"])).json()["data"]
        )
        peers_after = {p["id"]: p for p in ab_after["peers"]}
        assert peers_after["123456789"]["alias"] == "Work-Mac-v2"
        assert peers_after["777888999"]["alias"] == "Home-Studio-v2"
        assert "home-v2" in ab_after["tags"]


def test_verify_otp_rejects_missing_scene_out_id_without_calling_provider() -> None:
    """P1-1 regression: login OTP must never authorize delete_account/bind_old when no send occurred for that scene."""
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )

    verify_calls: list[tuple[str, str, str | None]] = []
    orig_verify = stub.verify_code

    async def spy_verify(
        *, phone_digits: str, code: str, scene: str, out_id: str | None = None
    ):
        verify_calls.append((phone_digits, scene, out_id))
        return await orig_verify(
            phone_digits=phone_digits, code=code, scene=scene, out_id=out_id
        )

    stub.verify_code = spy_verify  # type: ignore[method-assign]

    with TestClient(app) as client:
        # 1. Unsent phone attempting login must NOT invoke upstream provider.verify_code
        r_no_send = client.post(
            "/api/vr/auth/sms/login",
            json={"phone": USER_B_PHONE, "code": "123456", "id": "900000001"},
        )
        assert r_no_send.status_code == 400
        assert r_no_send.json()["error_code"] == "INVALID_OTP"
        assert len(verify_calls) == 0

        # 2. User A logs in, then sends another 'login' SMS, and tries to reuse it for delete_account / bind_old
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="900000002")
        tok_a = a["access_token"]
        clk.advance(65)
        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": USER_A_PHONE, "scene": "login"},
            ).status_code
            == 200
        )
        login_code = stub.last_code_for(USER_A_PHONE, "login")
        assert login_code is not None
        verify_calls.clear()

        r_del = client.post(
            "/api/vr/me/delete",
            json={"code": login_code, "confirm": "DELETE"},
            headers=auth_headers(tok_a),
        )
        assert r_del.status_code == 400
        assert r_del.json()["error_code"] == "INVALID_OTP"

        r_rebind = client.post(
            "/api/vr/me/phone/verify-old",
            json={"code": login_code},
            headers=auth_headers(tok_a),
        )
        assert r_rebind.status_code == 400
        assert r_rebind.json()["error_code"] == "INVALID_OTP"
        assert len(verify_calls) == 0


# ======================================================================
# 9. Legacy Telemetry, currentUser Backfill & Stale Device Eviction
# ======================================================================
def test_telemetry_endpoints_current_user_backfill_and_stale_eviction() -> None:
    app, stub, clk = build_test_app(VR_REGISTRATION_MODE="open", VR_MAX_DEVICES="3")
    with TestClient(app) as client:
        assert client.post("/api/sysinfo_ver").text == "1"
        assert client.post("/api/audit", content=b"{}").status_code == 200
        assert client.post("/api/audit/conn", content=b"{}").status_code == 200

        # Login without device_id, then backfill via /api/currentUser
        login = sms_login_flow(client, stub, USER_A_PHONE, device_id="")
        tok = login["access_token"]
        assert (
            client.post("/api/currentUser", json={"id": "555555555"}, headers=auth_headers(tok)).status_code
            == 200
        )
        assert (
            client.get("/api/vr/me", headers=auth_headers(tok)).json()["current_device_id"]
            == "555555555"
        )

        # Telemetry & stale eviction
        assert client.post("/api/heartbeat", json={"id": "dev001", "uuid": "u1"}).status_code == 200
        assert client.post("/api/heartbeat", json={"id": "dev002", "uuid": "u2"}).status_code == 200
        assert client.post("/api/heartbeat", json={"id": "dev003", "uuid": "u3"}).status_code == 429

        clk.advance(31 * 86400)
        assert client.post("/api/heartbeat", json={"id": "dev003", "uuid": "u3"}).status_code == 200


# ======================================================================
# 10. Aliyun PNVS SDK Wiring, Alembic Downgrade & Missing-Tables /ready
# ======================================================================
def test_aliyun_pnvs_provider_sdk_request_contract(monkeypatch: pytest.MonkeyPatch) -> None:
    from app.sms import AliyunPnvsSmsProvider

    cfg = load_settings(
        make_env(
            VR_ENV="prod",
            VR_SMS_ENABLED="true",
            VR_ALIYUN_ACCESS_KEY_ID="LTAI_TEST_DUMMY_AK",
            VR_ALIYUN_ACCESS_KEY_SECRET="DUMMY_SECRET_VALUE",
            VR_ALIYUN_SMS_SIGN_NAME="TestSign",
            VR_ALIYUN_SMS_TPL_LOGIN="100001",
            VR_ALIYUN_SMS_TPL_BIND="100002",
            VR_ALIYUN_SMS_TPL_VERIFY="100005",
        )
    )
    provider = AliyunPnvsSmsProvider(cfg)

    captured_send: dict[str, Any] = {}
    captured_check: dict[str, Any] = {}

    def fake_send(req, runtime):
        captured_send["req"] = req
        captured_send["runtime"] = runtime
        return SimpleNamespace(body=SimpleNamespace(code="OK", message=""))

    def fake_check(req, runtime):
        captured_check["req"] = req
        captured_check["runtime"] = runtime
        return SimpleNamespace(
            body=SimpleNamespace(code="OK", model=SimpleNamespace(verify_result="PASS"))
        )

    monkeypatch.setattr(provider._client, "send_sms_verify_code_with_options", fake_send)
    monkeypatch.setattr(provider._client, "check_sms_verify_code_with_options", fake_check)

    send_res = asyncio.run(
        provider.send_code(phone_digits=USER_A_PHONE, scene="login", out_id="vr_prod_deadbeef")
    )
    assert send_res.ok is True
    req = captured_send["req"]
    assert req.phone_number == USER_A_PHONE
    assert req.sign_name == "TestSign"
    assert req.template_code == "100001"
    assert req.template_param == '{"code":"##code##","min":"5"}'
    assert req.code_length == 6
    assert req.code_type == 1
    assert req.valid_time == 300
    assert req.interval == 60
    assert req.duplicate_policy == 1
    assert req.auto_retry == 1
    assert req.out_id == "vr_prod_deadbeef"

    ver_res = asyncio.run(
        provider.verify_code(
            phone_digits=USER_A_PHONE,
            code="123456",
            scene="login",
            out_id="vr_prod_deadbeef",
        )
    )
    assert ver_res.valid is True
    assert captured_check["req"].verify_code == "123456"


def test_ready_503_before_alembic_and_alembic_downgrade_roundtrip(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("VR_ENV", "dev")
    db_file = tmp_path / "empty_schema.db"
    db_url = f"sqlite:///{db_file}"

    cfg = load_settings(make_env(db_url))
    app = create_app(cfg, sms_provider=StubSmsProvider(), auto_create_tables=False)
    with TestClient(app) as client:
        assert client.get("/ready").status_code == 503

    alembic_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    alembic_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    alembic_cfg.set_main_option("sqlalchemy.url", db_url)
    alembic_command.upgrade(alembic_cfg, "head")
    alembic_command.downgrade(alembic_cfg, "base")
    alembic_command.upgrade(alembic_cfg, "head")

    app2 = create_app(cfg, sms_provider=StubSmsProvider(), auto_create_tables=False)
    with TestClient(app2) as client:
        assert client.get("/ready").status_code == 200


def test_me_validation_and_rebind_revoke_others_and_ticket_replay() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        d1 = sms_login_flow(client, stub, USER_A_PHONE, device_id="600000001")
        clk.advance(65)
        d2 = sms_login_flow(client, stub, USER_A_PHONE, device_id="600000002")
        tok1, tok2 = d1["access_token"], d2["access_token"]

        # Display name validation (too short / control char)
        assert (
            client.patch("/api/vr/me", json={"display_name": "a"}, headers=auth_headers(tok1)).status_code
            == 400
        )
        assert (
            client.put("/api/vr/me", json={"display_name": "ok\nno"}, headers=auth_headers(tok1)).status_code
            == 400
        )
        r_ob = client.put(
            "/api/vr/me",
            json={"display_name": "Studio Owner", "onboarding_done": True, "device_alias": "M3-Max"},
            headers=auth_headers(tok1),
        )
        assert r_ob.status_code == 200
        assert r_ob.json()["user"]["onboarding_done"] is True
        devs = client.get("/api/vr/me/devices", headers=auth_headers(tok1)).json()["devices"]
        cur = next(d for d in devs if d["device_id"] == "600000001")
        assert cur["alias"] == "M3-Max"

        # Rebind with revoke_others=True kills d2 and rejects ticket replay
        clk.advance(65)
        assert (
            client.post("/api/vr/auth/sms/send", json={"scene": "bind_old"}, headers=auth_headers(tok1)).status_code
            == 200
        )
        tkt = client.post(
            "/api/vr/me/phone/verify-old",
            json={"code": stub.last_code_for(USER_A_PHONE, "bind_old")},
            headers=auth_headers(tok1),
        ).json()["rebind_ticket"]

        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": USER_C_PHONE, "scene": "bind_new"},
                headers=auth_headers(tok1),
            ).status_code
            == 200
        )
        r_chg = client.post(
            "/api/vr/me/phone/change",
            json={
                "rebind_ticket": tkt,
                "new_phone": USER_C_PHONE,
                "code": stub.last_code_for(USER_C_PHONE, "bind_new"),
                "revoke_others": True,
            },
            headers=auth_headers(tok1),
        )
        assert r_chg.status_code == 200
        assert client.get("/api/vr/me", headers=auth_headers(tok2)).status_code == 401

        # Replaying the consumed rebind_ticket fails with 400 INVALID_REBIND_TICKET
        r_rep = client.post(
            "/api/vr/me/phone/change",
            json={"rebind_ticket": tkt, "new_phone": USER_B_PHONE, "code": "123456"},
            headers=auth_headers(tok1),
        )
        assert r_rep.status_code == 400
        assert r_rep.json()["error_code"] == "INVALID_REBIND_TICKET"


# ======================================================================
# 11. Security & Concurrency Regression Suite (P0-1, P1-1, P1-2, P1-3)
# ======================================================================
def test_p0_1_ab_idor_cannot_leak_other_tenant_telemetry_or_online_status() -> None:
    """P0-1: User A writing User B's online device ID into POST /api/ab receives zero telemetry PII."""
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="A-Mac")
        b = sms_login_flow(client, stub, USER_B_PHONE, device_id="222222221", device_name="B-Mac")
        tok_a = a["access_token"]

        # Both devices report sysinfo & heartbeat (User B's device is online with full PII)
        for did, host, uname, cpu, mem, ver, conns in (
            ("111111111", "A-Host", "alice", "Apple M3", "16 GB", "1.5.3", []),
            ("222222221", "B-Secret-Host", "bob_corp", "Apple M4 Max", "64 GB", "1.5.3", [7, 9]),
        ):
            assert (
                client.post(
                    "/api/sysinfo",
                    json={
                        "id": did,
                        "uuid": f"u-{did}",
                        "hostname": host,
                        "username": uname,
                        "cpu": cpu,
                        "memory": mem,
                        "version": ver,
                        "os": "macOS / 15.3",
                    },
                ).status_code
                == 200
            )
            assert (
                client.post(
                    "/api/heartbeat",
                    json={"id": did, "uuid": f"u-{did}", "conns": conns},
                ).status_code
                == 200
            )

        # User A injects User B's device ID into their own address book
        r_ab_save = client.post(
            "/api/ab",
            json={
                "data": json.dumps(
                    {
                        "tags": ["probe"],
                        "peers": [
                            {"id": "111111111", "alias": "MyOwnMac"},
                            {"id": "222222221", "alias": "ProbeTarget"},
                        ],
                    }
                )
            },
            headers=auth_headers(tok_a),
        )
        assert r_ab_save.status_code == 200

        # 1) GET /api/vr/devices: User B's device MUST have zero telemetry PII & online=False
        devs = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        by_id = {d["id"]: d for d in devs}
        assert "111111111" in by_id and by_id["111111111"]["online"] is True
        assert by_id["111111111"]["hostname"] == "A-Host"

        stolen = by_id["222222221"]
        assert stolen["bound"] is False
        assert stolen["in_address_book"] is True
        assert stolen["alias"] == "ProbeTarget"
        assert stolen["online"] is False
        assert stolen["last_heartbeat_at"] == 0
        assert stolen["active_conns"] == []
        assert stolen["hostname"] == ""
        assert stolen["username"] == ""
        assert stolen["platform"] == ""
        assert stolen["os"] == ""
        assert stolen["cpu"] == ""
        assert stolen["memory"] == ""
        assert stolen["version"] == ""

        # 2) GET /api/ab & POST /api/ab/get: zero enrichment for unbound peer 222222221,
        #    while bound peer 111111111 IS enriched
        for method in ("GET", "POST"):
            path = "/api/ab" if method == "GET" else "/api/ab/get"
            ab_resp = client.request(method, path, headers=auth_headers(tok_a))
            assert ab_resp.status_code == 200
            ab_peers = {p["id"]: p for p in json.loads(ab_resp.json()["data"])["peers"]}
            assert ab_peers["111111111"].get("hostname") == "A-Host"
            assert ab_peers["111111111"].get("username") == "alice"
            assert ab_peers["111111111"].get("platform") == "Mac OS"
            assert not ab_peers["222222221"].get("hostname")
            assert not ab_peers["222222221"].get("username")
            assert not ab_peers["222222221"].get("platform")

        # 3) POST /api/vr/devices/online: User B's ID MUST appear in `offline`
        r_on = client.post(
            "/api/vr/devices/online",
            json={"ids": ["111111111", "222222221"]},
            headers=auth_headers(tok_a),
        )
        assert r_on.status_code == 200
        assert r_on.json()["online"] == ["111111111"]
        assert r_on.json()["offline"] == ["222222221"]
        _ = clk


def test_p1_1_concurrent_multi_phone_sms_quota_and_failure_refund(tmp_path: Path) -> None:
    """P1-1: 10 concurrent distinct phones from same IP strictly obey ip_minute_limit, captcha, global cap & refund."""
    phones = [f"139001395{i:02d}" for i in range(10)]

    # Case A: ip_minute_limit=3 strictly enforced across 10 concurrent distinct phones
    async def _run_ip_minute() -> None:
        clk = MutableClock()
        stub = StubSmsProvider(time_fn=clk, send_delay_seconds=0.05)
        app, stub, _ = build_test_app(
            db_url=f"sqlite:///{tmp_path / 'p1_1_ipmin.db'}",
            clock=clk,
            sms_provider=stub,
            VR_REGISTRATION_MODE="open",
            VR_SMS_IP_MINUTE_LIMIT="3",
            VR_SMS_IP_CAPTCHA_THRESHOLD="3",
            VR_SMS_IP_DAILY_LIMIT="50",
            VR_SMS_DAILY_GLOBAL_CAP="50",
        )
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
            responses = await asyncio.gather(
                *[
                    ac.post("/api/vr/auth/sms/send", json={"phone": p, "scene": "login"})
                    for p in phones
                ]
            )
            ok = [r for r in responses if r.status_code == 200]
            limited = [
                r
                for r in responses
                if r.status_code == 429 and r.json()["error_code"] == "SMS_IP_MINUTE_LIMIT"
            ]
            assert len(ok) == 3
            assert len(limited) == 7
            assert len(stub.sent_messages) == 3

    asyncio.run(_run_ip_minute())

    # Case B: ip_captcha_threshold=3 strictly enforced across 10 concurrent distinct phones
    async def _run_captcha_threshold() -> None:
        clk = MutableClock()
        stub = StubSmsProvider(time_fn=clk, send_delay_seconds=0.05)
        app, stub, _ = build_test_app(
            db_url=f"sqlite:///{tmp_path / 'p1_1_captcha.db'}",
            clock=clk,
            sms_provider=stub,
            VR_REGISTRATION_MODE="open",
            VR_SMS_IP_MINUTE_LIMIT="50",
            VR_SMS_IP_CAPTCHA_THRESHOLD="3",
            VR_SMS_IP_DAILY_LIMIT="50",
            VR_SMS_DAILY_GLOBAL_CAP="50",
        )
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
            responses = await asyncio.gather(
                *[
                    ac.post("/api/vr/auth/sms/send", json={"phone": p, "scene": "login"})
                    for p in phones
                ]
            )
            ok = [r for r in responses if r.status_code == 200]
            cap = [
                r
                for r in responses
                if r.status_code == 428 and r.json()["error_code"] == "CAPTCHA_REQUIRED"
            ]
            assert len(ok) == 3
            assert len(cap) == 7
            assert len(stub.sent_messages) == 3

    asyncio.run(_run_captcha_threshold())

    # Case C: sms_daily_global_cap=4 strictly enforced across 10 concurrent distinct phones
    async def _run_global_cap() -> None:
        clk = MutableClock()
        stub = StubSmsProvider(time_fn=clk, send_delay_seconds=0.05)
        app, stub, _ = build_test_app(
            db_url=f"sqlite:///{tmp_path / 'p1_1_global.db'}",
            clock=clk,
            sms_provider=stub,
            VR_REGISTRATION_MODE="open",
            VR_SMS_IP_MINUTE_LIMIT="50",
            VR_SMS_IP_CAPTCHA_THRESHOLD="50",
            VR_SMS_IP_DAILY_LIMIT="50",
            VR_SMS_DAILY_GLOBAL_CAP="4",
        )
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
            responses = await asyncio.gather(
                *[
                    ac.post("/api/vr/auth/sms/send", json={"phone": p, "scene": "login"})
                    for p in phones
                ]
            )
            ok = [r for r in responses if r.status_code == 200]
            capped = [
                r
                for r in responses
                if r.status_code == 503 and r.json()["error_code"] == "SMS_BUDGET_EXCEEDED"
            ]
            assert len(ok) == 4
            assert len(capped) == 6
            assert len(stub.sent_messages) == 4

    asyncio.run(_run_global_cap())

    # Case D: Provider failure rolls back reservation (does not eat quota) AND PENDING cannot verify
    clk_d = MutableClock()
    stub_d = StubSmsProvider(time_fn=clk_d, fail_send_code="isv.BUSINESS_LIMIT_CONTROL")
    app_d, stub_d, _ = build_test_app(
        db_url=f"sqlite:///{tmp_path / 'p1_1_refund.db'}",
        clock=clk_d,
        sms_provider=stub_d,
        VR_REGISTRATION_MODE="open",
        VR_SMS_DAILY_GLOBAL_CAP="1",
    )
    with TestClient(app_d) as client:
        r_fail = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE})
        assert r_fail.status_code == 503
        # Quota was refunded, so a retry once provider recovers succeeds even with cap=1
        stub_d.fail_send_code = None
        r_ok = client.post("/api/vr/auth/sms/send", json={"phone": USER_A_PHONE})
        assert r_ok.status_code == 200

        # Direct DB check: PENDING reservation must NOT be returned by get_recent_send_out_id
        phone_hmac = compute_phone_hmac(USER_B_PHONE, TEST_TOKEN_SECRET)
        app_d.state.db.reserve_sms_send_audit(
            phone_hmac=phone_hmac,
            scene="login",
            client_ip="127.0.0.1",
            out_id="vr_pending_out_id",
        )
        assert (
            app_d.state.db.get_recent_send_out_id(
                phone_hmac=phone_hmac,
                scene="login",
                now=app_d.state.db.now(),
            )
            is None
        )


def test_p1_2_fail_closed_vr_env_in_alembic_cli_and_migration(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    """P1-2: alembic/env.py, manage_invites.py, and migrate_v1_to_v2.py fail closed on missing/invalid VR_ENV."""
    db_file = tmp_path / "env_guard.db"
    db_url = f"sqlite:///{db_file}"

    # 1) Alembic env.py fails closed when VR_ENV is unset or invalid
    alembic_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    alembic_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    alembic_cfg.set_main_option("sqlalchemy.url", db_url)

    monkeypatch.delenv("VR_ENV", raising=False)
    with pytest.raises(RuntimeError, match="VR_ENV"):
        alembic_command.upgrade(alembic_cfg, "head")

    monkeypatch.setenv("VR_ENV", "staging")
    with pytest.raises(RuntimeError, match="VR_ENV"):
        alembic_command.upgrade(alembic_cfg, "head")

    # 2) manage_invites CLI fails closed when VR_ENV / --env is missing or invalid
    monkeypatch.delenv("VR_ENV", raising=False)
    assert manage_invites_main(["--database-url", db_url, "list"]) != 0
    assert "VR_ENV" in capsys.readouterr().err

    assert manage_invites_main(["--env", "staging", "--database-url", db_url, "list"]) != 0
    assert "VR_ENV" in capsys.readouterr().err

    # Also verifies cross-env DB guard is unconditionally invoked
    assert (
        manage_invites_main(
            ["--env", "dev", "--database-url", "sqlite:///vr_prod.db", "list"]
        )
        != 0
    )
    _ = capsys.readouterr()

    # 3) migrate_v1_to_v2 fails closed when VR_ENV is missing or invalid
    v1_db = tmp_path / "dummy_v1.db"
    sqlite3.connect(v1_db).close()

    with pytest.raises(ConfigError, match="VR_ENV"):
        migrate_v1_to_v2(
            sqlite_path=v1_db,
            database_url=db_url,
            admin_phone=ADMIN_PHONE,
            token_secret=TEST_TOKEN_SECRET,
            data_encryption_key=TEST_AES_KEY_BYTES,
            vr_env="",
            dry_run=True,
        )

    with pytest.raises(ConfigError, match="VR_ENV"):
        migrate_v1_to_v2(
            sqlite_path=v1_db,
            database_url=db_url,
            admin_phone=ADMIN_PHONE,
            token_secret=TEST_TOKEN_SECRET,
            data_encryption_key=TEST_AES_KEY_BYTES,
            vr_env="staging",
            dry_run=True,
        )

    monkeypatch.delenv("VR_ENV", raising=False)
    monkeypatch.setenv("VR_DATABASE_URL", db_url)
    monkeypatch.setenv("VR_ADMIN_PHONES", ADMIN_PHONE)
    monkeypatch.setenv("VR_TOKEN_SECRET", TEST_TOKEN_SECRET)
    monkeypatch.setenv("VR_DATA_ENCRYPTION_KEY", TEST_AES_KEY_B64)
    assert migrate_v1_main(["--sqlite-path", str(v1_db), "--dry-run"]) != 0
    assert "VR_ENV" in capsys.readouterr().err


def test_p1_3_bidirectional_admin_sync_and_runtime_demotion(tmp_path: Path) -> None:
    """P1-3: Removing admin phone from VR_ADMIN_PHONES or rebinding to non-admin immediately revokes admin."""
    db_url = f"sqlite:///{tmp_path / 'admin_sync.db'}"
    clk = MutableClock()
    stub = StubSmsProvider(time_fn=clk)

    # (a) Admin logs in while ADMIN_PHONE is in VR_ADMIN_PHONES
    app1, stub, clk = build_test_app(
        db_url=db_url,
        clock=clk,
        sms_provider=stub,
        VR_ADMIN_PHONES=ADMIN_PHONE,
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app1) as client:
        login = sms_login_flow(client, stub, ADMIN_PHONE, device_id="900000001")
        admin_tok = login["access_token"]
        assert login["user"]["role"] == "admin" and login["user"]["is_admin"] is True
        assert (
            client.get("/api/vr/admin/invites", headers=auth_headers(admin_tok)).status_code == 200
        )

    # Restart create_app() with ADMIN_PHONE removed from VR_ADMIN_PHONES (same DB & token_secret)
    app2, stub2, clk = build_test_app(
        db_url=db_url,
        clock=clk,
        sms_provider=StubSmsProvider(time_fn=clk),
        VR_ADMIN_PHONES="",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app2) as client:
        # Existing token immediately sees 403 on admin endpoint & role="user", is_admin=False on /me
        assert (
            client.get("/api/vr/admin/invites", headers=auth_headers(admin_tok)).status_code == 403
        )
        me = client.get("/api/vr/me", headers=auth_headers(admin_tok)).json()["user"]
        assert me["role"] == "user"
        assert me["is_admin"] is False

        # Re-logging in bidirectionally syncs DB role="user" and max_devices=5
        clk.advance(70)
        relogin = sms_login_flow(client, stub2, ADMIN_PHONE, device_id="900000002")
        assert relogin["user"]["role"] == "user"
        assert relogin["user"]["is_admin"] is False
        assert relogin["user"]["max_devices"] == 5

    # (b) Admin rebinding phone to a non-admin phone immediately demotes role & max_devices
    db_url_b = f"sqlite:///{tmp_path / 'admin_rebind.db'}"
    clk_b = MutableClock()
    stub_b = StubSmsProvider(time_fn=clk_b)
    app_b, stub_b, clk_b = build_test_app(
        db_url=db_url_b,
        clock=clk_b,
        sms_provider=stub_b,
        VR_ADMIN_PHONES=ADMIN_PHONE,
        VR_DEFAULT_MAX_DEVICES="5",
        VR_ADMIN_MAX_DEVICES="32",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app_b) as client:
        adm = sms_login_flow(client, stub_b, ADMIN_PHONE, device_id="910000001")
        tok = adm["access_token"]
        assert adm["user"]["role"] == "admin" and adm["user"]["max_devices"] == 32
        assert client.get("/api/vr/admin/invites", headers=auth_headers(tok)).status_code == 200

        clk_b.advance(70)
        assert (
            client.post(
                "/api/vr/auth/sms/send", json={"scene": "bind_old"}, headers=auth_headers(tok)
            ).status_code
            == 200
        )
        tkt = client.post(
            "/api/vr/me/phone/verify-old",
            json={"code": stub_b.last_code_for(ADMIN_PHONE, "bind_old")},
            headers=auth_headers(tok),
        ).json()["rebind_ticket"]

        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": USER_C_PHONE, "scene": "bind_new"},
                headers=auth_headers(tok),
            ).status_code
            == 200
        )
        r_chg = client.post(
            "/api/vr/me/phone/change",
            json={
                "rebind_ticket": tkt,
                "new_phone": USER_C_PHONE,
                "code": stub_b.last_code_for(USER_C_PHONE, "bind_new"),
            },
            headers=auth_headers(tok),
        )
        assert r_chg.status_code == 200
        chg_user = r_chg.json()["user"]
        assert chg_user["role"] == "user"
        assert chg_user["is_admin"] is False
        assert chg_user["max_devices"] == 5

        assert client.get("/api/vr/admin/invites", headers=auth_headers(tok)).status_code == 403
        me_after = client.get("/api/vr/me", headers=auth_headers(tok)).json()["user"]
        assert me_after["role"] == "user"
        assert me_after["is_admin"] is False
        assert me_after["max_devices"] == 5


def test_p1_1_device_uuid_ownership_blocks_spoofed_binding_and_telemetry_hijack() -> None:
    """P1-1 (Review #2): Mismatched or missing device_uuid cannot bind/backfill or hijack another user's device_id."""
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        # Victim B's Mac reports heartbeat & sysinfo with real hardware UUID
        victim_id = "222222221"
        victim_uuid = "real-victim-hw-uuid"
        assert (
            client.post(
                "/api/heartbeat",
                json={"id": victim_id, "uuid": victim_uuid, "conns": [7]},
            ).status_code
            == 200
        )
        assert (
            client.post(
                "/api/sysinfo",
                json={
                    "id": victim_id,
                    "uuid": victim_uuid,
                    "hostname": "Victim-Corp-MBP",
                    "username": "victim_ad",
                    "os": "macOS / 15.3",
                    "cpu": "Apple M4 Max",
                    "memory": "64GB",
                },
            ).status_code
            == 200
        )

        # 1) Unauthenticated attacker CANNOT overwrite Victim B's uuid via /api/heartbeat or /api/sysinfo
        r_spoof_hb = client.post(
            "/api/heartbeat",
            json={"id": victim_id, "uuid": "attacker-uuid", "conns": []},
        )
        assert r_spoof_hb.status_code == 403
        assert r_spoof_hb.json()["error_code"] == "DEVICE_OWNERSHIP_MISMATCH"

        r_spoof_si = client.post(
            "/api/sysinfo",
            json={
                "id": victim_id,
                "uuid": "attacker-uuid",
                "hostname": "Spoofed",
                "username": "evil",
                "os": "macOS / 15.3",
            },
        )
        assert r_spoof_si.status_code == 403
        assert r_spoof_si.json()["error_code"] == "DEVICE_OWNERSHIP_MISMATCH"

        # 2) Attacker A logging in with Victim B's device_id and wrong/empty uuid MUST NOT bind or claim session.device_id
        a_spoof = sms_login_flow(
            client,
            stub,
            USER_A_PHONE,
            device_id=victim_id,
            device_uuid="attacker-uuid",
            device_name="Attacker-Mac",
        )
        tok_a = a_spoof["access_token"]
        assert a_spoof["device_bound"] is False
        assert client.get("/api/vr/me", headers=auth_headers(tok_a)).json()["current_device_id"] == ""
        assert client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"] == []
        r_on = client.post(
            "/api/vr/devices/online",
            json={"ids": [victim_id]},
            headers=auth_headers(tok_a),
        )
        assert r_on.json()["online"] == [] and r_on.json()["offline"] == [victim_id]

        # 3) Attacker A CANNOT backfill Victim B's device_id via /api/currentUser or bind via /api/vr/me/devices/bind
        assert (
            client.post(
                "/api/currentUser",
                json={"id": victim_id, "uuid": "attacker-uuid"},
                headers=auth_headers(tok_a),
            ).status_code
            == 200
        )
        assert client.get("/api/vr/me", headers=auth_headers(tok_a)).json()["current_device_id"] == ""

        r_bind_spoof = client.post(
            "/api/vr/me/devices/bind",
            json={"device_id": victim_id, "uuid": "attacker-uuid"},
            headers=auth_headers(tok_a),
        )
        assert r_bind_spoof.status_code == 403
        assert r_bind_spoof.json()["error_code"] == "DEVICE_OWNERSHIP_MISMATCH"

        # 4) Legitimate Victim B logging in with matching hardware UUID succeeds and sees own telemetry
        b_real = sms_login_flow(
            client,
            stub,
            USER_B_PHONE,
            device_id=victim_id,
            device_uuid=victim_uuid,
            device_name="Victim-MBP",
        )
        assert b_real["device_bound"] is True
        devs_b = client.get(
            "/api/vr/devices", headers=auth_headers(b_real["access_token"])
        ).json()["devices"]
        assert len(devs_b) == 1 and devs_b[0]["id"] == victim_id and devs_b[0]["online"] is True
        _ = clk


def test_p1_2_dev_sms_allowlist_fail_closed_when_sms_enabled() -> None:
    """P1-2 (Panel Review): VR_ENV=dev + VR_SMS_ENABLED=true MUST fail closed if VR_DEV_SMS_ALLOWLIST_PHONES is empty."""
    base_dev_sms_env = make_env(
        "postgresql+psycopg://vr_dev_app:pw@127.0.0.1:15432/vr_dev",
        VR_ENV="dev",
        VR_SMS_ENABLED="true",
        VR_ALIYUN_ACCESS_KEY_ID="LTAI5tTestKeyId12345",
        VR_ALIYUN_ACCESS_KEY_SECRET="TestSecretKeyValue1234567890",
        VR_ALIYUN_SMS_SIGN_NAME="速通互联验证码",
        VR_ALIYUN_SMS_TPL_LOGIN="100001",
        VR_ALIYUN_SMS_TPL_BIND="100002",
        VR_ALIYUN_SMS_TPL_VERIFY="100005",
        VR_DEV_SMS_ALLOWLIST_PHONES="",
    )
    with pytest.raises(ConfigError, match="VR_DEV_SMS_ALLOWLIST_PHONES"):
        load_settings(base_dev_sms_env)

    base_dev_sms_env["VR_DEV_SMS_ALLOWLIST_PHONES"] = USER_A_PHONE
    cfg = load_settings(base_dev_sms_env)
    assert USER_A_PHONE in cfg.dev_sms_allowlist_phones


def test_p1_1_local_otp_single_use_blocks_replay_even_if_provider_keeps_code() -> None:
    """P1-1: Once an OTP out_id has a verify_ok audit row, replaying it MUST fail locally without calling upstream."""
    from app.sms import SmsSendResult, SmsVerifyResult

    clk = MutableClock()

    class _NonPoppingProvider:
        def __init__(self) -> None:
            self.verify_calls = 0
            self.seq = 0
            self.codes: dict[tuple[str, str], str] = {}

        async def send_code(self, *, phone_digits: str, scene: str, out_id: str) -> SmsSendResult:
            self.seq += 1
            code = f"{100000 + self.seq:06d}"
            self.codes[(phone_digits, scene)] = code
            return SmsSendResult(ok=True, provider_code="OK")

        async def verify_code(
            self,
            *,
            phone_digits: str,
            code: str,
            scene: str,
            out_id: str | None = None,
        ) -> SmsVerifyResult:
            self.verify_calls += 1
            expected = self.codes.get((phone_digits, scene))
            # Intentionally does NOT pop the code (simulates upstream ValidTime window)
            if expected == code:
                return SmsVerifyResult(valid=True, provider_code="OK")
            return SmsVerifyResult(valid=False, provider_code="VERIFY_FAIL")

    provider = _NonPoppingProvider()
    app, _, _ = build_test_app(
        clock=clk,
        sms_provider=provider,  # type: ignore[arg-type]
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )

    with TestClient(app) as client:
        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": USER_A_PHONE, "scene": "login", "device_uuid": "u-replay-1"},
            ).status_code
            == 200
        )
        code1 = provider.codes[(USER_A_PHONE, "login")]

        # 1) First login succeeds & consumes out_id locally via verify_ok
        r1 = client.post(
            "/api/vr/auth/sms/login",
            json={"phone": USER_A_PHONE, "code": code1, "id": "811111111", "uuid": "u-replay-1"},
        )
        assert r1.status_code == 200
        assert provider.verify_calls == 1

        # 2) Replay of same OTP within 300s is rejected locally (400 INVALID_OTP) with ZERO upstream RPC
        r_replay = client.post(
            "/api/vr/auth/sms/login",
            json={"phone": USER_A_PHONE, "code": code1, "id": "811111111", "uuid": "u-replay-1"},
        )
        assert r_replay.status_code == 400
        assert r_replay.json()["error_code"] == "INVALID_OTP"
        assert provider.verify_calls == 1

        # 3) Resending after 60s issues a fresh out_id and logs in cleanly
        clk.advance(65)
        assert (
            client.post(
                "/api/vr/auth/sms/send",
                json={"phone": USER_A_PHONE, "scene": "login", "device_uuid": "u-replay-1"},
            ).status_code
            == 200
        )
        code2 = provider.codes[(USER_A_PHONE, "login")]
        r2 = client.post(
            "/api/vr/auth/sms/login",
            json={"phone": USER_A_PHONE, "code": code2, "id": "811111111", "uuid": "u-replay-1"},
        )
        assert r2.status_code == 200
        assert provider.verify_calls == 2


def test_aliyun_pnvs_verify_handles_isv_validate_fail_as_invalid_otp(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Aliyun PNVS SDK raises ClientException(code='isv.ValidateFail', status_code=400) on wrong OTP."""
    from alibabacloud_tea_openapi.exceptions import ClientException
    from app.sms import AliyunPnvsSmsProvider

    class _FakeClient:
        def check_sms_verify_code_with_options(self, req: Any, runtime: Any) -> Any:
            _ = (req, runtime)
            raise ClientException(status_code=400, code="isv.ValidateFail", message="验证失败")

    cfg = load_settings(
        make_env(
            "postgresql+psycopg://vr_app:pw@127.0.0.1:5432/vr_prod",
            VR_ENV="prod",
            VR_SMS_ENABLED="true",
            VR_ALIYUN_ACCESS_KEY_ID="LTAI5tTestKeyId12345",
            VR_ALIYUN_ACCESS_KEY_SECRET="TestSecretKeyValue1234567890",
            VR_ALIYUN_SMS_SIGN_NAME="速通互联验证码",
            VR_ALIYUN_SMS_TPL_LOGIN="100001",
            VR_ALIYUN_SMS_TPL_BIND="100002",
            VR_ALIYUN_SMS_TPL_VERIFY="100005",
        )
    )
    monkeypatch.setattr(AliyunPnvsSmsProvider, "_build_client", staticmethod(lambda _c, _t: _FakeClient()))
    provider = AliyunPnvsSmsProvider(cfg)
    res = asyncio.run(
        provider.verify_code(phone_digits=USER_A_PHONE, code="000000", scene="login", out_id="vr_prod_x")
    )
    assert res.valid is False
    assert res.provider_code == "isv.ValidateFail"


# ======================================================================
# 12. Release Cache & Piggyback Update Push (Auto Update V1.1 / U4)
# ======================================================================
def test_portal_url_config_validation() -> None:
    # Empty is allowed (disables release cache)
    cfg = load_settings(make_env(VR_PORTAL_URL=""))
    assert cfg.portal_url == ""

    # Prod enforces https and strips trailing slash
    cfg_ok = load_settings(make_env(VR_PORTAL_URL="https://viberemote.example.com/"))
    assert cfg_ok.portal_url == "https://viberemote.example.com"

    with pytest.raises(ConfigError, match="VR_PORTAL_URL"):
        load_settings(make_env(VR_ENV="prod", VR_PORTAL_URL="http://viberemote.example.com"))

    with pytest.raises(ConfigError, match="VR_PORTAL_URL"):
        load_settings(
            make_env(VR_ENV="prod", VR_PORTAL_URL="https://user:pass@viberemote.example.com")
        )

    with pytest.raises(ConfigError, match="VR_PORTAL_URL"):
        load_settings(
            make_env(VR_ENV="prod", VR_PORTAL_URL="https://viberemote.example.com?foo=bar")
        )


def test_release_cache_etag_304_rollback_and_devices_piggyback() -> None:
    from app.release_cache import FetchResult

    calls: list[tuple[str, str | None]] = []
    state = {
        "status": 200,
        "etag": '"etag-v15"',
        "body": json.dumps({"version": "1.5.15", "buildNumber": 83}).encode("utf-8"),
    }

    def fake_fetcher(url: str, etag: str | None) -> FetchResult:
        calls.append((url, etag))
        if etag is not None and etag == state["etag"]:
            return FetchResult(status=304, etag=etag, body=b"")
        return FetchResult(status=state["status"], etag=state["etag"], body=state["body"])

    clk = MutableClock()
    stub = StubSmsProvider(time_fn=clk)
    cfg = load_settings(
        make_env(
            VR_REGISTRATION_MODE="open",
            VR_PORTAL_URL="https://viberemote.example.com",
            VR_RELEASE_POLL_INTERVAL_SECONDS="3600",
        )
    )
    app = create_app(cfg, sms_provider=stub, release_fetcher=fake_fetcher, time_fn=clk)

    with TestClient(app) as client:
        admin = sms_login_flow(client, stub, ADMIN_PHONE, device_id="950000001")
        user = sms_login_flow(client, stub, USER_A_PHONE, device_id="950000002")
        admin_tok = admin["access_token"]
        user_tok = user["access_token"]

        # Force initial sync and verify /api/vr/devices piggybacks latest_release
        r_ref1 = client.post("/api/vr/admin/release-refresh", headers=auth_headers(admin_tok))
        assert r_ref1.status_code == 200
        assert r_ref1.json() == {
            "ok": True,
            "enabled": True,
            "latest_release": {"version": "1.5.15", "build_number": 83},
        }

        devs_body = client.get("/api/vr/devices", headers=auth_headers(user_tok)).json()
        assert devs_body["latest_release"] == {"version": "1.5.15", "build_number": 83}

        # Non-admin cannot call admin refresh endpoint
        assert (
            client.post("/api/vr/admin/release-refresh", headers=auth_headers(user_tok)).status_code
            == 403
        )

        # Second refresh sends If-None-Match and keeps cached hint on 304
        r_ref2 = client.post("/api/vr/admin/release-refresh", headers=auth_headers(admin_tok))
        assert r_ref2.status_code == 200
        assert r_ref2.json()["latest_release"] == {"version": "1.5.15", "build_number": 83}
        assert calls[-1][1] == '"etag-v15"'

        # Invalid JSON / bad semver does NOT clobber last valid hint
        state["etag"] = '"etag-bad"'
        state["body"] = json.dumps({"version": "latest", "buildNumber": 99}).encode("utf-8")
        r_ref3 = client.post("/api/vr/admin/release-refresh", headers=auth_headers(admin_tok))
        assert r_ref3.status_code == 200
        assert r_ref3.json()["latest_release"] == {"version": "1.5.15", "build_number": 83}

        # Valid new release / rollback updates hint cleanly
        state["etag"] = '"etag-v16"'
        state["body"] = json.dumps({"version": "1.5.16", "buildNumber": 84}).encode("utf-8")
        r_ref4 = client.post("/api/vr/admin/release-refresh", headers=auth_headers(admin_tok))
        assert r_ref4.status_code == 200
        assert r_ref4.json()["latest_release"] == {"version": "1.5.16", "build_number": 84}

        devs_body2 = client.get("/api/vr/devices", headers=auth_headers(user_tok)).json()
        assert devs_body2["latest_release"] == {"version": "1.5.16", "build_number": 84}


def test_devices_omits_latest_release_when_portal_url_unconfigured() -> None:
    app, stub, _ = build_test_app(VR_REGISTRATION_MODE="open", VR_PORTAL_URL="")
    with TestClient(app) as client:
        admin = sms_login_flow(client, stub, ADMIN_PHONE, device_id="960000001")
        tok = admin["access_token"]
        devs_body = client.get("/api/vr/devices", headers=auth_headers(tok)).json()
        assert "latest_release" not in devs_body

        r_ref = client.post("/api/vr/admin/release-refresh", headers=auth_headers(tok))
        assert r_ref.status_code == 200
        assert r_ref.json() == {"ok": True, "enabled": False, "latest_release": None}




