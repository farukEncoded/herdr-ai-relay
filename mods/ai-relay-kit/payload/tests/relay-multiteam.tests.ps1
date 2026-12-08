# Tests for the multi-team queue (T-007, D-054): relay-queue.ps1 and the queue parts of ai-relay.ps1.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-multiteam.tests.ps1
# No Pester needed. Everything is written to a temp folder; no agent, no Herdr, no network. The real queue functions
# load from ai-relay.ps1 by name; Run-Job, Run-Pass and the screens are stubs that record what they were given.
#
# -RecordGolden writes tests\fixtures\queue-golden.json: the Run-Job calls and the planning prompt of a queue with no
# Team:/Depends:/Handoff: lines. It was recorded from the code BEFORE T-007, so the golden checks prove a plain queue
# still runs exactly as it did.
param([switch]$RecordGolden)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$goldenFile = Join-Path $PSScriptRoot 'fixtures\queue-golden.json'
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
function Throws-Re([string]$name, [string]$pat, [scriptblock]$sb) {
  try { & $sb; $script:fail++; Write-Host "  FAIL $name (no error)" -ForegroundColor Red }
  catch { if ($_.Exception.Message -match $pat) { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
          else { $script:fail++; Write-Host "  FAIL $name`n       msg: $($_.Exception.Message)" -ForegroundColor Red } }
}

# ---------- load ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-org.ps1')   # Stage-Message asks Get-OrgLine (T-034)
. (Join-Path $root 'relay-report.ps1')   # T-052: Get-ReportTaskState (Get-TaskOutcome)
if (Test-Path (Join-Path $root 'relay-queue.ps1')) { . (Join-Path $root 'relay-queue.ps1') }
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
# Real functions from ai-relay.ps1. Names that don't exist (yet) are simply not loaded.
$want = @('Quote-Arg', 'Invoke-Native', 'Model-Args', 'Default-Of', 'Sel-Of', 'Get-Team', 'Set-RunTeam', 'Parse-Stages',
          'Get-ProjectProfile', 'Sel-Budget', 'Get-SelLayers', 'Get-RunQuality', 'Get-QualityTable', 'Quality-Refusal', 'Set-StageQuality', 'Get-Tuning', 'Read-Json', 'Role-Kind', 'Role-Has', 'Role-MayFree',
          'Team-Kinds', 'Team-SelectionLabels', 'Team-Labels', 'Agent-Denied', 'Strengths-Text', 'Profile-List', 'Model-ValueText',
          'Read-QueueTask', 'Load-Queue', 'Show-Queue', 'Test-QueueApproval', 'Run-Queue', 'Find-RunTask', 'Find-Secrets',
          # T-007
          'Initialize-RunContext', 'Save-TeamContext', 'Get-TeamContext', 'Use-TeamContext', 'Add-RefinerJob', 'Queue-AgentsText',
          'Clear-FailedTeamContexts',
          'Get-QueueTeamKinds', 'Save-HandoffFiles', 'Add-HandoffTasks', 'Close-Handoff', 'Get-TeamsGuideText',
          'Test-Committed', 'Write-HandoffNote', 'Get-QueueTeamKinds', 'Get-HandoffReport', 'Git-Out',
          'Get-HeaderStageLines',   # T-025
          'Test-TaskNoCheck', 'Get-TaskOutcome', 'Get-QueueOutcomes')   # T-052
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) }
}
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in @('Write-Status', 'Write-NightReport', 'Write-TaskOutcome') }, $true)) {
  . ([scriptblock]::Create(($f.Extent.Text -replace "^function $($f.Name)", "function Real-$($f.Name -replace '^Write-', '')")))
}
$bc = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:builtinCoding' }, $true)
. ([scriptblock]::Create($bc.Extent.Text))
$bs = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$builtinStrengths' }, $true)
. ([scriptblock]::Create($bs.Extent.Text))

