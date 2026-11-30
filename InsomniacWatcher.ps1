# Insomniac watcher. Holds off sleep while any enabled program in apps.json is open.
# Edit the list with the Insomniac window (Insomniac.ps1). Runs from scheduled task "Insomniac".
$cfg        = Join-Path $PSScriptRoot 'apps.json'
$statusFile = Join-Path $PSScriptRoot 'status.txt'
$shells     = 'powershell','pwsh','cmd'   # console shells only count when they have a window (or live in Terminal)
Add-Type -Name P -Namespace W -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
$CONT = [uint32]2147483648; $SYS = [uint32]1; $held = $false; $last = $null

while ($true) {
  $apps = @()
  try { $apps = @((Get-Content $cfg -Raw -ErrorAction Stop | ConvertFrom-Json) | Where-Object { $_.enabled } | ForEach-Object { "$($_.name)".ToLower() }) } catch {}
  $hit = ''
  if ($apps.Count) {
    $procs = @(Get-CimInstance Win32_Process -Property ProcessId,Name,ParentProcessId,CommandLine -ErrorAction SilentlyContinue)
    $byId = @{}; foreach ($p in $procs) { $byId[[int]$p.ProcessId] = $p }
    foreach ($p in $procs) {
      $n = [IO.Path]::GetFileNameWithoutExtension($p.Name).ToLower()
      if ($apps -notcontains $n) { continue }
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
  if ($hit -and -not $held)     { [void][W.P]::SetThreadExecutionState($CONT -bor $SYS); $held = $true }
  elseif (-not $hit -and $held) { [void][W.P]::SetThreadExecutionState($CONT); $held = $false }
  if ($hit -ne $last) { try { Set-Content $statusFile $hit -ErrorAction Stop; $last = $hit } catch {} }
  Start-Sleep -Seconds 30
}
