# relay-carryon.ps1 - 'relay resume': carry on a run that did not finish (T-052, D-099). Dot-sourced by ai-relay.ps1 (functions
# only; nothing here runs unless -CarryOn is given). It reads .ai/relay/run.json, works out which tasks are left with the
# report's own states (relay-report.ps1: Get-ReportTaskStateFor / Get-CarryOn), prints the plan and, after a yes, starts a NEW
# queue run for them with the options the run was started with. The run that was saved is never changed.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI). It is a one-off command that asks in your own
# terminal (like 'relay config set'): its question is a plain Read-Host, no relay run exists to notify.

# ---------- the overnight end time ----------
# -Until "08:00" -> the next time that clock time comes ('done' and its synonyms = no time limit). Set-NightLimits (the run's
# own check) and 'relay resume' (its plan names the end time) both read -Until through this. $null: can't be read.
function Resolve-NightUntil([string]$until, [datetime]$now = (Get-Date)) {
  $u = ([string]$until).Trim().ToLower()
  if ($u -in @('done', 'none', 'all', 'finished', 'until done')) { return @{ until = 'done'; at = [datetime]::MaxValue } }
  if ($u -match '^\d{1,2}$') { $u = "${u}:00" }   # "7" = 07:00
  $t = [datetime]::MinValue
  if (-not [datetime]::TryParse($u, [ref]$t)) { return $null }
  $at = $now.Date.Add($t.TimeOfDay)
  if ($at -le $now) { $at = $at.AddDays(1) }
  return @{ until = [string]$until; at = $at }
}

# ---------- the saved run as the report builder's tasks ----------
# Does a saved queue record's team have no check role? (as ai-relay.ps1 Test-TaskNoCheck; no kinds saved = false)
function Test-CheckpointNoCheck($q) {
  $vals = @()
  try { $vals = @($q.kinds.PSObject.Properties | ForEach-Object { [string]$_.Value }) } catch {}
  if (-not $vals.Count) { return $false }
  return ($vals -notcontains 'check')
}
# run.json -> @{ tasks; single; history } in the shape Get-ReportTasks gives the report (ai-relay.ps1), so the same states come
# out: a queue's records (all cycles; the later one of an id counts), or the one task a run without a queue worked on.
function Get-CheckpointTasks($cp) {
  $hist = @($cp.history | Where-Object { $_ })
  $queue = $false
  try { $queue = [bool]$cp.reportStart.queue } catch {}
  $tasks = @()
  if ($queue) {
    $byId = [ordered]@{}
    foreach ($q in (@($cp.allTasks) + @($cp.queue))) { if ($q -and $q.id) { $byId[[string]$q.id] = $q } }
    foreach ($q in @($byId.Values)) {
      $running = ([string]$q.state -eq 'running')
      $tasks += @{ id = [string]$q.id; title = [string]$q.title; team = [string]$q.team; state = [string]$q.state
                   needsYou = [bool]$q.needsYou; why = [string]$q.why; unfinished = $running
                   progress = [string]$q.progress; lane = [bool]$q.lane; noCheck = (Test-CheckpointNoCheck $q)
                   verdict = $(if ($running) { [string]$cp.verdict } else { [string]$q.verdict })
                   rounds = $(if ($running) { [int]$cp.jobRounds } else { [int]$q.rounds })
                   awaiting = [bool]([string]$cp.awaitingApproval -and [string]$cp.awaitingApproval -eq [string]$q.id) }
    }
    return @{ tasks = @($tasks); single = $false; history = $hist }
  }
  $blocked = $null
  try { $blocked = $cp.job.blocked } catch {}
  $id = $(if ($blocked -and $blocked.task) { [string]$blocked.task } else { [string](@($hist | Where-Object { $_.task }) | Select-Object -Last 1).task })
  $tasks += @{ id = $id; title = ''; team = ''; state = 'single'; needsYou = [bool]$blocked; why = $(if ($blocked) { [string]$blocked.why } else { '' })
               unfinished = (-not [bool]$cp.ended); progress = ''; lane = $false; noCheck = $false
               verdict = [string]$cp.verdict; rounds = [int]$cp.jobRounds; awaiting = $false }
  return @{ tasks = @($tasks); single = $true; history = $hist }
}

