# Antigravity Account Switcher - Engine & CLI
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('active', 'list', 'save', 'switch', 'delete', 'remove', 'next', 'export', 'import', 'quota', 'usage', 'sync-quotas', 'reload', 'restart', 'set-plan', 'prepare-signin', 'pin-tab', 'pin', 'help')]
    [string]$Action = 'active',

    [Parameter(Position = 1)]
    [string]$Name,

    [Parameter(Position = 2)]
    [string]$Plan,

    [Parameter()]
    [string]$Path,

    [Parameter()]
    [switch]$All,

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [switch]$NoReload,

    [Parameter()]
    [switch]$Restart,

    [Parameter()]
    [switch]$DryRun,

    [Parameter()]
    [switch]$Json
)

$ErrorActionPreference = 'Stop'

# Storage paths
$configDir = Join-Path $env:USERPROFILE '.gemini\config\account-switcher'
if (-not (Test-Path $configDir)) {
    New-Item -ItemType Directory -Path $configDir -Force | Out-Null
}
$profilesFile = Join-Path $configDir 'profiles.json'

$appStoragePath = Join-Path $env:APPDATA 'Antigravity\app_storage.json'
$userScopePath = Join-Path $env:APPDATA 'Antigravity\credential-user-scope'
$cliUsagePath = Join-Path $env:USERPROFILE '.gemini\antigravity-cli\reyadex-usage.json'
$credTargetUnified = 'gemini:antigravity-unified'
$credUserUnified = 'antigravity-unified'
$credTargetLegacy = 'gemini:antigravity'
$credUserLegacy = 'antigravity'
$unifiedSessionPath = Join-Path $env:USERPROFILE '.gemini\antigravity-unified-session'

# Win32 Credential Manager API Wrapper
if (-not ([System.Management.Automation.PSTypeName]'Win32CredMgr').Type) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public class Win32CredMgr {
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool CredReadW(string target, int type, int reservedFlag, out IntPtr credentialPtr);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool CredWriteW(ref CREDENTIAL credential, uint flags);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool CredDeleteW(string target, int type, int flags);

    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern void CredFree(IntPtr credentialPtr);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CREDENTIAL {
        public int Flags;
        public int Type;
        public string TargetName;
        public string Comment;
        public long LastWritten;
        public int CredentialBlobSize;
        public IntPtr CredentialBlob;
        public int Persist;
        public int AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias;
        public string UserName;
    }

    public static string ReadGeneric(string target) {
        IntPtr credPtr;
        if (CredReadW(target, 1, 0, out credPtr)) {
            try {
                var cred = (CREDENTIAL)Marshal.PtrToStructure(credPtr, typeof(CREDENTIAL));
                if (cred.CredentialBlobSize <= 0 || cred.CredentialBlob == IntPtr.Zero) return null;
                byte[] bytes = new byte[cred.CredentialBlobSize];
                Marshal.Copy(cred.CredentialBlob, bytes, 0, cred.CredentialBlobSize);
                return Encoding.UTF8.GetString(bytes);
            } finally {
                CredFree(credPtr);
            }
        }
        return null;
    }

    public static bool WriteGeneric(string target, string user, string secret) {
        byte[] bytes = Encoding.UTF8.GetBytes(secret);
        IntPtr blob = Marshal.AllocHGlobal(bytes.Length);
        try {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            CREDENTIAL cred = new CREDENTIAL {
                Type = 1, // CRED_TYPE_GENERIC
                TargetName = target,
                UserName = user,
                CredentialBlob = blob,
                CredentialBlobSize = bytes.Length,
                Persist = 2 // CRED_PERSIST_LOCAL_MACHINE
            };
            return CredWriteW(ref cred, 0);
        } finally {
            Marshal.FreeHGlobal(blob);
        }
    }

    public static bool DeleteGeneric(string target) {
        return CredDeleteW(target, 1, 0);
    }
}

public class AntigravityReloadResult {
    public bool Success;
    public long Hwnd;
    public string Title;
    public bool ForegroundVerified;
    public bool DryRun;
    public string Error;
}

