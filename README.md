<div align="center">

# 🌐 OpenCode IP Rotation

**Lightweight, terminal-only egress / IP rotation, quota failover & per-proxy usage tracker for OpenCode CLI**

[![Version](https://img.shields.io/badge/version-v1.1.0-38bdf8?style=for-the-badge)](https://github.com/ershubhamkrsahu/opencode-ip-rotation/releases/tag/v1.1.0)
[![Platforms](https://img.shields.io/badge/platforms-Linux%20%7C%20macOS%20%7C%20Windows-818cf8?style=for-the-badge)](docs/INSTALL.md)
[![Python](https://img.shields.io/badge/python-stdlib%20only-22d3ee?style=for-the-badge&logo=python&logoColor=white)](docs/ARCHITECTURE.md)
[![Protocols](https://img.shields.io/badge/proxies-HTTP%20%7C%20SOCKS5%20%7C%20Tor-a855f7?style=for-the-badge)](docs/USAGE.md)
[![License: MIT](https://img.shields.io/badge/license-MIT-4ade80?style=for-the-badge)](LICENSE)

Built for terminal OpenCode CLI — zero Electron, zero npm dependencies, and zero desktop-wide proxy leaks.

</div>

---

## Preview

<p align="center">
  <img src="assets/hero-banner.jpg" alt="Endless Daily AI Coding — App-Scoped Proxy Rotation for OpenCode CLI" width="100%" />
</p>

<p align="center">
  <img src="assets/tui-switch-preview.png" alt="OpenCode TUI /switch-proxy dialog and toast" width="100%" />
</p>

<p align="center">
  <img src="assets/quota-preview.png" alt="opencode-ip-rotation quota table and probe" width="100%" />
</p>

---

## Highlights

- **App-Scoped Wrapper** — Applies proxy settings only to `opencode` processes; desktop traffic stays untouched.
- **Python Stdlib Rotating Daemon (`rotator.py`)** — Local HTTP/CONNECT proxy (`127.0.0.1:38471`) + JSON control API (`127.0.0.1:38472`) supporting `HTTP(S)`, `SOCKS5`/`5h`, `SOCKS4`, `Tor`, and `direct://`.
- **Auto-Failover & Quota Retry** — Benches dead proxies automatically and retries `opencode run` / `mini` on the next IP when rate/quota limits hit.
- **In-TUI Slash Commands** — `/switch-proxy` (interactive proxy selector), `/quota` (per-proxy token breakdown), and `/proxy-mode` (`direct` / `proxy-pool`).
- **Cross-Platform** — Works on **Linux**, **macOS**, and **Windows**.

---

## One-Command Install

**Linux / macOS:**
```bash
curl -fsSL https://raw.githubusercontent.com/ershubhamkrsahu/opencode-ip-rotation/main/install.sh | bash
```

**Windows (PowerShell):**
```powershell
irm https://raw.githubusercontent.com/ershubhamkrsahu/opencode-ip-rotation/main/install.ps1 | iex
```

Or double-click **`install.command`** (macOS) / **`install.cmd`** (Windows) from a cloned repo.

---

## Quick Start

```bash
# Add upstream proxies (with optional nicknames)
opencode-ip-rotation proxies add \
  'Server-EU-1=http://USER:PASS@HOST_A:8888' \
  'Server-AP-2=http://USER:PASS@HOST_B:8888' \
  'Home=direct://'

opencode-ip-rotation mode proxy-pool
opencode-ip-rotation probe
opencode
```

---

## Documentation

| Guide | Covers |
| --- | --- |
| [**Installation**](docs/INSTALL.md) | 1-line remote & 1-click local installers (Linux/macOS/Windows), TUI plugin, uninstall & exact file map |
| [**Usage & TUI Commands**](docs/USAGE.md) | CLI commands, modes, proxy nicknames, auto-failover on limits, `/switch-proxy`, `/quota`, `/proxy-mode` |
| [**Self-Hosted Proxies (VPS)**](docs/SELF_HOSTED_PROXIES.md) | `setup-tinyproxy.sh` setup, firewall/NAT rules, curl verification, security notes |
| [**Architecture & Testing**](docs/ARCHITECTURE.md) | Wrapper, `rotator.py` daemon, segment-based token accounting, Arcode comparison, test matrix |

---

## License

[MIT](LICENSE)
