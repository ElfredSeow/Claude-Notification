<#
.SYNOPSIS
    Installs the Claude Code desktop-notification hook.

.DESCRIPTION
    Deploys three PowerShell hook scripts under <root>\hooks\claude-notify,
    wires them into settings.json (Stop + UserPromptSubmit hooks), and
    registers a per-user "claudecodefocus:" URL protocol so that clicking a
    notification focuses the window the session is running in.

    Safe to re-run: existing entries for this tool are replaced, not
    duplicated. The first run backs up settings.json so uninstall.ps1 can
    restore it exactly.

.PARAMETER Root
    The Claude config root. Defaults to %USERPROFILE%\.claude.

.PARAMETER SkipProtocol
    Do not touch the registry (used for isolated testing).

.PARAMETER ExtractScriptsOnly
    Only write the hook scripts to disk, then exit. No settings/registry
    changes. Useful for inspecting the deployed scripts.
#>
[CmdletBinding()]
param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude'),
    [switch]$SkipProtocol,
    [switch]$ExtractScriptsOnly
)

$ErrorActionPreference = 'Stop'
$Scheme = 'claudecodefocus'
$Base = Join-Path $Root 'hooks\claude-notify'
$StateDir = Join-Path $Base 'state'
$SettingsPath = Join-Path $Root 'settings.json'
$BackupPath = Join-Path $Base 'settings.backup.json'

$NotifyPath = Join-Path $Base 'notify.ps1'
$CapturePath = Join-Path $Base 'capture-window.ps1'
$FocusPath = Join-Path $Base 'focus.ps1'

# ---------------------------------------------------------------------------
# Hook script bodies (single source of truth). Wrapped in single-quoted
# here-strings so nothing inside is interpreted.
# ---------------------------------------------------------------------------

$NotifyScript = @'
#Requires -Version 5
# Claude Code Stop hook: show a desktop notification with a preview of
# Claude's final reply. Clicking the toast focuses the session's window.
$ErrorActionPreference = 'Stop'
$Scheme = 'claudecodefocus'
$Base = Split-Path -Parent $MyInvocation.MyCommand.Path
$StateDir = Join-Path $Base 'state'

function Get-Preview {
    param($TranscriptPath)
    if (-not $TranscriptPath -or -not (Test-Path -LiteralPath $TranscriptPath)) { return $null }
    $lines = Get-Content -LiteralPath $TranscriptPath
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $line = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $obj = $line | ConvertFrom-Json } catch { continue }
        if ($obj.type -ne 'assistant') { continue }
        $content = $obj.message.content
        if (-not $content) { continue }
        $texts = @()
        foreach ($block in $content) {
            if ($block.type -eq 'text' -and $block.text) { $texts += $block.text }
        }
        if ($texts.Count -gt 0) { return ($texts -join ' ') }
    }
    return $null
}

function Show-Toast {
    param([string]$Title, [string]$Body, [string]$Attribution, [string]$LaunchArg)
    $esc = { param($s) if ($null -eq $s) { '' } else { [System.Security.SecurityElement]::Escape($s) } }
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]

        $attrXml = ''
        if ($Attribution) { $attrXml = "<text placement=""attribution"">$(& $esc $Attribution)</text>" }
        $activation = ''
        if ($LaunchArg) { $activation = " activationType=""protocol"" launch=""$(& $esc $LaunchArg)""" }
        $xml = "<toast$activation><visual><binding template=""ToastGeneric""><text>$(& $esc $Title)</text><text>$(& $esc $Body)</text>$attrXml</binding></visual></toast>"

        $doc = [Windows.Data.Xml.Dom.XmlDocument]::new()
        $doc.LoadXml($xml)
        $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        $toast = [Windows.UI.Notifications.ToastNotification]::new($doc)
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
        return
    } catch { }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $ni = New-Object System.Windows.Forms.NotifyIcon
        $ni.Icon = [System.Drawing.SystemIcons]::Information
        $ni.BalloonTipTitle = $Title
        $ni.BalloonTipText = $Body
        $ni.Visible = $true
        $ni.ShowBalloonTip(10000)
        Start-Sleep -Seconds 6
        $ni.Dispose()
    } catch { }
}

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $hook = $raw | ConvertFrom-Json } catch { exit 0 }

