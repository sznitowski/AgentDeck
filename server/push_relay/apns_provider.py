"""APNs push providers: the real HTTP/2 provider and an in-memory fake for tests/labs.

The real provider talks HTTP/2 to Apple through the `curl` binary (Python's
standard library has no HTTP/2 client and the relay ships with zero pip
dependencies). Secrets never appear on a command line: the curl configuration,
including the bearer token and the payload, is written to curl's stdin.
"""

from abc import ABC
from dataclasses import dataclass
import hashlib
import json
import re
import shutil
import subprocess
import time
from typing import Any, Callable, Dict, List, Optional, Sequence
import uuid

from .jwt_helper import JwtTokenManager
from .models import DeviceRegistration

APNS_HOSTS = {
    "production": "api.push.apple.com",
    "sandbox": "api.sandbox.push.apple.com",
}
MAX_ALERT_PAYLOAD_BYTES = 4096
MAX_COLLAPSE_ID_BYTES = 64
# APNs device tokens are hex (32 bytes today); Apple warns the size may grow.
DEVICE_TOKEN_RE = re.compile(r"^[0-9a-fA-F]{64,200}$")
BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$")
# Reasons after which the token must not be used again (per environment/topic).
DEACTIVATE_REASONS = {"Unregistered", "ExpiredToken", "BadDeviceToken", "DeviceTokenNotForTopic"}
TRANSIENT_STATUS = {0, 429, 500, 503}
_MARKER = "@@agentdeck-apns@@"
MIN_CURL = (7, 83)  # %{header_json}


class ApnsConfigError(Exception):
    """The APNs provider cannot run with the given configuration/runtime."""


@dataclass
class PushDeliveryResult:
    success: bool
    status_code: int
    apns_id: str
    reason: Optional[str] = None
    retry_after: Optional[int] = None
    attempts: int = 1

    @property
    def is_unregistered(self) -> bool:
        """True when the device token must be deactivated."""
        return self.status_code == 410 or self.reason in DEACTIVATE_REASONS

    @property
    def is_retryable(self) -> bool:
        return self.status_code in TRANSIENT_STATUS


class PushProvider(ABC):
    """Interface for dispatching push notifications."""

    def registration_error(self, device: DeviceRegistration) -> Optional[str]:
        """Returns an error code if this provider can never deliver to `device`."""
        return None

    def send_push(
        self,
        device: DeviceRegistration,
        payload: Dict[str, Any],
        collapse_id: Optional[str] = None,
        priority: int = 10,
        expiration: int = 0,
    ) -> PushDeliveryResult:  # pragma: no cover - interface
        raise NotImplementedError


class FakePushProvider(PushProvider):
    """In-memory mock push provider for deterministic testing and integration labs."""

    def __init__(self):
        self.dispatched_pushes: List[Dict[str, Any]] = []
        self.invalid_tokens: set = set()
        self.transient_fail_tokens: set = set()
        self.simulated_apns_id_prefix = "mock_apns_"

    def mark_token_invalid(self, device_token: str) -> None:
        self.invalid_tokens.add(device_token)

    def mark_token_transient_failure(self, device_token: str) -> None:
        self.transient_fail_tokens.add(device_token)

    def send_push(
        self,
        device: DeviceRegistration,
        payload: Dict[str, Any],
        collapse_id: Optional[str] = None,
        priority: int = 10,
        expiration: int = 0,
    ) -> PushDeliveryResult:
        apns_id = f"{self.simulated_apns_id_prefix}{uuid.uuid4().hex[:12]}"
        self.dispatched_pushes.append({
            "apns_id": apns_id,
            "device": device,
            "payload": payload,
            "collapse_id": collapse_id,
            "priority": priority,
            "expiration": expiration,
            "timestamp": time.time(),
        })
        if device.device_token in self.invalid_tokens:
            return PushDeliveryResult(False, 410, apns_id, reason="Unregistered")
        if device.device_token in self.transient_fail_tokens:
            self.transient_fail_tokens.remove(device.device_token)
            return PushDeliveryResult(False, 503, apns_id, reason="ServiceUnavailable", retry_after=1)
        return PushDeliveryResult(True, 200, apns_id)


