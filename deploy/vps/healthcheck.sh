#!/usr/bin/env bash
# Health check for an AgentDeck host. Exit 0 = healthy.
#   healthcheck.sh [--wait SECONDS]
# With --wait, retries until healthy or the deadline, then requires both services
# to keep the same main PID for a few seconds (catches crash loops).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"

wait_seconds=0
[ "${1:-}" = "--wait" ] && wait_seconds=${2:-30}
require_root
load_deploy_env
STABLE_SECONDS=${STABLE_SECONDS:-4}

main_pid() { systemctl show -p MainPID --value "$1" 2>/dev/null; }
pid_user() { ps -o user= -p "$1" 2>/dev/null | tr -d ' '; }
json_status_ok() { python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("status")=="ok" else 1)'; }

results=()
check() {
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then results+=("PASS  $name"); return 0; fi
  results+=("FAIL  $name"); return 1
}

relay_loopback_only() {
  local addrs
  addrs=$(ss -Hltn "sport = :$RELAY_PORT" | awk '{print $4}')
  [ -n "$addrs" ] || return 1
  while read -r a; do
    case "$a" in 127.*:"$RELAY_PORT"|"[::1]:$RELAY_PORT") ;; *) return 1 ;; esac
  done <<< "$addrs"
}

https_health() {
  local ca_args=()
  [ "${TLS_MODE:-acme}" = internal ] && ca_args=(--cacert "$CADDY_LOCAL_CA")
  curl -fsS --max-time 10 "${ca_args[@]}" --resolve "$RELAY_DOMAIN:443:127.0.0.1" \
    "https://$RELAY_DOMAIN/v1/health" | json_status_ok
}

run_checks() {
  results=()
  local failed=0 pid
  check "relay unit active ($RELAY_UNIT)" systemctl is-active --quiet "$RELAY_UNIT" || failed=1
  check "companion unit active ($COMPANION_UNIT)" systemctl is-active --quiet "$COMPANION_UNIT" || failed=1
  pid=$(main_pid "$RELAY_UNIT")
  check "relay runs as $RELAY_USER" test "$(pid_user "${pid:-0}")" = "$RELAY_USER" || failed=1
  pid=$(main_pid "$COMPANION_UNIT")
  check "companion runs as $DEV_USER" test "$(pid_user "${pid:-0}")" = "$DEV_USER" || failed=1
  check "relay /v1/health ok on 127.0.0.1:$RELAY_PORT" \
    bash -c "curl -fsS --max-time 5 http://127.0.0.1:$RELAY_PORT/v1/health | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get(\"status\")==\"ok\" else 1)'" || failed=1
  check "relay port $RELAY_PORT bound to loopback only" relay_loopback_only || failed=1
  check "companion CLI usable by $DEV_USER (app SSH path)" \
    bash -c "runuser -u '$DEV_USER' -- /usr/local/bin/agentdeck-companion health --json | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get(\"status\")==\"ok\" else 1)'" || failed=1
  if python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("apns",{}).get("enabled") else 1)' "$RELAY_CONFIG" 2>/dev/null; then
    check "relay reports APNs configured (apns.enabled in config)"       bash -c "curl -fsS --max-time 5 http://127.0.0.1:$RELAY_PORT/v1/health | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get(\"apnsConfigured\") is True else 1)'" || failed=1
  fi
  if [ -n "${RELAY_DOMAIN:-}" ]; then
    check "relay /v1/health ok via HTTPS (Caddy, $RELAY_DOMAIN)" https_health || failed=1
  fi
  return $failed
}

deadline=$(( $(date +%s) + wait_seconds ))
while :; do
  if run_checks; then
    if [ "$wait_seconds" -gt 0 ]; then
      r1=$(main_pid "$RELAY_UNIT"); c1=$(main_pid "$COMPANION_UNIT")
      sleep "$STABLE_SECONDS"
      r2=$(main_pid "$RELAY_UNIT"); c2=$(main_pid "$COMPANION_UNIT")
      if [ "$r1" != "$r2" ] || [ "$c1" != "$c2" ] || [ "$r2" = 0 ] || [ "$c2" = 0 ]; then
        results+=("FAIL  services stable for ${STABLE_SECONDS}s (main PID changed: crash loop?)")
        [ "$(date +%s)" -lt "$deadline" ] && continue
        printf '%s\n' "${results[@]}"; echo "UNHEALTHY"; exit 1
      fi
      results+=("PASS  services stable for ${STABLE_SECONDS}s")
    fi
    printf '%s\n' "${results[@]}"; echo "HEALTHY"; exit 0
  fi
  [ "$(date +%s)" -lt "$deadline" ] || break
  sleep 2
done
printf '%s\n' "${results[@]}"; echo "UNHEALTHY"; exit 1
