"""Lightweight in-memory release hint cache for piggyback update notifications.

Polls the static portal's `/releases/latest.json` at most once per interval
(default 60s) using conditional `If-None-Match` (ETag) requests so `vr/api`
can piggyback a tiny `latest_release` signal onto `GET /api/vr/devices`
responses with zero extra client requests, zero DB writes, and <1 KiB RAM.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from typing import Any, Callable

logger = logging.getLogger("vr.api.release_cache")

SEMVER_RE = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$")
MAX_MANIFEST_BYTES = 65_536
FETCH_TIMEOUT_SECONDS = 5.0
USER_AGENT = "VibeRemote-API-ReleaseSync/1.1"


@dataclass(frozen=True)
class ReleaseHint:
    version: str
    build_number: int

    def to_dict(self) -> dict[str, Any]:
        return {
            "version": self.version,
            "build_number": self.build_number,
        }


@dataclass(frozen=True)
class FetchResult:
    status: int
    etag: str | None = None
    body: bytes = b""


ReleaseFetcher = Callable[[str, str | None], FetchResult]


def parse_release_hint(payload: Any) -> ReleaseHint | None:
    if not isinstance(payload, dict):
        return None
    raw_version = payload.get("version")
    if not isinstance(raw_version, str):
        return None
    version = raw_version.strip()
    if not SEMVER_RE.fullmatch(version):
        return None

    raw_build = payload.get("buildNumber", payload.get("build_number", 0))
    if isinstance(raw_build, bool) or not isinstance(raw_build, int) or raw_build < 0:
        return None

    return ReleaseHint(version=version, build_number=raw_build)


class _StrictSameOriginRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Rejects redirects that change scheme, host, or port."""

    def __init__(self, allowed_scheme: str, allowed_host: str, allowed_port: int | None) -> None:
        super().__init__()
        self._allowed_scheme = allowed_scheme.lower()
        self._allowed_host = allowed_host.lower()
        self._allowed_port = allowed_port

    def redirect_request(self, req, fp, code, msg, headers, newurl):  # type: ignore[override]
        parsed = urllib.parse.urlparse(newurl)
        scheme = parsed.scheme.lower()
        host = (parsed.hostname or "").lower()
        port = parsed.port or (443 if scheme == "https" else 80 if scheme == "http" else None)
        if (
            scheme != self._allowed_scheme
            or host != self._allowed_host
            or port != self._allowed_port
            or parsed.username is not None
            or parsed.password is not None
        ):
            raise urllib.error.URLError("Cross-origin redirect rejected")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _default_fetch_manifest(manifest_url: str, etag: str | None) -> FetchResult:
    parsed = urllib.parse.urlparse(manifest_url)
    scheme = parsed.scheme.lower()
    host = (parsed.hostname or "").lower()
    port = parsed.port or (443 if scheme == "https" else 80 if scheme == "http" else None)

    opener = urllib.request.build_opener(
        _StrictSameOriginRedirectHandler(scheme, host, port)
    )
    headers = {
        "Accept": "application/json",
        "User-Agent": USER_AGENT,
    }
    if etag:
        headers["If-None-Match"] = etag

    req = urllib.request.Request(manifest_url, headers=headers, method="GET")
    try:
        with opener.open(req, timeout=FETCH_TIMEOUT_SECONDS) as resp:
            status = int(getattr(resp, "status", 200))
            new_etag = resp.headers.get("ETag")
            data = resp.read(MAX_MANIFEST_BYTES + 1)
            if len(data) > MAX_MANIFEST_BYTES:
                raise ValueError("Manifest body exceeds size limit")
            return FetchResult(status=status, etag=new_etag, body=data)
    except urllib.error.HTTPError as exc:
        if exc.code == 304:
            new_etag = exc.headers.get("ETag") if exc.headers else etag
            return FetchResult(status=304, etag=new_etag, body=b"")
        return FetchResult(status=int(exc.code), etag=None, body=b"")


class ReleaseCache:
    """In-memory single-flight cache for `/releases/latest.json`."""

    def __init__(
        self,
        portal_url: str,
        *,
        poll_interval_seconds: int = 60,
        fetcher: ReleaseFetcher | None = None,
    ) -> None:
        self._portal_url = portal_url.strip().rstrip("/")
        self._poll_interval = max(30, int(poll_interval_seconds))
        self._fetcher: ReleaseFetcher = fetcher or _default_fetch_manifest
        self._etag: str | None = None
        self._hint: ReleaseHint | None = None
        self._lock = asyncio.Lock()
        self._task: asyncio.Task[None] | None = None

    @property
    def enabled(self) -> bool:
        return bool(self._portal_url)

    @property
    def manifest_url(self) -> str:
        return f"{self._portal_url}/releases/latest.json" if self._portal_url else ""

    def snapshot(self) -> dict[str, Any] | None:
        hint = self._hint
        return hint.to_dict() if hint is not None else None

    async def refresh_once(self) -> dict[str, Any] | None:
        if not self.enabled:
            return None
        async with self._lock:
            try:
                result = await asyncio.to_thread(
                    self._fetcher,
                    self.manifest_url,
                    self._etag,
                )
            except Exception as exc:  # noqa: BLE001 - network errors must never crash API
                logger.warning("Release manifest refresh failed: %s", type(exc).__name__)
                return self.snapshot()

            if result.status == 304:
                if result.etag:
                    self._etag = result.etag.strip()
                return self.snapshot()

            if result.status != 200:
                logger.warning("Release manifest refresh returned HTTP %d", result.status)
                return self.snapshot()

            try:
                decoded = json.loads(result.body.decode("utf-8"))
            except (UnicodeDecodeError, ValueError):
                logger.warning("Release manifest response was not valid JSON")
                return self.snapshot()

            parsed = parse_release_hint(decoded)
            if parsed is None:
                logger.warning("Release manifest missing valid version/buildNumber")
                return self.snapshot()

            prev = self._hint
            self._hint = parsed
            if result.etag:
                self._etag = result.etag.strip()
            if prev != parsed:
                logger.info(
                    "Release cache updated: version=%s build=%d",
                    parsed.version,
                    parsed.build_number,
                )
            return self.snapshot()

    async def _poll_loop(self) -> None:
        while True:
            await self.refresh_once()
            await asyncio.sleep(self._poll_interval)

    def start(self) -> None:
        if not self.enabled or self._task is not None:
            return
        self._task = asyncio.create_task(self._poll_loop(), name="vr-release-cache")

    async def stop(self) -> None:
        task = self._task
        self._task = None
        if task is None:
            return
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass
