"""SQLite (WAL mode) persistence layer for VibeRemote personal API."""

from __future__ import annotations

import json
import os
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any, Callable

STALE_DEVICE_EVICTION_SECONDS = 30 * 86400
MAX_CONNECT_TICKETS_PER_USER = 64

DEFAULT_ADDRESS_BOOK: dict[str, Any] = {
    "tags": [],
    "peers": [],
    "tag_colors": "{}",
}

REQUIRED_TABLES = frozenset({"sessions", "address_book", "devices", "connect_tickets"})


class DeviceLimitExceededError(Exception):
    """Raised when device table is full and no stale unpinned device can be evicted."""


def normalize_platform(os_str: str) -> str:
    """Map RustDesk sysinfo `os` string to Flutter `kPeerPlatform*` constants."""
    raw = (os_str or "").strip()
    if not raw:
        return ""
    head = raw.split(" / ", 1)[0].strip().lower()
    lower = raw.lower()
    if head in {"macos", "mac os", "darwin"} or "macos" in lower or "mac os" in lower:
        return "Mac OS"
    if head in {"ios", "ipados"} or "ipados" in lower or head.startswith("ios"):
        return "iOS"
    if head == "windows" or "windows" in lower:
        return "Windows"
    if head == "android" or "android" in lower:
        return "Android"
    if head == "linux" or "linux" in lower:
        return "Linux"
    return ""