# ---------- the plan ----------
# What is left of a saved run. remaining: @{ id; title; state; why } in queue order; waiting: ids that need you first; dropped:
# @{ id; why } = tasks the run left that no longer need doing (their file says done, or is not in .ai/tasks any more).
function Get-CarryOnPlan($cp, [string]$folder) {
  $ct = Get-CheckpointTasks $cp
  $rows = @()
  foreach ($t in $ct.tasks) {
    $s = Get-ReportTaskStateFor $t $ct.history $ct.single
    $rows += @{ id = [string]$t.id; title = [string]$t.title; state = [string]$s.state; why = [string]$s.why }
  }
  $co = Get-CarryOn $rows
  $tasksDir = Join-Path $folder '.ai\tasks'
  $gone = { param($id)
    if (-not (Find-TaskFileIn $tasksDir $id)) { return 'its task file is not in .ai/tasks any more' }
    if ((Get-TaskFileStatus $folder $id) -eq 'done') { return 'its task file now says status: done' }
    return ''
  }
  $remaining = @(); $waiting = @(); $dropped = @()
  foreach ($id in @($co.remaining)) {
    $row = @($rows | Where-Object { $_.id -eq $id }) | Select-Object -First 1
    $why = & $gone $id
    if ($why) { $dropped += @{ id = $id; why = $why } } else { $remaining += @{ id = $id; title = [string]$row.title; state = [string]$row.state; why = [string]$row.why } }
  }
  foreach ($id in @($co.waiting)) {
    $why = & $gone $id
    if ($why) { $dropped += @{ id = $id; why = $why } } else { $waiting += $id }
  }
  return @{ remaining = @($remaining); waiting = @($waiting); dropped = @($dropped); rows = @($rows) }
}

# The new run's options: the saved ones, as Get-RunArgs -Effective wrote them, minus what only belonged to the old run
# (its tab, id, lane, the "me" role: start that yourself) and minus the effective Stages/Loop/Effort/Model/TimeoutMin unless
# `bound` says they were chosen (an effective -Stages would override the task labels' own selection, D-034). Folder is the one
# given (the project may have moved); Queue and Tasks are the plan's. `Lanes` (a run's own lane count) stays. -Until (a clock
# time) replaces the saved one of an overnight run. Returns an ordered hashtable.
function Get-CarryOnSplat($cp, [string]$folder, [string[]]$ids, [string]$until = '') {
  $m = ConvertTo-RunMap $cp.args
  $b = $cp.bound
  $skip = @('InHerdrTab', 'RunId', 'ResumeFrom', 'ResumeRun', 'LaneOf', 'Lane', 'LaneSpace', 'LaneFix', 'LaneMachine',
            'HereTerminal', 'HereAgent', 'CarryOn', 'Json', 'Yes', 'Queue', 'Tasks')
  $chosen = @{ Stages = [bool]$b.stages; Loop = [bool]$b.loop; Effort = [bool]$b.effort; Model = [bool]$b.model; TimeoutMin = [bool]$b.timeout }
  $splat = [ordered]@{}
  foreach ($k in $m.Keys) {
    if ($k -in $skip) { continue }
    if ($chosen.ContainsKey($k) -and -not $chosen[$k]) { continue }
    $splat[$k] = $m[$k]
  }
  $splat.Folder = $folder
  if (-not ([string]$splat.Goal).Trim()) { $splat.Goal = '(carry on)' }
  if ($until -and $splat.Contains('Overnight')) { $splat.Until = $until }
  $splat.Queue = $true
  $splat.Tasks = ($ids -join ',')
  return $splat
}

