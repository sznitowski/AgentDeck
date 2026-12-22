"""Status, backup and restore of the panel database (operator tooling).

- `inspect_database` opens the file read-only, runs SQLite's integrity check and
  returns counts only. It never returns password hashes, token hashes or codes.
- `backup_database` takes a consistent copy with SQLite's online backup API, so
  it can run while the panel is serving. The copy is created with mode 0600.
- `restore_database` must run with the panel stopped. It never undoes a
  revocation: devices revoked in the current database stay revoked in the
  restored one, also when a crash left a rollback journal behind. It also
  closes every owner session and drops unused pairing codes, and moves the
  current database (with its journal) aside instead of deleting it.
"""

from datetime import datetime, timezone
import os
from pathlib import Path
import shutil
import sqlite3
import tempfile
from typing import Any, Dict, List, Optional, Tuple, Union

from .store import SCHEMA_VERSION

PathLike = Union[str, Path]
REQUIRED_TABLES = {"meta", "sessions", "servers", "projects", "pairing_codes", "devices"}


class MaintenanceError(Exception):
    """A database that cannot be used safely; the message is shown to the operator."""


def _connect_read_only(path: PathLike) -> sqlite3.Connection:
    resolved = Path(path)
    if not resolved.is_file():
        raise MaintenanceError(f"No existe el archivo {path}.")
    uri = resolved.resolve().as_uri() + "?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    conn.row_factory = sqlite3.Row
    return conn


def _summary(conn: sqlite3.Connection) -> Dict[str, Any]:
    try:
        integrity = conn.execute("PRAGMA integrity_check").fetchone()[0]
    except sqlite3.DatabaseError as error:
        raise MaintenanceError("El archivo no es una base SQLite legible.") from error
    if integrity != "ok":
        raise MaintenanceError("La base está dañada (falló integrity_check).")
    tables = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    if not REQUIRED_TABLES <= tables:
        raise MaintenanceError("El archivo no es una base del panel de AgentDeck.")
    meta = {row["key"]: row["value"] for row in conn.execute("SELECT key, value FROM meta")}
    try:
        schema = int(meta.get("schema", "0"))
        revision = int(meta.get("revision", "0"))
    except ValueError as error:
        raise MaintenanceError("La base tiene metadatos inválidos.") from error
    if schema < 1:
        raise MaintenanceError("La base no tiene versión de esquema.")
    if schema > SCHEMA_VERSION:
        raise MaintenanceError(
            f"La base usa el esquema {schema} y esta versión del panel solo conoce hasta el {SCHEMA_VERSION}."
        )

    def count(sql: str) -> int:
        return int(conn.execute(sql).fetchone()[0])

    return {
        "schemaVersion": schema,
        "revision": revision,
        "ownerConfigured": "owner_password" in meta,
        "servers": count("SELECT COUNT(*) FROM servers WHERE deleted_at IS NULL"),
        "projects": count("SELECT COUNT(*) FROM projects WHERE deleted_at IS NULL"),
        "devices": count("SELECT COUNT(*) FROM devices WHERE revoked_at IS NULL"),
        "revokedDevices": count("SELECT COUNT(*) FROM devices WHERE revoked_at IS NOT NULL"),
    }


def inspect_database(path: PathLike) -> Dict[str, Any]:
    """Validates a panel database (live or backup) and returns non-secret counts."""
    try:
        conn = _connect_read_only(path)
    except sqlite3.Error as error:
        raise MaintenanceError(f"No se pudo abrir {path}.") from error
    try:
        return _summary(conn)
    except sqlite3.Error as error:
        raise MaintenanceError(f"No se pudo leer {path}.") from error
    finally:
        conn.close()


def _create_private_file(path: Path) -> None:
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.close(fd)


def _journal_of(path: Path) -> Path:
    return path.with_name(path.name + "-journal")


def _discard(path: Path) -> None:
    for candidate in (path, _journal_of(path)):
        try:
            candidate.unlink()
        except FileNotFoundError:
            pass


def _copy_database(source: PathLike, target: Path) -> None:
    """Consistent copy through the online backup API into a new 0600 file."""
    _discard(target)
    _create_private_file(target)
    try:
        src = _connect_read_only(source)
        try:
            dst = sqlite3.connect(str(target))
            try:
                src.backup(dst)
            finally:
                dst.close()
        finally:
            src.close()
    except sqlite3.Error as error:
        _discard(target)
        raise MaintenanceError(f"No se pudo copiar {source}.") from error
    except BaseException:
        _discard(target)
        raise


