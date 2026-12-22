# Shared helpers for the AgentDeck VPS tooling. Sourced, never executed directly.
# shellcheck shell=bash
# Variables below are consumed by the scripts that source this file.
# shellcheck disable=SC2034

AGENTDECK_ROOT=/opt/agentdeck
RELEASES_DIR=$AGENTDECK_ROOT/releases
CURRENT_LINK=$AGENTDECK_ROOT/current
PREVIOUS_LINK=$AGENTDECK_ROOT/previous
TOOLING_DIR=$AGENTDECK_ROOT/tooling
CONFIG_DIR=/etc/agentdeck
DEPLOY_ENV=$CONFIG_DIR/deploy.env
COMPANION_CONFIG=$CONFIG_DIR/agentdeck-companion.json
RELAY_CONFIG=$CONFIG_DIR/push-relay.json
RELAY_USER=agentdeck-relay
RELAY_UNIT=agentdeck-push-relay.service
RELAY_PORT=8443
CADDY_LOCAL_CA=/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt
# Optional web panel (stage H4): enabled when deploy.env has a PANEL_DOMAIN.
PANEL_USER=agentdeck-panel
PANEL_UNIT=agentdeck-panel.service
PANEL_BACKUP_UNIT=agentdeck-panel-backup.service
PANEL_BACKUP_TIMER=agentdeck-panel-backup.timer
PANEL_PORT=8790
PANEL_STATE_DIR=/var/lib/agentdeck/panel
PANEL_DB=$PANEL_STATE_DIR/panel.db
PANEL_BACKUP_DIR=/var/backups/agentdeck/panel
PANEL_CLI=/usr/local/bin/agentdeck-panel
TAILSCALE_RANGES="100.64.0.0/10 fd7a:115c:a1e0::/48"

log() { printf '[agentdeck] %s\n' "$*"; }
warn() { printf '[agentdeck] WARNING: %s\n' "$*" >&2; }
die() { printf '[agentdeck] ERROR: %s\n' "$*" >&2; exit 1; }

require_root() {
  [ "$(id -u)" -eq 0 ] || die "must run as root (use sudo)"
}

valid_username() { [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }
valid_domain() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]]; }
valid_version() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]]; }

# Loads the non-secret deployment settings written by provision.sh.
load_deploy_env() {
  [ -r "$DEPLOY_ENV" ] || die "$DEPLOY_ENV not found; run provision.sh first"
  # shellcheck disable=SC1090
  . "$DEPLOY_ENV"
  valid_username "${DEV_USER:-}" || die "invalid DEV_USER in $DEPLOY_ENV"
  COMPANION_UNIT="agentdeck-companion@${DEV_USER}.service"
  # Hosts provisioned before the panel existed have no PANEL_* lines.
  PANEL_DOMAIN=${PANEL_DOMAIN:-}
  PANEL_ALLOW=${PANEL_ALLOW:-}
  if [ -n "$PANEL_DOMAIN" ]; then valid_domain "$PANEL_DOMAIN" || die "invalid PANEL_DOMAIN in $DEPLOY_ENV"; fi
}

panel_enabled() { [ -n "${PANEL_DOMAIN:-}" ]; }

# Units that install/rollback restart and the health check requires.
service_units() {
  printf '%s\n' "$RELAY_UNIT" "$COMPANION_UNIT"
  if panel_enabled; then printf '%s\n' "$PANEL_UNIT"; fi
}

# Makes the panel database private to the panel user (after root wrote it).
fix_panel_db_permissions() {
  local f
  for f in "$PANEL_DB" "$PANEL_DB-journal"; do
    if [ -e "$f" ]; then chown "$PANEL_USER:$PANEL_USER" "$f"; chmod 0600 "$f"; fi
  done
}

# Atomically points $CURRENT_LINK at a release directory.
switch_current() {
  ln -sfn "$1" "$CURRENT_LINK.new"
  mv -Tf "$CURRENT_LINK.new" "$CURRENT_LINK"
}

# Restarts every service unit (relay, companion and, when enabled, the panel),
# always attempting each one, and returns non-zero if any restart failed (each
# failure is reported by unit name). Callers must check the result explicitly:
# it is often called inside `if`, where `set -e` is off.
restart_services() {
  local unit rc=0 units=()
  mapfile -t units < <(service_units)
  for unit in "${units[@]}"; do
    # A unit that failed repeatedly may sit in start-limit-hit; clear it so a
    # rollback restart is not refused for that reason.
    systemctl reset-failed "$unit" >/dev/null 2>&1 || true
    if ! systemctl restart "$unit"; then
      warn "systemctl restart $unit failed"
      rc=1
    fi
  done
  return "$rc"
}

current_release() { readlink -f "$CURRENT_LINK" 2>/dev/null || true; }
previous_release() { readlink -f "$PREVIOUS_LINK" 2>/dev/null || true; }
