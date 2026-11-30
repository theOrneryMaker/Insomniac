# Insomniac watcher. Holds off sleep while any enabled program in apps.json is open,
# and shows a tray icon (by the clock) only while it's doing so.
# Edit the list with the Insomniac window (Insomniac.ps1). Runs from scheduled task "Insomniac".
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Name P -Namespace W -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
'@
[void][W.P]::SetProcessDPIAware()

$dir        = $PSScriptRoot
$cfg        = Join-Path $dir 'apps.json'
$statusFile = Join-Path $dir 'status.txt'
$promoted   = Join-Path $dir 'tray-promoted.flag'
$shells     = 'powershell','pwsh','cmd'   # console shells only count when they have a window (or live in Terminal)
$CONT = [uint32]2147483648; $SYS = [uint32]1
$script:held = $false; $script:last = $null

# ---------- tray icon ----------
$tray = New-Object Windows.Forms.NotifyIcon
try { $tray.Icon = New-Object Drawing.Icon((Join-Path $dir 'Insomniac.ico'), [Windows.Forms.SystemInformation]::SmallIconSize) }
catch { $tray.Icon = [Drawing.SystemIcons]::Information }
$tray.Text = 'Insomniac'
function Open-Settings {
  Start-Process "$env:SystemRoot\System32\conhost.exe" -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dir\Insomniac.ps1`""
}
$menu = New-Object Windows.Forms.ContextMenuStrip
$open = $menu.Items.Add('Open Insomniac'); $open.Font = New-Object Drawing.Font($open.Font, [Drawing.FontStyle]::Bold)
$open.add_Click({ Open-Settings })
$tray.ContextMenuStrip = $menu
$tray.add_MouseDoubleClick({ Open-Settings })

# Windows 11 tucks new tray icons into the overflow (^). Show it next to the clock
# the first time it appears; after that, whatever the user chooses in Settings sticks.
function Promote-TrayIcon {
  if (Test-Path $promoted) { return }
  try {
    $done = $false
    Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction Stop | ForEach-Object {
      $k = Get-ItemProperty $_.PSPath
      if ("$($k.InitialTooltip)" -like 'Insomniac*') { Set-ItemProperty $_.PSPath -Name IsPromoted -Value 1 -Type DWord; $done = $true }
    }
    if ($done) { Set-Content $promoted 'done' }
  } catch {}
}

function Get-Labels {
  $map = @{}
  try { foreach ($a in @((Get-Content $cfg -Raw -ErrorAction Stop | ConvertFrom-Json))) { if ($a.enabled) { $map["$($a.name)".ToLower()] = if ($a.label) { "$($a.label)" } else { "$($a.name)" } } } } catch {}
  $map
}

function Check {
  try {
    $labels = Get-Labels
    $hit = ''
    if ($labels.Count) {
      $procs = @(Get-CimInstance Win32_Process -Property ProcessId,Name,ParentProcessId,CommandLine -ErrorAction SilentlyContinue)
      $byId = @{}; foreach ($p in $procs) { $byId[[int]$p.ProcessId] = $p }
      foreach ($p in $procs) {
        $n = [IO.Path]::GetFileNameWithoutExtension($p.Name).ToLower()
        if (-not $labels.ContainsKey($n)) { continue }
        if ($p.ProcessId -eq $PID -or "$($p.CommandLine)" -like '*\Insomniac\*') { continue }
        if ($shells -contains $n) {
          $par  = $byId[[int]$p.ParentProcessId]
          $inWT = $par -and $par.Name -eq 'WindowsTerminal.exe'
          $win  = $false; try { $win = (Get-Process -Id $p.ProcessId -ErrorAction Stop).MainWindowHandle -ne 0 } catch {}
          if (-not ($inWT -or $win)) { continue }
        }
        $hit = $n; break
      }
    }
    if ($hit -and -not $script:held)     { [void][W.P]::SetThreadExecutionState($CONT -bor $SYS); $script:held = $true }
    elseif (-not $hit -and $script:held) { [void][W.P]::SetThreadExecutionState($CONT); $script:held = $false }

    if ($hit) {
      $t = "Insomniac: keeping PC awake ($($labels[$hit]))"
      if ($t.Length -gt 63) { $t = $t.Substring(0, 62) + ')' }
      $tray.Text = $t
      if (-not $tray.Visible) { $tray.Visible = $true }
      Promote-TrayIcon   # retried until Windows has registered the icon; no-op afterwards
    } elseif ($tray.Visible) { $tray.Visible = $false }

    if ($hit -ne $script:last) { try { Set-Content $statusFile $hit -ErrorAction Stop; $script:last = $hit } catch {} }
  } catch {}
}

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 30000
$timer.add_Tick({ Check })
$timer.Start()
Check
[Windows.Forms.Application]::Run()
$tray.Visible = $false; $tray.Dispose()
