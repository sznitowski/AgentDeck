# Stage H1.2 — Companion under systemd and VPS preparation

Date: 2026-11-24. Branch `h1-1-relay-pairing` (base commit `bc13ec8`). Scope: local only — no real VPS, no native APNs, no TestFlight.

## Recorded result from the previous gate

Codemagic `ios-unsigned-validation` **passed** on branch `h1-1-relay-pairing`, commit `bc13ec8` (build ID `6b062327d17d55100e10014d`, Mac mini M2, 4 min 32 s, artifact `Runner.app.zip`, 38.58 MB). Reported by the owner from the Codemagic dashboard; not re-checked from this machine. Signing, TestFlight and physical-device testing remain pending.

## Problem

`server/agentdeck-companion.service` ran as a dedicated `agentdeck` user with `PrivateTmp=true`. The earlier two-user lab (`tool/companion_tmux_users_lab.sh`) showed that either setting alone stops the Companion from reaching the development user's tmux socket (`/tmp/tmux-<uid>/default`, directory `0700`).

## Decision (ADR-020) — minimal change

The unit becomes the template `server/agentdeck-companion@.service`:

| Setting | Before | After | Why |
|---|---|---|---|
| user | `User=agentdeck` | `User=%i` (the dev user) | only the socket owner can connect; git also rejects repositories owned by another user |
| `PrivateTmp` | `true` | `false` | the socket lives in the real `/tmp` |
| writable paths | `ReadWritePaths=/var/lib/agentdeck /run/agentdeck /var/log/agentdeck` (needed pre-created, chowned dirs) | `StateDirectory=agentdeck/companion`, `RuntimeDirectory=agentdeck/companion` | systemd creates them owned by `%i`; nothing else is writable |
| everything else | unchanged | unchanged | `ProtectSystem=strict`, `ProtectHome=read-only`, `NoNewPrivileges`, `RestrictAddressFamilies`, `MemoryDenyWriteExecute`, limits |

Paths now come from the config (`journalPath=/var/lib/agentdeck/companion/events.jsonl`, `lockPath=/run/agentdeck/companion/companion.pid`); no Companion code changed. The config stays at `/etc/agentdeck/agentdeck-companion.json` (`root:<dev group> 0640`) because the app's SSH calls (`agentdeck-companion events|health|status|snapshot --json`) do not pass `--config`.

Accepted consequence (corrected at closure): The companion secret is readable by the dev user, i.e. by the agents (same trust boundary). It authorizes two relay endpoints: `POST /v1/companion-events` (a compromised agent could push fake notifications to every paired device) and `GET /v1/status` (relay version, uptime and aggregate counters: total and active devices, processed events, delivery-log entries; no device tokens, installation tokens or event contents). It cannot pair devices, register tokens or read the database. For the test VPS the dev user must have **no sudo** and an **exclusive primary group** (no other members, not in `sudo`, `adm`, `docker`, `lxd` or `wheel`): the companion config is `root:<dev group> 0640`, so every member of that group can read the secret, and sudo or docker would make the dev user (and its agents) root-equivalent. Revisit if notifications ever trigger actions.

A relay unit now exists in the repository too: `server/agentdeck-push-relay.service` (user `agentdeck-relay`, `StateDirectory=agentdeck/relay`, `ProtectHome=true`, `PrivateTmp=true`, `PrivateDevices=true`, `ProtectSystem=strict`).

## VPS tooling (new)

`deploy/vps/`: `build-release.sh` (git archive of a commit), `provision.sh` (idempotent: packages, `agentdeck-relay` user, directories, units, configs and secrets generated on the host, Caddyfile render + `caddy validate`, optional ufw), `install-release.sh` (verify, atomic switch of `/opt/agentdeck/current`, restart, health check, **automatic rollback**), `rollback.sh`, `healthcheck.sh`, `lib.sh`. Procedure: `docs/06-research/VPS_DEPLOYMENT.md`.

## Validation — disposable systemd lab

`tool/vps_systemd_lab_docker.ps1` builds an Ubuntu 24.04 image, runs it with **systemd 255 as PID 1** (privileged container, no published ports, no host mounts), runs `tool/vps_lab/lab_inside.sh`, then always removes the container and the image. Versions inside: Python 3.12.3, tmux 3.4, Caddy 2.6.2 (Ubuntu package).

Final run: **59 passed, 0 failed** (exit 0; container and image confirmed removed).

