# Upgrade Path

## Standard Upgrade

Always back up before upgrading.

**Step 1 — Back up `/data`:**

```bash
make backup-remote
```

This uploads a timestamped archive of the `/data` volume to Hetzner Object Storage. Keep the backup until you have verified the upgraded stack is working correctly.

If S3 backups are not configured, fall back to a local backup:

```bash
make backup
```

**Step 2 — Bump the pin, pull and restart:**

The OpenClaw image is pinned by `OPENCLAW_IMAGE` in `.env` (compose refuses to start without it). Pick the new release from `https://github.com/openclaw/openclaw/pkgs/container/openclaw`, resolve its digest, and update `.env` on the VPS:

```bash
docker pull ghcr.io/openclaw/openclaw:<version>
docker inspect --format '{{index .RepoDigests 0}}' ghcr.io/openclaw/openclaw:<version>
# OPENCLAW_IMAGE=ghcr.io/openclaw/openclaw:<version>@sha256:<digest>
make update
```

`make update` pulls the pinned image and restarts OpenClaw. Equivalent to:

```bash
docker compose pull openclaw
docker compose up -d --no-deps openclaw
```

**Step 3 — Verify after upgrade:**

```bash
make logs    # watch for errors in the first 60 seconds after restart
make status  # confirm all containers are running
```

Check that the guardrail is running:

```bash
docker compose exec openclaw ps aux | grep guardrail
```

Send a test message to your bot and confirm it responds normally.

## Rollback

If the upgraded image is broken, set `OPENCLAW_IMAGE` in `.env` back to the previous pinned value (keep a note of it before upgrading) and run:

```bash
make update
```

To find older digests still on the host: `docker image ls ghcr.io/openclaw/openclaw --digests`.

## If You Suspect Compromise

If you suspect the container was compromised before or during the backup window, treat `/data` backups made after the suspected compromise point as potentially tainted.

Do not restore from a tainted backup without:

1. Rotating all secrets — Telegram bot token, WhatsApp credentials, LLM API keys, `REDIS_PASSWORD`. Assume everything in `.env` and everything the container could have read from `/data` is compromised.
2. Reviewing the contents of the backup archive before restoring — look for unexpected files, modified skill files, or injected configuration.
3. Starting fresh from the pre-compromise backup if one exists, or from an empty `/data` if none does.

A compromised `/data` volume can persist malicious skills or configuration that survive a container image upgrade. Rotating secrets and auditing `/data` contents is not optional after a suspected compromise.
