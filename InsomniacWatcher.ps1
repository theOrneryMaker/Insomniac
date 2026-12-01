# Insomniac watcher. Holds off sleep while any enabled program in apps.json is open, plus the
# optional triggers in settings.json (daily hours, downloads, and a wait after either ends).
# Its tray icon by the clock is coloured while keeping the PC awake and grey otherwise;
# right-click it to open settings, pause for an hour, or quit.
# Edit the list with the Insomniac window (Insomniac.ps1). Runs from scheduled task "Insomniac".
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Name P -Namespace W -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
'@
[void][W.P]::SetProcessDPIAware()

$dir        = $PSScriptRoot
$cfg        = Join-Path $dir 'apps.json'
$settingsFile = Join-Path $dir 'settings.json'
$statusFile = Join-Path $dir 'status.txt'
$pauseFile  = Join-Path $dir 'pause.txt'          # holds the time a pause ends; deleted on resume
$promoted   = Join-Path $dir 'tray-promoted.flag'
$logFile    = Join-Path $dir 'watcher.log'
$shells     = 'powershell','pwsh','cmd'   # console shells only count when they have a window (or live in Terminal)
$CONT = [uint32]2147483648; $SYS = [uint32]1; $DISP = [uint32]2   # ES_CONTINUOUS, ES_SYSTEM_REQUIRED, ES_DISPLAY_REQUIRED
$script:exec = $CONT; $script:last = $null; $script:lastKey = ''; $script:lastErr = $null; $script:trayState = $null
$script:lastActive = $null; $script:lastWhat = ''; $script:netPrev = $null; $script:netRate = 0

# Only one watcher at a time (the task's IgnoreNew doesn't cover copies started by hand).
$created = $false
$mutex = New-Object Threading.Mutex($false, 'Local\Insomniac.Watcher', [ref]$created)
if (-not $created) { exit }

