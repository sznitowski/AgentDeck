"""HTTP server for the AgentDeck panel: versioned JSON API plus the web UI.

The process speaks plain HTTP on a loopback address only. Remote access goes
through Caddy, which terminates TLS (same topology as the Push Relay).

Authentication:
- Owner (web panel): password login -> HttpOnly, SameSite=Strict session
  cookie. State-changing requests also need the `X-AgentDeck-Panel` header and,
  when the browser sends one, a same-origin `Origin`, so another site cannot
  drive the panel with the owner's cookie.
- Device (iOS today, Android later): one-time pairing code -> bearer token,
  revocable from the panel. Device tokens only read the sync snapshot.

Logs carry the method and route only: never bodies, headers, cookies, query
strings, codes or tokens.
"""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import logging
from pathlib import Path
import re
import socketserver
import threading
import time
from typing import Any, Callable, Dict, List, Optional, Tuple
from urllib.parse import urlparse

from push_relay.pairing import FailureLimiter
from push_relay.server import is_loopback_host

from . import API_VERSION, PANEL_VERSION
from .store import ConflictError, NotFoundError, PanelStore, SESSION_TTL_SECONDS, _iso
from .validation import FieldError, collect_errors

logger = logging.getLogger("agentdeck.panel")

STATIC_DIR = Path(__file__).resolve().parent / "static"
STATIC_FILES = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/assets/panel.css": ("panel.css", "text/css; charset=utf-8"),
    "/assets/panel.js": ("panel.js", "text/javascript; charset=utf-8"),
}
MAX_BODY_BYTES = 32 * 1024
MAX_IMPORT_BYTES = 512 * 1024
# A rejected body up to this size is read and discarded before answering. Closing
# with unread input makes the OS reset the connection, and the reset can erase the
# error response before the client reads it. Larger bodies just close.
MAX_DISCARD_BYTES = 1024 * 1024
CSRF_HEADER = "X-AgentDeck-Panel"
PLATFORMS = ("ios", "android")
_DEVICE_NAME = re.compile(r"^[^\x00-\x1f\x7f]{1,60}$")
_SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "X-Frame-Options": "DENY",
    "Content-Security-Policy": (
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; "
        "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
    ),
}


class PanelConfigError(ValueError):
    pass


class HttpError(Exception):
    def __init__(self, status: int, code: str, body: Optional[Dict[str, Any]] = None):
        super().__init__(code)
        self.status = status
        self.code = code
        self.body = body or {}


