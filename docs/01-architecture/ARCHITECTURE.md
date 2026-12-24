# Architecture

The Flutter app has `app/` for startup and navigation, `features/` for user-facing areas, `core/domain/` for platform-independent models and contracts, and `shared/` for shared presentation. Do not add empty domain/application/infrastructure/presentation directories: split a feature when implementation demands it.

The intended dependency direction is UI → application use cases → domain contracts ← infrastructure adapters. Future `dartssh2` or another SSH implementation belongs in infrastructure; Keychain is behind `SecureCredentialStore`. The M0 shell uses mock summary values only and performs no network access.

Connection state and agent execution state are separate. On resume, the app must re-establish SSH, verify the host, discover the remote session, and reattach tmux when possible. Failure to observe an agent is not evidence that it finished. See DOMAIN_MODEL.md and SECURITY_MODEL.md.

## M1 SSH implementation

`ServerProfile` holds only metadata and credential references. `features/connections/domain/ssh_models.dart` defines host identity, known-host and transport contracts, failure categories and policy values. `features/connections/application/ssh_connection_service.dart` coordinates credentials, trust, state and retries. `features/connections/infrastructure/dart_ssh_transport.dart` is the only layer importing dartssh2. `ServersPage` consumes the service interface and never sees `SSHClient`.

Dependency direction remains UI → application → domain ← infrastructure. The transport can later expose separate session capabilities without coupling Projects, Agents, Terminal, SFTP or Git to dartssh2. `RemoteConnection` is an M0 future-facing contract; M1's focused `SshConnectionService` does not yet implement remote sessions. The app shell does not compose the service until secure credential and durable host-trust adapters are available. The in-memory server list is a UI demonstration, not production persistence. Connection state remains separate from agent execution state.

## M1.5 persistence and composition

`AgentDeckServices.bootstrap` composes platform adapters once at startup and injects repositories, credential storage and connection service into Servers. Startup validates both versioned files and fails closed on corrupt data. The UI depends on domain repository interfaces, not files or the secure-storage plugin. `JsonFileStore` serializes writes within an instance; multiple isolates/processes writing the same file are outside this design. `NavigationShell` preserves Servers state across tab changes. The transport remains isolated behind `SshTransport`; no terminal or remote session API is exposed to widgets.

## M2 terminal

Servers exposes Open Terminal only after the selected profile has a verified SSH connection. `SshConnectionService.openTerminal` checks connection ownership and dimensions; `SshTerminalTransportHandle` is an optional transport capability so earlier fakes stay compatible. `DartSshTransport` alone imports `dartssh2`, requests a `xterm-256color` PTY and interactive shell, and adapts SSH byte streams to `TerminalSession`. With PTY, stdout is the combined terminal stream; a separate stderr stream is generally absent. A rejected PTY/shell returns a typed `protocol` failure and does not fall back to `exec`.

The Flutter `TerminalPage` owns one `TerminalController` and one xterm view. The application controller owns its terminal channel, incrementally decodes UTF-8, forwards input bytes, debounces and deduplicates resize, and detects stream loss. The page owns only the view/buffer and explicit copy/paste controls. Closing the page closes its channel, not the verified SSH connection. SSH reconnect opens a new channel and shell; the old visual buffer remains on loss, but there is no shell/session recovery before M3. Terminal state is separate from SSH connection and agent execution states.

## M3 tmux implementation

`TmuxService` manages remote tmux processes via `SshTmuxTransportHandle.run` for control commands and `SshTmuxTransportHandle.attachTmux` for interactive PTY attachment over verified SSH. Session references (`ad_<nonce>`) are persisted locally via `FileTmuxSessionRepository`. Formatting uses colon delimiters to prevent control character sanitization. Process execution continues uninterrupted across client disconnects, and detaching cleanly retains the remote tmux session.

## M4 SFTP implementation

The remote files subsystem exposes `RemoteFileSystem` and `RemoteFileService` abstractions. `DartSshSftpAdapter` adapts `dartssh2`'s `SftpClient` to `RemoteFileSystem` without leaking infrastructure types to the presentation layer. All file operations (list, stat, read, write, mkdir, rename, delete, rmdir) execute via native SFTP protocol commands without invoking remote shell processes. Atomic writes utilize nonce-based temporary files and SFTP rename. Paths are handled exclusively via `PosixPath`. Destructive operations on production environments enforce explicit path confirmation and persistent visual badges.

