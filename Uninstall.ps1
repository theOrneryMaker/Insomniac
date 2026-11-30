# Insomniac uninstaller - removes the watcher task, shortcuts and program folder.
# Does not change the PC's sleep timer (set that in Settings > System > Power if needed).
param([switch]$Quiet)
$dst = Join-Path $env:LOCALAPPDATA 'Insomniac'
Unregister-ScheduledTask -TaskName Insomniac -Confirm:$false -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like '*\Insomniac\Insomniac*.ps1*' -and $_.ProcessId -ne $PID } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
foreach ($f in [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop')) {
  Remove-Item (Join-Path $f 'Insomniac.lnk') -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 500
Remove-Item $dst -Recurse -Force -ErrorAction SilentlyContinue
$msg = 'Insomniac has been removed.'
if ($Quiet) { $msg } else { Add-Type -AssemblyName System.Windows.Forms; [void][Windows.Forms.MessageBox]::Show($msg, 'Insomniac') }
