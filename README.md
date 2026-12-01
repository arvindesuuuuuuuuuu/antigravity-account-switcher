# Antigravity Account Switcher

Multi-account profile and quota switcher plugin for **Google Antigravity** on Windows. Save, inspect, switch, and rotate between multiple Google accounts without losing track of usage quotas or hitting rate-limit dead ends.

<p align="center">
  <img src="assets/screenshot.png" alt="Antigravity Account Switcher UI" width="460" />
</p>

## Features

- **Side-Pane Dashboard UI**: Clean Antigravity sidecar web UI (`Account Switcher`) displaying your active account, plan tier, and account pool.
- **Live Quota Tracking**: Real-time monitoring for **Gemini (5h)**, **Gemini (Weekly)**, **Claude/GPT (5h)**, and **Claude/GPT (Weekly)** with reset countdown timers and automatic expired-window rollover.
- **One-Click Account Switching**: Updates Windows Credential Manager (`gemini:antigravity`), Antigravity application state, and CLI usage tracking, with automatic window reload/restart support.
- **Rate-Limit Failover**: Rotate immediately to the next saved account in your pool with `agy-account next` (or via the UI).
- **Startup Tab Pin Hook**: Automatically pins the Account Switcher tab on session start via `hooks.json`.

## Security & Privacy

Saved account profiles, email metadata, and OAuth tokens are stored **locally outside this plugin directory** in:

- `%USERPROFILE%\.gemini\config\account-switcher\profiles.json`
- Windows Credential Manager (`gemini:antigravity`)

This repository contains no credentials, tokens, or personal profile data.

## Requirements

- Windows 10/11 with PowerShell 5.1+
- Google Antigravity

## Installation

1. Clone this repository into your Antigravity plugins directory:

   ```powershell
   git clone https://github.com/arvindesuuuuuuuuuu/antigravity-account-switcher.git "$env:USERPROFILE\.gemini\config\plugins\account-switcher"
   ```

2. *(Optional)* Add the CLI wrapper at `%USERPROFILE%\.gemini\antigravity\bin\agy-account.bat` (assuming that folder is in your `PATH`):

   ```bat
   @echo off
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.gemini\config\plugins\account-switcher\skills\account-switcher\scripts\account-switcher.ps1" %*
   ```

3. Reload or restart Antigravity to load the plugin, skill, startup hook, and sidecar UI.

## CLI Quick Reference

```powershell
# View currently active account (-Json for machine-readable output)
agy-account active
agy-account active -Json

# List all saved profiles
agy-account list
agy-account list -Json

# Save the currently logged-in Antigravity account
agy-account save <name>

# Switch to a saved profile
agy-account switch <name>

# Rotate to the next account in the pool
agy-account next

# View active quota or refresh quotas across all saved accounts
agy-account quota
agy-account quota -All

# Reload the active Antigravity desktop window
agy-account reload

# Delete a saved profile
agy-account delete <name>

# Backup and restore profiles
agy-account export -Path "C:\backup\profiles.json"
agy-account import -Path "C:\backup\profiles.json"
```

## Repository Structure

- `plugin.json` — Plugin manifest and metadata
- `hooks.json` — SessionStart hook to auto-pin the Account Switcher tab
- `assets/logo.svg` — Plugin icon
- `rules/AGENTS.md` — Agent rules for CLI & rate-limit rotation
- `scripts/pin-tab.ps1` — Tab-pinning helper executed on session start
- `sidecars/account_switcher/` — Sidecar server (`main.mjs`) and web UI (`index.html`, `styles.css`, `sidecar.json`)
- `skills/account-switcher/` — Skill instructions (`SKILL.md`) and PowerShell core scripts (`account-switcher.ps1`, `restart-antigravity.ps1`, `pin-tab.ps1`)
