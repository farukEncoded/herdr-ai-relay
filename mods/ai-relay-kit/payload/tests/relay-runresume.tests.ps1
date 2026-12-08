# Tests for the relay run that comes back after a reboot or core restart (T-045, D-085).
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-runresume.tests.ps1
# No Pester needed. The real functions load from the scripts (ai-relay.ps1's through the parser); Herdr, hc, quota and
# agents are stubs, so nothing here starts an agent, opens a tab or uses the network.
#
# -RecordGolden writes tests\fixtures\runresume\golden-calls.json: what a run that is never interrupted does (every
# Run-Pass and Run-Stage call with its arguments, the stage rows and the queue's end states). It was recorded from the
# code BEFORE T-045, so the golden checks prove such a run behaves as before.
param([switch]$RecordGolden)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$fixtures = Join-Path $PSScriptRoot 'fixtures\runresume'
$goldenFile = Join-Path $fixtures 'golden-calls.json'
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

# ---------- load: the relay's helper scripts, then every function of ai-relay.ps1, then the stubs ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-org.ps1')
. (Join-Path $root 'relay-queue.ps1')
. (Join-Path $root 'relay-report.ps1')   # T-052: Get-ReportTaskState (the report's words for a task that ended without approval)
if (Test-Path (Join-Path $root 'relay-runresume.ps1')) { . (Join-Path $root 'relay-runresume.ps1') }
$ast =[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent -isnot [Management.Automation.Language.FunctionMemberAst] }, $true)) {
  . ([scriptblock]::Create($f.Extent.Text))
}
# Run-Stage and Run-Pass are recorded: the real ones keep their code under another name.
foreach ($pair in @(@('Run-Stage', 'Invoke-RealStage'), @('Run-Pass', 'Invoke-RealPass'))) {
  $def = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $pair[0] }, $true)
  . ([scriptblock]::Create(($def.Extent.Text -replace "^function\s+$($pair[0])\b", "function $($pair[1])")))
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-runresume-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$Folder = Join-Path $tmp 'proj'; New-Item -ItemType Directory -Path (Join-Path $Folder '.ai\tasks') -Force | Out-Null
$relayDir = Join-Path $Folder '.ai\relay'
$switchFile = Join-Path $relayDir 'SWITCH.json'; $stopFile = Join-Path $relayDir 'STOP'
$pauseFile = Join-Path $relayDir 'PAUSE'; $overnightFile = Join-Path $relayDir 'OVERNIGHT'
$script:gitExe = (Get-Command git | Select-Object -First 1).Source
$script:relayHome = $root

$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra'; terra = 'gpt-6.1-terra'; luna = 'gpt-6-luna' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash'; opus = 'claude-opus-4-6-thinking'; sonnet = 'claude-sonnet-4-6'; 'gpt-oss' = 'gpt-oss-120b-medium' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3'; deepseek = 'deepseek/deepseek-v4.1-flash'; nemotron = 'nvidia/nemotron-3-ultra-550b-a55b:free' }
}
# The selection settings are a snapshot, never the user's relay-defaults.json.
$selFixture = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\quality-selection.json'))
$script:sel = $selFixture | ConvertFrom-Json
$script:dominated = @($script:sel.dominated)
$script:defaults = $null

# ---------- stubs: quota, plans, OpenRouter ----------
function Agent-Fits([string]$a, [string]$r) { return $true }
function Plan-5h([string]$a) { return @{ used = 10; resets = (Get-Date).AddHours(2) } }
function Agent-Installed([string]$a) { return $true }
function Quota-Out([string]$k) { return $null }
function Quota-Key([string]$a, [string]$s) { return "$a/$s" }
function Model-Short([string]$a, [string]$t) { return '' }
function OR-Key { return 'x' }
function Free-Allowed { return $false }
function OR-Budget { return @{ paidOk = $true; pace = 'weekly' } }
function Get-ORModels { return @{} }
function Get-ORKeyInfo { return @{ limit = $null } }
function Pick-OpenCodeModel([string]$r, [string[]]$s = @()) { return 'deepseek/deepseek-v4.1-flash' }
function Plan-UsedPercent([string]$a) { return 10.0 }
function Claude-Cap([string]$r) { return 75.0 }
function Stat-Rows { return @() }
function Get-TeamCatalog($f, $d) { return @() }   # not the teams installed on this PC
function Refresh-PlanData { }
function Get-Porcelain { return @() }
function Get-PlanUsage { return @{} }
function Get-Outlook { return $null }
function Stage-Usage($h) { return $null }
function Write-StageStats($e) { }
function Write-TaskOutcome($id) { }
function Show-Queue { }
function Show-ChainPlanChecks { return 0 }
function Write-NightReport { }

# ---------- stubs: Herdr, hc and the agents ----------
function New-AgentLaunch($agent, $role, $modelName, $lvl, $msg, $stage) {
  $script:agentLaunches += "$stage $role"; $script:messages["$stage"] = $msg
  return @{ argv = @($agent); taskArgs = @(); session = ''; model = $modelName; effort = $lvl }
}
function Notify-User { [void]$script:notices.Add("$args") }
function Register-StageTerminal { }
function Get-TerminalJson { return $null }
function Start-RestartWatch { }
function Update-StageRestart { }
function Start-StageEvents { }
function Stop-StageEvents { }
# An interrupted run ($script:killAt, below): the wait loop of that stage throws, after its checkpoint was written. A
# resumed run's adopted stage writes its marker at the second look.
function Wait-StageEvent([string]$terminal, [int]$seconds) {
  if ($script:killNow) { $script:killNow = $false; throw 'KILLED' }
  Start-Sleep   # counted: a stage whose marker never comes is a failure, not a hang
  $n = $terminal -replace '^t', '' -replace '\.2$', ''
  if ($script:pendingMark -and $script:pendingMark.Contains($n)) {
    $script:polls++
    if ($script:polls -ge 2) {
      [IO.File]::WriteAllText((Join-Path $relayDir "stage-$n.done"), "claude-cli/test`n$($script:pendingMark[$n])`n")
      $script:pendingMark.Remove($n); $script:polls = 0
    }
  }
  return $false
}
function Mark-TabDone { }
function End-DoneAgent { return '' }
function Stop-StageLeftovers { return @() }
function Close-StageTab {
  if ($script:killAt -and $script:killMode -eq 'after' -and $script:killAt -eq $script:n) { $script:killAt = 0; throw 'KILLED' }
}
function Enter-UserWait { }
function Exit-UserWait { }
function Sync-RelayState { }
function Keep-Awake { }
# A stage "runs" by writing its marker at once; $script:marks says what its second line is, by task, role and round
# ('/2' = the second opinion). A queue planner writes $script:planQueue to queue.txt.
function New-RelayStageTab($space, $tabName, $tabArgs) {
  $null = $tabName -match '^(\d+) (\S+) - '
  $n = $Matches[1]; $role = $Matches[2]
  $term = "t$n$(if (@($script:launches | Where-Object { $_ -eq "$n $role" }).Count) { '.2' })"   # a second terminal of a stage
  $key = "$($script:currentTask)|$role/$($script:round)"
  if ($tabName -like '*(second opinion)') { $key = "$key/2" }
  if ($script:onStage) { & $script:onStage $n $role $key }
  if ($role -eq 'planner' -and $script:planQueue) { [IO.File]::WriteAllText((Join-Path $relayDir 'queue.txt'), ($script:planQueue -join "`r`n")) }
  $second = [string]$script:marks[$key]
  $script:launches += "$n $role"
  if ($script:killAt -and $script:killMode -eq 'running' -and $script:killAt -eq [int]$n) {
    # The agent is still working when the relay stops: no marker yet; it comes while the resumed relay waits.
    $script:killAt = 0; $script:killNow = $true; $script:lastMark = $second
  } elseif ($second -ne 'NOMARK') { [IO.File]::WriteAllText((Join-Path $relayDir "stage-$n.done"), "claude-cli/test`n$second`n") }
  return [pscustomobject]@{ terminal = $term }
}
# A restart during a quota wait: the status is 'waiting', the stage has its number and no terminal yet.
function Plan-Stage($st, [string]$model, [string]$lvl) {
  if ($script:killAt -and $script:killMode -eq 'select' -and $script:killAt -eq $script:n) {
    $script:killAt = 0; Write-Status 'waiting' $st 'x' '' 'quota'; throw 'KILLED'
  }
  return @{ agent = [string]$st.Agent; model = $model; effort = $lvl; notes = @(); info = @() }
}
# 'hc get' as the resumed relay sees a stage terminal ($script:termState: live | bare | gone; per terminal or for all).
function Get-TerminalAnswer([string]$terminal) {
  $state = $script:termState
  if ($script:termStates -and $script:termStates.Contains($terminal)) { $state = $script:termStates[$terminal] }
  switch ($state) {
    'gone' { return @{ Code = 3; Out = '{"error":{"kind":"not_found"}}'; Err = '' } }
    'bare' { return @{ Code = 0; Out = '{"state":"live","pid":100,"foreground":{"pid":100}}'; Err = '' } }
    default { return @{ Code = 0; Out = '{"state":"live","pid":100,"foreground":{"pid":200}}'; Err = '' } }
  }
}
function Get-ProjectTerminals { return @{} }
function End-Stage([string]$terminal, [bool]$here, [datetime]$since) { [void]$script:ended.Add($terminal); return @{ text = 'ended'; killed = $true } }
function Save-StageWork([int]$i, [string]$role, [string]$agent, [string]$why, [datetime]$since, $porc0) {
  [void]$script:saved.Add("$i $role"); return @{ hash = 'abc1234'; note = 'its unfinished work is committed as abc1234'; paths = @() }
}
# No test sleeps; a loop that would wait for ever fails with where it was.
function Start-Sleep {
  $script:sleeps++
  if ($script:sleeps -gt 500) { throw "LOOP: $((Get-PSCallStack | Select-Object -Skip 1 -First 5 | ForEach-Object { "$($_.FunctionName):$($_.ScriptLineNumber)" }) -join ' < ')" }
}
function Write-ResumeSequence([string]$sequence) { [void]$script:sequences.Add($sequence) }
function Test-ShuttingDown { return [bool]$script:shuttingDown }
# The real one ends the process; here the run ends the same way and throws.
function Exit-Unrestorable([string]$reason) { $script:unrestorable = $reason; Stop-UnrestorableRun $reason; throw 'UNRESTORABLE' }
function Show-Summary { }
function Complete-RunReport([string]$stopped = '', [string]$errorText = '') { [void]$script:reports.Add("$stopped|$errorText") }
function Close-RunTabs { }
function Complete-RunEnd { }   # T-051: the one end step (Close-RunTabs is called only from it)
function Close-OwnRelayTab { }

# ---------- recording ----------
function Short-Text([string]$s) { return $s.Replace($tmp, '<tmp>').Replace($root, '<root>') }
function Run-Stage {
  $st = $args[0]
  $second = ''
  if ($st.PSObject.Properties['Second'] -and $st.Second) { $second = ' (second)' }
  [void]$script:calls.Add((Short-Text "STAGE $($st.Role)/$($st.Agent)$second | label $($args[1]) | next $($args[2]) | context $($args[3]) | round $($script:round)"))
  Invoke-RealStage @args
}
function Run-Pass {
  [void]$script:calls.Add((Short-Text "PASS $((@($args[0]) | ForEach-Object { $_.Role }) -join ',') | label $($args[1]) | context $($args[2])"))
  Invoke-RealPass @args
}

