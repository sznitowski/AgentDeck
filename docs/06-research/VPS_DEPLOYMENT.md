# VPS deployment procedure (Companion + Push Relay + Caddy, optional panel)

Status: **prepared and validated in a disposable systemd container (H1.2). Not yet executed on a real VPS.** Evidence: `docs/03-stages/H1_2_COMPANION_VPS.md`.

## Topology (personal v1)

One Ubuntu 24.04 (or Debian 12) host with systemd:

```
Internet ──443/80──▶ Caddy (user caddy, TLS, /v1/* only, 64 KB body limit)
                        │ http://127.0.0.1:8443
                        ▼
                     Push Relay (user agentdeck-relay, loopback only, SQLite)
                        ▲ http://127.0.0.1:8443/v1/companion-events (companion secret)
                     Companion (user <dev user>, reads tmux/git, journal)
                        ▲ tmux sockets /tmp/tmux-<uid>
SSH :22 ──▶ <dev user> ── tmux ── agents (Codex, Claude Code, ...)
```

Same host for Companion and relay is acceptable for a first personal version only because they run as different users and the relay port is loopback-only. The APNs key, when added later, belongs to `agentdeck-relay` only.

With the optional private web panel (stage H4, section 8) Caddy also serves a second site, reachable only from the owner's tailnet, that proxies to the panel (user `agentdeck-panel`, `127.0.0.1:8790`, SQLite).

## Prerequisites (manual, once)

1. A VPS with Ubuntu 24.04 / Debian 12 and systemd.
2. A DNS `A`/`AAAA` record for the relay name (e.g. `relay.example.com`) pointing to the VPS (needed for public certificates).
3. The **development user** exists and you can SSH to it with a key (the app connects as this user). On the test VPS it must have **no sudo** and an **exclusive group** (ADR-020):

   ```bash
   sudo useradd --create-home --shell /bin/bash --user-group alice   # primary group "alice", no other groups
   id alice                       # expect: uid=...(alice) gid=...(alice) groups=...(alice)
   getent group alice             # expect no members after the last ":"
   ```

   Do not add it to `sudo`, `adm`, `docker`, `lxd` or `wheel`. Anyone in its group can read the companion secret (`/etc/agentdeck/agentdeck-companion.json` is `root:alice 0640`), which authorizes `POST /v1/companion-events` and `GET /v1/status` on the relay.
4. SSH hardening is **not automated** (to avoid lock-outs): set `PasswordAuthentication no`, `PermitRootLogin no`, `AllowUsers <dev user> <admin user>` in `/etc/ssh/sshd_config.d/`, then test a second session before closing the first.
5. Caddy: `provision.sh` installs Ubuntu's `caddy` package (2.6.2 on 24.04) if Caddy is missing. The official Caddy repository is also fine; install it before provisioning if you prefer a newer version.

## 1. Build a release (your machine)

```bash
bash deploy/vps/build-release.sh          # git archive HEAD -> build/releases/agentdeck-server-<sha>.tar.gz
scp build/releases/agentdeck-server-<sha>.tar.gz admin@vps:/tmp/
```

A release is exactly one commit (uncommitted changes are excluded and reported).

## 2. Provision (VPS, root, idempotent)

```bash
mkdir -p /tmp/ad && tar -xzf /tmp/agentdeck-server-<sha>.tar.gz -C /tmp/ad
sudo /tmp/ad/deploy/vps/provision.sh --dev-user alice --relay-domain relay.example.com --replace-caddyfile
#   optional: --firewall (ufw: deny incoming except 22/80/443)   --server-id srv_myvps
```

`--replace-caddyfile` is needed on a fresh host because the Caddy package ships its own default `/etc/caddy/Caddyfile`; provisioning refuses any Caddyfile it did not write (the file stays byte-identical and nothing else is changed). With the flag the old file is backed up as `/etc/caddy/Caddyfile.bak.<UTC>`. Later runs do not need it. If the host already serves other sites with Caddy, use `--no-caddy` and add the block from `server/caddy/Caddyfile.example` yourself.

It creates `agentdeck-relay`, `/etc/agentdeck`, `/opt/agentdeck/{releases,tooling}`, installs both systemd units, generates the companion secret **on the host** (written to both configs, never printed), renders and validates `/etc/caddy/Caddyfile`, and enables the services. Re-running keeps configs and secrets and re-applies permissions.

Then register your projects in `/etc/agentdeck/agentdeck-companion.json` (`projects` array).

