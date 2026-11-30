# Insomniac installer - installs for the current user only, no admin needed.
#   Install.cmd (double-click)  or  powershell -ExecutionPolicy Bypass -File Install.ps1 [-Quiet]
param([switch]$Quiet)
$ErrorActionPreference = 'Stop'
$src  = $PSScriptRoot
$dst  = Join-Path $env:LOCALAPPDATA 'Insomniac'
$progs   = [Environment]::GetFolderPath('Programs')
$desktop = [Environment]::GetFolderPath('Desktop')

function Stop-Watchers($pattern) {
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like $pattern -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
function New-Shortcut($path) {
  $sc = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
  $sc.TargetPath   = "$env:SystemRoot\System32\conhost.exe"
  $sc.Arguments    = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dst\Insomniac.ps1`""
  $sc.IconLocation = "$dst\Insomniac.ico,0"
  $sc.WorkingDirectory = $dst
  $sc.Description  = 'Insomniac - choose which programs keep the PC awake'
  $sc.Save()
}

try {
  # Stop any running copy (stopping the task alone leaves the script running)
  Unregister-ScheduledTask -TaskName Insomniac -Confirm:$false -ErrorAction SilentlyContinue
  Stop-Watchers '*\Insomniac\InsomniacWatcher.ps1*'

  New-Item -ItemType Directory $dst -Force | Out-Null
  Copy-Item "$src\InsomniacWatcher.ps1", "$src\Insomniac.ps1", "$src\Uninstall.ps1", "$src\Insomniac.ico" $dst -Force
  Get-ChildItem $dst -Filter *.ps1 | Unblock-File

  # Upgrade from the older "Keep Awake" version: keep its list, remove the rest
  $old = Join-Path $env:LOCALAPPDATA 'KeepAwake'
  if ((Test-Path "$old\apps.json") -and -not (Test-Path "$dst\apps.json")) { Copy-Item "$old\apps.json" "$dst\apps.json" }
  Unregister-ScheduledTask -TaskName KeepAwake -Confirm:$false -ErrorAction SilentlyContinue
  Stop-Watchers '*\KeepAwake\KeepAwake*.ps1*'
  Remove-Item (Join-Path $progs 'Keep Awake Settings.lnk') -ErrorAction SilentlyContinue
  if (Test-Path $old) { Start-Sleep -Milliseconds 500; Remove-Item $old -Recurse -Force -ErrorAction SilentlyContinue }

  # Starter list - kept if it already exists (reinstall/upgrade keeps your choices)
  if (-not (Test-Path "$dst\apps.json")) {
    $seed = @(
      [pscustomobject]@{ name = 'windowsterminal'; label = 'Windows Terminal';   enabled = $true },
      [pscustomobject]@{ name = 'powershell';      label = 'Windows PowerShell'; enabled = $true },
      [pscustomobject]@{ name = 'pwsh';            label = 'PowerShell 7';       enabled = $true }
    )
    Set-Content "$dst\apps.json" (ConvertTo-Json -InputObject $seed) -Encoding UTF8
  }

  # Background watcher: runs hidden at sign-in for this user
  $user = "$env:USERDOMAIN\$env:USERNAME"
  $a = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dst\InsomniacWatcher.ps1`""
  $t = New-ScheduledTaskTrigger -AtLogOn -User $user
  $p = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
  $s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit 0 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName Insomniac -Description 'Insomniac: keeps the PC awake while chosen programs are open.' -Action $a -Trigger $t -Principal $p -Settings $s -Force | Out-Null
  Start-ScheduledTask -TaskName Insomniac

  # Start menu + desktop shortcuts
  New-Shortcut (Join-Path $progs 'Insomniac.lnk')
  New-Shortcut (Join-Path $desktop 'Insomniac.lnk')

  $msg = "Insomniac is installed.`n`nOpen it from the desktop icon or the Start menu."
  if ($Quiet) { $msg } else {
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show($msg, 'Insomniac')
    Start-Process (Join-Path $desktop 'Insomniac.lnk')
  }
}
catch {
  $err = "Install failed: $($_.Exception.Message)"
  if ($Quiet) { Write-Error $err } else { Add-Type -AssemblyName System.Windows.Forms; [void][Windows.Forms.MessageBox]::Show($err, 'Insomniac') }
  exit 1
}
