# AgentDeck Push Relay Deployment Guide

## Overview

The **AgentDeck Push Relay** is a standalone, lightweight daemon responsible for maintaining the iOS device registry, caching Apple provider authentication tokens (JWT / ES256), and forwarding notifications to APNs over HTTP/2.

---

## 1. Directory Structure & Permissions (H1.2)

Installed and kept consistent by `deploy/vps/provision.sh` and `install-release.sh` (see `docs/06-research/VPS_DEPLOYMENT.md`).

| Path | Purpose | Mode | Owner |
|---|---|---|---|
| `/usr/local/bin/agentdeck-push-relay` | symlink to `/opt/agentdeck/current/server/agentdeck-push-relay` | `0755` | `root:root` |
| `/etc/agentdeck/push-relay.json` | configuration (companion secret) | `0600` | `agentdeck-relay` |
| `/var/lib/agentdeck/relay/push-relay.db` | SQLite database (systemd `StateDirectory`) | dir `0700` | `agentdeck-relay` |
| `/etc/agentdeck/secrets/AuthKey.p8` | Apple APNs provider key (future stage, not provisioned yet) | `0400` | `agentdeck-relay` |

`agentdeck-relay` is a system user with no shell and no home. The relay listens only on `127.0.0.1:8443`; Caddy (user `caddy`) owns ports 80/443.

---

## 2. Configuration (`push-relay.json`)

```json
{
  "schemaVersion": 1,
  "server": {
    "host": "127.0.0.1",
    "port": 8443,
    "databasePath": "/var/lib/agentdeck/relay/push-relay.db",
    "lockPath": "/run/agentdeck/push-relay.pid"
  },
  "apns": {
    "enabled": true,
    "environment": "production",
    "teamId": "ABCDE12345",
    "keyId": "KEY9876543",
    "bundleId": "com.forjaloop.agentdeck",
    "privateKeyPath": "/etc/agentdeck/secrets/AuthKey.p8"
  },
  "security": {
    "mode": "production",
    "companionSecrets": {
      "cmp_srv_prod_1": "<random secret, 32+ chars>"
    }
  }
}
```

Fail-closed rules enforced at startup (the relay exits with code 2 otherwise):

- `security.mode` defaults to `production`; it requires at least one companion secret (>= 16 chars).
- `server.host` must be a loopback address. **TLS is terminated by Caddy**, not by the Python process.
- On POSIX the config file must not be readable by group/others (`chmod 600`).
- `security.mode: "development"` is for local labs only and is loopback-only.

---

## 2a. Real APNs (H2)

With `apns.enabled: true` the relay delivers through Apple over HTTP/2 (`curl`) with an ES256 provider token (`openssl`). Enable it with `deploy/vps/configure-apns.sh` rather than by hand; it installs the key, writes this block, verifies and rolls back on failure:

```json
"apns": {
  "enabled": true,
  "teamId": "<10-char Team ID>",
  "keyId": "<10-char APNs key ID>",
  "bundleId": "com.forjaloop.agentdeck",
  "environments": ["production"],
  "privateKeyPath": "/etc/agentdeck/secrets/AuthKey.p8"
}
```

`environments`: `production` for TestFlight/App Store builds; add `sandbox` only for development-signed builds. The relay refuses to start if the key, IDs, signing or curl HTTP/2 do not check out. Diagnostics: `sudo -u agentdeck-relay agentdeck-push-relay apns check -c /etc/agentdeck/push-relay.json` (offline) and `... apns send-test --installation-id <id>` (one real alert).

---

## 2b. TLS with Caddy

The relay listens on `127.0.0.1:8443` over plain HTTP. Caddy terminates TLS and proxies `/v1/*` (see `server/caddy/Caddyfile.example`; not validated against a real Caddy in this repository). Both clients refuse `http://` for non-loopback hosts, so the iPhone and any remote Companion must use the `https://` Caddy name. A Companion on the same host may use `http://127.0.0.1:8443` directly.

The app supports **one relay per origin** (`https://relay.example.com` or `https://relay.example.com:8443`; plain HTTP only for loopback labs). Paths, query strings and credentials in the URL are rejected. The relay URL is entered in the app (Settings -> Push Notifications) and stored non-secretly on the phone; it is empty until configured.

## 2c. Pairing and revoking devices

No endpoint creates credentials; an administrator on the relay host does:

```bash
# 1. Generate a one-time code (expires in 10 minutes, shown once, never stored in plaintext)
sudo -u agentdeck-relay agentdeck-push-relay pairing create -c /etc/agentdeck/push-relay.json
# 2. Enter the code in AgentDeck (Notification settings -> Pair with code)
# 3. Inspect / revoke
sudo -u agentdeck-relay agentdeck-push-relay installations list -c /etc/agentdeck/push-relay.json
sudo -u agentdeck-relay agentdeck-push-relay installations revoke <installationId> -c /etc/agentdeck/push-relay.json
```

The app stores the resulting installation token in the iOS Keychain; the relay stores only its SHA-256. Registering, updating and removing APNs tokens requires that token.

Upgrading an existing relay database: devices registered by the old unauthenticated protocol are disabled once at first start and must pair again.

---

## 3. Systemd Service Unit

The unit lives in the repository: `server/agentdeck-push-relay.service` (installed to `/etc/systemd/system/` by `provision.sh`). It runs as `agentdeck-relay`, keeps its database in `StateDirectory=agentdeck/relay`, and uses `ProtectSystem=strict`, `ProtectHome=true`, `PrivateTmp=true`, `PrivateDevices=true`, `NoNewPrivileges=true`, `MemoryDenyWriteExecute=true` and related hardening. Validated under real systemd in the H1.2 lab (`tool/vps_systemd_lab_docker.ps1`).
