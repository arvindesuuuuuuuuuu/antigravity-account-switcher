#!/usr/bin/env python3
"""Detached restart helper for Antigravity desktop application on Linux."""

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path


def list_procs():
    procs = []
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        try:
            cmdline_raw = (entry / "cmdline").read_bytes()
            args = [a.decode("utf-8", "replace") for a in cmdline_raw.split(b"\x00") if a]
            comm = (entry / "comm").read_text(encoding="utf-8", errors="replace").strip()
            exe = ""
            try:
                exe = os.readlink(entry / "exe")
            except OSError:
                pass
            procs.append({"pid": pid, "comm": comm, "exe": exe, "args": args})
        except OSError:
            continue
    return procs


def resolve_antigravity_exe(explicit_path: str = "", procs=None) -> tuple[str, str]:
    if explicit_path and Path(explicit_path).exists():
        return explicit_path, str(Path(explicit_path).parent)

    procs = procs if procs is not None else list_procs()
    install_root = ""
    for p in procs:
        args = p["args"]
        if not args:
            continue
        cmd0 = args[0]
        joined = " ".join(args)
        if ("antigravity" in Path(cmd0).name.lower() or "antigravity" in p["comm"].lower()) and "--type=" not in joined and "--import=" not in joined:
            exe_path = p["exe"] or cmd0
            if exe_path.startswith("/snap/antigravity/") and Path("/snap/bin/antigravity").exists():
                return "/snap/bin/antigravity", str(Path(exe_path).parent)
            if Path(exe_path).exists():
                return exe_path, str(Path(exe_path).parent)

    for candidate in ["/snap/bin/antigravity", shutil.which("antigravity") or ""]:
        if candidate and Path(candidate).exists():
            return candidate, str(Path(candidate).parent)
    return "", install_root


def find_target_pids(procs, install_root: str):
    agy_pids = []
    ls_pids = []
    self_pid = os.getpid()
    for p in procs:
        if p["pid"] == self_pid:
            continue
        args = p["args"]
        joined = " ".join(args)
        exe = p["exe"]
        cmd0 = args[0] if args else ""
        if p["comm"] == "antigravity" or Path(cmd0).name == "antigravity" or (exe and Path(exe).name == "antigravity"):
            agy_pids.append(p["pid"])
        elif p["comm"] == "language_server" or Path(cmd0).name == "language_server":
            if not install_root or exe.startswith(install_root) or cmd0.startswith(install_root) or "/antigravity/" in joined:
                ls_pids.append(p["pid"])
    return agy_pids, ls_pids


def pid_alive(pid: int) -> bool:
    return Path(f"/proc/{pid}").exists()


def resolve_cdp_relaunch_flag(procs) -> str:
    for p in procs:
        args = p.get("args") or []
        joined = " ".join(args)
        if ("antigravity" in Path(args[0]).name.lower() if args else False) or "antigravity" in p.get("comm", "").lower():
            if "--type=" in joined or "--import=" in joined:
                continue
            for a in args:
                if a.startswith("--remote-debugging-port="):
                    return a

    prism_dir = Path.home() / ".gemini" / "config" / "plugins" / "obsidian-prism"
    if prism_dir.exists():
        return "--remote-debugging-port=0"

    desktop_file = Path.home() / ".local" / "share" / "applications" / "antigravity_antigravity.desktop"
    if desktop_file.exists():
        try:
            text = desktop_file.read_text(encoding="utf-8", errors="ignore")
            if "--remote-debugging-port=" in text:
                return "--remote-debugging-port=0"
        except OSError:
            pass
    return ""


def build_clean_gui_env() -> dict:
    drop_exact = {
        "ELECTRON_RUN_AS_NODE",
        "NODE_OPTIONS",
        "NODE_PATH",
        "VSCODE_IPC_HOOK",
        "VSCODE_PID",
        "ANTIGRAVITY_LS_ADDRESS",
        "ANTIGRAVITY_CSRF_TOKEN",
        "GIO_LAUNCHED_DESKTOP_FILE",
        "GIO_LAUNCHED_DESKTOP_FILE_PID",
    }
    return {
        k: v
        for k, v in os.environ.items()
        if k not in drop_exact and not k.startswith("SNAP")
    }


def write_restart_log(line: str):
    try:
        log_path = Path.home() / ".gemini" / "config" / "account-switcher" / "restart.log"
        log_path.parent.mkdir(parents=True, exist_ok=True)
        if log_path.exists() and log_path.stat().st_size > 262144:
            log_path.write_text("", encoding="utf-8")
        ts = time.strftime("%Y-%m-%d %H:%M:%S")
        with log_path.open("a", encoding="utf-8") as fh:
            fh.write(f"[{ts}] {line}\n")
    except OSError:
        pass


