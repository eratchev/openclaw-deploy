# OpenClaw Deploy — Ops Runbook

Practical reference for deploying, operating, and recovering the openclaw-deploy stack.

---

## 0. VPS Requirements

### Minimum spec

| Resource | Minimum | Recommended |
|----------|---------|-------------|
| RAM      | 2 GB    | 4 GB        |
| Disk     | 20 GB   | 40 GB       |
| Swap     | **2 GB** (required on 2 GB hosts) | 4 GB |

The OpenClaw gateway is a Node.js process. On a 2 GB host it is safe, but **only if swap is configured** — without swap, a transient allocation spike will trigger a kernel OOM death spiral.

### Node.js heap and container memory

`docker-compose.yml` defaults to a 1536 MB V8 heap and a 2 GB container limit. Both are configurable in `.env` on the VPS — no need to edit `docker-compose.yml`:

```bash
# .env on VPS (optional overrides)
NODE_MEM_LIMIT=2g          # Docker container hard limit (default: 2g)
NODE_OPTIONS=--max-old-space-size=1536   # V8 heap soft cap (default: 1536)
```

Set `NODE_MEM_LIMIT` to roughly 50% of available RAM, leaving headroom for the OS and other containers. On a 2 GB host use `900m`; on a 4 GB host use `2g`. After editing `.env`, restart openclaw: `docker compose up -d --no-deps openclaw`.

### Add swap on a 2 GB VPS (one-time setup)

