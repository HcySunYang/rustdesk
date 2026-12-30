"""Unit and integration tests for TO-2: device remote_sessions & disconnect-all API."""

from __future__ import annotations

import concurrent.futures
import json
import sqlite3
import sys
from pathlib import Path
from typing import Any

import pytest
from alembic import command as alembic_command
from alembic.config import Config as AlembicConfig
from fastapi.testclient import TestClient

API_ROOT = Path(__file__).resolve().parents[1]
if str(API_ROOT) not in sys.path:
    sys.path.insert(0, str(API_ROOT))

from app.config import load_settings  # noqa: E402
from app.db import (  # noqa: E402
    MAX_REMOTE_SESSIONS_ITEMS,
    PENDING_DISCONNECT_TTL_SECONDS,
    sanitize_remote_sessions,
)
from app.main import create_app  # noqa: E402
from app.models import Device  # noqa: E402
from app.sms import StubSmsProvider  # noqa: E402
from tests.test_api import (  # noqa: E402
    USER_A_PHONE,
    USER_B_PHONE,
    MutableClock,
    auth_headers,
    build_test_app,
    make_env,
    sms_login_flow,
)


def _sample_session(
    conn_id: int = 12,
    *,
    peer_id: str = "987654321",
    peer_name: str = "Chunyang的MacBook Air",
    platform: str = "macOS",
    privacy_mode: bool = True,
    connected_at: int = 1767100000,
) -> dict[str, Any]:
    return {
        "conn_id": conn_id,
        "peer_id": peer_id,
        "peer_name": peer_name,
        "platform": platform,
        "privacy_mode": privacy_mode,
        "connected_at": connected_at,
    }


def _report_sysinfo(client: TestClient, device_id: str, device_uuid: str, hostname: str) -> None:
    resp = client.post(
        "/api/sysinfo",
        json={
            "id": device_id,
            "uuid": device_uuid,
            "hostname": hostname,
            "username": "dev",
            "os": "macOS / 15.3",
        },
    )
    assert resp.status_code == 200 and resp.text == "SYSINFO_UPDATED"


