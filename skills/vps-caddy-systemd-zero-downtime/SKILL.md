---
name: "vps-caddy-systemd-zero-downtime"
description: "Deploy zero-downtime self-hosted Linux services on $5-$20 VPS instances using Caddy 2 automatic HTTPS and active health checks, hardened systemd units, atomic symlink releases, UFW/SSH lockdown, and verified Restic backups."
version: "1.0.0"
category: "08-devops-cloud-containers"
tags: ["vps", "caddy", "systemd", "linux-hardening", "zero-downtime", "backups"]
globs: ["**/Caddyfile", "**/*.service", "deploy/**/*.sh", "ops/**/*.sh", "infra/**/*.sh"]
---

# Zero-Downtime Linux VPS: Caddy 2, Systemd & Atomic Releases

## When to Activate
- Deploying, hardening, or operating self-hosted web apps, APIs, workers, and Postgres databases on `$5–$20/mo` Ubuntu/Debian Linux VPS instances (Hetzner, DigitalOcean, Vultr, AWS Lightsail).
- Replacing fragile `pm2` / `screen` / in-place `git pull && npm run build` scripts with zero-downtime blue/green Caddy upstreams, sandboxed `systemd` units, and instant 1-second symlink rollbacks.
- Locking down SSH/UFW perimeters and automating encrypted offsite `pg_dump` + Restic backups.

## Why Default LLM Output Fails
- **In-place build downtime:** Running `git pull && pnpm install && pnpm build && systemctl restart` directly inside `/var/www/app` serves half-compiled broken assets during the build and leaves the site completely down (`502 Bad Gateway`) whenever a build fails or the service restarts.
- **Unprivileged security gaps:** Running Node/Python processes as `root` without `systemd` filesystem sandboxing (`ProtectSystem=strict`, `NoNewPrivileges=true`), or binding backend ports (`3000`, `5432`, `6379`) to `0.0.0.0` instead of `127.0.0.1` (remember Docker bypasses `ufw` iptables chains by default!).
- **Missing reverse-proxy failover:** Pointing Nginx/Caddy at a single port with no `/healthz` active probe or `lb_try_duration`, dropping every in-flight user request during deploys.
- **Unverified local-only backups:** Writing a naive cron `pg_dump > /backups/db.sql` onto the **same disk** without `set -euo pipefail`, offsite encryption, retention pruning, or dead-man's-switch failure alerts.

## Production Patterns

### 1. Caddy 2 Automatic HTTPS, Security Headers & Dual-Slot Zero-Downtime Proxy
Caddy provisions/renews Let's Encrypt TLS certificates automatically, enforces HSTS and Zstd compression, and load-balances across two local loopback slots (`127.0.0.1:3001` blue / `127.0.0.1:3002` green) with active `/healthz` probing so traffic shifts cleanly with zero dropped requests.

```caddyfile
# /etc/caddy/Caddyfile
app.example.com {
    encode zstd gzip

    request_body {
        max_size 15MB
    }

    header {
        Strict-Transport-Security "max-age=63072000; includeSubDomains; preload"
        X-Content-Type-Options "nosniff"
        X-Frame-Options "DENY"
        Referrer-Policy "strict-origin-when-cross-origin"
        -Server
    }

    reverse_proxy 127.0.0.1:3001 127.0.0.1:3002 {
        lb_policy first
        lb_try_duration 5s
        lb_try_interval 150ms
        health_uri /healthz
        health_interval 3s
        health_timeout 2s
        fail_duration 10s
    }
}
```

### 2. Hardened Parameterized `systemd` Template Unit + Atomic Symlink Release Swap
Run two lightweight parameterized instances (`acme-web@3001.service`, `acme-web@3002.service`) pointing at `/opt/acme/current`, locked down with strict `systemd` kernel namespaces and a `0600` `EnvironmentFile`.

```ini
# /etc/systemd/system/acme-web@.service
[Unit]
Description=Acme Web Service (port %i)
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=simple
User=acme
Group=acme
WorkingDirectory=/opt/acme/current
EnvironmentFile=/etc/acme/production.env
Environment=NODE_ENV=production
Environment=HOST=127.0.0.1
Environment=PORT=%i
ExecStart=/usr/bin/node /opt/acme/current/dist/server.js

Restart=always
RestartSec=2
KillSignal=SIGTERM
TimeoutStopSec=25

# Sandboxing & privilege lockdown
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
ReadWritePaths=/var/lib/acme

[Install]
WantedBy=multi-user.target
```

