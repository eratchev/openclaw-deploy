#!/bin/bash
# Multi-account Google Calendar setup. Run locally on your Mac.
# Usage:
#   bash scripts/setup-gcal.sh user@host path/to/client_secret.json [account_label]
#
# Runs the OAuth flow for account_label (default: personal). The encrypted
# token goes into the calendar-proxy's own volume and its Fernet key into
# calendar-proxy.env on the VPS — neither is visible to the openclaw container.
set -euo pipefail

HOST="${1:-}"
CLIENT_SECRET="${2:-}"
CLIENT_SECRET="${CLIENT_SECRET/#\~/$HOME}"
ACCOUNT="${3:-personal}"

if [ -z "$HOST" ] || [ -z "$CLIENT_SECRET" ]; then
    echo "Usage: $0 user@host path/to/client_secret.json [account_label]"
    exit 1
fi

if [ ! -f "$CLIENT_SECRET" ]; then
    echo "Error: client_secret.json not found at $CLIENT_SECRET"
    exit 1
fi

BOLD='\033[1m'; GREEN='\033[0;32m'; NC='\033[0m'
step() { echo -e "\n${BOLD}▶ $1${NC}"; }
ok()   { echo -e "  ${GREEN}✓${NC} $1"; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TMPDIR_LOCAL=$(mktemp -d)
trap 'rm -rf "$TMPDIR_LOCAL"' EXIT

LABEL_UPPER=$(echo "$ACCOUNT" | tr '[:lower:]' '[:upper:]')

# ── New account OAuth flow ────────────────────────────────────────────────────
step "Generating Fernet encryption key for account '$ACCOUNT'"
KEY=$(python3 -c "from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())")
ok "Key generated"

step "Authenticating with Google for account '$ACCOUNT' (browser will open)"
python3 "$REPO_DIR/services/calendar-proxy/scripts/auth_setup.py" \
    --client-secret "$CLIENT_SECRET" \
    --out "$TMPDIR_LOCAL/token.json"
ok "Token received"

step "Encrypting token"
cd "$REPO_DIR"
python3 services/calendar-proxy/scripts/encrypt_token.py \
    --token "$TMPDIR_LOCAL/token.json" \
    --key "$KEY" \
    --out "$TMPDIR_LOCAL/gcal_token.${ACCOUNT}.enc"
ok "Token encrypted"

step "Pulling latest code on VPS"
ssh "$HOST" "cd ~/openclaw-deploy && git pull --ff-only"
ok "Code updated"

step "Copying gcal_token.${ACCOUNT}.enc to VPS"
scp "$TMPDIR_LOCAL/gcal_token.${ACCOUNT}.enc" "$HOST:/tmp/gcal_token.${ACCOUNT}.enc"
# 'compose create' makes the calendar-proxy container and its named volume without
# starting it, so the token can be placed before first start.
ssh "$HOST" "
    set -e
    cd ~/openclaw-deploy
    sudo docker compose --profile calendar create --build calendar-proxy >/dev/null
    DATA=\$(sudo docker volume inspect -f '{{.Mountpoint}}' openclaw-deploy_calendar_proxy_data)
    sudo install -o 1000 -g 1000 -m 600 /tmp/gcal_token.${ACCOUNT}.enc \"\$DATA/gcal_token.${ACCOUNT}.enc\"
    sudo chown 1000:1000 \"\$DATA\"
    rm -f /tmp/gcal_token.${ACCOUNT}.enc
"
ok "Token deployed to calendar-proxy volume"

step "Updating calendar-proxy.env and .env on VPS"
ssh "$HOST" "
    cd ~/openclaw-deploy
    # Per-label encryption key lives only in calendar-proxy.env (mode 600)
    touch calendar-proxy.env && chmod 600 calendar-proxy.env
    sed -i '/^GCAL_TOKEN_ENCRYPTION_KEY_${LABEL_UPPER}=/d' calendar-proxy.env
    echo 'GCAL_TOKEN_ENCRYPTION_KEY_${LABEL_UPPER}=${KEY}' >> calendar-proxy.env

    # Add label to GCAL_ACCOUNTS in .env (idempotent, not secret)
    if grep -q '^GCAL_ACCOUNTS=' .env; then
        if ! grep -qE '^GCAL_ACCOUNTS=.*\b${ACCOUNT}\b' .env; then
            sed -i 's/^GCAL_ACCOUNTS=\(.*\)/GCAL_ACCOUNTS=\1,${ACCOUNT}/' .env
        fi
    else
        echo 'GCAL_ACCOUNTS=${ACCOUNT}' >> .env
    fi
"
ok "Key written to calendar-proxy.env, '$ACCOUNT' added to GCAL_ACCOUNTS"

step "Restarting calendar-proxy"
ssh "$HOST" "cd ~/openclaw-deploy && sudo docker compose --profile calendar up -d --build calendar-proxy"
ok "calendar-proxy restarted"

step "Updating MEMORY_GUIDE.md"
new_accounts=$(ssh "$HOST" "grep '^GCAL_ACCOUNTS=' ~/openclaw-deploy/.env | cut -d= -f2-" || echo "$ACCOUNT")
python3 "$SCRIPT_DIR/update-memory-accounts.py" gcal "$new_accounts"
scp "$REPO_DIR/workspace/MEMORY_GUIDE.md" "$HOST:/tmp/MEMORY_GUIDE.md"
ssh "$HOST" "cd ~/openclaw-deploy && sudo docker compose cp /tmp/MEMORY_GUIDE.md openclaw:/home/node/.openclaw/workspace/MEMORY_GUIDE.md && rm -f /tmp/MEMORY_GUIDE.md"
ok "MEMORY_GUIDE.md deployed"

echo ""
echo -e "${BOLD}Google Calendar setup complete for account '$ACCOUNT'.${NC}"
echo "  Run 'make doctor' to verify."
