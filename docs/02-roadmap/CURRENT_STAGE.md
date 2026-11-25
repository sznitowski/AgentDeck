# Current stage

Milestone: **H1.2 — Companion under systemd and VPS preparation (local)**
Status: **H1_2_COMPLETE_LOCALLY_VERIFIED** (closed after the bounded corrections), 2026-11-24. Previous: H1.1 `H1_1_COMPLETE_LOCALLY_VERIFIED`.

iOS gate result (reported by the owner): Codemagic `ios-unsigned-validation` **PASS** on `h1-1-relay-pairing`, commit `bc13ec8`, build `6b062327d17d55100e10014d`, Mac mini M2, 4 min 32 s, `Runner.app.zip` 38.58 MB. Signing, TestFlight and physical-device testing remain pending.

Design and evidence: `docs/03-stages/H1_2_COMPANION_VPS.md` (ADR-020). Procedure: `docs/06-research/VPS_DEPLOYMENT.md`.

Done:
- Companion unit is now `server/agentdeck-companion@.service`: `User=%i` (the dev user), `PrivateTmp=false`, state via `StateDirectory`/`RuntimeDirectory`; rest of the sandbox unchanged. Old `server/agentdeck-companion.service` removed.
- New `server/agentdeck-push-relay.service` (user `agentdeck-relay`, loopback only).
- `deploy/vps/`: build-release, idempotent provision, install with automatic rollback, manual rollback, health check.
- Disposable systemd lab `tool/vps_systemd_lab_docker.ps1` + `tool/vps_lab/lab_inside.sh`.
- Docs: COMPANION_DEPLOYMENT rewritten (old one described an install that could not work), PUSH_DEPLOYMENT paths/unit updated, new VPS_DEPLOYMENT, ADR-020.

Closure corrections: failed `systemctl restart` after switching triggers the rollback with the restored version verified (also in `rollback.sh`); provisioning refuses a Caddyfile it did not write unless `--replace-caddyfile`; ADR-020 corrected (the companion secret also authorizes `GET /v1/status`; dev user without sudo and with an exclusive group).

Executed validation (2026-11-24):
- H1.2 systemd lab after closure (Ubuntu 24.04, systemd 255 as PID 1, Caddy 2.6.2): **84 passed, 0 failed**; container and image removed. (First H1.2 run: 59/59.)
- Mutation check: with the old unchecked restart in `install-release.sh`, the same lab fails scenario M (74 passed, 10 failed).
- shellcheck (`-S warning`) on `deploy/vps/*.sh`: PASS (inside the lab).
- Python server tests: 82 PASS on Windows (1 POSIX-only skip).
- `git diff --check`: PASS.
- Not re-run (no Dart or Python product code changed): flutter analyze/test, push lab, WSL Python.

Not validated: real VPS, public DNS/ACME, ufw, SSH hardening (manual by design), backups, native APNs, signing, TestFlight. Caddy 2.6.2 answers 502 instead of 413 for bodies over the edge limit (still rejected).

Next (not started): deploy to a real VPS following VPS_DEPLOYMENT.md, then native APNs / signing / TestFlight in later stages.
