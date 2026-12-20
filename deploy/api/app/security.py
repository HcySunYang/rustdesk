"""Cryptographic primitives, phone privacy, slider captcha, rebind tickets & IP trust."""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import ipaddress
import math
import re
import secrets
import threading
import time
from collections import OrderedDict
from dataclasses import dataclass
from typing import Callable, Sequence

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

MIN_PBKDF2_ITERATIONS = 100_000
DEFAULT_PBKDF2_ITERATIONS = 600_000
MIN_SCRYPT_N = 16_384
MAX_SCRYPT_N = 1_048_576
DEFAULT_SCRYPT_N = 16_384
DEFAULT_SCRYPT_R = 8
DEFAULT_SCRYPT_P = 1
MIN_SALT_BYTES = 8

CN_MOBILE_RE = re.compile(r"^1[3-9]\d{9}$")
INVITE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
INVITE_CODE_RE = re.compile(r"^[A-Z0-9]{6,32}$")
ACCESS_PASS_LENGTH = 16
ACCESS_PASS_RE = re.compile(r"^[A-Z0-9]{16}$")

CAPTCHA_MAX_ENTRIES = 4096
CAPTCHA_TTL_SECONDS = 120
CAPTCHA_TOLERANCE = 0.05
CAPTCHA_MIN_DURATION_MS = 180

REBIND_MAX_ENTRIES = 4096
REBIND_TTL_SECONDS = 300

IPNetwork = ipaddress.IPv4Network | ipaddress.IPv6Network


# ----------------------------------------------------------------------
# Mainland China Phone Normalization, Masking, HMAC & AES-256-GCM
# ----------------------------------------------------------------------
def normalize_cn_phone(raw: str) -> str:
    """Normalize a mainland China mobile number to strict 11 digits (`^1[3-9]\\d{9}$`)."""
    if not isinstance(raw, str):
        raise ValueError("Phone number must be a string")
    cleaned = re.sub(r"[\s\-()]+", "", raw.strip())
    if cleaned.startswith("+86"):
        cleaned = cleaned[3:]
    elif cleaned.startswith("0086"):
        cleaned = cleaned[4:]
    elif len(cleaned) == 13 and cleaned.startswith("86"):
        cleaned = cleaned[2:]
    if not CN_MOBILE_RE.fullmatch(cleaned):
        raise ValueError("Invalid mainland China mobile number")
    return cleaned


def mask_phone(digits: str) -> str:
    """Mask an 11-digit mobile number as `138****8000`."""
    normalized = normalize_cn_phone(digits)
    return f"{normalized[:3]}****{normalized[-4:]}"


def compute_phone_hmac(digits: str, token_secret: str) -> str:
    """Deterministic HMAC-SHA256 over E.164 `+86<11digits>` for indexing & deduplication."""
    normalized = normalize_cn_phone(digits)
    e164 = f"+86{normalized}"
    return hmac.new(
        token_secret.encode("utf-8"),
        e164.encode("utf-8"),
        hashlib.sha256,
    ).hexdigest()


def decode_aes_key(key_b64: str) -> bytes:
    """Decode and strictly validate a 32-byte Base64 AES-256 key."""
    stripped = key_b64.strip()
    if not stripped:
        raise ValueError("AES encryption key must not be empty")
    try:
        key_bytes = base64.b64decode(stripped.encode("ascii"), validate=True)
    except (binascii.Error, UnicodeEncodeError, ValueError) as exc:
        raise ValueError("AES encryption key must be valid Base64") from exc
    if len(key_bytes) != 32:
        raise ValueError("AES-256 encryption key must decode to exactly 32 bytes")
    return key_bytes


def encrypt_phone(e164: str, key_bytes: bytes) -> str:
    """Encrypt an E.164 phone number with AES-256-GCM (12-byte random nonce + ciphertext, Base64)."""
    if len(key_bytes) != 32:
        raise ValueError("AES-256 key must be 32 bytes")
    nonce = secrets.token_bytes(12)
    aesgcm = AESGCM(key_bytes)
    ciphertext = aesgcm.encrypt(nonce, e164.encode("utf-8"), None)
    return base64.b64encode(nonce + ciphertext).decode("ascii")


