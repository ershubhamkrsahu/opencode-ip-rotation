<div align="center">

# 🌐 OpenCode IP Rotation

**Lightweight, terminal-only egress / IP rotation, quota failover & per-proxy usage tracker for OpenCode CLI**

[![Version](https://img.shields.io/badge/version-v1.0.0-38bdf8?style=for-the-badge)](https://github.com/ershubhamkrsahu/opencode-ip-rotation/releases/tag/v1.0.0)
[![Platform](https://img.shields.io/badge/platform-Linux-818cf8?style=for-the-badge&logo=linux&logoColor=white)](#requirements)
[![Python](https://img.shields.io/badge/python-stdlib%20only-22d3ee?style=for-the-badge&logo=python&logoColor=white)](#requirements)
[![Protocols](https://img.shields.io/badge/proxies-HTTP%20%7C%20SOCKS5%20%7C%20Tor-a855f7?style=for-the-badge)](#proxy-pool-and-nicknames)
[![License: MIT](https://img.shields.io/badge/license-MIT-4ade80?style=for-the-badge)](LICENSE)

Built for terminal OpenCode CLI — zero Electron, zero npm dependencies, and zero desktop-wide proxy leaks.

</div>

---

## Preview

<p align="center">
  <img src="assets/tui-switch-preview.png" alt="OpenCode TUI /switch-proxy dialog and toast" width="100%" />
</p>

<p align="center">
  <img src="assets/quota-preview.png" alt="opencode-ip-rotation quota table and probe" width="100%" />
</p>

---

Built after reviewing [`e2sy/arcode-opensource`](https://github.com/e2sy/arcode-opensource). Arcode is an Electron desktop wrapper around OpenCode whose useful non-UI feature is an egress manager ("Usage Shield") that rotates the network path used by the OpenCode engine. This project reimplements that idea directly for the installed terminal OpenCode CLI, with no Electron, Node.js runtime, npm dependency, desktop entry, or system-wide changes.

Everything is managed by [`opencode-ip-rotation.sh`](./opencode-ip-rotation.sh), with a lightweight optional TUI plugin for `/switch-proxy`, `/quota`, and `/proxy-mode`.

## Features

- **Wrapper** at `~/.local/bin/opencode` applies proxy settings only to OpenCode processes and keeps your normal desktop traffic unchanged.
- **Local rotating proxy daemon** using Python stdlib only:
  - listens on `127.0.0.1:38471` (proxy) and `127.0.0.1:38472` (control API);
  - modes: `direct`, `proxy-pool`, `tor`;
  - pool entries: HTTP/HTTPS CONNECT, SOCKS5, SOCKS5h (remote DNS), SOCKS4, and `direct://` (this device's own connection);
  - manual rotation, proactive rotation every N requests, automatic failover on dead proxies, hourly rotation cap, and quota-exhausted cooldown;
  - Happy-Eyeballs-style parallel IPv4/IPv6 connection attempts so blackholed IPv6 routes do not stall requests.
- **Optional proxy nicknames** set when adding a proxy (`NAME=URL`) or later with `proxies name`; unnamed entries show their masked address instead.
- **Automatic failover on token/quota limits** for `opencode run` and `opencode mini`: marks the current entry quota-exhausted, switches to the next available entry, and retries.
- **`/switch-proxy` TUI command**: rotates to the next pool entry, probes the new egress IP, and shows a compact 2-second toast with nicknames (or masked addresses).
- **`/quota` TUI command and CLI `quota`**: bordered per-proxy table showing today's tokens, requests, status markers, token breakdown (input/output/reasoning/cache), totals, and a legend at the bottom.
- **Per-proxy token tracking** from OpenCode's local database, attributed by rotation segments persisted across daemon restarts.
- **Authenticated server proxy installer** (`setup-tinyproxy.sh`) for Debian/Ubuntu VPS hosts with BasicAuth, source-IP allowlist, boot persistence, and firewall handling.
- **Secret-safe repo**: real proxy URLs, IPs, and passwords stay in mode-`600` local config; `.gitignore` ignores all `*.txt` files and secrets.

## Quick start

```bash
cd "$HOME/OpenCode IP Rotation"
./opencode-ip-rotation.sh                       # interactive menu (recommended)
opencode-ip-rotation                            # same menu via installed symlink
```

Common non-interactive commands:

```bash
./opencode-ip-rotation.sh install [--yes]       # install / repair wrapper, runtime, config
./opencode-ip-rotation.sh configure             # configure mode, proxies, timing
./opencode-ip-rotation.sh status                # config + live daemon state
./opencode-ip-rotation.sh start | stop | restart
./opencode-ip-rotation.sh probe | test          # test current egress IP
./opencode-ip-rotation.sh quota                 # per-proxy table + token usage
./opencode-ip-rotation.sh rotate                # rotate now
./opencode-ip-rotation.sh mode direct|proxy-pool|tor
./opencode-ip-rotation.sh proxies list|add|remove|name|clear [args...]
./opencode-ip-rotation.sh set <key> <value>     # e.g. proactive_rotate_every 10
./opencode-ip-rotation.sh clear-burnt           # clears burnt + quota-exhausted marks
./opencode-ip-rotation.sh clear-history
./opencode-ip-rotation.sh logs
./opencode-ip-rotation.sh launch [opencode args...]
./opencode-ip-rotation.sh uninstall [--yes]
```

After installation and configuration, run OpenCode normally:

```bash
opencode                         # TUI (through the wrapper)
opencode run "hello"             # one-shot
opencode run -m provider/model "hello"
```

## Modes

- `direct`: no upstream proxy; normal connection from this machine.
- `proxy-pool`: rotate through configured upstreams and/or `direct://`. This is the mode used for quota failover and `/quota`.
- `tor`: Tor SOCKS5 with unique stream-isolated credentials per rotation (default `127.0.0.1:9050`). Tor must be installed and running.

Switch modes with the interactive menu or:

```bash
opencode-ip-rotation mode proxy-pool
```

## Proxy pool and nicknames

Proxy input accepts:

- full URLs: `http://user:pass@host:8080`, `https://...`, `socks5://host:1080`, `socks5h://...`, `socks4://...`
- compact form: `host:port` or `host:port:user:pass`
- `direct://` for this device's own internet connection

A pool can mix remote proxies and `direct://`. The device entry participates in rotation, quota failover, burning, and recovery like any other entry.

### Add proxies with nicknames

Set an optional nickname at input time with `NAME=URL`:

```bash
opencode-ip-rotation proxies add \
  'Oracle-BOM=http://USER:PASS@SERVER_A:PORT' \
  'Ampere-BOM=http://USER:PASS@SERVER_B:PORT' \
  'Home=direct://'

opencode-ip-rotation mode proxy-pool
opencode-ip-rotation probe
opencode-ip-rotation rotate
opencode-ip-rotation probe
```

In the interactive menu, after each pasted URL you are asked for an optional name (you can also paste `NAME=URL` directly).

Nicknames are stored in the mode-`600` local config and appear in proxy lists, status, probe output, quota reports, rotation history, `/quota`, and `/switch-proxy` toasts. Entries without a nickname display their masked address (for example `http://***@HOST:PORT`).

### Manage nicknames

```bash
opencode-ip-rotation proxies name 1 Oracle-BOM   # set/rename entry #1
opencode-ip-rotation proxies name 3              # empty name clears it
opencode-ip-rotation proxies list                # shows nickname + masked address
opencode-ip-rotation proxies remove 2            # removes entry #2
opencode-ip-rotation proxies clear               # clears the whole pool
```

Credentials are masked in lists, logs, status, history, and quota output. Config files are created with mode `600`.

Rotation cycles through the available pool entries, for example:

```text
Oracle-BOM → Ampere-BOM → direct (this device) → Oracle-BOM → ...
```

## Auto-rotate when a token / usage limit expires

In `proxy-pool` mode, the wrapper watches non-interactive `opencode run` and `opencode mini` output for quota/token-limit errors such as `Free usage limit reached`, `usage limit reached`, `quota exceeded`, `insufficient_quota`, `too many requests`, or `rate limit`.

When one matches, the wrapper:

1. Marks the current pool entry as **quota-exhausted**.
2. Switches the active entry to the next available one.
3. Retries the command on the new IP (up to 10 attempts).
4. Keeps the exhausted entry out of rotation for `quota_cooldown_seconds` (default `86400`, i.e. 24 hours). It becomes eligible again after cooldown or after `clear-burnt`.
5. Prints `switched proxy` / `no other available proxy` feedback to stderr.

Configuration:

```bash
# Disable / enable automatic retry on run/mini
opencode-ip-rotation set auto_rotate_on_limit false
opencode-ip-rotation set auto_rotate_on_limit true

# How long an exhausted entry is benched (seconds; 0 = never auto-recover)
opencode-ip-rotation set quota_cooldown_seconds 86400

# Reset burnt and quota-exhausted marks immediately
opencode-ip-rotation clear-burnt
```

Interactive TUI sessions are not captured by the wrapper's auto-retry. In the TUI use `/switch-proxy` (or `opencode-ip-rotation rotate` outside) if a limit is hit. Dead/broken proxies (connection failures) are marked **burnt** and fail over automatically in all modes.

You can also trigger exhaustion handling directly on the loopback control API:

```bash
curl -fsS -X POST http://127.0.0.1:38472/quota-exhausted \
  -H 'Content-Type: application/json' -d '{"reason":"manual"}'
```

## Usage, quota, and per-proxy tokens

### CLI

```bash
opencode-ip-rotation quota
```

Example output:

```text
Free quota · 2026-12-22 UTC · resets in 14h 09m

┌────────────────────────┬──────────┬─────────┬──────┐
│ Proxy                  │ Status   │  Tokens │ Reqs │
├────────────────────────┼──────────┼─────────┼──────┤
│ ● Oracle-BOM           │ active   │  795.1k │    0 │
│ ○ Ampere-BOM           │ standby  │   1.89m │    0 │
│ ○ direct (this device) │ standby  │   1.19m │    0 │
└────────────────────────┴──────────┴─────────┴──────┘

Token breakdown
  ● Oracle-BOM: in 8.9k · out 3.7k · rsn 937 · cache 781.6k
  ...

Total today  30.12m tokens
Before tracking  26.49m tokens

● active   ○ standby   ⊘ quota-exhausted   ✕ burnt
```

The same data is available in the TUI with `/quota` and through the control API at `GET http://127.0.0.1:38472/quota`.

### What the numbers mean

- **Proxy**: nickname if set, otherwise the masked address. Long labels are truncated in the table.
- **Status**: `active` (current entry), `standby` (available but not active), `quota` (quota-exhausted cooldown), or `burnt` (connection failures).
- **Tokens**: assistant tokens used today (UTC) attributed to that pool entry.
- **Reqs**: connections/proxy requests routed through the entry today. This counter is in-memory for the current daemon run.
- **Token breakdown**: `in` (input), `out` (output), `rsn` (reasoning), and `cache` (cache read + write). Total tokens include cache tokens, matching OpenCode's usage accounting.
- **Total today**: all assistant tokens recorded in OpenCode's local database for the current UTC day.
- **Before tracking**: tokens used earlier in the current UTC day before rotation segment tracking began.

Token counts come from OpenCode's local database (`session_message` assistant token fields) and are attributed to whichever pool entry was active at each message's timestamp. Pool switches are persisted in `~/.local/state/opencode-ip-rotation/segments.json` (mode `600`, display labels only, no credentials) so attribution survives daemon restarts. Old masked-address segments are mapped to the current nickname when available.

### Why there is no "tokens remaining" number

There is **no official "tokens remaining" counter** for OpenCode's free models. The free tier is a daily request cap enforced per network/IP and reset at 00:00 UTC; the client only learns the limit was hit when the server returns `FreeUsageLimitError` (HTTP 429). The cap itself and remaining count are not exposed by OpenCode's CLI, API, or response headers, and requests are counted against the upstream network (your proxy server's IP), not this machine. Paid Go/Zen usage has an exact meter, but only for a signed-in account/API key.

Because the limit is per server IP, each proxy in the pool has its own daily allowance; the `Tokens` and `Reqs` columns show how much each entry has been used before hitting its cap. When a limit is hit, auto-rotate benches that entry for `quota_cooldown_seconds` and moves to the next one. `/stats` inside OpenCode is separate: it shows cumulative local usage statistics from OpenCode's database, not the active proxy or remaining quota, so it does not reset when switching proxies.

## TUI commands: `/switch-proxy`, `/quota`, and `/proxy-mode`

A small TUI plugin adds three slash commands:

- `/switch-proxy` — opens an interactive proxy selection dialog in `proxy-pool` mode (showing active/standby/quota/burnt status and request counts) or rotates directly in other modes, probes the new egress IP, persists your manual pick, and shows a compact **2-second** toast:

  ```text
  Proxy switched
  Ampere-BOM  →  direct (this device)
  Egress  203.0.113.10 (IN · colo BOM)
  ```

  It does **not** submit a prompt or call a model. Unnamed entries show their masked address.
- `/quota` — opens a dialog with the same bordered table, token breakdown, totals, and bottom legend as the CLI `quota` command.
- `/proxy-mode` — toggles between `direct` and `proxy-pool` mode in `config.json` and `env` with a confirmation toast.

Install or update the plugin locally (user-local, no `sudo`):

```bash
./install-switch-proxy.sh
```

That copies `switch-proxy/tui.js` to `~/.config/opencode/switch-proxy/tui.js` and adds `./switch-proxy` to `plugins` in `~/.config/opencode/cli.json` while preserving all other settings. Then, inside OpenCode:

```text
/switch-proxy
/quota
```

Both commands are also available from the command palette. If they do not appear immediately, run `/reload` in OpenCode or restart the TUI. The plugin reads `OIPR_PORT` from `~/.config/opencode-ip-rotation/env` and falls back to the default control port `38472`.

An OpenCode process started before proxy mode was enabled, or launched without the wrapper, keeps its original direct network path. `/switch-proxy` detects this and shows a warning toast; exit that TUI and relaunch it with `opencode` (through the wrapper) so its traffic runs through the rotator.

Uninstall the plugin only:

```bash
./install-switch-proxy.sh --uninstall
```

Other rotation options remain available outside the TUI:

```bash
opencode-ip-rotation rotate
opencode-ip-rotation probe
opencode-ip-rotation status
opencode-ip-rotation quota
```

## How it works

1. **Wrapper** — `~/.local/bin/opencode` shadows the system binary. In `direct` mode (or when disabled) it `exec`s the real OpenCode unchanged. In a rotating mode it starts the local daemon lazily, exports `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` (and lowercase variants) pointing at the daemon, keeps localhost/loopback in `NO_PROXY`, and launches OpenCode with `--standalone` where supported so traffic does not escape through OpenCode's pre-existing background service.
2. **Rotating proxy daemon** — `~/.local/share/opencode-ip-rotation/rotator.py` is a Python-stdlib HTTP/CONNECT proxy on `127.0.0.1:38471` with a local JSON control API on `127.0.0.1:38472`. Controls include `/status`, `/quota`, `/health`, `/rotate`, `/probe`, `/quota-exhausted` / `/mark-exhausted`, `/clear-burnt`, `/clear-history`, and `/stop`.
3. **Manager script** — installer, config editor, interactive menu, status/probe/rotate, quota view, and exact-tracked uninstall.
4. **TUI plugin** — optional local plugin for `/switch-proxy` and `/quota`.

The local proxy and control API bind only to loopback. The daemon starts lazily from the wrapper and can be stopped/restarted with the manager.

## Running your own authenticated upstream proxies

Any reachable HTTP/HTTPS/SOCKS proxy works as an upstream. To turn a small Debian/Ubuntu VPS into a private authenticated HTTP CONNECT proxy, use the included [`setup-tinyproxy.sh`](./setup-tinyproxy.sh). It installs Tinyproxy, requires BasicAuth, restricts clients by source IP/CIDR, enables the service at boot, and adds a matching UFW or iptables rule before any default REJECT rule.

Run it on each server (as root):

```bash
# Option A: pass the password non-interactively (keep shell history in mind)
sudo ALLOWED_CIDR='YOUR_HOME_IP_OR_CIDR' PROXY_USER='ocproxy' \
  PROXY_PASS='YOUR_URL_SAFE_PASSWORD' PROXY_PORT=8888 \
  bash setup-tinyproxy.sh

# Option B: prompt for the password (recommended)
sudo ALLOWED_CIDR='YOUR_HOME_IP_OR_CIDR' PROXY_PORT=8888 bash setup-tinyproxy.sh
```

- `ALLOWED_CIDR` should be your home IP or ISP range (for example `203.0.113.0/24`). Prefer a `/32` if your IP is static; use a small CIDR only if your ISP rotates within it. You can re-run the script or edit `/etc/tinyproxy/tinyproxy.conf` / firewall rules later.
- `PROXY_PORT` defaults to `8888`. If your cloud provider blocks that port, choose an allowed free port (for example `443` or `8443`) and update both the Tinyproxy `Port` and the firewall rule.
- The password may contain only URL-safe characters `A-Z a-z 0-9 . _ ~ -`, so it can be embedded directly in an `http://user:pass@host:port` proxy URL.
- Tinyproxy is configured with `ConnectPort 443` and `ConnectPort 80`; add more ports if you proxy other services.
- **Cloud firewall:** also allow inbound TCP on `PROXY_PORT` from `ALLOWED_CIDR` in the provider's console/security group/NSG. A cloud VCN firewall is separate from the server's UFW/iptables and cannot be opened from inside the VM.
- The script does not configure port forwarding. VMs behind provider NAT need a public IP/port mapping or a reverse SSH tunnel before they can be used directly.

Test a server from your local machine (the exit IP should be the server's public IP):

```bash
curl --proxy 'http://SERVER_IP:PROXY_PORT' \
     --proxy-user 'ocproxy:YOUR_PASSWORD' \
     --connect-timeout 8 --max-time 20 -sS \
     https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc|colo)='
```

Then register it locally, optionally with a nickname:

```bash
opencode-ip-rotation proxies add \
  'Oracle-BOM=http://ocproxy:YOUR_PASSWORD@SERVER_IP:PROXY_PORT'

opencode-ip-rotation mode proxy-pool
opencode-ip-rotation probe
opencode-ip-rotation rotate
opencode-ip-rotation probe
```

Useful checks:

```bash
opencode-ip-rotation proxies list          # credentials are masked
opencode-ip-rotation status
opencode-ip-rotation quota
opencode-ip-rotation logs
```

Security notes:

- Never commit proxy URLs, passwords, or private server IPs. Keep `*.txt` and local env files out of git (`.gitignore` ignores all `*.txt` files).
- Do not expose Tinyproxy without `BasicAuth` and an `Allow` IP/CIDR list.
- Rotate the proxy password if a server or config file is shared.
- Tinyproxy's config is written with mode `600` because it contains the password.

## Files installed and removed

All paths are user-local; no `sudo` and no system files.

Created by `install`:

- `~/.local/bin/opencode` — managed wrapper
- `~/.local/bin/opencode-ip-rotation` — symlink to this folder's script
- `~/.local/share/opencode-ip-rotation/rotator.py` — local proxy + config helper
- `~/.local/share/opencode-ip-rotation/opencode` — only if no OpenCode was found and the official Linux build was downloaded as fallback
- `~/.config/opencode-ip-rotation/config.json` — settings, proxy pool, nicknames (mode `600`)
- `~/.config/opencode-ip-rotation/env` — wrapper environment (mode `600`)
- `~/.local/state/opencode-ip-rotation/` — `rotator.pid`, `rotator.log`, `segments.json`, `created-dirs`; plus `backup/opencode` and `backup/opencode.mode` only if a pre-existing `~/.local/bin/opencode` was replaced

Installed separately by `install-switch-proxy.sh`:

- `~/.config/opencode/switch-proxy/tui.js` — TUI plugin for `/switch-proxy` and `/quota`
- `~/.config/opencode/cli.json` — adds `./switch-proxy` to `plugins` (other settings preserved)

Modified / restored:

- If `~/.local/bin/opencode` already existed, it is backed up to `~/.local/state/opencode-ip-rotation/backup/opencode` and restored on uninstall with its original mode. Everything else is created fresh.

Never modified by the main installer:

- `/usr/bin/opencode`, `/usr/lib/opencode`, `~/.config/opencode/opencode.json`, `~/.config/opencode/cli.json`, `~/.local/share/opencode`, and running OpenCode sessions/background service. (The optional TUI plugin installer adds its entry to `cli.json`.)

`uninstall` snapshots every existing managed path before removal, stops the daemon, removes the wrapper/symlink/directories, restores a backed-up wrapper if present, removes empty parent directories only when the installer recorded creating them, and prints the exact `removed:` / `restored:` / `kept:` paths. The manager script folder itself is kept.

Uninstall:

```bash
opencode-ip-rotation uninstall
# or non-interactive:
"$HOME/OpenCode IP Rotation/opencode-ip-rotation.sh" uninstall --yes
```

## What was taken from / dropped from Arcode

| Arcode | OpenCode IP Rotation |
|---|---|
| Electron desktop app bundling a rebranded OpenCode engine | Uses the already-installed OpenCode CLI, wrapped only via `HTTP(S)_PROXY` env |
| Egress manager with direct / tor / proxy-pool / WARP / WireGuard / SSH / Cloudflare-worker | direct / proxy-pool / tor; any HTTP(S)/SOCKS proxy can be an upstream (including a local WARP daemon, SSH `-D` SOCKS5 tunnel, etc.), but providers are not managed automatically |
| Auto-failover, proactive rotation, cooldown, max rotations/hour, probe, rotate, clear burnt/history | Included natively, plus quota-exhausted failover and per-proxy token usage |
| Tor stream-isolated circuits (4-way race) | Included conceptually via unique Tor SOCKS credentials per rotation; no bundled Tor and no 4-way circuit race |
| Auto-harvest free public proxies | Intentionally omitted (untrusted upstreams) |
| Usage-limit reset / auto-resume and freebuff / qoder routes | Arcode/freebuff-specific; not applicable to standard OpenCode, omitted |
| Electron UI, PTY terminal, themes, icons, desktop entry, updater, document preview, license patch | Intentionally omitted; optional lightweight TUI plugin adds `/switch-proxy` and `/quota` |
| Windows-only Tor/WireProxy/curl-impersonate helpers | Not used; proxy is built-in Python stdlib |

## Requirements

- Linux (tested on Arch/Omarchy, x86_64)
- `bash`, `python3` (stdlib only; `sqlite3` module for token usage attribution), `curl`
- An existing OpenCode CLI on `PATH` (or allow install to download the official Linux tarball; SRI integrity is verified)
- Optional: Node.js only if you want to syntax-check the TUI plugin; OpenCode resolves `@opencode/plugin/tui` at runtime
- Optional: Tor (`tor` service on `127.0.0.1:9050`) for `tor` mode

## Testing performed

All destructive tests used temporary `HOME`/XDG directories; the live setup was verified in `proxy-pool` mode.

- **Fresh install + uninstall**: created files/dirs and removed them cleanly; zero leftovers in an isolated HOME, including parent directories created by install; second uninstall reports nothing installed.
- **Proxy pool**: two local HTTP CONNECT test proxies; `probe` routed via #1, `rotate` switched to #2, second `probe` and real OpenCode requests hit #2; killing the active proxy triggered automatic failover, marked it burnt, switched back to the live proxy, and `clear-burnt` / `clear-history` worked.
- **Proactive rotation**: `proactive_rotate_every=1` rotated on the next request; request counters and history updated.
- **Tor / SOCKS5**: test SOCKS5 server requiring username/password confirmed unique isolated credentials before and after rotation and successful probes; real Tor is not installed here, so the real Tor daemon was not exercised.
- **Direct mode**: probe worked with Happy-Eyeballs IPv4/IPv6 connection handling; literal-IP and hostname targets worked; plain HTTP and HTTPS CONNECT worked.
- **Real OpenCode integration**: with the installed wrapper in `proxy-pool` mode, `opencode run` traffic was observed on the active upstream proxy before and after rotation. Config was later verified with live authenticated server proxies and `direct://` in one pool.
- **Wrapper behavior**: verified `--standalone` injection for TUI/run/mini/api/session, exclusion for service/management commands, proxy env variables, lazy daemon start, and direct/disabled passthrough.
- **Backup/restore**: pre-existing wrapper files with modes `750` and `644` were restored byte-for-byte with original permissions; `~/.config/opencode` stayed unchanged.
- **Port collision**: default port pair is `38471/38472`; install auto-picks the next free pair when occupied, and `set listen_port` rejects busy/invalid pairs.
- **UX**: interactive main menu, configure flow, maintenance submenu, and `--yes` install/uninstall flows tested.
- **TUI `/switch-proxy`**: verified inside a standalone OpenCode TUI; rotated the active proxy, updated rotation history with reason `slash /switch-proxy`, displayed the compact 2-second toast with nickname and egress IP, and did not send a model prompt.
- **TUI `/quota`**: verified inside a standalone OpenCode TUI; opened the bordered table with per-entry tokens, breakdown, totals, and bottom legend. CLI `quota` matched the `/quota` control endpoint, with a real model request's tokens attributed to the active proxy.
- **Device entry in pool**: `direct://` verified in a mixed 3-entry pool; probes cycled through both server proxies and the device's own ISP IP, then back to the first proxy. Quota-exhaustion handling treats `direct://` like any other pool entry.
- **Proxy nicknames**: setting names via `proxies name` and `NAME=URL` input parsing updated pool lists, status, probe output, quota entries, rotation history, and TUI `/quota` + `/switch-proxy` toasts; clearing a name restored the masked-address fallback.
- **Quota-exhaustion failover**: marking the active entry exhausted switched to the next pool entry, recorded the quota mark with cooldown, and resumed after `clear-burnt`.
- **Token attribution persistence**: rotation segments survive daemon restarts and old masked-address segments map to nicknames in the quota table.

## Notes and limits

- Rotation requires at least one real upstream (a working proxy in the pool, or Tor). With no upstream configured the default `direct` mode does not change your IP.
- The control API and proxy are unauthenticated loopback-only services; intended for a single-user desktop. Do not expose them to a network.
- OpenCode's pre-existing background service (if running) is not restarted or modified. The wrapper forces a private standalone server for commands that support `--standalone`; `serve` receives the proxy environment directly. Already-running OpenCode processes keep their old network path until restarted through the wrapper.
- Local providers such as `http://127.0.0.1:31415` bypass the proxy through `NO_PROXY`.
- `probe` uses `https://www.cloudflare.com/cdn-cgi/trace` by default; change it with `set probe_url <url>`.
- Free-tier remaining quota is not exposed by OpenCode; `quota` reports local tokens/requests used per proxy and quota-exhaustion marks, not an official remaining count.
- The `Reqs` counter is in-memory per daemon run; token totals come from OpenCode's database and persist independently.