# The options in words, for the plan: only what is in the splat. An overnight run names the end time -Until gives NOW.
function Format-CarryOnOptions($splat, [datetime]$now = (Get-Date)) {
  $o = @()
  if ($splat.Team) { $o += "team $($splat.Team)" }
  if ($splat.Quality) { $o += "Quality $($splat.Quality)" }
  if ($splat.RunProfile) { $o += "profile $($splat.RunProfile)" }
  foreach ($k in @('Stages', 'Loop', 'Effort', 'Model')) { if ($splat.Contains($k)) { $o += "$($k.ToLower()) $($splat[$k])" } }
  if ($splat.Contains('TimeoutMin')) { $o += "stage time limit $($splat.TimeoutMin) min" }
  if ($splat.Lanes) { $o += "$($splat.Lanes) lane(s)" }
  if ($splat.PauseOnUnapproved) { $o += 'pauses on an unapproved task' }
  if ($splat.SkipPermissions) { $o += 'permissions skipped' }
  if ($splat.Contains('Overnight')) {
    $r = $(if (([string]$splat.Until).Trim()) { Resolve-NightUntil ([string]$splat.Until) $now } else { $null })
    if (-not ([string]$splat.Until).Trim()) { $o += 'overnight (your overnight defaults for the end time)' }
    elseif (-not $r) { $o += "overnight until '$($splat.Until)' (can't be read)" }
    elseif ($r.at -eq [datetime]::MaxValue) { $o += 'overnight, until all tasks are done' }
    else {
      $min = [int][math]::Round(($r.at - $now).TotalMinutes)
      $o += "overnight until $($r.at.ToString('ddd dd MMM HH:mm', [Globalization.CultureInfo]::InvariantCulture)) (in $([int][math]::Floor($min / 60)) h $($min % 60) min)"
    }
  }
  return ($o -join '; ')
}

# Is a relay running in this folder? Its status.json says so, or it holds .ai/relay/run.lock (open without sharing).
function Test-RunLockHeld([string]$folder) {
  $p = Join-Path $folder '.ai\relay\run.lock'
  if (-not (Test-Path -LiteralPath $p)) { return $false }
  try { $s = New-Object IO.FileStream($p, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None); $s.Dispose(); return $false }
  catch { return $true }
}

