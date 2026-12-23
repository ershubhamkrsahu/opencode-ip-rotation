#!/usr/bin/env bash
# OpenCode IP Rotation - one-script lightweight setup for OpenCode on Linux.
#
# What it does:
#   - Finds an existing OpenCode CLI (or installs the official Linux binary if none is found)
#   - Installs a local app-scoped HTTP/SOCKS proxy with rotateable upstreams
#   - Wraps `opencode` in ~/.local/bin so only OpenCode traffic uses the rotating egress
#   - Supports HTTP/HTTPS/SOCKS5/SOCKS4 proxies and Tor (stream isolation)
#   - Includes install, configure, status, rotate, probe, start/stop, logs, launch and uninstall
#
# Dependencies: bash, python3 (stdlib only), curl (for the local control API), tar (only if
# downloading OpenCode). No Electron, Node.js, npm, sudo or system-wide changes are required.
#
# Usage:
#   ./opencode-ip-rotation.sh                 # interactive menu
#   ./opencode-ip-rotation.sh install
#   ./opencode-ip-rotation.sh configure
#   ./opencode-ip-rotation.sh status
#   ./opencode-ip-rotation.sh rotate
#   ./opencode-ip-rotation.sh probe
#   ./opencode-ip-rotation.sh launch [opencode args...]
#   ./opencode-ip-rotation.sh uninstall
#   ./opencode-ip-rotation.sh help

set -euo pipefail

APP_NAME="OpenCode IP Rotation"
VERSION="1.0.0"
SCRIPT_PATH=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")
SCRIPT_DIR=$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)