# ---------- fixed settings (never the user's relay-defaults.json: the golden must not move with it) ----------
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
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-multi-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$userTeams = Join-Path $tmp 'user-teams'; $builtTeams = Join-Path $tmp 'builtin-teams'
foreach ($d in @($userTeams, $builtTeams)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$script:teamDirsOverride = @{ user = $userTeams; 'built-in' = $builtTeams }
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$script:gitExe = (Get-Command git | Select-Object -First 1).Source
$script:relayHome = $root

# ---------- stubs: nothing here starts an agent or waits for a person ----------
function Reset-JobSel { $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''; explore = $null } }
function Show-ChainPlanChecks($roles, [string]$indent = '  ') { $script:checked += ,("$($script:Team): " + (($roles | ForEach-Object { $_.Role }) -join ',')); return 0 }
function Write-Status([string]$state, $st = $null, [string]$label = '', [string]$terminal = '', [string]$waiting = '') { $script:statusLog += ,"$state|$waiting" }
function Read-Choice([string]$prompt, [string]$nightAnswer) { $script:asked += ,$prompt; if ($script:onAsk) { & $script:onAsk }; if ($script:answers.Count) { $a = $script:answers[0]; $script:answers = @($script:answers | Select-Object -Skip 1); return $a }; return $nightAnswer }
function Write-NightReport([string]$how, [switch]$IncludeCurrentQueue) { }
function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '') { }
function Show-Summary { }
function Check-Controls { }
function Wait-QueueApproval($task) { $script:approvalAsked += ,$task.id; if ($script:approve -contains $task.id) { $script:verdict = 'APPROVED'; $task.verdict = 'APPROVED'; $task.state = 'done'; return $true }; return $false }
function Run-Pass($stages, [string]$label, [string]$context) {
  $script:planCalls += ,([ordered]@{ roles = (($stages | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ','); label = $label; context = $context })
  if ($script:planner) { & $script:planner }
}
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

# ---------- helpers: a temp project, its task files, one queue run ----------
function New-Project([string]$name) {
  $p = Join-Path $tmp $name
  if (Test-Path $p) { Remove-Item -Recurse -Force $p }
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\tasks') -Force | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\relay') -Force | Out-Null
  return $p
}
function Write-Task([string]$project, [string]$id, [string]$title, [string]$header = '', [string]$status = 'planned', [string]$body = '') {
  $dash = [string][char]0x2014
  $t = "# $id $title $dash status: $status`r`n`r`n" + $(if ($header) { "$header`r`n`r`n" } else { '' }) + "## Goal`r`nSomething.`r`n`r`n## Acceptance criteria`r`n- [ ] it works`r`n$body"
  [IO.File]::WriteAllText((Join-Path $project ".ai\tasks\$id-x.md"), $t, $utf8)
}
# Puts a second team in the temp user folder. The AI Relay Kit ships the coding pack only, so where this repo's own
# marketing and video packs are absent, a small stand-in with the same roles, kinds and agents is written instead.
function Add-TestTeam([string]$name) {
  $src = Join-Path $root "teams\$name"
  if (Test-Path (Join-Path $src 'team.json')) { Copy-Item -Recurse -LiteralPath $src -Destination $userTeams; return }
  # role | kind | agent
  $roles = @{ marketing = @('strategist|plan|claude', 'creative|build|codex', 'director|judge|codex')
              video = @('producer|plan|claude', 'cutter|build|antigravity', 'designer|build|codex', 'editor|build|claude', 'qc|check|antigravity', 'director|judge|claude') }[$name]
  $json = @($roles | ForEach-Object {
      $r, $kind, $agent = $_.Split('|')
      $o = [ordered]@{ role = $r; kind = $kind; agent = $agent; effort = 'high'; job = "Do the $r part of the task file." }
      if ($kind -eq 'plan') { $o.once = $true }
      if ($kind -eq 'judge') { $o.judge = $true }
      $o
    })
  $dir = Join-Path $userTeams $name
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $pack = [ordered]@{ name = $name; version = '1.0.0'; description = "Stand-in $name team."; roles = $json
                      useWhen = @("$name work"); inputs = @('a brief'); outputs = @('the result') }
  [IO.File]::WriteAllText((Join-Path $dir 'team.json'), (ConvertTo-Json -InputObject $pack -Depth 5), $utf8)
}
# One run-team start, as ai-relay.ps1 does it: the team, the refiner's job, the stage lists, then the run context.
function Start-Run([string]$project, [string]$team = 'coding', [string]$stagesSpec = '', [string]$loopSpec = '') {
  $script:Folder = $project
  $script:relayDir = Join-Path $project '.ai\relay'
  $script:stopFile = Join-Path $script:relayDir 'STOP'; $script:pauseFile = Join-Path $script:relayDir 'PAUSE'
  $script:defaults = $script:testDefaults
  $script:sel = $selJson | ConvertFrom-Json
  $script:roleKinds = Merge-RoleKinds $null
  $script:teamShadow = @{}
  Set-RunTeam $team
  $script:jobOf['refiner'] = 'Sharpen the task file.'
  $script:Stages = $(if ($stagesSpec) { $stagesSpec } else { ($script:teamRoles | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',' })
  $script:Loop = $(if ($loopSpec) { $loopSpec } else { ($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',' })
  $script:first = Parse-Stages $script:Stages
  $script:loopStages = Parse-Stages $script:Loop
  $script:runStagesBound = [bool]$stagesSpec; $script:runLoopBound = [bool]$loopSpec
  $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
  $script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}
  $script:overrides = [ordered]@{}; $script:projProfile = $null; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
  $script:currentTask = ''; $script:relayStart = Get-Date; $script:round = 0
  $script:queueList = New-Object System.Collections.ArrayList
  $script:calls = @(); $script:planCalls = @(); $script:checked = @(); $script:statusLog = @(); $script:asked = @()
  $script:answers = @(); $script:approvalAsked = @(); $script:approve = @(); $script:outcome = @{}
  $script:planner = $null; $script:onJob = $null; $script:onAsk = $null; $script:queueHeld = $false
  $script:Tasks = ''; $script:Overnight = $false; $script:PauseOnUnapproved = $false; $script:MaxRounds = 1
  $script:untilAt = [datetime]::MaxValue
  Reset-JobSel
  if (Get-Command Initialize-RunContext -ErrorAction SilentlyContinue) { Initialize-RunContext }
}
$HereTerminal = ''; $HereAgent = ''; $goalText = 'test goal'; $Effort = 'recommended'; $RunProfile = ''
$script:testDefaults = $null

# The three plain tasks of the golden queue: no Team:, no Depends:, no handoffs.
function New-GoldenProject {
  $p = New-Project 'golden'
  Write-Task $p 'T-001' 'First thing' 'Labels: size=S, risk=low'
  Write-Task $p 'T-002' 'Second thing' "Labels: kind=logic, size=M, risk=low`r`nRelay: executor=codex:sol@high, tester=claude:haiku"
  Write-Task $p 'T-003' 'Third thing' ''
  return $p
}
function Get-GoldenRun {
  # 1. -Tasks: the three tasks, the second not approved (no questions asked: the stub answers 'n' = next task).
  $p = New-GoldenProject
  Start-Run $p
  $script:Tasks = 'T-001,T-002,T-003'
  $script:outcome['T-002'] = 'CHANGES_REQUESTED'
  $script:answers = @('y', 'n')
  Run-Queue | Out-Null
  $tasksRun = @($script:calls); $asked = @($script:asked)
  # 2. A planned queue: the planning prompt and the calls.
  $p = New-GoldenProject
  Start-Run $p
  $script:planner = { [IO.File]::WriteAllText((Join-Path $script:relayDir 'queue.txt'), "1. T-003`r`n- T-001`r`nT-002 (assets)`r`n") }
  Run-Queue | Out-Null
  return [ordered]@{ tasksRun = $tasksRun; asked = $asked; plan = @($script:planCalls); plannedRun = @($script:calls) }
}
function ConvertTo-AsciiJson($obj) {
  $j = ConvertTo-Json -InputObject $obj -Depth 8
  return [regex]::Replace($j, '[^\x00-\x7F]', [Text.RegularExpressions.MatchEvaluator] { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

try {
  if ($RecordGolden) {
    $g = Get-GoldenRun 6>$null
    New-Item -ItemType Directory -Path (Split-Path $goldenFile -Parent) -Force | Out-Null
    [IO.File]::WriteAllText($goldenFile, (ConvertTo-AsciiJson $g) + "`n", $utf8)
    Write-Host "recorded $($g.tasksRun.Count) + $($g.plannedRun.Count) Run-Job calls to $goldenFile"
    return
  }

  Write-Host "`nHeader lines: only before the first '## ' heading (R2)" -ForegroundColor Cyan
  $dash = [string][char]0x2014
  $h = Read-TaskHeader "# T-009 X $dash status: planned`n`n**Team:** Marketing`nDepends on: T-005 (x T-9)`n`n## Notes`nTeam: video`nDepends: T-1`n" 'T-009'
  Check '**Team:** Marketing -> marketing' $h.team 'marketing'
  Check "Depends on: takes every id on its line" ($h.depends -join ',') 'T-005,T-9'
  Check 'no Handoff: line' $h.handoff ''
  $h = Read-TaskHeader "# T-009 X`r`n- Team: ``video```r`nDepends: T-009, t-002, T-002`r`nHandoff: H-007`r`n## Goal`r`n"
  Check 'CRLF, list item and backticks' "$($h.team)|$($h.depends -join ',')|$($h.handoff)" 'video|T-002|H-007'
  Check 'itself left out, and said' "$($h.self)" 'True'
  $h = Read-TaskHeader "# T-001 A $dash status: planned`n`n## Goal`nTeam: marketing`nDepends: T-002`nHandoff: H-001`n" 'T-001'
  Check 'a Team: after the first ## changes nothing' "$($h.team)|$(@($h.depends).Count)|$($h.handoff)" '|0|'
  $h = Read-TaskHeader "# T-001 A`nTeam charter: x`n<!-- Team: video -->`n``````text`nTeam: video`n```````nHandoffs: H-1`n" 'T-001'
  Check 'charter line, comment, code block and "Handoffs:" are not header lines' "$($h.team)|$($h.handoff)" '|'
  $h = Read-TaskHeader "# T-007 Multi $dash status: planned`n`nDepends on: T-005 (team packs with ``useWhen``). If T-005 is not approved by the time this`nstarts (T-009), stop." 'T-007'
  Check "T-007's own line reads as T-005" ($h.depends -join ',') 'T-005'
  $p = New-Project 'header'
  [IO.File]::WriteAllText((Join-Path $p '.ai\tasks\T-004-x.md'), "# T-004 X $dash status: testing`r`n`r`nTeam: video`r`nDepends: T-003`r`nHandoff: H-002`r`n`r`n## Goal`r`nx`r`n", $utf8)
  $ti = Read-TaskInfo $p 'T-004'
  Check 'Read-TaskInfo carries team, depends, handoff' "$($ti.status)|$($ti.team)|$($ti.depends -join ',')|$($ti.handoff)" 'testing|video|T-003|H-002'

  Write-Host "`nRun order and blocking (Get-QueuePlan, R4)" -ForegroundColor Cyan
  # Entries as 'id:dep1+dep2' (all pending); file statuses of tasks outside the queue in $files.
  function Q([string[]]$spec) {
    $l = New-Object System.Collections.ArrayList
    foreach ($s in $spec) { $x = $s -split ':'; [void]$l.Add([ordered]@{ id = $x[0]; state = 'pending'; why = ''; depends = [string[]]@($(if ($x.Count -gt 1 -and $x[1]) { $x[1] -split '\+' })) }) }
    return ,$l
  }
  $files = @{ 'T-100' = 'done'; 'T-101' = 'planned'; 'T-102' = '' }
  $statusOf = { param($id) if ($files.ContainsKey($id)) { return $files[$id] }; return $null }
  # Runs the plan to the end; $results: id -> how it ends. Returns "run order | id=state(why) of the rest".
  function Run-Plan($l, [hashtable]$results = @{}) {
    $ran = @()
    for ($i = 0; $i -lt 20; $i++) {
      $t = Get-QueuePlan $l $statusOf
      if (-not $t) { break }
      $ran += $t.id
      $t.state = $(if ($results.ContainsKey($t.id)) { $results[$t.id] } else { 'done' })
    }
    $rest = @($l | Where-Object { $_.state -ne 'done' } | ForEach-Object { "$($_.id)=$($_.state)$(if ($_.why) { "($($_.why))" })" })
    return "$($ran -join ',')|$($rest -join ';')"
  }
  Check '[A, B after A] runs A, B' (Run-Plan (Q 'T-001', 'T-002:T-001')) 'T-001,T-002|'
  Check '[B after A, A] runs A then B' (Run-Plan (Q 'T-002:T-001', 'T-001')) 'T-001,T-002|'
  Check 'A not approved blocks B' (Run-Plan (Q 'T-001', 'T-002:T-001') @{ 'T-001' = 'not approved' }) 'T-001|T-001=not approved;T-002=blocked(T-001 not approved)'
  Check 'A skipped blocks B and C through B' (Run-Plan (Q 'T-001', 'T-002:T-001', 'T-003:T-002') @{ 'T-001' = 'skipped' }) 'T-001|T-001=skipped;T-002=blocked(T-001 skipped);T-003=blocked(T-002 blocked)'
  Check 'blocking passes up the list too' (Run-Plan (Q 'T-003:T-002', 'T-002:T-001', 'T-001') @{ 'T-001' = 'not approved' }) 'T-001|T-003=blocked(T-002 blocked);T-002=blocked(T-001 not approved);T-001=not approved'
  Check 'a cycle blocks both, and its dependant' (Run-Plan (Q 'T-001:T-002', 'T-002:T-001', 'T-003:T-001', 'T-004')) 'T-004|T-001=blocked(cycle: T-001 -> T-002 -> T-001);T-002=blocked(cycle: T-002 -> T-001 -> T-002);T-003=blocked(T-001 blocked)'
  Check 'a task that depends on itself is a cycle' (Run-Plan (Q 'T-001:T-001')) '|T-001=blocked(cycle: T-001 -> T-001)'
  Check 'outside the queue, done: runs' (Run-Plan (Q 'T-001:T-100')) 'T-001|'
  Check 'outside and planned: blocked' (Run-Plan (Q 'T-001:T-101')) '|T-001=blocked(T-101 is not done and not in this queue (status planned))'
  Check 'outside without a status: blocked' (Run-Plan (Q 'T-001:T-102')) '|T-001=blocked(T-102 is not done and not in this queue)'
  Check 'no task file: blocked' (Run-Plan (Q 'T-001:T-999')) '|T-001=blocked(T-999 has no task file)'
  Check 'time-stopped blocks its dependants' (Run-Plan (Q 'T-001', 'T-002:T-001') @{ 'T-001' = 'not started (time)' }) 'T-001|T-001=not started (time);T-002=blocked(T-001 not started (time))'
  Check 'two dependencies: waits for both' (Run-Plan (Q 'T-003:T-001+T-002', 'T-001', 'T-002')) 'T-001,T-002,T-003|'
  $l = Q 'T-001', 'T-002:T-001', 'T-003:T-002', 'T-004'
  $l[0].state = 'not approved'
  Check 'Get-Dependants: direct and through others' ((Get-Dependants $l 'T-001') -join ',') 'T-002,T-003'
  Check 'and changes nothing' (($l | ForEach-Object { $_.state }) -join ',') 'not approved,pending,pending,pending'

  Write-Host "`nStage lists per task (R4)" -ForegroundColor Cyan
  function S($spec) { return @($spec -split ',' | ForEach-Object { [pscustomobject]@{ Role = ($_ -split '=')[0]; Agent = ($_ -split '=')[1] } }) }
  function T($l) { return ((@($l) | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ',') }
  $tc = @{ all = (S 'strategist=claude,creative=codex,director=codex'); loop = (S 'creative=codex,director=codex') }
  $rc = @{ all = (S 'planner=claude,executor=claude,tester=codex,reviewer=claude'); loop = (S 'executor=claude,tester=codex,reviewer=claude') }
  $x = Get-TaskStageLists $rc $true $false
  Check 'run team task: loop in both passes' "$(T $x.first) / $(T $x.loop)" 'executor=claude,tester=codex,reviewer=claude / executor=claude,tester=codex,reviewer=claude'
  $x = Get-TaskStageLists $tc $false $false
  Check 'another team: all 3 first, 2 in fix rounds' "$(T $x.first) / $(T $x.loop)" 'strategist=claude,creative=codex,director=codex / creative=codex,director=codex'
  $x = Get-TaskStageLists $rc $true $true
  Check 'handoff task of the run team: its plan role first' (T $x.first) 'planner=claude,executor=claude,tester=codex,reviewer=claude'
  $x.first[0].Agent = 'zzz'
  Check 'the lists are copies' $rc.all[0].Agent 'claude'

  Write-Host "`nHandoff text, ids and the task it becomes (R5)" -ForegroundColor Cyan
  $hoText = "# H-001 Launch post for the export feature $dash status: open`r`nFrom: coding (T-012)`r`nTo: marketing`r`nDue: this run`r`n`r`n## What`r`nA launch post about the export.`r`n`r`n## Inputs                 (they stay the sender's)`r`n- src/export.md`r`n`r`n## Acceptance`r`n- [ ] one post`r`n- [ ] names the file formats`r`n"
  $h = Read-Handoff $hoText 'H-001.md'
  Check 'fields' "$($h.id)|$($h.title)|$($h.status)|$($h.from)|$($h.fromTask)|$($h.to)|$($h.depends -join ',')|$($h.due)" 'H-001|Launch post for the export feature|open|coding|T-012|marketing|T-012|this run'
  Check 'sections' "$($h.what)|$($h.inputs)|$($h.acceptance -replace "`n", '/')" 'A launch post about the export.|- src/export.md|- [ ] one post/- [ ] names the file formats'
  $h2 = Read-Handoff "# H-002 Status: weekly report - status: queued (T-021)`nFrom: coding`nTo: Design`nDepends: none`n## What`nx`n``````text`n## not a heading`n```````ny`n## Inputs`n" 'H-002-x.md'
  Check 'the last status: counts; queued names its task' "$($h2.title)|$($h2.status)|$($h2.statusTask)|$($h2.to)" 'Status: weekly report|queued|T-021|design'
  Check 'an explicit empty Depends stays empty; a code block stays in its section' "$(@($h2.depends).Count)|$($h2.what -replace "`n", '/')" '0|x/```text/## not a heading/```/y'
  Check 'no status in the title' (Read-Handoff "# H-003 Thing`nTo: video`n" 'H-003.md').status ''
  $h.rel = '.ai/handoffs/H-001.md'
  $c = ConvertTo-HandoffTask $h 'T-021'
  Check 'task file name' $c.file 'T-021-launch-post-for-the-export-feature.md'
  $wantTask = @("# T-021 Launch post for the export feature $dash status: planned", '', 'Labels: size=M, risk=low', 'Team: marketing', 'Handoff: H-001', 'Depends: T-012', '',
    '## Goal', 'A launch post about the export.', '', '## Inputs', '- src/export.md', '', '## Acceptance criteria', '- [ ] one post', '- [ ] names the file formats', '',
    '## Notes', "From team coding via H-001; do not edit coding's deliverables.", 'Handoff file: .ai/handoffs/H-001.md, from task T-012, due: this run.', '', '## Test report', '', '## Review', '') -join "`n"
  Check 'task file text' $c.text $wantTask
  $hdr = Read-TaskHeader $c.text 'T-021'
  Check 'the new task reads back its header' "$($hdr.team)|$($hdr.depends -join ',')|$($hdr.handoff)" 'marketing|T-012|H-001'
  $bare = Read-Handoff "# H-004 $([char]0x0995) $dash status: open`nTo: video`nLabels: size=L, risk=high`n## What`nw`n" 'H-004.md'
  $c = ConvertTo-HandoffTask $bare 'T-030'
  Check 'a non-ASCII title still gives an ASCII file name; own labels kept' "$($c.file)|$([bool]($c.text -match 'Labels: size=L, risk=high'))|$([bool]($c.text -match 'Depends:'))" 'T-030-h-004.md|True|False'
  $q = Set-HandoffStatus $hoText 'queued (T-021)'
  Check 'status in the title, rest untouched' $q ($hoText.Replace('status: open', 'status: queued (T-021)'))
  Check 'done over queued' (Set-HandoffStatus $q 'done (T-021, 2026-12-04)') ($hoText.Replace('status: open', 'status: done (T-021, 2026-12-04)'))
  Check 'a title without a status gets one' (Set-HandoffStatus "# H-005 X`nbody status: y`n" 'queued (T-1)') "# H-005 X $dash status: queued (T-1)`nbody status: y`n"

  $p = New-Project 'ids'
  Check 'first ids' "$(Get-NextTaskId $p) $(Get-NextHandoffId $p)" 'T-001 H-001'
  Write-Task $p 'T-004' 'four'
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\archive\tasks'), (Join-Path $p '.ai\handoffs') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\archive\tasks\T-017-old.md'), '# T-017 old', $utf8)
  [IO.File]::WriteAllText((Join-Path $p '.ai\handoffs\H-002-x.md'), "# H-002 x $dash status: open", $utf8)
  [IO.File]::WriteAllText((Join-Path $p '.ai\handoffs\H-010.md'), "# H-010 caf$([char]0xE9) $dash status: done (T-001, 2026-12-01)", $utf8)
  Check 'ids skip the archive too' "$(Get-NextTaskId $p) $(Get-NextHandoffId $p)" 'T-018 H-011'
  Check 'the list: by number, UTF-8 titles' ((Get-HandoffList $p | ForEach-Object { "$($_.id)=$($_.title)=$($_.status)" }) -join ';') "H-002=x=open;H-010=caf$([char]0xE9)=done"
  Check 'no handoffs folder: nothing' @(Get-HandoffList (New-Project 'empty')).Count 0

  Write-Host "`nThe queue planner's team list (R6)" -ForegroundColor Cyan
  $long = 'w' * 100
  $cat = @(
    @{ name = 'coding'; source = 'relay-defaults'; description = ''; error = ''; roles = @(@{ role = 'planner' }, @{ role = 'executor' }, @{ role = 'reviewer' }); useWhen = @(); inputs = @(); outputs = @() },
    @{ name = 'marketing'; source = 'built-in'; description = 'Marketing assets and copy.'; error = ''; roles = @(); useWhen = @($long, 'two', 'three', 'four'); inputs = @('a brief'); outputs = @('assets') },
    @{ name = 'broken'; source = 'user'; description = 'x'; error = 'team.json: bad'; roles = @(); useWhen = @(); inputs = @(); outputs = @() })
  $g = Format-TeamsGuide $cat 'coding' @('coding')
  Check 'both loadable teams, the broken one left out' "$([bool]($g -match '\[coding: roles planner -> executor -> reviewer\]'))|$([bool]($g -match '\[marketing: Marketing assets and copy\.; use when: '))|$([bool]($g -match 'broken'))" 'True|True|False'
  Check 'needs and delivers' ([bool]($g.Contains('needs: a brief; delivers: assets]'))) 'True'
  Check 'at most 3 items, each cut at 80' "$([bool]($g.Contains(('w' * 77) + '... / two / three;')))|$([bool]($g -match 'four'))" 'True|False'
  $big = Format-TeamLine @{ name = 'big'; description = 'd' * 300; useWhen = @($long, $long, $long); inputs = @($long, 'a brief'); outputs = @($long, 'exports/final.mp4'); roles = @() }
  Check 'a team line is at most 400, long texts shortened to fit' "$($big.Length -le 400)|$($big.Length -gt 380)|$($big -match '^big: d+\.\.\.; use when: w+\.\.\. / w+\.\.\. / w+\.\.\.; needs: w+\.\.\. / a brief; delivers: ')" 'True|True|True'
  Check 'short items keep all their words, the end is never cut' ($big.EndsWith('/ exports/final.mp4')) 'True'
  Check 'one paragraph' ([bool]($g -match "[`r`n]")) 'False'
  Check 'the rules' "$([bool]($g.Contains('One task = one team.')))|$([bool]($g.Contains("Write 'Team: <name>' in the header of every task that is not for team coding")))|$([bool]($g.Contains("'Depends: T-xxx'")))|$([bool]($g.Contains('Labels kind= applies to coding only')))|$([bool]($g.Contains('Write queue.txt in dependency order.')))" 'True|True|True|True|True'
  Check 'one loadable team: nothing at all' (Format-TeamsGuide @($cat[0], $cat[2]) 'coding' @('coding')) ''

  Write-Host "`nGolden: a queue without Team:/Depends:/Handoff: runs as before T-007" -ForegroundColor Cyan
  $want_ = [IO.File]::ReadAllText($goldenFile) | ConvertFrom-Json
  $got_ = (ConvertTo-AsciiJson (Get-GoldenRun 6>$null)) | ConvertFrom-Json
  foreach ($part in @('tasksRun', 'asked', 'plan', 'plannedRun')) {
    Check "golden $part" (ConvertTo-Json -InputObject @($got_.$part) -Depth 8 -Compress) (ConvertTo-Json -InputObject @($want_.$part) -Depth 8 -Compress)
  }

  Write-Host "`nTwo teams in one queue: each task with its own team (AC1)" -ForegroundColor Cyan
  Add-TestTeam 'marketing'
  $p = New-Project 'two'
  Write-Task $p 'T-001' 'Build the export' 'Labels: kind=logic, size=M, risk=low'
  Write-Task $p 'T-002' 'Launch post' "Labels: size=S, risk=low`r`nTeam: marketing`r`nDepends: T-001"
  Start-Run $p
  $runJobs = (@($script:jobOf.Keys) | Sort-Object | ForEach-Object { "$_ = $($script:jobOf[$_])" }) -join ' / '
  $script:Tasks = 'T-002,T-001'   # the dependant listed first: it waits
  Run-Queue 6>$null | Out-Null
  $c = @($script:calls)
  Check 'order: the dependency first' (($c | ForEach-Object { $_.task }) -join ',') 'T-001,T-002'
  Check 'coding task: coding team, judge, loop roles only' "$($c[0].team)|$($c[0].judge)|$($c[0].first)|$($c[0].loop)" 'coding|reviewer|executor=antigravity,tester=codex,reviewer=claude|executor=antigravity,tester=codex,reviewer=claude'
  Check 'marketing task: all roles first, creative and director in fix rounds' "$($c[1].team)|$($c[1].judge)|$($c[1].first)|$($c[1].loop)" 'marketing|director|strategist=claude,creative=codex,director=codex|creative=codex,director=codex'
  Check 'marketing jobs, not coding ones' "$([bool]($c[1].jobs -match 'strategist = '))|$([bool]($c[1].jobs -match 'executor'))|$([bool]($c[1].jobs -match 'refiner = Sharpen'))" 'True|False|True'
  Check 'marketing agents shown for its roles' ([bool]($c[1].agents -match '^strategist=claude[^,]*, creative=codex[^,]*, director=codex')) 'True'
  Check 'team and handoff text for the other team only' "$([bool]($c[0].context -match 'belongs to team'))|$([bool]($c[1].context -match 'This task belongs to team marketing; its roles are strategist, creative, director\. '))" 'False|True'
  Check 'two teams installed: every task is told how to hand work over' "$([bool]($c[0].context -match 'write \.ai/handoffs/H-<next>\.md \(format in .*docs\\teams\.md\) instead of doing that work\. $'))|$([bool]($c[1].context -match 'handoffs/H-<next>'))" 'True|True'
  Check 'the plan check ran in each task''s team' ($script:checked -join ' ; ') 'marketing: strategist,creative,director ; coding: executor,tester,reviewer'
  Check 'the run team is back' "$($script:Team)|$($script:judgeRole)|$(($script:first | ForEach-Object { $_.Role }) -join ',')|$($script:Stages)" 'coding|reviewer|planner,executor,tester,reviewer|planner=claude,executor=antigravity,tester=codex,reviewer=claude'
  Check 'its jobs too' ((@($script:jobOf.Keys) | Sort-Object | ForEach-Object { "$_ = $($script:jobOf[$_])" }) -join ' / ') $runJobs
  Check 'queue entries carry team, depends and kinds' (($script:queueList | ForEach-Object { "$($_.id):$($_.team):$(@($_.depends) -join '+'):$(($_.kinds.Keys) -join '/'):$($_.state)" }) -join ' ') 'T-002:marketing:T-001:strategist/creative/director:done T-001:coding::planner/executor/tester/reviewer:done'

  # The run's -Stages/-Loop choices stay with the run team; a Relay: line still names the task's own roles.
  $p = New-Project 'choices'
  Write-Task $p 'T-001' 'Build it'
  Write-Task $p 'T-002' 'Post it' "Team: marketing`r`nRelay: creative=claude:haiku, director=claude:haiku"
  Start-Run $p 'coding' 'executor=claude,tester=claude,reviewer=claude' 'executor=claude,tester=claude,reviewer=claude'
  $script:Tasks = 'T-001,T-002'
  Run-Queue 6>$null | Out-Null
  $c = @($script:calls)
  Check 'run choices on the run team' "$($c[0].loop)" 'executor=claude,tester=claude,reviewer=claude'
  Check 'not on another team; its Relay: line does' "$($c[1].first)" 'strategist=claude,creative=claude,director=claude'

  Write-Host "`nA team that can't load blocks only its tasks (AC6)" -ForegroundColor Cyan
  $p = New-Project 'unknown'
  Write-Task $p 'T-001' 'Make a deck' 'Team: design'
  Write-Task $p 'T-002' 'Needs the deck' 'Depends: T-001'
  Write-Task $p 'T-003' 'Own work' ''
  Start-Run $p
  $script:Tasks = 'T-001,T-002,T-003'
  Run-Queue 6>$null | Out-Null
  Check 'the next task still runs' (($script:calls | ForEach-Object { $_.task }) -join ',') 'T-003'
  Check 'blocked, with the reason' ([bool]($script:queueList[0].why -match "^team 'design' can't be loaded: No team 'design'")) 'True'
  Check 'and its dependant' "$($script:queueList[1].state)|$($script:queueList[1].why)" 'blocked|T-001 blocked'
  Check 'the run team is untouched' "$($script:Team)|$($script:judgeRole)" 'coding|reviewer'
  New-Item -ItemType Directory -Path (Join-Path $userTeams 'broken') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $userTeams 'broken\team.json'), '{ "name": "broken", "version": "1.0.0", "description": "x", "roles": [ { "role": "a", "kind": "chekc", "job": "x" } ] }', $utf8)
  $p = New-Project 'broken'
  Write-Task $p 'T-001' 'Broken team' 'Team: broken'
  Write-Task $p 'T-002' 'Own work' ''
  Start-Run $p
  $script:Tasks = 'T-001,T-002'
  Run-Queue 6>$null | Out-Null
  Check 'a broken pack: blocked with its error, the queue goes on' "$(($script:calls | ForEach-Object { $_.task }) -join ',')|$([bool]($script:queueList[0].why -match '^team ''broken'' can''t be loaded: Team ''broken'': '))" 'T-002|True'
  Remove-Item -Recurse -Force (Join-Path $userTeams 'broken')
  Check 'a status read from the task file' "$(Get-TaskFileStatus $p 'T-002')|$($null -eq (Get-TaskFileStatus $p 'T-0'))" 'planned|True'

  Write-Host "`nDependencies in the queue (AC4)" -ForegroundColor Cyan
  $p = New-Project 'deps'
  Write-Task $p 'T-001' 'A' ''
  Write-Task $p 'T-002' 'B' 'Depends: T-001'
  Write-Task $p 'T-003' 'C' 'Depends: T-002'
  Write-Task $p 'T-004' 'D' ''
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\archive\tasks') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\archive\tasks\T-009-old.md'), "# T-009 Old $([char]0x2014) status: done`n", $utf8)
  Write-Task $p 'T-005' 'E' 'Depends: T-009'
  Start-Run $p
  $script:Tasks = 'T-001,T-002,T-003,T-004,T-005'
  $script:outcome['T-001'] = 'CHANGES_REQUESTED'
  $script:answers = @('y', 'n')
  Run-Queue 6>$null | Out-Null
  Check 'not approved: dependants blocked, the rest run' (($script:calls | ForEach-Object { $_.task }) -join ',') 'T-001,T-004,T-005'
  Check 'reasons' (($script:queueList | ForEach-Object { "$($_.id)=$($_.state)$(if ($_.why) { "($($_.why))" })" }) -join ' ') 'T-001=not approved T-002=blocked(T-001 not approved) T-003=blocked(T-002 blocked) T-004=done T-005=done'
  Check 'the question names them' $script:asked[1] "`nT-001 was not approved. T-002, T-003 depend on it and can't run. [n]ext task anyway / [q]uit"
  Start-Run $p
  $script:Tasks = 'T-001,T-002,T-004'
  $script:outcome['T-001'] = 'CHANGES_REQUESTED'
  $script:answers = @('y', 'q')
  Run-Queue 6>$null | Out-Null
  Check 'q: the rest skipped' (($script:queueList | ForEach-Object { $_.state }) -join ',') 'not approved,skipped,skipped'
  # Overnight past the cutoff: nothing starts.
  Start-Run $p
  $script:Tasks = 'T-001,T-002'; $script:Overnight = $true; $script:untilAt = (Get-Date).AddMinutes(-1)
  Run-Queue 6>$null | Out-Null
  Check 'past the cutoff' (($script:queueList | ForEach-Object { $_.state }) -join ',') 'not started (time),not started (time)'
  # --PauseOnUnapproved: an approval recorded while paused makes the task done, so its dependant runs.
  Start-Run $p
  $script:Tasks = 'T-001,T-002'; $script:PauseOnUnapproved = $true; $script:approve = @('T-001')
  $script:outcome['T-001'] = 'CHANGES_REQUESTED'
  Run-Queue 6>$null | Out-Null
  Check 'approved while paused: the dependant runs' "$(($script:calls | ForEach-Object { $_.task }) -join ',')|$($script:approvalAsked -join ',')" 'T-001,T-002|T-001'
  # A pause that ends without approval holds the queue.
  Start-Run $p
  $script:Tasks = 'T-001,T-002'; $script:PauseOnUnapproved = $true
  $script:outcome['T-001'] = 'CHANGES_REQUESTED'
  Run-Queue 6>$null | Out-Null
  Check 'held' "$($script:queueHeld)|$(($script:calls | ForEach-Object { $_.task }) -join ',')" 'True|T-001'
  # A task's Depends: edited while the queue runs is read again.
  Start-Run $p
  $script:Tasks = 'T-001,T-004'
  $script:onJob = { param($id) if ($id -eq 'T-001') { Write-Task $script:Folder 'T-004' 'D' 'Depends: T-099' } }
  Run-Queue 6>$null | Out-Null
  Check 'a new Depends: line counts' "$(($script:calls | ForEach-Object { $_.task }) -join ',')|$($script:queueList[1].why)" 'T-001|T-099 has no task file'

  Write-Host "`nA failing stage: the run team comes back" -ForegroundColor Cyan
  $p = New-Project 'throws'
  Write-Task $p 'T-001' 'Post' 'Team: marketing'
  Start-Run $p
  $script:Tasks = 'T-001'
  $script:onJob = { param($id) throw 'stage failed' }
  Throws-Re 'the error reaches the relay' 'stage failed' { Run-Queue 6>$null | Out-Null }
  Check 'run team restored after a throw' "$($script:Team)|$($script:judgeRole)|$($script:Loop)" 'coding|reviewer|executor=antigravity,tester=codex,reviewer=claude'

  Write-Host "`nA handoff task of the run team starts with its plan role (R4)" -ForegroundColor Cyan
  $p = New-Project 'own-handoff'
  Write-Task $p 'T-001' 'Fix from marketing' 'Handoff: H-002'
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\handoffs') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\handoffs\H-002-fix.md'), "# H-002 Fix $([char]0x2014) status: queued (T-001)`nFrom: marketing (T-000)`nTo: coding`n## What`nfix`n", $utf8)
  Start-Run $p
  $script:Tasks = 'T-001'
  Run-Queue 6>$null | Out-Null
  Check 'planner first, then the loop' "$($script:calls[0].first) / $($script:calls[0].loop)" 'planner=claude,executor=antigravity,tester=codex,reviewer=claude / executor=antigravity,tester=codex,reviewer=claude'
  Check 'told to read it and check its inputs' ([bool]($script:calls[0].context -match 'It comes from handoff \.ai/handoffs/H-002-fix\.md \(from team marketing\): read it first, check its inputs exist before you work, never edit team marketing''s deliverables')) 'True'
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing')

  Write-Host "`nHandoffs in a git project (AC3)" -ForegroundColor Cyan
  function G([string[]]$a) { return (Invoke-Native $script:gitExe (@('-C', $script:Folder) + $a) 60) }
  $dash = [string][char]0x2014
  $p = New-Project 'handoffs'
  $script:Folder = $p
  [void](G @('init', '-q')); [void](G @('config', 'user.name', 'T')); [void](G @('config', 'user.email', 't@localhost')); [void](G @('config', 'core.autocrlf', 'false'))
  Write-Task $p 'T-001' 'Build the export'
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\handoffs'), (Join-Path $p '.ai\archive\tasks') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\archive\tasks\T-006-old.md'), "# T-006 Old $dash status: done`n", $utf8)
  function Write-Handoff([string]$file, [string]$id, [string]$to, [string]$what = 'A launch post.', [string]$title = 'Launch post', [string]$from = 'T-001') {
    [IO.File]::WriteAllText((Join-Path $script:Folder ".ai\handoffs\$file"), "# $id $title $dash status: open`nFrom: coding ($from)`nTo: $to`n`n## What`n$what`n`n## Inputs`n- src/export.md`n`n## Acceptance`n- [ ] one post`n", $utf8)
  }
  [IO.File]::WriteAllText((Join-Path $p 'work.txt'), "mine`n", $utf8)
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'start'))
  [IO.File]::WriteAllText((Join-Path $p 'work.txt'), "another agent's uncommitted work`n", $utf8)
  Write-Handoff 'H-001.md' 'H-001' 'marketing'
  [void](G @('add', '.ai/handoffs/H-001.md')); [void](G @('commit', '-q', '-m', 'handoff'))
  Write-Handoff 'H-002.md' 'H-002' 'marketing'   # not committed
  Write-Handoff 'H-003.md' 'H-003' 'design'
  [void](G @('add', '.ai/handoffs/H-003.md')); [void](G @('commit', '-q', '-m', 'handoff 3'))
  Add-TestTeam 'marketing'
  Start-Run $p
  $script:Tasks = 'T-001'
  Run-Queue 6>$null | Out-Null
  $new = Join-Path $p '.ai\tasks\T-007-launch-post.md'
  Check 'the committed handoff became T-007 (ids skip the archive)' "$(Test-Path $new)" 'True'
  $made = [IO.File]::ReadAllText($new)
  Check 'its task: team, handoff, depends, acceptance' "$([bool]($made -match '(?m)^Team: marketing$'))|$([bool]($made -match '(?m)^Handoff: H-001$'))|$([bool]($made -match '(?m)^Depends: T-001$'))|$($made.Contains('- [ ] one post'))" 'True|True|True|True'
  Check 'run after T-001, with marketing and its plan role first' (($script:calls | ForEach-Object { "$($_.task)=$($_.team)=$($_.first)" }) -join ' ') 'T-001=coding=executor=antigravity,tester=codex,reviewer=claude T-007=marketing=strategist=claude,creative=codex,director=codex'
  $today = (Get-Date).ToString('yyyy-MM-dd')
  $h1 = [IO.File]::ReadAllText((Join-Path $p '.ai\handoffs\H-001.md'))
  Check 'handoff closed when its task is done' (($h1 -split "`n")[0]) "# H-001 Launch post $dash status: done (T-007, $today)"
  $log = @((G @('log', '--format=%an|%s', '--reverse', '-3')).Out.Trim() -split "`r?`n")
  Check 'two relay commits, authored ai-relay' (($log | Select-Object -Last 2) -join ' ; ') 'ai-relay|[ai-relay] H-001 -> T-007: handoff queued ; ai-relay|[ai-relay] H-001 -> T-007: handoff done'
  $files = @((G @('show', '--name-only', '--format=', 'HEAD~1')).Out.Trim() -split "`r?`n" | Sort-Object)
  Check 'the queued commit holds exactly the task and the handoff' ($files -join ',') '.ai/handoffs/H-001.md,.ai/tasks/T-007-launch-post.md'
  $st = @((G @('status', '--porcelain', '-uall')).Out -split "`r?`n" | Where-Object { $_ -and $_ -notmatch '\.ai/relay/' } | ForEach-Object { $_.Trim() } | Sort-Object)
  Check 'other uncommitted work untouched' ($st -join ' ; ') '?? .ai/handoffs/H-002.md ; M work.txt'
  Check 'uncommitted and unknown-team handoffs stay open, with why' (($script:openHandoffs.Keys | ForEach-Object { "$_`: $($script:openHandoffs[$_])" }) -join ' ; ') "H-002: .ai/handoffs/H-002.md isn't committed yet (whoever wrote it commits it) ; H-003: needs team 'design', which isn't installed"
  Check 'and are not rewritten' "$([bool]([IO.File]::ReadAllText((Join-Path $p '.ai\handoffs\H-003.md')) -match 'status: open'))" 'True'
  Check 'the run team is back' "$($script:Team)|$($script:judgeRole)" 'coding|reviewer'

  # A handoff written during a task is queued after it; one whose task isn't approved stays queued.
  [void](G @('checkout', '-q', '--', 'work.txt')); Remove-Item -LiteralPath (Join-Path $p '.ai\handoffs\H-002.md'), (Join-Path $p '.ai\handoffs\H-003.md')
  [void](G @('add', '-A', '.ai/handoffs')); [void](G @('commit', '-q', '-m', 'tidy'))
  Write-Task $p 'T-008' 'More coding'
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'T-008'))
  Start-Run $p
  $script:Tasks = 'T-008'
  $script:onJob = { param($id) if ($id -eq 'T-008') {
      Write-Handoff 'H-004.md' 'H-004' 'marketing' 'Say it in a post.' 'Second post' 'T-008'
      [void](G @('add', '.ai/handoffs/H-004.md')); [void](G @('commit', '-q', '-m', 'agent writes a handoff')) } }
  $script:outcome['T-009'] = 'CHANGES_REQUESTED'
  Run-Queue 6>$null | Out-Null
  Check 'queued after the task that wrote it' (($script:calls | ForEach-Object { "$($_.task)=$($_.team)" }) -join ' ') 'T-008=coding T-009=marketing'
  Check 'not approved: the handoff stays queued' (([IO.File]::ReadAllText((Join-Path $p '.ai\handoffs\H-004.md')) -split "`n")[0]) "# H-004 Second post $dash status: queued (T-009)"

  # A handoff whose source task isn't done (and isn't in this queue) is queued but blocked.
  Write-Task $p 'T-012' 'Unfinished'
  Write-Handoff 'H-006.md' 'H-006' 'marketing' 'Later.' 'Later post' 'T-012'
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'T-012 and H-006'))
  Write-Task $p 'T-013' 'Other'
  Start-Run $p
  $script:Tasks = 'T-013'
  Run-Queue 6>$null | Out-Null
  $waiting = @($script:queueList | Where-Object { $_.handoff -eq 'H-006' })[0]
  Check 'queued and blocked until its source is done' "$($waiting.state)|$($waiting.why)" 'blocked|T-012 is not done and not in this queue (status planned)'

  # A handoff that looks like it holds a secret is not turned into a task.
  Write-Handoff 'H-005.md' 'H-005' 'marketing' "api_key = 'abcdefghijklmnop1234'" 'Secret one'
  [void](G @('add', '.ai/handoffs/H-005.md')); [void](G @('commit', '-q', '-m', 'oops'))
  Write-Task $p 'T-010' 'Own'
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'T-010'))
  Start-Run $p
  $script:Tasks = 'T-010'
  Run-Queue 6>$null | Out-Null
  Check 'no task from it' "$(@(Get-ChildItem (Join-Path $p '.ai\tasks') -Filter '*secret*').Count)|$($script:openHandoffs['H-005'])" '0|it may hold secrets'
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing')

  Write-Host "`nstatus.json, outcomes and the night report (AC5)" -ForegroundColor Cyan
  function Model-Short($a, $m) { return $m }
  function Changed-Lines($f, $b, $g) { return 0 }
  Add-TestTeam 'marketing'
  $p = New-Project 'status'
  $script:Folder = $p
  [void](G @('init', '-q')); [void](G @('config', 'user.name', 'T')); [void](G @('config', 'user.email', 't@localhost'))
  Write-Task $p 'T-001' 'Code' ''
  Write-Task $p 'T-002' 'Post' "Team: marketing`r`nDepends: T-001"
  Write-Task $p 'T-003' 'Deck' 'Team: design'
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\handoffs') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\handoffs\H-001.md'), "# H-001 A deck $dash status: open`nFrom: coding (T-001)`nTo: design`n## What`nx`n", $utf8)
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'start'))
  Start-Run $p
  $script:Tasks = 'T-001,T-002,T-003'
  $script:n = 0; $script:usageAt = Get-Date; $script:history = New-Object System.Collections.ArrayList
  $script:spend = @{ all = 0; openrouter = 0; tokens = 0 }; $script:relayStart = Get-Date; $MaxRounds = 1
  $script:onJob = { param($id)
    $script:job.startN = 0
    [void]$script:history.Add([ordered]@{ n = $script:history.Count + 1; role = $(if ($id -eq 'T-002') { 'creative' } else { 'executor' }); task = $id; agent = 'claude'; model = 'haiku'; state = 'done'; switches = @(); minutes = 1; usage = $null
                                          team = $script:Team; kind = (Role-Kind $(if ($id -eq 'T-002') { 'creative' } else { 'executor' })) })
    Real-Status 'running'
    Copy-Item -LiteralPath (Join-Path $script:relayDir 'status.json') -Destination (Join-Path $script:relayDir "status-$id.json")
    $script:verdict = 'APPROVED'; $script:jobRounds = 0
    Real-TaskOutcome $id }
  Run-Queue 6>$null | Out-Null
  $sj = [IO.File]::ReadAllText((Join-Path $script:relayDir 'status-T-002.json')) | ConvertFrom-Json
  Check 'top-level team is the running one, config keeps the run team' "$($sj.team)|$($sj.config.team)|$($sj.config.judge)" 'marketing|coding|reviewer'
  Check 'config stages are the run''s' "$($sj.config.stages)|$($sj.firstPass)|$($sj.loopSize)" 'planner=claude,executor=antigravity,tester=codex,reviewer=claude|4|3'
  Check 'queue entries: team, depends, handoff, why' (($sj.queue | ForEach-Object { "$($_.id):$($_.team):$(@($_.depends) -join '+'):$($_.state):$([bool]$_.why)" }) -join ' ') 'T-001:coding::done:False T-002:marketing:T-001:running:False T-003:design::blocked:True'
  Check 'stage entries: team and role kind' (($sj.stages | ForEach-Object { "$($_.role):$($_.team):$($_.kind)" }) -join ' ') 'executor:coding:build creative:marketing:build'
  Check 'config.kinds has both teams'' roles' "$($sj.config.kinds.executor)|$($sj.config.kinds.creative)|$($sj.config.kinds.director)|$($sj.config.kinds.reviewer)" 'build|build|judge|judge'
  $out = @([IO.File]::ReadAllLines((Join-Path $script:usageDir 'task-outcomes.jsonl')) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.project -eq 'status' })
  Check 'task outcomes carry the team' (($out | ForEach-Object { "$($_.task)=$($_.team)" }) -join ' ') 'T-001=coding T-002=marketing'
  $script:Overnight = $true; $script:nightBranch = 'relay/overnight-x'; $script:nightBase = 'abc'; $script:nightStart = Get-Date
  $script:cycle = 1; $script:firstGoal = 'g'; $name = 'status'; $script:allTasks = New-Object System.Collections.ArrayList
  foreach ($t in $script:queueList) { [void]$script:allTasks.Add($t) }
  Real-NightReport 'finished' 6>$null
  $rep = [IO.File]::ReadAllText((Join-Path $script:relayDir 'overnight-report.md'))
  Check 'report: Team column' ($rep.Contains('| Task | Team | State |')) 'True'
  Check 'report: each task with its team' "$($rep -match '\| T-002 Post \| marketing \| done \|')|$($rep -match '\| T-003 Deck \| design \| blocked: team ''design'' can''t be loaded')" 'True|True'
  Check 'report: handoffs, still open and why' ($rep.Contains("- H-001 A deck (coding -> design): open: needs team 'design', which isn't installed")) 'True'
  $script:Overnight = $false
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing')

  Write-Host "`nThe queue planner prompt (AC2)" -ForegroundColor Cyan
  $p = New-GoldenProject
  Add-TestTeam 'marketing'
  Add-TestTeam 'video'
  New-Item -ItemType Directory -Path (Join-Path $userTeams 'broken') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $userTeams 'broken\team.json'), '{ "name": "broken" }', $utf8)
  Start-Run $p
  $script:planner = { [IO.File]::WriteAllText((Join-Path $script:relayDir 'queue.txt'), "T-001`r`n") }
  Run-Queue 6>$null | Out-Null
  $ctx = [string]$script:planCalls[0].context
  Check 'every loadable team has its line' "$(@('coding', 'marketing', 'video') | Where-Object { $ctx -match "\[$($_): " })|$([bool]($ctx -match '\[broken'))" 'coding marketing video|False'
  Check 'the rule, with the run team and its kind labels' "$($ctx.Contains('One task = one team.'))|$($ctx.Contains('not for team coding'))|$($ctx.Contains('Labels kind= applies to coding only'))|$($ctx.Contains('Write queue.txt in dependency order.'))" 'True|True|True|True'
  $oneLine = -not ($ctx.Contains("`n") -or $ctx.Contains("`r"))
  $after = $ctx.IndexOf('that folder is not committed). SEVERAL TEAMS') -ge 0
  Check 'one line, after the queue instructions' ('{0}|{1}' -f $oneLine, $after) 'True|True'

  # A planner's answer, read back: the headers it is asked for are what the queue reads.
  $p = New-Project 'sample'
  Write-Task $p 'T-001' 'Build the export' 'Labels: kind=logic, size=M, risk=low'
  Write-Task $p 'T-002' 'Launch post' "Labels: size=S, risk=low`r`nTeam: marketing`r`nDepends: T-001"
  Write-Task $p 'T-003' 'Teaser video' "Labels: size=M, risk=low`r`n**Team:** video`r`n- Depends on: T-001, T-002"
  Start-Run $p
  $script:planner = { [IO.File]::WriteAllText((Join-Path $script:relayDir 'queue.txt'), "1. T-001 (code first)`r`n2. T-002`r`n3. T-003`r`n") }
  Run-Queue 6>$null | Out-Null
  Check 'teams and dependencies read back' (($script:queueList | ForEach-Object { "$($_.id)=$($_.team):$(@($_.depends) -join '+')" }) -join ' ') 'T-001=coding: T-002=marketing:T-001 T-003=video:T-001+T-002'
  Check 'each ran with its team''s judge' (($script:calls | ForEach-Object { "$($_.task)=$($_.judge)" }) -join ' ') 'T-001=reviewer T-002=director T-003=director'
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing'), (Join-Path $userTeams 'video'), (Join-Path $userTeams 'broken')

  Write-Host "`nTester: the stage's own message in another team's context (AC1)" -ForegroundColor Cyan
  foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Stage-Message' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
  $NoRulesCheck = $true
  Add-TestTeam 'marketing'
  $p = New-Project 'message'
  Write-Task $p 'T-001' 'Post' 'Team: marketing'
  Write-Task $p 'T-002' 'Code' ''
  Start-Run $p
  $script:Tasks = 'T-001,T-002'
  $script:msgs = @{}
  $script:onJob = { param($id) $r = if ($id -eq 'T-001') { 'creative' } else { 'executor' }; $script:msgs[$id] = Stage-Message ([pscustomobject]@{ Role = $r; Agent = 'claude' }) 1 'l' 'next' '' '' '' }
  Run-Queue 6>$null | Out-Null
  Check 'marketing stage: its team and job' "$($script:msgs['T-001'].Contains('You are the creative in an automatic agent relay (team marketing). Your job as the creative: '))" 'True'
  Check 'the coding stage after it: coding again, no charter line' "$($script:msgs['T-002'].Contains('(team coding)'))|$($script:msgs['T-002'].Contains('Team charter:'))" 'True|False'

  Write-Host "`nTester: a coding task in a marketing run; a team's 'rejected' handoff stays" -ForegroundColor Cyan
  $p = New-Project 'reverse'
  Write-Task $p 'T-001' 'Post' ''
  Write-Task $p 'T-002' 'Code' "Team: coding`r`nDepends: t-001"
  Start-Run $p 'marketing'
  $script:Tasks = 'T-002,T-001'
  Run-Queue 6>$null | Out-Null
  Check 'coding is the other team: its planner first' (($script:calls | ForEach-Object { "$($_.task)=$($_.team)=$((@($_.first -split ',') | ForEach-Object { ($_ -split '=')[0] }) -join '/')" }) -join ' ') 'T-001=marketing=creative/director T-002=coding=planner/executor/tester/reviewer'
  Check 'the marketing run team is back' "$($script:Team)|$($script:judgeRole)" 'marketing|director'
  $p = New-Project 'rejected'
  $script:Folder = $p
  [void](G @('init', '-q')); [void](G @('config', 'user.name', 'T')); [void](G @('config', 'user.email', 't@localhost'))
  Write-Task $p 'T-001' 'Own'
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\handoffs') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\handoffs\H-001.md'), "# H-001 Post $dash status: open`nTo: marketing`n## What`nx`n", $utf8)
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'start'))
  Start-Run $p
  $script:Tasks = 'T-001'
  $script:onJob = { param($id) if ($id -eq 'T-002') {
      $f = Join-Path $script:Folder '.ai\handoffs\H-001.md'
      [IO.File]::WriteAllText($f, ([IO.File]::ReadAllText($f) -replace 'status: .*', 'status: rejected'), $utf8)
      [void](G @('commit', '-q', '-am', 'rejected by the plan role')) } }
  Run-Queue 6>$null | Out-Null
  Check 'rejected is not turned into done' (([IO.File]::ReadAllText((Join-Path $p '.ai\handoffs\H-001.md')) -split "`n")[0]) "# H-001 Post $dash status: rejected"
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing')

  Write-Host "`nA team installed at the queue preview: r reads it (review F2)" -ForegroundColor Cyan
  $p = New-Project 'reread'
  $script:Folder = $p
  [void](G @('init', '-q')); [void](G @('config', 'user.name', 'T')); [void](G @('config', 'user.email', 't@localhost'))
  Write-Task $p 'T-001' 'Post' 'Team: marketing'
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\handoffs') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\handoffs\H-001.md'), "# H-001 Second post $dash status: open`nTo: marketing`n## What`nx`n", $utf8)
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'start'))
  Start-Run $p
  $script:Tasks = 'T-001'
  $script:answers = @('r', 'y')
  $script:atFirstAsk = ''
  $script:onAsk = { if ($script:asked.Count -eq 1) { $script:atFirstAsk = "$($script:queueList[0].state)"; Add-TestTeam 'marketing' } }
  Run-Queue 6>$null | Out-Null
  Check 'blocked before the team is there' $script:atFirstAsk 'blocked'
  Check 'after r: the task and the waiting handoff both run' (($script:calls | ForEach-Object { "$($_.task)=$($_.team)" }) -join ' ') 'T-001=marketing T-002=marketing'
  Check 'and the handoff is no longer listed as open' "$(@($script:openHandoffs.Keys).Count)" '0'
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing') -ErrorAction SilentlyContinue

  Write-Host "`nNot approved and only dependants left: nothing to ask (review F4)" -ForegroundColor Cyan
  $p = New-Project 'only-dependants'
  Write-Task $p 'T-001' 'A' ''
  Write-Task $p 'T-002' 'B' 'Depends: T-001'
  Write-Task $p 'T-003' 'C' 'Depends: T-002'
  Start-Run $p
  $script:Tasks = 'T-001,T-002,T-003'
  $script:outcome['T-001'] = 'CHANGES_REQUESTED'
  Run-Queue 6>$null | Out-Null
  Check 'only the start question' "$(@($script:asked).Count)" '1'
  Check 'the dependants are blocked with their reason' (($script:queueList | ForEach-Object { "$($_.id)=$($_.state)$(if ($_.why) { "($($_.why))" })" }) -join ' ') 'T-001=not approved T-002=blocked(T-001 not approved) T-003=blocked(T-002 blocked)'

  Write-Host "`nTester, fix round 1: a broken pack fixed at the preview; still broken stays blocked (F2)" -ForegroundColor Cyan
  $p = New-Project 'reread-broken'
  Write-Task $p 'T-001' 'Post' 'Team: marketing'
  Write-Task $p 'T-002' 'Own' ''
  $bad = Join-Path $userTeams 'marketing'
  New-Item -ItemType Directory -Path $bad -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $bad 'team.json'), '{ broken', $utf8)
  Start-Run $p
  $script:Tasks = 'T-001,T-002'
  $script:answers = @('r', 'r', 'y')
  $script:seen = @()
  $script:onAsk = {
    if ($script:asked.Count -le 3) { $script:seen += "$($script:queueList[0].state)/$($script:Team)" }
    if ($script:asked.Count -eq 2) { Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing'); Add-TestTeam 'marketing' } }
  Run-Queue 6>$null | Out-Null
  Check 'still broken after r: blocked; fixed and r: pending; run team kept' ($script:seen -join ' ') 'blocked/coding blocked/coding pending/coding'
  Check 'the fixed team runs its task' (($script:calls | ForEach-Object { "$($_.task)=$($_.team)" }) -join ' ') 'T-001=marketing T-002=coding'
  Remove-Item -Recurse -Force $bad -ErrorAction SilentlyContinue

  Write-Host "`nTester, fix round 1: the question stays when something else can run; pause still pauses (F4)" -ForegroundColor Cyan
  function New-MixedProject {
    $x = New-Project 'mixed'
    Write-Task $x 'T-001' 'A' ''
    Write-Task $x 'T-002' 'B' 'Depends: T-001'
    Write-Task $x 'T-003' 'C' ''
    return $x
  }
  function States { ($script:queueList | ForEach-Object { "$($_.id)=$($_.state)" }) -join ' ' }
  Start-Run (New-MixedProject)
  $script:Tasks = 'T-001,T-002,T-003'; $script:outcome['T-001'] = 'CHANGES_REQUESTED'; $script:answers = @('y', 'q')
  Run-Queue 6>$null | Out-Null
  Check 'an independent task is left: asked, q stops' "$(@($script:asked).Count)|$(@($script:calls).Count)|$(States)" '2|1|T-001=not approved T-002=skipped T-003=skipped'
  Start-Run (New-MixedProject)
  $script:Tasks = 'T-001,T-002,T-003'; $script:outcome['T-001'] = 'CHANGES_REQUESTED'; $script:answers = @('y', 'n')
  Run-Queue 6>$null | Out-Null
  Check 'n: the dependant is blocked, the other runs' (States) 'T-001=not approved T-002=blocked T-003=done'
  $p = New-Project 'pause-only-dependants'
  Write-Task $p 'T-001' 'A' ''
  Write-Task $p 'T-002' 'B' 'Depends: T-001'
  Start-Run $p
  $script:Tasks = 'T-001,T-002'; $script:outcome['T-001'] = 'CHANGES_REQUESTED'; $script:PauseOnUnapproved = $true; $script:approve = @('T-001')
  Run-Queue 6>$null | Out-Null
  Check 'only a dependant left: PauseOnUnapproved still waits, approval unblocks' "$($script:approvalAsked -join ',')|$(States)" 'T-001|T-001=done T-002=done'
  Start-Run $p
  $script:Tasks = 'T-001,T-002'; $script:outcome['T-001'] = 'CHANGES_REQUESTED'; $script:Overnight = $true; $script:untilAt = (Get-Date).AddHours(1)
  Run-Queue 6>$null | Out-Null
  Check 'overnight, only a dependant left: ends with it blocked, nothing asked' "$(@($script:asked).Count)|$(States)" '0|T-001=not approved T-002=blocked'

  Write-Host "`nTester, fix round 1: both documented ways out of a stuck handoff work (F3)" -ForegroundColor Cyan
  Add-TestTeam 'marketing'
  function New-StuckProject([string]$name) {
    $x = New-Project $name
    $script:Folder = $x
    [void](G @('init', '-q')); [void](G @('config', 'user.name', 'T')); [void](G @('config', 'user.email', 't@localhost'))
    New-Item -ItemType Directory -Path (Join-Path $x '.ai\handoffs') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $x '.ai\handoffs\H-001.md'), "# H-001 Post $dash status: open`nTo: marketing`n## What`nx`n", $utf8)
    [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'start'))
    Start-Run $x
    $script:answers = @('q')
    # The relay makes the task and marks the handoff queued, then the user quits (Run-Queue would exit the process).
    [void](Add-HandoffTasks 6>$null)
    return $x
  }
  function HandoffTitle($x) { ([IO.File]::ReadAllText((Join-Path $x '.ai\handoffs\H-001.md')) -split "`n")[0] -replace '\d{4}-\d\d-\d\d', 'DATE' }
  $p = New-StuckProject 'stuck-name'
  Check 'stuck: queued, task never ran' (HandoffTitle $p) "# H-001 Post $dash status: queued (T-001)"
  Start-Run $p
  $script:Tasks = 'T-001'
  Run-Queue 6>$null | Out-Null
  Check '-Tasks by name: runs with marketing and closes the handoff' "$(($script:calls | ForEach-Object { "$($_.task)=$($_.team)" }) -join ' ')|$(HandoffTitle $p)" "T-001=marketing|# H-001 Post $dash status: done (T-001, DATE)"
  $p = New-StuckProject 'stuck-reset'
  $f = Join-Path $p '.ai\handoffs\H-001.md'
  [IO.File]::WriteAllText($f, ([IO.File]::ReadAllText($f) -replace 'status: [^\r\n]*', 'status: open'), $utf8)
  Get-ChildItem (Join-Path $p '.ai\tasks') -Filter 'T-001*' | Remove-Item
  [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'start over'))
  Write-Task $p 'T-005' 'Own' ''
  Start-Run $p
  $script:Tasks = 'T-005'
  Run-Queue 6>$null | Out-Null
  Check 'open again, task deleted, committed: the next queue makes and runs a new task' "$(($script:calls | ForEach-Object { "$($_.task)=$($_.team)" }) -join ' ')|$(HandoffTitle $p)" "T-005=coding T-006=marketing|# H-001 Post $dash status: done (T-006, DATE)"
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing') -ErrorAction SilentlyContinue

  Write-Host "`nTester, fix round 1: a roles-only team and many long parts still fit (F1)" -ForegroundColor Cyan
  $r = Format-TeamLine @{ name = 'plain'; roles = @(@{ role = 'Planner' }, @{ role = 'Executor' }) }
  Check 'roles only: unchanged' $r 'plain: roles planner -> executor'
  $w = 'word ' * 40
  $r = Format-TeamLine @{ name = 'n' * 40; description = $w; useWhen = @($w, $w, $w, $w); inputs = @($w, $w, $w); outputs = @($w, $w, 'last.mp4'); roles = @() }
  Check 'all nine items long: at most 400 and the last one is there' "$($r.Length -le 400)|$($r.EndsWith('/ last.mp4'))" 'True|True'

  Write-Host "`nTester: the shipped packs' planner lines name every part (AC2, bug B1)" -ForegroundColor Cyan
  $none = Join-Path $tmp 'no-teams'; New-Item -ItemType Directory -Path $none -Force | Out-Null
  $script:teamDirsOverride = @{ user = $none; 'built-in' = (Join-Path $root 'teams') }
  try {
    foreach ($e in (Get-TeamCatalog (New-Project 'shipped') $null)) {
      if (([string]$e.name).StartsWith('_')) { continue }
      $line = Format-TeamLine $e
      Check "$($e.name): use when, needs and delivers, at most 400" "$($line.Contains('use when: '))|$($line.Contains('needs: '))|$($line.Contains('delivers: '))|$($line.Length -le 400)" 'True|True|True|True'
    }
  } finally { $script:teamDirsOverride = @{ user = $userTeams; 'built-in' = $builtTeams } }

  Write-Host "`nThe relay header's stage lines (T-025)" -ForegroundColor Cyan
  # A run's header: its stage lists as Start-Run parses them, then the lines, one string.
  function Header([string]$stagesSpec, [string]$loopSpec, [bool]$queue = $false, [string]$tasks = '', [bool]$night = $false, [int]$cycles = 3) {
    Start-Run (New-Project 'banner') 'coding' $stagesSpec $loopSpec
    $script:Queue = $queue; $script:Tasks = $tasks; $script:Overnight = $night; $script:MaxCycles = $cycles; $script:MaxRounds = 3
    return (@(Get-HeaderStageLines $script:first $script:loopStages) -join "`n")
  }
  $firstSpec = 'planner=claude,executor=codex,tester=claude,reviewer=claude'; $loopSpec = 'executor=codex,tester=claude,reviewer=claude'
  $firstLine = '  first pass : planner=claude -> executor=codex -> tester=claude -> reviewer=claude'
  $loopLine = '  fix loop   : executor=codex -> tester=claude -> reviewer=claude   (max 3 rounds)'
  $taskLines = "  task loop  : executor=codex -> tester=claude -> reviewer=claude   (max 3 fix rounds)`n               for tasks of team coding; a task's Team: line picks its own team"
  Check 'not a queue: the two lines as before' (Header $firstSpec $loopSpec) "$firstLine`n$loopLine"
  Check 'not a queue, no first pass: the fix loop line only' (Header 'none' $loopSpec) $loopLine
  Check 'not a queue, overnight: unchanged too' (Header $firstSpec $loopSpec -night $true) "$firstLine`n$loopLine"
  Check 'a planned queue: the planning role, then what team tasks run' (Header $firstSpec $loopSpec $true) "  planning   : planner=claude`n$taskLines"
  Check '-Tasks: nothing is planned' (Header $firstSpec $loopSpec -tasks 'T-001,T-002') $taskLines
  Check '-Tasks overnight: planning from cycle 2' (Header $firstSpec $loopSpec -tasks 'T-001' -night $true) "  planning   : planner=claude   (from cycle 2)`n$taskLines"
  Check '-Tasks overnight, no cycle limit: the same' (Header $firstSpec $loopSpec -tasks 'T-001' -night $true -cycles 0) "  planning   : planner=claude   (from cycle 2)`n$taskLines"
  Check '-Tasks overnight, one cycle: nothing is planned' (Header $firstSpec $loopSpec -tasks 'T-001' -night $true -cycles 1) $taskLines
  Check '-Tasks overnight, no first pass: nothing is planned' (Header 'none' $loopSpec -tasks 'T-001' -night $true) $taskLines
  Check 'a queue never prints a "first pass" line' ([bool]((Header $firstSpec $loopSpec $true) -match 'first pass')) 'False'
  $script:Queue = $false; $script:Tasks = ''
  Check 'the relay prints its header from these lines' ([bool]([IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1')).Contains('Get-HeaderStageLines $first $loopStages | ForEach-Object { Write-Host $_ }'))) 'True'
} finally {
  Set-Location $root
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host "`n$($script:pass) passed, $($script:fail) failed"
if ($script:fail) { exit 1 }
