#!/usr/bin/env bash
# Idempotent host provisioning for AgentDeck Companion + Push Relay + Caddy,
# and optionally the private web panel. Run as root from an extracted release
# (or a checkout):
#
#   sudo deploy/vps/provision.sh --dev-user alice --relay-domain relay.example.com
#   sudo deploy/vps/provision.sh --dev-user alice --relay-domain relay.example.com \
#        --panel-domain vps.tailnet-name.ts.net          # adds the panel
#
# Options:
#   --dev-user NAME       existing Linux user that runs tmux/agents (required)
#   --relay-domain FQDN   public name served by Caddy (required unless --no-caddy)
#   --tls acme|internal   acme = public certificates (default); internal = Caddy local CA (labs)
#   --server-id ID        companion serverId (default: srv_<short hostname>)
#   --no-caddy            do not touch Caddy
#   --replace-caddyfile   replace an existing /etc/caddy/Caddyfile not written by this
#                         script (it is backed up). Without it such a file is refused.
#   --firewall            configure ufw: deny incoming except 22, 80, 443 (opt-in)
#   --skip-packages       do not run apt-get (all tools must already be installed)
#   --panel-domain FQDN   enable the web panel on its own HTTPS name (must differ
#                         from the relay's). Kept on later runs unless --no-panel.
#   --panel-allow NETS    who reaches the panel besides loopback: "tailscale"
#                         (default: 100.64.0.0/10, fd7a:115c:a1e0::/48) or a
#                         comma-separated CIDR list. Everyone else gets 404.
#   --panel-password-stdin  read the first owner password from stdin (labs and
#                         automation); otherwise it is asked with a hidden prompt.
#                         Only needed while the panel has no owner password.
#   --no-panel            disable the panel (units stopped; data and backups kept)
#
# Re-running is safe: existing configs and secrets are kept, permissions are
# re-applied, units/tooling/Caddyfile are refreshed. No secret is ever printed.
set -euo pipefail
SRC_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$SRC_ROOT/deploy/vps/lib.sh"

dev_user="" relay_domain="" tls_mode="acme" server_id="" use_caddy=1 firewall=0 skip_packages=0 replace_caddyfile=0
panel_domain_arg="" panel_allow_arg="" panel_password_stdin=0 no_panel=0
CADDYFILE=/etc/caddy/Caddyfile
CADDY_MARKER="# Managed by AgentDeck deploy/vps/provision.sh; manual edits are overwritten."
while [ $# -gt 0 ]; do
  case "$1" in
    --dev-user) dev_user=${2:-}; shift ;;
    --relay-domain) relay_domain=${2:-}; shift ;;
    --tls) tls_mode=${2:-}; shift ;;
    --server-id) server_id=${2:-}; shift ;;
    --no-caddy) use_caddy=0 ;;
    --replace-caddyfile) replace_caddyfile=1 ;;
    --firewall) firewall=1 ;;
    --skip-packages) skip_packages=1 ;;
    --panel-domain) panel_domain_arg=${2:-}; shift ;;
    --panel-allow) panel_allow_arg=${2:-}; shift ;;
    --panel-password-stdin) panel_password_stdin=1 ;;
    --no-panel) no_panel=1 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

require_root
valid_username "$dev_user" || die "--dev-user is required and must be a valid username"
id -u "$dev_user" >/dev/null 2>&1 || die "user '$dev_user' does not exist (create it first; it is the SSH/tmux user)"
[ "$(id -u "$dev_user")" -ne 0 ] || die "--dev-user must not be root"
[ -n "$server_id" ] || server_id="srv_$(hostname -s | tr -c 'A-Za-z0-9_\n' '_')"
[[ "$server_id" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || die "invalid --server-id"
case "$tls_mode" in acme|internal) ;; *) die "--tls must be acme or internal" ;; esac
if [ "$use_caddy" -eq 1 ]; then
  valid_domain "$relay_domain" || die "--relay-domain is required with Caddy"
fi
dev_group=$(id -gn "$dev_user")

# Panel networks for the Caddy matcher: "tailscale" or a comma-separated CIDR list.
panel_ranges_for() {
  local spec=$1 item items=() out=()
  if [ "$spec" = tailscale ]; then echo "$TAILSCALE_RANGES"; return 0; fi
  IFS=',' read -r -a items <<< "$spec"
  [ "${#items[@]}" -gt 0 ] || return 1
  for item in "${items[@]}"; do
    [[ "$item" =~ ^[0-9A-Fa-f:.]+/[0-9]{1,3}$ ]] || return 1
    out+=("$item")
  done
  echo "${out[*]}"
}