HOME_DIR=${HOME}
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME_DIR/.config}/opencode-ip-rotation"
STATE_DIR="${XDG_STATE_HOME:-$HOME_DIR/.local/state}/opencode-ip-rotation"
LIB_DIR="${XDG_DATA_HOME:-$HOME_DIR/.local/share}/opencode-ip-rotation"
BIN_DIR="$HOME_DIR/.local/bin"
BIN_WRAPPER="$BIN_DIR/opencode"
BIN_MANAGER="$BIN_DIR/opencode-ip-rotation"
CONFIG_FILE="$CONFIG_DIR/config.json"
ENV_FILE="$CONFIG_DIR/env"
ROTATOR_PY="$LIB_DIR/rotator.py"
PID_FILE="$STATE_DIR/rotator.pid"
LOG_FILE="$STATE_DIR/rotator.log"
BACKUP_WRAPPER="$STATE_DIR/backup/opencode"
BACKUP_MODE_FILE="$STATE_DIR/backup/opencode.mode"
CREATED_DIRS_FILE="$STATE_DIR/created-dirs"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'; C_CYAN=$'\033[36m'
else
    C_RESET=""; C_BOLD=""; C_DIM=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_CYAN=""
fi

say()  { printf '%s\n' "$*"; }
info() { printf '%s%s%s\n' "$C_CYAN" "$*" "$C_RESET"; }
ok()   { printf '%s✓%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s!%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
err()  { printf '%s✗%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
die()  { err "$*"; exit 1; }
hr()   { printf '%s\n' "────────────────────────────────────────────────────────────"; }

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

is_our_wrapper() {
    [ -f "${1:-}" ] && grep -q 'Managed by OpenCode IP Rotation' "$1" 2>/dev/null
}

is_installed() {
    [ -f "$ROTATOR_PY" ] && [ -f "$CONFIG_FILE" ] && [ -f "$ENV_FILE" ] && is_our_wrapper "$BIN_WRAPPER"
}

daemon_pid() {
    [ -r "$PID_FILE" ] || return 1
    local pid
    pid=$(cat "$PID_FILE" 2>/dev/null || true)
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$pid" 2>/dev/null || return 1
    if [ -r "/proc/$pid/cmdline" ]; then
        tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q 'rotator.py daemon' || return 1
    elif command -v ps >/dev/null 2>&1; then
        ps -p "$pid" -o command= 2>/dev/null | grep -q 'rotator.py daemon' || return 1
    fi
    printf '%s' "$pid"
}

daemon_running() {
    daemon_pid >/dev/null 2>&1
}

config_port() {
    local port=""
    if [ -f "$ENV_FILE" ]; then
        # shellcheck disable=SC1090
        port=$(. "$ENV_FILE" 2>/dev/null; printf '%s' "${OIPR_PORT:-}")
    fi
    if [ -z "$port" ] && [ -f "$CONFIG_FILE" ]; then
        port=$(python3 "$ROTATOR_PY" config get "$CONFIG_FILE" listen_port 2>/dev/null || true)
    fi
    printf '%s' "${port:-38471}"
}

control_url() {
    printf 'http://127.0.0.1:%s' "$(( $(config_port) + 1 ))"
}

control_get() {
    curl -fsS --max-time "${2:-3}" "$(control_url)$1" 2>/dev/null
}

control_post() {
    local path=$1 data=${2:-'{}'} timeout=${3:-30}
    curl -fsS --max-time "$timeout" -X POST "$(control_url)$path" \
        -H 'Content-Type: application/json' -d "$data" 2>/dev/null
}

cfg_get() {
    [ -f "$CONFIG_FILE" ] && [ -f "$ROTATOR_PY" ] || return 1
    python3 "$ROTATOR_PY" config get "$CONFIG_FILE" "$1"
}

cfg_set() {
    python3 "$ROTATOR_PY" config set "$CONFIG_FILE" "$1" "$2"
}

render_env() {
    python3 "$ROTATOR_PY" config render-env "$CONFIG_FILE" "$ENV_FILE" "$PID_FILE" "$LOG_FILE" "$LIB_DIR" "$STATE_DIR" "$CONFIG_FILE"
}

# ---------------------------------------------------------------------------
# Installed runtime (single source; written to ~/.local/share/opencode-ip-rotation)
# ---------------------------------------------------------------------------
write_runtime() {
    mkdir -p "$LIB_DIR"
    cat > "$ROTATOR_PY" <<'PYCODE'
#!/usr/bin/env python3
"""OpenCode IP Rotation runtime: local rotating proxy daemon + config helper."""
import base64
import copy
import errno
import ipaddress
import json
import os
import secrets
import select
import shlex
import signal
import socket
import socketserver
import sqlite3
import ssl
import sys
import threading
import time
import urllib.parse
import urllib.request
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DEFAULT_CONFIG = {
    "enabled": True,
    "mode": "direct",                 # direct | proxy-pool | tor
    "listen_port": 38471,             # proxy port; control port = listen_port + 1
    "proxies": [],                    # http(s)://, socks5://, socks5h://, socks4://, direct://
    "proxy_names": {},                # optional nickname per proxy URL
    "active_proxy": 0,
    "proactive_rotate_every": 0,      # 0 = off; else rotate after N requests
    "cooldown_seconds": 2,
    "max_rotations_per_hour": 60,
    "auto_rotate_on_limit": True,    # wrapper retries non-interactive runs after quota/token errors
    "quota_cooldown_seconds": 86400, # auto-unmark quota-exhausted proxies after 24h
    "tor": {"host": "127.0.0.1", "port": 9050},
    "probe_url": "https://www.cloudflare.com/cdn-cgi/trace",
    "bypass_hosts": ["localhost", "127.0.0.1", "::1"],
    "opencode_bin": "",
}


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


class UpstreamError(Exception):
    pass


def close_quiet(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    try:
        sock.close()
    except OSError:
        pass


def connect_host(host, port, timeout=20):
    """Connect with a parallel Happy-Eyeballs-style race across DNS results.

    Avoids long stalls on machines where IPv6 routes are blackholed: an IPv4
    address can win immediately even when IPv6 results are listed first.
    """
    try:
        ipaddress.ip_address(host)
        return socket.create_connection((host, port), timeout=timeout)
    except ValueError:
        pass
    infos = socket.getaddrinfo(host, port, socket.AF_UNSPEC, socket.SOCK_STREAM)
    seen = set()
    addrs = []
    for family, socktype, proto, _canon, sockaddr in infos:
        key = (family, sockaddr[0])
        if key in seen:
            continue
        seen.add(key)
        addrs.append((family, socktype, proto, sockaddr))
    if not addrs:
        raise OSError("no addresses found for %s" % host)
    deadline = time.time() + max(0.5, float(timeout))
    pending = []
    last_err = None
    try:
        for family, socktype, proto, sockaddr in addrs:
            sock = socket.socket(family, socktype, proto)
            sock.setblocking(False)
            err = sock.connect_ex(sockaddr)
            if err == 0:
                sock.setblocking(True)
                sock.settimeout(None)
                for other in pending:
                    close_quiet(other)
                return sock
            if err in (errno.EINPROGRESS, errno.EWOULDBLOCK, errno.EAGAIN):
                pending.append(sock)
            else:
                last_err = OSError(err, os.strerror(err))
                close_quiet(sock)
        while pending:
            remaining = deadline - time.time()
            if remaining <= 0:
                break
            _, writable, failed = select.select([], pending, pending, min(remaining, 0.25))
            for sock in writable:
                err = sock.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR)
                if err == 0:
                    sock.setblocking(True)
                    sock.settimeout(None)
                    for other in pending:
                        if other is not sock:
                            close_quiet(other)
                    return sock
                last_err = OSError(err, os.strerror(err))
                pending.remove(sock)
                close_quiet(sock)
            for sock in failed:
                if sock in pending:
                    pending.remove(sock)
                close_quiet(sock)
        if last_err is not None:
            raise last_err
        raise socket.timeout("timed out connecting to %s:%s" % (host, port))
    except Exception:
        for sock in pending:
            close_quiet(sock)
        raise


def save_config(path, cfg):
    d = os.path.dirname(os.path.abspath(path))
    os.makedirs(d, exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)
        f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def load_config(path):
    cfg = copy.deepcopy(DEFAULT_CONFIG)
    if path and os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            for key, value in data.items():
                if key == "tor" and isinstance(value, dict):
                    cfg["tor"].update(value)
                else:
                    cfg[key] = value
    return cfg


def port_pair_free(port):
    if not (1024 <= int(port) <= 65534):
        return False
    sockets = []
    try:
        for p in (int(port), int(port) + 1):
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind(("127.0.0.1", p))
            sockets.append(s)
        return True
    except OSError:
        return False
    finally:
        for s in sockets:
            try:
                s.close()
            except OSError:
                pass


def pick_free_port_pair(start):
    for port in range(int(start), 65000, 2):
        if port_pair_free(port):
            return port
    raise ValueError("no free port pair found")


DIRECT_LABEL = "direct (this device)"


def normalize_proxy(raw):
    raw = raw.strip()
    if not raw:
        raise ValueError("empty proxy")
    if raw.lower() in ("direct", "local", "direct://", "local://"):
        return "direct://"
    if "://" not in raw:
        if raw.count(":") == 3:
            host, port, user, password = raw.split(":", 3)
            raw = "http://%s:%s@%s:%s" % (user, password, host, port)
        else:
            raw = "http://" + raw
    parts = urllib.parse.urlsplit(raw)
    scheme = parts.scheme.lower()
    if scheme not in ("http", "https", "socks5", "socks5h", "socks4"):
        raise ValueError("unsupported proxy scheme: %s" % parts.scheme)
    try:
        host = parts.hostname
        port = parts.port
    except ValueError as exc:
        raise ValueError("invalid proxy port: %s" % exc)
    if not host or not port:
        raise ValueError("proxy must include host and port")
    if "/" in parts.path or parts.query or parts.fragment:
        raise ValueError("proxy URL must not contain a path")
    return raw


def mask_proxy(url):
    try:
        p = urllib.parse.urlsplit(url)
        if p.scheme.lower() in ("direct", "local"):
            return DIRECT_LABEL
        host = p.hostname or "?"
        if ":" in host and not host.startswith("["):
            host = "[%s]" % host
        netloc = host + (":%s" % p.port if p.port else "")
        if p.username is not None or p.password is not None:
            netloc = "***@" + netloc
        return "%s://%s" % (p.scheme, netloc)
    except Exception:
        return "(invalid)"


def proxy_names_map(cfg):
    names = cfg.get("proxy_names")
    return names if isinstance(names, dict) else {}


def clean_proxy_name(name):
    name = (name or "").strip()
    if not name:
        return ""
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in name):
        raise ValueError("proxy name must not contain control characters")
    if len(name) > 64:
        raise ValueError("proxy name must be 64 characters or fewer")
    return name


def proxy_label(cfg, url):
    name = proxy_names_map(cfg).get(url)
    if isinstance(name, str) and name.strip():
        return name.strip()
    return mask_proxy(url)


class Upstream:
    def __init__(self, kind, host="", port=0, username="", password="", tls=False, label=""):
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.tls = tls
        self.label = label or kind


def parse_proxy_url(url):
    p = urllib.parse.urlsplit(url)
    scheme = p.scheme.lower()
    username = urllib.parse.unquote(p.username or "")
    password = urllib.parse.unquote(p.password or "")
    if scheme in ("direct", "local"):
        return Upstream("direct", label=DIRECT_LABEL)
    if scheme in ("http", "https"):
        port = p.port or (443 if scheme == "https" else 80)
        return Upstream("http", p.hostname, port, username, password, scheme == "https", mask_proxy(url))
    if scheme in ("socks5", "socks5h"):
        port = p.port or 1080
        return Upstream(scheme, p.hostname, port, username, password, False, mask_proxy(url))
    if scheme == "socks4":
        port = p.port or 1080
        return Upstream("socks4", p.hostname, port, username, "", False, mask_proxy(url))
    raise UpstreamError("unsupported proxy: %s" % mask_proxy(url))


def recv_exact(sock, n):
    out = bytearray()
    while len(out) < n:
        data = sock.recv(n - len(out))
        if not data:
            raise UpstreamError("unexpected EOF from upstream")
        out.extend(data)
    return bytes(out)


def recv_head(sock, max_bytes=65536):
    buf = bytearray()
    while b"\r\n\r\n" not in buf:
        data = sock.recv(4096)
        if not data:
            if not buf:
                return b"", b""
            raise UpstreamError("connection closed before headers completed")
        buf.extend(data)
        if len(buf) > max_bytes:
            raise UpstreamError("headers too large")
    idx = buf.index(b"\r\n\r\n") + 4
    return bytes(buf[:idx]), bytes(buf[idx:])


def split_host_port(value, default_port):
    value = value.strip()
    if value.startswith("["):
        end = value.find("]")
        if end < 0:
            raise UpstreamError("invalid IPv6 target")
        host = value[1:end]
        rest = value[end + 1:]
        port = int(rest[1:]) if rest.startswith(":") else default_port
        return host, port
    if value.count(":") == 1:
        host, p = value.rsplit(":", 1)
        if not p.isdigit():
            raise UpstreamError("invalid target port")
        return host, int(p)
    return value, default_port


def socks5_connect(sock, host, port, username, password, remote_dns):
    offer_auth = bool(username or password)
    methods = bytes([0x02]) if offer_auth else bytes([0x00])
    sock.sendall(bytes([0x05, len(methods)]) + methods)
    resp = recv_exact(sock, 2)
    if resp[0] != 5:
        raise UpstreamError("not a SOCKS5 proxy")
    method = resp[1]
    if method == 0x02:
        u = username.encode("utf-8")[:255]
        p = password.encode("utf-8")[:255]
        sock.sendall(bytes([0x01, len(u)]) + u + bytes([len(p)]) + p)
        auth = recv_exact(sock, 2)
        if auth[1] != 0:
            raise UpstreamError("SOCKS5 authentication failed")
    elif method != 0x00:
        raise UpstreamError("SOCKS5 authentication method refused")

    resolved = host
    if not remote_dns:
        try:
            ipaddress.ip_address(host)
        except ValueError:
            try:
                infos = socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_STREAM)
            except OSError:
                infos = socket.getaddrinfo(host, port, socket.AF_UNSPEC, socket.SOCK_STREAM)
            resolved = infos[0][4][0]
    try:
        ip = ipaddress.ip_address(resolved)
        if ip.version == 4:
            atyp, addr = 1, ip.packed
        else:
            atyp, addr = 4, ip.packed
    except ValueError:
        atyp, addr = 3, resolved.encode("idna")
        if len(addr) > 255:
            raise UpstreamError("SOCKS5 hostname too long")
        addr = bytes([len(addr)]) + addr
    sock.sendall(bytes([0x05, 0x01, 0x00, atyp]) + addr + port.to_bytes(2, "big"))
    reply = recv_exact(sock, 4)
    if reply[0] != 5:
        raise UpstreamError("bad SOCKS5 reply")
    if reply[1] != 0:
        raise UpstreamError("SOCKS5 connect failed (code %d)" % reply[1])
    atyp = reply[3]
    if atyp == 1:
        recv_exact(sock, 4 + 2)
    elif atyp == 4:
        recv_exact(sock, 16 + 2)
    elif atyp == 3:
        ln = recv_exact(sock, 1)[0]
        recv_exact(sock, ln + 2)
    else:
        raise UpstreamError("bad SOCKS5 address type")


def socks4_connect(sock, host, port, userid=""):
    try:
        ip = ipaddress.ip_address(host)
        if ip.version != 4:
            raise ValueError
        ip_bytes = ip.packed
    except ValueError:
        infos = socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_STREAM)
        ip_bytes = socket.inet_aton(infos[0][4][0])
    sock.sendall(bytes([0x04, 0x01]) + port.to_bytes(2, "big") + ip_bytes + userid.encode() + b"\x00")
    reply = recv_exact(sock, 8)
    if reply[1] != 0x5A:
        raise UpstreamError("SOCKS4 connect failed (code %d)" % reply[1])


def open_target(up, host, port, timeout=20):
    if up.kind == "direct":
        sock = connect_host(host, port, timeout)
        sock.settimeout(None)
        return sock
    if up.kind == "http":
        raw = connect_host(up.host, up.port, timeout)
        if up.tls:
            ctx = ssl.create_default_context()
            raw = ctx.wrap_socket(raw, server_hostname=up.host)
        headers = [
            "CONNECT %s:%d HTTP/1.1" % (host, port),
            "Host: %s:%d" % (host, port),
            "Proxy-Connection: keep-alive",
        ]
        if up.username or up.password:
            token = base64.b64encode(("%s:%s" % (up.username, up.password)).encode()).decode()
            headers.append("Proxy-Authorization: Basic " + token)
        raw.sendall(("\r\n".join(headers) + "\r\n\r\n").encode())
        head, _rest = recv_head(raw)
        first = head.split(b"\r\n", 1)[0].split()
        if len(first) < 2 or first[1] != b"200":
            raw.close()
            raise UpstreamError("HTTP proxy refused CONNECT: %s" % head.split(b"\r\n", 1)[0].decode("latin1", "replace"))
        raw.settimeout(None)
        return raw
    if up.kind in ("socks5", "socks5h", "socks4"):
        raw = connect_host(up.host, up.port, timeout)
        try:
            if up.kind == "socks4":
                socks4_connect(raw, host, port, up.username)
            else:
                socks5_connect(raw, host, port, up.username, up.password, up.kind == "socks5h")
        except Exception:
            raw.close()
            raise
        raw.settimeout(None)
        return raw
    raise UpstreamError("unknown upstream type")


def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


class ClientBuffer:
    def __init__(self, sock, initial=b""):
        self.sock = sock
        self.buf = initial

    def readline(self):
        while b"\n" not in self.buf:
            data = self.sock.recv(65536)
            if not data:
                line, self.buf = self.buf, b""
                return line
            self.buf += data
        idx = self.buf.index(b"\n") + 1
        line, self.buf = self.buf[:idx], self.buf[idx:]
        return line

    def read_some(self, n=65536):
        if self.buf:
            data, self.buf = self.buf[:n], self.buf[n:]
            return data
        return self.sock.recv(n)

    def readexact(self, n):
        out = bytearray()
        while len(out) < n:
            data = self.read_some(min(65536, n - len(out)))
            if not data:
                raise UpstreamError("client closed request body early")
            out.extend(data)
        return bytes(out)


class ProxyRequestHandler(socketserver.BaseRequestHandler):
    def handle(self):
        client = self.request
        client.settimeout(60)
        try:
            head, rest = recv_head(client)
        except Exception:
            return
        if not head:
            return
        # Header read is bounded; established tunnels/streams must not idle out.
        client.settimeout(None)
        lines = head.decode("latin1").split("\r\n")
        parts = lines[0].split()
        if len(parts) < 3:
            send_http_error(client, 400, "Bad request")
            return
        method, target, version = parts[0].upper(), parts[1], parts[2]
        headers = lines[1:]
        state = self.server.state
        if method == "CONNECT":
            try:
                host, port = split_host_port(target, 443)
            except Exception as exc:
                send_http_error(client, 400, str(exc))
                return
            try:
                upstream_sock, up_label = state.open_with_failover(host, port)
            except Exception as exc:
                log("CONNECT %s:%d failed: %s" % (host, port, exc))
                send_http_error(client, 502, "Egress upstream unavailable: %s" % exc)
                return
            log("CONNECT %s:%d via %s" % (host, port, up_label))
            try:
                client.sendall(b"HTTP/1.1 200 Connection Established\r\nProxy-Agent: OpenCode-IP-Rotation\r\n\r\n")
                if rest:
                    upstream_sock.sendall(rest)
                state.register_tunnel(client, upstream_sock)
                t = threading.Thread(target=pipe, args=(client, upstream_sock), daemon=True)
                t.start()
                pipe(upstream_sock, client)
                t.join(timeout=2)
            except OSError:
                pass
            finally:
                state.unregister_tunnel(client, upstream_sock)
                close_quiet(client)
                close_quiet(upstream_sock)
            return

        # Plain HTTP proxy request (absolute URI)
        try:
            url = urllib.parse.urlsplit(target)
            if not url.hostname:
                raise UpstreamError("expected an absolute http:// URL")
            host = url.hostname
            port = url.port or (443 if url.scheme == "https" else 80)
        except Exception as exc:
            send_http_error(client, 400, str(exc))
            return
        try:
            upstream_sock, up_label = state.open_with_failover(host, port)
        except Exception as exc:
            log("HTTP %s:%d failed: %s" % (host, port, exc))
            send_http_error(client, 502, "Egress upstream unavailable: %s" % exc)
            return
        log("HTTP %s %s:%d via %s" % (method, host, port, up_label))
        try:
            if url.scheme == "https":
                ctx = ssl.create_default_context()
                upstream_sock = ctx.wrap_socket(upstream_sock, server_hostname=host)
            path = url.path or "/"
            if url.query:
                path += "?" + url.query
            lower_headers = [h.lower() for h in headers]
            body_len = None
            chunked = False
            for h in lower_headers:
                if h.startswith("content-length:"):
                    try:
                        body_len = int(h.split(":", 1)[1].strip())
                    except ValueError:
                        body_len = None
                if h.startswith("transfer-encoding:") and "chunked" in h:
                    chunked = True
            out_headers = []
            for h in headers:
                low = h.lower()
                if low.startswith("proxy-connection:") or low.startswith("proxy-authorization:") or low.startswith("connection:"):
                    continue
                out_headers.append(h)
            out_headers.append("Connection: close")
            req = "%s %s %s\r\n" % (method, path, version) + "\r\n".join(out_headers) + "\r\n\r\n"
            upstream_sock.sendall(req.encode("latin1"))
            reader = ClientBuffer(client, rest)
            if chunked:
                while True:
                    line = reader.readline()
                    if not line:
                        break
                    upstream_sock.sendall(line)
                    size_text = line.strip().split(b";", 1)[0]
                    size = int(size_text, 16)
                    if size == 0:
                        while True:
                            trailer = reader.readline()
                            if not trailer:
                                break
                            upstream_sock.sendall(trailer)
                            if trailer in (b"\r\n", b"\n"):
                                break
                        break
                    upstream_sock.sendall(reader.readexact(size + 2))
            elif body_len:
                remaining = body_len
                while remaining > 0:
                    data = reader.read_some(min(65536, remaining))
                    if not data:
                        raise UpstreamError("client closed request body early")
                    upstream_sock.sendall(data)
                    remaining -= len(data)
            pipe(upstream_sock, client)
        except OSError:
            pass
        finally:
            close_quiet(upstream_sock)
            close_quiet(client)


def send_http_error(client, code, message):
    reason = {400: "Bad Request", 502: "Bad Gateway"}.get(code, "Error")
    body = (message + "\n").encode("utf-8")
    try:
        client.sendall(
            ("HTTP/1.1 %d %s\r\nContent-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % (code, reason, len(body))).encode()
            + body
        )
    except OSError:
        pass


class RuntimeState:
    def __init__(self, cfg, config_path, state_dir):
        self.cfg = cfg
        self.config_path = config_path
        self.state_dir = state_dir
        self.lock = threading.RLock()
        self.started_at = time.time()
        n = len(cfg.get("proxies") or [])
        try:
            idx = int(cfg.get("active_proxy", 0))
        except Exception:
            idx = 0
        self.active_index = (idx % n) if n else 0
        self.tor_identity = secrets.token_hex(8)
        self.burnt = set()
        self.quota_exhausted = {}
        self.history = deque(maxlen=100)
        self.request_count = 0
        self.routed_since_rotate = 0
        self.usage_day = time.strftime("%Y-%m-%d", time.gmtime())
        self.usage_today = {}
        self.last_rotation_at = 0.0
        self.rotation_times = deque()
        self.active_sockets = set()
        self.last_rotation = None
        self.stop_event = threading.Event()
        self.next_history_id = 1
        self.segments_path = os.path.join(state_dir, "segments.json")
        self.segments = self._load_segments()
        self._record_segment_locked(self._active_label_locked())

    # --- proxy selection -------------------------------------------------
    def _load_segments(self):
        try:
            with open(self.segments_path, encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, list):
                return [s for s in data if isinstance(s, dict) and "at" in s and "proxy" in s]
        except Exception:
            pass
        return []

    def _save_segments_locked(self):
        try:
            os.makedirs(self.state_dir, exist_ok=True)
            tmp = self.segments_path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.segments, f)
            try:
                os.chmod(tmp, 0o600)
            except OSError:
                pass
            os.replace(tmp, self.segments_path)
        except Exception:
            pass

    def _active_label_locked(self):
        mode = self._mode()
        if mode == "direct":
            return "direct"
        if mode == "tor":
            return "tor:" + self.tor_identity[:8]
        proxies = self._proxy_list()
        if not proxies:
            return "-"
        return proxy_label(self.cfg, proxies[self.active_index % len(proxies)])

    def _record_segment_locked(self, label):
        if not label or label == "-":
            return
        if self.segments and self.segments[-1].get("proxy") == label:
            return
        self.segments.append({"at": time.time(), "proxy": label})
        if len(self.segments) > 5000:
            self.segments = self.segments[-5000:]
        self._save_segments_locked()
    def _mode(self):
        return self.cfg.get("mode", "direct")

    def _proxy_list(self):
        return list(self.cfg.get("proxies") or [])

    def _spec_for_proxy_locked(self, url):
        spec = parse_proxy_url(url)
        spec.label = proxy_label(self.cfg, url)
        return spec

    def _quota_cooldown(self):
        try:
            return max(0, int(self.cfg.get("quota_cooldown_seconds") or 0))
        except Exception:
            return 86400

    def _prune_exhausted_locked(self):
        cooldown = self._quota_cooldown()
        if cooldown <= 0:
            self.quota_exhausted.clear()
            return
        now = time.time()
        for proxy in [p for p, ts in self.quota_exhausted.items() if now - ts >= cooldown]:
            self.quota_exhausted.pop(proxy, None)

    def _proxy_available_locked(self, proxy):
        return proxy not in self.burnt and proxy not in self.quota_exhausted

    def _roll_usage_day_locked(self):
        today = time.strftime("%Y-%m-%d", time.gmtime())
        if today != self.usage_day:
            self.usage_day = today
            self.usage_today = {}

    def _record_usage_locked(self, key):
        self._roll_usage_day_locked()
        self.usage_today[key] = self.usage_today.get(key, 0) + 1

    def _tor_spec(self):
        ident = self.tor_identity
        tor = self.cfg.get("tor") or {}
        host = tor.get("host") or "127.0.0.1"
        port = int(tor.get("port") or 9050)
        return Upstream(
            "socks5h", host, port,
            username="ocipr-" + ident, password=ident,
            label="tor:" + ident[:8],
        )

    def _current_spec_locked(self, for_probe=False):
        mode = self._mode()
        if mode == "direct":
            return Upstream("direct", label="direct")
        if mode == "tor":
            return self._tor_spec()
        if mode == "proxy-pool":
            proxies = self._proxy_list()
            if not proxies:
                raise UpstreamError("proxy-pool mode has no proxies configured")
            self._prune_exhausted_locked()
            n = len(proxies)
            for off in range(n):
                idx = (self.active_index + off) % n
                if self._proxy_available_locked(proxies[idx]):
                    return self._spec_for_proxy_locked(proxies[idx])
            if for_probe:
                return self._spec_for_proxy_locked(proxies[self.active_index % n])
            raise UpstreamError("no available proxy (all are marked burnt or quota-exhausted); clear marks or wait for quota cooldown")
        raise UpstreamError("unknown mode: %s" % mode)

    def _candidate_specs_locked(self):
        mode = self._mode()
        if mode == "direct":
            return [(None, Upstream("direct", label="direct"))]
        if mode == "tor":
            return [(None, self._tor_spec())]
        if mode == "proxy-pool":
            proxies = self._proxy_list()
            if not proxies:
                return []
            self._prune_exhausted_locked()
            n = len(proxies)
            order = []
            for off in range(n):
                idx = (self.active_index + off) % n
                if self._proxy_available_locked(proxies[idx]):
                    order.append(idx)
            return [(idx, self._spec_for_proxy_locked(proxies[idx])) for idx in order]
        return []

    def _append_history_locked(self, ok_flag, reason, old_label, new_label, detail, method=None):
        entry = {
            "id": self.next_history_id,
            "at": time.time(),
            "ok": bool(ok_flag),
            "method": method or self._mode(),
            "reason": reason,
            "from": old_label,
            "to": new_label,
            "detail": detail,
        }
        self.next_history_id += 1
        self.history.append(entry)
        self.last_rotation = entry
        return entry

    def _rotate_locked(self, reason, automatic=False):
        now = time.time()
        if automatic:
            if now - self.last_rotation_at < float(self.cfg.get("cooldown_seconds") or 0):
                return None
            while self.rotation_times and self.rotation_times[0] < now - 3600:
                self.rotation_times.popleft()
            if len(self.rotation_times) >= int(self.cfg.get("max_rotations_per_hour") or 60):
                return None

        mode = self._mode()
        if mode == "direct":
            entry = self._append_history_locked(True, reason, "direct", "direct", "Direct mode has no upstream to rotate", "direct")
            return {"ok": True, "result": entry}

        if mode == "tor":
            old = self.tor_identity
            self.tor_identity = secrets.token_hex(8)
            entry = self._append_history_locked(
                True, reason, "tor:" + old[:8], "tor:" + self.tor_identity[:8],
                "New isolated Tor SOCKS credentials (new circuit for new connections)", "tor",
            )
            self._record_segment_locked("tor:" + self.tor_identity[:8])
            self.last_rotation_at = now
            self.rotation_times.append(now)
            self.routed_since_rotate = 0
            return {"ok": True, "result": entry}

        if mode == "proxy-pool":
            proxies = self._proxy_list()
            if not proxies:
                entry = self._append_history_locked(False, reason, "-", "-", "No proxies configured", "proxy-pool")
                return {"ok": False, "result": entry}
            self._prune_exhausted_locked()
            n = len(proxies)
            old_idx = self.active_index % n
            old_label = proxy_label(self.cfg, proxies[old_idx])
            next_idx = None
            for off in range(1, n + 1):
                idx = (old_idx + off) % n
                if self._proxy_available_locked(proxies[idx]):
                    next_idx = idx
                    break
            if next_idx is None:
                entry = self._append_history_locked(
                    False, reason, old_label, "-",
                    "All proxies are marked burnt or quota-exhausted; clear marks or wait for quota cooldown", "proxy-pool",
                )
                return {"ok": False, "result": entry}
            self.active_index = next_idx
            if not automatic:
                self.cfg["active_proxy"] = next_idx
                try:
                    save_config(self.config_path, self.cfg)
                except Exception:
                    pass
            new_label = proxy_label(self.cfg, proxies[next_idx])
            entry = self._append_history_locked(
                True, reason, old_label, new_label,
                "Switched proxy #%d (%s) -> #%d (%s)" % (old_idx + 1, old_label, next_idx + 1, new_label), "proxy-pool",
            )
            self._record_segment_locked(new_label)
            self.last_rotation_at = now
            self.rotation_times.append(now)
            self.routed_since_rotate = 0
            return {"ok": True, "result": entry}

        entry = self._append_history_locked(False, reason, "-", "-", "Unknown mode", mode)
        return {"ok": False, "result": entry}

    def _maybe_proactive_locked(self):
        try:
            every = int(self.cfg.get("proactive_rotate_every") or 0)
        except Exception:
            every = 0
        if every > 0 and self.routed_since_rotate >= every:
            self._rotate_locked("proactive every %d requests" % every, automatic=True)
            self.routed_since_rotate = 0

    def rotate(self, reason="manual", automatic=False):
        close_needed = False
        with self.lock:
            old_mode = self._mode()
            res = self._rotate_locked(reason, automatic=automatic)
            if res is None:
                return {"ok": False, "skipped": True, "detail": "Rotation skipped (cooldown or hourly limit)"}
            if res.get("ok") and old_mode != "direct":
                close_needed = True
        if close_needed:
            self.close_all_tunnels()
        return res

    def select_proxy(self, index_1based, reason="manual"):
        close_needed = False
        with self.lock:
            if self._mode() != "proxy-pool":
                return {"ok": False, "detail": "Proxy selection applies to proxy-pool mode"}
            proxies = self._proxy_list()
            if not proxies:
                return {"ok": False, "detail": "No proxies configured"}
            try:
                idx = int(index_1based) - 1
            except Exception:
                return {"ok": False, "detail": "Invalid proxy index"}
            if idx < 0 or idx >= len(proxies):
                return {"ok": False, "detail": "Proxy index out of range"}
            old_idx = self.active_index % len(proxies)
            old_label = proxy_label(self.cfg, proxies[old_idx])
            new_proxy = proxies[idx]
            new_label = proxy_label(self.cfg, new_proxy)
            self.burnt.discard(new_proxy)
            self.quota_exhausted.pop(new_proxy, None)
            self.active_index = idx
            self.cfg["active_proxy"] = idx
            try:
                save_config(self.config_path, self.cfg)
            except Exception:
                pass
            now = time.time()
            self.routed_since_rotate = 0
            self.last_rotation_at = now
            entry = self._append_history_locked(
                True, reason, old_label, new_label,
                "Selected proxy #%d (%s) -> #%d (%s)" % (old_idx + 1, old_label, idx + 1, new_label), "proxy-pool",
            )
            self._record_segment_locked(new_label)
            res = {"ok": True, "result": entry}
            if idx != old_idx:
                close_needed = True
        if close_needed:
            self.close_all_tunnels()
        return res

    def mark_exhausted(self, reason="token/usage limit reached"):
        close_needed = False
        with self.lock:
            if self._mode() != "proxy-pool":
                return {"ok": False, "detail": "quota exhaustion handling is only used in proxy-pool mode"}
            proxies = self._proxy_list()
            if not proxies:
                return {"ok": False, "detail": "no proxies configured"}
            self._prune_exhausted_locked()
            n = len(proxies)
            old_idx = self.active_index % n
            old_proxy = proxies[old_idx]
            old_label = proxy_label(self.cfg, old_proxy)
            self.quota_exhausted[old_proxy] = time.time()
            next_idx = None
            for off in range(1, n + 1):
                idx = (old_idx + off) % n
                if self._proxy_available_locked(proxies[idx]):
                    next_idx = idx
                    break
            now = time.time()
            self.routed_since_rotate = 0
            if next_idx is None:
                detail = "Marked proxy #%d (%s) quota-exhausted; no other available proxy" % (old_idx + 1, old_label)
                entry = self._append_history_locked(False, reason, old_label, "-", detail, "proxy-pool")
                res = {"ok": False, "result": entry, "quota_exhausted": len(self.quota_exhausted), "detail": detail}
            else:
                self.active_index = next_idx
                self.cfg["active_proxy"] = next_idx
                try:
                    save_config(self.config_path, self.cfg)
                except Exception:
                    pass
                new_label = proxy_label(self.cfg, proxies[next_idx])
                detail = "Marked proxy #%d (%s) quota-exhausted; switched to #%d (%s)" % (old_idx + 1, old_label, next_idx + 1, new_label)
                entry = self._append_history_locked(True, reason, old_label, new_label, detail, "proxy-pool")
                self._record_segment_locked(new_label)
                self.last_rotation_at = now
                self.rotation_times.append(now)
                res = {"ok": True, "result": entry, "quota_exhausted": len(self.quota_exhausted), "detail": detail}
                close_needed = True
        if close_needed:
            self.close_all_tunnels()
        return res

    # --- upstream / tunnels ---------------------------------------------
    def open_with_failover(self, host, port):
        with self.lock:
            self._maybe_proactive_locked()
            self.request_count += 1
            self.routed_since_rotate += 1
            candidates = self._candidate_specs_locked()
            mode = self._mode()
        if not candidates:
            if mode == "proxy-pool":
                raise UpstreamError("no available proxy (all are marked burnt or quota-exhausted); clear marks or wait for quota cooldown")
            raise UpstreamError("no proxies configured for proxy-pool mode")
        last_err = None
        for idx, spec in candidates:
            try:
                sock = open_target(spec, host, port)
                with self.lock:
                    if mode == "proxy-pool" and idx is not None:
                        self.active_index = idx
                        proxies = self._proxy_list()
                        if proxies and proxies[idx] in self.burnt:
                            self.burnt.discard(proxies[idx])
                        self._record_usage_locked(proxies[idx] if idx < len(proxies) else spec.label)
                        if idx < len(proxies):
                            self._record_segment_locked(proxy_label(self.cfg, proxies[idx]))
                    else:
                        self._record_usage_locked(spec.label)
                return sock, spec.label
            except Exception as exc:
                last_err = exc
                if mode == "proxy-pool" and idx is not None:
                    with self.lock:
                        proxies = self._proxy_list()
                        if idx < len(proxies):
                            bad_label = proxy_label(self.cfg, proxies[idx])
                            self.burnt.add(proxies[idx])
                            if self.active_index == idx:
                                self._rotate_locked("proxy failed: %s" % exc)
                            else:
                                self._append_history_locked(False, "proxy failed", bad_label, "-", str(exc), "proxy-pool")
                continue
        raise UpstreamError(str(last_err) if last_err else "no upstream available")

    def register_tunnel(self, client, upstream):
        with self.lock:
            self.active_sockets.add(client)
            self.active_sockets.add(upstream)

    def unregister_tunnel(self, client, upstream):
        with self.lock:
            self.active_sockets.discard(client)
            self.active_sockets.discard(upstream)

    def close_all_tunnels(self):
        with self.lock:
            socks = list(self.active_sockets)
            self.active_sockets.clear()
        for sock in socks:
            close_quiet(sock)

    def clear_burnt(self):
        with self.lock:
            count = len(self.burnt) + len(self.quota_exhausted)
            self.burnt.clear()
            self.quota_exhausted.clear()
            return count

    def clear_history(self):
        with self.lock:
            count = len(self.history)
            self.history.clear()
            self.last_rotation = None
            return count

    # --- probe / status --------------------------------------------------
    def probe(self):
        with self.lock:
            try:
                spec = self._current_spec_locked(for_probe=True)
            except Exception as exc:
                return {"ok": False, "error": str(exc)}
        cfg = self.cfg
        url = cfg.get("probe_url") or "https://www.cloudflare.com/cdn-cgi/trace"
        start = time.time()
        raw_sock = None
        try:
            p = urllib.parse.urlsplit(url)
            if p.scheme not in ("http", "https") or not p.hostname:
                raise UpstreamError("invalid probe_url")
            port = p.port or (443 if p.scheme == "https" else 80)
            path = p.path or "/"
            if p.query:
                path += "?" + p.query
            raw_sock = open_target(spec, p.hostname, port, timeout=15)
            if p.scheme == "https":
                ctx = ssl.create_default_context()
                raw_sock = ctx.wrap_socket(raw_sock, server_hostname=p.hostname)
            raw_sock.settimeout(15)
            req = (
                "GET %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: opencode-ip-rotation/1\r\n"
                "Accept: */*\r\nConnection: close\r\n\r\n" % (path, p.hostname)
            )
            raw_sock.sendall(req.encode())
            chunks = []
            total = 0
            while total < 65536:
                data = raw_sock.recv(4096)
                if not data:
                    break
                chunks.append(data)
                total += len(data)
            raw = b"".join(chunks)
            if b"\r\n\r\n" in raw:
                head, body = raw.split(b"\r\n\r\n", 1)
            else:
                head, body = b"", raw
            status_line = head.split(b"\r\n", 1)[0].decode("latin1", "replace")
            text = body.decode("utf-8", "replace")
            info = {}
            for line in text.splitlines():
                if "=" in line:
                    k, v = line.split("=", 1)
                    info[k.strip()] = v.strip()
            ip = info.get("ip") or text.strip()[:160]
            if not ip:
                raise UpstreamError("probe returned empty body (%s)" % status_line)
            return {
                "ok": True,
                "ip": ip,
                "colo": info.get("colo"),
                "loc": info.get("loc"),
                "latency_ms": int((time.time() - start) * 1000),
                "active": spec.label,
                "probe_url": url,
            }
        except Exception as exc:
            return {
                "ok": False,
                "error": str(exc),
                "latency_ms": int((time.time() - start) * 1000),
                "active": spec.label,
                "probe_url": url,
            }
        finally:
            if raw_sock is not None:
                close_quiet(raw_sock)

    def status(self):
        with self.lock:
            self._prune_exhausted_locked()
            self._roll_usage_day_locked()
            proxies = self._proxy_list()
            try:
                active = self._current_spec_locked(for_probe=True).label
            except Exception:
                active = None
            try:
                active_idx = self.active_index
                masked = [mask_proxy(p) for p in proxies]
            except Exception:
                active_idx = 0
                masked = []
            now = time.time()
            next_utc_midnight = (int(now) // 86400 + 1) * 86400
            pool = []
            for i, proxy in enumerate(proxies):
                exhausted_at = self.quota_exhausted.get(proxy)
                pool.append({
                    "index": i + 1,
                    "proxy": proxy_label(self.cfg, proxy),
                    "address": mask_proxy(proxy),
                    "active": i == active_idx,
                    "available": self._proxy_available_locked(proxy),
                    "requests_today": int(self.usage_today.get(proxy, 0)),
                    "quota_exhausted": exhausted_at is not None,
                    "exhausted_at": exhausted_at,
                })
            return {
                "utc_day": self.usage_day,
                "quota_resets_at": next_utc_midnight,
                "pool": pool,
                "running": True,
                "pid": os.getpid(),
                "mode": self._mode(),
                "listen_port": int(self.cfg.get("listen_port") or 38471),
                "control_port": int(self.cfg.get("listen_port") or 38471) + 1,
                "proxy_url": "http://127.0.0.1:%s" % int(self.cfg.get("listen_port") or 38471),
                "active": active,
                "active_proxy_index": active_idx,
                "proxies": masked,
                "burnt": len(self.burnt),
                "quota_exhausted": [proxy_label(self.cfg, p) for p in self.quota_exhausted],
                "quota_cooldown_seconds": self._quota_cooldown(),
                "auto_rotate_on_limit": bool(self.cfg.get("auto_rotate_on_limit", True)),
                "request_count": self.request_count,
                "routed_since_rotate": self.routed_since_rotate,
                "proactive_rotate_every": self.cfg.get("proactive_rotate_every", 0),
                "tor_identity": self.tor_identity[:8] if self._mode() == "tor" else None,
                "last_rotation": self.last_rotation,
                "history": list(self.history)[-12:],
                "uptime_seconds": int(time.time() - self.started_at),
            }

    def quota_report(self):
        data = self.status()
        with self.lock:
            segments = sorted(self.segments, key=lambda s: float(s.get("at") or 0))
        now = time.time()
        day_start = (int(now) // 86400) * 86400
        data_home = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
        db_path = os.path.join(data_home, "opencode", "opencode.db")
        if not os.path.isfile(db_path) and os.name == "nt":
            local_app = os.environ.get("LOCALAPPDATA") or ""
            if local_app:
                alt_db = os.path.join(local_app, "opencode", "opencode.db")
                if os.path.isfile(alt_db):
                    db_path = alt_db
        zero = lambda: {"input": 0, "output": 0, "reasoning": 0, "cache_read": 0, "cache_write": 0, "total": 0}
        usage = {}
        grand_total = 0
        db_ok = False
        db_error = None
        if os.path.isfile(db_path):
            try:
                con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(db_path), uri=True, timeout=2)
                cur = con.cursor()
                cur.execute(
                    "select time_created, data from session_message "
                    "where type='assistant' and time_created >= ? order by time_created",
                    (int(day_start) * 1000,),
                )
                aliases = {}
                for item in data.get("pool") or []:
                    label = item.get("proxy")
                    address = item.get("address")
                    if label:
                        aliases[label] = label
                    if address and label:
                        aliases[address] = label
                seg_idx = -1
                for i, seg in enumerate(segments):
                    if float(seg.get("at") or 0) <= day_start:
                        seg_idx = i
                    else:
                        break
                for tc, raw in cur.fetchall():
                    ts = float(tc or 0) / 1000.0
                    while seg_idx + 1 < len(segments) and float(segments[seg_idx + 1].get("at") or 0) <= ts:
                        seg_idx += 1
                    raw_label = segments[seg_idx]["proxy"] if seg_idx >= 0 else "before tracking"
                    label = aliases.get(raw_label, raw_label)
                    try:
                        msg = json.loads(raw)
                    except Exception:
                        continue
                    tokens = msg.get("tokens") or {}
                    def n(v):
                        try:
                            return max(0, int(v or 0))
                        except Exception:
                            return 0
                    cache = tokens.get("cache") or {}
                    row = usage.setdefault(label, zero())
                    vals = {
                        "input": n(tokens.get("input")),
                        "output": n(tokens.get("output")),
                        "reasoning": n(tokens.get("reasoning")),
                        "cache_read": n(cache.get("read")),
                        "cache_write": n(cache.get("write")),
                    }
                    vals["total"] = sum(vals.values())
                    for k, v in vals.items():
                        row[k] += v
                    grand_total += vals["total"]
                con.close()
                db_ok = True
            except Exception as exc:
                db_error = str(exc)
        pool = data.get("pool") or []
        for item in pool:
            item["tokens_today"] = usage.pop(item.get("proxy"), zero())
        untracked = usage.pop("before tracking", zero())
        data["tokens_today_total"] = grand_total
        data["tokens_today_untracked"] = untracked
        data["tokens_today_other"] = usage
        data["db_ok"] = db_ok
        data["db_error"] = db_error
        return data


class ThreadingProxyServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


class ControlHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        # Keep control polling quiet.
        return

    def _send(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except OSError:
            pass

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        state = self.server.state
        if path in ("/status", "/"):
            self._send(200, state.status())
        elif path == "/quota":
            self._send(200, state.quota_report())
        elif path == "/health":
            self._send(200, {"ok": True})
        else:
            self._send(404, {"ok": False, "error": "not found"})

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        state = self.server.state
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length > 0 else b""
        try:
            body = json.loads(raw.decode("utf-8")) if raw else {}
        except Exception:
            body = {}
        if path == "/rotate":
            res = state.rotate(body.get("reason") or "manual", automatic=False)
            self._send(200, res)
        elif path == "/select":
            res = state.select_proxy(body.get("index"), body.get("reason") or "manual")
            self._send(200, res)
        elif path in ("/quota-exhausted", "/mark-exhausted"):
            res = state.mark_exhausted(body.get("reason") or "token/usage limit reached")
            self._send(200, res)
        elif path == "/probe":
            res = state.probe()
            self._send(200, res)
        elif path == "/clear-burnt":
            count = state.clear_burnt()
            self._send(200, {"ok": True, "cleared": count, "status": state.status()})
        elif path == "/clear-history":
            count = state.clear_history()
            self._send(200, {"ok": True, "cleared": count, "status": state.status()})
        elif path == "/stop":
            self._send(200, {"ok": True})
            state.stop_event.set()
        else:
            self._send(404, {"ok": False, "error": "not found"})


def run_daemon(config_path, state_dir):
    cfg = load_config(config_path)
    os.makedirs(state_dir, exist_ok=True)
    pid_path = os.path.join(state_dir, "rotator.pid")
    port = int(cfg.get("listen_port") or 38471)
    ctrl_port = port + 1
    state = RuntimeState(cfg, config_path, state_dir)
    try:
        proxy_server = ThreadingProxyServer(("127.0.0.1", port), ProxyRequestHandler)
        proxy_server.state = state
        control_server = ThreadingHTTPServer(("127.0.0.1", ctrl_port), ControlHandler)
        control_server.state = state
        control_server.daemon_threads = True
    except OSError as exc:
        print("failed to bind %s/%s: %s" % (port, ctrl_port, exc), file=sys.stderr, flush=True)
        return 1

    with open(pid_path, "w", encoding="utf-8") as f:
        f.write(str(os.getpid()) + "\n")

    def on_signal(_signum, _frame):
        state.stop_event.set()

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    t_proxy = threading.Thread(target=proxy_server.serve_forever, daemon=True)
    t_ctrl = threading.Thread(target=control_server.serve_forever, daemon=True)
    t_proxy.start()
    t_ctrl.start()
    log("started pid=%d mode=%s proxy=127.0.0.1:%d control=127.0.0.1:%d" % (os.getpid(), cfg.get("mode"), port, ctrl_port))

    try:
        state.stop_event.wait()
    finally:
        log("stopping")
        proxy_server.shutdown()
        control_server.shutdown()
        proxy_server.server_close()
        control_server.server_close()
        state.close_all_tunnels()
        try:
            with open(pid_path, encoding="utf-8") as f:
                if f.read().strip() == str(os.getpid()):
                    os.unlink(pid_path)
        except OSError:
            pass
    return 0


# ---------------------------------------------------------------------------
# Config CLI used by the bash manager
# ---------------------------------------------------------------------------
def cfg_cmd(args):
    if not args:
        print("config command missing", file=sys.stderr)
        return 2
    action = args[0]
    rest = args[1:]

    if action == "init-config":
        path, opencode_bin = rest[0], rest[1]
        is_new = not os.path.exists(path)
        cfg = load_config(path)
        if is_new and not port_pair_free(cfg.get("listen_port", DEFAULT_CONFIG["listen_port"])):
            old = cfg.get("listen_port", DEFAULT_CONFIG["listen_port"])
            cfg["listen_port"] = pick_free_port_pair(int(old) + 2)
            print("note: local port %s/%s is busy; using %s/%s" % (old, int(old) + 1, cfg["listen_port"], cfg["listen_port"] + 1), file=sys.stderr)
        if opencode_bin:
            cfg["opencode_bin"] = opencode_bin
        save_config(path, cfg)
        return 0

    path = rest[0]
    cfg = load_config(path)

    if action == "get":
        key = rest[1]
        cur = cfg
        for part in key.split("."):
            cur = cur[part]
        if isinstance(cur, (dict, list)):
            print(json.dumps(cur))
        elif isinstance(cur, bool):
            print("true" if cur else "false")
        else:
            print(cur)
        return 0

    if action == "set":
        key, value = rest[1], rest[2]
        parts = key.split(".")
        cur = cfg
        for part in parts[:-1]:
            cur = cur[part]
        leaf = parts[-1]
        defaults = DEFAULT_CONFIG
        dcur = defaults
        for part in parts[:-1]:
            dcur = dcur[part]
        current = cur.get(leaf, dcur.get(leaf))
        if leaf in ("listen_port", "active_proxy", "proactive_rotate_every", "cooldown_seconds", "max_rotations_per_hour", "quota_cooldown_seconds"):
            ivalue = int(value)
            if leaf == "listen_port":
                if not (1024 <= ivalue <= 65534):
                    raise ValueError("listen_port must be between 1024 and 65534")
                if ivalue in (9050, 9150):
                    raise ValueError("listen_port collides with a common Tor port")
                if ivalue != current and not port_pair_free(ivalue):
                    raise ValueError("port pair %d/%d is already in use" % (ivalue, ivalue + 1))
            if leaf in ("proactive_rotate_every", "cooldown_seconds", "max_rotations_per_hour", "quota_cooldown_seconds") and ivalue < 0:
                raise ValueError("%s must be >= 0" % leaf)
            if leaf == "max_rotations_per_hour" and ivalue < 1:
                raise ValueError("max_rotations_per_hour must be >= 1")
            cur[leaf] = ivalue
        elif leaf == "tor" and value == "":
            pass
        elif isinstance(current, bool):
            cur[leaf] = value.strip().lower() in ("1", "true", "yes", "on")
        elif key == "tor.port" or (leaf == "port" and parts[0] == "tor"):
            cur[leaf] = int(value)
        elif key == "mode":
            if value not in ("direct", "proxy-pool", "tor"):
                raise ValueError("mode must be direct, proxy-pool or tor")
            cur[leaf] = value
        elif key == "listen_port":
            cur[leaf] = int(value)
        else:
            cur[leaf] = value
        save_config(path, cfg)
        return 0

    if action == "add-proxies":
        values = rest[1:]
        current = list(cfg.get("proxies") or [])
        names = proxy_names_map(cfg)
        added = 0
        for raw in values:
            name = None
            value = raw
            if "=" in raw and "://" not in raw.split("=", 1)[0]:
                candidate, remainder = raw.split("=", 1)
                if candidate.strip() and ":" not in candidate and remainder.strip():
                    name = clean_proxy_name(candidate)
                    value = remainder
            url = normalize_proxy(value)
            if url not in current:
                current.append(url)
                added += 1
            if name is not None:
                if name:
                    names[url] = name
                else:
                    names.pop(url, None)
        cfg["proxies"] = current
        cfg["proxy_names"] = names
        save_config(path, cfg)
        print(added)
        return 0

    if action == "remove-proxy":
        index = int(rest[1])
        current = list(cfg.get("proxies") or [])
        if index < 1 or index > len(current):
            raise ValueError("proxy number out of range")
        removed = current.pop(index - 1)
        names = proxy_names_map(cfg)
        names.pop(removed, None)
        cfg["proxies"] = current
        cfg["proxy_names"] = names
        if current:
            cfg["active_proxy"] = int(cfg.get("active_proxy") or 0) % len(current)
        else:
            cfg["active_proxy"] = 0
        save_config(path, cfg)
        print(proxy_label(cfg, removed))
        return 0

    if action == "name-proxy":
        index = int(rest[1])
        raw_name = rest[2] if len(rest) > 2 else ""
        current = list(cfg.get("proxies") or [])
        if index < 1 or index > len(current):
            raise ValueError("proxy number out of range")
        url = current[index - 1]
        name = clean_proxy_name(raw_name)
        names = proxy_names_map(cfg)
        if name:
            names[url] = name
        else:
            names.pop(url, None)
        cfg["proxy_names"] = names
        save_config(path, cfg)
        print(proxy_label(cfg, url))
        return 0

    if action == "clear-proxies":
        cfg["proxies"] = []
        cfg["proxy_names"] = {}
        cfg["active_proxy"] = 0
        save_config(path, cfg)
        return 0

    if action == "list-proxies":
        for i, raw in enumerate(cfg.get("proxies") or [], 1):
            label = proxy_label(cfg, raw)
            address = mask_proxy(raw)
            if label != address:
                print("%d\t%s (%s)" % (i, label, address))
            else:
                print("%d\t%s" % (i, label))
        return 0

    if action == "render-env":
        env_file, pid_file, log_file, lib_dir, state_dir, config_path = rest[1:7]
        os.makedirs(os.path.dirname(os.path.abspath(env_file)), exist_ok=True)
        bypass = list(cfg.get("bypass_hosts") or [])
        for host in ("localhost", "127.0.0.1", "::1"):
            if host not in bypass:
                bypass.insert(0, host)
        values = {
            "OIPR_ENABLED": "1" if cfg.get("enabled", True) else "0",
            "OIPR_MODE": str(cfg.get("mode", "direct")),
            "OIPR_PORT": str(cfg.get("listen_port", 38471)),
            "OIPR_REAL_OPENCODE": str(cfg.get("opencode_bin", "")),
            "OIPR_LIB_DIR": lib_dir,
            "OIPR_CONFIG": config_path,
            "OIPR_STATE_DIR": state_dir,
            "OIPR_PID_FILE": pid_file,
            "OIPR_LOG_FILE": log_file,
            "OIPR_NO_PROXY": ",".join(bypass),
            "OIPR_AUTO_ROTATE_ON_LIMIT": "1" if cfg.get("auto_rotate_on_limit", True) else "0",
        }
        lines = ["# Managed by OpenCode IP Rotation\n"]
        for key, value in values.items():
            lines.append("export %s=%s\n" % (key, shlex.quote(value)))
        tmp = env_file + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.writelines(lines)
        os.chmod(tmp, 0o600)
        os.replace(tmp, env_file)
        return 0

    raise ValueError("unknown config action: %s" % action)


# ---------------------------------------------------------------------------
# OpenCode binary fallback installer (npm official package, SRI checked)
# ---------------------------------------------------------------------------
def install_opencode_cmd(dest):
    import hashlib
    import platform
    import shutil
    import subprocess
    import tarfile
    import tempfile

    machine = platform.machine().lower()
    arch = {"x86_64": "x64", "amd64": "x64", "aarch64": "arm64", "arm64": "arm64"}.get(machine)
    if not arch:
        raise RuntimeError("unsupported architecture: %s" % machine)
    sys_name = platform.system().lower()
    if sys_name == "darwin":
        pkg = "opencode-darwin-%s" % arch
        wanted_bins = ("opencode", "opencode-cli")
    elif sys_name == "windows" or os.name == "nt":
        pkg = "opencode-windows-%s" % arch
        wanted_bins = ("opencode.exe", "opencode-cli.exe")
    else:
        musl = os.path.exists("/etc/alpine-release")
        if not musl:
            try:
                out = subprocess.run(["ldd", "--version"], capture_output=True, text=True, timeout=5)
                musl = "musl" in (out.stdout + out.stderr).lower()
            except Exception:
                musl = False
        pkg = "opencode-linux-%s%s" % (arch, "-musl" if musl else "")
        wanted_bins = ("opencode", "opencode-cli")
    headers = {"User-Agent": "opencode-ip-rotation/1"}

    def fetch(url, timeout=60):
        req = urllib.request.Request(url, headers=headers)
        return urllib.request.urlopen(req, timeout=timeout)

    with fetch("https://registry.npmjs.org/" + pkg) as resp:
        meta = json.loads(resp.read().decode("utf-8"))
    version = meta.get("dist-tags", {}).get("latest")
    if not version:
        raise RuntimeError("npm package %s has no latest tag" % pkg)
    entry = meta.get("versions", {}).get(version, {})
    dist = entry.get("dist") or {}
    tarball = dist.get("tarball")
    if not tarball:
        raise RuntimeError("npm package %s@%s has no tarball" % (pkg, version))

    with tempfile.TemporaryDirectory(prefix="opencode-ip-rotation-") as work:
        archive = os.path.join(work, "opencode.tgz")
        with fetch(tarball, timeout=180) as resp, open(archive, "wb") as out:
            shutil.copyfileobj(resp, out)

        integrity = dist.get("integrity")
        if integrity and "-" in integrity:
            alg, expected = integrity.split("-", 1)
            h = hashlib.new(alg)
            with open(archive, "rb") as f:
                for chunk in iter(lambda: f.read(1048576), b""):
                    h.update(chunk)
            actual = base64.b64encode(h.digest()).decode()
            if actual != expected:
                raise RuntimeError("tarball integrity mismatch (%s)" % alg)

        binary = None
        with tarfile.open(archive, "r:gz") as tar:
            members = [m for m in tar.getmembers() if m.isfile()]
            for member in sorted(members, key=lambda m: len(m.name)):
                base = os.path.basename(member.name)
                if base in wanted_bins:
                    extracted = tar.extractfile(member)
                    if extracted is None:
                        continue
                    binary = os.path.join(work, "opencode-bin")
                    with open(binary, "wb") as out:
                        shutil.copyfileobj(extracted, out)
                    break
        if not binary:
            raise RuntimeError("no opencode binary found inside %s@%s" % (pkg, version))
        os.makedirs(os.path.dirname(os.path.abspath(dest)), exist_ok=True)
        tmp_dest = dest + ".tmp"
        shutil.copyfile(binary, tmp_dest)
        os.chmod(tmp_dest, 0o755)
        os.replace(tmp_dest, dest)
    print(version)


def main():
    args = sys.argv[1:]
    try:
        if args and args[0] == "daemon":
            if len(args) != 5 or args[1] != "--config" or args[3] != "--state-dir":
                print("usage: rotator.py daemon --config FILE --state-dir DIR", file=sys.stderr)
                return 2
            return run_daemon(args[2], args[4])
        if args and args[0] == "config":
            return cfg_cmd(args[1:])
        if args and args[0] == "install-opencode":
            if len(args) != 2:
                print("usage: rotator.py install-opencode DEST", file=sys.stderr)
                return 2
            version = install_opencode_cmd(args[1])
            print(version)
            return 0
        if args and args[0] in ("-h", "--help", "help"):
            print("OpenCode IP Rotation runtime")
            print("  rotator.py daemon --config FILE --state-dir DIR")
            print("  rotator.py config init-config FILE OPENCODE_BIN")
            print("  rotator.py install-opencode DEST")
            return 0
        print("unknown command (try --help)", file=sys.stderr)
        return 2
    except ValueError as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 2
    except Exception as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
PYCODE
    chmod 755 "$ROTATOR_PY"
}

write_wrapper() {
    mkdir -p "$BIN_DIR"
    cat > "$BIN_WRAPPER" <<WRAPPER
#!/usr/bin/env bash
# Managed by OpenCode IP Rotation - do not edit.
# Uninstall removes this wrapper and restores any previous file it replaced.
ENV_FILE='$ENV_FILE'
if [ -r "\$ENV_FILE" ]; then
    . "\$ENV_FILE"
fi

REAL="\${OIPR_REAL_OPENCODE:-}"
if [ -z "\$REAL" ] || [ ! -x "\$REAL" ]; then
    echo "opencode: real OpenCode binary missing (\${REAL:-unset}); re-run the OpenCode IP Rotation installer." >&2
    exit 127
fi

if [ "\${OIPR_ENABLED:-1}" != "1" ] || [ "\${OIPR_MODE:-direct}" = "direct" ]; then
    exec "\$REAL" "\$@"
fi

SESSIONS_DIR="\${OIPR_STATE_DIR}/sessions"
SESSIONS_LOCK="\${OIPR_STATE_DIR}/sessions.lock"
mkdir -p "\$SESSIONS_DIR" 2>/dev/null || true

cleanup_session() {
    (
        flock -x 9 2>/dev/null || true
        rm -f "\$SESSIONS_DIR/\$\$" 2>/dev/null || true
        alive=0
        for f in "\$SESSIONS_DIR"/*; do
            [ -e "\$f" ] || continue
            spid=\${f##*/}
            case "\$spid" in
                ''|*[!0-9]*) rm -f "\$f" 2>/dev/null || true ;;
                *)
                    if kill -0 "\$spid" 2>/dev/null; then
                        alive=\$((alive + 1))
                    else
                        rm -f "\$f" 2>/dev/null || true
                    fi
                    ;;
            esac
        done
        if [ "\$alive" -eq 0 ] && [ -r "\${OIPR_PID_FILE:-}" ]; then
            rpid=\$(cat "\$OIPR_PID_FILE" 2>/dev/null || true)
            case "\$rpid" in
                ''|*[!0-9]*) ;;
                *)
                    if kill -0 "\$rpid" 2>/dev/null; then
                        kill "\$rpid" 2>/dev/null || true
                    fi
                    ;;
            esac
            rm -f "\$OIPR_PID_FILE" 2>/dev/null || true
        fi
    ) 9>"\$SESSIONS_LOCK"
}

