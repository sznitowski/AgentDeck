"""Validation of shared configuration records (servers and projects).

The panel stores configuration only. Any field that looks like a credential is
rejected explicitly so private keys, passwords, passphrases and tokens can never
be stored here or travel to devices through the sync snapshot.
"""

import ipaddress
import re
from typing import Any, Dict, List, Optional, Tuple

ENVIRONMENTS = ("development", "staging", "production")
AUTH_METHODS = ("privateKey", "password")
# Agent provider ids understood by the iOS app (lib/features/agents/providers).
AGENTS = ("claude", "codex", "opencode", "antigravity")

SERVER_FIELDS = ("name", "host", "port", "username", "environment", "authMethod")
PROJECT_FIELDS = (
    "name",
    "serverId",
    "path",
    "repositoryUrl",
    "branch",
    "preferredAgent",
    "environment",
)

_CREDENTIAL_HINTS = (
    "password",
    "passphrase",
    "privatekey",
    "private_key",
    "secret",
    "token",
    "credential",
    "pem",
    "apikey",
    "api_key",
)

_CONTROL = re.compile(r"[\x00-\x1f\x7f]")
_HOSTNAME = re.compile(
    r"^(?=.{1,253}$)([A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)"
    r"(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\.?$"
)
_USERNAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_.-]{0,31}$")
_BRANCH = re.compile(r"^[A-Za-z0-9._/-]{1,200}$")
_SCP_REPO = re.compile(r"^[A-Za-z0-9_.-]+@[A-Za-z0-9.-]+:[A-Za-z0-9_./~-]+$")
_URL_REPO = re.compile(
    r"^(https|ssh)://([^/@\s]+@)?[A-Za-z0-9.-]+(:\d{1,5})?/[A-Za-z0-9_./~-]+$"
)


class FieldError(Exception):
    def __init__(self, field: str, message: str):
        super().__init__(message)
        self.field = field
        self.message = message


def looks_like_credential_field(name: str) -> bool:
    lowered = name.lower().replace("-", "").replace(" ", "")
    return any(hint.replace("_", "") in lowered for hint in _CREDENTIAL_HINTS)


def _text(data: Dict[str, Any], field: str, *, max_len: int, required: bool = True) -> Optional[str]:
    value = data.get(field)
    if value is None or (isinstance(value, str) and not value.strip()):
        if required:
            raise FieldError(field, "Es obligatorio.")
        return None
    if not isinstance(value, str):
        raise FieldError(field, "Tiene que ser texto.")
    value = value.strip()
    if len(value) > max_len:
        raise FieldError(field, f"Admite hasta {max_len} caracteres.")
    if _CONTROL.search(value):
        raise FieldError(field, "Contiene caracteres de control.")
    return value


def _choice(data: Dict[str, Any], field: str, options: Tuple[str, ...], default: Optional[str]) -> Optional[str]:
    value = data.get(field, default)
    if value is None or value == "":
        return default
    if value not in options:
        raise FieldError(field, "Tiene que ser uno de: " + ", ".join(options) + ".")
    return value


def _reject_unknown(data: Dict[str, Any], allowed: Tuple[str, ...], extra: Tuple[str, ...] = ()) -> None:
    for key in data:
        if key in allowed or key in extra:
            continue
        if looks_like_credential_field(key):
            raise FieldError(
                key,
                "El panel no guarda credenciales. Configurá el acceso SSH en el iPhone.",
            )
        raise FieldError(key, "Campo desconocido.")


def validate_host(value: str) -> str:
    candidate = value.strip()
    if candidate.startswith("[") and candidate.endswith("]"):
        candidate = candidate[1:-1]
    try:
        return str(ipaddress.ip_address(candidate))
    except ValueError:
        pass
    if "://" in value or "@" in value or "/" in value or ":" in value:
        raise FieldError("host", "Escribí solo la IP o el dominio, sin usuario, puerto ni esquema.")
    if not _HOSTNAME.match(candidate):
        raise FieldError("host", "No es una IP ni un dominio válido.")
    return candidate.lower().rstrip(".")


