"""Tests for panel status, backup and restore (operator tooling)."""

import contextlib
import io
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest

_server_dir = Path(__file__).resolve().parent.parent
if str(_server_dir) not in sys.path:
    sys.path.insert(0, str(_server_dir))

from agentdeck_panel import cli
from agentdeck_panel.maintenance import (
    MaintenanceError,
    backup_database,
    inspect_database,
    restore_database,
)
from agentdeck_panel.store import SCHEMA_VERSION, PanelStore

PASSWORD = "lab-owner-password-123"
SERVER = {"name": "VPS lab", "host": "lab.example.com", "port": 22, "username": "dev",
          "environment": "development", "authMethod": "privateKey"}


def project(server_id, name, path):
    return {"name": name, "serverId": server_id, "path": path,
            "repositoryUrl": "https://github.com/example/api.git", "branch": "main",
            "preferredAgent": "claude"}


class MaintenanceTestCase(unittest.TestCase):
    def setUp(self):
        # Windows: a scanner may still hold a just-closed file during cleanup.
        self._tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.dir = Path(self._tmp.name)
        self.live = self.dir / "panel.db"
        self.stores = []

    def tearDown(self):
        for store in self.stores:
            store.close()
        self._tmp.cleanup()

    def open_store(self, path=None):
        store = PanelStore(str(path or self.live))
        self.stores.append(store)
        return store

    def close_all(self):
        for store in self.stores:
            store.close()
        self.stores = []

    def seeded(self):
        """One server, two projects, a paired device and an open owner session."""
        store = self.open_store()
        store.set_owner_password(PASSWORD)
        server = store.create_server(SERVER)
        store.create_project(project(server["id"], "API", "/home/dev/api"))
        store.create_project(project(server["id"], "Sitio", "/home/dev/sitio"))
        code, _ = store.create_pairing_code()
        device = store.redeem_pairing_code(code, "iPhone lab", "ios")
        session, _ = store.create_session()
        return store, server, device, session


class StatusTests(MaintenanceTestCase):
    def test_status_reports_counts_only(self):
        store, _, device, session = self.seeded()
        summary = inspect_database(self.live)
        self.assertEqual(summary, {
            "schemaVersion": SCHEMA_VERSION, "revision": summary["revision"],
            "ownerConfigured": True, "servers": 1, "projects": 2, "devices": 1,
            "revokedDevices": 0,
        })
        self.assertGreater(summary["revision"], 0)
        text = json.dumps(summary)
        for secret in (device["deviceToken"], session, "scrypt$"):
            self.assertNotIn(secret, text)

    def test_status_rejects_unusable_files(self):
        with self.assertRaises(MaintenanceError):
            inspect_database(self.dir / "missing.db")
        garbage = self.dir / "garbage.db"
        garbage.write_bytes(b"this is not sqlite at all" * 100)
        with self.assertRaises(MaintenanceError):
            inspect_database(garbage)
        other = self.dir / "other.db"
        conn = sqlite3.connect(str(other))
        conn.execute("CREATE TABLE notes (body TEXT)")
        conn.commit()
        conn.close()
        with self.assertRaisesRegex(MaintenanceError, "no es una base del panel"):
            inspect_database(other)

    def test_status_rejects_a_newer_schema(self):
        self.seeded()
        self.close_all()
        conn = sqlite3.connect(str(self.live))
        conn.execute("UPDATE meta SET value=? WHERE key='schema'", (str(SCHEMA_VERSION + 1),))
        conn.commit()
        conn.close()
        with self.assertRaisesRegex(MaintenanceError, "esquema"):
            inspect_database(self.live)

    def test_status_never_creates_a_database(self):
        with self.assertRaises(MaintenanceError):
            inspect_database(self.live)
        self.assertFalse(self.live.exists())


