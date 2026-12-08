#!/usr/bin/env bash
# Apply container egress allowlist via DOCKER-USER iptables chain.
#
# Restricts Docker container outbound traffic (IPv4 and, where Docker routes
# it, IPv6) to:
#   - HTTPS (tcp/443)    — all required APIs (Anthropic, Telegram, OpenAI, etc.)
#   - DNS   (udp+tcp/53) — name resolution
#   - NTP   (udp/123)    — time sync
#   - ESTABLISHED/RELATED — return traffic for existing connections
#
# Does NOT affect container-to-container traffic on Docker bridge networks.
# Safe to run multiple times — idempotent.
#
# Usage: sudo bash scripts/egress.sh
set -euo pipefail

echo "[egress] Applying container egress allowlist..."

# ── Detect external interface ──────────────────────────────────────────────────
EXTERNAL_IF=$(ip -4 route show default | awk 'NR==1{print $5}')
if [ -z "$EXTERNAL_IF" ]; then
    echo "[egress] ERROR: Cannot detect external interface (no default route?)."
    exit 1
fi
echo "[egress] External interface: $EXTERNAL_IF"

# ── Require Docker to be running (DOCKER-USER chain must exist) ───────────────
if ! iptables -L DOCKER-USER -n &>/dev/null; then
    echo "[egress] ERROR: DOCKER-USER chain not found — is Docker running?"
    echo "[egress] Start Docker first: sudo systemctl start docker"
    exit 1
fi

# ── Install iptables-persistent if missing ────────────────────────────────────
if ! dpkg -l iptables-persistent 2>/dev/null | grep -q '^ii'; then
    echo "[egress] Installing iptables-persistent..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q iptables-persistent
fi

# ── Egress allowlist (applied per IP family) ──────────────────────────────────
# apply_egress <iptables|ip6tables> <external-interface>
apply_egress() {
    local ipt=$1 ext_if=$2

    # Create/flush OPENCLAW_EGRESS chain (idempotent)
    "$ipt" -N OPENCLAW_EGRESS 2>/dev/null || true
    "$ipt" -F OPENCLAW_EGRESS

    # Return traffic for connections already established (must come first)
    "$ipt" -A OPENCLAW_EGRESS -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

    # DNS (UDP + TCP for large responses)
    "$ipt" -A OPENCLAW_EGRESS -p udp --dport 53 -j ACCEPT
    "$ipt" -A OPENCLAW_EGRESS -p tcp --dport 53 -j ACCEPT

    # NTP (time sync)
    "$ipt" -A OPENCLAW_EGRESS -p udp --dport 123 -j ACCEPT

    # HTTPS — covers all required external APIs
    "$ipt" -A OPENCLAW_EGRESS -p tcp --dport 443 -j ACCEPT

    # Drop everything else (cleartext HTTP, raw TCP/UDP to arbitrary hosts, etc.)
    "$ipt" -A OPENCLAW_EGRESS -j DROP

    # Hook into DOCKER-USER. -o scopes the policy to internet-bound traffic only;
    # container-to-container traffic (openclaw→redis, etc.) is unaffected.
    if ! "$ipt" -C DOCKER-USER -o "$ext_if" -j OPENCLAW_EGRESS 2>/dev/null; then
        "$ipt" -I DOCKER-USER 1 -o "$ext_if" -j OPENCLAW_EGRESS
        echo "[egress] ($ipt) Hooked OPENCLAW_EGRESS into DOCKER-USER (out=$ext_if)"
    else
        echo "[egress] ($ipt) DOCKER-USER already has OPENCLAW_EGRESS hook"
    fi
}

apply_egress iptables "$EXTERNAL_IF"

# IPv6: mirror the same policy so containers cannot bypass it over v6. Docker
# only creates the ip6tables DOCKER-USER chain when its ip6tables support is
# on; without it containers get no routed IPv6 and there is nothing to filter.
EXTERNAL_IF6=$(ip -6 route show default | awk 'NR==1{print $5}')
if [ -z "$EXTERNAL_IF6" ]; then
    echo "[egress] No IPv6 default route — skipping IPv6 egress rules"
elif ! ip6tables -L DOCKER-USER -n &>/dev/null; then
    echo "[egress] No ip6tables DOCKER-USER chain (Docker IPv6 off) — containers have no IPv6 egress"
else
    apply_egress ip6tables "$EXTERNAL_IF6"
fi

# ── Persist rules (survives reboot) ──────────────────────────────────────────
netfilter-persistent save
echo "[egress] Rules saved to /etc/iptables/rules.v4 and rules.v6"

echo "[egress] Done. Container egress restricted to HTTPS(443), DNS(53), NTP(123)."
