# relay-runresume.ps1 - the relay run itself comes back after a reboot or core restart (T-045, D-085). Dot-sourced by
# ai-relay.ps1 (functions only). The run is saved in .ai/relay/run.json (git-ignored), written from Write-Status.
# '-ResumeRun -RunId <id>' (the relay tab's own OSC 7577 resume command) re-enters ai-relay.ps1 in the same process with
# the saved options and -ResumeFrom, which restores the run and goes on with the stage that was running. Nothing here
# runs in a run that is never interrupted, apart from saving the checkpoint and keeping the lock.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI). OSC7577_TOKEN is a secret: it is never
# printed, saved or put into run.json.

# ---------- the task list (T-051, D-097) ----------
# -Tasks is a [string], so PowerShell turns an unquoted array (-Tasks T-1,T-2) into "T-1 T-2" when it binds it. Every form
# (that, 'T-1,T-2', 'T-1, T-2', a real array) becomes one comma list; Get-RunArgs, the relaunch argv and run.json share it.
function Format-TaskIds($Tasks) {
  $ids = @(@($Tasks) | ForEach-Object { ([string]$_) -split '[,\s]+' } | Where-Object { $_ })
  return ($ids -join ',')
}

# The argv a relay started by an agent hands to its own Herdr tab (D-005): powershell, this script and the run's options
# (Get-RunArgs: only what was really chosen). Herdr starts argv through the tab's shell, which drops double quotes inside
# arguments and empty ones, so free text loses its '"'. Reads the options as Get-RunArgs does: call it at the top level.
function Get-RelaunchArgv([string]$psExe, [string]$scriptPath) {
  $q = { param($s) ([string]$s).Replace('"', "'") }
  $argv = @($psExe, '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath)
  foreach ($e in (Get-RunArgs).GetEnumerator()) {
    $argv += $(if ($e.Key -eq 'RunProfile') { '-Profile' } else { "-$($e.Key)" })
    if ($e.Value -is [bool]) { continue }   # a switch
    $argv += $(if ($e.Key -in @('Goal', 'Stages', 'Loop', 'Effort', 'Model')) { & $q $e.Value } else { [string]$e.Value })
  }
  return ,$argv
}

# ---------- the run's options as name -> value ----------
# Used by the D-005 relaunch (only what was really chosen for this run, D-034) and by the checkpoint (-Effective: the
# values the run really uses, also what the interactive setup asked). Called at the script's top level only: a stage
# function has its own $stages and $loop.
function Get-RunArgs([switch]$Effective) {
  $text = { param($v, $empty) if (([string]$v).Trim()) { [string]$v } else { $empty } }
  $a = [ordered]@{ Folder = [string]$Folder; Goal = [string]$Goal; MaxRounds = [int]$MaxRounds; TimeoutMin = [int]$TimeoutMin; Team = [string]$Team; InHerdrTab = $true }
  if ($script:runStagesBound -or $Effective) { $a.Stages = & $text $Stages 'none' }
  if ($script:runLoopBound -or $Effective) { $a.Loop = & $text $Loop 'none' }
  if ($script:runEffortBound -or $Effective) { $a.Effort = & $text $Effort 'none' }
  if ($script:runModelBound -or $Effective) { $a.Model = & $text $Model 'default' }
  if ($RunProfile) { $a.RunProfile = [string]$RunProfile }
  if ($Quality) { $a.Quality = [string]$Quality }
  if ($Queue) { $a.Queue = $true }
  if ($PauseOnUnapproved) { $a.PauseOnUnapproved = $true }
  if ($KeepPermissions) { $a.KeepPermissions = $true }
  if ($SkipPermissions) { $a.SkipPermissions = $true }
  if ($Overnight) { $a.Overnight = $true; $a.Until = [string]$Until; $a.MaxCycles = [int]$MaxCycles }
  if (([string]$Tasks).Trim()) { $a.Tasks = Format-TaskIds $Tasks }
  if ($AskEachRound) { $a.AskEachRound = $true }
  if ($NoRulesCheck) { $a.NoRulesCheck = $true }
  if ($HereTerminal) { $a.HereTerminal = [string]$HereTerminal; $a.HereAgent = [string]$HereAgent }
  # T-047: lanes. A lane's relay keeps its own three (it is resumed in its tab); a run keeps the number it really used.
  if ($LaneOf) { $a.LaneOf = [string]$LaneOf; $a.Lane = [int]$Lane; $a.LaneSpace = [string]$LaneSpace; if ($LaneFix) { $a.LaneFix = $true } }
  elseif ($Lanes -gt 0) { $a.Lanes = [int]$Lanes }
  elseif ($Effective -and (Get-Command Get-EffectiveLanes -ErrorAction SilentlyContinue) -and (Get-EffectiveLanes) -gt 1) { $a.Lanes = [int](Get-EffectiveLanes) }
  return $a
}

# ---------- one relay per project: .ai/relay/run.lock ----------
# Held open without sharing for the relay's whole life; Windows frees it when the process dies, so it is never stale.
# ($global: a resumed run re-enters the script in the same process and keeps the lock it already holds.)
function Get-RunLock([string]$relayDir) {
  $path = [IO.Path]::GetFullPath((Join-Path $relayDir 'run.lock'))
  if ($global:AiRelayLock -and $global:AiRelayLock.path -eq $path -and $global:AiRelayLock.stream) { return $true }
  try { $s = New-Object IO.FileStream($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
  catch { return $false }
  Close-RunLock
  $global:AiRelayLock = @{ path = $path; stream = $s }
  return $true
}
function Close-RunLock {
  if ($global:AiRelayLock -and $global:AiRelayLock.stream) { try { $global:AiRelayLock.stream.Dispose() } catch {} }
  $global:AiRelayLock = $null
}

# ---------- reading JSON back (5.1 gives PSCustomObjects; PowerShell 7 also turns ISO strings into DateTime) ----------
function ConvertTo-RunMap($o) {
  $h = [ordered]@{}
  if ($null -eq $o) { return $h }
  if ($o -is [System.Collections.IDictionary]) { foreach ($k in @($o.Keys)) { $h[[string]$k] = $o[$k] } }
  else { foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } }
  return $h
}
function ConvertTo-RunDate($v) {
  if ($null -eq $v) { return $null }
  if ($v -is [datetime]) { return $v }
  if (-not ([string]$v).Trim()) { return $null }
  try { return [datetime]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
  catch { return $null }
}
function ConvertTo-RunDateText($v) {
  $d = ConvertTo-RunDate $v
  if ($null -eq $d) { return '' }
  return $d.ToString('o')
}
# A stage's record again as the ordered hashtable Run-Stage made it (it gets new keys later).
function ConvertTo-HistoryEntry($o) {
  $h = ConvertTo-RunMap $o
  foreach ($k in @('switches', 'cleaned', 'chainAgents')) { if ($h.Contains($k)) { $h[$k] = @($h[$k] | Where-Object { $null -ne $_ }) } }
  foreach ($k in @('started', 'finished')) { if ($h.Contains($k) -and $h[$k] -is [datetime]) { $h[$k] = $h[$k].ToString('o') } }
  if ($h.Contains('transient') -and $h['transient']) {   # T-064: the stage's temporary-error retries
    $t = ConvertTo-RunMap $h['transient']
    if ($t['last'] -is [datetime]) { $t['last'] = $t['last'].ToString('o') }
    $h['transient'] = $t
  }
  return $h
}
# A selection (Select-StageModel's hashtable) again: Invoke-SecondOpinion clones it.
function ConvertTo-SelHash($o) {
  if (-not $o) { return $null }
  $h = @{}
  $m = ConvertTo-RunMap $o
  foreach ($k in $m.Keys) { $h[$k] = $m[$k] }
  foreach ($k in @('info', 'whyNot', 'chainAgents', 'profiles')) { $h[$k] = @($h[$k] | Where-Object { $null -ne $_ }) }
  return $h
}

# ---------- the checkpoint: .ai/relay/run.json ----------
function Read-RunCheckpoint([string]$path) {
  if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  try { $cp = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $null }
  if (-not $cp -or [string]$cp.v -ne '1' -or -not $cp.runId -or -not $cp.args) { return $null }
  return $cp
}
# One queued task: what the queue and the reports need, and the stage lists it was read with (F1: a task file that
# can't be read after a restart goes on with these, as a run that never stopped does when a re-read fails).
function ConvertTo-QueueRecord($t) {
  $r = [ordered]@{}
  foreach ($k in @('id', 'title', 'file', 'agents', 'src', 'state', 'verdict', 'rounds', 'why', 'needsYou', 'blockedBy', 'team', 'depends', 'handoff')) { $r[$k] = $t.$k }
  $r.depends = @($t.depends | Where-Object { $_ })
  $r.first = @(ConvertTo-StageRecords $t.first); $r.stages = @(ConvertTo-StageRecords $t.stages)
  $r.kinds = $t.kinds
  if ($t.laneAlone) { $r.laneAlone = $true }          # T-047: it must run alone (a conflict or a lost lane)
  if ($t.laneLost) { $r.laneLost = [int]$t.laneLost }
  if ($t.lane) { $r.lane = [int]$t.lane }                      # T-052: it ran in a lane, and how far the lane got
  if ($t.progress) { $r.progress = [string]$t.progress }
  return $r
}
# A stage list as Copy-StageList makes it: Role and Agent. (A queue's lists never hold a second opinion's selection.)
function ConvertTo-StageRecords($list) {
  foreach ($s in @($list)) { if ($s -and $s.Role) { [pscustomobject]@{ Role = [string]$s.Role; Agent = [string]$s.Agent } } }
}
# A saved task again as Read-QueueTask makes it.
function ConvertFrom-QueueRecord($s) {
  $m = ConvertTo-RunMap $s
  $q = [ordered]@{ id = [string]$m.id; title = [string]$m.title; file = [string]$m.file; agents = [string]$m.agents
                   stages = @(ConvertTo-StageRecords $m.stages); src = [string]$m.src; state = [string]$m.state; verdict = [string]$m.verdict
                   rounds = [int]$m.rounds; needsYou = [bool]$m.needsYou; blockedBy = [string]$m.blockedBy; team = [string]$m.team
                   depends = @($m.depends | Where-Object { $_ }); handoff = [string]$m.handoff; why = [string]$m.why
                   first = @(ConvertTo-StageRecords $m.first); kinds = (ConvertTo-RunMap $m.kinds) }
  if ($m.laneAlone) { $q.laneAlone = $true }
  if ($m.laneLost) { $q.laneLost = [int]$m.laneLost }
  if ($m.lane) { $q.lane = [int]$m.lane }                      # T-052
  if ($m.progress) { $q.progress = [string]$m.progress }
  return $q
}
function ConvertTo-JobRecord($job) {
  if (-not $job) { return $null }
  $r = [ordered]@{}
  foreach ($k in @($job.Keys | Sort-Object)) { if ($k -ne 'buildSkipTask') { $r[$k] = $job[$k] } }
  $r.missedModels = @($job.missedModels); $r.roundTesters = @($job.roundTesters)
  $r.buildSkipTaskId = $(if ($job.buildSkipTask) { [string]$job.buildSkipTask.id } else { '' })
  return $r
}
# The run as it is now. ($script: on purpose: Write-Status calls this from inside Run-Pass and Run-Job.)
function Get-RunSnapshot {
  $a = [ordered]@{}
  if ($script:runArgs) { foreach ($k in $script:runArgs.Keys) { $a[$k] = $script:runArgs[$k] } }
  # What can change while the run goes ("Make overnight").
  if ($script:Overnight) { $a.Overnight = $true; $a.Until = [string]$script:Until; $a.MaxCycles = [int]$script:MaxCycles; $a.TimeoutMin = [int]$script:TimeoutMin; $a.Remove('AskEachRound') }
  $porcAt = ''
  $stage = $null
  if ($script:stageCtx) {
    $stage = [ordered]@{}
    foreach ($k in @($script:stageCtx.Keys | Sort-Object)) { $stage[$k] = $script:stageCtx[$k] }
    $stage.start = ConvertTo-RunDateText $stage.start
    $stage.porcAt = ConvertTo-RunDateText $stage.porcAt
    $stage.porc0 = @($stage.porc0 | Where-Object { $_ })
  }
  # The run team's -Stages / -Loop / setup choices, also while another team's task has its own swapped in (F2).
  $rb = $(if ($script:runCtx) { $script:runCtx }
          else { @{ runStagesBound = $script:runStagesBound; runLoopBound = $script:runLoopBound; runAgentRoles = $script:runAgentRoles } })
  $snap = [ordered]@{
    v = 1; runId = [string]$script:runId; ended = [bool]$script:runEnded; folder = [string]$Folder
    args = $a; skipPerms = [bool]$script:skipPerms
    bound = [ordered]@{ stages = [bool]$rb.runStagesBound; loop = [bool]$rb.runLoopBound; model = [bool]$script:runModelBound
                        effort = [bool]$script:runEffortBound; timeout = [bool]$script:boundTimeout
                        agentRoles = @($(if ($rb.runAgentRoles) { $rb.runAgentRoles.Keys })) }
    relayTerminal = [string]$env:HC_TERMINAL_ID; spaceId = [string]$script:spaceId
    relayStart = ConvertTo-RunDateText $script:relayStart; reportStart = $script:reportStart
    night = [ordered]@{ branch = [string]$script:nightBranch; base = [string]$script:nightBase; start = ConvertTo-RunDateText $script:nightStart
                        untilAt = ConvertTo-RunDateText $script:untilAt; pendingBranch = [bool]$script:pendingBranch
                        pendingBranchStrict = [bool]$script:pendingBranchStrict; branchReused = [bool]$script:nightBranchReused }   # T-051
    teamCheckAccepted = @($script:teamCheckAccepted | Where-Object { $_ })   # T-057: "run it anyway", and the notices sent
    teamCheckTold = @($(if ($script:teamCheckTold) { $script:teamCheckTold.Keys }))
    cycle = [int]$script:cycle; firstGoal = [string]$script:firstGoal; goalText = [string]$script:goalText
    n = [int]$script:n; history = @($script:history); spend = $script:spend
    overrides = $script:overrides; qualityRun = [string]$script:qualityRun; qualityNext = [string]$script:qualityNext
    carryNote = [string]$script:carryNote; verdict = [string]$script:verdict; jobRounds = [int]$script:jobRounds; round = [int]$script:round
    needsYou = $script:needsYou; needsYouTold = $script:needsYouTold
    queue = @($script:queueList | Where-Object { $_ } | ForEach-Object { ConvertTo-QueueRecord $_ })
    allTasks = @($script:allTasks | Where-Object { $_ } | ForEach-Object { ConvertTo-QueueRecord $_ })
    started = @($script:queueStarted | Where-Object { $_ }); openHandoffs = $script:openHandoffs
    currentTask = [string]$script:currentTask; queueStopped = [string]$script:queueStopped
    awaitingApproval = [string]$script:awaitingApproval; askNotApproved = [string]$script:askNotApproved
    sentTo = $script:sentTo; stageTerms = $script:stageTerms
    job = ConvertTo-JobRecord $script:job; jobDone = [bool]$script:jobDone
    cursor = $script:cursor; stage = $stage
    resumes = @($script:resumes | Where-Object { $_ })
  }
  # T-047: the lanes of a run (worktree, branch, state): what a restarted run needs to wait for, merge or keep them.
  if ($script:laneRecs -and $script:laneRecs.Count) { $snap.lanes = @($script:laneRecs | ForEach-Object { $_ }) }
  return $snap
}
# Written only when something changed; to a second file first, so a kill never leaves half a checkpoint.
# $state: Write-Status's. 'finished' and 'stopped' are the run's deliberate ends: it is marked ended and the tab's
# resume command goes (not while Windows shuts down: then the run must still come back).
function Save-RunCheckpoint([string]$state = '') {
  if (-not $script:checkpointOn -or -not $script:runId -or -not $script:relayDir) { return }
  try {
    if ($state -in @('finished', 'stopped') -and -not $script:keepResume -and -not (Test-ShuttingDown)) {
      $script:runEnded = $true
      Clear-RelayResume
    }
    $body = ConvertTo-Json -InputObject (Get-RunSnapshot) -Compress -Depth 10
    if ($body -ceq $script:checkpointBody) { return }
    $path = Join-Path $script:relayDir 'run.json'
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, ('{"updated":"' + (Get-Date).ToString('o') + '",' + $body.Substring(1)), (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $path) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
    $script:checkpointBody = $body
    $script:checkpointWarned = $false
  } catch {
    if (-not $script:checkpointWarned) { Write-Host "  (couldn't save the run for a restart: $($_.Exception.Message))" -ForegroundColor DarkGray }
    $script:checkpointWarned = $true
  }
}

# ---------- the relay tab's own resume command (OSC 7577; the format is bin/agent-stage.ps1's) ----------
function Get-ResumeSequence([string[]]$words, [string]$cwd) {
  if (-not $script:resumeToken) { return '' }
  . (Join-Path $PSScriptRoot 'bin\agent-stage.ps1') -Config none -NoStart
  return (Format-Resume7577 $script:resumeToken $PID (Get-UnixSeconds) $words $cwd)
}
function Write-ResumeSequence([string]$sequence) {
  if (-not $sequence) { return }
  try { [Console]::Out.Write($sequence); [Console]::Out.Flush() } catch {}
}
function Get-RunResumeWords([string]$engine, [string]$folder, [string]$runId) {
  return @('powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $engine, '-Folder', $folder, '-ResumeRun', '-RunId', $runId)
}
function Test-ShuttingDown {
  try {
    if (-not ('AiRelayRun.Sys' -as [type])) {
      Add-Type -Namespace AiRelayRun -Name Sys -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);' -ErrorAction Stop
    }
    return ([AiRelayRun.Sys]::GetSystemMetrics(0x2000) -ne 0)   # SM_SHUTTINGDOWN
  } catch { return $false }
}
# relay-defaults.json "runResume" (default true): false = the relay registers no resume command (as before T-045).
function Test-RunResumeOn { return ([string](Default-Of 'runResume' $true)).Trim().ToLower() -notin @('false', 'off', 'no', '0') }
# Once the run is underway. Never changes a tab: one that isn't kept can't come back, and that is said once.
function Set-RelayResume([string]$engine) {
  if (-not $script:resumeToken -or -not $script:runId -or -not (Test-RunResumeOn)) { return }
  $me = [string]$env:HC_TERMINAL_ID
  if ($me) {
    $g = $null; try { $g = [string](Get-TerminalAnswer $me).Out | ConvertFrom-Json } catch {}
    if ($g -and $g.PSObject.Properties['keep'] -and -not $g.keep) {
      Write-Host "  this run can't come back after a restart: its tab isn't kept." -ForegroundColor DarkGray
      return
    }
  }
  Write-ResumeSequence (Get-ResumeSequence (Get-RunResumeWords $engine $Folder $script:runId) $Folder)
  $script:resumeRegistered = $true
}
# -Force: also when this process registered nothing (the record the tab came back with must not stay).
function Clear-RelayResume([switch]$Force) {
  if (-not $script:resumeRegistered -and -not $Force) { return }
  if (Test-ShuttingDown) { return }
  Write-ResumeSequence (Get-ResumeSequence @() '')
  $script:resumeRegistered = $false
}

# ---------- -ResumeRun: before anything is read or asked ----------
# Returns @{ splat = the parameters ai-relay.ps1 is entered again with } or @{ splat = $null } (said why; nothing runs).
function Get-ResumeLaunch([string]$folder, [string]$runId) {
  $script:resumeToken = [string]$env:OSC7577_TOKEN   # (left in the environment: the run reads it again)
  $none = {
    param($why)
    Write-Host $why -ForegroundColor Yellow
    Clear-RelayResume -Force
    Close-RunLock
    return @{ splat = $null }
  }
  if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) { return (& $none "Can't resume the relay: the folder '$folder' is gone.") }
  $folder = (Resolve-Path -LiteralPath $folder).ProviderPath
  $relayDir = Join-Path $folder '.ai\relay'
  $path = Join-Path $relayDir 'run.json'
  New-Item -ItemType Directory -Path $relayDir -Force | Out-Null
  $status = $null; try { $status = [IO.File]::ReadAllText((Join-Path $relayDir 'status.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json } catch {}
  $holder = $(if ($status) { "stage $($status.stage), terminal $($status.relayTerminal), process $($status.pid)" } else { 'unknown' })
  if (-not (Get-RunLock $relayDir)) { return (& $none "A relay is already running for this folder ($holder): this terminal starts nothing.") }
  # A relay from before the lock existed: a fresh heartbeat and its process still there.
  if ($status -and $status.state -in @('running', 'waiting', 'paused') -and $status.pid -and [int]$status.pid -ne $PID) {
    $at = ConvertTo-RunDate $status.updated
    $p = Get-Process -Id ([int]$status.pid) -ErrorAction SilentlyContinue
    $born = ConvertTo-RunDate $status.pidStarted
    if ($p -and $born) { try { if ([math]::Abs(($p.StartTime - $born).TotalSeconds) -gt 2) { $p = $null } } catch {} }
    if ($p -and $at -and ((Get-Date) - $at).TotalSeconds -lt 90) { return (& $none "A relay is already running for this folder ($holder): this terminal starts nothing.") }
  }
  $cp = Read-RunCheckpoint $path
  if ($cp -and $runId -and [string]$cp.runId -ne $runId) { return (& $none 'This terminal belonged to an earlier run: nothing is resumed here.') }
  if ($cp -and $cp.ended) { return (& $none 'That run had already ended: nothing to resume.') }
  $splat = @{}
  if ($cp) {
    $m = ConvertTo-RunMap $cp.args
    foreach ($k in $m.Keys) { $splat[$k] = $m[$k] }
  }
  if (-not $splat.Folder) { $splat.Folder = $folder }
  if (-not $splat.Goal) { $splat.Goal = '(resume)' }   # no setup questions: the run is restored, or stops with why
  $splat.InHerdrTab = $true; $splat.ResumeFrom = $path
  if ($runId) { $splat.RunId = $runId }
  return @{ splat = $splat }
}

# ---------- restoring, in the order ai-relay.ps1 needs it ----------
# Before anything else is read: the checkpoint ($null: can't be restored) and when the run was last seen alive.
function Read-ResumeState([string]$path) {
  $script:resumeCp = Read-RunCheckpoint $path
  $script:resumeFail = $(if ($script:resumeCp) { '' } else { 'run.json is missing, unreadable or of another version' })
  $seen = @()
  if ($script:resumeCp) { $seen += ConvertTo-RunDate $script:resumeCp.updated }
  try { $seen += ConvertTo-RunDate ([IO.File]::ReadAllText((Join-Path (Split-Path $path -Parent) 'status.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json).updated } catch {}
  $script:resumeSeen = @($seen | Where-Object { $_ } | Sort-Object -Descending) | Select-Object -First 1
}
# Which choices were really made for the run (the relaunch passes everything, so $PSBoundParameters says too much).
function Restore-RunBinding {
  if (-not $script:resumeCp) { return }
  $b = $script:resumeCp.bound
  $script:runStagesBound = [bool]$b.stages; $script:runLoopBound = [bool]$b.loop
  $script:runModelBound = [bool]$b.model; $script:runEffortBound = [bool]$b.effort
  $script:runAgentRoles = @{}
  foreach ($r in @($b.agentRoles | Where-Object { $_ })) { $script:runAgentRoles[[string]$r] = $true }
}
# Before the shared stage options are checked: saved values that no longer pass make the run unrestorable, and the
# defaults stand in so the relay can still say so.
function Test-ResumeOptions {
  try { [void](Read-RunOptions -Quiet) }
  catch {
    if (-not $script:resumeFail) { $script:resumeFail = "the run's stage options no longer work: $($_.Exception.Message)" }
    $script:Stages = (($script:teamRoles | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',')
    $script:Loop = (($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',')
    $script:Effort = 'recommended'; $script:Model = 'default'; $script:MaxRounds = 0
  }
}
# A resume never gives agents more permissions than the run had.
function Limit-ResumePermissions {
  if ($script:resumeCp -and -not $script:resumeCp.skipPerms) { $script:skipPerms = $false; $script:daySkip = $false }
}
# After every function and variable of the engine exists: the run's state, and the cursor in $script:resuming.
function Restore-RunState {
  $script:resumes = New-Object System.Collections.ArrayList
  $script:resumeRecorded = $false
  $script:resuming = $null
  $cp = $script:resumeCp
  if (-not $cp) { return }
  $script:resumeDownMin = $(if ($script:resumeSeen) { [int][math]::Max(0, ((Get-Date) - $script:resumeSeen).TotalMinutes) } else { 0 })
  $script:n = [int]$cp.n
  $script:history.Clear()
  foreach ($h in @($cp.history | Where-Object { $_ })) { [void]$script:history.Add((ConvertTo-HistoryEntry $h)) }
  foreach ($r in @($cp.resumes | Where-Object { $_ })) { $m = ConvertTo-RunMap $r; $m.at = ConvertTo-RunDateText $m.at; [void]$script:resumes.Add($m) }
  $started = ConvertTo-RunDate $cp.relayStart
  if ($started) { $script:relayStart = $started }
  if ($cp.reportStart) {
    $rs = ConvertTo-RunMap $cp.reportStart
    $script:reportStart = @{ queue = [bool]$rs.queue; plan = $rs.plan; head = [string]$rs.head; porc = @($rs.porc | Where-Object { $_ }) }
  }
  $script:reportDone = $false; $script:runErrored = $false
  $script:awaitingApproval = [string]$cp.awaitingApproval; $script:queueStopped = [string]$cp.queueStopped
  $script:askNotApproved = [string]$cp.askNotApproved
  $night = $cp.night
  $script:nightBranch = [string]$night.branch; $script:nightBase = [string]$night.base; $script:pendingBranch = [bool]$night.pendingBranch
  $script:pendingBranchStrict = [bool]$night.pendingBranchStrict; $script:nightBranchReused = [bool]$night.branchReused   # T-051 (an older run.json has neither: not strict)
  $script:teamCheckAccepted = @($cp.teamCheckAccepted | Where-Object { $_ })   # T-057 (an older run.json has neither)
  $script:teamCheckTold = @{}; foreach ($tn in @($cp.teamCheckTold | Where-Object { $_ })) { $script:teamCheckTold[[string]$tn] = $true }
  $script:nightStart = ConvertTo-RunDate $night.start
  $until = ConvertTo-RunDate $night.untilAt
  if ($until) { $script:untilAt = $until }
  $script:cycle = [int]$cp.cycle; $script:resumeCycle = [int]$cp.cycle
  $script:jobDone = [bool]$cp.jobDone
  $script:firstGoal = [string]$cp.firstGoal
  if ($cp.goalText) { $script:goalText = [string]$cp.goalText }
  $spend = ConvertTo-RunMap $cp.spend
  $script:spend = @{ all = [double]$spend.all; openrouter = [double]$spend.openrouter; tokens = [int64]$spend.tokens }
  $script:overrides = [ordered]@{}
  $over = ConvertTo-RunMap $cp.overrides
  foreach ($role in $over.Keys) {
    $chain = @(); foreach ($c in @($over[$role].chain | Where-Object { $_ })) { $one = @{}; $m = ConvertTo-RunMap $c; foreach ($k in $m.Keys) { $one[$k] = $m[$k] }; $chain += ,$one }
    $script:overrides[$role] = @{ chain = $chain; scope = [string]$over[$role].scope }
  }
  $script:qualityRun = [string]$cp.qualityRun; $script:qualityNext = [string]$cp.qualityNext; $script:carryNote = [string]$cp.carryNote
  $script:verdict = $(if ($cp.verdict) { [string]$cp.verdict } else { $null })
  $script:jobRounds = [int]$cp.jobRounds; $script:round = [int]$cp.round
  $script:needsYou = [ordered]@{}
  $need = ConvertTo-RunMap $cp.needsYou
  foreach ($id in $need.Keys) { $script:needsYou[$id] = ConvertTo-RunMap $need[$id] }
  $script:needsYouTold = @{}
  $told = ConvertTo-RunMap $cp.needsYouTold
  foreach ($id in $told.Keys) { $script:needsYouTold[$id] = [bool]$told[$id] }
  $script:openHandoffs = [ordered]@{}
  $open = ConvertTo-RunMap $cp.openHandoffs
  foreach ($id in $open.Keys) { $script:openHandoffs[$id] = [string]$open[$id] }
  $script:sentTo = @{}
  $sent = ConvertTo-RunMap $cp.sentTo
  foreach ($t in $sent.Keys) { $script:sentTo[$t] = [int]$sent[$t] }
  $script:stageTerms = @{}
  $terms = ConvertTo-RunMap $cp.stageTerms
  foreach ($t in $terms.Keys) { $script:stageTerms[$t] = @{ stage = [int]$terms[$t].stage; born = [int64]$terms[$t].born; labelled = [bool]$terms[$t].labelled } }
  $script:allTasks.Clear()
  foreach ($t in @($cp.allTasks | Where-Object { $_ })) { [void]$script:allTasks.Add((ConvertFrom-QueueRecord $t)) }
  $script:queueStarted = @($cp.started | Where-Object { $_ })
  if (@($cp.lanes | Where-Object { $_ }).Count -and (Get-Command Restore-LaneRecords -ErrorAction SilentlyContinue)) { Restore-LaneRecords $cp.lanes }   # T-047
  $script:currentTask = [string]$cp.currentTask
  # The queue as saved, until Run-Queue reads the task files again: a run that can't go on still reports it.
  $script:queueList.Clear()
  foreach ($t in @($cp.queue | Where-Object { $_ })) { [void]$script:queueList.Add((ConvertFrom-QueueRecord $t)) }
  $c = $cp.cursor
  if ($c) {
    $script:resuming = @{ phase = [string]$c.phase; task = [string]$c.task; round = [int]$c.round; k = [int]$c.k; role = [string]$c.role
                          slot = [string]$c.slot; done = [bool]$c.done; nBefore = [int]$c.nBefore; judge = $c.judge
                          jobDone = [bool]$cp.jobDone; stage = $cp.stage }
    $script:cursor = @{ phase = [string]$c.phase; task = [string]$c.task; round = [int]$c.round; k = [int]$c.k; role = [string]$c.role
                        slot = [string]$c.slot; done = [bool]$c.done; nBefore = [int]$c.nBefore; judge = $c.judge }
    $script:cursorPhase = [string]$c.phase
  }
  # Kept as saved until its stage is adopted: a second restart before that must still find it.
  $script:stageCtx = $(if ($c -and -not $c.done -and $cp.stage) { ConvertTo-RunMap $cp.stage } else { $null })
  $script:resumeJob = $cp.job
  Reset-JobSel
  Restore-JobState ([int]$cp.round)
  $script:jobRounds = [int]$cp.jobRounds
  # Make overnight may have happened: its agents' flags, and the PC stays awake again (that ended with the old process).
  if ($script:Overnight) {
    Keep-Awake
    if ($script:nightBranch -and -not $script:pendingBranch) {
      $now = (Git-Out @('rev-parse', '--abbrev-ref', 'HEAD')).Trim()
      if ($now -ne $script:nightBranch -and -not $script:resumeFail) { $script:resumeFail = "the folder is on branch '$now', not the night's branch $($script:nightBranch)" }
    }
  }
}
# No stage is to be adopted: the run is back, and says so now.
function Confirm-ResumeRecorded {
  if (-not $script:resuming -or -not $script:resuming.stage -or $script:resuming.done) { Add-ResumeRecord 0 'moved on' }
}
function Format-ResumeLine($r) {
  $at = ConvertTo-RunDate $r.at
  $what = $(if ([int]$r.stage) { "stage $($r.stage) $($r.how)" } else { 'no stage was running' })
  return "resumed at $(if ($at) { $at.ToString('HH:mm') } else { '?' }) after $($r.downMin) min down; $what"
}
function Add-ResumeRecord([int]$stage, [string]$how) {
  if ($script:resumeRecorded) { return }
  $script:resumeRecorded = $true
  $r = [ordered]@{ at = (Get-Date).ToString('o'); downMin = [int]$script:resumeDownMin; stage = $stage; how = $how }
  if ($null -eq $script:resumes) { $script:resumes = New-Object System.Collections.ArrayList }
  [void]$script:resumes.Add($r)
  $text = Format-ResumeLine $r
  Write-Host "`n== Relay $text ==" -ForegroundColor Yellow
  Notify-User "$(Split-Path $Folder -Leaf): relay resumed" $text 'info' ([string]$env:HC_TERMINAL_ID) -Kind 'info'
}

# ---------- the queue and the job as they were ----------
# The saved queue, each task read from its file again (its stage lists) with the saved state laid on top. A file that
# can't be read now (moved, a Relay: line that no longer parses) keeps the lists the run had read, as a run that never
# stopped does when a re-read fails (F1); a waiting task's own start reads it again and says so. The task that was
# running is never set aside: it goes on as the run had read it, in the team it ran in, or the run can't resume.
function Restore-ResumeQueue([string]$current) {
  $saved = @($script:queueList)
  $script:queueList.Clear()
  $runName = $(if ($script:runCtx) { [string]$script:runCtx.name } else { [string]$script:Team })
  $fail = ''; $note = ''
  foreach ($s in $saved) {
    $id = [string]$s.id
    $running = ([string]$s.state -eq 'running' -and $id -eq $current)
    $t = $null; $why = ''
    # T-057: what was already running goes on; everything else is checked again (no question).
    try { $t = Read-QueueTask $id -NoTeamCheck:([string]$s.state -eq 'running') } catch { $why = "its task file can't be read after the restart ($($_.Exception.Message))" }
    if ($t -and $running) {
      if ($t.state -eq 'blocked') { $why = "its task file can't be used after the restart ($($t.why))"; $t = $null }   # its team can't be loaded now
      elseif ($s.team -and [string]$t.team -ne [string]$s.team -and @($s.stages).Count) { $why = "its task file names team '$($t.team)' now"; $t = $null }
    }
    $fresh = $(if ($t) { [string]$t.state } else { '' })
    $freshWhy = $(if ($t) { [string]$t.why } else { '' })
    $lists = $true
    if (-not $t) {
      $t = ConvertFrom-QueueRecord $s
      $lists = [bool](@($t.first).Count + @($t.stages).Count)
      if ($running -and $lists) { $note = "${id}: $why; it goes on as the run had read it (team $($t.team))." }
      elseif ($running -and -not $fail) { $fail = "the task that was running ($id) can't go on: $why, and run.json holds none of its stages" }
    }
    $t.state = [string]$s.state; $t.verdict = [string]$s.verdict; $t.rounds = [int]$s.rounds
    $t.why = [string]$s.why; $t.needsYou = [bool]$s.needsYou; $t.blockedBy = [string]$s.blockedBy
    if ($s.laneAlone) { $t.laneAlone = $true }
    if ($s.laneLost) { $t.laneLost = [int]$s.laneLost }
    # T-047: a task that is in a lane is still running there (its lane relay, or its result, is found again)
    $inLane = @($script:laneRecs | Where-Object { $_ -and [string]$_.task -eq $id -and [string]$_.state -in @('running', 'merging') }).Count -gt 0
    if ($t.state -eq 'running' -and $id -ne $current -and -not $inLane) { $t.state = 'pending' }
    if ($t.state -eq 'pending') {
      if ($fresh -eq 'blocked') { $t.state = 'blocked'; $t.why = $freshWhy }   # its team can't be loaded: as its own start would find
      elseif (-not $lists) { $t.state = 'blocked'; $t.why = $why }
    }
    if ($running -and $t.team -and $t.team -ne $runName -and -not $fail) {
      $ctx = Get-TeamContext $t.team
      if ($ctx.error) { $fail = "the task that was running ($id) belongs to team '$($t.team)', which can't be loaded: $($ctx.error)" }
    }
    [void]$script:queueList.Add($t)
  }
  if ($fail) { Exit-Unrestorable $fail }   # (the whole queue first: the stopped run still reports it)
  if ($note) { Write-Host "  $note" -ForegroundColor DarkYellow }
}
# The job's flags as they were (Reset-JobSel has just made a fresh one). $round: the pass the cursor is in.
function Restore-JobState([int]$round) {
  $m = ConvertTo-RunMap $script:resumeJob
  foreach ($k in $m.Keys) { if ($k -ne 'buildSkipTaskId') { $script:job[$k] = $m[$k] } }
  $script:job.missedModels = @($m.missedModels | Where-Object { $_ })
  $testers = @(); foreach ($x in @($m.roundTesters | Where-Object { $_ })) { $one = @{}; $mm = ConvertTo-RunMap $x; foreach ($k in $mm.Keys) { $one[$k] = $mm[$k] }; $testers += ,$one }
  $script:job.roundTesters = $testers
  if ($m.blocked) { $one = @{}; $mm = ConvertTo-RunMap $m.blocked; foreach ($k in $mm.Keys) { $one[$k] = $mm[$k] }; $script:job.blocked = $one }
  if ($m.buildSkipTaskId) { $script:job.buildSkipTask = Read-TaskInfo $Folder ([string]$m.buildSkipTaskId) }
  $script:round = $round; $script:jobRounds = $round
  $script:verdict = $(if ($script:resumeCp -and $script:resumeCp.verdict) { [string]$script:resumeCp.verdict } else { $null })
}
# A job that had finished before the restart (its outcome is written): only its results are needed.
function Restore-JobResult {
  Restore-JobState ([int]$script:resumeCp.jobRounds)
  $script:jobDone = $true
  $script:resuming = $null
}

# ---------- the pass: the stage that was running, or the next one ----------
# Where the pass goes on. The saved role must still be there (the team may have been edited).
function Get-ResumeIndex($stages) {
  $back = $script:resuming
  $list = @($stages)
  if ($back.k -ge 0 -and $back.k -lt $list.Count -and [string]$list[$back.k].Role -eq $back.role) { return [int]$back.k }
  for ($i = 0; $i -lt $list.Count; $i++) { if ([string]$list[$i].Role -eq $back.role) { return $i } }
  Exit-Unrestorable "the pass no longer has the $($back.role) stage that was running"
}
function Restore-JudgeDone($judge) {
  if (-not $judge) { return $null }
  $e = @($script:history | Where-Object { [int]$_.n -eq [int]$judge.n }) | Select-Object -Last 1
  if (-not $e) { return $null }
  return @{ entry = $e; sel = (ConvertTo-SelHash $judge.sel) }
}
# The stage had not started when the relay stopped: give its number back and end what it may have left running.
function Undo-UnstartedStage([int]$nBefore) {
  Stop-StrayStageTerminals ($nBefore + 1)
  $script:n = $nBefore
  $keep = @($script:history | Where-Object { [int]$_.n -le $nBefore })
  $script:history.Clear()
  foreach ($h in $keep) { [void]$script:history.Add($h) }
}
# Run-Pass's first slot on resume. Sets $script:resumeStep: 'run' (this stage from its start), 'main' (its own stage,
# no refiner) or 'next' (done with it). Everything after this slot runs as it always does.
function Resume-Slot($stages, [int]$k, [string]$label, [string]$next, [string]$context) {
  $back = $script:resuming
  $script:resuming = $null
  $st = @($stages)[$k]
  $adopt = $(if (-not $back.done) { $back.stage } else { $null })
  $script:resumeStep = 'next'
  switch ($back.slot) {
    'refiner' {
      $script:resumeStep = 'main'
      if ($adopt) { Run-Stage ([pscustomobject]@{ Role = 'refiner'; Agent = 'claude' }) $label $st.Role $context $adopt }
      elseif (-not $back.done) { $script:job.refined = $false; Undo-UnstartedStage $back.nBefore; $script:resumeStep = 'run' }
    }
    'second' {
      if ($adopt) {
        $sel = ConvertTo-SelHash $adopt.sel
        Run-Stage ([pscustomobject]@{ Role = $st.Role; Agent = $sel.agent; Second = $sel }) $label $next $context $adopt
      } elseif (-not $back.done) {
        $script:job.secondRound = -1
        Undo-UnstartedStage $back.nBefore
        $script:judgeDone = Restore-JudgeDone $back.judge
        if ($script:judgeDone) { Invoke-SecondOpinion $st $label $next $context }
      }
    }
    default {
      if ($adopt) {
        $script:judgeDone = $null
        Run-Stage $st $label $next $context $adopt
        if ($script:judgeDone) { Invoke-SecondOpinion $st $label $next $context }
      } elseif ($back.done) {
        $script:judgeDone = Restore-JudgeDone $back.judge
        if ($script:judgeDone) { Invoke-SecondOpinion $st $label $next $context }
      } else {
        Undo-UnstartedStage $back.nBefore
        $script:resumeStep = 'main'
      }
    }
  }
}

# ---------- adopting the stage that was running ----------
function Get-TerminalAnswer([string]$terminal) {
  try { return (Invoke-Native (Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")) @('get', $terminal, '--json') 30) }
  catch { return @{ Code = -1; Out = ''; Err = '' } }
}
# What became of the stage's terminal: 'done' (its marker is there), 'live' (its program runs), 'bare' (back as a plain
# shell) or 'gone'. A core that just started may still be bringing it back, so it is looked at for up to two minutes.
function Get-AdoptState([string]$terminal, [bool]$here, [string]$marker, [int]$i, [int]$resumesAt) {
  $log = Join-Path $relayDir "stage-$i.resumes.log"
  $bare = 0; $missing = 0
  for ($try = 0; $try -lt 24; $try++) {
    if (Test-Path -LiteralPath $marker) { return @{ state = 'done'; json = '' } }
    if (-not $terminal) { break }
    $r = Get-TerminalAnswer $terminal
    $json = [string]$r.Out
    $g = $null; try { $g = $json | ConvertFrom-Json } catch {}
    if (-not $g -or -not $g.state) {
      if ([int]$r.Code -eq 3 -or "$($r.Out)$($r.Err)" -match '"kind"\s*:\s*"not_found"') { $missing++; if ($missing -ge 3) { break } }
    } elseif ([string]$g.state -eq 'finished') { break }
    elseif (-not $here -and (Get-TerminalRefusal $terminal $json)) { return @{ state = 'gone'; json = '' } }   # another terminal now: never touched
    elseif ([string]$g.state -eq 'live' -and $g.pid) {
      $front = $(if ($g.foreground -and $g.foreground.pid) { [int]$g.foreground.pid } else { 0 })
      if (($front -and $front -ne [int]$g.pid) -or (Count-Lines $log) -gt $resumesAt) { return @{ state = 'live'; json = $json } }
      $bare++
      if ($bare -ge 9) { return @{ state = 'bare'; json = $json } }   # 45 s as a plain shell: nothing is coming back
    }
    Start-Sleep -Seconds 5
  }
  return @{ state = 'gone'; json = '' }
}
# Stage terminals this run made from stage $from on that nothing waits for (a tab the relay never got to record). Only
# terminals labelled for this project, in this folder, created after the run started.
function Stop-StrayStageTerminals([int]$from, [string]$keep = '') {
  if (-not $script:relayStart) { return }
  $epoch = New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)
  $since = [int64]($script:relayStart.ToUniversalTime() - $epoch).TotalMilliseconds
  $norm = { param($p) ([string]$p).Replace('/', '\').TrimEnd('\').ToLower() }
  foreach ($term in @((Get-ProjectTerminals).Keys)) {
    if ($term -eq $keep -or $term -eq [string]$env:HC_TERMINAL_ID) { continue }
    $g = $null; try { $g = [string](Get-TerminalAnswer $term).Out | ConvertFrom-Json } catch {}
    if (-not $g -or [string]$g.state -ne 'live' -or -not $g.labels -or -not $g.created_ms -or [int64]$g.created_ms -lt $since) { continue }
    $stage = 0
    if (-not [int]::TryParse([string]$g.labels.'relay.stage', [ref]$stage) -or $stage -lt $from) { continue }
    if ((& $norm $g.cwd) -ne (& $norm $Folder)) { continue }
    $end = End-Stage $term $false (Get-Date)
    Write-Host "  ended a leftover terminal of stage $stage ($term): $($end.text)." -ForegroundColor DarkYellow
  }
}
# The stage's record, selection and terminal as they were -> $script:adopted for Run-Stage. A terminal that is gone (or
# back as a plain shell) without a done marker is replaced once, under the same stage number (relaunch = $true).
function Resume-Stage($st, $adopt, [int]$i, [string]$label) {
  $entry = @($script:history | Where-Object { [int]$_.n -eq $i }) | Select-Object -Last 1
  if (-not $entry) { Exit-Unrestorable "run.json names stage $i but holds no record of it" }
  $sel = ConvertTo-SelHash $adopt.sel
  $terminal = [string]$adopt.terminal
  $here = [bool]$adopt.here
  $kind = [string]$entry.agent
  # What Select-StageModel had set for this stage (takeovers and limits read these).
  $script:stageTask = $(if ($entry.task) { Read-TaskInfo $Folder ([string]$entry.task) } else { $null })
  $script:stageFinal = [bool]$adopt.final; $script:stageAgyAllowed = @($adopt.agyAllowed | Where-Object { $_ })
  $script:stageShare = $(if ($adopt.share) { [double]$adopt.share } else { 1.0 }); $script:stageKeyLimit = $adopt.keyLimit
  $script:selNoFree = [bool]$adopt.selNoFree
  $script:stagePorc0 = @($adopt.porc0 | Where-Object { $_ })
  $script:stagePorcAt = ConvertTo-RunDate $adopt.porcAt
  if (-not $script:stagePorcAt) { $script:stagePorcAt = Get-Date }
  if ($terminal -and -not $here -and $adopt.born) {
    if (-not $script:stageTerms) { $script:stageTerms = @{} }
    $script:stageTerms[$terminal] = @{ stage = $i; born = [int64]$adopt.born; labelled = $true }
  }
  $taskFile = Join-Path $relayDir "stage-$i.task.txt"
  $msg = $(if (Test-Path -LiteralPath $taskFile) { [IO.File]::ReadAllText($taskFile, [Text.Encoding]::UTF8) }
           else { "You are the $($st.Role) in an automatic agent relay. Continue stage ${i}: read .ai/HANDOFF.md and the task file, then finish by creating .ai/relay/stage-$i.done." })
  $marker = Join-Path $relayDir "stage-$i.done"
  $start = ConvertTo-RunDate $adopt.start
  $start = $(if ($start) { $start.AddMinutes([double]$script:resumeDownMin) } else { Get-Date })   # the time down is no stage time
  $script:adopted = @{ entry = $entry; sel = $sel; second = $(if ($adopt.second) { $sel } else { $null }); here = $here; kind = $kind; msg = $msg
                       headBefore = [string]$adopt.headBefore; logBefore = [int]$adopt.logBefore; tab = [pscustomobject]@{ terminal = $terminal }
                       start = $start; nudged75 = [bool]$adopt.nudged75; waitAt0 = [double]$adopt.waitAt0; waitCap = [double]$adopt.waitCap
                       waited = [double]$entry.waitedMin; relaunch = $false; got = '' }
  # T-050 (D-089): a stage whose agent ran on a machine is waited for there (its marker, then its commits come back)
  if ($adopt.remote -and [string]$adopt.remote.machine) {
    $mrow = @(Get-MachineSettings | Where-Object { $_.name -ieq [string]$adopt.remote.machine } | Select-Object -First 1)
    if (-not $mrow.Count) { Exit-Unrestorable "stage $i ran on machine $($adopt.remote.machine), which the machines setting no longer lists" }
    $ro = @{ machine = [string]$adopt.remote.machine; wt = [string]$adopt.remote.wt; sha = [string]$adopt.remote.sha; slug = [string]$adopt.remote.slug; branch = "relay/$([string]$adopt.remote.slug)" }
    $script:adopted.remote = @{ m = $mrow[0]; out = $ro; terminal = $terminal; msg = $msg; lost = $false; failed = $false; told = $false }
    $ra = Get-RemoteAdoptState $mrow[0] $ro $i $terminal
    $entry.machine = [string]$mrow[0].name
    if ($ra.state -eq 'done') { Add-ResumeRecord $i 'moved on'; return }
    $word = $(if ($ra.state -eq 'live') { 'is still there' } else { 'is gone: its work is brought back' })
    Write-Host "`n[$i] $($st.Role) -> $kind on machine $($mrow[0].name) $word (terminal $terminal): waiting for it   ($label)" -ForegroundColor Yellow
    Add-ResumeRecord $i 'waited'
    return
  }
  $found = Get-AdoptState $terminal $here $marker $i ([int]$adopt.resumesAt)
  if ($found.state -eq 'done') { Add-ResumeRecord $i 'moved on'; return }
  if ($found.state -eq 'live') {
    $script:adopted.got = $found.json
    Write-Host "`n[$i] $($st.Role) -> $kind is still there (terminal $terminal): waiting for it   ($label)" -ForegroundColor Yellow
    Add-ResumeRecord $i 'waited'
    return
  }
  if ($here) { Exit-Unrestorable "stage $i ran in your own session ($terminal), which is gone" }
  if ([int]$entry.resumeRestarts -ge 1) { Exit-Unrestorable "stage $i was already restarted once after the relay came back, and its terminal is gone again" }
  $why = 'the relay came back and its terminal was gone'
  if ($found.state -eq 'bare') {
    $end = End-Stage $terminal $false $script:stagePorcAt
    Write-Host "  stage ${i}: its terminal came back as a plain shell: $($end.text)." -ForegroundColor DarkYellow
  }
  Stop-StrayStageTerminals $i $terminal
  $save = Save-StageWork $i $st.Role $kind $why $script:stagePorcAt $script:stagePorc0
  if ($save.hash) { $entry.wip = [string]$save.hash }
  # R2: what you asked while the relay was away comes before a new agent: PAUSE waits (as between stages); STOP stops
  # the run here, the stage's work kept and no agent started.
  if (Test-Path -LiteralPath $pauseFile) {
    Write-Status 'paused'
    Write-Host "  PAUSED - stage $i starts again once you delete $pauseFile (or create STOP to end)." -ForegroundColor Magenta
    while ((Test-Path -LiteralPath $pauseFile) -and -not (Test-Path -LiteralPath $stopFile)) { Start-Sleep -Seconds 5; Write-Status 'paused' }
  }
  if (Test-Path -LiteralPath $stopFile) {
    Write-Host "  stage ${i}: $why; $($save.note). You asked to stop: it doesn't start again." -ForegroundColor Magenta
    $entry.state = 'skipped'; $entry.finished = (Get-Date).ToString('o')
    $entry.switches += "$(Get-Date -Format HH:mm) not started again after the relay came back: you had asked to stop ($($save.note))"
    $script:stageCtx = $null
    if ($script:cursor) { $script:cursor.done = $true }
    Add-ResumeRecord $i 'not restarted: you had asked to stop'
    Check-Controls   # the STOP way: status 'stopped', the reports, exit
  }
  Write-Host "  stage ${i}: $why; $($save.note). The $($st.Role) starts again." -ForegroundColor Magenta
  $entry.resumeRestarts = 1
  $entry.switches += "$(Get-Date -Format HH:mm) restarted after the relay came back: its terminal was gone ($($save.note))"
  $entry.started = (Get-Date).ToString('o'); $entry.usage = $null
  $script:stagePorc0 = @(Get-Porcelain); $script:stagePorcAt = Get-Date
  $sel.agent = $kind
  $sel.model = $(if ([string]$entry.model -in @('', 'default', 'its own')) { '' } else { [string]$entry.model })
  if ([string]$entry.effort -notin @('', 'its own')) { $sel.effort = [string]$entry.effort }
  $script:adopted.msg = "Note: stage $i ($($st.Role), $kind) stopped when the PC or Herdr restarted; $($save.note). Build on it rather than redoing it. " + $msg
  $script:adopted.relaunch = $true
  $script:adopted.start = Get-Date; $script:adopted.nudged75 = $false; $script:adopted.waitAt0 = 0.0; $script:adopted.waited = 0.0
  Add-ResumeRecord $i 'restarted'
}

# ---------- a run that can't be restored ends the D-039 way ----------
# The stage(s) that were running: from the checkpoint, else from status.json (then their earlier files are unknown).
function Get-RunningStages {
  $cp = $script:resumeCp
  if ($cp -and $cp.stage -and -not ($cp.cursor -and $cp.cursor.done)) {
    $s = $cp.stage
    return @(@{ n = [int]$s.n; role = [string]$s.role; agent = [string]$s.agent; terminal = [string]$s.terminal; here = [bool]$s.here
                born = [int64]$s.born; porcKnown = $true; porc0 = @($s.porc0 | Where-Object { $_ }); porcAt = (ConvertTo-RunDate $s.porcAt) })
  }
  if ($cp) { return @() }
  $status = $null; try { $status = [IO.File]::ReadAllText((Join-Path $relayDir 'status.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json } catch {}
  return @(@($status.stages) | Where-Object { $_ -and $_.state -eq 'running' } | ForEach-Object {
    @{ n = [int]$_.n; role = [string]$_.role; agent = [string]$_.agent; terminal = [string]$_.terminal; here = [bool]$_.here; born = [int64]0; porcKnown = $false; porc0 = @(); porcAt = $null } })
}
function Set-CheckpointEnded([string]$path) {
  try {
    $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($raw.ended) { return }
    $raw.ended = $true
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $raw -Compress -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
  } catch {}
}
function Stop-UnrestorableRun([string]$reason) {
  $script:resuming = $null
  $script:fatal = "couldn't resume after the restart: $reason"
  Write-Host "`nThe run can't resume: $reason." -ForegroundColor Red
  # Only the stages that were running, and only terminals labelled for this project: a finished tab you kept stays.
  $running = @(Get-RunningStages)
  $mine = $(if ($running.Count) { Get-ProjectTerminals } else { @{} })
  foreach ($x in $running) {
    if (-not $x.terminal -or $x.here -or (Test-Path -LiteralPath (Join-Path $relayDir "stage-$($x.n).done"))) { continue }
    if ($mine.Count -and -not $mine.ContainsKey($x.terminal)) { continue }
    if ($x.born) {
      if (-not $script:stageTerms) { $script:stageTerms = @{} }
      $script:stageTerms[$x.terminal] = @{ stage = $x.n; born = $x.born; labelled = $true }
    }
    $since = $(if ($x.porcAt) { $x.porcAt } else { Get-Date })
    $end = End-Stage $x.terminal $false $since
    $note = 'its uncommitted files stay in the working tree'
    if ($end.killed -and $x.porcKnown) { $note = (Save-StageWork $x.n $x.role $x.agent "was stopped: the relay couldn't resume" $since $x.porc0).note }
    Write-Host "  stage $($x.n): $($end.text); $note." -ForegroundColor DarkYellow
  }
  foreach ($h in @($script:history)) {
    if ($h.state -eq 'running') { $h.state = 'skipped'; $h.finished = (Get-Date).ToString('o'); $h.switches += "$(Get-Date -Format HH:mm) $($script:fatal)" }
  }
  Write-Status 'stopped'
  Set-CheckpointEnded (Join-Path $relayDir 'run.json')
  Notify-User "$(Split-Path $Folder -Leaf): the relay couldn't resume" "$reason. Its stage is stopped and its work kept: start the relay again when you are ready." 'error' ([string]$env:HC_TERMINAL_ID) -Kind 'needs-you' -Key "run|resume-failed"
  Write-NightReport "stopped: it couldn't resume after the restart"
  Complete-RunReport -errorText $script:fatal
  Clear-RelayResume -Force
  Close-RunLock
}
function Exit-Unrestorable([string]$reason) {
  Stop-UnrestorableRun $reason
  Show-Summary
  exit 0
}