# ======================================================================
# 1. Alembic 0003 Migration (SQLite + PostgreSQL DDL compatibility)
# ======================================================================
def test_alembic_0003_migration_defaults_downgrade_and_pg_ddl(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("VR_ENV", "dev")
    db_file = tmp_path / "alembic_0003.db"
    db_url = f"sqlite:///{db_file}"

    alembic_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    alembic_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    alembic_cfg.set_main_option("sqlalchemy.url", db_url)

    # Upgrade to 0002 and seed a pre-existing device row (zero-downtime upgrade simulation)
    alembic_command.upgrade(alembic_cfg, "0002_vip_access_passes")
    conn = sqlite3.connect(db_file)
    conn.execute(
        """
        INSERT INTO devices (
            id, uuid, version, hostname, os_username, cpu, memory, os, platform,
            last_ip, active_conns_json, sysinfo_reported, sysinfo_updated_at,
            last_heartbeat_at, created_at, updated_at
        )
        VALUES (
            '111222333', 'u-legacy', '1.5.40', 'Legacy-Mac', 'alice', 'M4', '32GB',
            'macOS / 15.3', 'Mac OS', '127.0.0.1', '[1]', 1, 1700000000,
            1700000000, 1700000000, 1700000000
        )
        """
    )
    conn.commit()
    conn.close()

    # Upgrade to head (0003_device_remote_sessions)
    alembic_command.upgrade(alembic_cfg, "head")
    conn = sqlite3.connect(db_file)
    cols = {row[1] for row in conn.execute("PRAGMA table_info(devices)").fetchall()}
    assert "remote_sessions_json" in cols
    assert "pending_disconnect_json" in cols
    row = conn.execute(
        "SELECT remote_sessions_json, pending_disconnect_json FROM devices WHERE id = '111222333'"
    ).fetchone()
    assert row == ("[]", "{}")
    conn.close()

    # App boots with auto_create_tables=False against the migrated DB
    cfg = load_settings(make_env(db_url, VR_ENV="dev"))
    app = create_app(cfg, sms_provider=StubSmsProvider(), auto_create_tables=False)
    with TestClient(app) as client:
        assert client.get("/ready").status_code == 200
        r_hb = client.post(
            "/api/heartbeat",
            json={
                "id": "111222333",
                "uuid": "u-legacy",
                "conns": [12],
                "remote_sessions": [_sample_session(12)],
            },
        )
        assert r_hb.status_code == 200
        assert r_hb.json() == {"modified_at": 0}

    # Downgrade 0003 -> 0002 preserves existing device row and drops both columns
    alembic_command.downgrade(alembic_cfg, "0002_vip_access_passes")
    conn = sqlite3.connect(db_file)
    cols_after = {row[1] for row in conn.execute("PRAGMA table_info(devices)").fetchall()}
    assert "remote_sessions_json" not in cols_after
    assert "pending_disconnect_json" not in cols_after
    legacy_row = conn.execute("SELECT id, hostname FROM devices WHERE id = '111222333'").fetchone()
    assert legacy_row == ("111222333", "Legacy-Mac")
    conn.close()

    # Re-upgrade to head cleanly
    alembic_command.upgrade(alembic_cfg, "head")

    # Verify PostgreSQL 18 offline SQL DDL generation for 0002 -> 0003 and downgrade
    pg_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    pg_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    pg_cfg.set_main_option(
        "sqlalchemy.url", "postgresql+psycopg://vr_dev_app:pw@127.0.0.1:5432/vr_dev"
    )
    _ = capsys.readouterr()
    alembic_command.upgrade(pg_cfg, "0002_vip_access_passes:0003_device_remote_sessions", sql=True)
    pg_up_sql = capsys.readouterr().out
    assert (
        "ALTER TABLE devices ADD COLUMN remote_sessions_json TEXT DEFAULT '[]' NOT NULL"
        in pg_up_sql
    )
    assert (
        "ALTER TABLE devices ADD COLUMN pending_disconnect_json TEXT DEFAULT '{}' NOT NULL"
        in pg_up_sql
    )

    alembic_command.downgrade(pg_cfg, "0003_device_remote_sessions:0002_vip_access_passes", sql=True)
    pg_down_sql = capsys.readouterr().out
    assert "ALTER TABLE devices DROP COLUMN pending_disconnect_json" in pg_down_sql
    assert "ALTER TABLE devices DROP COLUMN remote_sessions_json" in pg_down_sql


# ======================================================================
# 2. Pure Unit Tests for remote_sessions Sanitization
# ======================================================================
def test_sanitize_remote_sessions_whitelist_bounds_and_dedup() -> None:
    assert sanitize_remote_sessions("not-a-list") == []
    assert sanitize_remote_sessions(None) == []

    raw = [
        "bad-entry",
        {"peer_id": "missing-conn-id"},
        {"conn_id": True, "peer_id": "bool-rejected"},
        {"conn_id": -5, "peer_id": "neg-rejected"},
        {"conn_id": 2_147_483_648, "peer_id": "overflow-rejected"},
        {
            "conn_id": 10,
            "peer_id": "  123456789\x00\n" + "x" * 100,
            "peer_name": "\tChunyang的MacBook\x07\x7f" + "A" * 100,
            "platform": "macOS\r\n" + "P" * 50,
            "privacy_mode": True,
            "connected_at": 1767100000,
            "token": "secret-must-be-dropped",
            "ip": "10.0.0.1",
        },
        # Duplicate conn_id=10 must be ignored
        {
            "conn_id": 10,
            "peer_id": "duplicate",
            "peer_name": "Duplicate",
            "platform": "iOS",
            "privacy_mode": False,
            "connected_at": 1767100999,
        },
        # Invalid field types fall back safely
        {
            "conn_id": 11,
            "peer_id": 999,
            "peer_name": None,
            "platform": ["iOS"],
            "privacy_mode": "yes",
            "connected_at": True,
        },
    ]
    cleaned = sanitize_remote_sessions(raw)
    assert len(cleaned) == 2

    first = cleaned[0]
    assert set(first.keys()) == {
        "conn_id",
        "peer_id",
        "peer_name",
        "platform",
        "privacy_mode",
        "connected_at",
    }
    assert first["conn_id"] == 10
    assert len(first["peer_id"]) == 64
    assert "\x00" not in first["peer_id"] and "\n" not in first["peer_id"]
    assert first["peer_id"].startswith("123456789")
    assert len(first["peer_name"]) == 64
    assert first["peer_name"].startswith("Chunyang的MacBook")
    assert "\x07" not in first["peer_name"] and "\x7f" not in first["peer_name"]
    assert len(first["platform"]) == 32
    assert first["platform"].startswith("macOS")
    assert first["privacy_mode"] is True
    assert first["connected_at"] == 1767100000

    second = cleaned[1]
    assert second == {
        "conn_id": 11,
        "peer_id": "",
        "peer_name": "",
        "platform": "",
        "privacy_mode": False,
        "connected_at": 0,
    }

    # Cap at 16 valid entries
    many = [_sample_session(i + 1, peer_id=f"peer-{i + 1}") for i in range(25)]
    capped = sanitize_remote_sessions(many)
    assert len(capped) == MAX_REMOTE_SESSIONS_ITEMS == 16
    assert [s["conn_id"] for s in capped] == list(range(1, 17))


# ======================================================================
# 3. Heartbeat remote_sessions Persistence & Legacy Client Compatibility
# ======================================================================
def test_heartbeat_remote_sessions_sanitization_and_legacy_compat() -> None:
    app, stub, _clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="Mac-B")
        tok_a = a["access_token"]
        _report_sysinfo(client, "111111111", "u-111111111", "Mac-B")

        # 1) New client sends remote_sessions with extra fields + oversized strings + non-video conn 99
        r_hb1 = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-111111111",
                "conns": [12, 99],
                "remote_sessions": [
                    {
                        "conn_id": 12,
                        "peer_id": "9" * 80,
                        "peer_name": "iPhone 16 Pro\n" + "X" * 80,
                        "platform": "iOS" + "Y" * 40,
                        "privacy_mode": True,
                        "connected_at": 1767100000,
                        "secret_field": "drop-me",
                    }
                ],
            },
        )
        assert r_hb1.status_code == 200
        assert r_hb1.json() == {"modified_at": 0}

        devs = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        dev = next(d for d in devs if d["id"] == "111111111")
        assert dev["online"] is True
        assert dev["active_conns"] == [12, 99]
        assert len(dev["remote_sessions"]) == 1
        rs = dev["remote_sessions"][0]
        assert set(rs.keys()) == {
            "conn_id",
            "peer_id",
            "peer_name",
            "platform",
            "privacy_mode",
            "connected_at",
        }
        assert rs["conn_id"] == 12
        assert len(rs["peer_id"]) == 64
        assert len(rs["peer_name"]) == 64
        assert "\n" not in rs["peer_name"]
        assert len(rs["platform"]) == 32
        assert rs["privacy_mode"] is True

        # 2) Video remote session closes while FileTransfer conn 99 remains open -> remote_sessions clears immediately
        r_hb2 = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-111111111",
                "conns": [99],
                "remote_sessions": [],
            },
        )
        assert r_hb2.status_code == 200
        assert r_hb2.json() == {"modified_at": 0}
        devs2 = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        dev2 = next(d for d in devs2 if d["id"] == "111111111")
        assert dev2["active_conns"] == [99]
        assert dev2["remote_sessions"] == []

        # 3) Legacy macOS client (no remote_sessions key) sending conns: [] clears remote_sessions_json
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "111111111",
                    "uuid": "u-111111111",
                    "conns": [12],
                    "remote_sessions": [_sample_session(12)],
                },
            ).status_code
            == 200
        )
        r_legacy_empty = client.post(
            "/api/heartbeat",
            json={"id": "111111111", "uuid": "u-111111111", "conns": []},
        )
        assert r_legacy_empty.status_code == 200
        assert r_legacy_empty.json() == {"modified_at": 0}
        devs3 = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        dev3 = next(d for d in devs3 if d["id"] == "111111111")
        assert dev3["remote_sessions"] == []
        assert dev3["active_conns"] == []

        # 4) Pure legacy client (never sends remote_sessions, sends conns: [7]) stays 100% compatible
        r_legacy_active = client.post(
            "/api/heartbeat",
            json={"id": "111111111", "uuid": "u-111111111", "conns": [7]},
        )
        assert r_legacy_active.status_code == 200
        assert r_legacy_active.json() == {"modified_at": 0}
        devs4 = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        dev4 = next(d for d in devs4 if d["id"] == "111111111")
        assert dev4["active_conns"] == [7]
        assert dev4["remote_sessions"] == []

        # 5) Malformed non-list remote_sessions does not 500
        r_bad_rs = client.post(
            "/api/heartbeat",
            json={"id": "111111111", "uuid": "u-111111111", "conns": [], "remote_sessions": "bad"},
        )
        assert r_bad_rs.status_code == 200
        assert r_bad_rs.json() == {"modified_at": 0}


