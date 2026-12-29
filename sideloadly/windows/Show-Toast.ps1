# Shows a Windows notification (toast). Runs under Windows PowerShell 5.1 on purpose: the notification API is
# not loadable from PowerShell 7 without extra modules. No window, no focus change.
# Usage: powershell.exe -NoProfile -ExecutionPolicy Bypass -File Show-Toast.ps1 -Title "..." -Text "..."
param([Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$Text)
$null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
$null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
$esc = { param($s) [System.Security.SecurityElement]::Escape($s) }
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml("<toast scenario='reminder'><visual><binding template='ToastGeneric'><text>$(& $esc $Title)</text><text>$(& $esc $Text)</text></binding></visual><actions><action content='OK' arguments='ok' activationType='system'/></actions></toast>")
$app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($app).Show(
    (New-Object Windows.UI.Notifications.ToastNotification $xml))
