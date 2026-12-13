#!/usr/bin/env bash
# Fixed entry point for the deployment SSH key. Install outside the checkout.
set -euo pipefail
umask 077
[ "$(id -u)" -eq 0 ] || exit 1
public_key=/etc/agentdeck/release-signing.pub
[ -f "$public_key" ] || exit 1
exec 9>/run/lock/agentdeck-release.lock
flock -n 9 || { echo 'A deployment is already running' >&2; exit 1; }

staging=$(mktemp -d)
trap 'rm -rf -- "$staging"' EXIT
# Fixed 256-byte signature for the documented RSA-2048 release key, then the archive.
dd iflag=fullblock bs=256 count=1 of="$staging/signature" status=none
[ "$(stat -c %s "$staging/signature")" -eq 256 ] || exit 1
head -c 1048577 > "$staging/release.tar.gz"
[ "$(stat -c %s "$staging/release.tar.gz")" -le 1048576 ] || exit 1
openssl dgst -sha256 -verify "$public_key" -signature "$staging/signature" "$staging/release.tar.gz"
/opt/agentdeck/tooling/install-release.sh "$staging/release.tar.gz"
