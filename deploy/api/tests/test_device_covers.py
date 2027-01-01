"""Unit and integration tests for PG-1: device cover images API & Alembic 0004 migration."""

from __future__ import annotations

import hashlib
import json
import sqlite3
import sys
from pathlib import Path

import pytest
from alembic import command as alembic_command
from alembic.config import Config as AlembicConfig
from fastapi.testclient import TestClient

API_ROOT = Path(__file__).resolve().parents[1]
if str(API_ROOT) not in sys.path:
    sys.path.insert(0, str(API_ROOT))

from app.config import load_settings  # noqa: E402
from app.db import (  # noqa: E402
    MAX_DEVICE_COVER_BYTES,
    detect_cover_image_content_type,
)
from app.main import create_app  # noqa: E402
from app.models import DeviceCover  # noqa: E402
from app.sms import StubSmsProvider  # noqa: E402
from tests.test_api import (  # noqa: E402
    USER_A_PHONE,
    USER_B_PHONE,
    auth_headers,
    build_test_app,
    make_env,
    sms_login_flow,
)


def _sample_jpeg(tag: bytes = b"vibe-jpeg-1", total_size: int | None = None) -> bytes:
    header = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
    trailer = b"\xff\xd9"
    body = header + tag + trailer
    if total_size is not None:
        assert total_size >= len(header) + len(trailer)
        pad_len = total_size - len(header) - len(trailer)
        body = header + (b"\x00" * pad_len) + trailer
    return body


def _sample_png(tag: bytes = b"vibe-png-1") -> bytes:
    return b"\x89PNG\r\n\x1a\n" + tag


def _sample_webp(tag: bytes = b"vibe-webp-1") -> bytes:
    return b"RIFF\x24\x00\x00\x00WEBP" + tag


# ======================================================================
# 1. Pure Unit Tests for Magic-Byte Format Detection
# ======================================================================
def test_detect_cover_image_content_type_magic_bytes() -> None:
    assert detect_cover_image_content_type(_sample_jpeg()) == "image/jpeg"
    assert detect_cover_image_content_type(_sample_png()) == "image/png"
    assert detect_cover_image_content_type(_sample_webp()) == "image/webp"

    assert detect_cover_image_content_type(b"") is None
    assert detect_cover_image_content_type(b"GIF89a123456") is None
    assert detect_cover_image_content_type(b"<svg xmlns='http://www.w3.org/2000/svg'/>") is None
    assert detect_cover_image_content_type(b"RIFF\x00\x00\x00\x00WAVEfmt ") is None
    assert detect_cover_image_content_type(b"RIFF\x00\x00\x00") is None
    assert detect_cover_image_content_type(b"\xff\xd8") is None


