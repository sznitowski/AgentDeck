# Security model

The phone is a loss-prone control surface for sensitive Linux infrastructure. SSH authenticates server and user; `ProjectProfile` provides context; `ExecutionPolicy` guides UI decisions. UI policy does not confine a free shell or remote agent. Production restrictions require least-privilege Linux accounts and server-side authorization.

M1.5 separates storage: `ServerProfile` metadata and credential references in a versioned app-support file; host algorithm, SHA256 fingerprint, timestamps and revocation in a second file; passwords, private-key text and passphrases in platform secure storage behind `SecureCredentialStore`. iOS requests Keychain `unlocked_this_device` with sync disabled. Implementation is present; Keychain/device behavior is PENDING_MACOS_VALIDATION. Metadata/trust files are not encrypted by AgentDeck. App sandbox, file protection and backup/restore effects require device review. Corrupt or unsupported data fails startup closed.

Unknown host keys require user approval with host, algorithm and fingerprint shown. Matching known keys pass; changed and revoked keys block. Normal Connect/Reconnect never replaces trust. Removing a stored key is a separate confirmed action, followed by a new independent fingerprint check. No accept-all host path or secret logging exists. The app does not start an SSH connection if storage initialization fails.

Explicit TCP/handshake/authentication timeouts and bounded cancellable reconnect remain. M1.5's manual lab harness is TEST_ONLY and does not persist secrets. Private-key material exists transiently as Dart strings; reliable memory zeroization is unavailable. iOS background/resume and live SSH interoperability remain pending. Review commands, logs, tunnels, backups and exports before later milestones.

## M2 terminal surface

The free SSH shell can execute any command permitted by the remote Unix account. The PRODUCTION label is persistent text, not an authorization boundary; least-privilege server permissions remain essential. Terminal input, output, commands, prompts, clipboard contents and credentials are not logged or persisted by AgentDeck. Copy requires a selection; Paste requires a button action and may transmit sensitive clipboard text to the remote shell. No password prompt detection, auto-fill or SSH password reuse is implemented. The terminal lab accepts only loopback and disposable credentials. PTY/shell failure never weakens host trust or silently falls back to `exec`. iOS clipboard/keyboard and background network behavior remain PENDING_MACOS_VALIDATION.

## M4 SFTP / remote files surface

1. **Pure SFTP Protocol**: All file and directory operations (list, stat, read, write, mkdir, rename, delete, rmdir) are executed strictly via standard SFTP requests. No remote shell processes (`rm`, `mv`, `cat`, `mkdir`, `scp`) are invoked, completely eliminating shell interpretation and command injection vulnerabilities.
2. **No Sudo or Privilege Escalation**: Operations are governed entirely by the remote user's Unix permissions. If an operation is rejected by the server filesystem, AgentDeck maps the response to a typed `permissionDenied` failure without attempting sudo or privilege escalation.
3. **POSIX Path Sanitization**: All remote file paths are normalized and joined using POSIX rules (`PosixPath`), stripping redundant separators and relative segments while validating against empty names, null bytes, and traversal anomalies.
4. **Atomic Writes**: File creation and edits write to a randomized sibling temporary file (`.agentdeck_tmp_<nonce>_<name>`) before executing an atomic SFTP rename over the target path. If the write fails or is interrupted, the temporary file is purged and the target file remains intact.
5. **Sensitive File Protections**: Known sensitive patterns (`.env`, `*.pem`, `*.key`, `id_rsa`, `id_ed25519`, `credentials*`) trigger a prominent security warning in the viewer. File contents and secret keys are never logged, indexed, cached, or included in activity telemetry.
6. **Production Guardrails**: When connected to a server tagged as `production`, a persistent `PRODUCTION` banner is displayed across all file views. Destructive actions (`delete`, `overwrite`) require explicit dialog confirmation displaying the exact, unabbreviated remote target path.

## M5 Agent orchestration surface

