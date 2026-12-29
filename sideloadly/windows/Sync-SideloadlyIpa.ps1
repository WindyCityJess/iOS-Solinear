#Requires -Version 7
<#
.SYNOPSIS
  Hands-off Solinear installs through Sideloadly: new builds from the macOS build VM and renewal before the
  7-day free-team signing runs out, for the iPad and the iPhone.
.DESCRIPTION
  Run every 10 minutes by the scheduled task "Sideloadly Solinear Sync" (Register-SideloadlySyncTask.ps1).
  1. New build: asks the VM (ssh, read-only) whether its last rebuild finished (REBUILD OK) and which .ipa is
     newest; a new file is downloaded, checksum-checked and swapped into Sideloadly's store (sideloadly_store.py).
  2. Install: for each saved device that this PC can reach right now (USB or Wi-Fi sync), Sideloadly is asked
     to sign + install when either the device has not had the stored build from Sideloadly yet, or its last
     Sideloadly install is older than the row's refresh time (96 h; the signing lasts 7 days).
     How: the row is queued in Sideloadly's database and `sideloadly.exe --silent --enqueue <token>` is run
     (no window). One device per run of Sideloadly, one after the other.
  3. Wi-Fi repair: Apple Mobile Device Service drops Wi-Fi devices from its list after they sleep. When a device
     with something due is awake on Wi-Fi (Get-AppleWifiMissing.py) but not listed, the service is restarted
     (no prompt: Grant-AppleServiceRestart.ps1 gave this account that right), at most once per 20 minutes.
     Before that, Repair-ApplePairMac.py puts a changed private Wi-Fi address into the device's pairing record.
  4. Notifications (Show-Toast.ps1): a device within 48 h of its 7-day signing running out (every 12 h until
     renewed), and two failed installs in a row on a device.
  The PC is the default installer; the VM's auto-sideload agent installs a build only when a device still
  lacks it 30 minutes after the build finished.
  Skipped while a Sideloadly window is open (it would take the request itself). After a failure the device is
  left alone for 30 minutes. Log, state, last Sideloadly output: the work folder ($env:LOCALAPPDATA\SolinearSideloadSync).

  BEFORE USE, set these for your own setup:
    $vm   = the macOS build VM's "user@host" over SSH (key-based, no password prompt).
    $work = the local data folder (holds sync.log, state.json, the downloaded .ipa and DB backups).
  The Solinear bundle id / Apple team id live in sideloadly_store.py (env var SOLINEAR_BUNDLE_ID).
.PARAMETER NoInstall
  Only sync the file; do not start Sideloadly.
.PARAMETER Force
  Install now to this device even when nothing is due: device name or part of its UDID (it must be reachable).
#>
param([switch]$NoInstall, [string]$Force)

$ErrorActionPreference = 'Stop'
$vm      = if ($env:SOLINEAR_VM) { $env:SOLINEAR_VM } else { 'macuser@MAC_VM_IP' }
$work    = if ($env:SOLINEAR_SYNC_DIR) { $env:SOLINEAR_SYNC_DIR } else { Join-Path $env:LOCALAPPDATA 'SolinearSideloadSync' }
$log     = Join-Path $work 'sync.log'
$stateF  = Join-Path $work 'state.json'
$store   = Join-Path $PSScriptRoot 'sideloadly_store.py'
$lister  = Join-Path $PSScriptRoot 'Get-AppleDevices.py'
$slDir   = Join-Path $env:LOCALAPPDATA 'Sideloadly'
$ssh     = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8')
$missingLister  = Join-Path $PSScriptRoot 'Get-AppleWifiMissing.py'
$pairRepair     = Join-Path $PSScriptRoot 'Repair-ApplePairMac.py'
$signingDays    = 7
$warnHours      = 48
$restartMinutes = 20
$restartMisses  = 2     # restarts in a row that did not get the device listed before slowing down
$restartSlowMinutes = 120
$retryMinutes   = 30
$installTimeout = 600   # seconds per device (USB takes ~15 s, Wi-Fi took 308 s)
New-Item -ItemType Directory -Force $work, "$work\ipa", "$work\db-backups" | Out-Null

function Log($text) { Add-Content $log "$(Get-Date -Format 'MM-dd HH:mm:ss') $text" }

function Notify($title, $text) {
    Log "notification: $title - $text"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Show-Toast.ps1') -Title $title -Text $text 2>$null
}