(
    flock -x 9 2>/dev/null || true
    printf '%s\n' "\$\$" > "\$SESSIONS_DIR/\$\$"
) 9>"\$SESSIONS_LOCK"
trap cleanup_session EXIT INT TERM

# Start the rotating proxy lazily if it is not running.
RUNNING=0
if [ -r "\${OIPR_PID_FILE:-}" ]; then
    PID=\$(cat "\$OIPR_PID_FILE" 2>/dev/null || true)
    case "\$PID" in
        ''|*[!0-9]*) ;;
        *) if kill -0 "\$PID" 2>/dev/null; then RUNNING=1; fi ;;
    esac
fi
if [ "\$RUNNING" != "1" ]; then
    mkdir -p "\$OIPR_STATE_DIR" 2>/dev/null || true
    nohup python3 "\$OIPR_LIB_DIR/rotator.py" daemon --config "\$OIPR_CONFIG" --state-dir "\$OIPR_STATE_DIR" </dev/null >>"\$OIPR_LOG_FILE" 2>&1 &
    i=0
    while [ "\$i" -lt 40 ]; do
        if [ -r "\$OIPR_PID_FILE" ]; then
            PID=\$(cat "\$OIPR_PID_FILE" 2>/dev/null || true)
            case "\$PID" in
                ''|*[!0-9]*) ;;
                *) if kill -0 "\$PID" 2>/dev/null; then RUNNING=1; break; fi ;;
            esac
        fi
        i=\$((i + 1))
        sleep 0.05
    done
