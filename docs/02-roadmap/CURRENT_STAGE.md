# Current stage

**Private iPhone beta:** The owner confirmed AgentDeck opened on iPhone via TestFlight 0.1.0 (3) at `a52ce4d`. The signed Codemagic build passed the production push-profile check. Real APNs delivery is still a separate H2 acceptance check. The owner requested clearer setup, an OpenAI assistant and phone-driven releases. See [H3 mobile beta](../03-stages/H3_MOBILE_PRIVATE_BETA.md).

Milestone: **H2 — Real APNs and TestFlight preparation**
Status: **H2_IMPLEMENTED_LOCALLY_VERIFIED, reviewed 2026-12-13 — final acceptance (real alert on an iPhone) pending live APNs verification**.

Review 2026-12-13: bundle ID is now `com.forjaloop.agentdeck` everywhere operational (Apple rejected `com.agentdeck.app`); two confirmed defects fixed (configure-apns restore of key+config; atomic event claim against duplicate pushes) and two workflow hardenings; systemd lab 112/112; details in `docs/03-stages/H2_APNS_TESTFLIGHT.md` § H2 review.

iOS App ID: `com.forjaloop.agentdeck` registered in Apple Developer (owner screenshot). App Store Connect record, signing and installation are confirmed for 0.1.0 (3).

Previous: H1.2 **deployed and validated** on `relay.forjaloop.com` at commit `0120dcc`; event `evt_srv_srv2253550_c5f27d09` verified in the Companion journal and the relay database (owner-reported). The live VPS was not modified in H2.

Design, evidence and the ordered owner steps: `docs/03-stages/H2_APNS_TESTFLIGHT.md` (ADR-021).

Done:
- Relay: real APNs over HTTP/2 (`curl`), ES256 provider token (`openssl`, no fallback), per-device environment, bundle/token/environment validation at registration, Apple response handling (deactivate on Unregistered/ExpiredToken/BadDeviceToken/DeviceTokenNotForTopic, refresh on ExpiredProviderToken, one retry for transient errors), fail-closed startup, `apns check` / `apns send-test` CLI, `deploy/vps/configure-apns.sh` with rollback.
- iOS: native bridge in `AppDelegate.swift` (permission, registration, token rotation, foreground banners, taps, APNs environment), Dart `MethodChannelPushNotificationService` + `PushRegistrationService` (launch, rotation, pairing, permission, privacy changes; reuses the HTTPS pairing and Keychain token), per-configuration entitlements (Release = production), `PrivacyInfo.xcprivacy` now bundled. No `UIBackgroundModes`.
- Codemagic `ios-testflight`: manual, env-var App Store Connect credentials, push-profile check, signed IPA, upload for internal TestFlight.

Executed validation (2026-12-08):
- `dart format --set-exit-if-changed`: PASS; `flutter analyze`: PASS (0 issues); `flutter test`: **259/259 PASS**
- Python relay tests: **112** PASS on Linux/WSL (0 skips) and in Git Bash on Windows; under PowerShell on Windows 112 OK with 5 skips (2 POSIX-only + 3 that need `openssl`, absent from that PATH)
- `dart run tool/push_lab.dart`: PASS (A–Q)
- systemd lab: **105 passed, 0 failed** (new scenario N: real provider in the relay sandbox, HTTP/2 to a fake APNs behind Caddy, ES256 verified, configure-apns with rollback)
- `git diff --check`: PASS
- `project.pbxproj`: parsed with an OpenStep plist parser, all 64 IDs resolve

Not validated: Swift compilation (first compile = Codemagic `ios-unsigned-validation`), signing, TestFlight upload, real Apple APNs, physical iPhone. Docker labs other than the systemd lab: not re-run.
