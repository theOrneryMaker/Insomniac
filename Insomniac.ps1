# Insomniac - choose which programs keep the PC awake while they're open.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Name D -Namespace W -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
[void][W.D]::SetProcessDPIAware()
[Windows.Forms.Application]::EnableVisualStyles()

$dir        = $PSScriptRoot
$cfg        = Join-Path $dir 'apps.json'
$statusFile = Join-Path $dir 'status.txt'
$g = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $S = $g.DpiX / 96; $g.Dispose()
function px([double]$v) { [int]($v * $S) }
$font = New-Object Drawing.Font('Segoe UI', 10)
$bold = New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold)
$script:loading = $true

function Get-Desc($path, $fallback) {
  try { $d = [Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileDescription; if ($d) { return $d.Trim() } } catch {}
  $fallback
}
function Get-SleepMinutes {
  try {
    $o = powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE
    $h = (($o | Select-String 'Current AC Power Setting Index') -split ': ')[1].Trim()
    [int]([Convert]::ToInt32($h, 16) / 60)
  } catch { 0 }
}
function Save-Apps {
  if ($script:loading) { return }
  $list = foreach ($it in $lv.Items) { [pscustomobject]@{ name = $it.Tag; label = $it.Text; enabled = $it.Checked } }
  try { Set-Content $cfg (ConvertTo-Json -InputObject @($list)) -Encoding UTF8 -ErrorAction Stop }
  catch { [Windows.Forms.MessageBox]::Show("Couldn't save the list:`n$($_.Exception.Message)", 'Insomniac') | Out-Null }
}
function Add-App($name, $label, $enabled = $true) {
  $name = "$name".ToLower()
  foreach ($it in $lv.Items) { if ($it.Tag -eq $name) { $it.Checked = $true; $it.Selected = $true; return } }
  $it = New-Object Windows.Forms.ListViewItem($label)
  $it.Tag = $name
  [void]$it.SubItems.Add("$name.exe"); [void]$it.SubItems.Add('')
  $it.Checked = [bool]$enabled
  [void]$lv.Items.Add($it)
  Save-Apps
}

# ---------- window ----------
$form = New-Object Windows.Forms.Form
$form.Text = 'Insomniac'; $form.Font = $font
$form.ClientSize = New-Object Drawing.Size((px 560), (px 520)); $form.MinimumSize = New-Object Drawing.Size((px 460), (px 400))
$form.StartPosition = 'CenterScreen'
try { $form.Icon = New-Object Drawing.Icon((Join-Path $dir 'Insomniac.ico')) } catch {}

$root = New-Object Windows.Forms.TableLayoutPanel
$root.Dock = 'Fill'; $root.ColumnCount = 1; $root.Padding = New-Object Windows.Forms.Padding((px 12))
foreach ($st in 'AutoSize','AutoSize','Percent','AutoSize','AutoSize') {
  [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::$st, 100)))
}
$form.Controls.Add($root)

$status = New-Object Windows.Forms.Label
$status.AutoSize = $true; $status.Font = $bold; $status.Margin = New-Object Windows.Forms.Padding(0, 0, 0, (px 6))
$root.Controls.Add($status, 0, 0)

$intro = New-Object Windows.Forms.Label
$intro.AutoSize = $true; $intro.MaximumSize = New-Object Drawing.Size((px 520), 0)
$intro.Text = 'While a checked program is open, the PC will not go to sleep. Uncheck to turn one off without removing it.'
$intro.Margin = New-Object Windows.Forms.Padding(0, 0, 0, (px 8))
$root.Controls.Add($intro, 0, 1)

$lv = New-Object Windows.Forms.ListView
$lv.Dock = 'Fill'; $lv.View = 'Details'; $lv.CheckBoxes = $true; $lv.FullRowSelect = $true; $lv.HideSelection = $false; $lv.MultiSelect = $false
[void]$lv.Columns.Add('Program', (px 230)); [void]$lv.Columns.Add('File', (px 170)); [void]$lv.Columns.Add('Status', (px 90))
$root.Controls.Add($lv, 0, 2)

$btns = New-Object Windows.Forms.FlowLayoutPanel
$btns.AutoSize = $true; $btns.Dock = 'Fill'; $btns.Margin = New-Object Windows.Forms.Padding(0, (px 8), 0, 0)
function New-Btn($text) { $b = New-Object Windows.Forms.Button; $b.Text = $text; $b.AutoSize = $true; $b.Padding = New-Object Windows.Forms.Padding((px 4), (px 2), (px 4), (px 2)); $btns.Controls.Add($b); $b }
$bRunning = New-Btn 'Add open program...'
$bBrowse  = New-Btn 'Browse for .exe...'
$bRemove  = New-Btn 'Remove'
$bStart   = New-Btn 'Start watcher'; $bStart.Visible = $false
$root.Controls.Add($btns, 0, 3)

$sleepRow = New-Object Windows.Forms.FlowLayoutPanel
$sleepRow.AutoSize = $true; $sleepRow.Dock = 'Fill'; $sleepRow.Margin = New-Object Windows.Forms.Padding(0, (px 10), 0, 0)
$l1 = New-Object Windows.Forms.Label; $l1.Text = 'Otherwise, sleep after'; $l1.AutoSize = $true; $l1.Anchor = 'Left'; $l1.Margin = New-Object Windows.Forms.Padding(0, (px 6), (px 4), 0)
$num = New-Object Windows.Forms.NumericUpDown; $num.Minimum = 0; $num.Maximum = 600; $num.Width = (px 70)
$l2 = New-Object Windows.Forms.Label; $l2.Text = 'min when plugged in (0 = never)'; $l2.AutoSize = $true; $l2.Margin = New-Object Windows.Forms.Padding((px 4), (px 6), (px 8), 0)
$bApply = New-Object Windows.Forms.Button; $bApply.Text = 'Apply'; $bApply.AutoSize = $true
$sleepRow.Controls.AddRange(@($l1, $num, $l2, $bApply))
$root.Controls.Add($sleepRow, 0, 4)

