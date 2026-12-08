#!/usr/bin/env bash
# Apply inbound firewall rules via iptables INPUT chain.
#
# Allows:
#   - Loopback
#   - ESTABLISHED/RELATED return traffic
#   - SSH  (tcp/22)
#   - HTTP (tcp/80)  — Let's Encrypt ACME challenge
#   - HTTPS (tcp/443)
# Drops everything else. Applied identically to IPv4 (iptables) and IPv6
# (ip6tables); IPv6 additionally allows ICMPv6, without which neighbour
# discovery and path-MTU break.
#
# Safe to run multiple times — idempotent.
# Requires iptables-persistent (installed by egress.sh).
#
# Usage: sudo bash scripts/inbound.sh
set -euo pipefail

echo "[inbound] Applying inbound firewall rules..."

# ── Apply INPUT rules (idempotent — flush and rebuild) ────────────────────────
for ipt in iptables ip6tables; do
    "$ipt" -F INPUT
    "$ipt" -A INPUT -i lo -j ACCEPT
    "$ipt" -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    if [ "$ipt" = ip6tables ]; then
        ip6tables -A INPUT -p ipv6-icmp -j ACCEPT
    fi
    "$ipt" -A INPUT -p tcp --dport 22  -j ACCEPT
    "$ipt" -A INPUT -p tcp --dport 80  -j ACCEPT
    "$ipt" -A INPUT -p tcp --dport 443 -j ACCEPT
    "$ipt" -P INPUT DROP
done

# ── Persist rules (survives reboot) ──────────────────────────────────────────
# Skip if iptables-persistent is not installed yet (provision.sh calls us before
# egress.sh, which installs iptables-persistent; egress.sh saves all rules at the end).
if command -v netfilter-persistent &>/dev/null; then
    netfilter-persistent save
    echo "[inbound] Rules saved to /etc/iptables/rules.v4 and rules.v6"
else
    echo "[inbound] iptables-persistent not yet installed — rules will be persisted by egress.sh"
fi

echo "[inbound] Done. Inbound (IPv4 + IPv6): SSH(22), HTTP(80), HTTPS(443) open — all else blocked."