# ---------- the team and one run's state ----------
function Role($role, $kind, $agent, $effort, [bool]$once, [bool]$judge) {
  return [pscustomobject]@{ role = $role; kind = $kind; agent = $agent; effort = $effort; once = $once; judge = $judge; caps = @{}; job = '' }
}
$script:codingRoles = @((Role 'planner' 'plan' 'claude' 'high' $true $false), (Role 'executor' 'build' 'claude' 'high' $false $false),
                        (Role 'tester' 'check' 'claude' 'medium' $false $false), (Role 'reviewer' 'judge' 'claude' 'high' $false $true))
function Stages-Of([string[]]$roles) { return @($roles | ForEach-Object { [pscustomobject]@{ Role = $_; Agent = 'claude' } }) }
function New-Case([string]$quality = 'high', [int]$rounds = 2) {
  $script:Team = 'coding'; $script:teamRoles = $script:codingRoles; $script:judgeRole = 'reviewer'; $script:jobOf = @{}; $script:runCtx = $null
  $script:first = Stages-Of @('planner', 'executor', 'tester', 'reviewer')
  $script:loopStages = Stages-Of @('executor', 'tester', 'reviewer')
  $script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{ planner = 'high'; executor = 'high'; tester = 'medium'; reviewer = 'high' }
  $script:Effort = 'recommended'; $script:RunProfile = ''; $script:Quality = $quality
  $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
  $script:overrides = [ordered]@{}; $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
  $script:currentTask = ''; $script:selNoFree = $false; $script:teamModels = $null; $script:teamQuality = @()
  $script:tuning = $null; $script:tuningAt = [datetime]::MinValue; $script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue
  $script:defaults = $null; $script:sel = $selFixture | ConvertFrom-Json
  Remove-Item $relayDir -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item (Join-Path $Folder '.ai\tasks\*') -Force -ErrorAction SilentlyContinue
  Remove-Item (Join-Path $script:usageDir '*') -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory $relayDir -Force | Out-Null
  $script:MaxRounds = $rounds; $script:Tasks = ''; $script:Overnight = $false; $script:untilAt = [datetime]::MaxValue
  $script:n = 0; $script:relayStart = Get-Date; $script:round = 0; $script:verdict = $null; $script:jobRounds = 0
  $script:history = New-Object System.Collections.ArrayList; $script:queueList = New-Object System.Collections.ArrayList
  $script:qualityRun = ''; $script:qualityNext = ''; $script:carryNote = ''; $script:usageAt = Get-Date
  $script:needsYou = [ordered]@{}; $script:needsYouTold = @{}; $script:openHandoffs = $null; $script:queuePlanning = $false
  $script:marks = @{}; $script:planQueue = $null; $script:onStage = $null
  $script:calls = New-Object System.Collections.ArrayList; $script:notices = New-Object System.Collections.ArrayList
  $script:killAt = 0; $script:killMode = ''; $script:killNow = $false; $script:pendingMark = [ordered]@{}; $script:polls = 0
  $script:launches = @(); $script:termState = 'live'; $script:termStates = @{}; $script:shuttingDown = $false; $script:sleeps = 0
  $script:ended = New-Object System.Collections.ArrayList; $script:saved = New-Object System.Collections.ArrayList
  $script:sequences = New-Object System.Collections.ArrayList; $script:reports = New-Object System.Collections.ArrayList
  $script:agentLaunches = @(); $script:messages = @{}; $script:unrestorable = ''; $script:fatal = ''
  Clear-RunState
}
# Everything a new relay process starts without.
function Clear-RunState {
  $script:resuming = $null; $script:cursor = $null; $script:cursorPhase = 'single'; $script:stageCtx = $null; $script:judgeDone = $null
  $script:checkpointOn = $false; $script:runId = ''; $script:runEnded = $false; $script:keepResume = $false; $script:checkpointBody = ''
  $script:jobDone = $false; $script:n = 0; Reset-JobSel; $script:resumeCp = $null; $script:resumeFail = ''; $script:resumeJob = $null
  $script:resumeRecorded = $false; $script:resumes = $null; $script:resumeCycle = 0; $script:adopted = $null; $script:queueStarted = @()
  $script:allTasks = New-Object System.Collections.ArrayList; $script:askNotApproved = ''; $script:awaitingApproval = ''; $script:queueStopped = ''
  $script:stageTerms = @{}; $script:sentTo = @{}; $script:goalText = 'test goal'; $script:firstGoal = 'test goal'; $script:cycle = 1
  $script:nightBranch = ''; $script:nightBase = ''; $script:nightStart = $null; $script:pendingBranch = $false; $script:spaceId = 's1'
  $script:reportStart = $null; $script:reportDone = $true; $script:runArgs = $null; $script:resumeToken = ''; $script:resumeRegistered = $false
  if ($script:history) { $script:history.Clear() }
  if ($script:queueList) { $script:queueList.Clear() }
}
$runLock = Join-Path $relayDir 'run.lock'
# As ai-relay.ps1 does just before its main block: from here on the run is saved.
function Start-Saved {
  $script:runId = 'run1'; $script:runArgs = [ordered]@{ Folder = $Folder; Goal = 'test goal' }; $script:checkpointOn = $true
  Save-RunCheckpoint
}
# A new relay process for the same run: fresh state, then what ai-relay.ps1 does with -ResumeFrom.
function Resume-Run {
  $keep = @{ marks = $script:marks; planQueue = $script:planQueue; last = $script:lastMark; max = $script:MaxRounds; overnight = $script:Overnight }
  Clear-RunState
  $script:n = 0; $script:round = 0; $script:verdict = $null; $script:jobRounds = 0
  $script:needsYou = [ordered]@{}; $script:needsYouTold = @{}; $script:openHandoffs = $null; $script:overrides = [ordered]@{}
  $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }; $script:currentTask = ''; $script:qualityNext = ''; $script:carryNote = ''
  Read-ResumeState (Join-Path $relayDir 'run.json')
  Restore-RunState
  if ($script:resumeFail) { throw "UNRESTORABLE $($script:resumeFail)" }
  $script:runId = [string]$script:resumeCp.runId
  # The adopted stage's agent finishes while the resumed relay waits for it.
  if ($script:stageCtx -and $keep.last) { $script:pendingMark["$($script:stageCtx.n)"] = $keep.last }
  elseif ($script:stageCtx) { $script:pendingMark["$($script:stageCtx.n)"] = '' }
  $script:checkpointOn = $true; Save-RunCheckpoint
  Confirm-ResumeRecorded
}
# End state of a run as the golden holds it.
function Outcome($recorded) { return @($recorded | Where-Object { $_ -match '^(ROW|QUEUE|END) ' }) }
function Task-File([string]$id, [string[]]$header = @(), [string]$status = 'planned') {
  $p = Join-Path $Folder ".ai\tasks\$id.md"
  [IO.File]::WriteAllText($p, "# $id thing - status: $status`r`n$($header -join "`r`n")`r`n`r`n## Goal`r`nx`r`n")
  # Find-RunTask takes the newest task file written since relayStart. Windows stamps a file from its coarse clock tick
  # (about 15 ms), while Get-Date under PowerShell 7 reads a precise clock: a file written right after New-Case could
  # carry a time before relayStart (no task found), and two files written in one tick tie (either one picked). Stamp the
  # file with the precise time, after every other task file, as a planner writing them seconds apart would (T-056).
  $at = Get-Date
  $newest = @(Get-ChildItem (Join-Path $Folder '.ai\tasks') -Filter 'T-*.md' -File | Where-Object { $_.Name -ne "$id.md" } |
              ForEach-Object { $_.LastWriteTime } | Sort-Object -Descending | Select-Object -First 1)
  if ($newest.Count -and $at -le $newest[0]) { $at = $newest[0].AddMilliseconds(1) }
  [IO.File]::SetLastWriteTime($p, $at)
}
$HereTerminal = ''; $HereAgent = ''; $goalText = 'test goal'; $name = 'proj'; $Team = 'coding'
$AskEachRound = $false; $NoRulesCheck = $false; $TimeoutMin = 60; $PauseOnUnapproved = $false
$risky = 'Labels: kind=logic, size=L, risk=high'
$twoJudges = 'Relay: reviewer=claude:opus@high|claude:sonnet@high'

function Rows { return @($script:history | ForEach-Object { "$($_.n) $($_.role) task=$($_.task) round=$($_.round) [$($_.label)] $($_.state) $($_.verdict) $($_.agent):$($_.model)@$($_.effort) $($_.quality)$(if ($_.secondOpinion) { ' second' })" }) }
function Queue-Rows { return @($script:queueList | ForEach-Object { "$($_.id) $($_.state) $($_.verdict) rounds=$($_.rounds)" }) }
function Recorded {
  return @(@($script:calls) + @(Rows | ForEach-Object { "ROW $_" }) + @(Queue-Rows | ForEach-Object { "QUEUE $_" }) +
           @("END verdict=$($script:verdict) jobRounds=$($script:jobRounds)") | ForEach-Object { [string]$_ })
}

# ---------- the golden: runs that are never interrupted ----------
$script:golden = [ordered]@{}

$scenarios = [ordered]@{
  # A single run (no queue): first pass, one fix round.
  'single' = @{
    setup = {
      New-Case 'high' 2
      Task-File 'T-001'
      $script:marks = @{ '|tester/0' = 'PASS'; '|reviewer/0' = 'CHANGES_REQUESTED'; '|tester/1' = 'PASS'; '|reviewer/1' = 'APPROVED' }
    }
    run = { Run-Job $script:first $script:loopStages '' '' }
  }
  # A single run at Max on a risky task: refiner, second opinion that asks for changes, then both approve.
  'single-second' = @{
    setup = {
      New-Case 'max' 2
      Task-File 'T-001' @($risky, $twoJudges)
      $script:marks = @{ '|tester/0' = 'PASS'; '|reviewer/0' = 'APPROVED'; '|reviewer/0/2' = 'CHANGES_REQUESTED'; '|tester/1' = 'PASS'; '|reviewer/1' = 'APPROVED'; '|reviewer/1/2' = 'APPROVED' }
    }
    run = { Run-Job $script:first $script:loopStages '' '' }
  }
  # A queue the planner writes: three tasks, one fix round on the second, a second opinion on the third.
  'queue' = @{
    setup = {
      New-Case '' 2
      $script:Overnight = $true; $script:untilAt = (Get-Date).AddHours(5)
      Task-File 'T-001'
      Task-File 'T-002' @('Labels: kind=logic, size=M, risk=medium')
      Task-File 'T-003' @('Quality: max', $risky, $twoJudges)
      $script:planQueue = @('T-001', 'T-002', 'T-003')
      $script:marks = @{ 'T-001|reviewer/0' = 'APPROVED'; 'T-002|reviewer/0' = 'CHANGES_REQUESTED'; 'T-002|reviewer/1' = 'APPROVED'
                         'T-003|reviewer/0' = 'APPROVED'; 'T-003|reviewer/0/2' = 'APPROVED' }
    }
    run = { Run-Queue }
  }
}
$script:launchesOf = @{}
foreach ($sc in $scenarios.Keys) {
  & $scenarios[$sc].setup
  $null = (& $scenarios[$sc].run 6>&1 | Out-String)
  $script:golden[$sc] = Recorded
  $script:launchesOf[$sc] = @($script:launches) -join ', '
}

