# Handoff

## Check on the iPhone: terminal keyboard (2026-12-24, ADR-031)

In a plain terminal and in Claude Code: type, delete, hold Delete, Return; accept a correction and a prediction; dictate; paste one and several lines; `sudo -k; sudo true` with its password; every key of the bar; hide the keyboard and tap the terminal. In Desarrollo, Return sends.

## Private mobile beta

The owner opened the signed build 0.1.0 (3) on iPhone. The requested follow-up adds a setup guide, OpenAI over the current SSH connection, Codemagic beta tags and an opt-in production deployment workflow. See [H3 mobile beta](../03-stages/H3_MOBILE_PRIVATE_BETA.md) for account and server configuration. A real APNs notification still needs device verification.

Tab refresh fix: Projects and Agents reload when their tab becomes visible (`active` flag from `NavigationShell`), Projects re-reads servers before «+», and Agents follows the SSH connection, reuses an in-flight discovery and drops results for a previous server. Discovery belongs to the SSH connection that started it (`SshConnectionService.session`): a reconnect to the same server probes again, and the old probe stops sending commands and is discarded. Regression: `test/tab_refresh_test.dart`. Pending: walk Servers → Projects → Agents on a real iPhone.

Assistant errors: `agentdeck-ai` (version 2) returns allowlisted error codes and partial replies (`incomplete` + reason) without cutting text, makes one OpenAI request per send with no retry, and never prints the key, messages or provider error bodies. The app builds the request by bytes (`lib/features/assistant/assistant_protocol.dart`, limits shared with the script), omits the oldest exchanges when needed, warns before sending an oversized message and keeps the draft on failure. Not yet tried against the real OpenAI API or on an iPhone.

Assistant conversations and drafts are kept in memory per server profile (`AssistantSessions`, owned by `NavigationShell`), so leaving to reconnect in Servers restores them; another profile gets its own conversation; nothing is resent until the user taps Send. Regression: `test/assistant_reconnect_test.dart`.

SSH credentials (TestFlight 0.1.0 (4), b4a36a0): the server editor now has separate Password and Private key fields, so text typed for one method can no longer be saved as the other's credential; the passphrase is only sent with Private key, and changing method still requires a new credential. Private keys are decoded before opening the socket (`ssh_private_key.dart`): copy-and-paste whitespace is repaired, a passphrase stored for an unencrypted key is ignored, and public keys, incomplete or non-key text, unsupported formats, and missing or wrong passphrases raise `SshFailureKind.privateKey` with a `PrivateKeyIssue` and a specific message instead of `protocol` / `unsupportedAlgorithm`. A peer that is not SSH-2 reports `handshake`, and a silent one reports `timeout`. Saving rejects unusable keys. A local paramiko lab (not committed) verified password, OpenSSH, encrypted and PEM RSA keys with host-key verification and `whoami`. Regression: `test/ssh_private_key_test.dart` and `test/server_credential_fields_test.dart`. Still pending: retry on the iPhone against the VPS with both methods.

Web panel and device pairing (H4, 2026-12-15, committed on `codex/agentdeck-mobile-beta` over `69492ce` on 2026-12-21): `server/agentdeck_panel` (Python stdlib + SQLite, loopback, owner login, CRUD, JSON import with preview, pairing codes, devices, `/api/v1/sync/snapshot`) and `lib/features/panel_sync` (Settings › Panel web: pair, preview, associate or import, apply, unlink). Imported servers show «Falta configurar acceso SSH» in Servers until a credential is added; sync never touches credentials, host trust, tmux or agent state. Local run instructions, API, conflict/deletion rules, deployment gaps and the next-stage proposal (agent tasks from the panel) are in [H4 panel sync](../03-stages/H4_PANEL_SYNC.md); decision ADR-022. Pending: `ios-unsigned-validation`, an HTTPS panel deployment and an iPhone run.