## M5 Agent Orchestration implementation

The agent orchestration subsystem is driven by `AgentCoordinator`, `AgentProvider`, `AgentObservation`, and `AgentInstanceRepository`:
- **Provider Decoupling**: Each agent CLI (`CodexProvider`, `ClaudeCodeProvider`, `OpenCodeProvider`, `AntigravityProvider`, `GenericCliProvider`, `FakeAgentProvider`) implements detection, version parsing, typed launch command construction, declared capabilities, and output classification.
- **Managed Tmux Association**: Agent processes run inside managed tmux sessions named `ad_agent_<provider>_<project>_<nonce>`. `AgentCommandSafety` strictly blocks shell injection in binary names, arguments, session names, and working directory paths.
- **State Observation & Confidence**: The coordinator queries `tmux list-panes` (`pane_dead`, `pane_dead_status`, `pane_current_command`) for confirmed process lifecycle state, and uses provider-specific `AgentOutputClassifier` over the most recent 15–30 lines of `capture-pane` output to infer `WAITING_USER` status with ANSI stripping.
- **Resilience & Reconciliation**: Disconnecting or closing AgentDeck leaves remote agents running on the server. On reconnect or refresh, instances reconcile with live remote tmux sessions. If a remote session is missing, the instance is marked `stale`.
- **Zero Credential & Output Persistence**: Only lightweight metadata (`instanceId`, `providerId`, `serverId`, `projectId`, `tmuxSessionName`, timestamps, state) is persisted. No LLM tokens, full terminal histories, or agent conversation logs are ever stored or transmitted.

## M6 Git Operations implementation

The remote Git subsystem provides structured, read-first repository observation and guarded local mutations without cloning repositories locally or storing Git credentials:
- **Layered Structure**: Presentation (`ProjectGitPage`, `GitChangesPage`, `GitDiffViewerPage`, `GitHistoryPage`, `GitCommitDetailPage`) → Application (`GitService` / `RemoteGitService`) → Domain (`GitRepository`, `GitStatus`, `GitFileChange`, `GitCommit`, `GitDiff`, `GitAvailability`, `GitCommandSafety`, `GitCommandExecutor`) ← Infrastructure (`SshGitCommandExecutor` adapting `SshConnectionService`).
- **Command Isolation**: Operates via `git -C <workingDirectory>` without subshells or shell chaining (`&&`). All path arguments are disambiguated with `--` to prevent path-based option injection.
- **Machine-Readable Parsing**: Uses `git status --porcelain=v2 --branch` for deterministic staging state tracking (staged, unstaged, untracked, renamed, deleted, conflicted), ASCII Unit Separator (`\x1f`) for `git log`, and unified diff chunking.
- **Sensitive File Protection & Safety**: Identifies sensitive files (`.env`, `*.key`, `*.pem`, `credentials*`) before rendering diffs, never persists diff bodies to local storage, blocks arbitrary commands from UI, and strictly defers remote push/fetch/rebase operations.

## M7 Server Operations implementation

The server operations and observability subsystem provides structured monitoring and safe service management on remote Linux hosts:
- **Layered Structure**: Presentation (`ServerOperationsPage`, `ServerOverviewTab`, `ServerProcessesTab`, `ServerServicesTab`) → Application (`ServerOperationsService` / `RemoteServerOperationsService`) → Domain (`ServerInfo`, `CpuUsage`, `MemoryUsage`, `DiskUsage`, `RemoteProcess`, `SystemService`, `ServerHealthSnapshot`, `ServerCapabilities`, `ServerCommandExecutor`, `ServerOpsCommandSafety`) ← Infrastructure (`SshServerCommandExecutor` adapting `SshConnectionService`).
- **Machine-Readable Kernels**: Parsers read directly from `/proc/stat` (CPU delta sampling), `/proc/meminfo` (exact available/used RAM & swap), `/proc/loadavg` (1m, 5m, 15m averages), `/proc/uptime`, and `/etc/os-release`.
- **POSIX Filesystem & Process Discovery**: Disks are enumerated via portable `df -P -k` (filtering pseudo-filesystems). Processes are listed via `ps -eo ...` restricted to `comm` (executable name) to safeguard command-line passwords and tokens.
- **Systemd & Capability Awareness**: Dynamically detects `hasSystemd`. Non-systemd systems (Alpine Linux / OpenRC / containers) degrade gracefully and continue reporting resource and process health without errors.
- **Production Guardrails**: Disables arbitrary command execution from UI. Service actions (`start`, `stop`, `restart`) require explicit user confirmation with red `PRODUCTION` badges on production environments. Zero sudo password capture or automated privilege escalation.

