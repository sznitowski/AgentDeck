# Architecture decisions

## ADR-001 — Flutter as primary client framework
Status: Accepted

Context: iPhone is first, iPad and other clients may follow.
Decision: Use Flutter/Dart for the client shell and domain model; add native iOS integration where required.
Consequences: iOS must be tested on macOS/Xcode and a real device. Flutter compatibility does not imply background SSH continuity.
Alternatives considered: Swift-only client, Android-first adaptation.

## ADR-002 — Independent iOS-first product
Status: Accepted

Context: KAMMEL targets Android/Linux and uses Android-specific background behavior.
Decision: Build AgentDeck independently and inspect KAMMEL only as an external reference. Reuse of a specific file needs user approval and provenance.
Consequences: More initial work, less inherited platform debt.
Alternatives considered: full fork, progressive clone, wholesale port.

## ADR-003 — Remote continuity via tmux
Status: Accepted as architectural direction; implementation pending M3

Context: iOS may suspend SSH while a Linux process continues.
Decision: Model mobile connection, remote session, remote process, and agent execution separately. Reconnect and reattach tmux rather than promise a permanent socket.
Consequences: Session discovery and reconciliation are required.
Alternatives considered: relying on a permanent iOS socket.

## ADR-004 — Transport abstraction
Status: Accepted

Context: SSH library choice is not validated on iOS.
Decision: Keep transport interfaces independent of dartssh2. Choose implementation in M1 after license, maintenance, security, and iOS review.
Consequences: Small interface cost now, replaceable adapter later.
Alternatives considered: expose dartssh2 throughout UI and domain.

## ADR-005 — Keychain-backed credentials
Status: Accepted as requirement; implementation pending M1

Context: Server credentials are sensitive.
Decision: Keep secrets behind SecureCredentialStore and use iOS Keychain in the iOS adapter. Store only references in profiles.
Consequences: No credential persistence in M0; device behavior needs macOS validation.
Alternatives considered: preferences or JSON storage, rejected.

## ADR-006 — Structured agent providers
Status: Accepted as interface direction; implementation pending M5

Context: Multiple CLIs have different capabilities and output formats.
Decision: Keep provider identity/capabilities and execution state separate from connection state; do not promise certainty from terminal text alone.
Consequences: M5 will define observation confidence and reconciliation.
Alternatives considered: one UI parser for all agents.

## ADR-007 — Official dartssh2 for SSH transport

Status: Accepted for M1 core, pending iOS device validation

Context: AgentDeck needs password/private-key SSH, strict host identity, future SFTP and PTY, and a replaceable transport. KAMMEL used a patched older dartssh2. Current upstream 4.1.0 exposes OpenSSH SHA256 host fingerprints and fixes the documented channel stall.

Decision: Pin dartssh2 4.1.0 (MIT) as an infrastructure dependency. Always supply onVerifyHostKey; never disable verification. Resolve credentials through SecureCredentialStore, keep SSHClient inside the adapter, and set TCP, handshake, and authentication timeouts. Do not copy KAMMEL's fork.

Consequences: Native iOS behavior and secure persistent stores remain unvalidated. Key material must be obtained from Keychain in a future iOS adapter; test stores are TEST_ONLY. Upstream security changes require review before version upgrades.

Alternatives considered: ssh2 2.2.3 (older native wrappers and key-format limitations), experimental ssh_core, or a custom SSH implementation (unnecessary cryptographic risk).

## ADR-008 — Platform secure credentials

Status: Accepted for M1.5 core; iOS security validation pending.

Context: SSH passwords, private keys and passphrases must persist without entering serializable profiles or plaintext application files. Windows is the development host; iOS is the target. `flutter_secure_storage` 11.2.0 is maintained and lists iOS and Windows support.

Decision: Pin `flutter_secure_storage` 11.2.0 (BSD-3-Clause) behind `SecureCredentialStore` and a small string backend. Use KeychainAccessibility.unlocked_this_device with synchronization disabled on iOS. Keep opaque references in profiles. Never use SharedPreferences or JSON for secrets.

Consequences: The adapter is implemented, but Keychain entitlements, device lock, backup/restore, reinstall and OS-level persistence have not been validated. Base64 is only a byte/string conversion, not encryption. Key material remains in Dart memory during authentication. The iOS runner will need Keychain capability/entitlement review, followed by a real read/write/restart test.

Alternatives: custom native Keychain bridge (more maintenance and platform work), plaintext preferences/files (rejected), experimental storage packages (unnecessary risk).

## ADR-009 — Versioned files for profile and host trust

Status: Accepted for M1.5 core; platform file protection and restore behavior pending.

Context: Profile metadata and host fingerprints are non-secret but operationally critical; loss or silent replacement of trust can cause unsafe prompts. `shared_preferences` explicitly does not guarantee a write is on disk when its API returns.

Decision: Pin `path_provider` 2.1.6 (BSD-3-Clause) to locate app-support storage. Use separate schema-versioned JSON files behind `ServerProfileRepository` and `KnownHostRepository`. Serialize writes, flush a temporary file, keep a backup during replacement, and fail closed on invalid data. Do not put all metadata into Keychain or add a database for this small dataset.

Consequences: Files are not encrypted by AgentDeck; OS sandbox and file protection, backup/restore and local tampering require device review. Format upgrades must add explicit migrations rather than silently resetting data. Multiple processes/isolates writing the same files are not supported. If data changes outside the app while running, restart/reload is required.

Alternatives: SharedPreferences (rejected for critical trust durability), SQLite/Isar/Hive (unnecessary schema and package weight at this scale), one combined file (unnecessary coupling between profiles and trust).

## ADR-010 — Official xterm terminal emulator for M2

Status: Accepted for M2 core; iOS device validation pending.

Context: AgentDeck needs a VT/ANSI renderer, bounded scrollback, text selection and mobile keyboard input without coupling SSH or application logic to a widget. KAMMEL uses a modified copy of xterm 4 for keyboard suggestions and inline image paste; neither patch is needed for M2.

Decision: Pin `xterm` 4.0.0 (MIT) without overrides. Keep `xterm.Terminal` and `TerminalView` in presentation. `TerminalController` consumes the domain `TerminalSession`, and `DartSshTransport` alone opens the SSH PTY. Use a 2000-line scrollback limit and explicit clipboard paste.

Consequences: The original package is no longer actively maintained. iOS soft/hardware keyboard, touch selection, paste, rotation and lifecycle require real-device validation. A maintained MIT successor may be chosen after evidence. No KAMMEL code was copied.

Alternatives: `xterm2` 5.2.0 (MIT, newer maintained fork), `terminal_view` 0.2.0 (MIT, young mobile fork), `xterm3` 6.3.0 (AGPL obligations), custom emulator (unnecessary parser and security work). See TERMINAL_RESEARCH.md.

## ADR-011 — Pure SFTP & Remote Files Architecture

Status: Accepted for M4 core; iOS document picker and share sheet pending.

Context: AgentDeck requires remote directory browsing, file metadata inspection, streaming download/upload, basic text viewing/editing, directory creation, renaming, and safe deletion. Executing shell commands (`cat`, `rm`, `mv`, `mkdir`, `scp`) introduces severe command injection risks and depends on host binaries.

Decision: Implement remote file management entirely via the SFTP subsystem of `dartssh2` 4.1.0 without invoking any remote shell commands or sudo escalation. Isolate SFTP infrastructure behind `RemoteFileSystem` and `RemoteFileService`. Centralize all remote path manipulation in POSIX-only `PosixPath`. Enforce atomic writes via temporary file upload and SFTP rename. Enforce production safety badges and explicit path confirmations for destructive actions.