fi

if [ "\$RUNNING" != "1" ]; then
    echo "opencode: IP rotation proxy did not start; running without proxy (see \$OIPR_LOG_FILE)" >&2
    exec "\$REAL" "\$@"
fi

PROXY="http://127.0.0.1:\${OIPR_PORT:-38471}"
export HTTP_PROXY="\$PROXY" HTTPS_PROXY="\$PROXY" ALL_PROXY="\$PROXY"
export http_proxy="\$PROXY" https_proxy="\$PROXY" all_proxy="\$PROXY"
NO=\${OIPR_NO_PROXY:-localhost,127.0.0.1,::1}
export NO_PROXY="\$NO" no_proxy="\$NO"

AUTO_RETRY=0
if [ "\${OIPR_AUTO_ROTATE_ON_LIMIT:-1}" = "1" ] && [ "\${OIPR_MODE:-direct}" = "proxy-pool" ]; then
    case "\${1:-}" in
        run|mini) AUTO_RETRY=1 ;;
    esac
fi

# OpenCode's background service does not inherit this environment, so launch a
# private standalone server for commands that talk to model providers.
INJECT=1
for arg in "\$@"; do
    case "\$arg" in
        --standalone|--server|--server=*) INJECT=0 ;;
    esac
done
case "\${1:-}" in
    ""|-*|run|mini|api|session) ;;
    upgrade|update|uninstall|acp|debug|auth|mcp|plugin|models|stats|serve|service|reload|machine|pair|help)
        INJECT=0 ;;