## M7.5 Project Workspace / Control Center implementation

The Project Workspace coordinates and aggregates modular capabilities around `ProjectProfile`:
- **Layered Structure**: Presentation (`ProjectWorkspacePage`, `WorkspaceAttentionBanner`, `WorkspaceAgentCard`, `WorkspaceGitCard`, `WorkspaceServerCard`, `WorkspaceQuickActions`) → Application (`ProjectWorkspaceCoordinator`) → Domain (`ProjectWorkspaceSnapshot`, `WorkspaceAttentionItem`, `WorkspaceGitSummary`, `WorkspaceAgentSummary`, `WorkspaceTmuxSummary`, `WorkspaceServerSummary`, `WorkspaceFilesSummary`).
- **Composite Observation**: Coordinates status queries across `SshConnectionService`, `AgentCoordinator`, `GitService`, `TmuxService`, `ServerOperationsService`, and `RemoteFileService` concurrently.
- **Actionable Priority Hierarchy**: Automatically derives `WorkspaceAttentionItem` instances, placing urgent events (`WAITING_USER` prompt, merge conflicts, connection drops) at the top of the interface.
- **Partial Failure Isolation**: Each subsystem handles errors in isolation without failing the overall workspace view.
- **Contextual Routing**: Direct navigation to `TerminalPage` (resuming tmux agent or opening shell), `RemoteFilesPage`, `ProjectGitPage`, and `ServerOperationsPage` with full project context preservation.

## M8 Event & Notification Core implementation

The Event & Notification subsystem unifies state observations into structured, deduplicated, privacy-safe domain events and mobile notifications:
- **Layered Structure**: Presentation (`NotificationCenterPage`, `NotificationBadge`) → Application (`NotificationCoordinator`, `StateTransitionDetector`, `EventDeduplicator`, `NotificationDeliveryService`, `AppLifecycleCoordinator`) → Domain (`AgentDeckEvent`, `EventType`, `EventSeverity`, `EventSource`, `EventReadState`, `NotificationDestination`, `NotificationPolicy`, `NotificationPreferences`, `EventRepository`) ← Infrastructure (`FileEventRepository` adapting `JsonFileStore`).
- **State Transition Engine**: Emits events strictly on state changes (`RUNNING -> WAITING_USER`, `0 conflicts -> >0`, sustained disconnects past debounce, server threshold crossings with hysteresis). Steady-state polls emit zero duplicate events.
- **Deduplication & Bounded Retention**: Fingerprint-keyed deduplication prevents duplicate event generation. Local storage in `agentdeck_events.json` is atomically persisted and capped at 200 items max with FIFO pruning.
- **Privacy & Zero Secret Persistence**: Raw command outputs, full prompts, diffs, credentials, and environment tokens are strictly filtered out before event creation and storage. Support for 3 privacy preview modes (`full`, `projectOnly`, `generic`).
- **Lifecycle & Catch-Up**: Automatically pauses foreground timers when app is backgrounded/suspended; triggers catch-up workspace inspection and state transition evaluation upon app resume.
- **Delivery Decoupling**: Implements in-app notifications and provides pluggable abstractions for local OS notifications and future remote push (M8.5/M9 companion).

## M8.5 Server Companion / Remote Observer implementation