def validate_server(data: Any, *, extra: Tuple[str, ...] = ()) -> Dict[str, Any]:
    if not isinstance(data, dict):
        raise FieldError("", "Cada servidor tiene que ser un objeto.")
    _reject_unknown(data, SERVER_FIELDS, extra)
    name = _text(data, "name", max_len=80)
    host = validate_host(_text(data, "host", max_len=253) or "")
    port = data.get("port", 22)
    if isinstance(port, str) and port.strip().isdigit():
        port = int(port.strip())
    if not isinstance(port, int) or isinstance(port, bool) or not 1 <= port <= 65535:
        raise FieldError("port", "Tiene que ser un número entre 1 y 65535.")
    username = _text(data, "username", max_len=32)
    if not _USERNAME.match(username or ""):
        raise FieldError("username", "No es un usuario Linux válido.")
    return {
        "name": name,
        "host": host,
        "port": port,
        "username": username,
        "environment": _choice(data, "environment", ENVIRONMENTS, "development"),
        "authMethod": _choice(data, "authMethod", AUTH_METHODS, "privateKey"),
    }


def validate_path(value: Optional[str]) -> str:
    if not value or not value.startswith("/"):
        raise FieldError("path", "Tiene que ser una ruta absoluta de Linux, como /home/usuario/proyecto.")
    if len(value) > 1024:
        raise FieldError("path", "Es demasiado larga.")
    parts = value.split("/")
    if any(part in (".", "..") for part in parts):
        raise FieldError("path", "No puede contener . ni ..")
    normalized = "/" + "/".join(part for part in parts if part)
    return normalized


def validate_repository_url(value: Optional[str]) -> Optional[str]:
    if value is None:
        return None
    if value.startswith("https://"):
        authority = value[len("https://"):].split("/", 1)[0]
        if "@" in authority:
            raise FieldError(
                "repositoryUrl",
                "No incluyas usuario ni token en la URL; la autenticación de Git queda en el servidor.",
            )
    if _URL_REPO.match(value) or _SCP_REPO.match(value):
        return value
    raise FieldError("repositoryUrl", "Usá una URL https://, ssh:// o git@host:ruta.")


def validate_branch(value: Optional[str]) -> Optional[str]:
    if value is None:
        return None
    if (
        not _BRANCH.match(value)
        or value.startswith(("-", "/"))
        or value.endswith(("/", ".lock", "."))
        or ".." in value
        or "//" in value
    ):
        raise FieldError("branch", "No es un nombre de rama válido.")
    return value


def validate_project(data: Any, *, extra: Tuple[str, ...] = ()) -> Dict[str, Any]:
    """Validates a project; `serverId` presence is checked by the caller."""
    if not isinstance(data, dict):
        raise FieldError("", "Cada proyecto tiene que ser un objeto.")
    _reject_unknown(data, PROJECT_FIELDS, extra)
    return {
        "name": _text(data, "name", max_len=80),
        "serverId": _text(data, "serverId", max_len=64, required=False),
        "path": validate_path(_text(data, "path", max_len=1024)),
        "repositoryUrl": validate_repository_url(
            _text(data, "repositoryUrl", max_len=500, required=False)
        ),
        "branch": validate_branch(_text(data, "branch", max_len=200, required=False)),
        "preferredAgent": _choice(data, "preferredAgent", AGENTS, None),
        "environment": _choice(data, "environment", ENVIRONMENTS, None),
    }


def server_key(record: Dict[str, Any]) -> Tuple[str, int, str]:
    """Natural identity used to match imports without ids."""
    return (record["host"].lower(), int(record["port"]), record["username"])


def project_key(record: Dict[str, Any]) -> Tuple[str, str]:
    return (record["serverId"], record["path"])


def collect_errors(errors: List[Dict[str, str]], prefix: str, error: FieldError) -> None:
    path = f"{prefix}.{error.field}" if error.field else prefix
    errors.append({"path": path, "message": error.message})