esac
RUN_ARGS=()
if [ "\$INJECT" = "1" ] && "\$REAL" --help 2>/dev/null | grep -q -- '--standalone'; then
    RUN_ARGS=(--standalone)
fi

# For non-interactive model commands, retry on the next proxy when the current
# server IP has exhausted its free/token quota. Interactive TUI sessions are
# left untouched because their terminal I/O cannot be safely captured.
if [ "\$AUTO_RETRY" = "1" ]; then
    attempt=0
    while [ "\$attempt" -lt 10 ]; do
        OUT=\$(mktemp "\${TMPDIR:-/tmp}/opencode-ip-rotation.XXXXXX") || exit 1
        "\$REAL" "\${RUN_ARGS[@]}" "\$@" 2>&1 | tee "\$OUT"
        rc=\${PIPESTATUS[0]}
        if [ "\$rc" -eq 0 ]; then
            rm -f "\$OUT"
            exit 0
        fi
        if grep -Eqi 'free usage limit|usage limit reached|quota exceeded|insufficient_quota|too many requests|rate limit' "\$OUT"; then
            rm -f "\$OUT"
            RESP=\$(curl -fsS --max-time 15 -X POST "http://127.0.0.1:\$(( \${OIPR_PORT:-38471} + 1 ))/quota-exhausted" -H 'Content-Type: application/json' -d '{"reason":"auto: token/usage limit"}' 2>/dev/null || true)
            if printf '%s' "\$RESP" | grep -Eq '"ok"[[:space:]]*:[[:space:]]*true'; then
                attempt=\$((attempt + 1))
                echo "opencode: token/quota limit reached; switched proxy (retry \$attempt)." >&2
                continue
            fi
            echo "opencode: token/quota limit reached; no other available proxy." >&2
            exit "\$rc"
        fi
        rm -f "\$OUT"
        exit "\$rc"
    done
    exit 1