Consequences: SFTP subsystem must be available on the remote SSH server (internal-sftp or sftp-server). Operations are strictly bounded by user permissions without sudo. Native iOS document picker, share sheet, and app sandbox interactions are deferred to iOS platform validation.

Alternatives considered: Shell commands over PTY/SSH exec (rejected for command injection vulnerabilities and inconsistent output parsing), SCP protocol (deprecated and legacy), custom file daemon (rejected to avoid remote agent requirements).

## ADR-012 — Remote Agent Orchestration Architecture

Status: Accepted for M5 core; push notifications and iOS background lifecycle pending.

Context: AgentDeck manages CLI agents (`codex`, `claude`, `opencode`, `agy`, generic CLI) executing on remote Linux servers. The mobile device may disconnect at any time, and agents must persist independently without local LLM execution, credential exposure, or automatic destructive action.

Decision:
1. Run all remote agents inside managed tmux sessions named `ad_agent_<provider>_<project>_<nonce>`.
2. Decouple `AgentExecutionState` (`idle`, `starting`, `running`, `waitingUser`, `finished`, `failed`, `unknown`), `ConnectionState` (SSH), `TmuxSessionState`, and `TerminalState`.
3. Enforce strict shell injection protections in `AgentCommandSafety` (safe binary paths, POSIX single-quote escaping, component sanitization).
4. Classify `WAITING_USER` from bounded recent terminal buffers (~15–30 lines) with ANSI stripping via decoupled `AgentOutputClassifier` instances.
5. Reconcile metadata with live tmux sessions (`list-panes`) on reconnect/refresh; mark missing sessions as `stale` rather than reporting false positive running states.
6. Persist only lightweight metadata without credentials, API tokens, or conversation transcripts.
7. Never perform automatic approvals or automated command execution.

Consequences: Agent state observation relies on process signals (`pane_dead`, `pane_dead_status`, `pane_current_command`) and text pattern heuristics rather than a structured daemon API. The user must attach via `TerminalPage` to respond to interactive prompts. Push notifications and background polling are deferred to iOS platform validation.

Alternatives considered: Local LLM execution (rejected: mobile compute and thermal limits), remote agent companion daemon (deferred: introduces server installation prerequisites), automatic approval engine (rejected: unsafe for production and complex tasks).

## ADR-013 — Remote Git Operations Architecture

Status: Accepted for M6 core; iOS large diff gestures and clipboard integration pending.

Context: AgentDeck users and autonomous agents modify code repositories located on remote Linux servers. The mobile client needs structured visibility into branch, HEAD, staging status, unified diffs, and commit history with bounded, safe mutation capabilities (stage, unstage, commit) without exposing raw Git shell execution or capturing credentials.

Decision:
1. Execute remote Git commands via `git -C <workingDirectory> ...` over verified SSH transport without subshell creation or shell chaining (`&&`).
2. Strictly parse machine-readable outputs: `git status --porcelain=v2 --branch`, `git log --format` with ASCII Unit Separator (`\x1f`), and unified diffs.
3. Enforce option injection protection (`--`) for all path arguments in stage, unstage, and diff commands.
4. Detect sensitive files (`.env`, `*.key`, `*.pem`, `credentials*`) and alert the user before rendering diffs. Never persist diff text or logs.
5. Provide guarded staging (`git add -- <path>`), unstaging (`git restore --staged -- <path>`), and user-driven commit (`git commit -m <msg>`) with mandatory confirmation dialogues in production environments.
6. Explicitly defer remote push (`PUSH_DEFERRED`), automatic pull/rebase (`PULL_DEFERRED`), conflict auto-resolution (`CONFLICT_RESOLUTION_DEFERRED`), and submodule management (`SUBMODULE_MANAGEMENT_DEFERRED`). Block destructive commands (`reset --hard`, `clean -fd`, `checkout -- .`) from the structured UI.

Consequences: Git operations are strictly repo-local on the remote server. Network push/pull operations remain deferred until remote credential and branch policy controls are established in future milestones.

Alternatives considered: Local repository mirroring (rejected: excessive mobile bandwidth and storage consumption), arbitrary Git CLI execution from UI (rejected: unsafe and prone to injection), Git library / libgit2 native bindings (rejected: unnecessary complexity and native compilation overhead).

## ADR-014 — Linux Server Operations & Observability Architecture

Status: Accepted for M7 core; iOS background polling and push notifications pending.

Context: AgentDeck needs to observe remote Linux server resource health (CPU, memory, swap, disk, load average, uptime), inspect active processes, and discover/monitor systemd services without requiring root/sudo privileges, leaking process command-line secrets, or turning the mobile app into an unrestricted administrative shell.

Decision:
1. Adopt an Observation-First architecture: Read-only monitoring by default. State mutations (systemd service start/stop/restart) are guarded behind explicit confirmation dialogs and persistent `PRODUCTION` banners.
2. Rely on machine-readable kernel interfaces (`/proc/stat`, `/proc/meminfo`, `/proc/loadavg`, `/proc/uptime`), `/etc/os-release`, POSIX-standard `df -P -k`, and `systemctl show` property lists.
3. Protect process privacy by listing processes via executable name (`comm`) rather than full command-line arguments (`args`), preventing leakage of database passwords, API tokens, or secrets passed via CLI flags.
4. Calculate CPU usage from `/proc/stat` counter deltas across consecutive samples.
5. Dynamically detect host capabilities (`hasProcfs`, `hasSystemd`, `isAlpine`) via `ServerCapabilities`. Gracefully display capability notes on non-systemd hosts (e.g. Alpine Linux, OpenRC, Docker containers) without throwing fatal errors.
6. Strictly disallow automatic sudo escalation or sudo password storage. Operations lacking permissions fail gracefully with `ServerOperationFailureKind.permissionDenied`.

Consequences: Observability requires standard Linux procfs and POSIX utilities. Non-Linux servers are classified as `unsupportedPlatform`. Full journal logs and arbitrary process killing are deferred to future milestones.

Alternatives considered: Custom monitoring daemon (rejected: requires server-side installation prerequisites), raw `top`/`htop` screen scraping (rejected: locale-dependent, brittle, and terminal-control heavy), Webmin/Cockpit API integration (rejected: unnecessary third-party server dependency).

## ADR-015 — Project Workspace / Control Center Composition

Status: Accepted for M7.5; background push notifications pending.

Context: Prior to M7.5, AgentDeck possessed strong remote capabilities (SSH, Terminal, tmux, Files, Agents, Git, Server Operations) operated in relative isolation. Users managing a software project on a remote server had to navigate across separate screens to determine if a background agent needed attention, if files were modified, if merge conflicts existed, or if the server was experiencing resource pressure.

Decision:
1. Compose a unified `ProjectWorkspacePage` centered around `ProjectProfile`.
2. Introduce an ephemeral `ProjectWorkspaceSnapshot` and `ProjectWorkspaceCoordinator` that aggregate subsystem summaries without duplicating underlying state or maintaining parallel polling daemons.
3. Establish an Actionable Priority Hierarchy: Events requiring immediate human intervention (`WAITING_USER` agent status, Git merge conflicts, SSH disconnection, failed jobs) are prominently rendered at the top of the mobile interface.
4. Enforce Partial Failure Isolation: Subsystem queries run concurrently with isolated error handling; an unconfigured Git repository or non-systemd server does not crash or invalidate the rest of the workspace snapshot.
5. Provide contextual navigation to existing subsystem views (`TerminalPage`, `RemoteFilesPage`, `ProjectGitPage`, `ServerOperationsPage`) preserving project context.

Consequences: The mobile workspace functions as an integrated control surface. Each underlying service remains the single source of truth for its domain. Background push alerts remain deferred to M8.

