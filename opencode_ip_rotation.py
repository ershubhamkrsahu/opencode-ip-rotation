#!/usr/bin/env python3
"""Cross-platform Python manager & wrapper for OpenCode IP Rotation (Windows/macOS/Linux)."""

from __future__ import annotations

import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

APP_NAME = "OpenCode IP Rotation"
VERSION = "1.1.0"

HOME_DIR = Path.home()
CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME") or (HOME_DIR / ".config")) / "opencode-ip-rotation"
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME") or (HOME_DIR / ".local" / "state")) / "opencode-ip-rotation"
LIB_DIR = Path(os.environ.get("XDG_DATA_HOME") or (HOME_DIR / ".local" / "share")) / "opencode-ip-rotation"
CONFIG_FILE = CONFIG_DIR / "config.json"
ENV_FILE = CONFIG_DIR / "env"
ROTATOR_PY = LIB_DIR / "rotator.py"
PID_FILE = STATE_DIR / "rotator.pid"
LOG_FILE = STATE_DIR / "rotator.log"


def get_bin_dir() -> Path:
    if os.name == "nt":
        local_app = os.environ.get("LOCALAPPDATA")
        if local_app:
            return Path(local_app) / "opencode-ip-rotation" / "bin"
    return HOME_DIR / ".local" / "bin"


def extract_rotator_source(sh_path: Path) -> str:
    """Extract embedded rotator.py from opencode-ip-rotation.sh (single source of truth)."""
    text = sh_path.read_text(encoding="utf-8")
    start_marker = "cat > \"$ROTATOR_PY\" <<'PYCODE'\n"
    end_marker = "\nPYCODE\n"
    start = text.find(start_marker)
    if start == -1:
        raise RuntimeError(f"Could not find embedded rotator.py in {sh_path}")
    start += len(start_marker)
    end = text.find(end_marker, start)
    if end == -1:
        raise RuntimeError(f"Could not find PYCODE terminator in {sh_path}")
    return text[start:end] + "\n"


def ensure_rotator_installed() -> Path:
    if ROTATOR_PY.exists():
        return ROTATOR_PY
    sh_path = Path(__file__).resolve().parent / "opencode-ip-rotation.sh"
    if not sh_path.exists():
        raise FileNotFoundError(f"Missing {ROTATOR_PY} and {sh_path}. Re-run install.")
    LIB_DIR.mkdir(parents=True, exist_ok=True)
    ROTATOR_PY.write_text(extract_rotator_source(sh_path), encoding="utf-8")
    return ROTATOR_PY


def run_rotator_cmd(*args: str, capture: bool = False) -> subprocess.CompletedProcess[str]:
    rot = ensure_rotator_installed()
    return subprocess.run(
        [sys.executable, str(rot), *args],
        text=True,
        capture_output=capture,
        check=False,
    )


def load_cfg() -> dict[str, Any]:
    if not CONFIG_FILE.exists():
        return {}
    return json.loads(CONFIG_FILE.read_text(encoding="utf-8"))


def config_port() -> int:
    try:
        return int(load_cfg().get("listen_port") or 38471)
    except Exception:
        return 38471


def control_url(path: str) -> str:
    return f"http://127.0.0.1:{config_port() + 1}{path}"


