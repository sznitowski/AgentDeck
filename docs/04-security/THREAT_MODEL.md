# Threat Model & Risk Analysis

## 1. Assets

1. **Host & Authentication Credentials**: SSH passwords, OpenSSH/PEM private keys, and key passphrases.
2. **Host Trust Integrity**: Known host keys, SHA256 fingerprints, and revocation records.
3. **APNs Provider Credentials**: Apple `.p8` private authentication key, Team ID, and Key ID.
4. **Device Routing Identifiers**: APNs device tokens and installation UUIDs.
5. **Companion-to-Relay Ingestion Secrets**: Shared pre-shared keys (PSK) between Server Companions and Push Relay.
6. **Remote Infrastructure & Code**: Managed Linux server environments, git repositories, project working directories, and production services.
7. **Session Data & Privacy**: Terminal streams, agent prompt interactions, merge conflict diffs, process tables, and lock-screen notification alerts.
8. **Panel Configuration & Owner Access**: `panel.db` and its backups (server and project configuration, the owner's scrypt password hash, SHA-256 hashes of session and device tokens, device revocations). No SSH credentials.

---

## 2. Threat Actors & Adversary Capabilities

- **Network Impostor / MITM**: Positioned between mobile client and SSH host, or between Server Companion and Push Relay, or between Push Relay and APNs. Can intercept, replay, modify, or drop packets.
- **Malicious / Compromised SSH Server**: Controlled by an attacker. Attempts to impersonate known hosts, return malicious escape sequences, manipulate filesystem hierarchies, or probe client vulnerabilities.
- **Malicious Repository / Path Injection**: Contains filenames or paths engineered to exploit shell expansion or argument injection (e.g., `-rf`, `; rm -rf /`, `$(whoami)`).
- **Physical Device Attacker (Lost / Stolen iPhone)**: Possesses physical access to an unlocked or locked device. Attempts to inspect local storage, dump memory, or extract Keychain secrets.
- **Compromised Server Companion Host**: Attacker with local user access on a managed server attempts to spoof events, inject false alerts, or access companion state.
- **Compromised Push Relay Gateway**: Attacker with access to central relay host attempts to intercept push contents or send fraudulent APNs alerts.

---

## 3. Threat Scenarios & Mitigations

| Threat | Risk | Mitigation in AgentDeck | Residual Risk |
|---|---|---|---|
| **Host Impersonation (MITM on SSH)** | High | Strict host fingerprint verification via `HostTrustService`. Known hosts pinned by hostname/port/algo/SHA256. Changed or revoked fingerprints fail closed immediately without bypass options. | First-time trust requires user to verify fingerprint out-of-band. |
| **Credential Theft from Storage** | High | Passwords and private keys stored strictly in OS Keychain (`unlocked_this_device`, no cloud sync). Profiles contain only opaque UUID references. No plaintext JSON storage. | Transient key strings in Dart process memory during active authentication handshake. |
| **APNs Provider Key Compromise** | Critical | `.p8` signing key resides exclusively in Push Relay deployment; never committed to git, never sent to mobile, never deployed to managed Linux servers. | Requires secure filesystem permissions (`chmod 0600`) and environment mounting on relay host. |
| **Command & Argument Injection** | High | Pure SFTP file operations (no `rm`, `cat`, `mkdir` shell calls). `AgentCommandSafety`, `GitCommandSafety`, and `ServerOpsCommandSafety` enforce strict regex validation, argument array execution (`shell=False`), and POSIX single-quote escaping. | Free interactive shell in `TerminalPage` operates with full permissions of the remote SSH user. |
| **Lock-Screen Privacy Leakage** | Medium | `NotificationPolicy` provides 3 privacy preview modes (`Full`, `Project Only`, `Generic`). Payloads exclude terminal output, prompt bodies, diff chunks, environment variables, and passwords. | Full preview mode displays project name and sanitized summary. |
| **Event Spoofing & Replay** | Medium | Push Relay validates companion shared secrets over TLS. End-to-end deduplication keyed by `eventId` prevents alert spam or replay loops. | Central relay availability required for real-time push ingestion. |
| **Unregistered Device Accumulation** | Low | Push Relay parses APNs HTTP 410 (`Unregistered`) responses and immediately deactivates invalid device tokens in SQLite registry. | Initial notification dispatch before APNs registers token revocation. |
| **Accidental Production Destruction** | High | Persistent red `PRODUCTION` banners on production environments. Destructive operations (file delete, process kill, service restart, agent termination) require affirmative dialog confirmation showing exact unabbreviated target paths. | User can intentionally confirm destructive actions. |
| **Stale Push State Desynchronization** | Medium | Push notification acts strictly as an ephemeral wake-up signal. Tapping a notification opens AgentDeck and triggers canonical catch-up synchronization with Server Companion journal (`events.jsonl`). | Delay between push display and mobile network reconnection. |
| **Companion Daemon Starvation / Loop** | Low | Single-instance lock via `fcntl.flock`. Non-blocking outbox queue with exponential backoff retry. Read-only observation never writes to managed repositories. | Host-level resource exhaustion if host is severely degraded. |
| **Panel Login Brute Force / Lockout** | Medium | scrypt owner password (≥12 chars), global failure limiter (10/min → 429), sessions hashed server-side, `SameSite=Strict` cookie and CSRF header + same-origin check. Deployed behind a tailnet-only Caddy rule (ADR-023): Internet clients get 404 before reaching the panel. | A device inside the owner's tailnet (or a compromised Tailscale account) can still try passwords and delay the owner's login through the global limiter. |
| **Pairing Code / Device Token Theft** | Medium | Code is one-time, 10-minute, 80-bit and stored as a hash; device tokens are hashed, read-only (snapshot) and revocable from the panel; the phone keeps the token in the Keychain. | A stolen token reads server/project configuration (no credentials) until revoked. |
| **Restore Reviving Revoked Devices** | Medium | `panel-restore.sh` carries every revocation from the live database into the restored copy (also with a leftover rollback journal, applied to a private copy), deletes owner sessions and unused pairing codes, and keeps the replaced database root-only. Tested in the lab with a device revoked after the backup, with and without a leftover journal. | If the live database is unreadable, revocations made after the backup cannot be carried over; the script warns and the owner must revoke again. Devices paired after the backup must pair again. |
| **Panel Backup Leak** | Low | Backups are root-only (0600 in a 0700 directory) and hold only hashes: device and session tokens are 256-bit random values stored as SHA-256; the owner password is a scrypt hash. Off-host copies are a manual, documented step. | A leaked backup reveals server/project configuration and allows offline guessing of the owner password (slowed by scrypt and the 12-character minimum): change the password if a copy leaks. |
| **Tailnet Dependency / Exposure** | Low | The panel is reachable only through Tailscale; the relay and the Companion do not depend on it. Owner login and device tokens are still required inside the tailnet. | A Tailscale outage blocks the panel (local profiles keep working). Machine and tailnet names appear in public Certificate Transparency logs. |
| **Malicious Panel Snapshot** | Medium | Strict parsing (ids, ports, absolute paths, lengths, control characters, references); the user reviews the plan before applying; device-only data (credentials, host trust, tmux, agents) is never changed by sync. | A compromised panel can rename or repoint records; connecting still requires fingerprint approval for a new host. |
| **Copilot Prompt Injection** | Medium | Agent output and the transcript go in tagged sections whose tags are neutralized inside the content; the system prompt treats both as data; the copilot runs with no tools, MCP servers or saved session; a proposed prompt reaches the agent only after the owner reads it and taps send. | Text in a repository or a tool's output can steer the suggested prompt. The owner must read prompts before sending them, especially when the agent runs in auto mode and acts without asking. |
| **Copilot Data Exposure** | Low | The owner's own subscription and SSH connection; bounded context (screen 6,000, transcript 16,000, history 10,000 characters); server reads limited to Claude Code's session `.json` files and the matching conversation file; nothing stored on the device or logged. | Each question resends recent agent output to Anthropic, including any secret the agent printed on screen; for Codex and other agents Anthropic is a new destination. |
| **Copilot Keystrokes into a Prompt** | Low | Paste only on the owner's tap; nothing sent while the screen shows a confirmation or option prompt or the agent works (screen patterns plus Claude Code's session `status`); bracketed paste; control characters removed. | A prompt layout the patterns do not recognize (a new Claude Code or Codex version, another agent) could take the Enter; an idle agent does not open prompts on its own. |
| **Transfer Package Leak** | Medium | AES-256-GCM; scrypt (N = 2^15, r = 8, 32 MiB per guess) over an 80-bit one-time code shown only on the sending device and typed by the owner; 30-minute validity checked on import; strict validation and a preview before anything is written. | Whoever gets both the package and the code gets every server credential in it. Never send the code through the same channel as the package. The expiry is an app check, not a cryptographic one. |
| **Transfer Mailbox** | Low | Owner-only directory and file (umask 077) in the owner's home; one package at a time; deleted after a successful import; fixed file-name pattern; the package is encrypted. | Root or the owner's Unix account can copy a package left there, but it is unreadable without the code. A planted package fails to open with the code shown on the owner's device. A package never imported stays until the next one replaces it. |
| **Dialog Answer Misfire** | Medium | Answers only on the owner's tap; the same question and choices are re-read before moving; the selection is verified before Enter; arrow keys only; second confirmation for permission-widening choices and on production servers. | A new interface layout may be misread, and the screen view and terminal remain. A question that replaces another in the few hundred milliseconds between the last check and the Enter could take it. |
| **Supervisor Proposals** | Medium | Same defenses as Copilot Prompt Injection; one request per finished turn; proposals never sent without a tap; the supervisor never answers questions; automatic proposals can be turned off. | The supervisor reads agent output after every turn, so a hostile repository can steer its options. The owner must read an option before sending it, more so when the agent runs in auto mode. |
| **Cross-device Session Attach** | Low | Only names matching AgentDeck's patterns are recorded; the record is local metadata; attaching uses the same SSH account and tmux checks. | A session started from one device can be attached to or terminated from another of the owner's devices. |

---

## 4. Trust Boundaries & Separation

```
[ Mobile App (iOS) ]
       │ Authenticated SSH (Verified Fingerprint)
       ▼
[ Remote Linux Host ] ──── (Outbound HTTPS POST) ────► [ Push Relay (Central) ]
  - Companion Daemon (Non-root)                           - .p8 Provider Key
  - Monotonic Journal (events.jsonl)                      - Device Token Registry
  - Zero Inbound Ports                                    - ES256 JWT Generator
                                                                 │
                                                                 ▼ (HTTP/2 TLS)
                                                          [ Apple APNs Gateway ]
```

1. **Mobile Secure Zone**: Key material in iOS Keychain, profiles in app sandbox.
2. **Server Execution Zone**: Read-only companion running as unprivileged user; zero inbound TCP listening ports.
3. **Relay Ingestion Zone**: Dedicated central gateway for APNs token signing and device token dispatch.
4. **Transport Channels**: All traffic conducted over SSH (port 22) or HTTPS/TLS (port 443).