def backup_database(source: PathLike, destination: PathLike) -> Dict[str, Any]:
    """Copies a live panel database to `destination` (which must not exist)."""
    dest = Path(destination)
    if dest.exists():
        raise MaintenanceError(f"Ya existe {destination}; elegí otro nombre.")
    inspect_database(source)
    partial = dest.with_name(dest.name + ".partial")
    _copy_database(source, partial)
    try:
        summary = inspect_database(partial)
    except BaseException:
        _discard(partial)
        raise
    os.replace(partial, dest)
    return summary


def _stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")


def _revocations(conn: sqlite3.Connection) -> List[Tuple[str, str]]:
    try:
        _summary(conn)
        return [(row["id"], row["revoked_at"]) for row in conn.execute(
            "SELECT id, revoked_at FROM devices WHERE revoked_at IS NOT NULL")]
    finally:
        conn.close()


def _current_revocations(live: Path) -> Optional[List[Tuple[str, str]]]:
    """Devices revoked in the current database, or None if it cannot be read.

    A rollback journal left by a crash makes read-only access fail. Then both
    files are copied to a private directory and the copy is opened read-write,
    so SQLite rolls the journal back there; the current files are not modified.
    """
    try:
        if not _journal_of(live).exists():
            return _revocations(_connect_read_only(live))
        # A failed cleanup of the private copy must not discard what was read.
        with tempfile.TemporaryDirectory(dir=str(live.parent), ignore_cleanup_errors=True) as tmp:
            copy = Path(tmp) / live.name
            shutil.copyfile(live, copy)
            shutil.copyfile(_journal_of(live), _journal_of(copy))
            conn = sqlite3.connect(str(copy))
            conn.row_factory = sqlite3.Row
            return _revocations(conn)
    except (MaintenanceError, sqlite3.Error, OSError):
        return None


def restore_database(backup: PathLike, live: PathLike,
                     keep_previous: Optional[PathLike] = None) -> Dict[str, Any]:
    """Replaces the live database with a verified backup. Run with the panel stopped.

    The current database and a leftover rollback journal are moved to
    `keep_previous` (+ `-journal`), or next to it with a `.pre-restore-<UTC>`
    suffix. A journal is never left next to the restored copy.
    """
    backup_summary = inspect_database(backup)
    if not backup_summary["ownerConfigured"]:
        raise MaintenanceError("La copia no tiene contraseña de dueño; el panel no arrancaría con ella.")
    live_path = Path(live)
    journal = _journal_of(live_path)
    previous = Path(keep_previous) if keep_previous else live_path.with_name(
        f"{live_path.name}.pre-restore-{_stamp()}")
    moving = live_path.exists() or journal.exists()
    if moving and (previous.exists() or _journal_of(previous).exists()):
        raise MaintenanceError(f"Ya existe {previous}; elegí otro destino para la base actual.")

    # Revocations recorded in the current database must survive the restore.
    current = _current_revocations(live_path) if live_path.exists() else None
    live_readable = current is not None
    revoked = current or []

    staged = live_path.with_name(live_path.name + ".restore")
    _copy_database(backup, staged)
    try:
        conn = sqlite3.connect(str(staged), isolation_level=None)
        try:
            conn.execute("BEGIN IMMEDIATE")
            carried = 0
            for device_id, revoked_at in revoked:
                carried += conn.execute(
                    "UPDATE devices SET revoked_at=? WHERE id=? AND revoked_at IS NULL",
                    (revoked_at, device_id),
                ).rowcount
            conn.execute("DELETE FROM sessions")
            conn.execute("DELETE FROM pairing_codes WHERE used_at IS NULL")
            conn.execute("COMMIT")
        finally:
            conn.close()
        summary = inspect_database(staged)
    except sqlite3.Error as error:
        _discard(staged)
        raise MaintenanceError("No se pudo preparar la copia restaurada.") from error
    except BaseException:
        _discard(staged)
        raise

    moved_to: Optional[str] = None
    try:
        if moving:
            previous.parent.mkdir(parents=True, exist_ok=True)
            if live_path.exists():
                shutil.move(str(live_path), str(previous))
                moved_to = str(previous)
            if journal.exists():
                # A rollback journal belongs to the database it was written for:
                # SQLite would apply it to whatever file has the live name.
                shutil.move(str(journal), str(_journal_of(previous)))
        # Last step: nothing after it can fail and leave the caller believing the
        # current database is still in place.
        os.replace(staged, live_path)
    except BaseException:
        # panel-restore.sh moves the previous database back when the live one is missing.
        _discard(staged)
        raise

    summary.update({
        "carriedRevocations": carried,
        "currentDatabaseReadable": live_readable,
        "previousDatabase": moved_to,
    })
    return summary