def relaunch_antigravity(launch_cmd: list[str], clean_env: dict):
    systemd_run = shutil.which("systemd-run")
    if systemd_run:
        unit = f"antigravity-relaunch-{int(time.time() * 1000)}"
        sd_cmd = [systemd_run, "--user", "--no-block", "--collect", f"--unit={unit}"]
        for key in (
            "HOME",
            "PATH",
            "DISPLAY",
            "WAYLAND_DISPLAY",
            "XDG_RUNTIME_DIR",
            "DBUS_SESSION_BUS_ADDRESS",
            "XDG_CURRENT_DESKTOP",
            "XDG_SESSION_TYPE",
            "XDG_DATA_DIRS",
            "QT_IM_MODULE",
            "QT_IM_MODULES",
        ):
            val = clean_env.get(key)
            if val:
                sd_cmd.append(f"--setenv={key}={val}")
        sd_cmd.extend(launch_cmd)
        try:
            res = subprocess.run(
                sd_cmd,
                env=clean_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                check=False,
            )
            if res.returncode == 0:
                write_restart_log(f"launched via systemd-run unit={unit} cmd={' '.join(launch_cmd)}")
                return
            write_restart_log(f"systemd-run failed rc={res.returncode}: {(res.stderr or res.stdout).strip()}")
        except Exception as exc:
            write_restart_log(f"systemd-run exception: {exc}")

    subprocess.Popen(
        launch_cmd,
        env=clean_env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    write_restart_log(f"launched via Popen cmd={' '.join(launch_cmd)}")


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--exe-path", "-ExePath", default="")
    parser.add_argument("--last-login-email", "-LastLoginEmail", default="")
    parser.add_argument("--clear-last-login", "-ClearLastLogin", action="store_true")
    parser.add_argument("--delay-ms", "-DelayMs", type=int, default=700)
    parser.add_argument("--dry-run", "-DryRun", action="store_true")
    args, _ = parser.parse_known_args()

    procs = list_procs()
    resolved_exe, install_root = resolve_antigravity_exe(args.exe_path, procs)
    agy_pids, ls_pids = find_target_pids(procs, install_root)
    cdp_flag = resolve_cdp_relaunch_flag(procs)

    if args.dry_run:
        print(json.dumps({
            "dry_run": True,
            "exe_path": resolved_exe,
            "exe_exists": bool(resolved_exe and Path(resolved_exe).exists()),
            "install_root": install_root,
            "cdp_flag": cdp_flag,
            "clear_last_login": bool(args.clear_last_login),
            "antigravity_pids": agy_pids,
            "ls_pids": ls_pids,
        }, indent=2))
        return 0

    if not resolved_exe or not Path(resolved_exe).exists():
        print(json.dumps({
            "status": "error",
            "message": f"Antigravity executable not found at '{resolved_exe}'.",
        }))
        return 1

    if args.delay_ms > 0:
        time.sleep(args.delay_ms / 1000.0)

    # Graceful SIGTERM on main Antigravity windows (skip zygote/renderer if main terminates them, or signal all)
    for pid in agy_pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass

    waited = 0.0
    while waited < 3.5:
        if not any(pid_alive(pid) for pid in agy_pids):
            break
        time.sleep(0.25)
        waited += 0.25

    for pid in agy_pids + ls_pids:
        if pid_alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass

    reap_wait = 0.0
    while reap_wait < 1.0 and any(pid_alive(pid) for pid in agy_pids + ls_pids):
        time.sleep(0.1)
        reap_wait += 0.1

    time.sleep(0.4)

    # Ensure pin-tab and lastLoginUsername survive shutdown writes
    pin_script = Path(__file__).resolve().parent / "pin-tab.py"
    if pin_script.exists():
        try:
            subprocess.run([sys.executable, str(pin_script)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        except Exception:
            pass

    app_storage_path = Path.home() / ".config" / "Antigravity" / "app_storage.json"
    user_scope_path = Path.home() / ".config" / "antigravity" / "credential-user-scope"
    if args.clear_last_login:
        try:
            if user_scope_path.exists():
                user_scope_path.unlink(missing_ok=True)
        except OSError:
            pass
    if (args.last_login_email.strip() or args.clear_last_login) and app_storage_path.exists():
        try:
            storage = json.loads(app_storage_path.read_text(encoding="utf-8-sig"))
            storage["agy.onboarding.lastLoginUsername"] = "" if args.clear_last_login else args.last_login_email.strip()
            tmp_path = app_storage_path.with_suffix(".json.tmp")
            tmp_path.write_text(json.dumps(storage, indent=2), encoding="utf-8")
            tmp_path.replace(app_storage_path)
        except Exception:
            pass

    # Relaunch Antigravity detached outside the snap scope with scrubbed env
    launch_cmd = [resolved_exe, cdp_flag] if cdp_flag else [resolved_exe]
    clean_env = build_clean_gui_env()
    relaunch_antigravity(launch_cmd, clean_env)
    return 0


if __name__ == "__main__":
    sys.exit(main())
