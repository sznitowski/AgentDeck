"""Tests for the real APNs provider (HTTP/2 via curl) and ES256 provider tokens."""

import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

_server_dir = Path(__file__).resolve().parent.parent
if str(_server_dir) not in sys.path:
    sys.path.insert(0, str(_server_dir))
_tests_dir = Path(__file__).resolve().parent
if str(_tests_dir) not in sys.path:
    sys.path.insert(0, str(_tests_dir))

from push_relay import cli as relay_cli
from push_relay.apns_provider import (
    ApnsConfigError,
    ApnsPushProvider,
    MAX_ALERT_PAYLOAD_BYTES,
)
from push_relay.jwt_helper import ApnsAuthError, JwtTokenManager, der_ecdsa_to_raw
from push_relay.models import DeviceRegistration
from push_relay.server import RelayConfigError
from test_push_relay_pairing import COMPANION_ID, COMPANION_SECRET, EVENT, RelayHttpBase

BUNDLE = "com.forjaloop.agentdeck"
TOKEN_OK = "a" * 64
TOKEN_GONE = "b" * 64


def _openssl_supports_ec() -> bool:
    exe = shutil.which("openssl")
    if not exe:
        return False
    try:
        key = subprocess.run([exe, "ecparam", "-name", "prime256v1", "-genkey", "-noout"],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)
        return key.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


HAVE_OPENSSL = _openssl_supports_ec()


def b64url_decode(part: str) -> bytes:
    return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))


def der_from_raw(raw: bytes) -> bytes:
    def enc_int(b: bytes) -> bytes:
        b = b.lstrip(b"\x00") or b"\x00"
        if b[0] & 0x80:
            b = b"\x00" + b
        return b"\x02" + bytes([len(b)]) + b
    body = enc_int(raw[:32]) + enc_int(raw[32:])
    return b"\x30" + bytes([len(body)]) + body


class FakeJwt:
    """Stands in for JwtTokenManager in provider tests."""

    team_id = "TEAM123456"
    key_id = "KEY1234567"

    def __init__(self):
        self.calls = []

    def get_token(self, force_refresh: bool = False) -> str:
        self.calls.append(force_refresh)
        return "jwt-%d" % len(self.calls)


class ScriptedCurl:
    """Fake curl: records stdin configs and answers with scripted responses."""

    def __init__(self, responses=None, version_text=None, by_token=None):
        self.responses = list(responses or [])
        self.by_token = by_token or {}
        self.calls = []
        self.version_text = version_text or (
            "curl 8.5.0 (x86_64-pc-linux-gnu) libcurl/8.5.0 nghttp2/1.59.0\n"
            "Protocols: http https\nFeatures: alt-svc HTTP2 HTTPS-proxy SSL\n")

    def __call__(self, args, stdin, timeout):
        if args[1:] == ["-V"]:
            return subprocess.CompletedProcess(args, 0, self.version_text.encode(), b"")
        config = stdin.decode("utf-8")
        self.calls.append((args, config))
        url = config_value(config, "url")[0]
        token = url.rsplit("/", 1)[-1]
        if token in self.by_token:
            item = self.by_token[token]
        else:
            item = self.responses.pop(0) if self.responses else (200, "2", "", {"apns-id": ["id-ok"]}, 0)
        status, version, body, headers, rc = item
        if rc != 0:
            return subprocess.CompletedProcess(args, rc, b"", b"curl: (6) Could not resolve host")
        out = f"{body}\n@@agentdeck-apns@@{status} {version}\n{json.dumps(headers)}"
        return subprocess.CompletedProcess(args, 0, out.encode(), b"")


def device(token=TOKEN_OK, env="production", bundle=BUNDLE):
    return DeviceRegistration(installation_id="inst_" + "1" * 32, device_token=token,
                              environment=env, bundle_id=bundle)


def config_value(config: str, key: str):
    """Returns the unquoted values of `key = "..."` lines in a curl config."""
    values = []
    for line in config.splitlines():
        if line.startswith(key + " = "):
            raw = line[len(key) + 3:]
            assert raw.startswith('"') and raw.endswith('"'), line
            values.append(raw[1:-1].replace('\\"', '"').replace("\\\\", "\\"))
    return values