# The command line of an agent-started relay's own tab (D-005): Get-RelaunchArgv (T-051 moved it out of ai-relay.ps1's
# top-level block; the golden below was recorded before and must not change).
function Get-Relaunch([hashtable]$v) {
  return (& {
    $Folder = 'C:\p x'; $Goal = ''; $MaxRounds = 3; $TimeoutMin = 60; $Team = 'coding'; $Stages = ''; $Loop = ''; $Effort = ''; $Model = ''
    $RunProfile = ''; $Quality = ''; $Queue = $false; $PauseOnUnapproved = $false; $KeepPermissions = $false; $SkipPermissions = $false
    $Overnight = $false; $Until = ''; $MaxCycles = -1; $Tasks = ''; $AskEachRound = $false; $NoRulesCheck = $false; $HereTerminal = ''; $HereAgent = ''
    $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runEffortBound = $false; $script:runModelBound = $false
    foreach ($k in $v.Keys) { if ($k -like 'run*Bound') { Set-Variable -Scope Script -Name $k -Value $v[$k] } else { Set-Variable -Name $k -Value $v[$k] } }
    $relArgs = Get-RelaunchArgv 'ps.exe' 'ai-relay.ps1'
    ($relArgs | ForEach-Object { "<$_>" }) -join ' '
  })
}
$script:golden['relaunch'] = @(
  (Get-Relaunch @{ Goal = 'fix "the" bug' })
  (Get-Relaunch @{ Goal = 'g'; Stages = 'tester=claude'; Loop = ''; Effort = ''; Model = ''; runStagesBound = $true; runLoopBound = $true
                   runEffortBound = $true; runModelBound = $true; RunProfile = 'full-app'; Quality = 'max'; Queue = $true; PauseOnUnapproved = $true
                   KeepPermissions = $true; SkipPermissions = $true; Overnight = $true; Until = '08:00'; MaxCycles = 0; Tasks = 'T-1, T-2'
                   AskEachRound = $true; NoRulesCheck = $true; HereTerminal = 't9'; HereAgent = 'claude'; MaxRounds = 0; TimeoutMin = 90; Team = 'video' })
)

if ($RecordGolden) {
  New-Item -ItemType Directory -Path $fixtures -Force | Out-Null
  [IO.File]::WriteAllText($goldenFile, ($script:golden | ConvertTo-Json -Depth 4))
  Write-Host "Golden written: $goldenFile"
  foreach ($k in $script:golden.Keys) { Write-Host "== $k"; $script:golden[$k] | ForEach-Object { Write-Host "  $_" } }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  exit 0
}

Write-Host "`nRuns never interrupted do what they did before T-045 (golden)" -ForegroundColor Cyan
$want = [IO.File]::ReadAllText($goldenFile) | ConvertFrom-Json
foreach ($k in $script:golden.Keys) {
  Check "golden: $k" (@($script:golden[$k]) -join "`n") (@($want.$k) -join "`n")
}

# ---------- stopped at every stage, resumed, same end ----------
# Plan item 2: the kill covers every cursor position these runs have (planning pass, refiner, main and second-opinion
# slots, fix rounds, each queue task). 'running' = the stage's agent still works; 'after' = its result was just read;
# 'select' = the relay waited for quota before the stage had a terminal.
function Stop-AndResume([string]$sc, [string]$mode, [int]$k) {
  & $scenarios[$sc].setup
  $script:killAt = $k; $script:killMode = $mode
  Start-Saved
  $killed = $false
  try { $null = (& $scenarios[$sc].run 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw }; $killed = $true }
  if (-not $killed) { return 'the run was never stopped' }
  $null = (Resume-Run 6>&1 | Out-String)
  $null = (& $scenarios[$sc].run 6>&1 | Out-String)
  return ''
}
Write-Host "`nStopped at every stage and resumed: the run ends as if it had never stopped" -ForegroundColor Cyan
foreach ($sc in $scenarios.Keys) {
  if ($env:RUNRESUME_QUICK) { Write-Host '  (skipped: RUNRESUME_QUICK is set)' -ForegroundColor Yellow; break }
  $want = (Outcome $script:golden[$sc]) -join "`n"
  $total = @($script:golden[$sc] | Where-Object { $_ -like 'ROW *' }).Count
  foreach ($mode in @('running', 'after', 'select')) {
    $bad = @()
    # (The queue takes about 5 s a case: the quota-wait kill at every third stage unless RUNRESUME_FULL is set.)
    $step = $(if ($sc -eq 'queue' -and $mode -eq 'select' -and -not $env:RUNRESUME_FULL) { 3 } else { 1 })
    for ($k = 1; $k -le $total; $k += $step) {
      try {
        $why = Stop-AndResume $sc $mode $k
        $got = (Outcome (Recorded)) -join "`n"
        if (-not $why -and $got -cne $want) {
          $why = (Compare-Object @($want -split "`n") @($got -split "`n") | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }) -join ' // '
        }
        if (-not $why -and (@($script:launches) -join ', ') -cne $script:launchesOf[$sc]) { $why = "launches: $(@($script:launches) -join ', ')" }
      } catch { $why = "$($_.Exception.Message) at $($_.InvocationInfo.ScriptName | Split-Path -Leaf):$($_.InvocationInfo.ScriptLineNumber)" }
      if ($why) { $bad += "stage $k`: $why" }
    }
    Check "$sc, stopped '$mode' at $(if ($step -eq 1) { 'each' } else { 'every third' }) of its $total stages" ($bad -join "`n") ''
  }
}