## 3. Install / upgrade (automatic rollback)

```bash
sudo /opt/agentdeck/tooling/install-release.sh /tmp/agentdeck-server-<sha>.tar.gz
```

| Exit | Meaning |
|---|---|
| 0 | installed and healthy |
| 1 | rejected before switching (bad tarball, syntax error, entry point fails): nothing changed |
| 2 | a unit failed to restart (each failing unit is named) or the release is unhealthy after switching; rolled back automatically, restored version verified (failed release kept as `*.failed`) |
| 3 | unhealthy and the rollback is unhealthy too, or no previous release: inspect `journalctl` |

## 4. Health check

```bash
sudo /opt/agentdeck/tooling/healthcheck.sh [--wait 30]
```

Checks: both units active and **stable** (same main PID over a few seconds), the relay runs as `agentdeck-relay` and the Companion as the dev user, relay `/v1/health` on `127.0.0.1:8443`, port 8443 bound to loopback only, the Companion CLI works as the dev user (the app's SSH path), and `https://<domain>/v1/health` through Caddy (resolved to 127.0.0.1, so DNS is not needed for the check).

For external monitoring, probe `https://<domain>/v1/health` (public, minimal).

## 5. Manual rollback

```bash
sudo /opt/agentdeck/tooling/rollback.sh   # previous release; run again to roll forward
```

Exit codes: 0 rolled back and healthy; 2 the target release could not restart or was unhealthy, so the release you were on was restored; 3 it could not be restored either.

## 6. Pairing the iPhone

```bash
sudo -u agentdeck-relay agentdeck-push-relay pairing create -c /etc/agentdeck/push-relay.json
```

In the app: Settings -> Push Notifications -> Set relay URL `https://relay.example.com` -> Pair with code.

## 7. Real APNs

After a release from H2 or later is installed (re-run `provision.sh` from it so `openssl` and `configure-apns.sh` are present):

```bash
scp AuthKey_ABC123DEFG.p8 admin@vps:/root/            # never into the repository
sudo /opt/agentdeck/tooling/configure-apns.sh --key-file /root/AuthKey_ABC123DEFG.p8 \
  --key-id ABC123DEFG --team-id TEAM123456 --bundle-id com.forjaloop.agentdeck --environments production
sudo shred -u /root/AuthKey_ABC123DEFG.p8
sudo -u agentdeck-relay agentdeck-push-relay apns send-test -c /etc/agentdeck/push-relay.json --installation-id <id>
```

Exit codes: 0 enabled; 1 rejected (nothing changed); 2 relay unhealthy, previous config restored.

## 8. Private web panel (optional, stage H4)

Disabled unless `provision.sh` runs with `--panel-domain`. Full activation steps (Tailscale, owner password, network check from the PC and the iPhone), operation and restore semantics: `docs/03-stages/H4_PANEL_DEPLOYMENT.md` (ADR-023). Summary:

```bash
# after Tailscale is up on the VPS with TS_PERMIT_CERT_UID=caddy (see the H4 guide)
sudo /tmp/ad/deploy/vps/provision.sh --dev-user <dev user> --relay-domain relay.example.com \
  --server-id <server id> --panel-domain <vps>.<tailnet>.ts.net      # asks for the owner password twice
sudo /opt/agentdeck/tooling/healthcheck.sh --wait 30                 # panel checks included
```

From then on `install-release.sh`, `rollback.sh` and `healthcheck.sh` cover the panel too. `--no-panel` disables it and keeps its data.

## Backups

- **Panel (automated when enabled):** `agentdeck-panel-backup.timer` writes a verified daily copy to `/var/backups/agentdeck/panel/` (root 0600, newest 30 kept), and `install-release.sh` writes one before every switch. Manual copy: `panel-backup.sh --label manual`; restore: `panel-restore.sh <file>`. Copy them off the host from time to time: they hold the owner password hash and token hashes, no SSH credentials.
- **Relay and configuration (manual):** back up `/etc/agentdeck/` (configs and secret) and `/var/lib/agentdeck/relay/push-relay.db` (use `sqlite3 ... ".backup"` while running). The Companion journal is rebuildable.

## Not validated yet

Real VPS, public DNS and ACME certificates, `--firewall` (ufw), and real APNs. The lab used Caddy's internal CA (`--tls internal`). For the panel: a Tailscale certificate served by Caddy and access from the real PC and iPhone (the lab simulated tailnet and Internet clients with addresses on `lo`).
