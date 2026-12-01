# pin-tab.ps1 - Configure Antigravity to always open Account Switcher on startup and pin it at tab 0
[CmdletBinding()]
param()

$appStoragePath = Join-Path $env:APPDATA 'Antigravity\app_storage.json'
if (-not (Test-Path $appStoragePath)) {
    Write-Host "app_storage.json not found at $appStoragePath"
    exit 0
}

try {
    $raw = [System.IO.File]::ReadAllText($appStoragePath, [System.Text.Encoding]::UTF8)
    $storage = $raw | ConvertFrom-Json

    $tabId = 'sidecar__account-switcher/account_switcher__/'
    $sidecarTab = [PSCustomObject]@{
        id = $tabId
        pinned = $true
        isPinned = $true
        content = [PSCustomObject]@{
            type = 'sidecarView'
            sidecarView = [PSCustomObject]@{
                sidecarId = 'account-switcher/account_switcher'
                path = '/'
                title = 'Account Switcher'
            }
        }
    }

    # 1. Update aux-pane-v2-session
    $v2SessionJson = $storage.'aux-pane-v2-session'
    $v2Session = if ($v2SessionJson) { $v2SessionJson | ConvertFrom-Json } else { [PSCustomObject]@{ version = 1; conversationPanes = [PSCustomObject]@{}; newConversationPanes = [PSCustomObject]@{} } }

    if (-not $v2Session.conversationPanes) {
        $v2Session | Add-Member -NotePropertyName 'conversationPanes' -NotePropertyValue ([PSCustomObject]@{}) -Force
    }

    # Ensure sidecar tab is the FIRST tab (index 0) in each conversation pane and isPaneOpen is true
    foreach ($prop in $v2Session.conversationPanes.PSObject.Properties) {
        $pane = $prop.Value
        $existingTabs = @()
        if ($pane.tabs) {
            foreach ($t in $pane.tabs) {
                if ($t.id -ne $tabId) {
                    $existingTabs += $t
                }
            }
        }
        $pane.tabs = @($sidecarTab) + $existingTabs
        $pane | Add-Member -NotePropertyName 'activeTabId' -NotePropertyValue $tabId -Force
        $pane | Add-Member -NotePropertyName 'isPaneOpen' -NotePropertyValue $true -Force

        $order = @($tabId)
        if ($pane.tabOrder) {
            foreach ($to in $pane.tabOrder) {
                if ($to -ne $tabId) { $order += $to }
            }
        }
        $pane | Add-Member -NotePropertyName 'tabOrder' -NotePropertyValue $order -Force
    }

    # Update newConversationPanes so newly created conversations and app restarts always show Account Switcher
    $v2Session | Add-Member -NotePropertyName 'newConversationPanes' -NotePropertyValue ([PSCustomObject]@{
        tabs = @($sidecarTab)
        activeTabId = $tabId
        tabOrder = @($tabId)
        isPaneOpen = $true
    }) -Force

    $storage | Add-Member -NotePropertyName 'aux-pane-v2-session' -NotePropertyValue ($v2Session | ConvertTo-Json -Depth 10 -Compress) -Force

    # 2. Update aux-pane-session
    $paneSessionJson = $storage.'aux-pane-session'
    $paneSession = if ($paneSessionJson) { $paneSessionJson | ConvertFrom-Json } else { [PSCustomObject]@{ conversationPanes = [PSCustomObject]@{}; newConversationPanes = [PSCustomObject]@{} } }

    if (-not $paneSession.conversationPanes) {
        $paneSession | Add-Member -NotePropertyName 'conversationPanes' -NotePropertyValue ([PSCustomObject]@{}) -Force
    }

    foreach ($prop in $paneSession.conversationPanes.PSObject.Properties) {
        $pane = $prop.Value
        $existing = @()
        if ($pane.tabs) {
            foreach ($t in $pane.tabs) {
                if ($t -ne $tabId) { $existing += $t }
            }
        }
        $pane.tabs = @($tabId) + $existing
        $pane | Add-Member -NotePropertyName 'activeTabId' -NotePropertyValue $tabId -Force
        $pane | Add-Member -NotePropertyName 'isPaneOpen' -NotePropertyValue $true -Force
    }

    $paneSession | Add-Member -NotePropertyName 'newConversationPanes' -NotePropertyValue ([PSCustomObject]@{
        tabs = @($tabId)
        activeTabId = $tabId
        isPaneOpen = $true
    }) -Force

    $storage | Add-Member -NotePropertyName 'aux-pane-session' -NotePropertyValue ($paneSession | ConvertTo-Json -Depth 10 -Compress) -Force

    # 3. Ensure auxPaneWidth is open and comfortable
    if (-not $storage.auxPaneWidth -or [double]$storage.auxPaneWidth -lt 20) {
        $storage | Add-Member -NotePropertyName 'auxPaneWidth' -NotePropertyValue '29.0' -Force
    }

    # 4. Save back to disk (UTF-8 without BOM so Electron JSON.parse succeeds)
    $updatedJson = $storage | ConvertTo-Json -Depth 10
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($appStoragePath, $updatedJson, $utf8NoBom)
    Write-Host "Successfully configured Account Switcher to always show and pin on startup!" -ForegroundColor Green
} catch {
    Write-Error "Error updating app_storage.json: $_"
}
