"""Comprehensive unit and integration tests for VibeRemote personal API (vr/api)."""

from __future__ import annotations

import asyncio
import json
import sqlite3
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any

import httpx
import pytest
from fastapi.testclient import TestClient

API_ROOT = Path(__file__).resolve().parents[1]
if str(API_ROOT) not in sys.path:
    sys.path.insert(0, str(API_ROOT))

from app.config import ConfigError, Settings, load_settings  # noqa: E402
from app.main import create_app  # noqa: E402
from app.security import (  # noqa: E402
    hash_password_pbkdf2,
    hash_password_scrypt,
    parse_password_hash,
    resolve_client_ip,
    verify_password,
)

TEST_PASSWORD = "correct-horse-battery-staple"
TEST_TOKEN_SECRET = "0123456789abcdef0123456789abcdef0123456789abcdef"
# Fast valid PBKDF2 hash (meets >= 100,000 minimum iterations requirement)
TEST_PASSWORD_HASH = hash_password_pbkdf2(TEST_PASSWORD, iterations=100_000)


class MutableClock:
    def __init__(self, initial: float = 1_700_000_000.0) -> None:
        self.now = initial

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


def make_env(db_path: Path, **overrides: str) -> dict[str, str]:
    env = {
        "VR_API_HOST": "127.0.0.1",
        "VR_API_PORT": "8000",
        "VR_DB_PATH": str(db_path),
        "VR_ALLOW_REGISTER": "false",
        "VR_ADMIN_USERNAME": "owner",
        "VR_ADMIN_PASSWORD_HASH": TEST_PASSWORD_HASH,
        "VR_TOKEN_SECRET": TEST_TOKEN_SECRET,
        "VR_TOKEN_TTL_SECONDS": "3600",
        "VR_TRUSTED_PROXY_CIDRS": "172.32.0.0/16",
        "VR_HEARTBEAT_TTL_SECONDS": "90",
        "VR_LOG_LEVEL": "WARNING",
        "VR_MAX_DEVICES": "64",
        "VR_LOGIN_RATE_LIMIT_MAX": "10",
        "VR_LOGIN_RATE_LIMIT_WINDOW_SECONDS": "300",
    }
    env.update(overrides)
    return env


def make_settings(db_path: Path, **overrides: str) -> Settings:
    return load_settings(make_env(db_path, **overrides))


def login_helper(
    client: TestClient,
    *,
    username: str = "owner",
    password: str = TEST_PASSWORD,
    headers: dict[str, str] | None = None,
    include_content_type: bool = True,
) -> Any:
    body = json.dumps(
        {
            "username": username,
            "password": password,
            "id": "123456789",
            "uuid": "dGVzdC11dWlk",
            "autoLogin": True,
            "type": "account",
            "deviceInfo": {"os": "macOS", "type": "client", "name": "MacBook-Pro"},
        }
    )
    req_headers = dict(headers or {})
    if include_content_type:
        req_headers["Content-Type"] = "application/json"
    return client.post("/api/login", content=body, headers=req_headers)


# ----------------------------------------------------------------------
# 1. Fail-closed startup configuration validation
# ----------------------------------------------------------------------
def test_startup_fail_closed_allow_register_true(tmp_path: Path) -> None:
    for bad_value in ("true", "TRUE", "1", "yes", ""):
        with pytest.raises(ConfigError, match="VR_ALLOW_REGISTER"):
            load_settings(make_env(tmp_path / "vr.db", VR_ALLOW_REGISTER=bad_value))


def test_startup_fail_closed_placeholder_password_hash(tmp_path: Path) -> None:
    for bad_hash in ("", "<PBKDF2_OR_ARGON2_PASSWORD_HASH>", "plaintext", "pbkdf2_sha256$1000$abc$def"):
        with pytest.raises(ConfigError, match="VR_ADMIN_PASSWORD_HASH"):
            load_settings(make_env(tmp_path / "vr.db", VR_ADMIN_PASSWORD_HASH=bad_hash))


def test_startup_fail_closed_short_or_placeholder_token_secret(tmp_path: Path) -> None:
    for bad_secret in ("", "too-short-secret", "<RANDOM_64_HEX_OR_BASE64_SECRET>"):
        with pytest.raises(ConfigError, match="VR_TOKEN_SECRET"):
            load_settings(make_env(tmp_path / "vr.db", VR_TOKEN_SECRET=bad_secret))


# ----------------------------------------------------------------------
# 2. Password hashing & CLI tool
# ----------------------------------------------------------------------
def test_password_hash_pbkdf2_and_scrypt_verification() -> None:
    pbkdf2_hash = hash_password_pbkdf2("my-secret-pass", iterations=100_000)
    assert pbkdf2_hash.startswith("pbkdf2_sha256$100000$")
    assert verify_password("my-secret-pass", pbkdf2_hash) is True
    assert verify_password("wrong-pass", pbkdf2_hash) is False

    scrypt_hash = hash_password_scrypt("my-secret-pass")
    assert scrypt_hash.startswith("scrypt$16384$8$1$")
    assert verify_password("my-secret-pass", scrypt_hash) is True
    assert verify_password("wrong-pass", scrypt_hash) is False