public class AntigravityReloader {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr OpenDesktop(string lpszDesktop, uint dwFlags, bool fInherit, uint dwDesiredAccess);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool CloseDesktop(IntPtr hDesktop);

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc lpfn, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern bool EnumDesktopWindows(IntPtr hDesktop, EnumWindowsProc lpfn, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")]
    public static extern int GetClassName(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern IntPtr SetFocus(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern bool AllowSetForegroundWindow(uint dwProcessId);
    [DllImport("user32.dll")]
    public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")]
    public static extern uint MapVirtualKey(uint uCode, uint uMapType);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct HARDWAREINPUT {
        public uint uMsg;
        public ushort wParamL;
        public ushort wParamH;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct INPUTUNION {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
        [FieldOffset(0)] public HARDWAREINPUT hi;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT {
        public uint type;
        public INPUTUNION u;
    }

    const uint INPUT_KEYBOARD = 1;
    const uint KEYEVENTF_KEYUP = 0x0002;
    const ushort VK_CONTROL = 0x11;
    const ushort VK_R = 0x52;
    const uint DESKTOP_READ_ENUM = 0x0041;
    const uint ASFW_ANY = 0xFFFFFFFF;
    const int SW_RESTORE = 9;

    private static INPUT MakeKeyInput(ushort vk, ushort scan, uint flags) {
        INPUT inp = new INPUT();
        inp.type = INPUT_KEYBOARD;
        inp.u.ki.wVk = vk;
        inp.u.ki.wScan = scan;
        inp.u.ki.dwFlags = flags;
        inp.u.ki.time = 0;
        inp.u.ki.dwExtraInfo = IntPtr.Zero;
        return inp;
    }

    private static IntPtr FindAntigravityWindow(out string foundTitle) {
        IntPtr targetHwnd = IntPtr.Zero;
        string titleResult = "";

        EnumWindowsProc cb = (hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            var cls = new StringBuilder(128);
            GetClassName(hWnd, cls, 128);
            if (!cls.ToString().Equals("Chrome_WidgetWin_1", StringComparison.Ordinal)) return true;

            var sb = new StringBuilder(512);
            GetWindowText(hWnd, sb, 512);
            string title = sb.ToString();
            if (string.IsNullOrEmpty(title) || title.IndexOf("Helper", StringComparison.OrdinalIgnoreCase) >= 0) return true;

            uint pid = 0;
            GetWindowThreadProcessId(hWnd, out pid);
            try {
                var proc = System.Diagnostics.Process.GetProcessById((int)pid);
                if (proc.ProcessName.Equals("Antigravity", StringComparison.OrdinalIgnoreCase)) {
                    targetHwnd = hWnd;
                    titleResult = title;
                    return false;
                }
            } catch { }
            return true;
        };

        EnumWindows(cb, IntPtr.Zero);
        if (targetHwnd == IntPtr.Zero) {
            IntPtr hDesk = OpenDesktop("default", 0, false, DESKTOP_READ_ENUM);
            if (hDesk != IntPtr.Zero) {
                try {
                    EnumDesktopWindows(hDesk, cb, IntPtr.Zero);
                } finally {
                    CloseDesktop(hDesk);
                }
            }
        }

        foundTitle = titleResult;
        return targetHwnd;
    }

    public static AntigravityReloadResult TriggerReload(bool dryRun) {
        AntigravityReloadResult result = new AntigravityReloadResult();
        result.DryRun = dryRun;
        result.Title = "";
        result.Error = "";
        try {
            string title;
            IntPtr targetHwnd = FindAntigravityWindow(out title);
            result.Hwnd = targetHwnd.ToInt64();
            result.Title = title;

            if (targetHwnd == IntPtr.Zero) {
                result.Success = false;
                result.Error = "No visible Antigravity Chrome_WidgetWin_1 window found.";
                return result;
            }

            if (dryRun) {
                result.Success = true;
                result.ForegroundVerified = (GetForegroundWindow() == targetHwnd);
                return result;
            }

            if (IsIconic(targetHwnd)) {
                ShowWindow(targetHwnd, SW_RESTORE);
                System.Threading.Thread.Sleep(60);
            }

            AllowSetForegroundWindow(ASFW_ANY);

            uint curThread = GetCurrentThreadId();
            uint targetPid = 0;
            uint targetThread = GetWindowThreadProcessId(targetHwnd, out targetPid);
            bool fgVerified = (GetForegroundWindow() == targetHwnd);

            for (int attempt = 0; attempt < 3 && !fgVerified; attempt++) {
                IntPtr fgHwnd = GetForegroundWindow();
                uint fgPid = 0;
                uint fgThread = (fgHwnd != IntPtr.Zero) ? GetWindowThreadProcessId(fgHwnd, out fgPid) : 0;
                bool attachedFg = false;
                bool attachedTarget = false;
                try {
                    if (fgThread != 0 && fgThread != curThread) {
                        attachedFg = AttachThreadInput(curThread, fgThread, true);
                    }
                    if (targetThread != 0 && targetThread != curThread && targetThread != fgThread) {
                        attachedTarget = AttachThreadInput(curThread, targetThread, true);
                    }
                    BringWindowToTop(targetHwnd);
                    SetForegroundWindow(targetHwnd);
                    SetFocus(targetHwnd);
                } finally {
                    if (attachedTarget) AttachThreadInput(curThread, targetThread, false);
                    if (attachedFg) AttachThreadInput(curThread, fgThread, false);
                }
                System.Threading.Thread.Sleep(60);
                fgVerified = (GetForegroundWindow() == targetHwnd);
            }

            result.ForegroundVerified = fgVerified;

            ushort scanCtrl = (ushort)MapVirtualKey(VK_CONTROL, 0);
            ushort scanR = (ushort)MapVirtualKey(VK_R, 0);
            int cbSize = Marshal.SizeOf(typeof(INPUT));

            INPUT[] downInputs = new INPUT[] {
                MakeKeyInput(VK_CONTROL, scanCtrl, 0),
                MakeKeyInput(VK_R, scanR, 0)
            };
            SendInput((uint)downInputs.Length, downInputs, cbSize);
            System.Threading.Thread.Sleep(35);

            INPUT[] upInputs = new INPUT[] {
                MakeKeyInput(VK_R, scanR, KEYEVENTF_KEYUP),
                MakeKeyInput(VK_CONTROL, scanCtrl, KEYEVENTF_KEYUP)
            };
            SendInput((uint)upInputs.Length, upInputs, cbSize);

            result.Success = true;
            return result;
        } catch (Exception ex) {
            result.Success = false;
            result.Error = ex.Message;
            return result;
        }
    }
}
"@
}

function Invoke-AntigravityReload {
    param([switch]$DryRun)
    try {
        return [AntigravityReloader]::TriggerReload([bool]$DryRun)
    } catch {
        return [PSCustomObject]@{
            Success = $false
            Hwnd = 0
            Title = ''
            ForegroundVerified = $false
            DryRun = [bool]$DryRun
            Error = $_.Exception.Message
        }
    }
}

function Invoke-AntigravityRestart {
    param(
        [string]$Email = '',
        [int]$DelayMs = 700,
        [switch]$DryRun
    )
    $restartScript = Join-Path $PSScriptRoot 'restart-antigravity.ps1'
    if (-not (Test-Path $restartScript)) {
        return [PSCustomObject]@{ status = 'error'; message = "restart-antigravity.ps1 not found at $restartScript" }
    }
    if ($DryRun) {
        try {
            $raw = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $restartScript -LastLoginEmail $Email -DryRun
            return (($raw -join "`n") | ConvertFrom-Json)
        } catch {
            return [PSCustomObject]@{ status = 'error'; message = $_.Exception.Message }
        }
    }
    try {
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $restartScript, '-DelayMs', $DelayMs.ToString())
        if (-not [string]::IsNullOrWhiteSpace($Email)) {
            $argList += @('-LastLoginEmail', $Email)
        }
        Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList $argList | Out-Null
        return [PSCustomObject]@{ status = 'restarting'; detached = $true; email = $Email }
    } catch {
        return [PSCustomObject]@{ status = 'error'; message = $_.Exception.Message }
    }
}

function Load-ProfilesDb {
    if (Test-Path $profilesFile) {
        try {
            $raw = Get-Content -Path $profilesFile -Raw -Encoding UTF8
            return ($raw | ConvertFrom-Json)
        } catch {
            return [PSCustomObject]@{ version = 1; active_profile = ''; profiles = [PSCustomObject]@{} }
        }
    }
    return [PSCustomObject]@{ version = 1; active_profile = ''; profiles = [PSCustomObject]@{} }
}

function Write-Utf8NoBom([string]$targetPath, [string]$content) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($targetPath, $content, $utf8NoBom)
}

function Set-AppStorageLoginUsername([string]$email) {
    if (-not (Test-Path $appStoragePath)) { return }
    try {
        $storageContent = Get-Content -Path $appStoragePath -Raw -Encoding UTF8
        $storageJson = $storageContent | ConvertFrom-Json
        $storageJson | Add-Member -NotePropertyName 'agy.onboarding.lastLoginUsername' -NotePropertyValue $email -Force
        $updatedStorage = $storageJson | ConvertTo-Json -Depth 5
        Write-Utf8NoBom $appStoragePath $updatedStorage
    } catch { }
}

function Save-ProfilesDb($db) {
    $json = $db | ConvertTo-Json -Depth 10
    Write-Utf8NoBom $profilesFile $json
}

function Read-AntigravityCredential {
    foreach ($candidate in @(
        @{ Target = $credTargetUnified; User = $credUserUnified },
        @{ Target = $credTargetLegacy; User = $credUserLegacy }
    )) {
        $raw = [Win32CredMgr]::ReadGeneric($candidate.Target)
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            return [PSCustomObject]@{
                Target = $candidate.Target
                User = $candidate.User
                Raw = $raw
            }
        }
    }
    return $null
}

function Get-LiveSession {
    $cred = Read-AntigravityCredential
    if (-not $cred) {
        return $null
    }
    $raw = $cred.Raw
    try {
        $json = $raw | ConvertFrom-Json
        $email = $json.id_token_email
        if (-not $email -and $json.token -and $json.token.access_token) {
            try {
                $info = Invoke-RestMethod -Uri "https://www.googleapis.com/oauth2/v2/userinfo" -Headers @{ "Authorization" = "Bearer $($json.token.access_token)" } -TimeoutSec 2
                if ($info.email) { $email = $info.email }
            } catch { }
        }
        $expiry = $json.token.expiry
        $expiresIn = $null
        $isExpired = $false

        if ($expiry) {
            try {
                $expiryDate = [DateTime]::Parse($expiry)
                $diff = $expiryDate - [DateTime]::UtcNow
                $expiresIn = [Math]::Round($diff.TotalMinutes, 1)
                $isExpired = ($diff.TotalSeconds -le 0)
            } catch { }
        }

        $userScope = $null
        if (Test-Path $userScopePath) {
            $userScope = (Get-Content -Path $userScopePath -Raw -Encoding UTF8).Trim()
        }

        return [PSCustomObject]@{
            Raw = $raw
            Parsed = $json
            Email = $email
            AuthMethod = $json.auth_method
            WriterId = $json.writer_id
            Expiry = $expiry
            ExpiresInMinutes = $expiresIn
            IsExpired = $isExpired
            UserScope = $userScope
            CredTarget = $cred.Target
            CredUser = $cred.User
        }
    } catch {
        return $null
    }
}

function Get-LsQuota {
    $lsAddr = $env:ANTIGRAVITY_LS_ADDRESS
    $csrf = $env:ANTIGRAVITY_CSRF_TOKEN
    if (-not $lsAddr -or -not $csrf) { return $null }
    $headers = @{
        "Content-Type" = "application/json"
        "x-codeium-csrf-token" = $csrf
    }
    $url = "http://${lsAddr}/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
    try {
        $res = Invoke-RestMethod -Uri $url -Method Post -Headers $headers -Body '{"forceRefresh": true}' -TimeoutSec 10
        $summary = [ordered]@{}
        if ($res.response -and $res.response.groups) {
            foreach ($group in $res.response.groups) {
                foreach ($b in $group.buckets) {
                    $pct = [Math]::Round($b.remainingFraction * 100)
                    $pctExact = [Math]::Round($b.remainingFraction * 100, 1)
                    $summary[$b.bucketId] = [ordered]@{
                        name = $b.displayName
                        remaining = $pct
                        remainingExact = $pctExact
                        window = $b.window
                        resetTime = $b.resetTime
                        description = $b.description
                        group = $group.displayName
                    }
                }
            }
        }
        return $summary
    } catch {
        return $null
    }
}

function Get-LsUserStatus {
    $lsAddr = $env:ANTIGRAVITY_LS_ADDRESS
    $csrf = $env:ANTIGRAVITY_CSRF_TOKEN
    if (-not $lsAddr -or -not $csrf) { return $null }
    $headers = @{
        "Content-Type" = "application/json"
        "x-codeium-csrf-token" = $csrf
    }
    $url = "http://${lsAddr}/exa.language_server_pb.LanguageServerService/GetUserStatus"
    try {
        $res = Invoke-RestMethod -Uri $url -Method Post -Headers $headers -Body '{}' -TimeoutSec 5
        $us = if ($res.userStatus) { $res.userStatus } else { $res }
        $planName = if ($us.planStatus -and $us.planStatus.planInfo) { $us.planStatus.planInfo.planName } else { '' }
        $teamsTier = if ($us.planStatus -and $us.planStatus.planInfo) { $us.planStatus.planInfo.teamsTier } else { '' }
        $tierName = if ($us.userTier) { $us.userTier.name } else { '' }
        $tierId = if ($us.userTier) { $us.userTier.id } else { '' }

        $detected = 'Free'
        $all = "$planName $teamsTier $tierName $tierId".ToLowerInvariant()
        if ($all -match 'ultra') {
            $detected = 'Ultra'
        } elseif ($all -match 'pro') {
            $detected = 'Pro'
        } elseif ($all -match 'work' -or $all -match 'enterprise') {
            $detected = 'Workspace'
        }

        return [PSCustomObject]@{
            plan = $detected
            tierName = $tierName
            email = $us.email
            name = $us.name
            picture = $us.profilePictureUrl
            availablePromptCredits = if ($us.planStatus) { $us.planStatus.availablePromptCredits } else { $null }
            availableFlowCredits = if ($us.planStatus) { $us.planStatus.availableFlowCredits } else { $null }
        }
    } catch {
        return $null
    }
}

function Resolve-ProfilePlan($p, $quota = $null) {
    if ($p -and $p.plan -and -not [string]::IsNullOrWhiteSpace($p.plan)) {
        return $p.plan.Trim()
    }
    $auth = if ($p -and $p.auth_method) { $p.auth_method.ToLowerInvariant() } else { '' }
    if ($auth -eq 'workspace' -or $auth -eq 'enterprise') {
        return 'Workspace'
    }
    $q = if ($quota) { $quota } elseif ($p -and $p.quota) { $p.quota } else { $null }
    if ($q) {
        if ($q.ultra -or ($q.description -and $q.description.ToString().ToLowerInvariant() -match 'ultra')) {
            return 'Ultra'
        }
        if ($q.'3p-weekly' -or $q.'3p-5h' -or $q.'gemini-argon-wtu-weekly') {
            return 'Pro'
        }
    }
    return 'Free'
}

# --- Action Implementations ---

switch ($Action) {
    'active' {
        $live = Get-LiveSession
        if (-not $live) {
            if ($Json) {
                [PSCustomObject]@{ status = 'error'; message = 'No active Antigravity session found in Windows Credential Manager.' } | ConvertTo-Json
            } else {
                Write-Host "No active Antigravity session found." -ForegroundColor Red
            }
            return
        }

        $db = Load-ProfilesDb
        $matchedProfile = $null
        $matchedProfileObj = $null
        foreach ($prop in $db.profiles.PSObject.Properties) {
            if ($prop.Value.email -eq $live.Email) {
                $matchedProfile = $prop.Name
                $matchedProfileObj = $prop.Value
                break
            }
        }

        $matchedPlan = if ($matchedProfileObj -and $matchedProfileObj.plan) { $matchedProfileObj.plan } else { $null }
        if (-not $matchedPlan -or $matchedPlan -eq 'Free') {
            $lsUs = Get-LsUserStatus
            if ($lsUs -and $lsUs.plan -and $lsUs.plan -ne 'Free') {
                $matchedPlan = $lsUs.plan
            }
        }
        if (-not $matchedPlan) {
            $matchedPlan = Resolve-ProfilePlan $matchedProfileObj ($matchedProfileObj.quota)
        }
        $resolvedGoogleName = if ($matchedProfileObj -and $matchedProfileObj.google_name) { $matchedProfileObj.google_name } else { $matchedProfile }
        $resolvedPicture = if ($matchedProfileObj) { $matchedProfileObj.picture } else { $null }

        if (-not $matchedProfileObj -and $live.Parsed -and $live.Parsed.token -and $live.Parsed.token.access_token) {
            try {
                $info = Invoke-RestMethod -Uri "https://www.googleapis.com/oauth2/v2/userinfo" -Headers @{ "Authorization" = "Bearer $($live.Parsed.token.access_token)" } -TimeoutSec 2
                if ($info.name) { $resolvedGoogleName = $info.name }
                if ($info.picture) { $resolvedPicture = $info.picture }
            } catch { }
        }
        if (-not $resolvedGoogleName -and $live.Email) {
            $resolvedGoogleName = ($live.Email -split '@')[0]
        }

        $result = [PSCustomObject]@{
            status = 'ok'
            email = $live.Email
            profile_name = $matchedProfile
            google_name = $resolvedGoogleName
            plan = $matchedPlan
            picture = $resolvedPicture
            auth_method = $live.AuthMethod
            token_expiry = $live.Expiry
            expires_in_minutes = $live.ExpiresInMinutes
            is_expired = $live.IsExpired
            user_scope = $live.UserScope
            credential_target = $live.CredTarget
        }

        if ($Json) {
            $result | ConvertTo-Json
        } else {
            Write-Host "`n=== Antigravity Active Session ===" -ForegroundColor Cyan
            Write-Host "Google Name:  $(if ($result.google_name) { $result.google_name } else { 'N/A' })" -ForegroundColor White
            Write-Host "Email:        $($live.Email)" -ForegroundColor Green
            Write-Host "Plan:         $matchedPlan" -ForegroundColor $(if ($matchedPlan -eq 'Pro') { 'Magenta' } else { 'Gray' })
            Write-Host "Profile:      $(if ($matchedProfile) { $matchedProfile } else { '<unnamed session>' })" -ForegroundColor Yellow
            Write-Host "Auth Method:  $($live.AuthMethod)"
            if ($live.Expiry) {
                $expColor = if ($live.IsExpired) { 'Red' } else { 'Green' }
                Write-Host "Token Expiry: $($live.Expiry) (expires in $($live.ExpiresInMinutes) mins)" -ForegroundColor $expColor
            }
            if ($live.UserScope) {
                Write-Host "User Scope:   $($live.UserScope)" -ForegroundColor DarkGray
            }
            Write-Host ""
        }
    }

    'list' {
        $db = Load-ProfilesDb
        $live = Get-LiveSession
        $profiles = @()

        foreach ($prop in $db.profiles.PSObject.Properties) {
            $p = $prop.Value
            $isActive = ($live -and ($live.Email -eq $p.email))
            $q = $p.quota
            $plan = Resolve-ProfilePlan $p $q
            $profiles += [PSCustomObject]@{
                Active = if ($isActive) { "* ACTIVE" } else { "  " }
                Name = $prop.Name
                Plan = $plan
                GoogleName = if ($p.google_name) { $p.google_name } else { $prop.Name }
                Picture = $p.picture
                Email = $p.email
                Gemini5h = if ($q -and $q.'gemini-5h') { "$($q.'gemini-5h'.remaining)%" } else { "-" }
                GeminiWeekly = if ($q -and $q.'gemini-weekly') { "$($q.'gemini-weekly'.remaining)%" } else { "-" }
                Claude5h = if ($q -and $q.'3p-5h') { "$($q.'3p-5h'.remaining)%" } else { "-" }
                SavedAt = $p.saved_at
                LastSwitched = $p.last_switched
                Quota = $q
            }
        }

        if ($Json) {
            [PSCustomObject]@{
                active_profile = $db.active_profile
                live_email = if ($live) { $live.Email } else { $null }
                profiles = $profiles
            } | ConvertTo-Json -Depth 5
        } else {
            Write-Host "`n=== Saved Antigravity Profiles & Usage ===" -ForegroundColor Cyan
            if ($profiles.Count -eq 0) {
                Write-Host "No profiles saved yet. Run 'account-switcher save <name>' to save current session." -ForegroundColor Yellow
            } else {
                $profiles | Select-Object Active, Name, Plan, Email, Gemini5h, GeminiWeekly, Claude5h | Format-Table -AutoSize
            }
            Write-Host ""
        }
    }

    { $_ -in 'quota', 'usage', 'sync-quotas' } {
        $db = Load-ProfilesDb
        $live = Get-LiveSession
        $lsUs = Get-LsUserStatus
        $activeQuota = Get-LsQuota
        $nowIso = (Get-Date).ToString("o")
        $syncedProfile = $null
        $resetClearedCount = 0

        $authEmail = if ($lsUs -and $lsUs.email) { $lsUs.email } elseif (-not $lsUs -and $live -and $live.Email) { $live.Email } else { $null }
        if ($activeQuota -and $authEmail) {
            foreach ($prop in $db.profiles.PSObject.Properties) {
                $p = $prop.Value
                if ($p.email -and $p.email.Equals($authEmail, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $p | Add-Member -NotePropertyName "quota" -NotePropertyValue $activeQuota -Force
                    $p | Add-Member -NotePropertyName "quota_updated_at" -NotePropertyValue $nowIso -Force
                    if ($lsUs -and $lsUs.plan -and $lsUs.plan -ne 'Free') {
                        $p | Add-Member -NotePropertyName "plan" -NotePropertyValue $lsUs.plan -Force
                    }
                    $syncedProfile = $prop.Name
                    break
                }
            }
        }

        # Roll over expired cached quota windows on inactive accounts without touching live auth
        $utcNow = [DateTimeOffset]::UtcNow
        foreach ($prop in $db.profiles.PSObject.Properties) {
            if ($syncedProfile -and $prop.Name -eq $syncedProfile) { continue }
            $p = $prop.Value
            if (-not $p.quota) { continue }
            foreach ($bProp in $p.quota.PSObject.Properties) {
                $b = $bProp.Value
                if ($b -and $b.resetTime) {
                    try {
                        $rt = [DateTimeOffset]::Parse($b.resetTime)
                        if ($rt -le $utcNow -and ([double]$b.remaining) -lt 100) {
                            $b | Add-Member -NotePropertyName "remaining" -NotePropertyValue 100 -Force
                            $b | Add-Member -NotePropertyName "remainingExact" -NotePropertyValue 100 -Force
                            $b | Add-Member -NotePropertyName "autoReset" -NotePropertyValue $true -Force
                            $resetClearedCount++
                        }
                    } catch { }
                }
            }
        }

        if ($syncedProfile -or $resetClearedCount -gt 0) {
            Save-ProfilesDb $db
        }

        $results = @()
        foreach ($prop in $db.profiles.PSObject.Properties) {
            $p = $prop.Value
            $isActive = ($live -and $p.email -and ($live.Email -eq $p.email))
            $q = $p.quota
            $plan = Resolve-ProfilePlan $p $q
            $results += [PSCustomObject]@{
                Active = if ($isActive) { "* ACTIVE" } else { "  " }
                Name = $prop.Name
                Plan = $plan
                Email = $p.email
                Gemini5h = if ($q -and $q.'gemini-5h') { "$($q.'gemini-5h'.remaining)%" } else { "N/A" }
                GeminiWeekly = if ($q -and $q.'gemini-weekly') { "$($q.'gemini-weekly'.remaining)%" } else { "N/A" }
                Claude5h = if ($q -and $q.'3p-5h') { "$($q.'3p-5h'.remaining)%" } else { "N/A" }
                ClaudeWeekly = if ($q -and $q.'3p-weekly') { "$($q.'3p-weekly'.remaining)%" } else { "N/A" }
                FullQuota = $q
            }
        }

        if ($Json) {
            [PSCustomObject]@{
                status = 'ok'
                synced_profile = $syncedProfile
                reset_cleared_count = $resetClearedCount
                ls_connected = [bool]($activeQuota -or $lsUs)
                profiles = $results
            } | ConvertTo-Json -Depth 6
        } else {
            Write-Host "`n=== Google Antigravity Usage / Quota Status ===" -ForegroundColor Cyan
            $results | Select-Object Active, Name, Plan, Email, Gemini5h, GeminiWeekly, Claude5h, ClaudeWeekly | Format-Table -AutoSize
            Write-Host ""
        }
    }

    'save' {
        $live = Get-LiveSession
        if (-not $live) {
            Write-Error "Cannot save: No active Antigravity session found in Credential Manager."
            return
        }

        $googleName = $null
        $picture = $null
        try {
            $token = $live.Parsed.token.access_token
            if ($token) {
                $info = Invoke-RestMethod -Uri "https://www.googleapis.com/oauth2/v2/userinfo" -Headers @{ "Authorization" = "Bearer $token" } -TimeoutSec 5
                $googleName = $info.name
                $picture = $info.picture
            }
        } catch { }

        $lsUs = Get-LsUserStatus
        $q = Get-LsQuota
        $resolvedEmail = if ($live.Email) { $live.Email } elseif ($lsUs -and $lsUs.email) { $lsUs.email } else { $null }
        if (-not $googleName -and $lsUs -and $lsUs.name) { $googleName = $lsUs.name }
        if (-not $picture -and $lsUs -and $lsUs.picture) { $picture = $lsUs.picture }

        $profileName = $Name
        if ([string]::IsNullOrWhiteSpace($profileName)) {
            $profileName = if ($googleName) { $googleName } elseif ($resolvedEmail) { ($resolvedEmail -split '@')[0] } else { 'Account' }
        }
        $profileName = $profileName.Trim()

        $db = Load-ProfilesDb
        $existing = $db.profiles.PSObject.Properties[$profileName]
        if ($existing -and -not $Force) {
            Write-Host "Profile '$profileName' already exists. Use -Force to overwrite." -ForegroundColor Yellow
            return
        }

        $detectedPlan = 'Free'
        if ($lsUs -and $lsUs.plan -and $lsUs.plan -ne 'Free') {
            $detectedPlan = $lsUs.plan
        } else {
            $detectedPlan = Resolve-ProfilePlan $null $q
        }

        $nowIso = (Get-Date).ToString("o")
        $profileData = [PSCustomObject]@{
            name = $profileName
            google_name = $googleName
            picture = $picture
            email = $resolvedEmail
            plan = $detectedPlan
            auth_method = $live.AuthMethod
            writer_id = $live.WriterId
            credential_blob = $live.Raw
            credential_target = $live.CredTarget
            user_scope = $live.UserScope
            quota = $q
            quota_updated_at = if ($q) { $nowIso } else { $null }
            saved_at = $nowIso
            last_switched = $nowIso
        }

        if (-not $db.profiles) {
            $db.profiles = [PSCustomObject]@{}
        }
        if ($db.profiles.PSObject.Properties[$profileName]) {
            $db.profiles.PSObject.Properties[$profileName].Value = $profileData
        } else {
            $db.profiles | Add-Member -MemberType NoteProperty -Name $profileName -Value $profileData
        }
        $db.active_profile = $profileName
        Save-ProfilesDb $db

        if ($Json) {
            [PSCustomObject]@{ status = 'saved'; profile = $profileName; email = $resolvedEmail; plan = $detectedPlan } | ConvertTo-Json
        } else {
            Write-Host "`nSuccessfully saved profile '$profileName' ($resolvedEmail) [$detectedPlan]!" -ForegroundColor Green
            Write-Host ""
        }
    }

    'switch' {
        if ([string]::IsNullOrWhiteSpace($Name)) {
            Write-Error "Please specify a profile name or email to switch to: account-switcher switch <name>"
            return
        }

        $db = Load-ProfilesDb
        $targetProfile = $null
        $targetKey = $null

        # Robust case-insensitive search by key, alias name, email, or Google display name
        $cleanName = $Name.Trim()
        foreach ($prop in $db.profiles.PSObject.Properties) {
            $p = $prop.Value
            if ($prop.Name.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase) -or
                ($p.name -and $p.name.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase)) -or
                ($p.email -and $p.email.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase)) -or
                ($p.google_name -and $p.google_name.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase))) {
                $targetProfile = $p
                $targetKey = $prop.Name
                break
            }
        }

        # Fallback partial search
        if (-not $targetProfile) {
            foreach ($prop in $db.profiles.PSObject.Properties) {
                $p = $prop.Value
                if ($prop.Name -like "*$cleanName*" -or 
                    ($p.name -and $p.name -like "*$cleanName*") -or 
                    ($p.email -and $p.email -like "*$cleanName*") -or 
                    ($p.google_name -and $p.google_name -like "*$cleanName*")) {
                    $targetProfile = $p
                    $targetKey = $prop.Name
                    break
                }
            }
        }

        if (-not $targetProfile) {
            Write-Error "Profile '$Name' not found. Run 'account-switcher list' to see available profiles."
            return
        }

        # 1. Write target credential blob to Windows Credential Manager (unified preferred when active)
        $useUnified = (Test-Path $unifiedSessionPath) -or [bool]([Win32CredMgr]::ReadGeneric($credTargetUnified)) -or ($targetProfile.credential_target -eq $credTargetUnified)
        $writeTarget = if ($useUnified) { $credTargetUnified } else { $credTargetLegacy }
        $writeUser = if ($useUnified) { $credUserUnified } else { $credUserLegacy }
        $otherTarget = if ($useUnified) { $credTargetLegacy } else { $credTargetUnified }
        $ok = [Win32CredMgr]::WriteGeneric($writeTarget, $writeUser, $targetProfile.credential_blob)
        if (-not $ok) {
            Write-Error "Failed to update Windows Credential Manager ($writeTarget)."
            return
        }
        [Win32CredMgr]::DeleteGeneric($otherTarget) | Out-Null

        # 2. Update or clear user_scope so old account scope does not linger
        if ($targetProfile.user_scope) {
            if (Test-Path (Split-Path $userScopePath)) {
                Write-Utf8NoBom $userScopePath $targetProfile.user_scope
            }
        } elseif (Test-Path $userScopePath) {
            Remove-Item -Path $userScopePath -Force -ErrorAction SilentlyContinue
        }

        # 3. Update Antigravity app_storage.json lastLoginUsername
        Set-AppStorageLoginUsername $(if ($targetProfile.email) { $targetProfile.email } else { '' })

        # 4. Update CLI usage email
        if ($targetProfile.email -and (Test-Path $cliUsagePath)) {
            try {
                $cliContent = Get-Content -Path $cliUsagePath -Raw -Encoding UTF8
                $cliJson = $cliContent | ConvertFrom-Json
                $cliJson | Add-Member -NotePropertyName 'email' -NotePropertyValue $targetProfile.email -Force
                $updatedCli = $cliJson | ConvertTo-Json -Depth 5
                Write-Utf8NoBom $cliUsagePath $updatedCli
            } catch { }
        }

        # 5. Record state
        $targetProfile.last_switched = (Get-Date).ToString("o")
        $db.active_profile = $targetKey
        Save-ProfilesDb $db

        # 6. Ensure Account Switcher tab remains pinned as first tab and panel is open
        $pinScript = Join-Path $PSScriptRoot "pin-tab.ps1"
        if (Test-Path $pinScript) {
            try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $pinScript | Out-Null } catch { }
        }

        # 7. Restart or reload Antigravity desktop window (unless -NoReload is set)
        $mode = if ($Restart) { 'restart' } elseif ($db.settings -and $db.settings.switch_mode) { $db.settings.switch_mode } else { 'restart' }
        if (-not $NoReload) {
            if ($mode -eq 'restart') {
                Invoke-AntigravityRestart -Email $(if ($targetProfile.email) { $targetProfile.email } else { '' }) -DryRun:$DryRun | Out-Null
            } else {
                Invoke-AntigravityReload -DryRun:$DryRun | Out-Null
            }
        }

        if ($Json) {
            [PSCustomObject]@{ status = 'switched'; profile = $targetKey; email = $targetProfile.email; reloaded = (-not $NoReload); refresh_mode = $mode } | ConvertTo-Json
        } else {
            Write-Host "`nSwitched active account to '$targetKey' ($($targetProfile.email))!" -ForegroundColor Green
            if (-not $NoReload) {
                Write-Host "Refresh mode triggered: $mode" -ForegroundColor Cyan
            }
            Write-Host ""
        }
    }

    'reload' {
        $res = Invoke-AntigravityReload -DryRun:$DryRun
        if ($Json) {
            [PSCustomObject]@{
                status = if ($res.Success) { 'reloaded' } else { 'failed' }
                success = [bool]$res.Success
                hwnd = $res.Hwnd
                title = $res.Title
                foreground_verified = [bool]$res.ForegroundVerified
                dry_run = [bool]$res.DryRun
                error = $res.Error
            } | ConvertTo-Json
        } else {
            Write-Host "Antigravity window reload (Ctrl+R): $($res.Success) (HWND=$($res.Hwnd), FG=$($res.ForegroundVerified), Title='$($res.Title)')" -ForegroundColor $(if ($res.Success) { 'Green' } else { 'Red' })
        }
    }

    'restart' {
        $db = Load-ProfilesDb
        $activeEmail = ''
        if ($db.active_profile -and $db.profiles.PSObject.Properties[$db.active_profile]) {
            $activeEmail = $db.profiles.PSObject.Properties[$db.active_profile].Value.email
        }
        if (-not $activeEmail) {
            $live = Get-LiveSession
            if ($live -and $live.Email) { $activeEmail = $live.Email }
        }
        $res = Invoke-AntigravityRestart -Email $activeEmail -DryRun:$DryRun
        if ($Json) {
            $res | ConvertTo-Json -Depth 4
        } else {
            Write-Host "Antigravity restart invoked ($($res | ConvertTo-Json -Compress))" -ForegroundColor Cyan
        }
    }

    'set-plan' {
        if ([string]::IsNullOrWhiteSpace($Name)) {
            Write-Error "Please specify profile name: account-switcher set-plan <name> <plan>"
            return
        }
        $targetPlan = if ($Plan) { $Plan } else { 'Pro' }
        $db = Load-ProfilesDb

        $targetKey = $null
        $cleanName = $Name.Trim()
        foreach ($prop in $db.profiles.PSObject.Properties) {
            $p = $prop.Value
            if ($prop.Name.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase) -or
                ($p.name -and $p.name.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase)) -or
                ($p.email -and $p.email.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase)) -or
                ($p.google_name -and $p.google_name.Equals($cleanName, [System.StringComparison]::OrdinalIgnoreCase))) {
                $targetKey = $prop.Name
                break
            }
        }

        if (-not $targetKey) {
            Write-Error "Profile '$Name' does not exist."
            return
        }
        $db.profiles.$targetKey | Add-Member -NotePropertyName "plan" -NotePropertyValue $targetPlan -Force
        Save-ProfilesDb $db
        if ($Json) {
            [PSCustomObject]@{ status = 'ok'; name = $targetKey; plan = $targetPlan } | ConvertTo-Json
        } else {
            Write-Host "Set plan for profile '$targetKey' to '$targetPlan'." -ForegroundColor Green
        }
    }

    { $_ -in 'delete', 'remove' } {
        if ([string]::IsNullOrWhiteSpace($Name)) {
            Write-Error "Please specify profile name to delete: account-switcher delete <name>"
            return
        }
        $db = Load-ProfilesDb
        if (-not $db.profiles.PSObject.Properties[$Name]) {
            Write-Error "Profile '$Name' does not exist."
            return
        }

        $email = $db.profiles.PSObject.Properties[$Name].Value.email
        $newProfiles = [PSCustomObject]@{}
        foreach ($prop in $db.profiles.PSObject.Properties) {
            if ($prop.Name -ne $Name) {
                $newProfiles | Add-Member -MemberType NoteProperty -Name $prop.Name -Value $prop.Value
            }
        }
        $db.profiles = $newProfiles
        if ($db.active_profile -eq $Name) {
            $db.active_profile = ''
        }
        Save-ProfilesDb $db

        if ($Json) {
            [PSCustomObject]@{ status = 'deleted'; profile = $Name; email = $email } | ConvertTo-Json
        } else {
            Write-Host "Profile '$Name' ($email) removed successfully." -ForegroundColor Green
        }
    }

    'next' {
        # Auto-failover / rotate to next profile in pool
        $db = Load-ProfilesDb
        $live = Get-LiveSession
        $allKeys = @($db.profiles.PSObject.Properties | ForEach-Object { $_.Name })
        if ($allKeys.Count -le 1) {
            Write-Error "Need at least 2 saved profiles to rotate. Saved profiles: $($allKeys.Count)"
            return
        }

        $currentIndex = -1
        for ($i = 0; $i -lt $allKeys.Count; $i++) {
            $key = $allKeys[$i]
            if ($live -and $db.profiles.$key.email -eq $live.Email) {
                $currentIndex = $i
                break
            }
        }

        $nextIndex = ($currentIndex + 1) % $allKeys.Count
        $nextKey = $allKeys[$nextIndex]

        & $PSCommandPath -Action switch -Name $nextKey -Json:$Json -NoReload:$NoReload
    }

    'export' {
        $exportPath = $Path
        if ([string]::IsNullOrWhiteSpace($exportPath)) {
            $exportPath = Join-Path $configDir 'profiles_backup.json'
        }
        $db = Load-ProfilesDb
        Write-Utf8NoBom $exportPath ($db | ConvertTo-Json -Depth 10)
        Write-Host "Exported profiles to: $exportPath" -ForegroundColor Green
    }

    'import' {
        if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path $Path)) {
            Write-Error "Please specify a valid file path to import: -Path <file.json>"
            return
        }
        $imported = Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        $db = Load-ProfilesDb
        foreach ($prop in $imported.profiles.PSObject.Properties) {
            if ($db.profiles.PSObject.Properties[$prop.Name]) {
                if ($Force) {
                    $db.profiles.PSObject.Properties[$prop.Name].Value = $prop.Value
                }
            } else {
                $db.profiles | Add-Member -MemberType NoteProperty -Name $prop.Name -Value $prop.Value
            }
        }
        Save-ProfilesDb $db
        Write-Host "Profiles imported successfully from $Path." -ForegroundColor Green
    }

    'prepare-signin' {
        $live = Get-LiveSession
        $savedCurrent = $false
        if ($live -and $live.Email) {
            $db = Load-ProfilesDb
            $alreadySaved = $false
            foreach ($prop in $db.profiles.PSObject.Properties) {
                if ($prop.Value.email -and $prop.Value.email.Equals($live.Email, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $alreadySaved = $true
                    break
                }
            }
            if (-not $alreadySaved) {
                & $PSCommandPath -Action save -Force -Json | Out-Null
                $savedCurrent = $true
            }
        }

        [Win32CredMgr]::DeleteGeneric($credTargetUnified) | Out-Null
        [Win32CredMgr]::DeleteGeneric($credTargetLegacy) | Out-Null
        if (Test-Path $userScopePath) {
            Remove-Item -Path $userScopePath -Force -ErrorAction SilentlyContinue
        }
        Set-AppStorageLoginUsername ''

        $db = Load-ProfilesDb
        $mode = if ($Restart) { 'restart' } elseif ($db.settings -and $db.settings.switch_mode) { $db.settings.switch_mode } else { 'restart' }
        if (-not $NoReload) {
            if ($mode -eq 'restart') {
                Invoke-AntigravityRestart -DryRun:$DryRun | Out-Null
            } else {
                Invoke-AntigravityReload -DryRun:$DryRun | Out-Null
            }
        }

        if ($Json) {
            [PSCustomObject]@{
                status = 'ready_for_signin'
                saved_previous = $savedCurrent
                previous_email = if ($live) { $live.Email } else { $null }
                reloaded = (-not $NoReload)
                refresh_mode = $mode
            } | ConvertTo-Json
        } else {
            Write-Host "`nActive session cleared (existing account safeguarded in pool)." -ForegroundColor Green
            Write-Host "Complete Google Sign-In in Antigravity, then run 'agy-account save <name>'." -ForegroundColor Cyan
        }
    }

    { $_ -in 'pin-tab', 'pin' } {
        $pinScript = Join-Path $PSScriptRoot "pin-tab.ps1"
        if (Test-Path $pinScript) {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $pinScript
        } else {
            Write-Error "pin-tab.ps1 not found at $pinScript"
        }
    }

    'help' {
        Write-Host @"
Antigravity Account Switcher CLI
Usage:
  account-switcher active                     # Show current active account
  account-switcher list                       # List all saved profiles in pool
  account-switcher save [name] [-Force]       # Save current session as a named profile
  account-switcher switch <name>              # Switch active account to profile
  account-switcher next                       # Rotate to next account in pool (rate limit failover)
  account-switcher prepare-signin             # Safeguard current account and reload to Google sign-in
  account-switcher delete <name>              # Remove a profile from pool
  account-switcher export [-Path <file>]      # Backup profiles
  account-switcher import -Path <file>        # Restore profiles
Flags:
  -Json    Output machine-readable JSON
  -Force   Overwrite profile if exists
"@ -ForegroundColor Cyan
    }
}