# ---------- helpers for the cases below ----------
# A single run stopped while stage $k's agent works.
function Stop-Single([int]$k = 3) {
  & $scenarios['single'].setup
  $script:killAt = $k; $script:killMode = 'running'
  Start-Saved
  try { $null = (& $scenarios['single'].run 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
}
function Read-Run { return [IO.File]::ReadAllText((Join-Path $relayDir 'run.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json }
function Write-Run($cp) { [IO.File]::WriteAllText((Join-Path $relayDir 'run.json'), (ConvertTo-Json -InputObject $cp -Compress -Depth 10)) }
function Read-Status { return [IO.File]::ReadAllText((Join-Path $relayDir 'status.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json }
# Resume and run on; '' or what ended it.
function Resume-Single {
  try { $null = (Resume-Run 6>&1 | Out-String); $null = (& $scenarios['single'].run 6>&1 | Out-String); return '' }
  catch { return "$($_.Exception.Message)" }
}

# ---------- the checkpoint, written and read back (plan 1) ----------
Write-Host "`nrun.json: what was saved comes back as the shapes the relay works with" -ForegroundColor Cyan
& $scenarios['single'].setup
$script:killAt = 3; $script:killMode = 'running'
Start-Saved
$script:resumeToken = 'fake-token-must-never-be-saved'
$script:overrides['tester'] = @{ chain = @(@{ agent = 'codex'; model = 'sol'; effort = 'high' }); scope = 'run' }
$script:spend = @{ all = 1.5; openrouter = 0.25; tokens = [int64]5000000000 }
$script:needsYou['T-009'] = [ordered]@{ task = 'T-009'; why = 'a key' }
$script:needsYouTold['T-009'] = $true
$script:openHandoffs = [ordered]@{ 'H-001' = 'no To: line' }
$script:sentTo = @{ 't3' = 2 }
$script:stageTerms = @{ 't9' = @{ stage = 9; born = [int64]1795543200123; labelled = $true } }
$script:qualityRun = 'max'; $script:nightBranch = 'relay/overnight-x'; $script:nightBase = 'abc'
try { $null = (& $scenarios['single'].run 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
$raw = [IO.File]::ReadAllText((Join-Path $relayDir 'run.json'))
Check 'the tab token is not in run.json' $raw.Contains('fake-token') 'False'
Check 'no byte-order mark' ([IO.File]::ReadAllBytes((Join-Path $relayDir 'run.json'))[0]) 123
Check 'no half-written second file stays' (Test-Path (Join-Path $relayDir 'run.json.tmp')) 'False'
$savedAt = (Get-Item (Join-Path $relayDir 'run.json')).LastWriteTimeUtc.Ticks
Save-RunCheckpoint
Check 'written only when something changed' ((Get-Item (Join-Path $relayDir 'run.json')).LastWriteTimeUtc.Ticks) $savedAt
Clear-RunState
$script:needsYou = $null; $script:needsYouTold = $null; $script:openHandoffs = $null; $script:overrides = $null; $script:spend = $null
Read-ResumeState (Join-Path $relayDir 'run.json')
Restore-RunState
Check 'a stage record is an ordered hashtable again' @($script:history | Where-Object { $_ -isnot [System.Collections.Specialized.OrderedDictionary] }).Count 0
$h = $script:history[0]; $h.addedLater = 'yes'
Check '... and takes a new key' $h.addedLater 'yes'
Check '... its lists stay lists, empty ones empty' "$($h.switches -is [array])|$(@($h.switches).Count)|$(@($h.cleaned).Count)" 'True|0|0'
Check '... its start is a string, as before' ($h.started -is [string]) 'True'
Check 'switch override' "$($script:overrides['tester'].scope)|$(@($script:overrides['tester'].chain).Count)|$($script:overrides['tester'].chain[0].agent):$($script:overrides['tester'].chain[0].model)" 'run|1|codex:sol'
Check 'spend, tokens past 32 bits' "$($script:spend.all)|$($script:spend.openrouter)|$($script:spend.tokens)" '1.5|0.25|5000000000'
Check 'what waits for you' "$($script:needsYou['T-009'].why)|$($script:needsYouTold['T-009'])|$($script:openHandoffs['H-001'])" 'a key|True|no To: line'
Check 'messages sent and terminals made' "$($script:sentTo['t3'])|$($script:stageTerms['t9'].born)|$($script:stageTerms['t9'].stage)" '2|1795543200123|9'
Check 'quality, night branch, base' "$($script:qualityRun)|$($script:nightBranch)|$($script:nightBase)" 'max|relay/overnight-x|abc'
# (The 'max' override above adds a refiner as stage 2, so stage 3 is the executor here.)
Check 'the stage number and the running stage' "$($script:n)|$($script:stageCtx.n)|$($script:stageCtx.role)|$($script:stageCtx.terminal)" '3|3|executor|t3'
Check 'the cursor' "$($script:cursor.phase)|$($script:cursor.k)|$($script:cursor.role)|$($script:cursor.slot)|$($script:cursor.done)|$($script:cursor.round)" 'single|1|executor|main|False|0'
$one = ConvertTo-HistoryEntry ('{"switches":["a"],"cleaned":null,"chainAgents":["claude"]}' | ConvertFrom-Json)
Check 'one entry stays an array, a null becomes none' "$($one.switches -is [array])|$(@($one.switches).Count)|$(@($one.cleaned).Count)|$($one.chainAgents -is [array])" 'True|1|0|True'
$d = [datetime]'2026-12-06T01:02:03'
Check 'dates: a string or a DateTime (PowerShell 7) both parse' "$((ConvertTo-RunDate $d.ToString('o')).ToString('s'))|$((ConvertTo-RunDate $d).ToString('s'))|$($null -eq (ConvertTo-RunDate ''))|$($null -eq (ConvertTo-RunDate 'x'))" '2026-12-06T01:02:03|2026-12-06T01:02:03|True|True'
$sel = ConvertTo-SelHash ('{"agent":"claude","info":null,"chainAgents":["claude"]}' | ConvertFrom-Json)
Check 'a selection can be cloned again' "$($sel.Clone().agent)|$(@($sel.info).Count)" 'claude|0'

# ---------- the stage that was running (plan 3) ----------
Write-Host "`nThe stage that was running: waited for, restarted once, or moved on" -ForegroundColor Cyan
Stop-Single 3
$why = Resume-Single
Check 'live: no new terminal, the run goes on' "$why|$($script:history[2].state)|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$($script:saved.Count)" '|done|1|0'
Check '... and it says it waited' "$($script:resumes[0].stage) $($script:resumes[0].how)" '3 waited'
Check '... one notice, an info one' "$(@($script:notices | Where-Object { $_ -match 'relay resumed' }).Count)|$(@($script:notices | Where-Object { $_ -match 'needs-you' }).Count)" '1|0'

Stop-Single 3
[IO.File]::WriteAllText((Join-Path $relayDir 'stage-3.done'), "claude-cli/test`nPASS`n")
$script:lastMark = $null; $script:termState = 'gone'
$why = Resume-Single
Check 'finished while the relay was away: moved on, no terminal made for it' "$why|$($script:history[2].state)|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$($script:resumes[0].how)" '|done|1|moved on'

foreach ($state in @('gone', 'bare')) {
  Stop-Single 3
  $script:lastMark = $null; $script:termState = $state
  $why = Resume-Single
  Check "$state and not done: stage 3 is started once more" "$why|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$(@($script:history | Where-Object { $_.n -eq 3 }).Count)|$($script:history[2].terminal)|$($script:history[2].state)" '|2|1|t3.2|done'
  Check "$state`: its work was saved first, the new agent is told, the record says so" "$(@($script:saved) -join ',')|$($script:messages['3'] -match '^Note: stage 3 \(tester, claude\) stopped when the PC or Herdr restarted')|$([bool](@($script:history[2].switches) -match 'restarted after the relay came back'))" '3 tester|True|True'
  Check "$state`: said as restarted; the shell's terminal ended" "$($script:resumes[0].how)|$($script:ended -contains 't3')" "restarted|$($state -eq 'bare')"
}
Check 'the restarted stage has that note in its task file' ([IO.File]::ReadAllText((Join-Path $relayDir 'stage-3.task.txt')) -match 'stage 3 \(tester, claude\) stopped when the PC or Herdr restarted') 'True'

# Stopped again, and the restarted stage's terminal is gone too: that is the end.
Stop-Single 3
$script:lastMark = $null; $script:termState = 'gone'
$script:killAt = 3; $script:killMode = 'running'
$firstEnd = Resume-Single
$script:killAt = 0
$script:lastMark = $null; $script:termState = 'gone'
$why = Resume-Single
Check 'a second restart: the run ends' "$firstEnd|$why" 'KILLED|UNRESTORABLE'
Check '... with the reason' $script:unrestorable 'stage 3 was already restarted once after the relay came back, and its terminal is gone again'
Check '... status stopped, one needs-you notice' "$((Read-Status).state)|$(@($script:notices | Where-Object { $_ -match 'needs-you .*run\|resume-failed' }).Count)" 'stopped|1'
Check '... and run.json says ended' (Read-Run).ended 'True'

Stop-Single 3
$cp = Read-Run; $cp.stage.here = $true; $cp.stage.terminal = 't99'; Write-Run $cp
$script:lastMark = $null; $script:termState = 'gone'
$why = Resume-Single
Check "your own session is gone: the run ends, nothing is ended or launched" "$why|$($script:ended.Count)|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)" 'UNRESTORABLE|0|1'

Stop-Single 3
$cp = Read-Run; $cp.stageTerms = [pscustomobject]@{ t3 = [pscustomobject]@{ stage = 3; born = 111; labelled = $true } }; $cp.stage.born = 111; Write-Run $cp
$real = ${function:Get-TerminalAnswer}
function Get-TerminalAnswer([string]$terminal) { return @{ Code = 0; Out = '{"state":"live","pid":100,"created_ms":222,"foreground":{"pid":200}}'; Err = '' } }
$script:lastMark = $null
$why = Resume-Single
Check 'the id belongs to another terminal now: it is left alone and the stage starts again' "$why|$($script:ended -contains 't3')|$($script:history[2].terminal)" '|False|t3.2'
Set-Item function:Get-TerminalAnswer $real

# ---------- queue position, fix round, overnight cycle and branch (plan 2, criterion 3) ----------
Write-Host "`nQueue position, rounds, cycle and branch stay" -ForegroundColor Cyan
function Four-Tasks {
  New-Case '' 1
  $script:Overnight = $true; $script:untilAt = (Get-Date).AddHours(5)
  foreach ($id in @('T-001', 'T-002', 'T-004')) { Task-File $id }
  Task-File 'T-003' @('Blocked: add the key') 'blocked'
  $script:planQueue = @('T-001', 'T-002', 'T-003', 'T-004')
  $script:marks = @{ 'T-001|reviewer/0' = 'APPROVED'; 'T-002|reviewer/0' = 'CHANGES_REQUESTED'; 'T-002|reviewer/1' = 'CHANGES_REQUESTED'; 'T-004|reviewer/0' = 'APPROVED' }
}
Four-Tasks
$null = (Run-Queue 6>&1 | Out-String)
$wantRows = Queue-Rows; $wantLaunches = @($script:launches) -join ', '
# Stopped at T-004's second stage.
$at = 1 + [array]::IndexOf(@($script:history | ForEach-Object { "$($_.task) $($_.role)" }), 'T-004 tester')
Four-Tasks
$script:killAt = $at; $script:killMode = 'running'
$script:nightBranch = 'relay/overnight-x'; $script:nightBase = 'abc123'
function Git-Out([string[]]$gitArgs) { if ($gitArgs -contains '--abbrev-ref') { return $script:branchNow }; return '' }
$script:branchNow = 'relay/overnight-x'
Start-Saved
try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
$cp = Read-Run
Check 'saved: the tasks before' (@($cp.queue | ForEach-Object { "$($_.id) $($_.state) $($_.rounds)" }) -join ', ') 'T-001 done 0, T-002 not approved 1, T-003 blocked 0, T-004 running 0'
Check 'saved: phase, task, round, cycle, branch' "$($cp.cursor.phase)|$($cp.cursor.task)|$($cp.cursor.round)|$($cp.cycle)|$($cp.night.branch)|$($cp.night.base)" 'task|T-004|0|1|relay/overnight-x|abc123'
$null = (Resume-Run 6>&1 | Out-String)
$null = (Run-Queue 6>&1 | Out-String)
Check 'resumed: the queue ends as without the stop' (@(Queue-Rows) -join ', ') (@($wantRows) -join ', ')
Check '... no earlier task ran again' (@($script:launches) -join ', ') $wantLaunches
Check '... same night branch and base' "$($script:nightBranch)|$($script:nightBase)" 'relay/overnight-x|abc123'
Check '... the planner did not plan again, queue.txt kept' "$(@($script:launches | Where-Object { $_ -like '* planner' }).Count)|$(Test-Path (Join-Path $relayDir 'queue.txt'))" '1|True'

# T-051: a night branch still to be made, and whether failing to make it stops the run, come back with the run.
& $scenarios['single'].setup
$script:nightBranch = 'relay/overnight-p'; $script:nightBase = 'abc123'
$script:pendingBranch = $true; $script:pendingBranchStrict = $true; $script:nightBranchReused = $false
Start-Saved
$cp = Read-Run
Check 'saved: the night branch is still to be made, strictly' "$($cp.night.pendingBranch)|$($cp.night.pendingBranchStrict)|$($cp.night.branchReused)" 'True|True|False'
Clear-RunState; $script:pendingBranch = $false; $script:nightBranch = ''; $script:pendingBranchStrict = $false; $script:nightBranchReused = $true
Read-ResumeState (Join-Path $relayDir 'run.json'); Restore-RunState
Check '... resumed: still to be made, strict, not reused' "$($script:pendingBranch)|$($script:pendingBranchStrict)|$($script:nightBranchReused)|$($script:nightBranch)" 'True|True|False|relay/overnight-p'
$script:pendingBranch = $true; $script:pendingBranchStrict = $false; $script:nightBranchReused = $true
Start-Saved
$cp = Read-Run
Clear-RunState; $script:pendingBranch = $false; $script:nightBranch = ''; $script:pendingBranchStrict = $true
Read-ResumeState (Join-Path $relayDir 'run.json'); Restore-RunState
Check '... a Make overnight run (not strict, reused branch) comes back as it was' "$($cp.night.pendingBranchStrict)|$($script:pendingBranchStrict)|$($script:nightBranchReused)" 'False|False|True'
# An older run.json has neither flag: not strict, as before.
$cp = Read-Run; $cp.night.PSObject.Properties.Remove('pendingBranchStrict'); $cp.night.PSObject.Properties.Remove('branchReused'); Write-Run $cp
Clear-RunState; $script:pendingBranch = $false; $script:nightBranch = ''; $script:pendingBranchStrict = $true; $script:nightBranchReused = $true
Read-ResumeState (Join-Path $relayDir 'run.json'); Restore-RunState
Check '... a run.json from before T-051 (no flags): not strict, not reused' "$($script:pendingBranchStrict)|$($script:nightBranchReused)" 'False|False'
$script:pendingBranch = $false; $script:pendingBranchStrict = $false; $script:nightBranchReused = $false; $script:nightBranch = ''; $script:nightBase = ''
# T-057: "run it anyway" and the team notices already sent come back with the run.
& $scenarios['single'].setup
$script:teamCheckAccepted = @('video'); $script:teamCheckTold = @{ marketing = $true }
Start-Saved
$cp = Read-Run
Check 'saved: the team accepted anyway and the team told about' "$(@($cp.teamCheckAccepted) -join ',')|$(@($cp.teamCheckTold) -join ',')" 'video|marketing'
Clear-RunState; $script:teamCheckAccepted = @(); $script:teamCheckTold = @{}
Read-ResumeState (Join-Path $relayDir 'run.json'); Restore-RunState
Check '... resumed with both' "$(@($script:teamCheckAccepted) -join ',')|$(@($script:teamCheckTold.Keys) -join ',')" 'video|marketing'
$cp = Read-Run; $cp.PSObject.Properties.Remove('teamCheckAccepted'); $cp.PSObject.Properties.Remove('teamCheckTold'); Write-Run $cp
Clear-RunState; $script:teamCheckAccepted = @('stale')
Read-ResumeState (Join-Path $relayDir 'run.json'); Restore-RunState
Check '... a run.json from before T-057: neither' "$(@($script:teamCheckAccepted).Count)|$($script:teamCheckTold.Count)" '0|0'
$script:teamCheckAccepted = @(); $script:teamCheckTold = @{}

# A fix round: resumed in round 1, it stays round 1 and the next question is round 2's.
& $scenarios['single'].setup
$script:killAt = 6; $script:killMode = 'running'
Start-Saved
try { $null = (& $scenarios['single'].run 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
$cp = Read-Run
Check 'saved in fix round 1' "$($cp.cursor.round)|$($cp.jobRounds)|$($cp.cursor.role)" '1|1|tester'
$null = Resume-Single
Check '... resumed it finishes in round 1' "$($script:jobRounds)|$($script:verdict)" '1|APPROVED'

# Stopped while it waited for your answer: the question comes again, no stage runs again.
function Read-Choice([string]$prompt, [string]$def, [string]$key = '', [string]$title = '') {
  $script:asked += $key
  if ($script:killAsk -eq $key) { $script:killAsk = ''; throw 'KILLED' }
  return $def
}
function Day-Queue {
  New-Case '' 1
  Task-File 'T-001'; Task-File 'T-002'
  $script:planQueue = @('T-001', 'T-002')
  $script:marks = @{ 'T-001|reviewer/0' = 'CHANGES_REQUESTED'; 'T-001|reviewer/1' = 'CHANGES_REQUESTED'; 'T-002|reviewer/0' = 'APPROVED' }
  $script:asked = @(); $script:killAsk = ''
}
foreach ($case in @('queue|approve', 'T-001|not-approved')) {
  Day-Queue
  $null = (Run-Queue 6>&1 | Out-String)
  $wantRows = @(Queue-Rows) -join ', '; $wantLaunches = @($script:launches) -join ', '; $wantAsked = @($script:asked)
  Day-Queue
  $script:killAsk = $case
  Start-Saved
  try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
  $script:asked = @()
  $null = (Resume-Run 6>&1 | Out-String)
  $null = (Run-Queue 6>&1 | Out-String)
  Check "stopped at '$case': asked again, the same end" "$($script:asked -contains $case)|$(@(Queue-Rows) -join ', ')" "True|$wantRows"
  Check "... no stage ran twice" (@($script:launches) -join ', ') $wantLaunches
}
# The approval hold (-PauseOnUnapproved): it holds again, and Resume still needs the approval in the task file.
Day-Queue
$PauseOnUnapproved = $true; $script:PauseOnUnapproved = $true
$realWait = ${function:Enter-UserWait}
function Enter-UserWait([string]$key) { if ($key -eq 'T-001|approval') { throw 'KILLED' } }
Start-Saved
try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
Check 'saved while it waited for the approval' "$((Read-Run).awaitingApproval)|$(@((Read-Run).queue | ForEach-Object { $_.state }) -join ',')" 'T-001|not approved,pending'
$launched = @($script:launches).Count
$script:held = $false
function Enter-UserWait([string]$key) { if ($key -eq 'T-001|approval') { $script:held = $true; throw 'KILLED' } }
$null = (Resume-Run 6>&1 | Out-String)
try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
Check '... resumed: it holds again and starts nothing' "$($script:held)|$(@($script:launches).Count - $launched)" 'True|0'
Set-Item function:Enter-UserWait $realWait
$PauseOnUnapproved = $false; $script:PauseOnUnapproved = $false
Remove-Item $pauseFile -Force -ErrorAction SilentlyContinue

# Overnight, second cycle: the real main block.
$ast2 = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$mainAst = @($ast2.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.TryStatementAst] -and $_.Extent.Text -match 'Run-Queue' })[0]
$script:mainBlock = [scriptblock]::Create(($mainAst.Extent.Text -replace '(?m)^(\s*)exit 0\s*$', '$1return'))
function Night-Case {
  New-Case '' 1
  $script:Overnight = $true; $script:untilAt = (Get-Date).AddHours(5); $script:MaxCycles = 2; $script:Queue = $true
  Task-File 'T-001'; Task-File 'T-002'
  $script:planQueue = $null
  # Each cycle's planner writes that cycle's queue.
  $script:onStage = { param($n, $role, $key) if ($role -eq 'planner') { $script:planQueue = @($(if ([int]$script:cycle -ge 2) { 'T-002' } else { 'T-001' })) } }
  $script:marks = @{ 'T-001|reviewer/0' = 'APPROVED'; 'T-002|reviewer/0' = 'APPROVED' }
}
$Queue = $true
Night-Case
$script:cycle = 1
$null = (& $script:mainBlock 6>&1 | Out-String)
$wantLaunches = @($script:launches) -join ', '
$wantAll = @($script:allTasks | ForEach-Object { "$($_.id) $($_.state)" }) -join ', '
Check 'two cycles without a stop' $wantAll 'T-001 done, T-002 done'
$at = 1 + [array]::IndexOf(@($script:history | ForEach-Object { "$($_.task) $($_.role)" }), 'T-002 tester')
Night-Case
$script:killAt = $at; $script:killMode = 'running'
Start-Saved
try { $null = (& $script:mainBlock 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
Check 'saved in cycle 2' "$((Read-Run).cycle)|$(@((Read-Run).allTasks | ForEach-Object { $_.id }) -join ',')" '2|T-001'
$null = (Resume-Run 6>&1 | Out-String)
$null = (& $script:mainBlock 6>&1 | Out-String)
Check '... resumed: cycle 2, no third one' $script:cycle 2
Check '... the same tasks in the end' (@($script:allTasks | ForEach-Object { "$($_.id) $($_.state)" }) -join ', ') $wantAll
Check '... and no stage ran twice' (@($script:launches) -join ', ') $wantLaunches
$Queue = $false

# ---------- one relay per project (plan 5, criterion 4) ----------
Write-Host "`nOne relay per project" -ForegroundColor Cyan
Stop-Single 3
$lockPath = Join-Path $relayDir 'run.lock'
Close-RunLock
$holder = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "`$s = [IO.File]::Open('$lockPath', 'OpenOrCreate', 'ReadWrite', 'None'); [Threading.Thread]::Sleep(60000)"
try {
  $held = $false
  for ($i = 0; $i -lt 200 -and -not $held; $i++) {
    [Threading.Thread]::Sleep(100)
    try { $s = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None'); $s.Dispose() } catch { $held = $true }
  }
  Check 'a second process holds run.lock' $held 'True'
  $before = @(Get-ChildItem $relayDir | Sort-Object Name | Where-Object { $_.Name -ne 'run.lock' } | ForEach-Object { "$($_.Name) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" }) -join ';'
  # The real engine: -ResumeRun stops before anything is read, written or asked.
  $env0 = $env:OSC7577_TOKEN; Remove-Item Env:OSC7577_TOKEN -ErrorAction SilentlyContinue
  $out = (powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'ai-relay.ps1') -Folder $Folder -ResumeRun -RunId run1 | Out-String)
  $code = $LASTEXITCODE
  if ($env0) { $env:OSC7577_TOKEN = $env0 }
  $named = $out -match 'already running for this folder \(stage 3, '
  Check '-ResumeRun exits 0 and says who holds it' "$code|$named" '0|True'
  $after = @(Get-ChildItem $relayDir | Sort-Object Name | Where-Object { $_.Name -ne 'run.lock' } | ForEach-Object { "$($_.Name) $($_.Length) $($_.LastWriteTimeUtc.Ticks)" }) -join ';'
  Check '... and writes nothing' $after $before
} finally { try { $holder.Kill(); $holder.WaitForExit(5000) | Out-Null } catch {} }
# The stopped run's process is gone (in this test it was this process, still alive).
$st = Read-Status; $st.pid = 999999; [IO.File]::WriteAllText((Join-Path $relayDir 'status.json'), (ConvertTo-Json -InputObject $st -Compress -Depth 6))

$env0 = $env:OSC7577_TOKEN; Remove-Item Env:OSC7577_TOKEN -ErrorAction SilentlyContinue
$out = (powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'ai-relay.ps1') -Folder $Folder -ResumeRun -RunId another | Out-String)
Check 'the terminal of an earlier run: nothing is resumed' "$LASTEXITCODE|$($out -match 'belonged to an earlier run')" '0|True'
$cp = Read-Run; $cp.ended = $true; Write-Run $cp
$out = (powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'ai-relay.ps1') -Folder $Folder -ResumeRun -RunId run1 | Out-String)
Check 'a run that had ended: nothing is resumed' "$LASTEXITCODE|$($out -match 'had already ended')" '0|True'
if ($env0) { $env:OSC7577_TOKEN = $env0 }
Close-RunLock

Stop-Single 3
Close-RunLock
$go = Get-ResumeLaunch $Folder 'run1'
Check 'free and the same run: entered again with its options' "$($go.splat.Folder -eq $Folder)|$($go.splat.Goal)|$($go.splat.InHerdrTab)|$($go.splat.RunId)|$($go.splat.ResumeFrom -like '*run.json')" 'True|test goal|True|run1|True'
Close-RunLock

# Get-LiveRelay: the process, not only its number (D-064).
$me = Get-Process -Id $PID
$live = [ordered]@{ state = 'running'; updated = (Get-Date).ToString('o'); stage = 3; relayTerminal = 't1'; pid = $PID; pidStarted = $me.StartTime.ToString('o') }
[IO.File]::WriteAllText((Join-Path $relayDir 'status.json'), ($live | ConvertTo-Json))
Check 'a live relay: same process id, same start' ([bool](Get-LiveRelay $Folder)) 'True'
$live.pidStarted = $me.StartTime.AddHours(-30).ToString('o')
[IO.File]::WriteAllText((Join-Path $relayDir 'status.json'), ($live | ConvertTo-Json))
Check 'the id was given to another process: not live' ([bool](Get-LiveRelay $Folder)) 'False'
$live.Remove('pidStarted')
[IO.File]::WriteAllText((Join-Path $relayDir 'status.json'), ($live | ConvertTo-Json))
Check 'a status.json from before has no start time: as before' ([bool](Get-LiveRelay $Folder)) 'True'

# ---------- a run that can't be restored (plan 6, criterion 5) ----------
Write-Host "`nA run that can't be restored ends, once, with the reason" -ForegroundColor Cyan
foreach ($case in @('missing', 'corrupt', 'v99', 'branch', 'options')) {
  Stop-Single 3
  $runFile = Join-Path $relayDir 'run.json'
  $script:resumeToken = ''
  switch ($case) {
    'missing' { Remove-Item $runFile }
    'corrupt' { [IO.File]::WriteAllText($runFile, '{"v":1,"runId":') }
    'v99' { $cp = Read-Run; $cp.v = 99; Write-Run $cp }
    'branch' { $cp = Read-Run; $cp.args | Add-Member -NotePropertyName Overnight -NotePropertyValue $true -Force; $cp.night.branch = 'relay/overnight-x'; Write-Run $cp }
  }
  Clear-RunState
  $script:notices.Clear(); $script:reports.Clear(); $script:ended.Clear()
  $script:Overnight = ($case -eq 'branch'); $script:branchNow = 'main'
  Read-ResumeState $runFile
  if ($case -eq 'options') {
    $Stages = 'tester=nobody'; $Loop = ''; $Effort = 'recommended'; $Model = 'default'
    Test-ResumeOptions
    Check 'options that no longer pass: defaults stand in' "$($script:Stages -like 'planner=claude,*')|$($script:MaxRounds)" 'True|0'
    $script:MaxRounds = 2
  }
  Restore-RunState
  $reason = [string]$script:resumeFail
  Check "$case`: found" ([bool]$reason) 'True'
  $script:resumeToken = 'dummy-token-replace-me'
  Stop-UnrestorableRun $reason
  $status = Read-Status
  Check "$case`: status stopped with the reason" "$($status.state)|$([bool]($status.error -like "couldn't resume after the restart: *"))" 'stopped|True'
  Check "$case`: exactly one needs-you notice" "$($script:notices.Count)|$(@($script:notices | Where-Object { $_ -match 'needs-you .*run\|resume-failed' }).Count)" '1|1'
  Check "$case`: the report gets the reason" "$($script:reports.Count)|$($script:reports[0] -like '|couldn''t resume*')" '1|True'
  Check "$case`: the tab's resume command is cleared" "$(@($script:sequences | Where-Object { $_ -match ':clear=1:' }).Count -ge 1)" 'True'
  # The stage that was running is stopped when its terminal is known (checkpoint, else status.json).
  Check "$case`: the running stage is stopped, no other" (@($script:ended) -join ',') 't3'
  Close-RunLock
}

# ---------- the tab's resume command (plan 7, criterion 1) ----------
Write-Host "`nThe relay tab's resume command" -ForegroundColor Cyan
$tok = 'dummy-token-replace-me'
function Decode-Words([string]$seq) {
  if ($seq -notmatch ':argv=([^:]+):cwd=([^:]+):mac=') { return '' }
  $utf = [Text.Encoding]::UTF8
  return (@($Matches[1] -split ',' | ForEach-Object { $utf.GetString([Convert]::FromBase64String($_)) }) -join ' ') + " [cwd $($utf.GetString([Convert]::FromBase64String($Matches[2])))]"
}
& $scenarios['single'].setup
$script:resumeToken = $tok; $script:runId = 'abc123'
Set-RelayResume 'C:\e\ai-relay.ps1'
$seq = [string]$script:sequences[0]
Check 'registered: this process, the words that resume this run' (Decode-Words $seq) "powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\e\ai-relay.ps1 -Folder $Folder -ResumeRun -RunId abc123 [cwd $Folder]"
Check '... owner pid and the specification''s form, token not in it' "$($seq -match "^$([char]27)\]7577;pid=$PID`:time=\d+:argv=.*:mac=[0-9a-f]{64}$([char]7)`$")|$($seq.Contains($tok))" 'True|False'
foreach ($end in @('finished', 'stopped')) {
  & $scenarios['single'].setup
  Start-Saved
  $script:resumeToken = $tok; Set-RelayResume 'e.ps1'; $script:sequences.Clear()
  Write-Status $end
  Check "cleared when the run is $end, run.json ended" "$($script:sequences.Count)|$([bool]($script:sequences[0] -match ':clear=1:'))|$((Read-Run).ended)" '1|True|True'
}
foreach ($case in @('running', 'paused', 'waiting')) {
  & $scenarios['single'].setup
  Start-Saved
  $script:resumeToken = $tok; Set-RelayResume 'e.ps1'; $script:sequences.Clear()
  Write-Status $case
  Check "kept while $case" "$($script:sequences.Count)|$((Read-Run).ended)" '0|False'
}
& $scenarios['single'].setup
Start-Saved
$script:resumeToken = $tok; Set-RelayResume 'e.ps1'; $script:sequences.Clear()
$script:shuttingDown = $true
Write-Status 'stopped'
Clear-RelayResume -Force
Check 'kept while Windows shuts down' "$($script:sequences.Count)|$((Read-Run).ended)" '0|False'
$script:shuttingDown = $false; $script:keepResume = $true
Write-Status 'stopped'
Check 'kept when the pipeline was stopped (not the run''s end)' "$($script:sequences.Count)|$((Read-Run).ended)" '0|False'
& $scenarios['single'].setup
$script:resumeToken = ''; $script:runId = 'abc'; Set-RelayResume 'e.ps1'
Check 'no token: nothing is printed' $script:sequences.Count 0
$script:resumeToken = $tok; $script:defaults = [pscustomobject]@{ runResume = $false }; Set-RelayResume 'e.ps1'
Check 'runResume false: nothing is printed' $script:sequences.Count 0
$script:defaults = $null
$real = ${function:Get-TerminalAnswer}
function Get-TerminalAnswer([string]$terminal) { return @{ Code = 0; Out = '{"state":"live","keep":false}'; Err = '' } }
$wasId = $env:HC_TERMINAL_ID; $env:HC_TERMINAL_ID = 't1'
$said = (Set-RelayResume 'e.ps1' 6>&1 | Out-String)
$env:HC_TERMINAL_ID = $wasId
Check 'a tab Herdr does not keep: said once, nothing registered' "$($script:sequences.Count)|$($said -match "can't come back after a restart: its tab isn't kept")" '0|True'
Set-Item function:Get-TerminalAnswer $real
$src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
Check 'the token leaves the environment right after the relaunch block' ($src -match '(?m)^\$script:resumeToken = \[string\]\$env:OSC7577_TOKEN\r?\nRemove-Item Env:OSC7577_TOKEN') 'True'
Check 'never cleared from the main finally' ($mainAst.Finally.Extent.Text -match 'Clear-RelayResume') 'False'
Check 'registered once the run is underway: after the pre-flight, before the first stage' ($src.IndexOf('if ($Overnight) { Start-Overnight }') -lt $src.IndexOf('Set-RelayResume $PSCommandPath') -and $src.IndexOf('Set-RelayResume $PSCommandPath') -lt $src.IndexOf('$null = Run-Job $first $loopStages')) 'True'

# ---------- added by the tester (T-045): paths the checks above stub or leave out ----------
Write-Host "`nMore ways back (tester)" -ForegroundColor Cyan
$script:resumeToken = ''; $script:defaults = $null

# Two restarts in a row with the agent still alive: it is waited for both times and never replaced.
Stop-Single 3
$script:killAt = 0
$null = (Resume-Run 6>&1 | Out-String)
$script:pendingMark = [ordered]@{}; $script:killNow = $true   # the relay stops again before the marker comes
try { $null = (& $scenarios['single'].run 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
$why = Resume-Single
Check 'two restarts, agent alive: it finishes, no stage replaced or run twice' "$why|$($script:saved.Count)|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$((@(Outcome (Recorded)) -join "`n") -ceq (@(Outcome $script:golden['single']) -join "`n"))" '|0|1|True'

# Overnight, stopped in the second cycle's planning pass: it stays cycle 2 and plans nothing twice.
$Queue = $true
Night-Case
$script:cycle = 1
$null = (& $script:mainBlock 6>&1 | Out-String)
$wantLaunches = @($script:launches) -join ', '
$at = [int]@($script:history | Where-Object { $_.role -eq 'planner' })[1].n
Night-Case
$script:cycle = 1; $script:killAt = $at; $script:killMode = 'running'
Start-Saved
try { $null = (& $script:mainBlock 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
Check 'saved in the planning pass of cycle 2' "$((Read-Run).cycle)|$((Read-Run).cursor.phase)" '2|planning'
$null = (Resume-Run 6>&1 | Out-String)
$null = (& $script:mainBlock 6>&1 | Out-String)
Check '... resumed: still two cycles, no stage twice' "$($script:cycle)|$(@($script:launches) -join ', ')" "2|$wantLaunches"
$Queue = $false

# A restarted stage is given the model name the record holds (the full id): every one must be accepted.
$bad = @()
foreach ($agent in $script:modelNames.Keys) {
  foreach ($id in @($script:modelNames[$agent].Values)) { try { [void](Model-Args $agent $id) } catch { $bad += "$agent $id" } }
}
Check 'a restart can name every model the way the stage record does' ($bad -join ', ') ''

# Stray stage terminals: only this project's, this folder's, this run's, of the given stage or later.
& $scenarios['single'].setup
$script:relayStart = (Get-Date).AddMinutes(-10)
$epoch = New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)
$new = [int64]((Get-Date).ToUniversalTime() - $epoch).TotalMilliseconds
$old = $new - 3600000
$here = $Folder.Replace('\', '\\')
$script:answers = @{
  'stray'  = "{`"state`":`"live`",`"labels`":{`"relay.stage`":`"4`"},`"created_ms`":$new,`"cwd`":`"$here`"}"
  'kept'   = "{`"state`":`"live`",`"labels`":{`"relay.stage`":`"4`"},`"created_ms`":$new,`"cwd`":`"$here`"}"
  'earlier'= "{`"state`":`"live`",`"labels`":{`"relay.stage`":`"2`"},`"created_ms`":$new,`"cwd`":`"$here`"}"
  'before' = "{`"state`":`"live`",`"labels`":{`"relay.stage`":`"4`"},`"created_ms`":$old,`"cwd`":`"$here`"}"
  'other'  = "{`"state`":`"live`",`"labels`":{`"relay.stage`":`"4`"},`"created_ms`":$new,`"cwd`":`"C:\\elsewhere`"}"
  'done'   = "{`"state`":`"finished`",`"labels`":{`"relay.stage`":`"4`"},`"created_ms`":$new,`"cwd`":`"$here`"}"
  'nolabel'= "{`"state`":`"live`",`"created_ms`":$new,`"cwd`":`"$here`"}"
}
$realAnswer = ${function:Get-TerminalAnswer}; $realList = ${function:Get-ProjectTerminals}
function Get-TerminalAnswer([string]$terminal) { return @{ Code = 0; Out = $script:answers[$terminal]; Err = '' } }
function Get-ProjectTerminals { $set = @{}; foreach ($k in $script:answers.Keys) { $set[$k] = $true }; return $set }
$null = (Stop-StrayStageTerminals 3 'kept' 6>&1 | Out-String)
Check 'leftover terminals: only the stray one is ended' (@($script:ended) -join ',') 'stray'
Set-Item function:Get-TerminalAnswer $realAnswer; Set-Item function:Get-ProjectTerminals $realList

