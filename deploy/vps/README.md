# AgentDeck VPS tooling

Reproducible install of the **Server Companion**, the **Push Relay** and **Caddy** (TLS) on one Ubuntu/Debian host with systemd. Design and evidence: `docs/03-stages/H1_2_COMPANION_VPS.md`; operator guide: `docs/06-research/VPS_DEPLOYMENT.md`.

| Script | Runs where | Purpose |
|---|---|---|
| `build-release.sh` | your machine (bash + git) | `git archive HEAD` → `build/releases/agentdeck-server-<sha>.tar.gz` |
| `provision.sh` | VPS, root, from the extracted tarball | users, directories, units, configs and secrets (generated on the host), Caddy, optional firewall. Idempotent. Refuses a Caddyfile it did not write unless `--replace-caddyfile` |
| `install-release.sh` | VPS, root | unpack, verify, switch `/opt/agentdeck/current`, restart, health check, **automatic rollback** |
| `configure-apns.sh` | VPS, root | installs the APNs `.p8` key (relay-only, 0400), enables real APNs in the relay config, verifies offline (`apns check`) and live (`apnsConfigured`), restores the previous config on failure |
| `rollback.sh` | VPS, root | back to the previous release (run again to roll forward) |
| `healthcheck.sh` | VPS, root | services active and stable, users, loopback-only relay, HTTPS through Caddy, CLI usable by the dev user |

Layout on the host:

```
/opt/agentdeck/releases/<UTC>-<version>/   immutable releases (newest 3 kept)
/opt/agentdeck/current -> releases/...     active release
/opt/agentdeck/previous -> releases/...    rollback target
/opt/agentdeck/tooling/                    these scripts
/usr/local/bin/agentdeck-companion         -> current/server/agentdeck-companion
/usr/local/bin/agentdeck-push-relay        -> current/server/agentdeck-push-relay
/etc/agentdeck/agentdeck-companion.json    root:<dev group> 0640 (companion secret)
/etc/agentdeck/push-relay.json             agentdeck-relay 0600 (companion secret)
/etc/agentdeck/deploy.env                  non-secret settings
/var/lib/agentdeck/companion/              journal, owned by the dev user (systemd StateDirectory)
/var/lib/agentdeck/relay/                  relay SQLite, owned by agentdeck-relay
```

Users: the **dev user** (existing, runs tmux/agents, SSH target of the app) runs `agentdeck-companion@<dev user>.service`; **agentdeck-relay** (system user, no shell, no home) runs `agentdeck-push-relay.service`; **caddy** (from the package) owns ports 80/443. The relay listens only on `127.0.0.1:8443`.
