#Requires -Version 7
# Sends the auto-sideload scripts from the macos-vm folder to the build VM and replaces them there in a visible
# Terminal job (macos-vm/autosideload-update.command), then waits for the job's status and prints its log.
# Set SOLINEAR_VM to "user@host"; SOLINEAR_GUEST_DIR to the local folder holding the macos-vm scripts
# (defaults to the sibling ..\macos-vm of this script in the repo layout).
$vm    = if ($env:SOLINEAR_VM) { $env:SOLINEAR_VM } else { 'macuser@MAC_VM_IP' }
$guest = if ($env:SOLINEAR_GUEST_DIR) { $env:SOLINEAR_GUEST_DIR } else { Join-Path $PSScriptRoot '..\macos-vm' }
$ssh   = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8')
$files = 'auto-sideload.sh', 'x27-install-core.sh', 'autosideload-update.command'
foreach ($f in $files) {
    if ((Get-Content "$guest\$f" -Raw).Contains("`r")) { "$f has Windows line endings; stopping"; exit 1 }
}
& ssh @ssh $vm 'mkdir -p ~/autosideload-new && rm -f ~/autosideload-update.status'
& scp @ssh "$guest\auto-sideload.sh" "$guest\x27-install-core.sh" "${vm}:autosideload-new/"
& scp @ssh "$guest\autosideload-update.command" "${vm}:autosideload-update.command"
if ($LASTEXITCODE -ne 0) { 'copy failed'; exit 1 }
& ssh @ssh $vm 'chmod +x ~/autosideload-update.command && open -a Terminal ~/autosideload-update.command'
$t0 = Get-Date
do {
    Start-Sleep -Seconds 10
    $status = & ssh @ssh $vm 'cat ~/autosideload-update.status 2>/dev/null'
} while ($status -notmatch '^(OK|FAILED)' -and ((Get-Date) - $t0).TotalSeconds -lt 180)
"status: $status"
& ssh @ssh $vm 'cat ~/autosideload-update.log; md5 -q ~/auto-sideload.sh ~/x27-install-core.sh'
(Get-FileHash "$guest\auto-sideload.sh", "$guest\x27-install-core.sh" -Algorithm MD5).Hash.ToLower()
if ($status -notmatch '^OK') { exit 1 }