```bash
sudo fallocate -l 2G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

Verify: `free -h` — Swap line should show 2.0 GB total.

---

## 1. First-Time Deploy

Run from your local machine (requires SSH key access to the VPS):

```bash
make deploy HOST=user@x.x.x.x
```

The script will:
1. Install Docker on the VPS if missing.
2. Clone the repo to `~/openclaw-deploy` on the VPS.
3. Prompt for required values: `DOMAIN`, `TELEGRAM_TOKEN`, `ANTHROPIC_API_KEY`.
4. Auto-generate `REDIS_PASSWORD` and `WEBHOOK_SECRET` (random 32-byte hex each).
5. Optionally prompt for `OPENAI_API_KEY` (voice transcription) and S3 backup credentials.
6. Write `.env` to the VPS and start the stack.
7. Wait up to 60 s for services to become healthy.

After deploy:

```bash
make doctor        # run health checks
make logs          # follow OpenClaw logs
```

The HOST is saved to `.deploy` — subsequent `make` targets (doctor, pair-whatsapp, etc.) pick it up automatically. To override: `make <target> HOST=user@x.x.x.x`.

---

## 2. Daily Operations

All commands run from your local machine unless noted.

| Command             | What it does                                      |
|---------------------|---------------------------------------------------|
| `make logs`         | Follow OpenClaw container logs                    |
| `make logs-all`     | Follow all container logs                         |
| `make status`       | Show live CPU/memory for all containers           |
| `make doctor`       | Run health checks on the VPS (env, services, webhook, Redis, guardrail) |
| `make backup`       | Snapshot data volume to `./backups/` on VPS       |
| `make backup-remote`| Upload snapshot to Hetzner Object Storage (S3)    |

---

## 3. Update OpenClaw

Always back up before updating.

```bash
make backup-remote     # snapshot to S3 first
make update            # pull the image pinned in OPENCLAW_IMAGE, restart openclaw only
make doctor            # confirm healthy
```

Bump `OPENCLAW_IMAGE` in `.env` first (see [upgrade-path.md](upgrade-path.md)). `make update` runs `docker compose pull openclaw && docker compose up -d --no-deps openclaw`. It does not restart other services.

### Update CLI binaries only (gmail, contacts, gcal)

After a code change to a CLI script in `services/*/scripts/`, push to git and run:

```bash
make deploy-clis       # copies updated binaries into openclaw container (~5s, no OAuth needed)
```

`make deploy` runs this automatically. Use `make deploy-clis` for targeted CLI-only fixes between full deploys.

---

## 4. WhatsApp Pairing

```bash
make pair-whatsapp     # opens an SSH session and renders the QR code in your terminal
```

Scan the QR code with WhatsApp on your phone (Linked Devices → Link a Device).

**If the bot shows status 440 (session conflict):**

1. On your phone: Settings → Linked Devices → remove all entries named "OpenClaw" or "Node".
2. Re-run `make pair-whatsapp`.

---

## 5. Voice Transcription

Requires `OPENAI_API_KEY` in `.env` on the VPS.

**Enable:**

```bash
make up-voice          # builds voice-proxy, (re)starts caddy
```

**Disable:**

```bash
# SSH into VPS first:
ssh $(cat .deploy | cut -d= -f2)

# Then on the VPS:
docker compose stop voice-proxy && docker compose rm -f voice-proxy
```

`make doctor` reports voice-proxy as optional (skip = not started, not an error).

---

## 6. Emergency Kill Switch

Stops the bot within 5 seconds without touching other services:

```bash
make kill-switch
```

This touches `/home/node/.openclaw/GUARDRAIL_DISABLE` inside the container. The guardrail detects the file and kills OpenClaw. Docker restarts the container, guardrail sees the file again, kills it again — holding the service down until the file is removed.

**Recovery (run on the VPS):**

```bash
# The volume name is derived from the repo directory name.
# Find it first:
docker volume ls | grep openclaw_data

# Remove the kill-switch file (substitute your actual volume name if different):
VOLUME=$(docker volume ls -q | grep openclaw_data)
docker run --rm -v "$VOLUME":/data busybox rm -f /data/GUARDRAIL_DISABLE

# Restart OpenClaw:
make restart
```

(`make restart` runs `docker compose restart openclaw`.)

---

## 7. Rollback to a Previous Image

**On your VPS** (`ssh $(cat .deploy | cut -d= -f2)`):

```bash
# On VPS: list available images with digests:
docker image ls ghcr.io/openclaw/openclaw --digests
```

**On your VPS:** set `OPENCLAW_IMAGE` in `~/openclaw-deploy/.env` to the desired digest and apply it:

```bash
# OPENCLAW_IMAGE=ghcr.io/openclaw/openclaw:<version>@sha256:<digest>
docker compose up -d --no-deps openclaw
make doctor
```

---

## 8. Restore from Backup

Backups are `.tar.gz` archives of the `openclaw-deploy_openclaw_data` volume created by `make backup` (local, unencrypted) or `make backup-remote` (S3, age-encrypted as `openclaw-data-YYYYMMDD-HHMMSS.tar.gz.age`).

**S3 backups — decrypt first.** The private key never lives on the VPS, so decrypt on your local machine and copy the plaintext archive up (or copy the key up temporarily and delete it afterwards):

```bash
# Locally:
aws s3 cp s3://<bucket>/openclaw-data-YYYYMMDD-HHMMSS.tar.gz.age . --endpoint-url <BACKUP_S3_ENDPOINT>
age -d -i openclaw-backup.key -o openclaw-data-YYYYMMDD-HHMMSS.tar.gz openclaw-data-YYYYMMDD-HHMMSS.tar.gz.age
scp openclaw-data-YYYYMMDD-HHMMSS.tar.gz user@YOUR_VPS_IP:/path/to/backup/
```

The backup covers the openclaw volume only. Gmail/Calendar OAuth tokens live in the proxies' own volumes and their keys in `mail-proxy.env` / `calendar-proxy.env`; after rebuilding a VPS, re-run `make setup-gmail` / `make setup-gcal`.

**Run these commands on the VPS:** `ssh user@YOUR_VPS_IP`

```bash
# On VPS: 1. Stop OpenClaw to avoid data corruption:
docker compose stop openclaw

# On VPS: 2. Find your volume name (depends on repo directory name):
VOLUME=$(docker volume ls -q | grep openclaw_data)

# On VPS: 3. Restore the archive into the volume:
docker run --rm \
  -v "$VOLUME":/data \
  -v /path/to/backup:/backup:ro \
  busybox tar xzf /backup/openclaw-data-YYYYMMDD-HHMMSS.tar.gz -C /data

# On VPS: 4. Start OpenClaw:
docker compose up -d --no-deps openclaw

# On VPS: 5. Verify (or run `make doctor` locally):
docker compose ps
```

For S3 backups, use the decrypted archive from the step above in step 3.

---

## 9. Troubleshooting

### OOM / memory death spiral (kswapd at 100%, all processes in D state)

**Symptoms:** `top` shows `kswapd0` at 100% CPU, most processes in `D` (uninterruptible sleep) state, `docker compose down` hangs.

**Cause:** The VPS ran out of RAM and has no swap, or the Node.js gateway exceeded `--max-old-space-size` and triggered a restart loop where each startup attempt allocates more RAM than is available.

**Recovery:**

```bash
# 1. Force-stop the stuck containers
docker kill $(docker ps -q)
# If that hangs too:
sudo systemctl stop docker && sudo systemctl start docker

# 2. Add swap if missing (see section 0)
free -h    # confirm Swap row is non-zero before continuing
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile \
  && sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab

# 3. Pull latest config and restart
git pull && docker compose up -d
```

**Diagnosis — identify the leaking process:**

```bash
# Sort by RSS descending
ps aux --sort=-%mem | head -10
```

Key processes and normal RSS on a 4 GB host:

| Process | Normal RSS | Alarm if > |
|---------|-----------|------------|
| `openclaw-gatewa` | 800–1100 MB | 1600 MB |
| `openclaw-logs` | 50–300 MB | 500 MB |
| `python` (guardrail) | 40–70 MB | 150 MB |

`openclaw-logs` (`openclaw logs --follow --json`) has a known memory leak. The guardrail automatically restarts it every 30 minutes (`MAX_LOG_PROC_SECONDS=1800`). To restart it immediately:

```bash
# On VPS: find and kill the log subprocess — guardrail restarts it within 5s
pgrep -a node | grep 'openclaw logs'   # get PID
kill <pid>
```

### CPU spike above 100%

```bash
make status    # identify which container is spiking
```

If it is `openclaw`, check for a WhatsApp session conflict:

```bash
docker compose logs openclaw | grep "status=440"
```

If 440 errors appear, follow the WhatsApp pairing steps in section 4.

### `make doctor` reports services not healthy

Services have a `start_period` of 10–30 s. Wait 30–60 s after startup and re-run:

```bash
make doctor
```

If still unhealthy, check all logs:

```bash
make logs-all
```

Look for startup errors, missing env vars, or port conflicts.

### Telegram webhook not registered

```bash
# On VPS:
docker compose exec openclaw openclaw config set channels.telegram.webhookUrl "https://<DOMAIN>/telegram-webhook"
docker compose restart openclaw
make doctor    # confirm webhook now shows registered
```

The domain must match the `DOMAIN` value in `.env` and must be reachable over HTTPS (Caddy handles TLS automatically).

---

## 10. Gmail Setup

```bash
make setup-gmail CLIENT_SECRET=path/to/client_secret.json
```

This runs the OAuth flow locally, encrypts the token, copies it into the `mail_proxy_data` volume, writes `GMAIL_TOKEN_ENCRYPTION_KEY_PERSONAL` to `mail-proxy.env` and `GMAIL_ACCOUNTS=personal` to `.env`, registers `gmail` on the exec allowlist, and starts mail-proxy.

**Add a second account:**

```bash
make setup-gmail CLIENT_SECRET=path/to/client_secret.json ACCOUNT=jobs
```

Appends `jobs` to `GMAIL_ACCOUNTS` and writes `GMAIL_TOKEN_ENCRYPTION_KEY_JOBS` to `mail-proxy.env` without touching existing accounts.

**Start:**

```bash
make up-mail
```

`make doctor` reports per-account token status.

---

## 11. Google Calendar Setup

```bash
make setup-gcal CLIENT_SECRET=path/to/client_secret.json
```

This runs the OAuth flow locally, encrypts the token, copies it into the `calendar_proxy_data` volume, writes `GCAL_TOKEN_ENCRYPTION_KEY_PERSONAL` to `calendar-proxy.env` and `GCAL_ACCOUNTS=personal` to `.env`, and restarts calendar-proxy.

**Add a second account:**

```bash
make setup-gcal CLIENT_SECRET=path/to/client_secret.json ACCOUNT=jobs
```

Adds `jobs` to `GCAL_ACCOUNTS` and writes `GCAL_TOKEN_ENCRYPTION_KEY_JOBS` to `calendar-proxy.env` without touching existing accounts.

**Start:**

```bash
make up-calendar
make setup-approvals   # once — registers gcal on the exec allowlist
```

`make doctor` reports per-account token status.

---

## 12. Secret Rotation

Rotate secrets one at a time to avoid simultaneous downtime.

### ANTHROPIC_API_KEY

1. Generate a new key at console.anthropic.com.
2. Update `.env` on the VPS: edit `.env` → replace `ANTHROPIC_API_KEY=...`
3. `docker compose up -d --no-deps openclaw` — picks up the new key on restart.
4. Revoke the old key at console.anthropic.com.
5. `make doctor` to confirm healthy.

### TELEGRAM_TOKEN

Telegram tokens cannot be rotated without a full re-registration:

1. Message @BotFather → `/mybots` → select bot → `API Token` → `Revoke current token`.
2. BotFather issues a new token.
3. Update `.env` on the VPS: replace `TELEGRAM_TOKEN=...`
4. Re-register the webhook with the new token:
   ```bash
   docker compose exec openclaw openclaw config set channels.telegram.botToken "<new token>"
   docker compose exec openclaw openclaw config set channels.telegram.webhookUrl "https://${DOMAIN}/telegram-webhook"
   docker compose restart openclaw
   ```
5. `make doctor` — confirm Telegram webhook shows ✅.

### REDIS_PASSWORD

Changing the Redis password requires a coordinated restart of both redis and openclaw:

```bash
# On VPS:
NEW_PASS=$(openssl rand -hex 32)

# 1. Update .env
sed -i "s/^REDIS_PASSWORD=.*/REDIS_PASSWORD=${NEW_PASS}/" .env