Panel deployment (H4 second round, 2026-12-15, in the same commit): the panel is an optional part of the server release and `deploy/vps/` (`provision.sh --panel-domain`, `--panel-allow`, `--no-panel`; `panel-set-password.sh`, `panel-backup.sh` + daily timer, `panel-restore.sh`; `install-release.sh` backs up with the new release's CLI and refuses a release that cannot read the database). Access is tailnet-only through Caddy (ADR-023). Operator steps: [H4 panel deployment](../03-stages/H4_PANEL_DEPLOYMENT.md); iPhone acceptance (pair, import 1 server + 2 projects, repeat, update an existing profile keeping its SSH access, connect afterwards): [H4 TestFlight acceptance](../03-stages/H4_TESTFLIGHT_ACCEPTANCE.md). Found and fixed during the round: (1) two lab races, not product defects: after a restart the panel needs 1–2 s to listen and Caddy answers 502 meanwhile, and right after `systemctl start` the forked child is still root while systemd sets up the sandbox (the health check already retried; the lab now waits for it before those checks); (2) a leftover SQLite rollback journal made the live database unreadable in read-only mode, so a restore did not carry revocations, and the journal could end up next to another database; (3) the restore summary was read after the swap, so a late error reported "current database kept" after replacing it; (4) the panel answered 413 (or 401) without reading a rejected body, so the OS reset the connection and the client could lose the response (intermittent `test_oversized_import_is_rejected`: 2 of 40 runs before, 0 of 80 after; a new deterministic test failed 3 of 3 before). Validation: systemd lab 215/215, Python 171 (Windows and Ubuntu 24.04), flutter analyze 0, flutter test 319 passed + 1 opt-in skipped, panel e2e passed; the `tool/ci_verify.sh` steps also ran locally as Codemagic runs them (Python 171 OK from the repository root, push lab A–Q PASS). Not run: Codemagic, the VPS, the iPhone. WSL's Ubuntu stopped answering (`Wsl/Service/WSAETIMEDOUT`) during the round; it was not restarted because `wsl --shutdown` would also stop Docker Desktop and the other project's `news-*` containers.

Windows desktop build (2026-12-21, committed after the panel): the owner found the Codemagic → App Store Connect → TestFlight loop too slow for day-to-day testing, so the same app now builds for Windows. `windows/` was generated with `flutter create --platforms=windows` in a scratch project and copied (window 480×900 titled AgentDeck); `flutter pub get` also added `windows/**` to the analyzer exclusions. Prerequisites set up on the owner's PC with their consent: Windows Developer Mode (plugin symlinks) and the Visual Studio Build Tools 2019 ATL component (`flutter_secure_storage_windows` includes `atlstr.h`). The AgentDeck VPS is the host behind `relay.forjaloop.com`; the PC already trusts its ED25519 host key, and the owner connected to it from the Windows build with the stored private key. Known gap: pairing the Windows build with the panel records it as `ios`, because the panel accepts only `ios` and `android`. See ADR-024 and `docs/05-quality/WINDOWS_DESKTOP_DEV.md`.

Mouse and keyboard (same day, after the owner reported that the iPhone gestures did not work well with the mouse): `lib/shared/scroll_behavior.dart` adds the mouse to the app's drag devices (`MaterialApp.scrollBehavior`), so a mouse drag scrolls and pulls to refresh; `TextSelectionScrollConfiguration` restores Flutter's default around the terminal, the file editor and the assistant transcript, so a drag selects text there. The terminal key toolbar starts hidden on Windows, Linux and macOS (`keyToolbarVisibleByDefault`), and on Windows and Linux the terminal uses Windows Terminal's shortcuts (`terminalShortcutsFor`), because xterm's default Ctrl+A select-all kept Ctrl+A from the shell. On Windows the terminal replaces xterm's text input connection (`terminalReplacesXtermTextInput`): xterm 4.0.0, the latest release, opens it without a view id, Flutter's Windows engine refuses it ("Could not set client, view ID is null", a string in `flutter_windows.dll`), and the owner saw letters ignored while Ctrl+C worked. xterm runs with `hardwareKeyboardOnly`; `TerminalTextInput` (`lib/features/terminal/terminal_text_input.dart`) opens the connection with the view id and the delta model while the terminal has focus and the shell is open, and leaves the key events that type text unhandled, so the engine sends their text there, as it does for text fields. The first fix had xterm type each key event's character; the owner then could not type `~`, and the engine source (in the Flutter SDK checkout, `engine/src/flutter/shell/platform/windows/`) shows that path typed a dead key's accent before the letter and lost Alt codes such as Alt+126. The owner's PC uses the Latin American layout (KLID `0000080A`): AltGr and the + key type a plain `~` (not a dead key), and Flutter reports that key as `=`. Phones keep xterm's connection; if a later xterm release passes the view id, Windows can return to it. Terminal output (all platforms, ADR-025): `TerminalOutputFilter` drops CSI sequences with a private prefix that end in `m` before xterm sees them; xterm 4.0.0 applied Claude Code's `ESC[>4m` as underline. The diagnosis used throwaway probes in the session scratchpad, not in the repo: Claude Code started on the VPS with a temporary `CLAUDE_CONFIG_DIR` (no owner login) and its output fed through `SshConnectionService` + `TerminalController` into xterm's core. A first probe through Windows `ssh.exe` stalled mid-frame because of that client's output buffering, so use the app's SSH stack for this kind of check. Claude Code draws full screen: its prompt is on the bottom rows. Known trade-off: a vertical mouse drag that starts on selectable text inside a scrolling list, such as the agent and server detail rows, scrolls the list; a horizontal drag or a double click still selects. Tests: `test/desktop_input_test.dart` and `test/terminal_controller_test.dart`, whose Windows group follows the engine's order: key event first, then the text through the connection.

VPS state after this session (user-level, no sudo; nothing under system paths changed): Claude Code 2.1.354 (official installer), Node 24.24.0 in `~/.local/opt` (Node 26 needs `libatomic.so.1`, which is not installed and needs sudo), Codex 0.179.0 (`npm install -g` with the npm prefix `~/.local`) and `agentdeck-ai` 2, copied from `origin/codex/agentdeck-mobile-beta` (blob `337b56f`, the same as on the PC). `~/.bashrc` starts with a guarded line that puts `~/.local/bin` on PATH before the interactive guard, so non-interactive SSH commands (agent detection, `agentdeck-ai`) find the tools (backup: `~/.bashrc.agentdeck-backup`); the running tmux server's global PATH includes it too. When a server release later installs `/usr/local/bin/agentdeck-ai`, delete `~/.local/bin/agentdeck-ai`: `~/.local/bin` comes first in PATH and would shadow the release. The installed release is still `0120dcc` (Dec 8): Companion 0.1.0 with protocol 1, which the app expects, and the push relay, both active. GitHub: `~/.ssh/config` uses the existing deploy key `~/.ssh/agentdeck_github` for `github.com` (host key checked against GitHub's published fingerprint), `git fetch` works, write access is unverified, and git's global name and email are set. Later the same day two more deploy keys were created, for the owner's new private repositories `forja-back` and `forja-front` (NestJS back end and Next.js front end, to be developed from AgentDeck): `~/.ssh/agentdeck_github_forja-back` and `~/.ssh/agentdeck_github_forja-front`, used through the `~/.ssh/config` aliases `github.com-forja-back` and `github.com-forja-front` (previous config kept as `~/.ssh/config.agentdeck-backup-<UTC time>`). The owner added both keys with write access; both repositories are cloned in `~/repos` with those aliases as `origin` (`ssh -T` authenticated as each repository, `git push --dry-run` accepted). Claude Code started with the app's exact tmux command (`tmux -u new-session -d -s <name> -x 80 -y 24 -c ~/repos/forja-back claude`) runs in that folder and first asks "Trust this folder?" with "No, exit" preselected; the probe session was killed without answering, so the owner accepts it on first launch. The VPS checkout stays on `h1-1-relay-pairing` at `0120dcc` (fetched, not updated). An old tmux session from Dec 8, `ad_agent_generic_agentdeck_0001`, is still there. Claude Code is signed in on the VPS (`claude auth status`: claude.ai). Pending (owner): sign in to Codex (`codex login --device-auth`) from the AgentDeck terminal, optionally `agentdeck-ai configure` with an OpenAI key, then launch an agent on a project. The H4 panel deployment and TestFlight acceptance are paused.

