# Handoff

## Completed (2026-11-24, stage H1.2 — local)

Recorded first: Codemagic `ios-unsigned-validation` passed on `h1-1-relay-pairing` @ `bc13ec8` (build `6b062327d17d55100e10014d`, Mac mini M2, 4 min 32 s, `Runner.app.zip` 38.58 MB), as reported by the owner.

1. **Companion unit fix (ADR-020)**: `server/agentdeck-companion@.service` runs as the dev user (`User=%i`) with `PrivateTmp=false`; `StateDirectory`/`RuntimeDirectory` replace pre-created dirs; sandbox otherwise unchanged. Legacy `server/agentdeck-companion.service` deleted (provision removes it from hosts too).
2. **Relay unit**: `server/agentdeck-push-relay.service` (user `agentdeck-relay`, `StateDirectory=agentdeck/relay`).
3. **VPS tooling** `deploy/vps/`: `build-release.sh`, `provision.sh` (idempotent), `install-release.sh` (automatic rollback; exit codes 0/1/2/3), `rollback.sh`, `healthcheck.sh`, `lib.sh`, `README.md`.
4. **Lab**: `tool/vps_systemd_lab_docker.ps1` + `tool/vps_lab/lab_inside.sh` — 59/59 PASS under real systemd. It found and we fixed an exit-code bug in `install-release.sh` (EXIT trap under `set -e`).
5. **Docs**: `docs/03-stages/H1_2_COMPANION_VPS.md`, `docs/06-research/VPS_DEPLOYMENT.md`, rewritten `COMPANION_DEPLOYMENT.md`, updated `PUSH_DEPLOYMENT.md`, ADR-020, this file, CURRENT_STAGE, CURRENT_CONTEXT, SESSION_LOG.

## H1.2 closure (2026-11-24)

- `restart_services` names each unit whose restart failed and returns non-zero; `install-release.sh` rolls back on a failed restart and verifies the restored version (exit 2); `rollback.sh` restores the release it came from if its target cannot restart (exit 2).
- `provision.sh` refuses any `/etc/caddy/Caddyfile` without the AgentDeck marker unless `--replace-caddyfile` (checked before any host change; backup kept). A fresh Ubuntu host needs the flag once (package default Caddyfile).
- ADR-020 corrected: the companion secret also authorizes `GET /v1/status`; the test-VPS dev user has no sudo and an exclusive group.
- Lab re-run: **84 passed, 0 failed**. Mutation with the old unchecked restart: 74 passed, 10 failed (scenario M).

## Validation Results (executed 2026-11-24)

- systemd lab: 84 passed, 0 failed after the closure (first H1.2 run 59/59); container and image removed afterwards
- shellcheck on deploy/vps: PASS; Python server tests: 82 PASS (Windows, 1 skip); git diff --check: PASS
- Not re-run: flutter analyze/test, push lab, WSL Python (no app/product code changed)

## Environment note

Docker Desktop was started for the lab (it was stopped before). Starting it also auto-started three containers from another project (`news-api-dev`, `news-adminer`, `news-mysql-dev`); they were not touched.

## Pending / Next Step

- Nothing is committed; the working tree holds the H1.2 changes for review.
- Real VPS deploy following `docs/06-research/VPS_DEPLOYMENT.md` (DNS, ACME, optional ufw, manual SSH hardening), then pair the iPhone against it.
- Native APNs, signing, TestFlight: later stages. Silent-notification decision before `UIBackgroundModes`.
- Known limits: companion secret readable by the dev user (ADR-020); `MemoryMax=64M` includes git/tmux children; Caddy 2.6.2 returns 502 (not 413) for oversized bodies.