# 'relay resume' without any output or start: what it would say and do. @{ code; error; lines; json; splat }
#   code 1 + error: a relay is running here / no run.json / -Until unreadable; code 0 with no splat: nothing to carry on;
#   code 0 with a splat: the plan (lines, json) and the start (splat). $now is a parameter for the tests.
function Get-CarryOnResult([string]$folder, [string]$until = '', [datetime]$now = (Get-Date)) {
  $leaf = Split-Path $folder -Leaf
  $fail = { param($msg) @{ code = 1; error = $msg; lines = @($msg); json = [ordered]@{ error = $msg }; splat = $null } }
  $live = Get-LiveRelay $folder
  if ($live) { return (& $fail "A relay is running for $leaf (stage $($live.stage)): its run is not over, so there is nothing to carry on. Stop it first, or wait for it to finish.") }
  if (Test-RunLockHeld $folder) { return (& $fail "A relay is running for $leaf (it holds .ai\relay\run.lock): its run is not over, so there is nothing to carry on.") }
  $cp = Read-RunCheckpoint (Join-Path $folder '.ai\relay\run.json')
  if (-not $cp) { return (& $fail "Nothing to carry on in ${leaf}: .ai/relay/run.json is missing, unreadable or of another version (a relay run saves it while it goes).") }
  if ($until -and -not (Resolve-NightUntil $until $now)) { return (& $fail "Can't read -Until '$until' (use a time like 08:00, or 'done').") }
  $plan = Get-CarryOnPlan $cp $folder
  $ended = [bool]$cp.ended
  $L = @()
  if (-not $ended) {
    $L += "That run never ended: its relay stopped without finishing (a crash, a kill or an error). Its Herdr tab's resume command brings that run back as it was; below is what a NEW run for the tasks still left would do."
  }
  foreach ($d in @($plan.dropped)) { $L += "Left out: $($d.id) ($($d.why))." }
  $json = [ordered]@{ runId = [string]$cp.runId; ended = $ended
                      remaining = @($plan.remaining | ForEach-Object { [ordered]@{ id = $_.id; state = $_.state; why = $_.why } })
                      waiting = @($plan.waiting)
                      dropped = @($plan.dropped | ForEach-Object { [ordered]@{ id = $_.id; why = $_.why } })
                      args = $null }
  if (-not @($plan.remaining).Count) {
    $L += "Nothing to carry on in ${leaf}: no task of that run is left to do."
    if (@($plan.waiting).Count) { $L += "Waiting for you: $(@($plan.waiting) -join ', ')." }
    return @{ code = 0; error = ''; lines = $L; json = $json; splat = $null }
  }
  $ids = @($plan.remaining | ForEach-Object { $_.id })
  $splat = Get-CarryOnSplat $cp $folder $ids $until
  $json.args = $splat
  $L += "Carry on $leaf (run $($cp.runId)), the tasks still left, in queue order:"
  $i = 0
  foreach ($r in @($plan.remaining)) { $i++; $L += "  $i. $($r.id)  $($r.state): $($r.why)" }
  if (@($plan.waiting).Count) { $L += "Waiting for you first: $(@($plan.waiting) -join ', ') (they need you; they are not in this run)." }
  $L += "A new queue run with that run's options: $(Format-CarryOnOptions $splat $now)."
  $L += "A task in 'testing' skips its build. The same by hand: relay -Queue -Tasks `"$($ids -join ',')`" (without the saved options)."
  if ($cp.args -and ([string]$cp.args.HereTerminal)) { $L += 'This run had a role for you ("me"): start that terminal yourself; the new run asks the agents instead.' }
  return @{ code = 0; error = ''; lines = $L; json = $json; splat = $splat }
}

# Re-enter ai-relay.ps1 in this process with the splat (as -ResumeRun does); a function so a test can stand in for it.
function Start-CarryOnRun([string]$scriptPath, $splat) {
  $h = @{}
  foreach ($k in $splat.Keys) { $h[$k] = $splat[$k] }
  & $scriptPath @h
  return [int]$LASTEXITCODE
}

# The command: prints the plan; -Json prints it as JSON and starts nothing; an agent without -Yes gets the plan only (it asks
# the user first, D-075); in a terminal the question is y/N. Returns the exit code.
function Invoke-CarryOn([string]$folder, [string]$scriptPath, [bool]$json, [bool]$yes, [string]$until) {
  if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
    $msg = "The folder '$folder' does not exist."
    if ($json) { [Console]::Out.WriteLine((ConvertTo-Json -InputObject ([ordered]@{ error = $msg }) -Compress)) } else { Write-Host $msg -ForegroundColor Red }
    return 1
  }
  $folder = (Resolve-Path -LiteralPath $folder).ProviderPath.TrimEnd('\')
  $r = Get-CarryOnResult $folder $until
  if ($json) { [Console]::Out.WriteLine((ConvertTo-Json -InputObject $r.json -Depth 8)); return $r.code }
  foreach ($l in @($r.lines)) { Write-Host $l -ForegroundColor $(if ($r.code) { 'Yellow' } else { 'Gray' }) }
  if ($r.code -ne 0 -or -not $r.splat) { return $r.code }
  if (-not $yes) {
    $agent = Get-AgentAncestor
    if ($agent) { Write-Host "Not started: $agent runs this. Ask the user, then run it again with -Yes (relay resume -Folder `"$folder`" -Yes)." -ForegroundColor Cyan; return 0 }
    $a = Read-Host 'Start it now? y/N'
    if ([string]$a -notmatch '^\s*(y|yes)\s*$') { Write-Host 'Nothing started.'; return 0 }
  }
  Write-Host 'Starting the new run ...' -ForegroundColor Cyan
  return (Start-CarryOnRun $scriptPath $r.splat)
}
