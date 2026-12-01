# Antigravity Account Switcher Rules

The **Antigravity Account Switcher** plugin is active in this workspace.

## Capabilities & Usage
The system has a CLI tool and script at `agy-account` (or `account-switcher.bat` / `~/.gemini/config/plugins/account-switcher/skills/account-switcher/scripts/account-switcher.ps1`):

- **Check Active Account:** Run `agy-account active -Json` or `agy-account active`.
- **List Profiles:** Run `agy-account list -Json` or `agy-account list`.
- **Save Current Account:** Run `agy-account save <name>` to snapshot the currently authenticated Google/Antigravity session.
- **Switch Account:** Run `agy-account switch <name>` to swap the active credential in Windows Credential Manager and app storage to another saved profile.
- **Auto-Failover / Rotate:** Run `agy-account next` to rotate to the next saved profile in the pool.

## Rate Limit / Quota Handling
When the user hits rate limits (HTTP 429, ResourceExhausted, or quota exhaustion):
1. Check available accounts with `agy-account list -Json`.
2. If multiple profiles exist, inform the user and rotate seamlessly using `agy-account next` or switch to their preferred profile.
3. If only one account exists, guide the user to log into their alternate account via Antigravity sign-in, then run `agy-account save <name>`.