function Get-State {
    $s = if (Test-Path $stateF) { Get-Content $stateF -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
    if (-not $s.devices) { $s.devices = @{} }
    $s
}
function Save-State($s) { $s | ConvertTo-Json -Depth 5 | Set-Content $stateF }

function Sync-FromVm($s) {
    # one line: "<status first line>|<md5>|<path of the newest ipa>"
    $remote = 'f=$(ls -t ~/solinear-ios-build/Solinear-xcode27-build*-unsigned.ipa 2>/dev/null | head -1); ' +
              'echo "$(head -1 ~/x27-rebuild-local.status 2>/dev/null)|$(md5 -q "$f" 2>/dev/null)|$f"'
    $answer = & ssh @ssh $vm $remote 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $answer) { return }                 # VM off or unreachable
    $status, $md5, $path = "$answer".Trim() -split '\|', 3
    if ($status -notmatch '^REBUILD OK' -or $md5 -notmatch '^[0-9a-f]{32}$') { return }   # build running or failed
    if ($s.md5 -eq $md5) { return }

    $name  = Split-Path $path -Leaf
    $local = Join-Path "$work\ipa" $name
    & scp @ssh "${vm}:$path" $local 2>$null
    if ($LASTEXITCODE -ne 0) { Log "download of $name failed"; return }
    $got = (Get-FileHash $local -Algorithm MD5).Hash.ToLower()
    if ($got -ne $md5) { Log "$name checksum mismatch ($got, VM says $md5); will retry"; Remove-Item $local; return }

    $out = & python -I $store set-ipa $local --backups "$work\db-backups" 2>&1
    $code = $LASTEXITCODE
    Log "$name -> $out"
    if ($code -ne 0 -and $code -ne 3) { return }
    $s.md5 = $md5; $s.file = $name; $s.synced = (Get-Date -Format 's')
    Save-State $s
    Get-ChildItem "$work\ipa" -Filter *.ipa | Sort-Object LastWriteTime -Descending | Select-Object -Skip 3 |
        Remove-Item -Confirm:$false
}

function Get-Reachable {
    @(& python -I $lister 2>$null | Where-Object { $_ -match '^(\S+) (USB|Network)' } |
      ForEach-Object { ($_ -split ' ')[0] } | Select-Object -Unique)
}