```bash
#!/usr/bin/env bash
# /opt/acme/bin/deploy-release.sh <git-sha-tarball> <git-sha>
set -euo pipefail

TARBALL="$1"
SHA="$2"
BASE="/opt/acme"
REL_DIR="${BASE}/releases/${SHA}"

mkdir -p "$REL_DIR"
tar -xzf "$TARBALL" -C "$REL_DIR"

# 1. Atomically swap /opt/acme/current symlink via rename(2) (mv -Tf)
ln -sfn "$REL_DIR" "${BASE}/current.next"
mv -Tf "${BASE}/current.next" "${BASE}/current"

# 2. Rolling restart slot 3002 first, wait for /healthz 200 OK, then cycle slot 3001
for port in 3002 3001; do
  sudo systemctl restart "acme-web@${port}.service"
  for attempt in $(seq 1 30); do
    if curl -fsS --max-time 1 "http://127.0.0.1:${port}/healthz" >/dev/null; then
      break
    fi
    if [ "$attempt" -eq 30 ]; then
      echo "ERROR: Slot ${port} failed health check on SHA ${SHA}" >&2
      exit 1
    fi
    sleep 0.5
  done
done

# 3. Retain last 5 releases for instant 1-second rollback; prune older directories
ls -1dt "${BASE}/releases/"* | tail -n +6 | xargs -r rm -rf
```

### 3. Host Lockdown & Verified Encrypted Offsite Backups (`pg_dump` + Restic)
1. **SSH & Firewall:** Set `PermitRootLogin no`, `PasswordAuthentication no` in `/etc/ssh/sshd_config.d/99-hardening.conf`; enable `ufw default deny incoming`, allowing **only** `22/tcp`, `80/tcp`, `443/tcp` (`443/udp` for HTTP/3). Bind Postgres (`listen_addresses = '127.0.0.1'`) and Redis strictly to loopback.
2. **Offsite Encrypted Backup Script (`/etc/cron.daily` or `systemd.timer`):**
```bash
#!/usr/bin/env bash
# /opt/acme/bin/backup-offsite.sh
set -euo pipefail
source /etc/acme/restic.env # chmod 0600: RESTIC_REPOSITORY (S3/B2), RESTIC_PASSWORD, HEALTHCHECK_URL

pg_dump --format=custom --no-owner "$DATABASE_URL" \
  | restic backup --stdin --stdin-filename postgres-acme.dump --tag automated

restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune
restic check --read-data-subset=5%
curl -fsS --max-time 10 "$HEALTHCHECK_URL" >/dev/null
```

## Hard Rules (NEVER)
- **NEVER build or run `git pull` / `npm install` directly inside the live serving directory.** Build immutable artifacts in CI (or an isolated `releases/<sha>` directory) and switch `/current` atomically with `mv -Tf`.
- **NEVER run application processes as `root` or bind databases, Redis, or upstream app ports to `0.0.0.0`.** Always bind internal services to `127.0.0.1` (especially if Docker is installed on the same VPS, since Docker `PORTS` bypass `ufw`).
- **NEVER leave SSH password login or `PermitRootLogin yes` enabled** on public IPv4/IPv6 interfaces.
- **NEVER store production secrets in world-readable unit files or command-line flags** (visible in `ps aux`). Place secrets in `/etc/<app>/production.env` owned by `root:root` with mode `0600`.
- **NEVER consider backups working until they are encrypted offsite, monitored by a dead-man's-switch heartbeat, and tested via `pg_restore` into a scratch database.**

## Verification Gate
1. Confirm `ss -tulnp` shows only SSH (`:22`) and Caddy (`:80`, `:443`) listening on public interfaces (`0.0.0.0` / `[::]`), while app slots and databases bind solely to `127.0.0.1`.
2. Run continuous `curl` probes (10 req/s) during `deploy-release.sh` and confirm `0` non-`200` responses occur across the full rolling restart.
3. Run `systemd-analyze security acme-web@3001.service` to verify sandboxing directives are active and test rolling back `/opt/acme/current` to the previous release directory in `<2s`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