# The panel setting is kept between runs unless --panel-domain or --no-panel changes it.
existing_panel_domain="" existing_panel_allow=""
if [ -r "$DEPLOY_ENV" ]; then
  existing_panel_domain=$(sed -n 's/^PANEL_DOMAIN=//p' "$DEPLOY_ENV" | tail -n1)
  existing_panel_allow=$(sed -n 's/^PANEL_ALLOW=//p' "$DEPLOY_ENV" | tail -n1)
fi
[ "$no_panel" -eq 0 ] || [ -z "$panel_domain_arg" ] || die "--panel-domain and --no-panel exclude each other"
panel_domain=$panel_domain_arg
if [ -z "$panel_domain" ] && [ "$no_panel" -eq 0 ]; then panel_domain=$existing_panel_domain; fi
panel_allow=${panel_allow_arg:-${existing_panel_allow:-tailscale}}
panel_ranges=""
panel_password=""
if [ -n "$panel_domain" ]; then
  valid_domain "$panel_domain" || die "invalid --panel-domain"
  [ "$use_caddy" -eq 1 ] || die "the panel needs the Caddy site managed by this script (drop --no-caddy)"
  [ "$panel_domain" != "$relay_domain" ] || die "--panel-domain must differ from --relay-domain (separate origins)"
  panel_ranges=$(panel_ranges_for "$panel_allow") || die "invalid --panel-allow: use tailscale or a comma-separated CIDR list"
  for f in server/agentdeck-panel server/agentdeck-panel.service server/agentdeck-panel-backup.service \
           server/agentdeck-panel-backup.timer server/caddy/panel.Caddyfile.example; do
    [ -f "$SRC_ROOT/$f" ] || die "missing $f in $SRC_ROOT"
  done
  # The first owner password is collected before anything changes.
  owner_configured=0
  if [ -f "$PANEL_DB" ] && python3 -B "$SRC_ROOT/server/agentdeck-panel" status --db "$PANEL_DB" 2>/dev/null |
       python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("ownerConfigured") else 1)'; then
    owner_configured=1
  fi
  if [ "$owner_configured" -eq 0 ]; then
    if [ "$panel_password_stdin" -eq 1 ]; then
      IFS= read -r panel_password || true
    elif [ -t 0 ]; then
      read -rsp "Panel owner password (at least 12 characters): " panel_password; echo
      read -rsp "Repeat it: " panel_password_again; echo
      [ "$panel_password" = "$panel_password_again" ] || die "the passwords do not match; nothing was changed"
      unset panel_password_again
    else
      die "the panel has no owner password yet: run provision.sh in a terminal or pass --panel-password-stdin"
    fi
    [ "${#panel_password}" -ge 12 ] || die "the panel password needs at least 12 characters; nothing was changed"
  fi
fi

# Never overwrite a Caddyfile this script did not write (it may serve other sites).
# Checked before any change is made to the host. The Ubuntu/Debian package's
# default Caddyfile counts as foreign: pass --replace-caddyfile on a fresh host.
if [ "$use_caddy" -eq 1 ] && [ -f "$CADDYFILE" ] && [ "$replace_caddyfile" -eq 0 ] &&
   [ "$(head -n1 "$CADDYFILE")" != "$CADDY_MARKER" ]; then
  die "$CADDYFILE exists and is not managed by AgentDeck; it was left untouched. Re-run with --replace-caddyfile to back it up and replace it, or use --no-caddy and add the site from server/caddy/Caddyfile.example yourself."
fi

for f in server/agentdeck-companion@.service server/agentdeck-push-relay.service \
         server/caddy/Caddyfile.example deploy/vps/install-release.sh \
         deploy/vps/rollback.sh deploy/vps/healthcheck.sh; do
  [ -f "$SRC_ROOT/$f" ] || die "missing $f in $SRC_ROOT"
done

# 1. Packages ---------------------------------------------------------------
need=()
for pair in python3:python3 tmux:tmux git:git curl:curl openssl:openssl ss:iproute2 runuser:util-linux; do
  command -v "${pair%%:*}" >/dev/null 2>&1 || need+=("${pair#*:}")
