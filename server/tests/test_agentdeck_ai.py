import importlib.machinery
import importlib.util
import io
import json
from pathlib import Path
import socket
import unittest
from unittest import mock
import urllib.error

entry = Path(__file__).resolve().parents[1] / "agentdeck-ai"
loader = importlib.machinery.SourceFileLoader("agentdeck_ai_test", str(entry))
spec = importlib.util.spec_from_loader(loader.name, loader)
ai = importlib.util.module_from_spec(spec)
loader.exec_module(ai)


class AssistantTests(unittest.TestCase):
    def test_rejects_non_user_roles_and_oversized_messages(self):
        for role, prompt, code in (("system", "test", "request"),
                                   ("user", "a" * 3001, "too_large")):
            raw = json.dumps([{"role": role, "content": prompt}]).encode() + b"\n"
            with self.assertRaisesRegex(ai.AssistantError, code):
                ai.read_messages(io.BytesIO(raw))

    def test_response_request_uses_only_supplied_messages(self):
        prompt = [{"role": "user", "content": "¿Qué significa este error?"}]

        class Fixture:
            def open(self, request, *, timeout):
                self.request = request
                return io.BytesIO(json.dumps({"output": [
                    {"type": "reasoning"},
                    {"type": "message", "role": "assistant",
                     "content": [{"type": "output_text", "text": "Respuesta"}]},
                ]}).encode())

        fake = Fixture()
        self.assertEqual(ai.ask(prompt, "sk-fixture-only", opener=fake), ("Respuesta", None))
        data = json.loads(fake.request.data)
        self.assertEqual(data["input"], prompt)
        self.assertFalse(data["store"])
        self.assertNotIn("tools", data)
        self.assertEqual(fake.request.full_url, ai.ENDPOINT)



KEY = "sk-fixture-only-not-a-key"
PROMPT = [{"role": "user", "content": "¿Qué significa este error?"}]


class Opener:
    """Simulated OpenAI: answers every call the same way and counts calls."""

    def __init__(self, *, status=200, body=None, raises=None):
        self.status, self.body, self.raises = status, body, raises
        self.calls = 0

    def open(self, request, *, timeout):
        self.calls += 1
        self.request, self.timeout = request, timeout
        if self.raises is not None:
            raise self.raises
        raw = json.dumps(self.body).encode()
        if self.status != 200:
            raise urllib.error.HTTPError(
                ai.ENDPOINT, self.status, "error", {}, io.BytesIO(raw))
        return io.BytesIO(raw)


def error_body(code=None, type_=None):
    return {"error": {"message": "SECRET provider detail " + KEY,
                      "code": code, "type": type_}}


def reply(text, status="completed", reason=None):
    body = {"status": status, "output": []}
    if text:
        body["output"].append({"type": "message", "role": "assistant",
                               "content": [{"type": "output_text", "text": text}]})
    if reason:
        body["incomplete_details"] = {"reason": reason}
    return body


class ProviderErrorTests(unittest.TestCase):
    def assert_code(self, opener, code, reason=None):
        with self.assertRaises(ai.AssistantError) as caught:
            ai.ask(PROMPT, KEY, opener=opener)
        self.assertEqual(caught.exception.code, code)
        self.assertEqual(caught.exception.reason, reason)
        self.assertEqual(opener.calls, 1, "never retried (no second charge)")

    def test_rejected_credentials_and_permissions(self):
        self.assert_code(Opener(status=401, body=error_body("invalid_api_key")),
                         "unauthorized")
        self.assert_code(Opener(status=403, body=error_body()), "forbidden")

    def test_model_unavailable(self):
        self.assert_code(Opener(status=404, body=error_body("model_not_found")), "model")
        self.assert_code(Opener(status=400, body=error_body("model_not_found")), "model")
        self.assert_code(Opener(status=403, body=error_body("model_not_found")), "model")

    def test_quota_and_rate_limit(self):
        self.assert_code(Opener(status=429, body=error_body("insufficient_quota")), "quota")
        self.assert_code(Opener(status=429, body=error_body(None, "insufficient_quota")),
                         "quota")
        self.assert_code(Opener(status=429, body=error_body("rate_limit_exceeded")),
                         "rate_limited")
        self.assert_code(Opener(status=429, body="not json"), "rate_limited")

    def test_request_too_large_and_other_failures(self):
        self.assert_code(Opener(status=400, body=error_body("context_length_exceeded")),
                         "too_large")
        self.assert_code(Opener(status=413, body=error_body()), "too_large")
        self.assert_code(Opener(status=500, body=error_body()), "provider")

    def test_timeout_and_network(self):
        self.assert_code(Opener(raises=TimeoutError()), "timeout")
        self.assert_code(Opener(raises=urllib.error.URLError(socket.timeout())), "timeout")
        self.assert_code(Opener(raises=urllib.error.URLError(ConnectionRefusedError())),
                         "network")
        self.assertLess(ai.TIMEOUT_SECONDS, 45)  # below the app's SSH timeout


