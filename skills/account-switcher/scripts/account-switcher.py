#!/usr/bin/env python3
"""Antigravity Account Switcher - Linux Engine & CLI."""

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

import gi

gi.require_version("Secret", "1")
from gi.repository import Secret  # noqa: E402

CONFIG_DIR = Path.home() / ".gemini" / "config" / "account-switcher"
PROFILES_FILE = CONFIG_DIR / "profiles.json"
APP_STORAGE_PATH = Path.home() / ".config" / "Antigravity" / "app_storage.json"
USER_SCOPE_PATH = Path.home() / ".config" / "antigravity" / "credential-user-scope"
CLI_USAGE_PATH = Path.home() / ".gemini" / "antigravity-cli" / "reyadex-usage.json"

CRED_TARGET_UNIFIED = "gemini:antigravity-unified"
CRED_USER_UNIFIED = "antigravity-unified"
CRED_TARGET_LEGACY = "gemini:antigravity"
CRED_USER_LEGACY = "antigravity"
UNIFIED_SESSION_PATH = Path.home() / ".gemini" / "antigravity-unified-session"

CRED_TARGETS = (
    {
        "target": CRED_TARGET_UNIFIED,
        "service": "gemini",
        "username": CRED_USER_UNIFIED,
        "label": "Password for 'antigravity-unified' on 'gemini'",
    },
    {
        "target": CRED_TARGET_LEGACY,
        "service": "gemini",
        "username": CRED_USER_LEGACY,
        "label": "Password for 'antigravity' on 'gemini'",
    },
)

VALID_ACTIONS = {
    "active", "list", "save", "switch", "delete", "remove", "next",
    "export", "import", "quota", "usage", "sync-quotas", "reload",
    "restart", "set-plan", "prepare-signin", "pin-tab", "pin", "help",
}


def ensure_config_dir():
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)


def write_utf8_atomic(target_path: Path, content: str):
    target_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = target_path.with_name(target_path.name + ".tmp")
    tmp_path.write_text(content, encoding="utf-8")
    tmp_path.replace(target_path)


def _iter_matching_items(svc, username: str):
    for col in svc.get_collections():
        for item in col.get_items():
            attrs = item.get_attributes()
            if attrs.get("service") == "gemini" and attrs.get("username") == username:
                yield item


def read_secret_for_user(username: str) -> str | None:
    svc = Secret.Service.get_sync(Secret.ServiceFlags.LOAD_COLLECTIONS, None)
    for item in _iter_matching_items(svc, username):
        item.load_secret_sync(None)
        sec = item.get_secret()
        if sec is not None:
            txt = sec.get_text()
            if txt and txt.strip():
                return txt
    return None


def read_antigravity_credential() -> dict | None:
    for candidate in CRED_TARGETS:
        raw = read_secret_for_user(candidate["username"])
        if raw:
            return {
                "target": candidate["target"],
                "username": candidate["username"],
                "raw": raw,
            }
    return None


def read_secret() -> str | None:
    cred = read_antigravity_credential()
    return cred["raw"] if cred else None


def write_secret(blob: str, target_spec: dict | None = None) -> bool:
    spec = target_spec or CRED_TARGETS[1]
    svc = Secret.Service.get_sync(Secret.ServiceFlags.LOAD_COLLECTIONS, None)
    val = Secret.Value.new(blob, -1, "text/plain")
    for item in _iter_matching_items(svc, spec["username"]):
        return bool(item.set_secret_sync(val, None))

    default_col = Secret.Collection.for_alias_sync(svc, Secret.COLLECTION_DEFAULT, Secret.CollectionFlags.NONE, None)
    if default_col is None:
        cols = svc.get_collections()
        default_col = cols[0] if cols else None
    if default_col is None:
        return False

    created = Secret.Item.create_sync(
        default_col,
        None,
        {"service": spec["service"], "username": spec["username"]},
        spec["label"],
        val,
        Secret.ItemCreateFlags.REPLACE,
        None,
    )
    return created is not None


def delete_secret_for_user(username: str) -> bool:
    svc = Secret.Service.get_sync(Secret.ServiceFlags.LOAD_COLLECTIONS, None)
    deleted = False
    for item in _iter_matching_items(svc, username):
        if item.delete_sync(None):
            deleted = True
    return deleted


def delete_secret() -> bool:
    deleted = False
    for candidate in CRED_TARGETS:
        if delete_secret_for_user(candidate["username"]):
            deleted = True
    return deleted