# ======================================================================
# 4. GET /api/vr/devices Offline Clearing & Strict Multi-Tenant Isolation
# ======================================================================
def test_vr_devices_offline_clears_sessions_and_multi_tenant_isolation() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_HEARTBEAT_TTL_SECONDS="90",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="A-Mac")
        b = sms_login_flow(client, stub, USER_B_PHONE, device_id="222222221", device_name="B-Mac")
        tok_a, tok_b = a["access_token"], b["access_token"]

        _report_sysinfo(client, "111111111", "u-111111111", "A-Mac")
        _report_sysinfo(client, "222222221", "u-222222221", "B-Mac")

        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "111111111",
                    "uuid": "u-111111111",
                    "conns": [12],
                    "remote_sessions": [_sample_session(12, peer_name="Alice-iPhone", platform="iOS")],
                },
            ).status_code
            == 200
        )
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "222222221",
                    "uuid": "u-222222221",
                    "conns": [77],
                    "remote_sessions": [
                        _sample_session(77, peer_name="Bob-Secret-iPad", platform="iPadOS")
                    ],
                },
            ).status_code
            == 200
        )

        # User A adds User B's online device to User A's address book
        assert (
            client.post(
                "/api/ab",
                json={
                    "data": json.dumps(
                        {"tags": [], "peers": [{"id": "222222221", "alias": "B-Probe"}]}
                    )
                },
                headers=auth_headers(tok_a),
            ).status_code
            == 200
        )

        # User A sees own remote_sessions, but ZERO remote_sessions / active_conns for unbound User B device
        devs_a = {
            d["id"]: d
            for d in client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        }
        assert devs_a["111111111"]["online"] is True
        assert devs_a["111111111"]["active_conns"] == [12]
        assert len(devs_a["111111111"]["remote_sessions"]) == 1
        assert devs_a["111111111"]["remote_sessions"][0]["peer_name"] == "Alice-iPhone"

        assert devs_a["222222221"]["bound"] is False
        assert devs_a["222222221"]["online"] is False
        assert devs_a["222222221"]["active_conns"] == []
        assert devs_a["222222221"]["remote_sessions"] == []

        # User B DOES see their own bound online device's remote_sessions
        devs_b = {
            d["id"]: d
            for d in client.get("/api/vr/devices", headers=auth_headers(tok_b)).json()["devices"]
        }
        assert devs_b["222222221"]["online"] is True
        assert devs_b["222222221"]["remote_sessions"][0]["peer_name"] == "Bob-Secret-iPad"

        # Advance past heartbeat TTL -> offline devices MUST return empty remote_sessions & active_conns
        clk.advance(91)
        devs_a_offline = {
            d["id"]: d
            for d in client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        }
        assert devs_a_offline["111111111"]["online"] is False
        assert devs_a_offline["111111111"]["remote_sessions"] == []
        assert devs_a_offline["111111111"]["active_conns"] == []


