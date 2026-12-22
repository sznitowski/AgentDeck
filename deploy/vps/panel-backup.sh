#!/usr/bin/env bash
# Consistent online backup of the panel database (the panel keeps serving).
#   sudo /opt/agentdeck/tooling/panel-backup.sh [--label daily] [--dir DIR] [--keep N] [--cli PATH]
# Files are root-only (0600 in a 0700 directory), named panel-<UTC>[-label].db;
# the newest N (default 30) are kept. The copy is verified (integrity check,
# schema) before it counts. Prints its path and counts; never secrets.
# A backup holds the owner password hash and token hashes, no SSH credentials.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"

label="" dir=$PANEL_BACKUP_DIR keep=30 cli=$PANEL_CLI
while [ $# -gt 0 ]; do
  case "$1" in
    --label) label=${2:-}; shift ;;
    --dir) dir=${2:-}; shift ;;
    --keep) keep=${2:-}; shift ;;
    --cli) cli=${2:-}; shift ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

require_root
[ -z "$label" ] || [[ "$label" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || die "invalid --label"
[[ "$keep" =~ ^[1-9][0-9]{0,3}$ ]] || die "--keep must be a positive number"
[[ "$dir" == /* ]] || die "--dir must be an absolute path"
[ -x "$cli" ] || die "$cli not found; install a release that includes the panel"
[ -f "$PANEL_DB" ] || die "$PANEL_DB does not exist"

umask 077
mkdir -p "$dir"
chmod 0700 "$dir"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out="$dir/panel-$stamp${label:+-$label}.db"
n=1
while [ -e "$out" ]; do out="$dir/panel-$stamp${label:+-$label}-$n.db"; n=$((n + 1)); done

summary=$("$cli" backup --db "$PANEL_DB" --out "$out") || die "backup failed; see the message above"
log "backup $out"
printf '%s\n' "$summary"

# Retention: only files written by this script (pre-restore copies are kept).
mapfile -t old < <(find "$dir" -maxdepth 1 -type f -name 'panel-*.db' -printf '%T@ %p\n' |
  sort -rn | tail -n +"$((keep + 1))" | cut -d' ' -f2-)
for f in "${old[@]}"; do rm -f -- "$f"; done
