<#
.SYNOPSIS
    Compiles Install-ClaudeNotify.exe and Uninstall-ClaudeNotify.exe.

.DESCRIPTION
    Each .exe is a small self-contained C# launcher that embeds the
    corresponding PowerShell script (install.ps1 / uninstall.ps1) as a
    base64 payload. Running the .exe decodes the script to a temp file and
    executes it with powershell.exe, forwarding any arguments.

    Uses the .NET Framework C# compiler (csc.exe) that ships with Windows -
    no third-party modules or SDKs required.

.PARAMETER OutDir
    Output directory for the built .exe files. Defaults to <repo>\dist.
#>
[CmdletBinding()]
param(
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $Repo 'dist' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$Csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $Csc)) { $Csc = "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe" }
if (-not (Test-Path $Csc)) { throw "csc.exe not found. Install the .NET Framework 4.x developer files." }

# C# launcher template. __PAYLOAD_B64__ and __TITLE__ are substituted per build.
$Template = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

static class Program {
    const string PayloadB64 = "__PAYLOAD_B64__";
    const string Title = "__TITLE__";

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern uint GetConsoleProcessList(uint[] buffer, uint count);

    static bool DoubleClicked() {
        try { uint[] b = new uint[4]; return GetConsoleProcessList(b, (uint)b.Length) <= 2; }
        catch { return false; }
    }

    static void Pause() {
        if (!DoubleClicked()) return;
        Console.WriteLine();
        Console.Write("Press any key to close . . . ");
        try { Console.ReadKey(true); } catch { }
    }

    static int Main(string[] args) {
        try { Console.Title = "Claude Code Notification - " + Title; } catch { }
        string tmp = Path.Combine(Path.GetTempPath(),
            "ccn_" + Title.ToLowerInvariant() + "_" + Guid.NewGuid().ToString("N") + ".ps1");
        try {
            File.WriteAllBytes(tmp, Convert.FromBase64String(PayloadB64));
            string cmd = "-NoProfile -ExecutionPolicy Bypass -File \"" + tmp + "\"";
            foreach (string a in args) { cmd += " \"" + a.Replace("\"", "\\\"") + "\""; }
            var psi = new ProcessStartInfo {
                FileName = "powershell.exe",
                Arguments = cmd,
                UseShellExecute = false
            };
            var p = Process.Start(psi);
            p.WaitForExit();
            int code = p.ExitCode;
            Pause();
            return code;
        } catch (Exception ex) {
            Console.Error.WriteLine("Error: " + ex.Message);
            Pause();
            return 1;
        } finally {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
        }
    }
}
'@

function Build-Exe {
    param([string]$Ps1Path, [string]$Title, [string]$ExeName)
    $text = Get-Content -LiteralPath $Ps1Path -Raw
    # UTF-8 with BOM so powershell.exe -File detects encoding correctly.
    $bytes = [System.Text.Encoding]::UTF8.GetPreamble() + [System.Text.Encoding]::UTF8.GetBytes($text)
    $b64 = [Convert]::ToBase64String($bytes)
    $cs = $Template.Replace('__PAYLOAD_B64__', $b64).Replace('__TITLE__', $Title)
    $csFile = Join-Path $env:TEMP ("ccn_build_{0}.cs" -f $Title)
    Set-Content -LiteralPath $csFile -Value $cs -Encoding UTF8
    $exe = Join-Path $OutDir $ExeName
    & $Csc /nologo /optimize+ /platform:anycpu /target:exe /out:"$exe" "$csFile" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "csc.exe failed while building $ExeName" }
    Remove-Item -LiteralPath $csFile -Force
    Write-Host ("  Built {0}  ({1:N0} bytes)" -f $exe, (Get-Item $exe).Length) -ForegroundColor Green
}

Write-Host "Building Claude Code notification installers..." -ForegroundColor Cyan
Build-Exe -Ps1Path (Join-Path $Repo 'install.ps1')   -Title 'Install'   -ExeName 'Install-ClaudeNotify.exe'
Build-Exe -Ps1Path (Join-Path $Repo 'uninstall.ps1') -Title 'Uninstall' -ExeName 'Uninstall-ClaudeNotify.exe'
Write-Host "Done -> $OutDir" -ForegroundColor Cyan
