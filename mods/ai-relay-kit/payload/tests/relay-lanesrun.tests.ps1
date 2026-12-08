# Tests for parallel lanes, part 2: lanes run (T-047, D-077, D-080, D-086): relay-lanes.ps1, the lane scheduler in relay-queue.ps1
# and the lane parts of Run-Queue in ai-relay.ps1.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-lanesrun.tests.ps1
# No Pester, no agent, no Herdr, no network. Real git, in temp repos: worktrees, branches and merges are real; the lane
# relays are stubs that do a lane's work (files, commits, notes, lane-result.json) when the test's clock ticks.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
function Check-Has([string]$name, [string]$text, [string]$part) { Check $name ([bool]($text.Contains($part))) 'True' }

# ---------- load ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-org.ps1')
. (Join-Path $root 'relay-queue.ps1')
. (Join-Path $root 'relay-runresume.ps1')
. (Join-Path $root 'relay-report.ps1')
. (Join-Path $root 'relay-lanes.ps1')
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Quote-Arg', 'Invoke-Native', 'Model-Args', 'Default-Of', 'Sel-Of', 'Get-Team', 'Set-RunTeam', 'Parse-Stages',
          'Get-ProjectProfile', 'Sel-Budget', 'Get-SelLayers', 'Get-RunQuality', 'Get-QualityTable', 'Quality-Refusal', 'Set-StageQuality', 'Get-Tuning', 'Read-Json', 'Role-Kind', 'Role-Has', 'Role-MayFree',
          'Team-Kinds', 'Team-SelectionLabels', 'Team-Labels', 'Agent-Denied', 'Strengths-Text', 'Profile-List', 'Model-ValueText',
          'Read-QueueTask', 'Load-Queue', 'Show-Queue', 'Test-QueueApproval', 'Run-Queue', 'Find-RunTask', 'Find-Secrets',
          'Initialize-RunContext', 'Save-TeamContext', 'Get-TeamContext', 'Use-TeamContext', 'Add-RefinerJob', 'Queue-AgentsText',
          'Clear-FailedTeamContexts', 'Get-QueueTeamKinds', 'Save-HandoffFiles', 'Add-HandoffTasks', 'Close-Handoff', 'Get-TeamsGuideText',
          'Test-Committed', 'Write-HandoffNote', 'Get-HandoffReport', 'Git-Out', 'Get-HeaderStageLines', 'Project-Label', 'Stage-Message', 'ConvertTo-LabelValue',
          'Update-NeedsYou', 'Clear-RelayStartFiles', 'Test-SkipPermissions', 'Complete-PendingBranch',   # (T-051: the night branch is made before the first lane)
          'Test-TaskNoCheck', 'Get-TaskOutcome')   # T-052: the not-approved / unfinished words
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) }
}
$bc = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:builtinCoding' }, $true)
. ([scriptblock]::Create($bc.Extent.Text))
$bs = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$builtinStrengths' }, $true)
. ([scriptblock]::Create($bs.Extent.Text))
$realNative = ${function:Invoke-Native}

$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra'; terra = 'gpt-6.1-terra'; luna = 'gpt-6-luna' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash'; opus = 'claude-opus-4-6-thinking'; sonnet = 'claude-sonnet-4-6'; 'gpt-oss' = 'gpt-oss-120b-medium' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3'; deepseek = 'deepseek/deepseek-v4.1-flash'; nemotron = 'nvidia/nemotron-3-ultra-550b-a55b:free' }
}
$script:agentNames = @('claude', 'codex', 'antigravity', 'opencode')
$selJson = @'
{
  "profile": "team",
  "agentModels": { "claude": { "planner": "opus", "executor": "sonnet", "tester": "sonnet", "reviewer": "opus", "*": "sonnet" } },
  "kinds": { "logic": { "use": "tricky code", "executor": "claude:opus@high" } },
  "refiner": { "use": "claude:opus@high", "when": { "sizes": [ "L" ], "risks": [ "high" ] }, "job": "Sharpen the task file." },
  "profiles": { "cheap": { "_use": "cheaper models", "executor": "claude:haiku" } },
  "valueNotes": "Opus plans, Sonnet builds"
}
'@
$utf8 = New-Object System.Text.UTF8Encoding($false)
$dash = [string][char]0x2014
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-lanesrun-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$userTeams = Join-Path $tmp 'user-teams'; $builtTeams = Join-Path $tmp 'builtin-teams'
$script:teamDirsOverride = @{ user = $userTeams; 'built-in' = $builtTeams }
$script:usageDir = Join-Path $tmp 'usage'
$script:gitExe = (Get-Command git | Select-Object -First 1).Source
$script:relayHome = $root
$script:testDefaults = $null
$HereTerminal = ''; $HereAgent = ''; $goalText = 'test goal'; $Effort = 'recommended'; $RunProfile = ''
$Lanes = 0; $LaneOf = ''; $Lane = 0; $LaneSpace = ''

# ---------- stubs: nothing starts an agent, a tab or waits for a person ----------
function Reset-JobSel { $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''; explore = $null } }
function Show-ChainPlanChecks($roles, [string]$indent = '  ') { return 0 }
function Write-Status([string]$state, $st = $null, [string]$label = '', [string]$terminal = '', [string]$waiting = '') { if ($script:onStatus) { & $script:onStatus $state $label } }
function Read-Choice([string]$prompt, [string]$nightAnswer) { $script:asked += ,$prompt; if ($script:answers.Count) { $a = $script:answers[0]; $script:answers = @($script:answers | Select-Object -Skip 1); return $a }; return $nightAnswer }
function Write-NightReport([string]$how, [switch]$IncludeCurrentQueue) { }
function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '') { }
function Show-Summary { }
function Check-Controls {
  $script:ccCalls += ,"stop=$(Test-Path $script:stopFile) pause=$(Test-Path $script:pauseFile)"   # (the real one exits on STOP)
  if (Test-Path $script:stopFile) { throw 'STOPPED' }
  if (Test-Path $script:pauseFile) { $script:pauseLanes = @($script:laneRecs | Where-Object { Test-Path (Join-Path $_.worktree '.ai\relay\PAUSE') } | ForEach-Object { [string]$_.task }); Remove-Item $script:pauseFile -Force }
}
function Wait-QueueApproval($task) { return $false }
function Run-Pass($stages, [string]$label, [string]$context) { }
function Run-Job($firstStages, $loop, [string]$prefix, [string]$context) {
  $id = $script:currentTask
  $cur = @($script:queueList | Where-Object { $_.id -eq $id })[0]
  $script:calls += ,([ordered]@{
    task = $id; team = $script:Team; judge = $script:judgeRole
    first = ((@($firstStages) | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ',')
    loop = ((@($loop) | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ',')
    prefix = $prefix; context = $context; agents = [string]$cur.agents
    jobs = ((@($script:jobOf.Keys) | Sort-Object | ForEach-Object { "$_ = $($script:jobOf[$_])" }) -join ' / ') })
  if ($script:onJob) { & $script:onJob $id }
  $script:jobRounds = 0
  $script:verdict = $(if ($script:outcome.ContainsKey($id)) { $script:outcome[$id] } else { 'APPROVED' })
}
# git, recorded (every call of the lane code goes through Invoke-Native)
$script:gitLog = @()
function Invoke-Native([string]$exe, [string[]]$argList, [int]$timeoutSec = 60) {
  if ($exe -eq $script:gitExe) { $script:gitLog += ,(($argList | ForEach-Object { [string]$_ }) -join ' ') }
  return (& $realNative $exe $argList $timeoutSec)
}
# git for the test itself (not recorded)
function G([string]$dir, [string[]]$a) { return ([string](& $realNative $script:gitExe (@('-C', $dir) + $a) 60).Out).Trim() }
function Gok([string]$dir, [string[]]$a) { return ((& $realNative $script:gitExe (@('-C', $dir) + $a) 60).Code -eq 0) }

# ---------- stubs for the room, the tabs and the lane relays ----------
$script:planUsed = $null; $script:freeRam = $null
function Plan-5h([string]$agent) { if ($null -ne $script:planUsed) { return @{ used = [double]$script:planUsed; resets = $null } }; return $null }
function Claude-Cap([string]$role) { return 75.0 }
function Predict-Use([string]$agent, [string]$role) { return 10.0 }
function Get-FreeRamGB { return $script:freeRam }
function Close-LaneTabs($lane) { $script:tabsClosed += ,[string]$lane.task }
function Get-LiveRelay([string]$folder) {
  foreach ($c in $script:fake.Values) { if (-not $c.done -and $c.lane.worktree -eq $folder) { return @{ stage = 1 } } }
  return $null
}
function Send-LaneControl($lane, [string]$name) {
  $dir = Join-Path ([string]$lane.worktree) '.ai\relay'
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [IO.File]::WriteAllText((Join-Path $dir $name), '', $utf8)
  $script:controlsSent += ,"$($lane.task):$name"
  if ($name -eq 'STOP' -and $script:fake.Contains([string]$lane.task) -and -not $script:fake[[string]$lane.task].done) { Finish-FakeChild $script:fake[[string]$lane.task] 'stopped' }
}
$script:realStartLaneRelay = ${function:Start-LaneRelay}   # (T-048: the real one, to see its arguments)
function Start-LaneRelay($lane) {
  $task = [string]$lane.task
  $ticks = $(if ($script:ticks.ContainsKey($task)) { [int]$script:ticks[$task] } else { 1 })
  if ([int]$lane.fix -ge 1) {   # T-048: the lane's relay started again for its fix pass: what the run relay left for it
    $fw = [string]$lane.worktree; $ti = $null; try { $ti = Read-LaneFixInfo $fw } catch {}
    $script:fixStarts += ,[ordered]@{ task = $task; fix = [int]$lane.fix; mergeHead = (Test-LaneMergeHead $fw); oldResult = (Test-Path -LiteralPath (Join-Path $fw '.ai\relay\lane-result.json'))
      files = (@($ti.files) -join ','); unmerged = ((G $fw @('diff', '--name-only', '--diff-filter=U')) -replace '\r?\n', ','); laneState = [string]$lane.state; outcome = [string]$lane.outcome
      log = [IO.File]::ReadAllText((Join-Path $fw '.ai\LOG.md')); decisions = [IO.File]::ReadAllText((Join-Path $fw '.ai\DECISIONS.md')); state = [IO.File]::ReadAllText((Join-Path $fw '.ai\STATE.md')) }
    $ticks = 1
  }
  $script:fake[$task] = @{ lane = $lane; ticks = $ticks; done = $false }
  $alive = @($script:fake.Values | Where-Object { -not $_.done }).Count
  $wts = @((G $script:Folder @('worktree', 'list')) -split "`r?`n" | Where-Object { $_ }).Count - 1
  if ($alive -gt $script:maxAlive) { $script:maxAlive = $alive }
  if ($wts -gt $script:maxWorktrees) { $script:maxWorktrees = $wts }
  $script:startLog += ,[ordered]@{ task = $task; lane = [int]$lane.k; aliveNow = $alive; worktrees = $wts; mergedTasks = (Merge-Tasks $script:Folder); onBranch = (G $script:Folder @('rev-parse', '--abbrev-ref', 'HEAD')) }
  $lane.terminal = "term-$task"; $lane.tab = "tab-$task"; $lane.born = 1
  return $lane
}
# The test's clock: each wait is one tick; a lane relay finishes when its ticks run out.
function Wait-LaneStep {
  $script:tickCount++
  if ($script:tickCount -gt 80) { throw 'the lane loop never ended (more than 80 ticks)' }
  if ($script:onTick) { & $script:onTick $script:tickCount }
  foreach ($k in @($script:fake.Keys)) {
    $c = $script:fake[$k]
    if ($c.done) { continue }
    $c.ticks--
    if ($c.ticks -le 0) { Finish-FakeChild $c }
  }
  return @{ action = 'wait'; task = $null }
}
# What a lane's agents do in its worktree: files, a LOG line, a DECISIONS entry, edits to STATE and HANDOFF (which must
# never reach the run), a note for the handoff, then the lane relay's result file.
function Finish-FakeChild($c, [string]$state = '') {
  if ([int]$c.lane.fix -ge 1 -and $state -ne 'stopped') { Finish-FakeFix $c; return }
  $c.done = $true
  $wt = [string]$c.lane.worktree; $task = [string]$c.lane.task
  $plan = $(if ($script:work.ContainsKey($task)) { $script:work[$task] } else { @{} })
  $script:finishOrder += ,$task
  if (-not $state) { $state = $(if ($plan.state) { [string]$plan.state } else { 'done' }) }
  if ($state -ne 'stopped') {
    foreach ($f in @($plan.files)) { if ($f) { [IO.File]::AppendAllText((Join-Path $wt $f), "changed by $task`n", $utf8) } }
    if ($plan.shared) { [IO.File]::WriteAllText((Join-Path $wt 'shared.txt'), "$($plan.shared)`nline2`n", $utf8) }
    $st = Join-Path $wt '.ai\STATE.md'; $s = [IO.File]::ReadAllText($st) -replace '(?m)^Updated:.*$', "Updated: lane $task edit"
    [IO.File]::WriteAllText($st, $s, $utf8)
    [IO.File]::AppendAllText((Join-Path $wt '.ai\HANDOFF.md'), "lane $task handoff edit`n", $utf8)
    [IO.File]::AppendAllText((Join-Path $wt '.ai\LOG.md'), "2026-12-06 10:0$($script:finishOrder.Count) | lane-agent | executor | $task | did $task`n", $utf8)
    # a lane's agent takes the next free id of its own copy: the lanes that started together both write D-090
    $dtxt = [IO.File]::ReadAllText((Join-Path $wt '.ai\DECISIONS.md')); $dmax = 0
    foreach ($m in [regex]::Matches($dtxt, '(?m)^##\s+D-(\d+)')) { if ([int]$m.Groups[1].Value -gt $dmax) { $dmax = [int]$m.Groups[1].Value } }
    $did = 'D-{0:000}' -f ($dmax + 1)
    [IO.File]::AppendAllText((Join-Path $wt '.ai\DECISIONS.md'), "`n## $did Lane decision of $task $dash active`n2026-12-06 $([char]0x00B7) lane-agent $([char]0x00B7) task: $task`nDecision: from $task. See $did.`n", $utf8)
    $tf = Get-TaskFile $wt $task
    [IO.File]::AppendAllText($tf.FullName, "`nNotes: lane decision $did ($task)`n", $utf8)
  }
  New-Item -ItemType Directory -Path (Join-Path $wt '.ai\relay\lanes') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $wt ".ai\relay\lanes\$task.md"), "# Handoff - lane note of $task`nTask: $task   Result: done`nDid: $task's work`n", $utf8)
  if ($plan.untracked) { [IO.File]::WriteAllText((Join-Path $wt $plan.untracked), 'left behind', $utf8) }
  if ($state -ne 'stopped') {
    [void](G $wt @('add', '--', '.ai/STATE.md', '.ai/HANDOFF.md', '.ai/LOG.md', '.ai/DECISIONS.md', '.ai/tasks'))
    foreach ($f in @($plan.files) + @($(if ($plan.shared) { 'shared.txt' }))) { if ($f) { [void](G $wt @('add', '--', $f)) } }
    [void](G $wt @('-c', 'user.name=lane', '-c', 'user.email=lane@x', 'commit', '-q', '-m', "[lane-agent] ${task}: work"))
  }
  $verdict = $(if ($state -eq 'done') { 'APPROVED' } elseif ($state -eq 'not approved') { 'CHANGES_REQUESTED' } else { '' })
  $o = [ordered]@{ task = $task; state = $state; verdict = $verdict; rounds = 0; why = [string]$plan.why; head = ''; lane = [int]$c.lane.k; finished = (Get-Date).ToString('o') }
  [IO.File]::WriteAllText((Join-Path $wt '.ai\relay\lane-result.json'), ($o | ConvertTo-Json -Compress), $utf8)
}

# T-048: what a lane's relay does in its fix round, from $script:fixWork[task] = @{ resolve = text of shared.txt; state; commit; runMoves }
function Finish-FakeFix($c) {
  $c.done = $true
  $wt = [string]$c.lane.worktree; $task = [string]$c.lane.task
  $plan = $(if ($script:fixWork.ContainsKey($task)) { $script:fixWork[$task] } else { @{} })
  $state = $(if ($plan.state) { [string]$plan.state } else { 'done' })
  $script:finishOrder += ,"$task(fix)"
  if ($plan.resolve) {
    [IO.File]::WriteAllText((Join-Path $wt 'shared.txt'), [string]$plan.resolve, $utf8)
    [void](G $wt @('add', '--', 'shared.txt'))
    if ($plan.commit -ne $false) { [void](G $wt @('-c', 'user.name=lane', '-c', 'user.email=lane@x', 'commit', '-q', '-m', "[lane-agent] ${task}: resolve the merge")) }
  }
  if ($plan.runMoves) {   # the run's branch moves on again while the lane fixes (another approved task was merged)
    [IO.File]::WriteAllText((Join-Path $script:Folder 'shared.txt'), [string]$plan.runMoves, $utf8)
    [void](G $script:Folder @('add', '--', 'shared.txt')); [void](G $script:Folder @('-c', 'user.name=run', '-c', 'user.email=run@x', 'commit', '-q', '-m', 'run moves on'))
  }
  $verdict = $(if ($state -eq 'done') { 'APPROVED' } elseif ($state -eq 'not approved') { 'CHANGES_REQUESTED' } else { '' })
  $o = [ordered]@{ task = $task; state = $state; verdict = $verdict; rounds = 1; why = [string]$plan.why; head = ''; lane = [int]$c.lane.k; finished = (Get-Date).ToString('o') }
  [IO.File]::WriteAllText((Join-Path $wt '.ai\relay\lane-result.json'), ($o | ConvertTo-Json -Compress), $utf8)
}

