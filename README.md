# OpenCode IP Rotation

Single-script, terminal-only egress / IP rotation for OpenCode on Linux.

Built after reviewing [`e2sy/arcode-opensource`](https://github.com/e2sy/arcode-opensource). Arcode is an Electron desktop wrapper around OpenCode; its genuinely useful non-UI feature is the egress manager ("Usage Shield"), which rotates the network path used by the OpenCode engine. This folder reimplements that idea directly for the installed terminal OpenCode CLI, with no Electron, Node.js, npm, desktop entry, or system-wide changes.

**Everything is managed by one script:** [`opencode-ip-rotation.sh`](./opencode-ip-rotation.sh). It is already installed for this user and available on `PATH` as `opencode-ip-rotation`.

## Current state

- Installed on 2026-12-22 for `legion`.
- OpenCode found: `/usr/bin/opencode` (`opencode v2.5.1`).
- Wrapper installed at `~/.local/bin/opencode` (first in `PATH`).
- Mode: `proxy-pool` with two authenticated upstream HTTP proxies plus this device (`direct://`).
- Rotator daemon: starts lazily when a non-direct mode is used.
- Existing `~/.config/opencode` and OpenCode itself are untouched.
- Proxy URLs and passwords are stored only in the mode-`600` local config; they are not committed to git.

To activate or change rotation, run `opencode-ip-rotation` (or `./opencode-ip-rotation.sh`) and choose **2) Configure egress**: add HTTP/HTTPS/SOCKS5/SOCKS4 proxy URLs, or install/start Tor and switch to `tor` mode.

## Auto-rotate when a token / usage limit expires

In `proxy-pool` mode, the wrapper watches non-interactive `opencode run` and
`opencode mini` output for quota/token-limit errors such as `Free usage limit
reached`, `usage limit reached`, `quota exceeded`, `insufficient_quota`, `too
many requests`, or `rate limit`.

When one matches, the wrapper:

1. Marks the current upstream proxy as **quota-exhausted**.
2. Switches the active upstream to the next available proxy.
3. Retries the command on the new IP (up to 10 attempts).
4. Keeps the exhausted proxy out of rotation for `quota_cooldown_seconds`
   (default `86400`, i.e. 24 hours). After the cooldown it becomes eligible again.
5. Prints `switched proxy` / `no other available proxy` feedback to stderr.

This is enabled by default (`auto_rotate_on_limit: true`). Configure it with:

```bash
# Disable / enable automatic retry on run/mini
opencode-ip-rotation set auto_rotate_on_limit false
opencode-ip-rotation set auto_rotate_on_limit true

# How long an exhausted proxy is benched (seconds; 0 = never auto-recover)
opencode-ip-rotation set quota_cooldown_seconds 86400

# Reset burnt and quota-exhausted marks immediately
opencode-ip-rotation clear-burnt
```

Interactive TUI sessions are not captured, so automatic detection applies to
`run` and `mini`; for TUI use `opencode-ip-rotation rotate` (or `/rotate` on the
local control API) manually if a limit is hit. Dead/broken proxies (connection
failures) are marked **burnt** and fail over automatically in all modes.

You can also trigger exhaustion handling directly on the loopback control API:

```bash
curl -fsS -X POST http://127.0.0.1:38472/quota-exhausted \
  -H 'Content-Type: application/json' -d '{"reason":"manual"}'
```

### Checking usage per proxy

```bash
opencode-ip-rotation quota
```

This shows the current UTC day window, each pool entry (`server 1`, `server 2`,
`direct`), how many connections the rotator routed through it today, tokens
used today through it, and whether it is active, standby, burnt, or
quota-exhausted. Token counts come from OpenCode's local database
(`session_message` assistant token fields) and are attributed to whichever pool
entry was active at each message's timestamp. Rotation switches are persisted
in `~/.local/state/opencode-ip-rotation/segments.json` (mode `600`, masked proxy
labels only) so attribution survives daemon restarts. Usage from earlier in the
day before tracking began is shown separately.

The same report is available in the TUI with `/quota` and through the control
API at `GET http://127.0.0.1:38472/quota`.

