# Insomniac installer - installs for the current user only, no admin needed.
#   Install.cmd (double-click)  or  Install.cmd [-Quiet] [-Apps obs64,steam,...]
#   -Apps  programs to keep the PC awake for (exe names, ".exe" optional). On a new install they
#          replace the starter list; on an existing install they're added to it.
param([switch]$Quiet, [string[]]$Apps)
$ErrorActionPreference = 'Stop'
# Install.cmd passes "-Apps a,b" as one string, so split it here.
$Apps = @($Apps | ForEach-Object { "$_" -split '[,;]' } | ForEach-Object { ($_.Trim() -replace '\.exe$', '').ToLower() } | Where-Object { $_ })
$src  = $PSScriptRoot
$dst  = Join-Path $env:LOCALAPPDATA 'Insomniac'
$progs   = [Environment]::GetFolderPath('Programs')
$desktop = [Environment]::GetFolderPath('Desktop')

function Stop-Watchers($pattern) {
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like $pattern -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
# Removes the watcher task. A task first created from an administrator window can only be removed
# by an administrator, so in that case ask once (UAC prompt) to remove just the task.
function Remove-InsomniacTask {
  Unregister-ScheduledTask -TaskName Insomniac -Confirm:$false -ErrorAction SilentlyContinue
  if (-not (Get-ScheduledTask -TaskName Insomniac -ErrorAction SilentlyContinue)) { return $true }
  try { Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile -Command "Unregister-ScheduledTask -TaskName Insomniac -Confirm:$false"' } catch {}
  -not (Get-ScheduledTask -TaskName Insomniac -ErrorAction SilentlyContinue)
}
# Friendly name for a program (e.g. "obs64" -> "OBS Studio"): look up its exe via App Paths or a
# running copy and read its description; fall back to the exe name.
function Get-AppLabel($name) {
  $paths = @()
  foreach ($hive in 'HKCU:', 'HKLM:') {
    try { $paths += (Get-ItemProperty "$hive\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$name.exe" -ErrorAction Stop).'(default)' } catch {}
  }
  try { $paths += (Get-Process -Name $name -ErrorAction Stop | Select-Object -First 1).Path } catch {}
  foreach ($p in $paths) {
    try { $d = [Diagnostics.FileVersionInfo]::GetVersionInfo("$p".Trim('"')).FileDescription; if ($d) { return $d.Trim() } } catch {}
  }
  $name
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
  if (-not (Remove-InsomniacTask)) {
    throw "The existing Insomniac background task couldn't be replaced. It was set up from an administrator window, so Windows only lets an administrator remove it.`n`nRun Install.cmd again and click Yes when Windows asks for permission."
  }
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

  # Program list - kept if it already exists (reinstall/upgrade keeps your choices).
  # A new install starts with the starter list, or just the -Apps programs if given.
  $list = $null
  # (Extra parentheses matter: Windows PowerShell's ConvertFrom-Json emits an array as one object.)
  if (Test-Path "$dst\apps.json") { try { $list = @((Get-Content "$dst\apps.json" -Raw | ConvertFrom-Json)) } catch { $list = $null } }
  if ($null -eq $list) {
    $list = @(if (-not $Apps.Count) {
      [pscustomobject]@{ name = 'windowsterminal'; label = 'Windows Terminal';   enabled = $true; screen = $false }
      [pscustomobject]@{ name = 'powershell';      label = 'Windows PowerShell'; enabled = $true; screen = $false }
      [pscustomobject]@{ name = 'pwsh';            label = 'PowerShell 7';       enabled = $true; screen = $false }
    })
  }
  foreach ($n in $Apps) {
    $have = $list | Where-Object { "$($_.name)".ToLower() -eq $n }
    if ($have) { foreach ($h in @($have)) { $h.enabled = $true; if ($h.PSObject.Properties['hidden']) { $h.hidden = $false } } }
    else { $list += [pscustomobject]@{ name = $n; label = (Get-AppLabel $n); enabled = $true; screen = $false } }
  }
  Set-Content "$dst\apps.json" (ConvertTo-Json -InputObject @($list)) -Encoding UTF8

  # Background watcher: runs hidden at sign-in for this user
  $user = "$env:USERDOMAIN\$env:USERNAME"
  $a = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dst\InsomniacWatcher.ps1`""
  $t = New-ScheduledTaskTrigger -AtLogOn -User $user
  # Self-healing: after sign-in, the task fires again every 5 minutes. While the watcher is running
  # that's ignored (IgnoreNew); if it has crashed or been ended, it starts again.
  $t.Repetition = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5)).Repetition
  $p = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
  $s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit 0 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
         -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
  Register-ScheduledTask -TaskName Insomniac -Description 'Insomniac: keeps the PC awake while chosen programs are open.' -Action $a -Trigger $t -Principal $p -Settings $s -Force -ErrorAction Stop | Out-Null
  # If this is running as administrator, the new task would again be admin-only; give this user full control
  # so later installs and uninstalls work from a normal window.
  $me = [Security.Principal.WindowsIdentity]::GetCurrent()
  if ((New-Object Security.Principal.WindowsPrincipal($me)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    try {
      $svc = New-Object -ComObject Schedule.Service; $svc.Connect()
      $task = $svc.GetFolder('\').GetTask('Insomniac')
      $task.SetSecurityDescriptor($task.GetSecurityDescriptor(4) + "(A;;FA;;;$($me.User.Value))", 0)
    } catch {}
  }
  Start-ScheduledTask -TaskName Insomniac -ErrorAction Stop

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