# Small troubleshooting log; rolls over to watcher.log.old at 256 KB.
function Write-Log($msg) {
  try {
    if ((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 256KB) { Move-Item $logFile "$logFile.old" -Force }
    Add-Content $logFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" -Encoding UTF8
  } catch {}
}
Write-Log "Watcher started (PID $PID)"

function Get-PausedUntil {
  try {
    $u = [datetime]::Parse((Get-Content $pauseFile -Raw -ErrorAction Stop).Trim(), $null, [Globalization.DateTimeStyles]::RoundtripKind)
    if ($u -gt (Get-Date)) { return $u }
  } catch {}
  $null
}

# ---------- tray icon ----------
function New-GreyIcon([Drawing.Icon]$ico) {
  $src = $ico.ToBitmap()
  $bmp = New-Object Drawing.Bitmap($src.Width, $src.Height)
  $g = [Drawing.Graphics]::FromImage($bmp)
  [single[][]]$m = @(@(.3,.3,.3,0,0), @(.59,.59,.59,0,0), @(.11,.11,.11,0,0), @(0,0,0,1,0), @(0,0,0,0,1))
  $attr = New-Object Drawing.Imaging.ImageAttributes
  $attr.SetColorMatrix((New-Object Drawing.Imaging.ColorMatrix(,$m)))
  $g.DrawImage($src, (New-Object Drawing.Rectangle(0, 0, $src.Width, $src.Height)), 0, 0, $src.Width, $src.Height, [Drawing.GraphicsUnit]::Pixel, $attr)
  $g.Dispose(); $src.Dispose()
  [Drawing.Icon]::FromHandle($bmp.GetHicon())
}
try { $iconOn = New-Object Drawing.Icon((Join-Path $dir 'Insomniac.ico'), [Windows.Forms.SystemInformation]::SmallIconSize) }
catch { $iconOn = [Drawing.SystemIcons]::Information }
try { $iconOff = New-GreyIcon $iconOn } catch { $iconOff = $iconOn }

$tray = New-Object Windows.Forms.NotifyIcon
$tray.Icon = $iconOff; $tray.Text = 'Insomniac'

function Open-Settings {
  Start-Process "$env:SystemRoot\System32\conhost.exe" -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$dir\Insomniac.ps1`""
}
function Set-Tray($state, $text) {
  if ($text.Length -gt 63) { $text = $text.Substring(0, 62) + ')' }
  if ($tray.Text -ne $text) { $tray.Text = $text }
  if ($state -ne $script:trayState) { $tray.Icon = $(if ($state -eq 'awake') { $iconOn } else { $iconOff }); $script:trayState = $state }
}

$menu = New-Object Windows.Forms.ContextMenuStrip
$miOpen   = $menu.Items.Add('Open Insomniac'); $miOpen.Font = New-Object Drawing.Font($miOpen.Font, [Drawing.FontStyle]::Bold)
[void]$menu.Items.Add('-')
$miPause  = $menu.Items.Add('Pause for 1 hour')
$miResume = $menu.Items.Add('Resume now')
[void]$menu.Items.Add('-')
$miQuit   = $menu.Items.Add('Quit')
$tray.ContextMenuStrip = $menu

$menu.add_Opening({
  $p = Get-PausedUntil
  $miPause.Visible = -not $p
  $miResume.Visible = [bool]$p
  if ($p) { $miResume.Text = "Resume now (paused until $($p.ToString('t')))" }
})
$miOpen.add_Click({ Open-Settings })
$tray.add_MouseDoubleClick({ Open-Settings })
$miPause.add_Click({
  try { Set-Content $pauseFile (Get-Date).AddHours(1).ToString('o') -ErrorAction Stop; Write-Log 'Paused for 1 hour' } catch { Write-Log "Couldn't pause: $($_.Exception.Message)" }
  Check
})
$miResume.add_Click({
  Remove-Item $pauseFile -ErrorAction SilentlyContinue; Write-Log 'Resumed'
  Check
})
$miQuit.add_Click({
  $ans = [Windows.Forms.MessageBox]::Show("Quit Insomniac?`n`nThe PC will sleep normally again. Insomniac won't start again, even after a restart, until you turn it back on from the Insomniac window.", 'Insomniac', 'OKCancel', 'Question')
  if ($ans -ne 'OK') { return }
  # Turn the task off first, otherwise its 5-minute self-restart would bring the watcher straight back.
  try { Disable-ScheduledTask -TaskName Insomniac -ErrorAction Stop | Out-Null; Write-Log 'Quit from tray (task turned off)' }
  catch { Write-Log "Quit from tray, but couldn't turn off the task, so it may start again: $($_.Exception.Message)" }
  $timer.Stop(); $cfgTimer.Stop()
  [void][W.P]::SetThreadExecutionState($CONT); $script:exec = $CONT
  try { Set-Content $statusFile '' } catch {}
  [Windows.Forms.Application]::Exit()
})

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

# Enabled programs: name -> @{ label; screen }
function Get-Apps {
  $map = @{}
  try {
    foreach ($a in @((Get-Content $cfg -Raw -ErrorAction Stop | ConvertFrom-Json))) {
      if ($a.enabled -and $a.name) { $map["$($a.name)".ToLower()] = @{ label = $(if ($a.label) { "$($a.label)" } else { "$($a.name)" }); screen = [bool]$a.screen } }
    }
  } catch {}
  $map
}

function Get-Settings {
  $s = @{ graceMinutes = 5; scheduleOn = $false; scheduleStart = '09:00'; scheduleEnd = '17:00'; downloadOn = $false }
  try { $j = Get-Content $settingsFile -Raw -ErrorAction Stop | ConvertFrom-Json; foreach ($k in @($s.Keys)) { if ($null -ne $j.$k) { $s[$k] = $j.$k } } } catch {}
  $s
}

# Average download speed (bytes/sec) across network adapters since the previous measurement.
function Get-DownloadRate {
  $bytes = [long]0
  foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
    if ($n.OperationalStatus -ne 'Up' -or 'Loopback','Tunnel' -contains "$($n.NetworkInterfaceType)") { continue }
    try { $bytes += $n.GetIPStatistics().BytesReceived } catch {}
  }
  $now = [DateTime]::UtcNow
  if ($script:netPrev) {
    $secs = ($now - $script:netPrev.t).TotalSeconds
    if ($secs -lt 5) { return $script:netRate }   # too soon after the last reading to be meaningful
    $script:netRate = if ($bytes -ge $script:netPrev.b) { ($bytes - $script:netPrev.b) / $secs } else { 0 }
  }
  $script:netPrev = @{ t = $now; b = $bytes }
  $script:netRate
}

# Is the time now inside the daily window? Handles windows that cross midnight (e.g. 22:00-06:00).
function Test-Schedule($s) {
  $a = [TimeSpan]::Zero; $b = [TimeSpan]::Zero
  if (-not ([TimeSpan]::TryParse("$($s.scheduleStart)", [ref]$a) -and [TimeSpan]::TryParse("$($s.scheduleEnd)", [ref]$b)) -or $a -eq $b) { return $false }
  $n = (Get-Date).TimeOfDay
  if ($a -lt $b) { $n -ge $a -and $n -lt $b } else { $n -ge $a -or $n -lt $b }
}

# Enabled programs that are open right now, in list order of discovery.
function Find-OpenApps($apps) {
  $found = New-Object Collections.Generic.List[string]
  $procs = @(Get-CimInstance Win32_Process -Property ProcessId,Name,ParentProcessId,CommandLine -ErrorAction SilentlyContinue)
  $byId = @{}; foreach ($p in $procs) { $byId[[int]$p.ProcessId] = $p }
  foreach ($p in $procs) {
    $n = [IO.Path]::GetFileNameWithoutExtension($p.Name).ToLower()
    if (-not $apps.ContainsKey($n) -or $found.Contains($n)) { continue }
    if ($p.ProcessId -eq $PID -or "$($p.CommandLine)" -match '\\Insomniac(Watcher)?\.ps1') { continue }   # skip Insomniac's own scripts
    if ($shells -contains $n) {
      $par  = $byId[[int]$p.ParentProcessId]
      $inWT = $par -and $par.Name -eq 'WindowsTerminal.exe'
      $win  = $false; try { $win = (Get-Process -Id $p.ProcessId -ErrorAction Stop).MainWindowHandle -ne 0 } catch {}
      if (-not ($inWT -or $win)) { continue }
    }
    $found.Add($n)
  }
  ,$found
}

function Check {
  try {
    $paused = Get-PausedUntil
    if (-not $paused -and (Test-Path $pauseFile)) { Remove-Item $pauseFile -ErrorAction SilentlyContinue; Write-Log 'Pause ended' }
    $apps = Get-Apps; $set = Get-Settings
    $rate = if ($set.downloadOn) { Get-DownloadRate } else { $script:netPrev = $null; 0 }
    $why = ''; $key = ''; $screen = $false

    if ($paused) { $script:lastActive = $null }
    else {
      $open = if ($apps.Count) { Find-OpenApps $apps } else { @() }
      if ($open.Count) {
        $first = $apps[$open[0]].label
        $why = if ($open.Count -gt 1) { "$first and $($open.Count - 1) more are open" } else { "$first is open" }
        foreach ($n in $open) { if ($apps[$n].screen) { $screen = $true } }
        if ($screen) { $why += ' (screen kept on)' }
        $key = "apps:$($open -join ',')"
        $script:lastWhat = if ($open.Count -gt 1) { 'the programs closed' } else { "$first closed" }
      }
      elseif ($set.scheduleOn -and (Test-Schedule $set)) {
        $end = ([datetime]::Today + [TimeSpan]::Parse($set.scheduleEnd)).ToString('t')
        $why = "scheduled hours, until $end"; $key = 'schedule'; $script:lastWhat = 'scheduled hours ended'
      }
      elseif ($set.downloadOn -and $rate -ge 1MB) {
        $why = 'downloading ({0:N1} MB/s)' -f ($rate / 1MB); $key = 'download'; $script:lastWhat = 'the download finished'
      }

      if ($why) { $script:lastActive = Get-Date }
      elseif ($script:lastActive -and [int]$set.graceMinutes -gt 0) {
        $left = $script:lastActive.AddMinutes([int]$set.graceMinutes) - (Get-Date)
        if ($left.TotalSeconds -gt 0) { $why = "$([Math]::Ceiling($left.TotalMinutes)) more min after $($script:lastWhat)"; $key = 'grace' }
        else { $script:lastActive = $null }
      }
    }

    $want = if ($why) { [uint32]($CONT -bor $SYS -bor $(if ($screen) { $DISP } else { 0 })) } else { $CONT }
    if ($want -ne $script:exec) { [void][W.P]::SetThreadExecutionState($want); $script:exec = $want }

    if ($why)        { Set-Tray 'awake' "Insomniac: awake - $why" }
    elseif ($paused) { Set-Tray 'idle'  "Insomniac: paused until $($paused.ToString('t'))" }
    else             { Set-Tray 'idle'  'Insomniac: sleep allowed' }
    Promote-TrayIcon   # retried until Windows has registered the icon; no-op afterwards

    if ($why -ne $script:last) { try { Set-Content $statusFile $why -ErrorAction Stop; $script:last = $why } catch {} }
    if ($key -ne $script:lastKey) {
      Write-Log $(if ($why) { "Keeping PC awake: $why" } else { 'Sleep allowed again' })
      $script:lastKey = $key
    }
    $script:lastErr = $null
  } catch {
    # Log each distinct error once, not every 30 seconds.
    $m = "Error: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    if ($m -ne $script:lastErr) { Write-Log $m; $script:lastErr = $m }
  }
}

function Get-Stamp($f) { try { (Get-Item $f -ErrorAction Stop).LastWriteTimeUtc.Ticks } catch { 0 } }
function Get-Stamps { "$(Get-Stamp $cfg)|$(Get-Stamp $pauseFile)|$(Get-Stamp $settingsFile)" }
$script:stamps = Get-Stamps

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 30000
$timer.add_Tick({ Check })
$timer.Start()

# Re-check within ~2 seconds whenever the list or options are saved, or a pause starts/ends.
$cfgTimer = New-Object Windows.Forms.Timer
$cfgTimer.Interval = 2000
$cfgTimer.add_Tick({ $s = Get-Stamps; if ($s -ne $script:stamps) { $script:stamps = $s; Check } })
$cfgTimer.Start()

$tray.Visible = $true
Check
[Windows.Forms.Application]::Run()
$tray.Visible = $false; $tray.Dispose()
$mutex.Dispose()
Write-Log 'Watcher stopped'
