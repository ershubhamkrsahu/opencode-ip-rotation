# Usage & TUI Commands

## CLI Commands

On Linux/macOS run `opencode-ip-rotation` (or `./opencode-ip-rotation.sh` for the interactive menu). On Windows run `opencode-ip-rotation <command>`.

```bash
opencode-ip-rotation status                  # config + live daemon state
opencode-ip-rotation start | stop | restart  # manage daemon
opencode-ip-rotation probe | test            # test current egress IP
opencode-ip-rotation rotate                  # rotate to next pool entry
opencode-ip-rotation quota                   # per-proxy table + token usage
opencode-ip-rotation mode direct|proxy-pool|tor
opencode-ip-rotation proxies list|add|remove|name|clear [args...]
opencode-ip-rotation set <key> <value>       # e.g. proactive_rotate_every 10
opencode-ip-rotation clear-burnt             # clear burnt + quota-exhausted marks
opencode-ip-rotation clear-history
opencode-ip-rotation logs
opencode-ip-rotation launch [opencode args...]
```

After installation and configuration, run OpenCode normally:

```bash
opencode
opencode run "hello"
opencode run -m provider/model "hello"
```

---

## Modes

- `direct`: no upstream proxy; normal connection from this machine.
- `proxy-pool`: rotate through configured upstreams and/or `direct://`. Used for quota failover and `/quota`.
- `tor`: Tor SOCKS5 with unique stream-isolated credentials per rotation (default `127.0.0.1:9050`). Tor must be running.

---

## Proxy Pool & Nicknames

Accepted proxy formats:
- Full URLs: `http://user:pass@host:8080`, `https://...`, `socks5://host:1080`, `socks5h://...`, `socks4://...`
- Compact form: `host:port` or `host:port:user:pass`
- `direct://` for this device's own internet connection

Set nicknames via `NAME=URL` or `proxies name`:

```bash
opencode-ip-rotation proxies add \
  'Server-EU-1=http://USER:PASS@HOST_A:PORT' \
  'Server-AP-2=http://USER:PASS@HOST_B:PORT' \
  'Home=direct://'

opencode-ip-rotation proxies name 1 Server-EU-1
opencode-ip-rotation proxies name 3            # clears nickname
opencode-ip-rotation proxies list
opencode-ip-rotation proxies remove 2
opencode-ip-rotation proxies clear
```

Credentials are masked in lists, logs, status, history, and quota output.

---

## Auto-Rotate on Token / Quota Limits

In `proxy-pool` mode, the wrapper watches non-interactive `opencode run` and `opencode mini` output for limit errors (`Free usage limit reached`, `usage limit reached`, `quota exceeded`, `insufficient_quota`, `too many requests`, `rate limit`).

When matched:
1. Marks the current pool entry **quota-exhausted**.
2. Switches to the next available entry.
3. Retries the command on the new IP (up to 10 attempts).
4. Keeps the exhausted entry out of rotation for `quota_cooldown_seconds` (default `86400` = 24h).

```bash
opencode-ip-rotation set auto_rotate_on_limit false
opencode-ip-rotation set quota_cooldown_seconds 86400
opencode-ip-rotation clear-burnt
```

Dead/broken proxies (connection failures) are marked **burnt** and fail over automatically in all modes.

Manual exhaustion via loopback control API:
```bash
curl -fsS -X POST http://127.0.0.1:38472/quota-exhausted \
  -H 'Content-Type: application/json' -d '{"reason":"manual"}'
```

---

## TUI Slash Commands (`/switch-proxy`, `/quota`, `/proxy-mode`)

- **`/switch-proxy`** — Opens an interactive proxy picker dialog in `proxy-pool` mode (or rotates in other modes), probes the new egress IP, persists your manual selection, and shows a compact 2-second toast:
  ```text
  Proxy switched
  Server-EU-1  →  Server-AP-2
  Egress  203.0.113.10 (IN · colo BOM)
  ```
- **`/quota`** — Opens the bordered per-proxy usage table (`Tokens`, `Reqs`, `in/out/rsn/cache` breakdown, totals, and legend). Note: OpenCode free-tier daily caps are enforced per upstream IP and do not expose an exact "remaining" counter.
- **`/proxy-mode`** — Toggles between `direct` and `proxy-pool` in `config.json` and `env`.

*(An OpenCode TUI started before proxy mode was enabled or outside the wrapper keeps its direct path; `/switch-proxy` warns if detected — restart OpenCode via `opencode`.)*
