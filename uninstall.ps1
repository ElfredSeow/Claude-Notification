<#
.SYNOPSIS
    Uninstalls the Claude Code desktop-notification hook.

.DESCRIPTION
    Reverts everything install.ps1 did:
      * removes this tool's Stop + UserPromptSubmit hooks from settings.json
        (leaving any unrelated hooks/settings untouched),
      * deletes the deployed scripts and per-session state,
      * unregisters the "claudecodefocus:" URL protocol.

    Use -RestoreBackup to instead restore settings.json wholesale from the
    backup captured at first install (exact "before" state).

.PARAMETER Root
    The Claude config root. Defaults to %USERPROFILE%\.claude.

.PARAMETER RestoreBackup
    Restore settings.json from the install-time backup instead of surgically
    removing only this tool's entries.

.PARAMETER SkipProtocol
    Do not touch the registry (used for isolated testing).
#>
[CmdletBinding()]
param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude'),
    [switch]$RestoreBackup,
    [switch]$SkipProtocol
)

$ErrorActionPreference = 'Stop'
$Scheme = 'claudecodefocus'
$Base = Join-Path $Root 'hooks\claude-notify'
$SettingsPath = Join-Path $Root 'settings.json'
$BackupPath = Join-Path $Base 'settings.backup.json'

function ConvertTo-HashtableDeep {
    param($Object)
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        $h = [ordered]@{}
        foreach ($p in $Object.PSObject.Properties) { $h[$p.Name] = ConvertTo-HashtableDeep $p.Value }
        return $h
    } elseif ($Object -is [System.Collections.IEnumerable] -and $Object -isnot [string]) {
        $arr = @()
        foreach ($item in $Object) { $arr += , (ConvertTo-HashtableDeep $item) }
        return , $arr
    } else {
        return $Object
    }
}

function Test-IsOurGroup {
    param($Group)
    foreach ($hk in @($Group.hooks)) {
        $txt = "$($hk.command) $(@($hk.args) -join ' ')"
        if ($txt -like '*claude-notify*') { return $true }
    }
    return $false
}

Write-Host "Claude Code notification uninstaller" -ForegroundColor Cyan
Write-Host "  Root: $Root"

# --- settings.json ---------------------------------------------------------
if ($RestoreBackup -and (Test-Path -LiteralPath $BackupPath)) {
    Copy-Item -LiteralPath $BackupPath -Destination $SettingsPath -Force
    Write-Host "  Restored settings.json from backup." -ForegroundColor Green
} elseif (Test-Path -LiteralPath $SettingsPath) {
    $settings = ConvertTo-HashtableDeep (Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json)
    if ($settings -is [System.Collections.IDictionary] -and $settings.Contains('hooks')) {
        foreach ($evt in @('Stop', 'UserPromptSubmit')) {
            if ($settings['hooks'].Contains($evt)) {
                $kept = @()
                foreach ($grp in @($settings['hooks'][$evt])) {
                    if (-not (Test-IsOurGroup $grp)) { $kept += $grp }
                }
                if ($kept.Count -gt 0) { $settings['hooks'][$evt] = , $kept } else { $settings['hooks'].Remove($evt) }
            }
        }
        if ($settings['hooks'].Count -eq 0) { $settings.Remove('hooks') }
        $json = $settings | ConvertTo-Json -Depth 20
        Set-Content -LiteralPath $SettingsPath -Value $json -Encoding UTF8
        Write-Host "  Removed notification hooks from settings.json."
    } else {
        Write-Host "  No hooks found in settings.json; nothing to remove."
    }
} else {
    Write-Host "  settings.json not found; skipping."
}

# --- protocol --------------------------------------------------------------
if (-not $SkipProtocol) {
    $key = "HKCU:\Software\Classes\$Scheme"
    if (Test-Path -LiteralPath $key) {
        Remove-Item -LiteralPath $key -Recurse -Force
        Write-Host "  Unregistered '$Scheme`:' protocol."
    }
}

# --- scripts + state -------------------------------------------------------
if (Test-Path -LiteralPath $Base) {
    Remove-Item -LiteralPath $Base -Recurse -Force
    Write-Host "  Deleted $Base"
}

# Also clean up the legacy single-file hook, if it lingers.
$legacy = Join-Path $Root 'hooks\claude-notify.ps1'
if (Test-Path -LiteralPath $legacy) { Remove-Item -LiteralPath $legacy -Force }

Write-Host ""
Write-Host "Uninstalled. Open /hooks in Claude Code (or restart it) to unload." -ForegroundColor Green
