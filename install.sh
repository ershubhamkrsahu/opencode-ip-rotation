#!/usr/bin/env bash
set -euo pipefail

REPO_URL="https://github.com/ershubhamkrsahu/opencode-ip-rotation.git"
RAW_BASE="https://raw.githubusercontent.com/ershubhamkrsahu/opencode-ip-rotation/main"
DEFAULT_REPO_DIR="${HOME}/.local/share/opencode-ip-rotation-repo"
BIN_DIR="${HOME}/.local/bin"

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]] && [[ -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

if [[ -n "${SCRIPT_DIR}" ]] && [[ -f "${SCRIPT_DIR}/opencode-ip-rotation.sh" ]]; then
  REPO_DIR="${SCRIPT_DIR}"
else
  REPO_DIR="${DEFAULT_REPO_DIR}"
  if command -v git >/dev/null 2>&1; then
    if [[ -d "${REPO_DIR}/.git" ]]; then
      echo "Updating ${REPO_DIR}..."
      git -C "${REPO_DIR}" pull --ff-only origin main >/dev/null 2>&1 || true
    else
      echo "Cloning opencode-ip-rotation into ${REPO_DIR}..."
      mkdir -p "$(dirname "${REPO_DIR}")"
      git clone --depth 1 "${REPO_URL}" "${REPO_DIR}"
    fi
  else
    echo "Downloading opencode-ip-rotation into ${REPO_DIR}..."
    mkdir -p "${REPO_DIR}/switch-proxy"
    curl -fsSL "${RAW_BASE}/opencode-ip-rotation.sh" -o "${REPO_DIR}/opencode-ip-rotation.sh"
    curl -fsSL "${RAW_BASE}/install-switch-proxy.sh" -o "${REPO_DIR}/install-switch-proxy.sh"
    curl -fsSL "${RAW_BASE}/switch-proxy/tui.js" -o "${REPO_DIR}/switch-proxy/tui.js"
  fi
fi

chmod +x "${REPO_DIR}/opencode-ip-rotation.sh" "${REPO_DIR}/install-switch-proxy.sh"

"${REPO_DIR}/opencode-ip-rotation.sh" install --yes
"${REPO_DIR}/install-switch-proxy.sh"

case ":${PATH}:" in
  *":${BIN_DIR}:"*) ;;
  *)
    LINE='export PATH="$HOME/.local/bin:$PATH"'
    UPDATED=0
    for rc in "${HOME}/.zshrc" "${HOME}/.bashrc" "${HOME}/.zprofile" "${HOME}/.bash_profile"; do
      if [[ -f "${rc}" ]] && ! grep -qF '.local/bin' "${rc}"; then
        printf '\n# Added by opencode-ip-rotation\n%s\n' "${LINE}" >> "${rc}"
        echo "Added ${BIN_DIR} to ${rc}"
        UPDATED=1
      fi
    done
    if [[ "${UPDATED}" -eq 0 ]]; then
      TARGET_RC="${HOME}/.zshrc"
      [[ "$(basename "${SHELL:-bash}")" == "bash" ]] && TARGET_RC="${HOME}/.bashrc"
      printf '\n# Added by opencode-ip-rotation\n%s\n' "${LINE}" >> "${TARGET_RC}"
      echo "Created/updated ${TARGET_RC} with ${BIN_DIR} in PATH."
    fi
    ;;
esac

echo ""
echo "Done! Open a new terminal (or run 'hash -r'), then run:"
echo "  opencode-ip-rotation configure   # set proxies & mode"
echo "  opencode                         # run OpenCode through rotator"