| Scenario | What was proven |
|---|---|
| 0 | `shellcheck -S warning` clean on `deploy/vps/*.sh` |
| A | systemd is PID 1, system `running` |
| B | the dev user creates the tmux agent session **before** the service exists |
| C | control under real systemd (`systemd-run`): `User=agentdeck` → `error connecting to /tmp/tmux-996/default`; dev user + `PrivateTmp=yes` → `error connecting to /tmp/tmux-1001/default`; dev user + new sandbox (`ProtectSystem=strict`, `ProtectHome=read-only`) → session listed |
| D | release built; provision run twice, configs/secrets byte-identical; `agentdeck-companion.json` `root:devlab 0640`; `push-relay.json` `agentdeck-relay 0600`; `deploy.env` holds only non-secret keys; relay user has no shell; Caddyfile validated by real Caddy |
| E | install exits 0; Companion process runs as `devlab`, relay as `agentdeck-relay`; journal dir owned by `devlab`; relay DB dir `0700`; from inside the **live service namespace** as the service UID: writing `/home/devlab` and `/etc/agentdeck` fails (`Read-only file system`), writing the journal dir works |
| F | after the service started, the agent prompts → the service writes `agentWaitingUser` with `tmuxSessionName=ad_agent_lab_projlab_0001` to the journal and forwards it to the relay (relay `processedEvents=1`) |
| G | `systemctl restart` (main PID 569 → 735) and a full `stop`: the tmux session and the agent process (same pane PID) survive; after restart the new service process detects the next transition (`agentFailed`, sequence 2) |
| H | `8443` bound to `127.0.0.1` only (listeners: `*:443 *:80 127.0.0.1:2019 127.0.0.1:8443`); relay unreachable on the container IP; `https://relay.lab.test/v1/health` OK through Caddy (internal CA), also via the external interface; `:80` redirects to HTTPS; non-`/v1` paths 404; pairing exchange, register with bearer (200) and without (401) all through Caddy; 70 KB body rejected at the edge (see note) and by the relay itself (413) |
| I | release that crashes at runtime: health check fails, install exits **2**, `current` back to `lab-v1`, failed release kept as `*.failed`, health OK, tmux session untouched |
| J | release with a Python syntax error: install exits **1** before switching; services not restarted |
| K | upgrade `lab-v2` (exit 0, `previous`=`lab-v1`), `rollback.sh` back to `lab-v1`, `rollback.sh` again forward to `lab-v2`; re-provision with a release installed stays healthy; the agent session survived every deploy, restart and rollback |

Defect found by the lab and fixed: `install-release.sh` returned 1 after a successful install and after a successful rollback, because the `EXIT` trap's cleanup returned non-zero under `set -e`. The other failures of the first runs were in the lab script itself (assertion bugs), fixed before the final run.

Note — oversized bodies at the edge: Caddy 2.6.2 answers **502** (not 413) when `request_body max_size 64KB` is exceeded. The body is still cut at the edge and the relay itself answers 413. Newer Caddy versions were not tested.

Also run: Python server tests 82 PASS on Windows (1 POSIX-only skip); `git diff --check` PASS. No Dart or Python product code changed in this stage.

## Not validated (needs a real VPS or later stages)

Real VPS, public DNS and ACME certificates, ufw (`--firewall`), SSH hardening (manual by design), backups, real APNs, TestFlight. Caddy's admin API listens on `127.0.0.1:2019` (default, loopback only); left as is because `systemctl reload caddy` uses it.

## H1.2 closure — bounded corrections (2026-11-24)

1. **Restart failures now trigger the rollback.** Before, `install-release.sh` called `restart_services` unchecked under `set -e`: if `systemctl restart` failed after switching `current`, the script exited 1 and left `current` on the release that could not start. Now `restart_services` restarts both units, names each unit whose restart failed and returns non-zero; `install-release.sh` treats a failed restart like a failed health check, rolls back, **verifies the restored release** (`current` target and `VERSION` equal the previous ones) and then restarts and health-checks it (exit 2). `rollback.sh` got the same check: if the rollback target cannot restart it restores the release it came from (exit 2).
2. **Foreign Caddyfile refused by default.** `provision.sh` only overwrites `/etc/caddy/Caddyfile` when its first line is the AgentDeck marker. Otherwise it stops **before changing anything on the host** unless `--replace-caddyfile` is given (the old file is backed up). The Ubuntu package's default Caddyfile counts as foreign, so a fresh host needs the flag once.
3. **ADR-020 corrected.** The companion secret also authorizes `GET /v1/status` (version, uptime, aggregate counters; no tokens or event contents). The dev user on the test VPS must have no sudo and an exclusive primary group (`docs/06-research/VPS_DEPLOYMENT.md`, prerequisites).

### Lab re-run

Final run: **84 passed, 0 failed** (exit 0; container and image removed). New or changed checks:

| Scenario | Evidence |
|---|---|
| B | `devlab` has only its own group, and that group has no other members (no sudo/adm/docker) |
| D | the Caddy package's default `/etc/caddy/Caddyfile` makes provisioning fail with `... is not managed by AgentDeck; it was left untouched`; the file stays byte-identical and nothing else was created (no `/etc/agentdeck`, no `agentdeck-relay`); with `--replace-caddyfile` it succeeds and the backup is byte-identical; the next run needs no flag |
| L | an operator's own Caddyfile (another site) is refused (exit 1), stays byte-identical, services stay healthy; `--replace-caddyfile` replaces it and keeps a byte-identical backup |
| M | lab-only drop-ins make a unit's `ExecStartPre` fail when the current release carries a marker, so `systemctl restart` really fails (`Job for agentdeck-push-relay.service failed because the control process exited with error code.`). For a release that breaks the **relay** restart and one that breaks the **Companion** restart: the failing unit is named, exit code 2, the script logs `rolled back to version lab-v2 ..., verified healthy`, `current` is `lab-v2`, both units active. `rollback.sh` whose target cannot restart: exit 2, `lab-v2` restored. Healthy again after removing the drop-ins; the agent's tmux session survived all of it |

Regression proof (mutation): the same lab run against a temporary copy whose `install-release.sh` restored the old unchecked `restart_services` call fails scenario M (**74 passed, 10 failed**): the install exits 1 and `current` stays on the failing release. The copy was deleted afterwards.
