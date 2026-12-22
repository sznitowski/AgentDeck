"""Tests for the AgentDeck panel: owner auth, records, import, pairing and sync."""

import http.client
import io
import json
import logging
from pathlib import Path
import socket
import sys
import time
import unittest

_server_dir = Path(__file__).resolve().parent.parent
if str(_server_dir) not in sys.path:
    sys.path.insert(0, str(_server_dir))

from agentdeck_panel.server import PanelConfigError, PanelService
from agentdeck_panel.store import PAIRING_TTL_SECONDS, PanelStore
from agentdeck_panel.validation import FieldError, validate_project, validate_server

PASSWORD = "lab-owner-password-123"
SERVER = {"name": "VPS lab", "host": "lab.example.com", "port": 22, "username": "dev",
          "environment": "production", "authMethod": "privateKey"}
IMPORT = {
    "schemaVersion": 1,
    "servers": [dict(SERVER, key="lab")],
    "projects": [
        {"server": "lab", "name": "API", "path": "/home/dev/api",
         "repositoryUrl": "https://github.com/example/api.git", "branch": "main",
         "preferredAgent": "claude"},
        {"server": "lab", "name": "Sitio", "path": "/home/dev/sitio",
         "repositoryUrl": "git@github.com:example/sitio.git", "branch": "develop"},
    ],
}


class Clock:
    def __init__(self):
        self.now = 1_800_000_000.0

    def __call__(self):
        return self.now


