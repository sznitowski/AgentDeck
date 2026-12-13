#!/usr/bin/env bash
# Enables real APNs on the Push Relay. Run as root on the relay host:
#
#   sudo /opt/agentdeck/tooling/configure-apns.sh \
#     --key-file /root/AuthKey_ABC123DEFG.p8 --key-id ABC123DEFG --team-id TEAM123456 \
#     --bundle-id com.forjaloop.agentdeck [--environments production|sandbox|sandbox,production]
#
# The .p8 key is copied to /etc/agentdeck/secrets/AuthKey.p8 (agentdeck-relay 0400);
# delete your copy afterwards. The config change is verified offline first
# (`agentdeck-push-relay apns check`: key, ES256 signing, curl HTTP/2) and the relay
# is restarted and health-checked; on any failure the previous config is restored.
# Nothing secret is printed. Exit: 0 enabled; 1 rejected (previous config and key
# restored); 2 relay unhealthy after the change, previous config and key restored;
# 3 restore could not be verified. Any other failure or interruption after the key
# was copied also restores the previous config and key (EXIT trap).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"

key_file="" key_id="" team_id="" bundle_id="" environments="production"
while [ $# -gt 0 ]; do
  case "$1" in
    --key-file) key_file=${2:-}; shift ;;
    --key-id) key_id=${2:-}; shift ;;
    --team-id) team_id=${2:-}; shift ;;
    --bundle-id) bundle_id=${2:-}; shift ;;
    --environments) environments=${2:-}; shift ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

require_root
load_deploy_env
[ -f "$key_file" ] || die "--key-file must point to the AuthKey_<KEYID>.p8 downloaded from Apple"
[[ "$key_id" =~ ^[A-Z0-9]{10}$ ]] || die "--key-id must be the 10-character key ID"
[[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] || die "--team-id must be the 10-character Team ID"
[[ "$bundle_id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "--bundle-id must be a reverse-DNS bundle identifier"
[[ "$environments" =~ ^(production|sandbox)(,(production|sandbox))?$ ]] || die "--environments must be production, sandbox or sandbox,production"
[ -f "$RELAY_CONFIG" ] || die "$RELAY_CONFIG not found; run provision.sh first"

secrets_dir=$CONFIG_DIR/secrets
key_dest=$secrets_dir/AuthKey.p8
backup_dir=$(mktemp -d)
cp -p "$RELAY_CONFIG" "$backup_dir/push-relay.json"
[ -f "$key_dest" ] && cp -p "$key_dest" "$backup_dir/AuthKey.p8"

changed=0    # 1 once the key or config on disk may differ from the backup
restarted=0  # 1 once the relay was restarted with the new settings
settled=0    # 1 once the script reached an explicit final state

# Puts back the previous config and key byte-for-byte and verifies it.
# Never aborts half-way (no set -e inside): every step is attempted.
restore() {
  local ok=0
  cp -p "$backup_dir/push-relay.json" "$RELAY_CONFIG" || ok=1
  if [ -f "$backup_dir/AuthKey.p8" ]; then
    cp -p "$backup_dir/AuthKey.p8" "$key_dest" || ok=1
    cmp -s "$backup_dir/AuthKey.p8" "$key_dest" || ok=1
  else
    rm -f "$key_dest" || ok=1
    [ ! -e "$key_dest" ] || ok=1
  fi
  cmp -s "$backup_dir/push-relay.json" "$RELAY_CONFIG" || ok=1
  if [ "$ok" -eq 0 ]; then
    log "previous relay config and APNs key restored and verified"
  else
    warn "RESTORE INCOMPLETE: compare $RELAY_CONFIG and $key_dest with your own backup"
  fi
  return "$ok"
}

# Any exit that did not reach a final state (set -e failure, signal) restores
# the previous config and key before the backup is deleted.
finish() {
  local rc=$?
  if [ "$changed" -eq 1 ] && [ "$settled" -eq 0 ]; then
    warn "interrupted (exit $rc) after changing the APNs setup; restoring"
    restore || true
    if [ "$restarted" -eq 1 ]; then systemctl restart "$RELAY_UNIT" || true; fi
  fi
  rm -rf "$backup_dir"
  return 0
}
trap finish EXIT
trap 'exit 130' INT TERM

changed=1
install -d -m 0750 -o root -g "$RELAY_USER" "$secrets_dir"
install -m 0400 -o "$RELAY_USER" -g "$RELAY_USER" "$key_file" "$key_dest"

python3 - "$RELAY_CONFIG" "$key_dest" "$key_id" "$team_id" "$bundle_id" "$environments" <<'PY'
import json, os, sys
path, key, key_id, team_id, bundle_id, envs = sys.argv[1:7]
with open(path, encoding="utf-8") as f:
    cfg = json.load(f)
cfg["apns"] = {
    "enabled": True,
    "teamId": team_id,
    "keyId": key_id,
    "bundleId": bundle_id,
    "environments": envs.split(","),
    "privateKeyPath": key,
}
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
os.chmod(tmp, 0o600)
os.replace(tmp, path)
PY
chown "$RELAY_USER:$RELAY_USER" "$RELAY_CONFIG"
chmod 0600 "$RELAY_CONFIG"

# 1. Offline verification as the relay user (same file permissions as the service).
if ! runuser -u "$RELAY_USER" -- /usr/local/bin/agentdeck-push-relay apns check -c "$RELAY_CONFIG"; then
  warn "APNs configuration rejected"
  settled=1
  restore || exit 3
  exit 1
fi

# 2. Restart and verify the live relay reports APNs.
apns_live() {
  curl -fsS --max-time 5 "http://127.0.0.1:$RELAY_PORT/v1/health" |
    python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("apnsConfigured") is True else 1)'
}
restarted=1
if systemctl restart "$RELAY_UNIT" && "$HERE/healthcheck.sh" --wait 30 && apns_live; then
  settled=1
  log "APNs enabled for $bundle_id ($environments); relay healthy"
  log "remove your copy of the key: shred -u $key_file"
  exit 0
fi
warn "relay unhealthy after enabling APNs; restoring the previous configuration"
settled=1
restore || { systemctl restart "$RELAY_UNIT" || true; exit 3; }
systemctl restart "$RELAY_UNIT" || true
"$HERE/healthcheck.sh" --wait 30 || true
exit 2
