#!/usr/bin/env bash
# Manual rollback: switch to the previous release, restart, health-check.
# The release being left becomes "previous", so running it again rolls forward.
#   sudo /opt/agentdeck/tooling/rollback.sh
# Exit codes: 0 rolled back and healthy; 2 target unusable, original restored;
#             3 original could not be restored either.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"

require_root
load_deploy_env
prev=$(previous_release)
cur=$(current_release)
[ -n "$prev" ] && [ -d "$prev" ] || die "no previous release recorded at $PREVIOUS_LINK"
[ "$prev" != "$cur" ] || die "previous and current are the same release"

switch_current "$prev"
ln -sfn "$cur" "$PREVIOUS_LINK"
log "current -> $(basename "$prev") (previous -> $(basename "$cur"))"
if restart_services && "$HERE/healthcheck.sh" --wait 30; then
  log "rolled back to version $(head -n1 "$CURRENT_LINK/VERSION")"
  exit 0
fi
# The target release cannot run: go back to the release we were on.
warn "rollback target failed to restart or is unhealthy; restoring $(basename "$cur")"
switch_current "$cur"
ln -sfn "$prev" "$PREVIOUS_LINK"
if restart_services && "$HERE/healthcheck.sh" --wait 30; then
  warn "restored $(basename "$cur"); rollback not performed"
  exit 2
fi
warn "could not restore $(basename "$cur"); inspect: journalctl -u $COMPANION_UNIT -u $RELAY_UNIT -u $PANEL_UNIT"
exit 3