The Server Companion (`agentdeck-companion`) operates as an autonomous, headless, read-first server-side observer on managed Linux hosts:
- **Topology**: Daemon running on Linux host observing tmux sessions, active coding agents, Git status, server resource pressure, and working directories independently of mobile app lifecycle.
- **Layered Structure**:
  - Companion Core (`agentdeck-companion` in Python 3 stdlib): Configuration (`companion.json`), Observers (`tmux`, `git`, `server_metrics`, `directories`), Transition Detector, Monotonic Journal (`events.jsonl`), POSIX single-instance lock (`fcntl.flock`), and CLI commands (`version`, `health`, `status`, `events`, `snapshot`, `projects`, `run`, `scan-once`).
  - Mobile Integration: Presentation (`NotificationCenterPage`, `ProjectWorkspacePage`) → Application (`NotificationCoordinator`) → Domain (`RemoteCompanionClient`, `CompanionAvailability`, `CompanionEventBatch`, `CompanionCursorRepository`) ← Infrastructure (`SshCompanionClient`, `FileCompanionCursorRepository`).
- **CLI-over-SSH Transport**: Exposes zero open TCP ports. Synchronization occurs strictly via authenticated, host-verified SSH commands (`agentdeck-companion events --after <sequence>`).
- **Monotonic Sequence & Journal**: Appends versioned JSON Lines with strictly increasing sequence numbers surviving daemon restarts. Automatic FIFO retention pruning (1,000 events / 7 days).
- **First-Start Baseline**: Initial daemon startup captures baseline observations to prevent historical alert spam.
- **Strict Privacy**: Zero transcript or diff logging, non-root execution, and strict argument sanitization against shell injection.

## M9 APNs / iOS Native Integration implementation

The APNs push notification pipeline enables real-time lock-screen alerts when remote agents need user input, even when the mobile app is terminated and SSH connections are closed:
- **Topology & Trust Boundaries**:
  - `Remote Linux Hosts`: Run `agentdeck-companion` with zero open inbound ports. On state transitions, the Companion Outbox pushes event envelopes outbound via `POST /v1/companion-events` to the central Push Relay through Caddy, which terminates TLS (the Python relay itself listens only on loopback; clients reject remote plain HTTP).
  - `AgentDeck Push Relay` (`server/push_relay/`): Central daemon in Python 3 managing device registrations, rotating ES256 JWT provider tokens (50-minute cache), APNs HTTP/2 requests, and deduplication.
  - `Apple APNs`: Direct Apple Push Notification service.
  - `iOS Mobile App`: Presentation (`NotificationSettingsPage`, deep link routing) → Application (`PushNotificationService`) → Domain (`PushDeviceRegistration`, `InstallationIdentity`, `PushRelayClient`) ← Infrastructure (`HttpPushRelayClient`, `FileInstallationIdentityRepository`, `FilePushRegistrationRepository`).
- **Direct APNs (No Third-Party Intermediaries)**: Eliminates Firebase Cloud Messaging (FCM) and external push vendors to maximize iOS battery efficiency, minimize SDK bloat, and maintain direct trust boundaries.
- **Provider Key Isolation**: The `.p8` Apple private key is stored exclusively in the Push Relay. It is never copied to remote Linux hosts, mobile apps, or git repositories.
- **Device Pairing**: An administrator creates a one-time pairing code on the relay host; the app exchanges it over HTTPS for an opaque installation token (Keychain on the phone, SHA-256 only in the relay). Registering, updating and deleting APNs tokens requires that token, and tokens can be revoked from the relay (see `docs/03-stages/H1_RELAY_PAIRING.md`).
- **Device Registration & Rotation**: Mobile generates an application-level random UUID `InstallationIdentity` (no hardware UDIDs) and registers its APNs device token. Reinstalls or token rotations gracefully overwrite prior token registrations.
- **Idempotency & Dedup**: Push Relay deduplicates incoming events by `eventId` in a thread-safe SQLite database (`processed_events`).
- **APNs Response Handling**: HTTP 200 logs delivery; HTTP 410 (`Unregistered`) automatically deactivates invalid device tokens in the registry; transient errors (429/503) trigger exponential backoff.
- **Notification Privacy**: Payloads are formatted according to user-selected privacy modes (`full`, `projectOnly`, `generic`), masking sensitive project names and terminal text.
- **Signal vs Truth Separation**: Push notification serves strictly as a wake-up signal. Opening a push notification deep-links to the target view and triggers canonical SSH catch-up synchronization with the Server Companion Journal (`events.jsonl`).

