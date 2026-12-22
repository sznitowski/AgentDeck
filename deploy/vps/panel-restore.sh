#!/usr/bin/env bash
# Restores the panel database from a backup written by panel-backup.sh.
#   sudo /opt/agentdeck/tooling/panel-restore.sh /var/backups/agentdeck/panel/panel-<UTC>.db
# The backup is verified before anything changes. Then the panel is stopped, the
# current database is moved to /var/backups/agentdeck/panel/pre-restore-<UTC>.db,
# the backup takes its place and the panel is started and health-checked.
# Devices revoked in the current database stay revoked, every owner session is
# closed and unused pairing codes are dropped.
# Exit codes: 0 restored and healthy; 1 rejected or failed before the swap (the
#             current database is kept); 2 unhealthy with the backup, previous
#             database put back and healthy; 3 could not get back to healthy.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"

require_root
load_deploy_env
backup=${1:-}
[ -n "$backup" ] && [ -f "$backup" ] || die "usage: $0 <backup.db>"
panel_enabled || die "the panel is not enabled on this host (provision.sh --panel-domain)"
[ -x "$PANEL_CLI" ] || die "$PANEL_CLI not found; install a release that includes the panel"
[ "$(readlink -f "$backup")" != "$(readlink -f "$PANEL_DB")" ] || die "that is the live database"

umask 077
log "checking $backup"
"$PANEL_CLI" status --db "$backup" >/dev/null || die "the backup is not usable; nothing was changed"
mkdir -p "$PANEL_BACKUP_DIR"
chmod 0700 "$PANEL_BACKUP_DIR"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
previous="$PANEL_BACKUP_DIR/pre-restore-$stamp.db"
[ ! -e "$previous" ] || die "$previous already exists; try again in a second"

start_panel() {
  systemctl reset-failed "$PANEL_UNIT" >/dev/null 2>&1 || true
  systemctl start "$PANEL_UNIT" && "$HERE/healthcheck.sh" --wait 30 >/dev/null
}

# A rollback journal must always stay with the database it was written for.
move_db() {
  mv -- "$1" "$2"
  if [ -e "$1-journal" ]; then mv -- "$1-journal" "$2-journal"; fi
}

systemctl stop "$PANEL_UNIT"
if ! summary=$("$PANEL_CLI" restore --db "$PANEL_DB" --from "$backup" --keep-previous "$previous"); then
  # The swap is the last step; if the old database was already moved away, bring it back.
  if [ ! -e "$PANEL_DB" ] && [ -e "$previous" ]; then move_db "$previous" "$PANEL_DB"; fi
  fix_panel_db_permissions
  start_panel || warn "the panel did not come back healthy; inspect: journalctl -u $PANEL_UNIT"
  die "restore failed; the current database was kept"
fi
printf '%s\n' "$summary"
if grep -q '"currentDatabaseReadable": false' <<<"$summary"; then
  warn "the replaced database could not be read: revocations made after this backup were NOT carried over; revoke those devices again in Dispositivos"
fi
fix_panel_db_permissions
# The replaced database now lives with the backups: root-only like them.
for f in "$previous" "$previous-journal"; do
  if [ -e "$f" ]; then chown root:root "$f"; chmod 0600 "$f"; fi
done

if start_panel; then
  log "restored $backup; the replaced database is kept at $previous"
  log "owner sessions were closed: log in again and review Dispositivos"
  exit 0
fi

warn "the panel is unhealthy with the restored database; putting the previous one back"
if [ ! -e "$previous" ]; then
  warn "there was no previous database to put back; inspect: journalctl -u $PANEL_UNIT"
  exit 3
fi
systemctl stop "$PANEL_UNIT" || true
move_db "$PANEL_DB" "$PANEL_BACKUP_DIR/failed-restore-$stamp.db"
move_db "$previous" "$PANEL_DB"
fix_panel_db_permissions
if start_panel; then
  warn "previous database restored and healthy; the rejected copy is kept at $PANEL_BACKUP_DIR/failed-restore-$stamp.db"
  exit 2
fi
warn "the panel is still unhealthy; inspect: journalctl -u $PANEL_UNIT"
exit 3
