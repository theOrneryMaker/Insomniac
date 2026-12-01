# Insomniac - choose which programs keep the PC awake while they're open.
$AppVersion = '1.2.0'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Name D -Namespace W -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, string l);
'@

# Only one settings window: if one is already open, bring it to the front instead.
$created = $false
$mutex = New-Object Threading.Mutex($false, 'Local\Insomniac.Settings', [ref]$created)
if (-not $created) {
  foreach ($o in Get-CimInstance Win32_Process -Filter "CommandLine LIKE '%Insomniac.ps1%'" -ErrorAction SilentlyContinue) {
    if ($o.ProcessId -eq $PID) { continue }
    $h = [IntPtr]::Zero; try { $h = (Get-Process -Id $o.ProcessId -ErrorAction Stop).MainWindowHandle } catch {}
    if ($h -ne [IntPtr]::Zero) {
      if ([W.D]::IsIconic($h)) { [void][W.D]::ShowWindow($h, 9) }   # 9 = SW_RESTORE
      [void][W.D]::SetForegroundWindow($h); break
    }
  }
  exit
}

[void][W.D]::SetProcessDPIAware()
[Windows.Forms.Application]::EnableVisualStyles()

$dir          = $PSScriptRoot
$cfg          = Join-Path $dir 'apps.json'
$settingsFile = Join-Path $dir 'settings.json'
$statusFile   = Join-Path $dir 'status.txt'
$pauseFile    = Join-Path $dir 'pause.txt'
$g = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $S = $g.DpiX / 96; $g.Dispose()
function px([double]$v) { [int]($v * $S) }
function Pad($l, $t, $r, $b) { New-Object Windows.Forms.Padding((px $l), (px $t), (px $r), (px $b)) }
$font = New-Object Drawing.Font('Segoe UI', 10)
$bold = New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold)
$hiColor = [Drawing.Color]::FromArgb(255, 243, 196)   # highlight for programs found open
$script:loading = $true
$script:syncing = $false
$script:hidden = @{}          # programs the user removed: name -> label (kept so the scan doesn't re-add them)
$script:settings = $null
$hasBattery = -not ([int][Windows.Forms.SystemInformation]::PowerStatus.BatteryChargeStatus -band 128)   # 128 = NoSystemBattery
# Shared launchers/hosts: ticking one would match unrelated programs, so the scan skips them.
$genericHosts = 'chrome_proxy','msedge_proxy','javaw','java','pythonw','wslg','wsl','rundll32','cmd','conhost','update'
# Background/shell processes that have a window but aren't programs people pick.
$notPrograms  = 'applicationframehost','textinputhost','shellexperiencehost','searchhost','startmenuexperiencehost','conhost','lockapp','systemsettings'