fi

"\$REAL" "\${RUN_ARGS[@]}" "\$@"
exit \$?
WRAPPER
    chmod 755 "$BIN_WRAPPER"
}

# ---------------------------------------------------------------------------
# Install / uninstall
# ---------------------------------------------------------------------------
find_real_opencode() {
    local candidate
    if [ -f "$CONFIG_FILE" ] && [ -f "$ROTATOR_PY" ]; then
        candidate=$(python3 "$ROTATOR_PY" config get "$CONFIG_FILE" opencode_bin 2>/dev/null || true)
        if [ -n "$candidate" ] && [ -x "$candidate" ] && ! is_our_wrapper "$candidate"; then
            printf '%s' "$candidate"
            return 0
        fi
    fi
    local old_ifs=$IFS
    IFS=:
    for dir in $PATH; do
        [ -n "$dir" ] || continue
        candidate="$dir/opencode"
        if [ -x "$candidate" ] && [ ! -d "$candidate" ] && ! is_our_wrapper "$candidate"; then
            IFS=$old_ifs
            printf '%s' "$candidate"
            return 0
        fi
    done
    IFS=$old_ifs
    for candidate in /usr/bin/opencode /usr/local/bin/opencode; do
        if [ -x "$candidate" ] && ! is_our_wrapper "$candidate"; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    if [ -x "$BACKUP_WRAPPER" ] && ! is_our_wrapper "$BACKUP_WRAPPER"; then
        printf '%s' "$BACKUP_WRAPPER"
        return 0
    fi
    return 1
}

install_opencode_if_missing() {
    if command -v python3 >/dev/null 2>&1; then
        python3 "$ROTATOR_PY" install-opencode "$LIB_DIR/opencode"
    else
        die "python3 is required to download OpenCode"
    fi
}

do_install() {
    local assume_yes=${1:-0}
    require_cmd python3
    require_cmd curl

    # Track directories we create (if any) so uninstall can remove them cleanly.
    local created_now=() d cur
    for d in "$CONFIG_DIR" "$LIB_DIR" "$STATE_DIR" "$BIN_DIR"; do
        cur=$d
        while [ "$cur" != "/" ] && [ ! -e "$cur" ]; do
            created_now+=("$cur")
            cur=$(dirname "$cur")
        done
    done
    mkdir -p "$LIB_DIR" "$STATE_DIR" "$CONFIG_DIR" "$BIN_DIR"
    chmod 700 "$LIB_DIR" "$STATE_DIR" "$CONFIG_DIR" 2>/dev/null || true
    if [ "${#created_now[@]}" -gt 0 ]; then
        local prior_dirs=()
        if [ -f "$CREATED_DIRS_FILE" ]; then
            while IFS= read -r _dir; do
                [ -n "$_dir" ] && prior_dirs+=("$_dir")
            done < "$CREATED_DIRS_FILE"
        fi
        { printf '%s\n' "${prior_dirs[@]}" "${created_now[@]}"; } | sed '/^$/d' | sort -u > "$CREATED_DIRS_FILE"
    fi
    write_runtime

    local real=""
    if [ -e "$BIN_WRAPPER" ] && ! is_our_wrapper "$BIN_WRAPPER"; then
        mkdir -p "$(dirname "$BACKUP_WRAPPER")"
        local prev_mode="" prev_exec=0
        if [ -x "$BIN_WRAPPER" ] && [ ! -d "$BIN_WRAPPER" ]; then
            prev_exec=1
        fi
        if [ ! -L "$BIN_WRAPPER" ]; then
            prev_mode=$(stat -c '%a' "$BIN_WRAPPER" 2>/dev/null || stat -f '%Lp' "$BIN_WRAPPER" 2>/dev/null || true)
        fi
        cp -a "$BIN_WRAPPER" "$BACKUP_WRAPPER"
        if [ -n "$prev_mode" ]; then
            printf '%s\n' "$prev_mode" > "$BACKUP_MODE_FILE"
        fi
        if [ "$prev_exec" = "1" ]; then
            real="$BACKUP_WRAPPER"
        fi
        warn "Existing $BIN_WRAPPER backed up to $BACKUP_WRAPPER"
    fi
    if [ -z "$real" ]; then
        real=$(find_real_opencode || true)
    fi
    if [ -n "$real" ] && is_our_wrapper "$real"; then
        real=""
    fi

    local downloaded=0
    if [ -z "$real" ]; then
        info "No OpenCode binary found on PATH; downloading official Linux build..."
        local oc_version
        oc_version=$(install_opencode_if_missing) || die "Could not download OpenCode. Install OpenCode first, then re-run install."
        real="$LIB_DIR/opencode"
        downloaded=1
        ok "Installed OpenCode $oc_version at $real"
    fi

    python3 "$ROTATOR_PY" config init-config "$CONFIG_FILE" "$real"
    # Keep the path current if OpenCode moved since a previous install.
    if [ "$(cfg_get opencode_bin)" != "$real" ]; then
        cfg_set opencode_bin "$real"
    fi
    render_env
    write_wrapper
    mkdir -p "$BIN_DIR"
    ln -sfn "$SCRIPT_PATH" "$BIN_MANAGER"

    # Restart the daemon if it was already running so it picks up new settings/code.
    if daemon_running; then
        stop_rotator quiet || true
    fi
    local mode
    mode=$(cfg_get mode)
    if [ "$mode" != "direct" ]; then
        start_rotator quiet || warn "Proxy did not start yet; check $LOG_FILE"
    fi

    hr
    ok "$APP_NAME installed"
    say "  OpenCode:      $real"
    say "  Wrapper:       $BIN_WRAPPER"
    say "  Manager link:  $BIN_MANAGER -> $SCRIPT_PATH"
    say "  Runtime:       $ROTATOR_PY"
    say "  Config:        $CONFIG_FILE"
    say "  Env:           $ENV_FILE"
    say "  State/log:     $STATE_DIR"
    [ "$downloaded" = "1" ] && say "  OpenCode bin:  $real (downloaded)"
    hr
    if [ "$assume_yes" != "1" ] && [ -t 0 ] && [ "$(cfg_get mode)" = "direct" ]; then
        local answer=""
        read -r -p "Configure egress rotation now? [Y/n]: " answer || true
        case "$answer" in n|N|no|NO) ;; *) configure_menu ;; esac
    fi
}

stop_rotator() {
    local mode=${1:-normal}
    if ! is_installed && [ ! -f "$ROTATOR_PY" ]; then
        return 0
    fi
    local pid
    pid=$(daemon_pid 2>/dev/null || true)
    if [ -z "$pid" ]; then
        rm -f "$PID_FILE" 2>/dev/null || true
        return 0
    fi
    if [ -f "$CONFIG_FILE" ] && [ -f "$ROTATOR_PY" ]; then
        control_post /stop '{}' 2 >/dev/null 2>&1 || true
    fi
    local i=0
    while [ "$i" -lt 20 ] && kill -0 "$pid" 2>/dev/null; do
        sleep 0.05
        i=$((i + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        sleep 0.1
    fi
    if kill -0 "$pid" 2>/dev/null; then
        kill -9 "$pid" 2>/dev/null || true
    fi
    rm -f "$PID_FILE" 2>/dev/null || true
    [ "$mode" = "quiet" ] || ok "Rotator stopped (pid $pid)"
}

start_rotator() {
    local quiet=${1:-normal}
    is_installed || die "Not installed. Run: $0 install"
    if daemon_running; then
        [ "$quiet" = "quiet" ] || ok "Rotator already running (pid $(daemon_pid))"
        return 0
    fi
    mkdir -p "$STATE_DIR"
    chmod 700 "$STATE_DIR" 2>/dev/null || true
    nohup python3 "$ROTATOR_PY" daemon --config "$CONFIG_FILE" --state-dir "$STATE_DIR" \
        </dev/null >>"$LOG_FILE" 2>&1 &
    local i=0
    while [ "$i" -lt 40 ]; do
        if daemon_running; then
            [ "$quiet" = "quiet" ] || ok "Rotator started (pid $(daemon_pid)) on 127.0.0.1:$(config_port)"
            return 0
        fi
        sleep 0.05
        i=$((i + 1))
    done
    err "Rotator failed to start. Recent log:"
    tail -n 15 "$LOG_FILE" 2>/dev/null >&2 || true
    if grep -q "Address already in use" "$LOG_FILE" 2>/dev/null; then
        warn "Port 127.0.0.1:$(config_port) or $(( $(config_port) + 1 )) is busy. Change it with: $0 set listen_port <port>"
    fi
    return 1
}

apply_config_change() {
    render_env
    local mode was_running=0
    mode=$(cfg_get mode)
    if daemon_running; then was_running=1; fi
    if [ "$was_running" = "1" ] || [ "$mode" != "direct" ]; then
        stop_rotator quiet || true
        if [ "$mode" != "direct" ]; then
            start_rotator quiet || true
        fi
    fi
}

managed_snapshot() {
    local p
    for p in "$BIN_WRAPPER" "$BIN_MANAGER" "$LIB_DIR" "$CONFIG_DIR" "$STATE_DIR"; do
        if [ -e "$p" ] || [ -L "$p" ]; then
            printf '%s\n' "$p"
            if [ -d "$p" ] && [ ! -L "$p" ]; then
                find "$p" -mindepth 1 2>/dev/null | sort
            fi
        fi
    done
}

manager_symlink_is_ours() {
    [ -L "$BIN_MANAGER" ] || return 1
    local target
    target=$(readlink "$BIN_MANAGER" 2>/dev/null || true)
    [ -n "$target" ] || return 1
    if [ "$target" = "$SCRIPT_PATH" ]; then
        return 0
    fi
    case "$(basename -- "$target")" in
        opencode-ip-rotation.sh|opencode-ip-rotation) return 0 ;;
    esac
    return 1
}

do_uninstall() {
    local assume_yes=${1:-0}
    local manager_is_ours=0
    if manager_symlink_is_ours; then
        manager_is_ours=1
    fi
    local wrapper_is_ours=0
    if [ -f "$BIN_WRAPPER" ] && is_our_wrapper "$BIN_WRAPPER"; then
        wrapper_is_ours=1
    fi
    if ! is_installed && [ ! -f "$ROTATOR_PY" ] && [ ! -f "$CONFIG_FILE" ] && [ ! -d "$STATE_DIR" ] && [ "$manager_is_ours" != "1" ] && [ "$wrapper_is_ours" != "1" ]; then
        warn "Nothing from $APP_NAME is installed."
        return 0
    fi
    if [ "$assume_yes" != "1" ] && [ -t 0 ]; then
        local answer=""
        read -r -p "Remove OpenCode IP Rotation (wrapper, config, runtime, state)? [y/N]: " answer || true
        case "$answer" in y|Y|yes|YES) ;; *) say "Cancelled."; return 0 ;; esac
    fi

    # Snapshot everything that exists before removal, so the report is exact.
    local snapshot=() line
    while IFS= read -r line; do
        [ -n "$line" ] && snapshot+=("$line")
    done < <(managed_snapshot)
    local created_dirs=()
    if [ -f "$CREATED_DIRS_FILE" ]; then
        local _dir
        while IFS= read -r _dir; do
            [ -n "$_dir" ] && created_dirs+=("$_dir")
        done < <(sort -ru "$CREATED_DIRS_FILE")
        local cd
        for cd in "${created_dirs[@]}"; do
            [ -n "$cd" ] && snapshot+=("$cd")
        done
    fi

    stop_rotator quiet || true

    local restored=()
    if [ -e "$BACKUP_WRAPPER" ] || [ -L "$BACKUP_WRAPPER" ]; then
        mkdir -p "$BIN_DIR"
        local prev_mode=""
        [ -f "$BACKUP_MODE_FILE" ] && prev_mode=$(cat "$BACKUP_MODE_FILE" 2>/dev/null || true)
        mv -f "$BACKUP_WRAPPER" "$BIN_WRAPPER"
        if [ -n "$prev_mode" ] && [ ! -L "$BIN_WRAPPER" ]; then
            chmod "$prev_mode" "$BIN_WRAPPER" 2>/dev/null || true
        fi
        restored+=("$BIN_WRAPPER (restored previous file)")
    elif [ -f "$BIN_WRAPPER" ] && is_our_wrapper "$BIN_WRAPPER"; then
        rm -f "$BIN_WRAPPER"
    fi
    if [ "$manager_is_ours" = "1" ]; then
        rm -f "$BIN_MANAGER"
    fi
    [ -d "$LIB_DIR" ] && rm -rf "$LIB_DIR"
    [ -d "$CONFIG_DIR" ] && rm -rf "$CONFIG_DIR"
    [ -d "$STATE_DIR" ] && rm -rf "$STATE_DIR"

    # Remove parent directories only if we created them and they are now empty.
    local d
    for d in "${created_dirs[@]}"; do
        [ -n "$d" ] && [ -d "$d" ] && rmdir "$d" 2>/dev/null || true
    done

    local removed=()
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if [ ! -e "$line" ] && [ ! -L "$line" ]; then
            removed+=("$line")
        fi
    done < <(printf '%s\n' "${snapshot[@]}" | sed '/^$/d' | sort -u)

    hr
    ok "$APP_NAME uninstalled"
    for path in "${restored[@]}"; do
        say "  restored: $path"
    done
    for path in "${removed[@]}"; do
        say "  removed:  $path"
    done
    say "  kept:     $SCRIPT_PATH (the manager script itself)"
    say "  kept:     OpenCode installation and ~/.config/opencode (never modified)"
    hr
}