$preview = Get-Preview -TranscriptPath $hook.transcript_path
if ([string]::IsNullOrWhiteSpace($preview)) { $preview = 'Claude has finished responding.' }
$preview = ($preview -replace '\s+', ' ').Trim()
$max = 220
if ($preview.Length -gt $max) { $preview = $preview.Substring(0, $max).TrimEnd() + [char]0x2026 }

$project = ''
if ($hook.cwd) { $project = Split-Path -Leaf $hook.cwd }

$launch = $null
if ($hook.session_id) {
    $hf = Join-Path $StateDir ("{0}.hwnd" -f $hook.session_id)
    if (Test-Path -LiteralPath $hf) {
        $hwnd = (Get-Content -LiteralPath $hf -Raw).Trim()
        if ($hwnd -match '^\d+$' -and $hwnd -ne '0') { $launch = "${Scheme}:$hwnd" }
    }
}

Show-Toast -Title 'Claude Code' -Body $preview -Attribution $project -LaunchArg $launch
exit 0
'@

$CaptureScript = @'
#Requires -Version 5
# Claude Code UserPromptSubmit hook: record which window is in the
# foreground when a prompt is submitted, keyed by session id, so the Stop
# notification can focus it on click.
$ErrorActionPreference = 'SilentlyContinue'
$Base = Split-Path -Parent $MyInvocation.MyCommand.Path
$StateDir = Join-Path $Base 'state'

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $hook = $raw | ConvertFrom-Json } catch { exit 0 }
if (-not $hook.session_id) { exit 0 }

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Fg {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
}
"@
$hwnd = [Fg]::GetForegroundWindow()
if ($hwnd -eq [IntPtr]::Zero) { exit 0 }

if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Force -Path $StateDir | Out-Null }

# Prune stale captures (older than 14 days) so state does not grow forever.
Get-ChildItem -LiteralPath $StateDir -Filter '*.hwnd' -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

$hf = Join-Path $StateDir ("{0}.hwnd" -f $hook.session_id)
([Int64]$hwnd).ToString() | Set-Content -LiteralPath $hf -Encoding ASCII -NoNewline
exit 0
'@

$FocusScript = @'
#Requires -Version 5
# Protocol handler for claudecodefocus:<HWND>. Restores and foregrounds the
# target window. Invoked by Windows when the Stop toast is clicked.
param([string]$Arg)
$ErrorActionPreference = 'SilentlyContinue'

if (-not $Arg) { exit 0 }
$m = [regex]::Match($Arg, '(\d+)')
if (-not $m.Success) { exit 0 }
$hwndVal = [Int64]$m.Value
if ($hwndVal -le 0) { exit 0 }
$hwnd = [IntPtr]$hwndVal

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Win {
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    public const int SW_RESTORE = 9;
    public static void Focus(IntPtr h) {
        if (!IsWindow(h)) { return; }
        if (IsIconic(h)) { ShowWindow(h, SW_RESTORE); }
        IntPtr fg = GetForegroundWindow();
        uint pidA = 0; uint pidB = 0;
        uint fgThread = GetWindowThreadProcessId(fg, out pidA);
        uint thisThread = GetCurrentThreadId();
        uint tgtThread = GetWindowThreadProcessId(h, out pidB);
        AttachThreadInput(thisThread, fgThread, true);
        AttachThreadInput(thisThread, tgtThread, true);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        AttachThreadInput(thisThread, tgtThread, false);
        AttachThreadInput(thisThread, fgThread, false);
    }
}
"@
[Win]::Focus($hwnd)
exit 0
'@

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Write-HookScripts {
    New-Item -ItemType Directory -Force -Path $Base | Out-Null
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    Set-Content -LiteralPath $NotifyPath  -Value $NotifyScript  -Encoding UTF8
    Set-Content -LiteralPath $CapturePath -Value $CaptureScript -Encoding UTF8
    Set-Content -LiteralPath $FocusPath   -Value $FocusScript   -Encoding UTF8
}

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

