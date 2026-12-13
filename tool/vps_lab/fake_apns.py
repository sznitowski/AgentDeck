"""Lab-only APNs stand-in (behind Caddy, which speaks HTTP/2 to the client).

Verifies each request like Apple would for our purposes: POST /3/device/<hex>,
bearer JWT signed ES256 by the lab key (checked with openssl and the public key),
apns-topic, apns-push-type. Answers by device-token prefix:
  aa.. 200 (apns-id)        bb.. 410 Unregistered     cc.. 400 BadDeviceToken
  dd.. 403 ExpiredProviderToken once, then 200          ee.. 503 always
Every request is appended to the log file as one JSON line.
Usage: python3 -I fake_apns.py PORT PUBLIC_KEY_PEM LOG_FILE BUNDLE_ID
"""

import base64
import json
import os
import subprocess
import sys
import tempfile
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, PUBKEY, LOG, BUNDLE = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
seen_dd = set()


def b64d(part: str) -> bytes:
    return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))


def der(raw: bytes) -> bytes:
    def enc(b: bytes) -> bytes:
        b = b.lstrip(b"\x00") or b"\x00"
        if b[0] & 0x80:
            b = b"\x00" + b
        return b"\x02" + bytes([len(b)]) + b
    body = enc(raw[:32]) + enc(raw[32:])
    return b"\x30" + bytes([len(body)]) + body


def jwt_valid(token: str) -> bool:
    try:
        h, c, s = token.split(".")
        header = json.loads(b64d(h))
        if header.get("alg") != "ES256" or not header.get("kid"):
            return False
        claims = json.loads(b64d(c))
        if not claims.get("iss") or not isinstance(claims.get("iat"), int):
            return False
        with tempfile.NamedTemporaryFile(delete=False) as sig:
            sig.write(der(b64d(s)))
        try:
            r = subprocess.run(["openssl", "dgst", "-sha256", "-verify", PUBKEY, "-signature", sig.name],
                               input=f"{h}.{c}".encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        finally:
            os.unlink(sig.name)
        return r.returncode == 0
    except Exception:
        return False


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, reason=None):
        apns_id = str(uuid.uuid4()).upper()
        body = b"" if reason is None else json.dumps({"reason": reason}).encode()
        self.send_response(status)
        self.send_header("apns-id", apns_id)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        return apns_id

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        payload = self.rfile.read(length)
        token = self.path.rsplit("/", 1)[-1]
        auth = self.headers.get("authorization", "")
        record = {
            "path": self.path,
            "topic": self.headers.get("apns-topic"),
            "pushType": self.headers.get("apns-push-type"),
            "priority": self.headers.get("apns-priority"),
            "collapseId": self.headers.get("apns-collapse-id"),
            "jwtValid": auth.startswith("bearer ") and jwt_valid(auth[7:]),
            "payload": json.loads(payload or b"{}"),
        }
        if not self.path.startswith("/3/device/"):
            status, reason = 404, "BadPath"
        elif not record["jwtValid"]:
            status, reason = 403, "InvalidProviderToken"
        elif record["topic"] != BUNDLE:
            status, reason = 400, "BadTopic"
        elif record["pushType"] != "alert":
            status, reason = 400, "InvalidPushType"
        elif token.startswith("bb"):
            status, reason = 410, "Unregistered"
        elif token.startswith("cc"):
            status, reason = 400, "BadDeviceToken"
        elif token.startswith("dd") and token not in seen_dd:
            seen_dd.add(token)
            status, reason = 403, "ExpiredProviderToken"
        elif token.startswith("ee"):
            status, reason = 503, "ServiceUnavailable"
        else:
            status, reason = 200, None
        record["status"] = status
        record["apnsId"] = self.reply(status, reason)
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps(record) + "\n")


HTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