def decrypt_phone(encoded: str, key_bytes: bytes) -> str:
    """Decrypt an AES-256-GCM Base64 phone payload back to E.164 string."""
    if len(key_bytes) != 32:
        raise ValueError("AES-256 key must be 32 bytes")
    try:
        raw = base64.b64decode(encoded.encode("ascii"), validate=True)
    except (binascii.Error, UnicodeEncodeError, ValueError) as exc:
        raise ValueError("Malformed encrypted phone payload") from exc
    if len(raw) < 12 + 16 + 1:
        raise ValueError("Encrypted phone payload too short")
    nonce = raw[:12]
    ciphertext = raw[12:]
    aesgcm = AESGCM(key_bytes)
    try:
        plaintext = aesgcm.decrypt(nonce, ciphertext, None)
    except InvalidTag as exc:
        raise ValueError("Failed to authenticate encrypted phone payload") from exc
    return plaintext.decode("utf-8")


# ----------------------------------------------------------------------
# Invite Code Normalization & Generation
# ----------------------------------------------------------------------
def normalize_invite_code(raw: str) -> str:
    """Strip whitespace/hyphens and uppercase an invite code."""
    if not isinstance(raw, str):
        return ""
    return re.sub(r"[\s\-]+", "", raw.strip()).upper()


def generate_invite_code(length: int = 8) -> str:
    """Generate a high-entropy invite code excluding visually ambiguous 0/O/1/I."""
    return "".join(secrets.choice(INVITE_ALPHABET) for _ in range(length))


def format_invite_code(code: str) -> str:
    """Display-format an 8-char invite code as `XXXX-XXXX`."""
    norm = normalize_invite_code(code)
    if len(norm) == 8:
        return f"{norm[:4]}-{norm[4:]}"
    return norm


# ----------------------------------------------------------------------
# VIP Access Pass Normalization, Generation, Masking, Hashing & Rate Limiter
# ----------------------------------------------------------------------
def normalize_access_pass_code(raw: str) -> str:
    """Strip whitespace/hyphens and uppercase an access pass code."""
    if not isinstance(raw, str):
        return ""
    return re.sub(r"[\s\-]+", "", raw.strip()).upper()


def generate_access_pass_code(length: int = ACCESS_PASS_LENGTH) -> str:
    """Generate a high-entropy access pass code (80-bit entropy at length=16)."""
    return "".join(secrets.choice(INVITE_ALPHABET) for _ in range(length))


def format_access_pass_code(code: str) -> str:
    """Display-format a 16-char access pass code as `XXXX-XXXX-XXXX-XXXX`."""
    norm = normalize_access_pass_code(code)
    if len(norm) == ACCESS_PASS_LENGTH:
        return f"{norm[0:4]}-{norm[4:8]}-{norm[8:12]}-{norm[12:16]}"
    return norm


def mask_access_pass_code(code: str) -> str:
    """Mask an access pass code as `XXXX-••••-XXXX` (never exposing middle entropy)."""
    norm = normalize_access_pass_code(code)
    if len(norm) >= 8:
        return f"{norm[:4]}-••••-{norm[-4:]}"
    return "••••"


def hash_access_pass(code: str, secret: str) -> str:
    """Compute HMAC-SHA256 digest of a normalized access pass code."""
    norm = normalize_access_pass_code(code)
    return hmac.new(
        secret.encode("utf-8"),
        norm.encode("utf-8"),
        hashlib.sha256,
    ).hexdigest()