Prompt copilot and project fixes (2026-12-21, committed on 2026-12-23; ADR-026). Code:

- `lib/features/copilot/`: models, `CopilotService`, `CopilotConversation` and `CopilotPanel`.
- `SshInputTransportHandle.runWithInput` in the transport.
- Project fixes in `project_workspace_page.dart` (Launch Agent, folder with a copy button).
- `projects_page.dart`, with the repository picker in `repo_scanner.dart`.
- `terminal_page.dart`: `initialDirectory`, `shellCdCommand` and the Copiloto button.

Claude Code 2.1.354 facts, found on the VPS, that the code relies on:

- Print mode skips the trust prompt.
- `--bare` reads only API keys, so it is not used.
- The interactive interface leaves only the visible rows in tmux.
- The trust prompt has unnumbered options ("No, exit" preselected) and the footer "enter to confirm · esc to cancel".
- While it works, the footer shows "esc to interrupt", and an Enter interrupts the task and sends ("enter to interrupt and send").
- `~/.claude/sessions/<pid>.json` holds `tmux` (`<session>:@<window>.%<pane>`), `sessionId`, `cwd`, `status` (`idle`, `busy`) and `statusUpdatedAt`.
- Conversations are in `~/.claude/projects/<cwd with non-alphanumerics as ->/<sessionId>.jsonl` and appear with the first message.
- The owner's two Claude sessions run in auto mode.

