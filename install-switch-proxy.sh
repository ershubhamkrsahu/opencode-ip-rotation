#!/usr/bin/env bash
# install-switch-proxy.sh
# Install/uninstall the /switch-proxy slash command for the OpenCode TUI.
# This is a user-local TUI plugin that calls the local OpenCode IP Rotation
# control API (127.0.0.1) to rotate to the next upstream proxy.
#
# Usage:
#   ./install-switch-proxy.sh              install / update
#   ./install-switch-proxy.sh --uninstall  remove plugin + cli.json entry

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="${OPENCODE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
PLUGIN_SRC="$SCRIPT_DIR/switch-proxy/tui.js"
PLUGIN_DIR="$CONFIG_DIR/switch-proxy"
PLUGIN_DST="$PLUGIN_DIR/tui.js"
CLI_JSON="$CONFIG_DIR/cli.json"
ENTRY="./switch-proxy"

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

if [ "${1:-}" = "--uninstall" ]; then
    rm -f "$PLUGIN_DST"
    rmdir "$PLUGIN_DIR" 2>/dev/null || true
    if [ -f "$CLI_JSON" ]; then
        python3 - "$CLI_JSON" "$ENTRY" <<'PY'
import json, os, sys
path, entry = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    data = json.load(f)
plugins = data.get("plugins")
if isinstance(plugins, list) and entry in plugins:
    data["plugins"] = [p for p in plugins if p != entry]
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.chmod(tmp, os.stat(path).st_mode & 0o777)
    os.replace(tmp, path)
    print("Removed %s from %s" % (entry, path))
else:
    print("%s not present in %s" % (entry, path))
PY
    fi
    echo "Uninstalled /switch-proxy and /quota (reload/restart the OpenCode TUI)."
    exit 0
fi

[ -f "$PLUGIN_SRC" ] || { echo "Missing plugin source: $PLUGIN_SRC" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required to update cli.json" >&2; exit 1; }

mkdir -p "$PLUGIN_DIR"
install -m 644 "$PLUGIN_SRC" "$PLUGIN_DST"

python3 - "$CLI_JSON" "$ENTRY" <<'PY'
import json, os, sys
path, entry = sys.argv[1], sys.argv[2]
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
else:
    data = {"$schema": "https://opencode.ai/v2/cli.json"}
plugins = data.setdefault("plugins", [])
if not isinstance(plugins, list):
    raise SystemExit("cli.json: plugins must be a list")
if entry not in plugins:
    plugins.append(entry)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.chmod(tmp, os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o600)
    os.replace(tmp, path)
    print("Added %s to %s" % (entry, path))
else:
    print("%s already present in %s" % (entry, path))
PY

echo "Installed /switch-proxy and /quota at $PLUGIN_DST"
echo "In OpenCode, type /switch-proxy to rotate to the next proxy, or /quota to see per-proxy usage."
echo "If the commands are not listed yet, run /reload in OpenCode or restart the TUI."