## H4 Private web panel and device sync

- **Panel service** (`server/agentdeck_panel/`): `PanelStore` (SQLite: owner password, sessions, servers, projects, pairing codes, devices, revision counter), `validation.py` (field rules, credential-field rejection), `PanelHandler`/`PanelService` (versioned `/api/v1`, static SPA, loopback-only bind, fail-closed production config), `cli.py` (`set-password`, `serve`). Clients: the browser SPA (owner session) and mobile apps (device bearer token, `devices/pair` and `sync/snapshot` only).
- **App** (`lib/features/panel_sync/`): Domain (`PanelSnapshot` with strict parsing, `PanelLink`, `PanelConnection`, `PanelClient`) → Application (`planPanelSync`, a pure function from snapshot + local profiles + links to a plan; `PanelSyncService` for pair/preview/apply/unlink) ← Infrastructure (`HttpPanelClient` over `dart:io`, `FilePanelLinkRepository`, `FilePanelConnectionRepository`). Presentation: Settings › Panel web (`PanelSyncPage`).
- **Storage**: the device token is a `SecureCredentialStore` entry keyed by panel origin; links and connection metadata are JSON files beside the profile files. Imported servers have an empty credential reference until the user adds one in Servers, which shows «Falta configurar acceso SSH» and disables Connect.
- `ProjectProfile` gained an optional `branch`; `preferredAgent` is shown as a preference, and installation is still only reported by Agents' detection. See ADR-022 and `docs/03-stages/H4_PANEL_SYNC.md`.
- **Deployment** (ADR-023): optional component of the same release and `deploy/vps/` tooling, enabled with `provision.sh --panel-domain`. `agentdeck-panel.service` runs as its own user on `127.0.0.1:8790` behind a Caddy site that only passes loopback and the owner's tailnet. `agentdeck_panel/maintenance.py` provides verified online backups and a restore that keeps revocations (`status`, `backup` and `restore` CLI commands, used by `panel-backup.sh`, its daily timer, `panel-restore.sh` and the pre-install backup in `install-release.sh`). See `docs/03-stages/H4_PANEL_DEPLOYMENT.md`.

## Prompt copilot and project fixes (2026-12-21)