The probes ran in a throwaway tmux session (`adprobe_copilot`) in `/tmp/agentdeck-copilot-probe`. The session was closed and the folder deleted afterwards. Its conversation remains in `~/.claude/projects/-tmp-agentdeck-copilot-probe/`, and Claude Code's `~/.claude.json` mentions that folder once (its trust answer). Both are harmless and the owner may delete them.

Known gap, not from this round: the OpenAI assistant runs `/usr/local/bin/agentdeck-ai` by absolute path, but on the VPS the script is only in `~/.local/bin`. The assistant reports it as not installed until a server release installs it there or the app's path changes.

Tests: `test/copilot_test.dart`, `test/copilot_widget_test.dart` and `test/project_repo_picker_test.dart`, plus new cases in `terminal_controller_test.dart`, `project_workspace_widget_test.dart` and `agents_widget_test.dart`.

## Completed (2026-12-08, stage H2 — real APNs and TestFlight preparation)

Recorded first: H1.2 deployed and validated on `relay.forjaloop.com` @ `0120dcc`; event `evt_srv_srv2253550_c5f27d09` seen in the Companion journal and the relay DB (owner-reported).

1. **Relay** (`server/push_relay/`): `apns_provider.py` (real HTTP/2 via curl, per-device environment, validation, Apple response handling, retries), `jwt_helper.py` (ES256 via openssl, no fallback, 20-min refresh guard), `server.py` (registration rejected when undeliverable), `store.py` (`get_active_device`), `cli.py` (fail-closed `build_push_provider`, `apns check`, `apns send-test`).
2. **VPS tooling**: `deploy/vps/configure-apns.sh` (new), `provision.sh` requires `openssl` and installs the new script, `healthcheck.sh` checks `apnsConfigured`.
3. **iOS**: `ios/Runner/AppDelegate.swift` (`AgentDeckPushBridge`), `Runner.entitlements` / `RunnerRelease.entitlements`, `project.pbxproj` (entitlements per configuration, `PrivacyInfo.xcprivacy` in resources).
4. **Dart**: `MethodChannelPushNotificationService`, `PushRegistrationService`, `PushAppInfo` in the push contract, Settings page uses the registration service, bootstrap picks the native service on iOS and `startPushServices()` runs from `main`.
5. **Codemagic**: `ios-testflight` rewritten (manual, env-var credentials, push-profile check, upload). `test/codemagic_config_test.dart` updated.
6. **Tests/labs**: `server/tests/test_apns_provider.py`, `test/method_channel_push_test.dart`, `test/push_registration_service_test.dart`, new widget cases; systemd lab scenario N with `tool/vps_lab/fake_apns.py` and `apns_probe.py`; lab timing fix in scenario F/G.
7. **Docs**: `docs/03-stages/H2_APNS_TESTFLIGHT.md`, ADR-021, PUSH_DEPLOYMENT (2a), VPS_DEPLOYMENT (7), this file, CURRENT_STAGE, CURRENT_CONTEXT, SESSION_LOG.