Alternatives considered: Heavyweight monolithic project daemon (rejected: violates zero-server-install principle), tightly coupled mega-service (rejected: degrades modularity and testability), separate independent views only (rejected: poor mobile user experience).

## ADR-016 — Event and Notification Core Architecture

Status: Accepted for M8 core; APNs push provider and server companion deferred to M8.5/M9.

Context: AgentDeck needs to inform users when remote state transitions occur (e.g. agent needs user input, git conflicts arise, connection is lost, or server resources exceed limits). Polling repeatedly without state transition detection produces alert spam. Background execution on iOS suspends the app and closes SSH sockets, making local background monitoring impossible.

Decision:
1. Model events strictly as `AgentDeckEvent` domain records decoupled from presentation notifications.
2. Implement `StateTransitionDetector` to emit events only on actual state delta transitions (e.g. `RUNNING -> WAITING_USER`), applying debounce grace periods to SSH drops and hysteresis bands (90% critical / 85% recovery) to server resource metrics.
3. Apply `EventDeduplicator` using stable entity fingerprints.
4. Persist events atomically in `agentdeck_events.json` using `JsonFileStore`, enforcing a 200-event FIFO retention limit and strictly blocking secret data (passwords, tokens, command outputs, prompt bodies, diff chunks).
5. Filter notifications through `NotificationPolicy` supporting user preferences, project overrides, and 3 privacy preview modes (`full`, `projectOnly`, `generic`).
6. Enforce lifecycle awareness via `AppLifecycleCoordinator`: foreground-only polling timers; catch-up workspace inspection and state transition detection triggered on app resume.
7. Decouple notification delivery into `InAppNotificationDelivery`, `LocalNotificationDelivery` (pluggable, pending macOS validation), and future `RemotePushDelivery`.

Consequences: The app delivers accurate, deduplicated, zero-spam in-app notifications and activity history while foregrounded. True background alerts while the app is suspended require the server-side companion and APNs provider planned for M8.5 and M9.

Alternatives considered: Continuous background SSH socket (rejected: impossible on iOS), spamming notifications on every observation snapshot (rejected: degraded user experience), storing full terminal streams or agent prompts in event store (rejected: severe privacy and security violation).

## ADR-017 — Server Companion Architecture, Stack Decision, and CLI-over-SSH Event Protocol

Status: Accepted for M8.5; APNs remote push provider deferred to M9.

Context: While M8 implemented the client-side event and notification core, iOS background execution suspends the mobile app process and terminates SSH sockets within seconds of the user switching apps or locking the phone. To reliably observe agent transitions, Git conflicts, and server resources when the iPhone is disconnected or asleep, state observation must execute locally on the remote Linux host.

Decision:
1. Implement the first **AgentDeck Server Companion** (`agentdeck-companion`) as a lightweight, autonomous, read-first daemon written in **Python 3 Standard Library** (`#!/usr/bin/env python3`) with strictly zero external dependencies (no pip required).
2. Execute companion as an unprivileged service user without root/sudo or elevated capabilities.
3. Expose zero open network ports (no public or loopback HTTP listeners). Mobile event synchronization operates strictly through authenticated, host-verified SSH (`agentdeck-companion events --after <sequence>`).
4. Maintain an append-safe, bounded, versioned JSON Lines event journal (`events.jsonl`) with monotonic sequence integers (`sequence: 1, 2, 3...`) surviving daemon restarts. Enforce FIFO pruning (1,000 events / 7 days).
5. Enforce single-instance execution on the host using POSIX file locking (`fcntl.flock`).
6. Perform an initial baseline scan upon first start to capture steady state and prevent historical alert storms.
7. Strictly scrub sensitive data (zero terminal transcripts, diff bodies, tokens, passwords, or environment dumps).
8. Integrate with mobile app via `SshCompanionClient` and `NotificationCoordinator`, tracking confirmed cursor sequence per server profile for catch-up synchronization.

Consequences: The companion runs universally across any modern Linux distribution without compilation toolchains or custom runtimes. The iPhone catches up on offline events upon reconnecting. Real-time out-of-app background push notifications to the iPhone lock screen will build upon this journal in M9.

Alternatives considered: Dart CLI companion (rejected: requires Dart SDK or Linux AOT cross-compilation pipeline), Go companion (rejected: requires Go compiler and separate multi-arch binary matrix), SQLite database for journal (rejected: unnecessary complexity vs atomic JSON Lines), opening local HTTP port with SSH tunnel (rejected: adds unnecessary port forwarding management compared to direct CLI-over-SSH execution).

## ADR-018 — Push Relay Architecture, Direct APNs, and Device Identity

Status: Accepted for M9 core; physical Apple APNs delivery pending macOS/Xcode validation.

Context: In M8.5, Server Companion reliably observed state transitions and recorded them in a persistent journal on the Linux host. However, when the iPhone is locked or the app is terminated, the user cannot receive real-time alerts without Apple Push Notification service (APNs). Connecting every managed Linux server directly to APNs is a severe security violation (would require distributing Apple `.p8` private keys across all managed servers).

Decision:
1. **Central Push Relay Architecture**: Introduce a standalone central service `AgentDeck Push Relay` (`server/push_relay/`) responsible exclusively for device registration, token rotation, ES256 JWT provider token management, HTTP/2 APNs dispatch, and 410 Unregistered token cleanup.
2. **Direct APNs (Zero Third-Party Push Intermediaries)**: Interact directly with official Apple APNs HTTP/2 endpoints without Firebase Cloud Messaging (FCM), OneSignal, or AWS SNS. This eliminates third-party SDK bloat, improves battery efficiency, and minimizes attack surfaces.
3. **Strict Secret Boundary**: The `.p8` APNs private key lives exclusively inside the Push Relay environment (mounted securely via filesystem). Never copy `.p8` keys to managed Linux servers, Flutter client code, or git.
4. **Outbound-Only Companion Forwarding**: Server Companion maintains zero inbound listening ports and uses an asynchronous `CompanionOutbox` to push event envelopes outbound over HTTPS/TLS (`POST /v1/companion-events`) with exponential backoff retry.
5. **Application-Level Device Identity**: The mobile app generates a random UUID `InstallationIdentity` (persisted locally) rather than relying on hardware UDIDs or cloud accounts. Device registration links `installationId` with `deviceToken`.
6. **Token-Based APNs Authentication**: Push Relay signs ES256 JWT provider tokens using Apple Team ID and Key ID, caching and reusing tokens with conservative 50-minute rotation.
7. **APNs Response Lifecycle**: Push Relay parses APNs responses: HTTP 200 logs delivery; HTTP 410 (`Unregistered`) or `BadDeviceToken` automatically deactivates the device token in the SQLite store; transient errors (429/503) trigger retry.
8. **Signal vs Truth Decoupling**: Push notifications serve strictly as ephemeral wake-up signals. Tapping a notification opens the target view in AgentDeck and triggers canonical catch-up synchronization with the Server Companion journal (`events.jsonl`).

Consequences: The entire push pipeline is cleanly decoupled across four explicit trust boundaries (Companion, Push Relay, APNs, Mobile App). Complete automated unit and lab tests (Scenarios A through N) validate all components in headless environments without Apple dependencies. Physical iPhone lock-screen verification is gated on macOS/Xcode environment.

Alternatives considered: Direct APNs connection from every Linux host (rejected: severe private key exposure risk), Firebase Cloud Messaging (rejected: unnecessary third-party dependency for iOS-first architecture), Silent pushes for state updates (rejected: unreliable and aggressively throttled on iOS; visible alerts required for user action).

## ADR-019 — Push Relay pairing, installation tokens and fail-closed configuration

Date: 2026-11-21. Status: accepted (implemented in stage H1.1).

