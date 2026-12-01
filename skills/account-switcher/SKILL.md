---
name: account-switcher
description: Manage, inspect, save, and switch between multiple Google/Antigravity accounts in the local pool. Use when the user asks to switch accounts, check active login, save an account profile, or rotate accounts when rate-limited.
---

# Antigravity Account Switcher

Manage multiple Google accounts in Antigravity to easily separate personal/work profiles or rotate accounts when rate limits (HTTP 429 / ResourceExhausted) occur.

## CLI & Script Locations
- Batch wrapper (in `PATH`): `agy-account` or `account-switcher`
- PowerShell engine: [account-switcher.ps1](./scripts/account-switcher.ps1)
- Profile database: `~/.gemini/config/account-switcher/profiles.json`

## Available Operations

### 1. View Active Account
```powershell
agy-account active
# Or machine-readable JSON:
agy-account active -Json
```

### 2. List All Saved Profiles
```powershell
agy-account list
# Or machine-readable JSON:
agy-account list -Json
```

### 3. Save Current Logged-In Session
Save the currently authenticated account as a named profile:
```powershell
agy-account save work
agy-account save personal
```
If `-Name` is omitted, it defaults to the username prefix of the logged-in email.

### 4. Switch to Another Profile
Switch the active session to a saved profile:
```powershell
agy-account switch work
agy-account switch personal
```
This automatically updates:
1. Windows Credential Manager (`gemini:antigravity`)
2. Antigravity application state (`app_storage.json` and `credential-user-scope`)
3. CLI usage tracking (`reyadex-usage.json`)

### 5. Rotate to Next Account (Rate-Limit Failover)
When a rate limit is hit, rotate immediately to the next profile in the pool:
```powershell
agy-account next
```

### 6. View Usage & Quotas
Inspect live quotas (Gemini 5h, Gemini Weekly, Claude & GPT, Argon) across accounts:
```powershell
# View active account quota and summary table
agy-account quota

# Scan and refresh live quotas across all accounts in pool
agy-account quota -All
```

### 7. Delete a Profile
```powershell
agy-account delete <profile-name>
```

### 8. Reload Desktop Window (Ctrl+R)
Automatically dispatches `Ctrl+R` to the active Antigravity window to refresh cached tokens and avatars:
```powershell
agy-account reload
```

### 9. Backup and Restore
```powershell
agy-account export -Path "C:\backup\profiles.json"
agy-account import -Path "C:\backup\profiles.json"
```

## Adding New Accounts Workflow
1. In Antigravity, log into the first Google account and run:
   `agy-account save account1`
2. Sign out or log into the second Google account via browser/onboarding, then run:
   `agy-account save account2`
3. Now you can freely jump between accounts anytime using `agy-account switch <name>`!