class Database:
    """Thread-safe single-connection SQLite WAL store."""

    def __init__(
        self,
        db_path: str,
        *,
        max_devices: int = 64,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._db_path = db_path
        self._max_devices = max_devices
        self._time_fn = time.time if time_fn is None else time_fn
        self._lock = threading.RLock()

        if db_path != ":memory:":
            parent = Path(db_path).parent
            parent.mkdir(parents=True, exist_ok=True)

        self._conn = sqlite3.connect(db_path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_db()

        if db_path != ":memory:":
            try:
                os.chmod(db_path, 0o600)
            except OSError:
                pass

    def now(self) -> int:
        return int(self._time_fn())

    def _init_db(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA journal_mode = WAL;")
            self._conn.execute("PRAGMA synchronous = NORMAL;")
            self._conn.execute("PRAGMA busy_timeout = 5000;")
            self._conn.execute("PRAGMA foreign_keys = ON;")
            self._conn.execute("PRAGMA temp_store = MEMORY;")
            with self._conn:
                self._conn.executescript(
                    """
                    CREATE TABLE IF NOT EXISTS sessions (
                        token_hash TEXT PRIMARY KEY,
                        username TEXT NOT NULL,
                        device_id TEXT NOT NULL DEFAULT '',
                        device_uuid TEXT NOT NULL DEFAULT '',
                        device_info_json TEXT NOT NULL DEFAULT '{}',
                        created_at INTEGER NOT NULL,
                        last_seen_at INTEGER NOT NULL,
                        expires_at INTEGER NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_sessions_expires_at
                        ON sessions(expires_at);

                    CREATE TABLE IF NOT EXISTS address_book (
                        username TEXT PRIMARY KEY,
                        data_json TEXT NOT NULL,
                        updated_at INTEGER NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS devices (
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
                    CREATE INDEX IF NOT EXISTS idx_devices_last_heartbeat_at
                        ON devices(last_heartbeat_at);

                    CREATE TABLE IF NOT EXISTS connect_tickets (
                        ticket_hash TEXT PRIMARY KEY,
                        username TEXT NOT NULL,
                        source_id TEXT NOT NULL,
                        target_id TEXT NOT NULL,
                        created_at INTEGER NOT NULL,
                        expires_at INTEGER NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_connect_tickets_expires_at
                        ON connect_tickets(expires_at);
                    """
                )

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def check_ready(self) -> bool:
        with self._lock:
            try:
                row = self._conn.execute("SELECT 1").fetchone()
                if row is None or row[0] != 1:
                    return False
                tables = {
                    r["name"]
                    for r in self._conn.execute(
                        "SELECT name FROM sqlite_master WHERE type = 'table'"
                    ).fetchall()
                }
                return REQUIRED_TABLES.issubset(tables)
            except sqlite3.Error:
                return False

    # ------------------------------------------------------------------
    # Sessions
    # ------------------------------------------------------------------
    def create_session(
        self,
        *,
        token_hash: str,
        username: str,
        device_id: str,
        device_uuid: str,
        device_info_json: str,
        ttl_seconds: int,
    ) -> None:
        now = self.now()
        expires_at = now + ttl_seconds
        with self._lock, self._conn:
            self._conn.execute("DELETE FROM sessions WHERE expires_at <= ?", (now,))
            self._conn.execute(
                """
                INSERT INTO sessions (
                    token_hash, username, device_id, device_uuid,
                    device_info_json, created_at, last_seen_at, expires_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    token_hash,
                    username,
                    device_id,
                    device_uuid,
                    device_info_json,
                    now,
                    now,
                    expires_at,
                ),
            )

    def get_valid_session(self, token_hash: str) -> dict[str, Any] | None:
        now = self.now()
        with self._lock:
            row = self._conn.execute(
                """
                SELECT token_hash, username, device_id, device_uuid,
                       created_at, last_seen_at, expires_at
                FROM sessions
                WHERE token_hash = ?
                """,
                (token_hash,),
            ).fetchone()
            if row is None:
                return None
            if int(row["expires_at"]) <= now:
                with self._conn:
                    self._conn.execute(
                        "DELETE FROM sessions WHERE token_hash = ?", (token_hash,)
                    )
                return None
            if now - int(row["last_seen_at"]) >= 30:
                with self._conn:
                    self._conn.execute(
                        "UPDATE sessions SET last_seen_at = ? WHERE token_hash = ?",
                        (now, token_hash),
                    )
            return dict(row)

    def delete_session(self, token_hash: str) -> bool:
        with self._lock, self._conn:
            cur = self._conn.execute(
                "DELETE FROM sessions WHERE token_hash = ?", (token_hash,)
            )
            return cur.rowcount > 0

    def backfill_session_device_id(self, token_hash: str, device_id: str) -> None:
        if not device_id:
            return
        with self._lock, self._conn:
            self._conn.execute(
                "UPDATE sessions SET device_id = ? WHERE token_hash = ? AND device_id = ''",
                (device_id, token_hash),
            )

    def has_active_session_for_device(self, username: str, device_id: str) -> bool:
        now = self.now()
        with self._lock:
            row = self._conn.execute(
                """
                SELECT 1 FROM sessions
                WHERE username = ? AND device_id = ? AND expires_at > ?
                LIMIT 1
                """,
                (username, device_id, now),
            ).fetchone()
            return row is not None

    # ------------------------------------------------------------------
    # Same-Account One-Time Connect Tickets
    # ------------------------------------------------------------------
    def create_connect_ticket(
        self,
        *,
        ticket_hash: str,
        username: str,
        source_id: str,
        target_id: str,
        ttl_seconds: int,
    ) -> None:
        now = self.now()
        expires_at = now + ttl_seconds
        with self._lock, self._conn:
            self._conn.execute(
                "DELETE FROM connect_tickets WHERE expires_at <= ?",
                (now,),
            )
            rows = self._conn.execute(
                """
                SELECT ticket_hash FROM connect_tickets
                WHERE username = ?
                ORDER BY created_at ASC
                """,
                (username,),
            ).fetchall()
            excess = len(rows) - MAX_CONNECT_TICKETS_PER_USER + 1
            if excess > 0:
                self._conn.executemany(
                    "DELETE FROM connect_tickets WHERE ticket_hash = ?",
                    [(r["ticket_hash"],) for r in rows[:excess]],
                )
            self._conn.execute(
                """
                INSERT INTO connect_tickets (
                    ticket_hash, username, source_id, target_id, created_at, expires_at
                ) VALUES (?, ?, ?, ?, ?, ?)
                """,
                (ticket_hash, username, source_id, target_id, now, expires_at),
            )

    def consume_connect_ticket(
        self,
        *,
        ticket_hash: str,
        username: str,
        source_id: str,
        target_id: str,
    ) -> bool:
        now = self.now()
        with self._lock, self._conn:
            self._conn.execute(
                "DELETE FROM connect_tickets WHERE expires_at <= ?",
                (now,),
            )
            row = self._conn.execute(
                """
                SELECT username, source_id, target_id, expires_at
                FROM connect_tickets
                WHERE ticket_hash = ?
                """,
                (ticket_hash,),
            ).fetchone()
            if row is None:
                return False
            if (
                int(row["expires_at"]) <= now
                or row["username"] != username
                or row["source_id"] != source_id
                or row["target_id"] != target_id
            ):
                return False
            cur = self._conn.execute(
                "DELETE FROM connect_tickets WHERE ticket_hash = ?",
                (ticket_hash,),
            )
            return cur.rowcount == 1

    # ------------------------------------------------------------------
    # Address Book
    # ------------------------------------------------------------------
    def get_address_book(self, username: str) -> dict[str, Any]:
        with self._lock:
            row = self._conn.execute(
                "SELECT data_json FROM address_book WHERE username = ?", (username,)
            ).fetchone()
            if row is None:
                return {
                    "tags": [],
                    "peers": [],
                    "tag_colors": "{}",
                }
            parsed = json.loads(row["data_json"])
            return {
                "tags": list(parsed.get("tags", [])),
                "peers": [dict(p) for p in parsed.get("peers", []) if isinstance(p, dict)],
                "tag_colors": parsed.get("tag_colors", "{}"),
            }

    def save_address_book(self, username: str, data_json: str) -> None:
        now = self.now()
        with self._lock, self._conn:
            self._conn.execute(
                """
                INSERT INTO address_book (username, data_json, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(username) DO UPDATE SET
                    data_json = excluded.data_json,
                    updated_at = excluded.updated_at
                """,
                (username, data_json, now),
            )

    def _address_book_peer_ids_locked(self) -> set[str]:
        peer_ids: set[str] = set()
        rows = self._conn.execute("SELECT data_json FROM address_book").fetchall()
        for row in rows:
            try:
                parsed = json.loads(row["data_json"])
            except (TypeError, ValueError):
                continue
            peers = parsed.get("peers")
            if isinstance(peers, list):
                for peer in peers:
                    if isinstance(peer, dict):
                        pid = peer.get("id")
                        if isinstance(pid, str) and pid:
                            peer_ids.add(pid)
        return peer_ids

    # ------------------------------------------------------------------
    # Devices (sysinfo + heartbeat)
    # ------------------------------------------------------------------
    def _ensure_device_slot_locked(self, device_id: str, now: int) -> None:
        existing = self._conn.execute(
            "SELECT 1 FROM devices WHERE id = ?", (device_id,)
        ).fetchone()
        if existing is not None:
            return

        ab_peer_ids = self._address_book_peer_ids_locked()
        if device_id in ab_peer_ids:
            return

        count_row = self._conn.execute("SELECT COUNT(*) AS c FROM devices").fetchone()
        current_count = int(count_row["c"]) if count_row is not None else 0
        if current_count < self._max_devices:
            return

        stale_cutoff = now - STALE_DEVICE_EVICTION_SECONDS
        candidates = self._conn.execute(
            """
            SELECT id FROM devices
            WHERE last_heartbeat_at < ? AND updated_at < ?
            ORDER BY last_heartbeat_at ASC, updated_at ASC
            """,
            (stale_cutoff, stale_cutoff),
        ).fetchall()

        to_evict = current_count - self._max_devices + 1
        evicted_ids: list[str] = []
        for cand in candidates:
            cid = str(cand["id"])
            if cid in ab_peer_ids:
                continue
            evicted_ids.append(cid)
            if len(evicted_ids) >= to_evict:
                break

        if evicted_ids:
            self._conn.executemany(
                "DELETE FROM devices WHERE id = ?",
                [(cid,) for cid in evicted_ids],
            )

        recheck = self._conn.execute("SELECT COUNT(*) AS c FROM devices").fetchone()
        if int(recheck["c"]) >= self._max_devices:
            raise DeviceLimitExceededError("Maximum device capacity reached")

    def upsert_sysinfo(
        self,
        *,
        device_id: str,
        device_uuid: str,
        version: str,
        hostname: str,
        username: str,
        cpu: str,
        memory: str,
        os_name: str,
        last_ip: str,
    ) -> None:
        now = self.now()
        platform = normalize_platform(os_name)
        with self._lock, self._conn:
            self._ensure_device_slot_locked(device_id, now)
            self._conn.execute(
                """
                INSERT INTO devices (
                    id, uuid, version, hostname, username, cpu, memory, os, platform,
                    last_ip, active_conns_json, sysinfo_reported, sysinfo_updated_at,
                    last_heartbeat_at, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '[]', 1, ?, 0, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    uuid = excluded.uuid,
                    version = excluded.version,
                    hostname = excluded.hostname,
                    username = excluded.username,
                    cpu = excluded.cpu,
                    memory = excluded.memory,
                    os = excluded.os,
                    platform = excluded.platform,
                    last_ip = excluded.last_ip,
                    sysinfo_reported = 1,
                    sysinfo_updated_at = excluded.sysinfo_updated_at,
                    updated_at = excluded.updated_at
                """,
                (
                    device_id,
                    device_uuid,
                    version,
                    hostname,
                    username,
                    cpu,
                    memory,
                    os_name,
                    platform,
                    last_ip,
                    now,
                    now,
                    now,
                ),
            )

    def upsert_heartbeat(
        self,
        *,
        device_id: str,
        device_uuid: str,
        active_conns: list[int],
        last_ip: str,
    ) -> bool:
        """Record a heartbeat and return whether sysinfo has already been reported."""
        now = self.now()
        conns_json = json.dumps(active_conns, separators=(",", ":"))
        with self._lock, self._conn:
            self._ensure_device_slot_locked(device_id, now)
            self._conn.execute(
                """
                INSERT INTO devices (
                    id, uuid, last_ip, active_conns_json,
                    sysinfo_reported, sysinfo_updated_at,
                    last_heartbeat_at, created_at, updated_at
                ) VALUES (?, ?, ?, ?, 0, 0, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    uuid = excluded.uuid,
                    last_ip = excluded.last_ip,
                    active_conns_json = excluded.active_conns_json,
                    last_heartbeat_at = excluded.last_heartbeat_at,
                    updated_at = excluded.updated_at
                """,
                (device_id, device_uuid, last_ip, conns_json, now, now, now),
            )
            row = self._conn.execute(
                "SELECT sysinfo_reported FROM devices WHERE id = ?", (device_id,)
            ).fetchone()
            return bool(row is not None and int(row["sysinfo_reported"]) == 1)

    def list_devices(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT id, uuid, version, hostname, username, cpu, memory, os,
                       platform, last_ip, active_conns_json, sysinfo_reported,
                       sysinfo_updated_at, last_heartbeat_at, created_at, updated_at
                FROM devices
                ORDER BY last_heartbeat_at DESC, id ASC
                """
            ).fetchall()
            return [self._decode_device_row(r) for r in rows]

    def get_devices_map(self) -> dict[str, dict[str, Any]]:
        return {dev["id"]: dev for dev in self.list_devices()}

    @staticmethod
    def _decode_device_row(row: sqlite3.Row) -> dict[str, Any]:
        item = dict(row)
        try:
            conns = json.loads(item.get("active_conns_json") or "[]")
            if not isinstance(conns, list):
                conns = []
        except (TypeError, ValueError):
            conns = []
        item["active_conns"] = [int(c) for c in conns if isinstance(c, int)]
        return item