function Install-ToDevice($row, $why, $s) {
    $token = & python -I $store queue-one $row.id
    if ($LASTEXITCODE -ne 0 -or -not $token) { Log "$($row.device): could not queue"; return }
    $outFile = Join-Path $work "sideloadly-last-$($row.udid.Substring($row.udid.Length - 6)).txt"
    $p = Start-Process (Join-Path $slDir 'sideloadly.exe') -ArgumentList '--silent', '--enqueue', $token `
        -WorkingDirectory $slDir -PassThru -RedirectStandardOutput $outFile -RedirectStandardError "$outFile.err"
    Log "$($row.device): $why -> Sideloadly started ($($row.file))"
    $t0 = Get-Date; $result = 'timeout'
    while (((Get-Date) - $t0).TotalSeconds -lt $installTimeout) {
        Start-Sleep -Seconds 4
        $text = Get-Content $outFile -Raw -ErrorAction SilentlyContinue
        if ($text -match 'Processing succeeded!') { $result = 'ok'; break }
        if ($p.HasExited) { $result = "Sideloadly exited (code $($p.ExitCode))"; break }
        $now = (& python -I $store list-json | ConvertFrom-Json) | Where-Object id -EQ $row.id
        if ($now.failures -gt $row.failures) { $result = "failed: $($now.last_error)"; break }
    }
    Start-Sleep -Seconds 3
    if (-not $p.HasExited) { Stop-Process -Id $p.Id -Confirm:$false -ErrorAction SilentlyContinue }

    $was = $s.devices[$row.udid]
    $dev = @{ md5 = $was.md5; at = $was.at; failedAt = $null; fails = [int]$was.fails; warnedAt = $was.warnedAt }
    if ($result -eq 'ok') {
        $dev.md5 = $row.md5; $dev.at = (Get-Date -Format 's'); $dev.fails = 0; $dev.warnedAt = $null
        Log "$($row.device): installed $($row.file) through Sideloadly in $([int]((Get-Date) - $t0).TotalSeconds) s"
    }
    else {
        & python -I $store unqueue $row.id | Out-Null
        $dev.failedAt = (Get-Date -Format 's')
        $tail = (Get-Content $outFile -Tail 3 -ErrorAction SilentlyContinue) -join ' / '
        Log "$($row.device): NOT installed ($result). Last output: $tail. Next try in $retryMinutes min"
        $dev.fails++
        if ($dev.fails -eq 2) {   # twice in a row: say so once (a Sideloadly update may have broken the silent install)
            Notify 'Solinear install is failing' "Sideloadly could not install to $($row.device) twice in a row. See sync.log in the work folder."
        }
    }
    $s.devices[$row.udid] = $dev
    Save-State $s
}

$mutex = [System.Threading.Mutex]::new($false, 'SideloadlySolinearSync')
if (-not $mutex.WaitOne(0)) { exit 0 }   # another run (scheduled or by hand) is busy
try {
    if (-not (Get-Process sideloadlydaemon -ErrorAction SilentlyContinue)) {
        Start-Process (Join-Path $slDir 'sideloadlydaemon.exe') -WorkingDirectory $slDir   # it logs to the current folder
        Log 'Sideloadly daemon was not running; started it'
    }
    $state = Get-State
    Sync-FromVm $state
    if ($NoInstall) { exit 0 }

    if (Get-Process sideloadly -ErrorAction SilentlyContinue) { exit 0 }   # Sideloadly is open: stay out of the way

    # what is due, whether reachable or not
    $rows = & python -I $store list-json | ConvertFrom-Json
    $nowEpoch = [DateTimeOffset]::Now.ToUnixTimeSeconds()
    $due = foreach ($row in $rows) {
        $dev = $state.devices[$row.udid]
        if ($dev.failedAt -and ((Get-Date) - [datetime]$dev.failedAt).TotalMinutes -lt $retryMinutes) { continue }
        $ageHours = [int](($nowEpoch - $row.last_updated) / 3600)
        $why = if ($Force -and ($row.udid -like "*$Force*" -or $row.device -eq $Force)) { 'asked by hand' }
               elseif ($dev.md5 -ne $row.md5) { 'new build' }
               elseif ($ageHours -ge $row.refresh_hours) { "signing is $ageHours h old" }
               else { $null }
        if ($why) { [pscustomobject]@{ row = $row; why = $why } }
    }

    # The signing lasts 7 days from the last install. Warn (at most every 12 h per device) when one is within
    # $warnHours of running out; the app stops opening after that until the device is reached again.
    foreach ($row in $rows) {
        $left = [int](($row.last_updated + $signingDays * 86400 - $nowEpoch) / 3600)
        if ($left -gt $warnHours) { continue }
        if (-not $state.devices[$row.udid]) { $state.devices[$row.udid] = @{} }
        $dev = $state.devices[$row.udid]
        if ($dev.warnedAt -and ((Get-Date) - [datetime]$dev.warnedAt).TotalHours -lt 12) { continue }
        $dev.warnedAt = (Get-Date -Format 's'); Save-State $state
        $when = if ($left -gt 0) { "stops opening in about $left h" } else { 'has probably stopped opening' }
        Notify "Solinear on $($row.device) needs renewing" "It $when. Wake the device on home Wi-Fi or plug it into the PC; the renewal then runs by itself."
    }
    if (-not $due) { exit 0 }

    $reachable = Get-Reachable
    # A device that paired again or changed its private Wi-Fi address is invisible over Wi-Fi until its pairing
    # record holds the new address: fix the record, then restart the service (it reads records at start).
    $recordFixed = $false
    if ($due | Where-Object { $_.row.udid -notin $reachable }) {
        $fix = & python -I $pairRepair "$work\pair-backups" 2>&1
        if ($LASTEXITCODE -eq 0) { $recordFixed = $true; Log "pairing record updated: $($fix -join '; ')" }
    }
    # Apple's service stops listing Wi-Fi devices after they sleep and does not find them again by itself.
    # When a due device is awake on Wi-Fi but not listed, restart the service (this account was given that
    # right by Grant-AppleServiceRestart.ps1), at most once per $restartMinutes. A locked, sleeping device
    # answers on Wi-Fi but is not listed even after a restart: after $restartMisses restarts in a row that did
    # not get the device listed, wait $restartSlowMinutes between restarts (a run asked by hand does not wait).
    if ($due | Where-Object { $_.row.udid -notin $reachable }) {
        $missing = @(& python -I $missingLister 2>$null | ForEach-Object { ($_ -split ' ')[0] })
        $wake = @($due | Where-Object { $_.row.udid -in $missing })
        $last = if ($state.serviceRestart) { [datetime]$state.serviceRestart } else { [datetime]::MinValue }
        $misses = [int]$state.serviceRestartMisses
        $wait = if ($misses -ge $restartMisses) { $restartSlowMinutes } else { $restartMinutes }
        if ($wake -and ($recordFixed -or $Force -or ((Get-Date) - $last).TotalMinutes -ge $wait)) {
            $state.serviceRestart = (Get-Date -Format 's'); Save-State $state
            try {
                Restart-Service 'Apple Mobile Device Service' -Force
                Start-Sleep -Seconds 15
                $reachable = Get-Reachable
                $got = @($wake | Where-Object { $_.row.udid -in $reachable })
                $state.serviceRestartMisses = if ($got) { 0 } else { $misses + 1 }
                Save-State $state
                $note = if (-not $got -and $state.serviceRestartMisses -ge $restartMisses) { "; still not listed, next restart in $restartSlowMinutes min at the earliest" } else { '' }
                Log "Apple Mobile Device Service restarted ($($wake.row.device -join ', ') awake on Wi-Fi but not listed); now listed: $($reachable.Count)$note"
            }
            catch { Log "could not restart Apple Mobile Device Service: $($_.Exception.Message)" }
        }
    }
    foreach ($d in $due) {
        if ($d.row.udid -in $reachable) { Install-ToDevice $d.row $d.why $state }
    }
}
catch {
    Log "error: $($_.Exception.Message)"
    exit 1
}
