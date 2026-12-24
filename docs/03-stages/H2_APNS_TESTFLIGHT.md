# Stage H2 — Real APNs and TestFlight preparation

Date: 2026-12-08. Branch `h1-1-relay-pairing`, base commit `0120dcc`. Decision: ADR-021.

## Recorded result from the previous stage (owner-reported)

H1.2 is **deployed and validated** on `relay.forjaloop.com` at commit `0120dcc`. Event `evt_srv_srv2253550_c5f27d09` was verified both in the Companion journal and in the relay database. Not re-checked from this machine; the live VPS was not touched in this stage.

## Goal and final acceptance

Replace the simulated APNs success with real delivery and give the iOS app native permission, registration and token renewal, ready for a TestFlight build. **Final acceptance: a real alert received on an iPhone.** That needs Apple credentials and a signed build, so it is **not done** here; see "Pending signing and delivery steps".

## Relay: real APNs (`server/push_relay/`)

Before: `ApnsPushProvider.send_push` returned `200` without contacting Apple, and `JwtTokenManager` silently signed with a SHA-256 placeholder when the key or `cryptography` was missing.

Now:

- **HTTP/2 via `curl`** (Ubuntu 24.04: curl 8.5 + nghttp2). Python's standard library has no HTTP/2 client and the relay keeps zero pip dependencies. The bearer token and payload reach curl through **stdin** (`curl --config -`), never argv. A response that is not HTTP/2 is a failure (`HTTP2Required`). Only `https`, no redirects, 5 s connect / 10 s total timeouts.
- **ES256 provider token via `openssl`**, no fallback: missing/unreadable/non-P-256 key raises. Header `{alg: ES256, kid}`, claims `{iss: teamId, iat}`; cached 50 min; a forced refresh (after `ExpiredProviderToken`) is ignored while the token is younger than 20 min (Apple's refresh limit). Thread-safe.
- **Environment per device**: `sandbox` → `api.sandbox.push.apple.com`, `production` → `api.push.apple.com`, restricted to `apns.environments` in the config (default `["production"]`; legacy `apns.environment` still read).
- **Validation**: with APNs enabled, `POST /v1/devices/register` rejects a different bundle ID (`bundle_mismatch`), an environment not enabled (`environment_not_allowed`) and non-hex tokens (`invalid_device_token`). Payloads over 4096 bytes are not sent. Collapse IDs over 64 bytes are hashed.
- **Apple's answer**: `200` + `apns-id` → delivered. `410 Unregistered/ExpiredToken`, `400 BadDeviceToken`, `400 DeviceTokenNotForTopic` → token deactivated. Other 4xx (e.g. `BadTopic`, `InvalidProviderToken`, `TopicDisallowed`, `PayloadTooLarge`) → failure logged, no retry, token kept. `403 ExpiredProviderToken` → new token, one retry. `429/500/503` and network errors → one retry after 1 s, then reported.
- **Fail closed at start**: with `apns.enabled`, `run` exits 2 unless team/key IDs, bundle ID, environments, key file (not group/other-readable), P-256 key, ES256 signing and curl HTTP/2 (≥ 7.83) all check out.
- **Admin CLI**: `agentdeck-push-relay apns check` (offline validation) and `apns send-test --installation-id <id>` (one real alert to that installation's device — the manual end-to-end check).
- **VPS tooling**: `deploy/vps/configure-apns.sh` installs the `.p8` as `/etc/agentdeck/secrets/AuthKey.p8` (`agentdeck-relay 0400`, directory `root:agentdeck-relay 0750`), writes the `apns` block, verifies offline as the relay user, restarts, checks `apnsConfigured`, and restores the previous config on any failure. `provision.sh` now also requires `openssl`; `healthcheck.sh` checks `apnsConfigured` when APNs is enabled.

Apple reference used: the APNs provider API (hosts, HTTP/2, headers, 4 KB alert payload, status/reason table, 20–60 min token rule). The Apple pages could not be fetched in this session (title-only responses), so these facts come from the established API, not from a fresh read.

Known limitation (unchanged design): a companion event is marked processed even if delivery failed after the retry, so a later outbox retry is deduplicated and not re-sent.

## iOS app

- **Native bridge** in `ios/Runner/AppDelegate.swift` (`AgentDeckPushBridge`, channel `agentdeck/push`): permission (`alert`, `sound`, `badge`), `registerForRemoteNotifications`, token delivery and rotation (`onToken`), registration errors, foreground banners, taps (live and cold start), and `getAppInfo` (bundle ID, version, APNs environment read from `embedded.mobileprovision`; none in TestFlight/App Store builds → `production`). Kept in the existing `AppDelegate.swift`, so no Swift file had to be added to the Xcode project.
- **Dart**: `MethodChannelPushNotificationService` (iOS) replaces the unavailable placeholder on iOS; every platform failure degrades to unknown/null. `PushRegistrationService` registers the token with the relay through the existing HTTPS pairing (Keychain token, origin-bound) at launch, on every rotation, after pairing, after permission is granted, and when the privacy mode changes; calls are serialized.
- **Entitlements**: `Runner.entitlements` (`aps-environment=development`) for Debug/Profile, `RunnerRelease.entitlements` (`production`) for Release, set per configuration with `CODE_SIGN_ENTITLEMENTS`.
- **Privacy manifest**: `PrivacyInfo.xcprivacy` is now in the Runner target's resources (it existed but was not bundled — audit finding).
- **No `UIBackgroundModes`**: visible alerts need none; silent pushes stay undecided (ADR-019).

The Xcode project was edited without Xcode; `project.pbxproj` was checked with an OpenStep plist parser (64 objects, every ID resolves). **Swift has not been compiled yet** — the Codemagic unsigned workflow is the first compiler.

## Codemagic `ios-testflight`

Manual start only. Credentials come from the Codemagic variable group `app_store_credentials` as environment variables (`api_key`/`key_id`/`issuer_id` publishing form; no `integrations:` block, so the YAML stays valid without them). Steps: check inputs without printing them → quality gates → keychain → `app-store-connect fetch-signing-files --type IOS_APP_STORE --create` → certificates → `xcode-project use-profiles` → **fail unless the App Store profile has `aps-environment=production`** → `flutter build ipa --release --export-options-plist="$HOME/export_options.plist"` → upload to App Store Connect (`submit_to_testflight: false`: internal testers, no beta review).

## Validation executed (2026-12-08)

- Python relay tests: 112 on Windows (2 POSIX-only skips) and on Linux (WSL) — including ES256 tokens signed by real OpenSSL and verified with the public key, the provider against a scripted curl (request shape, secrets not on argv, every status/reason path, retries, refresh, payload limit, environment routing), relay HTTP integration (registration validation, token deactivation), fail-closed startup.
- systemd lab (Ubuntu 24.04, systemd 255, Caddy 2.6.2): **105 passed, 0 failed**. New scenario N: `configure-apns.sh` rejects a broken key and restores the config byte-identically; with a valid P-256 key it enables APNs (key `0400`, live `apnsConfigured: true`, `apns check` as `agentdeck-relay`); registration through Caddy is validated (production hex → 200; sandbox, other bundle, non-hex → 400); the **real provider runs as `agentdeck-relay` under the relay unit's sandbox** (`systemd-run`) against a fake APNs behind a second Caddy speaking HTTP/2: 200 with `apns-id`, 410 and 400 deactivate, `ExpiredProviderToken` refreshed and delivered on attempt 2, 503 retried once; the fake APNs verified all 7 JWTs (ES256) with the lab public key and saw the right topic, push type, priority, collapse ID and an intact payload. A lab race in scenario G (fixed 3 s wait vs. the Companion's silent baseline scan under `CPUQuota=10%`) failed once and was fixed by waiting for the service to run several scan cycles.
- Flutter/Dart: see `CURRENT_STAGE.md` for the executed numbers (analyze, tests incl. the native channel contract and token renewal, push lab, diff check).

Not validated: Swift compilation, signing, TestFlight upload, real Apple APNs, a physical iPhone.

## Pending signing and delivery steps (owner, in order)

Status 2026-12-13: steps 1, 2 (identifier `com.forjaloop.agentdeck`; Push capability still to confirm), 4, 5 and 7 are done by the owner; see the review below.

1. **Apple Developer Program** membership (paid) for the team that will own the app.
2. **App ID** `com.forjaloop.agentdeck` (developer.apple.com → Identifiers) with **Push Notifications** enabled. If the bundle ID is taken, choose another and change it in `codemagic.yaml` (`BUNDLE_ID`), the Xcode project (`PRODUCT_BUNDLE_IDENTIFIER`) and the relay (`--bundle-id`).
3. **APNs Auth Key** (Keys → +, Apple Push Notifications service): download `AuthKey_<KEYID>.p8` once; note the Key ID and the Team ID. Keep it out of the repository.
4. **App Store Connect app record** for the bundle ID (name, SKU, primary language).
5. **App Store Connect API key** (Users and Access → Integrations, role App Manager): Issuer ID, Key ID, `.p8`.
6. **Distribution certificate key**: `ssh-keygen -t rsa -b 2048 -m PEM -f agentdeck_cert_key -q -N ""` (local only).
7. **Codemagic** → app → Environment variables → group `app_store_credentials` (mark each **Secure**): `APP_STORE_CONNECT_ISSUER_ID`, `APP_STORE_CONNECT_KEY_IDENTIFIER`, `APP_STORE_CONNECT_PRIVATE_KEY` (contents of the API key `.p8`), `CERTIFICATE_PRIVATE_KEY` (contents of `agentdeck_cert_key`).
8. Push this branch and run **`ios-unsigned-validation`** first (first Swift compile of the push bridge). Fix anything it reports.
9. Run **`ios-testflight`** manually. It stops early if inputs are missing or the profile lacks push.
10. App Store Connect → TestFlight: add yourself as an internal tester; install the build on the iPhone with the TestFlight app.
11. **VPS** (when you choose to change it; since 2026-12-24 `sudo bash deploy/vps/activar-avisos.sh` does this step and prints the code for step 12): build a release from the new commit, `sudo /tmp/ad/deploy/vps/provision.sh ...` (adds `openssl`, installs `configure-apns.sh`), `install-release.sh`, then `scp` the APNs `.p8` to the server and run `sudo /opt/agentdeck/tooling/configure-apns.sh --key-file … --key-id … --team-id … --bundle-id com.forjaloop.agentdeck --environments production`; delete the copied key.
12. On the iPhone: Settings → Push Notifications → relay URL `https://relay.forjaloop.com` → Pair with code (`sudo -u agentdeck-relay agentdeck-push-relay pairing create -c /etc/agentdeck/push-relay.json`) → Enable Notifications.
13. **Acceptance**: `sudo -u agentdeck-relay agentdeck-push-relay apns send-test -c /etc/agentdeck/push-relay.json --installation-id <id from 'installations list'>` must print `"ok": true` with an `apnsId`, and the alert must appear on the iPhone lock screen. Then make an agent wait for input and confirm the real Companion → relay → APNs alert.

## H2 review before Codemagic/TestFlight (2026-12-13)

State confirmed by the owner: branch `h1-1-relay-pairing`, last commit `0120dcc`; H1.2 deployed on `https://relay.forjaloop.com` with tmux → Companion → relay verified on the real VPS; H2 still local. Apple rejected `com.agentdeck.app`; **`com.forjaloop.agentdeck`** is registered in Apple Developer and the iOS app record "AgentDeck" exists in App Store Connect. Codemagic group `app_store_credentials` holds `APP_STORE_CONNECT_ISSUER_ID`, `APP_STORE_CONNECT_KEY_IDENTIFIER`, `APP_STORE_CONNECT_PRIVATE_KEY` and `CERTIFICATE_PRIVATE_KEY` as secrets (presence confirmed by screenshot; validity only provable by the signed workflow). The VPS APNs key is a different key from the App Store Connect API key.

### Identifier

`com.forjaloop.agentdeck` is used consistently in: Xcode (`PRODUCT_BUNDLE_IDENTIFIER` for Debug/Release/Profile; `com.forjaloop.agentdeck.RunnerTests` for tests), `codemagic.yaml` (`BUNDLE_ID`), the relay defaults and `server/push-relay.example.json` (APNs topic), Dart defaults and fakes, tests, labs and operational docs. Remaining `com.agentdeck.app` mentions are **historical**: `docs/03-stages/IOS_PHYSICAL_VALIDATION.md`, `docs/03-stages/RELEASE_READINESS_REVIEW.md`, `docs/06-research/APNS_RESEARCH.md`, `docs/06-research/CODEMAGIC_IOS_RESEARCH.md` (earlier audits/research), and the v1 legacy-database fixture in `server/tests/test_push_relay_migration.py` (it models an old database on purpose).

### Findings

| # | Finding | Verdict | Fix | Proof |
|---|---|---|---|---|
| 1 | `configure-apns.sh`: a failure after the new key was copied (config write, `chown`, …) exited through `set -e`; the EXIT trap only deleted the backup, so the previous key was lost and nothing was restored | **Confirmed defect** | EXIT trap restores config **and** key when the run did not reach a final state, verifies both byte-for-byte, restarts the relay if it had been restarted; INT/TERM go through the trap; new exit code 3 = restore not verified | systemd lab: a failing `python3` injected right after the key copy → exit 42, key and config byte-identical, key still `agentdeck-relay 0400`, restore reported verified, relay healthy with `apnsConfigured: true`. The same lab on the **previous** script: key not restored, and every later push failed signature verification (8 failures) |
| 2 | Relay deduplication was check-then-act: two requests for the same `eventId` in flight (Companion retry while a slow APNs delivery runs) both passed | **Confirmed defect** | `claim_event` atomically inserts the event (`ON CONFLICT DO NOTHING`) **before** delivery; only the claimer sends. If delivery raises before anything was sent, the claim is released so a retry can deliver | New test with a simulated APNs taking 1 s and two concurrent posts: failed before the fix (**APNs called 2×**), passes after (one push, one `deduplicated: true`). Second new test: an internal error before sending releases the claim and the retry delivers |
| 3 | `ios-testflight` input check used `${!v}` (bash-only indirect expansion); Codemagic's script shell could not be confirmed from the docs | Risk | `printenv "$v"` (portable, prints nothing) | YAML re-parsed |
| 4 | `--export-options-plist=/Users/builder/...` hard-coded | Docs alignment | `"$HOME/export_options.plist"`, the documented default of `xcode-project use-profiles` | YAML re-parsed, config test passes |

Checked against current documentation (Codemagic CLI `fetch-signing-files`, `use-profiles`, App Store Connect publishing): the four variable names are the ones the CLI reads; `--create` uses `CERTIFICATE_PRIVATE_KEY`; publishing with `api_key`/`key_id`/`issuer_id` from env vars is documented; `submit_to_testflight` only controls Beta App Review submission. Apple pages (aps-environment entitlement, internal testing, export compliance) returned title-only responses again, so those points rely on established Apple behaviour and are marked unverified.

### What blocks what

- **Unsigned build (`ios-unsigned-validation`)**: no static blocker found. Unproven until it runs: the first Swift compile of `AgentDeckPushBridge`, and the new Python tests on the macOS runner's `openssl` (LibreSSL).
- **TestFlight (`ios-testflight`)**: Push Notifications enabled on the App ID `com.forjaloop.agentdeck` (the workflow stops if the profile lacks `aps-environment=production`); the App Store Connect API key must have App Manager access; **export compliance**: `ITSAppUsesNonExemptEncryption` is not set, so App Store Connect will ask the encryption question before the build can be tested (owner/legal decision — the app uses SSH and HTTPS); Codemagic recommends uploading the very first build manually (recommendation, not a requirement); add yourself as internal tester.
- **APNs on the VPS**: deploy a release that contains this review's fixes (findings 1 and 2), re-run `provision.sh` (requires `openssl`, installs `configure-apns.sh`), create a separate **APNs** key (Keys → Apple Push Notifications service), run `configure-apns.sh --bundle-id com.forjaloop.agentdeck --environments production`. Devices registered earlier with the old bundle ID will be rejected/deactivated and must register again from the new app.

### Pending owner confirmations (security)

- An earlier App Store Connect `.p8` was visible in a screenshot: **confirm it is revoked** in App Store Connect (Users and Access → Integrations).
- **Confirm Codemagic uses the new key**: `APP_STORE_CONNECT_KEY_IDENTIFIER` and `APP_STORE_CONNECT_PRIVATE_KEY` must both belong to the new key (a mismatch fails at `fetch-signing-files`).