CurlRunner = Callable[[List[str], bytes, float], subprocess.CompletedProcess]


def _run_curl(args: List[str], stdin: bytes, timeout: float) -> subprocess.CompletedProcess:
    return subprocess.run(args, input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)


def _quote(value: str) -> str:
    """Quotes a value for a curl config file (stdin)."""
    if any(c in value for c in "\r\n\x00"):
        raise ValueError("control characters are not allowed in curl config values")
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


class ApnsPushProvider(PushProvider):
    """Real APNs provider: HTTP/2, token-based authentication, per-device environment."""

    def __init__(
        self,
        jwt_manager: JwtTokenManager,
        bundle_id: str,
        environments: Sequence[str] = ("production",),
        timeout_sec: int = 10,
        max_attempts: int = 2,
        curl_path: Optional[str] = None,
        runner: CurlRunner = _run_curl,
        sleep: Callable[[float], None] = time.sleep,
        host_overrides: Optional[Dict[str, str]] = None,
        ca_file: Optional[str] = None,
    ):
        if not BUNDLE_ID_RE.match(bundle_id or ""):
            raise ApnsConfigError("apns.bundleId must be a reverse-DNS bundle identifier")
        envs = list(environments)
        if not envs or any(e not in APNS_HOSTS for e in envs):
            raise ApnsConfigError("apns.environments must be a non-empty subset of [sandbox, production]")
        self.jwt_manager = jwt_manager
        self.bundle_id = bundle_id
        self.environments = envs
        self.timeout_sec = timeout_sec
        self.max_attempts = max(1, max_attempts)
        self.curl = curl_path or shutil.which("curl") or "curl"
        self._runner = runner
        self._sleep = sleep
        # Test/lab hooks only; never read from the production config file.
        self._hosts = dict(APNS_HOSTS, **(host_overrides or {}))
        self._ca_file = ca_file

    # -- validation ------------------------------------------------------

    def registration_error(self, device: DeviceRegistration) -> Optional[str]:
        if device.bundle_id != self.bundle_id:
            return "bundle_mismatch"
        if device.environment not in self.environments:
            return "environment_not_allowed"
        if not DEVICE_TOKEN_RE.match(device.device_token or ""):
            return "invalid_device_token"
        return None

    def check_runtime(self) -> str:
        """Checks that curl supports HTTP/2 and %{header_json}. Returns a summary."""
        try:
            res = self._runner([self.curl, "-V"], b"", 10)
        except (OSError, subprocess.SubprocessError) as e:
            raise ApnsConfigError(f"curl not usable: {type(e).__name__}") from None
        out = (res.stdout or b"").decode("utf-8", "replace")
        m = re.match(r"curl (\d+)\.(\d+)", out)
        if res.returncode != 0 or not m:
            raise ApnsConfigError("curl -V failed")
        if (int(m.group(1)), int(m.group(2))) < MIN_CURL:
            raise ApnsConfigError("curl >= 7.83 is required")
        if not re.search(r"^Features:.*\bHTTP2\b", out, re.MULTILINE):
            raise ApnsConfigError("curl was built without HTTP/2 support (APNs requires HTTP/2)")
        return f"curl {m.group(1)}.{m.group(2)} with HTTP2"

    # -- sending -----------------------------------------------------------

    def _collapse_id(self, collapse_id: Optional[str]) -> Optional[str]:
        if not collapse_id:
            return None
        if len(collapse_id.encode("utf-8")) <= MAX_COLLAPSE_ID_BYTES:
            return collapse_id
        return "h:" + hashlib.sha256(collapse_id.encode("utf-8")).hexdigest()[:60]

    def _curl_config(self, device, body: bytes, token: str, collapse_id, priority, expiration) -> bytes:
        host = self._hosts[device.environment]
        lines = [
            f"url = {_quote(f'https://{host}/3/device/{device.device_token}')}",
            'request = "POST"',
            "http2",
            'proto = "=https"',
            "silent",
            "show-error",
            f'connect-timeout = "5"',
            f'max-time = "{int(self.timeout_sec)}"',
            f"header = {_quote('authorization: bearer ' + token)}",
            f"header = {_quote('apns-topic: ' + self.bundle_id)}",
            'header = "apns-push-type: alert"',
            f'header = "apns-priority: {int(priority)}"',
            'header = "content-type: application/json"',
        ]
        if expiration > 0:
            lines.append(f'header = "apns-expiration: {int(expiration)}"')
        if collapse_id:
            lines.append(f"header = {_quote('apns-collapse-id: ' + collapse_id)}")
        if self._ca_file:
            lines.append(f"cacert = {_quote(self._ca_file)}")
        lines.append(f"data-binary = {_quote(body.decode('utf-8'))}")
        lines.append(f'write-out = "\\n{_MARKER}%{{http_code}} %{{http_version}}\\n%{{header_json}}"')
        return ("\n".join(lines) + "\n").encode("utf-8")

    @staticmethod
    def _parse(stdout: bytes):
        text = stdout.decode("utf-8", "replace")
        idx = text.rfind("\n" + _MARKER)
        if idx < 0:
            return None
        body = text[:idx]
        rest = text[idx + 1 + len(_MARKER):]
        status_line, _, headers_json = rest.partition("\n")
        parts = status_line.split()
        if len(parts) != 2 or not parts[0].isdigit():
            return None
        try:
            headers = json.loads(headers_json) if headers_json.strip() else {}
        except ValueError:
            headers = {}
        return int(parts[0]), parts[1], body, headers

    def send_push(
        self,
        device: DeviceRegistration,
        payload: Dict[str, Any],
        collapse_id: Optional[str] = None,
        priority: int = 10,
        expiration: int = 0,
    ) -> PushDeliveryResult:
        err = self.registration_error(device)
        if err == "invalid_device_token":
            return PushDeliveryResult(False, 400, "", reason="BadDeviceToken")
        if err == "bundle_mismatch":
            return PushDeliveryResult(False, 400, "", reason="DeviceTokenNotForTopic")
        if err:
            return PushDeliveryResult(False, 0, "", reason="EnvironmentNotAllowed")
        body = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        if len(body) > MAX_ALERT_PAYLOAD_BYTES:
            return PushDeliveryResult(False, 413, "", reason="PayloadTooLarge")
        if priority not in (5, 10):
            priority = 10
        collapse = self._collapse_id(collapse_id)

        refreshed = False
        result = PushDeliveryResult(False, 0, "", reason="NotAttempted")
        attempt = 0
        while attempt < self.max_attempts:
            attempt += 1
            token = self.jwt_manager.get_token(force_refresh=refreshed)
            config = self._curl_config(device, body, token, collapse, priority, expiration)
            try:
                res = self._runner([self.curl, "--config", "-"], config, self.timeout_sec + 5)
                parsed = self._parse(res.stdout or b"") if res.returncode == 0 else None
                if parsed is None:
                    result = PushDeliveryResult(False, 0, "", reason=f"NetworkError(curl exit {res.returncode})", attempts=attempt)
                else:
                    status, version, resp_body, headers = parsed
                    apns_id = (headers.get("apns-id") or [""])[0]
                    if version != "2":
                        return PushDeliveryResult(False, status, apns_id, reason="HTTP2Required", attempts=attempt)
                    if status == 200:
                        return PushDeliveryResult(True, 200, apns_id, attempts=attempt)
                    try:
                        reason = json.loads(resp_body).get("reason") or f"HTTP{status}"
                    except (ValueError, AttributeError):
                        reason = f"HTTP{status}"
                    result = PushDeliveryResult(False, status, apns_id, reason=reason, attempts=attempt)
                    if status == 403 and reason == "ExpiredProviderToken" and not refreshed:
                        refreshed = True
                        continue
            except subprocess.TimeoutExpired:
                result = PushDeliveryResult(False, 0, "", reason="NetworkError(timeout)", attempts=attempt)
            except (OSError, subprocess.SubprocessError) as e:
                return PushDeliveryResult(False, 0, "", reason=f"CurlUnavailable({type(e).__name__})", attempts=attempt)
            if not result.is_retryable:
                return result
            if attempt < self.max_attempts:
                self._sleep(1.0)
        return result