# The two real functions the checks above stand in for, and the night report's line.
$rrAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'relay-runresume.ps1'), [ref]$null, [ref]$null)
$def = $rrAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-ShuttingDown' }, $true)
. ([scriptblock]::Create(($def.Extent.Text -replace '^function\s+Test-ShuttingDown\b', 'function Test-ShuttingDownReal')))
$answer = Test-ShuttingDownReal
Check 'the real shutdown check loads and says no' "$answer|$([bool]('AiRelayRun.Sys' -as [type]))" 'False|True'
$def = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-NightReport' }, $true)
. ([scriptblock]::Create(($def.Extent.Text -replace '^function\s+Write-NightReport\b', 'function Write-NightReportReal')))
& $scenarios['single'].setup
$script:Overnight = $true; $script:nightBranch = 'relay/overnight-x'; $script:nightBase = 'abc'; $script:nightStart = (Get-Date).AddHours(-1)
$script:resumes = New-Object System.Collections.ArrayList
[void]$script:resumes.Add([ordered]@{ at = '2026-12-06T03:04:05'; downMin = 12; stage = 3; how = 'restarted' })
$null = (Write-NightReportReal 'finished' 6>&1 | Out-String)
$night = Join-Path $relayDir 'overnight-report.md'
Check 'the night report says when it resumed and what happened' ([bool]((Test-Path $night) -and [IO.File]::ReadAllText($night).Contains('- resumed at 03:04 after 12 min down; stage 3 restarted'))) 'True'
$script:Overnight = $false

