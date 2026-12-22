#!/usr/bin/env bash
# Sets or changes the panel owner's password with a hidden prompt
# (--password-stdin for automation). Every open owner session is closed.
# The password is never printed, logged or passed as an argument.
#   sudo /opt/agentdeck/tooling/panel-set-password.sh [--password-stdin]
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"

from_stdin=0
case "${1:-}" in
  "") ;;
  --password-stdin) from_stdin=1 ;;
  *) die "usage: $0 [--password-stdin]" ;;
esac

require_root
load_deploy_env
[ -x "$PANEL_CLI" ] || die "$PANEL_CLI not found; install a release that includes the panel"
id -u "$PANEL_USER" >/dev/null 2>&1 || die "user $PANEL_USER does not exist; run provision.sh --panel-domain first"
install -d -m 0700 -o "$PANEL_USER" -g "$PANEL_USER" "$PANEL_STATE_DIR"

umask 077
args=(set-password --db "$PANEL_DB")
[ "$from_stdin" -eq 0 ] || args+=(--password-stdin)
"$PANEL_CLI" "${args[@]}"
fix_panel_db_permissions

if panel_enabled && ! systemctl is-active --quiet "$PANEL_UNIT"; then
  systemctl reset-failed "$PANEL_UNIT" >/dev/null 2>&1 || true
  systemctl start "$PANEL_UNIT"
  log "panel started"
fi