class AccessPassRateLimiter:
    """Thread-safe bounded sliding-window IP failure limiter for access pass redemption."""

    def __init__(
        self,
        *,
        window_seconds: int = 900,
        max_failures: int = 10,
        max_entries: int = 4096,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._window_seconds = int(window_seconds)
        self._max_failures = int(max_failures)
        self._max_entries = int(max_entries)
        self._time_fn = time.time if time_fn is None else time_fn
        self._lock = threading.Lock()
        self._failures: OrderedDict[str, list[float]] = OrderedDict()

    def _prune_locked(self, now: float) -> None:
        cutoff = now - float(self._window_seconds)
        stale_keys: list[str] = []
        for ip, timestamps in self._failures.items():
            kept = [ts for ts in timestamps if ts > cutoff]
            if kept:
                self._failures[ip] = kept
            else:
                stale_keys.append(ip)
        for key in stale_keys:
            del self._failures[key]
        while len(self._failures) >= self._max_entries:
            self._failures.popitem(last=False)

    def check_blocked(self, client_ip: str) -> int | None:
        """Return `retry_after >= 1` seconds if `client_ip` is currently rate-limited, else `None`."""
        now = float(self._time_fn())
        cutoff = now - float(self._window_seconds)
        with self._lock:
            timestamps = self._failures.get(client_ip)
            if not timestamps:
                return None
            kept = [ts for ts in timestamps if ts > cutoff]
            if not kept:
                self._failures.pop(client_ip, None)
                return None
            self._failures[client_ip] = kept
            self._failures.move_to_end(client_ip)
            if len(kept) >= self._max_failures:
                oldest_relevant = kept[-self._max_failures]
                remaining = oldest_relevant + float(self._window_seconds) - now
                return max(1, int(math.ceil(remaining)))
            return None

    def record_failure(self, client_ip: str) -> int | None:
        """Record a failed redemption attempt for `client_ip`; return `retry_after` if now blocked."""
        now = float(self._time_fn())
        cutoff = now - float(self._window_seconds)
        with self._lock:
            if client_ip not in self._failures and len(self._failures) >= self._max_entries:
                self._prune_locked(now)
            existing = self._failures.get(client_ip, [])
            kept = [ts for ts in existing if ts > cutoff]
            kept.append(now)
            # Cap stored timestamps per IP to prevent unbounded list growth
            if len(kept) > self._max_failures:
                kept = kept[-self._max_failures :]
            self._failures[client_ip] = kept
            self._failures.move_to_end(client_ip)
            if len(kept) >= self._max_failures:
                oldest_relevant = kept[-self._max_failures]
                remaining = oldest_relevant + float(self._window_seconds) - now
                return max(1, int(math.ceil(remaining)))
            return None


# ----------------------------------------------------------------------
# Tokens & IP Trust
# ----------------------------------------------------------------------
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


# ----------------------------------------------------------------------
# Bounded In-Memory Slider Captcha Store (HMAC-signed + One-Time Use)
# ----------------------------------------------------------------------
@dataclass(frozen=True)
class SliderChallenge:
    challenge_id: str
    target_ratio: float
    expires_in: int


@dataclass(frozen=True)
class _StoredChallenge:
    target_ratio: float
    expires_at: float


class SliderCaptchaStore:
    """Thread-safe bounded TTL store for one-time HMAC-signed slider challenges."""

    def __init__(
        self,
        secret: str,
        *,
        max_entries: int = CAPTCHA_MAX_ENTRIES,
        ttl_seconds: int = CAPTCHA_TTL_SECONDS,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._secret = secret.encode("utf-8")
        self._max_entries = max_entries
        self._ttl_seconds = ttl_seconds
        self._time_fn = time.time if time_fn is None else time_fn
        self._lock = threading.Lock()
        self._entries: OrderedDict[str, _StoredChallenge] = OrderedDict()

    def _sign_id(self, nonce: str, target_bp: int, expires_at_int: int) -> str:
        msg = f"{nonce}:{target_bp}:{expires_at_int}".encode("ascii")
        sig = hmac.new(self._secret, msg, hashlib.sha256).hexdigest()[:16]
        return f"cap_{nonce}_{sig}"

    def _prune_locked(self, now: float) -> None:
        expired = [k for k, v in self._entries.items() if v.expires_at <= now]
        for key in expired:
            del self._entries[key]
        while len(self._entries) >= self._max_entries:
            self._entries.popitem(last=False)

    def create_challenge(self) -> SliderChallenge:
        now = float(self._time_fn())
        # Target ratio strictly inside [0.20, 0.85] with 2 decimal places
        target_bp = 20 + secrets.randbelow(66)  # 20..85
        target_ratio = round(target_bp / 100.0, 2)
        expires_at = now + float(self._ttl_seconds)
        nonce = secrets.token_hex(8)
        challenge_id = self._sign_id(nonce, target_bp, int(expires_at))
        with self._lock:
            self._prune_locked(now)
            self._entries[challenge_id] = _StoredChallenge(
                target_ratio=target_ratio,
                expires_at=expires_at,
            )
        return SliderChallenge(
            challenge_id=challenge_id,
            target_ratio=target_ratio,
            expires_in=self._ttl_seconds,
        )

    def verify_and_consume(
        self,
        *,
        challenge_id: str,
        ratio: float,
        duration_ms: int,
    ) -> bool:
        if not isinstance(challenge_id, str) or not challenge_id.startswith("cap_"):
            return False
        if not isinstance(ratio, (int, float)) or isinstance(ratio, bool):
            return False
        if not isinstance(duration_ms, int) or isinstance(duration_ms, bool):
            return False
        now = float(self._time_fn())
        with self._lock:
            entry = self._entries.pop(challenge_id, None)
        if entry is None:
            return False
        if entry.expires_at <= now:
            return False
        if duration_ms < CAPTCHA_MIN_DURATION_MS:
            return False
        return abs(float(ratio) - entry.target_ratio) <= CAPTCHA_TOLERANCE


# ----------------------------------------------------------------------
# Bounded In-Memory One-Time Phone Rebind Ticket Store (5-min TTL)
# ----------------------------------------------------------------------
@dataclass(frozen=True)
class _StoredRebindTicket:
    user_id: str
    expires_at: float


class RebindTicketStore:
    """Thread-safe bounded TTL store for one-time phone rebind tickets."""

    def __init__(
        self,
        secret: str,
        *,
        max_entries: int = REBIND_MAX_ENTRIES,
        ttl_seconds: int = REBIND_TTL_SECONDS,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._secret = secret
        self._max_entries = max_entries
        self._ttl_seconds = ttl_seconds
        self._time_fn = time.time if time_fn is None else time_fn
        self._lock = threading.Lock()
        self._entries: OrderedDict[str, _StoredRebindTicket] = OrderedDict()

    def _prune_locked(self, now: float) -> None:
        expired = [k for k, v in self._entries.items() if v.expires_at <= now]
        for key in expired:
            del self._entries[key]
        while len(self._entries) >= self._max_entries:
            self._entries.popitem(last=False)

    def issue(self, user_id: str) -> tuple[str, int]:
        now = float(self._time_fn())
        ticket = f"rbt_{secrets.token_urlsafe(32)}"
        ticket_hash = hash_token(ticket, self._secret)
        with self._lock:
            self._prune_locked(now)
            self._entries[ticket_hash] = _StoredRebindTicket(
                user_id=user_id,
                expires_at=now + float(self._ttl_seconds),
            )
        return ticket, self._ttl_seconds

    def is_valid(self, ticket: str, user_id: str) -> bool:
        if not isinstance(ticket, str) or not ticket.startswith("rbt_"):
            return False
        now = float(self._time_fn())
        ticket_hash = hash_token(ticket, self._secret)
        with self._lock:
            entry = self._entries.get(ticket_hash)
            if entry is None:
                return False
            if entry.expires_at <= now:
                self._entries.pop(ticket_hash, None)
                return False
            return hmac.compare_digest(entry.user_id, user_id)

    def consume(self, ticket: str, user_id: str) -> bool:
        if not isinstance(ticket, str) or not ticket.startswith("rbt_"):
            return False
        now = float(self._time_fn())
        ticket_hash = hash_token(ticket, self._secret)
        with self._lock:
            entry = self._entries.get(ticket_hash)
            if entry is None:
                return False
            if entry.expires_at <= now:
                self._entries.pop(ticket_hash, None)
                return False
            if not hmac.compare_digest(entry.user_id, user_id):
                return False
            self._entries.pop(ticket_hash, None)
            return True


# ----------------------------------------------------------------------
# Legacy Password Hashing Helpers (retained for app/hash_password.py utility)
# ----------------------------------------------------------------------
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