class PanelHandler(BaseHTTPRequestHandler):
    timeout = 10
    server_version = "AgentDeckPanel"
    sys_version = ""

    store: PanelStore
    production: bool
    login_limiter: FailureLimiter
    pairing_limiter: FailureLimiter
    _body_read = False

    # -- plumbing ----------------------------------------------------------

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        logger.info("%s %s", self.command, _route_label(urlparse(self.path).path))

    @property
    def cookie_name(self) -> str:
        # __Host- requires Secure, so it is only used behind HTTPS.
        return "__Host-agentdeck_panel" if self.production else "agentdeck_panel"

    def _send(self, status: int, body: bytes, content_type: str, headers: Optional[Dict[str, str]] = None) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for key, value in _SECURITY_HEADERS.items():
            self.send_header(key, value)
        if self.production:
            self.send_header("Strict-Transport-Security", "max-age=31536000")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _json(self, status: int, data: Dict[str, Any], headers: Optional[Dict[str, str]] = None) -> None:
        payload = {"apiVersion": API_VERSION, **data}
        self._send(status, json.dumps(payload, ensure_ascii=False).encode("utf-8"),
                   "application/json; charset=utf-8", headers)

    def _read_json(self, limit: int = MAX_BODY_BYTES) -> Any:
        self._body_read = True
        raw = self.headers.get("Content-Length")
        if raw is None or "chunked" in self.headers.get("Transfer-Encoding", "").lower():
            self.close_connection = True
            raise HttpError(411, "length_required")
        try:
            length = int(raw)
        except ValueError:
            self.close_connection = True
            raise HttpError(400, "invalid_content_length")
        if length < 0 or length > limit:
            self.close_connection = True
            if 0 < length <= MAX_DISCARD_BYTES:
                self._discard_body(length)
            raise HttpError(413, "payload_too_large")
        body = self.rfile.read(length) if length else b""
        try:
            return json.loads(body.decode("utf-8")) if body else {}
        except (UnicodeDecodeError, ValueError):
            raise HttpError(400, "invalid_json")

    def _drain(self) -> None:
        if self._body_read:
            return
        self._body_read = True
        try:
            length = int(self.headers.get("Content-Length", 0))
        except ValueError:
            return
        if 0 < length <= MAX_DISCARD_BYTES:
            self._discard_body(length)

    def _discard_body(self, length: int) -> None:
        remaining = length
        try:
            while remaining > 0:
                chunk = self.rfile.read(min(remaining, 64 * 1024))
                if not chunk:
                    return
                remaining -= len(chunk)
        except OSError:
            pass

    # -- authentication ---------------------------------------------------

    def _cookie(self) -> Optional[str]:
        header = self.headers.get("Cookie", "")
        for part in header.split(";"):
            name, _, value = part.strip().partition("=")
            if name == self.cookie_name:
                return value
        return None

    def _require_owner(self) -> None:
        if not self.store.session_valid(self._cookie()):
            raise HttpError(401, "unauthorized")
        if self.command not in ("GET", "HEAD"):
            self._require_same_origin()

    def _require_same_origin(self) -> None:
        if self.headers.get(CSRF_HEADER) != "1":
            raise HttpError(403, "forbidden")
        origin = self.headers.get("Origin")
        if origin and origin != "null":
            host = self.headers.get("Host", "")
            if urlparse(origin).netloc.lower() != host.lower():
                raise HttpError(403, "forbidden")

    def _require_device(self) -> str:
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            raise HttpError(401, "unauthorized")
        device_id = self.store.authenticate_device(header[7:].strip())
        if device_id is None:
            raise HttpError(401, "unauthorized")
        return device_id

    # -- dispatch -----------------------------------------------------------

    def do_GET(self) -> None:
        self._dispatch("GET")

    def do_HEAD(self) -> None:
        self._dispatch("GET")

    def do_POST(self) -> None:
        self._dispatch("POST")

    def do_PUT(self) -> None:
        self._dispatch("PUT")

    def do_DELETE(self) -> None:
        self._dispatch("DELETE")

    def _dispatch(self, method: str) -> None:
        path = urlparse(self.path).path
        try:
            if method == "GET" and path in STATIC_FILES:
                return self._static(path)
            handler, params = _match(method, path)
            if handler is None:
                raise HttpError(404 if params is None else 405, "not_found" if params is None else "method_not_allowed")
            getattr(self, handler)(*params)
        except HttpError as err:
            self._drain()
            self._json(err.status, {"error": err.code, **err.body})
        except FieldError as err:
            self._drain()
            errors: List[Dict[str, str]] = []
            collect_errors(errors, "", err)
            for item in errors:
                item["path"] = item["path"].lstrip(".")
            self._json(422, {"error": "invalid", "errors": errors})
        except ConflictError as err:
            self._drain()
            self._json(409, {"error": err.code, "message": err.message})
        except NotFoundError:
            self._drain()
            self._json(404, {"error": "not_found"})
        except Exception:
            logger.exception("unhandled error on %s %s", method, _route_label(path))
            self._drain()
            self._json(500, {"error": "internal_error"})

    def _static(self, path: str) -> None:
        name, content_type = STATIC_FILES[path]
        self._send(200, (STATIC_DIR / name).read_bytes(), content_type)

    # -- public -----------------------------------------------------------------

    def health(self) -> None:
        self._json(200, {"status": "ok", "version": PANEL_VERSION})

    def get_session(self) -> None:
        self._json(200, {
            "authenticated": self.store.session_valid(self._cookie()),
            "ownerConfigured": self.store.has_owner(),
        })

    def login(self) -> None:
        self._require_same_origin()
        if self.login_limiter.is_blocked():
            raise HttpError(429, "too_many_attempts")
        data = self._read_json()
        if not self.store.has_owner():
            raise HttpError(503, "owner_not_configured")
        password = data.get("password") if isinstance(data, dict) else None
        if not isinstance(password, str) or not self.store.check_owner_password(password):
            self.login_limiter.record_failure()
            raise HttpError(401, "invalid_credentials")
        token, expires = self.store.create_session()
        cookie = (f"{self.cookie_name}={token}; Path=/; HttpOnly; SameSite=Strict; "
                  f"Max-Age={SESSION_TTL_SECONDS}")
        if self.production:
            cookie += "; Secure"
        self._json(200, {"authenticated": True, "expiresAt": _iso(expires)}, {"Set-Cookie": cookie})

    def logout(self) -> None:
        self._require_same_origin()
        self.store.delete_session(self._cookie())
        cookie = f"{self.cookie_name}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
        if self.production:
            cookie += "; Secure"
        self._json(200, {"authenticated": False}, {"Set-Cookie": cookie})

    def pair_device(self) -> None:
        if self.pairing_limiter.is_blocked():
            raise HttpError(429, "too_many_attempts")
        data = self._read_json()
        if not isinstance(data, dict):
            raise HttpError(400, "invalid_json")
        name = data.get("deviceName")
        platform = data.get("platform")
        if not isinstance(name, str) or not _DEVICE_NAME.match(name.strip() or "") or platform not in PLATFORMS:
            raise HttpError(400, "invalid_request")
        device = self.store.redeem_pairing_code(data.get("code"), name.strip(), platform)
        if device is None:
            self.pairing_limiter.record_failure()
            # Same answer for unknown, expired and already used codes.
            raise HttpError(401, "invalid_code")
        self._json(200, {**device, "panelVersion": PANEL_VERSION})

    # -- device -----------------------------------------------------------------

    def snapshot(self) -> None:
        device_id = self._require_device()
        self._json(200, {"deviceId": device_id, **self.store.snapshot()})

    # -- owner -------------------------------------------------------------------

    def overview(self) -> None:
        self._require_owner()
        self._json(200, self.store.overview())

    def list_servers(self) -> None:
        self._require_owner()
        self._json(200, {"servers": self.store.list_servers()})

    def create_server(self) -> None:
        self._require_owner()
        self._json(201, {"server": self.store.create_server(self._read_json())})

    def update_server(self, server_id: str) -> None:
        self._require_owner()
        self._json(200, {"server": self.store.update_server(server_id, self._read_json())})

    def delete_server(self, server_id: str) -> None:
        self._require_owner()
        removed = self.store.delete_server(server_id)
        self._json(200, {"deleted": server_id, "projectsDeleted": removed})

    def list_projects(self) -> None:
        self._require_owner()
        self._json(200, {"projects": self.store.list_projects()})

    def create_project(self) -> None:
        self._require_owner()
        self._json(201, {"project": self.store.create_project(self._read_json())})

    def update_project(self, project_id: str) -> None:
        self._require_owner()
        self._json(200, {"project": self.store.update_project(project_id, self._read_json())})

    def delete_project(self, project_id: str) -> None:
        self._require_owner()
        self.store.delete_project(project_id)
        self._json(200, {"deleted": project_id})

    def import_preview(self) -> None:
        self._require_owner()
        plan = self.store.plan_import(self._read_json(MAX_IMPORT_BYTES))
        self._json(200, plan)

    def import_apply(self) -> None:
        self._require_owner()
        plan = self.store.apply_import(self._read_json(MAX_IMPORT_BYTES))
        self._json(200 if plan.get("applied") else 422, plan)

    def create_pairing_code(self) -> None:
        self._require_owner()
        code, expires = self.store.create_pairing_code()
        self._json(201, {"code": code, "expiresAt": _iso(expires)})

    def list_devices(self) -> None:
        self._require_owner()
        self._json(200, {"devices": self.store.list_devices()})

    def revoke_device(self, device_id: str) -> None:
        self._require_owner()
        self.store.revoke_device(device_id)
        self._json(200, {"revoked": device_id})