done
if [ "$use_caddy" -eq 1 ]; then command -v caddy >/dev/null 2>&1 || need+=(caddy); fi
if [ "$firewall" -eq 1 ]; then command -v ufw >/dev/null 2>&1 || need+=(ufw); fi
if [ ${#need[@]} -gt 0 ]; then
  [ "$skip_packages" -eq 0 ] || die "missing tools with --skip-packages: ${need[*]}"
  log "installing packages: ${need[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get update -q
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${need[@]}" ca-certificates
fi
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' || die "python3 >= 3.9 required"

# 2. Users -------------------------------------------------------------------
if ! id -u "$RELAY_USER" >/dev/null 2>&1; then
  log "creating system user $RELAY_USER"
  useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$RELAY_USER"
fi

# 3. Directories and tooling ----------------------------------------------------
install -d -m 0755 -o root -g root "$CONFIG_DIR" "$AGENTDECK_ROOT" "$RELEASES_DIR" "$TOOLING_DIR"
for f in lib.sh install-release.sh rollback.sh healthcheck.sh build-release.sh configure-apns.sh receive-signed-release.sh \
         panel-backup.sh panel-restore.sh panel-set-password.sh; do
  install -m 0755 -o root -g root "$SRC_ROOT/deploy/vps/$f" "$TOOLING_DIR/$f"
done
install -m 0644 -o root -g root "$SRC_ROOT/deploy/vps/README.md" "$TOOLING_DIR/README.md" 2>/dev/null || true

# 4. systemd units --------------------------------------------------------------
if [ -f /etc/systemd/system/agentdeck-companion.service ]; then
  log "removing legacy agentdeck-companion.service (ran as another user with PrivateTmp)"
  systemctl disable --now agentdeck-companion.service 2>/dev/null || true
  rm -f /etc/systemd/system/agentdeck-companion.service
fi
install -m 0644 -o root -g root "$SRC_ROOT/server/agentdeck-companion@.service" /etc/systemd/system/
install -m 0644 -o root -g root "$SRC_ROOT/server/agentdeck-push-relay.service" /etc/systemd/system/
if [ -n "$panel_domain" ]; then
  for f in agentdeck-panel.service agentdeck-panel-backup.service agentdeck-panel-backup.timer; do
    install -m 0644 -o root -g root "$SRC_ROOT/server/$f" /etc/systemd/system/
  done
fi
systemctl daemon-reload
if [ -z "$panel_domain" ] && systemctl is-enabled --quiet "$PANEL_UNIT" 2>/dev/null; then
  log "disabling the panel (its database and backups are kept)"
  systemctl disable --now "$PANEL_UNIT" "$PANEL_BACKUP_TIMER" >/dev/null 2>&1 || true
fi

# 4b. Panel user, database and backups ---------------------------------------------
if [ -n "$panel_domain" ]; then
  if ! id -u "$PANEL_USER" >/dev/null 2>&1; then
    log "creating system user $PANEL_USER"
    useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$PANEL_USER"
  fi
  install -d -m 0755 -o root -g root /var/lib/agentdeck
  install -d -m 0700 -o "$PANEL_USER" -g "$PANEL_USER" "$PANEL_STATE_DIR"
  install -d -m 0700 -o root -g root /var/backups/agentdeck "$PANEL_BACKUP_DIR"
  if [ -n "$panel_password" ]; then
    log "setting the panel owner password"
    (umask 077; printf '%s\n' "$panel_password" |
      python3 -B "$SRC_ROOT/server/agentdeck-panel" set-password --db "$PANEL_DB" --password-stdin >/dev/null)
  fi
  unset panel_password
  fix_panel_db_permissions
fi

# 5. Configs (created once; secrets generated on this host, never printed) ------
have_c=0 have_r=0
[ -f "$COMPANION_CONFIG" ] && have_c=1
[ -f "$RELAY_CONFIG" ] && have_r=1
if [ "$have_c" -ne "$have_r" ]; then
  die "only one of $COMPANION_CONFIG / $RELAY_CONFIG exists; restore both or remove both (their companion secret must match)"
fi
if [ "$have_c" -eq 0 ]; then
  log "generating companion and relay configs"
  umask 077
  python3 - "$COMPANION_CONFIG" "$RELAY_CONFIG" "$server_id" "$RELAY_PORT" <<'PY'
import json, secrets, sys
companion_path, relay_path, server_id, port = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
companion_id = "cmp_" + server_id
secret = secrets.token_urlsafe(32)
companion = {
    "schemaVersion": 1,
    "serverId": server_id,
    "isProduction": False,
    "journalPath": "/var/lib/agentdeck/companion/events.jsonl",
    "lockPath": "/run/agentdeck/companion/companion.pid",
    "pollIntervals": {"agentsSec": 3, "gitSec": 15, "serverSec": 15, "filesSec": 30},
    "retention": {"maxEvents": 1000, "maxAgeDays": 7},
    "relay": {
        "enabled": True,
        "url": "http://127.0.0.1:%d/v1/companion-events" % port,
        "companionId": companion_id,
        "companionSecret": secret,
    },
    "projects": [],
}
relay = {
    "schemaVersion": 1,
    "server": {"host": "127.0.0.1", "port": port,
               "databasePath": "/var/lib/agentdeck/relay/push-relay.db"},
    "apns": {"enabled": False},
    "security": {"mode": "production", "companionSecrets": {companion_id: secret}},
}
for path, data in ((companion_path, companion), (relay_path, relay)):
    with open(path, "x", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
PY
  umask 022
fi
# Companion config: read by the service (runs as the dev user) and by the CLI the
# app calls over SSH as that same user. The relay config is relay-only (0600).
chown root:"$dev_group" "$COMPANION_CONFIG"; chmod 0640 "$COMPANION_CONFIG"
chown "$RELAY_USER:$RELAY_USER" "$RELAY_CONFIG"; chmod 0600 "$RELAY_CONFIG"

# 6. Non-secret deployment settings -------------------------------------------
tmp_env=$(mktemp)
{
  echo "# Written by provision.sh. Non-secret."
  echo "DEV_USER=$dev_user"
  echo "SERVER_ID=$server_id"
  echo "RELAY_DOMAIN=$([ "$use_caddy" -eq 1 ] && echo "$relay_domain")"
  echo "TLS_MODE=$tls_mode"
  echo "PANEL_DOMAIN=$panel_domain"
  echo "PANEL_ALLOW=$([ -n "$panel_domain" ] && echo "$panel_allow")"
} > "$tmp_env"
install -m 0644 -o root -g root "$tmp_env" "$DEPLOY_ENV"
rm -f "$tmp_env"

# 7. Caddy (TLS termination) ------------------------------------------------------
if [ "$use_caddy" -eq 1 ]; then
  caddyfile_new=$(mktemp)
  {
    printf '%s\n' "$CADDY_MARKER"
    if [ "$tls_mode" = internal ]; then
      printf '# Lab/internal TLS: certificates from the Caddy local CA (not trusted system-wide).\n{\n\tlocal_certs\n\tskip_install_trust\n}\n\n'
    fi
    sed "s/relay\.example\.com/$relay_domain/g" "$SRC_ROOT/server/caddy/Caddyfile.example"
    if [ -n "$panel_domain" ]; then
      printf '\n'
      sed -e "s/panel\.example\.com/$panel_domain/g" \
          -e "s|::1/128 $TAILSCALE_RANGES\$|::1/128 $panel_ranges|" "$SRC_ROOT/server/caddy/panel.Caddyfile.example"
    fi
  } > "$caddyfile_new"
  if [ -n "$panel_domain" ] && ! grep -qF "remote_ip 127.0.0.1/32 ::1/128 $panel_ranges" "$caddyfile_new"; then
    rm -f "$caddyfile_new"; die "could not render the panel access rule"
  fi
  caddy validate --adapter caddyfile --config "$caddyfile_new" >/dev/null 2>&1 ||
    { caddy validate --adapter caddyfile --config "$caddyfile_new" || true; rm -f "$caddyfile_new"; die "Caddyfile does not validate"; }
  install -d -m 0755 /etc/caddy
  if [ -f "$CADDYFILE" ] && ! cmp -s "$caddyfile_new" "$CADDYFILE"; then
    cp -p "$CADDYFILE" "$CADDYFILE.bak.$(date -u +%Y%m%dT%H%M%SZ)"
  fi
  install -m 0644 -o root -g root "$caddyfile_new" "$CADDYFILE"
  rm -f "$caddyfile_new"
  systemctl enable caddy >/dev/null 2>&1 || true
  systemctl reload-or-restart caddy
fi

# 8. Firewall (opt-in) -------------------------------------------------------------
if [ "$firewall" -eq 1 ]; then
  ufw default deny incoming
  ufw default allow outgoing
  ufw allow 22/tcp
  ufw allow 80/tcp
  ufw allow 443/tcp
  ufw --force enable
fi

# 9. Enable services (they start with the first install-release.sh) --------------
systemctl enable "$RELAY_UNIT" "agentdeck-companion@${dev_user}.service" >/dev/null
if [ -n "$panel_domain" ]; then
  systemctl enable "$PANEL_UNIT" >/dev/null
  systemctl enable --now "$PANEL_BACKUP_TIMER" >/dev/null
fi
if [ -e "$CURRENT_LINK" ]; then
  log "a release is installed; restarting services with refreshed units"
  systemctl restart "$RELAY_UNIT" "agentdeck-companion@${dev_user}.service"
  if [ -n "$panel_domain" ]; then
    if [ -f "$CURRENT_LINK/server/agentdeck-panel" ]; then
      ln -sfn "$CURRENT_LINK/server/agentdeck-panel" "$PANEL_CLI"
      systemctl reset-failed "$PANEL_UNIT" >/dev/null 2>&1 || true
      systemctl restart "$PANEL_UNIT"
    else
      warn "the installed release has no panel; it starts with the next install-release.sh"
    fi
  fi
fi
log "provisioned: dev user=$dev_user, server id=$server_id, caddy=$([ "$use_caddy" -eq 1 ] && echo "$relay_domain ($tls_mode)" || echo off), panel=$([ -n "$panel_domain" ] && echo "$panel_domain (allow: $panel_allow)" || echo off)"
log "next: sudo $TOOLING_DIR/install-release.sh <agentdeck-server-VERSION.tar.gz>"
