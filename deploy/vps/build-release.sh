#!/usr/bin/env bash
# Builds a self-contained server release tarball (Companion + Push Relay + panel + VPS tooling).
#
#   deploy/vps/build-release.sh [--out DIR]                 # from git HEAD (default)
#   deploy/vps/build-release.sh --from-worktree --version V # uncommitted tree (labs)
#
# Default mode uses `git archive HEAD`, so the release is exactly a commit and its
# line endings follow .gitattributes (LF), even when built on Windows.
set -euo pipefail

usage() { echo "usage: $0 [--from-worktree] [--version V] [--out DIR]" >&2; exit 2; }

from_worktree=0
version=""
out_dir="build/releases"
while [ $# -gt 0 ]; do
  case "$1" in
    --from-worktree) from_worktree=1 ;;
    --version) version=${2:-}; shift ;;
    --out) out_dir=${2:-}; shift ;;
    *) usage ;;
  esac
  shift
done

repo_root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo_root"

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT

if [ "$from_worktree" -eq 1 ]; then
  [ -n "$version" ] || version="worktree-$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$staging/deploy"
  cp -R server "$staging/server"
  cp -R deploy/vps "$staging/deploy/vps"
  # A Windows checkout may hold CRLF; scripts and Python must be LF on Linux.
  find "$staging" -type f ! -name '*.png' -print0 |
    while IFS= read -r -d '' f; do
      if grep -Iq . "$f" 2>/dev/null; then sed -i 's/\r$//' "$f"; fi
    done
else
  command -v git >/dev/null || { echo "git is required (or use --from-worktree)" >&2; exit 1; }
  if [ -n "$(git status --porcelain -- server deploy)" ]; then
    echo "WARNING: uncommitted changes in server/ or deploy/ are NOT included (release = HEAD)" >&2
  fi
  [ -n "$version" ] || version=$(git rev-parse --short=12 HEAD)
  git archive --format=tar HEAD server deploy/vps | tar -x -C "$staging"
fi

[[ "$version" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "invalid version: $version" >&2; exit 1; }

# Tests, caches and local data never ship.
rm -rf "$staging/server/tests"
find "$staging" \( -name '__pycache__' -o -name '*.pyc' -o -name '*.db' -o -name 'push-relay.json' -o -name 'companion.json' \) -prune -exec rm -rf {} +
printf '%s\n' "$version" > "$staging/VERSION"
# git stores these as 100644; the release must be runnable as extracted.
chmod 0755 "$staging"/deploy/vps/*.sh "$staging/server/agentdeck-companion" \
  "$staging/server/agentdeck-push-relay" "$staging/server/agentdeck-ai" "$staging/server/agentdeck-panel"

mkdir -p "$out_dir"
tarball="$out_dir/agentdeck-server-$version.tar.gz"
tar -czf "$tarball" -C "$staging" --owner=0 --group=0 .
echo "$tarball"