function Remove-OurHooks {
    param($Settings)
    if (-not $Settings.Contains('hooks')) { return }
    foreach ($evt in @('Stop', 'UserPromptSubmit')) {
        if ($Settings['hooks'].Contains($evt)) {
            $kept = @()
            foreach ($grp in @($Settings['hooks'][$evt])) {
                if (-not (Test-IsOurGroup $grp)) { $kept += $grp }
            }
            if ($kept.Count -gt 0) { $Settings['hooks'][$evt] = , $kept } else { $Settings['hooks'].Remove($evt) }
        }
    }
    if ($Settings['hooks'].Count -eq 0) { $Settings.Remove('hooks') }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

Write-Host "Claude Code notification installer" -ForegroundColor Cyan
Write-Host "  Root: $Root"

# Remove the legacy single-file hook from an earlier version, if present.
$legacy = Join-Path $Root 'hooks\claude-notify.ps1'
if (Test-Path -LiteralPath $legacy) { Remove-Item -LiteralPath $legacy -Force; Write-Host "  Removed legacy hook script." }

Write-HookScripts
Write-Host "  Deployed hook scripts to $Base"

if ($ExtractScriptsOnly) { Write-Host "  (ExtractScriptsOnly) Done." -ForegroundColor Green; return }

# --- settings.json ---------------------------------------------------------
if (Test-Path -LiteralPath $SettingsPath) {
    if (-not (Test-Path -LiteralPath $BackupPath)) {
        Copy-Item -LiteralPath $SettingsPath -Destination $BackupPath -Force
        Write-Host "  Backed up settings.json -> $BackupPath"
    }
    $settings = ConvertTo-HashtableDeep (Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json)
} else {
    New-Item -ItemType Directory -Force -Path $Root | Out-Null
    $settings = [ordered]@{}
}
if ($settings -isnot [System.Collections.IDictionary]) { $settings = [ordered]@{} }

Remove-OurHooks $settings
if (-not $settings.Contains('hooks')) { $settings['hooks'] = [ordered]@{} }

$notifyGroup = [ordered]@{
    hooks = @(
        [ordered]@{
            type          = 'command'
            command       = 'powershell.exe'
            args          = @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $NotifyPath)
            async         = $true
            timeout       = 20
            statusMessage = 'Sending desktop notification'
        }
    )
}
$captureGroup = [ordered]@{
    hooks = @(
        [ordered]@{
            type    = 'command'
            command = 'powershell.exe'
            args    = @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $CapturePath)
            async   = $true
            timeout = 15
        }
    )
}

$existingStop = if ($settings['hooks'].Contains('Stop')) { @($settings['hooks']['Stop']) } else { @() }
$existingSubmit = if ($settings['hooks'].Contains('UserPromptSubmit')) { @($settings['hooks']['UserPromptSubmit']) } else { @() }
$settings['hooks']['Stop'] = , ($existingStop + $notifyGroup)
$settings['hooks']['UserPromptSubmit'] = , ($existingSubmit + $captureGroup)

$json = $settings | ConvertTo-Json -Depth 20
Set-Content -LiteralPath $SettingsPath -Value $json -Encoding UTF8
Write-Host "  Updated $SettingsPath (Stop + UserPromptSubmit hooks)"

# --- protocol registration -------------------------------------------------
if (-not $SkipProtocol) {
    $cmd = 'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $FocusPath + '" "%1"'
    $key = "HKCU:\Software\Classes\$Scheme"
    New-Item -Path $key -Force | Out-Null
    Set-ItemProperty -Path $key -Name '(Default)' -Value 'URL:Claude Code Focus'
    Set-ItemProperty -Path $key -Name 'URL Protocol' -Value ''
    New-Item -Path "$key\shell\open\command" -Force | Out-Null
    Set-ItemProperty -Path "$key\shell\open\command" -Name '(Default)' -Value $cmd
    Write-Host "  Registered '$Scheme`:' protocol -> focus.ps1"
}

Write-Host ""
Write-Host "Installed. Notifications appear when Claude finishes; click one to jump" -ForegroundColor Green
Write-Host "back to its window. Open /hooks in Claude Code (or restart it) to load." -ForegroundColor Green
