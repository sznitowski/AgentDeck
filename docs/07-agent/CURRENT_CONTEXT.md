# Current context

AgentDeck is an independent iPhone-first Flutter app at `C:\Users\vszni\repositorios\AgentDeck`. Flutter 3.47.5/Dart 3.13.4 is at `C:\Users\vszni\sdk\flutter`. M0 through M9 are complete, Release Readiness is complete, and Codemagic CI/CD is configured with status **`CODEMAGIC_CONFIG_READY`** (`REAL_APNS: PENDING_TESTFLIGHT_VALIDATION`) as of 2026-10-27.

Summary of CI/CD Pipeline & Release Architecture:
- **Build & CI Strategy**: Windows local development -> GitHub -> Codemagic macOS Runner (`mac_mini_m2`, Apple Silicon, Flutter 3.47.5, Xcode latest, CocoaPods default). Eliminates the need for a local Mac workstation.
- **Workflow 1 (`ios-unsigned-validation`)**: Executes full quality gates (`tool/ci_verify.sh`) and `flutter build ios --debug --no-codesign`. Verifies complete iOS toolchain, pods, and Swift compilation in the cloud.
- **Workflow 2 (`ios-testflight`)**: Scaffolded production signing pipeline targeting Apple TestFlight for real physical iPhone delivery.
- **Automated Test Results**:
  - `flutter analyze`: 0 issues found
  - `flutter test`: 174/174 PASS (including `codemagic_config_test.dart`)
  - `python -m unittest`: 20/20 PASS
  - `tool/push_lab.dart`: 14/14 PASS (Scenarios A through N)
  - `dart format`: 100% compliant
  - `git diff --check`: PASS
- **Repository Hygiene**: Accidental Python `__pycache__` and `.pyc` files scrubbed from working tree and ignored via `.gitignore`. `.gitattributes` enforces LF across platforms. Zero secrets in source control.

PENDING_TESTFLIGHT_VALIDATION: Execution of Codemagic cloud workflow, Apple Developer Program account setup, App Store Connect API keys, signed IPA build, TestFlight distribution, and physical iPhone runtime verification (real APNs receipt, hardware Keychain, and Companion sync). Do not claim iOS or APNs hardware validation until physical TestFlight execution is confirmed.

2026-11-21 update (H1.1): the Push Relay now requires per-installation tokens obtained by exchanging a one-time pairing code (ADR-019, `docs/03-stages/H1_RELAY_PAIRING.md`); production mode fails closed; TLS terminates in Caddy. Executed locally: flutter analyze 0 issues, flutter test 193/193, Python 72 tests (Windows + Linux/WSL), push lab A-Q. Docker labs, VPS, APNs and iPhone were not run.

2026-11-21 update (H1.1b): Settings is functional (Settings -> Push Notifications), the relay URL is persistent and user-configured (origin-only, HTTPS except loopback, one relay per origin), the installation token lives only in the Keychain keyed by origin, `InstallationIdentity` is 128-bit random, production push service is `UnavailablePushNotificationService`. Executed locally: flutter analyze 0 issues, flutter test 240/240, Python 82 tests (Windows + Linux/WSL), push lab A-Q. Docker labs, VPS, Caddy, APNs and iPhone were not run.

2026-11-24 update (H1.2): Codemagic unsigned iOS build passed on `bc13ec8` (owner-reported). The Companion now runs as the development user via `agentdeck-companion@<user>.service` (PrivateTmp off, rest of the sandbox kept); a relay unit and reproducible VPS tooling (`deploy/vps/`, provision/install/rollback/health) were added and validated in a disposable systemd container (59/59). Not deployed to a real VPS.

2026-12-08 update (H2): H1.2 is deployed on relay.forjaloop.com (0120dcc, owner-reported). The relay now sends real APNs over HTTP/2 (curl) with ES256 tokens (openssl), fail-closed; the iOS app has a native push bridge (permission, registration, token rotation) and per-configuration entitlements; Codemagic `ios-testflight` is ready for Apple credentials. Locally verified (flutter 259/259, Python 112, systemd lab 105/105). Swift not compiled yet; real alert on an iPhone pending signing.

2026-12-15 update (H4, local): a private web panel (`server/agentdeck_panel`, Python stdlib + SQLite, loopback behind Caddy) is the editor for servers and projects; the app pairs with a one-time code (token in the Keychain) and imports a confirmed, idempotent plan from Settings › Panel web without touching SSH credentials. Verified locally (flutter 319 + 1 opt-in, panel e2e, Python 152). Not deployed; Swift and iPhone pending. See `docs/03-stages/H4_PANEL_SYNC.md` and ADR-022.

2026-12-15 update (H4 deployment, local): the panel is packaged with the server release and installed by `deploy/vps/` only when `provision.sh --panel-domain` enables it (own user, systemd sandbox, tailnet-only Caddy site, verified backups, restore that keeps revocations; ADR-023). Validated in the systemd lab (215/215) with fictitious data; Python 171 OK (Windows and Ubuntu 24.04), flutter analyze 0, flutter test 319 + 1 opt-in, panel e2e passed. Committed on 2026-12-21; not deployed. Activation: `docs/03-stages/H4_PANEL_DEPLOYMENT.md`; iPhone acceptance: `docs/03-stages/H4_TESTFLIGHT_ACCEPTANCE.md`.

2026-12-21 update (Windows build): the app also builds and runs as a Windows desktop app for day-to-day testing (ADR-024, `docs/05-quality/WINDOWS_DESKTOP_DEV.md`); iOS remains the product target. Built on the owner's PC and connected to the VPS with a stored private key. Mouse drags scroll and pull to refresh (the terminal, file editor and assistant transcript keep drag-to-select), and on Windows the terminal follows Windows Terminal's shortcuts so Ctrl+A reaches the shell, and types through its own text input connection, opened with the view id that Flutter's Windows engine requires and xterm 4.0.0's connection lacks, so accents, AltGr characters such as `~` and Alt codes work. The terminal filters the CSI sequences that xterm 4.0.0 misreads as underline (ADR-025). The VPS now has Claude Code (signed in), Codex and `agentdeck-ai` for the development user; Codex sign-in and the optional OpenAI key remain. H4 panel deployment and TestFlight acceptance are paused.

2026-12-21 update (prompt copilot, committed on 2026-12-23): the H4 and Windows commits were pushed (`e5700f7`, `47eb591`). A prompt copilot (ADR-026) reads an agent's screen and, for Claude Code, its recent conversation. It asks `claude -p` on the server with the owner's Claude subscription (Sonnet, no tools, context on stdin) and proposes a prompt that the owner sends, edits or copies. It never sends while the agent shows a confirmation or is working. Launch Agent in the project workspace opens the project's agents; project terminals start in the project folder; the project editor picks a repository from `~/repos`. Verified: flutter analyze 0, flutter test 389 + 1 opt-in, real Claude Code 2.1.354 probes on the VPS. Next: dark theme with the brand colour and the whole interface in Spanish.