def test_password_hash_parser_rejects_bad_formats() -> None:
    bad_hashes = [
        "",
        "md5$abc$def",
        "pbkdf2_sha256$99999$c2FsdHNhbHQ=$" + ("A" * 43) + "=",
        "pbkdf2_sha256$100000$short$notbase64!!!",
        "scrypt$1000$8$1$c2FsdHNhbHQ=$" + ("A" * 43) + "=",
        "scrypt$16385$8$1$c2FsdHNhbHQ=$" + ("A" * 43) + "=",
    ]
    for h in bad_hashes:
        with pytest.raises(ValueError):
            parse_password_hash(h)


def test_hash_password_cli_stdin_and_rejects_positional_arg() -> None:
    proc = subprocess.run(
        [sys.executable, "-m", "app.hash_password", "--stdin", "--iterations", "100000"],
        input="cli-test-password\n",
        text=True,
        capture_output=True,
        cwd=str(API_ROOT),
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    generated = proc.stdout.strip()
    assert generated.startswith("pbkdf2_sha256$100000$")
    assert verify_password("cli-test-password", generated) is True

    bad_proc = subprocess.run(
        [sys.executable, "-m", "app.hash_password", "leaked-cli-password"],
        text=True,
        capture_output=True,
        cwd=str(API_ROOT),
        check=False,
    )
    assert bad_proc.returncode != 0
    assert "Never pass passwords on the command line" in bad_proc.stderr


# ----------------------------------------------------------------------
# 3. Health, readiness, login-options, docs disabled, registration disabled
# ----------------------------------------------------------------------
def test_health_ready_login_options_docs_and_register_disabled(tmp_path: Path) -> None:
    settings = make_settings(tmp_path / "vr.db")
    app = create_app(settings)
    with TestClient(app) as client:
        assert client.get("/health").status_code == 200
        assert client.get("/health").json() == {"status": "ok"}

        assert client.get("/ready").status_code == 200
        assert client.get("/ready").json() == {"status": "ready"}

        assert client.get("/api/login-options").status_code == 200
        assert client.get("/api/login-options").json() == []

        for doc_path in ("/docs", "/redoc", "/openapi.json"):
            assert client.get(doc_path).status_code == 404

        for reg_path in ("/api/register", "/api/signup", "/api/users/register"):
            resp = client.post(reg_path, json={"username": "attacker", "password": "123"})
            assert resp.status_code == 403
            assert resp.json() == {"error": "Public registration is disabled"}


def test_ready_returns_503_when_db_unavailable(tmp_path: Path) -> None:
    settings = make_settings(tmp_path / "vr.db")
    app = create_app(settings)
    with TestClient(app) as client:
        app.state.db.close()
        resp = client.get("/ready")
        assert resp.status_code == 503
        assert resp.json() == {"status": "not_ready"}


# ----------------------------------------------------------------------
# 4. Login, brute-force rate limiting, currentUser, logout, token expiry & DB secret hygiene
# ----------------------------------------------------------------------
def test_login_auth_logout_expiry_and_no_plaintext_secrets_in_db(tmp_path: Path) -> None:
    db_path = tmp_path / "vr.db"
    clock = MutableClock(1_700_000_000.0)
    settings = make_settings(db_path, VR_TOKEN_TTL_SECONDS="120")
    app = create_app(settings, time_fn=clock)

    with TestClient(app) as client:
        # Flutter user_model.dart sends JSON body without Content-Type: application/json
        resp = login_helper(client, include_content_type=False)
        assert resp.status_code == 200
        body = resp.json()
        token = body["access_token"]
        assert isinstance(token, str) and len(token) >= 32
        assert body["type"] == "access_token"
        assert body["user"]["name"] == "owner"
        assert body["user"]["display_name"] == "owner"
        assert body["user"]["status"] == 1
        assert body["user"]["is_admin"] is True
        assert body["user"]["info"]["login_device_whitelist"] == []

        auth_headers = {"Authorization": f"Bearer {token}"}

        # currentUser succeeds with valid Bearer token
        me = client.post("/api/currentUser", json={"id": "123456789", "uuid": "abc"}, headers=auth_headers)
        assert me.status_code == 200
        assert me.json()["name"] == "owner"
        assert me.headers.get("cache-control") == "no-store"

        # Inspect SQLite directly: neither plaintext token nor plaintext password may exist
        conn = sqlite3.connect(str(db_path))
        rows = conn.execute("SELECT token_hash, username, device_info_json FROM sessions").fetchall()
        conn.close()
        assert len(rows) == 1
        assert rows[0][0] != token
        raw_db_bytes = db_path.read_bytes()
        assert token.encode("utf-8") not in raw_db_bytes
        assert TEST_PASSWORD.encode("utf-8") not in raw_db_bytes

        # Logout invalidates token immediately
        out = client.post("/api/logout", json={}, headers=auth_headers)
        assert out.status_code == 200
        assert out.json() == {}
        assert client.post("/api/currentUser", headers=auth_headers).status_code == 401
        assert client.post("/api/logout", headers=auth_headers).status_code == 401

        # Fresh login + advance clock past TTL -> 401
        resp2 = login_helper(client)
        assert resp2.status_code == 200
        token2 = resp2.json()["access_token"]
        headers2 = {"Authorization": f"Bearer {token2}"}
        assert client.post("/api/currentUser", headers=headers2).status_code == 200

        clock.advance(121)
        assert client.post("/api/currentUser", headers=headers2).status_code == 401


def test_login_wrong_credentials_and_brute_force_rate_limit(tmp_path: Path) -> None:
    clock = MutableClock(1_700_000_000.0)
    mono = MutableClock(1000.0)
    settings = make_settings(
        tmp_path / "vr.db",
        VR_LOGIN_RATE_LIMIT_MAX="3",
        VR_LOGIN_RATE_LIMIT_WINDOW_SECONDS="300",
    )
    app = create_app(settings, time_fn=clock, monotonic_fn=mono)

    with TestClient(app) as client:
        # Wrong username & wrong password both return uniform 401
        r1 = login_helper(client, username="wrong-user", password=TEST_PASSWORD)
        assert r1.status_code == 401
        assert r1.json() == {"error": "Invalid username or password"}

        r2 = login_helper(client, username="owner", password="wrong-password")
        assert r2.status_code == 401

        # Login succeeds before limit -> resets failure counter
        ok = login_helper(client)
        assert ok.status_code == 200

        # Trigger 3 consecutive failures -> 4th attempt is 429 even with correct password
        for _ in range(3):
            assert login_helper(client, password="bad").status_code == 401
        limited = login_helper(client)
        assert limited.status_code == 429
        assert "Too many login attempts" in limited.json()["error"]

        # After sliding window expires, login works again
        mono.advance(301.0)
        ok_after = login_helper(client)
        assert ok_after.status_code == 200


def test_login_supports_scrypt_hash(tmp_path: Path) -> None:
    scrypt_hash = hash_password_scrypt("scrypt-secret-pass")
    settings = make_settings(tmp_path / "vr.db", VR_ADMIN_PASSWORD_HASH=scrypt_hash)
    app = create_app(settings)
    with TestClient(app) as client:
        assert login_helper(client, password="wrong").status_code == 401
        assert login_helper(client, password="scrypt-secret-pass").status_code == 200


def test_unknown_username_still_runs_kdf(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    import app.security as sec

    called = 0
    orig_verify = sec.verify_password

    def spy_verify(password: str, stored_hash: str) -> bool:
        nonlocal called
        called += 1
        return orig_verify(password, stored_hash)

    monkeypatch.setattr(sec, "verify_password", spy_verify)
    app = create_app(make_settings(tmp_path / "vr.db"))
    with TestClient(app) as client:
        resp = login_helper(client, username="nonexistent-user", password=TEST_PASSWORD)
        assert resp.status_code == 401
        assert called == 1


def test_trusted_proxy_cidr_and_x_real_ip(tmp_path: Path) -> None:
    settings = make_settings(tmp_path / "vr.db", VR_TRUSTED_PROXY_CIDRS="172.32.0.0/16")
    # Unit check on resolver
    assert resolve_client_ip("172.32.0.5", "203.0.113.10", settings.trusted_proxy_cidrs) == "203.0.113.10"
    assert resolve_client_ip("198.51.100.7", "203.0.113.10", settings.trusted_proxy_cidrs) == "198.51.100.7"
    assert resolve_client_ip("172.32.0.5", "not-an-ip", settings.trusted_proxy_cidrs) == "172.32.0.5"

    # Integration check via TestClient with custom client address
    mono = MutableClock(500.0)
    rl_settings = make_settings(
        tmp_path / "vr_proxy.db",
        VR_TRUSTED_PROXY_CIDRS="172.32.0.0/16",
        VR_LOGIN_RATE_LIMIT_MAX="2",
    )

    # Untrusted direct client (198.51.100.7) tries to spoof X-Real-IP -> still rate-limited on direct IP
    app_untrusted = create_app(rl_settings, monotonic_fn=mono)
    with TestClient(app_untrusted, client=("198.51.100.7", 50000)) as untrusted_client:
        assert login_helper(untrusted_client, password="bad", headers={"X-Real-IP": "1.1.1.1"}).status_code == 401
        assert login_helper(untrusted_client, password="bad", headers={"X-Real-IP": "2.2.2.2"}).status_code == 401
        assert login_helper(untrusted_client, password="bad", headers={"X-Real-IP": "3.3.3.3"}).status_code == 429

    # Trusted proxy client (172.32.0.9) passes distinct real client IPs -> tracked independently
    app_trusted = create_app(rl_settings, monotonic_fn=mono)
    with TestClient(app_trusted, client=("172.32.0.9", 50001)) as trusted_client:
        assert login_helper(trusted_client, password="bad", headers={"X-Real-IP": "203.0.113.1"}).status_code == 401
        assert login_helper(trusted_client, password="bad", headers={"X-Real-IP": "203.0.113.1"}).status_code == 401
        assert login_helper(trusted_client, password="bad", headers={"X-Real-IP": "203.0.113.1"}).status_code == 429
        # Different real client behind the same trusted nginx proxy is not blocked
        assert login_helper(trusted_client, headers={"X-Real-IP": "203.0.113.2"}).status_code == 200


# ----------------------------------------------------------------------
# 5. LegacyAb address book, enrichment, validation & persistence across restart
# ----------------------------------------------------------------------
def test_address_book_legacy_mode_roundtrip_enrichment_and_restart(tmp_path: Path) -> None:
    db_path = tmp_path / "vr.db"
    settings = make_settings(db_path)
    app = create_app(settings)

    with TestClient(app) as client:
        # Unauthenticated requests -> 401
        assert client.post("/api/ab/personal").status_code == 401
        assert client.get("/api/ab").status_code == 401
        assert client.post("/api/ab/get").status_code == 401
        assert client.post("/api/ab", json={"data": "{}"}).status_code == 401

        token = login_helper(client).json()["access_token"]
        headers = {"Authorization": f"Bearer {token}"}

        # /api/ab/personal -> 404 after auth to trigger LegacyAb cleanly
        ab_personal = client.post("/api/ab/personal", headers=headers)
        assert ab_personal.status_code == 404

        # Initial empty address book MUST NOT be bare "null"
        empty_resp = client.get("/api/ab", headers=headers)
        assert empty_resp.status_code == 200
        assert empty_resp.text.lower() != "null"
        empty_json = empty_resp.json()
        assert empty_json["licensed_devices"] == 0
        assert empty_json["data"] == '{"tags":[],"peers":[],"tag_colors":"{}"}'
        assert client.post("/api/ab/get", headers=headers).json() == empty_json

        # Unauthenticated stranger device reports sysinfo -> must NOT auto-inject into /api/ab
        assert (
            client.post(
                "/api/sysinfo",
                json={
                    "id": "stranger999",
                    "uuid": "c3RyYW5nZXI=",
                    "hostname": "Stranger-PC",
                    "username": "stranger",
                    "os": "windows / 11",
                },
            ).text
            == "SYSINFO_UPDATED"
        )
        # Known device reports sysinfo for enrichment test
        assert (
            client.post(
                "/api/sysinfo",
                json={
                    "id": "100200300",
                    "uuid": "bWFjLXV1aWQ=",
                    "hostname": "Work-MacBookPro",
                    "username": "devuser",
                    "os": "macos / 15.3",
                    "cpu": "Apple M3 Max",
                    "memory": "64GB",
                    "version": "1.5.3",
                },
            ).text
            == "SYSINFO_UPDATED"
        )

        # Save address book with alias, hash, tags, tag_colors and empty hostname/username/platform
        ab_inner = {
            "tags": ["work", "mac"],
            "peers": [
                {
                    "id": "100200300",
                    "alias": "Company Mac",
                    "hash": "encrypted-peer-hash-value",
                    "username": "",
                    "hostname": "",
                    "platform": "",
                    "tags": ["work", "mac"],
                }
            ],
            "tag_colors": json.dumps({"work": 4294901760, "mac": 4278255360}),
        }
        save_resp = client.post(
            "/api/ab",
            json={"data": json.dumps(ab_inner)},
            headers=headers,
        )
        assert save_resp.status_code == 200
        assert save_resp.json() == {}

        # Read back: enriched hostname/username/platform from devices, alias/hash/tags preserved, stranger NOT injected
        read_resp = client.get("/api/ab", headers=headers)
        assert read_resp.status_code == 200
        decoded = json.loads(read_resp.json()["data"])
        assert decoded["tags"] == ["work", "mac"]
        assert json.loads(decoded["tag_colors"]) == {"work": 4294901760, "mac": 4278255360}
        assert len(decoded["peers"]) == 1
        peer = decoded["peers"][0]
        assert peer["id"] == "100200300"
        assert peer["alias"] == "Company Mac"
        assert peer["hash"] == "encrypted-peer-hash-value"
        assert peer["tags"] == ["work", "mac"]
        assert peer["hostname"] == "Work-MacBookPro"
        assert peer["username"] == "devuser"
        assert peer["platform"] == "Mac OS"

        # Invalid double-encoded JSON payloads -> 400
        for bad_payload in (
            {"data": "not-json"},
            {"data": "[]"},
            {"data": json.dumps({"tags": "not-a-list", "peers": [], "tag_colors": "{}"})},
            {"data": json.dumps({"tags": [], "peers": [{"no_id": 1}], "tag_colors": "{}"})},
            {"data": json.dumps({"tags": [], "peers": [], "tag_colors": "not-json"})},
            {"no_data_key": True},
        ):
            bad_resp = client.post("/api/ab", json=bad_payload, headers=headers)
            assert bad_resp.status_code == 400
            assert bad_resp.json() == {"error": "Invalid address book payload"}

    # Restart simulation: open a brand-new FastAPI app pointing to the same SQLite DB
    app_restarted = create_app(make_settings(db_path))
    with TestClient(app_restarted) as client2:
        headers = {"Authorization": f"Bearer {token}"}
        persisted = client2.get("/api/ab", headers=headers)
        assert persisted.status_code == 200
        decoded2 = json.loads(persisted.json()["data"])
        assert len(decoded2["peers"]) == 1
        assert decoded2["peers"][0]["alias"] == "Company Mac"
        assert decoded2["peers"][0]["hash"] == "encrypted-peer-hash-value"
        assert decoded2["tags"] == ["work", "mac"]


# ----------------------------------------------------------------------
# 6. Group compatibility endpoints
# ----------------------------------------------------------------------
def test_readonly_group_compatibility_endpoints(tmp_path: Path) -> None:
    app = create_app(make_settings(tmp_path / "vr.db"))
    with TestClient(app) as client:
        for path in ("/api/device-group/accessible", "/api/users", "/api/peers"):
            assert client.get(path).status_code == 401

        token = login_helper(client).json()["access_token"]
        headers = {"Authorization": f"Bearer {token}"}

        assert client.get("/api/device-group/accessible?current=1&pageSize=100", headers=headers).json() == {
            "total": 0,
            "data": [],
        }

        users = client.get("/api/users?current=1&pageSize=100&accessible=&status=1", headers=headers).json()
        assert users["total"] == 1
        assert users["data"][0]["name"] == "owner"

        client.post(
            "/api/sysinfo",
            json={
                "id": "555666777",
                "uuid": "dXVpZC01NTU=",
                "hostname": "Home-MacStudio",
                "username": "alice",
                "os": "macos / 15.3",
            },
        )
        peers = client.get("/api/peers?current=1&pageSize=100&accessible=&status=1", headers=headers).json()
        assert peers["total"] == 1
        assert peers["data"][0] == {
            "id": "555666777",
            "info": {"username": "alice", "os": "macos / 15.3", "device_name": "Home-MacStudio"},
            "status": 1,
            "user": "owner",
            "user_name": "owner",
            "device_group_name": "",
            "note": "",
        }


# ----------------------------------------------------------------------
# 7. Sysinfo, Heartbeat, Audit, VR_MAX_DEVICES eviction & VR_ALLOWED_DEVICE_IDS
# ----------------------------------------------------------------------
def test_sysinfo_heartbeat_audit_and_max_devices_protection(tmp_path: Path) -> None:
    clock = MutableClock(1_700_000_000.0)
    settings = make_settings(tmp_path / "vr.db", VR_MAX_DEVICES="2", VR_HEARTBEAT_TTL_SECONDS="90")
    app = create_app(settings, time_fn=clock)

    with TestClient(app) as client:
        # /api/sysinfo_ver must return plain text "1" without JSON quotes
        ver = client.post("/api/sysinfo_ver")
        assert ver.status_code == 200
        assert ver.text == "1"
        assert ver.headers["content-type"].startswith("text/plain")

        # First heartbeat before sysinfo -> prompts client to upload sysinfo
        hb1 = client.post(
            "/api/heartbeat",
            json={"id": "dev001", "uuid": "dXVpZC0x", "ver": 10503, "conns": [1, 2], "modified_at": 0},
        )
        assert hb1.status_code == 200
        assert hb1.json() == {"sysinfo": 1}

        # /api/sysinfo must return plain text SYSINFO_UPDATED without JSON quotes
        si1 = client.post(
            "/api/sysinfo",
            json={
                "id": "dev001",
                "uuid": "dXVpZC0x",
                "hostname": "Mac-1",
                "username": "u1",
                "os": "macos / 15.2",
                "version": "1.5.3",
            },
        )
        assert si1.status_code == 200
        assert si1.text == "SYSINFO_UPDATED"
        assert si1.headers["content-type"].startswith("text/plain")

        # Heartbeat after sysinfo -> {"modified_at": 0}
        hb1_after = client.post(
            "/api/heartbeat",
            json={"id": "dev001", "uuid": "dXVpZC0x", "conns": [42], "modified_at": 0},
        )
        assert hb1_after.status_code == 200
        assert hb1_after.json() == {"modified_at": 0}

        # Fill 2nd slot
        assert client.post("/api/heartbeat", json={"id": "dev002", "uuid": "dXVpZC0y"}).status_code == 200

        # 3rd new device rejected with 429 while both devices are fresh
        assert client.post("/api/heartbeat", json={"id": "dev003", "uuid": "dXVpZC0z"}).status_code == 429
        assert client.post("/api/sysinfo", json={"id": "dev003", "uuid": "dXVpZC0z"}).status_code == 429

        # Existing device update still allowed even at capacity
        assert client.post("/api/heartbeat", json={"id": "dev002", "uuid": "dXVpZC0y"}).status_code == 200

        # Device added to address book is allowed even when table is full
        token = login_helper(client).json()["access_token"]
        headers = {"Authorization": f"Bearer {token}"}
        ab_payload = {"tags": [], "peers": [{"id": "ab_pinned_1"}], "tag_colors": "{}"}
        assert client.post("/api/ab", json={"data": json.dumps(ab_payload)}, headers=headers).status_code == 200
        assert client.post("/api/heartbeat", json={"id": "ab_pinned_1", "uuid": "cGlubmVk"}).status_code == 200

        # Advance 31 days: dev001 and dev002 become stale (>30 days) and can be evicted for a new device
        clock.advance(31 * 86400)
        assert client.post("/api/heartbeat", json={"id": "dev004", "uuid": "dXVpZC00"}).status_code == 200

        # Audit endpoints silently accept and return 200 with empty body (matches RustDesk client expectation)
        audit_root = client.post("/api/audit", json={"id": "dev001", "action": "new"})
        assert audit_root.status_code == 200 and audit_root.text == ""
        audit_conn = client.post("/api/audit/conn", json={"id": "dev001", "type": 0})
        assert audit_conn.status_code == 200 and audit_conn.text == ""


def test_allowed_device_ids_whitelist(tmp_path: Path) -> None:
    settings = make_settings(tmp_path / "vr.db", VR_ALLOWED_DEVICE_IDS="allowed1,allowed2")
    app = create_app(settings)
    with TestClient(app) as client:
        assert client.post("/api/heartbeat", json={"id": "blocked1", "uuid": "dXVpZA=="}).status_code == 403
        assert client.post("/api/sysinfo", json={"id": "blocked1", "uuid": "dXVpZA=="}).status_code == 403
        assert client.post("/api/heartbeat", json={"id": "allowed1", "uuid": "dXVpZA=="}).status_code == 200


# ----------------------------------------------------------------------
# 8. VibeRemote presence endpoints (/api/vr/devices & /api/vr/devices/online)
# ----------------------------------------------------------------------
def test_vr_devices_and_online_presence_ttl(tmp_path: Path) -> None:
    clock = MutableClock(1_700_000_000.0)
    settings = make_settings(tmp_path / "vr.db", VR_HEARTBEAT_TTL_SECONDS="90")
    app = create_app(settings, time_fn=clock)

    with TestClient(app) as client:
        assert client.get("/api/vr/devices").status_code == 401
        assert client.post("/api/vr/devices/online", json={"ids": ["mac1"]}).status_code == 401

        token = login_helper(client).json()["access_token"]
        headers = {"Authorization": f"Bearer {token}"}

        # Add two devices to address book: mac1 and mac_offline
        ab_data = {
            "tags": ["office"],
            "peers": [
                {"id": "mac1", "alias": "Office Mac", "tags": ["office"]},
                {"id": "mac_offline", "alias": "Home Mac", "tags": []},
            ],
            "tag_colors": "{}",
        }
        assert client.post("/api/ab", json={"data": json.dumps(ab_data)}, headers=headers).status_code == 200

        # mac1 reports sysinfo + heartbeat; extra_dev reports heartbeat only
        assert (
            client.post(
                "/api/sysinfo",
                json={
                    "id": "mac1",
                    "uuid": "bWFjMQ==",
                    "hostname": "Office-MBP",
                    "username": "cy",
                    "os": "macos / 15.3",
                    "cpu": "Apple M3",
                    "memory": "36GB",
                    "version": "1.5.3",
                },
            ).text
            == "SYSINFO_UPDATED"
        )
        assert client.post("/api/heartbeat", json={"id": "mac1", "uuid": "bWFjMQ==", "conns": [7]}).status_code == 200
        assert client.post("/api/heartbeat", json={"id": "extra_dev", "uuid": "ZXh0cmE="}).status_code == 200

        # Within TTL (t + 89s) -> mac1 & extra_dev online, mac_offline offline
        clock.advance(89)
        devs_resp = client.get("/api/vr/devices", headers=headers)
        assert devs_resp.status_code == 200
        devs = {d["id"]: d for d in devs_resp.json()["devices"]}
        assert devs["mac1"]["online"] is True
        assert devs["mac1"]["in_address_book"] is True
        assert devs["mac1"]["alias"] == "Office Mac"
        assert devs["mac1"]["active_conns"] == [7]
        assert devs["mac1"]["platform"] == "Mac OS"
        assert devs["mac_offline"]["online"] is False
        assert devs["mac_offline"]["in_address_book"] is True
        assert devs["extra_dev"]["online"] is True
        assert devs["extra_dev"]["in_address_book"] is False

        online_resp = client.post(
            "/api/vr/devices/online",
            json={"ids": ["mac1", "mac_offline", "extra_dev", "unknown_id"]},
            headers=headers,
        )
        assert online_resp.status_code == 200
        assert online_resp.json()["online"] == ["mac1", "extra_dev"]
        assert online_resp.json()["offline"] == ["mac_offline", "unknown_id"]
        assert online_resp.json()["ttl_seconds"] == 90

        # Advance past TTL (t + 91s total) -> all offline
        clock.advance(2)
        online_expired = client.post(
            "/api/vr/devices/online",
            json={"ids": ["mac1", "extra_dev"]},
            headers=headers,
        )
        assert online_expired.status_code == 200
        assert online_expired.json()["online"] == []
        assert online_expired.json()["offline"] == ["mac1", "extra_dev"]


# ----------------------------------------------------------------------
# 9. Non-blocking login KDF & concurrent rate-limit TOCTOU serialization
# ----------------------------------------------------------------------
def test_login_kdf_offloads_off_event_loop_and_serializes_concurrent_bursts(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    import app.main as app_main

    kdf_started = threading.Event()
    release_first_kdf = threading.Event()
    active_kdf = 0
    max_concurrent_kdf = 0
    kdf_calls = 0
    kdf_thread_ids: list[int] = []
    counter_lock = threading.Lock()

    def slow_verify(
        username: str,
        password: str,
        expected_username: str,
        expected_hash: str,
    ) -> bool:
        nonlocal active_kdf, max_concurrent_kdf, kdf_calls
        with counter_lock:
            kdf_calls += 1
            call_num = kdf_calls
            active_kdf += 1
            max_concurrent_kdf = max(max_concurrent_kdf, active_kdf)
            kdf_thread_ids.append(threading.get_ident())
        kdf_started.set()
        try:
            if call_num == 1:
                assert release_first_kdf.wait(timeout=2.0)
            else:
                time.sleep(0.05)
            return False
        finally:
            with counter_lock:
                active_kdf -= 1

    monkeypatch.setattr(app_main, "verify_admin_credentials", slow_verify)

    settings = make_settings(tmp_path / "vr.db", VR_LOGIN_RATE_LIMIT_MAX="2")
    app = create_app(settings)

    async def scenario() -> None:
        loop_thread_id = threading.get_ident()
        async with app.router.lifespan_context(app):
            transport = httpx.ASGITransport(app=app, client=("198.51.100.42", 12345))
            async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
                # 1. Slow KDF in flight must run off the event-loop thread and NOT block /ready or /health
                login_task = asyncio.create_task(
                    client.post("/api/login", json={"username": "owner", "password": "wrong"})
                )
                assert await asyncio.to_thread(kdf_started.wait, 1.0)

                ready_resp, health_resp = await asyncio.gather(
                    client.get("/ready"),
                    client.get("/health"),
                )
                assert ready_resp.status_code == 200
                assert health_resp.status_code == 200
                assert not login_task.done()

                release_first_kdf.set()
                first_login = await login_task
                assert first_login.status_code == 401

                # 2. Concurrent burst from the same IP must be serialized (max 1 KDF at a time)
                #    and short-circuit cleanly once limit (2 total failures) is reached
                burst = await asyncio.gather(
                    *(
                        client.post("/api/login", json={"username": "owner", "password": f"wrong-{i}"})
                        for i in range(4)
                    )
                )
                statuses = sorted(r.status_code for r in burst)
                assert statuses == [401, 429, 429, 429]
                assert kdf_calls == 2
                assert max_concurrent_kdf == 1
                assert loop_thread_id not in kdf_thread_ids

    asyncio.run(scenario())


# ----------------------------------------------------------------------
# 10. Same-Account One-Time Connect Tickets (/api/vr/connect-ticket & verify)
# ----------------------------------------------------------------------
def test_same_account_connect_ticket_lifecycle_and_security(tmp_path: Path) -> None:
    clock = MutableClock(1_700_000_000.0)
    settings = make_settings(tmp_path / "vr.db")
    app = create_app(settings, time_fn=clock)

    with TestClient(app) as client:
        # Unauthenticated callers get 401
        assert (
            client.post(
                "/api/vr/connect-ticket",
                json={"source_id": "100000001", "target_id": "200000002"},
            ).status_code
            == 401
        )
        assert (
            client.post(
                "/api/vr/verify-ticket",
                json={"ticket": "x" * 32, "source_id": "100000001", "target_id": "200000002"},
            ).status_code
            == 401
        )

        # Log in source Mac
        src_login = client.post(
            "/api/login",
            json={
                "username": "owner",
                "password": TEST_PASSWORD,
                "id": "100000001",
                "uuid": "c3JjLXV1aWQ=",
            },
        )
        assert src_login.status_code == 200
        src_headers = {"Authorization": f"Bearer {src_login.json()['access_token']}"}

        # Target Mac NOT logged in yet -> 404 (no ticket issued)
        not_logged = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "100000001", "target_id": "200000002"},
            headers=src_headers,
        )
        assert not_logged.status_code == 404

        # Unbound session (empty device_id) MUST fail-closed on both ticket endpoints (403)
        unbound_login = client.post(
            "/api/login",
            json={"username": "owner", "password": TEST_PASSWORD},
        )
        assert unbound_login.status_code == 200
        unbound_headers = {"Authorization": f"Bearer {unbound_login.json()['access_token']}"}
        assert (
            client.post(
                "/api/vr/connect-ticket",
                json={"source_id": "100000001", "target_id": "200000002"},
                headers=unbound_headers,
            ).status_code
            == 403
        )
        assert (
            client.post(
                "/api/vr/verify-ticket",
                json={"ticket": "x" * 32, "source_id": "100000001", "target_id": "200000002"},
                headers=unbound_headers,
            ).status_code
            == 403
        )

        # Log in target Mac initially without device_id, then backfill via /api/currentUser
        dst_login = client.post(
            "/api/login",
            json={"username": "owner", "password": TEST_PASSWORD},
        )
        assert dst_login.status_code == 200
        dst_headers = {"Authorization": f"Bearer {dst_login.json()['access_token']}"}
        assert (
            client.post(
                "/api/currentUser",
                json={"id": "200000002", "uuid": "ZHN0LXV1aWQ="},
                headers=dst_headers,
            ).status_code
            == 200
        )

        # Spoofing source_id with another device's token -> 403
        spoofed_src = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "999888777", "target_id": "200000002"},
            headers=src_headers,
        )
        assert spoofed_src.status_code == 403

        # Same source and target -> 400
        same_dev = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "100000001", "target_id": "100000001"},
            headers=src_headers,
        )
        assert same_dev.status_code == 400

        # Valid same-account ticket issuance
        issued = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "100000001", "target_id": "200000002"},
            headers=src_headers,
        )
        assert issued.status_code == 200
        ticket = issued.json()["ticket"]
        assert len(ticket) >= 32
        assert issued.json()["expires_in"] == 45

        # Unbound session cannot verify another device's ticket -> 403
        assert (
            client.post(
                "/api/vr/verify-ticket",
                json={"ticket": ticket, "source_id": "100000001", "target_id": "200000002"},
                headers=unbound_headers,
            ).status_code
            == 403
        )

        # Wrong verifier device token (source tries to verify its own ticket) -> 403
        wrong_verifier = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket, "source_id": "100000001", "target_id": "200000002"},
            headers=src_headers,
        )
        assert wrong_verifier.status_code == 403

        # Wrong source_id during verification -> 403 (and ticket remains unconsumed for legit pair)
        wrong_src = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket, "source_id": "111222333", "target_id": "200000002"},
            headers=dst_headers,
        )
        assert wrong_src.status_code == 403

        # Legit target device verifies ticket -> 200 ok=True
        verified = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket, "source_id": "100000001", "target_id": "200000002"},
            headers=dst_headers,
        )
        assert verified.status_code == 200
        assert verified.json() == {"ok": True, "username": "owner"}

        # Replay of the exact same ticket -> 403 (one-time use)
        replay = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket, "source_id": "100000001", "target_id": "200000002"},
            headers=dst_headers,
        )
        assert replay.status_code == 403

        # Expiry test (> 45s TTL)
        issued2 = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "100000001", "target_id": "200000002"},
            headers=src_headers,
        )
        assert issued2.status_code == 200
        ticket2 = issued2.json()["ticket"]
        clock.advance(46)
        expired = client.post(
            "/api/vr/verify-ticket",
            json={"ticket": ticket2, "source_id": "100000001", "target_id": "200000002"},
            headers=dst_headers,
        )
        assert expired.status_code == 403

        # Target logs out -> cannot issue new tickets anymore (404)
        assert client.post("/api/logout", headers=dst_headers).status_code == 200
        after_logout = client.post(
            "/api/vr/connect-ticket",
            json={"source_id": "100000001", "target_id": "200000002"},
            headers=src_headers,
        )
        assert after_logout.status_code == 404