# ---- Two defects the tester found (6 Dec). These fail until they are fixed. ----
# F1: the running task's file can't be read after the restart (a typo in its Relay: line, or the file moved). The
# stage that was running must not be left behind while the queue goes on: waited for, or stopped and said. The
# 'blocked' case (its agent had just marked it blocked, D-062) works today and guards the fix.
foreach ($case in @('typo', 'gone', 'blocked')) {
  Four-Tasks
  $script:killAt = 2; $script:killMode = 'running'   # stage 2: T-001's executor
  Start-Saved
  try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
  if ($case -eq 'typo') { Task-File 'T-001' @('Relay: reviewer=claude:nonsense') }
  elseif ($case -eq 'blocked') { Task-File 'T-001' @('Blocked: add the key') 'blocked' }
  else { Remove-Item (Join-Path $Folder '.ai\tasks\T-001.md') }
  try { $null = (Resume-Run 6>&1 | Out-String); $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'UNRESTORABLE') { throw } }
  $left = @($script:history | Where-Object { $_.state -eq 'running' } | ForEach-Object { "stage $($_.n) $($_.role) $($_.task)" }) -join ', '
  Check "F1 ($case): the running stage is not left behind" $left ''
  Check "F1 ($case): the resume is said (waited, restarted, moved on, or why it can't)" ([bool](@($script:resumes | Where-Object { $_ }).Count -or $script:unrestorable)) 'True'
  Close-RunLock
}
# F2: while another team's task runs, run.json must still hold the run's own -Stages / -Loop choices.
& $scenarios['single'].setup
$script:runStagesBound = $true; $script:runLoopBound = $true; $script:runAgentRoles = @{ tester = $true }
Initialize-RunContext
$other = @{}; foreach ($k in $script:runCtx.Keys) { $other[$k] = $script:runCtx[$k] }
$other.name = 'video'; $other.runStagesBound = $false; $other.runLoopBound = $false; $other.runAgentRoles = @{}
Use-TeamContext $other
Start-Saved
$b = (Read-Run).bound
Use-TeamContext $script:runCtx
Check "F2: saved during another team's task: the run's own choices" "$($b.stages)|$($b.loop)|$(@($b.agentRoles) -join ',')" 'True|True|tester'
$script:runCtx = $null