# 2. Restart everything together (redis must start with new password,
#    openclaw must authenticate with it simultaneously)
docker compose down && docker compose up -d

make doctor
```

### WEBHOOK_SECRET

```bash
# On VPS:
NEW_SECRET=$(openssl rand -hex 32)

# 1. Update .env
sed -i "s/^WEBHOOK_SECRET=.*/WEBHOOK_SECRET=${NEW_SECRET}/" .env

# 2. Update openclaw config so Telegram registers the new secret
docker compose exec openclaw openclaw config set channels.telegram.webhookSecret "$NEW_SECRET"

# 3. Restart affected services
docker compose up -d --no-deps voice-proxy
docker compose restart openclaw

make doctor
```

### OPENAI_API_KEY

```bash
# On VPS: update .env, restart voice-proxy
sed -i "s/^OPENAI_API_KEY=.*/OPENAI_API_KEY=<new key>/" .env
docker compose up -d --no-deps voice-proxy
```

Revoke the old key at platform.openai.com.

---

## 12. Compromise Response

If you suspect the bot or VPS has been compromised:

### Step 1 — Contain immediately

```bash
make kill-switch    # stops the bot within 5 seconds
```

### Step 2 — Revoke all credentials at source

Do this before rotating `.env` — invalidate at the provider so the leaked key cannot be used even if not yet rotated locally:

| Credential | Where to revoke |
|---|---|
| `ANTHROPIC_API_KEY` | console.anthropic.com → API Keys |
| `TELEGRAM_TOKEN` | @BotFather → `/mybots` → Revoke |
| `OPENAI_API_KEY` | platform.openai.com → API Keys |
| S3 access key | Hetzner Console → Object Storage → Access Keys |

### Step 3 — Assess scope

```bash
# Check for unexpected SSH logins
sudo last | head -20

