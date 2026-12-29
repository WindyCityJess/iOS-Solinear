#Requires -Version 7
# Waits up to -Seconds for a device (UDID) to show up at this PC's Apple Mobile Device Service, and prints how
# it is connected (USB or Network). Read-only.
param([Parameter(Mandatory)][string]$Udid, [int]$Seconds = 90)
$lister = Join-Path $PSScriptRoot 'Get-AppleDevices.py'
$t0 = Get-Date
do {
    $hit = & python -I $lister 2>$null | Where-Object { $_ -like "$Udid *" }
    if ($hit) { "$(Get-Date -Format 'HH:mm:ss') after $([int]((Get-Date) - $t0).TotalSeconds) s: $($hit -join '; ')"; exit 0 }
    Start-Sleep -Seconds 5
} while (((Get-Date) - $t0).TotalSeconds -lt $Seconds)
"not seen within $Seconds s"
exit 1
