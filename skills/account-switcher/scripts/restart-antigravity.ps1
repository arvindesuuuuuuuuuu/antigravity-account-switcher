# Detached restart helper for Antigravity desktop application
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ExePath = '',

    [Parameter()]
    [string]$LastLoginEmail = '',

    [Parameter()]
    [int]$DelayMs = 700,

    [Parameter()]
    [switch]$DryRun
)

$ErrorActionPreference = 'SilentlyContinue'

function Resolve-AntigravityExePath([string]$explicitPath) {
    if (-not [string]::IsNullOrWhiteSpace($explicitPath) -and (Test-Path $explicitPath)) {
        return $explicitPath
    }
    try {
        $mainProc = Get-CimInstance Win32_Process -Filter "Name='Antigravity.exe'" |
            Where-Object {
                $_.ExecutablePath -and
                $_.CommandLine -notmatch '--type=' -and
                $_.CommandLine -notmatch '--import='
            } |
            Select-Object -First 1
        if ($mainProc -and $mainProc.ExecutablePath -and (Test-Path $mainProc.ExecutablePath)) {
            return $mainProc.ExecutablePath
        }
    } catch { }

    $fallback = Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'
    return $fallback
}

$resolvedExe = Resolve-AntigravityExePath $ExePath
$installRoot = if ($resolvedExe) { Split-Path $resolvedExe -Parent } else { '' }

$agyProcs = @(Get-CimInstance Win32_Process -Filter "Name='Antigravity.exe'")
$agyPids = @($agyProcs | ForEach-Object { [int]$_.ProcessId })

$lsProcs = @()
if (-not [string]::IsNullOrWhiteSpace($installRoot)) {
    $lsProcs = @(Get-CimInstance Win32_Process -Filter "Name='language_server.exe'" |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($installRoot, [System.StringComparison]::OrdinalIgnoreCase) })
}
$lsPids = @($lsProcs | ForEach-Object { [int]$_.ProcessId })

if ($DryRun) {
    [PSCustomObject]@{
        dry_run = $true
        exe_path = $resolvedExe
        exe_exists = [bool]($resolvedExe -and (Test-Path $resolvedExe))
        install_root = $installRoot
        antigravity_pids = $agyPids
        ls_pids = $lsPids
    } | ConvertTo-Json -Depth 4
    exit 0
}

if (-not $resolvedExe -or -not (Test-Path $resolvedExe)) {
    [PSCustomObject]@{
        status = 'error'
        message = "Antigravity executable not found at '$resolvedExe'."
    } | ConvertTo-Json
    exit 1
}

if ($DelayMs -gt 0) {
    Start-Sleep -Milliseconds $DelayMs
}

# Attempt graceful close on all visible main Electron windows
foreach ($proc in @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)) {
    if ($proc.MainWindowHandle -ne [IntPtr]::Zero) {
        try { $proc.CloseMainWindow() | Out-Null } catch { }
    }
}

# Wait up to 3500ms for graceful shutdown
$waited = 0
while ($waited -lt 3500) {
    $remaining = @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)
    if ($remaining.Count -eq 0) { break }
    Start-Sleep -Milliseconds 250
    $waited += 250
}

# Force-stop any lingering Antigravity processes and install-root language_server processes
foreach ($proc in @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)) {
    try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }
}
foreach ($lsPid in $lsPids) {
    try { Stop-Process -Id $lsPid -Force -ErrorAction SilentlyContinue } catch { }
}

Start-Sleep -Milliseconds 500

# Ensure pin-tab and lastLoginUsername are intact after Electron finishes shutdown writes
$pinScript = Join-Path $PSScriptRoot 'pin-tab.ps1'
if (Test-Path $pinScript) {
    try {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $pinScript | Out-Null
    } catch { }
}

$appStoragePath = Join-Path $env:APPDATA 'Antigravity\app_storage.json'
if (-not [string]::IsNullOrWhiteSpace($LastLoginEmail) -and (Test-Path $appStoragePath)) {
    try {
        $raw = [System.IO.File]::ReadAllText($appStoragePath, [System.Text.Encoding]::UTF8)
        $storageJson = $raw | ConvertFrom-Json
        $storageJson | Add-Member -NotePropertyName 'agy.onboarding.lastLoginUsername' -NotePropertyValue $LastLoginEmail -Force
        $updated = $storageJson | ConvertTo-Json -Depth 10
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($appStoragePath, $updated, $utf8NoBom)
    } catch { }
}

# Relaunch Antigravity desktop app
Start-Process -FilePath $resolvedExe -WorkingDirectory $installRoot | Out-Null