# ---------- fix round 1 (executor, 6 Dec): F1, F2, R1, R2 ----------
Write-Host "`nFix round 1: the running task is never set aside, the run's own choices, the shutdown check, STOP and PAUSE" -ForegroundColor Cyan
# The four-task queue as a run that never stops ends it.
Four-Tasks
$null = (Run-Queue 6>&1 | Out-String)
$fourRows = @(Queue-Rows) -join ', '; $fourLaunches = @($script:launches) -join ', '
function Stop-FourAt2 {
  Four-Tasks
  $script:killAt = 2; $script:killMode = 'running'   # stage 2: T-001's executor
  Start-Saved
  try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
}
function Resume-Queue {   # (-Width: Out-String would wrap a long line where the console ends)
  try { return ((& { Resume-Run; Run-Queue } 6>&1 | Out-String -Width 4096) + '|') } catch { if ("$_" -notmatch 'UNRESTORABLE') { throw }; return 'UNRESTORABLE' }
}
# F1: the running task's file can't be read: its stage is waited for, it goes on as the run had read it (said once), and
# the queue ends as without the stop.
foreach ($case in @('typo', 'gone')) {
  Stop-FourAt2
  if ($case -eq 'typo') { Task-File 'T-001' @('Relay: reviewer=claude:nonsense') } else { Remove-Item (Join-Path $Folder '.ai\tasks\T-001.md') }
  $said = Resume-Queue
  Check "F1 ($case): stage 2 waited for, the queue ends as without the stop" "$($script:resumes[0].stage) $($script:resumes[0].how)|$(@(Queue-Rows) -join ', ')|$(@($script:launches) -join ', ')" "2 waited|$fourRows|$fourLaunches"
  Check "F1 ($case): said once that it goes on as the run had read it" ([regex]::Matches($said, "T-001: its task file can't be read after the restart \(.*\); it goes on as the run had read it \(team coding\)").Count) 1
  Close-RunLock
}
# A waiting task whose file is gone after the restart keeps the lists the run had read: its own start reads it again and
# goes on with them, as a run that never stopped does.
Stop-FourAt2
Remove-Item (Join-Path $Folder '.ai\tasks\T-004.md')
$said = Resume-Queue
Check "F1: a waiting task's file gone after the restart: it runs as the run had read it" "$(@(Queue-Rows) -join ', ')|$(@($script:launches) -join ', ')|$($said -match "couldn't read T-004 again")" "$fourRows|$fourLaunches|True"
Close-RunLock
# The running task's file now names a team that can't be loaded, but it ran in the run's own team: it goes on there.
Stop-FourAt2
Initialize-RunContext
Task-File 'T-001' @('Team: nosuchteam')
$null = Resume-Queue
Check "F1: its file names a team that can't be loaded now: it goes on in the team it ran in" "$($script:resumes[0].how)|$(@(Queue-Rows) -join ', ')" "waited|$fourRows"
Close-RunLock
# ... the file names another team that loads (a project pack): a run that never stopped keeps a running task in its
# team, so the resumed one does too.
Stop-FourAt2
Initialize-RunContext
$packDir = Join-Path $Folder '.ai\teams\other'
New-Item -ItemType Directory -Path $packDir -Force | Out-Null
[IO.File]::WriteAllText((Join-Path $packDir 'team.json'), ([IO.File]::ReadAllText((Join-Path $root 'teams\coding\team.json')) -replace '"name":\s*"coding"', '"name": "other"'))
Task-File 'T-001' @('Team: other')
$said = Resume-Queue
$t1 = @($script:history | Where-Object { $_.task -eq 'T-001' } | ForEach-Object { "$($_.n) $($_.role) $($_.team)" }) -join ', '
Check "F1: its file names another team now: it goes on in the team it ran in" "$($script:resumes[0].how)|$t1|$(@(Queue-Rows) -join ', ')|$($said -match "T-001: its task file names team 'other' now; it goes on as the run had read it \(team coding\)")" "waited|2 executor coding, 3 tester coding, 4 reviewer coding|$fourRows|True"
Remove-Item (Join-Path $Folder '.ai\teams') -Recurse -Force
$script:runCtx = $null
Close-RunLock
# ... the team it ran in can't be loaded: the run can't go on (never in another team); the whole queue is still reported.
Stop-FourAt2
Initialize-RunContext
$cp = Read-Run; @($cp.queue)[0].team = 'nosuchteam'; Write-Run $cp
Task-File 'T-001' @('Team: nosuchteam')
$script:ended.Clear()
$said = Resume-Queue
Check "F1: the running task's own team can't be loaded: the run ends with why" "$said|$($script:unrestorable -like "the task that was running (T-001) belongs to team 'nosuchteam', which can't be loaded: No team 'nosuchteam'*")" 'UNRESTORABLE|True'
Check '... its stage stopped, none left running, the whole queue in status.json' "$($script:ended -join ',')|$(@($script:history | Where-Object { $_.state -eq 'running' }).Count)|$(@((Read-Status).queue | ForEach-Object { $_.id }) -join ',')" 't2|0|T-001,T-002,T-003,T-004'
$script:runCtx = $null
Close-RunLock
# Safety net in Run-Queue: the task a stage was running in is not in the queue any more: the run ends with why.
Stop-FourAt2
$cp = Read-Run; $cp.queue = @(@($cp.queue) | Where-Object { $_.id -ne 'T-001' }); Write-Run $cp
$script:ended.Clear()
$said = Resume-Queue
Check "F1 safety net: the running task can't be found again: the run ends, its stage stopped, nothing else started" "$said|$($script:unrestorable)|$($script:ended -join ',')|$(@($script:history | Where-Object { $_.state -eq 'running' }).Count)|$(@($script:launches | Where-Object { $_ -like '3 *' }).Count)" "UNRESTORABLE|the task that was running (T-001) can't be found again|t2|0|0"
Close-RunLock
# A saved queue comes back in Read-QueueTask's shapes (before Run-Queue reads the files again).
Stop-FourAt2
Clear-RunState
Read-ResumeState (Join-Path $relayDir 'run.json')
Restore-RunState
$q = @($script:queueList)[0]
Check 'restored queue rows: stage lists of Role/Agent, kinds a map, depends a list' "$(@($q.first | ForEach-Object { "$($_.Role)/$($_.Agent)" }) -join ',')|$(@($q.stages).Count)|$($q.kinds -is [System.Collections.IDictionary])|$($q.kinds['reviewer'])|$($q.depends -is [array])" 'executor/claude,tester/claude,reviewer/claude|3|True|judge|True'
Close-RunLock

# F2 on resume: the run team's context is built with the saved choices (Restore-RunBinding comes before
# Initialize-RunContext in the engine).
& $scenarios['single'].setup
$script:runStagesBound = $true; $script:runLoopBound = $true; $script:runAgentRoles = @{ tester = $true }
Initialize-RunContext
$other = @{}; foreach ($k in $script:runCtx.Keys) { $other[$k] = $script:runCtx[$k] }
$other.name = 'video'; $other.runStagesBound = $false; $other.runLoopBound = $false; $other.runAgentRoles = @{}
Use-TeamContext $other
Start-Saved
Use-TeamContext $script:runCtx
Clear-RunState
$script:runCtx = $null; $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runAgentRoles = @{}
Read-ResumeState (Join-Path $relayDir 'run.json')
Restore-RunBinding
Initialize-RunContext
Check "F2 resumed: the run team's context has the run's own choices" "$($script:runCtx.runStagesBound)|$($script:runCtx.runLoopBound)|$(@($script:runCtx.runAgentRoles.Keys) -join ',')" 'True|True|tester'
$i1 = $src.IndexOf('if ($ResumeFrom) { Restore-RunBinding }'); $i2 = $src.IndexOf("`nInitialize-RunContext")
Check '... the engine restores them before it builds that context' ($i1 -gt 0 -and $i2 -gt $i1) 'True'
$script:runCtx = $null
Close-RunLock

