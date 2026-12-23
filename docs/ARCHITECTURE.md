# Architecture & Testing

## How It Works

1. **Wrapper** (`~/.local/bin/opencode` on Linux/macOS, `opencode.cmd` -> `opencode_ip_rotation.py` on Windows)
   - Shadows the system OpenCode binary.
   - In `direct` mode (or when disabled), runs the real OpenCode unchanged.
   - In rotating modes, tracks active sessions, lazily starts `rotator.py daemon`, exports `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` (and lowercase variants) pointing at `127.0.0.1:38471`, keeps localhost/loopback in `NO_PROXY`, injects `--standalone` where supported so traffic does not escape through a pre-existing background service, and stops the daemon when the last session exits.
2. **Rotating Proxy Daemon (`rotator.py`)**
   - Pure Python stdlib HTTP/CONNECT proxy on `127.0.0.1:38471` with Happy-Eyeballs-style parallel IPv4/IPv6 connection attempts.
   - Loopback JSON control API on `127.0.0.1:38472`: `/status`, `/quota`, `/health`, `/rotate`, `/select`, `/probe`, `/quota-exhausted` (`/mark-exhausted`), `/clear-burnt`, `/clear-history`, `/stop`.
3. **Per-Proxy Token Attribution**
   - Reads assistant token fields (`input`, `output`, `reasoning`, `cache_read`, `cache_write`) from OpenCode's local SQLite DB (`opencode.db`) for the current UTC day.
   - Attributes tokens to whichever pool entry was active at each message's timestamp using rotation segments persisted in `segments.json` (mode `600`, labels only, no credentials).
4. **TUI Plugin (`switch-proxy/tui.js`)**
   - Registers `/switch-proxy`, `/quota`, and `/proxy-mode` in OpenCode TUI.

---

## Comparison with Arcode (`e2sy/arcode-opensource`)

| Arcode | OpenCode IP Rotation |
| --- | --- |
| Electron desktop app bundling a rebranded OpenCode engine | Wraps already-installed OpenCode CLI via `HTTP(S)_PROXY` env |
| Managed WARP / WireGuard / SSH / Cloudflare-worker providers | `direct` / `proxy-pool` / `tor` + any HTTP(S)/SOCKS upstream |
| Auto-failover, proactive rotation, cooldown, probe, rotate | Included natively + quota-exhausted failover & per-proxy token usage |
| Auto-harvest free public proxies | Intentionally omitted (untrusted upstreams) |
| Electron UI, desktop entry, themes, updater | Intentionally omitted; optional lightweight TUI plugin |

---

## Testing Notes

### Automated Unit Tests (Cross-Platform Wrapper & Config)
```bash
python3 -m unittest -v test_opencode_ip_rotation.py
```

### Linux Integration Tests Performed
- Fresh install + exact-tracked uninstall with isolated `HOME` (zero leftovers; backup & mode restoration verified for `750` and `644`).
- Multi-proxy `proxy-pool` rotation, proactive rotation (`proactive_rotate_every=1`), burnt proxy failover, and quota-exhaustion failover + cooldown.
- SOCKS5/Tor stream-isolated credential rotation and Happy-Eyeballs IPv4/IPv6 direct probes.
- Real `opencode run` traffic verified on active upstreams before and after rotation.
- Port collision auto-selection (`38471/38472` -> next free pair) and TUI `/switch-proxy` + `/quota` + `direct://` pool entries + proxy nicknames verified.
