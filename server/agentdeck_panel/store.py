"""SQLite store for the AgentDeck panel.

Secrets handling:
- The owner password is stored as an scrypt hash with a random salt.
- Session tokens, pairing codes and device tokens are random values stored only
  as SHA-256 digests (high-entropy values do not need a slow KDF). Plaintext is
  returned exactly once to the caller and is never logged.
- Server and project rows hold configuration only, never SSH credentials.

Records have immutable ids (`srv_…`, `prj_…`). Deleting a record keeps a
tombstone (`deleted_at`) so paired devices learn about the removal on their next
sync instead of silently keeping a record that no longer exists in the panel.
"""

from datetime import datetime, timezone
import hashlib
import hmac
from pathlib import Path
import secrets
import sqlite3
import threading
import time
from typing import Any, Callable, Dict, List, Optional, Tuple

from push_relay.pairing import generate_pairing_code, hash_secret, normalize_pairing_code

from .validation import (
    FieldError,
    collect_errors,
    project_key,
    server_key,
    validate_project,
    validate_server,
)

SCHEMA_VERSION = 1
SESSION_TTL_SECONDS = 12 * 60 * 60
PAIRING_TTL_SECONDS = 10 * 60
MIN_PASSWORD_LENGTH = 12
MAX_IMPORT_SERVERS = 200
MAX_IMPORT_PROJECTS = 500
SESSION_PREFIX = "ads_"
DEVICE_TOKEN_PREFIX = "add_"
_SCRYPT = {"n": 2**14, "r": 8, "p": 1}


class ConflictError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


class NotFoundError(Exception):
    pass


def _iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    digest = hashlib.scrypt(password.encode("utf-8"), salt=salt, dklen=32, **_SCRYPT)
    return "scrypt${n}${r}${p}${salt}${digest}".format(
        salt=salt.hex(), digest=digest.hex(), **_SCRYPT
    )


def verify_password(password: str, encoded: str) -> bool:
    try:
        scheme, n, r, p, salt, digest = encoded.split("$")
        if scheme != "scrypt":
            return False
        candidate = hashlib.scrypt(
            password.encode("utf-8"),
            salt=bytes.fromhex(salt),
            n=int(n),
            r=int(r),
            p=int(p),
            dklen=32,
        )
    except (ValueError, TypeError):
        return False
    return hmac.compare_digest(candidate.hex(), digest)


def _new_id(prefix: str) -> str:
    return prefix + secrets.token_hex(8)


