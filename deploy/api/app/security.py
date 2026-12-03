"""Cryptographic password verification, token hashing, IP trust & brute-force limiting."""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import ipaddress
import secrets
import threading
import time
from collections import deque
from dataclasses import dataclass
from typing import Callable, Sequence

MIN_PBKDF2_ITERATIONS = 100_000
DEFAULT_PBKDF2_ITERATIONS = 600_000
MIN_SCRYPT_N = 16_384
MAX_SCRYPT_N = 1_048_576
DEFAULT_SCRYPT_N = 16_384
DEFAULT_SCRYPT_R = 8
DEFAULT_SCRYPT_P = 1
MIN_SALT_BYTES = 8
MAX_TRACKED_RATE_LIMIT_IPS = 4096

IPNetwork = ipaddress.IPv4Network | ipaddress.IPv6Network


@dataclass(frozen=True)
class ParsedPbkdf2Hash:
    iterations: int
    salt: bytes
    digest: bytes


@dataclass(frozen=True)
class ParsedScryptHash:
    n: int
    r: int
    p: int
    salt: bytes
    digest: bytes


ParsedPasswordHash = ParsedPbkdf2Hash | ParsedScryptHash


def _decode_b64(encoded: str) -> bytes:
    if not encoded:
        raise ValueError("empty base64 segment")
    padded = encoded + "=" * (-len(encoded) % 4)
    try:
        if "-" in padded or "_" in padded:
            return base64.urlsafe_b64decode(padded.encode("ascii"))
        return base64.b64decode(padded.encode("ascii"), validate=True)
    except (binascii.Error, UnicodeEncodeError, ValueError) as exc:
        raise ValueError("invalid base64 segment") from exc


def parse_password_hash(password_hash: str) -> ParsedPasswordHash:
    parts = password_hash.split("$")
    if not parts:
        raise ValueError("empty password hash")

    scheme = parts[0]
    if scheme == "pbkdf2_sha256":
        if len(parts) != 4:
            raise ValueError("pbkdf2_sha256 format must be pbkdf2_sha256$<iterations>$<salt_b64>$<hash_b64>")
        try:
            iterations = int(parts[1])
        except ValueError as exc:
            raise ValueError("pbkdf2_sha256 iterations must be an integer") from exc
        if iterations < MIN_PBKDF2_ITERATIONS:
            raise ValueError(f"pbkdf2_sha256 iterations must be >= {MIN_PBKDF2_ITERATIONS}")
        salt = _decode_b64(parts[2])
        digest = _decode_b64(parts[3])
        if len(salt) < MIN_SALT_BYTES:
            raise ValueError(f"salt must be at least {MIN_SALT_BYTES} bytes")
        if len(digest) != 32:
            raise ValueError("pbkdf2_sha256 digest must be 32 bytes")
        return ParsedPbkdf2Hash(iterations=iterations, salt=salt, digest=digest)

    if scheme == "scrypt":
        if len(parts) != 6:
            raise ValueError("scrypt format must be scrypt$<n>$<r>$<p>$<salt_b64>$<hash_b64>")
        try:
            n = int(parts[1])
            r = int(parts[2])
            p = int(parts[3])
        except ValueError as exc:
            raise ValueError("scrypt parameters n, r, p must be integers") from exc
        if n < MIN_SCRYPT_N or n > MAX_SCRYPT_N or (n & (n - 1)) != 0:
            raise ValueError(f"scrypt n must be a power of two between {MIN_SCRYPT_N} and {MAX_SCRYPT_N}")
        if r < 1 or r > 64 or p < 1 or p > 16:
            raise ValueError("scrypt r or p out of safe bounds")
        salt = _decode_b64(parts[4])
        digest = _decode_b64(parts[5])
        if len(salt) < MIN_SALT_BYTES:
            raise ValueError(f"salt must be at least {MIN_SALT_BYTES} bytes")
        if len(digest) < 32 or len(digest) > 64:
            raise ValueError("scrypt digest must be between 32 and 64 bytes")
        return ParsedScryptHash(n=n, r=r, p=p, salt=salt, digest=digest)

    raise ValueError("unsupported password hash scheme (expected pbkdf2_sha256 or scrypt)")


def validate_password_hash_format(password_hash: str) -> ParsedPasswordHash:
    return parse_password_hash(password_hash)


def hash_password_pbkdf2(
    password: str,
    *,
    iterations: int = DEFAULT_PBKDF2_ITERATIONS,
    salt: bytes | None = None,
) -> str:
    if not password:
        raise ValueError("password must not be empty")
    if iterations < MIN_PBKDF2_ITERATIONS:
        raise ValueError(f"iterations must be >= {MIN_PBKDF2_ITERATIONS}")
    salt_bytes = secrets.token_bytes(16) if salt is None else salt
    if len(salt_bytes) < MIN_SALT_BYTES:
        raise ValueError(f"salt must be at least {MIN_SALT_BYTES} bytes")
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt_bytes, iterations, dklen=32)
    salt_b64 = base64.b64encode(salt_bytes).decode("ascii")
    hash_b64 = base64.b64encode(dk).decode("ascii")
    return f"pbkdf2_sha256${iterations}${salt_b64}${hash_b64}"