def load_profiles_db() -> dict:
    if PROFILES_FILE.exists():
        try:
            data = json.loads(PROFILES_FILE.read_text(encoding="utf-8-sig"))
            if isinstance(data, dict):
                data.setdefault("version", 1)
                data.setdefault("active_profile", "")
                if not isinstance(data.get("profiles"), dict):
                    data["profiles"] = {}
                return data
        except Exception:
            pass
    return {"version": 1, "active_profile": "", "profiles": {}}


def save_profiles_db(db: dict):
    ensure_config_dir()
    write_utf8_atomic(PROFILES_FILE, json.dumps(db, indent=4))


def set_app_storage_login_username(email: str):
    if not APP_STORAGE_PATH.exists():
        return
    try:
        storage = json.loads(APP_STORAGE_PATH.read_text(encoding="utf-8-sig"))
        storage["agy.onboarding.lastLoginUsername"] = email
        write_utf8_atomic(APP_STORAGE_PATH, json.dumps(storage, indent=2))
    except Exception:
        pass


def fetch_google_userinfo(access_token: str, timeout: float = 3.0) -> dict | None:
    if not access_token:
        return None
    req = urllib.request.Request(
        "https://www.googleapis.com/oauth2/v2/userinfo",
        headers={"Authorization": f"Bearer {access_token}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


def parse_iso_dt(value: str) -> datetime | None:
    if not value:
        return None
    try:
        cleaned = value.replace("Z", "+00:00")
        dt = datetime.fromisoformat(cleaned)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except Exception:
        return None


def get_live_session() -> dict | None:
    cred = read_antigravity_credential()
    if not cred:
        return None
    raw = cred["raw"]
    try:
        parsed = json.loads(raw)
    except Exception:
        return None

    token = parsed.get("token") if isinstance(parsed.get("token"), dict) else {}
    email = parsed.get("id_token_email")
    if not email and token.get("access_token"):
        info = fetch_google_userinfo(token["access_token"], timeout=2.0)
        if info and info.get("email"):
            email = info["email"]

    expiry = token.get("expiry")
    expires_in = None
    is_expired = False
    exp_dt = parse_iso_dt(expiry) if expiry else None
    if exp_dt is not None:
        diff_sec = (exp_dt - datetime.now(timezone.utc)).total_seconds()
        expires_in = round(diff_sec / 60.0, 1)
        is_expired = diff_sec <= 0

    user_scope = None
    if USER_SCOPE_PATH.exists():
        try:
            user_scope = USER_SCOPE_PATH.read_text(encoding="utf-8-sig").strip()
        except Exception:
            pass

    return {
        "raw": raw,
        "parsed": parsed,
        "email": email,
        "auth_method": parsed.get("auth_method"),
        "writer_id": parsed.get("writer_id"),
        "expiry": expiry,
        "expires_in_minutes": expires_in,
        "is_expired": is_expired,
        "user_scope": user_scope,
        "credential_target": cred["target"],
        "credential_user": cred["username"],
    }


def call_ls_rpc(method: str, payload: dict, timeout: float = 5.0) -> dict | None:
    ls_addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "")
    csrf = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "")
    if not ls_addr or not csrf:
        return None
    url = f"http://{ls_addr}/exa.language_server_pb.LanguageServerService/{method}"
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", "x-codeium-csrf-token": csrf},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


def get_ls_quota() -> dict | None:
    res = call_ls_rpc("RetrieveUserQuotaSummary", {"forceRefresh": True}, timeout=10.0)
    if not res:
        return None
    groups = (res.get("response") or {}).get("groups") or res.get("groups") or []
    summary = {}
    for group in groups:
        for b in group.get("buckets") or []:
            bid = b.get("bucketId")
            if not bid:
                continue
            frac = float(b.get("remainingFraction", 1))
            summary[bid] = {
                "name": b.get("displayName"),
                "remaining": round(frac * 100),
                "remainingExact": round(frac * 100, 1),
                "window": b.get("window"),
                "resetTime": b.get("resetTime"),
                "description": b.get("description") or "",
                "group": group.get("displayName") or "",
            }
    return summary or None


