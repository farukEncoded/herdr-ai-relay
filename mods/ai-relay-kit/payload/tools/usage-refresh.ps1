# Keeps the panel's usage numbers live when no relay is running (D-030).
# Every 10 minutes (Windows task 'AI relay usage refresh', set up with -Schedule) it writes, like a running relay does:
#   usage/plan.json       Claude and Codex plan use (5-hour and weekly windows)
#   usage/outlook.json    the quota planner's view: reserve, safe-until, Antigravity outages, OpenRouter budget
#   usage/antigravity.json  Antigravity's quota per model group (agy -p /usage, D-037), when older than 5 minutes
#   <project>/.ai/relay/status.json  state 'lost' for relays in usage/relays.json whose process died (D-037)
#   usage/openrouter-models.json (+ the daily price line)   when older than 6 hours
# It uses the relay's own functions (read from ai-relay.ps1 next to it), so both always agree. Quiet and quick:
# no network call unless the OpenRouter data is due, and never more than ~1 minute.
param([switch]$Schedule, [switch]$Unschedule)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$task = 'AI relay usage refresh'

if ($Unschedule) { & schtasks.exe /Delete /F /TN $task 2>$null | Out-Null; Write-Host "Removed the task '$task'."; exit 0 }
if ($Schedule) {
  # conhost --headless: no console window flashing up every 10 minutes.
  $ps = Join-Path $PSHOME 'powershell.exe'
  $tr = "conhost.exe --headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
  & schtasks.exe /Create /F /SC MINUTE /MO 10 /TN $task /TR $tr | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'schtasks could not create the task.' }
  $t = Get-ScheduledTask -TaskName $task
  $t.Settings.StartWhenAvailable = $true; $t.Settings.DisallowStartIfOnBatteries = $false; $t.Settings.StopIfGoingOnBatteries = $false
  $t.Settings.ExecutionTimeLimit = 'PT5M'; $t.Settings.MultipleInstances = 'IgnoreNew'
  Set-ScheduledTask -TaskName $task -Settings $t.Settings | Out-Null
  Write-Host "Task '$task' set: every 10 minutes, hidden."
  exit 0
}

$relay = Join-Path $root 'ai-relay.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($relay, [ref]$null, [ref]$null)
$code = ($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Extent.Text }) -join "`n"
. ([scriptblock]::Create($code))

$script:defaults = $null
$dp = Join-Path $root 'relay-defaults.json'
if (Test-Path $dp) { $script:defaults = Get-Content $dp -Raw -Encoding UTF8 | ConvertFrom-Json }
$script:fb = Default-Of 'fallback' $null
$script:oc = Default-Of 'opencode' $null
$script:fbWait = [int](Fb-Of 'waitMinutes' 20); $script:fbMaxWait = [int](Fb-Of 'maxWaitMinutes' 30)
$script:usageDir = Join-Path $root 'usage'
New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$script:quotaFile = Join-Path $script:usageDir 'quota.json'
# D-040: the default team's judge (judge:true or kind judge, else the last role, which becomes the judge); 'reviewer' otherwise.
$script:judgeRole = 'reviewer'
$tm = [string](Default-Of 'team' 'coding')
$teams = Default-Of 'teams' $null
$roles = @()
if ($teams -and $teams.PSObject.Properties[$tm]) {
  # A role list, or { roles?, quality? } (T-017); without roles the team is the pack's.
  $v = $teams.$tm
  if ($v -is [array] -or $v.PSObject.Properties['role']) { $roles = @($v) } elseif ($v.PSObject.Properties['roles']) { $roles = @($v.roles) }
}
if (-not $roles.Count) {
  # T-005: the default team may be a pack (yours, else the built-in one).
  foreach ($tf in @((Join-Path $HOME ".agents\teams\$tm\team.json"), (Join-Path $root "teams\$tm\team.json"))) {
    if (Test-Path $tf) { try { $roles = @((Get-Content $tf -Raw -Encoding UTF8 | ConvertFrom-Json).roles) } catch {}; break }
  }
}
if ($roles.Count) {
  $j = @($roles | Where-Object { ($_.PSObject.Properties['judge'] -and $_.judge) -or ($_.PSObject.Properties['kind'] -and ([string]$_.kind).Trim() -ieq 'judge') } | Select-Object -First 1)
  if ($j.Count) { $script:judgeRole = ([string]$j[0].role).ToLower() }
  elseif ($roles.Count) { $script:judgeRole = ([string]$roles[-1].role).ToLower() }
}
$Folder = $root
$utf8 = New-Object System.Text.UTF8Encoding($false)

$script:usage = Get-PlanUsage; $script:usageAt = Get-Date
[IO.File]::WriteAllText((Join-Path $script:usageDir 'plan.json'), ($script:usage | ConvertTo-Json -Compress -Depth 5), $utf8)
if (OR-Key) { try { [void](Get-ORModels) } catch {} }   # refreshes the cache (and the daily prices) only when due
$o = Get-Outlook
[IO.File]::WriteAllText((Join-Path $script:usageDir 'outlook.json'), ($o | ConvertTo-Json -Compress -Depth 5), $utf8)

# D-037: relays that died (tab or space closed, PC restarted) still say "running" in their status.json. Mark them
# 'lost' there, so scripts and watchers see it too: state running/paused, no heartbeat for 5+ minutes, and the relay's
# own process (status.json pid) gone - or, for relays from before 'pid', no heartbeat for an hour.
$reg = Read-Json (Join-Path $script:usageDir 'relays.json')
if ($reg) {
  foreach ($p in $reg.PSObject.Properties) {
    $sf = Join-Path $p.Name '.ai\relay\status.json'
    if (-not (Test-Path $sf)) { continue }
    try {
      $s = Get-Content $sf -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($s.state -notin @('running', 'paused')) { continue }
      $age = ((Get-Date) - [datetime]$s.updated).TotalMinutes
      $alive = $false
      if ($s.PSObject.Properties['pid'] -and $s.pid) { $proc = Get-Process -Id ([int]$s.pid) -ErrorAction SilentlyContinue; $alive = [bool]$proc -and $proc.ProcessName -match 'powershell|pwsh' }
      $dead = if ($s.PSObject.Properties['pid'] -and $s.pid) { $age -ge 5 -and -not $alive } else { $age -ge 60 }
      if (-not $dead) { continue }
      $s | Add-Member -NotePropertyName stateBefore -NotePropertyValue ([string]$s.state) -Force
      $s.state = 'lost'
      $s | Add-Member -NotePropertyName lostAt -NotePropertyValue (Get-Date).ToString('o') -Force
      $s | Add-Member -NotePropertyName lostReason -NotePropertyValue ("no heartbeat since $(([datetime]$s.updated).ToString('HH:mm'))" + $(if ($s.PSObject.Properties['pid'] -and $s.pid) { "; relay process $($s.pid) is gone" } else { '' })) -Force
      [IO.File]::WriteAllText($sf, ($s | ConvertTo-Json -Compress -Depth 8), $utf8)
    } catch {}
  }
}