# ---------- helpers: a temp project (a real git repo), its task files, one queue run ----------
function New-Project([string]$name, [bool]$git = $true) {
  $p = Join-Path $tmp $name
  if (Test-Path $p) { Remove-Item -Recurse -Force $p }
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\tasks') -Force | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\relay') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.gitignore'), ".ai/relay/`n", $utf8)
  [IO.File]::WriteAllText((Join-Path $p '.ai\STATE.md'), "# State - proj`nUpdated: 2026-12-06 08:00 by test`nActive: none`n## Goal`nx`n## Status`n- one`n## Next`n- two`n", $utf8)
  [IO.File]::WriteAllText((Join-Path $p '.ai\HANDOFF.md'), "# Handoff - start`nTask: -`n", $utf8)
  [IO.File]::WriteAllText((Join-Path $p '.ai\LOG.md'), "2026-12-06 08:00 | test | planner | - | start`n", $utf8)
  [IO.File]::WriteAllText((Join-Path $p '.ai\DECISIONS.md'), "# Decisions`nActive: D-089 Base`n`n## D-089 Base $dash active`n2026-12-06 $([char]0x00B7) test`nDecision: x`n", $utf8)
  foreach ($f in @('a.txt', 'b.txt', 'c.txt', 'e.txt', 'f.txt', 'g.txt', 'h.txt')) { [IO.File]::WriteAllText((Join-Path $p $f), "$f`n", $utf8) }
  [IO.File]::WriteAllText((Join-Path $p 'shared.txt'), "line1 base`nline2`n", $utf8)
  return $p
}
function Write-Task([string]$project, [string]$id, [string]$title, [string]$files = '', [string]$header = '') {
  $t = "# $id $title $dash status: planned`r`n`r`n" + $(if ($header) { "$header`r`n`r`n" } else { '' }) + "## Goal`r`nSomething.`r`n`r`n## Acceptance criteria`r`n- [ ] it works`r`n" + $(if ($files) { "`r`n## Files`r`n$files`r`n" } else { '' })
  [IO.File]::WriteAllText((Join-Path $project ".ai\tasks\$id-x.md"), $t, $utf8)
}
function Commit-All([string]$p) {
  if (-not (Test-Path (Join-Path $p '.git'))) {
    [void](G $p @('init', '-q')); [void](G $p @('symbolic-ref', 'HEAD', 'refs/heads/main'))
    foreach ($kv in @(@('user.name', 'test'), @('user.email', 'test@x'), @('core.autocrlf', 'false'), @('core.safecrlf', 'false'))) { [void](G $p @('config', $kv[0], $kv[1])) }
  }
  [void](G $p @('add', '-A')); [void](G $p @('commit', '-q', '-m', 'start'))
}
function Start-Run([string]$project, [int]$lanes = 2) {
  $script:Folder = $project
  $script:relayDir = Join-Path $project '.ai\relay'
  $script:stopFile = Join-Path $script:relayDir 'STOP'; $script:pauseFile = Join-Path $script:relayDir 'PAUSE'
  $script:defaults = $script:testDefaults
  $script:sel = $selJson | ConvertFrom-Json
  $script:roleKinds = Merge-RoleKinds $null
  $script:teamShadow = @{}
  Set-RunTeam 'coding'
  $script:jobOf['refiner'] = 'Sharpen the task file.'
  $script:Stages = ($script:teamRoles | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ','
  $script:Loop = ($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ','
  $script:first = Parse-Stages $script:Stages
  $script:loopStages = Parse-Stages $script:Loop
  $script:runStagesBound = $false; $script:runLoopBound = $false
  $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
  $script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}
  $script:overrides = [ordered]@{}; $script:projProfile = $null; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
  $script:currentTask = ''; $script:relayStart = Get-Date; $script:round = 0
  $script:queueList = New-Object System.Collections.ArrayList
  $script:calls = @(); $script:asked = @(); $script:answers = @(); $script:outcome = @{}
  $script:onJob = $null; $script:queueHeld = $false; $script:queueStopped = ''
  $script:Tasks = ''; $script:Overnight = $false; $script:PauseOnUnapproved = $false; $script:MaxRounds = 1
  $script:untilAt = [datetime]::MaxValue
  $script:Lanes = $lanes; $script:LaneOf = ''
  # lane state of one run
  $script:laneRecs = New-Object System.Collections.ArrayList; $script:laneHeld = @{}; $script:laneHeldTask = ''; $script:laneDeadSince = @{}
  $script:lanesN = 1
  $script:fake = [ordered]@{}; $script:ticks = @{}; $script:work = @{}; $script:tickCount = 0; $script:onTick = $null
  $script:maxAlive = 0; $script:maxWorktrees = 0; $script:startLog = @(); $script:finishOrder = @(); $script:tabsClosed = @()
  $script:fixStarts = @(); $script:fixWork = @{}
  $script:controlsSent = @(); $script:pauseLanes = @(); $script:gitLog = @(); $script:planUsed = $null; $script:freeRam = $null; $script:mergeObs = @()
  $script:laneWaitSeconds = 0; $script:lanePauseSeconds = 0; $script:onStatus = $null; $script:ccCalls = @()
  Reset-JobSel
  Initialize-RunContext
}
# Run-Queue with the host output captured as lines (and what it returns dropped).
function Run-Lanes {
  $script:outLines = @()
  Run-Queue 6>&1 | Where-Object { $_.PSObject.Properties['MessageData'] } | ForEach-Object { $script:outLines += [string]$_.MessageData.Message } | Out-Null
  return $script:outLines
}
function Summary([string]$p) { return (($script:queueList | ForEach-Object { "$($_.id)=$($_.state)" }) -join ' ') }
$mergeReal = ${function:Merge-Lane}
function Merge-Lane($lane, $result) {
  $f = $script:Folder
  $o = [ordered]@{ task = [string]$lane.task; headBefore = (G $f @('rev-parse', 'HEAD')); statusBefore = (G $f @('status', '--porcelain')) }
  $r = & $mergeReal $lane $result
  $o.ok = [bool]$r.ok; $o.headAfter = (G $f @('rev-parse', 'HEAD')); $o.statusAfter = (G $f @('status', '--porcelain'))
  $o.diffClean = (Gok $f @('diff', '--quiet', 'HEAD')); $o.mergeHead = (Test-Path (Join-Path $f '.git\MERGE_HEAD'))
  $script:mergeObs += ,$o
  return $r
}
function Merge-Tasks([string]$p) { return ((@((G $p @('log', '--merges', '--reverse', '--format=%s')) -split "`r?`n" | Where-Object { $_ }) | ForEach-Object { if ($_ -match '\] (T-\d+): merge lane (\d+)') { "$($Matches[1])/l$($Matches[2])" } }) -join ' ') }
function Forbidden-Git { return @($script:gitLog | Where-Object { $_ -match '\b(rebase|push|reset|stash|clean)\b' -or $_ -cmatch '--force|(^| )-f( |$)' -or $_ -cmatch 'branch .*-D' }).Count }
function Branches([string]$p) { return ((G $p @('branch', '--list', 'relay/lane-*', '--format=%(refname:short)')) -split "`r?`n" | Where-Object { $_ }) }

try {
  New-Item -ItemType Directory -Path $userTeams, $builtTeams, $script:usageDir -Force | Out-Null
  # =========================================================================
  Write-Host "`n[1] decisions, LOG, STATE, HANDOFF (pure)" -ForegroundColor Cyan
  $log = Get-LaneAddedLog "L1`nL2`n" "L1`nL2`n2026-12-06 10:00 | a | executor | T-1 | did a`n  stray`n" "L1`nL2`n2026-12-06 09:00 | x | y | - | z`n"
  Check 'LOG: the lane''s one new dated line' ($log -join '|') '2026-12-06 10:00 | a | executor | T-1 | did a'
  $log = Get-LaneAddedLog "L1`n" "L1`n2026-12-06 10:00 | a | b | T-1 | x`n2026-12-06 10:00 | a | b | T-1 | x`n" "L1`n2026-12-06 10:00 | a | b | T-1 | x`n"
  Check 'LOG: a line already in the run''s LOG is not added twice' $log.Count 0
  $log = Get-LaneAddedLog "L1`nL2`n" "(2 earlier lines moved to archive)`n2026-12-06 10:00 | a | b | T-1 | new`n" "L1`nL2`n"
  Check 'LOG: a compacted lane LOG adds only its new line' ($log -join '|') '2026-12-06 10:00 | a | b | T-1 | new'
  $dec = Get-LaneDecisions "# D`nActive: D-001 X`n`n## D-001 First $dash active`n2026 $([char]0x00B7) a`nDecision: x`n`n## D-002 Second $dash superseded by D-003`nbody`n`n## D-003 Third $dash active`nDepends on D-002.`n"
  Check 'decisions: three entries' "$(@($dec).Count)" '3'
  Check 'decisions: ids, titles and status' (($dec | ForEach-Object { "$($_.id):$($_.title):$($_.status)" }) -join ' | ') '1:First:active | 2:Second:superseded by d-003 | 3:Third:active'
  Check 'decisions: an entry''s text is its lines' ($dec[2].text) "## D-003 Third $dash active`nDepends on D-002."
  Check 'ids: all at once, no chain (4->5, 5->6)' (Update-LaneIds 'D-004 and D-005, D-009' @{ 4 = 5; 5 = 6 }) 'D-005 and D-006, D-009'
  $laneDec = @(Get-LaneDecisions "## D-089 Base $dash active`nx`n`n## D-090 Mine $dash active`nsee D-090 and D-089`n`n## D-091 Mine too $dash active`ndepends on D-090`n")
  $rn = Rename-LaneDecisions $laneDec @(89) 92
  Check 'renumber: after the run''s highest id, in the order written' (($rn.entries | ForEach-Object { "$($_.oldId)->$($_.id)" }) -join ' ') '90->93 91->94'
  Check 'renumber: a reference inside is moved too, an old one is not' (($rn.entries[0].text -split "`n")[1]) 'see D-093 and D-089'
  Check 'renumber: a reference to the lane''s other new entry' (($rn.entries[1].text -split "`n")[1]) 'depends on D-093'
  Check 'renumber: what was said' ($rn.said -join '; ') 'D-093 was lane D-090; D-094 was lane D-091'
  $rn2 = Rename-LaneDecisions $laneDec @(89) 89
  Check 'no clash: the ids stay and nothing is said' "$(($rn2.entries | ForEach-Object { $_.id }) -join ',')|$(@($rn2.said).Count)" '90,91|0'
  $decText = "# Decisions`r`nActive: D-089 Base`r`n`r`n## D-089 Base $dash active`r`nx`r`n"
  $add = Add-LaneDecisions $decText @(@{ id = 90; text = "## D-090 Mine $dash active`nbody"; title = 'Mine'; status = 'active' }, @{ id = 91; text = "## D-091 Old $dash reverted`nb"; title = 'Old'; status = 'reverted' })
  Check 'DECISIONS: entries appended in the file''s line ends' ([bool]($add -match "(?s)D-089 Base.*## D-090 Mine .*active\r\nbody\r\n\r\n## D-091")) 'True'
  Check 'DECISIONS: the index line gets the active one only' (([regex]::Match($add, '(?m)^Active:.*$').Value) -replace "`r", '') "Active: D-089 Base $([char]0x00B7) D-090 Mine"
  Check 'DECISIONS: no LF-only line in a CRLF file' ([bool]($add -match "(?<!\r)\n")) 'False'
  $state = "# State - x`nUpdated: 2026-12-06 08:00 by test`nActive: none`n## Goal`nx`n## Status`n- one`n## Next`n- two`n"
  $s1 = Update-LaneStateBlock $state @('- lane 1 merged: T-001 (APPROVED, abc)') 'Updated: 2026-12-06 09:00 by ai-relay'
  Check 'STATE: the block sits under Status' (($s1 -split "`n")[5..8] -join '|') '## Status|<!-- relay lanes -->|- lane 1 merged: T-001 (APPROVED, abc)|<!-- /relay lanes -->'
  Check 'STATE: the Updated line is replaced' (($s1 -split "`n")[1]) 'Updated: 2026-12-06 09:00 by ai-relay'
  $s2 = Update-LaneStateBlock $s1 @('- lane 1 merged: T-001 (APPROVED, abc)', '- lane 2 merged: T-002 (APPROVED, def)')
  Check 'STATE: a second fold replaces the block (one block, two lines)' "$(([regex]::Matches($s2, 'relay lanes -->')).Count)|$(([regex]::Matches($s2, 'merged: T-')).Count)" '2|2'
  Check 'STATE: the rest is untouched' ((($s2 -split "`n") | Where-Object { $_ -notmatch 'lanes|merged' }) -join '|') ((($s1 -split "`n") | Where-Object { $_ -notmatch 'lanes|merged' }) -join '|')
  $many = @(1..70 | ForEach-Object { "- lane $_ merged: T-$_ (APPROVED, x)" })
  $s3 = Update-LaneStateBlock $state $many
  Check 'STATE: never longer than 60 lines (older lanes are folded into one line)' ((@($s3 -split "`n" | Where-Object { $_ -ne '' }).Count -le 60)) 'True'
  Check 'STATE: ... the newest lane is still named' ([bool]($s3 -match 'lane 70 merged')) 'True'
  $s4 = Update-LaneStateBlock $s1 @()
  Check 'STATE: no lanes: the block goes away' ([bool]($s4 -match 'relay lanes')) 'False'
  $note = (@('# Handoff - x') + @(1..100 | ForEach-Object { "line $_" })) -join "`n"
  $h = Format-LaneHandoff 2 'T-002' '2026-12-06 10:00' $note @('T-001 (lane 1)', 'T-002 (lane 2)') "`r`n"
  Check 'HANDOFF: at most 40 lines' ((@($h -split "`r`n").Count -le 40)) 'True'
  Check 'HANDOFF: the first line names the lane merge' (($h -split "`r`n")[0]) '# Handoff - 2026-12-06 10:00 from ai-relay (lane 2 merge) -> next: anyone'
  Check 'HANDOFF: the merged lanes are listed at the end' (($h -split "`r`n")[-1]) 'Lanes merged this run: T-001 (lane 1), T-002 (lane 2)'
  Check 'HANDOFF: a cut says where the whole note is' ([bool]($h -match 'full note: \.ai/relay/lanes/T-002\.md')) 'True'
  $h0 = Format-LaneHandoff 1 'T-003' '2026-12-06 10:00' '' @() "`n"
  Check 'HANDOFF: no note from the lane: said' ([bool]($h0 -match 'the lane left no note')) 'True'
  # N2: the note an agent wrote starts like a HANDOFF of its own (heading, Task: line): those are the relay's here
  $hn = Format-LaneHandoff 2 'T-002' '2026-12-06 10:00' "`n# Handoff - 2026-12-06 12:20 from claude-cli/haiku (executor) -> next: reviewer`nTask: T-002   Result: done`n`nDid: the work`n## Watch out`n- x`n" @() "`n"
  $hnl = @($hn -split "`n")
  Check 'HANDOFF: the note''s own heading and Task: line are left out (one of each, the relay''s)' "$(@($hnl | Where-Object { $_ -match '^# ' }).Count)|$(@($hnl | Where-Object { $_ -match '^Task:' }).Count)|$($hnl[1])|$($hnl[3])" '1|1|Task: T-002   Result: done|Did: the work'
  Check 'HANDOFF: a heading further down the note stays' ([bool]($hn -match '(?m)^## Watch out$')) 'True'
  $hn2 = Format-LaneHandoff 1 'T-004' '2026-12-06 10:00' "## T-004 lane note`n`nTask: T-004`nDid: y`n" @() "`n"
  Check 'HANDOFF: a ## heading and a Task: line after a blank line lead the note too' (@($hn2 -split "`n")[3]) 'Did: y'
  # N6: one title and one Task: line are left out, no more: a section heading after them, or one that leads the note, stays
  $h6 = Format-LaneHandoff 1 'T-005' '2026-12-06 10:00' "# Handoff - x`nTask: T-005   Result: done`n`n## Did`n- built x`n" @() "`n"
  Check 'HANDOFF: after the note''s title and Task: line its "## Did" stays (N6)' ((@($h6 -split "`n")[3..4]) -join '|') '## Did|- built x'
  $h7 = Format-LaneHandoff 1 'T-005' '2026-12-06 10:00' "`n## Did`n- built x`n" @() "`n"
  Check 'HANDOFF: a note that starts with a section heading keeps it (N6)' ((@($h7 -split "`n")[3..4]) -join '|') '## Did|- built x'
  $h8 = Format-LaneHandoff 1 'T-005' '2026-12-06 10:00' "## Handoff - lane note`n## Did`n- built x`n" @() "`n"
  Check 'HANDOFF: a ## heading that names the handoff is a title; the heading after it stays (N6)' ((@($h8 -split "`n")[3..4]) -join '|') '## Did|- built x'
  $h9 = Format-LaneHandoff 1 'T-005' '2026-12-06 10:00' "Task: T-005   Result: done`n## Did`n- built x`n" @() "`n"
  Check 'HANDOFF: a Task: line with no title is left out too; the heading after it stays (N6)' ((@($h9 -split "`n")[3..4]) -join '|') '## Did|- built x'
  Check 'lane path: next to the project' (Get-LanePath 'C:\x\proj' 1 @()) 'C:\x\proj-lane1'
  $busy = Join-Path $tmp 'busy'; $null = New-Item -ItemType Directory -Path "$busy-lane1" -Force
  Check 'lane path: a folder that is not ours is never used' (Get-LanePath $busy 1 @()) "$busy-lane1-2"
  Check 'lane path: ... but our own is' (Get-LanePath $busy 1 @("$busy-lane1")) "$busy-lane1"
  Check 'the report rows' ((Format-LaneReport @([ordered]@{ k = 1; task = 'T-001'; branch = 'relay/lane-1-t-001'; state = 'merged'; sha = 'abc'; outcome = 'merged abc'; worktree = (Join-Path $tmp 'nowhere') })) -join '|') '- T-001: lane 1, branch relay/lane-1-t-001, merged abc'

  # =========================================================================
  Write-Host "`n[2] which task starts now (Get-NextLaneTask) and Get-QueuePlan with lanes running" -ForegroundColor Cyan
  function Qe([string]$id, [string]$state = 'pending', [string[]]$deps = @(), [bool]$alone = $false) { return [ordered]@{ id = $id; state = $state; depends = $deps; laneAlone = $alone } }
  function Li([string]$id, [string]$files, [bool]$solo = $false, [bool]$hasFiles = $true) { return @{ id = $id; depends = @(); solo = $solo; hasFiles = $hasFiles; paths = [string[]]@($files -split ','); sharedPath = ''; sharedWhy = '' } }
  $info = @{ 'T-001' = (Li 'T-001' 'a.txt'); 'T-002' = (Li 'T-002' 'b.txt'); 'T-003' = (Li 'T-003' 'c.txt'); 'T-004' = (Li 'T-004' 'a.txt') }
  function Nx($q, [string[]]$running, [int]$n, $inf = $info) { $r = Get-NextLaneTask $q $running $n $inf; return "$($r.how):$(if ($r.task) { $r.task.id })" }
  $q = @((Qe 'T-001'), (Qe 'T-002'), (Qe 'T-003'), (Qe 'T-004'))
  Check 'nothing running: the first shareable task goes to a lane' (Nx $q @() 2) 'lane:T-001'
  $q[0].state = 'running'
  Check 'one running: the next disjoint task goes too' (Nx $q @('T-001') 2) 'lane:T-002'
  $q[1].state = 'running'
  Check 'two running, two at once: wait' (Nx $q @('T-001', 'T-002') 2) 'wait:'
  Check 'two running, three at once: the third' (Nx $q @('T-001', 'T-002') 3) 'lane:T-003'
  $q[1].state = 'done'
  $q[2].state = 'pending'
  Check 'T-001 running, T-002 done: T-003 goes' (Nx $q @('T-001') 2) 'lane:T-003'
  $q[2].state = 'running'
  Check 'T-004 overlaps the running T-001: it waits' (Nx $q @('T-001', 'T-003') 3) 'wait:'
  $q[0].state = 'done'
  Check 'T-001 done: T-004 may go (T-003 still runs)' (Nx $q @('T-003') 2) 'lane:T-004'
  $q[2].state = 'done'
  Check 'nothing running, one left: it goes to a lane' (Nx $q @() 2) 'lane:T-004'
  $q[3].state = 'done'
  Check 'nothing pending: none' (Nx $q @() 2) 'none:'
  # order: an overlapping earlier task keeps its place
  $q = @((Qe 'T-001' 'running'), (Qe 'T-004'), (Qe 'T-002'))
  Check 'the later disjoint task goes past a waiting overlapping one' (Nx $q @('T-001') 3) 'lane:T-002'
  $info5 = @{ 'T-001' = (Li 'T-001' 'a.txt'); 'T-002' = (Li 'T-002' 'b.txt'); 'T-005' = (Li 'T-005' 'a.txt,b.txt') }
  $q = @((Qe 'T-001' 'running'), (Qe 'T-005'), (Qe 'T-002'))
  Check 'but not past an earlier task it overlaps' (Nx $q @('T-001') 3 $info5) 'wait:'
  $q = @((Qe 'T-005'), (Qe 'T-002'))
  Check 'an earlier task it overlaps keeps the later one back' (Nx $q @('T-009') 3 $info5) 'lane:T-005'
  $q = @((Qe 'T-001' 'done'), (Qe 'T-005'), (Qe 'T-002'))
  Check 'T-005 first, T-002 overlaps it: only T-005 starts' (Nx $q @() 3 $info5) 'lane:T-005'
  $q[1].state = 'running'
  Check '... and T-002 waits for it' (Nx $q @('T-005') 3 $info5) 'wait:'
  # tasks that cannot share
  $infoN = @{ 'T-001' = (Li 'T-001' 'a.txt'); 'T-002' = (Li 'T-002' '' $false $false); 'T-003' = (Li 'T-003' 'c.txt'); 'T-006' = (Li 'T-006' 'f.txt' $true) }
  $q = @((Qe 'T-002'), (Qe 'T-003'))
  Check 'no Files list, nothing running: runs in place' (Nx $q @() 2 $infoN) 'place:T-002'
  Check 'no Files list, a lane running: waits for it' (Nx $q @('T-001') 2 $infoN) 'wait:'
  $q = @((Qe 'T-006'), (Qe 'T-003'))
  Check 'Lane: solo runs in place' (Nx $q @() 2 $infoN) 'place:T-006'
  $q = @((Qe 'T-001' 'pending' @() $true), (Qe 'T-003'))
  Check 'a task that must run alone (conflict, lost lane): in place' (Nx $q @() 2 $infoN) 'place:T-001'
  Check '... and the next one waits behind it while a lane runs' (Nx $q @('T-009') 2 $infoN) 'wait:'
  $q = @((Qe 'T-004' 'pending' @('T-001')), (Qe 'T-001' 'running'))
  Check 'not ready (its dependency runs): waits' (Nx $q @('T-001') 2) 'wait:'
  $q = @((Qe 'T-004' 'pending' @('T-001')), (Qe 'T-001' 'not approved'))
  Check 'nothing running and it never can start: the first ready task would go, none ready: wait (the caller ends)' (Nx $q @() 2) 'wait:'
  Check 'no deadlock: an earlier task that depends on a later one' (Nx @((Qe 'T-001' 'pending' @('T-003')), (Qe 'T-003')) @() 2) 'lane:T-003'
  # Get-QueuePlan keeps tasks pending while lanes run
  $l1 = New-Object System.Collections.ArrayList
  [void]$l1.Add((Qe 'T-001' 'running')); [void]$l1.Add((Qe 'T-002' 'pending' @('T-001')))
  $st0 = { param($id) '' }
  $r = Get-QueuePlan $l1 $st0 @('T-001')
  Check 'Get-QueuePlan: with T-001 in a lane, T-002 stays pending' "$($l1[1].state)|$($r -eq $null)" 'pending|True'
  $r = Get-QueuePlan $l1 $st0
  Check 'Get-QueuePlan: without lanes it is blocked, as before' $l1[1].state 'blocked'

  # =========================================================================
  Write-Host "`n[3] the switch: no -Lanes / -Lanes 1 is today's queue run (golden)" -ForegroundColor Cyan
  $script:laneCalls = @()
  $saved = @{}
  foreach ($fn in @('Step-LaneQueue', 'Start-Lane', 'New-LaneWorktree', 'Merge-Lane', 'Show-LaneInfo', 'Get-LaneRepoOk', 'Invoke-LaneGit', 'Repair-LaneRecords', 'Save-LanePrereqs')) {
    $saved[$fn] = (Get-Item "function:$fn").ScriptBlock
    Set-Item -Path "function:$fn" -Value ([scriptblock]::Create("`$script:laneCalls += '$fn'; throw 'a lane function ran in a run without lanes: $fn'"))
  }
  function New-GoldenProject {
    $p = New-Project 'golden' $false
    Write-Task $p 'T-001' 'First thing' 'a.txt' 'Labels: size=S, risk=low'
    Write-Task $p 'T-002' 'Second thing' 'b.txt' "Labels: kind=logic, size=M, risk=low`r`nRelay: executor=codex:sol@high, tester=claude:haiku"
    Write-Task $p 'T-003' 'Third thing' 'c.txt' ''
    return $p
  }
  function Get-GoldenRun([int]$lanes, $defaults = $null) {
    $p = New-GoldenProject
    Start-Run $p $lanes
    $script:defaults = $defaults
    $script:Tasks = 'T-001,T-002,T-003'
    $script:outcome['T-002'] = 'CHANGES_REQUESTED'
    $script:answers = @('y', 'n')
    Run-Queue 6>$null | Out-Null
    return [ordered]@{ tasksRun = @($script:calls); asked = @($script:asked) }
  }
  function ConvertTo-AsciiJson($obj) {
    $j = ConvertTo-Json -InputObject $obj -Depth 8
    return [regex]::Replace($j, '[^\x00-\x7F]', [Text.RegularExpressions.MatchEvaluator] { param($m) '\u{0:x4}' -f [int][char]$m.Value })
  }
  $golden = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\queue-golden.json')) | ConvertFrom-Json
  foreach ($case in @(@('no -Lanes, no setting', 0, $null), @('-Lanes 1', 1, $null), @('relay-defaults lanes: 1', 0, ([pscustomobject]@{ lanes = 1 })))) {
    $g = (ConvertTo-AsciiJson (Get-GoldenRun $case[1] $case[2])) | ConvertFrom-Json
    foreach ($part in @('tasksRun', 'asked')) {
      Check "$($case[0]): Run-Job calls ($part) equal the golden" (ConvertTo-Json -InputObject @($g.$part) -Depth 8 -Compress) (ConvertTo-Json -InputObject @($golden.$part) -Depth 8 -Compress)
    }
    Check "$($case[0]): no lane function ran, no git worktree call" "$(@($script:laneCalls).Count)|$(@($script:gitLog | Where-Object { $_ -match 'worktree' }).Count)" '0|0'
  }
  Check 'lanes 0 and 1 are one lane: Get-EffectiveLanes' "$(Get-EffectiveLanes)" '1'
  $Lanes = 3; Check '-Lanes 3: three' "$(Get-EffectiveLanes)" '3'
  $Lanes = 99; Check '-Lanes 99: at most 8' "$(Get-EffectiveLanes)" '8'
  $Lanes = 0; $script:defaults = [pscustomobject]@{ lanes = 4 }; Check 'relay-defaults lanes: 4 with no -Lanes' "$(Get-EffectiveLanes)" '4'
  $Lanes = 2; Check '-Lanes wins over the defaults' "$(Get-EffectiveLanes)" '2'
  $LaneOf = 'C:\x'; Check 'a lane relay never has lanes of its own' "$(Get-EffectiveLanes)" '1'
  $LaneOf = ''; $Lanes = 0; $script:defaults = $null
  foreach ($fn in $saved.Keys) { Set-Item -Path "function:$fn" -Value $saved[$fn] }   # the real lane functions again

  Write-Host "  -Lanes 2 outside a git repository: one task at a time, said" -ForegroundColor DarkGray
  $p = New-GoldenProject
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $out = Run-Lanes
  Check 'not a git repository: said' ([bool](($out -join "`n") -match 'is not a git repository, so the tasks run one at a time')) 'True'
  Check 'not a git repository: the queue list says one at a time (N1)' ([bool](($out -join "`n") -match 'Queue \(2 tasks, one at a time\):')) 'True'
  Check 'not a git repository: both ran in place' "$(($script:calls | ForEach-Object { $_.task }) -join ',')|$(Summary $p)" 'T-001,T-002|T-001=done T-002=done'

  # =========================================================================
  Write-Host "`n[4] lanes in a git repo: A, B, C disjoint and D overlapping A, -Lanes 2" -ForegroundColor Cyan
  $p = New-Project 'main4'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'; Write-Task $p 'T-003' 'C' 'c.txt'; Write-Task $p 'T-004' 'D' 'a.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002,T-003,T-004'
  $script:ticks = @{ 'T-001' = 2; 'T-002' = 1; 'T-003' = 1; 'T-004' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') }; 'T-003' = @{ files = @('c.txt') }; 'T-004' = @{ files = @('a.txt') } }
  $script:answers = @('y')
  $out = Run-Lanes
  $text = $out -join "`n"
  Check 'all four tasks done' (Summary $p) 'T-001=done T-002=done T-003=done T-004=done'
  Check 'no task ran in place' "$(@($script:calls).Count)" '0'
  $n1Lanes = [bool]($text -match 'Queue \(4 tasks, up to 2 at once, in lanes\):'); $n1One = [bool]($text -match 'one at a time\):')   # (PS 5.1: not inside "$()")
  Check 'N1: the queue list says lanes, not "one at a time"' "$n1Lanes|$n1One" 'True|False'
  Check 'N1: the lane plan is shown without relay explain''s "planned here only" line' "$([bool]($text -match 'Lane plan for 4 tasks, up to 2 at once'))|$([bool]($text -match 'planned here only|nothing runs in parallel'))" 'True|False'
  $plan4 = Get-LanePlan (Get-LaneTasks $p @('T-001', 'T-002')) 2
  Check 'N1: relay explain keeps that line (Format-LanePlan without -InRun)' "$([bool](((Format-LanePlan $plan4) -join '|') -match 'nothing runs in parallel yet'))|$([bool](((Format-LanePlan $plan4 -InRun) -join '|') -match 'nothing runs'))" 'True|False'
  Check 'two lanes at once, never three (relays, worktrees)' "$($script:maxAlive)|$($script:maxWorktrees)" '2|2'
  $startD = @($script:startLog | Where-Object { $_.task -eq 'T-004' })[0]
  Check 'T-004 (overlaps T-001) started only after T-001 was merged' "$(@(($startD.mergedTasks -split ' ') | Where-Object { $_ -like 'T-001/*' }).Count)" '1'
  Check 'the others started while T-001 ran (T-002 with it, T-003 once T-002 was merged)' (($script:startLog | ForEach-Object { "$($_.task):$($_.aliveNow)" }) -join ' ') 'T-001:1 T-002:2 T-003:2 T-004:1'
  Check 'all four merged, in the order they finished' (((Merge-Tasks $p) -split ' ' | ForEach-Object { ($_ -split '/')[0] }) -join ',') ($script:finishOrder -join ',')
  Check 'T-002 finished first, T-001 and T-003 together, T-004 last' ($script:finishOrder -join ',') 'T-002,T-001,T-003,T-004'
  Check 'every merge is a --no-ff merge commit (two parents)' (@((G $p @('log', '--merges', '--format=%P')) -split "`r?`n" | Where-Object { ($_ -split ' ').Count -eq 2 }).Count) 4
  Check 'worktrees gone' (@((G $p @('worktree', 'list')) -split "`r?`n" | Where-Object { $_ }).Count) 1
  Check 'lane branches gone' "$(@(Branches $p).Count)" '0'
  Check 'lane folders gone' "$(@(Get-ChildItem $tmp -Directory -Filter 'main4-lane*').Count)" '0'
  Check 'the files of every lane are in the run' ((@('a.txt', 'b.txt', 'c.txt') | ForEach-Object { (Get-Content (Join-Path $p $_)) -join '|' }) -join ' ; ') 'a.txt|changed by T-001|changed by T-004 ; b.txt|changed by T-002 ; c.txt|changed by T-003'
  $logLines = @(Get-Content (Join-Path $p '.ai\LOG.md'))
  Check 'LOG: the start line, each lane''s own line once and one merge line each' "$($logLines.Count)|$(@($logLines | Where-Object { $_ -match 'lane-agent' }).Count)|$(@($logLines | Where-Object { $_ -match '\| ai-relay \| merge \|' }).Count)" '9|4|4'
  Check 'LOG: the lane''s line comes before its merge line' ([bool](($logLines -join "`n") -match 'lane-agent \| executor \| T-002 \| did T-002(\n.*)*\n.* \| ai-relay \| merge \| T-002')) 'True'
  $dec = @(Get-LaneDecisions (Get-Content (Join-Path $p '.ai\DECISIONS.md') -Raw))
  Check 'DECISIONS: base plus four, each lane''s D-090 under its own id' (($dec | ForEach-Object { $_.id }) -join ',') '89,90,91,92,93'
  $second = (Merge-Tasks $p) -split ' ' | Select-Object -Skip 1 -First 1
  $secondTask = ($second -split '/')[0]
  $tf = Get-TaskFile $p $secondTask
  Check 'DECISIONS: the second lane''s task file names its new id' ([bool](([IO.File]::ReadAllText($tf.FullName)) -match 'lane decision D-091 \(')) 'True'
  $firstTask = (((Merge-Tasks $p) -split ' ')[0] -split '/')[0]
  Check 'DECISIONS: the first lane keeps D-090 in its task file' ([bool](([IO.File]::ReadAllText((Get-TaskFile $p $firstTask).FullName)) -match 'lane decision D-090 \(')) 'True'
  Check 'DECISIONS: its text names the new id too' ([bool]((Get-Content (Join-Path $p '.ai\DECISIONS.md') -Raw) -match 'Decision: from T-\d+\. See D-091\.')) 'True'
  $st = [IO.File]::ReadAllText((Join-Path $p '.ai\STATE.md'))
  $nMerged = [regex]::Matches($st, '(?m)^- lane \d merged: T-00\d [(]APPROVED, ').Count
  $nMarks = [regex]::Matches($st, 'relay lanes -->').Count
  Check 'STATE: one lanes block listing every merged lane' "$nMerged|$nMarks" '4|2'
  Check 'STATE: no lane edit reached it' ([bool]($st -match 'lane T-')) 'False'
  Check 'STATE: not longer than 60 lines' ((@($st -split "`n" | Where-Object { $_ -ne '' }).Count -le 60)) 'True'
  $ho = [IO.File]::ReadAllText((Join-Path $p '.ai\HANDOFF.md'))
  $lastTask = (((Merge-Tasks $p) -split ' ')[-1] -split '/')[0]
  $hoHead = [bool]($ho -match 'from ai-relay [(]lane \d merge[)]')
  $hoNote = [bool]($ho -match ('Did: ' + $lastTask + '.s work'))
  $hoEdit = [bool]($ho -match 'handoff edit')
  $hoLong = (@($ho -split "`r?`n" | Where-Object { $_ -ne '' }).Count -le 40)
  Check 'HANDOFF: the last merge''s, at most 40 lines, no lane edit' "$hoHead|$hoNote|$hoEdit|$hoLong" 'True|True|False|True'
  Check 'HANDOFF: one heading and one Task: line (the lane note''s own are left out, N2)' "$(@($ho -split "`r?`n" | Where-Object { $_ -match '^# ' }).Count)|$(@($ho -split "`r?`n" | Where-Object { $_ -match '^Task:' }).Count)" '1|1'
  Check 'run tree is clean afterwards' (G $p @('status', '--porcelain')) ''
  Check 'no rebase, push, reset, stash, force or branch -D' "$(Forbidden-Git)" '0'
  Check 'lane tabs closed before their worktrees were removed' "$(($script:tabsClosed | Sort-Object -Unique) -join ',')" 'T-001,T-002,T-003,T-004'
  Check 'the lane''s note is kept in the run folder' (Test-Path (Join-Path $p '.ai\relay\lanes\T-001.md')) $true
  Check 'task files that were already committed are not committed again' "$(@((G $p @('log', '--format=%s')) -split "`r?`n" | Where-Object { $_ -match 'task file for its lane' }).Count)" '0'
  Check 'every merge went through (none aborted)' "$(@($script:mergeObs | Where-Object { -not $_.ok }).Count)" '0'
  $script:main4Conflicts = @($script:gitLog | Where-Object { $_ -match 'diff --name-only --diff-filter=U' }).Count
  $script:main4Aborted = @($script:gitLog | Where-Object { $_ -match ' merge --abort' }).Count
  Write-Host "  a task file the run has not committed yet is committed alone before its lane starts" -ForegroundColor DarkGray
  Write-Task $p 'T-009' 'New' 'a.txt'
  [IO.File]::AppendAllText((Join-Path $p 'b.txt'), "uncommitted edit of the user`n", $utf8)
  $script:Folder = $p
  $done = Save-LanePrereqs 'T-009'
  Check 'Save-LanePrereqs: the task file only' ($done -join ',') '.ai/tasks/T-009-x.md'
  Check '... as one commit by ai-relay' "$(G $p @('log', '-1', '--format=%an|%s'))" 'ai-relay|[ai-relay] T-009: task file for its lane'
  Check '... the user''s own uncommitted file is left alone' (G $p @('status', '--porcelain')) 'M b.txt'
  Check 'nothing to commit: nothing committed' "$(@(Save-LanePrereqs 'T-009').Count)" '0'
  [IO.File]::WriteAllText((Join-Path $p '.ai\tasks\T-009-x.md'), "# T-009 x $dash status: planned`nAKIA" + "ABCDEFGHIJKLMNOP`n", $utf8)   # (joined here: the kit's secret scan reads this file too)
  $threw = ''; try { [void](Save-LanePrereqs 'T-009') } catch { $threw = $_.Exception.Message }
  Check 'a task file that holds a secret is not committed' ([bool]($threw -match 'may hold secrets')) 'True'
  [void](G $p @('checkout', '--', '.ai/tasks/T-009-x.md')); [void](G $p @('checkout', '--', 'b.txt'))

  # =========================================================================
  Write-Host "`n[4b] the night branch is made once the queue is read, before the first lane starts (T-051, D-097)" -ForegroundColor Cyan
  $script:startLog = @()
  $p = New-Project 'night16'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:ticks = @{ 'T-001' = 1; 'T-002' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:answers = @('y')
  $script:nightBranch = 'relay/overnight-night16'; $script:nightBase = (G $p @('rev-parse', '--short', 'HEAD')); $script:pendingBranch = $true; $script:pendingBranchStrict = $true
  $out = Run-Lanes
  Check 'both lanes started on the night branch (the run was already on it), none on main' (($script:startLog | ForEach-Object { $_.onBranch }) -join ',') 'relay/overnight-night16,relay/overnight-night16'
  Check '... the branch is made, nothing is pending, the run is on it' "$($script:pendingBranch)|$(G $p @('rev-parse', '--abbrev-ref', 'HEAD'))" 'False|relay/overnight-night16'
  Check '... both tasks merged into the night branch, main has no merge commit' "$(Summary $p)|$((G $p @('log', 'main', '--merges', '--format=%s')).Length)|$(@((G $p @('log', 'relay/overnight-night16', '--merges', '--format=%s')) -split "`r?`n" | Where-Object { $_ }).Count)" 'T-001=done T-002=done|0|2'
  Check '... it said which branch it is on' "$([bool](($out -join ' ') -match 'overnight: now on branch relay/overnight-night16'))" 'True'

  # A STOP before the first lane: no branch is made and no lane starts.
  $p = New-Project 'night16-stop'
  Write-Task $p 'T-001' 'A' 'a.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001'; $script:answers = @('y')
  $script:ticks = @{ 'T-001' = 1 }; $script:work = @{ 'T-001' = @{ files = @('a.txt') } }
  $script:nightBranch = 'relay/overnight-night16s'; $script:pendingBranch = $true; $script:pendingBranchStrict = $true
  [IO.File]::WriteAllText($script:stopFile, '')
  $stopped = $false; try { Run-Lanes | Out-Null } catch { if ("$_" -eq 'STOPPED') { $stopped = $true } else { throw } }
  Check 'a STOP before the first lane: the run stops, no branch was made, no lane started' "$stopped|$(@((G $p @('branch', '--list', 'relay/overnight-*')) -split "`r?`n" | Where-Object { $_.Trim() }).Count)|$(@($script:startLog).Count)|$($script:pendingBranch)" 'True|0|0|True'
  Remove-Item $script:stopFile -Force -ErrorAction SilentlyContinue
  $script:pendingBranch = $false; $script:nightBranch = ''

  # =========================================================================
  Write-Host "`n[5] a lane leaves an untracked file; a lane is not approved" -ForegroundColor Cyan
  $p = New-Project 'main5'
  Write-Task $p 'T-001' 'E' 'e.txt'; Write-Task $p 'T-002' 'F' 'f.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:ticks = @{ 'T-001' = 1; 'T-002' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('e.txt'); untracked = 'scratch.tmp' }; 'T-002' = @{ files = @('f.txt'); state = 'not approved' } }
  $script:answers = @('y', 'n')
  $out = Run-Lanes
  $text = $out -join "`n"
  Check 'E done, F not approved' (Summary $p) 'T-001=done T-002=not approved'
  Check 'E was merged, F was not' (Merge-Tasks $p) 'T-001/l1'
  Check 'F''s change is not in the run' (((Get-Content (Join-Path $p 'f.txt')) -join '|')) 'f.txt'
  $lane1 = @($script:laneRecs | Where-Object { $_.task -eq 'T-001' })[0]
  $lane2 = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  $saidKept = [bool]($text -match 'worktree kept [(]dirty')
  Check 'E''s worktree is kept (an untracked file), said' "$(Test-Path $lane1.worktree)|$saidKept" 'True|True'
  Check 'E''s branch is kept with it' "$(@(Branches $p | Where-Object { $_ -eq $lane1.branch }).Count)" '1'
  Check 'F''s branch is kept, its (clean) worktree is gone' "$(@(Branches $p | Where-Object { $_ -eq $lane2.branch }).Count)|$(Test-Path $lane2.worktree)" '1|False'
  $rep = (Format-LaneReport @($script:laneRecs)) -join "`n"
  Check 'the report names the kept worktree and the not-approved branch' "$([bool]($rep -match 'T-001: lane 1, .*merged .*kept: dirty .*; worktree kept at '))|$([bool]($rep -match 'T-002: lane 2, branch .* not approved: branch kept'))" 'True|True'
  Check 'no rebase, push, reset, stash, force or branch -D' "$(Forbidden-Git)" '0'
  [void](G $p @('worktree', 'remove', '--force', $lane1.worktree))

  Write-Host "  a lane whose relay ended with an error is told as an error (N3)" -ForegroundColor DarkGray
  $p = New-Project 'main5b'
  Write-Task $p 'T-001' 'E' 'e.txt'; Write-Task $p 'T-002' 'F' 'f.txt'; Write-Task $p 'T-003' 'C' 'c.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002,T-003'
  $script:ticks = @{ 'T-001' = 1; 'T-002' = 1; 'T-003' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('e.txt'); state = 'error'; why = "boom`n   at line 7" }; 'T-002' = @{ files = @('f.txt') }; 'T-003' = @{ files = @('c.txt') } }
  $script:answers = @('y', 'n')
  $out = Run-Lanes
  $text = $out -join "`n"
  Check 'said as an error, with the first line of its why' ([bool]($text -match 'lane 1: T-001 ended with an error: boom\. Its branch relay/lane-1-t-001-\S+ is kept\.')) 'True'
  Check '... not as "was not approved ( after 0 fix round(s))"' ([bool]($text -match 'T-001 was not approved')) 'False'
  Check '... the question says so too (T-003 could still run)' "$(@($script:asked | Where-Object { $_ -match 'T-001 ended with an error in its lane\. \[n\]ext task anyway' }).Count)|$(@($script:asked | Where-Object { $_ -match 'not approved' }).Count)" '1|0'
  Check '... for the queue it counts as not approved; the others ran and merged' "$(Summary $p)|$(Merge-Tasks $p)" 'T-001=not approved T-002=done T-003=done|T-002/l2 T-003/l1'
  $laneE = @($script:laneRecs | Where-Object { $_.task -eq 'T-001' })[0]
  Check '... its branch is kept and the report row says error' "$(@(Branches $p | Where-Object { $_ -eq $laneE.branch }).Count)|$((Format-LaneReport @($laneE)) -replace '^.*branch \S+, ', '')" '1|error: boom; branch kept'
  Check '... the task says why' (@($script:queueList | Where-Object { $_.id -eq 'T-001' })[0].why) 'its lane ended with an error: boom'

  # =========================================================================
  Write-Host "`n[6] a real conflict: two lanes edit the same line of a file the tasks did not list" -ForegroundColor Cyan
  $p = New-Project 'main6'
  Write-Task $p 'T-001' 'G' 'g.txt'; Write-Task $p 'T-002' 'H' 'h.txt'; Write-Task $p 'T-003' 'C' 'c.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002,T-003'
  $script:ticks = @{ 'T-001' = 1; 'T-002' = 2; 'T-003' = 3 }
  $script:work = @{ 'T-001' = @{ files = @('g.txt'); shared = 'line1 from G' }; 'T-002' = @{ files = @('h.txt'); shared = 'line1 from H' }; 'T-003' = @{ files = @('c.txt') } }
  $script:onJob = { param($id) $script:atJob = @{ id = $id; head = (G $p @('rev-parse', 'HEAD')); status = (G $p @('status', '--porcelain')); merges = (Merge-Tasks $p); lanesRunning = @($script:fake.Values | Where-Object { -not $_.done }).Count } }
  $script:headAfterG = ''
  $script:answers = @('y')
  $out = Run-Lanes
  $text = $out -join "`n"
  Check 'all three done in the end (H last: it was put at the end of the queue)' (Summary $p) 'T-001=done T-003=done T-002=done'
  Check 'G and C merged as lanes; H ran again, alone, in place, after the others' "$(Merge-Tasks $p)|$(($script:calls | ForEach-Object { $_.task }) -join ',')" 'T-001/l1 T-003/l1|T-002'
  Check 'the conflict was said, after its fix round (which here does nothing), with the file' ([bool]($text -match 'T-002: conflict again after its fix round \(the merge was not finished in the lane')) 'True'
  Check 'H ran alone: no lane was running, the run''s tree was clean and had every merge' "$($script:atJob.lanesRunning)|$($script:atJob.status)|$($script:atJob.merges)" '0||T-001/l1 T-003/l1'
  $obs = @($script:mergeObs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'the aborted merge changed nothing: HEAD, tree, index as before, no MERGE_HEAD' "$($obs.ok)|$($obs.headAfter -eq $obs.headBefore)|$($obs.statusAfter -eq $obs.statusBefore)|$($obs.diffClean)|$($obs.mergeHead)" 'False|True|True|True|False'
  Check 'H''s run HEAD when it ran in place is the last merge' ($script:atJob.head) (G $p @('rev-parse', 'HEAD'))
  $laneH = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'H''s lane branch is intact (kept, H''s commit on it), its worktree removed' "$(@(Branches $p | Where-Object { $_ -eq $laneH.branch }).Count)|$(G $p @('log', '-1', '--format=%s', $laneH.branch))|$(Test-Path $laneH.worktree)" '1|[lane-agent] T-002: work|False'
  Check 'shared.txt is G''s (H''s edit never merged)' ((Get-Content (Join-Path $p 'shared.txt')) -join '|') 'line1 from G|line2'
  Check 'no MERGE_HEAD left' (Test-Path (Join-Path $p '.git\MERGE_HEAD')) $false
  Check 'the lane''s state says conflict' $laneH.state 'conflict'
  Check 'no rebase, push, reset, stash, --force, -f or branch -D' "$(Forbidden-Git)" '0'
  Check 'the merge was tried with --no-commit and aborted' "$(@($script:gitLog | Where-Object { $_ -match 'merge --no-ff --no-commit' }).Count -ge 3)|$(@($script:gitLog | Where-Object { $_ -match ' merge --abort' }).Count)" 'True|2'
  $script:onJob = $null

  Write-Host "  conflicts only in STATE/HANDOFF/LOG/DECISIONS are resolved, not aborted" -ForegroundColor DarkGray
  # In [4] every lane edited STATE's Updated: line and HANDOFF: from the second merge on those conflicted with the run's own
  # lines (git said so, and the merge still went through, the run's files kept as they were and written by the relay).
  Check '[4] git reported conflicts in the one-writer files and every merge still went through' "$($script:main4Conflicts -ge 1)|$($script:main4Aborted)" 'True|0'

  # =========================================================================
  Write-Host "`n[7] room: Claude's reserve (counting running lanes) and free RAM" -ForegroundColor Cyan
  $p = New-Project 'main7'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 3
  $script:Tasks = 'T-001,T-002'
  $script:ticks = @{ 'T-001' = 3; 'T-002' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:planUsed = 56; $script:answers = @('y')
  $out = Run-Lanes
  Check 'Claude at 56 %: the first lane starts (66), the second would be 76 > 75: held, said once' "$(@($script:startLog | Where-Object { $_.aliveNow -eq 2 }).Count -eq 0)|$(@($out | Where-Object { $_ -match 'lane held: Claude at 76 %, reserve 75 %' }).Count)" 'True|1'
  Check 'the held task started when the room was back, both done' (Summary $p) 'T-001=done T-002=done'
  Check 'never two lanes at once while the reserve was short' "$($script:maxAlive)" '1'
  Write-Host "  nothing running + a held task: it runs in place (no deadlock)" -ForegroundColor DarkGray
  $p = New-Project 'main7b'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:planUsed = 70; $script:answers = @('y')
  $out = Run-Lanes
  Check 'Claude over the reserve with nothing running: both ran in place, no worktree' "$(($script:calls | ForEach-Object { $_.task }) -join ',')|$(@($script:gitLog | Where-Object { $_ -match 'worktree add' }).Count)|$(Summary $p)" 'T-001,T-002|0|T-001=done T-002=done'
  $nHeld = @($out | Where-Object { $_ -match 'lane held' }).Count
  $nPlace = @($out | Where-Object { $_ -match 'runs in place [(]no deadlock[)]' }).Count
  Check '... said once, and that it runs in place' "$nHeld|$nPlace" '1|2'
  Write-Host "  free RAM under the floor" -ForegroundColor DarkGray
  $p = New-Project 'main7c'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:freeRam = 1.5; $script:answers = @('y')
  $out = Run-Lanes
  Check 'free RAM 1.5 GB < 3 GB: held, said once, ran in place' "$(@($out | Where-Object { $_ -match 'lane held: free RAM 1\.5 GB < 3 GB' }).Count)|$(($script:calls | ForEach-Object { $_.task }) -join ',')" '1|T-001,T-002'
  $env:RELAY_LANES_RAM_FLOOR_GB = '1'
  Check 'RELAY_LANES_RAM_FLOOR_GB moves the floor' "$((Test-LaneRoom 0).ok)" 'True'
  Remove-Item Env:RELAY_LANES_RAM_FLOOR_GB
  $script:freeRam = $null
  Check 'unknown free RAM and unknown Claude use: there is room' "$((Test-LaneRoom 3).ok)" 'True'

  # =========================================================================
  Write-Host "`n[8] STOP and PAUSE reach every running lane" -ForegroundColor Cyan
  $p = New-Project 'main8'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'; Write-Task $p 'T-003' 'C' 'c.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002,T-003'
  $script:ticks = @{ 'T-001' = 9; 'T-002' = 9; 'T-003' = 9 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:answers = @('y')
  $head0 = G $p @('rev-parse', 'HEAD')
  $lanesWith = { param($name) @($script:laneRecs | Where-Object { Test-Path (Join-Path $_.worktree ".ai\relay\$name") } | ForEach-Object { [string]$_.task }) }
  $script:pauseAfterResume = $null
  $script:onTick = { param($n)
    if ($n -eq 1) { [IO.File]::WriteAllText($script:pauseFile, '', $utf8) }
    if ($n -eq 2) { $script:pauseAfterResume = @(& $lanesWith 'PAUSE'); [IO.File]::WriteAllText($script:stopFile, '', $utf8) } }
  # the run pauses (its status says 'paused'): the lanes have PAUSE by then; you resume (PAUSE deleted)
  $script:onStatus = { param($state) if ($state -eq 'paused' -and (Test-Path $script:pauseFile)) { $script:pauseLanes = @(& $lanesWith 'PAUSE'); Remove-Item $script:pauseFile -Force } }
  $stopped = $false
  try { [void](Run-Lanes) } catch { if ($_.Exception.Message -eq 'STOPPED') { $stopped = $true } else { throw } }
  $out = $script:outLines
  Check 'PAUSE was forwarded to both lanes and the run paused' "$(($script:pauseLanes | Sort-Object) -join ',')" 'T-001,T-002'
  Check 'the run paused in the lane loop, never in Check-Controls'' own pause' "$(@($script:ccCalls | Where-Object { $_ -eq 'stop=False pause=True' }).Count)" '0'
  Check 'on resume PAUSE was taken away from the lanes again, said' "$(@($script:pauseAfterResume).Count)|$([bool](($out -join "`n") -match '(?m)^  resumed\.$'))" '0|True'
  Check 'STOP ended the run' "$stopped" 'True'
  Check 'STOP went to every running lane''s .ai/relay/STOP (and only to those)' "$(($script:controlsSent | Where-Object { $_ -match ':STOP$' } | Sort-Object) -join ',')" 'T-001:STOP,T-002:STOP'
  Check 'nothing was merged: the run''s HEAD is where it was' (G $p @('rev-parse', 'HEAD')) $head0
  Check 'worktrees and branches are kept' "$(@((G $p @('worktree', 'list')) -split "`r?`n" | Where-Object { $_ }).Count)|$(@(Branches $p).Count)" '3|2'
  Check 'the lanes are kept and said' "$(@($script:laneRecs | Where-Object { $_.state -eq 'kept' }).Count)|$([bool](($out -join "`n") -match 'lane 1: T-001 stopped: branch kept'))" '2|True'
  $rep = (Format-LaneReport @($script:laneRecs)) -join "`n"
  Check 'the report names both kept worktrees' "$(([regex]::Matches($rep, 'stopped: branch kept; worktree kept at ')).Count)" '2'
  Check 'no rebase, push, reset, stash, force or branch -D' "$(Forbidden-Git)" '0'
  foreach ($l in @($script:laneRecs)) { try { [void](G $p @('worktree', 'remove', '--force', $l.worktree)) } catch {} }
  Remove-Item $script:stopFile -Force -ErrorAction SilentlyContinue

  Write-Host "  STOP made while the run is paused (F1): it still reaches every lane, nothing is merged" -ForegroundColor DarkGray
  $p = New-Project 'main8b'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:ticks = @{ 'T-001' = 1; 'T-002' = 9 }   # T-001's relay ends (approved) in the tick the PAUSE comes in
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:answers = @('y')
  $head0 = G $p @('rev-parse', 'HEAD')
  $script:pausedBeats = 0
  $script:onTick = { param($n) if ($n -eq 1) { [IO.File]::WriteAllText($script:pauseFile, '', $utf8) } }
  $script:onStatus = { param($state) if ($state -eq 'paused') { $script:pausedBeats++; if ($script:pausedBeats -eq 2) { [IO.File]::WriteAllText($script:stopFile, '', $utf8) } } }
  $stopped = $false
  try { [void](Run-Lanes) } catch { if ($_.Exception.Message -eq 'STOPPED') { $stopped = $true } else { throw } }
  $out = $script:outLines; $text = $out -join "`n"
  Check 'STOP while paused ended the run after the (lane-aware) pause, not inside Check-Controls'' own pause' "$stopped|$($script:pausedBeats)|$(@($script:ccCalls) -join ';')" 'True|2|stop=True pause=True'
  Check 'PAUSE went to both lanes, then STOP to both' (@($script:controlsSent) -join ',') 'T-001:PAUSE,T-002:PAUSE,T-001:STOP,T-002:STOP'
  Check 'every lane''s .ai/relay holds STOP' ((& $lanesWith 'STOP') -join ',') 'T-001,T-002'
  Check 'nothing was merged: the run''s HEAD is where it was' (G $p @('rev-parse', 'HEAD')) $head0
  $s1 = @($script:laneRecs | Where-Object { $_.task -eq 'T-001' })[0]; $s2 = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'both kept: the lane approved just before STOP says so, the other stopped' "$($s1.state)|$($s1.outcome)|$($s2.state)|$($s2.outcome)" 'kept|approved, not merged (STOP): branch kept|kept|stopped: branch kept'
  Check '... both said' "$([bool]($text -match 'lane 1: T-001 approved, not merged \(STOP\): branch kept'))|$([bool]($text -match 'lane 2: T-002 stopped: branch kept'))" 'True|True'
  Check 'worktrees and branches are kept' "$(@((G $p @('worktree', 'list')) -split "`r?`n" | Where-Object { $_ }).Count)|$(@(Branches $p).Count)" '3|2'
  Check 'no "resumed."' ([bool]($text -match 'resumed\.')) 'False'
  Check 'a second Stop-LaneRelays does nothing (no lane runs any more)' "$(Stop-LaneRelays 6>&1 | Measure-Object | Select-Object -ExpandProperty Count)|$(@($script:controlsSent).Count)" '0|4'
  Check 'no rebase, push, reset, stash, force or branch -D' "$(Forbidden-Git)" '0'
  foreach ($l in @($script:laneRecs)) { try { [void](G $p @('worktree', 'remove', '--force', $l.worktree)) } catch {} }
  Remove-Item $script:stopFile, $script:pauseFile -Force -ErrorAction SilentlyContinue

  # =========================================================================
  Write-Host "`n[9] the run comes back: lanes in run.json, one live lane relay, one finished lane" -ForegroundColor Cyan
  $p = New-Project 'main9'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:ticks = @{ 'T-001' = 99; 'T-002' = 99 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:answers = @('y')
  $script:onTick = { param($n) if ($n -eq 1) { throw 'CRASH' } }
  try { [void](Run-Lanes) } catch { if ($_.Exception.Message -ne 'CRASH') { throw } }
  Check 'both lanes had started when the run went down' "$(@($script:laneRecs | Where-Object { $_.state -eq 'running' }).Count)|$(Summary $p)" '2|T-001=running T-002=running'
  # the checkpoint as Write-Status would have saved it
  $script:history = New-Object System.Collections.ArrayList; $script:spend = @{ all = 0; openrouter = 0; tokens = 0 }; $script:allTasks = New-Object System.Collections.ArrayList
  $script:runArgs = [ordered]@{ Folder = $p }; $script:cursor = @{ phase = 'task'; task = ''; round = 0; k = 0; role = ''; slot = 'main'; done = $true; nBefore = 0; judge = $null }
  $snap = Get-RunSnapshot
  $json = $snap | ConvertTo-Json -Depth 12
  $cp = $json | ConvertFrom-Json
  Check 'run.json holds the lanes (task, worktree, branch, state)' (($cp.lanes | ForEach-Object { "$($_.task):$($_.state):$(Test-Path $_.worktree):$([bool]$_.branch)" }) -join ' ') 'T-001:running:True:True T-002:running:True:True'
  # the run process is gone; lane T-002's relay is still alive (stub), lane T-001's relay finished meanwhile
  $oldFake = $script:fake
  Finish-FakeChild $oldFake['T-001']
  $oldFake['T-002'].ticks = 1                       # the live one needs one more tick
  $script:laneRecs = New-Object System.Collections.ArrayList
  $script:queueList = New-Object System.Collections.ArrayList
  Restore-LaneRecords $cp.lanes
  foreach ($t in @($cp.queue)) { [void]$script:queueList.Add((ConvertFrom-QueueRecord $t)) }
  $script:queueStarted = @($cp.started)
  $script:resuming = @{ phase = 'task'; task = ''; round = 0; k = 0; role = ''; slot = 'main'; done = $true; nBefore = 0; judge = $null; jobDone = $false; stage = $null }
  $script:Tasks = ''; $script:resumeCp = $cp
  $script:onTick = $null; $script:tickCount = 0; $script:startLog = @(); $script:gitLog = @()
  $out = Run-Lanes
  Check 'restored: the finished lane merged, the live one waited for and merged' (Summary $p) 'T-001=done T-002=done'
  Check 'the finished lane merged first, the live one second' ((Merge-Tasks $p) -replace ' ', ',') 'T-001/l1,T-002/l2'
  Check 'it waited for the live lane (ticks passed) and made no new worktree' "$($script:tickCount -ge 1)|$(@($script:gitLog | Where-Object { $_ -match 'worktree add' }).Count)" 'True|0'
  Check 'worktrees and branches are gone at the end' "$(@((G $p @('worktree', 'list')) -split "`r?`n" | Where-Object { $_ }).Count)|$(@(Branches $p).Count)" '1|0'
  Write-Host "  a run killed during a merge: the merge is aborted and the lane looked at again" -ForegroundColor DarkGray
  $script:laneRecs = New-Object System.Collections.ArrayList
  [void]$script:laneRecs.Add([ordered]@{ k = 1; task = 'T-009'; worktree = ''; branch = 'x'; state = 'merging'; merged = $false; born = [int64]0 })
  Repair-LaneRecords
  Check 'a lane in "merging" is "running" again' $script:laneRecs[0].state 'running'
  Write-Host "  a lane whose relay is gone with no result is lost; the task runs again, alone" -ForegroundColor DarkGray
  $p = New-Project 'main9b'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:ticks = @{ 'T-001' = 1; 'T-002' = 99 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') } }
  $script:laneLostGraceSeconds = 0
  $script:onTick = { param($n) if ($n -eq 1) { $script:fake['T-002'].done = $true } }   # its relay is gone, no result
  $script:answers = @('y')
  $out = Run-Lanes
  $script:laneLostGraceSeconds = 180
  Check 'T-002''s lane was lost, T-002 ran again alone in place, T-001 merged' "$(Summary $p)|$(($script:calls | ForEach-Object { $_.task }) -join ',')|$(Merge-Tasks $p)" 'T-001=done T-002=done|T-002|T-001/l1'
  Check 'the lost lane''s branch is kept and said' "$([bool](($out -join "`n") -match 'lane 2: T-002 was lost'))|$(@(Branches $p).Count)" 'True|1'
  foreach ($l in @($script:laneRecs)) { if (Test-Path $l.worktree) { try { [void](G $p @('worktree', 'remove', '--force', $l.worktree)) } catch {} } }

  # =========================================================================
  Write-Host "`n[10] the lane relay's own side" -ForegroundColor Cyan
  $a = $null
  $Lanes = 3; $LaneOf = ''
  $script:lanesN = 1
  $Folder = 'C:\p'; $Goal = 'g'; $MaxRounds = 1; $TimeoutMin = 5; $Team = 'coding'; $Stages = ''; $Loop = ''; $Effort = ''; $Model = ''
  $Queue = $true; $Tasks = ''
  $a = Get-RunArgs
  Check 'Get-RunArgs: -Lanes is passed on to the relaunched relay' "$($a.Lanes)" '3'
  $Lanes = 0; $script:defaults = [pscustomobject]@{ lanes = 2 }
  Check 'Get-RunArgs -Effective: the lanes the run really uses' "$((Get-RunArgs -Effective).Lanes)" '2'
  $script:defaults = $null
  Check 'Get-RunArgs: nothing about lanes in a plain run' "$((Get-RunArgs).Contains('Lanes'))|$((Get-RunArgs).Contains('LaneOf'))" 'False|False'
  $LaneOf = 'C:\p'; $Lane = 2; $LaneSpace = 's1'
  $a = Get-RunArgs
  Check 'Get-RunArgs in a lane: its own three, no lanes' "$($a.LaneOf)|$($a.Lane)|$($a.LaneSpace)|$($a.Contains('Lanes'))" 'C:\p|2|s1|False'
  $LaneOf = ''; $Lane = 0; $LaneSpace = ''; $Folder = $null
  # N4: a run that is no queue says once that lanes need one (and runs as always)
  $Lanes = 2
  $said = @(Show-LanesQueueOnly 6>&1 | ForEach-Object { [string]$_.MessageData.Message })
  Check 'N4: lanes 2 on a run that is no queue: said once' "$($said.Count)|$([bool]($said[0] -match '^  lanes: queue runs only'))" '1|True'
  $Lanes = 1
  Check 'N4: lanes 1: nothing said' "$(@(Show-LanesQueueOnly 6>&1).Count)" '0'
  $Lanes = 0
  $relayText = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  $n4At = [regex]::IsMatch($relayText, '\n[^\n]*\bShow-LanesQueueOnly\b[^\n]*\n\$null = Run-Job \$first \$loopStages ')
  $n4Lines = @($relayText -split "`n" | Where-Object { $_ -match 'Show-LanesQueueOnly' }).Count
  Check 'N4: ai-relay.ps1 says it in the one-job path, just before that job, and nowhere else' "$n4At|$n4Lines" 'True|1'
  $plain = [ordered]@{ id = 'T-001'; title = 't'; file = 'f'; agents = 'a'; src = ''; state = 'pending'; verdict = ''; rounds = 0; why = ''; needsYou = $false; blockedBy = ''; team = ''; depends = @(); handoff = ''; first = @(); stages = @(); kinds = @{} }
  Check 'a plain queue record has neither lane key' "$((ConvertTo-QueueRecord $plain).Contains('laneAlone'))|$((ConvertTo-QueueRecord $plain).Contains('laneLost'))" 'False|False'
  $alone = [ordered]@{}; foreach ($k in $plain.Keys) { $alone[$k] = $plain[$k] }; $alone.laneAlone = $true; $alone.laneLost = 1
  $back = ConvertFrom-QueueRecord ((ConvertTo-QueueRecord $alone) | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
  Check 'queue record round trip keeps laneAlone and laneLost' "$($back.laneAlone)|$($back.laneLost)" 'True|1'
  # the lane's result file
  $wt = Join-Path $tmp 'result-lane'; New-Item -ItemType Directory -Path (Join-Path $wt '.ai\relay') -Force | Out-Null
  $Folder = $wt; $LaneOf = 'C:\p'; $Lane = 1
  $script:queueList = New-Object System.Collections.ArrayList
  [void]$script:queueList.Add([ordered]@{ id = 'T-007'; state = 'done'; verdict = 'APPROVED'; rounds = 2; why = '' })
  Write-LaneResult
  $r = [IO.File]::ReadAllText((Join-Path $wt '.ai\relay\lane-result.json')) | ConvertFrom-Json
  Check 'lane-result.json: done, APPROVED, 2 fix rounds, no temp file left' "$($r.task)|$($r.state)|$($r.verdict)|$($r.rounds)|$(Test-Path (Join-Path $wt '.ai\relay\lane-result.json.tmp'))" 'T-007|done|APPROVED|2|False'
  $script:queueList[0].state = 'blocked'; $script:queueList[0].why = 'needs a key'
  Write-LaneResult
  $r = [IO.File]::ReadAllText((Join-Path $wt '.ai\relay\lane-result.json')) | ConvertFrom-Json
  Check 'lane-result.json: blocked carries why' "$($r.state)|$($r.why)" 'blocked|needs a key'
  Write-LaneResult 'error' 'boom'
  $r = [IO.File]::ReadAllText((Join-Path $wt '.ai\relay\lane-result.json')) | ConvertFrom-Json
  Check 'lane-result.json: an error says so' "$($r.state)|$($r.why)" 'error|boom'
  $stamp = (Get-Item (Join-Path $wt '.ai\relay\lane-result.json')).LastWriteTimeUtc.Ticks; Start-Sleep -Milliseconds 30
  $LaneOf = ''; Write-LaneResult 'done'
  Check 'a run that is no lane writes no result' ((Get-Item (Join-Path $wt '.ai\relay\lane-result.json')).LastWriteTimeUtc.Ticks) $stamp
  $Folder = $null; $Lane = 0
  $lane = [ordered]@{ k = 1; task = 'T-007'; worktree = $wt }
  Check 'Read-LaneResult: a result of another task is not this lane''s' ((Read-LaneResult ([ordered]@{ k = 1; task = 'T-999'; worktree = $wt })) -eq $null) 'True'
  Check 'Read-LaneResult: this lane''s' (Read-LaneResult $lane).state 'error'
  Check 'Read-LaneResult: none yet' ((Read-LaneResult ([ordered]@{ k = 1; task = 'T-007'; worktree = (Join-Path $tmp 'nowhere') })) -eq $null) 'True'
  # T-052 (D-099) A7: how far a lane got travels in lane-result.json, run.json and the report
  $Folder = $wt; $LaneOf = 'C:\p'; $Lane = 1
  $keepHist = $script:history
  $script:history = New-Object System.Collections.ArrayList
  [void]$script:history.Add([ordered]@{ n = 1; role = 'executor'; kind = 'build'; round = 0; state = 'done'; task = 'T-007' })
  [void]$script:history.Add([ordered]@{ n = 2; role = 'tester'; kind = 'check'; round = 0; state = 'running'; task = 'T-007' })
  $script:queueList = New-Object System.Collections.ArrayList
  [void]$script:queueList.Add([ordered]@{ id = 'T-007'; state = 'running'; verdict = ''; rounds = 0; why = '' })
  Write-LaneResult 'stopped' 'STOP file'
  $r = [IO.File]::ReadAllText((Join-Path $wt '.ai\relay\lane-result.json')) | ConvertFrom-Json
  Check 'A7 lane-result.json carries how far the task got' "$($r.state)|$($r.progress)" 'stopped|built, not tested; the run stopped during stage 2 (tester)'
  $script:queueList[0].state = 'done'; $script:queueList[0].verdict = 'APPROVED'
  Write-LaneResult
  $r2 = [IO.File]::ReadAllText((Join-Path $wt '.ai\relay\lane-result.json')) | ConvertFrom-Json
  Check 'A7 ... an approved lane has no progress text' "$($r2.state)|[$($r2.progress)]" 'done|[]'
  $script:history = $keepHist
  $Folder = $null; $LaneOf = ''; $Lane = 0
  $lq = [ordered]@{}; foreach ($k in $plain.Keys) { $lq[$k] = $plain[$k] }; $lq.id = 'T-007'; $lq.state = 'not approved'; $lq.lane = 1; $lq.progress = [string]$r.progress
  $lback = ConvertFrom-QueueRecord ((ConvertTo-QueueRecord $lq) | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
  Check 'A7 the queue record (run.json) keeps lane and progress; a plain record has neither key' "$($lback.lane)|$($lback.progress)|$((ConvertTo-QueueRecord $plain).Contains('progress'))|$((ConvertTo-QueueRecord $plain).Contains('lane'))" '1|built, not tested; the run stopped during stage 2 (tester)|False|False'
  $st = Get-ReportTaskState @{ state = $lback.state; verdict = ''; rounds = 0; stages = @(); lane = $lback.lane; progress = $lback.progress }
  Check 'A7 the report says unfinished with the lane''s words, never "not started"' "$($st.state)|$($st.why)" 'unfinished|built, not tested; the run stopped during stage 2 (tester)'
  $st = Get-ReportTaskState @{ state = 'running'; unfinished = $true; verdict = ''; rounds = 0; stages = @(); lane = 1 }
  Check 'A7 a lane task with no stages and no progress: its lane ended during it' "$($st.state)|$($st.why)" 'unfinished|its lane ended during it'
  $old = [ordered]@{ task = 'T-007'; state = 'not approved'; verdict = ''; rounds = 0; why = ''; head = 'abc'; lane = 1; finished = (Get-Date).ToString('o') }   # a lane-result.json from before T-052
  $oldPath = Join-Path $wt '.ai\relay\lane-result.json'
  [IO.File]::WriteAllText($oldPath, ($old | ConvertTo-Json -Compress), $utf8)
  $ro = Read-LaneResult ([ordered]@{ k = 1; task = 'T-007'; worktree = $wt })   # (not $lane: names are case-insensitive, $Lane is the lane number)
  $prog = $(if ($ro.PSObject.Properties['progress']) { [string]$ro.progress } else { '' })
  $st = Get-ReportTaskState @{ state = 'not approved'; verdict = [string]$ro.verdict; rounds = 0; stages = @(); lane = 1; progress = $prog }
  Check 'A7 an old lane-result.json (no progress) works: unfinished, its lane ended during it' "$($st.state)|$($st.why)" 'unfinished|its lane ended during it'
  $oldCr = Get-ReportTaskState @{ state = 'not approved'; verdict = 'CHANGES_REQUESTED'; rounds = 2; stages = @(); lane = 1; progress = 'reviewed, changes requested' }
  Check 'A7 ... and a lane that asked for changes stays not approved' $oldCr.state 'notApproved'
  # status rows
  $script:laneRecs = New-Object System.Collections.ArrayList
  [void]$script:laneRecs.Add([ordered]@{ k = 1; task = 'T-007'; worktree = $wt; branch = 'b'; state = 'running' })
  [IO.File]::WriteAllText((Join-Path $wt '.ai\relay\status.json'), '{"state":"running","stage":2,"role":"tester","agent":"claude","label":"T-007: tester","round":0,"verdict":""}', $utf8)
  $rows = @(Get-LaneStatusRows)
  Check 'status.json lanes: the lane, its task, branch, state and its stage' "$($rows[0].lane)|$($rows[0].task)|$($rows[0].branch)|$($rows[0].state)|$($rows[0].stage.role)|$($rows[0].stage.stage)" '1|T-007|b|running|tester|2'
  $script:laneHeldTask = 'T-008'
  Check 'status.json lanes: a held task is listed' ((Get-LaneStatusRows)[-1].state) 'held'
  $script:laneHeldTask = ''
  # a lane's stage message
  $LaneOf = 'C:\p'; $Lane = 2; $script:currentTask = 'T-007'; $NoRulesCheck = $true; $script:Team = 'coding'
  $script:jobOf = @{ executor = 'Do it.' }
  function Get-CharterLine($t) { '' }
  function Get-OrgLine($t, $f) { '' }
  $msg = Stage-Message @{ Role = 'executor' } 3 'T-007: first pass' 'tester' 'ctx. ' '' ''
  Check 'a lane''s stage message: no STATE/HANDOFF, the lane note instead' "$([bool]($msg -match 'do not edit \.ai/STATE\.md or \.ai/HANDOFF\.md'))|$([bool]($msg -match '\.ai/relay/lanes/T-007\.md'))|$([bool]($msg -match 'free their ports, your handoff for the tester, one LOG line, commit'))" 'True|True|True'
  $LaneOf = ''
  $msg = Stage-Message @{ Role = 'executor' } 3 'T-007: first pass' 'tester' 'ctx. ' '' ''
  Check 'a run''s stage message is as it was' "$([bool]($msg -match 'free their ports, STATE, HANDOFF for the tester, one LOG line, commit'))|$([bool]($msg -match 'lane'))" 'True|False'
  Check 'Project-Label in a lane: the run''s project, not the worktree''s' (& { $LaneOf = 'C:\work\myproj'; $Folder = 'C:\work\myproj-lane1'; Project-Label }) 'myproj'
  $LaneOf = ''; $Folder = $null

  # =========================================================================
  Write-Host "`n[11] a lane's task whose Depends are outside its one-task queue (F2)" -ForegroundColor Cyan
  # The run relay started T-002 once T-001 was merged; T-001's task file still says 'testing' (its reviewer left it so).
  function New-DepProject {
    $p = New-Project 'main11' $false
    Write-Task $p 'T-001' 'A' 'a.txt'
    $f1 = Join-Path $p '.ai\tasks\T-001-x.md'; [IO.File]::WriteAllText($f1, ([IO.File]::ReadAllText($f1) -replace 'status: planned', 'status: testing'), $utf8)
    Write-Task $p 'T-002' 'B' 'b.txt' 'Depends: T-001'
    return $p
  }
  $p = New-DepProject
  Start-Run $p 1
  $script:LaneOf = 'C:\x\proj'; $script:Lane = 1; $script:Tasks = 'T-002'
  $out = Run-Lanes
  Check 'a lane runs its task: what it depends on counts as done (the run relay checked it)' "$(Summary $p)|$(($script:calls | ForEach-Object { $_.task }) -join ',')" 'T-002=done|T-002'
  Check '... and asks nothing' "$(@($script:asked).Count)" '0'
  $script:LaneOf = ''; $script:Lane = 0
  $p = New-DepProject
  Start-Run $p 1
  $script:Tasks = 'T-002'
  $out = Run-Lanes
  Check 'a plain queue blocks it as before (not in the queue, its file not done)' "$(Summary $p)|$(@($script:queueList)[0].why)|$(@($script:calls).Count)" 'T-002=blocked|T-001 is not done and not in this queue (status testing)|0'
  Write-Host "  ... but the lane's own task file is still read: a task that waits for you is not run again" -ForegroundColor DarkGray
  $p = New-DepProject
  Start-Run $p 1
  $script:LaneOf = 'C:\x\proj'; $script:Lane = 1; $script:Tasks = 'T-002'
  $script:onJob = { param($id)
    if (@($script:calls).Count -gt 1) { throw "$id ran again" }
    $tf = Join-Path $script:Folder ".ai\tasks\$id-x.md"
    [IO.File]::WriteAllText($tf, (([IO.File]::ReadAllText($tf) -replace 'status: planned', 'status: blocked') + "Blocked: add the key`r`n"), $utf8)
    $script:job.blocked = @{ why = 'needs a key'; role = 'executor' } }
  $err = ''
  try { $out = Run-Lanes } catch { $err = $_.Exception.Message }
  Check '... it waits for you (blocked), run once' "$err|$(Summary $p)|$(@($script:calls).Count)" '|T-002=blocked|1'
  $script:LaneOf = ''; $script:Lane = 0; $script:onJob = $null

  # =========================================================================
  Write-Host "`n[12] a STOP or PAUSE that reaches a lane before its relay got going (F3); the wait for the lanes after STOP (N5)" -ForegroundColor Cyan
  # The run relay forwards STOP/PAUSE at once after it started a lane; the lane's relay needs a moment to reach its start block.
  # (a) ai-relay.ps1's own start block, taken from the file, in a new worktree's .ai/relay
  $startIf = $ast.Find({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and $n.Extent.Text.StartsWith('if (-not $Explain -and -not $Cleanup -and -not $CarryOn)') -and $n.Extent.Text.Contains('Get-RunLock $relayDir') }, $true)
  Check 'the start block is found in ai-relay.ps1 and clears through Clear-RelayStartFiles' "$([bool]$startIf)|$([bool]($startIf -and $startIf.Extent.Text.Contains('Clear-RelayStartFiles $relayDir ([bool]$LaneOf)')))" 'True|True'
  $f3Dir = Join-Path $tmp 'f3-start'; $f3Relay = Join-Path $f3Dir '.ai\relay'
  $f3Names = @('STOP', 'PAUSE', 'OVERNIGHT', 'SWITCH.json', 'run.json', 'run.json.tmp', 'stage-1.done', 'stage-1.task.txt', 'stage-1.agent.json', 'stage-1.resumes.log')
  $setStart = { if (Test-Path $f3Dir) { Remove-Item -Recurse -Force $f3Dir }; New-Item -ItemType Directory -Path $f3Relay -Force | Out-Null
                foreach ($n in $f3Names) { [IO.File]::WriteAllText((Join-Path $f3Relay $n), '', $utf8) } }
  $startFiles = { (@(Get-ChildItem -LiteralPath $f3Relay -Force | ForEach-Object { $_.Name }) | Sort-Object) -join ',' }
  $sorted = { param($names) (@($names) | Sort-Object) -join ',' }
  $runLockReal = ${function:Get-RunLock}
  function Get-RunLock([string]$relayDir) { return $true }   # (the real one holds run.lock open for the relay's life)
  $Explain = $false; $Cleanup = $false; $CarryOn = $false; $ResumeFrom = ''; $Folder = $f3Dir; $relayDir = $f3Relay
  $stopFile = Join-Path $f3Relay 'STOP'; $pauseFile = Join-Path $f3Relay 'PAUSE'; $overnightFile = Join-Path $f3Relay 'OVERNIGHT'; $switchFile = Join-Path $f3Relay 'SWITCH.json'
  & $setStart; $LaneOf = 'C:\x\proj'
  . ([scriptblock]::Create($startIf.Extent.Text))
  Check 'F3: a lane''s start keeps STOP and PAUSE and clears the rest, as before' (& $startFiles) (& $sorted @('.gitignore', 'PAUSE', 'STOP'))
  & $setStart; $LaneOf = ''
  . ([scriptblock]::Create($startIf.Extent.Text))
  Check 'a run that is no lane clears STOP and PAUSE too (an earlier run''s), as before' (& $startFiles) '.gitignore'
  & $setStart; $ResumeFrom = 'C:\x\proj\.ai\relay\run.json'
  . ([scriptblock]::Create($startIf.Extent.Text))
  Check 'a resumed run keeps every one of them, as before' (& $startFiles) (& $sorted (@('.gitignore') + $f3Names))
  ${function:Get-RunLock} = $runLockReal
  $ResumeFrom = ''; $LaneOf = ''; $Folder = $null; $relayDir = $null

  # (b) end to end in a process of its own (the real Check-Controls exits): the run relay's STOP or PAUSE is in the new
  # worktree before the lane relay's start block runs; Run-Stage's first step (Check-Controls) then ends or pauses the lane.
  $probe = Join-Path $tmp 'probe-f3.ps1'
  [IO.File]::WriteAllText($probe, @'
param([string]$Root, [string]$Dir, [string]$Mode)
$ErrorActionPreference = 'Stop'
. (Join-Path $Root 'relay-lanes.ps1')
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in @('Check-Controls', 'Clear-RelayStartFiles')) { . ([scriptblock]::Create($f.Extent.Text)) }
}
$start = $ast.Find({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and $n.Extent.Text.StartsWith('if (-not $Explain -and -not $Cleanup -and -not $CarryOn)') -and $n.Extent.Text.Contains('Get-RunLock $relayDir') }, $true)
function Get-LiveRelay([string]$folder) { return $null }
function Get-RunLock([string]$relayDir) { return $true }
function Convert-ToOvernight { }
function Read-Switches { }
function Close-RunTabs { }
function Complete-RunEnd { }   # T-051: the one end step (Close-RunTabs is called only from it)
function Show-Summary { }
function Invoke-Native([string]$exe, [string[]]$argList, [int]$timeoutSec = 60) { return [pscustomobject]@{ Code = 1; Out = ''; Err = '' } }
function Write-Status([string]$state) { [IO.File]::AppendAllText((Join-Path $Dir 'states.txt'), "$state`n") }
function Start-Sleep([int]$Seconds, [int]$Milliseconds) { Remove-Item -LiteralPath $pauseFile -Force }   # you resume after one heartbeat
$Folder = $Dir; $relayDir = Join-Path $Dir '.ai\relay'
$stopFile = Join-Path $relayDir 'STOP'; $pauseFile = Join-Path $relayDir 'PAUSE'
$overnightFile = Join-Path $relayDir 'OVERNIGHT'; $switchFile = Join-Path $relayDir 'SWITCH.json'
$Explain = $false; $Cleanup = $false; $CarryOn = $false; $ResumeFrom = ''; $LaneOf = 'C:\x\proj'; $Lane = 1; $Tasks = 'T-001'
$script:queueList = @([ordered]@{ id = 'T-001'; state = 'running'; verdict = ''; rounds = 0; why = '' })
New-Item -ItemType Directory -Path $relayDir -Force | Out-Null
[IO.File]::WriteAllText((Join-Path $relayDir $Mode), '')   # the run relay's, forwarded before this relay got here
. ([scriptblock]::Create($start.Extent.Text))
Write-Host "kept: $(Test-Path (Join-Path $relayDir $Mode))"
Check-Controls   # Run-Stage's first step, before any agent starts
Write-Host 'went on'
exit 0
'@, $utf8)
  $psExe = (Get-Process -Id $PID).Path
  foreach ($mode in @('STOP', 'PAUSE')) {
    $pd = Join-Path $tmp "f3-probe-$mode"; New-Item -ItemType Directory -Path $pd -Force | Out-Null
    $r = & $realNative $psExe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $probe, '-Root', $root, '-Dir', $pd, '-Mode', $mode) 120
    $states = ((Read-LaneText (Join-Path $pd 'states.txt')) -split "`r?`n" | Where-Object { $_ }) -join ','
    if ($mode -eq 'STOP') {
      $res = $null; try { $res = [IO.File]::ReadAllText((Join-Path $pd '.ai\relay\lane-result.json')) | ConvertFrom-Json } catch {}
      Check 'F3 end to end: STOP kept at the lane''s start, its first Check-Controls ends it (exit 2, result stopped)' "$([bool]($r.Out -match 'kept: True'))|$($r.Code)|$($res.task)|$($res.state)|$($res.why)|$([bool]($r.Out -match 'went on'))" 'True|2|T-001|stopped|STOP file|False'
      Check '... said as a STOP, its status stopped' "$([bool]($r.Out -match 'STOP file found - relay stopped'))|$states" 'True|stopped'
    } else {
      Check 'F3 end to end: PAUSE kept at the lane''s start, its first Check-Controls pauses it until PAUSE is gone' "$([bool]($r.Out -match 'kept: True'))|$($r.Code)|$states|$([bool]($r.Out -match 'PAUSED'))|$([bool]($r.Out -match 'went on'))" 'True|0|paused,paused,running|True|True'
    }
    if ($r.Code -notin @(0, 2) -or $r.Err.Trim()) { Write-Host "       probe ($mode) said: $(([string]$r.Err).Trim())" -ForegroundColor DarkGray }
  }

  # (c) the run relay's side: STOP and PAUSE again where a lane's start took them away (as every lane's start did before F3)
  function New-SimLanes {
    $script:laneRecs = New-Object System.Collections.ArrayList
    foreach ($k in 1, 2) {
      $wt = Join-Path $tmp "f3-lane$k"
      if (Test-Path $wt) { Remove-Item -Recurse -Force $wt }
      New-Item -ItemType Directory -Path $wt -Force | Out-Null   # a new worktree: no .ai/relay yet
      [void]$script:laneRecs.Add([ordered]@{ k = $k; task = "T-00$k"; worktree = $wt; branch = "relay/lane-$k-t-00$k-x"; state = 'running'; outcome = ''; finished = ''; merged = $false })
    }
    $script:controlsSent = @(); $script:fake = [ordered]@{}; $script:simStarted = @{}; $script:beats = @()
  }
  # A lane relay, seen through the run relay's reads of its result: T-001's start takes STOP and PAUSE away (once); then,
  # with STOP there, its first Check-Controls ends it ('stopped'). T-002's start keeps them.
  $readReal = ${function:Read-LaneResult}
  function Read-LaneResult($lane) {
    $id = [string]$lane.task; $rd = Join-Path ([string]$lane.worktree) '.ai\relay'
    if (-not $script:simStarted.ContainsKey($id)) {
      $script:simStarted[$id] = $true
      if ($id -eq 'T-001') { foreach ($n in @('STOP', 'PAUSE')) { Remove-Item -LiteralPath (Join-Path $rd $n) -Force -ErrorAction SilentlyContinue } }
    }
    if (Test-Path -LiteralPath (Join-Path $rd 'STOP')) {
      [IO.File]::WriteAllText((Join-Path $rd 'lane-result.json'), ([ordered]@{ task = $id; state = 'stopped'; verdict = ''; rounds = 0; why = 'STOP file'; head = ''; lane = [int]$lane.k; finished = (Get-Date).ToString('o') } | ConvertTo-Json -Compress), $utf8)
    }
    return (& $readReal $lane)
  }
  New-SimLanes
  $script:laneStopWaitSeconds = 6; $script:laneStopPollSeconds = 1
  $script:onStatus = { param($state, $label) $script:beats += ,"$state|$label" }
  $said = @(Stop-LaneRelays 6>&1 | ForEach-Object { [string]$_.MessageData.Message })
  $script:onStatus = $null; $script:laneStopWaitSeconds = 300; $script:laneStopPollSeconds = 2
  ${function:Read-LaneResult} = $readReal
  $l1 = $script:laneRecs[0]; $l2 = $script:laneRecs[1]
  Check 'F3: the lane whose start took STOP away gets it again and stops; the other stops at once' "$($l1.state)|$($l1.outcome)|$($l2.state)|$($l2.outcome)" 'kept|stopped: branch kept|kept|stopped: branch kept'
  Check '... STOP went to both, then again to that lane only' (@($script:controlsSent) -join ',') 'T-001:STOP,T-002:STOP,T-001:STOP'
  Check 'N5: the wait is said at once, before anything else' "$($said[0])" '  STOP: waiting up to 6 s for lanes T-001, T-002 to end their stage; nothing is merged.'
  Check 'N5: the heartbeat is kept while it waits (running, naming the lanes still waited for)' (@($script:beats) -join ';') 'running|STOP: waiting for lane T-001'
  Check '... and the lanes are said at the end, as before' "$(@($said | Where-Object { $_ -match '^  lane [12]: T-00[12] stopped: branch kept' }).Count)" '2'

  New-SimLanes
  $f3Run = Join-Path $tmp 'f3-run\.ai\relay'; New-Item -ItemType Directory -Path $f3Run -Force | Out-Null
  $script:stopFile = Join-Path $f3Run 'STOP'; $script:pauseFile = Join-Path $f3Run 'PAUSE'
  [IO.File]::WriteAllText($script:pauseFile, '', $utf8)
  $script:lanePauseSeconds = 0; $script:beatN = 0; $script:atBeat2 = ''
  $script:onStatus = { param($state, $label)
    if ($state -ne 'paused') { return }
    $script:beatN++
    if ($script:beatN -eq 1) { Remove-Item -LiteralPath (Join-Path $script:laneRecs[0].worktree '.ai\relay\PAUSE') -Force }   # lane 1's relay starts and takes it away
    if ($script:beatN -eq 2) { $script:atBeat2 = (& $lanesWith 'PAUSE') -join ','; Remove-Item -LiteralPath $script:pauseFile -Force } }   # then you resume
  $said = @(Update-LaneControls 6>&1 | ForEach-Object { [string]$_.MessageData.Message })
  $script:onStatus = $null
  Check 'F3: while the run is paused, the lane whose PAUSE was taken away gets it again' "$($script:atBeat2)" 'T-001,T-002'
  Check '... PAUSE went to both, then again to that lane only' (@($script:controlsSent) -join ',') 'T-001:PAUSE,T-002:PAUSE,T-001:PAUSE'
  Check '... on resume it is taken away from both again, said' "$((& $lanesWith 'PAUSE') -join ',')|$([bool](($said -join "`n") -match '(?m)^  resumed\.$'))" '|True'
  $script:lanePauseSeconds = 5

  # =========================================================================
  Write-Host "`n[13] a merge conflict gets one fix round in the lane (T-048 A, D-087)" -ForegroundColor Cyan
  function Run-Conflict([string]$name, $fix) {
    $p = New-Project $name
    Write-Task $p 'T-001' 'G' 'g.txt'; Write-Task $p 'T-002' 'H' 'h.txt'; Write-Task $p 'T-003' 'C' 'c.txt'
    Commit-All $p
    Start-Run $p 2
    $script:Tasks = 'T-001,T-002,T-003'
    $script:ticks = @{ 'T-001' = 1; 'T-002' = 2; 'T-003' = 3 }
    $script:work = @{ 'T-001' = @{ files = @('g.txt'); shared = 'line1 from G' }; 'T-002' = @{ files = @('h.txt'); shared = 'line1 from H' }; 'T-003' = @{ files = @('c.txt') } }
    $script:fixWork = @{ 'T-002' = $fix }
    $script:answers = @('y')
    $out = Run-Lanes
    return @{ p = $p; text = ($out -join "`n") }
  }
  $run = Run-Conflict 'main13a' @{ resolve = "line1 from G and H`nline2`n" }
  $p = $run.p; $text = $run.text
  Check 'A1: all three done; the conflicting lane merged after its fix round' "$(Summary $p)|$([bool]((Merge-Tasks $p) -match 'T-002/l2'))" 'T-001=done T-002=done T-003=done|True'
  $fs = @($script:fixStarts)
  Check 'A1: its relay was started once more, for the fix round (fix 1, running, said in its outcome)' "$($fs.Count)|$($fs[0].task)|$($fs[0].fix)|$($fs[0].laneState)|$($fs[0].outcome)" '1|T-002|1|running|conflict: fix round in the lane'
  Check 'A1: the run''s head was being merged in its worktree (MERGE_HEAD), with only the conflicting file unmerged' "$($fs[0].mergeHead)|$($fs[0].unmerged)|$($fs[0].files)" 'True|shared.txt|shared.txt'
  Check 'A1: the old lane-result.json was gone before the relay started again' "$($fs[0].oldResult)" 'False'
  Check 'A1: the one-writer files were the lane''s own at that point (its LOG line and decision, not the first lane''s; its STATE edit)' "$([bool]($fs[0].log -match 'did T-002'))|$([bool]($fs[0].log -match 'did T-001'))|$([bool]($fs[0].decisions -match 'Lane decision of T-002'))|$([bool]($fs[0].decisions -match 'Lane decision of T-001'))|$([bool]($fs[0].state -match 'Updated: lane T-002 edit'))" 'True|False|True|False|True'
  Check 'A1: said, with the file' ([bool]($text -match 'lane 2: T-002 conflicts with the run branch in shared\.txt: one fix round in its lane')) 'True'
  Check 'A1: LOG keeps the lane''s line once (and the first lane''s once)' "$(([regex]::Matches([IO.File]::ReadAllText((Join-Path $p '.ai\LOG.md')), 'did T-002')).Count)|$(([regex]::Matches([IO.File]::ReadAllText((Join-Path $p '.ai\LOG.md')), 'did T-001')).Count)" '1|1'
  $decs = [IO.File]::ReadAllText((Join-Path $p '.ai\DECISIONS.md'))
  Check 'A1: DECISIONS keeps each lane decision once, renumbered (nothing lost, nothing twice)' "$(([regex]::Matches($decs, '(?m)^## D-[0-9]+ Lane decision of T-001')).Count)|$(([regex]::Matches($decs, '(?m)^## D-[0-9]+ Lane decision of T-002')).Count)|$(([regex]::Matches($decs, '(?m)^## D-090 ')).Count)" '1|1|1'
  Check 'A1: shared.txt is the fix round''s resolution' ((Get-Content (Join-Path $p 'shared.txt')) -join '|') 'line1 from G and H|line2'
  $laneH = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'A1: the lane record: fix 1, merged; its worktree is gone, no merge left anywhere' "$($laneH.fix)|$($laneH.state)|$(Test-Path $laneH.worktree)|$(Test-Path (Join-Path $p '.git\MERGE_HEAD'))|$(@(Branches $p).Count)" '1|merged|False|False|0'
  Check 'A1: no rebase, push, reset, stash, --force, -f or branch -D' "$(Forbidden-Git)" '0'
  Check 'A1: the reverse merge ran in the lane''s worktree, with --no-commit' "$(@($script:gitLog | Where-Object { $_ -match '^-C \S*main13a-lane2\S* merge --no-ff --no-commit ' }).Count)" '1'

  $run = Run-Conflict 'main13b' @{ resolve = "line1 merged`nline2`n"; runMoves = "the run's own line1`nline2`n" }
  $p = $run.p; $text = $run.text
  Check 'A2: a second conflict after the fix round: the task runs alone, in place, last' "$(Summary $p)|$(($script:calls | ForEach-Object { $_.task }) -join ',')" 'T-001=done T-003=done T-002=done|T-002'
  $laneH = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'A2: said as such; branch kept, worktree removed, state conflict' "$([bool]($text -match 'lane 2: T-002: conflict again after its fix round \(conflict in shared\.txt\)'))|$(@(Branches $p | Where-Object { $_ -eq $laneH.branch }).Count)|$(Test-Path $laneH.worktree)|$($laneH.state)|$($laneH.fix)" 'True|1|False|conflict|1'
  Check 'A2: its outcome says why' ([bool]($laneH.outcome -match '^conflict again after its fix round, ran alone \(conflict in shared\.txt\); branch ')) 'True'
  Check 'A2: no not-approved question (the task itself was approved), one fix round only' "$(@($script:asked | Where-Object { $_ -match 'not approved' }).Count)|$(@($script:fixStarts).Count)" '0|1'
  Check 'A2: nothing left half merged in the run' "$(Test-Path (Join-Path $p '.git\MERGE_HEAD'))|$(G $p @('status', '--porcelain'))" 'False|'
  Check 'A2: no forbidden git' "$(Forbidden-Git)" '0'

  $run = Run-Conflict 'main13c' @{ state = 'not approved'; why = 'x' }
  $p = $run.p; $text = $run.text
  $laneH = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'A2: a fix pass that was not approved: merge aborted in the worktree, run alone, no question' "$(Summary $p)|$(@($script:gitLog | Where-Object { $_ -match '^-C \S*main13c-lane2\S* merge --abort' }).Count)|$(@($script:asked | Where-Object { $_ -match 'not approved' }).Count)|$([bool]($laneH.outcome -match 'conflict again after its fix round, ran alone .its fix pass was not approved'))" 'T-001=done T-003=done T-002=done|1|0|True'
  Check 'A2: its branch is kept (no merge commit on it), worktree removed' "$(@(Branches $p | Where-Object { $_ -eq $laneH.branch }).Count)|$(Test-Path $laneH.worktree)|$(G $p @('log', '-1', '--format=%s', $laneH.branch))" '1|False|[lane-agent] T-002: work'

  $run = Run-Conflict 'main13d' @{ resolve = "line1 merged`nline2`n"; commit = $false }
  $p = $run.p; $text = $run.text
  $laneH = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'A2: approved but the merge left uncommitted (MERGE_HEAD): aborted, run alone' "$(Summary $p)|$(@($script:gitLog | Where-Object { $_ -match '^-C \S*main13d-lane2\S* merge --abort' }).Count)|$([bool]($laneH.outcome -match 'the merge was not finished in the lane'))|$(@($script:asked | Where-Object { $_ -match 'not approved' }).Count)" 'T-001=done T-003=done T-002=done|1|True|0'

  Write-Host "  a fix round that can't be set up: the merge is aborted and nothing changes" -ForegroundColor DarkGray
  $gone = [ordered]@{ k = 3; task = 'T-009'; worktree = (Join-Path $tmp 'no-such-worktree'); branch = 'x'; state = 'merging'; fix = 0 }
  Check 'Start-LaneFix: no worktree: false, fix stays 0, state untouched' "$(Start-LaneFix $gone @{ ok = $false; why = 'conflict in a' })|$($gone.fix)|$($gone.state)" 'False|0|merging'

  Write-Host "  the -LaneFix child: skips the first pass, one pass of the loop roles, the conflict told" -ForegroundColor DarkGray
  $p = New-Project 'main13e'
  Write-Task $p 'T-002' 'H' 'h.txt'
  Commit-All $p
  Start-Run $p 1
  [IO.File]::WriteAllText((Join-Path $p '.ai\relay\lane-fix.json'), '{"task":"T-002","runHead":"abc","files":["shared.txt","h.txt"],"n":1}', $utf8)
  $script:LaneOf = 'C:\x\proj'; $script:Lane = 2; $script:Tasks = 'T-002'; $script:LaneFix = $true; $script:MaxRounds = 3
  $out = Run-Lanes
  $cl = @($script:calls)
  Check 'A3: the first pass is skipped (no first roles), the loop roles run, with the fix prefix' "$($cl.Count)|$($cl[0].first)|$([bool]($cl[0].loop -match 'executor'))|$($cl[0].prefix)" '1||True|T-002: merge-conflict '
  Check 'A3: ... at most one round (MaxRounds 1), the context names the files and the commit rule' "$($script:MaxRounds)|$([bool]($cl[0].context -match 'MERGE-CONFLICT FIX ROUND'))|$([bool]($cl[0].context -match 'conflicts in shared\.txt, h\.txt'))|$([bool]($cl[0].context -match 'git commit WITHOUT paths'))" '1|True|True|True'
  $script:LaneFix = $false; $script:MaxRounds = 1
  $script:LaneOf = ''; $script:Lane = 0
  Start-Run $p 1
  $script:Tasks = 'T-002'; $script:LaneOf = 'C:\x\proj'; $script:Lane = 2
  $out = Run-Lanes
  Check 'A3: without -LaneFix a lane runs its first pass as always' "$(@($script:calls).Count)|$([bool]($script:calls[0].first))|$($script:calls[0].prefix)" '1|True|T-002: '
  $script:LaneOf = ''; $script:Lane = 0

  Write-Host "  a resumed lane keeps -LaneFix; the real Start-LaneRelay passes it; the record survives run.json" -ForegroundColor DarkGray
  $Lanes = 0; $Folder = 'C:\p'; $Goal = 'g'; $MaxRounds = 1; $TimeoutMin = 5; $Team = 'coding'; $Stages = ''; $Loop = ''; $Effort = ''; $Model = ''; $Queue = $true; $Tasks = ''
  $LaneOf = 'C:\p'; $Lane = 2; $LaneSpace = 's1'; $LaneFix = $true
  Check 'A3: Get-RunArgs in a lane that fixes: LaneFix is kept' "$((Get-RunArgs).Contains('LaneFix'))" 'True'
  $LaneFix = $false
  Check 'A3: ... and absent when it does not' "$((Get-RunArgs).Contains('LaneFix'))" 'False'
  $LaneOf = ''; $Lane = 0; $LaneSpace = ''
  $realStart = $script:realStartLaneRelay
  function Herdr([string[]]$a) { $script:herdrArgs = $a; return [pscustomobject]@{ terminal = 'tt'; tab = 'tb' } }
  $script:spaceId = 'sp1'
  $argvOf = {
    $i = [array]::IndexOf($script:herdrArgs, '--argv'); return (($script:herdrArgs[$i + 1] | ConvertFrom-Json) -join ' ')
  }
  $fl = [ordered]@{ k = 2; task = 'T-002'; worktree = 'C:\p-lane2'; branch = 'b'; terminal = ''; tab = ''; born = 0; fix = 1 }
  [void](& $realStart $fl); $argvFix = & $argvOf
  $fl.fix = 0
  [void](& $realStart $fl); $argvPlain = & $argvOf
  Check 'A3: the lane child is started with -LaneFix in its fix round only' "$([bool]($argvFix -match ' -LaneFix( |$)'))|$([bool]($argvPlain -match 'LaneFix'))|$([bool]($argvFix -match '-LaneOf'))" 'True|False|True'
  Remove-Item Function:\Herdr -ErrorAction SilentlyContinue
  $lr = New-Object System.Collections.ArrayList
  [void]$lr.Add([ordered]@{ k = 1; task = 'T-001'; worktree = 'x'; branch = 'b'; state = 'running'; merged = $false; born = [int64]5; fix = 1 })
  [void]$lr.Add([ordered]@{ k = 2; task = 'T-002'; worktree = 'y'; branch = 'b'; state = 'running'; merged = $false; born = [int64]5 })
  $back = (ConvertTo-Json -InputObject @($lr) -Compress -Depth 6) | ConvertFrom-Json
  Restore-LaneRecords $back
  Check 'A3: a fix record survives the save and restore as an int; an old record has fix 0' "$($script:laneRecs[0].fix)|$($script:laneRecs[0].fix.GetType().Name)|$($script:laneRecs[1].fix)" '1|Int32|0'
  Write-Host "  a lane in its fix round stays running after a restart" -ForegroundColor DarkGray
  $script:laneRecs = New-Object System.Collections.ArrayList
  [void]$script:laneRecs.Add([ordered]@{ k = 1; task = 'T-009'; worktree = ''; branch = 'x'; state = 'running'; merged = $false; born = [int64]0; fix = 1 })
  Repair-LaneRecords
  Check 'A3: Repair-LaneRecords leaves it running with fix 1' "$($script:laneRecs[0].state)|$($script:laneRecs[0].fix)" 'running|1'

  # =========================================================================
  Write-Host "`n[14] folder trust per worktree (T-048 B, D-087): copies of the three agent config files, never the real ones" -ForegroundColor Cyan
  $cfgDir = Join-Path $tmp 'agent-home'; New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
  $claudeJson = Join-Path $cfgDir 'claude.json'; $codexToml = Join-Path $cfgDir 'codex-config.toml'; $agyJson = Join-Path $cfgDir 'agy-settings.json'; $bakDir = Join-Path $cfgDir 'backups'
  $claudeOrig = "{`n  `"numStartups`": 12,`n  `"installMethod`": `"native`",`n  `"projects`": {`n    `"C:/x`": {`n      `"allowedTools`": [],`n      `"hasTrustDialogAccepted`": true,`n      `"history`": [ { `"display`": `"a {brace} and a \`"quote\`"`" } ]`n    },`n    `"c:/x`": {`n      `"hasTrustDialogAccepted`": false`n    },`n    `"C:/other`": {`n      `"allowedTools`": [ `"Bash(git:*)`" ]`n    }`n  },`n  `"tips`": { `"seen`": 3 }`n}`n"
  $codexOrig = "model = `"gpt-6.2-sol`"`n`n[projects.'C:\other']`ntrust_level = `"trusted`"`n"
  $agyOrig = "{`n  `"theme`": `"dark`",`n  `"trustedWorkspaces`": [`n    `"C:\\a\\b`",`n    `"C:\\c`"`n  ],`n  `"x`": { `"trustedWorkspaces`": [`"not-this`"] }`n}`n"
  function Reset-AgentCfgs {
    [IO.File]::WriteAllText($claudeJson, $claudeOrig, $utf8); [IO.File]::WriteAllText($codexToml, $codexOrig, $utf8); [IO.File]::WriteAllText($agyJson, $agyOrig, $utf8)
    if (Test-Path $bakDir) { Remove-Item -Recurse -Force $bakDir }
    $script:agentCfg = @{ claude = $claudeJson; codex = $codexToml; agy = $agyJson; backups = $bakDir }
    $script:laneBackedUp = @{}; $script:laneClaudeSaid = $false
    foreach ($f in @($claudeJson, $codexToml, $agyJson)) { (Get-Item $f).LastWriteTimeUtc = [datetime]'2026-01-01T00:00:00Z' }
  }
  $script:denied = @{}
  function Agent-Installed([string]$a) { return $true }
  function Agent-Denied([string]$a) { if ($script:denied.ContainsKey($a)) { return [string]$script:denied[$a] }; return '' }
  $script:trustSeen = @()
  # (the lane's relay is a stub: here is what the three files said when it started)
  $startStub = ${function:Start-LaneRelay}
  function Start-LaneRelay($lane) {
    $script:trustSeen += ,[ordered]@{ task = [string]$lane.task; wt = [string]$lane.worktree; codex = [IO.File]::ReadAllText($codexToml); agy = [IO.File]::ReadAllText($agyJson); claude = [IO.File]::ReadAllText($claudeJson); trust = @(@($lane.trust) | ForEach-Object { [string]$_.agent }) -join ',' }
    return (& $startStub $lane)
  }

  Write-Host "  pure text edits on the three shapes" -ForegroundColor DarkGray
  $sh0 = Read-JsonShape $claudeOrig
  Check 'B3: ~/.claude.json with keys that differ only in case is read (5.1 ConvertFrom-Json throws on it)' "$($sh0.ok)|$(@($sh0.projects).Count)|$((@($sh0.projects | Where-Object { $_.trusted }) | ForEach-Object { $_.key }) -join ',')" 'True|3|C:/x'
  $setRes = Set-ClaudeTrustText $claudeOrig 'C:/repo/pa'
  $sh1 = Read-JsonShape $setRes.text
  Check 'B3: a new project entry: still valid JSON, one more project, trusted, the others as they were' "$($setRes.status)|$($sh1.ok)|$(@($sh1.projects).Count)|$(Test-ClaudeTrusted $sh1 'C:/repo/pa')|$(Test-ClaudeTrusted $sh1 'c:/repo/pa/sub')|$(Test-ClaudeTrusted $sh1 'C:/other')" 'changed|True|4|True|True|False'
  Check 'B3: ... and taking it out again gives the file back byte for byte' ((Remove-ClaudeKeyText $setRes.text 'C:/repo/pa').text -ceq $claudeOrig) 'True'
  $flip = Set-ClaudeTrustText $claudeOrig 'c:/x'
  Check 'B3: the entry that exists with false is flipped in place (nothing else changes), a true one is "same"' "$($flip.status)|$($flip.text.Length - $claudeOrig.Length)|$((Set-ClaudeTrustText $claudeOrig 'C:/x').status)" 'changed|-1|same'
  $none = Set-ClaudeTrustText $claudeOrig 'C:/other'
  $shn = Read-JsonShape $none.text
  Check 'B3: an entry without the key gets it; the rest of its object stays' "$($none.status)|$($shn.ok)|$(Test-ClaudeTrusted $shn 'C:/other')|$([bool]($none.text -match 'Bash\(git:\*\)'))" 'changed|True|True|True'
  $noProj = Set-ClaudeTrustText "{`n  `"a`": 1`n}`n" 'C:/r'
  Check 'B3: no "projects" at all: one is made' "$((Read-JsonShape $noProj.text).ok)|$(Test-ClaudeTrusted (Read-JsonShape $noProj.text) 'C:/r')" 'True|True'
  $emptyObj = Set-ClaudeTrustText "{}" 'C:/r'
  Check 'B3: an empty file object' "$((Read-JsonShape $emptyObj.text).ok)|$(Test-ClaudeTrusted (Read-JsonShape $emptyObj.text) 'C:/r')" 'True|True'
  Check 'B3: not JSON: failed, not written' "$((Set-ClaudeTrustText 'not json' 'C:/r').status)|$((Set-ClaudeTrustText '{ "projects": [ }' 'C:/r').status)" 'fail|fail'
  $ag = Add-AgyWorkspaceText $agyOrig 'C:\lane\wt'
  $sha = Read-JsonShape $ag.text
  Check 'B1: the Antigravity list gets the path as its last item (the nested "trustedWorkspaces" of another object is not touched)' "$($ag.status)|$($sha.ok)|$((@($sha.workspaces) -join ';'))" 'changed|True|C:\a\b;C:\c;C:\lane\wt'
  Check 'B1: ... an equal entry (other case, trailing \) counts as there; taking it out again is byte for byte' "$((Add-AgyWorkspaceText $ag.text 'c:\LANE\wt\').status)|$((Remove-AgyWorkspaceText $ag.text 'C:\lane\wt').text -ceq $agyOrig)" 'same|True'
  $agNone = Add-AgyWorkspaceText '{"a":1}' 'C:\w'; $agEmpty = Add-AgyWorkspaceText '{"trustedWorkspaces":[]}' 'C:\w'
  Check 'B1: no list yet: one is made; an empty list takes the first item' "$((Read-JsonShape $agNone.text).workspaces -join ';')|$((Read-JsonShape $agEmpty.text).workspaces -join ';')" 'C:\w|C:\w'
  $agOne = Add-AgyWorkspaceText '{"trustedWorkspaces": ["C:\\a"]}' 'C:\w'
  Check 'B1: a one-item list, single line: added and removed again as it was' "$((Remove-AgyWorkspaceText $agOne.text 'C:\w').text)" '{"trustedWorkspaces": ["C:\\a"]}'
  $cx = Get-CodexTrustBlock 'C:\p-lane1\' "`n"
  Check 'B1: Codex block, as the other writers make it' $cx "[projects.'C:\p-lane1']`ntrust_level = `"trusted`""
  Check 'B1: Codex trusted text found with any case and trailing \' "$(Test-CodexTrustedText $codexOrig 'c:\OTHER\')|$(Test-CodexTrustedText $codexOrig 'C:\nope')" 'True|False'

  Write-Host "  a run with two lanes: entries for each worktree while it exists, gone with it" -ForegroundColor DarkGray
  Reset-AgentCfgs
  $p = New-Project 'main14a'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'
  $script:ticks = @{ 'T-001' = 2; 'T-002' = 2 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:trustSeen = @(); $script:answers = @('y')
  $out = Run-Lanes; $text = $out -join "`n"
  $gitRoot = ((G $p @('rev-parse', '--show-toplevel')) -replace '\\', '/')
  $ts = @($script:trustSeen)
  Check 'B1: both lanes started, merged' "$(Summary $p)|$($ts.Count)" 'T-001=done T-002=done|2'
  Check 'B1: when lane 1''s relay started its worktree was in the Codex and Antigravity files, not yet lane 2''s' "$([bool]($ts[0].codex.Contains("[projects.'$($ts[0].wt)']")))|$([bool]($ts[0].agy.Contains((($ts[0].wt) -replace '\\', '\\'))))|$([bool]($ts[0].codex.Contains($ts[1].wt)))|$($ts[0].trust)" 'True|True|False|codex,agy'
  Check 'B1: ... lane 2''s start has both worktrees' "$([bool]($ts[1].codex.Contains("[projects.'$($ts[0].wt)']")))|$([bool]($ts[1].codex.Contains("[projects.'$($ts[1].wt)']")))" 'True|True'
  Check 'B1: the repository root is trusted in Claude Code before the first lane starts, once (said once)' "$(Test-ClaudeTrusted (Read-JsonShape $ts[0].claude) $gitRoot)|$(@($out | Where-Object { $_ -match '^  marked .* trusted in Claude Code' }).Count)" 'True|1'
  Check 'B1: after both worktrees are gone, Codex and Antigravity files are byte for byte what they were' "$([IO.File]::ReadAllText($codexToml) -ceq $codexOrig)|$([IO.File]::ReadAllText($agyJson) -ceq $agyOrig)" 'True|True'
  $claudeNow = [IO.File]::ReadAllText($claudeJson)
  Check 'B1: the Claude root entry is kept (the user''s own yes writes the same one); removing it by hand gives the original' "$(Test-ClaudeTrusted (Read-JsonShape $claudeNow) $gitRoot)|$((Remove-ClaudeKeyText $claudeNow $gitRoot).text -ceq $claudeOrig)" 'True|True'
  $hasQuote = $claudeNow.Contains('a {brace} and a \"quote\"'); $hasBash = $claudeNow.Contains('Bash(git:*)')
  Check 'B3: the case-differing keys and the rest of the Claude file are all still there' "$(@((Read-JsonShape $claudeNow).projects).Count)|$hasQuote|$hasBash" '4|True|True'
  $bk = @(Get-ChildItem $bakDir -File | ForEach-Object { $_.Name -replace '-\d{8}-\d{6}-\d+', '' } | Sort-Object)
  Check 'B2: one backup per agent file, made before the first write (the originals)' "$($bk -join ',')|$([IO.File]::ReadAllText((Get-ChildItem $bakDir -Filter 'claude-*' | Select-Object -First 1).FullName) -ceq $claudeOrig)|$([IO.File]::ReadAllText((Get-ChildItem $bakDir -Filter 'codex-*' | Select-Object -First 1).FullName) -ceq $codexOrig)" 'agy.json,claude.json,codex.toml|True|True'
  Check 'B1: no lane record keeps an entry; no leftover temp files beside the configs' "$(@($script:laneRecs | Where-Object { @($_.trust).Count }).Count)|$(@(Get-ChildItem $cfgDir -Filter '.relay-trust-*').Count)" '0|0'

  Write-Host "  Claude is the only agent allowed here: nothing else is written" -ForegroundColor DarkGray
  Reset-AgentCfgs
  $script:denied = @{ codex = 'codex is denied by this project (.ai/relay-profile.json)'; antigravity = 'antigravity is denied by this project (.ai/relay-profile.json)' }
  $p = New-Project 'main14b'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'; $script:ticks = @{ 'T-001' = 1; 'T-002' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:trustSeen = @(); $script:answers = @('y')
  $out = Run-Lanes
  Check 'B2: Codex and Antigravity files were not written (modified time unchanged), no backup of them' "$((Get-Item $codexToml).LastWriteTimeUtc.ToString('yyyy-MM-dd'))|$((Get-Item $agyJson).LastWriteTimeUtc.ToString('yyyy-MM-dd'))|$(@(Get-ChildItem $bakDir -File | ForEach-Object { $_.Name -replace '-.*', '' } | Sort-Object -Unique) -join ',')" '2026-01-01|2026-01-01|claude'
  Check 'B2: ... both stayed byte for byte, the lanes ran, Claude''s file has the root' "$([IO.File]::ReadAllText($codexToml) -ceq $codexOrig)|$([IO.File]::ReadAllText($agyJson) -ceq $agyOrig)|$(Summary $p)|$((@($script:trustSeen | ForEach-Object { $_.trust }) -join ';'))" 'True|True|T-001=done T-002=done|;'
  # an "except" rule lets a kind through: Codex is touched then
  $script:denied = @{ codex = 'codex is denied by this project except for assets tasks (.ai/relay-profile.json)'; antigravity = 'x is denied by this project' }
  Check 'B2: a deny with "except for" is not a deny of every kind (Codex stays in the list), a full deny is out' ((Get-LaneTrustAgents) -join ',') 'claude,codex'
  $script:denied = @{}
  Write-Host "  the root is already trusted (itself or a parent): Claude's file is not written at all" -ForegroundColor DarkGray
  Reset-AgentCfgs
  $parentTrusted = $claudeOrig.Replace('"C:/other"', '"' + ((Split-Path $tmp -Parent) -replace '\\', '/') + '"').Replace('"allowedTools": [ "Bash(git:*)" ]', '"hasTrustDialogAccepted": true')
  [IO.File]::WriteAllText($claudeJson, $parentTrusted, $utf8); (Get-Item $claudeJson).LastWriteTimeUtc = [datetime]'2026-01-01T00:00:00Z'
  $p = New-Project 'main14c'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'; $script:ticks = @{ 'T-001' = 1; 'T-002' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt') }; 'T-002' = @{ files = @('b.txt') } }
  $script:answers = @('y')
  $script:denied = @{ codex = 'denied'; antigravity = 'denied' }
  $out = Run-Lanes
  Check 'B1: a trusted parent folder counts: Claude''s file untouched, no backup of it' "$((Get-Item $claudeJson).LastWriteTimeUtc.ToString('yyyy-MM-dd'))|$([IO.File]::ReadAllText($claudeJson) -ceq $parentTrusted)|$(@(Get-ChildItem $bakDir -ErrorAction SilentlyContinue).Count)|$(@($out | Where-Object { $_ -match 'marked .* trusted in Claude' }).Count)" '2026-01-01|True|0|0'
  $script:denied = @{}

  Write-Host "  a worktree that is kept keeps its entries (said); a file that can't be edited never stops the lane" -ForegroundColor DarkGray
  Reset-AgentCfgs
  $p = New-Project 'main14d'
  Write-Task $p 'T-001' 'A' 'a.txt'; Write-Task $p 'T-002' 'B' 'b.txt'
  Commit-All $p
  Start-Run $p 2
  $script:Tasks = 'T-001,T-002'; $script:ticks = @{ 'T-001' = 1; 'T-002' = 1 }
  $script:work = @{ 'T-001' = @{ files = @('a.txt'); untracked = 'junk.txt' }; 'T-002' = @{ files = @('b.txt') } }
  $script:answers = @('y')
  $out = Run-Lanes
  $laneK = @($script:laneRecs | Where-Object { $_.task -eq 'T-001' })[0]
  Check 'B1: the lane whose worktree could not be removed (dirty) keeps its Codex and Antigravity entries, said in its outcome' "$(Test-Path $laneK.worktree)|$([bool]([IO.File]::ReadAllText($codexToml).Contains("[projects.'$($laneK.worktree)']")))|$([bool]($laneK.outcome -match 'folder trust for codex, agy stays'))|$(@($laneK.trust).Count)" 'True|True|True|2'
  $laneM = @($script:laneRecs | Where-Object { $_.task -eq 'T-002' })[0]
  Check 'B1: ... the merged one took its own out, nothing else' "$([IO.File]::ReadAllText($codexToml).Contains($laneM.worktree))|$(@($laneM.trust).Count)" 'False|0'
  Write-Host "  a record from run.json (entries are PSCustomObjects then) is released too" -ForegroundColor DarkGray
  $rec = ($laneK | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
  [void](G $p @('worktree', 'remove', '--force', $laneK.worktree))
  $script:laneRecs = New-Object System.Collections.ArrayList
  Restore-LaneRecords @($rec)
  $laneR = $script:laneRecs[0]
  Remove-LaneTrust $laneR
  Check 'B1: after a restore the entries come out; Codex and Antigravity are byte for byte what they were' "$([IO.File]::ReadAllText($codexToml) -ceq $codexOrig)|$([IO.File]::ReadAllText($agyJson) -ceq $agyOrig)|$(@($laneR.trust).Count)" 'True|True|0'
  Write-Host "  Codex rewrote its file meanwhile: what it changed stays, said" -ForegroundColor DarkGray
  Reset-AgentCfgs
  $wtx = Join-Path $tmp 'ghost-lane1'
  $lx = [ordered]@{ k = 1; task = 'T-009'; worktree = $wtx; trust = @() }
  Add-LaneTrust $lx
  $mine = [IO.File]::ReadAllText($codexToml)
  [IO.File]::WriteAllText($codexToml, $mine.Replace('trust_level = "trusted"', 'trust_level = "trusted"   # edited by codex'), $utf8)
  $said = @(Remove-LaneTrust $lx 6>&1 | ForEach-Object { [string]$_.MessageData.Message })
  Check 'B1: an entry Codex changed is left alone and said; the agy entry still came out' "$([bool]($said -join ' ' -match 'changed by Codex itself'))|$([IO.File]::ReadAllText($agyJson) -ceq $agyOrig)|$(@($lx.trust).Count)" 'True|True|1'
  Write-Host "  never fatal: an unreadable settings file is said, the lane starts" -ForegroundColor DarkGray
  Reset-AgentCfgs
  [IO.File]::WriteAllText($claudeJson, 'this is not json', $utf8); [IO.File]::WriteAllText($agyJson, '{ "trustedWorkspaces": 5 }', $utf8)
  $ly = [ordered]@{ k = 2; task = 'T-009'; worktree = (Join-Path $tmp 'ghost-lane2'); trust = @() }
  $said = @(Add-LaneTrust $ly 6>&1 | ForEach-Object { [string]$_.MessageData.Message })
  Check 'B2: said for Claude and Antigravity, nothing thrown, Codex still done; the broken files untouched' "$([bool]($said -join '|' -match 'claude may ask its trust question in lane 2'))|$([bool]($said -join '|' -match 'antigravity may ask'))|$(@($ly.trust | ForEach-Object { $_.agent }) -join ',')|$([IO.File]::ReadAllText($claudeJson))" 'True|True|codex|this is not json'
  Remove-LaneTrust $ly

  Write-Host "  backups: the newest 10 per agent are kept" -ForegroundColor DarkGray
  Reset-AgentCfgs
  for ($i = 0; $i -lt 12; $i++) { $script:laneBackedUp = @{}; Backup-AgentCfg 'codex' $codexToml; Start-Sleep -Milliseconds 15 }
  $names = @(Get-ChildItem $bakDir -Filter 'codex-*' | Sort-Object Name | ForEach-Object { $_.Name })
  Check 'B2: 12 backups of one file: 10 stay, the 2 oldest are gone' "$($names.Count)" '10'
  Check 'B2: a second write in the same run makes no second backup' "$(Backup-AgentCfg 'codex' $codexToml; @(Get-ChildItem $bakDir -Filter 'codex-*').Count)" '10'

  Write-Host "  the lane's own relay: D-036 day skip is judged on the run's folder; it never writes Codex trust itself" -ForegroundColor DarkGray
  Check 'B4: a skip-listed run skips; its lane worktree (a different folder name) would not' "$((Test-SkipPermissions 'C:\x\myproj' @('myproj') $false $false).skip)|$((Test-SkipPermissions 'C:\x\myproj-lane1' @('myproj') $false $false).skip)" 'True|False'
  $src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  Check 'B4: ai-relay.ps1 asks Test-SkipPermissions about the RUN folder in a lane' ([bool]$src.Contains('Test-SkipPermissions $(if ($LaneOf) { $LaneOf } else { $Folder })')) 'True'
  Check 'B4: the two Codex trust writers outside the pre-flight skip a lane' "$(([regex]::Matches($src, '-not \$LaneOf -and -not \(Codex-Trusts \$Folder\)')).Count)" '2'
  Remove-Item Function:\Agent-Installed, Function:\Agent-Denied -ErrorAction SilentlyContinue
  ${function:Start-LaneRelay} = $startStub
  $script:agentCfg = @{}

  # =========================================================================
  Write-Host "`n[15] plan spreading across lanes (T-048 C, D-087)" -ForegroundColor Cyan
  $cl = @{ agent = 'claude'; model = 'sonnet'; effort = 'high'; agentFrom = 'kind' }
  $cx = @{ agent = 'codex'; model = 'sol'; effort = 'high'; agentFrom = 'kind' }
  $ag = @{ agent = 'antigravity'; model = 'flash'; effort = ''; agentFrom = 'kind' }
  $poolOf = { param($c) if ($c.agent -eq 'antigravity') { 'antigravity/gemini' } else { [string]$c.agent } }
  $fitsAll = { param($c) '' }
  $busyCl = @([pscustomobject]@{ lane = 1; pool = 'claude'; role = 'executor' })
  $r = Select-SpreadCandidate @($cl, $cx) $busyCl $fitsAll $poolOf
  Check 'C1: lane 1 busy on claude: codex (next in the chain) moves to the front, with the note' "$(Format-Cand $r.cands[0])|$(@($r.cands).Count)|$($r.note)" 'codex:sol@high|2|spread: claude is busy in lane 1, so codex:sol@high (next in the chain) takes this stage'
  $r = Select-SpreadCandidate @($cl, $cx) @() $fitsAll $poolOf
  Check 'C1: nothing busy: the chain order is kept' "$(Format-Cand $r.cands[0])|$($r.note)" 'claude:sonnet@high|'
  $r = Select-SpreadCandidate @($cl, $cx) @([pscustomobject]@{ lane = 1; pool = 'codex'; role = 'executor' }) $fitsAll $poolOf
  Check 'C1: the first pick is not on a busy pool: kept' "$(Format-Cand $r.cands[0])|$($r.note)" 'claude:sonnet@high|'
  $r = Select-SpreadCandidate @($cl, $cx) $busyCl { param($c) if ($c.agent -eq 'codex') { 'codex is at 100 %' } else { '' } } $poolOf
  Check 'C1: the other plan does not fit: the first stays' "$(Format-Cand $r.cands[0])|$($r.note)" 'claude:sonnet@high|'
  $r = Select-SpreadCandidate @($cl, $cx) @($busyCl + [pscustomobject]@{ lane = 2; pool = 'codex'; role = 'tester' }) $fitsAll $poolOf
  Check 'C1: every plan is busy: kept' "$(Format-Cand $r.cands[0])|$($r.note)" 'claude:sonnet@high|'
  $clStage = @{ agent = 'claude'; model = 'sonnet'; effort = 'high'; agentFrom = 'stage' }
  $r = Select-SpreadCandidate @($clStage, $cx) $busyCl $fitsAll $poolOf
  Check 'C1: a pick named at the stage level (relay switch) is never moved' "$(Format-Cand $r.cands[0])|$($r.note)" 'claude:sonnet@high|'
  $r = Select-SpreadCandidate @($cl, $ag, $cx) $busyCl $fitsAll $poolOf
  Check 'C1: the first LATER member on a free plan is the one that moves (chain order among the rest kept)' "$(($r.cands | ForEach-Object { Format-Cand $_ }) -join ' | ')" 'antigravity:flash | claude:sonnet@high | codex:sol@high'
  $r = Select-SpreadCandidate @($cl, $cx) $busyCl { param($c) if ($c.agent -eq 'claude') { 'out' } else { '' } } $poolOf
  Check 'C1: the first that does not fit is no reason to move: codex fits first, nothing to spread' "$(Format-Cand $r.cands[0])|$($r.note)" 'claude:sonnet@high|'
  $r = Select-SpreadCandidate @($cl) $busyCl $fitsAll $poolOf
  Check 'C1: a one-member chain (Claude-only deny) is untouched' "$(Format-Cand $r.cands[0])|$($r.note)" 'claude:sonnet@high|'

  # the busy pools, from status files of a run folder and its lanes
  $runF = Join-Path $tmp 'spread-run'; $w1 = Join-Path $tmp 'spread-w1'; $w2 = Join-Path $tmp 'spread-w2'; $w3 = Join-Path $tmp 'spread-w3'
  foreach ($d in @($runF, $w1, $w2, $w3)) { New-Item -ItemType Directory -Path (Join-Path $d '.ai\relay') -Force | Out-Null }
  function Put-Status([string]$dir, $o) { [IO.File]::WriteAllText((Join-Path $dir '.ai\relay\status.json'), ($o | ConvertTo-Json -Depth 5 -Compress), $utf8) }
  $now = (Get-Date).ToString('o'); $old = (Get-Date).AddMinutes(-30).ToString('o')
  Put-Status $w1 @{ state = 'running'; role = 'executor'; pool = 'claude'; updated = $now }
  Put-Status $w2 @{ state = 'running'; role = 'executor'; pool = 'codex'; updated = $now }
  Put-Status $w3 @{ state = 'running'; role = 'tester'; pool = 'claude'; updated = $old }
  Put-Status $runF @{ state = 'running'; role = ''; pool = ''; updated = $now; lanes = @(
    @{ lane = 1; state = 'running'; worktree = $w1 }, @{ lane = 2; state = 'running'; worktree = $w2 }, @{ lane = 3; state = 'running'; worktree = $w3 },
    @{ lane = 4; state = 'merging'; worktree = $w1 }, @{ lane = 5; state = 'running'; worktree = (Join-Path $tmp 'no-such') }) }
  $bp = @(Get-LaneBusyPools $runF 2)
  Check 'C1: lane 2 sees lane 1 (claude); not itself, not a stale status (30 min), not a merging lane, not an unreadable one' (($bp | ForEach-Object { "$($_.lane):$($_.pool):$($_.role)" }) -join ',') '1:claude:executor'
  Check 'C1: lane 1 sees lane 2 (codex)' ((@(Get-LaneBusyPools $runF 1) | ForEach-Object { "$($_.lane):$($_.pool)" }) -join ',') '2:codex'
  Check 'C1: no status file at all: nothing busy' "$(@(Get-LaneBusyPools (Join-Path $tmp 'nowhere') 1).Count)" '0'
  Put-Status $runF @{ state = 'running'; role = 'planner'; pool = 'claude'; updated = $now; lanes = @() }
  Check 'C1: the run relay''s own stage in progress counts too (lane 0)' ((@(Get-LaneBusyPools $runF 1) | ForEach-Object { "$($_.lane):$($_.pool)" }) -join ',') '0:claude'
  $srcR = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  Check 'C1: the hook runs only in a lane (or the explain simulation), for the setting, never for a once-kind role' ([bool]($srcR -match [regex]::Escape('if (($LaneOf -or $null -ne $script:busySim) -and -not $isOnce -and [bool](Default-Of ''lanesSpread'' $true))'))) 'True'
  Check 'C1: the hook sits after Get-Demoted and before the Candidate-Fits loop' ([bool]($srcR.IndexOf('$dem = Get-Demoted $role') -lt $srcR.IndexOf('Select-SpreadCandidate $cands') -and $srcR.IndexOf('Select-SpreadCandidate $cands') -lt $srcR.IndexOf('$r = Candidate-Fits $c $role'))) 'True'
  Check 'C1: the setting is in the catalog' ([bool]([IO.File]::ReadAllText((Join-Path $root 'relay-config.ps1')) -match "'lanesSpread' 'bool' \`$true")) 'True'

  # C2: Agent-Fits in a lane counts the other lanes' predicted use against the same reserve
  foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in @('Agent-Fits', 'Get-BusyPools')) { . ([scriptblock]::Create($f.Extent.Text)) } }
  function Agent-Out([string]$a) { $null }
  function Plan-5h([string]$a) { @{ used = $script:c2Used; resets = $null } }
  function Claude-Cap([string]$role) { 75.0 }
  function Fb-Of([string]$k, $d) { if ($k -eq 'predict') { return $true }; return $d }
  function Predict-Use([string]$a, [string]$role) { 10.0 }
  $script:fbWait = 30; $script:fbMaxWait = 30; $script:busySim = $null; $script:busyCache = $null; $script:c2Used = 60.0
  $LaneOf = ''
  Check 'C2: not in a lane: 60 % + 10 % predicted fits the 75 % reserve' "$(Agent-Fits 'claude' 'executor')" 'True'
  $LaneOf = $runF; $Lane = 2
  Put-Status $runF @{ state = 'running'; role = ''; pool = ''; updated = $now; lanes = @(@{ lane = 1; state = 'running'; worktree = $w1 }) }
  $script:busyCache = $null
  Check 'C2: in lane 2 with lane 1 busy on claude: 60 + 10 + 10 > 75, does not fit' "$(Agent-Fits 'claude' 'executor')" 'False'
  $script:c2Used = 50.0; $script:busyCache = $null
  Check 'C2: ... and fits when the plan has room for both (50 + 10 + 10 <= 75)' "$(Agent-Fits 'claude' 'executor')" 'True'
  $script:c2Used = 60.0; $script:busyCache = $null
  Put-Status $runF @{ state = 'running'; role = ''; pool = ''; updated = $now; lanes = @(@{ lane = 1; state = 'running'; worktree = $w2 }) }
  Check 'C2: lane 1 busy on codex does not count against Claude' "$(Agent-Fits 'claude' 'executor')" 'True'
  $LaneOf = ''; $Lane = 0; $script:busyCache = $null
  $script:busySim = @([pscustomobject]@{ lane = 1; pool = 'claude'; role = 'executor' })
  Check 'C2: the explain simulation counts the earlier lane the same way' "$(Agent-Fits 'claude' 'executor')" 'False'
  $script:busySim = $null
  Remove-Item Function:\Agent-Out, Function:\Plan-5h, Function:\Claude-Cap, Function:\Fb-Of, Function:\Predict-Use -ErrorAction SilentlyContinue
}
finally {
  Set-Location -LiteralPath $root
  Remove-Item Env:RELAY_LANES_RAM_FLOOR_GB -ErrorAction SilentlyContinue
  try {
    foreach ($d in @(Get-ChildItem -LiteralPath $tmp -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName '.git') })) {
      & git -C $d.FullName worktree prune 2>$null
    }
  } catch {}
  if (Test-Path -LiteralPath $tmp) {
    try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction Stop }
    catch { $script:fail++; Write-Warning "Could not remove test folder: $tmp" }
  }
}
Write-Host ("`n{0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
exit $(if ($script:fail) { 1 } else { 0 })
