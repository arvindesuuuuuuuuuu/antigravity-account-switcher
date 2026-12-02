#!/usr/bin/env python3
"""Startup hook wrapper that delegates to skills/account-switcher/scripts/pin-tab.py."""

import runpy
from pathlib import Path

target = Path(__file__).resolve().parent.parent / "skills" / "account-switcher" / "scripts" / "pin-tab.py"
runpy.run_path(str(target), run_name="__main__")