## H2 review (2026-12-13)

- Identifier `com.forjaloop.agentdeck` consistent; old `com.agentdeck.app` only in historical docs and the v1 migration fixture.
- Fixed: `configure-apns.sh` now restores and verifies the previous config **and key** on any unfinished exit (lab: 112/112; previous script: 8 failures); relay claims an event atomically before delivery (concurrency test failed before: 2 APNs calls; passes after) and releases the claim if delivery crashes before sending.
- Hardened `ios-testflight`: `printenv` instead of bash-only `${!v}`; export options at `$HOME/export_options.plist`.
- Owner to confirm: old App Store Connect `.p8` revoked; Codemagic uses the new key's ID and `.p8`; Push enabled on the App ID; export-compliance answer.

## Validation Results (executed 2026-12-08)

- flutter analyze 0 issues; flutter test 259/259; dart format PASS; push lab A–Q PASS; git diff --check PASS
- Python 112 PASS (WSL 0 skips; Windows PowerShell 5 skips: POSIX-only and no `openssl` on that PATH)
- systemd lab 105/105 (container and image removed)
- Not run: Swift compile, signing, TestFlight, real APNs, iPhone

## Environment note

Docker Desktop was started again for the lab; it auto-started the `news-*` containers of another project, which were not touched.

## Pending / Next Step (owner)

Follow "Pending signing and delivery steps" in `docs/03-stages/H2_APNS_TESTFLIGHT.md`: Apple Developer Program → App ID with Push → APNs key (.p8) → App Store Connect app + API key → certificate key → Codemagic `app_store_credentials` group → run `ios-unsigned-validation` (first Swift compile) → run `ios-testflight` → install via TestFlight → upgrade the VPS and run `configure-apns.sh` → pair → `apns send-test` → **real alert on the iPhone** (final acceptance).

H2 and the earlier mobile beta rounds are committed (`a52ce4d`, `b4a36a0`, `69492ce`). Both H4 rounds (panel and sync, then deployment and acceptance) are in one commit, and the Windows build with its terminal fixes in the next one (2026-12-21). Both commits were pushed on 2026-12-21 (`e5700f7`, `47eb591`). The prompt copilot round (ADR-026) was committed on 2026-12-23.


Desarrollo, device transfer and theme (2026-12-23; ADR-027, ADR-028). Code:

- `lib/features/transfer/`: models with strict validation, crypto (16-character Crockford code, scrypt N = 2^15, AES-256-GCM through pointycastle, now a direct dependency), the service (collect, seal, open, plan, apply, server mailbox in `~/.agentdeck/transfer/`) and the Send and Receive pages, opened from Settings.
- `lib/features/development/`: the question parser, the models, `DevelopmentService` (a Python program on stdin, `list` and `observe`, the answer with re-read, arrows, verify and Enter, and stop with Escape), `DevelopmentSession` (2.5 s polling while visible, copilot once per finished Claude Code turn), and the tab and live-view pages.
- The copilot carries up to three `[PROMPT: title]` options. `EditPromptDialog` is public.
- `lib/app/agentdeck_theme.dart` holds the dark warm theme. The navigation is Desarrollo, Home, Servers, Projects and Settings, with Agents behind Desarrollo's button.

How the owner sets up the iPhone after installing the TestFlight build:
1. On Windows, Settings › «Pasar configuración a otro dispositivo», then «Preparar paquete». With the VPS connected, «Dejarlo en <servidor>»; otherwise «Copiar paquete». The code shows only on that screen.
2. On the iPhone, Desarrollo › «Recibir configuración» (also in Settings): «Buscarlo en <servidor>» if the iPhone can already connect, or «Pegar paquete», then the code, «Abrir» and «Importar».
3. In Desarrollo, «Conectar», then tap the `forja-back` agent.