class ResponseTests(unittest.TestCase):
    def test_incomplete_with_text_is_returned_as_partial(self):
        opener = Opener(body=reply("Primera parte", "incomplete", "max_output_tokens"))
        self.assertEqual(ai.ask(PROMPT, KEY, opener=opener),
                         ("Primera parte", "max_output_tokens"))
        self.assertEqual(opener.calls, 1)

    def test_incomplete_without_text_explains_the_reason(self):
        for reason, expected in (("max_output_tokens", "max_output_tokens"),
                                 ("content_filter", "content_filter"),
                                 ("something_new", "other")):
            opener = Opener(body=reply("", "incomplete", reason))
            with self.assertRaises(ai.AssistantError) as caught:
                ai.ask(PROMPT, KEY, opener=opener)
            self.assertEqual((caught.exception.code, caught.exception.reason),
                             ("incomplete", expected))

    def test_long_reply_is_not_cut(self):
        text = "línea ñ " * 2000  # 16 000 characters, beyond the old 6 000 cut
        self.assertEqual(ai.ask(PROMPT, KEY, opener=Opener(body=reply(text))),
                         (text.strip(), None))

    def test_failed_status_and_empty_reply_are_provider_errors(self):
        for body in (reply("x", "failed"), reply("")):
            with self.assertRaises(ai.AssistantError) as caught:
                ai.ask(PROMPT, KEY, opener=Opener(body=body))
            self.assertEqual(caught.exception.code, "provider")


class LimitTests(unittest.TestCase):
    def read(self, messages):
        raw = json.dumps(messages, ensure_ascii=False).encode() + b"\n"
        return ai.read_messages(io.BytesIO(raw)), len(raw)

    def test_user_limit_counts_code_points_not_bytes(self):
        emoji = "😀" * ai.MAX_USER_CHARS  # 12 000 bytes, at the limit
        self.assertEqual(self.read([{"role": "user", "content": emoji}])[0][0]["content"],
                         emoji)
        with self.assertRaises(ai.AssistantError) as caught:
            self.read([{"role": "user", "content": emoji + "😀"}])
        self.assertEqual(caught.exception.code, "too_large")

    def test_multibyte_history_over_the_byte_limit(self):
        messages = [{"role": "user", "content": "hola"},
                    {"role": "assistant", "content": "漢" * 16_000},  # 48 000 bytes
                    {"role": "user", "content": "¿y ahora?"}]
        raw = json.dumps(messages, ensure_ascii=False).encode() + b"\n"
        self.assertGreater(len(raw), ai.MAX_REQUEST)
        with self.assertRaises(ai.AssistantError) as caught:
            ai.read_messages(io.BytesIO(raw))
        self.assertEqual(caught.exception.code, "too_large")


class OutputTests(unittest.TestCase):
    def run_main(self, opener, messages=PROMPT):
        raw = json.dumps(messages, ensure_ascii=False).encode() + b"\n"
        stdout, stderr = io.BytesIO(), io.StringIO()
        stdin = io.TextIOWrapper(io.BytesIO(raw))
        ascii_stdout = io.TextIOWrapper(stdout, encoding="ascii")
        with mock.patch.object(ai, "read_key", return_value=KEY), \
                mock.patch.object(ai.urllib.request, "build_opener", return_value=opener), \
                mock.patch.object(ai.sys, "stdin", stdin), \
                mock.patch.object(ai.sys, "stdout", ascii_stdout), \
                mock.patch.object(ai.sys, "stderr", stderr):
            code = ai.main(["chat"])
        ascii_stdout.flush()
        out = stdout.getvalue()
        ascii_stdout.detach()
        return code, out, stderr.getvalue()

    def test_errors_print_only_the_code(self):
        code, out, err = self.run_main(
            Opener(status=429, body=error_body("insufficient_quota")))
        self.assertEqual((code, json.loads(out)), (1, {"error": "quota"}))
        for secret in (KEY.encode(), b"SECRET", "¿Qué".encode()):
            self.assertNotIn(secret, out)
        self.assertEqual(err, "")

    def test_partial_reply_in_utf8_even_with_an_ascii_locale(self):
        code, out, _ = self.run_main(
            Opener(body=reply("Revisá el índice", "incomplete", "max_output_tokens")))
        self.assertEqual((code, json.loads(out.decode())),
                         (0, {"reply": "Revisá el índice", "incomplete": "max_output_tokens"}))

    def test_request_keeps_key_server_side_and_store_false(self):
        opener = Opener(body=reply("ok"))
        self.run_main(opener)
        data = json.loads(opener.request.data)
        self.assertIs(data["store"], False)
        self.assertEqual(data["input"], PROMPT)
        self.assertNotIn(KEY, opener.request.data.decode())
        self.assertEqual(opener.request.get_header("Authorization"), f"Bearer {KEY}")