_ID = r"([a-z]{3}_[0-9a-f]{16})"
ROUTES: List[Tuple[str, "re.Pattern[str]", str]] = [
    (m, re.compile("^" + p + "$"), h)
    for m, p, h in [
        ("GET", r"/api/v1/health", "health"),
        ("GET", r"/api/v1/session", "get_session"),
        ("POST", r"/api/v1/session", "login"),
        ("DELETE", r"/api/v1/session", "logout"),
        ("GET", r"/api/v1/overview", "overview"),
        ("GET", r"/api/v1/servers", "list_servers"),
        ("POST", r"/api/v1/servers", "create_server"),
        ("PUT", r"/api/v1/servers/" + _ID, "update_server"),
        ("DELETE", r"/api/v1/servers/" + _ID, "delete_server"),
        ("GET", r"/api/v1/projects", "list_projects"),
        ("POST", r"/api/v1/projects", "create_project"),
        ("PUT", r"/api/v1/projects/" + _ID, "update_project"),
        ("DELETE", r"/api/v1/projects/" + _ID, "delete_project"),
        ("POST", r"/api/v1/import/preview", "import_preview"),
        ("POST", r"/api/v1/import/apply", "import_apply"),
        ("POST", r"/api/v1/pairing-codes", "create_pairing_code"),
        ("GET", r"/api/v1/devices", "list_devices"),
        ("DELETE", r"/api/v1/devices/" + _ID, "revoke_device"),
        ("POST", r"/api/v1/devices/pair", "pair_device"),
        ("GET", r"/api/v1/sync/snapshot", "snapshot"),
    ]
]


