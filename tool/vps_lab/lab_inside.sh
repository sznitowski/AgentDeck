#!/usr/bin/env bash
# H1.2 VPS lab. Runs as root INSIDE a disposable container whose PID 1 is systemd.
# Driven by tool/vps_systemd_lab_docker.ps1; never run it on a real host.
set -uo pipefail
[ -f /.dockerenv ] || { echo "refusing to run outside the lab container" >&2; exit 99; }

SRC=/src
DEV=devlab
export DOMAIN=relay.lab.test   # exported: used by the https() helper inside bash -c
PROJECT=projlab
SESSION=ad_agent_lab_${PROJECT}_0001
JOURNAL=/var/lib/agentdeck/companion/events.jsonl
CUNIT=agentdeck-companion@${DEV}.service
RUNIT=agentdeck-push-relay.service
TOOLING=/opt/agentdeck/tooling
REL=/root/releases
PASS=0 FAIL=0

pass() { echo "  PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*"; FAIL=$((FAIL + 1)); }
scenario() { echo; echo "[$1] $2"; }
# expect "description" cmd... : PASS if the command succeeds.
expect() {
  local d=$1; shift
  if "$@" >/tmp/lab.out 2>&1; then pass "$d"; else fail "$d"; tail -n 20 /tmp/lab.out | sed 's/^/        /'; fi
}
# expect_fail "description" cmd... : PASS if the command fails.
expect_fail() {
  local d=$1; shift
  if "$@" >/tmp/lab.out 2>&1; then fail "$d (unexpectedly succeeded)"; tail -n 10 /tmp/lab.out | sed 's/^/        /'
  else pass "$d"; sed -n '1p' /tmp/lab.out | sed 's/^/        -> /'; fi
}
as_dev() { runuser -l "$DEV" -c "$1"; }
main_pid() { systemctl show -p MainPID --value "$1"; }
# The companion's first scan is a silent baseline; a transition that happens
# before it is absorbed. Wait until the service has run several 2 s cycles.
wait_companion_scanning() {
  for _ in $(seq 1 30); do
    local pid; pid=$(main_pid "$CUNIT")
    if [ "${pid:-0}" != 0 ] && [ "$(ps -o etimes= -p "$pid" | tr -d ' ')" -ge 10 ] 2>/dev/null; then return 0; fi
    sleep 1
  done
}
pane_pid() { as_dev "tmux display-message -p -t $SESSION '#{pane_pid}'"; }
# wait_event TYPE MIN_SEQ: waits for a journal event of TYPE for $PROJECT with sequence > MIN_SEQ.
wait_event() {
  local type=$1 min_seq=$2
  for _ in $(seq 1 30); do
    if python3 - "$JOURNAL" "$type" "$PROJECT" "$min_seq" <<'PY'
import json, sys
path, typ, project, min_seq = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
try:
    lines = open(path, encoding="utf-8").read().splitlines()
except FileNotFoundError:
    sys.exit(1)
for line in lines:
    e = json.loads(line)
    if e.get("type") == typ and e.get("projectId") == project and int(e.get("sequence", 0)) > min_seq:
        print(json.dumps({k: e.get(k) for k in ("sequence", "type", "projectId", "detectedAt", "destination")}))
        sys.exit(0)
sys.exit(1)
PY
    then return 0; fi
    sleep 1
  done
  return 1
}
last_seq() { python3 -c "
import json,sys
try: print(max([json.loads(l).get('sequence',0) for l in open('$JOURNAL')] or [0]))
except FileNotFoundError: print(0)"; }
relay_processed_events() {
  python3 - <<'PY'
import json, urllib.request
cfg = json.load(open("/etc/agentdeck/agentdeck-companion.json"))["relay"]
req = urllib.request.Request("http://127.0.0.1:8443/v1/status", headers={
    "X-Companion-Id": cfg["companionId"], "X-Companion-Secret": cfg["companionSecret"]})
print(json.load(urllib.request.urlopen(req, timeout=5))["stats"]["processedEvents"])
PY
}
current_version() { cat /opt/agentdeck/current/VERSION; }
https() { curl -sS --max-time 10 --cacert /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt --resolve "$DOMAIN:443:127.0.0.1" "$@"; }

echo "AgentDeck H1.2 VPS lab (systemd $(systemctl --version | head -1 | awk '{print $2}'), $(. /etc/os-release; echo "$PRETTY_NAME"), python $(python3 -V | cut -d' ' -f2), tmux $(tmux -V | cut -d' ' -f2), $(caddy version | cut -d' ' -f1))"

# ---------------------------------------------------------------------------
scenario 0 "Static analysis of the VPS tooling (shellcheck)"
expect "shellcheck: no errors or warnings in deploy/vps/*.sh" shellcheck -x -S warning -P "$SRC/deploy/vps" "$SRC"/deploy/vps/*.sh

# ---------------------------------------------------------------------------
scenario A "Real systemd as PID 1"
expect "PID 1 is systemd" test "$(ps -p 1 -o comm=)" = systemd
systemctl is-system-running --wait >/dev/null 2>&1
state=$(systemctl is-system-running)
expect "system state usable ($state)" bash -c "[ '$state' = running ] || [ '$state' = degraded ]"

# ---------------------------------------------------------------------------
scenario B "Development user creates the tmux agent session BEFORE the service exists"
useradd -m -s /bin/bash "$DEV"
useradd --system --no-create-home --shell /usr/sbin/nologin agentdeck   # old unit's user (control)
expect "dev user has only its own group (no sudo/adm/docker)" test "$(id -nG "$DEV")" = "$DEV"
expect "dev user's group has no other members" test -z "$(getent group "$DEV" | cut -d: -f4)"
as_dev "mkdir -p ~/.lab ~/$PROJECT && cd ~/$PROJECT && git init -q && git -c user.email=lab@lab -c user.name=lab commit -q --allow-empty -m init"
cat > /home/$DEV/lab-agent.sh <<'EOF'
#!/bin/sh
echo "[RUNNING] lab agent started"
for s in 1 2; do
  while [ ! -f "$HOME/.lab/stage$s" ]; do sleep 1; done
  cat "$HOME/.lab/stage$s"
done
exec sleep infinity
EOF
chown "$DEV:$DEV" /home/$DEV/lab-agent.sh
as_dev "tmux new-session -d -s $SESSION 'sh ~/lab-agent.sh'"
expect "session $SESSION exists for $DEV" as_dev "tmux has-session -t $SESSION"
PANE_PID=$(pane_pid)
echo "        socket: $(ls -d /tmp/tmux-$(id -u $DEV)) (mode $(stat -c %a /tmp/tmux-$(id -u $DEV))), pane pid $PANE_PID"

# ---------------------------------------------------------------------------
scenario C "Control: old unit settings cannot see the session; new settings can (systemd-run)"
expect_fail "old design: User=agentdeck" systemd-run --wait --pipe --quiet -p User=agentdeck tmux list-sessions
expect_fail "old design: User=$DEV + PrivateTmp=yes" systemd-run --wait --pipe --quiet -p User=$DEV -p PrivateTmp=yes tmux list-sessions
expect "new design: User=$DEV, PrivateTmp=no, ProtectSystem=strict, ProtectHome=read-only" \
  bash -c "systemd-run --wait --pipe --quiet -p User=$DEV -p PrivateTmp=no -p ProtectSystem=strict -p ProtectHome=read-only -p NoNewPrivileges=yes -p 'RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6' tmux list-sessions | grep -q '^$SESSION:'"

# ---------------------------------------------------------------------------
scenario D "Provision (idempotent) and build release lab-v1"
mkdir -p "$REL"
expect "build release lab-v1 from the working tree" bash -c "cd $SRC && deploy/vps/build-release.sh --from-worktree --version lab-v1 --out $REL"
mkdir -p /root/x1 && tar -xzf "$REL/agentdeck-server-lab-v1.tar.gz" -C /root/x1
expect "release excludes tests and caches" bash -c "! find /root/x1 -name tests -o -name '__pycache__' -o -name '*.db' | grep -q ."
PKG_CADDY_SUM=$(sha256sum /etc/caddy/Caddyfile | cut -d' ' -f1)
echo "        package default /etc/caddy/Caddyfile present: $(head -n1 /etc/caddy/Caddyfile)"
expect_fail "provision without --replace-caddyfile refuses the package's Caddyfile" /root/x1/deploy/vps/provision.sh --dev-user "$DEV" --relay-domain "$DOMAIN" --tls internal --server-id srv_vpslab --skip-packages
expect "refused Caddyfile is byte-identical" test "$(sha256sum /etc/caddy/Caddyfile | cut -d' ' -f1)" = "$PKG_CADDY_SUM"
expect "refusal happened before any change (no /etc/agentdeck, no relay user)" bash -c "[ ! -e /etc/agentdeck ] && ! id agentdeck-relay"
expect "provision run 1 with --replace-caddyfile" /root/x1/deploy/vps/provision.sh --dev-user "$DEV" --relay-domain "$DOMAIN" --tls internal --server-id srv_vpslab --skip-packages --replace-caddyfile
expect "replaced Caddyfile backed up byte-identical" bash -c "[ \"\$(sha256sum /etc/caddy/Caddyfile.bak.* | head -1 | cut -d' ' -f1)\" = '$PKG_CADDY_SUM' ]"
expect "managed Caddyfile carries the AgentDeck marker" grep -q '^# Managed by AgentDeck' /etc/caddy/Caddyfile
sums1=$(sha256sum /etc/agentdeck/*.json /etc/caddy/Caddyfile | sha256sum)
expect "provision run 2 (idempotent, no flag needed for its own Caddyfile)" /root/x1/deploy/vps/provision.sh --dev-user "$DEV" --relay-domain "$DOMAIN" --tls internal --server-id srv_vpslab --skip-packages
sums2=$(sha256sum /etc/agentdeck/*.json /etc/caddy/Caddyfile | sha256sum)
expect "second run kept configs/secrets byte-identical" test "$sums1" = "$sums2"
expect "companion config root:$DEV 0640" test "$(stat -c '%U:%G %a' /etc/agentdeck/agentdeck-companion.json)" = "root:$DEV 640"
expect "relay config agentdeck-relay 0600" test "$(stat -c '%U:%G %a' /etc/agentdeck/push-relay.json)" = "agentdeck-relay:agentdeck-relay 600"
expect "deploy.env holds only DEV_USER, SERVER_ID, RELAY_DOMAIN, TLS_MODE" \
  test "$(grep -v '^#' /etc/agentdeck/deploy.env | cut -d= -f1 | sort | tr '\n' ' ')" = "DEV_USER RELAY_DOMAIN SERVER_ID TLS_MODE "
expect "relay user has no login shell" test "$(getent passwd agentdeck-relay | cut -d: -f7)" = /usr/sbin/nologin
expect "Caddyfile validated by real Caddy" caddy validate --adapter caddyfile --config /etc/caddy/Caddyfile
# Register the project for the companion (operator step) before first start.
python3 - <<PY
import json
p = "/etc/agentdeck/agentdeck-companion.json"
c = json.load(open(p))
c["pollIntervals"]["agentsSec"] = 2
c["projects"] = [{"id": "$PROJECT", "name": "Lab Project", "workingDirectory": "/home/$DEV/$PROJECT"}]
json.dump(c, open(p, "w"), indent=2)
PY

# ---------------------------------------------------------------------------
scenario E "Install lab-v1: services start, health check passes"
expect "install-release lab-v1 exits 0" $TOOLING/install-release.sh "$REL/agentdeck-server-lab-v1.tar.gz"
cat /tmp/lab.out | grep -E '^(PASS|FAIL)  ' | sed 's/^/        /'
expect "current = lab-v1" test "$(current_version)" = lab-v1
CPID=$(main_pid "$CUNIT")
expect "companion process runs as $DEV" test "$(ps -o user= -p "$CPID" | tr -d ' ')" = "$DEV"
expect "journal dir owned by $DEV" test "$(stat -c %U /var/lib/agentdeck/companion)" = "$DEV"
expect "relay db dir owned by agentdeck-relay, 0700" test "$(stat -c '%U %a' /var/lib/agentdeck/relay)" = "agentdeck-relay 700"
props=$(systemctl show "$CUNIT" -p PrivateTmp -p ProtectHome -p ProtectSystem -p NoNewPrivileges | tr '\n' ' ')
echo "        $CUNIT: $props"
expect "unit sandbox: PrivateTmp=no ProtectHome=read-only ProtectSystem=strict NoNewPrivileges=yes" \
  bash -c "echo '$props' | grep -q 'PrivateTmp=no' && echo '$props' | grep -q 'ProtectHome=read-only' && echo '$props' | grep -q 'ProtectSystem=strict' && echo '$props' | grep -q 'NoNewPrivileges=yes'"
U=$(id -u "$DEV"); G=$(id -g "$DEV")
expect_fail "live service namespace: cannot write the dev home" nsenter -t "$CPID" -m -S "$U" -G "$G" -- touch /home/$DEV/probe
expect_fail "live service namespace: cannot write /etc/agentdeck" nsenter -t "$CPID" -m -S "$U" -G "$G" -- touch /etc/agentdeck/probe
expect "live service namespace: can write its journal dir" nsenter -t "$CPID" -m -S "$U" -G "$G" -- sh -c "touch /var/lib/agentdeck/companion/probe && rm /var/lib/agentdeck/companion/probe"

# ---------------------------------------------------------------------------
scenario F "The service observer detects the dev user's session"
wait_companion_scanning   # baseline scan has seen the running agent
seq0=$(last_seq)
as_dev "printf '[WAITING_USER] Approve command? [y/n]\n' > ~/.lab/stage1"
expect "journal gets agentWaitingUser for $PROJECT from the service" wait_event agentWaitingUser "$seq0"
cp /tmp/lab.out /tmp/event-waiting.json
sed 's/^/        /' /tmp/event-waiting.json
expect "the event names the tmux session $SESSION" grep -q "\"tmuxSessionName\": \"$SESSION\"" /tmp/event-waiting.json
# The outbox flushes on the next scan cycle; allow a few cycles.
processed=0
for _ in $(seq 1 15); do
  processed=$(relay_processed_events 2>/dev/null || echo 0)
  [ "$processed" -ge 1 ] && break
  sleep 1
done
expect "companion forwarded it to the relay (relay processedEvents=$processed)" test "$processed" -ge 1

# ---------------------------------------------------------------------------
scenario G "Restart the service: the session survives and stays visible"
OLD_CPID=$(main_pid "$CUNIT")
systemctl restart "$CUNIT"
sleep 3
NEW_CPID=$(main_pid "$CUNIT")
expect "service restarted (main PID $OLD_CPID -> $NEW_CPID)" bash -c "[ '$NEW_CPID' != '$OLD_CPID' ] && [ '$NEW_CPID' != 0 ] && systemctl is-active --quiet $CUNIT"
expect "tmux session still alive" as_dev "tmux has-session -t $SESSION"
expect "same agent process (pane pid $PANE_PID)" test "$(pane_pid)" = "$PANE_PID"
systemctl stop "$CUNIT"
expect "session survives a full service stop" as_dev "tmux has-session -t $SESSION"
systemctl start "$CUNIT"; wait_companion_scanning
seq1=$(last_seq)
as_dev "printf '[FAILED] lab agent crashed\n' > ~/.lab/stage2"
expect "after restart the new service process detects the session (agentFailed)" wait_event agentFailed "$seq1"
sed 's/^/        /' /tmp/lab.out

# ---------------------------------------------------------------------------
scenario H "Relay reachable over HTTPS (Caddy); internal port on loopback only"
echo "        listeners: $(ss -Hltn | awk '{print $4}' | sort -u | tr '\n' ' ')"
expect "8443 bound to 127.0.0.1 only" bash -c "[ \"\$(ss -Hltn 'sport = :8443' | awk '{print \$4}')\" = 127.0.0.1:8443 ]"
IP=$(hostname -I | awk '{print $1}')
expect_fail "relay NOT reachable on $IP:8443" curl -sS --max-time 3 "http://$IP:8443/v1/health"
expect "HTTPS https://$DOMAIN/v1/health via Caddy" bash -c "$(declare -f https); https https://$DOMAIN/v1/health | grep -q '\"status\": \"ok\"'"
expect "HTTPS also reachable on the external interface ($IP:443)" bash -c "curl -sS --max-time 5 --cacert /var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt --resolve $DOMAIN:443:$IP https://$DOMAIN/v1/health | grep -q ok"
expect "HTTP :80 redirects to HTTPS" bash -c "curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --resolve $DOMAIN:80:127.0.0.1 http://$DOMAIN/v1/health | grep -Eq '^30[178] https://'"
expect "non-/v1 paths are not proxied (404)" bash -c "$(declare -f https); [ \"\$(https -o /dev/null -w '%{http_code}' https://$DOMAIN/admin)\" = 404 ]"
CODE=$(runuser -u agentdeck-relay -- /usr/local/bin/agentdeck-push-relay pairing create -c /etc/agentdeck/push-relay.json | python3 -c 'import json,sys; print(json.load(sys.stdin)["pairingCode"])')
INST=inst_$(python3 -c 'import secrets; print(secrets.token_hex(16))')
TOKEN=$(https -X POST -H 'Content-Type: application/json' -d "{\"installationId\":\"$INST\",\"pairingCode\":\"$CODE\"}" "https://$DOMAIN/v1/pairing/exchange" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("installationToken",""))')
expect "pairing exchange through Caddy returns a token" bash -c "[[ '$TOKEN' == adt_* ]]"
REG="{\"installationId\":\"$INST\",\"deviceToken\":\"apns_lab_token_0001\"}"
expect "device registration through Caddy with bearer -> 200" bash -c "$(declare -f https); [ \"\$(https -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H 'Authorization: Bearer $TOKEN' -d '$REG' https://$DOMAIN/v1/devices/register)\" = 200 ]"
expect "device registration through Caddy without bearer -> 401" bash -c "$(declare -f https); [ \"\$(https -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '$REG' https://$DOMAIN/v1/devices/register)\" = 401 ]"
head -c 70000 /dev/zero | tr '\0' a > /tmp/big
big_code=$(https -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data-binary @/tmp/big "https://$DOMAIN/v1/pairing/exchange")
direct_code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 -X POST -H 'Content-Type: application/json' --data-binary @/tmp/big http://127.0.0.1:8443/v1/pairing/exchange)
# Caddy 2.6.2 (Ubuntu 24.04 package) answers 502 when request_body max_size is
# exceeded; the body is still cut at the edge. Any 2xx would be a failure.
expect "70 KB body rejected through Caddy (HTTP $big_code; 413 or 502 accepted)" bash -c "[ '$big_code' = 413 ] || [ '$big_code' = 502 ]"
expect "70 KB body rejected by the relay itself on loopback (HTTP $direct_code)" test "$direct_code" = 413

# ---------------------------------------------------------------------------
scenario I "Broken release (crashes at runtime) -> automatic rollback"
rm -rf /tmp/srcbad && cp -a "$SRC" /tmp/srcbad
sed -i 's/^        self._is_running = True$/        raise RuntimeError("lab: deliberately broken release")/' /tmp/srcbad/server/agentdeck_companion/daemon.py
grep -q 'deliberately broken' /tmp/srcbad/server/agentdeck_companion/daemon.py || fail "could not inject the runtime fault"
(cd /tmp/srcbad && deploy/vps/build-release.sh --from-worktree --version lab-bad --out "$REL") >/dev/null
$TOOLING/install-release.sh "$REL/agentdeck-server-lab-bad.tar.gz" >/tmp/install-bad.out 2>&1; rc=$?
grep -E 'UNHEALTHY|rolled back|FAIL  companion' /tmp/install-bad.out | sed 's/^/        /'
expect "install-release exit code 2 (rolled back)" test "$rc" = 2
expect "current is lab-v1 again" test "$(current_version)" = lab-v1
expect "failed release kept for inspection" bash -c "ls -d /opt/agentdeck/releases/*-lab-bad.failed"
expect "health check passes after rollback" $TOOLING/healthcheck.sh --wait 20
expect "tmux session untouched by the failed deploy" test "$(pane_pid)" = "$PANE_PID"

# ---------------------------------------------------------------------------
scenario J "Release with a syntax error is rejected before switching"
rm -rf /tmp/srcsyn && cp -a "$SRC" /tmp/srcsyn
printf '\ndef broken(:\n' >> /tmp/srcsyn/server/push_relay/models.py
(cd /tmp/srcsyn && deploy/vps/build-release.sh --from-worktree --version lab-syntax --out "$REL") >/dev/null
PID_BEFORE=$(main_pid "$RUNIT")
$TOOLING/install-release.sh "$REL/agentdeck-server-lab-syntax.tar.gz" >/tmp/install-syn.out 2>&1; rc=$?
expect "install-release exit code 1 (rejected)" test "$rc" = 1
expect "current still lab-v1, services not restarted" bash -c "[ \"\$(cat /opt/agentdeck/current/VERSION)\" = lab-v1 ] && [ \"\$(systemctl show -p MainPID --value $RUNIT)\" = '$PID_BEFORE' ]"

# ---------------------------------------------------------------------------
scenario K "Upgrade to lab-v2, then manual rollback and roll forward"
(cd "$SRC" && deploy/vps/build-release.sh --from-worktree --version lab-v2 --out "$REL") >/dev/null
expect "install lab-v2 exits 0" $TOOLING/install-release.sh "$REL/agentdeck-server-lab-v2.tar.gz"
expect "current lab-v2, previous lab-v1" bash -c "[ \"\$(cat /opt/agentdeck/current/VERSION)\" = lab-v2 ] && [ \"\$(cat /opt/agentdeck/previous/VERSION)\" = lab-v1 ]"
expect "rollback.sh exits 0" $TOOLING/rollback.sh
expect "current lab-v1 after rollback" test "$(current_version)" = lab-v1
expect "rollback.sh again rolls forward to lab-v2" bash -c "$TOOLING/rollback.sh >/dev/null && [ \"\$(cat /opt/agentdeck/current/VERSION)\" = lab-v2 ]"
expect "re-provision with a release installed keeps everything healthy" bash -c "/root/x1/deploy/vps/provision.sh --dev-user $DEV --relay-domain $DOMAIN --tls internal --server-id srv_vpslab --skip-packages >/dev/null && $TOOLING/healthcheck.sh --wait 20"
expect "agent session survived every deploy, restart and rollback" bash -c "[ \"\$(runuser -l $DEV -c \"tmux display-message -p -t $SESSION '#{pane_pid}'\")\" = '$PANE_PID' ]"

# ---------------------------------------------------------------------------
scenario L "A foreign Caddyfile is refused and preserved"
cat > /etc/caddy/Caddyfile <<'EOF'
# Operator's own Caddyfile serving another site.
other.lab.test {
	respond "other site"
}
EOF
FOREIGN_SUM=$(sha256sum /etc/caddy/Caddyfile | cut -d' ' -f1)
/root/x1/deploy/vps/provision.sh --dev-user "$DEV" --relay-domain "$DOMAIN" --tls internal --server-id srv_vpslab --skip-packages >/tmp/prov-foreign.out 2>&1; rc=$?
expect "provision exits non-zero (rc=$rc)" test "$rc" -ne 0
sed -n '1p' /tmp/prov-foreign.out | sed 's/^/        -> /'
expect "foreign Caddyfile byte-identical after the refusal" test "$(sha256sum /etc/caddy/Caddyfile | cut -d' ' -f1)" = "$FOREIGN_SUM"
expect "services still healthy (nothing was changed or restarted)" $TOOLING/healthcheck.sh
expect "--replace-caddyfile replaces it and keeps a byte-identical backup" bash -c "/root/x1/deploy/vps/provision.sh --dev-user $DEV --relay-domain $DOMAIN --tls internal --server-id srv_vpslab --skip-packages --replace-caddyfile >/dev/null && grep -l 'other.lab.test' /etc/caddy/Caddyfile.bak.* | xargs sha256sum | cut -d' ' -f1 | grep -qx '$FOREIGN_SUM' && $TOOLING/healthcheck.sh --wait 20"

# ---------------------------------------------------------------------------
scenario M "systemctl restart returns an error -> rollback with verified version"
# Lab-only drop-ins: a unit refuses to start when the CURRENT release carries a
# marker file, so `systemctl restart` itself fails (ExecStartPre exits 1).
mkdir -p /etc/systemd/system/agentdeck-push-relay.service.d /etc/systemd/system/agentdeck-companion@.service.d
printf '[Service]\nExecStartPre=/bin/sh -c "test ! -e /opt/agentdeck/current/server/LAB_FAIL_RELAY_RESTART"\n' \
  > /etc/systemd/system/agentdeck-push-relay.service.d/lab-restart-fault.conf
printf '[Service]\nExecStartPre=/bin/sh -c "test ! -e /opt/agentdeck/current/server/LAB_FAIL_COMPANION_RESTART"\n' \
  > /etc/systemd/system/agentdeck-companion@.service.d/lab-restart-fault.conf
systemctl daemon-reload
BASE_VERSION=$(current_version)
echo "        current before: $BASE_VERSION"
for target in RELAY COMPANION; do
  ver=lab-fail-$(echo "$target" | tr 'A-Z' 'a-z')
  unit=$RUNIT; [ "$target" = COMPANION ] && unit=$CUNIT
  rm -rf /tmp/srcfail && cp -a "$SRC" /tmp/srcfail && touch "/tmp/srcfail/server/LAB_FAIL_${target}_RESTART"
  (cd /tmp/srcfail && deploy/vps/build-release.sh --from-worktree --version "$ver" --out "$REL") >/dev/null
  $TOOLING/install-release.sh "$REL/agentdeck-server-$ver.tar.gz" >/tmp/install-fail.out 2>&1; rc=$?
  grep -E 'systemctl restart .* failed|rolled back to version|Job for' /tmp/install-fail.out | sed 's/^/        /'
  expect "$ver: systemctl restart of $unit reported as failed" grep -q "systemctl restart $unit failed" /tmp/install-fail.out
  expect "$ver: install-release exit code 2 (rc=$rc)" test "$rc" = 2
  expect "$ver: restored version $BASE_VERSION verified by the script" grep -q "rolled back to version $BASE_VERSION .*verified healthy" /tmp/install-fail.out
  expect "$ver: current is $BASE_VERSION" test "$(current_version)" = "$BASE_VERSION"
  expect "$ver: both units active after rollback" bash -c "systemctl is-active --quiet $RUNIT && systemctl is-active --quiet $CUNIT"
done
# rollback.sh: the rollback target itself cannot restart -> original restored.
PREV_DIR=$(readlink -f /opt/agentdeck/previous)
touch "$PREV_DIR/server/LAB_FAIL_RELAY_RESTART"
$TOOLING/rollback.sh >/tmp/rollback-fail.out 2>&1; rc=$?
grep -E 'systemctl restart .* failed|restored|rollback target' /tmp/rollback-fail.out | sed 's/^/        /'
expect "rollback.sh exit code 2 when the target cannot restart (rc=$rc)" test "$rc" = 2
expect "rollback.sh restored $BASE_VERSION" test "$(current_version)" = "$BASE_VERSION"
rm -f "$PREV_DIR/server/LAB_FAIL_RELAY_RESTART"
rm -rf /etc/systemd/system/agentdeck-push-relay.service.d /etc/systemd/system/agentdeck-companion@.service.d
systemctl daemon-reload
expect "healthy after removing the lab fault drop-ins" $TOOLING/healthcheck.sh --wait 20
expect "agent session still alive after scenario M" bash -c "[ \"\$(runuser -l $DEV -c \"tmux display-message -p -t $SESSION '#{pane_pid}'\")\" = '$PANE_PID' ]"

# ---------------------------------------------------------------------------
scenario N "Real APNs path: configure-apns.sh, ES256 via openssl, HTTP/2 via curl in the relay sandbox"
KEYDIR=/root/apnslab
mkdir -p "$KEYDIR"
openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt > "$KEYDIR/AuthKey_LABKEY0001.p8"
openssl pkey -in "$KEYDIR/AuthKey_LABKEY0001.p8" -pubout -out "$KEYDIR/pub.pem"
printf -- '-----BEGIN PRIVATE KEY-----\nbm90IGEga2V5\n-----END PRIVATE KEY-----\n' > "$KEYDIR/broken.p8"
CFG_BEFORE=$(sha256sum /etc/agentdeck/push-relay.json | cut -d' ' -f1)
$TOOLING/configure-apns.sh --key-file "$KEYDIR/broken.p8" --key-id LABKEY0001 --team-id LABTEAM001 \
  --bundle-id com.forjaloop.agentdeck >/tmp/apns-bad.out 2>&1; rc=$?
expect "broken key rejected by configure-apns.sh (rc=$rc)" test "$rc" = 1
grep -o '"error": "[^"]*"' /tmp/apns-bad.out | head -1 | sed 's/^/        -> /'
expect "relay config restored byte-identical" test "$(sha256sum /etc/agentdeck/push-relay.json | cut -d' ' -f1)" = "$CFG_BEFORE"
expect "relay healthy and still apnsConfigured=false" bash -c "$TOOLING/healthcheck.sh >/dev/null && curl -fsS http://127.0.0.1:8443/v1/health | grep -q '\"apnsConfigured\": false'"
expect "configure-apns.sh with a valid P-256 key exits 0" $TOOLING/configure-apns.sh --key-file "$KEYDIR/AuthKey_LABKEY0001.p8" \
  --key-id LABKEY0001 --team-id LABTEAM001 --bundle-id com.forjaloop.agentdeck --environments production
expect "key is agentdeck-relay 0400 inside root:agentdeck-relay 0750" bash -c \
  "[ \"\$(stat -c '%U %a' /etc/agentdeck/secrets/AuthKey.p8)\" = 'agentdeck-relay 400' ] && [ \"\$(stat -c '%U:%G %a' /etc/agentdeck/secrets)\" = 'root:agentdeck-relay 750' ]"
expect "live relay reports apnsConfigured=true" bash -c "curl -fsS http://127.0.0.1:8443/v1/health | grep -q '\"apnsConfigured\": true'"
expect "apns check as agentdeck-relay (openssl ES256 + curl HTTP/2)" runuser -u agentdeck-relay -- /usr/local/bin/agentdeck-push-relay apns check -c /etc/agentdeck/push-relay.json
grep -E '"runtime"' /tmp/lab.out | sed 's/^/        /'
expect "health check now includes the APNs check" bash -c "$TOOLING/healthcheck.sh | grep -q 'PASS  relay reports APNs configured'"

# Regression (H2 review): a failure AFTER the new key was copied must restore
# the previous key and config (the first version only deleted its backup).
openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt > "$KEYDIR/AuthKey_LABKEY0002.p8"
KEY_A_SUM=$(sha256sum /etc/agentdeck/secrets/AuthKey.p8 | cut -d' ' -f1)
CFG_A_SUM=$(sha256sum /etc/agentdeck/push-relay.json | cut -d' ' -f1)
mkdir -p /tmp/failpy && printf '#!/bin/sh\nexit 42\n' > /tmp/failpy/python3 && chmod +x /tmp/failpy/python3
PATH="/tmp/failpy:$PATH" $TOOLING/configure-apns.sh --key-file "$KEYDIR/AuthKey_LABKEY0002.p8" --key-id LABKEY0002 \
  --team-id LABTEAM001 --bundle-id com.forjaloop.agentdeck >/tmp/apns-midfail.out 2>&1; rc=$?
grep -E 'interrupted|restored and verified|RESTORE' /tmp/apns-midfail.out | sed 's/^/        /'
expect "mid-way failure exits non-zero (rc=$rc)" test "$rc" -ne 0
expect "previous APNs key restored byte-identical" test "$(sha256sum /etc/agentdeck/secrets/AuthKey.p8 | cut -d' ' -f1)" = "$KEY_A_SUM"
expect "restored key still agentdeck-relay 0400" test "$(stat -c '%U %a' /etc/agentdeck/secrets/AuthKey.p8)" = 'agentdeck-relay 400'
expect "relay config restored byte-identical" test "$(sha256sum /etc/agentdeck/push-relay.json | cut -d' ' -f1)" = "$CFG_A_SUM"
expect "restore reported as verified" grep -q 'restored and verified' /tmp/apns-midfail.out
expect "no backup copy of a key left in /tmp" bash -c "! find /tmp -maxdepth 2 -path '/tmp/tmp.*' -name AuthKey.p8 2>/dev/null | grep -q ."
expect "relay healthy and still apnsConfigured=true" bash -c "$TOOLING/healthcheck.sh >/dev/null && curl -fsS http://127.0.0.1:8443/v1/health | grep -q '\"apnsConfigured\": true'"
rm -rf /tmp/failpy

# Registration through Caddy is validated against the real provider.
HEXTOK=$(python3 -c 'print("ab" * 32)')
reg_code() {
  https -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" \
    -d "{\"installationId\":\"$INST\",\"deviceToken\":\"$1\",\"environment\":\"$2\",\"bundleId\":\"$3\"}" "https://$DOMAIN/v1/devices/register"
}
expect "hex production token for com.forjaloop.agentdeck -> 200" test "$(reg_code "$HEXTOK" production com.forjaloop.agentdeck)" = 200
expect "sandbox token on a production-only relay -> 400" test "$(reg_code "$HEXTOK" sandbox com.forjaloop.agentdeck)" = 400
expect "other bundle ID -> 400" test "$(reg_code "$HEXTOK" production com.other.app)" = 400
expect "non-hex token -> 400" test "$(reg_code apns_lab_token_0001 production com.forjaloop.agentdeck)" = 400

# Fake APNs behind a second Caddy (HTTP/2 server); provider runs in the relay sandbox.
echo "127.0.0.1 apns.lab.test" >> /etc/hosts
: > /tmp/fake_apns.jsonl
setsid python3 -I "$SRC/tool/vps_lab/fake_apns.py" 9443 "$KEYDIR/pub.pem" /tmp/fake_apns.jsonl com.forjaloop.agentdeck >/tmp/fake_apns.out 2>&1 &
cat > /tmp/apns.Caddyfile <<'EOF'
{
	local_certs
	skip_install_trust
	admin off
	http_port 9080
	https_port 9444
	storage file_system /root/caddy-apns
}
apns.lab.test:9444 {
	reverse_proxy 127.0.0.1:9443
}
EOF
setsid caddy run --config /tmp/apns.Caddyfile --adapter caddyfile >/tmp/caddy-apns.log 2>&1 &
for _ in $(seq 1 30); do [ -f /root/caddy-apns/pki/authorities/local/root.crt ] && ss -Hltn 'sport = :9444' | grep -q . && break; sleep 1; done
install -m 0644 /root/caddy-apns/pki/authorities/local/root.crt /etc/agentdeck/lab-apns-ca.crt
sleep 2
proto=$(curl -s -o /dev/null -w '%{http_version}' --http2 --cacert /etc/agentdeck/lab-apns-ca.crt -X POST https://apns.lab.test:9444/3/device/probe)
expect "fake APNs endpoint speaks HTTP/2 (curl reports $proto)" test "$proto" = 2
systemd-run --wait --pipe --quiet -p User=agentdeck-relay -p ProtectSystem=strict -p ProtectHome=yes \
  -p PrivateTmp=yes -p PrivateDevices=yes -p NoNewPrivileges=yes -p MemoryDenyWriteExecute=yes \
  -p RestrictNamespaces=yes -p SystemCallArchitectures=native -p 'RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6' \
  python3 -I "$SRC/tool/vps_lab/apns_probe.py" /opt/agentdeck/current/server /etc/agentdeck/secrets/AuthKey.p8 \
  /etc/agentdeck/lab-apns-ca.crt apns.lab.test:9444 >/tmp/probe.out 2>&1
sed 's/^/        /' /tmp/probe.out
probe() { python3 - "$1" "$2" <<'PY'
import json, sys
case, expr = sys.argv[1], sys.argv[2]
rows = {}
for line in open("/tmp/probe.out"):
    try:
        r = json.loads(line)
        rows[r["case"]] = r
    except ValueError:
        pass
r = rows.get(case)
sys.exit(0 if r is not None and eval(expr, {}, {"r": r}) else 1)
PY
}
expect "runtime: curl with HTTP2 inside the sandbox" probe runtime '"HTTP2" in r["summary"]'
expect "aa: 200 with apns-id, first attempt" probe aa 'r["success"] and r["status"] == 200 and len(r["apnsId"]) == 36 and r["attempts"] == 1'
expect "bb: 410 Unregistered -> deactivate" probe bb 'r["status"] == 410 and r["reason"] == "Unregistered" and r["deactivate"]'
expect "cc: 400 BadDeviceToken -> deactivate" probe cc 'r["status"] == 400 and r["reason"] == "BadDeviceToken" and r["deactivate"]'
expect "dd: ExpiredProviderToken -> retried and delivered" probe dd 'r["success"] and r["attempts"] == 2'
expect "ee: 503 retried once, then reported" probe ee 'not r["success"] and r["status"] == 503 and r["attempts"] == 2 and not r["deactivate"]'
expect "fake APNs saw 7 requests, every JWT verified ES256 with the lab public key" python3 -c '
import json
rows = [json.loads(l) for l in open("/tmp/fake_apns.jsonl") if l.strip()]
rows = [r for r in rows if r["path"] != "/3/device/probe"]
assert len(rows) == 7, len(rows)
assert all(r["jwtValid"] for r in rows)
assert all(r["topic"] == "com.forjaloop.agentdeck" and r["pushType"] == "alert" and r["priority"] == "10" for r in rows)
assert all(r["collapseId"] == "agent:lab" for r in rows)
ok = [r for r in rows if r["path"].endswith("a" * 64)][0]
assert ok["payload"]["aps"]["alert"]["body"] == "quote \" and \\ backslash", ok["payload"]
'
pkill -f fake_apns.py || true
pkill -f apns.Caddyfile || true
expect "everything healthy after scenario N" $TOOLING/healthcheck.sh --wait 20

echo
echo "===================================================="
echo "H1.2/H2 VPS LAB: $PASS passed, $FAIL failed"
echo "===================================================="
[ "$FAIL" -eq 0 ]