function Get-Desc($path, $fallback) {
  try { $d = [Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileDescription; if ($d) { return $d.Trim() } } catch {}
  $fallback
}
function Get-SleepMinutes {
  # powercfg's labels are translated on non-English Windows, but the values are always hex
  # and the last two are the AC (plugged in) and DC (battery) settings. $null = couldn't read.
  try {
    $hex = @(powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE | ForEach-Object { if ("$_" -match '(0x[0-9a-fA-F]+)\s*$') { $Matches[1] } })
    if ($hex.Count -lt 2) { return $null }
    [pscustomobject]@{ ac = [int]([Convert]::ToInt64($hex[-2], 16) / 60); dc = [int]([Convert]::ToInt64($hex[-1], 16) / 60) }
  } catch { $null }
}

# Installed programs from the Start menu shortcuts: exe name -> shortcut name.
function Find-InstalledApps {
  $sh = New-Object -ComObject WScript.Shell
  $found = @{}
  foreach ($d in [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms')) {
    foreach ($f in Get-ChildItem $d -Recurse -Filter *.lnk -ErrorAction SilentlyContinue) {
      try { $s = $sh.CreateShortcut($f.FullName) } catch { continue }
      $t = $s.TargetPath
      # Squirrel apps (Discord, etc.) launch through Update.exe --processStart Real.exe
      if ($t -match '(?i)\\update\.exe$' -and $s.Arguments -match '--processStart\s+"?([^"\s]+\.exe)') { $t = Join-Path (Split-Path $t) $Matches[1] }
      if ($t -notmatch '(?i)\.exe$' -or $t -like "$env:SystemRoot\*") { continue }
      $n = [IO.Path]::GetFileNameWithoutExtension($t).ToLower()
      if ($genericHosts -contains $n -or $n -match 'unins|setup|install|updater|crash|report') { continue }
      if (-not $found.ContainsKey($n) -or $f.BaseName.Length -lt $found[$n].Length) { $found[$n] = $f.BaseName }
    }
  }
  $found
}
# Cheap fingerprint of the Start menu, so the (slower) scan only reruns when shortcuts change.
function Get-StartMenuStamp {
  $items = foreach ($d in [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms')) { Get-ChildItem $d -Recurse -ErrorAction SilentlyContinue }
  "$(@($items).Count)|$((@($items) | Measure-Object -Property LastWriteTimeUtc -Maximum).Maximum.Ticks)"
}

# ---------- program list ----------
function Find-Row($name) { foreach ($r in $grid.Rows) { if ($r.Tag -eq $name) { return $r } }; $null }
function Save-Apps {
  if ($script:loading) { return }
  $list = @(foreach ($r in $grid.Rows) {
    [pscustomobject]@{ name = $r.Tag; label = "$($r.Cells['program'].Value)"; enabled = [bool]$r.Cells['awake'].Value; screen = [bool]$r.Cells['screen'].Value }
  })
  $list += @(foreach ($k in $script:hidden.Keys) { [pscustomobject]@{ name = $k; label = $script:hidden[$k]; enabled = $false; screen = $false; hidden = $true } })
  try { Set-Content $cfg (ConvertTo-Json -InputObject $list) -Encoding UTF8 -ErrorAction Stop }
  catch { [Windows.Forms.MessageBox]::Show("Couldn't save the list:`n$($_.Exception.Message)", 'Insomniac') | Out-Null }
}
# Adds a program (or returns the existing row). Re-adding a removed program brings it back.
function Add-App($name, $label, $enabled = $false, $screen = $false) {
  $name = "$name".ToLower()
  $r = Find-Row $name
  if ($r) { return $r }
  $script:hidden.Remove($name)
  $i = $grid.Rows.Add([bool]$enabled, [bool]$screen, $label, "$name.exe", '')
  $r = $grid.Rows[$i]; $r.Tag = $name
  $r
}
# Order: highlighted (found open) first, then checked, then A-Z.
function Sort-Grid {
  $rows = @($grid.Rows | Sort-Object @{ e = { $_.DefaultCellStyle.BackColor -eq $hiColor }; Descending = $true },
                                     @{ e = { [bool]$_.Cells['awake'].Value }; Descending = $true },
                                     @{ e = { "$($_.Cells['program'].Value)" } })
  $script:syncing = $true
  $grid.Rows.Clear(); foreach ($r in $rows) { [void]$grid.Rows.Add($r) }
  $script:syncing = $false
  if ($grid.Rows.Count) { $grid.FirstDisplayedScrollingRowIndex = 0 }
}
function Apply-Filter {
  $q = $search.Text.Trim()
  $grid.CurrentCell = $null
  foreach ($r in $grid.Rows) {
    $r.Visible = (-not $q) -or "$($r.Cells['program'].Value)" -like "*$q*" -or "$($r.Cells['file'].Value)" -like "*$q*"
  }
}

# ---------- window ----------
$form = New-Object Windows.Forms.Form
$form.Text = "Insomniac $AppVersion"; $form.Font = $font
$form.ClientSize = New-Object Drawing.Size((px 620), (px 720)); $form.MinimumSize = New-Object Drawing.Size((px 560), (px 620))
$form.StartPosition = 'CenterScreen'
try { $form.Icon = New-Object Drawing.Icon((Join-Path $dir 'Insomniac.ico')) } catch {}

$root = New-Object Windows.Forms.TableLayoutPanel
$root.Dock = 'Fill'; $root.ColumnCount = 1; $root.Padding = New-Object Windows.Forms.Padding((px 12))
foreach ($st in 'AutoSize','AutoSize','AutoSize','Percent','AutoSize','AutoSize','AutoSize') {
  [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::$st, 100)))
}
$form.Controls.Add($root)

$status = New-Object Windows.Forms.Label
$status.AutoSize = $true; $status.Font = $bold; $status.Margin = Pad 0 0 0 6
$root.Controls.Add($status, 0, 0)

$intro = New-Object Windows.Forms.Label
$intro.AutoSize = $true; $intro.MaximumSize = New-Object Drawing.Size((px 590), 0)
$intro.Text = 'Tick Keep awake for programs that should stop the PC sleeping while they''re open. Tick Screen on to keep the display on as well.'
$intro.Margin = Pad 0 0 0 8
$root.Controls.Add($intro, 0, 1)

$search = New-Object Windows.Forms.TextBox
$search.Dock = 'Fill'; $search.Margin = Pad 0 0 0 6
$root.Controls.Add($search, 0, 2)
$search.add_HandleCreated({ [void][W.D]::SendMessage($search.Handle, 0x1501, [IntPtr]1, 'Search programs') })   # EM_SETCUEBANNER

$grid = New-Object Windows.Forms.DataGridView
$grid.Dock = 'Fill'; $grid.AllowUserToAddRows = $false; $grid.AllowUserToDeleteRows = $false; $grid.AllowUserToResizeRows = $false
$grid.RowHeadersVisible = $false; $grid.SelectionMode = 'FullRowSelect'; $grid.MultiSelect = $false
$grid.BackgroundColor = [Drawing.SystemColors]::Window; $grid.BorderStyle = 'FixedSingle'; $grid.CellBorderStyle = 'SingleHorizontal'
$grid.GridColor = [Drawing.Color]::FromArgb(235, 235, 235); $grid.EnableHeadersVisualStyles = $true
$grid.ColumnHeadersHeightSizeMode = 'AutoSize'; $grid.RowTemplate.Height = (px 26)
$grid.DefaultCellStyle.SelectionBackColor = [Drawing.Color]::FromArgb(204, 228, 247); $grid.DefaultCellStyle.SelectionForeColor = [Drawing.SystemColors]::ControlText
function Add-Col($type, $name, $header, $width, $fill = $false) {
  $c = New-Object "Windows.Forms.DataGridView$($type)Column"; $c.Name = $name; $c.HeaderText = $header
  if ($fill) { $c.AutoSizeMode = 'Fill' } else { $c.Width = (px $width) }
  if ($type -eq 'TextBox') { $c.ReadOnly = $true }
  $c.SortMode = 'NotSortable'
  [void]$grid.Columns.Add($c); $c
}
[void](Add-Col 'CheckBox' 'awake' 'Keep awake' 90)
[void](Add-Col 'CheckBox' 'screen' 'Screen on' 80)
[void](Add-Col 'TextBox' 'program' 'Program' 0 $true)
[void](Add-Col 'TextBox' 'file' 'File' 150)
[void](Add-Col 'TextBox' 'state' 'Status' 70)
$root.Controls.Add($grid, 0, 3)

$btns = New-Object Windows.Forms.FlowLayoutPanel
$btns.AutoSize = $true; $btns.Dock = 'Fill'; $btns.Margin = Pad 0 8 0 0
function New-Btn($text) { $b = New-Object Windows.Forms.Button; $b.Text = $text; $b.AutoSize = $true; $b.Padding = Pad 4 2 4 2; $btns.Controls.Add($b); $b }
$bFind    = New-Btn 'Find open programs'
$bBrowse  = New-Btn 'Browse for .exe...'
$bRemove  = New-Btn 'Remove'
$bStart   = New-Btn 'Turn on'; $bStart.Visible = $false
$bResume  = New-Btn 'Resume now'; $bResume.Visible = $false
$hint = New-Object Windows.Forms.Label; $hint.AutoSize = $true; $hint.ForeColor = [Drawing.SystemColors]::GrayText; $hint.Margin = Pad 6 8 0 0
$btns.Controls.Add($hint)
$root.Controls.Add($btns, 0, 4)

# Layout helpers for the two option boxes
function New-Group($text, $row) {
  $gb = New-Object Windows.Forms.GroupBox; $gb.Text = $text; $gb.AutoSize = $true; $gb.AutoSizeMode = 'GrowAndShrink'
  $gb.Dock = 'Fill'; $gb.Margin = Pad 0 10 0 0; $gb.Padding = Pad 8 4 8 6
  $in = New-Object Windows.Forms.FlowLayoutPanel; $in.FlowDirection = 'TopDown'; $in.WrapContents = $false; $in.AutoSize = $true; $in.Dock = 'Fill'
  $gb.Controls.Add($in); $root.Controls.Add($gb, 0, $row); $in
}
function New-Row($parent) { $r = New-Object Windows.Forms.FlowLayoutPanel; $r.AutoSize = $true; $r.WrapContents = $false; $r.Margin = Pad 0 0 0 2; $parent.Controls.Add($r); $r }
function New-Text($text) { $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.AutoSize = $true; $l.Margin = Pad 0 6 4 0; $l }
function New-Num($max) { $n = New-Object Windows.Forms.NumericUpDown; $n.Minimum = 0; $n.Maximum = $max; $n.Width = (px 64); $n.Margin = Pad 0 3 4 0; $n }
function New-Time { $t = New-Object Windows.Forms.DateTimePicker; $t.Format = 'Custom'; $t.CustomFormat = [Globalization.CultureInfo]::CurrentCulture.DateTimeFormat.ShortTimePattern; $t.ShowUpDown = $true; $t.Width = (px 100); $t.Margin = Pad 0 3 4 0; $t }
function New-Check($text) { $c = New-Object Windows.Forms.CheckBox; $c.Text = $text; $c.AutoSize = $true; $c.Margin = Pad 0 6 4 0; $c }

$opt = New-Group 'Also keep the PC awake' 5
$r = New-Row $opt; $numGrace = New-Num 240
$r.Controls.AddRange(@((New-Text 'For'), $numGrace, (New-Text 'min after a program closes or a download ends')))
$r = New-Row $opt; $chkSched = New-Check 'Every day between'; $tStart = New-Time; $tEnd = New-Time
$r.Controls.AddRange(@($chkSched, $tStart, (New-Text 'and'), $tEnd))
$r = New-Row $opt; $chkDown = New-Check 'While downloading faster than 1 MB/s'
$r.Controls.Add($chkDown)

$sl = New-Group 'Normal sleep' 6
$r = New-Row $sl; $numAC = New-Num 600; $numDC = New-Num 600
$bApply = New-Object Windows.Forms.Button; $bApply.Text = 'Apply'; $bApply.AutoSize = $true; $bApply.Margin = Pad 8 1 0 0
if ($hasBattery) { $r.Controls.AddRange(@((New-Text 'Sleep after'), $numAC, (New-Text 'min plugged in,'), $numDC, (New-Text 'min on battery'), $bApply)) }
else             { $r.Controls.AddRange(@((New-Text 'Sleep after'), $numAC, (New-Text 'min idle'), $bApply)) }
$note = New-Text '0 = never sleep'; $note.ForeColor = [Drawing.SystemColors]::GrayText; $note.Margin = Pad 0 2 0 0; $sl.Controls.Add($note)

# ---------- behaviour ----------
function Set-SleepBoxes {
  $script:sleep = Get-SleepMinutes
  if ($script:sleep) { $numAC.Value = [Math]::Min(600, $script:sleep.ac); $numDC.Value = [Math]::Min(600, $script:sleep.dc) }
}
Set-SleepBoxes

function Save-Settings {
  if ($script:loading) { return }
  $tStart.Enabled = $chkSched.Checked; $tEnd.Enabled = $chkSched.Checked
  $o = [pscustomobject]@{
    graceMinutes  = [int]$numGrace.Value
    scheduleOn    = $chkSched.Checked
    scheduleStart = $tStart.Value.ToString('HH:mm')
    scheduleEnd   = $tEnd.Value.ToString('HH:mm')
    downloadOn    = $chkDown.Checked
    scanStamp     = "$($script:scanStamp)"
  }
  try { Set-Content $settingsFile (ConvertTo-Json $o) -Encoding UTF8 -ErrorAction Stop }
  catch { [Windows.Forms.MessageBox]::Show("Couldn't save settings:`n$($_.Exception.Message)", 'Insomniac') | Out-Null }
}

function Refresh-Status {
  $open = @{}; foreach ($p in Get-Process) { $open[$p.Name.ToLower()] = $true }
  foreach ($r in $grid.Rows) { $t = if ($open[$r.Tag]) { 'Open' } else { '' }; if ("$($r.Cells['state'].Value)" -ne $t) { $r.Cells['state'].Value = $t } }
  $state = ''; try { $state = "$((Get-ScheduledTask -TaskName Insomniac -ErrorAction Stop).State)" } catch {}
  $taskOk = $state -eq 'Running'
  $why = ''; try { $why = (Get-Content $statusFile -Raw -ErrorAction Stop).Trim() } catch {}
  $paused = $null
  try {
    $u = [datetime]::Parse((Get-Content $pauseFile -Raw -ErrorAction Stop).Trim(), $null, [Globalization.DateTimeStyles]::RoundtripKind)
    if ($u -gt (Get-Date)) { $paused = $u }
  } catch {}
  if ($bStart.Visible -ne (-not $taskOk)) { $bStart.Visible = -not $taskOk }
  $showResume = $taskOk -and [bool]$paused
  if ($bResume.Visible -ne $showResume) { $bResume.Visible = $showResume }

  $onBattery = [Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Offline'
  $cur = if ($script:sleep) { if ($onBattery) { $script:sleep.dc } else { $script:sleep.ac } } else { $null }
  $src = if (-not $hasBattery) { '' } elseif ($onBattery) { ' on battery' } else { ' when plugged in' }
  $plain = [Drawing.SystemColors]::ControlText
  if (-not $taskOk) {
    $status.ForeColor = [Drawing.Color]::Firebrick
    $status.Text = if ($state -eq 'Disabled') { 'Insomniac is turned off - sleep will not be blocked' } else { 'Insomniac is not running - sleep will not be blocked' }
  }
  elseif ($paused)          { $status.ForeColor = [Drawing.Color]::DarkOrange; $status.Text = "Paused until $($paused.ToString('t')) - sleep allowed" }
  elseif ($why)             { $status.ForeColor = [Drawing.Color]::SeaGreen;   $status.Text = "Staying awake - $why" }
  elseif ($null -eq $cur)   { $status.ForeColor = $plain; $status.Text = 'Sleep allowed - normal Windows sleep settings apply' }
  elseif ($cur -eq 0)       { $status.ForeColor = $plain; $status.Text = "Sleep is off - PC never sleeps$src" }
  else                      { $status.ForeColor = $plain; $status.Text = "Sleep allowed - PC sleeps after $cur min idle$src" }
}

# Commit checkbox clicks immediately (DataGridView otherwise waits until the cell loses focus).
$grid.add_CurrentCellDirtyStateChanged({ if ($grid.IsCurrentCellDirty) { [void]$grid.CommitEdit('CurrentCellChange') } })
$grid.add_CellValueChanged({
  if ($script:loading -or $script:syncing -or $_.RowIndex -lt 0) { return }
  $r = $grid.Rows[$_.RowIndex]; $col = $grid.Columns[$_.ColumnIndex].Name
  $script:syncing = $true
  if ($col -eq 'screen' -and [bool]$r.Cells['screen'].Value) { $r.Cells['awake'].Value = $true }     # screen on implies awake
  if ($col -eq 'awake' -and -not [bool]$r.Cells['awake'].Value) { $r.Cells['screen'].Value = $false } # not awake means no screen either
  $script:syncing = $false
  if ($col -in 'awake','screen') { Save-Apps }
})

$search.add_TextChanged({ Apply-Filter })

$bRemove.add_Click({
  $r = $grid.CurrentRow
  if (-not $r) { [Windows.Forms.MessageBox]::Show('Select a program in the list first.', 'Insomniac') | Out-Null; return }
  $label = "$($r.Cells['program'].Value)"
  $ans = [Windows.Forms.MessageBox]::Show($form, "Remove $label from the list?`n`nIt won't be added back by the program scan. To bring it back later, use Browse for .exe or Find open programs while it's running.", 'Insomniac', 'YesNo', 'Question')
  if ($ans -ne 'Yes') { return }
  $script:hidden[$r.Tag] = $label
  $grid.Rows.Remove($r); Save-Apps; Refresh-Status
})
$grid.add_KeyDown({ if ($_.KeyCode -eq 'Delete') { $_.Handled = $true; $bRemove.PerformClick() } })

$bBrowse.add_Click({
  $d = New-Object Windows.Forms.OpenFileDialog
  $d.Filter = 'Programs (*.exe)|*.exe'; $d.InitialDirectory = $env:ProgramFiles
  if ($d.ShowDialog($form) -eq 'OK') {
    $n = [IO.Path]::GetFileNameWithoutExtension($d.FileName)
    $r = Add-App $n (Get-Desc $d.FileName $n) $true
    $r.Cells['awake'].Value = $true
    $search.Text = ''; Save-Apps; Refresh-Status
    $grid.CurrentCell = $r.Cells['program']; $grid.FirstDisplayedScrollingRowIndex = $r.Index
  }
})

$bFind.add_Click({
  $form.Cursor = 'WaitCursor'
  $open = @{}
  foreach ($p in Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.Id -ne $PID }) {
    $n = $p.Name.ToLower()
    if ($notPrograms -contains $n -or $open.ContainsKey($n)) { continue }
    $path = $null; try { $path = $p.MainModule.FileName } catch {}
    $open[$n] = if ($path) { Get-Desc $path $p.Name } else { $p.Name }
  }
  $added = 0
  foreach ($n in $open.Keys) {
    if ($script:hidden.ContainsKey($n)) { continue }       # the user removed it on purpose
    if (-not (Find-Row $n)) { [void](Add-App $n $open[$n]); $added++ }
  }
  $count = 0
  foreach ($r in $grid.Rows) {
    $isOpen = $open.ContainsKey($r.Tag)
    $r.DefaultCellStyle.BackColor = if ($isOpen) { $hiColor } else { [Drawing.Color]::Empty }
    if ($isOpen) { $count++ }
  }
  $search.Text = ''
  Sort-Grid; Save-Apps; Refresh-Status
  $grid.CurrentCell = $null
  $hint.Text = if ($count) { "$count open program$(if ($count -ne 1) { 's' }) highlighted at the top" } else { 'No open programs found' }
  if ($added) { $hint.Text += " ($added new)" }
  $form.Cursor = 'Default'
})

foreach ($c in $numGrace, $tStart, $tEnd) { $c.add_ValueChanged({ Save-Settings }) }
foreach ($c in $chkSched, $chkDown) { $c.add_CheckedChanged({ Save-Settings }) }

$bApply.add_Click({
  $ok = $true
  powercfg /setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE ([int]$numAC.Value * 60) | Out-Null; $ok = $ok -and $LASTEXITCODE -eq 0
  if ($hasBattery) { powercfg /setdcvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE ([int]$numDC.Value * 60) | Out-Null; $ok = $ok -and $LASTEXITCODE -eq 0 }
  powercfg /setactive SCHEME_CURRENT | Out-Null
  $want = @{ ac = [int]$numAC.Value; dc = [int]$numDC.Value }
  Set-SleepBoxes
  $s = $script:sleep
  if (-not $ok -or -not $s -or $s.ac -ne $want.ac -or ($hasBattery -and $s.dc -ne $want.dc)) {
    [Windows.Forms.MessageBox]::Show($form, "Windows didn't accept the new sleep timer.`n`nOn work or school PCs these settings are often managed by the organization. You can also try Settings > System > Power.", 'Insomniac', 'OK', 'Warning') | Out-Null
  }
  Refresh-Status
})

$bStart.add_Click({
  # Quit from the tray turns the task off, so turn it back on before starting it.
  try {
    Enable-ScheduledTask -TaskName Insomniac -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName Insomniac -ErrorAction Stop; Start-Sleep -Milliseconds 1500
  }
  catch { [Windows.Forms.MessageBox]::Show("Couldn't turn Insomniac on:`n$($_.Exception.Message)`n`nRunning Install.cmd again will fix this.", 'Insomniac') | Out-Null }
  Refresh-Status
})

$bResume.add_Click({ Remove-Item $pauseFile -ErrorAction SilentlyContinue; Refresh-Status })

# ---------- load ----------
try {
  foreach ($a in @((Get-Content $cfg -Raw -ErrorAction Stop | ConvertFrom-Json))) {
    if (-not $a.name) { continue }
    $label = if ($a.label) { "$($a.label)" } else { "$($a.name)" }
    if ($a.hidden) { $script:hidden["$($a.name)".ToLower()] = $label }
    else { [void](Add-App $a.name $label ([bool]$a.enabled) ([bool]$a.screen)) }
  }
} catch {}
try { $script:settings = Get-Content $settingsFile -Raw -ErrorAction Stop | ConvertFrom-Json } catch {}
$set = $script:settings
$script:scanStamp = "$($set.scanStamp)"
$numGrace.Value = if ($null -ne $set.graceMinutes) { [Math]::Min(240, [int]$set.graceMinutes) } else { 5 }
$chkSched.Checked = [bool]$set.scheduleOn
$chkDown.Checked = [bool]$set.downloadOn
function To-Time($s, $default) { $t = [TimeSpan]::Zero; if (-not [TimeSpan]::TryParse("$s", [ref]$t)) { $t = [TimeSpan]::Parse($default) }; [datetime]::Today + $t }
$tStart.Value = To-Time $set.scheduleStart '09:00'
$tEnd.Value   = To-Time $set.scheduleEnd '17:00'
$tStart.Enabled = $chkSched.Checked; $tEnd.Enabled = $chkSched.Checked
Sort-Grid
$script:loading = $false

# Look for newly installed programs once the window is showing (skipped if the Start menu hasn't changed).
function Invoke-Scan {
  $stamp = Get-StartMenuStamp
  if ($stamp -eq $script:scanStamp -and $grid.Rows.Count) { return }
  $hint.Text = 'Looking for installed programs...'; $form.Cursor = 'WaitCursor'; $form.Refresh()
  $added = 0
  $found = Find-InstalledApps
  foreach ($n in $found.Keys) {
    if ($script:hidden.ContainsKey($n) -or (Find-Row $n)) { continue }
    [void](Add-App $n $found[$n]); $added++
  }
  $script:scanStamp = $stamp
  if ($added) { Sort-Grid; Save-Apps }
  Save-Settings
  $hint.Text = if ($added) { "Found $added installed program$(if ($added -ne 1) { 's' })" } else { '' }
  $form.Cursor = 'Default'
}

$timer = New-Object Windows.Forms.Timer; $timer.Interval = 5000; $timer.add_Tick({ Refresh-Status })
$form.add_Shown({ Refresh-Status; Invoke-Scan; $grid.CurrentCell = $null; $timer.Start() })
[void]$form.ShowDialog()
$timer.Dispose()
$mutex.Dispose()
