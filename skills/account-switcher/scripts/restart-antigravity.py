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


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--exe-path", "-ExePath", default="")
    parser.add_argument("--last-login-email", "-LastLoginEmail", default="")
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

    time.sleep(0.5)

    # Ensure pin-tab and lastLoginUsername survive shutdown writes
    pin_script = Path(__file__).resolve().parent / "pin-tab.py"
    if pin_script.exists():
        try:
            subprocess.run([sys.executable, str(pin_script)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        except Exception:
            pass

    app_storage_path = Path.home() / ".config" / "Antigravity" / "app_storage.json"
    if args.last_login_email.strip() and app_storage_path.exists():
        try:
            storage = json.loads(app_storage_path.read_text(encoding="utf-8-sig"))
            storage["agy.onboarding.lastLoginUsername"] = args.last_login_email.strip()
            tmp_path = app_storage_path.with_suffix(".json.tmp")
            tmp_path.write_text(json.dumps(storage, indent=2), encoding="utf-8")
            tmp_path.replace(app_storage_path)
        except Exception:
            pass

    # Relaunch Antigravity detached (preserve CDP flag for Obsidian Prism)
    launch_cmd = [resolved_exe, cdp_flag] if cdp_flag else [resolved_exe]
    subprocess.Popen(
        launch_cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