# ---------------------------------------------------------------------------
# Runtime operations
# ---------------------------------------------------------------------------
ensure_running_for_control() {
    is_installed || die "Not installed. Run: $0 install"
    if ! daemon_running; then
        start_rotator quiet
    fi
}

do_probe() {
    ensure_running_for_control
    local response
    response=$(control_post /probe '{}' 30 || true)
    if [ -z "$response" ]; then
        err "Could not reach rotator at $(control_url). Check $LOG_FILE"
        return 1
    fi
    python3 - "$response" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    print(sys.argv[1]); raise SystemExit(1)
if d.get("ok"):
    where = " · ".join(x for x in [d.get("loc"), ("colo " + d["colo"]) if d.get("colo") else None] if x)
    suffix = ("  (%s)" % where) if where else ""
    print("Egress IP: %s%s  [%s, %sms]" % (d.get("ip", "?"), suffix, d.get("active", "?"), d.get("latency_ms", "?")))
else:
    print("Probe failed via %s: %s" % (d.get("active", "?"), d.get("error", "unknown error")))
    raise SystemExit(1)
PY
}

do_rotate() {
    ensure_running_for_control
    local response
    response=$(control_post /rotate '{"reason":"manual from manager"}' 30 || true)
    if [ -z "$response" ]; then
        err "Could not reach rotator at $(control_url). Check $LOG_FILE"
        return 1
    fi
    python3 - "$response" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    print(sys.argv[1]); raise SystemExit(1)
if d.get("skipped"):
    print(d.get("detail", "Rotation skipped")); raise SystemExit(0)
r = d.get("result") or {}
if d.get("ok") and r.get("ok"):
    print("Rotated (%s): %s -> %s" % (r.get("method", "?"), r.get("from", "?"), r.get("to", "?")))
    if r.get("detail"):
        print("  " + r["detail"])
else:
    print("Rotation failed: %s" % (r.get("detail") or d.get("detail") or "unknown error"))
    raise SystemExit(1)
PY
}

do_quota() {
    ensure_running_for_control
    local response
    response=$(control_get /quota 15 || true)
    if [ -z "$response" ]; then
        err "Could not reach rotator at $(control_url). Check $LOG_FILE"
        return 1
    fi
    python3 - "$response" <<'PY'
import json, sys, time
try:
    d = json.loads(sys.argv[1])
except Exception:
    print(sys.argv[1]); raise SystemExit(1)
if d.get("mode") != "proxy-pool":
    print("Mode is %s; quota tracking applies to proxy-pool mode." % d.get("mode"))
    raise SystemExit(0)
def fmt_count(v):
    v = int(v or 0)
    if v >= 1000000:
        return "%.2fm" % (v / 1000000.0)
    if v >= 1000:
        return "%.1fk" % (v / 1000.0)
    return str(v)
now = time.time()
reset_at = d.get("quota_resets_at") or 0
left = max(0, int(reset_at - now))
print("Free quota · %s UTC · resets in %dh %02dm" % (
    d.get("utc_day", "?"), left // 3600, (left % 3600) // 60))
if not d.get("db_ok") and d.get("db_error"):
    print("Could not read OpenCode token database: %s" % d.get("db_error"))
print("")
def clean(value):
    text = str(value or "?")
    return text[:23] + "…" if len(text) > 24 else text
pool = d.get("pool") or []
col = min(28, max(12, *[len(clean(item.get("proxy"))) + 2 for item in pool])) if pool else 12
bar = lambda left, mid, right: left + "─" * (col + 2) + mid + "─" * 10 + mid + "─" * 9 + mid + "─" * 6 + right
print(bar("┌", "┬", "┐"))
print("│ %s │ %s │ %s │ %s │" % ("Proxy".ljust(col), "Status".ljust(8), "Tokens".rjust(7), "Reqs".rjust(4)))
print(bar("├", "┼", "┤"))
breakdown = []
for item in pool:
    status = "active" if item.get("active") else "standby"
    marker = "●" if item.get("active") else "○"
    if item.get("quota_exhausted"):
        status, marker = "quota", "⊘"
    elif not item.get("available"):
        status, marker = "burnt", "✕"
    tok = item.get("tokens_today") or {}
    name = clean(item.get("proxy"))
    print("│ %s │ %s │ %s │ %s │" % (
        (marker + " " + name).ljust(col), status.ljust(8),
        fmt_count(tok.get("total", 0)).rjust(7), str(item.get("requests_today", 0)).rjust(4)))
    if tok.get("total", 0):
        breakdown.append("  %s %s: in %s · out %s · rsn %s · cache %s" % (
            marker, name, fmt_count(tok.get("input", 0)), fmt_count(tok.get("output", 0)),
            fmt_count(tok.get("reasoning", 0)),
            fmt_count((tok.get("cache_read") or 0) + (tok.get("cache_write") or 0))))
print(bar("└", "┴", "┘"))
if breakdown:
    print("")
    print("Token breakdown")
    for line in breakdown:
        print(line)
print("")
print("Total today  %s tokens" % fmt_count(d.get("tokens_today_total", 0)))
untracked = d.get("tokens_today_untracked") or {}
if untracked.get("total", 0):
    print("Before tracking  %s tokens" % fmt_count(untracked.get("total", 0)))
print("")
print("● active   ○ standby   ⊘ quota-exhausted   ✕ burnt")
PY
}

do_clear_burnt() {
    ensure_running_for_control
    local response
    response=$(control_post /clear-burnt '{}' 15 || true)
    if [ -z "$response" ]; then
        err "Could not reach rotator at $(control_url). Check $LOG_FILE"
        return 1
    fi
    python3 - "$response" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    print(sys.argv[1]); raise SystemExit(1)
print("Cleared %s burnt proxy mark(s)." % d.get("cleared", 0))
PY
}

do_clear_history() {
    ensure_running_for_control
    local response
    response=$(control_post /clear-history '{}' 15 || true)
    if [ -z "$response" ]; then
        err "Could not reach rotator at $(control_url). Check $LOG_FILE"
        return 1
    fi
    python3 - "$response" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    print(sys.argv[1]); raise SystemExit(1)
print("Cleared %s rotation history entr%s." % (d.get("cleared", 0), "y" if d.get("cleared", 0) == 1 else "ies"))
PY
}

show_status() {
    if [ ! -f "$CONFIG_FILE" ] || [ ! -f "$ROTATOR_PY" ]; then
        warn "Not installed. Run: $0 install"
        return 1
    fi
    local mode real port running=0 pid="" proxies_count
    mode=$(cfg_get mode)
    real=$(cfg_get opencode_bin)
    port=$(config_port)
    proxies_count=$(cfg_get proxies | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')
    if daemon_running; then running=1; pid=$(daemon_pid); fi

    hr
    say "${C_BOLD}$APP_NAME status${C_RESET}"
    hr
    say "  Installed:       yes"
    say "  Wrapper:         $BIN_WRAPPER"
    say "  OpenCode:        $real"
    say "  Mode:            $mode"
    say "  Listen:          127.0.0.1:$port (proxy), 127.0.0.1:$((port + 1)) (control)"
    say "  Proxies:         $proxies_count"
    if [ "$running" = "1" ]; then
        say "  Rotator:         ${C_GREEN}running${C_RESET} (pid $pid)"
    else
        say "  Rotator:         ${C_YELLOW}stopped${C_RESET}"
    fi
    local list
    list=$(python3 "$ROTATOR_PY" config list-proxies "$CONFIG_FILE" 2>/dev/null || true)
    if [ -n "$list" ]; then
        say "  Proxy pool:"
        while IFS=$'\t' read -r idx masked; do
            say "    $idx) $masked"
        done <<< "$list"
    fi
    case "$mode" in
        tor)
            say "  Tor SOCKS:       $(cfg_get tor.host):$(cfg_get tor.port) (stream-isolated identity per rotation)"
            ;;
    esac
    if [ "$running" = "1" ]; then
        local response
        response=$(control_get /status 3 || true)
        if [ -n "$response" ]; then
            python3 - "$response" <<'PY'
import json, sys, time
try:
    d = json.loads(sys.argv[1])
except Exception:
    raise SystemExit(0)
print("  Active egress:   %s" % (d.get("active") or "?"))
print("  Requests:        %s (since rotate: %s)" % (d.get("request_count", 0), d.get("routed_since_rotate", 0)))
print("  Proactive every: %s" % (d.get("proactive_rotate_every", 0) or "off"))
print("  Auto on limit:   %s" % ("on (run/mini)" if d.get("auto_rotate_on_limit", True) else "off"))
print("  Burnt proxies:   %s" % d.get("burnt", 0))
qe = d.get("quota_exhausted") or []
if qe:
    print("  Quota-exhausted: %s (%ss cooldown)" % (", ".join(qe), d.get("quota_cooldown_seconds", 86400)))
lr = d.get("last_rotation")
if lr:
    ts = time.strftime("%H:%M:%S", time.localtime(lr.get("at", 0)))
    print("  Last rotation:   %s %s -> %s (%s) %s" % ("OK" if lr.get("ok") else "FAIL", lr.get("from"), lr.get("to"), lr.get("reason"), ts))
if d.get("history"):
    print("  Recent history:")
    for item in d["history"][-5:]:
        ts = time.strftime("%H:%M:%S", time.localtime(item.get("at", 0)))
        print("    %s %-8s %s -> %s  %s" % (ts, "ok" if item.get("ok") else "fail", item.get("from"), item.get("to"), item.get("reason")))
PY
        fi
    else
        say "  Hint:            start it with '$0 start' or just run 'opencode' through the wrapper"
    fi
    hr
}

# ---------------------------------------------------------------------------
# Configuration UX
# ---------------------------------------------------------------------------
prompt_value() {
    local var=$1 message=$2 default=${3:-}
    local value=""
    if [ -n "$default" ]; then
        read -r -p "$message [$default]: " value || true
        value=${value:-$default}
    else
        read -r -p "$message: " value || true
    fi
    printf -v "$var" '%s' "$value"
}

confirm_yes() {
    local message=$1 default=${2:-n} answer=""
    if [ "$default" = "y" ]; then
        read -r -p "$message [Y/n]: " answer || true
        case "$answer" in n|N|no|NO) return 1 ;; *) return 0 ;; esac
    else
        read -r -p "$message [y/N]: " answer || true
        case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
    fi
}