def get_ls_user_status() -> dict | None:
    res = call_ls_rpc("GetUserStatus", {}, timeout=5.0)
    if not res:
        return None
    us = res.get("userStatus") or res
    plan_info = (us.get("planStatus") or {}).get("planInfo") or {}
    plan_name = plan_info.get("planName") or ""
    teams_tier = plan_info.get("teamsTier") or ""
    user_tier = us.get("userTier") or {}
    tier_name = user_tier.get("name") or ""
    tier_id = user_tier.get("id") or ""

    detected = "Free"
    combined = f"{plan_name} {teams_tier} {tier_name} {tier_id}".lower()
    if "ultra" in combined:
        detected = "Ultra"
    elif "pro" in combined:
        detected = "Pro"
    elif "work" in combined or "enterprise" in combined:
        detected = "Workspace"

    ps = us.get("planStatus") or {}
    return {
        "plan": detected,
        "tierName": tier_name or plan_name or detected,
        "email": us.get("email"),
        "name": us.get("name"),
        "picture": us.get("profilePictureUrl"),
        "availablePromptCredits": ps.get("availablePromptCredits"),
        "availableFlowCredits": ps.get("availableFlowCredits"),
    }


def resolve_profile_plan(p: dict | None, quota: dict | None = None) -> str:
    if p and isinstance(p.get("plan"), str) and p["plan"].strip():
        return p["plan"].strip()
    auth = (p.get("auth_method") or "").lower() if p else ""
    if auth in ("workspace", "enterprise"):
        return "Workspace"
    q = quota if quota is not None else (p.get("quota") if p else None)
    if isinstance(q, dict):
        desc = str(q.get("description") or "").lower()
        if q.get("ultra") or "ultra" in desc:
            return "Ultra"
        if q.get("3p-weekly") or q.get("3p-5h") or q.get("gemini-argon-wtu-weekly"):
            return "Pro"
    return "Free"


def find_profile(profiles: dict, query: str) -> tuple[str | None, dict | None]:
    clean = query.strip().lower()
    for key, p in profiles.items():
        if (
            key.lower() == clean
            or (p.get("name") and p["name"].lower() == clean)
            or (p.get("email") and p["email"].lower() == clean)
            or (p.get("google_name") and p["google_name"].lower() == clean)
        ):
            return key, p
    for key, p in profiles.items():
        if (
            clean in key.lower()
            or (p.get("name") and clean in p["name"].lower())
            or (p.get("email") and clean in p["email"].lower())
            or (p.get("google_name") and clean in p["google_name"].lower())
        ):
            return key, p
    return None, None


def invoke_reload(dry_run: bool = False) -> dict:
    xdotool = shutil.which("xdotool")
    if not xdotool or not os.environ.get("DISPLAY"):
        return {
            "Success": False,
            "Hwnd": 0,
            "Title": "",
            "ForegroundVerified": False,
            "DryRun": dry_run,
            "Error": "Backend window Ctrl+R requires X11 + xdotool; use frontend reload or switch_mode=restart.",
        }
    try:
        win_out = subprocess.check_output([xdotool, "search", "--name", "Antigravity"], text=True, stderr=subprocess.DEVNULL).strip()
        wids = [w for w in win_out.splitlines() if w.strip()]
        if not wids:
            return {"Success": False, "Hwnd": 0, "Title": "", "ForegroundVerified": False, "DryRun": dry_run, "Error": "No Antigravity window found."}
        wid = wids[0]
        title = subprocess.check_output([xdotool, "getwindowname", wid], text=True, stderr=subprocess.DEVNULL).strip()
        if dry_run:
            return {"Success": True, "Hwnd": int(wid), "Title": title, "ForegroundVerified": False, "DryRun": True, "Error": ""}
        subprocess.run([xdotool, "windowactivate", "--sync", wid], check=False, stderr=subprocess.DEVNULL)
        subprocess.run([xdotool, "key", "--window", wid, "ctrl+r"], check=True, stderr=subprocess.DEVNULL)
        return {"Success": True, "Hwnd": int(wid), "Title": title, "ForegroundVerified": True, "DryRun": False, "Error": ""}
    except Exception as exc:
        return {"Success": False, "Hwnd": 0, "Title": "", "ForegroundVerified": False, "DryRun": dry_run, "Error": str(exc)}