class BackupTests(MaintenanceTestCase):
    def test_online_backup_is_complete_and_private(self):
        store, server, _, _ = self.seeded()
        target = self.dir / "backups" / "panel-1.db"
        target.parent.mkdir()
        summary = backup_database(self.live, target)  # the store stays open
        self.assertEqual((summary["servers"], summary["projects"], summary["devices"]), (1, 2, 1))
        copy = self.open_store(target)
        self.assertEqual([s["id"] for s in copy.list_servers()], [server["id"]])
        self.assertTrue(copy.check_owner_password(PASSWORD))
        self.assertFalse((target.parent / "panel-1.db.partial").exists())
        if os.name == "posix":
            self.assertEqual(target.stat().st_mode & 0o777, 0o600)
        # The live store keeps working after the backup.
        store.create_server(dict(SERVER, host="other.example.com"))

    def test_backup_never_overwrites(self):
        self.seeded()
        target = self.dir / "panel-1.db"
        backup_database(self.live, target)
        before = target.read_bytes()
        with self.assertRaisesRegex(MaintenanceError, "Ya existe"):
            backup_database(self.live, target)
        self.assertEqual(target.read_bytes(), before)

    def test_backup_refuses_a_broken_source(self):
        broken = self.dir / "broken.db"
        broken.write_bytes(b"\0" * 4096)
        with self.assertRaises(MaintenanceError):
            backup_database(broken, self.dir / "out.db")
        self.assertFalse((self.dir / "out.db").exists())


