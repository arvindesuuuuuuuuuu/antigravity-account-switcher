#!/usr/bin/env python3
"""Pin Account Switcher sidecar tab at index 0 in Antigravity app_storage.json."""

import json
import os
import sys
from pathlib import Path


def get_app_storage_path() -> Path:
    if sys.platform == "win32":
        appdata = os.environ.get("APPDATA", "")
        return Path(appdata) / "Antigravity" / "app_storage.json"
    return Path.home() / ".config" / "Antigravity" / "app_storage.json"


def pin_tab() -> bool:
    app_storage_path = get_app_storage_path()
    if not app_storage_path.exists():
        print(f"app_storage.json not found at {app_storage_path}")
        return False

    try:
        raw = app_storage_path.read_text(encoding="utf-8-sig")
        storage = json.loads(raw)
    except Exception as exc:
        print(f"Error reading app_storage.json: {exc}", file=sys.stderr)
        return False

    tab_id = "sidecar__account-switcher/account_switcher__/"
    sidecar_tab = {
        "id": tab_id,
        "pinned": True,
        "isPinned": True,
        "content": {
            "type": "sidecarView",
            "sidecarView": {
                "sidecarId": "account-switcher/account_switcher",
                "path": "/",
                "title": "Account Switcher",
            },
        },
    }

    # 1. Update aux-pane-v2-session
    v2_raw = storage.get("aux-pane-v2-session")
    try:
        v2_session = json.loads(v2_raw) if isinstance(v2_raw, str) and v2_raw else (v2_raw if isinstance(v2_raw, dict) else {})
    except Exception:
        v2_session = {}
    if not v2_session:
        v2_session = {"version": 1, "conversationPanes": {}, "newConversationPanes": {}}

    conv_panes = v2_session.get("conversationPanes")
    if not isinstance(conv_panes, dict):
        conv_panes = {}
        v2_session["conversationPanes"] = conv_panes

    for pane in conv_panes.values():
        if not isinstance(pane, dict):
            continue
        existing_tabs = [t for t in (pane.get("tabs") or []) if isinstance(t, dict) and t.get("id") != tab_id]
        pane["tabs"] = [sidecar_tab] + existing_tabs
        pane["activeTabId"] = tab_id
        pane["isPaneOpen"] = True
        order = [tab_id] + [to for to in (pane.get("tabOrder") or []) if to != tab_id]
        pane["tabOrder"] = order

    v2_session["newConversationPanes"] = {
        "tabs": [sidecar_tab],
        "activeTabId": tab_id,
        "tabOrder": [tab_id],
        "isPaneOpen": True,
    }
    storage["aux-pane-v2-session"] = json.dumps(v2_session, separators=(",", ":"))

    # 2. Update aux-pane-session
    pane_raw = storage.get("aux-pane-session")
    try:
        pane_session = json.loads(pane_raw) if isinstance(pane_raw, str) and pane_raw else (pane_raw if isinstance(pane_raw, dict) else {})
    except Exception:
        pane_session = {}
    if not pane_session:
        pane_session = {"conversationPanes": {}, "newConversationPanes": {}}

    p_conv_panes = pane_session.get("conversationPanes")
    if not isinstance(p_conv_panes, dict):
        p_conv_panes = {}
        pane_session["conversationPanes"] = p_conv_panes

    for pane in p_conv_panes.values():
        if not isinstance(pane, dict):
            continue
        existing = [t for t in (pane.get("tabs") or []) if t != tab_id]
        pane["tabs"] = [tab_id] + existing
        pane["activeTabId"] = tab_id
        pane["isPaneOpen"] = True

    pane_session["newConversationPanes"] = {
        "tabs": [tab_id],
        "activeTabId": tab_id,
        "isPaneOpen": True,
    }
    storage["aux-pane-session"] = json.dumps(pane_session, separators=(",", ":"))

    # 3. Ensure auxPaneWidth is open and comfortable
    try:
        width_val = float(storage.get("auxPaneWidth", 0))
    except (TypeError, ValueError):
        width_val = 0.0
    if width_val < 20:
        storage["auxPaneWidth"] = "29.0"

    # 4. Atomic write UTF-8 without BOM
    tmp_path = app_storage_path.with_suffix(".json.tmp")
    tmp_path.write_text(json.dumps(storage, indent=2), encoding="utf-8")
    tmp_path.replace(app_storage_path)
    print("Successfully configured Account Switcher to always show and pin on startup!")
    return True


if __name__ == "__main__":
    sys.exit(0 if pin_tab() else 1)