# ======================================================================
# 5. POST /api/vr/devices/{device_id}/disconnect-all (401/400/403/Online/Offline)
# ======================================================================
def test_disconnect_all_auth_ownership_online_and_offline() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_HEARTBEAT_TTL_SECONDS="90",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a1 = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="A-Mac1")
        clk.advance(65)
        a2 = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111112", device_name="A-Mac2")
        b1 = sms_login_flow(client, stub, USER_B_PHONE, device_id="222222221", device_name="B-Mac1")
        tok_a1 = a1["access_token"]
        _ = a2

        # 401 when unauthenticated or invalid token
        assert client.post("/api/vr/devices/111111111/disconnect-all").status_code == 401
        assert (
            client.post(
                "/api/vr/devices/111111111/disconnect-all",
                headers=auth_headers("invalid-token"),
            ).status_code
            == 401
        )

        # 400 on invalid device_id format
        r_bad_id = client.post(
            "/api/vr/devices/ab/disconnect-all", headers=auth_headers(tok_a1)
        )
        assert r_bad_id.status_code == 400
        assert r_bad_id.json()["error_code"] == "INVALID_DEVICE_ID"

        r_bad_chars = client.post(
            "/api/vr/devices/bad!id/disconnect-all", headers=auth_headers(tok_a1)
        )
        assert r_bad_chars.status_code == 400
        assert r_bad_chars.json()["error_code"] == "INVALID_DEVICE_ID"

        # Bring User B's device online with active session
        _report_sysinfo(client, "222222221", "u-222222221", "B-Mac1")
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "222222221",
                    "uuid": "u-222222221",
                    "conns": [55],
                    "remote_sessions": [_sample_session(55)],
                },
            ).status_code
            == 200
        )

        # User A puts User B's device in address book -> still 403 DEVICE_NOT_BOUND
        assert (
            client.post(
                "/api/ab",
                json={"data": json.dumps({"tags": [], "peers": [{"id": "222222221"}]})},
                headers=auth_headers(tok_a1),
            ).status_code
            == 200
        )
        r_cross = client.post(
            "/api/vr/devices/222222221/disconnect-all", headers=auth_headers(tok_a1)
        )
        assert r_cross.status_code == 403
        assert r_cross.json()["error_code"] == "DEVICE_NOT_BOUND"

        # Non-existent device -> 403 DEVICE_NOT_BOUND
        r_unknown = client.post(
            "/api/vr/devices/999888777/disconnect-all", headers=auth_headers(tok_a1)
        )
        assert r_unknown.status_code == 403
        assert r_unknown.json()["error_code"] == "DEVICE_NOT_BOUND"

        # Confirm User B's device was NOT affected by User A's rejected disconnect-all
        r_b_hb = client.post(
            "/api/heartbeat",
            json={
                "id": "222222221",
                "uuid": "u-222222221",
                "conns": [55],
                "remote_sessions": [_sample_session(55)],
            },
        )
        assert r_b_hb.status_code == 200
        assert r_b_hb.json() == {"modified_at": 0}
        _ = b1

        # Bound OFFLINE device (never heartbeated) -> idempotent 200 queued=False, online=False
        for _ in range(2):
            r_off1 = client.post(
                "/api/vr/devices/111111112/disconnect-all", headers=auth_headers(tok_a1)
            )
            assert r_off1.status_code == 200
            assert r_off1.json() == {
                "ok": True,
                "queued": False,
                "online": False,
                "session_count": 0,
            }

        # When that offline device later comes online, NO stale disconnect is delivered
        _report_sysinfo(client, "111111112", "u-111111112", "A-Mac2")
        r_first_hb = client.post(
            "/api/heartbeat",
            json={
                "id": "111111112",
                "uuid": "u-111111112",
                "conns": [20],
                "remote_sessions": [_sample_session(20)],
            },
        )
        assert r_first_hb.status_code == 200
        assert r_first_hb.json() == {"modified_at": 0}

        # Bound ONLINE device with 2 active sessions -> 200 queued=True, online=True, session_count=2
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "111111112",
                    "uuid": "u-111111112",
                    "conns": [20, 21],
                    "remote_sessions": [_sample_session(20), _sample_session(21)],
                },
            ).status_code
            == 200
        )
        r_on = client.post(
            "/api/vr/devices/111111112/disconnect-all", headers=auth_headers(tok_a1)
        )
        assert r_on.status_code == 200
        assert r_on.json() == {
            "ok": True,
            "queued": True,
            "online": True,
            "session_count": 2,
        }

        # After device goes offline (> TTL), disconnect-all returns offline idempotently
        clk.advance(95)
        r_expired_off = client.post(
            "/api/vr/devices/111111112/disconnect-all", headers=auth_headers(tok_a1)
        )
        assert r_expired_off.status_code == 200
        assert r_expired_off.json() == {
            "ok": True,
            "queued": False,
            "online": False,
            "session_count": 0,
        }

        # After unbinding device 111111112, disconnect-all returns 403 DEVICE_NOT_BOUND
        assert (
            client.delete("/api/vr/me/devices/111111112", headers=auth_headers(tok_a1)).status_code
            == 200
        )
        r_after_unbind = client.post(
            "/api/vr/devices/111111112/disconnect-all", headers=auth_headers(tok_a1)
        )
        assert r_after_unbind.status_code == 403
        assert r_after_unbind.json()["error_code"] == "DEVICE_NOT_BOUND"


