# AgentDeck

AgentDeck is an iPhone-first control center for Linux servers, projects and remote coding agents. Agents run on the server (inside tmux); the mobile app connects over SSH, observes and reconnects. The product is independent of KAMMEL SSH.

**Current status:** M0–M9 implemented at the code level; Codemagic unsigned iOS build passing (2026-11-24, commit `bc13ec8`). VPS tooling for Companion + Push Relay + Caddy prepared and validated locally (H1.2). Real APNs, signed builds, TestFlight, physical iPhone validation, a real VPS deployment and App Store submission are all still **pending**. See `docs/02-roadmap/CURRENT_STAGE.md` and `docs/03-stages/RELEASE_READINESS_REVIEW.md`.

Implemented: SSH with host key pinning and Keychain-backed credentials, terminal, tmux persistent sessions, SFTP file management, agent launch/observation (Codex, Claude Code, OpenCode, Antigravity, generic CLI), Git operations, server operations, project workspace, server Companion (Python) and Push Relay (Python).

Push (H2, 2026-12-08): the relay sends real APNs over HTTP/2 with an ES256 provider token and refuses to start with a broken APNs setup; the iOS app requests permission, registers and renews its APNs token through the paired relay (Settings -> Push Notifications). A real alert on an iPhone still needs the Apple signing steps in `docs/03-stages/H2_APNS_TESTFLIGHT.md`.

Flutter 3.47.5 / Dart 3.13.4 is installed at C:\Users\vszni\sdk\flutter, outside this repository (not on PATH). Runtime packages: dartssh2 4.1.0, flutter_secure_storage 11.2.0, path_provider 2.1.6, xterm 4.0.0.

Quality gates: `tool/ci_verify.sh` (Codemagic) or `tool/pre_ci_check.ps1` (Windows).

Everyday testing on the PC: the same app runs as a Windows desktop build connected to the VPS over SSH, without Codemagic or TestFlight per change. See `docs/05-quality/WINDOWS_DESKTOP_DEV.md` (ADR-024).