class RestoreTests(MaintenanceTestCase):
    def test_restore_returns_backup_data_and_never_revives_a_revoked_device(self):
        store, server, device, session = self.seeded()
        pending_code, _ = store.create_pairing_code()  # unused and still valid in the backup
        backup = self.dir / "panel-before.db"
        backup_database(self.live, backup)

        # After the backup: the device is revoked, a server is added and a project removed.
        store.revoke_device(device["deviceId"])
        store.create_server(dict(SERVER, name="Nuevo", host="new.example.com"))
        api = [p for p in store.list_projects() if p["name"] == "API"][0]
        store.delete_project(api["id"])
        self.close_all()

        previous = self.dir / "kept" / "pre-restore.db"
        summary = restore_database(backup, self.live, previous)
        self.assertEqual(summary["carriedRevocations"], 1)
        self.assertTrue(summary["currentDatabaseReadable"])
        self.assertEqual(summary["previousDatabase"], str(previous))
        self.assertEqual((summary["servers"], summary["projects"]), (1, 2))
        self.assertEqual((summary["devices"], summary["revokedDevices"]), (0, 1))

        restored = self.open_store()
        self.assertEqual([s["name"] for s in restored.list_servers()], [SERVER["name"]])
        self.assertEqual(sorted(p["name"] for p in restored.list_projects()), ["API", "Sitio"])
        self.assertIsNone(restored.authenticate_device(device["deviceToken"]),
                          "a device revoked after the backup must stay revoked")
        self.assertFalse(restored.session_valid(session), "owner sessions are closed")
        self.assertIsNone(restored.redeem_pairing_code(pending_code, "Otro", "ios"),
                          "unused codes from the backup are dropped")
        self.assertTrue(restored.check_owner_password(PASSWORD))
        # The database that was replaced is kept intact for inspection.
        kept = inspect_database(previous)
        self.assertEqual((kept["servers"], kept["projects"], kept["revokedDevices"]), (2, 1, 1))

    def test_restore_keeps_devices_active_at_backup_time(self):
        store, _, device, _ = self.seeded()
        backup = self.dir / "panel.bak"
        backup_database(self.live, backup)
        self.close_all()
        summary = restore_database(backup, self.live)
        self.assertEqual(summary["carriedRevocations"], 0)
        self.assertTrue(Path(summary["previousDatabase"]).name.startswith("panel.db.pre-restore-"))
        self.assertEqual(self.open_store().authenticate_device(device["deviceToken"]), device["deviceId"])

    def test_restore_when_the_current_database_is_missing_or_damaged(self):
        self.seeded()
        backup = self.dir / "panel.bak"
        backup_database(self.live, backup)
        self.close_all()
        self.live.write_bytes(b"damaged" * 1000)
        summary = restore_database(backup, self.live, self.dir / "damaged.db")
        self.assertFalse(summary["currentDatabaseReadable"])
        self.assertEqual(summary["servers"], 1)
        self.assertEqual((self.dir / "damaged.db").read_bytes(), b"damaged" * 1000)

        self.live.unlink()
        summary = restore_database(backup, self.live)
        self.assertIsNone(summary["previousDatabase"])
        self.assertEqual(summary["projects"], 2)

    def test_restore_rejects_bad_backups_and_leaves_the_database_untouched(self):
        self.seeded()
        self.close_all()
        before = self.live.read_bytes()
        broken = self.dir / "broken.db"
        broken.write_bytes(b"not a database" * 300)
        with self.assertRaises(MaintenanceError):
            restore_database(broken, self.live)
        no_owner = self.dir / "no-owner.db"
        PanelStore(str(no_owner)).close()
        with self.assertRaisesRegex(MaintenanceError, "contraseña"):
            restore_database(no_owner, self.live)
        self.assertEqual(self.live.read_bytes(), before)
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()),
                         ["broken.db", "no-owner.db", "panel.db"])

    def test_a_leftover_journal_never_hides_a_revocation_and_moves_with_the_old_database(self):
        store, _, device, _ = self.seeded()
        backup = self.dir / "panel.bak"
        backup_database(self.live, backup)
        store.revoke_device(device["deviceId"])
        self.close_all()
        journal = self.dir / "panel.db-journal"
        journal.write_bytes(b"stale journal")  # read-only opening now fails (hot journal)
        before = self.live.read_bytes()
        summary = restore_database(backup, self.live, self.dir / "old.db")
        self.assertTrue(summary["currentDatabaseReadable"])
        self.assertEqual(summary["carriedRevocations"], 1)
        self.assertFalse(journal.exists(), "a stale journal must not be applied to the restored copy")
        self.assertEqual((self.dir / "old.db-journal").read_bytes(), b"stale journal")
        self.assertEqual((self.dir / "old.db").read_bytes(), before, "the replaced files move untouched")
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()),
                         ["old.db", "old.db-journal", "panel.bak", "panel.db"])
        self.assertIsNone(self.open_store().authenticate_device(device["deviceToken"]))

    def test_revocations_survive_a_crash_during_a_write(self):
        """A synced journal plus pages already written: what a crash in the middle of a write leaves.

        The crash is staged with SQLite's own cache spill: with a tiny page
        cache, a large uncommitted update syncs the journal and writes pages
        into the database file. Some SQLite builds, such as the one on the
        macOS CI machine, keep those pages in memory instead, so the crash
        cannot be staged there and the test is skipped. The panel runs on
        Linux, where the scenario is staged and checked.
        """
        store, _, device, _ = self.seeded()
        backup = self.dir / "panel.bak"
        backup_database(self.live, backup)
        store.revoke_device(device["deviceId"])
        self.close_all()
        journal = self.dir / "panel.db-journal"
        conn = sqlite3.connect(str(self.live), isolation_level=None)
        conn.execute("CREATE TABLE filler (v BLOB)")
        conn.execute("INSERT INTO filler SELECT randomblob(2000) FROM (WITH RECURSIVE n(i) AS "
                     "(SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 400) SELECT i FROM n)")
        conn.execute("PRAGMA cache_size=2")
        conn.execute("BEGIN IMMEDIATE")
        conn.execute("UPDATE devices SET revoked_at = NULL")  # never committed
        conn.execute("UPDATE filler SET v = randomblob(2000)")  # spills dirty pages to the file
        crashed_db, crashed_journal = self.live.read_bytes(), journal.read_bytes()
        conn.execute("ROLLBACK")
        conn.close()
        torn = self.dir / "torn" / "panel.db"  # the same file without its journal
        torn.parent.mkdir()
        torn.write_bytes(crashed_db)
        conn = sqlite3.connect(str(torn))
        staged = conn.execute("SELECT COUNT(*) FROM devices WHERE revoked_at IS NULL").fetchone()[0] == 1
        conn.close()
        if not staged:
            self.skipTest("this SQLite build kept the uncommitted pages in memory, so a crash in the "
                          "middle of a write cannot be staged")
        self.live.write_bytes(crashed_db)
        journal.write_bytes(crashed_journal)

        summary = restore_database(backup, self.live, self.dir / "old.db")
        self.assertTrue(summary["currentDatabaseReadable"])
        self.assertEqual(summary["carriedRevocations"], 1, "the journal is rolled back before reading")
        self.assertEqual((self.dir / "old.db").read_bytes(), crashed_db)
        self.assertEqual((self.dir / "old.db-journal").read_bytes(), crashed_journal)
        self.assertFalse(journal.exists())
        self.assertIsNone(self.open_store().authenticate_device(device["deviceToken"]))

    def test_an_orphan_journal_is_moved_aside(self):
        self.seeded()
        backup = self.dir / "panel.bak"
        backup_database(self.live, backup)
        self.close_all()
        self.live.unlink()
        journal = self.dir / "panel.db-journal"
        journal.write_bytes(b"orphan journal")
        summary = restore_database(backup, self.live, self.dir / "old.db")
        self.assertIsNone(summary["previousDatabase"])
        self.assertFalse(journal.exists(), "a journal is never left next to the restored copy")
        self.assertEqual((self.dir / "old.db-journal").read_bytes(), b"orphan journal")
        self.assertEqual(inspect_database(self.live)["servers"], 1)

    def test_restore_refuses_to_overwrite_the_previous_copy(self):
        self.seeded()
        backup = self.dir / "panel.bak"
        backup_database(self.live, backup)
        self.close_all()
        taken = self.dir / "taken.db"
        taken.write_bytes(b"keep me")
        with self.assertRaisesRegex(MaintenanceError, "Ya existe"):
            restore_database(backup, self.live, taken)
        self.assertEqual(taken.read_bytes(), b"keep me")
        (self.dir / "free.db-journal").write_bytes(b"keep me too")
        with self.assertRaisesRegex(MaintenanceError, "Ya existe"):
            restore_database(backup, self.live, self.dir / "free.db")
        self.assertEqual((self.dir / "free.db-journal").read_bytes(), b"keep me too")
        self.assertFalse((self.dir / "free.db").exists())