# Check for unexpected processes
sudo ps aux | grep -v "docker\|containerd\|openclaw\|redis\|caddy\|sshd\|systemd\|root"

# Check Docker for unexpected containers or images
docker ps -a
docker images
```

### Step 4 — Wipe and redeploy (if server is compromised)

If the VPS itself may be compromised (not just a leaked API key):

1. Snapshot the data volume first:
   ```bash
   make backup-remote
   ```
2. Destroy and rebuild the VPS from scratch at Hetzner Console.
3. Run `make deploy HOST=user@new-vps-ip` from your local machine.
4. Restore data from backup (see Section 8).
5. Set all new credentials in `.env`.

### Step 5 — Post-incident

- Rotate all secrets (see Section 11).
- Remove the kill switch:
  ```bash
  VOLUME=$(docker volume ls -q | grep openclaw_data)
  docker run --rm -v "$VOLUME":/data busybox rm -f /data/GUARDRAIL_DISABLE
  make restart
  ```
- `make doctor`

---

## 13. Egress Control

Docker containers are restricted to outbound HTTPS (443), DNS (53), and NTP (123) only. This prevents cleartext data exfiltration from a compromised container. Implemented via the `OPENCLAW_EGRESS` iptables chain, hooked into Docker's `DOCKER-USER` forwarding chain.

### First-time setup (existing VPS)

```bash
make setup-egress
make doctor    # confirm "Egress allowlist active"
```

### Verify rules are active

```bash
# On VPS:
sudo iptables -L OPENCLAW_EGRESS -n --line-numbers
sudo iptables -L DOCKER-USER -n | head -5
```

Expected: OPENCLAW_EGRESS shows ESTABLISHED, DNS(53), NTP(123), HTTPS(443), DROP rules. DOCKER-USER shows OPENCLAW_EGRESS at position 1.

### Verify connectivity (on VPS)

```bash
# Port 443 must work (Anthropic, Telegram, etc.):
docker compose exec openclaw sh -c "nc -zw5 api.anthropic.com 443 && echo OK"

