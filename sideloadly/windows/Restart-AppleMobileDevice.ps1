#Requires -Version 7
# Restarts "Apple Mobile Device Service" (asks for elevation once: a UAC prompt). The service re-reads its
# pairing records and re-discovers devices; USB devices reconnect within a few seconds.
$before = (Get-CimInstance Win32_Service -Filter "Name='Apple Mobile Device Service'").ProcessId
try {
    Start-Process pwsh -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList '-NoProfile', '-Command',
        "Restart-Service 'Apple Mobile Device Service' -Force"
}
catch { "elevation was declined: $($_.Exception.Message)"; exit 1 }
$after = Get-CimInstance Win32_Service -Filter "Name='Apple Mobile Device Service'"
"service $($after.State), process $before -> $($after.ProcessId)"
if ($after.ProcessId -eq $before) { exit 1 }