class CliTests(MaintenanceTestCase):
    def run_cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = cli.main(list(argv))
        return code, out.getvalue(), err.getvalue()

    def test_status_backup_restore_commands(self):
        _, _, device, session = self.seeded()
        self.close_all()
        code, out, _ = self.run_cli("status", "--db", str(self.live))
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["projects"], 2)
        backup = self.dir / "panel.bak"
        code, out, _ = self.run_cli("backup", "--db", str(self.live), "--out", str(backup))
        self.assertEqual(code, 0)
        code, out, _ = self.run_cli("restore", "--db", str(self.live), "--from", str(backup),
                                    "--keep-previous", str(self.dir / "old.db"))
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["previousDatabase"], str(self.dir / "old.db"))
        for text in (out,):
            for secret in (device["deviceToken"], session, "scrypt$"):
                self.assertNotIn(secret, text)

    def test_errors_are_short_messages_with_exit_code_1(self):
        code, out, err = self.run_cli("status", "--db", str(self.dir / "missing.db"))
        self.assertEqual((code, out), (1, ""))
        self.assertIn("No existe", err)
        self.assertNotIn("Traceback", err)
        code, _, err = self.run_cli("backup", "--db", str(self.dir / "missing.db"),
                                    "--out", str(self.dir / "x.db"))
        self.assertEqual(code, 1)

    def test_cli_restores_the_previous_umask(self):
        before = os.umask(0o022)
        os.umask(before)
        self.run_cli("status", "--db", str(self.dir / "missing.db"))
        after = os.umask(before)
        os.umask(after)
        self.assertEqual(after, before)


if __name__ == "__main__":
    unittest.main()