class TestDerConversion(unittest.TestCase):
    def test_roundtrip_including_high_bit_and_short_integers(self):
        for r, s in ((1, 2), (2 ** 255 + 7, 2 ** 256 - 1), (0x80, 0x7F)):
            raw = r.to_bytes(32, "big") + s.to_bytes(32, "big")
            self.assertEqual(der_ecdsa_to_raw(der_from_raw(raw)), raw)

    def test_rejects_garbage(self):
        for bad in (b"", b"\x02\x01\x01", b"\x30\x03\x02\x01"):
            with self.assertRaises(Exception):
                der_ecdsa_to_raw(bad)


class TestJwtValidation(unittest.TestCase):
    def test_identifiers_and_key_path_are_required(self):
        for team, key, path in (("", "KEY1234567", "/k"), ("TEAM123456", "short", "/k"),
                                ("team123456", "KEY1234567", "/k"), ("TEAM123456", "KEY1234567", "")):
            with self.assertRaises(ApnsAuthError):
                JwtTokenManager(team, key, path)

    def test_missing_key_never_produces_a_token(self):
        jwt = JwtTokenManager("TEAM123456", "KEY1234567", "/nonexistent/AuthKey.p8")
        with self.assertRaises(ApnsAuthError):
            jwt.get_token()

    def test_cache_and_refresh_rules(self):
        now = [1_000_000.0]
        sigs = []

        def fake_openssl(args, stdin):
            sigs.append(stdin)
            return subprocess.CompletedProcess(args, 0, der_from_raw(b"\x01" * 64), b"")

        jwt = JwtTokenManager("TEAM123456", "KEY1234567", "/k.p8", runner=fake_openssl, clock=lambda: now[0])
        t1 = jwt.get_token()
        now[0] += 10 * 60
        self.assertEqual(jwt.get_token(), t1)                      # cached
        self.assertEqual(jwt.get_token(force_refresh=True), t1)    # < 20 min: refresh refused
        now[0] += 15 * 60                                          # 25 min old
        t2 = jwt.get_token(force_refresh=True)
        self.assertNotEqual(t2, t1)
        now[0] += 51 * 60                                          # past the 50 min TTL
        self.assertNotEqual(jwt.get_token(), t2)
        self.assertEqual(len(sigs), 3)