Facts verified on the VPS (2026-12-23):
- The owner's two Claude sessions report `idle` and have no conversation file yet, since there was no first message.
- In the session files, `pid`, `status`, `statusUpdatedAt`, `tmux`, `sessionId` and `cwd` are present.
- Before the trust prompt is answered, the session file does not exist yet, so the list shows such a session without a status.
- The live probe left nothing behind: folder, trust entry, conversation folder and session file are all gone.

Known gaps:
- Desarrollo connects only on a tap.
- A host key the iPhone has never seen must be approved once in Servers; the transfer brings verified keys.
- Proposals are automatic only for Claude Code.
- The parser covers Claude Code's and Codex's current layouts; anything else falls back to the screen and the terminal.
- `askAssistant` still calls `/usr/local/bin/agentdeck-ai`, which is only in `~/.local/bin` on the VPS (from the previous round).

Codemagic build 6 (`ios-testflight`, branch `codex/agentdeck-mobile-beta` at `bb9763f`, started manually by the owner) failed at step 5 of `tool/ci_verify.sh`. Flutter's 434 tests passed there; one of the 171 Python tests failed. `test_revocations_survive_a_crash_during_a_write` stages a crash in the middle of a write by shrinking SQLite's page cache so that an uncommitted update spills pages into the database file. Its setup check showed that the macOS machine's SQLite kept those pages in memory, so the crash could not be staged. The panel only runs on Linux. The test now calls `skipTest` with that reason when staging fails, and still runs on Windows (verified, 171 OK) and Linux. A local run with the spill neutralized confirmed the skip path. The push lab and `tool/ci_verify.sh` have not changed since the last green Codemagic build (`b4a36a0`). The panel's server code since then only adds files. The tag `ios-beta-2026-12-23` stays on `bb9763f`, since moving a pushed tag would rewrite it; the owner starts the next run manually on the branch.

Forja section (2026-12-24, branch `forja`; ADR-029). Code in `lib/features/forja/`; the API is documented in `forja-back/docs/API.md`. It needs the Forja version that returns `revertedAt` in tasks; with an older one it works, but the task does not show that it was reverted.

To repeat the end-to-end check, start a throwaway Forja with its own data folder and run `test/forja_e2e_test.dart` with the variables in its header. Through Forja's web server the host must be `localhost`, since that server does not pass API calls made to `127.0.0.1`.

Pending for the iPhone:
1. Connect Forja to Tailscale (steps in `forja-back/docs/SERVER.md`), which gives the address.
2. In Forja's web, Ajustes › Acceso para otras apps, create a token that can make changes.
3. Build with Codemagic `ios-testflight` on the branch `forja`, started by hand or with a new `ios-beta-*` tag. App Store Connect asks about encryption after the upload, because `ITSAppUsesNonExemptEncryption` is still the owner's decision.
4. On the iPhone, with Tailscale connected: Settings › Forja, address and token, Guardar y probar.
5. Give a task, lock the phone during it, come back and check that the log caught up. Then stop another one, review changes and revert.

Added on 2026-12-24 (ADR-030): sites inside the app, alerts when an agent finishes or fails, and clearer failures. It needs the Forja version with `POST /projects/:id/sites/:target/view` and `POST /agentdeck/test`. Version 0.2.0.

Alerts need one step on the server, with Apple's push key (`.p8`, its Key ID and the Team ID): `sudo bash deploy/vps/activar-avisos.sh`. The installed relay is still `0120dcc`, which does not contact Apple; the script installs the checkout's version, configures the key and prints a pairing code. Then, on the iPhone: Settings › Push Notifications (endpoint, code, Enable Notifications) and Settings › Forja › Probar un aviso. The script was tried only with stand-ins for root, systemd and Apple.

Check on the iPhone: a site opens and reloads, a link to elsewhere is not followed, the alert arrives with the app closed, and a tap opens the task.

Also on 2026-12-24, the Forja screens were made easier to use. Shared pieces are in `forja_widgets.dart`: `ForjaStatusHeader` and `ForjaStatusBadge` (state by colour), `ForjaIdeas` and `forjaMainButton`. A new project passes its first request to `ForjaProjectPage(request:)`, which sends it and opens the task; if sending fails, the text stays in the form.