Context: the audit found that the relay registered devices without authentication, authenticated Companions only if secrets happened to be configured, and was documented behind TLS it did not provide.

Decision:
1. Device operations require a per-installation opaque token obtained by exchanging a one-time, short-lived pairing code created by an administrator on the relay host. The relay stores only SHA-256 hashes; the app keeps the token in the Keychain.
2. Revocation and code creation are CLI operations on the relay host (no HTTP admin surface).
3. Production mode is the default and fails closed (companion secrets required, loopback bind only, config file mode checked).
4. TLS is terminated by Caddy; the Python process does not serve TLS. Clients reject remote plain HTTP.
5. Silent notifications / `UIBackgroundModes` remain undecided and nothing is added to `Info.plist` for them.

Consequences: first registration is no longer open; existing unauthenticated registrations are disabled by migration; a relay without `companionSecrets` no longer starts. Pairing requires typing the code (QR needs a new dependency and is deferred).

Alternatives considered: shared static secret entered in the app (rejected: permanent secret, no per-device revocation); open first-registration trust-on-first-use (rejected by requirement); mTLS (rejected for a first personal version: heavier certificate lifecycle).

## ADR-020 — Companion runs as the development user; reproducible VPS tooling

Date: 2026-11-24. Status: accepted (stage H1.2).

Context: the M8.5 unit ran the Companion as a dedicated `agentdeck` user with `PrivateTmp=true`. tmux sockets are per UID (`/tmp/tmux-<uid>/default`, `0700`) and git rejects repositories owned by another user, so the Companion could not observe the sessions AgentDeck creates over SSH. Confirmed by `tool/companion_tmux_users_lab.sh` and under real systemd in the H1.2 lab.

Decision:
1. Template unit `agentdeck-companion@<dev user>.service` with `User=%i` and `PrivateTmp=false`; writable state only through `StateDirectory`/`RuntimeDirectory`; the rest of the sandbox unchanged (`ProtectSystem=strict`, `ProtectHome=read-only`, `NoNewPrivileges`, ...). One instance per host in v1.
2. The Push Relay keeps its own system user (`agentdeck-relay`), loopback-only bind, Caddy for TLS.
3. Installation is scripted (`deploy/vps/`): idempotent provisioning, immutable releases under `/opt/agentdeck/releases`, atomic `current` switch, health check with automatic rollback. systemd + plain scripts were chosen over Docker Compose (tmux sockets and repositories live on the host) and over Ansible (single host, fewer moving parts).

Consequences: The companion secret is readable by the dev user, i.e. by the agents (same trust boundary). It authorizes two relay endpoints: `POST /v1/companion-events` (a compromised agent could push fake notifications to every paired device) and `GET /v1/status` (relay version, uptime and aggregate counters: total and active devices, processed events, delivery-log entries; no device tokens, installation tokens or event contents). It cannot pair devices, register tokens or read the database. For the test VPS the dev user must have **no sudo** and an **exclusive primary group** (no other members, not in `sudo`, `adm`, `docker`, `lxd` or `wheel`): the companion config is `root:<dev group> 0640`, so every member of that group can read the secret, and sudo or docker would make the dev user (and its agents) root-equivalent. Restarting the Companion never kills tmux sessions. The app's SSH calls keep working without `--config` because the config stays at `/etc/agentdeck/agentdeck-companion.json`.

4. Provisioning owns `/etc/caddy/Caddyfile` only if it wrote it (marker line); an unmanaged Caddyfile, including the distro package default, is refused unless `--replace-caddyfile` is given (backup kept). `restart_services` reports each unit's restart failure and every caller checks it; a failed restart after switching triggers the rollback (H1.2 closure).

Correction (H1.2 closure, 2026-11-24): the first version of this ADR said a compromised agent "cannot read relay data"; the secret also authorizes `GET /v1/status` (aggregate counters only).

Alternatives considered: shared tmux socket via `TMUX_TMPDIR`/group permissions (rejected: changes how every SSH session starts tmux and widens socket access); running as root (rejected); keeping `agentdeck` and adding it to the dev group (does not work: the socket directory is `0700`).

## ADR-021 — Real APNs through curl/openssl; native iOS push bridge; env-var TestFlight signing

Date: 2026-12-08. Status: accepted (stage H2). Evidence: `docs/03-stages/H2_APNS_TESTFLIGHT.md`.

Context: the relay's `ApnsPushProvider` returned a simulated success and the JWT helper signed with a placeholder when no key/library was available; the app had no native push code.

Decision:
1. The relay talks HTTP/2 to Apple with the system `curl` (nghttp2) and signs the ES256 provider token with the system `openssl`, keeping zero pip dependencies and the existing systemd sandbox. Secrets go through stdin, never argv. No fallback signing: misconfiguration fails at startup.
2. The APNs host is chosen per device from the environment the app reports (read from `embedded.mobileprovision`; absent in TestFlight/App Store builds → production), limited to `apns.environments`. Registrations the provider can never deliver are rejected with 400.
3. Token deactivation only for `Unregistered`, `ExpiredToken`, `BadDeviceToken`, `DeviceTokenNotForTopic`; one retry for transient errors and one provider-token refresh for `ExpiredProviderToken`.
4. iOS uses an in-app method channel (`AgentDeckPushBridge` inside `AppDelegate.swift`) instead of a third-party push plugin; entitlements are per build configuration (Release = production).
5. TestFlight signing and upload use App Store Connect credentials from a Codemagic variable group (environment variables), not a Codemagic integration, so the YAML validates before any Apple account exists.

Alternatives considered: `httpx[http2]` + `cryptography` (rejected for v1: pip dependencies, wheels on the VPS, larger attack surface); a stdlib HTTP/2 client (rejected: too much protocol code to own); Firebase Cloud Messaging or a push plugin (rejected in ADR-018/no extra SDK); one entitlements file relying on export-time conversion to production (rejected: implicit).

## ADR-022 — Private web panel as configuration editor; revocable device pairing; pull-only sync

Date: 2026-12-15. Status: accepted (stage H4, local only). Evidence: `docs/03-stages/H4_PANEL_SYNC.md`.

Context: servers and projects were typed on the phone. The owner wants to prepare them in a browser (desktop or mobile) and find them in AgentDeck on the iPhone, and later on Android, without moving SSH secrets.

Decision:
1. A separate service, `server/agentdeck_panel`, in Python 3 standard library + SQLite, deployed like the push relay (loopback bind, Caddy TLS, systemd). It reuses the relay's pairing-code, hashing, rate-limit and loopback helpers. The UI is a dependency-free SPA served by the same process under a strict CSP; it uses the same versioned `/api/v1` as mobile clients.
2. The panel is the editor for shared configuration. Each record has an immutable id (`srv_`/`prj_` + 16 hex). Deletes are soft and reported in the snapshot. The panel never accepts credential-like fields.
3. One owner with a scrypt password and a server-side session (hashed cookie, `SameSite=Strict`, CSRF header + same-origin check). Devices pair with a one-time, 10-minute, hash-stored code and receive a revocable read-only bearer token that cannot act as an owner session.
4. The app pulls a snapshot only when the user asks, shows a plan and applies it after confirmation. A local link table (origin, kind, panel id, local id) makes repeats idempotent. The panel wins for shared fields; device-only data (credentials, passphrase, host trust, tmux, agent instances, project runtime and capabilities) is never touched. Unlinked local matches are associated by default (declinable). Panel deletion or device revocation never deletes local records.

