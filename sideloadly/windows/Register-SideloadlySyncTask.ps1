#Requires -Version 7
# Registers (or replaces) the scheduled task "Sideloadly Solinear Sync": runs Sync-SideloadlyIpa.ps1 (next to
# this script) every 10 minutes in the signed-in session, without a window. Remove with:
#   Unregister-ScheduledTask -TaskName 'Sideloadly Solinear Sync' -Confirm:$false
$pwsh   = (Get-Command pwsh).Source
$script = Join-Path $PSScriptRoot 'Sync-SideloadlyIpa.ps1'
$action = New-ScheduledTaskAction -Execute 'conhost.exe' `
    -Argument "--headless `"$pwsh`" -NoProfile -NonInteractive -File `"$script`""
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 10)
$logon   = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 25)
Register-ScheduledTask -TaskName 'Sideloadly Solinear Sync' -Action $action -Trigger $trigger, $logon `
    -Settings $settings -Description 'Hands new Solinear builds from the macOS build VM to Sideloadly (Sync-SideloadlyIpa.ps1)' -Force |
    Select-Object TaskName, State