1. **Zero Shell Injection**: `AgentCommandSafety` strictly validates binary candidates (`^[a-zA-Z0-9_\-\.\/]+$`), blocks metacharacters (`;`, `&&`, `|`, `$()`, backticks, newlines), escapes extra arguments using POSIX single quotes (`'arg'`), and sanitizes tmux session names (`ad_agent_<provider>_<project>_<nonce>`).
2. **No Automatic Approvals**: AgentDeck never answers an agent's prompts on its own: no automated responses, no automatic command confirmations, no default "yes", and the copilot never answers. Every answer is the owner's. It is typed in `TerminalPage`, or, since ADR-028 (amended 2026-12-23 at the owner's request), it is a tap on a choice that Desarrollo reads from the agent's screen. The app sends that tap as arrow keys and Enter, only after checking that the same question is still shown and that the selection landed on the chosen choice. Choices that widen permissions, and every answer on a production server, ask for confirmation first.
3. **Zero Agent Credentials Stored**: AgentDeck does not store, request, or persist LLM provider credentials (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, etc.) or cloud tokens. The remote CLI agent relies exclusively on existing preconfigured environment/auth files on the Linux server.
4. **Bounded Buffer Observation**: Output classifiers inspect only the most recent ~15–30 lines of terminal output strictly for interaction detection (`WAITING_USER`). Agent conversation logs, code snippets, diff outputs, and terminal streams are never persisted to disk or included in telemetry/logging.
5. **Session Disconnection Resilience**: Mobile network drops or app restarts never terminate remote agent jobs. Execution continues safely within managed tmux sessions.
6. **Production Guardrails**: Running or terminating agent instances on servers designated as `production` requires explicit confirmation dialogues and displays persistent visual badges.

## M6 Git operations surface

1. **Strict Command Isolation**: All Git operations execute via `git -C <workingDirectory>` without subshell spawning or shell operators (`&&`, `;`, `|`).
2. **Path Option Injection Protection**: All file path parameters in `git add`, `git restore`, and `git diff` are prefixed with `--` to prevent filenames starting with `-` from being parsed as CLI options.
3. **No Arbitrary Commands**: UI allows only bounded, whitelisted operations (`status`, `log`, `diff`, `add`, `restore --staged`, `commit`). Arbitrary Git command input is strictly rejected.
4. **No Destructive Commands**: Destructive operations (`reset --hard`, `clean -fd`, `checkout -- .`, `branch -D`) are completely excluded from `GitService`.
5. **No Credential / Token Capture**: AgentDeck does not manage or store Git tokens (GitHub PAT, GitLab token, deploy keys) or alter `credential.helper`.
6. **No Remote Side Effects**: Remote network operations (`push`, `push --force`, `fetch`, `pull`, `rebase`) are explicitly deferred. M6 operations are strictly local to the remote server repository.
7. **No Diff Persistence or Secret Logging**: Diffs are parsed and rendered ephemerally in-memory. Sensitive files (`.env`, `*.key`, `*.pem`, `credentials*`) trigger explicit warning alerts before diff rendering.
8. **Production Guardrails**: Mutating operations (stage, unstage, commit) on projects in `production` require affirmative confirmation dialogues showing the exact project and file path.

## M7 Server operations surface

1. **Strict Command Isolation**: Only whitelisted, non-destructive discovery and systemd management commands are executed (`cat /proc/...`, `uname`, `df -P -k`, `ps -eo ...`, `systemctl list-units`, `systemctl show`, `systemctl start/stop/restart`). Arbitrary shell execution from UI is strictly blocked.
2. **Process Command-Line Privacy**: Process enumeration is restricted to executable basename (`comm`) rather than full argument strings (`args`) to prevent accidental discovery, display, or persistence of secrets, database credentials, or tokens passed via CLI flags.
3. **Zero Sudo / Privileged Auto-Escalation**: AgentDeck never requests, intercepts, auto-fills, or stores `sudo` passwords. Operations lacking adequate permissions fail closed with `ServerOperationFailureKind.permissionDenied`.
4. **Service Name Injection Defense**: Service identifiers must match `^[a-zA-Z0-9_\.\-@]+$`. Shell control characters (`;`, `&&`, `|`, `` ` ``, `$()`, newlines, spaces) are rejected before command construction.
5. **Production Guardrails**: Service mutations (`start`, `stop`, `restart`) on `production` servers display persistent `PRODUCTION` warning badges and require explicit dialog confirmation with the exact service name and host before execution.
6. **Ephemeral Metrics & No Secret Dumps**: Kernel metrics snapshots and process tables reside strictly in ephemeral memory and are never persisted to disk or included in log telemetry. Commands dumping environment variables (`env`, `printenv`, `/proc/<pid>/environ`) are strictly excluded.

## M8 Event & Notification Core surface

1. **Zero Secret Persistence**: Event storage in `agentdeck_events.json` strictly records sanitized identifiers, timestamps, and high-level summaries. Terminal outputs, prompt bodies, full diffs, command arguments, tokens, and credentials are completely excluded.
2. **Lock Screen Privacy Modes**: Notifications support 3 privacy modes (`full`, `projectOnly`, `generic`). In `generic` mode, all project and agent identifiers are masked on the lock screen (e.g. "AgentDeck requires your attention").
3. **No Automated Remote Mutation from Notifications**: Deep actions (`Respond`, `View Conflicts`, `Inspect Server`, `Reconnect`) navigate the user to interactive UI screens with proper confirmations and human review; no remote execution or agent approvals are triggered automatically.
4. **Bounded Event Retention**: The event store automatically enforces a strict cap of 200 events, discarding the oldest entries via FIFO rotation to prevent unlimited storage growth or accidental historical footprint accumulation on device.

## M8.5 Server Companion surface

1. **Non-Root / Least Privilege Execution**: The companion runs as an unprivileged service user (`agentdeck` or the SSH operator user) with empty Linux capabilities (`CapabilityBoundingSet=`). It requires no `sudo` privileges, `CAP_SYS_ADMIN`, or access to `docker.sock`.
2. **Zero Network Port Exposure**: The companion does not listen on any public or loopback TCP ports (no HTTP/gRPC server). All communication is conducted via authenticated, host-verified SSH command execution (`agentdeck-companion events --after <sequence>`).
3. **Read-Only / No Auto-Approval**: The companion strictly observes server state. It never sends input (`yes`, `approve`, `continue`) to active agent CLI prompts and never executes mutating Git commands (`git add`, `git commit`, `git push`, `git reset`).
4. **Command Injection Defense**: All internal process executions (`tmux`, `git`) use explicit argument arrays via `subprocess.run(..., shell=False)`. CLI argument parsing strictly validates integer sequences, project IDs, and paths.
5. **No Secret / Environment Dumping**: The companion never reads or logs environment variables (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, etc.), process environments (`/proc/<pid>/environ`), or full terminal transcripts. The journal records only high-level transition events.
6. **Bounded Journal & Single-Instance Lock**: The journal file (`events.jsonl`) is constrained by count (1,000 events) and age (7 days). Single-instance locking via `fcntl.flock` prevents concurrent execution and duplicate sequence collisions.

## M9 Push Relay & APNs Security Surface

1. **Four Explicit Trust Boundaries**:
   - **Mobile Client**: Generates and stores its own `InstallationIdentity` (UUID). Keeps SSH credentials in iOS Keychain. Never receives APNs `.p8` private keys.
   - **Server Companion**: Operates on managed Linux hosts with zero open inbound TCP ports. Never accesses APNs `.p8` keys. Sends sanitized event envelopes outbound to the Push Relay over TLS.
   - **Push Relay**: Central service that holds the APNs `.p8` key and signs short-lived ES256 JWT tokens. Maintains an isolated SQLite database for device tokens and dedup records. Never executes SSH commands or accesses remote server code.
   - **Apple APNs**: Direct Apple infrastructure receiving HTTP/2 push requests authenticated with provider JWTs.
2. **APNs Private Key (.p8) Isolation**:
   - `.p8` keys must never be committed to git, copied to Docker images, stored in client code, or placed on managed Linux hosts.
   - Push Relay reads `.p8` keys only from an external, restricted-permission path (e.g. `chmod 0600`) specified at runtime via environment variable or secure config.
3. **Device Token Privacy**:
   - APNs device tokens are sensitive routing identifiers. They are never printed in plain text, logged in application telemetry, or exposed in public logs.
   - Push Relay logs only 8-character masked tokens (`f40f...78ad`).
4. **Zero Transcript / Secret Leakage in Push Payloads**:
   - Push notification alert payloads strictly follow user privacy policies (`full`, `projectOnly`, `generic`).
   - Terminal outputs, agent prompt bodies, diff chunks, code paths, and command lines are strictly stripped before payload creation.
5. **Deduplication & Idempotency**:
   - Ingested events are recorded in `processed_events` by `eventId`. Duplicate transmissions from companions retrying over network drops are acknowledged without triggering double push alerts to devices.
6. **Automatic Token Invalidation (410 Cleanup)**:
   - When APNs responds with HTTP 410 (`Unregistered`) or `BadDeviceToken`, the Push Relay immediately deactivates the device registration in the database, preventing stale token accumulation or retry storms.

## H4 Private web panel and device sync surface

1. **Configuration only**: the panel stores names, hosts, ports, usernames, environments, expected SSH method, paths, repository URLs, branches and preferred agents. Fields that look like credentials are rejected, and repository URLs with userinfo (embedded tokens) are refused. SSH secrets stay in the iPhone Keychain.
2. **Owner authentication**: single owner, scrypt password (minimum 12 characters), hashed session cookie (`HttpOnly`, `SameSite=Strict`, 12 h; `__Host-`, `Secure` and HSTS with `--production`). State-changing requests need the `X-AgentDeck-Panel` header and a same-origin `Origin`. Login and pairing failures are rate-limited (10 per minute, 429).
3. **Device pairing**: one-time 80-bit code, 10-minute expiry, atomic single use, hash-only storage. The device token is revocable, stored hashed, limited to reading the snapshot, and kept on the phone in the Keychain by panel origin. Revocation or a 401 deletes the token and keeps local data.
4. **Transport and exposure**: loopback bind only (refuses other interfaces); production refuses to start without an owner password and expects Caddy TLS. The app accepts only HTTPS for remote origins, sends no credentials over redirects (redirects are not followed) and caps responses at 2 MB. When deployed (ADR-023), Caddy passes only loopback and the owner's Tailscale ranges (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) to the panel and answers 404 to everyone else, so the owner login is not reachable from the Internet; inside the tailnet the owner password and device tokens are still required. The relay stays public.
5. **No secret logging**: request logs contain method and a route label with ids masked; bodies, query strings, headers, cookies, codes and tokens are never logged.
6. **No remote execution**: the panel never connects to managed servers and runs no commands. Imported records cannot trigger SSH; connecting still requires a stored credential and host fingerprint approval.
7. **Process isolation (deployment)**: the panel runs as its own system user `agentdeck-panel` (no shell, no home), separate from the relay and the development user, with the relay's systemd sandbox (`ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`, `NoNewPrivileges`, `UMask=0077`, memory and CPU limits). Its database is `agentdeck-panel` 0600 in a 0700 directory. The health check fails if the port leaves loopback or the database stops being private.
8. **Backups and restore**: copies are taken with SQLite's online backup API, verified before they are kept, and stored root-only (0700 directory, 0600 files). A restore keeps every revocation present in the live database (a leftover rollback journal is applied to a private copy first; an unreadable database triggers an explicit warning), deletes all owner sessions and unused pairing codes, keeps the replaced database root-only, and reverts automatically if the restored panel is unhealthy. A release that cannot read the database's schema is refused before switching.

## Prompt copilot surface (ADR-026)

1. **No new credential**: the copilot runs `claude -p` on the agent's server with the owner's Claude subscription, which is already signed in there. AgentDeck stores, requests and passes no Anthropic key or token. The command's arguments are constants plus the validated project folder, within the transport's limits (16 arguments of at most 4,096 characters, no newlines). Text from the agent and from the owner goes only on stdin (at most 64,000 bytes), never in an argument.
2. **No tools for the copilot**: `--tools ""` (no file, shell or web tools), `--strict-mcp-config` (no MCP servers from settings), `--no-session-persistence` (the copilot's run is not saved on the server) and a fixed system prompt. It can only return text.
3. **Data sent to Anthropic**: each question sends the following under the owner's subscription:
   - the agent's pane (last 200 lines, at most 6,000 characters sent);
   - for Claude agents, Claude Code's recent conversation (at most 16,000 characters);
   - the earlier exchange (12 messages, 10,000 characters);
   - the request.

   For Claude agents this is output Anthropic has already processed. For Codex and other agents it is a new destination. The panel says that it reads the agent's conversation and screen and uses the owner's Claude subscription.
4. **Bounded server reads**: a Python program sent on stdin (nothing is installed) opens only `~/.claude/sessions/*.json`, to find the session running in the agent's tmux session, and that session's conversation file. Of that file it reads the last 3 MB and prints at most 16,000 characters. It never opens Claude Code's `.key` files or credentials. The same files give the session's `status` before a paste.
5. **Human in the loop (M5)**: a proposed prompt reaches the agent only when the owner taps send, and the owner can edit it first. The copilot never answers confirmations. Before pasting, the app reads the visible screen and, for Claude Code, the session's `status`, and sends nothing while a confirmation or option prompt is shown or the agent works, when a prompt could appear before the Enter. The owner answers prompts in the terminal or with Desarrollo's buttons (ADR-028). The prompt goes as a bracketed paste, so its newlines do not submit it early. Control characters other than newline and tab are removed, so it cannot carry escape sequences or key codes.
6. **Prompt injection**: the transcript and the screen go in tagged sections. The same tags inside agent output are neutralized, and the system prompt tells the copilot to treat both as data and never follow instructions in them.
7. **Memory only**: the exchange is kept per agent session for the app's lifetime and is never written to disk, logs or telemetry. «Nueva conversación» clears it.

## Device transfer surface (ADR-027)

1. **Sealed package**: the bundle (servers with their secrets and verified host keys, and projects) is sealed with AES-256-GCM under a key from scrypt (N = 2^15, r = 8, p = 1, 32 MiB per guess). The salt is 16 random bytes, the nonce 12, and the header with the KDF parameters is authenticated. The code is 16 Crockford base-32 characters (80 bits) from a secure random generator, shown only on the sending device and typed by the owner on the receiving one. It is never stored, logged or sent with the package.
2. **Short validity**: a package is valid for 30 minutes, checked on open, plan and import. The check is in the app, not in the cryptography.
3. **Strict import**: a wrong code, a changed byte, an unknown version or any invalid field rejects the whole package before anything is written. The fields checked are ids, host names, ports, user names, absolute folders without `..`, repository URLs (credentials removed), lengths and control characters. The owner sees a preview first.
4. **Secrets only in secure storage**: imported secrets go to the device's secure storage (iOS Keychain, this device only, not synchronized), written before the profiles that point to them. Replaced secrets are deleted afterwards. Profiles, logs and preferences never hold secrets.
5. **Host trust kept**: an imported host key is trusted only where the device has none. A different stored key is kept and reported as a conflict, never overwritten.
6. **Server mailbox**: the sending device can leave the package in `~/.agentdeck/transfer/` on the connected server (umask 077). Earlier packages there are deleted first, and the receiving device deletes it after a successful import. The file name is checked against a fixed pattern before any read or delete. The package goes on stdin, and the name is the only argument.

## Desarrollo surface (ADR-028)

1. **Bounded reads**: a Python program sent on stdin (nothing is installed) lists AgentDeck tmux sessions (`ad_agent_*`, and `ad_<16 hex>` shells only when Claude Code runs there). For one session it reads its pane (80 lines of scrollback, at most 8,000 characters) and, for Claude Code, only `~/.claude/sessions/*.json` (files of dead processes skipped) and that session's conversation file (last 2 MB, last 80 entries, clipped). It never opens `.key` files or credentials, and its output stays under 56,000 bytes. Nothing is stored on the device.
2. **Answers only on a tap**: see M5 rule 2. The app checks the question and choices before moving, verifies the selection before Enter, and uses arrow keys only, never digits. Permission-widening choices and production servers ask for confirmation. An unreadable question is never answered by the app.
3. **Proposals never sent on their own**: the supervisor (the copilot of ADR-026) is asked once per finished Claude Code turn, or on demand. Its options reach the agent only when the owner taps Enviar, through the guarded paste. The owner can turn automatic proposals off per session.
4. **Stop**: Escape is sent only after a confirmation, while the agent works and shows no question.
5. **Sessions from other devices**: opening the terminal records a session started by another of the owner's devices, after its name passes AgentDeck's pattern check. Attaching uses the same SSH account and the existing tmux checks.
6. **Explicit connection**: Desarrollo connects only when the owner taps Conectar, and never approves an unknown host key. That still happens in Servers.

## Forja surface (ADR-029, ADR-030)

1. **Token**: stored only in the device's secure storage (iOS Keychain, this device only, not synchronized), under a reference made from the server's origin. It is never written to JSON, logs or error messages, its field is obscured, and it is cleared from the form after saving. Forgetting Forja, or changing the address, deletes it.
2. **Transport**: HTTPS with default certificate validation; plain HTTP only for loopback. Redirects are never followed, since they could carry the token elsewhere. Responses are limited to 8 MB.
3. **Reach**: Forja listens only on its server's loopback and the owner's tailnet. AgentDeck adds no exposure.
4. **Rights**: Forja enforces the token's scope (read or write). A token cannot create other tokens, and the owner can revoke it in Forja's web, which also ends its live stream.
5. **Untrusted text**: the agent's log, summaries and diffs are shown as plain text, never as links, HTML or commands.
6. **Actions**: stopping an agent and reverting a task need a confirmation.
7. **Web view**: runs the site's scripts, which may be written by an agent. It has no channel to the app, never receives the token, does not leave the site's origin in the main frame, and opens only on the configured host. Its cookie opens one site and nothing in Forja's API. Sites share an origin, so one could read what another left in the web view's storage.
8. **Alerts**: with the default privacy mode, the project's name and the start of the request go through Apple and may show on the lock screen. Settings › Push Notifications can hide them.
