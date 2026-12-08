#!/usr/bin/env bash
# Daily backup cron script.
# Backs up the openclaw_data volume to Hetzner Object Storage (S3-compatible).
# Archives are encrypted client-side with age before upload; the script refuses
# to run without BACKUP_AGE_RECIPIENT. Only objects named openclaw-data-* are
# ever pruned from the bucket.
# Installed by: sudo bash scripts/install-backup-cron.sh
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="$REPO/.env"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "[backup] ERROR: $ENV_FILE not found" >&2
  exit 1
fi

# Safe .env parser — reads one variable at a time using grep/cut.
# Unlike 'source', this never executes .env content as shell code.
parse_env() {
  local var=$1
  # || true: a missing variable must yield "" (checked below), not abort via pipefail
  { grep "^${var}=" "$ENV_FILE" || true; } | head -1 | cut -d= -f2-
}

BACKUP_S3_BUCKET="$(parse_env BACKUP_S3_BUCKET)"
BACKUP_S3_ENDPOINT="$(parse_env BACKUP_S3_ENDPOINT)"
BACKUP_S3_ACCESS_KEY="$(parse_env BACKUP_S3_ACCESS_KEY)"
BACKUP_S3_SECRET_KEY="$(parse_env BACKUP_S3_SECRET_KEY)"
BACKUP_S3_REGION="$(parse_env BACKUP_S3_REGION)"
BACKUP_RETAIN_DAYS="$(parse_env BACKUP_RETAIN_DAYS)"
BACKUP_RETAIN_DAYS="${BACKUP_RETAIN_DAYS:-7}"
ALERT_TELEGRAM_CHAT_ID="$(parse_env ALERT_TELEGRAM_CHAT_ID)"
TELEGRAM_TOKEN="$(parse_env TELEGRAM_TOKEN)"
BACKUP_AGE_RECIPIENT="$(parse_env BACKUP_AGE_RECIPIENT)"

: "${BACKUP_S3_BUCKET:?BACKUP_S3_BUCKET not set in .env}"
: "${BACKUP_S3_ENDPOINT:?BACKUP_S3_ENDPOINT not set in .env}"
: "${BACKUP_S3_ACCESS_KEY:?BACKUP_S3_ACCESS_KEY not set in .env}"
: "${BACKUP_S3_SECRET_KEY:?BACKUP_S3_SECRET_KEY not set in .env}"
# Fail closed: the archive holds bot tokens and session data, never upload it in clear.
: "${BACKUP_AGE_RECIPIENT:?BACKUP_AGE_RECIPIENT not set in .env (age public key, see .env.example)}"

if ! command -v age &>/dev/null; then
  echo "[backup] ERROR: age not installed (re-run: sudo bash scripts/install-backup-cron.sh)" >&2
  exit 1
fi

# Send a Telegram alert. Silent no-op if credentials are not configured.
alert() {
    local msg="$1"
    [[ -z "${ALERT_TELEGRAM_CHAT_ID:-}" || -z "${TELEGRAM_TOKEN:-}" ]] && return 0
    curl -sf "https://api.telegram.org/bot${TELEGRAM_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${ALERT_TELEGRAM_CHAT_ID}" \
        --data-urlencode "text=${msg}" \
        > /dev/null 2>&1 || true
}

VOLUME="$(basename "$REPO")_openclaw_data"
TIMESTAMP="$(date -u +%Y%m%d-%H%M%S)"
# Every object this script writes — and the only ones it may delete — starts with this.
S3_PREFIX="openclaw-data-"
S3_KEY="${S3_PREFIX}${TIMESTAMP}.tar.gz.age"
TMPFILE="$(mktemp /tmp/openclaw-backup.XXXXXX)"
_backup_ok=false
trap 'rm -f "$TMPFILE"; [[ "$_backup_ok" == "true" ]] || alert "🚨 OpenClaw backup FAILED at $(hostname) $(date -u +%Y-%m-%dT%H:%M:%SZ)"' EXIT

# ── Create encrypted backup ───────────────────────────────────────────────────
# The plaintext tarball only ever exists in the pipe, never on disk.
echo "[backup] Creating encrypted backup of volume ${VOLUME}..."
docker run --rm \
  -v "${VOLUME}:/source:ro" \
  busybox tar czf - -C /source . \
  | age -r "$BACKUP_AGE_RECIPIENT" -o "$TMPFILE"

# ── Upload to S3 ──────────────────────────────────────────────────────────────
echo "[backup] Uploading ${S3_KEY} to s3://${BACKUP_S3_BUCKET}/..."
AWS_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY" \
AWS_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_KEY" \
  aws s3 cp "$TMPFILE" "s3://${BACKUP_S3_BUCKET}/${S3_KEY}" \
    --endpoint-url "$BACKUP_S3_ENDPOINT" \
    --region "${BACKUP_S3_REGION:-fsn1}" \
    --no-progress

# ── Remove local temp file ────────────────────────────────────────────────────
rm -f "$TMPFILE"
echo "[backup] Uploaded. Local temp file removed."

# ── Prune old backups from S3 ─────────────────────────────────────────────────
CUTOFF="$(date -u -d "-${BACKUP_RETAIN_DAYS} days" +%Y-%m-%d)"
echo "[backup] Pruning backups older than ${BACKUP_RETAIN_DAYS} days (before ${CUTOFF})..."

# List only our prefix and re-check each name, so other objects sharing the
# bucket are never touched.
AWS_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY" \
AWS_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_KEY" \
  aws s3 ls "s3://${BACKUP_S3_BUCKET}/${S3_PREFIX}" \
    --endpoint-url "$BACKUP_S3_ENDPOINT" \
    --region "${BACKUP_S3_REGION:-fsn1}" | \
  while read -r obj_date _time _size obj_key; do
    if [[ "$obj_key" =~ ^${S3_PREFIX}[0-9]{8}-[0-9]{6}\.tar\.gz(\.age)?$ && "$obj_date" < "$CUTOFF" ]]; then
      echo "[backup] Deleting old backup: ${obj_key} (${obj_date})"
      AWS_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY" \
      AWS_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_KEY" \
        aws s3 rm "s3://${BACKUP_S3_BUCKET}/${obj_key}" \
          --endpoint-url "$BACKUP_S3_ENDPOINT" \
          --region "${BACKUP_S3_REGION:-fsn1}"
    fi
  done

_backup_ok=true
echo "[backup] Done."