configure_menu() {
    is_installed || die "Not installed. Run: $0 install first."
    while true; do
        local mode proxies_count
        mode=$(cfg_get mode)
        proxies_count=$(cfg_get proxies | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')
        hr
        say "${C_BOLD}Configure egress${C_RESET}"
        say "  Mode: $mode    Proxies: $proxies_count    Proactive every: $(cfg_get proactive_rotate_every) request(s)"
        hr
        say "  1) Switch mode (direct / proxy-pool / tor)"
        say "  2) Add proxies (paste URLs)"
        say "  3) List / remove proxies"
        say "  4) Rotation timing settings"
        say "  5) Listen port"
        say "  6) Test egress now"
        say "  0) Back"
        local choice=""
        read -r -p "Choose: " choice || true
        case "$choice" in
            1)
                local newmode=""
                prompt_value newmode "Mode (direct/proxy-pool/tor)" "$mode"
                case "$newmode" in
                    direct|proxy-pool|tor)
                        if [ "$newmode" = "tor" ] && ! command -v tor >/dev/null 2>&1; then
                            warn "Tor is not installed. Install it first (e.g. 'sudo pacman -S tor'), then start it; the mode is still saved."
                        fi
                        if [ "$newmode" = "tor" ]; then
                            local tport=""
                            prompt_value tport "Tor SOCKS port" "$(cfg_get tor.port)"
                            cfg_set tor.port "$tport" || true
                        fi
                        cfg_set mode "$newmode"
                        apply_config_change
                        ok "Mode set to $newmode"
                        if [ "$newmode" = "proxy-pool" ] && [ "$(cfg_get proxies)" = "[]" ]; then
                            warn "Proxy pool is empty. Use option 2 to add proxies."
                        fi
                        ;;
                    *) warn "Invalid mode." ;;
                esac
                ;;
            2)
                say "Paste proxy URLs one per line. Accepted: http://, https://, socks5://, socks5h://, socks4://,"
                say "host:port, host:port:user:pass, or direct:// for this device. You can also use NAME=URL"
                say "or enter an optional nickname after each URL. Finish with an empty line."
                local lines=() line="" entry="" pname=""
                while true; do
                    read -r -p "URL> " line || break
                    [ -z "$line" ] && break
                    entry="$line"
                    if [[ "$line" == *=* && "${line%%=*}" != *"://"* && "${line%%=*}" != *:* ]]; then
                        lines+=("$line")
                    else
                        read -r -p "Name for this proxy (optional): " pname || true
                        if [ -n "$pname" ]; then entry="${pname}=${line}"; fi
                        lines+=("$entry")
                    fi
                done
                if [ "${#lines[@]}" -eq 0 ]; then
                    warn "No proxies entered."
                else
                    local added
                    added=$(python3 "$ROTATOR_PY" config add-proxies "$CONFIG_FILE" "${lines[@]}") || die "Invalid proxy URL"
                    ok "Added $added proxy(ies)."
                    if [ "$(cfg_get mode)" = "direct" ] && confirm_yes "Switch mode to proxy-pool now?" y; then
                        cfg_set mode proxy-pool
                    fi
                    apply_config_change
                fi
                ;;
            3)
                local list
                list=$(python3 "$ROTATOR_PY" config list-proxies "$CONFIG_FILE")
                if [ -z "$list" ]; then
                    say "Proxy pool is empty."
                else
                    say "Proxy pool:"
                    while IFS=$'\t' read -r idx masked; do
                        say "  $idx) $masked"
                    done <<< "$list"
                    say "  a) Add proxies"
                    say "  r) Rename a proxy"
                    say "  c) Clear all proxies"
                    say "  0) Back"
                    local pick=""
                    prompt_value pick "Remove proxy number, or a/r/c/0" "0"
                    case "$pick" in
                        0|"") ;;
                        a|A) continue ;;
                        r|R)
                            local rename_idx="" new_name=""
                            prompt_value rename_idx "Proxy number to rename" ""
                            if [ -n "$rename_idx" ]; then
                                prompt_value new_name "New nickname (empty to clear)" ""
                                if python3 "$ROTATOR_PY" config name-proxy "$CONFIG_FILE" "$rename_idx" "$new_name" >/dev/null; then
                                    apply_config_change
                                    ok "Proxy $rename_idx nickname saved."
                                else
                                    warn "Invalid proxy number or nickname."
                                fi
                            fi
                            ;;
                        c|C)
                            if confirm_yes "Clear all proxies?" n; then
                                python3 "$ROTATOR_PY" config clear-proxies "$CONFIG_FILE"
                                apply_config_change
                                ok "Proxy pool cleared."
                            fi
                            ;;
                        *) python3 "$ROTATOR_PY" config remove-proxy "$CONFIG_FILE" "$pick" >/dev/null && ok "Removed proxy $pick" || warn "Invalid proxy number"; apply_config_change ;;
                    esac
                fi
                ;;
            4)
                local val=""
                prompt_value val "Rotate proactively every N requests (0=off)" "$(cfg_get proactive_rotate_every)"
                cfg_set proactive_rotate_every "$val" || warn "Invalid value"
                prompt_value val "Cooldown between automatic rotations (seconds)" "$(cfg_get cooldown_seconds)"
                cfg_set cooldown_seconds "$val" || warn "Invalid value"
                prompt_value val "Max automatic rotations per hour" "$(cfg_get max_rotations_per_hour)"
                cfg_set max_rotations_per_hour "$val" || warn "Invalid value"
                apply_config_change
                ok "Rotation timing saved."
                ;;
            5)
                local port=""
                prompt_value port "Local proxy listen port (control uses port+1)" "$(config_port)"
                cfg_set listen_port "$port" || warn "Invalid port"
                apply_config_change
                ;;
            6)
                do_probe || true
                ;;
            0|"") return 0 ;;
            *) warn "Unknown choice." ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Interactive menu
# ---------------------------------------------------------------------------
print_banner() {
    printf '%s%s%s\n' "$C_BOLD" "╭──────────────────────────────────────────────────────────╮" "$C_RESET"
    printf '%s%s%s\n' "$C_BOLD" "│  OpenCode IP Rotation  ·  lightweight terminal egress    │" "$C_RESET"
    printf '%s%s%s\n' "$C_BOLD" "╰──────────────────────────────────────────────────────────╯" "$C_RESET"
}

menu_summary() {
    if ! is_installed; then
        printf '  Status: %snot installed%s\n' "$C_YELLOW" "$C_RESET"
        return
    fi
    local mode proxies_count state="stopped"
    mode=$(cfg_get mode)
    proxies_count=$(cfg_get proxies | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')
    if daemon_running; then state="${C_GREEN}running${C_RESET}"; else state="${C_YELLOW}stopped${C_RESET}"; fi
    printf '  Mode: %s   Proxies: %s   Proxy daemon: %b\n' "$mode" "$proxies_count" "$state"
    printf '  OpenCode wrapper: %s\n' "$BIN_WRAPPER"
}

maintenance_menu() {
    while true; do
        hr
        say "${C_BOLD}Maintenance${C_RESET}"
        say "  1) View recent daemon log"
        say "  2) Clear burnt / quota-exhausted proxy marks"
        say "  3) Clear rotation history"
        say "  0) Back"
        local choice=""
        read -r -p "Choose: " choice || return 0
        case "$choice" in
            1) if [ -f "$LOG_FILE" ]; then tail -n 40 "$LOG_FILE"; else say "No log yet."; fi ;;
            2) if is_installed; then do_clear_burnt || true; else warn "Install first."; fi ;;
            3) if is_installed; then do_clear_history || true; else warn "Install first."; fi ;;
            0|"") return 0 ;;
            *) warn "Unknown choice." ;;
        esac
    done
}

interactive_menu() {
    while true; do
        printf '\n'
        print_banner
        menu_summary
        hr
        say "  1) Install / repair setup"
        say "  2) Configure egress (mode, proxies, timing)"
        say "  3) Status"
        say "  4) Start proxy daemon"
        say "  5) Stop proxy daemon"
        say "  6) Rotate IP now"
        say "  7) Test egress IP"
        say "  8) Launch OpenCode (with rotation applied)"
        say "  9) Maintenance (logs, clear burnt/quota marks, history)"
        say " 10) Uninstall everything this setup installed"
        say "  0) Exit"
        local choice=""
        read -r -p "Choose: " choice || return 0
        case "$choice" in
            1) do_install 0 ;;
            2) if is_installed; then configure_menu; else warn "Install first."; fi ;;
            3) show_status || true ;;
            4) if is_installed; then start_rotator normal || true; else warn "Install first."; fi ;;
            5) if is_installed; then stop_rotator normal || true; else warn "Install first."; fi ;;
            6) if is_installed; then do_rotate || true; else warn "Install first."; fi ;;
            7) if is_installed; then do_probe || true; else warn "Install first."; fi ;;
            8)
                if is_installed; then
                    say "Launching OpenCode through the wrapper (exit OpenCode to return to menu)..."
                    "$BIN_WRAPPER" || true
                else
                    warn "Install first."
                fi
                ;;
            9) maintenance_menu ;;
            10) do_uninstall 0 ;;
            0|"") return 0 ;;
            *) warn "Unknown choice." ;;
        esac
    done
}

usage() {
    cat <<EOF
$APP_NAME v$VERSION - lightweight OpenCode setup with rotating egress on Linux

Usage:
  $0                              Interactive menu (recommended)
  $0 install [--yes]              Install/repair OpenCode wrapper, runtime and config
  $0 uninstall [--yes]            Remove everything installed/modified by install
  $0 configure                    Configure mode, proxies, ports and rotation timing
  $0 status                       Show config, wrapper and live daemon state
  $0 start | stop | restart       Control the local rotating proxy daemon
  $0 rotate                       Rotate upstream proxy / Tor circuit now
  $0 probe | test                 Probe current egress IP
  $0 quota                        Show per-entry usage today and quota status
  $0 mode <direct|proxy-pool|tor> Switch egress mode
  $0 proxies list|add|remove|name|clear [args...]
  $0 set <key> <value>            Set a config value (e.g. proactive_rotate_every 10)
  $0 clear-burnt                  Clear burnt / quota-exhausted proxy marks
  $0 clear-history                Clear rotation history
  $0 launch [opencode args...]    Launch OpenCode through the proxy wrapper
  $0 logs                         Show recent daemon log
  $0 help                         Show this help

Files managed by install (all user-local, no sudo):
  $BIN_WRAPPER                    OpenCode wrapper (proxy env + standalone server)
  $BIN_MANAGER                    Symlink to this manager script
  $LIB_DIR/rotator.py             Local proxy daemon + config helper
  $CONFIG_DIR/config.json         Settings and proxy pool (mode 600)
  $CONFIG_DIR/env                 Wrapper environment (mode 600)
  $STATE_DIR/                     PID, log and wrapper backup (if any)

Notes:
  - Existing ~/.config/opencode and OpenCode itself are never modified.
  - Only OpenCode launched through the wrapper uses the rotating egress.
  - Local providers (localhost/127.0.0.1) bypass the proxy via NO_PROXY.
  - OpenCode's background service does not inherit proxy env, so the wrapper
    launches a private --standalone server for TUI/run/api/session commands.
EOF
}

# ---------------------------------------------------------------------------
# CLI dispatch
# ---------------------------------------------------------------------------
main() {
    local cmd=${1:-menu}
    [ $# -gt 0 ] && shift || true

    case "$cmd" in
        menu)
            interactive_menu
            ;;
        install)
            local assume_yes=0
            while [ $# -gt 0 ]; do
                case "$1" in
                    -y|--yes) assume_yes=1; shift ;;
                    *) die "install: unknown argument: $1" ;;
                esac
            done
            do_install "$assume_yes"
            ;;
        uninstall)
            local assume_yes=0
            while [ $# -gt 0 ]; do
                case "$1" in
                    -y|--yes) assume_yes=1; shift ;;
                    *) die "uninstall: unknown argument: $1" ;;
                esac
            done
            do_uninstall "$assume_yes"
            ;;
        configure)
            configure_menu
            ;;
        status)
            show_status
            ;;
        start)
            start_rotator normal
            ;;
        stop)
            stop_rotator normal
            ;;
        restart)
            stop_rotator quiet || true
            start_rotator normal
            ;;
        rotate)
            do_rotate
            ;;
        probe|test)
            do_probe
            ;;
        quota|usage)
            do_quota
            ;;
        clear-burnt)
            do_clear_burnt
            ;;
        clear-history)
            do_clear_history
            ;;
        mode)
            require_cmd python3
            is_installed || die "Not installed. Run: $0 install"
            [ $# -eq 1 ] || die "usage: $0 mode <direct|proxy-pool|tor>"
            case "$1" in direct|proxy-pool|tor) ;; *) die "mode must be direct, proxy-pool or tor" ;; esac
            cfg_set mode "$1"
            if [ "$1" = "tor" ]; then
                if ! command -v tor >/dev/null 2>&1; then warn "Tor is not installed yet; install/start Tor before using tor mode."; fi
            fi
            apply_config_change
            ok "Mode set to $1"
            ;;
        proxies)
            is_installed || die "Not installed. Run: $0 install"
            local sub=${1:-list}
            [ $# -gt 0 ] && shift || true
            case "$sub" in
                list)
                    python3 "$ROTATOR_PY" config list-proxies "$CONFIG_FILE"
                    ;;
                add)
                    [ $# -gt 0 ] || die "usage: $0 proxies add [NAME=URL | URL]..."
                    local added
                    added=$(python3 "$ROTATOR_PY" config add-proxies "$CONFIG_FILE" "$@") || die "Invalid proxy URL or name"
                    ok "Added $added proxy(ies)."
                    if [ "$(cfg_get mode)" = "direct" ]; then
                        cfg_set mode proxy-pool
                        ok "Mode switched to proxy-pool."
                    fi
                    apply_config_change
                    ;;
                remove)
                    [ $# -eq 1 ] || die "usage: $0 proxies remove <number>"
                    python3 "$ROTATOR_PY" config remove-proxy "$CONFIG_FILE" "$1" >/dev/null || die "Invalid proxy number"
                    apply_config_change
                    ok "Removed proxy $1"
                    ;;
                name)
                    [ $# -ge 1 ] && [ $# -le 2 ] || die "usage: $0 proxies name <number> [nickname]"
                    local renamed
                    renamed=$(python3 "$ROTATOR_PY" config name-proxy "$CONFIG_FILE" "$1" "${2:-}") || die "Invalid proxy number or nickname"
                    apply_config_change
                    ok "Proxy $1 is now shown as: $renamed"
                    ;;
                clear)
                    python3 "$ROTATOR_PY" config clear-proxies "$CONFIG_FILE"
                    apply_config_change
                    ok "Proxy pool cleared."
                    ;;
                *) die "usage: $0 proxies list|add|remove|name|clear" ;;
            esac
            ;;
        set)
            is_installed || die "Not installed. Run: $0 install"
            [ $# -eq 2 ] || die "usage: $0 set <key> <value>"
            cfg_set "$1" "$2" || die "Invalid setting or value"
            apply_config_change
            ok "Set $1 = $2"
            ;;
        launch)
            is_installed || die "Not installed. Run: $0 install"
            exec "$BIN_WRAPPER" "$@"
            ;;
        logs)
            if [ -f "$LOG_FILE" ]; then tail -n 50 "$LOG_FILE"; else say "No log yet."; fi
            ;;
        help|-h|--help)
            usage
            ;;
        version|-v|--version)
            say "$APP_NAME v$VERSION"
            ;;
        *)
            die "Unknown command: $cmd (try '$0 help')"
            ;;
    esac
}

main "$@"