def _match(method: str, path: str) -> Tuple[Optional[str], Optional[Tuple[str, ...]]]:
    path_known = False
    for route_method, pattern, handler in ROUTES:
        match = pattern.match(path)
        if match:
            path_known = True
            if route_method == method:
                return handler, match.groups()
    return None, (() if path_known else None)


def _route_label(path: str) -> str:
    """Route with ids masked so logs never collect identifiers or stray input."""
    for _, pattern, handler in ROUTES:
        if pattern.match(path):
            return re.sub(_ID, ":id", path)
    return path if path in STATIC_FILES else "<unmatched>"


class _ThreadedServer(socketserver.ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class PanelService:
    def __init__(self, store: PanelStore, host: str = "127.0.0.1", port: int = 8790,
                 production: bool = False, clock: Callable[[], float] = time.monotonic):
        if not is_loopback_host(host):
            raise PanelConfigError(
                "the panel must bind to a loopback address; publish it through Caddy with HTTPS"
            )
        if production and not store.has_owner():
            raise PanelConfigError("set the owner password first: agentdeck-panel set-password")
        self.store = store
        self.host = host
        self.port = port
        self.production = production
        self._clock = clock
        self._httpd: Optional[_ThreadedServer] = None
        self._thread: Optional[threading.Thread] = None

    def _bind(self) -> None:
        handler = type("BoundPanelHandler", (PanelHandler,), {
            "store": self.store,
            "production": self.production,
            "login_limiter": FailureLimiter(max_failures=10, window_seconds=60, clock=self._clock),
            "pairing_limiter": FailureLimiter(max_failures=10, window_seconds=60, clock=self._clock),
        })
        self._httpd = _ThreadedServer((self.host, self.port), handler)
        self.port = self._httpd.server_address[1]

    def start(self) -> None:
        """Serves in a background thread (tests and labs)."""
        self._bind()
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)
        self._thread.start()

    def serve_forever(self) -> None:
        self._bind()
        self._httpd.serve_forever()

    def stop(self) -> None:
        if self._httpd:
            self._httpd.shutdown()
            self._httpd.server_close()
            self._httpd = None
