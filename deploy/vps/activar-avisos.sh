#!/usr/bin/env bash
# One step to make real alerts reach the iPhone, on a host that already runs the
# relay (provision.sh). Run as root from a checkout of the wanted version:
#
#   sudo bash deploy/vps/activar-avisos.sh [--key-file AuthKey_XXXXXXXXXX.p8]
#
# It installs this version of the server, hands Apple's push key to
# configure-apns.sh and prints a code to pair the phone. Running it again is
# safe: what is already done is skipped, and there is always a new code.
# Everything it asks is asked before anything changes. The key is never printed
# and only its installed copy (relay-only) remains.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
# shellcheck source=deploy/vps/lib.sh
. "$HERE/lib.sh"
BUNDLE_ID=com.forjaloop.agentdeck

key_file=""
while [ $# -gt 0 ]; do
  case "$1" in
    --key-file) key_file=${2:-}; shift ;;
    *) die "opción desconocida: $1" ;;
  esac
  shift
done

require_root
load_deploy_env
umask 077
work=$(mktemp -d)
cleanup() {
  stty echo 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

apns_live() {
  curl -fsS --max-time 5 "http://127.0.0.1:$RELAY_PORT/v1/health" 2>/dev/null |
    python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("apnsConfigured") is True else 1)' 2>/dev/null
}

# 1. Questions ----------------------------------------------------------------
need_key=1
if apns_live && [ -z "$key_file" ]; then need_key=0; fi
if [ "$need_key" -eq 1 ]; then
  if [ -z "$key_file" ]; then
    echo "Pegá el contenido completo del archivo .p8 de Apple (no se ve al pegarlo) y tocá Enter:"
    key_file=$work/pasted.p8
    stty -echo 2>/dev/null || true
    while IFS= read -r line; do
      line=${line%$'\r'}
      printf '%s\n' "$line"
      case "$line" in *"END PRIVATE KEY"*) break ;; esac
    done > "$key_file"
    stty echo 2>/dev/null || true
  fi
  openssl pkey -in "$key_file" -noout 2>/dev/null ||
    die "eso no es una clave .p8 completa; no se cambió nada"
  read -rp "Key ID (10 caracteres): " key_id
  read -rp "Team ID (10 caracteres): " team_id
  [[ "$key_id" =~ ^[A-Z0-9]{10}$ ]] || die "el Key ID son 10 letras mayúsculas o números; no se cambió nada"
  [[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] || die "el Team ID son 10 letras mayúsculas o números; no se cambió nada"
fi

# 2. This version of the server -------------------------------------------------
# Git refuses a repository of another user, so it runs as its owner.
owner=$(stat -c %U "$REPO")
version=$(runuser -u "$owner" -- git -C "$REPO" rev-parse --short=12 HEAD)
installed=$(head -n1 "$CURRENT_LINK/VERSION" 2>/dev/null || true)
if [ "$installed" != "$version" ]; then
  log "instalando la versión $version (ahora: ${installed:-ninguna})"
  out=$(runuser -u "$owner" -- mktemp -d)
  runuser -u "$owner" -- bash "$REPO/deploy/vps/build-release.sh" --out "$out" >/dev/null
  cp "$out/agentdeck-server-$version.tar.gz" "$work/release.tar.gz"
  rm -rf "$out"
  mkdir "$work/release"
  tar -xzf "$work/release.tar.gz" -C "$work/release" --no-same-owner
  options=(--dev-user "$DEV_USER" --server-id "$SERVER_ID")
  if [ -n "${RELAY_DOMAIN:-}" ]; then
    options+=(--relay-domain "$RELAY_DOMAIN" --tls "${TLS_MODE:-acme}")
  else
    options+=(--no-caddy)
  fi
  # The umask of this script would leave the installed files unreadable.
  (umask 022
   bash "$work/release/deploy/vps/provision.sh" "${options[@]}"
   "$TOOLING_DIR/install-release.sh" "$work/release.tar.gz")
fi

# 3. Apple's key ------------------------------------------------------------------
if [ "$need_key" -eq 1 ]; then
  (umask 022
   "$TOOLING_DIR/configure-apns.sh" --key-file "$key_file" --key-id "$key_id" --team-id "$team_id" \
     --bundle-id "$BUNDLE_ID" --environments production)
fi

# 4. The phone ----------------------------------------------------------------------
code=$(runuser -u "$RELAY_USER" -- /usr/local/bin/agentdeck-push-relay pairing create -c "$RELAY_CONFIG" |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["pairingCode"])')
cat <<TEXT

Listo. En el iPhone, en AgentDeck:
  1. Settings › Push Notifications
  2. Relay Endpoint: https://${RELAY_DOMAIN:-(tu dominio)}
  3. Pair with code, con este código, que sirve una sola vez y vence en minutos: $code
  4. Enable Notifications
  5. Settings › Forja › Probar un aviso
TEXT