# Port 80 must be blocked (cleartext exfiltration):
docker compose exec openclaw sh -c "nc -zw3 example.com 80 && echo OPEN || echo BLOCKED"
# Expected: BLOCKED
```

### Rules don't survive reboot?

`egress.sh` installs `iptables-persistent` and calls `netfilter-persistent save`. If rules are lost after reboot, re-apply manually and save again:

```bash
make setup-egress    # from local machine
# OR on VPS directly:
sudo bash scripts/egress.sh
```

### Disable egress control (for debugging)

```bash
# On VPS:
sudo iptables -D DOCKER-USER -o $(ip route | awk '/^default/ {print $5; exit}') -j OPENCLAW_EGRESS
# Re-enable: make setup-egress
```

### Allowed outbound endpoints

All external APIs use HTTPS (443), which is allowed:

| Service | Endpoint | Port |
|---|---|---|
| Anthropic | `api.anthropic.com` | 443 |
| Telegram | `api.telegram.org` | 443 |
| OpenAI (voice) | `api.openai.com` | 443 |
| Brave Search | `api.search.brave.com` | 443 |
| Google Calendar | `accounts.google.com`, `www.googleapis.com` | 443 |
| Hetzner S3 | `hel1.your-objectstorage.com` | 443 |
| Let's Encrypt | `acme-v02.api.letsencrypt.org` | 443 |

All of these work through the HTTPS-only allowlist with no IP pinning required.

## 14. Inbound Firewall

The VPS INPUT chain is locked to a minimal allowlist — SSH (22), HTTP (80 for Let's Encrypt ACME), and HTTPS (443). All other inbound traffic is dropped. Managed by `scripts/inbound.sh` and persisted by `iptables-persistent`.

**Note:** UFW is not used. It conflicts with `iptables-persistent` on Ubuntu 24.04 (apt removes UFW when installing iptables-persistent, flushing all rules). Direct iptables rules are used instead.

### First-time setup (existing VPS)

```bash
make setup-inbound
make doctor    # confirm "Inbound firewall active"
```

### Verify rules are active

```bash
# On VPS:
sudo iptables -L INPUT -n --line-numbers
```

Expected: policy DROP, with ACCEPT rules for loopback, ESTABLISHED/RELATED, tcp dpt:22, tcp dpt:80, tcp dpt:443.

### Rules don't survive reboot?

`inbound.sh` calls `netfilter-persistent save` after applying rules. If rules are lost after reboot, re-apply and save:

```bash
make setup-inbound    # from local machine
# OR on VPS directly:
sudo bash scripts/inbound.sh
```

### Temporarily allow all inbound (for debugging)

```bash
# On VPS — CAUTION: opens the server to the internet
sudo iptables -P INPUT ACCEPT
# Restore: make setup-inbound
```

### Inbound allowlist

| Port | Protocol | Purpose |
|---|---|---|
| 22 | TCP | SSH admin access |
| 80 | TCP | Let's Encrypt ACME HTTP challenge |
| 443 | TCP | HTTPS — Caddy TLS termination |