def control_req(path: str, method: str = "GET", body: dict[str, Any] | None = None, timeout: float = 5.0) -> dict[str, Any]:
    data = json.dumps(body or {}).encode("utf-8") if method == "POST" else None
    headers = {"Content-Type": "application/json"} if method == "POST" else {}
    req = urllib.request.Request(control_url(path), data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8") or "{}")


def is_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    if os.name == "nt":
        try:
            import ctypes
            k32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
            handle = k32.OpenProcess(0x1000, False, pid)
            if not handle:
                return False
            try:
                code = ctypes.c_ulong()
                if k32.GetExitCodeProcess(handle, ctypes.byref(code)):
                    return code.value == 259
                return False
            finally:
                k32.CloseHandle(handle)
        except Exception:
            return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def daemon_pid() -> int | None:
    if not PID_FILE.exists():
        return None
    try:
        pid = int(PID_FILE.read_text(encoding="utf-8").strip())
    except Exception:
        return None
    return pid if is_pid_alive(pid) else None


def start_daemon(quiet: bool = False) -> bool:
    if daemon_pid() is not None:
        if not quiet:
            print(f"Rotator already running (pid {daemon_pid()})")
        return True
    ensure_rotator_installed()
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    log_f = LOG_FILE.open("a", encoding="utf-8")
    kwargs: dict[str, Any] = {
        "stdin": subprocess.DEVNULL,
        "stdout": log_f,
        "stderr": log_f,
    }
    if os.name == "nt":
        kwargs["creationflags"] = (
            getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
            | getattr(subprocess, "DETACHED_PROCESS", 0)
        )
    else:
        kwargs["start_new_session"] = True
    try:
        subprocess.Popen(
            [sys.executable, str(ROTATOR_PY), "daemon", "--config", str(CONFIG_FILE), "--state-dir", str(STATE_DIR)],
            **kwargs,
        )
    finally:
        log_f.close()

    for _ in range(40):
        pid = daemon_pid()
        if pid is not None:
            if not quiet:
                print(f"Rotator started (pid {pid}) on 127.0.0.1:{config_port()}")
            return True
        time.sleep(0.05)
    print(f"Rotator failed to start. Check {LOG_FILE}", file=sys.stderr)
    return False


def stop_daemon(quiet: bool = False) -> None:
    pid = daemon_pid()
    if pid is None:
        PID_FILE.unlink(missing_ok=True)
        return
    try:
        control_req("/stop", method="POST", timeout=2.0)
    except Exception:
        pass
    for _ in range(20):
        if not is_pid_alive(pid):
            break
        time.sleep(0.05)
    if is_pid_alive(pid):
        try:
            os.kill(pid, signal.SIGTERM)
        except Exception:
            pass
    PID_FILE.unlink(missing_ok=True)
    if not quiet:
        print(f"Rotator stopped (pid {pid})")


def find_real_opencode() -> str | None:
    cfg = load_cfg()
    saved = str(cfg.get("opencode_bin") or "")
    bin_dir_norm = os.path.normcase(os.path.realpath(get_bin_dir()))
    if saved and Path(saved).exists():
        if os.path.normcase(os.path.realpath(Path(saved).parent)) != bin_dir_norm:
            return saved
    for d in os.environ.get("PATH", "").split(os.pathsep):
        if not d:
            continue
        if os.path.normcase(os.path.realpath(d)) == bin_dir_norm:
            continue
        found = shutil.which("opencode", path=d)
        if found and os.path.normcase(os.path.realpath(Path(found).parent)) != bin_dir_norm:
            return found
    return None


def write_windows_shims(bin_dir: Path) -> None:
    bin_dir.mkdir(parents=True, exist_ok=True)
    self_py = str(Path(__file__).resolve())
    py = sys.executable or "python"
    (bin_dir / "opencode-ip-rotation.cmd").write_text(
        f'@echo off\r\n"{py}" "{self_py}" %*\r\n',
        encoding="ascii",
    )
    (bin_dir / "opencode.cmd").write_text(
        f'@echo off\r\nsetlocal\r\nset OIPR_AS_OPENCODE=1\r\n"{py}" "{self_py}" %*\r\n',
        encoding="ascii",
    )


def render_env() -> None:
    run_rotator_cmd(
        "config",
        "render-env",
        str(CONFIG_FILE),
        str(ENV_FILE),
        str(PID_FILE),
        str(LOG_FILE),
        str(LIB_DIR),
        str(STATE_DIR),
        str(CONFIG_FILE),
    )


def cmd_install() -> int:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    LIB_DIR.mkdir(parents=True, exist_ok=True)
    ensure_rotator_installed()

    real = find_real_opencode()
    if not real:
        print("No OpenCode binary found on PATH; downloading official build...")
        dest = LIB_DIR / ("opencode.exe" if os.name == "nt" else "opencode")
        res = run_rotator_cmd("install-opencode", str(dest), capture=True)
        if res.returncode != 0:
            print(res.stderr or "Failed to download OpenCode.", file=sys.stderr)
            return res.returncode or 1
        real = str(dest)
        print(f"Installed OpenCode {res.stdout.strip()} at {real}")

    run_rotator_cmd("config", "init-config", str(CONFIG_FILE), real)
    render_env()
    bin_dir = get_bin_dir()
    if os.name == "nt":
        write_windows_shims(bin_dir)

    print(f"{APP_NAME} installed:")
    print(f"  OpenCode: {real}")
    print(f"  Bin dir:  {bin_dir}")
    print(f"  Runtime:  {ROTATOR_PY}")
    print(f"  Config:   {CONFIG_FILE}")
    return 0


def cmd_uninstall() -> int:
    stop_daemon(quiet=True)
    bin_dir = get_bin_dir()
    for name in ("opencode.cmd", "opencode-ip-rotation.cmd"):
        (bin_dir / name).unlink(missing_ok=True)
    for d in (LIB_DIR, CONFIG_DIR, STATE_DIR):
        if d.exists():
            shutil.rmtree(d, ignore_errors=True)
    print(f"{APP_NAME} uninstalled.")
    return 0


def run_as_opencode_wrapper(args: list[str]) -> int:
    cfg = load_cfg()
    real = find_real_opencode()
    if not real:
        print("opencode: real OpenCode binary missing; re-run install.", file=sys.stderr)
        return 127

    enabled = bool(cfg.get("enabled", True))
    mode = str(cfg.get("mode", "direct"))
    if not enabled or mode == "direct":
        return subprocess.run([real, *args], check=False).returncode

    sessions_dir = STATE_DIR / "sessions"
    sessions_dir.mkdir(parents=True, exist_ok=True)
    sess_file = sessions_dir / str(os.getpid())
    sess_file.write_text(f"{os.getpid()}\n", encoding="utf-8")

    try:
        if daemon_pid() is None:
            if not start_daemon(quiet=True):
                return subprocess.run([real, *args], check=False).returncode

        port = int(cfg.get("listen_port") or 38471)
        proxy_url = f"http://127.0.0.1:{port}"
        bypass = list(cfg.get("bypass_hosts") or ["localhost", "127.0.0.1", "::1"])
        no_proxy = ",".join(bypass)
        env = os.environ.copy()
        for k in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"):
            env[k] = proxy_url
        env["NO_PROXY"] = no_proxy
        env["no_proxy"] = no_proxy

        subcmd = args[0] if args else ""
        inject = not any(a == "--standalone" or a == "--server" or a.startswith("--server=") for a in args)
        if subcmd in (
            "upgrade", "update", "uninstall", "acp", "debug", "auth", "mcp",
            "plugin", "models", "stats", "serve", "service", "reload", "machine", "pair", "help",
        ):
            inject = False
        run_args = list(args)
        if inject:
            help_res = subprocess.run([real, "--help"], capture_output=True, text=True, check=False)
            if "--standalone" in (help_res.stdout + help_res.stderr):
                run_args = ["--standalone", *run_args]

        auto_retry = bool(cfg.get("auto_rotate_on_limit", True)) and mode == "proxy-pool" and subcmd in ("run", "mini")
        if not auto_retry:
            return subprocess.run([real, *run_args], env=env, check=False).returncode

        for attempt in range(1, 11):
            proc = subprocess.Popen(
                [real, *run_args],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
            )
            captured: list[str] = []
            assert proc.stdout is not None
            for line in proc.stdout:
                sys.stdout.write(line)
                sys.stdout.flush()
                captured.append(line)
            rc = proc.wait()
            if rc == 0:
                return 0
            combined = "".join(captured).lower()
            triggers = ("free usage limit", "usage limit reached", "quota exceeded", "insufficient_quota", "too many requests", "rate limit")
            if any(t in combined for t in triggers):
                try:
                    resp = control_req("/quota-exhausted", method="POST", body={"reason": "auto: token/usage limit"}, timeout=15.0)
                    if resp.get("ok"):
                        print(f"opencode: token/quota limit reached; switched proxy (retry {attempt}).", file=sys.stderr)
                        continue
                except Exception:
                    pass
                print("opencode: token/quota limit reached; no other available proxy.", file=sys.stderr)
                return rc
            return rc
        return 1
    finally:
        sess_file.unlink(missing_ok=True)
        alive = 0
        for p in sessions_dir.iterdir():
            if not p.name.isdigit():
                p.unlink(missing_ok=True)
                continue
            if is_pid_alive(int(p.name)):
                alive += 1
            else:
                p.unlink(missing_ok=True)
        if alive == 0:
            stop_daemon(quiet=True)


def print_help() -> None:
    print(f"""{APP_NAME} ({VERSION})

Usage: opencode-ip-rotation <command> [args...]

Commands:
  install            Install wrapper, runtime, and config
  uninstall          Remove wrapper, runtime, config, and state
  status             Show config and live daemon state
  start|stop|restart Manage the local proxy daemon
  probe|test         Test current egress IP through the rotator
  rotate             Rotate to the next available proxy
  quota              Show per-proxy token usage table
  mode <m>           Set mode: direct | proxy-pool | tor
  proxies <action>   list | add <NAME=URL...> | remove <n> | name <n> [label] | clear
  set <key> <val>    Update config key and apply
  clear-burnt        Reset burnt and quota-exhausted marks
  clear-history      Clear rotation history
  logs [n]           Show recent rotator logs
  launch [args...]   Run OpenCode through wrapper""")


def main(argv: list[str] | None = None) -> int:
    raw = sys.argv[1:] if argv is None else argv
    if os.environ.pop("OIPR_AS_OPENCODE", None) == "1" or (argv is None and Path(sys.argv[0]).stem.lower() == "opencode"):
        return run_as_opencode_wrapper(raw)

    cmd = raw[0] if raw else "status"
    rest = raw[1:]

    try:
        if cmd in ("-h", "--help", "help"):
            print_help()
            return 0
        if cmd in ("-V", "--version"):
            print(f"opencode-ip-rotation {VERSION}")
            return 0
        if cmd == "install":
            return cmd_install()
        if cmd == "uninstall":
            return cmd_uninstall()
        if cmd == "start":
            return 0 if start_daemon(quiet=False) else 1
        if cmd == "stop":
            stop_daemon(quiet=False)
            return 0
        if cmd == "restart":
            stop_daemon(quiet=True)
            return 0 if start_daemon(quiet=False) else 1
        if cmd == "mode":
            if len(rest) != 1:
                print("usage: opencode-ip-rotation mode <direct|proxy-pool|tor>", file=sys.stderr)
                return 2
            res = run_rotator_cmd("config", "set", str(CONFIG_FILE), "mode", rest[0])
            if res.returncode != 0:
                return res.returncode
            render_env()
            stop_daemon(quiet=True)
            if rest[0] != "direct":
                start_daemon(quiet=True)
            print(f"Mode set to {rest[0]}")
            return 0
        if cmd == "set":
            if len(rest) != 2:
                print("usage: opencode-ip-rotation set <key> <value>", file=sys.stderr)
                return 2
            res = run_rotator_cmd("config", "set", str(CONFIG_FILE), rest[0], rest[1])
            if res.returncode != 0:
                return res.returncode
            render_env()
            if daemon_pid() is not None:
                stop_daemon(quiet=True)
                start_daemon(quiet=True)
            print(f"Set {rest[0]} = {rest[1]}")
            return 0
        if cmd == "proxies":
            sub = rest[0] if rest else "list"
            srest = rest[1:]
            if sub == "list":
                return run_rotator_cmd("config", "list-proxies", str(CONFIG_FILE)).returncode
            if sub == "add":
                return run_rotator_cmd("config", "add-proxies", str(CONFIG_FILE), *srest).returncode
            if sub == "remove":
                return run_rotator_cmd("config", "remove-proxy", str(CONFIG_FILE), *srest).returncode
            if sub == "name":
                return run_rotator_cmd("config", "name-proxy", str(CONFIG_FILE), *srest).returncode
            if sub == "clear":
                return run_rotator_cmd("config", "clear-proxies", str(CONFIG_FILE)).returncode
            print("usage: opencode-ip-rotation proxies <list|add|remove|name|clear>", file=sys.stderr)
            return 2
        if cmd == "status":
            cfg = load_cfg()
            pid = daemon_pid()
            print(f"Mode:    {cfg.get('mode', 'unconfigured')}")
            print(f"Daemon:  {'running (pid ' + str(pid) + ')' if pid else 'stopped'}")
            print(f"Listen:  127.0.0.1:{config_port()} (proxy), 127.0.0.1:{config_port() + 1} (control)")
            if pid:
                try:
                    st = control_req("/status")
                    print(f"Active:  {st.get('active_proxy') or '-'}")
                except Exception:
                    pass
            return 0
        if cmd in ("probe", "test"):
            if daemon_pid() is None:
                start_daemon(quiet=True)
            res = control_req("/probe", method="POST", timeout=25.0)
            print(json.dumps(res, indent=2))
            return 0 if res.get("ok") else 1
        if cmd == "rotate":
            if daemon_pid() is None:
                start_daemon(quiet=True)
            res = control_req("/rotate", method="POST", body={"reason": "cli rotate"}, timeout=15.0)
            print(json.dumps(res, indent=2))
            return 0 if res.get("ok") else 1
        if cmd == "quota":
            if daemon_pid() is None:
                start_daemon(quiet=True)
            res = control_req("/quota", timeout=15.0)
            print(json.dumps(res, indent=2))
            return 0
        if cmd == "clear-burnt":
            res = control_req("/clear-burnt", method="POST", timeout=10.0)
            print(json.dumps(res, indent=2))
            return 0
        if cmd == "clear-history":
            res = control_req("/clear-history", method="POST", timeout=10.0)
            print(json.dumps(res, indent=2))
            return 0
        if cmd == "logs":
            n = int(rest[0]) if rest else 40
            if not LOG_FILE.exists():
                print("No logs yet.")
                return 0
            lines = LOG_FILE.read_text(encoding="utf-8", errors="replace").splitlines()
            print("\n".join(lines[-n:]))
            return 0
        if cmd == "launch":
            return run_as_opencode_wrapper(rest)

        print(f"Unknown command: {cmd}", file=sys.stderr)
        print_help()
        return 2
    except KeyboardInterrupt:
        print("\nCancelled.", file=sys.stderr)
        return 130
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