# ======================================================================
# 6. Atomic Consumption, disconnect_all Merge, TTL Expiry & UUID Guard
# ======================================================================
def test_pending_disconnect_atomic_consumption_merge_ttl_and_uuid_guard() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_HEARTBEAT_TTL_SECONDS="90",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="Mac-B")
        tok_a = a["access_token"]

        # Case A: Device online without sysinfo yet -> disconnect piggybacks alongside sysinfo: 1
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "111111111",
                    "uuid": "u-111111111",
                    "conns": [8],
                    "remote_sessions": [_sample_session(8)],
                },
            ).json()
            == {"sysinfo": 1}
        )
        assert (
            client.post(
                "/api/vr/devices/111111111/disconnect-all", headers=auth_headers(tok_a)
            ).status_code
            == 200
        )
        r_with_sysinfo = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-111111111",
                "conns": [8],
                "remote_sessions": [_sample_session(8)],
            },
        )
        assert r_with_sysinfo.status_code == 200
        assert r_with_sysinfo.json() == {"sysinfo": 1, "disconnect": [8]}

        # Report sysinfo now
        _report_sysinfo(client, "111111111", "u-111111111", "Mac-B")

        # Case B: disconnect_all merges pending conn_ids ([12]) with current heartbeat remote_sessions ([15]),
        # excludes non-video conn 99, and consumes atomically (second heartbeat has no disconnect)
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "111111111",
                    "uuid": "u-111111111",
                    "conns": [12, 99],
                    "remote_sessions": [_sample_session(12)],
                },
            ).json()
            == {"modified_at": 0}
        )
        r_q = client.post(
            "/api/vr/devices/111111111/disconnect-all", headers=auth_headers(tok_a)
        )
        assert r_q.status_code == 200 and r_q.json()["queued"] is True

        # Spoofed UUID heartbeat MUST be rejected with 403 and MUST NOT consume pending_disconnect
        r_spoof = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-attacker-spoof",
                "conns": [15],
                "remote_sessions": [_sample_session(15)],
            },
        )
        assert r_spoof.status_code == 403
        assert r_spoof.json()["error_code"] == "DEVICE_OWNERSHIP_MISMATCH"

        # Real device heartbeats with conn 15 (replacing 12) + non-video conn 99 -> receives [12, 15]
        r_consume = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-111111111",
                "conns": [15, 99],
                "remote_sessions": [_sample_session(15)],
            },
        )
        assert r_consume.status_code == 200
        assert r_consume.json() == {"modified_at": 0, "disconnect": [12, 15]}

        # Next heartbeat receives NO disconnect (already atomically cleared)
        r_next = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-111111111",
                "conns": [99],
                "remote_sessions": [],
            },
        )
        assert r_next.status_code == 200
        assert r_next.json() == {"modified_at": 0}

        # Case C: TTL boundary (29s -> valid; 30s -> expired & cleared)
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "111111111",
                    "uuid": "u-111111111",
                    "conns": [30],
                    "remote_sessions": [_sample_session(30)],
                },
            ).status_code
            == 200
        )
        assert (
            client.post(
                "/api/vr/devices/111111111/disconnect-all", headers=auth_headers(tok_a)
            ).status_code
            == 200
        )
        clk.advance(PENDING_DISCONNECT_TTL_SECONDS - 1)
        r_before_exp = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-111111111",
                "conns": [30],
                "remote_sessions": [_sample_session(30)],
            },
        )
        assert r_before_exp.json() == {"modified_at": 0, "disconnect": [30]}

        # Queue again and advance exactly 30s -> expired, NOT delivered, column cleaned up to '{}'
        assert (
            client.post(
                "/api/vr/devices/111111111/disconnect-all", headers=auth_headers(tok_a)
            ).status_code
            == 200
        )
        clk.advance(PENDING_DISCONNECT_TTL_SECONDS)
        r_at_exp = client.post(
            "/api/heartbeat",
            json={
                "id": "111111111",
                "uuid": "u-111111111",
                "conns": [30],
                "remote_sessions": [_sample_session(30)],
            },
        )
        assert r_at_exp.status_code == 200
        assert r_at_exp.json() == {"modified_at": 0}

        with app.state.db._session_factory() as db_sess:
            dev_row = db_sess.get(Device, "111111111")
            assert dev_row is not None
            assert dev_row.pending_disconnect_json == "{}"