# ======================================================================
# 2. Alembic 0004 Migration (SQLite + PostgreSQL 18 DDL compatibility)
# ======================================================================
def test_alembic_0004_device_covers_migration_and_pg_ddl(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("VR_ENV", "dev")
    db_file = tmp_path / "alembic_0004.db"
    db_url = f"sqlite:///{db_file}"

    alembic_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    alembic_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    alembic_cfg.set_main_option("sqlalchemy.url", db_url)

    # Upgrade to 0003 first -> device_covers absent, /ready fail-closed 503
    alembic_command.upgrade(alembic_cfg, "0003_device_remote_sessions")
    conn = sqlite3.connect(db_file)
    tables_0003 = {
        row[0]
        for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
    }
    assert "device_covers" not in tables_0003
    conn.close()

    cfg_0003 = load_settings(make_env(db_url, VR_ENV="dev"))
    app_0003 = create_app(cfg_0003, sms_provider=StubSmsProvider(), auto_create_tables=False)
    with TestClient(app_0003) as c_0003:
        assert c_0003.get("/ready").status_code == 503

    # Upgrade to head (0004_device_covers)
    alembic_command.upgrade(alembic_cfg, "head")
    conn = sqlite3.connect(db_file)
    cols = {row[1] for row in conn.execute("PRAGMA table_info(device_covers)").fetchall()}
    assert cols == {
        "device_id",
        "cover_hash",
        "cover_source",
        "content_type",
        "size_bytes",
        "image_bytes",
        "updated_at",
    }
    conn.close()

    # Boot app with auto_create_tables=False against the migrated schema
    cfg = load_settings(make_env(db_url, VR_ENV="dev"))
    app = create_app(cfg, sms_provider=StubSmsProvider(), auto_create_tables=False)
    with TestClient(app) as client:
        assert client.get("/ready").status_code == 200

    # Downgrade 0004 -> 0003 cleanly drops device_covers
    alembic_command.downgrade(alembic_cfg, "0003_device_remote_sessions")
    conn = sqlite3.connect(db_file)
    tables_after_down = {
        row[0]
        for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
    }
    assert "device_covers" not in tables_after_down
    conn.close()

    # Re-upgrade cleanly to head
    alembic_command.upgrade(alembic_cfg, "head")

    # Verify PostgreSQL 18 offline SQL DDL for 0003 -> 0004 and downgrade
    pg_cfg = AlembicConfig(str(API_ROOT / "alembic.ini"))
    pg_cfg.set_main_option("script_location", str(API_ROOT / "alembic"))
    pg_cfg.set_main_option(
        "sqlalchemy.url", "postgresql+psycopg://vr_dev_app:pw@127.0.0.1:5432/vr_dev"
    )
    _ = capsys.readouterr()
    alembic_command.upgrade(pg_cfg, "0003_device_remote_sessions:0004_device_covers", sql=True)
    pg_up_sql = capsys.readouterr().out
    assert "CREATE TABLE device_covers" in pg_up_sql
    assert "image_bytes BYTEA NOT NULL" in pg_up_sql
    assert "PRIMARY KEY (device_id)" in pg_up_sql

    alembic_command.downgrade(pg_cfg, "0004_device_covers:0003_device_remote_sessions", sql=True)
    pg_down_sql = capsys.readouterr().out
    assert "DROP TABLE device_covers" in pg_down_sql


# ======================================================================
# 3. Auth, Multi-Tenant Ownership Isolation & Format/Size Validation
# ======================================================================
def test_device_cover_auth_multi_tenant_and_validation() -> None:
    app, stub, _clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="A-Mac")
        b = sms_login_flow(client, stub, USER_B_PHONE, device_id="222222221", device_name="B-Mac")
        tok_a, tok_b = a["access_token"], b["access_token"]

        jpg_b = _sample_jpeg(b"bob-private-wallpaper")
        r_b_put = client.put(
            "/api/vr/devices/222222221/cover?source=auto",
            content=jpg_b,
            headers={**auth_headers(tok_b), "Content-Type": "image/jpeg"},
        )
        assert r_b_put.status_code == 200

        # 401 when unauthenticated or invalid token
        assert client.get("/api/vr/devices/111111111/cover").status_code == 401
        assert client.put("/api/vr/devices/111111111/cover", content=_sample_jpeg()).status_code == 401
        assert client.delete("/api/vr/devices/111111111/cover").status_code == 401
        assert (
            client.get(
                "/api/vr/devices/111111111/cover",
                headers=auth_headers("bogus-token"),
            ).status_code
            == 401
        )

        # 400 on malformed device_id or invalid source
        assert (
            client.get("/api/vr/devices/ab/cover", headers=auth_headers(tok_a)).status_code == 400
        )
        assert (
            client.put(
                "/api/vr/devices/bad!id/cover",
                content=_sample_jpeg(),
                headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
            ).status_code
            == 400
        )
        r_bad_src = client.put(
            "/api/vr/devices/111111111/cover?source=screenshot",
            content=_sample_jpeg(),
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_bad_src.status_code == 400
        assert r_bad_src.json()["error_code"] == "INVALID_COVER_SOURCE"

        # User A adds User B's device to User A's address book -> STILL strictly isolated!
        assert (
            client.post(
                "/api/ab",
                json={"data": json.dumps({"tags": [], "peers": [{"id": "222222221"}]})},
                headers=auth_headers(tok_a),
            ).status_code
            == 200
        )
        devs_a = {
            d["id"]: d
            for d in client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        }
        assert devs_a["222222221"]["bound"] is False
        assert devs_a["222222221"]["cover_hash"] == ""
        assert devs_a["222222221"]["cover_source"] == ""
        assert devs_a["222222221"]["cover_updated_at"] == 0

        # Cross-tenant PUT / GET / DELETE MUST be 403 DEVICE_NOT_BOUND
        for method in ("GET", "PUT", "DELETE"):
            resp = client.request(
                method,
                "/api/vr/devices/222222221/cover",
                content=_sample_jpeg() if method == "PUT" else None,
                headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
            )
            assert resp.status_code == 403
            assert resp.json()["error_code"] == "DEVICE_NOT_BOUND"

        # Unknown device also returns 403 DEVICE_NOT_BOUND (anti-enumeration)
        assert (
            client.get("/api/vr/devices/999888777/cover", headers=auth_headers(tok_a)).status_code
            == 403
        )

        # Empty body -> 400
        r_empty = client.put(
            "/api/vr/devices/111111111/cover",
            content=b"",
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_empty.status_code == 400
        assert r_empty.json()["error_code"] == "EMPTY_COVER_IMAGE"

        # Unsupported Content-Type -> 400
        r_ct = client.put(
            "/api/vr/devices/111111111/cover",
            content=_sample_jpeg(),
            headers={**auth_headers(tok_a), "Content-Type": "image/svg+xml"},
        )
        assert r_ct.status_code == 400
        assert r_ct.json()["error_code"] == "UNSUPPORTED_COVER_FORMAT"

        # Invalid magic bytes claiming image/jpeg -> 400
        r_magic = client.put(
            "/api/vr/devices/111111111/cover",
            content=b"not-a-real-image-payload",
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_magic.status_code == 400
        assert r_magic.json()["error_code"] == "INVALID_COVER_IMAGE"

        # Content-Type mismatch (PNG bytes declared as image/jpeg) -> 400
        r_mismatch = client.put(
            "/api/vr/devices/111111111/cover",
            content=_sample_png(),
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_mismatch.status_code == 400
        assert r_mismatch.json()["error_code"] == "COVER_CONTENT_TYPE_MISMATCH"

        # Oversized payload (> 128 KiB) -> 413 COVER_IMAGE_TOO_LARGE
        oversized = _sample_jpeg(total_size=MAX_DEVICE_COVER_BYTES + 1)
        r_big = client.put(
            "/api/vr/devices/111111111/cover",
            content=oversized,
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_big.status_code == 413
        assert r_big.json()["error_code"] == "COVER_IMAGE_TOO_LARGE"

        # Exact 128 KiB boundary -> 200 OK
        exact_max = _sample_jpeg(total_size=MAX_DEVICE_COVER_BYTES)
        r_exact = client.put(
            "/api/vr/devices/111111111/cover",
            content=exact_max,
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_exact.status_code == 200
        assert r_exact.json()["status"] == "ok"
        assert r_exact.json()["cover_hash"] == hashlib.sha256(exact_max).hexdigest()


# ======================================================================
# 4. Priority Rules (auto vs custom), Formats, ETag 304, /api/vr/devices & DELETE
# ======================================================================
def test_device_cover_lifecycle_priority_etag_and_delete() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_HEARTBEAT_TTL_SECONDS="90",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        a = sms_login_flow(client, stub, USER_A_PHONE, device_id="111111111", device_name="Mac-Pro")
        tok_a = a["access_token"]

        # Initially 404 on GET cover and empty metadata in /api/vr/devices
        r_missing = client.get("/api/vr/devices/111111111/cover", headers=auth_headers(tok_a))
        assert r_missing.status_code == 404
        assert r_missing.json()["error_code"] == "COVER_NOT_FOUND"

        devs0 = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        d0 = next(d for d in devs0 if d["id"] == "111111111")
        assert d0["cover_hash"] == ""
        assert d0["cover_source"] == ""
        assert d0["cover_updated_at"] == 0
        assert "image_bytes" not in d0

        # 1) Upload auto JPEG cover
        auto_jpg_1 = _sample_jpeg(b"sequoia-wallpaper-1")
        auto_hash_1 = hashlib.sha256(auto_jpg_1).hexdigest()
        r_auto_1 = client.put(
            "/api/vr/devices/111111111/cover?source=auto",
            content=auto_jpg_1,
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_auto_1.status_code == 200
        body_1 = r_auto_1.json()
        assert body_1["status"] == "ok"
        assert body_1["cover_hash"] == auto_hash_1
        assert body_1["cover_source"] == "auto"
        assert body_1["updated_at"] > 0

        # /api/vr/devices reflects lightweight metadata (even while offline!)
        devs1 = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        d1 = next(d for d in devs1 if d["id"] == "111111111")
        assert d1["online"] is False
        assert d1["cover_hash"] == auto_hash_1
        assert d1["cover_source"] == "auto"
        assert d1["cover_updated_at"] == body_1["updated_at"]
        assert "image_bytes" not in d1

        # GET cover returns exact binary + ETag + Cache-Control
        r_get_1 = client.get("/api/vr/devices/111111111/cover", headers=auth_headers(tok_a))
        assert r_get_1.status_code == 200
        assert r_get_1.content == auto_jpg_1
        assert r_get_1.headers["content-type"] == "image/jpeg"
        assert r_get_1.headers["etag"] == f'"{auto_hash_1}"'
        assert r_get_1.headers["cache-control"] == "private, max-age=86400"

        # If-None-Match exact / weak / multi-tag -> 304 Not Modified with empty body
        for inm in (
            f'"{auto_hash_1}"',
            f'W/"{auto_hash_1}"',
            f'"other-etag", "{auto_hash_1}"',
            "*",
        ):
            r_304 = client.get(
                "/api/vr/devices/111111111/cover",
                headers={**auth_headers(tok_a), "If-None-Match": inm},
            )
            assert r_304.status_code == 304
            assert r_304.content == b""
            assert r_304.headers["etag"] == f'"{auto_hash_1}"'

        # Mismatched If-None-Match -> 200 with full bytes
        r_miss_etag = client.get(
            "/api/vr/devices/111111111/cover",
            headers={**auth_headers(tok_a), "If-None-Match": '"stale-hash"'},
        )
        assert r_miss_etag.status_code == 200
        assert r_miss_etag.content == auto_jpg_1

        # 2) Auto can update auto (also test WebP format)
        clk.advance(10)
        auto_webp_2 = _sample_webp(b"wallpaper-webp-2")
        auto_hash_2 = hashlib.sha256(auto_webp_2).hexdigest()
        r_auto_2 = client.put(
            "/api/vr/devices/111111111/cover",
            content=auto_webp_2,
            headers={**auth_headers(tok_a), "Content-Type": "image/webp"},
        )
        assert r_auto_2.status_code == 200
        assert r_auto_2.json()["cover_hash"] == auto_hash_2
        assert r_auto_2.json()["cover_source"] == "auto"

        # 3) Custom overwrites auto (also test PNG format)
        clk.advance(10)
        custom_png = _sample_png(b"user-custom-cover")
        custom_hash = hashlib.sha256(custom_png).hexdigest()
        r_custom = client.put(
            "/api/vr/devices/111111111/cover?source=custom",
            content=custom_png,
            headers={**auth_headers(tok_a), "Content-Type": "image/png"},
        )
        assert r_custom.status_code == 200
        assert r_custom.json()["status"] == "ok"
        assert r_custom.json()["cover_hash"] == custom_hash
        assert r_custom.json()["cover_source"] == "custom"

        # 4) Incoming auto MUST NOT overwrite existing custom!
        clk.advance(10)
        r_auto_blocked = client.put(
            "/api/vr/devices/111111111/cover?source=auto",
            content=_sample_jpeg(b"new-auto-must-not-win"),
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_auto_blocked.status_code == 200
        assert r_auto_blocked.json() == {
            "status": "skipped_custom_preserved",
            "cover_hash": custom_hash,
        }

        # Verify custom cover is completely untouched
        r_get_custom = client.get("/api/vr/devices/111111111/cover", headers=auth_headers(tok_a))
        assert r_get_custom.status_code == 200
        assert r_get_custom.headers["content-type"] == "image/png"
        assert r_get_custom.content == custom_png

        # 5) Custom CAN overwrite custom
        clk.advance(10)
        custom_jpg_2 = _sample_jpeg(b"user-custom-cover-2")
        custom_hash_2 = hashlib.sha256(custom_jpg_2).hexdigest()
        r_custom_2 = client.put(
            "/api/vr/devices/111111111/cover?source=custom",
            content=custom_jpg_2,
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_custom_2.status_code == 200
        assert r_custom_2.json()["cover_hash"] == custom_hash_2
        assert r_custom_2.json()["cover_source"] == "custom"

        # 6) DELETE clears custom cover (and is idempotent), restoring auto eligibility
        r_del = client.delete("/api/vr/devices/111111111/cover", headers=auth_headers(tok_a))
        assert r_del.status_code == 200
        assert r_del.json() == {"status": "deleted"}

        r_del_again = client.delete("/api/vr/devices/111111111/cover", headers=auth_headers(tok_a))
        assert r_del_again.status_code == 200
        assert r_del_again.json() == {"status": "deleted"}

        assert (
            client.get("/api/vr/devices/111111111/cover", headers=auth_headers(tok_a)).status_code
            == 404
        )
        devs_after_del = client.get("/api/vr/devices", headers=auth_headers(tok_a)).json()["devices"]
        d_del = next(d for d in devs_after_del if d["id"] == "111111111")
        assert d_del["cover_hash"] == ""
        assert d_del["cover_source"] == ""
        assert d_del["cover_updated_at"] == 0

        # Auto upload succeeds again after custom deletion
        r_auto_restored = client.put(
            "/api/vr/devices/111111111/cover?source=auto",
            content=auto_jpg_1,
            headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
        )
        assert r_auto_restored.status_code == 200
        assert r_auto_restored.json()["status"] == "ok"
        assert r_auto_restored.json()["cover_source"] == "auto"

        # 7) Unbinding the device cleans up the orphan cover row and blocks future access
        clk.advance(65)
        a2 = sms_login_flow(
            client, stub, USER_A_PHONE, device_id="111111112", device_name="Mac-Controller"
        )
        tok_a2 = a2["access_token"]
        assert (
            client.delete("/api/vr/me/devices/111111111", headers=auth_headers(tok_a2)).status_code
            == 200
        )
        assert (
            client.get("/api/vr/devices/111111111/cover", headers=auth_headers(tok_a2)).status_code
            == 403
        )
        with app.state.db._session_factory() as db_sess:
            assert db_sess.get(DeviceCover, "111111111") is None


# ======================================================================
# 5. Account Deletion Orphan Cover Cleanup & Cross-Account Isolation (P1-1)
# ======================================================================
def test_account_deletion_cleans_orphan_covers_and_preserves_shared_device_cover() -> None:
    app, stub, clk = build_test_app(
        VR_REGISTRATION_MODE="open",
        VR_SMS_IP_MINUTE_LIMIT="50",
        VR_SMS_IP_DAILY_LIMIT="50",
        VR_SMS_IP_CAPTCHA_THRESHOLD="50",
    )
    with TestClient(app) as client:
        # User A binds solo device 333333331 and shared device 333333332
        a1 = sms_login_flow(
            client,
            stub,
            USER_A_PHONE,
            device_id="333333331",
            device_uuid="u-solo-mac",
            device_name="Solo-Mac",
        )
        clk.advance(65)
        a2 = sms_login_flow(
            client,
            stub,
            USER_A_PHONE,
            device_id="333333332",
            device_uuid="u-shared-mac",
            device_name="Shared-Mac",
        )
        # User B also binds shared device 333333332 (same hardware uuid)
        b1 = sms_login_flow(
            client,
            stub,
            USER_B_PHONE,
            device_id="333333332",
            device_uuid="u-shared-mac",
            device_name="Shared-Mac",
        )
        tok_a = a1["access_token"]
        tok_b = b1["access_token"]
        _ = a2

        # User A uploads private custom covers for both devices
        private_a = _sample_jpeg(b"alice-private-custom-cover")
        shared_cover = _sample_jpeg(b"shared-mac-cover")
        assert (
            client.put(
                "/api/vr/devices/333333331/cover?source=custom",
                content=private_a,
                headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
            ).status_code
            == 200
        )
        assert (
            client.put(
                "/api/vr/devices/333333332/cover?source=custom",
                content=shared_cover,
                headers={**auth_headers(tok_a), "Content-Type": "image/jpeg"},
            ).status_code
            == 200
        )

        # User A deletes their account via POST /api/vr/me/delete
        clk.advance(65)
        r_send = client.post(
            "/api/vr/auth/sms/send",
            json={"phone": USER_A_PHONE, "scene": "delete_account"},
            headers=auth_headers(tok_a),
        )
        assert r_send.status_code == 200
        del_code = stub.last_code_for(USER_A_PHONE, "delete_account")
        assert del_code is not None
        r_del = client.post(
            "/api/vr/me/delete",
            json={"code": del_code, "confirm": "DELETE"},
            headers=auth_headers(tok_a),
        )
        assert r_del.status_code == 200

        # Orphan cover for solo device 333333331 MUST be removed; shared 333333332 MUST remain
        with app.state.db._session_factory() as db_sess:
            assert db_sess.get(DeviceCover, "333333331") is None
            assert db_sess.get(DeviceCover, "333333332") is not None

        # User B still sees shared device 333333332's cover intact
        r_b_shared = client.get("/api/vr/devices/333333332/cover", headers=auth_headers(tok_b))
        assert r_b_shared.status_code == 200
        assert r_b_shared.content == shared_cover

        # User B later logs in on the former User A Mac (333333331) -> ZERO leakage & auto upload works!
        clk.advance(65)
        b2 = sms_login_flow(
            client,
            stub,
            USER_B_PHONE,
            device_id="333333331",
            device_uuid="u-solo-mac",
            device_name="B-Took-Over-Mac",
        )
        tok_b2 = b2["access_token"]
        devs_b = {
            d["id"]: d
            for d in client.get("/api/vr/devices", headers=auth_headers(tok_b2)).json()["devices"]
        }
        assert devs_b["333333331"]["cover_hash"] == ""
        assert devs_b["333333331"]["cover_source"] == ""
        assert (
            client.get("/api/vr/devices/333333331/cover", headers=auth_headers(tok_b2)).status_code
            == 404
        )
        bob_auto = _sample_jpeg(b"bob-fresh-auto-wallpaper")
        r_bob_auto = client.put(
            "/api/vr/devices/333333331/cover?source=auto",
            content=bob_auto,
            headers={**auth_headers(tok_b2), "Content-Type": "image/jpeg"},
        )
        assert r_bob_auto.status_code == 200
        assert r_bob_auto.json()["status"] == "ok"
        assert r_bob_auto.json()["cover_source"] == "auto"

