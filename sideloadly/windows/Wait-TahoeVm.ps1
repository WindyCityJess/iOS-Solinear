#Requires -Version 7
# Waits (up to -Seconds) for the macOS build VM to answer over SSH, then prints its uptime and the state of the
# auto-sideload agent. Read-only. Set SOLINEAR_VM to "user@host" (defaults to the placeholder below).
param([int]$Seconds = 420)
$vm = if ($env:SOLINEAR_VM) { $env:SOLINEAR_VM } else { 'macuser@MAC_VM_IP' }
$t0 = Get-Date
do {
    $out = & ssh -o BatchMode=yes -o ConnectTimeout=6 $vm 'uptime; launchctl list | grep autosideload; tail -3 ~/auto-sideload.log; ls ~ | grep -ci wifisync' 2>$null
    if ($LASTEXITCODE -le 1 -and $out) { "up after $([int]((Get-Date) - $t0).TotalSeconds) s"; $out; exit 0 }
    Start-Sleep -Seconds 15
} while (((Get-Date) - $t0).TotalSeconds -lt $Seconds)
"VM did not answer within $Seconds s"
exit 1