class Client:
    def __init__(self, port):
        self.port = port
        self.cookie = None

    def request(self, method, path, body=None, *, csrf=True, origin=None, bearer=None, raw=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        headers = {}
        if csrf:
            headers["X-AgentDeck-Panel"] = "1"
        if origin:
            headers["Origin"] = origin
        if self.cookie:
            headers["Cookie"] = self.cookie
        if bearer:
            headers["Authorization"] = "Bearer " + bearer
        payload = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
        if payload is not None:
            headers["Content-Type"] = "application/json"
        conn.request(method, path, body=payload, headers=headers)
        response = conn.getresponse()
        data = response.read()
        cookie = response.getheader("Set-Cookie")
        result = (response.status, json.loads(data) if data and "json" in response.getheader("Content-Type", "") else data,
                  dict(response.getheaders()))
        conn.close()
        if cookie:
            self.cookie = cookie.split(";")[0]
        return result

    def login(self, password=PASSWORD):
        return self.request("POST", "/api/v1/session", {"password": password})


class PanelTestCase(unittest.TestCase):
    def setUp(self):
        self.clock = Clock()
        self.store = PanelStore(":memory:", clock=self.clock)
        self.store.set_owner_password(PASSWORD)
        self.service = PanelService(self.store, port=0)
        self.service.start()
        self.client = Client(self.service.port)

    def tearDown(self):
        self.service.stop()
        self.store.close()

    def owner(self):
        status, _, _ = self.client.login()
        self.assertEqual(status, 200)
        return self.client

    def pair(self, name="iPhone de prueba"):
        owner = self.owner()
        status, body, _ = owner.request("POST", "/api/v1/pairing-codes")
        self.assertEqual(status, 201)
        device = Client(self.service.port)
        status, paired, _ = device.request(
            "POST", "/api/v1/devices/pair",
            {"code": body["code"].lower(), "deviceName": name, "platform": "ios"}, csrf=False)
        self.assertEqual(status, 200)
        return body["code"], paired


class AuthTests(PanelTestCase):
    def test_owner_endpoints_need_a_session(self):
        for method, path in [("GET", "/api/v1/overview"), ("GET", "/api/v1/servers"),
                             ("POST", "/api/v1/servers"), ("POST", "/api/v1/pairing-codes"),
                             ("GET", "/api/v1/devices"), ("POST", "/api/v1/import/preview")]:
            status, body, _ = self.client.request(method, path, {})
            self.assertEqual(status, 401, path)
            self.assertEqual(body["error"], "unauthorized")

    def test_wrong_password_and_rate_limit(self):
        for _ in range(10):
            status, body, _ = self.client.login("wrong-password-xyz")
            self.assertEqual(status, 401)
        status, body, _ = self.client.login()
        self.assertEqual(status, 429)
        self.assertIsNone(self.client.cookie)

    def test_session_cookie_is_http_only_and_strict(self):
        status, _, headers = self.client.login()
        self.assertEqual(status, 200)
        cookie = headers["Set-Cookie"]
        self.assertIn("HttpOnly", cookie)
        self.assertIn("SameSite=Strict", cookie)
        status, body, _ = self.client.request("GET", "/api/v1/session")
        self.assertTrue(body["authenticated"])

    def test_session_expires_and_logout_ends_it(self):
        self.owner()
        self.clock.now += 13 * 3600
        self.assertEqual(self.client.request("GET", "/api/v1/servers")[0], 401)
        self.owner()
        self.assertEqual(self.client.request("DELETE", "/api/v1/session")[0], 200)
        self.client.cookie = self.client.cookie or "agentdeck_panel=stale"
        self.assertEqual(self.client.request("GET", "/api/v1/servers")[0], 401)

    def test_state_changes_require_csrf_header_and_same_origin(self):
        owner = self.owner()
        status, _, _ = owner.request("POST", "/api/v1/servers", SERVER, csrf=False)
        self.assertEqual(status, 403)
        status, _, _ = owner.request("POST", "/api/v1/servers", SERVER, origin="https://evil.example")
        self.assertEqual(status, 403)
        status, _, _ = owner.request("POST", "/api/v1/servers", SERVER,
                                     origin=f"http://127.0.0.1:{self.service.port}")
        self.assertEqual(status, 201)

    def test_device_token_cannot_use_owner_api_and_cookie_cannot_sync(self):
        _, paired = self.pair()
        status, _, _ = Client(self.service.port).request(
            "GET", "/api/v1/servers", bearer=paired["deviceToken"])
        self.assertEqual(status, 401)
        status, _, _ = self.client.request("GET", "/api/v1/sync/snapshot")
        self.assertEqual(status, 401)

    def test_new_password_closes_sessions(self):
        self.owner()
        self.store.set_owner_password("another-long-password")
        self.assertEqual(self.client.request("GET", "/api/v1/servers")[0], 401)

    def test_static_ui_has_security_headers(self):
        status, body, headers = self.client.request("GET", "/", csrf=False)
        self.assertEqual(status, 200)
        self.assertIn(b"AgentDeck", body)
        self.assertIn("frame-ancestors 'none'", headers["Content-Security-Policy"])
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")

    def test_bind_and_production_fail_closed(self):
        with self.assertRaises(PanelConfigError):
            PanelService(self.store, host="0.0.0.0")
        with self.assertRaises(PanelConfigError):
            PanelService(PanelStore(":memory:"), production=True)


class RecordTests(PanelTestCase):
    def test_server_and_projects_crud(self):
        owner = self.owner()
        status, body, _ = owner.request("POST", "/api/v1/servers", SERVER)
        self.assertEqual(status, 201)
        server = body["server"]
        self.assertRegex(server["id"], r"^srv_[0-9a-f]{16}$")
        status, body, _ = owner.request("POST", "/api/v1/servers", dict(SERVER, name="Otro"))
        self.assertEqual(status, 409)
        project = {"name": "API", "serverId": server["id"], "path": "/home/dev/api/",
                   "branch": "main", "preferredAgent": "claude"}
        status, body, _ = owner.request("POST", "/api/v1/projects", project)
        self.assertEqual(status, 201)
        self.assertEqual(body["project"]["path"], "/home/dev/api")
        project_id = body["project"]["id"]
        status, body, _ = owner.request("PUT", f"/api/v1/projects/{project_id}",
                                        dict(project, branch="feature/panel"))
        self.assertEqual(body["project"]["branch"], "feature/panel")
        self.assertEqual(body["project"]["id"], project_id)
        status, body, _ = owner.request("GET", "/api/v1/overview")
        self.assertEqual(body["counts"], {"servers": 1, "projects": 1, "devices": 0})
        self.assertIn("noDevices", [a["kind"] for a in body["attention"]])
        self.assertIn("projectIncomplete", [a["kind"] for a in body["attention"]])

    def test_validation_messages(self):
        owner = self.owner()
        status, body, _ = owner.request("POST", "/api/v1/servers", dict(SERVER, password="x"))
        self.assertEqual(status, 422)
        self.assertIn("credenciales", body["errors"][0]["message"])
        status, body, _ = owner.request("POST", "/api/v1/servers", dict(SERVER, host="dev@lab:22"))
        self.assertEqual(body["errors"][0]["path"], "host")

    def test_validators_reject_secrets_and_unsafe_values(self):
        for field in ("privateKey", "passphrase", "token", "sshPassword", "api_key"):
            with self.assertRaises(FieldError):
                validate_server(dict(SERVER, **{field: "x"}))
        base = {"name": "P", "serverId": "srv_0000000000000000", "path": "/srv/app"}
        for field, value in [("path", "relative/dir"), ("path", "/srv/../etc"),
                             ("repositoryUrl", "https://user:ghp_secret@github.com/a/b.git"),
                             ("repositoryUrl", "file:///etc/passwd"),
                             ("branch", "-delete"), ("branch", "a..b"),
                             ("preferredAgent", "rm -rf")]:
            with self.assertRaises(FieldError, msg=f"{field}={value}"):
                validate_project(dict(base, **{field: value}))

    def test_delete_server_cascades_into_tombstones(self):
        owner = self.owner()
        owner.request("POST", "/api/v1/import/apply", IMPORT)
        server_id = self.store.list_servers()[0]["id"]
        project_ids = sorted(p["id"] for p in self.store.list_projects())
        status, body, _ = owner.request("DELETE", f"/api/v1/servers/{server_id}")
        self.assertEqual(body["projectsDeleted"], 2)
        snapshot = self.store.snapshot()
        self.assertEqual(snapshot["servers"], [])
        self.assertEqual(snapshot["deleted"], {"servers": [server_id], "projects": project_ids})


class ImportTests(PanelTestCase):
    def test_preview_then_apply_then_repeat_without_duplicates(self):
        owner = self.owner()
        status, plan, _ = owner.request("POST", "/api/v1/import/preview", IMPORT)
        self.assertEqual(status, 200)
        self.assertTrue(plan["valid"])
        self.assertEqual([e["action"] for e in plan["servers"] + plan["projects"]], ["create"] * 3)
        self.assertEqual(self.store.list_servers(), [], "preview must not write")
        status, applied, _ = owner.request("POST", "/api/v1/import/apply", IMPORT)
        self.assertEqual(status, 200)
        revision = applied["revision"]
        status, again, _ = owner.request("POST", "/api/v1/import/apply", IMPORT)
        self.assertEqual([e["action"] for e in again["servers"] + again["projects"]], ["unchanged"] * 3)
        self.assertEqual(again["revision"], revision)
        self.assertEqual(len(self.store.list_servers()), 1)
        self.assertEqual(len(self.store.list_projects()), 2)

    def test_changed_import_updates_matched_records_in_place(self):
        owner = self.owner()
        owner.request("POST", "/api/v1/import/apply", IMPORT)
        ids = sorted(p["id"] for p in self.store.list_projects())
        changed = json.loads(json.dumps(IMPORT))
        changed["projects"][0]["branch"] = "release"
        status, plan, _ = owner.request("POST", "/api/v1/import/apply", changed)
        actions = [(e["action"], e["changes"]) for e in plan["projects"]]
        self.assertEqual(actions, [("update", ["branch"]), ("unchanged", [])])
        self.assertEqual(sorted(p["id"] for p in self.store.list_projects()), ids)

    def test_invalid_import_reports_every_problem_and_writes_nothing(self):
        owner = self.owner()
        bad = {"schemaVersion": 1,
               "servers": [dict(SERVER, key="a", privateKey="-----BEGIN"), dict(SERVER, key="b", port=0)],
               "projects": [{"server": "zzz", "name": "X", "path": "/x"}]}
        status, plan, _ = owner.request("POST", "/api/v1/import/apply", bad)
        self.assertEqual(status, 422)
        paths = [e["path"] for e in plan["errors"]]
        self.assertEqual(paths, ["servers[0].privateKey", "servers[1].port", "projects[0].server"])
        self.assertEqual(self.store.list_servers(), [])

    def test_oversized_import_is_rejected(self):
        owner = self.owner()
        status, body, _ = owner.request("POST", "/api/v1/import/preview", raw=b"{" + b" " * (600 * 1024) + b"}")
        self.assertEqual(status, 413)

    def test_rejected_bodies_still_get_their_error_response(self):
        """A rejected body is read before closing: unread input makes the OS reset the
        connection, which can erase the 413 or 401 before the client reads it."""
        body = b"{" + b" " * (600 * 1024) + b"}"
        cookie = self.owner().cookie
        for extra, status in ((b"Cookie: " + cookie.encode() + b"\r\n", b"413"), (b"", b"401")):
            with socket.create_connection(("127.0.0.1", self.service.port), timeout=10) as sock:
                sock.sendall(b"POST /api/v1/import/preview HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                             b"X-AgentDeck-Panel: 1\r\nContent-Type: application/json\r\n" + extra +
                             b"Content-Length: %d\r\n\r\n" % len(body) + body)
                time.sleep(0.3)  # the server answers and closes before the client reads
                response = b""
                while chunk := sock.recv(65536):
                    response += chunk
            self.assertEqual(response.split(b" ", 2)[1], status, response[:60])


class PairingTests(PanelTestCase):
    def test_pairing_snapshot_and_single_use_code(self):
        self.owner().request("POST", "/api/v1/import/apply", IMPORT)
        code, paired = self.pair()
        self.assertTrue(paired["deviceToken"].startswith("add_"))
        device = Client(self.service.port)
        status, snapshot, _ = device.request("GET", "/api/v1/sync/snapshot", bearer=paired["deviceToken"])
        self.assertEqual(status, 200)
        self.assertEqual(len(snapshot["servers"]), 1)
        self.assertEqual(len(snapshot["projects"]), 2)
        self.assertEqual({p["preferredAgent"] for p in snapshot["projects"]}, {"claude", None})
        text = json.dumps(snapshot).lower()
        for forbidden in ("password\"", "passphrase", "privatekey\":", "credential"):
            self.assertNotIn(forbidden, text)
        status, body, _ = device.request(
            "POST", "/api/v1/devices/pair", {"code": code, "deviceName": "Otro", "platform": "ios"}, csrf=False)
        self.assertEqual((status, body["error"]), (401, "invalid_code"))

    def test_expired_code_is_rejected(self):
        owner = self.owner()
        _, body, _ = owner.request("POST", "/api/v1/pairing-codes")
        self.clock.now += PAIRING_TTL_SECONDS + 1
        status, body, _ = Client(self.service.port).request(
            "POST", "/api/v1/devices/pair",
            {"code": body["code"], "deviceName": "iPhone", "platform": "ios"}, csrf=False)
        self.assertEqual((status, body["error"]), (401, "invalid_code"))

    def test_revoked_device_loses_access(self):
        _, paired = self.pair()
        status, body, _ = self.client.request("GET", "/api/v1/devices")
        self.assertEqual(body["devices"][0]["name"], "iPhone de prueba")
        self.client.request("DELETE", f"/api/v1/devices/{paired['deviceId']}")
        status, _, _ = Client(self.service.port).request(
            "GET", "/api/v1/sync/snapshot", bearer=paired["deviceToken"])
        self.assertEqual(status, 401)

    def test_bad_pairing_requests(self):
        device = Client(self.service.port)
        for payload in [{"code": "AAAA-BBBB-CCCC-DDDD", "deviceName": "x", "platform": "windows"},
                        {"code": "AAAA-BBBB-CCCC-DDDD", "deviceName": "", "platform": "ios"}]:
            self.assertEqual(device.request("POST", "/api/v1/devices/pair", payload, csrf=False)[0], 400)
        for _ in range(10):
            device.request("POST", "/api/v1/devices/pair",
                           {"code": "AAAA-BBBB-CCCC-DDDD", "deviceName": "x", "platform": "ios"}, csrf=False)
        status, _, _ = device.request("POST", "/api/v1/devices/pair",
                                      {"code": "AAAA-BBBB-CCCC-DDDD", "deviceName": "x", "platform": "ios"}, csrf=False)
        self.assertEqual(status, 429)


class LoggingTests(PanelTestCase):
    def test_logs_never_contain_secrets(self):
        stream = io.StringIO()
        handler = logging.StreamHandler(stream)
        logger = logging.getLogger("agentdeck.panel")
        logger.addHandler(handler)
        logger.setLevel(logging.DEBUG)
        try:
            self.client.login("wrong-password-xyz")
            code, paired = self.pair()
            Client(self.service.port).request("GET", "/api/v1/sync/snapshot", bearer=paired["deviceToken"])
            self.client.request("GET", "/api/v1/servers?token=leak")
        finally:
            logger.removeHandler(handler)
        log = stream.getvalue()
        self.assertIn("/api/v1/devices/pair", log)
        for secret in (PASSWORD, "wrong-password-xyz", code, code.replace("-", ""),
                       paired["deviceToken"], self.client.cookie.split("=", 1)[1], "leak", paired["deviceId"]):
            self.assertNotIn(secret, log)


if __name__ == "__main__":
    unittest.main()
