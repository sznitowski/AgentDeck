# Handoff

## Private mobile beta

The owner opened the signed build 0.1.0 (3) on iPhone. The requested follow-up adds a setup guide, OpenAI over the current SSH connection, Codemagic beta tags and an opt-in production deployment workflow. See [H3 mobile beta](../03-stages/H3_MOBILE_PRIVATE_BETA.md) for account and server configuration. A real APNs notification still needs device verification.

Tab refresh fix: Projects and Agents reload when their tab becomes visible (`active` flag from `NavigationShell`), Projects re-reads servers before «+», and Agents follows the SSH connection, reuses an in-flight discovery and drops results for a previous server. Discovery belongs to the SSH connection that started it (`SshConnectionService.session`): a reconnect to the same server probes again, and the old probe stops sending commands and is discarded. Regression: `test/tab_refresh_test.dart`. Pending: walk Servers → Projects → Agents on a real iPhone.

Assistant errors: `agentdeck-ai` (version 2) returns allowlisted error codes and partial replies (`incomplete` + reason) without cutting text, makes one OpenAI request per send with no retry, and never prints the key, messages or provider error bodies. The app builds the request by bytes (`lib/features/assistant/assistant_protocol.dart`, limits shared with the script), omits the oldest exchanges when needed, warns before sending an oversized message and keeps the draft on failure. Not yet tried against the real OpenAI API or on an iPhone.

Assistant conversations and drafts are kept in memory per server profile (`AssistantSessions`, owned by `NavigationShell`), so leaving to reconnect in Servers restores them; another profile gets its own conversation; nothing is resent until the user taps Send. Regression: `test/assistant_reconnect_test.dart`.

SSH credentials (TestFlight 0.1.0 (4), b4a36a0): the server editor now has separate Password and Private key fields, so text typed for one method can no longer be saved as the other's credential; the passphrase is only sent with Private key, and changing method still requires a new credential. Private keys are decoded before opening the socket (`ssh_private_key.dart`): copy-and-paste whitespace is repaired, a passphrase stored for an unencrypted key is ignored, and public keys, incomplete or non-key text, unsupported formats, and missing or wrong passphrases raise `SshFailureKind.privateKey` with a `PrivateKeyIssue` and a specific message instead of `protocol` / `unsupportedAlgorithm`. A peer that is not SSH-2 reports `handshake`, and a silent one reports `timeout`. Saving rejects unusable keys. A local paramiko lab (not committed) verified password, OpenSSH, encrypted and PEM RSA keys with host-key verification and `whoami`. Regression: `test/ssh_private_key_test.dart` and `test/server_credential_fields_test.dart`. Still pending: retry on the iPhone against the VPS with both methods.

Web panel and device pairing (H4, 2026-12-15, committed on `codex/agentdeck-mobile-beta` over `69492ce` on 2026-12-21): `server/agentdeck_panel` (Python stdlib + SQLite, loopback, owner login, CRUD, JSON import with preview, pairing codes, devices, `/api/v1/sync/snapshot`) and `lib/features/panel_sync` (Settings › Panel web: pair, preview, associate or import, apply, unlink). Imported servers show «Falta configurar acceso SSH» in Servers until a credential is added; sync never touches credentials, host trust, tmux or agent state. Local run instructions, API, conflict/deletion rules, deployment gaps and the next-stage proposal (agent tasks from the panel) are in [H4 panel sync](../03-stages/H4_PANEL_SYNC.md); decision ADR-022. Pending: `ios-unsigned-validation`, an HTTPS panel deployment and an iPhone run.

Panel deployment (H4 second round, 2026-12-15, in the same commit): the panel is an optional part of the server release and `deploy/vps/` (`provision.sh --panel-domain`, `--panel-allow`, `--no-panel`; `panel-set-password.sh`, `panel-backup.sh` + daily timer, `panel-restore.sh`; `install-release.sh` backs up with the new release's CLI and refuses a release that cannot read the database). Access is tailnet-only through Caddy (ADR-023). Operator steps: [H4 panel deployment](../03-stages/H4_PANEL_DEPLOYMENT.md); iPhone acceptance (pair, import 1 server + 2 projects, repeat, update an existing profile keeping its SSH access, connect afterwards): [H4 TestFlight acceptance](../03-stages/H4_TESTFLIGHT_ACCEPTANCE.md). Found and fixed during the round: (1) two lab races, not product defects: after a restart the panel needs 1–2 s to listen and Caddy answers 502 meanwhile, and right after `systemctl start` the forked child is still root while systemd sets up the sandbox (the health check already retried; the lab now waits for it before those checks); (2) a leftover SQLite rollback journal made the live database unreadable in read-only mode, so a restore did not carry revocations, and the journal could end up next to another database; (3) the restore summary was read after the swap, so a late error reported "current database kept" after replacing it; (4) the panel answered 413 (or 401) without reading a rejected body, so the OS reset the connection and the client could lose the response (intermittent `test_oversized_import_is_rejected`: 2 of 40 runs before, 0 of 80 after; a new deterministic test failed 3 of 3 before). Validation: systemd lab 215/215, Python 171 (Windows and Ubuntu 24.04), flutter analyze 0, flutter test 319 passed + 1 opt-in skipped, panel e2e passed; the `tool/ci_verify.sh` steps also ran locally as Codemagic runs them (Python 171 OK from the repository root, push lab A–Q PASS). Not run: Codemagic, the VPS, the iPhone. WSL's Ubuntu stopped answering (`Wsl/Service/WSAETIMEDOUT`) during the round; it was not restarted because `wsl --shutdown` would also stop Docker Desktop and the other project's `news-*` containers.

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

H2 and the earlier mobile beta rounds are committed (`a52ce4d`, `b4a36a0`, `69492ce`). Both H4 rounds (panel and sync, then deployment and acceptance) are committed (2026-12-21).