# ---------- behaviour ----------
$script:sleepMin = Get-SleepMinutes
$num.Value = [Math]::Min(600, $script:sleepMin)

function Refresh-Status {
  $open = @{}; foreach ($p in Get-Process) { $open[$p.Name.ToLower()] = $true }
  foreach ($it in $lv.Items) { $t = if ($open[$it.Tag]) { 'Open' } else { '' }; if ($it.SubItems[2].Text -ne $t) { $it.SubItems[2].Text = $t } }
  $taskOk = $false; try { $taskOk = (Get-ScheduledTask -TaskName Insomniac -ErrorAction Stop).State -eq 'Running' } catch {}
  $hit = ''; try { $hit = (Get-Content $statusFile -Raw -ErrorAction Stop).Trim() } catch {}
  $bStart.Visible = -not $taskOk
  if (-not $taskOk) { $status.ForeColor = [Drawing.Color]::Firebrick; $status.Text = 'Watcher is not running - sleep will not be blocked' }
  elseif ($hit) {
    $name = $hit; foreach ($it in $lv.Items) { if ($it.Tag -eq $hit) { $name = $it.Text } }
    $status.ForeColor = [Drawing.Color]::SeaGreen; $status.Text = "Staying awake - $name is open"
  }
  elseif ($script:sleepMin -eq 0) { $status.ForeColor = [Drawing.SystemColors]::ControlText; $status.Text = 'Sleep is off - PC never sleeps' }
  else { $status.ForeColor = [Drawing.SystemColors]::ControlText; $status.Text = "Sleep allowed - PC sleeps after $($script:sleepMin) min idle" }
}

$lv.add_ItemChecked({ Save-Apps })

$bRemove.add_Click({
  if ($lv.SelectedItems.Count -eq 0) { [Windows.Forms.MessageBox]::Show('Select a program in the list first.', 'Insomniac') | Out-Null; return }
  $lv.Items.Remove($lv.SelectedItems[0]); Save-Apps; Refresh-Status
})

$bBrowse.add_Click({
  $d = New-Object Windows.Forms.OpenFileDialog
  $d.Filter = 'Programs (*.exe)|*.exe'; $d.InitialDirectory = $env:ProgramFiles
  if ($d.ShowDialog($form) -eq 'OK') {
    $n = [IO.Path]::GetFileNameWithoutExtension($d.FileName)
    Add-App $n (Get-Desc $d.FileName $n); Refresh-Status
  }
})

$bRunning.add_Click({
  $f = New-Object Windows.Forms.Form
  $f.Text = 'Add an open program'; $f.Font = $font; $f.StartPosition = 'CenterParent'
  $f.ClientSize = New-Object Drawing.Size((px 420), (px 420)); $f.MinimizeBox = $false; $f.MaximizeBox = $false; $f.ShowInTaskbar = $false
  $lb = New-Object Windows.Forms.ListBox; $lb.Dock = 'Fill'; $lb.IntegralHeight = $false
  $map = @{}
  $procs = Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.Id -ne $PID } | Sort-Object Name -Unique
  foreach ($p in $procs) {
    $path = $null; try { $path = $p.MainModule.FileName } catch {}
    $desc = if ($path) { Get-Desc $path $p.Name } else { $p.Name }
    $t = "$desc   ($($p.Name).exe)"; $map[$t] = @($p.Name, $desc); [void]$lb.Items.Add($t)
  }
  $bar = New-Object Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Bottom'; $bar.AutoSize = $true; $bar.FlowDirection = 'RightToLeft'
  $cancel = New-Object Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.AutoSize = $true; $cancel.DialogResult = 'Cancel'
  $ok = New-Object Windows.Forms.Button; $ok.Text = 'Add'; $ok.AutoSize = $true; $ok.DialogResult = 'OK'
  $bar.Controls.AddRange(@($cancel, $ok)); $f.AcceptButton = $ok; $f.CancelButton = $cancel
  $lb.add_DoubleClick({ if ($lb.SelectedItem) { $f.DialogResult = 'OK'; $f.Close() } })
  $f.Controls.Add($lb); $f.Controls.Add($bar)
  if ($f.ShowDialog($form) -eq 'OK' -and $lb.SelectedItem) { $v = $map[$lb.SelectedItem]; Add-App $v[0] $v[1]; Refresh-Status }
  $f.Dispose()
})

$bApply.add_Click({
  $sec = [int]$num.Value * 60
  powercfg /setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE $sec | Out-Null
  powercfg /setactive SCHEME_CURRENT | Out-Null
  $script:sleepMin = Get-SleepMinutes; Refresh-Status
})

$bStart.add_Click({
  try { Start-ScheduledTask -TaskName Insomniac -ErrorAction Stop; Start-Sleep -Milliseconds 800 }
  catch { [Windows.Forms.MessageBox]::Show("Couldn't start the watcher:`n$($_.Exception.Message)", 'Insomniac') | Out-Null }
  Refresh-Status
})

# ---------- load ----------
try { foreach ($a in @((Get-Content $cfg -Raw -ErrorAction Stop | ConvertFrom-Json))) { if ($a.name) { Add-App $a.name ($(if ($a.label) { $a.label } else { $a.name })) $a.enabled } } } catch {}
$script:loading = $false

$timer = New-Object Windows.Forms.Timer; $timer.Interval = 5000; $timer.add_Tick({ Refresh-Status })
$form.add_Shown({ Refresh-Status; $timer.Start() })
[void]$form.ShowDialog()
$timer.Dispose()