Consequences: a second internet-facing login on the VPS once deployed (rate-limited, but the global limiter lets an attacker delay the owner's login; an extra network restriction is recommended). Sync is manual, there is no push from panel to phone yet. Panel ids are scoped per panel origin; pairing a different panel creates separate links.

Alternatives considered: extending the push relay (rejected: mixes APNs key custody with an owner-facing web UI); a Node/React or Django stack (rejected: new runtime, build step and dependencies on the VPS for a small CRUD surface); syncing through the SSH host itself (rejected: needs SSH credentials first, which is the step the panel prepares); two-way sync (rejected for v1: conflicts with device-only data and offline edits; the phone keeps local profiles instead).

## ADR-023 — Panel deployment: own system user, verified backups, restore that never revives a revocation, tailnet-only access

Date: 2026-12-15. Status: accepted (stage H4, prepared and validated in the systemd lab; not applied to the VPS). Evidence: `docs/03-stages/H4_PANEL_DEPLOYMENT.md`, `tool/vps_lab/lab_inside.sh` scenarios O–S.

Context: ADR-022 left the panel running only locally. A first private deployment needs install, upgrade and rollback alongside the relay and the Companion, a first-start procedure for the owner password, backups, and a network restriction for a single owner who uses a PC and an iPhone outside home, on Wi-Fi and on cellular data.

Decision:
1. The panel ships in the same release tarball and tooling as the relay and is **optional**: it is enabled by `provision.sh --panel-domain` (persisted as `PANEL_DOMAIN`/`PANEL_ALLOW` in `deploy.env`). `install-release.sh`, `rollback.sh` and `healthcheck.sh` include it only when enabled, so a host without it behaves as before. It runs as its own system user `agentdeck-panel` (no shell, no home), with `StateDirectory=agentdeck/panel` (0700, database 0600), a loopback bind on 8790, `serve --production` and the relay's sandbox. `RestartPreventExitStatus=2` stops a restart loop when the owner password is missing.
2. The owner password is set once by provisioning (stdin or a terminal prompt typed twice, at least 12 characters) before anything changes, and rotated with `panel-set-password.sh`, which closes every session. It never goes through argv, environment variables or files; only the scrypt hash is stored.
3. Backups use SQLite's online backup API through `agentdeck-panel backup`. Each copy is verified (integrity check, required tables, known schema) before it is kept, root-only 0600 under `/var/backups/agentdeck/panel`. A daily timer keeps 30 copies. `install-release.sh` takes a backup with the **new** release's CLI before switching, so a release that cannot read the database's schema is refused before any change.
4. A restore (`panel-restore.sh`) verifies the copy, stops the panel, keeps the replaced database as `pre-restore-<UTC>.db`, carries every revocation from the live database into the restored one, deletes owner sessions and unused pairing codes, and reverts automatically if the restored panel is not healthy. An older backup therefore never re-enables a revoked device token. A rollback journal left by a crash is applied to a private copy to read the revocations and always moves with the database it belongs to. If the live database cannot be read at all, the restore proceeds and warns that later revocations must be repeated. The app treats records missing from the restored snapshot as detached and keeps them locally.
5. Access is limited to the owner's Tailscale tailnet. Caddy serves the panel under the VPS's MagicDNS name (`*.ts.net`, certificate obtained from the local `tailscaled`) and passes only loopback, `100.64.0.0/10` and `fd7a:115c:a1e0::/48`; every other client gets 404 before reaching the panel. The relay stays public. `--panel-allow` accepts explicit CIDRs for other private networks. The owner login and device tokens are still required inside the tailnet.

Consequences: Tailscale becomes a dependency for reaching the panel (its coordination service and the iOS app, which keeps the tunnel through Wi-Fi ↔ cellular changes with VPN On Demand); the relay and the Companion do not depend on it. The machine and tailnet names appear in public Certificate Transparency logs. Restoring an older backup forces devices paired after it to pair again and drops panel edits made after it (the phone keeps its local copies). Backups contain the owner's password hash and token hashes, never SSH credentials. The first real certificate issuance through Tailscale with Ubuntu's Caddy 2.6.2 is still unverified (the lab used Caddy's internal CA and simulated client addresses).

Alternatives considered: an IP allowlist (rejected: cellular addresses change and are shared through CGNAT); Caddy basic auth in front of the panel (rejected: collides with the app's `Authorization: Bearer` header and adds a second stored password); Cloudflare Access or Tunnel (rejected: a third party terminates TLS and the app would need a service token); mutual TLS (rejected: app changes plus another private key to keep); a self-hosted WireGuard (rejected: operating the VPN, an open UDP port and a private CA installed on the PC and the iPhone for HTTPS); copying the database file with `cp` (rejected: not consistent while the panel writes); restoring by plain file replacement (rejected: would revive revoked device tokens and keep owner sessions from the backup).

## ADR-024 — Windows desktop build as the everyday development and test loop

Date: 2026-12-21. Status: accepted; the Windows build connected to the VPS on the owner's PC with a stored private key. Evidence: `windows/`, `docs/05-quality/WINDOWS_DESKTOP_DEV.md`, `lib/shared/scroll_behavior.dart`, `lib/features/terminal/terminal_text_input.dart`, `test/desktop_input_test.dart`, `test/terminal_controller_test.dart`.

Context: every change the owner wants to try on the iPhone goes through Codemagic, App Store Connect processing and TestFlight, and the web panel adds a server deployment. The owner wants to start using AgentDeck for real work and to try changes in minutes, without a cloud build per change.

Decision:
1. Add Flutter's Windows runner (`flutter create --platforms=windows`, generated in a scratch project and copied, so no other project file changed apart from the `windows/**` analyzer exclusion that `flutter pub get` added). The window opens at 480×900 with the title AgentDeck. Same Dart code and the same four runtime packages: the Windows implementations of `flutter_secure_storage` and `path_provider` were already resolved in `pubspec.lock`.
2. Windows is a development and test harness, not a shipped product. iOS stays the product target: TestFlight closes milestones and covers what only exists on iOS (Keychain, APNs push, background behavior, the iOS keyboard).
3. On Windows, push uses `UnavailablePushNotificationService` (the native bridge is iOS-only), and credentials go through `flutter_secure_storage_windows` 4.2.2: one JSON map encrypted with Windows DPAPI for the signed-in user (`CryptProtectData`) in `%APPDATA%\com.forjaloop\agentdeck\flutter_secure_storage.dat`.
4. Mouse and keyboard (added the same day, after the owner reported that the iPhone gestures did not work with the mouse). Flutter leaves the mouse out of drag scrolling on desktop, so lists moved only with the wheel and pull to refresh did not work. The app's scroll behavior (`lib/shared/scroll_behavior.dart`) adds the mouse to the drag devices, and `TextSelectionScrollConfiguration` restores Flutter's default around the terminal, the file editor and the assistant transcript, where a drag selects text. The terminal key toolbar (Esc, Tab, Ctrl, arrows, Copy, Paste) starts hidden on Windows, Linux and macOS; its app bar button still shows it. On Windows and Linux the terminal uses Windows Terminal's shortcuts: Ctrl+Shift+C copies, Ctrl+V and Ctrl+Shift+V paste, and Ctrl+Shift+A selects all, so Ctrl+A, which xterm bound to select all, reaches the shell. Apple platforms keep xterm's Cmd shortcuts. On Windows the terminal replaces xterm's text input connection (`terminalReplacesXtermTextInput`): xterm 4.0.0, still the latest release, opens it without a view id, and Flutter's Windows engine refuses it ("Could not set client, view ID is null"), so letters never reached the shell while Ctrl shortcuts, which travel as key events, did; the owner found this when the terminal ignored typing. xterm runs with `hardwareKeyboardOnly`, and `TerminalTextInput` opens the connection itself, with the view id and the delta model, while the terminal has focus and its shell is open. A key event that types text (a printable character without a lone Ctrl or Alt; AltGr arrives as Ctrl+Alt) is left unhandled, so the engine delivers its text through that connection as it does for text fields, and Windows composes it; Enter, Backspace, the arrows and Ctrl or Alt shortcuts stay with xterm. The first fix let xterm type each key event's own character, and the owner then could not type `~`. Which keys they pressed is not confirmed, but the engine source (`keyboard_manager.cc`, `keyboard_key_embedder_handler.cc`) shows that path typed a dead key's accent before the composed letter (´ then o gave "´ó") and lost text that Windows sends without a key event, such as Alt+126. On the owner's Latin American layout AltGr and the + key type `~`, and Flutter reports that key as `=`. Tests model the engine's order, key event first and text afterwards, for AltGr `~` and `@`, a dead accent, an Alt code, IME composition and text that arrives before the connection's reset.

Consequences: building needs Windows Developer Mode (plugin symlinks) and Visual Studio's C++ desktop tools with the ATL component (`atlstr.h`). Codemagic is unaffected: `windows/` is excluded from analysis and not built there. SSH credentials saved by the Windows build are protected by the Windows account, like other keys on the PC: a process running as that user can reach them. Pairing the Windows build with the panel records it with the `ios` platform, because the panel accepts only `ios` and `android`. A vertical mouse drag that starts on selectable text inside a scrolling list (the value rows of the agent and server detail pages) scrolls the list; a horizontal drag or a double click still selects. On iPadOS with a mouse a drag now scrolls too; touch on the iPhone does not change. IME composition (for example Chinese or Japanese input) reaches the Windows terminal through the same connection, but no real IME has been tried; the IME window is not placed at the terminal cursor. Phones keep xterm's text input connection, which their on-screen keyboard needs. If a later xterm release passes the view id, Windows can return to xterm's connection and drop `TerminalTextInput`.

Alternatives considered: Flutter web (rejected: browsers have no raw TCP sockets, so SSH would need a WebSocket bridge on the server); an Android emulator (rejected: heavier setup and not the owner's phone); a TestFlight build per change (rejected: tens of minutes per iteration); the web panel alone (rejected for now: it edits configuration and does not run agents yet). For input: enabling mouse drags only on the lists that refresh by pulling (rejected: every new list would need it) and keeping Flutter's desktop default with refresh buttons (rejected: the owner wants the iPhone gestures to work with the mouse). For Windows typing: xterm typing each key event's character (the first fix; replaced because dead keys typed their accent and Alt codes were lost) and patching xterm to pass the view id (rejected: ADR-010 keeps xterm 4.0.0 unmodified, and ADR-025 already adapts it from AgentDeck).

## ADR-025 — Terminal output filter for xterm 4.0.0's misread SGR sequences

Date: 2026-12-21. Status: accepted. Evidence: `lib/features/terminal/terminal_output_filter.dart`, `test/terminal_output_filter_test.dart`.

Context: after the owner signed in to Claude Code from the Windows build, every character on its screen was underlined. xterm 4.0.0's parser ignores the private prefix of a CSI sequence (`<`, `=`, `>`, `?`) and applies every sequence that ends in `m` as Select Graphic Rendition. Claude Code 2.1.354 sends `ESC[>4m` (and has `ESC[>4;2m`) to switch xterm's modifyOtherKeys keyboard mode, so xterm turned on underline, and faint for the second form, until the next full reset. Reproduced with Claude Code's real output through AgentDeck's own SSH stack (dartssh2 PTY, `TerminalController`) into xterm's core, with a throwaway `CLAUDE_CONFIG_DIR` and without the owner's login: leaving the sign-in screen left 33 underlined cells on the shell prompt; with the filter, none. Same parser on every platform, so the iPhone was affected too.

Decision: the terminal page passes remote output through `TerminalOutputFilter` before `xterm.Terminal.write`. It drops CSI sequences with a private prefix that end in `m` (no standard SGR sequence has one) and holds back an unfinished escape sequence at the end of a chunk until the next chunk completes it. Everything else passes unchanged. The program keeps receiving ordinary keys, which is what xterm sends anyway.

Consequences: keyboard-mode requests that xterm 4.0.0 cannot honour are dropped instead of corrupting the screen. A test pins xterm's misreading, so a package update that fixes the parser shows up as a failing test and the filter can go. ADR-010 still holds: xterm stays pinned without overrides.

Alternatives considered: patching or forking xterm (rejected by ADR-010 and for maintenance); moving to the maintained fork `xterm2` (possible later, but it changes the terminal on the iPhone, the product target, and needs its own validation); leaving it (rejected: Claude Code, the main agent, becomes hard to read).

## ADR-026 — Prompt copilot on Claude Code print mode with the owner's subscription

Date: 2026-12-21. Status: accepted. Evidence: `lib/features/copilot/`, `test/copilot_test.dart`, `test/copilot_widget_test.dart`.

Context: the owner asked for an agent that talks over the result of the conversation with Claude Code and helps write the next prompt, to speed up developing their repositories from AgentDeck. Offered the engine choice, the owner picked their Claude subscription (Claude Pro, already signed in on the VPS) over an Anthropic API key or the OpenAI assistant (`agentdeck-ai`). Claude Code's full-screen interface leaves only the visible rows in tmux (41 lines, no history), so the screen alone does not show what the agent did.

Decision: the copilot runs `claude -p` on the agent's server, in the project folder, over the existing SSH connection: `sh -c 'cd "$1" && shift && exec claude "$@"'` with `--output-format json --tools "" --strict-mcp-config --no-session-persistence --model sonnet --system-prompt <fixed Spanish prompt>`. Those arguments are constants plus the validated folder (16 arguments, the transport's limit). Everything else travels on stdin (`SshInputTransportHandle.runWithInput`, at most 64,000 bytes; the app stays under 60,000): the agent's pane, Claude Code's recent conversation for Claude agents, the earlier exchange with the copilot and the owner's request. The reply is advice plus at most one proposed prompt between `[PROMPT]` and `[/PROMPT]`. A proposed prompt reaches the agent only when the owner taps send, possibly after editing it: tmux `load-buffer` from stdin, `paste-buffer -p -d` (bracketed paste; the buffer is deleted), a 400 ms pause, then Enter. Before pasting, the app reads the visible screen and, for Claude Code, the `status` in its session file, and sends nothing unless the agent is waiting for input: no confirmation or option prompt on screen, and not working. Claude Code 2.1.354 shows "enter to interrupt and send": an Enter while it works interrupts the task. The exchange lives in memory per agent session, never on disk. The panel opens beside the terminal on windows at least 1,000 px wide, and as its own page on phones and from the agent detail page.

Verified on the VPS (2026-12-21) with Claude Code 2.1.354: the app's exact command over SSH answered in 7 s with advice and a prompt. A throwaway session in an empty folder was then captured. Its trust prompt has unnumbered options and the footer "enter to confirm · esc to cancel". The working status line ends in "esc to interrupt · ← for agents". The session file's `status` went `idle` → `busy` → `idle`. A three-line prompt pasted the copilot's way arrived as one message. The transcript reader extracted both turns from the real conversation file.

Consequences: no new credential, dependency or cost beyond the owner's subscription. The copilot shares that subscription's usage limits with the agents; Sonnet is the default because it spends less. Each question resends recent agent output to Anthropic. For Claude agents Anthropic has already processed that output; for Codex or other agents it is a new destination. `--bare` cannot be used, because it only reads API keys. The copilot's own run has no tools, no MCP servers and no saved session, so it cannot change files or run commands. Its prompt is text that the owner reviews. The screen checks depend on Claude Code's and Codex's English interface, so a new layout may need new patterns. An unknown screen fails toward not sending, and Copy still works.

Alternatives considered:
- An Anthropic API key behind a server script like `agentdeck-ai`: rejected by the owner, since it means a new key and billing.
- The OpenAI assistant already in the app: it has no access to the agent's session and needs its own key.
- Reading only the screen: it holds only the visible rows.
- Letting the copilot answer confirmations or send on its own: rejected by SECURITY_MODEL M5, no automatic approvals.


## ADR-027 — Device-to-device configuration transfer: encrypted package and a one-time code

Date: 2026-12-23. Status: accepted. Evidence: `lib/features/transfer/`, `test/transfer_test.dart`.

Context: the owner set up servers, private keys, verified host keys and projects in the Windows app and wants the iPhone to start with the same configuration, without typing keys on the phone ("la idea es que la aplicacion de escritorio que tenemos aqui le pase todas las credenciales"). Panel sync (ADR-022) never carries credentials or host trust, by design.

Decision: Settings › «Pasar configuración a otro dispositivo» builds a bundle with every server (its password, or private key and passphrase, read from secure storage, and its verified host key unless revoked) and every project, valid for 30 minutes. The JSON bundle is sealed with AES-256-GCM. The key comes from scrypt (N = 2^15, r = 8, p = 1; 16-byte random salt; 12-byte random nonce; the header with the KDF parameters is authenticated data) over a one-time code of 16 Crockford base-32 characters (80 bits), generated and shown only on the sending device. The package is text (`AGENTDECK1.` + base64url) and travels one of two ways:

- the owner copies it and pastes it on the other device;
- the sending device leaves it on the connected server at `~/.agentdeck/transfer/agentdeck-<UTC time>-<8 hex>.txt` (umask 077; earlier packages there are deleted first), and the receiving device fetches it once connected. This route needs a device that can already connect to that server, as the owner's iPhone can.

The code never travels with the package: the owner types it on the receiving device. Opening checks the code (GCM tag), the format version, every field (ids, host names, ports, user names, absolute folders without `..`, repository URLs without credentials, lengths, control characters) and the expiry, then previews what will be added or updated. Importing writes each secret to secure storage (iOS Keychain, this device only, not synchronized) before the profile that points to it, and deletes replaced secrets afterwards. A host key is trusted only where the device has none. A different stored key is kept and reported as a conflict. After an import fetched from the server, the receiving device deletes the package there. scrypt and AES-GCM come from pointycastle, already compiled in through dartssh2 and now a direct dependency, and run in a background isolate.

Consequences: one package carries every server credential of the sending device. Its protection is the 80-bit code: each guess costs an scrypt with 32 MiB of memory, about 0.3 s on a PC. The 30-minute validity is checked by the app on import, not enforced by the cryptography. The mailbox is readable by the owner's Unix account and root on that server, which already hold the owner's access there; without the code a package there is unreadable, and a planted package fails to open with the code shown on the owner's device. The OS clipboard (history, Universal Clipboard) may keep a copied package; it is encrypted, but the code must never go through the same channel.

Alternatives considered:
- Panel sync with credentials: rejected, since the panel stores no secrets (ADR-022).
- A QR code from the desktop screen: needs a camera plugin and iOS permissions, and several private keys exceed a comfortable QR size. Possible later.
- iCloud Keychain: AgentDeck's Keychain items are this-device-only and never synchronized (M1.5).
- Typing keys on the phone: slow and error-prone, which is why the owner asked.

## ADR-028 — Desarrollo: live agent sessions, answers by explicit taps, supervisor proposals (amends M5 rule 2)

Date: 2026-12-23. Status: accepted. Evidence: `lib/features/development/`, `test/development_test.dart`, `test/development_widget_test.dart`.

Context: the owner wants to develop from the iPhone with minimal participation. They want to watch Claude Code work, have another agent read its answers and propose the next step, and only accept and pick options ("asi solo tenga que aceptar yo y opciones de generar respuestas"), since the phone allows few actions. Asked how the agent's questions should be answered, the owner chose «Botones, siempre toco yo»: the choices appear as buttons, and nothing is accepted without their tap. M5 rule 2 required every approval to be typed in `TerminalPage`.

Decision:
1. **Session list.** A first tab, Desarrollo, lists the agent sessions on the connected server: tmux sessions named `ad_agent_*`, from any of the owner's devices, and AgentDeck shells (`ad_<16 hex>`) where a live Claude Code process runs. Projects match by folder. A Python program sent on stdin (`python3 - list` or `observe <session>`; nothing is installed) returns JSON under 56,000 bytes: the list, or one session's screen (the pane plus 80 lines of scrollback, at most 8,000 characters) and, for Claude Code, its `status` and the last 80 conversation entries (text clipped to 4,000 characters, tool details to 300, results to 400). It reads the same files as ADR-026: only `~/.claude/sessions/*.json`, skipping files of processes that no longer exist, and that session's conversation file, last 2 MB.
2. **Live view.** An open session is read every 2.5 s while its page is visible and the app is in the foreground. It shows the conversation or the screen, the state (working, asking, ready) and a box to write to the agent.
3. **Questions as buttons (amends M5 rule 2).** The app shows a question when the bottom of the screen has at least two choices under a selection cursor (`❯` or `›`), numbered from 1 or followed by a key hint ("enter to confirm", "esc to cancel"), outside the prompt box. It shows the question, the lines above it (such as the command to approve) and one button per choice. A tap answers in four steps, and nothing is confirmed if a check fails:
   1. capture the screen again and require the same question and choices;
   2. move the selection with Up or Down;
   3. capture again and require the cursor on the chosen choice (up to three reads, 350 ms apart);
   4. press Enter.

   Digits are never sent: in some prompts a digit confirms at once, with no chance to check. Choices that grant permission beyond the request ("don't ask again", "always allow"…) ask for a second confirmation, and so does every answer on a production server. A question the parser cannot read shows a card that points to the screen or the terminal. The copilot never answers questions, and no answer is sent without a tap.
4. **Supervisor proposals.** The copilot (ADR-026: `claude -p` with the owner's subscription) is asked once per turn, when Claude Code reports `idle`, no question is shown, the agent spoke last, and the transcript's last entry is new. It returns a short summary and one to three options for the next request, each between `[PROMPT: title]` and `[/PROMPT]`. Options show as cards with Enviar and Editar. Sending goes through ADR-026's guarded paste, which pastes nothing while the agent works or asks. Automatic proposals can be turned off per session, and «Proponer» asks on demand. For agents other than Claude Code, proposals are on demand only.
5. **Stop.** While the agent works and shows no question, «Detener» sends Escape after a confirmation. It is refused when the screen shows a question, where Escape would answer it.
6. **Terminal for sessions from other devices.** Opening the terminal from Desarrollo records the session on this device (a `TmuxSessionReference`) when another of the owner's devices started it, so this device can attach. Only names matching AgentDeck's patterns are accepted.
7. **Navigation.** Agents moves behind a button in Desarrollo. The tabs are Desarrollo, Home, Servers, Projects and Settings. Connecting is still an explicit tap, and a host key the device has never seen is approved once in Servers.

Verified on 2026-12-23 on the VPS with Claude Code 2.1.354, running the app's own `DevelopmentService` with its commands forwarded over ssh:
- `list` found the owner's two Claude sessions (`idle`) and a lab session, and `observe` returned their screens.
- A throwaway session in an empty folder showed the trust prompt. The parser read the question, two choices, the cursor on the first and the key hint.
- Down moved the cursor to the second choice, and the app verified it before an Enter that the test held back.
- Up and Enter answered «No, exit», and the session ended.
- Nothing remained: no folder, no trust entry in `~/.claude.json`, no conversation folder, no session file.

Consequences: the owner can drive an agent from the phone with taps: read it, answer its questions, pick a proposal and stop it. The decision to accept stays with the owner. The app only types the keys the owner chose, and checks the screen before and after. The parser depends on Claude Code's and Codex's current interface; an unknown layout falls back to the screen view and the terminal. While a session is open (and only then), every 2.5 s the app sends a 7 KB program and reads up to 56 KB. Each automatic proposal is one request on the owner's Claude subscription per finished turn. Sessions are visible to all of the owner's devices; anyone with the owner's SSH access could already attach to them.

Alternatives considered:
- Answers only in the terminal (the old M5 rule 2): too many precise taps on a phone keyboard; the owner chose buttons.
- Automatic approvals by the supervisor or a rule list: rejected. The owner accepts each answer, and M5 still forbids automatic approvals.
- Digit keys: some prompts confirm on the digit itself, before the selection can be checked.
- Claude Code's permission hooks or SDK: they change how the agent starts on the server and add a channel. tmux works with the sessions that already run.
- An Anthropic API key for the supervisor: possible later if the subscription's limits bite. The owner chose the subscription.

## ADR-029 — Forja: its HTTPS API over the tailnet, with a token kept in the Keychain

Date: 2026-12-24. Status: accepted. Evidence: `lib/features/forja/`, `test/forja_client_test.dart`, `test/forja_widget_test.dart`, `test/forja_e2e_test.dart` (opt-in).

Context: the owner wants to manage Forja (their own server that holds web projects and the agents working on them) from AgentDeck: see projects, create one, ask the agent for something, follow it live, stop it, review the changes and go back. Forja already has an HTTP API with event streaming and revocable tokens, and it is reachable only through the owner's Tailscale network. Its address was not known yet when this was built.

Decision:
1. **Forja's API, not SSH.** The section works without an SSH connection. It is separate from Projects, whose records are repositories on SSH servers.
2. **Address in Settings.** Settings › Forja stores one origin (`RelayUrlPolicy`: origin only, HTTPS except loopback) in `agentdeck_forja.json`. An address typed without a scheme gets `https://`.
3. **Token in the Keychain**, through the existing `SecureCredentialStore`, under a reference made from the origin. A new address needs the token again, so a token is never sent to a server it was not entered for. Saving checks the token first: a refused one replaces nothing. Without network it is saved and the page says it was not checked.
4. **Live by Server-Sent Events**, with the event id as the cursor. The app closes the stream in the background, reads the state again on return, and reconnects after 1, 3 and then every 10 seconds. A refused token stops the retries.
5. **Requests are not duplicated.** Each request to the agent carries an `Idempotency-Key` that is reused while its text does not change.
6. **Stop and revert ask for confirmation.** Reverting also undoes later changes, and the dialog says so.
7. **Navigation.** The five tabs stay. Forja opens from a card in Desarrollo, the first screen, and from Home.

Consequences: no new dependency and no change to native code. The phone needs Tailscale connected. Whoever has the unlocked phone can use the token, which the owner can revoke in Forja's web. The token and address are not part of the device transfer (ADR-027).

Alternatives considered:
- A sixth tab: too narrow for the labels on an iPhone.
- Reaching Forja through an SSH tunnel: works without Tailscale, but ties the section to an open SSH connection. Possible later.
- Polling: simpler, but slower to show progress and heavier on the battery.

## ADR-030 — Forja: sites in a web view, alerts through the relay

Date: 2026-12-24. Status: accepted, not yet verified on an iPhone. Evidence: `lib/features/forja/presentation/forja_site_page.dart`, `test/forja_widget_test.dart`, `test/forja_e2e_test.dart`, `deploy/vps/activar-avisos.sh`; in `forja-back`, `src/gateway/views.service.ts` and `src/agentdeck/`.

Context: before TestFlight the owner asked for each site's preview inside the app, an alert on the phone when a Forja agent finishes or fails, also with the app closed, and clear messages when there is no connection or the token stops working.

Decision:
1. **`webview_flutter` 4.14.1**, the Flutter team's plugin over WKWebView, is the only new dependency. It supports Swift Package Manager, which this project uses, and iOS 13 or later.
2. **The token never reaches the web view.** Forja answers with an address that works once, within a minute. Its gateway changes it for an HttpOnly cookie that only opens that site, for 12 hours or until the token is revoked. The app opens it only on the configured host.
3. **The web view stays in the site.** Links to another origin are not followed, and the page says so. Embedded frames are allowed.
4. **Alerts reuse the Push Relay.** Forja runs on the same host and posts to the relay's loopback address as the Companion, with the credentials in `/etc/agentdeck/agentdeck-companion.json`, read at send time and not copied. Retries reuse the event id. The destination is `{route: forja, projectId, taskId}`, and a tap opens that task, also when it launches the app.
5. **`Info.plist` gains camera and microphone texts.** A page may offer to upload a photo or video, and iOS closes an app that reaches the camera without them. AgentDeck itself does not use either.
6. **The badge is cleared when the app becomes active**, because the relay sets it to 1 with every alert.

Consequences: alerts need the relay to be configured with Apple's key, once, with `activar-avisos.sh`. All sites share one origin, so they also share the web view's storage. `flutter_test` gets a fake web view platform (`webview_flutter_platform_interface`, development only).

Alternatives considered:
- Opening the site in Safari: leaves the app, and needs Forja's password there.
- Sending the token as a header of the first request: the page's other requests would not carry it.
- Forja talking to Apple directly: a second copy of the key and of the paired phones.

## ADR-031 — Terminal: AgentDeck's own text input on the iPhone

Date: 2026-12-24. Status: accepted, not yet verified on an iPhone. Evidence: `lib/features/terminal/terminal_text_input.dart`, `lib/features/terminal/terminal_key_bar.dart`, `test/terminal_ios_keyboard_test.dart`, `test/support/ios_keyboard.dart`.

Context: on the iPhone, Delete did nothing in the terminal and Return did not send. The on-screen keyboard sends no key events; it edits a text that the app holds.
- xterm 4.0.0 empties that text after each letter. With nothing before the cursor, `FlutterTextInputPlugin.mm` reports no change for Delete.
- Return inserts a line feed, which xterm sent as is (0x0A). A terminal's Enter is a carriage return (0x0D). bash accepts both, but Claude Code takes a line feed as a new line in the message.

Decision:
1. **The iPhone uses `TerminalTextInput`**, as Windows does since ADR-024, and xterm stays unmodified (ADR-010). Keys of a physical keyboard still go through xterm.
2. **The text is never empty.** 200 spaces precede what is typed, refilled when half is used, so a held Delete goes on. Words typed since the last Enter are kept, so a correction, prediction or dictation becomes the deletions and text that lead to it. They are forgotten when another key, a paste or Enter moves the shell's cursor.
3. **A line feed alone is Enter.** Text with line breaks that arrives at once is a paste: bracketed if the program asks for it, and without escape characters, which could end the paste early.
4. **The corrector is on in an agent's terminal, off in a plain one**, where it would change commands, and always off while the cursor's line asks for a password. The key bar's menu changes it.
5. **The key bar** has two fixed rows of 44-point keys: Esc, Tab, Ctrl+C, Borrar, Enter; the arrows, Pegar and a menu (Ctrl for the next key, copy, corrector). Borrar and the arrows repeat while held.
6. **In the Desarrollo and copilot boxes Return sends on the iPhone.** They never had the Delete problem, since they are ordinary text fields, but Return only added a line. On a computer Enter sends and Shift+Enter adds a line.

Consequences: line breaks in a chat message can only be pasted on the iPhone. When a held Delete starts to take words from the padding, each step deletes at most 5 characters. The tests imitate the engine from its source; a Flutter upgrade needs another look at it.

Alternatives considered:
- xterm's `deleteDetection`: keeps two spaces and still resets after each letter, so corrections and Return stay broken.
- Only adding buttons: leaves the keyboard broken.
