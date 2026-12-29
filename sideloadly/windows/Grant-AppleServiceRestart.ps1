#Requires -Version 7
<#
.SYNOPSIS
  Lets this Windows account stop and start "Apple Mobile Device Service" without a UAC prompt, so the Sideloadly
  sync task can restart it when it stops listing Wi-Fi devices. Asks for elevation once.
.DESCRIPTION
  Adds one entry for the account to the service's permissions (start, stop, read status/config; nothing else,
  no other service). The old permissions are saved first in the work folder as service-sddl-backup.txt.
  Undo: run with -Undo (also asks for elevation).
  Set SOLINEAR_SYNC_DIR to the same work folder the sync task uses; it defaults to
  $env:LOCALAPPDATA\SolinearSideloadSync.
#>
param([switch]$Undo, [string]$Sid, [switch]$Elevated)

$svc    = 'Apple Mobile Device Service'
$work   = if ($env:SOLINEAR_SYNC_DIR) { $env:SOLINEAR_SYNC_DIR } else { Join-Path $env:LOCALAPPDATA 'SolinearSideloadSync' }
New-Item -ItemType Directory -Force $work | Out-Null
$backup = Join-Path $work 'service-sddl-backup.txt'
$result = Join-Path $work 'service-grant-last.txt'

if (-not $Elevated) {
    $Sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $pass = @('-NoProfile', '-File', $PSCommandPath, '-Elevated', '-Sid', $Sid)
    if ($Undo) { $pass += '-Undo' }
    Remove-Item $result -ErrorAction SilentlyContinue
    try { Start-Process pwsh -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList $pass }
    catch { "elevation was declined: $($_.Exception.Message)"; exit 1 }
    if (Test-Path $result) { Get-Content $result } else { 'no result written'; exit 1 }
    exit 0
}

# elevated part
try {
    $now = (& sc.exe sdshow $svc | Where-Object { $_ -match '^D:' }) | Select-Object -First 1
    if (-not $now) { throw 'could not read the service permissions' }
    if ($Undo) {
        if (-not (Test-Path $backup)) { throw "no backup at $backup" }
        $old = (Get-Content $backup | Select-Object -First 1).Trim()
        $out = & sc.exe sdset $svc $old
        "undo: $out" | Set-Content $result
        return
    }
    $ace = "(A;;CCLCSWRPWPLORC;;;$Sid)"
    if ($now.Contains($ace)) { 'already granted' | Set-Content $result; return }
    if (-not (Test-Path $backup)) { $now | Set-Content $backup }
    # the entry goes at the end of the D: part, before S: when there is one
    $i = $now.IndexOf('S:')
    $new = if ($i -gt 0) { $now.Substring(0, $i) + $ace + $now.Substring($i) } else { $now + $ace }
    $out = & sc.exe sdset $svc $new
    "grant: $out" | Set-Content $result
}
catch { "error: $($_.Exception.Message)" | Set-Content $result }
