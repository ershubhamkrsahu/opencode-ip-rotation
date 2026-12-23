# Running Self-Hosted Upstream Proxies

Any reachable HTTP/HTTPS/SOCKS proxy works as an upstream. To turn a Debian/Ubuntu VPS into a private authenticated HTTP CONNECT proxy, use [`setup-tinyproxy.sh`](../setup-tinyproxy.sh).

It installs Tinyproxy, enforces `BasicAuth`, restricts clients by source IP/CIDR, enables the service at boot, and inserts a matching UFW or iptables rule ahead of default `REJECT` rules.

## Server Setup (Run as Root on Each VPS)

```bash
# Option A: non-interactive
sudo ALLOWED_CIDR='YOUR_HOME_IP_OR_CIDR' PROXY_USER='ocproxy' \
  PROXY_PASS='YOUR_URL_SAFE_PASSWORD' PROXY_PORT=8888 \
  bash setup-tinyproxy.sh

# Option B: prompt for password (recommended)
sudo ALLOWED_CIDR='YOUR_HOME_IP_OR_CIDR' PROXY_PORT=8888 bash setup-tinyproxy.sh
```

### Important Notes
- **`ALLOWED_CIDR`**: Prefer `/32` if your home IP is static; use a small CIDR only if your ISP rotates within it.
- **`PROXY_PORT`**: Defaults to `8888`. Choose `443` or `8443` if your provider blocks `8888`.
- **Password characters**: Use only URL-safe characters `A-Z a-z 0-9 . _ ~ -` so passwords embed cleanly in `http://user:pass@host:port`.
- **Cloud firewall**: Also open inbound TCP on `PROXY_PORT` from `ALLOWED_CIDR` in your cloud provider's security group / NSG / VCN console.
- **NAT VMs**: VMs behind provider NAT need a public IP/port forward or reverse SSH tunnel.

---

## Verify From Your Local Machine

```bash
curl --proxy 'http://SERVER_IP:PROXY_PORT' \
     --proxy-user 'ocproxy:YOUR_PASSWORD' \
     --connect-timeout 8 --max-time 20 -sS \
     https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc|colo)='
```

Then register it locally:

```bash
opencode-ip-rotation proxies add \
  'Server-EU-1=http://ocproxy:YOUR_PASSWORD@SERVER_IP:PROXY_PORT'
opencode-ip-rotation mode proxy-pool
opencode-ip-rotation probe
```

---

## Security Practices

- Never commit proxy URLs, passwords, or private server IPs (`.gitignore` ignores `*.txt`, `.env`, `*.pem`, `*.key`).
- Never expose Tinyproxy without `BasicAuth` and an `Allow` IP/CIDR rule.
- `/etc/tinyproxy/tinyproxy.conf` is written with mode `600`.