class PanelStore:
    def __init__(self, db_path: str = ":memory:", clock: Callable[[], float] = time.time):
        self.db_path = db_path
        self._clock = clock
        self._lock = threading.RLock()
        if db_path != ":memory:":
            Path(db_path).parent.mkdir(parents=True, exist_ok=True)
        self._conn = sqlite3.connect(db_path, check_same_thread=False, isolation_level=None)
        self._conn.row_factory = sqlite3.Row
        try:
            self._init_schema()
        except BaseException:
            self._conn.close()
            raise

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    # -- schema --------------------------------------------------------

    def _init_schema(self) -> None:
        with self._lock:
            c = self._conn
            c.execute("PRAGMA foreign_keys = ON")
            c.executescript(
                """
                CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS sessions (
                    token_hash TEXT PRIMARY KEY, created_at REAL NOT NULL, expires_at REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS servers (
                    id TEXT PRIMARY KEY, name TEXT NOT NULL, host TEXT NOT NULL, port INTEGER NOT NULL,
                    username TEXT NOT NULL, environment TEXT NOT NULL, auth_method TEXT NOT NULL,
                    created_at REAL NOT NULL, updated_at REAL NOT NULL, deleted_at REAL);
                CREATE TABLE IF NOT EXISTS projects (
                    id TEXT PRIMARY KEY, name TEXT NOT NULL, server_id TEXT NOT NULL REFERENCES servers(id),
                    path TEXT NOT NULL, repository_url TEXT, branch TEXT, preferred_agent TEXT,
                    environment TEXT, created_at REAL NOT NULL, updated_at REAL NOT NULL, deleted_at REAL);
                CREATE TABLE IF NOT EXISTS pairing_codes (
                    code_hash TEXT PRIMARY KEY, created_at REAL NOT NULL, expires_at REAL NOT NULL,
                    used_at REAL);
                CREATE TABLE IF NOT EXISTS devices (
                    id TEXT PRIMARY KEY, name TEXT NOT NULL, platform TEXT NOT NULL,
                    token_hash TEXT NOT NULL UNIQUE, created_at REAL NOT NULL, last_seen_at REAL,
                    revoked_at REAL);
                """
            )
            row = c.execute("SELECT value FROM meta WHERE key='schema'").fetchone()
            if row is None:
                c.execute("INSERT INTO meta VALUES ('schema', ?)", (str(SCHEMA_VERSION),))
                c.execute("INSERT INTO meta VALUES ('revision', '0')")
            elif int(row["value"]) > SCHEMA_VERSION:
                raise RuntimeError("panel database is newer than this panel version")

    def _now(self) -> float:
        return float(self._clock())

    def _meta(self, key: str) -> Optional[str]:
        row = self._conn.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone()
        return row["value"] if row else None

    def revision(self) -> int:
        with self._lock:
            return int(self._meta("revision") or 0)

    def _bump_revision(self) -> int:
        value = int(self._meta("revision") or 0) + 1
        self._conn.execute("UPDATE meta SET value=? WHERE key='revision'", (str(value),))
        return value

    # -- owner ----------------------------------------------------------

    def has_owner(self) -> bool:
        with self._lock:
            return self._meta("owner_password") is not None

    def set_owner_password(self, password: str) -> None:
        if len(password) < MIN_PASSWORD_LENGTH:
            raise ValueError(f"password must have at least {MIN_PASSWORD_LENGTH} characters")
        encoded = hash_password(password)
        with self._lock:
            self._conn.execute(
                "INSERT INTO meta VALUES ('owner_password', ?) "
                "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                (encoded,),
            )
            # A new password invalidates every open session.
            self._conn.execute("DELETE FROM sessions")

    def check_owner_password(self, password: str) -> bool:
        with self._lock:
            encoded = self._meta("owner_password")
        if encoded is None:
            # Burn comparable time so a missing owner is not observable by timing.
            verify_password(password, hash_password("x" * MIN_PASSWORD_LENGTH))
            return False
        return verify_password(password, encoded)

    def create_session(self) -> Tuple[str, float]:
        token = SESSION_PREFIX + secrets.token_urlsafe(32)
        now = self._now()
        expires = now + SESSION_TTL_SECONDS
        with self._lock:
            self._conn.execute("DELETE FROM sessions WHERE expires_at <= ?", (now,))
            self._conn.execute(
                "INSERT INTO sessions VALUES (?, ?, ?)", (hash_secret(token), now, expires)
            )
        return token, expires

    def session_valid(self, token: Optional[str]) -> bool:
        if not token or not token.startswith(SESSION_PREFIX):
            return False
        with self._lock:
            row = self._conn.execute(
                "SELECT expires_at FROM sessions WHERE token_hash=?", (hash_secret(token),)
            ).fetchone()
        return row is not None and row["expires_at"] > self._now()

    def delete_session(self, token: Optional[str]) -> None:
        if not token:
            return
        with self._lock:
            self._conn.execute("DELETE FROM sessions WHERE token_hash=?", (hash_secret(token),))

    # -- servers --------------------------------------------------------

    @staticmethod
    def _server_row(row: sqlite3.Row) -> Dict[str, Any]:
        return {
            "id": row["id"],
            "name": row["name"],
            "host": row["host"],
            "port": row["port"],
            "username": row["username"],
            "environment": row["environment"],
            "authMethod": row["auth_method"],
            "updatedAt": _iso(row["updated_at"]),
        }

    @staticmethod
    def _project_row(row: sqlite3.Row) -> Dict[str, Any]:
        return {
            "id": row["id"],
            "name": row["name"],
            "serverId": row["server_id"],
            "path": row["path"],
            "repositoryUrl": row["repository_url"],
            "branch": row["branch"],
            "preferredAgent": row["preferred_agent"],
            "environment": row["environment"],
            "updatedAt": _iso(row["updated_at"]),
        }

    def list_servers(self) -> List[Dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM servers WHERE deleted_at IS NULL ORDER BY lower(name)"
            ).fetchall()
        return [self._server_row(r) for r in rows]

    def list_projects(self) -> List[Dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM projects WHERE deleted_at IS NULL ORDER BY lower(name)"
            ).fetchall()
        return [self._project_row(r) for r in rows]

    def _live_server(self, server_id: str) -> Optional[sqlite3.Row]:
        return self._conn.execute(
            "SELECT * FROM servers WHERE id=? AND deleted_at IS NULL", (server_id,)
        ).fetchone()

    def _find_server_by_key(self, key: Tuple[str, int, str], exclude: Optional[str] = None) -> Optional[str]:
        for row in self._conn.execute(
            "SELECT id, host, port, username FROM servers WHERE deleted_at IS NULL"
        ):
            if row["id"] != exclude and server_key(
                {"host": row["host"], "port": row["port"], "username": row["username"]}
            ) == key:
                return row["id"]
        return None

    def _find_project_by_key(self, key: Tuple[str, str], exclude: Optional[str] = None) -> Optional[str]:
        row = self._conn.execute(
            "SELECT id FROM projects WHERE deleted_at IS NULL AND server_id=? AND path=? AND id<>?",
            (key[0], key[1], exclude or ""),
        ).fetchone()
        return row["id"] if row else None

    def _write_server(self, server_id: Optional[str], data: Dict[str, Any]) -> str:
        duplicate = self._find_server_by_key(server_key(data), exclude=server_id)
        if duplicate:
            raise ConflictError(
                "duplicate_server", "Ya existe un servidor con el mismo host, puerto y usuario."
            )
        now = self._now()
        values = (
            data["name"], data["host"], data["port"], data["username"],
            data["environment"], data["authMethod"],
        )
        if server_id is None:
            server_id = _new_id("srv_")
            self._conn.execute(
                "INSERT INTO servers VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)",
                (server_id, *values, now, now),
            )
        else:
            self._conn.execute(
                "UPDATE servers SET name=?, host=?, port=?, username=?, environment=?, "
                "auth_method=?, updated_at=? WHERE id=? AND deleted_at IS NULL",
                (*values, now, server_id),
            )
        return server_id

    def _write_project(self, project_id: Optional[str], data: Dict[str, Any]) -> str:
        if not data.get("serverId") or self._live_server(data["serverId"]) is None:
            raise FieldError("serverId", "Elegí un servidor existente.")
        if self._find_project_by_key(project_key(data), exclude=project_id):
            raise ConflictError(
                "duplicate_project", "Ese servidor ya tiene un proyecto con la misma ruta."
            )
        now = self._now()
        values = (
            data["name"], data["serverId"], data["path"], data["repositoryUrl"],
            data["branch"], data["preferredAgent"], data["environment"],
        )
        if project_id is None:
            project_id = _new_id("prj_")
            self._conn.execute(
                "INSERT INTO projects VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)",
                (project_id, *values, now, now),
            )
        else:
            self._conn.execute(
                "UPDATE projects SET name=?, server_id=?, path=?, repository_url=?, branch=?, "
                "preferred_agent=?, environment=?, updated_at=? WHERE id=? AND deleted_at IS NULL",
                (*values, now, project_id),
            )
        return project_id

    def create_server(self, payload: Any) -> Dict[str, Any]:
        data = validate_server(payload)
        with self._lock, self._transaction():
            server_id = self._write_server(None, data)
            self._bump_revision()
            return self._server_row(self._live_server(server_id))

    def update_server(self, server_id: str, payload: Any) -> Dict[str, Any]:
        data = validate_server(payload)
        with self._lock, self._transaction():
            if self._live_server(server_id) is None:
                raise NotFoundError(server_id)
            self._write_server(server_id, data)
            self._bump_revision()
            return self._server_row(self._live_server(server_id))

    def delete_server(self, server_id: str) -> int:
        """Soft-deletes the server and its projects; returns how many projects went with it."""
        with self._lock, self._transaction():
            if self._live_server(server_id) is None:
                raise NotFoundError(server_id)
            now = self._now()
            cursor = self._conn.execute(
                "UPDATE projects SET deleted_at=? WHERE server_id=? AND deleted_at IS NULL",
                (now, server_id),
            )
            self._conn.execute("UPDATE servers SET deleted_at=? WHERE id=?", (now, server_id))
            self._bump_revision()
            return cursor.rowcount

    def create_project(self, payload: Any) -> Dict[str, Any]:
        data = validate_project(payload)
        with self._lock, self._transaction():
            project_id = self._write_project(None, data)
            self._bump_revision()
            return self._project_row(self._project(project_id))

    def update_project(self, project_id: str, payload: Any) -> Dict[str, Any]:
        data = validate_project(payload)
        with self._lock, self._transaction():
            if self._project(project_id) is None:
                raise NotFoundError(project_id)
            self._write_project(project_id, data)
            self._bump_revision()
            return self._project_row(self._project(project_id))

    def delete_project(self, project_id: str) -> None:
        with self._lock, self._transaction():
            if self._project(project_id) is None:
                raise NotFoundError(project_id)
            self._conn.execute(
                "UPDATE projects SET deleted_at=? WHERE id=?", (self._now(), project_id)
            )
            self._bump_revision()

    def _project(self, project_id: str) -> Optional[sqlite3.Row]:
        return self._conn.execute(
            "SELECT * FROM projects WHERE id=? AND deleted_at IS NULL", (project_id,)
        ).fetchone()

    def _transaction(self):
        store = self

        class _Tx:
            def __enter__(self_inner):
                store._conn.execute("BEGIN IMMEDIATE")

            def __exit__(self_inner, exc_type, exc, tb):
                store._conn.execute("ROLLBACK" if exc_type else "COMMIT")
                return False

        return _Tx()

    # -- JSON import ------------------------------------------------------

    def plan_import(self, document: Any) -> Dict[str, Any]:
        """Validates an import document and describes what applying it would do.

        Matching rules (no duplicates on repeated imports):
        - a record with `id` updates that record (it must exist);
        - otherwise servers match on host + port + username and projects on
          server + path; a match is updated, anything else is created.
        Projects reference servers by `serverId` or by a `server` key declared
        on a server of the same document.
        """
        with self._lock:
            return self._plan_import(document)

    def _plan_import(self, document: Any) -> Dict[str, Any]:
        errors: List[Dict[str, str]] = []
        result: Dict[str, Any] = {"valid": False, "errors": errors, "servers": [], "projects": []}
        if not isinstance(document, dict):
            errors.append({"path": "", "message": "El documento tiene que ser un objeto JSON."})
            return result
        unknown = set(document) - {"schemaVersion", "servers", "projects"}
        for key in sorted(unknown):
            errors.append({"path": key, "message": "Campo desconocido."})
        if document.get("schemaVersion", 1) != 1:
            errors.append({"path": "schemaVersion", "message": "Solo se admite la versión 1."})
        servers = document.get("servers", [])
        projects = document.get("projects", [])
        if not isinstance(servers, list) or not isinstance(projects, list):
            errors.append({"path": "", "message": "servers y projects tienen que ser listas."})
            return result
        if len(servers) > MAX_IMPORT_SERVERS or len(projects) > MAX_IMPORT_PROJECTS:
            errors.append({"path": "", "message": "Demasiados registros en un solo archivo."})
            return result

        keys: Dict[str, Dict[str, Any]] = {}
        seen_servers: Dict[Tuple[str, int, str], int] = {}
        for index, raw in enumerate(servers):
            prefix = f"servers[{index}]"
            try:
                if not isinstance(raw, dict):
                    raise FieldError("", "Cada servidor tiene que ser un objeto.")
                fields = {k: v for k, v in raw.items() if k not in ("id", "key")}
                data = validate_server(fields)
            except FieldError as error:
                collect_errors(errors, prefix, error)
                continue
            target = raw.get("id")
            if target is not None:
                if not isinstance(target, str) or self._live_server(target) is None:
                    errors.append({"path": prefix + ".id", "message": "No existe un servidor con ese id."})
                    continue
            else:
                target = self._find_server_by_key(server_key(data))
            natural = server_key(data)
            if natural in seen_servers:
                errors.append({"path": prefix, "message": f"Repite el servidor de servers[{seen_servers[natural]}]."})
                continue
            seen_servers[natural] = index
            other = self._find_server_by_key(natural, exclude=target)
            if other:
                errors.append({"path": prefix, "message": "Otro servidor ya usa ese host, puerto y usuario."})
                continue
            entry = self._describe(index, target, data, self._server_row(self._live_server(target)) if target else None)
            result["servers"].append(entry)
            key = raw.get("key")
            if key is not None:
                if not isinstance(key, str) or not key.strip() or key in keys:
                    errors.append({"path": prefix + ".key", "message": "La clave tiene que ser texto único dentro del archivo."})
                else:
                    keys[key] = entry

        seen_projects: Dict[Tuple[str, str], int] = {}
        for index, raw in enumerate(projects):
            prefix = f"projects[{index}]"
            try:
                if not isinstance(raw, dict):
                    raise FieldError("", "Cada proyecto tiene que ser un objeto.")
                fields = {k: v for k, v in raw.items() if k not in ("id", "server")}
                data = validate_project(fields)
            except FieldError as error:
                collect_errors(errors, prefix, error)
                continue
            server_ref = raw.get("server")
            server_entry = None
            if data["serverId"]:
                if self._live_server(data["serverId"]) is None:
                    errors.append({"path": prefix + ".serverId", "message": "No existe un servidor con ese id."})
                    continue
            elif isinstance(server_ref, str) and server_ref in keys:
                server_entry = keys[server_ref]
                data["serverId"] = server_entry.get("id")
            else:
                errors.append({
                    "path": prefix + ".server",
                    "message": "Indicá serverId o la key de un servidor del mismo archivo.",
                })
                continue
            target = raw.get("id")
            if target is not None:
                if not isinstance(target, str) or self._project(target) is None:
                    errors.append({"path": prefix + ".id", "message": "No existe un proyecto con ese id."})
                    continue
            elif data["serverId"]:
                target = self._find_project_by_key(project_key(data))
            natural = (data["serverId"] or f"new:{server_ref}", data["path"])
            if natural in seen_projects:
                errors.append({"path": prefix, "message": f"Repite el proyecto de projects[{seen_projects[natural]}]."})
                continue
            seen_projects[natural] = index
            if data["serverId"] and self._find_project_by_key(project_key(data), exclude=target):
                errors.append({"path": prefix, "message": "Otro proyecto ya usa esa ruta en ese servidor."})
                continue
            current = self._project_row(self._project(target)) if target else None
            entry = self._describe(index, target, data, current)
            entry["serverRef"] = server_ref if server_entry is not None else None
            entry["serverName"] = (
                server_entry["record"]["name"] if server_entry is not None
                else self._live_server(data["serverId"])["name"]
            )
            result["projects"].append(entry)

        result["valid"] = not errors
        return result

    @staticmethod
    def _describe(index: int, target: Optional[str], data: Dict[str, Any], current: Optional[Dict[str, Any]]) -> Dict[str, Any]:
        if current is None:
            return {
                "index": index,
                "action": "create",
                "id": None,
                "record": data,
                "changes": sorted(k for k, v in data.items() if v is not None and k != "serverId"),
            }
        changes = sorted(k for k, v in data.items() if current.get(k) != v)
        return {
            "index": index,
            "action": "update" if changes else "unchanged",
            "id": target,
            "record": data,
            "changes": changes,
        }

    def apply_import(self, document: Any) -> Dict[str, Any]:
        with self._lock, self._transaction():
            plan = self._plan_import(document)
            if not plan["valid"]:
                return plan
            new_server_ids: Dict[str, str] = {}
            for entry in plan["servers"]:
                if entry["action"] == "unchanged":
                    continue
                entry["id"] = self._write_server(entry["id"], entry["record"])
            refs = {raw.get("key"): entry["id"] for raw, entry in zip(document.get("servers", []), plan["servers"])}
            new_server_ids.update({k: v for k, v in refs.items() if k})
            for entry in plan["projects"]:
                record = dict(entry["record"])
                if not record["serverId"]:
                    record["serverId"] = new_server_ids[entry["serverRef"]]
                    # A brand-new server cannot have matching projects yet.
                    entry["id"] = None
                if entry["action"] == "unchanged":
                    continue
                entry["id"] = self._write_project(entry["id"], record)
            if any(e["action"] != "unchanged" for e in plan["servers"] + plan["projects"]):
                self._bump_revision()
            plan["revision"] = int(self._meta("revision") or 0)
            plan["applied"] = True
            return plan

    # -- pairing and devices ----------------------------------------------

    def create_pairing_code(self) -> Tuple[str, float]:
        code = generate_pairing_code()
        now = self._now()
        expires = now + PAIRING_TTL_SECONDS
        with self._lock:
            self._conn.execute("DELETE FROM pairing_codes WHERE expires_at <= ?", (now - 86400,))
            self._conn.execute(
                "INSERT INTO pairing_codes VALUES (?, ?, ?, NULL)",
                (hash_secret(normalize_pairing_code(code)), now, expires),
            )
        return code, expires

    def redeem_pairing_code(self, code: Any, name: str, platform: str) -> Optional[Dict[str, str]]:
        """Consumes a valid code exactly once and returns the new device token."""
        normalized = normalize_pairing_code(code)
        if normalized is None:
            return None
        now = self._now()
        with self._lock, self._transaction():
            cursor = self._conn.execute(
                "UPDATE pairing_codes SET used_at=? WHERE code_hash=? AND used_at IS NULL AND expires_at > ?",
                (now, hash_secret(normalized), now),
            )
            if cursor.rowcount != 1:
                return None
            device_id = _new_id("dev_")
            token = DEVICE_TOKEN_PREFIX + secrets.token_urlsafe(32)
            self._conn.execute(
                "INSERT INTO devices VALUES (?, ?, ?, ?, ?, NULL, NULL)",
                (device_id, name, platform, hash_secret(token), now),
            )
        return {"deviceId": device_id, "deviceToken": token}

    def authenticate_device(self, token: Optional[str]) -> Optional[str]:
        if not token or not token.startswith(DEVICE_TOKEN_PREFIX):
            return None
        with self._lock:
            row = self._conn.execute(
                "SELECT id FROM devices WHERE token_hash=? AND revoked_at IS NULL",
                (hash_secret(token),),
            ).fetchone()
            if row is None:
                return None
            self._conn.execute("UPDATE devices SET last_seen_at=? WHERE id=?", (self._now(), row["id"]))
            return row["id"]

    def list_devices(self) -> List[Dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM devices WHERE revoked_at IS NULL ORDER BY created_at DESC"
            ).fetchall()
        return [
            {
                "id": r["id"],
                "name": r["name"],
                "platform": r["platform"],
                "pairedAt": _iso(r["created_at"]),
                "lastSyncAt": _iso(r["last_seen_at"]) if r["last_seen_at"] else None,
            }
            for r in rows
        ]

    def revoke_device(self, device_id: str) -> None:
        with self._lock:
            cursor = self._conn.execute(
                "UPDATE devices SET revoked_at=? WHERE id=? AND revoked_at IS NULL",
                (self._now(), device_id),
            )
            if cursor.rowcount != 1:
                raise NotFoundError(device_id)

    def active_pairing_codes(self) -> int:
        with self._lock:
            row = self._conn.execute(
                "SELECT COUNT(*) AS n FROM pairing_codes WHERE used_at IS NULL AND expires_at > ?",
                (self._now(),),
            ).fetchone()
        return row["n"]

    # -- read models -------------------------------------------------------

    def snapshot(self) -> Dict[str, Any]:
        with self._lock:
            deleted_servers = [r["id"] for r in self._conn.execute(
                "SELECT id FROM servers WHERE deleted_at IS NOT NULL ORDER BY id")]
            deleted_projects = [r["id"] for r in self._conn.execute(
                "SELECT id FROM projects WHERE deleted_at IS NOT NULL ORDER BY id")]
            return {
                "schemaVersion": 1,
                "revision": int(self._meta("revision") or 0),
                "generatedAt": _iso(self._now()),
                "servers": self.list_servers(),
                "projects": self.list_projects(),
                "deleted": {"servers": deleted_servers, "projects": deleted_projects},
            }

    def overview(self) -> Dict[str, Any]:
        servers = self.list_servers()
        projects = self.list_projects()
        devices = self.list_devices()
        used = {p["serverId"] for p in projects}
        attention = []
        for server in servers:
            if server["id"] not in used:
                attention.append({
                    "kind": "serverWithoutProjects",
                    "id": server["id"],
                    "message": f"{server['name']} no tiene proyectos.",
                })
        for project in projects:
            missing = [label for key, label in (
                ("repositoryUrl", "repositorio"),
                ("branch", "rama"),
                ("preferredAgent", "agente preferido"),
            ) if not project[key]]
            if missing:
                attention.append({
                    "kind": "projectIncomplete",
                    "id": project["id"],
                    "message": f"{project['name']}: falta " + ", ".join(missing) + ".",
                })
        if not devices:
            attention.append({
                "kind": "noDevices",
                "id": None,
                "message": "Todavía no vinculaste ningún dispositivo.",
            })
        return {
            "revision": self.revision(),
            "counts": {"servers": len(servers), "projects": len(projects), "devices": len(devices)},
            "attention": attention,
        }