- **Domain** (`lib/features/copilot/domain/copilot_models.dart`): `CopilotTarget` (server, the agent's tmux session, project folder, agent name, provider id), `CopilotMessage` (text plus an optional proposed prompt) and `CopilotFailure`, whose kinds map to Spanish messages.
- **Application** (`lib/features/copilot/application/`): `CopilotService` reads the pane (`tmux capture-pane`) and, for Claude agents, the recent conversation through a Python program on stdin. It runs `claude -p` with fixed arguments and the context on stdin, and parses the JSON reply and the `[PROMPT]` block. It pastes a prompt with a tmux buffer (`load-buffer`, `paste-buffer -p -d`, Enter) only after `agentInputBlock` and Claude Code's session `status` show the agent waiting for input. `CopilotConversation` is a `ChangeNotifier` per `serverId/sessionName`, kept in memory, with busy, retry and sent state.
- **Presentation** (`lib/features/copilot/presentation/copilot_panel.dart`): `CopilotPanel` has suggestion chips, the exchange, and prompt cards to send, edit and send, or copy (Enter sends, Shift+Enter adds a line); `CopilotPage` wraps it. It opens from the agent detail page or from the Copiloto button of a terminal attached to an agent: beside the terminal on windows at least 1,000 px wide, otherwise as a page.
- **Transport**: `SshInputTransportHandle.runWithInput`, exposed as `SshConnectionService.runRemoteCommandWithInput`, writes stdin and then closes it, so the remote program reads end of file. The input is at most `maxRemoteInputBytes` (64,000) and the call needs the same connection before and after.
- **Projects**:
  - The workspace's Launch Agent opens `ProjectAgentsView` for the project.
  - The workspace terminal builds its `TmuxService` when the caller passes none.
  - A plain terminal opened for a project types `cd '<folder>'` once after opening (`shellCdCommand`, validated absolute paths only).
  - The project editor lists `~/repos/*/` on the connected server with each origin URL minus credentials (`lib/features/projects/application/repo_scanner.dart`).

See ADR-026 and SECURITY_MODEL § Prompt copilot surface.

## Device transfer, Desarrollo and theme (2026-12-23)

- **Transfer** (`lib/features/transfer/`):
  - `transfer_models.dart` holds `TransferBundle`, `TransferServer` and `TransferProject`, with strict `fromJson` validation and Spanish failure messages.
  - `transfer_crypto.dart` holds the 16-character Crockford code, scrypt and AES-256-GCM (pointycastle), and the `AGENTDECK1.` + base64url text format.
  - `transfer_service.dart` collects, seals, opens, plans and applies a bundle, using a background isolate for the crypto. It also leaves, finds, reads and removes packages in the server mailbox.
  - `transfer_pages.dart` holds `SendConfigurationPage` and `ReceiveConfigurationPage`, opened from Settings and from Desarrollo's welcome card.
- **Desarrollo** (`lib/features/development/`):
  - `agent_dialog.dart` reads a question and its choices from the bottom of a screen.
  - `development_models.dart` holds the session info, the observation and its state (working, asking, ready), the feed entries and the failures.
  - `development_service.dart` sends the Python program on stdin (`list` and `observe`). It answers a question (re-read, Up/Down, verify, Enter) and stops the agent (Escape while working).
  - `development_session.dart` is a `ChangeNotifier` per open session. It polls every 2.5 s while visible, asks the copilot once per finished Claude Code turn, and sends answers, prompts and options only on the owner's tap. The supervisor's exchange is the session's `CopilotConversation`, shared with the terminal's copilot panel.
  - `development_page.dart` is the first tab: server card with Conectar, the agents on the server matched to projects by folder, empty and welcome states, and the Agents button. `development_session_page.dart` is the live view: state bar with Detener, conversation or screen, question card, supervisor card, and a box that sends to the agent or asks the copilot. It also opens the terminal, recording sessions from other devices.
- **Copilot**: replies may carry up to three options, `[PROMPT: title]…[/PROMPT]`. `CopilotMessage.options` and `choices` hold them, the panel shows one card per option, and sent state is tracked per option. `EditPromptDialog` is public and shared with Desarrollo.
- **Navigation**: the tabs are Desarrollo (initial), Home, Servers, Projects and Settings. Agents opens from Desarrollo, and Home's third step points to Desarrollo.
- **Theme** (`lib/app/agentdeck_theme.dart`): a dark warm palette (`AgentDeckColors`, `agentDeckColorScheme`) with an ember orange primary, gold secondary and teal tertiary. It rounds cards (16), buttons and inputs (12) and dialogs (20), and uses floating snackbars. Home and the notification center use the palette instead of fixed blues.

See ADR-027, ADR-028, SECURITY_MODEL § Device transfer surface and § Desarrollo surface.

## Forja (2026-12-24)

`lib/features/forja/`:
- `domain/`: `forja_models.dart` (records with tolerant parsing), `forja_api.dart` (the `ForjaApi` contract and `ForjaFailure`, with messages for the owner), `forja_address_repository.dart`, and `forja_diff_files.dart`, which splits a task's diff and reuses `GitDiffParser`.
- `infrastructure/`: `HttpForjaApi` (`dart:io`, JSON and Server-Sent Events) and `FileForjaAddressRepository`.
- `application/`: `ForjaService` (address, token, checked save), `ForjaLive` (events with reconnection from the cursor) and `ForjaTaskController` (one task: log, progress, stop, revert).
- `presentation/`: projects, new project, project, task, changes, site and settings pages. `ForjaSitePage` is the only user of `webview_flutter`. `ForjaFailureCard` shows every failure with its title, what to do and the button for it.

`AgentDeckServices.forja` composes it. `NavigationShell` opens it from Desarrollo and Home, and Settings opens its configuration. It does not use the SSH connection.

`NavigationShell` listens to notification taps: the route `forja` opens `ForjaPage` with that task on top. Other routes still just open the app.

See ADR-029, ADR-030 and SECURITY_MODEL § Forja surface.