def test_concurrent_heartbeat_and_disconnect_all_no_double_delivery(tmp_path: Path) -> None:
    """Concurrent heartbeats must consume a queued disconnect-all at most once."""
    db_url = f"sqlite:///{tmp_path / 'concurrent_disconnect.db'}"
    clk = MutableClock()
    app, stub, _ = build_test_app(
        db_url=db_url,
        clock=clk,
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="Mac-B")
        tok_a = a["access_token"]
        _report_sysinfo(client, "111111111", "u-111111111", "Mac-B")
        assert (
            client.post(
                "/api/heartbeat",
                json={
                    "id": "111111111",
                    "uuid": "u-111111111",
                    "conns": [42],
                    "remote_sessions": [_sample_session(42)],
                },
            ).status_code
            == 200
        )
        assert (
            client.post(
                "/api/vr/devices/111111111/disconnect-all", headers=auth_headers(tok_a)
            ).status_code
            == 200
        )

        # Fire 6 concurrent upsert_heartbeat calls directly against the file-backed DB
        db = app.state.db

        def _hb_worker() -> list[int]:
            _has_si, disc = db.upsert_heartbeat(
                device_id="111111111",
                device_uuid="u-111111111",
                active_conns=[42],
                last_ip="127.0.0.1",
                remote_sessions=[_sample_session(42)],
            )
            return disc

        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            results = [f.result() for f in [pool.submit(_hb_worker) for _ in range(6)]]

        delivered = [r for r in results if r]
        assert delivered == [[42]], f"Expected exactly one delivery of [42], got {results}"