def hash_password_scrypt(
    password: str,
    *,
    n: int = DEFAULT_SCRYPT_N,
    r: int = DEFAULT_SCRYPT_R,
    p: int = DEFAULT_SCRYPT_P,
    salt: bytes | None = None,
) -> str:
    if not password:
        raise ValueError("password must not be empty")
    if n < MIN_SCRYPT_N or n > MAX_SCRYPT_N or (n & (n - 1)) != 0:
        raise ValueError(f"scrypt n must be a power of two between {MIN_SCRYPT_N} and {MAX_SCRYPT_N}")
    salt_bytes = secrets.token_bytes(16) if salt is None else salt
    if len(salt_bytes) < MIN_SALT_BYTES:
        raise ValueError(f"salt must be at least {MIN_SALT_BYTES} bytes")
    maxmem = max(32 * 1024 * 1024, 128 * n * r + 4 * 1024 * 1024)
    dk = hashlib.scrypt(
        password.encode("utf-8"),
        salt=salt_bytes,
        n=n,
        r=r,
        p=p,
        maxmem=maxmem,
        dklen=32,
    )
    salt_b64 = base64.b64encode(salt_bytes).decode("ascii")
    hash_b64 = base64.b64encode(dk).decode("ascii")
    return f"scrypt${n}${r}${p}${salt_b64}${hash_b64}"


def verify_password(password: str, stored_hash: str) -> bool:
    parsed = parse_password_hash(stored_hash)
    password_bytes = password.encode("utf-8")
    if isinstance(parsed, ParsedPbkdf2Hash):
        derived = hashlib.pbkdf2_hmac(
            "sha256",
            password_bytes,
            parsed.salt,
            parsed.iterations,
            dklen=len(parsed.digest),
        )
        return hmac.compare_digest(derived, parsed.digest)

    maxmem = max(32 * 1024 * 1024, 128 * parsed.n * parsed.r + 4 * 1024 * 1024)
    derived = hashlib.scrypt(
        password_bytes,
        salt=parsed.salt,
        n=parsed.n,
        r=parsed.r,
        p=parsed.p,
        maxmem=maxmem,
        dklen=len(parsed.digest),
    )
    return hmac.compare_digest(derived, parsed.digest)


def verify_admin_credentials(
    provided_username: str,
    provided_password: str,
    expected_username: str,
    expected_password_hash: str,
) -> bool:
    """Constant-time credential check that always executes the KDF to avoid username timing leaks."""
    username_matches = hmac.compare_digest(
        provided_username.encode("utf-8"),
        expected_username.encode("utf-8"),
    )
    password_matches = verify_password(provided_password, expected_password_hash)
    return username_matches and password_matches


def generate_access_token() -> str:
    return secrets.token_urlsafe(48)


def hash_token(token: str, secret: str) -> str:
    return hmac.new(
        secret.encode("utf-8"),
        token.encode("utf-8"),
        hashlib.sha256,
    ).hexdigest()


def resolve_client_ip(
    direct_host: str | None,
    x_real_ip: str | None,
    trusted_proxy_cidrs: Sequence[IPNetwork],
) -> str:
    if not direct_host:
        return "unknown"

    try:
        direct_ip = ipaddress.ip_address(direct_host.strip())
    except ValueError:
        return direct_host.strip() or "unknown"

    if trusted_proxy_cidrs and any(direct_ip in net for net in trusted_proxy_cidrs):
        if x_real_ip:
            candidate = x_real_ip.strip()
            try:
                return str(ipaddress.ip_address(candidate))
            except ValueError:
                pass

    return str(direct_ip)


class LoginRateLimiter:
    """Thread-safe sliding-window rate limiter keyed by resolved client IP."""

    def __init__(
        self,
        *,
        max_failures: int = 10,
        window_seconds: int = 300,
        monotonic_fn: Callable[[], float] | None = None,
    ) -> None:
        self._max_failures = max_failures
        self._window_seconds = float(window_seconds)
        self._monotonic = time.monotonic if monotonic_fn is None else monotonic_fn
        self._lock = threading.Lock()
        self._attempts: dict[str, deque[float]] = {}

    def _prune_ip_locked(self, ip: str, now: float) -> deque[float] | None:
        bucket = self._attempts.get(ip)
        if bucket is None:
            return None
        cutoff = now - self._window_seconds
        while bucket and bucket[0] <= cutoff:
            bucket.popleft()
        if not bucket:
            del self._attempts[ip]
            return None
        return bucket

    def _evict_if_full_locked(self, now: float) -> None:
        if len(self._attempts) < MAX_TRACKED_RATE_LIMIT_IPS:
            return
        cutoff = now - self._window_seconds
        expired = [k for k, q in self._attempts.items() if not q or q[-1] <= cutoff]
        for key in expired:
            del self._attempts[key]
        if len(self._attempts) >= MAX_TRACKED_RATE_LIMIT_IPS:
            oldest_key = min(self._attempts, key=lambda k: self._attempts[k][-1])
            del self._attempts[oldest_key]

    def is_limited(self, ip: str) -> bool:
        now = self._monotonic()
        with self._lock:
            bucket = self._prune_ip_locked(ip, now)
            return bucket is not None and len(bucket) >= self._max_failures

    def record_failure(self, ip: str) -> int:
        now = self._monotonic()
        with self._lock:
            bucket = self._prune_ip_locked(ip, now)
            if bucket is None:
                self._evict_if_full_locked(now)
                bucket = deque()
                self._attempts[ip] = bucket
            bucket.append(now)
            return len(bucket)

    def reset(self, ip: str) -> None:
        with self._lock:
            self._attempts.pop(ip, None)