def invoke_restart(email: str = "", delay_ms: int = 700, dry_run: bool = False, clear_last_login: bool = False) -> dict:
    restart_script = Path(__file__).resolve().parent / "restart-antigravity.py"
    if not restart_script.exists():
        return {"status": "error", "message": f"restart-antigravity.py not found at {restart_script}"}
    cmd = [sys.executable, str(restart_script), "--delay-ms", str(delay_ms)]
    if clear_last_login:
        cmd.append("--clear-last-login")
    elif email.strip():
        cmd += ["--last-login-email", email.strip()]
    if dry_run:
        cmd.append("--dry-run")
        try:
            out = subprocess.check_output(cmd, text=True)
            return json.loads(out)
        except Exception as exc:
            return {"status": "error", "message": str(exc)}
    spawn_env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith("SNAP")
        and k
        not in {
            "ELECTRON_RUN_AS_NODE",
            "NODE_OPTIONS",
            "NODE_PATH",
            "ANTIGRAVITY_LS_ADDRESS",
            "ANTIGRAVITY_CSRF_TOKEN",
            "GIO_LAUNCHED_DESKTOP_FILE",
            "GIO_LAUNCHED_DESKTOP_FILE_PID",
        }
    }
    try:
        systemd_run = shutil.which("systemd-run")
        if systemd_run:
            sd_cmd = [
                systemd_run,
                "--user",
                "--no-block",
                "--collect",
                f"--unit=antigravity-restart-helper-{int(time.time() * 1000)}",
            ]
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
            ):
                val = spawn_env.get(key)
                if val:
                    sd_cmd.append(f"--setenv={key}={val}")
            sd_cmd.extend(cmd)
            res = subprocess.run(
                sd_cmd,
                env=spawn_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            if res.returncode == 0:
                return {"status": "restarting", "detached": True, "systemd": True, "email": email}
        subprocess.Popen(
            cmd,
            env=spawn_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return {"status": "restarting", "detached": True, "email": email}
    except Exception as exc:
        return {"status": "error", "message": str(exc)}


def run_pin_tab(quiet: bool = True) -> bool:
    pin_script = Path(__file__).resolve().parent / "pin-tab.py"
    if not pin_script.exists():
        return False
    out = subprocess.DEVNULL if quiet else None
    res = subprocess.run([sys.executable, str(pin_script)], stdout=out, stderr=out, check=False)
    return res.returncode == 0


def parse_args(argv: list[str]):
    # Normalize PowerShell-style single-dash flags (-Json, -Force, -NoReload, etc.)
    norm = []
    ps_flags = {
        "-json": "--json",
        "-force": "--force",
        "-noreload": "--no-reload",
        "-restart": "--restart",
        "-dryrun": "--dry-run",
        "-all": "--all",
        "-action": "--action",
        "-name": "--name",
        "-plan": "--plan",
        "-path": "--path",
        "-help": "--help",
    }
    for tok in argv:
        low = tok.lower()
        norm.append(ps_flags.get(low, tok))

    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("pos", nargs="*")
    parser.add_argument("--action", dest="opt_action", default="")
    parser.add_argument("--name", dest="opt_name", default="")
    parser.add_argument("--plan", dest="opt_plan", default="")
    parser.add_argument("--path", dest="opt_path", default="")
    parser.add_argument("--all", dest="all_flag", action="store_true")
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--no-reload", action="store_true")
    parser.add_argument("--restart", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--help", "-h", action="store_true")
    ns, _ = parser.parse_known_args(norm)

    action = (ns.opt_action or (ns.pos[0] if len(ns.pos) > 0 else ("help" if ns.help else "active"))).lower()
    name = ns.opt_name or (ns.pos[1] if len(ns.pos) > 1 else "")
    plan = ns.opt_plan or (ns.pos[2] if len(ns.pos) > 2 else "")
    if action not in VALID_ACTIONS:
        print(f"Invalid action '{action}'.", file=sys.stderr)
        sys.exit(1)
    return action, name, plan, ns


def print_table(headers: list[str], rows: list[list[str]]):
    widths = [len(h) for h in headers]
    for r in rows:
        for i, cell in enumerate(r):
            widths[i] = max(widths[i], len(str(cell)))
    fmt = "  ".join(f"{{:<{w}}}" for w in widths)
    print(fmt.format(*headers))
    print(fmt.format(*["-" * w for w in widths]))
    for r in rows:
        print(fmt.format(*[str(c) for c in r]))


def main():
    ensure_config_dir()
    action, name, plan, opts = parse_args(sys.argv[1:])

    if action == "active":
        live = get_live_session()
        if not live:
            if opts.json:
                print(json.dumps({"status": "error", "message": "No active Antigravity session found in Secret Service."}))
            else:
                print("No active Antigravity session found.")
            return 0

        db = load_profiles_db()
        matched_profile = None
        matched_obj = None
        for k, p in db["profiles"].items():
            if p.get("email") and live["email"] and p["email"].lower() == live["email"].lower():
                matched_profile = k
                matched_obj = p
                break

        matched_plan = matched_obj.get("plan") if matched_obj and matched_obj.get("plan") else None
        if not matched_plan or matched_plan == "Free":
            ls_us = get_ls_user_status()
            if ls_us and ls_us.get("plan") and ls_us["plan"] != "Free":
                matched_plan = ls_us["plan"]
        if not matched_plan:
            matched_plan = resolve_profile_plan(matched_obj, matched_obj.get("quota") if matched_obj else None)

        google_name = (matched_obj.get("google_name") if matched_obj else None) or matched_profile
        picture = matched_obj.get("picture") if matched_obj else None
        token = (live["parsed"].get("token") or {}) if isinstance(live["parsed"], dict) else {}
        if not matched_obj and token.get("access_token"):
            info = fetch_google_userinfo(token["access_token"], timeout=2.0)
            if info:
                google_name = info.get("name") or google_name
                picture = info.get("picture") or picture
        if not google_name and live["email"]:
            google_name = live["email"].split("@")[0]

        result = {
            "status": "ok",
            "email": live["email"],
            "profile_name": matched_profile,
            "google_name": google_name,
            "plan": matched_plan,
            "picture": picture,
            "auth_method": live["auth_method"],
            "token_expiry": live["expiry"],
            "expires_in_minutes": live["expires_in_minutes"],
            "is_expired": live["is_expired"],
            "user_scope": live["user_scope"],
            "credential_target": live["credential_target"],
        }
        if opts.json:
            print(json.dumps(result, indent=2))
        else:
            print("\n=== Antigravity Active Session ===")
            print(f"Google Name:  {google_name or 'N/A'}")
            print(f"Email:        {live['email']}")
            print(f"Plan:         {matched_plan}")
            print(f"Profile:      {matched_profile or '<unnamed session>'}")
            print(f"Auth Method:  {live['auth_method']}")
            if live["expiry"]:
                print(f"Token Expiry: {live['expiry']} (expires in {live['expires_in_minutes']} mins)")
            if live["user_scope"]:
                print(f"User Scope:   {live['user_scope']}")
            print("")
        return 0

    if action == "list":
        db = load_profiles_db()
        live = get_live_session()
        profiles = []
        for k, p in db["profiles"].items():
            is_active = bool(live and live["email"] and p.get("email") and live["email"].lower() == p["email"].lower())
            q = p.get("quota") or {}
            profiles.append({
                "Active": "* ACTIVE" if is_active else "  ",
                "Name": k,
                "Plan": resolve_profile_plan(p, q),
                "GoogleName": p.get("google_name") or k,
                "Picture": p.get("picture"),
                "Email": p.get("email"),
                "Gemini5h": f"{q['gemini-5h']['remaining']}%" if "gemini-5h" in q else "-",
                "GeminiWeekly": f"{q['gemini-weekly']['remaining']}%" if "gemini-weekly" in q else "-",
                "Claude5h": f"{q['3p-5h']['remaining']}%" if "3p-5h" in q else "-",
                "SavedAt": p.get("saved_at"),
                "LastSwitched": p.get("last_switched"),
                "Quota": q or None,
            })
        if opts.json:
            print(json.dumps({
                "active_profile": db.get("active_profile", ""),
                "live_email": live["email"] if live else None,
                "profiles": profiles,
            }, indent=2))
        else:
            print("\n=== Saved Antigravity Profiles & Usage ===")
            if not profiles:
                print("No profiles saved yet. Run 'agy-account save <name>' to save current session.")
            else:
                rows = [[p["Active"], p["Name"], p["Plan"], p["Email"] or "", p["Gemini5h"], p["GeminiWeekly"], p["Claude5h"]] for p in profiles]
                print_table(["Active", "Name", "Plan", "Email", "Gemini5h", "GeminiWeekly", "Claude5h"], rows)
            print("")
        return 0

    if action in ("quota", "usage", "sync-quotas"):
        db = load_profiles_db()
        live = get_live_session()
        ls_us = get_ls_user_status()
        active_quota = get_ls_quota()
        now_iso = datetime.now().astimezone().isoformat()
        synced_profile = None
        reset_cleared = 0

        auth_email = (ls_us.get("email") if ls_us else None) or (live["email"] if (not ls_us and live) else None)
        if active_quota and auth_email:
            for k, p in db["profiles"].items():
                if p.get("email") and p["email"].lower() == auth_email.lower():
                    p["quota"] = active_quota
                    p["quota_updated_at"] = now_iso
                    if ls_us and ls_us.get("plan") and ls_us["plan"] != "Free":
                        p["plan"] = ls_us["plan"]
                    synced_profile = k
                    break

        utc_now = datetime.now(timezone.utc)
        for k, p in db["profiles"].items():
            if synced_profile and k == synced_profile:
                continue
            q = p.get("quota")
            if not isinstance(q, dict):
                continue
            for b in q.values():
                if isinstance(b, dict) and b.get("resetTime"):
                    rt = parse_iso_dt(b["resetTime"])
                    if rt is not None and rt <= utc_now and float(b.get("remaining", 100)) < 100:
                        b["remaining"] = 100
                        b["remainingExact"] = 100
                        b["autoReset"] = True
                        reset_cleared += 1

        if synced_profile or reset_cleared > 0:
            save_profiles_db(db)

        results = []
        for k, p in db["profiles"].items():
            is_active = bool(live and p.get("email") and live["email"] and live["email"].lower() == p["email"].lower())
            q = p.get("quota") or {}
            results.append({
                "Active": "* ACTIVE" if is_active else "  ",
                "Name": k,
                "Plan": resolve_profile_plan(p, q),
                "Email": p.get("email"),
                "Gemini5h": f"{q['gemini-5h']['remaining']}%" if "gemini-5h" in q else "N/A",
                "GeminiWeekly": f"{q['gemini-weekly']['remaining']}%" if "gemini-weekly" in q else "N/A",
                "Claude5h": f"{q['3p-5h']['remaining']}%" if "3p-5h" in q else "N/A",
                "ClaudeWeekly": f"{q['3p-weekly']['remaining']}%" if "3p-weekly" in q else "N/A",
                "FullQuota": q or None,
            })

        if opts.json:
            print(json.dumps({
                "status": "ok",
                "synced_profile": synced_profile,
                "reset_cleared_count": reset_cleared,
                "ls_connected": bool(active_quota or ls_us),
                "profiles": results,
            }, indent=2))
        else:
            print("\n=== Google Antigravity Usage / Quota Status ===")
            rows = [[r["Active"], r["Name"], r["Plan"], r["Email"] or "", r["Gemini5h"], r["GeminiWeekly"], r["Claude5h"], r["ClaudeWeekly"]] for r in results]
            print_table(["Active", "Name", "Plan", "Email", "Gemini5h", "GeminiWeekly", "Claude5h", "ClaudeWeekly"], rows)
            print("")
        return 0

    if action == "save":
        live = get_live_session()
        if not live:
            print("Cannot save: No active Antigravity session found in Secret Service.", file=sys.stderr)
            return 1

        google_name = None
        picture = None
        token = (live["parsed"].get("token") or {}) if isinstance(live["parsed"], dict) else {}
        if token.get("access_token"):
            info = fetch_google_userinfo(token["access_token"], timeout=5.0)
            if info:
                google_name = info.get("name")
                picture = info.get("picture")

        ls_us = get_ls_user_status()
        q = get_ls_quota()
        resolved_email = live["email"] or (ls_us.get("email") if ls_us else None)
        if not google_name and ls_us and ls_us.get("name"):
            google_name = ls_us["name"]
        if not picture and ls_us and ls_us.get("picture"):
            picture = ls_us["picture"]

        profile_name = (name or google_name or (resolved_email.split("@")[0] if resolved_email else "Account")).strip()
        db = load_profiles_db()
        if profile_name in db["profiles"] and not opts.force:
            msg = f"Profile '{profile_name}' already exists. Use --force / -Force to overwrite."
            if opts.json:
                print(json.dumps({"status": "exists", "profile": profile_name, "message": msg}))
            else:
                print(msg)
            return 0

        if ls_us and ls_us.get("plan") and ls_us["plan"] != "Free":
            detected_plan = ls_us["plan"]
        else:
            detected_plan = resolve_profile_plan(None, q)

        now_iso = datetime.now().astimezone().isoformat()
        db["profiles"][profile_name] = {
            "name": profile_name,
            "google_name": google_name,
            "picture": picture,
            "email": resolved_email,
            "plan": detected_plan,
            "auth_method": live["auth_method"],
            "writer_id": live["writer_id"],
            "credential_blob": live["raw"],
            "credential_target": live["credential_target"],
            "user_scope": live["user_scope"],
            "quota": q,
            "quota_updated_at": now_iso if q else None,
            "saved_at": now_iso,
            "last_switched": now_iso,
        }
        db["active_profile"] = profile_name
        save_profiles_db(db)

        if opts.json:
            print(json.dumps({"status": "saved", "profile": profile_name, "email": resolved_email, "plan": detected_plan}))
        else:
            print(f"\nSuccessfully saved profile '{profile_name}' ({resolved_email}) [{detected_plan}]!\n")
        return 0

    if action == "switch":
        if not name.strip():
            print("Please specify a profile name or email to switch to: agy-account switch <name>", file=sys.stderr)
            return 1
        db = load_profiles_db()
        target_key, target_profile = find_profile(db["profiles"], name)
        if not target_profile:
            print(f"Profile '{name}' not found. Run 'agy-account list' to see available profiles.", file=sys.stderr)
            return 1

        use_unified = (
            UNIFIED_SESSION_PATH.exists()
            or (read_secret_for_user(CRED_USER_UNIFIED) is not None)
            or (target_profile.get("credential_target") == CRED_TARGET_UNIFIED)
        )
        write_spec = CRED_TARGETS[0] if use_unified else CRED_TARGETS[1]
        other_spec = CRED_TARGETS[1] if use_unified else CRED_TARGETS[0]

        if not write_secret(target_profile["credential_blob"], write_spec):
            print(f"Failed to update Linux Secret Service keyring ({write_spec['target']}).", file=sys.stderr)
            return 1
        delete_secret_for_user(other_spec["username"])

        if target_profile.get("user_scope"):
            if USER_SCOPE_PATH.parent.exists():
                write_utf8_atomic(USER_SCOPE_PATH, target_profile["user_scope"])
        elif USER_SCOPE_PATH.exists():
            USER_SCOPE_PATH.unlink(missing_ok=True)

        set_app_storage_login_username(target_profile.get("email") or "")

        if target_profile.get("email") and CLI_USAGE_PATH.exists():
            try:
                cli_json = json.loads(CLI_USAGE_PATH.read_text(encoding="utf-8-sig"))
                cli_json["email"] = target_profile["email"]
                write_utf8_atomic(CLI_USAGE_PATH, json.dumps(cli_json, indent=2))
            except Exception:
                pass

        target_profile["last_switched"] = datetime.now().astimezone().isoformat()
        db["active_profile"] = target_key
        save_profiles_db(db)
        run_pin_tab()

        mode = "restart" if opts.restart else ((db.get("settings") or {}).get("switch_mode") or "restart")
        if not opts.no_reload:
            if mode == "restart":
                invoke_restart(target_profile.get("email") or "", dry_run=opts.dry_run)
            else:
                invoke_reload(dry_run=opts.dry_run)

        if opts.json:
            print(json.dumps({
                "status": "switched",
                "profile": target_key,
                "email": target_profile.get("email"),
                "reloaded": (not opts.no_reload),
                "refresh_mode": mode,
            }))
        else:
            print(f"\nSwitched active account to '{target_key}' ({target_profile.get('email')})!")
            if not opts.no_reload:
                print(f"Refresh mode triggered: {mode}")
            print("")
        return 0

    if action == "reload":
        res = invoke_reload(dry_run=opts.dry_run)
        if opts.json:
            print(json.dumps({
                "status": "reloaded" if res["Success"] else "failed",
                "success": bool(res["Success"]),
                "hwnd": res["Hwnd"],
                "title": res["Title"],
                "foreground_verified": bool(res["ForegroundVerified"]),
                "dry_run": bool(res["DryRun"]),
                "error": res["Error"],
            }))
        else:
            print(f"Antigravity window reload (Ctrl+R): {res['Success']} (Title='{res['Title']}', Error='{res['Error']}')")
        return 0

    if action == "restart":
        db = load_profiles_db()
        active_email = ""
        ap = db.get("active_profile")
        if ap and ap in db["profiles"]:
            active_email = db["profiles"][ap].get("email") or ""
        if not active_email:
            live = get_live_session()
            if live and live.get("email"):
                active_email = live["email"]
        clear_login = not bool(active_email.strip())
        res = invoke_restart(active_email, dry_run=opts.dry_run, clear_last_login=clear_login)
        print(json.dumps(res, indent=2) if opts.json else f"Antigravity restart invoked ({json.dumps(res)})")
        return 0

    if action == "set-plan":
        if not name.strip():
            print("Please specify profile name: agy-account set-plan <name> <plan>", file=sys.stderr)
            return 1
        target_plan = plan or "Pro"
        db = load_profiles_db()
        target_key, target_profile = find_profile(db["profiles"], name)
        if not target_key:
            print(f"Profile '{name}' does not exist.", file=sys.stderr)
            return 1
        target_profile["plan"] = target_plan
        save_profiles_db(db)
        print(json.dumps({"status": "ok", "name": target_key, "plan": target_plan}) if opts.json else f"Set plan for profile '{target_key}' to '{target_plan}'.")
        return 0

    if action in ("delete", "remove"):
        if not name.strip():
            print("Please specify profile name to delete: agy-account delete <name>", file=sys.stderr)
            return 1
        db = load_profiles_db()
        if name not in db["profiles"]:
            print(f"Profile '{name}' does not exist.", file=sys.stderr)
            return 1
        email = db["profiles"][name].get("email")
        del db["profiles"][name]
        if db.get("active_profile") == name:
            db["active_profile"] = ""
        save_profiles_db(db)
        print(json.dumps({"status": "deleted", "profile": name, "email": email}) if opts.json else f"Profile '{name}' ({email}) removed successfully.")
        return 0

    if action == "next":
        db = load_profiles_db()
        live = get_live_session()
        all_keys = list(db["profiles"].keys())
        if len(all_keys) <= 1:
            print(f"Need at least 2 saved profiles to rotate. Saved profiles: {len(all_keys)}", file=sys.stderr)
            return 1
        current_idx = -1
        if live and live.get("email"):
            for i, key in enumerate(all_keys):
                if (db["profiles"][key].get("email") or "").lower() == live["email"].lower():
                    current_idx = i
                    break
        next_key = all_keys[(current_idx + 1) % len(all_keys)]
        forward = [sys.executable, __file__, "switch", next_key]
        if opts.json:
            forward.append("--json")
        if opts.no_reload:
            forward.append("--no-reload")
        if opts.restart:
            forward.append("--restart")
        if opts.dry_run:
            forward.append("--dry-run")
        return subprocess.call(forward)

    if action == "export":
        export_path = Path(opts.opt_path) if opts.opt_path.strip() else (CONFIG_DIR / "profiles_backup.json")
        db = load_profiles_db()
        write_utf8_atomic(export_path, json.dumps(db, indent=4))
        print(f"Exported profiles to: {export_path}")
        return 0

    if action == "import":
        if not opts.opt_path.strip() or not Path(opts.opt_path).exists():
            print("Please specify a valid file path to import: --path <file.json>", file=sys.stderr)
            return 1
        imported = json.loads(Path(opts.opt_path).read_text(encoding="utf-8-sig"))
        db = load_profiles_db()
        for k, v in (imported.get("profiles") or {}).items():
            if k in db["profiles"]:
                if opts.force:
                    db["profiles"][k] = v
            else:
                db["profiles"][k] = v
        save_profiles_db(db)
        print(f"Profiles imported successfully from {opts.opt_path}.")
        return 0

    if action == "prepare-signin":
        live = get_live_session()
        saved_current = False
        if live and live.get("email"):
            db = load_profiles_db()
            already_saved = any((p.get("email") or "").lower() == live["email"].lower() for p in db["profiles"].values())
            if not already_saved:
                subprocess.run([sys.executable, __file__, "save", "--force", "--json"], stdout=subprocess.DEVNULL, check=False)
                saved_current = True

        delete_secret()
        if USER_SCOPE_PATH.exists():
            USER_SCOPE_PATH.unlink(missing_ok=True)
        set_app_storage_login_username("")

        db = load_profiles_db()
        db["active_profile"] = ""
        save_profiles_db(db)

        # Sign-In onboarding on Antigravity requires restarting with cleared credentials.
        mode = "restart"
        if not opts.no_reload:
            invoke_restart(dry_run=opts.dry_run, clear_last_login=True)

        if opts.json:
            print(json.dumps({
                "status": "ready_for_signin",
                "saved_previous": saved_current,
                "previous_email": live["email"] if live else None,
                "reloaded": (not opts.no_reload),
                "refresh_mode": mode,
            }))
        else:
            print("\nActive session cleared (existing account safeguarded in pool).")
            print("Complete Google Sign-In in Antigravity, then run 'agy-account save <name>'.")
        return 0

    if action in ("pin-tab", "pin"):
        return 0 if run_pin_tab(quiet=False) else 1

    print(
        """Antigravity Account Switcher CLI
Usage:
  agy-account active                     # Show current active account
  agy-account list                       # List all saved profiles in pool
  agy-account save [name] [--force]      # Save current session as a named profile
  agy-account switch <name>              # Switch active account to profile
  agy-account next                       # Rotate to next account in pool
  agy-account prepare-signin             # Safeguard current account and reload to Google sign-in
  agy-account delete <name>              # Remove a profile from pool
  agy-account export [--path <file>]     # Backup profiles
  agy-account import --path <file>       # Restore profiles
Flags:
  --json / -Json     Output machine-readable JSON
  --force / -Force   Overwrite profile if exists"""
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
