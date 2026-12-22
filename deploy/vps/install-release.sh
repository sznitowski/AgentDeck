#!/usr/bin/env bash
# Installs a release tarball, switches /opt/agentdeck/current atomically,
# restarts the services and health-checks them. On failure it rolls back to
# the previous release automatically.
#   sudo /opt/agentdeck/tooling/install-release.sh agentdeck-server-VERSION.tar.gz
# Exit codes: 0 installed; 1 rejected before switching (nothing changed);
#             2 unhealthy, rolled back successfully; 3 rollback also unhealthy/impossible.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"
KEEP_RELEASES=${KEEP_RELEASES:-3}

require_root
load_deploy_env
tarball=${1:-}
[ -f "$tarball" ] || die "usage: $0 <release.tar.gz>"

incoming=$(mktemp -d "$RELEASES_DIR/.incoming.XXXXXX")
# Must return 0: under `set -e` a failing EXIT trap would replace the script's
# exit code (found by the H1.2 lab: a healthy install exited 1, a rollback 1 not 2).
cleanup() {
  if [ -n "${incoming:-}" ]; then rm -rf "$incoming"; fi
  return 0
}
trap cleanup EXIT

# 1. Unpack and verify (nothing is switched yet) ------------------------------
tar -xzf "$tarball" -C "$incoming" --no-same-owner --no-same-permissions
version=$(head -n1 "$incoming/VERSION" 2>/dev/null || true)
valid_version "$version" || die "release has no valid VERSION file"
required=(server/agentdeck-companion server/agentdeck-push-relay
          server/agentdeck_companion/cli.py server/push_relay/cli.py)
if panel_enabled; then required+=(server/agentdeck-panel server/agentdeck_panel/cli.py); fi
for f in "${required[@]}"; do
  [ -f "$incoming/$f" ] || die "release is missing $f"
done
chown -R root:root "$incoming"
chmod -R u=rwX,go=rX "$incoming"
chmod 0755 "$incoming/server/agentdeck-companion" "$incoming/server/agentdeck-push-relay"
python3 -m compileall -q "$incoming/server" >/dev/null || die "release has Python syntax errors"
"$incoming/server/agentdeck-companion" version --json >/dev/null || die "companion entry point fails"
"$incoming/server/agentdeck-push-relay" version >/dev/null || die "relay entry point fails"
if [ -f "$incoming/server/agentdeck-ai" ]; then
  chmod 0755 "$incoming/server/agentdeck-ai"
  "$incoming/server/agentdeck-ai" version >/dev/null || die "AI entry point fails"
fi
if [ -f "$incoming/server/agentdeck-panel" ]; then
  chmod 0755 "$incoming/server/agentdeck-panel"
  "$incoming/server/agentdeck-panel" version >/dev/null || die "panel entry point fails"
fi
# Panel data is not part of a release: back it up first, with the NEW release's
# CLI, so a release that cannot read the current database is refused here.
if panel_enabled && [ -f "$PANEL_DB" ]; then
  "$HERE/panel-backup.sh" --cli "$incoming/server/agentdeck-panel" --label "pre-$version" >/dev/null ||
    die "pre-install backup of the panel database failed; nothing was changed"
fi

release_dir="$RELEASES_DIR/$(date -u +%Y%m%dT%H%M%SZ)-$version"
[ ! -e "$release_dir" ] || die "$release_dir already exists"
mv "$incoming" "$release_dir"
incoming=""

# 2. Switch -------------------------------------------------------------------
prev=$(current_release)
prev_version=""
if [ -n "$prev" ]; then prev_version=$(head -n1 "$prev/VERSION" 2>/dev/null || true); fi
ln -sfn "$CURRENT_LINK/server/agentdeck-companion" /usr/local/bin/agentdeck-companion
ln -sfn "$CURRENT_LINK/server/agentdeck-push-relay" /usr/local/bin/agentdeck-push-relay
if [ -f "$release_dir/server/agentdeck-ai" ]; then
  ln -sfn "$CURRENT_LINK/server/agentdeck-ai" /usr/local/bin/agentdeck-ai
fi
if [ -f "$release_dir/server/agentdeck-panel" ]; then
  ln -sfn "$CURRENT_LINK/server/agentdeck-panel" "$PANEL_CLI"
fi
switch_current "$release_dir"
log "current -> $(basename "$release_dir")"

# 3. Restart and verify, or roll back ----------------------------------------------
# Both steps are checked explicitly: under `set -e` an unchecked failing
# `systemctl restart` would exit here with `current` already switched.
if restart_services && "$HERE/healthcheck.sh" --wait 30; then
  [ -n "$prev" ] && [ "$prev" != "$release_dir" ] && ln -sfn "$prev" "$PREVIOUS_LINK"
  # Keep the newest releases plus whatever current/previous point to.
  keep_prev=$(previous_release)
  ls -1dt "$RELEASES_DIR"/*/ 2>/dev/null | sed 's:/$::' | tail -n +"$((KEEP_RELEASES + 1))" |
    while read -r old; do
      [ "$old" = "$release_dir" ] || [ "$old" = "$keep_prev" ] || rm -rf "$old"
    done
  log "release $version installed and healthy"
  exit 0
fi

warn "release $version failed to restart or is unhealthy; rolling back"
if [ -z "$prev" ] || [ ! -d "$prev" ]; then
  mv "$release_dir" "$release_dir.failed"
  warn "no previous release to roll back to; services left stopped"
  mapfile -t units < <(service_units)
  systemctl stop "${units[@]}" || true
  rm -f "$CURRENT_LINK"
  exit 3
fi
switch_current "$prev"
mv "$release_dir" "$release_dir.failed"

# Verify the restored release before trusting it.
restored_dir=$(current_release)
restored_version=$(head -n1 "$CURRENT_LINK/VERSION" 2>/dev/null || true)
if [ "$restored_dir" != "$prev" ] || [ "$restored_version" != "$prev_version" ]; then
  warn "rollback verification failed: current=$restored_dir version=$restored_version, expected $prev ($prev_version)"
  exit 3
fi
if ! restart_services; then
  warn "restart failed after rolling back to $restored_version; inspect: journalctl -u $COMPANION_UNIT -u $RELAY_UNIT -u $PANEL_UNIT"
  exit 3
fi
if "$HERE/healthcheck.sh" --wait 30; then
  warn "rolled back to version $restored_version ($(basename "$prev")), verified healthy; failed release kept at $release_dir.failed"
  exit 2
fi
warn "rollback to $restored_version is also unhealthy; inspect: journalctl -u $COMPANION_UNIT -u $RELAY_UNIT -u $PANEL_UNIT"
exit 3
