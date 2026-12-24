# AgentDeck VPS tooling

Reproducible install of the **Server Companion**, the **Push Relay**, the optional **private web panel** and **Caddy** (TLS) on one Ubuntu/Debian host with systemd. Design and evidence: `docs/03-stages/H1_2_COMPANION_VPS.md`; operator guide: `docs/06-research/VPS_DEPLOYMENT.md`; panel activation and operation: `docs/03-stages/H4_PANEL_DEPLOYMENT.md`.

| Script | Runs where | Purpose |
|---|---|---|
| `build-release.sh` | your machine (bash + git) | `git archive HEAD` → `build/releases/agentdeck-server-<sha>.tar.gz` |
| `provision.sh` | VPS, root, from the extracted tarball | users, directories, units, configs and secrets (generated on the host), Caddy, optional firewall. Idempotent. Refuses a Caddyfile it did not write unless `--replace-caddyfile`. `--panel-domain` enables the panel (asks for the owner password once, or reads it with `--panel-password-stdin`); `--panel-allow tailscale\|CIDR,...` sets who reaches it; `--no-panel` disables it and keeps its data |
| `install-release.sh` | VPS, root | unpack, verify, back up the panel database with the new release's CLI (refuses a release that cannot read it), switch `/opt/agentdeck/current`, restart, health check, **automatic rollback** |
| `configure-apns.sh` | VPS, root | installs the APNs `.p8` key (relay-only, 0400), enables real APNs in the relay config, verifies offline (`apns check`) and live (`apnsConfigured`), restores the previous config on failure |
| `activar-avisos.sh` | VPS, root, from a checkout | everything the alerts need, in one step: asks for the APNs key first, installs the checkout's release when it is not the current one (`provision.sh`, `install-release.sh`), runs `configure-apns.sh` and prints a pairing code. Run it again for another code |
| `rollback.sh` | VPS, root | back to the previous release (run again to roll forward) |
| `healthcheck.sh` | VPS, root | services active and stable, users, loopback-only relay and panel, private panel database, backup timer, HTTPS through Caddy, CLI usable by the dev user |
| `panel-set-password.sh` | VPS, root | sets or changes the panel owner password (hidden prompt or `--password-stdin`); closes every owner session |
| `panel-backup.sh` | VPS, root (also the daily timer) | consistent online copy of the panel database, verified, root 0600 in `/var/backups/agentdeck/panel/`; keeps the newest 30 |
| `panel-restore.sh` | VPS, root | verifies a copy, stops the panel, keeps the replaced database as `pre-restore-<UTC>.db`, keeps every revocation, closes owner sessions, restarts and reverts automatically if unhealthy (exit 0/1/2/3) |

Layout on the host:

```
/opt/agentdeck/releases/<UTC>-<version>/   immutable releases (newest 3 kept)
/opt/agentdeck/current -> releases/...     active release
/opt/agentdeck/previous -> releases/...    rollback target
/opt/agentdeck/tooling/                    these scripts
/usr/local/bin/agentdeck-companion         -> current/server/agentdeck-companion
/usr/local/bin/agentdeck-push-relay        -> current/server/agentdeck-push-relay
/usr/local/bin/agentdeck-panel             -> current/server/agentdeck-panel (only with the panel)
/etc/agentdeck/agentdeck-companion.json    root:<dev group> 0640 (companion secret)
/etc/agentdeck/push-relay.json             agentdeck-relay 0600 (companion secret)
/etc/agentdeck/deploy.env                  non-secret settings
/var/lib/agentdeck/companion/              journal, owned by the dev user (systemd StateDirectory)
/var/lib/agentdeck/relay/                  relay SQLite, owned by agentdeck-relay
/var/lib/agentdeck/panel/panel.db          panel SQLite, agentdeck-panel 0600 (directory 0700)
/var/backups/agentdeck/panel/              panel backups, root 0700 (files 0600)
```

Users: the **dev user** (existing, runs tmux/agents, SSH target of the app) runs `agentdeck-companion@<dev user>.service`; **agentdeck-relay** (system user, no shell, no home) runs `agentdeck-push-relay.service`; **caddy** (from the package) owns ports 80/443. The relay listens only on `127.0.0.1:8443`. With the panel enabled, **agentdeck-panel** (system user, no shell, no home) runs `agentdeck-panel.service` on `127.0.0.1:8790`, and Caddy only lets loopback and the owner's tailnet reach it (404 for everyone else).