There is **no official "tokens remaining" counter** for OpenCode's free models.
The free tier is a daily request cap enforced per network/IP, reset at 00:00
UTC; the client only learns the limit was hit when the server returns
`FreeUsageLimitError` (HTTP 429). The cap itself and remaining count are not
exposed by OpenCode's CLI, API, or response headers, and requests are counted
against the upstream network (your proxy server's IP), not this machine. Paid
Go/Zen usage does have an exact meter, but only for a signed-in account/API key.

Because the limit is per server IP, each proxy in the pool has its own daily
allowance; the `quota` request counts help you see how much each entry has been
used before hitting its cap. When a limit is hit, auto-rotate benches that entry
for `quota_cooldown_seconds` and moves to the next one.

## Quick start

```bash
cd "$HOME/OpenCode IP Rotation"
./opencode-ip-rotation.sh                       # interactive menu (recommended)
opencode-ip-rotation                            # same menu via installed symlink
```

Common non-interactive commands:

```bash
./opencode-ip-rotation.sh install [--yes]       # install / repair
./opencode-ip-rotation.sh configure             # configure mode, proxies, timing
./opencode-ip-rotation.sh status                # config + live daemon state
./opencode-ip-rotation.sh start | stop | restart
./opencode-ip-rotation.sh probe | test          # test current egress IP
./opencode-ip-rotation.sh quota                 # per-proxy usage today + quota status
./opencode-ip-rotation.sh rotate                # rotate now
./opencode-ip-rotation.sh mode direct|proxy-pool|tor
./opencode-ip-rotation.sh proxies list|add|remove|name|clear [args...]
./opencode-ip-rotation.sh set <key> <value>     # e.g. proactive_rotate_every 10
./opencode-ip-rotation.sh clear-burnt
./opencode-ip-rotation.sh clear-history
./opencode-ip-rotation.sh logs
./opencode-ip-rotation.sh launch [opencode args...]
./opencode-ip-rotation.sh uninstall [--yes]
```

Proxy input accepts full URLs (`http://user:pass@host:8080`, `socks5://host:1080`, `socks5h://...`, `socks4://...`), `host:port` / `host:port:user:pass`, or the special `direct://` entry for this device's own internet connection. A pool can mix proxies and `direct://`, and the device entry participates in rotation, quota failover, burning and recovery just like a proxy. Credentials are masked in lists, logs, and status output, and config files are created with mode `600`.

Each pool entry can also have an optional nickname, set at input time with
`NAME=URL` (or interactively, where the menu asks for a name after each URL):

```bash
opencode-ip-rotation proxies add \
  'Oracle-BOM=http://USER:PASS@SERVER_A:PORT' \
  'Ampere-BOM=http://USER:PASS@SERVER_B:PORT' \
  'Home=direct://'

# Rename an existing entry; empty name clears it back to the masked address
opencode-ip-rotation proxies name 1 Oracle-BOM
opencode-ip-rotation proxies name 3
```

Nicknames are stored in the mode-`600` local config (never in tracked repo
files) and appear in proxy lists, status, quota reports, rotation history,
`/quota`, and `/switch-proxy` toasts. Entries without a nickname display their
masked address instead.

Example pool with your own device included:

```bash
opencode-ip-rotation proxies add \
  'http://USER:PASS@SERVER_A:PORT' \
  'http://USER:PASS@SERVER_B:PORT' \
  'direct://'

opencode-ip-rotation mode proxy-pool
opencode-ip-rotation probe
opencode-ip-rotation rotate
opencode-ip-rotation probe
```

Rotation cycles through `server A -> server B -> direct (this device) -> ...`.
`direct://` opens connections straight from this machine with no upstream proxy.

After configuration, just run `opencode` normally:

```bash
opencode                         # TUI
opencode run "hello"             # one-shot
opencode run -m provider/model "hello"
```

## How it works

1. **Wrapper** — `~/.local/bin/opencode` shadows the system binary. In `direct` mode (or when disabled) it simply `exec`s the real OpenCode unchanged. In a rotating mode it starts the local daemon lazily, exports `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` (and lowercase variants) pointing at the daemon, keeps localhost/loopback in `NO_PROXY`, and launches OpenCode with `--standalone` where supported so the traffic does not escape through OpenCode's pre-existing background service.
2. **Rotating proxy daemon** — `~/.local/share/opencode-ip-rotation/rotator.py` is a Python-stdlib HTTP/CONNECT proxy on `127.0.0.1:38471` with a local JSON control API on `127.0.0.1:38472`. It supports:
   - `direct`: normal connection.
   - `proxy-pool`: HTTP/HTTPS CONNECT proxies, SOCKS5 / SOCKS5h (remote DNS), SOCKS4, and `direct://` (this device's own connection) in the same rotation pool; manual rotate, proactive rotate every N requests, automatic failover that marks dead proxies as burnt, quota-exhausted cooldown, and hourly rotation cap.
   - `tor`: Tor SOCKS5 with stream-isolated credentials (`IsolateSOCKSAuth` style username/password unique per rotation; default `127.0.0.1:9050`). Rotating changes the identity used for new connections; `tor` must be installed and running.
   - Happy-Eyeballs-style parallel connect across IPv4/IPv6 DNS results so blackholed IPv6 routes do not stall requests.
   - Control endpoints `/status`, `/health`, `/rotate`, `/probe`, `/clear-burnt`, `/clear-history`, `/stop`.
3. **Manager script** — installer, config editor, menu, status/probe/rotate, and exact-tracked uninstall.

The local proxy and control API bind only to loopback. Kill/restart of the daemon is lazy and automatic from the wrapper.

## What was taken from / dropped from Arcode

| Arcode | OpenCode IP Rotation |
|---|---|
| Electron desktop app bundling a rebranded OpenCode engine | Uses the already-installed OpenCode CLI, wrapped only via `HTTP(S)_PROXY` env |
| Egress manager with direct / tor / proxy-pool / WARP / WireGuard / SSH / Cloudflare-worker | direct / proxy-pool / tor; any HTTP(S)/SOCKS proxy can be an upstream (including a local WARP daemon, SSH `-D` SOCKS5 tunnel, etc.), but providers are not managed automatically |
| Auto-failover, proactive rotation, cooldown, max rotations/hour, probe, rotate, clear burnt/history | Included natively |
| Tor stream-isolated circuits (4-way race) | Included conceptually via unique Tor SOCKS credentials per rotation; no bundled Tor and no 4-way circuit race |
| Auto-harvest free public proxies | Intentionally omitted (untrusted upstreams) |
| Usage-limit reset / auto-resume and freebuff / qoder routes | Arcode/freebuff-specific; not applicable to standard OpenCode, omitted |
| Electron UI, PTY terminal, themes, icons, desktop entry, updater, document preview, license patch | Intentionally omitted |
| Windows-only Tor/WireProxy/curl-impersonate helpers | Not used; proxy is built-in Python stdlib |

## Switch proxy from inside the OpenCode TUI (`/switch-proxy`)

A small TUI plugin adds two slash commands:

- `/switch-proxy` — calls the local loopback rotator control API directly and
  shows a short 2-second toast such as `Oracle-BOM  →  Ampere-BOM` with the new
  egress line beneath it — it does **not** submit a prompt or call a model.
  Unnamed entries show their masked address in place of the nickname.
- `/quota` — opens a dialog with the current UTC quota window, each pool entry's
  connections and tokens used today, token breakdown (input / output / reasoning
  / cache), and active or quota-exhausted status.

Install or update it locally (user-local, no `sudo`):

```bash
./install-switch-proxy.sh
```

That copies `switch-proxy/tui.js` to `~/.config/opencode/switch-proxy/tui.js`
and adds `./switch-proxy` to `plugins` in `~/.config/opencode/cli.json`
(preserving all other settings). Then, inside OpenCode:

```text
/switch-proxy
```

Each run rotates to the next available pool entry (including `direct://`, this
device, when present) and probes the new egress IP. The command is also available from the command palette. If it does not
appear immediately, run `/reload` in OpenCode or restart the TUI. The plugin
reads `OIPR_PORT` from `~/.config/opencode-ip-rotation/env` and falls back to
the default control port `38472`.

An OpenCode process started before proxy mode was enabled, or launched without
the wrapper, keeps its original direct network path. `/switch-proxy` detects
this and shows a warning toast; exit that TUI and relaunch it with `opencode`
(through the wrapper) to route its traffic through the rotator. Note that
`/stats` inside OpenCode shows cumulative local usage statistics
(tokens/sessions/cost from OpenCode's local database), not the active egress IP
or remaining provider quota, so it does not reset when you switch proxies.

Uninstall the command only:

```bash
./install-switch-proxy.sh --uninstall
```

Other rotation options remain available outside the TUI:

```bash
opencode-ip-rotation rotate
opencode-ip-rotation probe
opencode-ip-rotation status
```

## Running your own authenticated upstream proxies

Any reachable HTTP/HTTPS/SOCKS proxy works as an upstream. To turn a small
Debian/Ubuntu VPS into a private authenticated HTTP CONNECT proxy, use the
included [`setup-tinyproxy.sh`](./setup-tinyproxy.sh). It installs Tinyproxy,
requires BasicAuth, restricts clients by source IP/CIDR, enables the service at
boot, and adds a matching UFW or iptables rule before any default REJECT rule.

Run it on each server (as root):

```bash
# Option A: pass the password non-interactively (keep shell history in mind)
sudo ALLOWED_CIDR='YOUR_HOME_IP_OR_CIDR' PROXY_USER='ocproxy' \
  PROXY_PASS='YOUR_URL_SAFE_PASSWORD' PROXY_PORT=8888 \
  bash setup-tinyproxy.sh

# Option B: prompt for the password (recommended)
sudo ALLOWED_CIDR='YOUR_HOME_IP_OR_CIDR' PROXY_PORT=8888 bash setup-tinyproxy.sh
```

- `ALLOWED_CIDR` should be your home IP or ISP range (for example
  `203.0.113.0/24`). Prefer a `/32` if your IP is static; use a small CIDR only
  if your ISP rotates within it. You can re-run the script or edit
  `/etc/tinyproxy/tinyproxy.conf` / firewall rules later.
- `PROXY_PORT` defaults to `8888`. If your cloud provider blocks that port,
  choose an allowed free port (for example `443` or `8443`) and update both the
  Tinyproxy `Port` and the firewall rule.
- The password may contain only URL-safe characters `A-Z a-z 0-9 . _ ~ -`, so
  it can be embedded directly in an `http://user:pass@host:port` proxy URL.
- Tinyproxy is configured with `ConnectPort 443` and `ConnectPort 80`; add more
  ports if you proxy other services.
- **Cloud firewall:** also allow inbound TCP on `PROXY_PORT` from
  `ALLOWED_CIDR` in the provider's console/security group/NSG. A cloud VCN
  firewall is separate from the server's UFW/iptables and cannot be opened from
  inside the VM.
- The script does not configure port forwarding. VMs behind provider NAT need a
  public IP/port mapping or a reverse SSH tunnel before they can be used directly.

Test a server from your local machine (the exit IP should be the server's
public IP):

```bash
curl --proxy 'http://SERVER_IP:PROXY_PORT' \
     --proxy-user 'ocproxy:YOUR_PASSWORD' \
     --connect-timeout 8 --max-time 20 -sS \
     https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(ip|loc|colo)='
```

Then register it locally:

```bash
opencode-ip-rotation proxies add \
  'http://ocproxy:YOUR_PASSWORD@SERVER_IP:PROXY_PORT'

opencode-ip-rotation mode proxy-pool
opencode-ip-rotation probe
opencode-ip-rotation rotate
opencode-ip-rotation probe
```

Useful checks:

```bash
opencode-ip-rotation proxies list          # credentials are masked
opencode-ip-rotation status
opencode-ip-rotation logs
```

Security notes:

- Never commit proxy URLs or passwords. Keep `*.txt` and local env files out of
  git (this repo's `.gitignore` ignores all `*.txt` files).
- Do not expose Tinyproxy without `BasicAuth` and an `Allow` IP/CIDR list.
- Rotate the proxy password if a server or config file is shared.
- Tinyproxy's config is written with mode `600` because it contains the
  password.

## Files installed and removed

All paths are user-local; no `sudo` and no system files.

Created by `install`:

- `~/.local/bin/opencode` — managed wrapper
- `~/.local/bin/opencode-ip-rotation` — symlink to this folder's script
- `~/.local/share/opencode-ip-rotation/rotator.py` — local proxy + config helper
- `~/.local/share/opencode-ip-rotation/opencode` — only if no OpenCode was found and the official npm Linux build was downloaded as fallback
- `~/.config/opencode-ip-rotation/config.json` — settings + proxy pool (mode `600`)
- `~/.config/opencode-ip-rotation/env` — wrapper environment (mode `600`)
- `~/.local/state/opencode-ip-rotation/` — `rotator.pid`, `rotator.log`, `created-dirs`; plus `backup/opencode` and `backup/opencode.mode` only if a pre-existing `~/.local/bin/opencode` was replaced

Modified / restored:

- If `~/.local/bin/opencode` already existed, it is backed up to `~/.local/state/opencode-ip-rotation/backup/opencode` and restored on uninstall with its original mode. Everything else is created fresh.

Never modified:

- `/usr/bin/opencode`, `/usr/lib/opencode`, `~/.config/opencode/opencode.json`, `~/.config/opencode/cli.json`, `~/.local/share/opencode`, and running OpenCode sessions/background service.

`uninstall` snapshots every existing managed path before removal, stops the daemon, removes the wrapper/symlink/directories, restores a backed-up wrapper if present, removes empty parent directories only when the installer recorded creating them, and prints the exact `removed:` / `restored:` / `kept:` paths. The manager script folder itself is kept.

Uninstall:

```bash
opencode-ip-rotation uninstall
# or non-interactive:
"$HOME/OpenCode IP Rotation/opencode-ip-rotation.sh" uninstall --yes
```

## Requirements

- Linux (tested on Arch/Omarchy, x86_64)
- `bash`, `python3` (stdlib only), `curl`
- An existing OpenCode CLI on `PATH` (or allow install to download the official Linux npm tarball; SRI integrity is verified)
- Optional: Tor (`tor` service on `127.0.0.1:9050`) for `tor` mode

## Testing performed

All destructive tests used temporary `HOME`/XDG directories; the real user setup was left installed in `direct` mode.

- **Fresh install + uninstall**: created files/dirs and removed them cleanly; zero leftovers from this setup in an isolated HOME, including parent directories created by install; second uninstall reports nothing installed.
- **Proxy pool**: two local HTTP CONNECT test proxies; `probe` routed via #1, `rotate` switched to #2, second `probe` and real OpenCode requests hit #2; killing the active proxy triggered automatic failover, marked it burnt, switched back to the live proxy, and `clear-burnt` / `clear-history` worked.
- **Proactive rotation**: `proactive_rotate_every=1` rotated on the next request; request counters and history updated.
- **Tor / SOCKS5**: test SOCKS5 server requiring username/password confirmed unique isolated credentials before and after rotation and successful probes; real Tor is not installed here, so the real Tor daemon was not exercised.
- **Direct mode**: probe worked with Happy-Eyeballs IPv4/IPv6 connection handling; literal-IP and hostname targets worked; plain HTTP and HTTPS CONNECT worked.
- **Real OpenCode integration**: with the installed wrapper in `proxy-pool` mode, `opencode run` traffic to `api.apinex.bond:443` was observed on proxy A, then on proxy B after `rotate` (provider returned its own billing message; network routing was verified via proxy logs and rotator logs). Config was then reset to `direct` with an empty proxy pool.
- **Wrapper behavior**: verified `--standalone` injection for TUI/run/mini/api/session, exclusion for service/management commands, proxy env variables, lazy daemon start, and direct/disabled passthrough.
- **Backup/restore**: pre-existing wrapper files with modes `750` and `644` were restored byte-for-byte with original permissions; `~/.config/opencode` stayed unchanged.
- **Port collision**: default port pair is `38471/38472`; install auto-picks the next free pair when occupied (verified against a busy port), and `set listen_port` rejects busy/invalid pairs.
- **UX**: interactive main menu, configure flow, maintenance submenu, and `--yes` install/uninstall flows tested.
- **TUI slash command**: `/switch-proxy` verified inside a standalone OpenCode TUI; it rotated the active proxy, updated rotation history with reason `slash /switch-proxy`, and displayed the success toast without sending a model prompt.
- **TUI quota command**: `/quota` verified inside a standalone OpenCode TUI; it opened the usage dialog showing the quota window and per-entry tokens. CLI `quota` matched the `/quota` control endpoint, with a real model request's tokens attributed to the active proxy.
- **Device entry in pool**: `direct://` verified in a mixed 3-entry pool; probes cycled through both server proxies and the device's own ISP IP, then back to the first proxy. Quota-exhaustion handling treats `direct://` like any other pool entry.
- **Usage view**: `quota` verified against the live rotator; a routed request incremented the active entry's daily count, and rotation moved the `active` marker to the next entry.
- **Proxy nicknames**: setting names via `proxies name` (and `NAME=URL` input parsing in a temp config) updated pool lists, status, probe output, quota entries, rotation history, and TUI `/quota` + `/switch-proxy` toasts; clearing a name restored the masked address fallback.

## Notes and limits

- Rotation requires at least one real upstream (a working proxy in the pool, or Tor). With no upstream configured the default `direct` mode does not change your IP.
- The control API and proxy are unauthenticated loopback-only services; intended for a single-user desktop. Do not expose them to a network.
- OpenCode's pre-existing background service (if running) is not restarted or modified. The wrapper forces a private standalone server for commands that support `--standalone`; `serve` receives the proxy environment directly. Already-running OpenCode processes keep their old network path until restarted through the wrapper.
- Local providers such as `http://127.0.0.1:31415` bypass the proxy through `NO_PROXY`.
- `probe` uses `https://www.cloudflare.com/cdn-cgi/trace` by default; change it with `set probe_url <url>`.
