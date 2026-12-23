# Installation Guide

Supports **Linux**, **macOS**, and **Windows**.

## Requirements

- **Python 3.10+** (stdlib only; `sqlite3` module for token usage attribution)
- **Existing OpenCode CLI** on `PATH` (or allow install to download the official npm build with SRI verification)
- **Linux / macOS:** `bash`, `curl`
- **Optional:** Tor (`127.0.0.1:9050`) for `tor` mode; Node.js only if syntax-checking `switch-proxy/tui.js`

---

## 1. One-Command Remote Install (No Clone Required)

### Linux / macOS
```bash
curl -fsSL https://raw.githubusercontent.com/ershubhamkrsahu/opencode-ip-rotation/main/install.sh | bash
```

### Windows (PowerShell)
```powershell
irm https://raw.githubusercontent.com/ershubhamkrsahu/opencode-ip-rotation/main/install.ps1 | iex
```

---

## 2. One-Click / Local Install (From Cloned Repo)

```bash
git clone https://github.com/ershubhamkrsahu/opencode-ip-rotation.git
cd opencode-ip-rotation
```

- **Linux:** `./install.sh` (or `./opencode-ip-rotation.sh install` + `./install-switch-proxy.sh`)
- **macOS:** double-click **`install.command`** in Finder (or run `./install.sh`)
- **Windows:** double-click **`install.cmd`** in File Explorer (or run `.\install.ps1`)

Open a new terminal once after installing.

---

## 3. TUI Plugin Only (Linux / macOS)

Install or update `/switch-proxy`, `/quota`, and `/proxy-mode`:

```bash
./install-switch-proxy.sh
./install-switch-proxy.sh --uninstall
```

This copies `switch-proxy/tui.js` to `~/.config/opencode/switch-proxy/tui.js` and adds `./switch-proxy` to `plugins` in `~/.config/opencode/cli.json` (preserving all other settings). If commands do not appear immediately, run `/reload` in OpenCode or restart the TUI.

---

## 4. Files Installed & Uninstall

All paths are user-local; no `sudo` and no system files.

### Linux / macOS
- `~/.local/bin/opencode` — managed wrapper (backs up any pre-existing file to `~/.local/state/opencode-ip-rotation/backup/opencode`)
- `~/.local/bin/opencode-ip-rotation` — symlink to `opencode-ip-rotation.sh`
- `~/.local/share/opencode-ip-rotation/rotator.py` — local proxy daemon + config CLI
- `~/.config/opencode-ip-rotation/config.json` & `env` (mode `600`)
- `~/.local/state/opencode-ip-rotation/` — `rotator.pid`, `rotator.log`, `segments.json`, `created-dirs`, `sessions/`

### Windows
- `%LOCALAPPDATA%\opencode-ip-rotation\bin\{opencode,opencode-ip-rotation}.cmd`
- `%USERPROFILE%\.local\share\opencode-ip-rotation\rotator.py`
- `%USERPROFILE%\.config\opencode-ip-rotation\{config.json,env}`
- `%USERPROFILE%\.local\state\opencode-ip-rotation\`

### Uninstall

**Linux / macOS:**
```bash
opencode-ip-rotation uninstall
# or non-interactive:
./opencode-ip-rotation.sh uninstall --yes
```

**Windows:**
```powershell
opencode-ip-rotation uninstall
```

`uninstall` stops the daemon, removes managed wrappers/runtime/config/state, and on Linux/macOS restores any backed-up `opencode` file with its original permissions.
