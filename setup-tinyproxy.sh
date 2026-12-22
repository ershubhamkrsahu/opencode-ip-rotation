#!/usr/bin/env bash
# setup-tinyproxy.sh
# Install an authenticated HTTP CONNECT proxy (Tinyproxy) on Debian/Ubuntu.
#
# Example:
#   sudo ALLOWED_CIDR='203.0.113.10' PROXY_USER='ocproxy' bash setup-tinyproxy.sh
#   sudo ALLOWED_CIDR='203.0.113.0/24' PROXY_PORT=8888 bash setup-tinyproxy.sh
#
# The script prompts for the proxy password unless PROXY_PASS is set.
# It enables Tinyproxy at boot and adds a firewall rule for the allowed
# source IP/CIDR when UFW is active or an iptables REJECT rule is present.

set -euo pipefail

ALLOWED_CIDR="${ALLOWED_CIDR:-${HOME_IP:-}}"
PROXY_USER="${PROXY_USER:-ocproxy}"
PROXY_PORT="${PROXY_PORT:-8888}"
FIREWALL="${FIREWALL:-auto}" # auto | ufw | iptables | none

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

[ "$(id -u)" -eq 0 ] || { echo "Run as root with sudo." >&2; exit 1; }

if [ -z "$ALLOWED_CIDR" ]; then
    read -rp "Allowed client IP or CIDR (e.g. 203.0.113.10 or 203.0.113.0/24): " ALLOWED_CIDR
fi

if ! [[ "$ALLOWED_CIDR" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$ ]]; then
    echo "ALLOWED_CIDR must be an IPv4 address or IPv4 CIDR." >&2
    exit 1
fi

if ! [[ "$PROXY_PORT" =~ ^[0-9]+$ ]] || [ "$PROXY_PORT" -lt 1024 ] || [ "$PROXY_PORT" -gt 65535 ]; then
    echo "PROXY_PORT must be between 1024 and 65535." >&2
    exit 1
fi

if [ -z "${PROXY_PASS:-}" ]; then
    read -rsp "Password for ${PROXY_USER}: " PROXY_PASS; echo
    read -rsp "Repeat password: " PROXY_PASS2; echo
    [ "$PROXY_PASS" = "$PROXY_PASS2" ] || { echo "Passwords differ." >&2; exit 1; }
fi
[ -n "$PROXY_PASS" ] || { echo "Password is required." >&2; exit 1; }

# Keep the password URL-safe for http://user:pass@host:port.
if ! [[ "$PROXY_PASS" =~ ^[A-Za-z0-9._~-]+$ ]]; then
    echo "Use only letters, digits, and . _ ~ - in the password." >&2
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y tinyproxy >/dev/null

if [ -f /etc/tinyproxy/tinyproxy.conf ] && [ ! -f /etc/tinyproxy/tinyproxy.conf.orig ]; then
    cp -a /etc/tinyproxy/tinyproxy.conf /etc/tinyproxy/tinyproxy.conf.orig
fi

cat > /etc/tinyproxy/tinyproxy.conf <<EOF
User tinyproxy
Group tinyproxy
Port ${PROXY_PORT}
Listen 0.0.0.0

Timeout 600
DefaultErrorFile "/usr/share/tinyproxy/default.html"
StatFile "/usr/share/tinyproxy/stats.html"
LogFile "/var/log/tinyproxy/tinyproxy.log"
LogLevel Info
PidFile "/run/tinyproxy/tinyproxy.pid"
MaxClients 100

# Restrict clients by IP/CIDR in addition to username/password authentication.
Allow ${ALLOWED_CIDR}
Allow 127.0.0.1
BasicAuth ${PROXY_USER} ${PROXY_PASS}

# Allow HTTP and HTTPS CONNECT tunnelling.
ConnectPort 443
ConnectPort 80

DisableViaHeader Yes
ViaProxyName "tinyproxy"
EOF

chown root:root /etc/tinyproxy/tinyproxy.conf
chmod 600 /etc/tinyproxy/tinyproxy.conf
install -d -o tinyproxy -g tinyproxy -m 750 /var/log/tinyproxy /run/tinyproxy

systemctl enable tinyproxy >/dev/null 2>&1 || true
systemctl restart tinyproxy
systemctl is-active --quiet tinyproxy

# ---------------------------------------------------------------------------
# Firewall rule
# ---------------------------------------------------------------------------
if [ "$FIREWALL" = "auto" ]; then
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
        FIREWALL=ufw
    elif command -v iptables >/dev/null 2>&1 && iptables -S INPUT 2>/dev/null | grep -q -- '-j REJECT'; then
        FIREWALL=iptables
    else
        FIREWALL=none
    fi
fi

case "$FIREWALL" in
    ufw)
        ufw allow from "$ALLOWED_CIDR" to any port "$PROXY_PORT" proto tcp \
            comment 'OpenCode Tinyproxy' >/dev/null
        echo "Added UFW rule for ${ALLOWED_CIDR} -> tcp/${PROXY_PORT}."
        ;;
    iptables)
        if ! iptables -C INPUT -s "$ALLOWED_CIDR" -p tcp --dport "$PROXY_PORT" \
            -m state --state NEW -j ACCEPT 2>/dev/null; then
            POS=$(iptables -S INPUT | awk '/-j REJECT/{print NR-1; exit}')
            [ -n "$POS" ] || POS=1
            iptables -I INPUT "$POS" -s "$ALLOWED_CIDR" -p tcp --dport "$PROXY_PORT" \
                -m state --state NEW -j ACCEPT
        fi
        if command -v netfilter-persistent >/dev/null 2>&1; then
            netfilter-persistent save >/dev/null
        else
            mkdir -p /etc/iptables
            iptables-save > /etc/iptables/rules.v4
        fi
        echo "Added iptables rule for ${ALLOWED_CIDR} -> tcp/${PROXY_PORT} (saved)."
        ;;
    none)
        echo "No UFW/iptables REJECT rule detected; no local firewall rule added." >&2
        echo "Allow TCP/${PROXY_PORT} from ${ALLOWED_CIDR} in your host/cloud firewall." >&2
        ;;
    *)
        echo "Unknown FIREWALL value: ${FIREWALL}" >&2
        exit 1
        ;;
esac

echo
echo "Tinyproxy is enabled and running on port ${PROXY_PORT}."
echo "Allowed clients: ${ALLOWED_CIDR} (plus 127.0.0.1)"
echo "Proxy username: ${PROXY_USER}"
echo "Also open TCP/${PROXY_PORT} from ${ALLOWED_CIDR} in your cloud security group/firewall if applicable."
