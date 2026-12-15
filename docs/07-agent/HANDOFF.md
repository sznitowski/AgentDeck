# Handoff

## Private mobile beta

The owner opened the signed build 0.1.0 (3) on iPhone. The requested follow-up adds a setup guide, OpenAI over the current SSH connection, Codemagic beta tags and an opt-in production deployment workflow. See [H3 mobile beta](../03-stages/H3_MOBILE_PRIVATE_BETA.md) for account and server configuration. A real APNs notification still needs device verification.

Tab refresh fix: Projects and Agents reload when their tab becomes visible (`active` flag from `NavigationShell`), Projects re-reads servers before «+», and Agents follows the SSH connection, reuses an in-flight discovery and drops results for a previous server. Discovery belongs to the SSH connection that started it (`SshConnectionService.session`): a reconnect to the same server probes again, and the old probe stops sending commands and is discarded. Regression: `test/tab_refresh_test.dart`. Pending: walk Servers → Projects → Agents on a real iPhone.

Assistant errors: `agentdeck-ai` (version 2) returns allowlisted error codes and partial replies (`incomplete` + reason) without cutting text, makes one OpenAI request per send with no retry, and never prints the key, messages or provider error bodies. The app builds the request by bytes (`lib/features/assistant/assistant_protocol.dart`, limits shared with the script), omits the oldest exchanges when needed, warns before sending an oversized message and keeps the draft on failure. Not yet tried against the real OpenAI API or on an iPhone.

Assistant conversations and drafts are kept in memory per server profile (`AssistantSessions`, owned by `NavigationShell`), so leaving to reconnect in Servers restores them; another profile gets its own conversation; nothing is resent until the user taps Send. Regression: `test/assistant_reconnect_test.dart`.

SSH credentials (TestFlight 0.1.0 (4), b4a36a0): the server editor now has separate Password and Private key fields, so text typed for one method can no longer be saved as the other's credential; the passphrase is only sent with Private key, and changing method still requires a new credential. Private keys are decoded before opening the socket (`ssh_private_key.dart`): copy-and-paste whitespace is repaired, a passphrase stored for an unencrypted key is ignored, and public keys, incomplete or non-key text, unsupported formats, and missing or wrong passphrases raise `SshFailureKind.privateKey` with a `PrivateKeyIssue` and a specific message instead of `protocol` / `unsupportedAlgorithm`. A peer that is not SSH-2 reports `handshake`, and a silent one reports `timeout`. Saving rejects unusable keys. A local paramiko lab (not committed) verified password, OpenSSH, encrypted and PEM RSA keys with host-key verification and `whoami`. Regression: `test/ssh_private_key_test.dart` and `test/server_credential_fields_test.dart`. Still pending: retry on the iPhone against the VPS with both methods.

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

Nothing is committed; the working tree holds the H2 changes for review.
