"""Lab-only: runs the relay's real ApnsPushProvider (real openssl ES256, real
curl HTTP/2) against the fake APNs behind Caddy and prints one JSON result per
case. Launched by lab_inside.sh as agentdeck-relay under the relay unit's
sandbox (systemd-run). The host/CA overrides exist only as constructor hooks;
the relay's config file cannot set them.
Usage: python3 -I apns_probe.py SERVER_DIR KEY_PATH CA_FILE HOST:PORT
"""

import json
import sys

server_dir, key_path, ca_file, host = sys.argv[1:5]
sys.path.insert(0, server_dir)

from push_relay.apns_provider import ApnsPushProvider  # noqa: E402
from push_relay.jwt_helper import JwtTokenManager  # noqa: E402
from push_relay.models import DeviceRegistration  # noqa: E402

jwt = JwtTokenManager("LABTEAM001", "LABKEY0001", key_path)
jwt.check_key()
provider = ApnsPushProvider(
    jwt, "com.forjaloop.agentdeck", environments=["production"],
    host_overrides={"production": host}, ca_file=ca_file, sleep=lambda s: None,
)
print(json.dumps({"case": "runtime", "summary": provider.check_runtime()}))
for prefix in ("aa", "bb", "cc", "dd", "ee"):
    device = DeviceRegistration(installation_id="inst_" + "1" * 32, device_token=prefix * 32,
                                environment="production", bundle_id="com.forjaloop.agentdeck")
    payload = {"aps": {"alert": {"title": "AgentDeck lab", "body": 'quote " and \\ backslash'}, "sound": "default"},
               "agentdeck": {"eventId": "evt_lab_" + prefix}}
    r = provider.send_push(device, payload, collapse_id="agent:lab", priority=10)
    print(json.dumps({"case": prefix, "success": r.success, "status": r.status_code, "reason": r.reason,
                      "apnsId": r.apns_id, "attempts": r.attempts, "deactivate": r.is_unregistered}))