# R1: the shutdown check is compiled as soon as the run is saved, not first at its end (maybe while Windows shuts down).
$m = [regex]::Match($src, '(?m)^\$script:checkpointOn = \$true\r?\n([^\r\n]*)\r?\n([^\r\n]*)')
Check 'R1: right after the run starts being saved, before its first checkpoint' "$($m.Groups[1].Value -like '`[void`](Test-ShuttingDown)*')|$($m.Groups[2].Value.Trim())" 'True|Save-RunCheckpoint'
$probe = Join-Path $tmp 'probe-r1.ps1'
[IO.File]::WriteAllText($probe, ". '$((Join-Path $root 'relay-runresume.ps1').Replace("'", "''"))'`r`n`$before = [bool]('AiRelayRun.Sys' -as [type])`r`n$($m.Groups[1].Value)`r`n`"`$before|`$([bool]('AiRelayRun.Sys' -as [type]))`"`r`n")
$out = (powershell -NoProfile -ExecutionPolicy Bypass -File $probe | Out-String).Trim()
Check '... in a new process that line compiles it: the type is there once the run is underway' $out 'False|True'

# R2: STOP asked while the relay was away and the stage's terminal is gone: its work is kept, no new agent, the run stops
# the STOP way.
$realControls = ${function:Check-Controls}
function Check-Controls { if (Test-Path $stopFile) { Write-Status 'stopped'; throw 'STOPPED' } }
Stop-Single 3
$script:lastMark = $null; $script:termState = 'gone'
New-Item -ItemType File -Path $stopFile -Force | Out-Null
$why = Resume-Single
Check 'R2 STOP: the run stops, no new agent, its work kept' "$why|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$(@($script:saved) -join ',')" 'STOPPED|1|3 tester'
Check '... the stage and the resume say so; status stopped, run.json ended without a stage' "$($script:history[2].state)|$([bool](@($script:history[2].switches) -match 'you had asked to stop'))|$($script:resumes[0].how)|$((Read-Status).state)|$((Read-Run).ended)|$($null -eq (Read-Run).stage)" 'skipped|True|not restarted: you had asked to stop|stopped|True|True'
Remove-Item $stopFile -Force
Set-Item function:Check-Controls $realControls
Close-RunLock
# R2: PAUSE asked while the relay was away: it waits first (status paused), then the stage starts again and the run ends.
$realSleep = ${function:Start-Sleep}
function Start-Sleep {
  $script:sleeps++
  if ((Test-Path $pauseFile) -and (Read-Status).state -eq 'paused') { $script:pausedSleeps++; if ($script:pausedSleeps -ge 2) { Remove-Item $pauseFile -Force } }
  if ($script:sleeps -gt 500) { throw 'LOOP' }
}
Stop-Single 3
$script:lastMark = $null; $script:termState = 'gone'; $script:pausedSleeps = 0
New-Item -ItemType File -Path $pauseFile -Force | Out-Null
$why = Resume-Single
Check 'R2 PAUSE: it waited, then stage 3 started again and the run finished' "$why|$($script:pausedSleeps)|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$($script:history[2].state)|$($script:resumes[0].how)|$($script:verdict)" '|2|2|done|restarted|APPROVED'
Set-Item function:Start-Sleep $realSleep
Remove-Item $pauseFile -Force -ErrorAction SilentlyContinue
Close-RunLock

# ---------- fix round 1, second look (tester): the same fixes at other cursor positions and in other mixes ----------
Write-Host "`nFix round 1, more ways in (tester)" -ForegroundColor Cyan
# The running task's file is gone at the other cursor positions too: between two stages ('after'), and during a quota wait
# before the stage had a terminal ('select').
foreach ($mode in @('after', 'select')) {
  Four-Tasks
  $script:killAt = 2; $script:killMode = $mode
  Start-Saved
  try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
  Remove-Item (Join-Path $Folder '.ai\tasks\T-001.md')
  $said = Resume-Queue
  Check "F1 '$mode': file gone, the queue ends as without the stop" "$($script:unrestorable)|$(@(Queue-Rows) -join ', ')|$(@($script:launches) -join ', ')" "|$fourRows|$fourLaunches"
  Close-RunLock
}
# ... in a fix round: it stays that round of that task.
$fixAt = 1 + [array]::IndexOf(@($script:history | ForEach-Object { "$($_.task) $($_.role) $($_.round)" }), 'T-002 tester 1')
Four-Tasks
$script:killAt = $fixAt; $script:killMode = 'running'
Start-Saved
try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
Remove-Item (Join-Path $Folder '.ai\tasks\T-002.md')
$said = Resume-Queue
Check 'F1 fix round: file gone in T-002 round 1, the queue ends as without the stop' "$($fixAt -gt 1)|$($script:unrestorable)|$(@(Queue-Rows) -join ', ')|$(@($script:launches) -join ', ')" "True||$fourRows|$fourLaunches"
Close-RunLock
# ... and the stage's terminal is gone as well: restarted once under its number, then the queue as usual.
Stop-FourAt2
Remove-Item (Join-Path $Folder '.ai\tasks\T-001.md')
$script:lastMark = $null; $script:termStates = @{ t2 = 'gone' }
$said = Resume-Queue
Check 'F1 + terminal gone: stage 2 restarted once, the queue ends as without the stop' "$($script:resumes[0].stage) $($script:resumes[0].how)|$(@($script:agentLaunches | Where-Object { $_ -like '2 *' }).Count)|$(@(Queue-Rows) -join ', ')|$(@($script:history | Where-Object { $_.state -eq 'running' }).Count)" "2 restarted|2|$fourRows|0"
Close-RunLock
# Two restarts with the file still gone: the lists are saved again by the resumed run.
Stop-FourAt2
Remove-Item (Join-Path $Folder '.ai\tasks\T-001.md')
$script:lastMark = $null; $script:killAt = 3; $script:killMode = 'running'
$endedBy = ''
try { $null = (& { Resume-Run; Run-Queue } 6>&1 | Out-String) } catch { $endedBy = "$_" }
$saved1 = @(@((Read-Run).queue)[0].stages | ForEach-Object { $_.Role }) -join ','
$said = Resume-Queue
Check 'F1 twice: stopped again at stage 3, the lists still saved, the same end' "$endedBy|$saved1|$($script:unrestorable)|$(@(Queue-Rows) -join ', ')|$(@($script:launches) -join ', ')" "KILLED|executor,tester,reviewer||$fourRows|$fourLaunches"
Close-RunLock
# A run.json from before the fix round (queue records without stage lists): a readable task file still resumes; an
# unreadable one ends the run with why.
foreach ($case in @('readable', 'gone')) {
  Stop-FourAt2
  $cp = Read-Run
  foreach ($q in @($cp.queue)) { foreach ($p in @('first', 'stages', 'kinds')) { $q.PSObject.Properties.Remove($p) } }
  Write-Run $cp
  if ($case -eq 'gone') { Remove-Item (Join-Path $Folder '.ai\tasks\T-001.md') }
  $script:ended.Clear()
  $said = Resume-Queue
  if ($case -eq 'readable') {
    Check 'older run.json, file readable: the queue ends as without the stop' "$($script:unrestorable)|$(@(Queue-Rows) -join ', ')" "|$fourRows"
  } else {
    Check 'older run.json, file gone: the run ends with why, its stage stopped' "$said|$($script:unrestorable -like "the task that was running (T-001) can't go on: *run.json holds none of its stages")|$($script:ended -join ',')|$(@($script:history | Where-Object { $_.state -eq 'running' }).Count)" 'UNRESTORABLE|True|t2|0'
  }
  Close-RunLock
}
# The running task is another team's (a project pack) and its file is gone: it goes on in that team, and run.json saved
# during it keeps the run's own -Stages / -Loop / role choices (F1 + F2 together, over two restarts).
$packDir = Join-Path $Folder '.ai\teams\other'
New-Item -ItemType Directory -Path $packDir -Force | Out-Null
[IO.File]::WriteAllText((Join-Path $packDir 'team.json'), ([IO.File]::ReadAllText((Join-Path $root 'teams\coding\team.json')) -replace '"name":\s*"coding"', '"name": "other"'))
function Other-Case {
  Four-Tasks
  Task-File 'T-001' @('Team: other')
  $script:runStagesBound = $true; $script:runLoopBound = $true; $script:runAgentRoles = @{ tester = $true }
  $script:runCtx = $null; Initialize-RunContext
}
function Team-Rows { return @($script:history | Where-Object { $_.task -eq 'T-001' -and $_.team -eq 'other' } | ForEach-Object { "$($_.n) $($_.role) $($_.team)" }) -join ', ' }
# (What a new process does before the queue: the saved choices, then the run team's context.)
function New-ProcessContext {
  $script:runCtx = $null; $script:teamContexts = @{}; $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runAgentRoles = @{}
  Read-ResumeState (Join-Path $relayDir 'run.json'); Restore-RunBinding; Initialize-RunContext
}
Other-Case
$null = (Run-Queue 6>&1 | Out-String)
$otherRows = @(Queue-Rows) -join ', '; $otherTeams = Team-Rows; $otherLaunches = @($script:launches) -join ', '
Check '(the other team really ran T-001)' $otherTeams '2 planner other, 3 executor other, 4 tester other, 5 reviewer other'
Other-Case
$script:killAt = 2; $script:killMode = 'running'
Start-Saved
try { $null = (Run-Queue 6>&1 | Out-String) } catch { if ("$_" -notmatch 'KILLED') { throw } }
Remove-Item (Join-Path $Folder '.ai\tasks\T-001.md')
New-ProcessContext
$script:lastMark = $null; $script:killAt = 3; $script:killMode = 'running'
$endedBy = ''
try { $null = (& { Resume-Run; Run-Queue } 6>&1 | Out-String) } catch { $endedBy = "$_" }
$b = (Read-Run).bound
New-ProcessContext
$said = Resume-Queue
Check "another team's running task, file gone, two restarts: same team, same end" "$endedBy|$($script:unrestorable)|$(Team-Rows)|$(@(Queue-Rows) -join ', ')|$(@($script:launches) -join ', ')" "KILLED||$otherTeams|$otherRows|$otherLaunches"
Check "... run.json saved during it by the resumed run holds the run's own choices" "$($b.stages)|$($b.loop)|$(@($b.agentRoles) -join ',')" 'True|True|tester'
Close-RunLock
Remove-Item (Join-Path $Folder '.ai\teams') -Recurse -Force
$script:runCtx = $null; $script:teamContexts = @{}
$script:runStagesBound = $false; $script:runLoopBound = $false; $script:runAgentRoles = @{}

# R2: STOP together with PAUSE, and STOP asked during that pause: no replacement agent, no endless wait.
function Check-Controls { if (Test-Path $stopFile) { Write-Status 'stopped'; throw 'STOPPED' } }
function Start-Sleep {
  $script:sleeps++
  if ($script:stopWhilePaused -and (Test-Path $pauseFile) -and (Read-Status).state -eq 'paused') { New-Item -ItemType File -Path $stopFile -Force | Out-Null }
  if ($script:sleeps -gt 500) { throw 'LOOP' }
}
foreach ($case in @('both', 'stop-during-pause')) {
  Stop-Single 3
  $script:lastMark = $null; $script:termState = 'gone'
  $script:stopWhilePaused = ($case -eq 'stop-during-pause')
  New-Item -ItemType File -Path $pauseFile -Force | Out-Null
  if ($case -eq 'both') { New-Item -ItemType File -Path $stopFile -Force | Out-Null }
  $why = Resume-Single
  Check "R2 ($case): the run stops, no new agent, the work kept" "$why|$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$(@($script:saved) -join ',')|$($script:history[2].state)|$((Read-Status).state)" 'STOPPED|1|3 tester|skipped|stopped'
  Remove-Item $stopFile, $pauseFile -Force -ErrorAction SilentlyContinue
  Close-RunLock
}
# R2: a stage that is still there, or already done, is not touched by STOP at the resume (STOP acts after it).
Stop-Single 3
New-Item -ItemType File -Path $stopFile -Force | Out-Null
$why = Resume-Single
Check 'R2: STOP with a live stage: it is waited for, not ended; the run stops after it' "$why|$($script:history[2].state)|$($script:saved.Count)|$($script:ended.Count)|$(@($script:agentLaunches | Where-Object { $_ -like '4 *' }).Count)" 'STOPPED|done|0|0|0'
Remove-Item $stopFile -Force -ErrorAction SilentlyContinue
Set-Item function:Check-Controls $realControls
Set-Item function:Start-Sleep $realSleep
Close-RunLock

# ---------- T-050 (D-089): a stage whose agent ran on a machine is waited for THERE, then the run goes on ----------
Write-Host "`nA stage that ran on a machine (T-050)" -ForegroundColor Cyan
. (Join-Path $root 'relay-machines.ps1'); . (Join-Path $root 'relay-remote.ps1')
function Get-MachineSettings { return @([pscustomobject]@{ name = 'vps'; may = 'roles'; roles = @('executor'); maxLanes = 0; repoPath = '/home/me/app' }) }
function Get-RemoteAdoptState($m, $out, [int]$i, [string]$terminal) { $script:remoteAdopted = "$($m.name)|$($out.wt)|$($out.sha)|$terminal"; return @{ state = 'live'; text = '' } }
function Test-RemoteMarker($m, $out, [int]$i, [string]$terminal, [switch]$Force) { return @{ found = $true; text = "claude-cli/test`nPASS`n"; unreachable = $false; ended = $false; asked = $true } }
function Sync-StageBack($m, [string]$localDir, $out, [int]$stage) { $script:remoteBack = "$($m.name)|$($out.wt)|$($out.sha)"; return @{ ok = $true; reason = ''; unreachable = $false; changed = $false; sha = ''; notes = @() } }
function Stop-RemoteTerminal([string]$terminal) { $script:remoteEnded = $terminal; return 'its agent was ended on the machine' }
$script:remoteAdopted = ''; $script:remoteBack = ''; $script:remoteEnded = ''
Stop-Single 3
$cp = Read-Run
$cp.stage.terminal = 'vps/t4'
$cp.stage | Add-Member -NotePropertyName remote -NotePropertyValue ([pscustomobject]@{ machine = 'vps'; wt = '/home/me/app-relay/run-x'; sha = 'a1b2c3d'; slug = 'run-x'; terminal = 'vps/t4' }) -Force
Write-Run $cp
$script:lastMark = $null
$why = Resume-Single
Check 'remote: the run goes on and the stage is done' "$why|$($script:history[2].state)" '|done'
Check '... it asked the machine about the saved terminal and worktree' $script:remoteAdopted 'vps|/home/me/app-relay/run-x|a1b2c3d|vps/t4'
Check '... no new agent was started for it, and it says it waited' "$(@($script:agentLaunches | Where-Object { $_ -like '3 *' }).Count)|$($script:resumes[0].how)" '1|waited'
Check '... its commits were brought back from that worktree, its agent ended there' "$script:remoteBack|$script:remoteEnded" 'vps|/home/me/app-relay/run-x|a1b2c3d|vps/t4'
Check '... the marker is a local file again, with the machine written on the stage record' "$((Get-Content (Join-Path $relayDir 'stage-3.done'))[1])|$($script:history[2].machine)" 'PASS|vps'
Close-RunLock

Close-RunLock
Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "`n$($script:pass) passed, $($script:fail) failed"
if ($script:fail) { exit 1 }
