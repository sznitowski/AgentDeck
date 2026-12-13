"""APNs provider authentication token (JWT, ES256) with caching.

Signing uses the `openssl` command line tool so the relay keeps zero Python
dependencies. There is no fallback: a missing or invalid key raises, so the
relay never sends a forged token to Apple (the pre-H2 version silently signed
with a SHA-256 placeholder).
"""

import base64
import json
import re
import shutil
import subprocess
import threading
import time
from typing import Callable, Optional

TEAM_ID_RE = re.compile(r"^[A-Z0-9]{10}$")
KEY_ID_RE = re.compile(r"^[A-Z0-9]{10}$")

# Apple: a provider token is valid for at most one hour and must not be
# refreshed more than once every 20 minutes. 50 minutes keeps both rules.
DEFAULT_TOKEN_TTL_SEC = 50 * 60
MIN_REFRESH_INTERVAL_SEC = 20 * 60


class ApnsAuthError(Exception):
    """The provider key or team/key identifiers are unusable."""


def base64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def der_ecdsa_to_raw(der: bytes, size: int = 32) -> bytes:
    """Converts a DER ECDSA signature (SEQUENCE{r, s}) to raw r||s (JWS format)."""
    def read_len(buf: bytes, pos: int):
        first = buf[pos]
        pos += 1
        if first < 0x80:
            return first, pos
        n = first & 0x7F
        if n == 0 or n > 2:
            raise ApnsAuthError("malformed DER length")
        return int.from_bytes(buf[pos:pos + n], "big"), pos + n

    def read_int(buf: bytes, pos: int):
        if buf[pos] != 0x02:
            raise ApnsAuthError("malformed DER integer")
        length, pos = read_len(buf, pos + 1)
        value = buf[pos:pos + length]
        return int.from_bytes(value, "big"), pos + length

    if not der or der[0] != 0x30:
        raise ApnsAuthError("signature is not a DER sequence")
    _, pos = read_len(der, 1)
    r, pos = read_int(der, pos)
    s, pos = read_int(der, pos)
    if r.bit_length() > size * 8 or s.bit_length() > size * 8:
        raise ApnsAuthError("signature integers too large for P-256")
    return r.to_bytes(size, "big") + s.to_bytes(size, "big")


OpensslRunner = Callable[[list, bytes], subprocess.CompletedProcess]


def _run_openssl(args: list, stdin: bytes) -> subprocess.CompletedProcess:
    return subprocess.run(args, input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)


class JwtTokenManager:
    """Generates, signs and caches APNs provider tokens. Thread-safe."""

    def __init__(
        self,
        team_id: str,
        key_id: str,
        private_key_path: str,
        cache_ttl_sec: int = DEFAULT_TOKEN_TTL_SEC,
        openssl_path: Optional[str] = None,
        runner: OpensslRunner = _run_openssl,
        clock: Callable[[], float] = time.time,
    ):
        if not TEAM_ID_RE.match(team_id or ""):
            raise ApnsAuthError("apns.teamId must be the 10-character Apple Team ID")
        if not KEY_ID_RE.match(key_id or ""):
            raise ApnsAuthError("apns.keyId must be the 10-character APNs key ID")
        if not private_key_path:
            raise ApnsAuthError("apns.privateKeyPath is required")
        self.team_id = team_id
        self.key_id = key_id
        self.private_key_path = private_key_path
        self.cache_ttl_sec = min(cache_ttl_sec, 55 * 60)
        self.openssl = openssl_path or shutil.which("openssl") or "openssl"
        self._runner = runner
        self._clock = clock
        self._lock = threading.Lock()
        self._cached_token: Optional[str] = None
        self._cached_at: float = 0.0

    def get_token(self, force_refresh: bool = False) -> str:
        """Returns the cached token, or signs a new one when expired.

        force_refresh (used after Apple answers ExpiredProviderToken) is ignored
        while the current token is younger than 20 minutes, to respect Apple's
        refresh limit (TooManyProviderTokenUpdates).
        """
        with self._lock:
            now = self._clock()
            age = now - self._cached_at
            fresh = self._cached_token is not None and age < self.cache_ttl_sec
            if fresh and not (force_refresh and age >= MIN_REFRESH_INTERVAL_SEC):
                return self._cached_token
            header = {"alg": "ES256", "kid": self.key_id}
            claims = {"iss": self.team_id, "iat": int(now)}
            signing_input = (
                base64url_encode(json.dumps(header, separators=(",", ":")).encode())
                + "."
                + base64url_encode(json.dumps(claims, separators=(",", ":")).encode())
            )
            signature = self._sign(signing_input.encode("ascii"))
            self._cached_token = signing_input + "." + base64url_encode(signature)
            self._cached_at = now
            return self._cached_token

    @property
    def token_age_sec(self) -> Optional[float]:
        return None if self._cached_token is None else self._clock() - self._cached_at

    def _sign(self, message: bytes) -> bytes:
        try:
            res = self._runner([self.openssl, "dgst", "-sha256", "-sign", self.private_key_path], message)
        except (OSError, subprocess.SubprocessError) as e:
            raise ApnsAuthError(f"openssl not usable: {type(e).__name__}") from None
        if res.returncode != 0 or not res.stdout:
            raise ApnsAuthError("openssl could not sign with the APNs key (check privateKeyPath and permissions)")
        return der_ecdsa_to_raw(res.stdout)

    def check_key(self) -> None:
        """Verifies the key is an EC P-256 private key and can sign. No network."""
        try:
            # -text_pub prints only the public part and curve, never the secret.
            res = self._runner([self.openssl, "pkey", "-in", self.private_key_path, "-noout", "-text_pub"], b"")
        except (OSError, subprocess.SubprocessError) as e:
            raise ApnsAuthError(f"openssl not usable: {type(e).__name__}") from None
        text = (res.stdout or b"").decode("utf-8", "replace")
        if res.returncode != 0:
            raise ApnsAuthError("APNs key file is not a readable private key")
        if "prime256v1" not in text and "P-256" not in text:
            raise ApnsAuthError("APNs key must be an EC P-256 (.p8) key")
        self._sign(b"agentdeck-apns-key-check")