@unittest.skipUnless(HAVE_OPENSSL, "openssl with EC support not available")
class TestJwtWithRealOpenssl(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.key = os.path.join(self.tmp.name, "AuthKey.p8")
        self.pub = os.path.join(self.tmp.name, "pub.pem")
        ec = subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout"],
                            stdout=subprocess.PIPE, check=True).stdout
        p8 = subprocess.run(["openssl", "pkcs8", "-topk8", "-nocrypt"], input=ec,
                            stdout=subprocess.PIPE, check=True).stdout
        Path(self.key).write_bytes(p8)
        subprocess.run(["openssl", "pkey", "-in", self.key, "-pubout", "-out", self.pub], check=True,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def tearDown(self):
        self.tmp.cleanup()

    def test_token_is_a_valid_es256_jwt(self):
        jwt = JwtTokenManager("TEAM123456", "KEY1234567", self.key)
        jwt.check_key()
        token = jwt.get_token()
        header_b64, claims_b64, sig_b64 = token.split(".")
        self.assertEqual(json.loads(b64url_decode(header_b64)), {"alg": "ES256", "kid": "KEY1234567"})
        claims = json.loads(b64url_decode(claims_b64))
        self.assertEqual(claims["iss"], "TEAM123456")
        self.assertIsInstance(claims["iat"], int)
        raw = b64url_decode(sig_b64)
        self.assertEqual(len(raw), 64)
        sig_file = os.path.join(self.tmp.name, "sig.der")
        Path(sig_file).write_bytes(der_from_raw(raw))
        verify = subprocess.run(["openssl", "dgst", "-sha256", "-verify", self.pub, "-signature", sig_file],
                                input=f"{header_b64}.{claims_b64}".encode(), stdout=subprocess.PIPE)
        self.assertEqual(verify.returncode, 0, verify.stdout)

    def test_non_p256_key_is_rejected(self):
        rsa = os.path.join(self.tmp.name, "rsa.pem")
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-out", rsa], check=True,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        with self.assertRaises(ApnsAuthError):
            JwtTokenManager("TEAM123456", "KEY1234567", rsa).check_key()

    def test_garbage_key_is_rejected(self):
        bad = os.path.join(self.tmp.name, "bad.p8")
        Path(bad).write_text("-----BEGIN PRIVATE KEY-----\nnot a key\n-----END PRIVATE KEY-----\n")
        with self.assertRaises(ApnsAuthError):
            JwtTokenManager("TEAM123456", "KEY1234567", bad).check_key()


class TestApnsProvider(unittest.TestCase):
    def make(self, responses=None, envs=("production",), **kw):
        self.curl = ScriptedCurl(responses)
        self.jwt = FakeJwt()
        self.sleeps = []
        return ApnsPushProvider(self.jwt, BUNDLE, environments=envs, runner=self.curl,
                                sleep=self.sleeps.append, **kw)

    def test_config_validation(self):
        with self.assertRaises(ApnsConfigError):
            ApnsPushProvider(FakeJwt(), "not a bundle")
        with self.assertRaises(ApnsConfigError):
            ApnsPushProvider(FakeJwt(), BUNDLE, environments=[])
        with self.assertRaises(ApnsConfigError):
            ApnsPushProvider(FakeJwt(), BUNDLE, environments=["staging"])

    def test_registration_error(self):
        p = self.make(envs=("production",))
        self.assertIsNone(p.registration_error(device()))
        self.assertEqual(p.registration_error(device(bundle="com.other.app")), "bundle_mismatch")
        self.assertEqual(p.registration_error(device(env="sandbox")), "environment_not_allowed")
        self.assertEqual(p.registration_error(device(token="apns_token_12345")), "invalid_device_token")
        self.assertEqual(p.registration_error(device(token="a" * 63)), "invalid_device_token")

    def test_request_shape_and_secrets_not_on_argv(self):
        p = self.make()
        payload = {"aps": {"alert": {"title": 'He said "hi"', "body": "line1\nline2 \\ ok"}}}
        result = p.send_push(device(), payload, collapse_id="agent:x", priority=5, expiration=1700000000)
        self.assertTrue(result.success)
        self.assertEqual(result.apns_id, "id-ok")
        args, config = self.curl.calls[0]
        self.assertEqual(args[1:], ["--config", "-"])
        self.assertNotIn("jwt-1", " ".join(args))
        self.assertEqual(config_value(config, "url"), [f"https://api.push.apple.com/3/device/{TOKEN_OK}"])
        headers = config_value(config, "header")
        for expected in ("authorization: bearer jwt-1", f"apns-topic: {BUNDLE}", "apns-push-type: alert",
                         "apns-priority: 5", "apns-expiration: 1700000000", "apns-collapse-id: agent:x",
                         "content-type: application/json"):
            self.assertIn(expected, headers)
        self.assertIn("http2", config.splitlines())
        self.assertIn('proto = "=https"', config.splitlines())
        self.assertEqual(config_value(config, "cacert"), [])
        sent = json.loads(config_value(config, "data-binary")[0])
        self.assertEqual(sent, payload)

    def test_sandbox_devices_use_the_sandbox_host(self):
        p = self.make(envs=("sandbox", "production"))
        p.send_push(device(env="sandbox"), {"aps": {}})
        p.send_push(device(env="production"), {"aps": {}})
        urls = [config_value(c, "url")[0] for _, c in self.curl.calls]
        self.assertTrue(urls[0].startswith("https://api.sandbox.push.apple.com/"))
        self.assertTrue(urls[1].startswith("https://api.push.apple.com/"))

    def test_long_collapse_id_is_hashed_to_64_bytes(self):
        p = self.make()
        p.send_push(device(), {"aps": {}}, collapse_id="agent:" + "x" * 200)
        cid = [h for h in config_value(self.curl.calls[0][1], "header") if h.startswith("apns-collapse-id")][0]
        self.assertLessEqual(len(cid.split(": ", 1)[1].encode()), 64)

    def test_oversized_payload_is_not_sent(self):
        p = self.make()
        result = p.send_push(device(), {"aps": {"alert": "x" * (MAX_ALERT_PAYLOAD_BYTES + 1)}})
        self.assertEqual((result.status_code, result.reason), (413, "PayloadTooLarge"))
        self.assertEqual(self.curl.calls, [])

    def test_invalid_registration_is_not_sent(self):
        p = self.make()
        r = p.send_push(device(token="not-hex"), {"aps": {}})
        self.assertTrue(r.is_unregistered)
        self.assertEqual(self.curl.calls, [])

    def test_unregistered_and_bad_token_deactivate(self):
        for status, reason in ((410, "Unregistered"), (410, "ExpiredToken"), (400, "BadDeviceToken"),
                               (400, "DeviceTokenNotForTopic")):
            p = self.make([(status, "2", json.dumps({"reason": reason}), {"apns-id": ["x"]}, 0)])
            r = p.send_push(device(), {"aps": {}})
            self.assertFalse(r.success)
            self.assertEqual(r.reason, reason)
            self.assertTrue(r.is_unregistered, reason)
            self.assertEqual(len(self.curl.calls), 1)

    def test_permanent_errors_are_not_retried_nor_deactivated(self):
        for status, reason in ((400, "BadTopic"), (403, "InvalidProviderToken"), (400, "TopicDisallowed"),
                               (413, "PayloadTooLarge")):
            p = self.make([(status, "2", json.dumps({"reason": reason}), {}, 0)])
            r = p.send_push(device(), {"aps": {}})
            self.assertEqual((r.status_code, r.reason), (status, reason))
            self.assertFalse(r.is_unregistered)
            self.assertEqual(len(self.curl.calls), 1, reason)

    def test_expired_provider_token_refreshes_once(self):
        p = self.make([(403, "2", '{"reason":"ExpiredProviderToken"}', {}, 0),
                       (200, "2", "", {"apns-id": ["id-2"]}, 0)])
        r = p.send_push(device(), {"aps": {}})
        self.assertTrue(r.success)
        self.assertEqual(r.attempts, 2)
        self.assertEqual(self.jwt.calls, [False, True])

    def test_transient_errors_retry_once_then_fail(self):
        for item in ((503, "2", '{"reason":"ServiceUnavailable"}', {}, 0),
                     (429, "2", '{"reason":"TooManyRequests"}', {}, 0),
                     (500, "2", '{"reason":"InternalServerError"}', {}, 0),
                     (0, "0", "", {}, 6)):
            p = self.make([item, item])
            r = p.send_push(device(), {"aps": {}})
            self.assertFalse(r.success)
            self.assertTrue(r.is_retryable)
            self.assertEqual(r.attempts, 2)
            self.assertEqual(self.sleeps, [1.0])

    def test_transient_then_success(self):
        p = self.make([(503, "2", '{"reason":"ServiceUnavailable"}', {}, 0), (200, "2", "", {"apns-id": ["ok"]}, 0)])
        self.assertTrue(p.send_push(device(), {"aps": {}}).success)

    def test_http1_response_is_rejected(self):
        p = self.make([(200, "1.1", "", {}, 0)])
        r = p.send_push(device(), {"aps": {}})
        self.assertEqual((r.success, r.reason), (False, "HTTP2Required"))

    def test_curl_timeout_is_a_network_error(self):
        p = self.make()
        def boom(args, stdin, timeout):
            if args[1:] == ["-V"]:
                return self.curl(args, stdin, timeout)
            raise subprocess.TimeoutExpired(args, timeout)
        p._runner = boom
        r = p.send_push(device(), {"aps": {}})
        self.assertEqual(r.reason, "NetworkError(timeout)")

    def test_check_runtime(self):
        p = self.make()
        self.assertIn("HTTP2", p.check_runtime())
        p._runner = ScriptedCurl(version_text="curl 8.5.0 (x)\nFeatures: SSL IPv6\n")
        with self.assertRaises(ApnsConfigError):
            p.check_runtime()
        p._runner = ScriptedCurl(version_text="curl 7.81.0 (x)\nFeatures: HTTP2 SSL\n")
        with self.assertRaises(ApnsConfigError):
            p.check_runtime()


class TestRelayWithApnsProvider(RelayHttpBase):
    """HTTP integration: the relay rejects undeliverable registrations and
    deactivates tokens Apple reports as gone."""

    def setUp(self):
        self.scripted = ScriptedCurl()
        self.provider = ApnsPushProvider(FakeJwt(), BUNDLE, environments=["production"],
                                         runner=self.scripted, sleep=lambda s: None)
        super().setUp()

    def register(self, token, **extra):
        inst = extra.pop("installationId", "inst_http_0001")
        bearer = self.pair(inst)
        body = {"installationId": inst, "deviceToken": token, "bundleId": BUNDLE,
                "environment": "production", **extra}
        return self.call("POST", "/v1/devices/register", body, self.bearer(bearer))

    def test_registration_is_validated_against_the_provider(self):
        self.assertEqual(self.register(TOKEN_OK)[0], 200)
        self.assertEqual(self.register(TOKEN_OK, bundleId="com.other.app", installationId="inst_http_0002")[1]["error"], "bundle_mismatch")
        self.assertEqual(self.register(TOKEN_OK, environment="sandbox", installationId="inst_http_0003")[1]["error"], "environment_not_allowed")
        self.assertEqual(self.register("apns_token_12345", installationId="inst_http_0004")[1]["error"], "invalid_device_token")

    def test_event_delivery_and_token_deactivation(self):
        self.register(TOKEN_OK)
        self.register(TOKEN_GONE, installationId="inst_http_0002")
        self.scripted.by_token = {TOKEN_OK: (200, "2", "", {"apns-id": ["ok"]}, 0),
                                  TOKEN_GONE: (410, "2", '{"reason":"Unregistered"}', {}, 0)}
        status, body = self.call("POST", "/v1/companion-events", EVENT, self.companion_headers())
        self.assertEqual(status, 200)
        self.assertEqual(body["pushedDevicesCount"], 1)
        self.assertEqual([d.device_token for d in self.store.get_active_devices()], [TOKEN_OK])
        self.assertTrue(self.call("GET", "/v1/health")[1]["apnsConfigured"])


class SlowScriptedCurl(ScriptedCurl):
    """Simulated APNs that takes `delay` seconds per request."""

    def __init__(self, delay: float):
        super().__init__()
        self.delay = delay

    def __call__(self, args, stdin, timeout):
        if args[1:] != ["-V"]:
            time.sleep(self.delay)
        return super().__call__(args, stdin, timeout)


class TestConcurrentDuplicateEvents(RelayHttpBase):
    """The Companion outbox retries an event when the relay is slow (APNs
    latency > the Companion's 5 s timeout). Two requests for the same eventId
    in flight at once must produce exactly one push."""

    def setUp(self):
        self.scripted = SlowScriptedCurl(delay=1.0)
        self.provider = ApnsPushProvider(FakeJwt(), BUNDLE, environments=["production"],
                                         runner=self.scripted, sleep=lambda s: None)
        super().setUp()

    def test_same_event_in_flight_twice_is_pushed_once(self):
        bearer = self.pair("inst_http_0001")
        self.call("POST", "/v1/devices/register",
                  {"installationId": "inst_http_0001", "deviceToken": TOKEN_OK, "bundleId": BUNDLE,
                   "environment": "production"}, self.bearer(bearer))
        results = []
        barrier = threading.Barrier(2)

        def post():
            barrier.wait()
            results.append(self.call("POST", "/v1/companion-events", EVENT, self.companion_headers()))

        threads = [threading.Thread(target=post) for _ in range(2)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=20)
        self.assertEqual(len(results), 2)
        self.assertTrue(all(status == 200 for status, _ in results), results)
        self.assertEqual(len(self.scripted.calls), 1, "APNs must receive the event once")
        self.assertEqual(sorted(body["deduplicated"] for _, body in results), [False, True])
        self.assertEqual(sum(body["pushedDevicesCount"] for _, body in results), 1)
        self.assertTrue(self.store.is_event_processed(EVENT["eventId"]))


class TestClaimReleasedOnCrash(RelayHttpBase):
    """A delivery that crashes before sending anything must not swallow the
    event: the Companion's retry has to deliver it."""

    def setUp(self):
        self.scripted = ScriptedCurl()
        self.provider = ApnsPushProvider(FakeJwt(), BUNDLE, environments=["production"],
                                         runner=self.scripted, sleep=lambda s: None)
        super().setUp()

    def test_retry_after_internal_error_is_delivered(self):
        bearer = self.pair("inst_http_0001")
        self.call("POST", "/v1/devices/register",
                  {"installationId": "inst_http_0001", "deviceToken": TOKEN_OK, "bundleId": BUNDLE,
                   "environment": "production"}, self.bearer(bearer))
        with mock.patch.object(self.provider, "send_push", side_effect=RuntimeError("boom")):
            with self.assertLogs("agentdeck.push_relay", level="ERROR"):
                status, _ = self.call("POST", "/v1/companion-events", EVENT, self.companion_headers())
        self.assertEqual(status, 500)
        self.assertFalse(self.store.is_event_processed(EVENT["eventId"]))
        status, body = self.call("POST", "/v1/companion-events", EVENT, self.companion_headers())
        self.assertEqual((status, body["deduplicated"], body["pushedDevicesCount"]), (200, False, 1))


class TestBuildPushProvider(unittest.TestCase):
    def test_disabled_gives_fake_provider(self):
        self.assertFalse(isinstance(relay_cli.build_push_provider({"apns": {"enabled": False}}), ApnsPushProvider))

    def test_enabled_without_key_fails_closed(self):
        cfg = {"apns": {"enabled": True, "teamId": "TEAM123456", "keyId": "KEY1234567",
                        "bundleId": BUNDLE, "privateKeyPath": "/nonexistent/AuthKey.p8"}}
        with self.assertRaises(RelayConfigError):
            relay_cli.build_push_provider(cfg)

    def test_bad_identifiers_fail_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            key = os.path.join(tmp, "AuthKey.p8")
            Path(key).write_text("x")
            if os.name != "nt":
                os.chmod(key, 0o400)
            cfg = {"apns": {"enabled": True, "teamId": "bad", "keyId": "KEY1234567",
                            "bundleId": BUNDLE, "privateKeyPath": key}}
            with self.assertRaises(RelayConfigError):
                relay_cli.build_push_provider(cfg)

    @unittest.skipIf(os.name == "nt", "POSIX permission bits")
    def test_group_readable_key_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            key = os.path.join(tmp, "AuthKey.p8")
            Path(key).write_text("x")
            os.chmod(key, 0o644)
            cfg = {"apns": {"enabled": True, "teamId": "TEAM123456", "keyId": "KEY1234567",
                            "bundleId": BUNDLE, "privateKeyPath": key}}
            with self.assertRaisesRegex(RelayConfigError, "chmod 400"):
                relay_cli.build_push_provider(cfg)

    def test_run_refuses_to_start_with_broken_apns_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg_path = os.path.join(tmp, "relay.json")
            Path(cfg_path).write_text(json.dumps({
                "server": {"host": "127.0.0.1", "port": 18999, "databasePath": os.path.join(tmp, "r.db")},
                "apns": {"enabled": True, "teamId": "TEAM123456", "keyId": "KEY1234567",
                         "bundleId": BUNDLE, "privateKeyPath": os.path.join(tmp, "missing.p8")},
                "security": {"mode": "production", "companionSecrets": {COMPANION_ID: COMPANION_SECRET}},
            }))
            if os.name != "nt":
                os.chmod(cfg_path, 0o600)
            args = relay_cli.build_parser().parse_args(["run", "-c", cfg_path])
            with mock.patch("sys.stderr"):
                self.assertEqual(args.func(args), 2)


if __name__ == "__main__":
    unittest.main()
