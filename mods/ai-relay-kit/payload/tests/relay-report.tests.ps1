# Tests for run reports (T-035, D-063): relay-report.ps1 (the builder and writer) and the report parts of ai-relay.ps1.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-report.tests.ps1
# No Pester needed. Everything is written to a temp folder; no agent, no Herdr, no network. The real queue and report
# functions, the real main run block and the real trap load from ai-relay.ps1; Run-Job and the screens are stubs.
# -Interrupt <folder> is used by the suite itself: one run in that project that is then stopped like Ctrl+C.
param([string]$Interrupt = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$what, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $what" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $what`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

# ---------- load ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-org.ps1')
. (Join-Path $root 'relay-queue.ps1')
. (Join-Path $root 'relay-report.ps1')
. (Join-Path $root 'relay-lanes.ps1')
$relayFile = Join-Path $root 'ai-relay.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($relayFile, [ref]$null, [ref]$null)
$want = @('Quote-Arg', 'Invoke-Native', 'Model-Args', 'Default-Of', 'Sel-Of', 'Get-Team', 'Set-RunTeam', 'Parse-Stages',
          'Get-ProjectProfile', 'Sel-Budget', 'Get-SelLayers', 'Get-RunQuality', 'Get-QualityTable', 'Quality-Refusal', 'Set-StageQuality', 'Get-Tuning', 'Read-Json', 'Role-Kind', 'Role-Has', 'Role-MayFree',
          'Team-Kinds', 'Team-SelectionLabels', 'Team-Labels', 'Agent-Denied', 'Strengths-Text', 'Profile-List', 'Model-ValueText',
          'Read-QueueTask', 'Load-Queue', 'Show-Queue', 'Test-QueueApproval', 'Run-Queue', 'Find-RunTask', 'Find-Secrets',
          'Initialize-RunContext', 'Save-TeamContext', 'Get-TeamContext', 'Use-TeamContext', 'Add-RefinerJob', 'Clear-FailedTeamContexts',
          'Get-QueueTeamKinds', 'Save-HandoffFiles', 'Add-HandoffTasks', 'Close-Handoff', 'Get-TeamsGuideText',
          'Test-Committed', 'Write-HandoffNote', 'Get-HandoffReport', 'Git-Out', 'Set-NeedsYou', 'Update-NeedsYou',
          'Wait-QueueApproval', 'New-RelayPause', 'Remove-RelayPause', 'Write-NightReport', 'Check-Controls', 'Get-Porcelain', 'Porc-Path', 'Get-StagePaths',
          # T-035
          'Test-RunReports', 'Initialize-RunReport', 'Get-ReportTaskFile', 'Get-ReportTasks', 'Complete-RunReport', 'Get-TranscriptMemoryKills',
          # T-052: the words for a task that ended without approval (unfinished or not approved)
          'Test-TaskNoCheck', 'Get-TaskOutcome', 'Get-QueueOutcomes', 'Get-RunCarryOn',
          # T-036: the end-of-run roll-up (a child process running tools/daily-rollup.ps1)
          'Invoke-RunRollup')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -notin $want) { continue }
  $text = $f.Extent.Text
  # STOP ends the process; here it ends the run with an error the test catches.
  if ($f.Name -eq 'Check-Controls') { $text = $text.Replace('exit 2', "throw 'STOP-EXIT'") }
  . ([scriptblock]::Create($text))
}
$bc = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:builtinCoding' }, $true)
. ([scriptblock]::Create($bc.Extent.Text))
$bs = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$builtinStrengths' }, $true)
. ([scriptblock]::Create($bs.Extent.Text))
# The real main run block (queue or single run) and the real trap; 'exit 0' becomes 'return'.
$mainAst = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.TryStatementAst] -and $_.Extent.Text -match 'Run-Queue' })
$script:mainBlock = [scriptblock]::Create(($mainAst[0].Extent.Text -replace '(?m)^(\s*)exit 0\s*$', '$1return'))
$trapAst = $ast.Find({ param($n) $n -is [Management.Automation.Language.TrapStatementAst] }, $true)
$script:trapped = [scriptblock]::Create($trapAst.Extent.Text + "`n& `$script:mainBlock")

# ---------- fixed settings ----------
$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3' }
}
$script:agentNames = @('claude', 'codex', 'antigravity', 'opencode')
$selJson = '{ "profile": "team", "agentModels": { "claude": { "*": "sonnet" } }, "kinds": {}, "profiles": {} }'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-report-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$userTeams = Join-Path $tmp 'user-teams'; $builtTeams = Join-Path $tmp 'builtin-teams'
foreach ($d in @($userTeams, $builtTeams)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$script:teamDirsOverride = @{ user = $userTeams; 'built-in' = $builtTeams }
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$script:gitExe = (Get-Command git | Select-Object -First 1).Source
$script:relayHome = $root
$HereTerminal = ''; $HereAgent = ''; $goalText = 'test goal'; $Effort = 'recommended'; $RunProfile = ''

# ---------- stubs: nothing here starts an agent or waits for a person ----------
function Reset-JobSel { $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''; explore = $null; blocked = $null } }
function Show-ChainPlanChecks($roles, [string]$indent = '  ') { return 0 }
function Write-Status([string]$state, $st = $null, [string]$label = '', [string]$terminal = '', [string]$waiting = '') { }
function Read-Choice([string]$prompt, [string]$nightAnswer) { if ($script:answers.Count) { $a = $script:answers[0]; $script:answers = @($script:answers | Select-Object -Skip 1); return $a }; return $nightAnswer }
function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '') { }
function Show-Summary { $script:summaries++ }
function Close-RunTabs { }
function Complete-RunEnd { }   # T-051: the one end step (Close-RunTabs is called only from it)
function Close-OwnRelayTab([bool]$batch) { }
function Convert-ToOvernight { }
function Read-Switches { }
function Wait-QueueNeedsYou([scriptblock]$statusOf) { return $false }
function Enter-UserWait { }   # T-040: tests/relay-herdr.tests.ps1
function Exit-UserWait { }
function Run-Pass($stages, [string]$label, [string]$context) { }
function Get-PlanUsage { $script:planReads++; return [pscustomobject]@{ claude = [pscustomobject]@{ fiveHour = @{ used = 10 * $script:planReads }; week = @{ used = 30 } } } }
function Add-Stage([string]$role, [string]$id, $more = $null) {
  $e = [ordered]@{ n = $script:history.Count + 1; role = $role; task = $id; team = $script:Team; agent = 'claude'; model = 'claude-sonnet-5-5'
                   state = 'done'; minutes = 2; started = (Get-Date).ToString('o'); outsideChain = $false; free = $false; usage = $null; verdict = '' }
  if ($more) { foreach ($k in $more.Keys) { $e[$k] = $more[$k] } }
  [void]$script:history.Add($e)
}
function Run-Job($firstStages, $loop, [string]$prefix, [string]$context) {
  $id = if ($script:currentTask) { $script:currentTask } else { $script:singleId }
  $script:jobRounds = 0; $script:verdict = $null
  Add-Stage 'executor' $id
  if ($script:onJob) { & $script:onJob $id }
  Add-Stage 'reviewer' $id
  $script:verdict = $(if ($script:outcome.ContainsKey([string]$id)) { $script:outcome[[string]$id] } else { 'APPROVED' })
  $script:jobRounds = $(if ($script:verdict -eq 'APPROVED') { 0 } else { 2 })
}

# ---------- helpers ----------
function G([string[]]$a) { return (Invoke-Native $script:gitExe (@('-C', $script:Folder) + $a) 60) }
function New-Project([string]$leaf, [switch]$NoGit) {
  $p = Join-Path $tmp $leaf
  if (Test-Path $p) { Remove-Item -Recurse -Force $p }
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\tasks'), (Join-Path $p '.ai\relay') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\relay\.gitignore'), "*`n", $utf8)
  $script:Folder = $p
  if (-not $NoGit) {
    [void](G @('init', '-q')); [void](G @('config', 'user.name', 'T')); [void](G @('config', 'user.email', 't@localhost')); [void](G @('config', 'core.autocrlf', 'false'))
  }
  return $p
}
function Write-Task([string]$id, [string]$title, [string]$header = '', [string]$status = 'planned') {
  $dash = [string][char]0x2014
  $t = "# $id $title $dash status: $status`n`n" + $(if ($header) { "$header`n`n" } else { '' }) + "## Goal`nSomething.`n"
  [IO.File]::WriteAllText((Join-Path $script:Folder ".ai\tasks\$id-x.md"), $t, $utf8)
}
function Save-Start { [void](G @('add', '-A')); [void](G @('commit', '-q', '-m', 'start')) }
function Add-TestTeam([string]$team) {
  $roles = @('strategist|plan', 'creative|build', 'director|judge' | ForEach-Object {
      $r, $kind = $_.Split('|'); $o = [ordered]@{ role = $r; kind = $kind; agent = 'claude'; effort = 'high'; job = "Do the $r part." }
      if ($kind -eq 'plan') { $o.once = $true }
      if ($kind -eq 'judge') { $o.judge = $true }
      $o })
  $dir = Join-Path $userTeams $team
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $pack = [ordered]@{ name = $team; version = '1.0.0'; description = "Stand-in $team team."; roles = $roles; useWhen = @("$team work"); inputs = @('a brief'); outputs = @('the result') }
  [IO.File]::WriteAllText((Join-Path $dir 'team.json'), (ConvertTo-Json -InputObject $pack -Depth 5), $utf8)
}
# One run start in the current project, as ai-relay.ps1 does it, up to Initialize-RunReport.
function Start-Run([string]$tasks = '', [string]$goal = 'Build the thing') {
  $script:name = Split-Path $script:Folder -Leaf
  $script:relayDir = Join-Path $script:Folder '.ai\relay'
  $script:stopFile = Join-Path $script:relayDir 'STOP'; $script:pauseFile = Join-Path $script:relayDir 'PAUSE'; $script:overnightFile = Join-Path $script:relayDir 'OVERNIGHT'
  Remove-Item -LiteralPath $script:stopFile, $script:pauseFile -Force -ErrorAction SilentlyContinue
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
  $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
  $script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}
  $script:overrides = [ordered]@{}; $script:projProfile = $null; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
  $script:currentTask = ''; $script:singleId = ''; $script:relayStart = (Get-Date).AddMinutes(-30); $script:round = 0
  $script:queueList = New-Object System.Collections.ArrayList
  $script:allTasks = New-Object System.Collections.ArrayList
  $script:history = New-Object System.Collections.ArrayList
  $script:needsYou = [ordered]@{}; $script:needsYouTold = @{}; $script:openHandoffs = $null
  $script:answers = @(); $script:outcome = @{}; $script:onJob = $null; $script:summaries = 0; $script:planReads = 0
  $script:queueHeld = $false; $script:cycle = 1; $script:fatal = $null; $script:verdict = $null; $script:jobRounds = 0
  $script:Queue = $false; $script:Tasks = $tasks; $script:Overnight = $false; $script:PauseOnUnapproved = $false
  $script:Explain = $false; $script:Cleanup = $false; $script:MaxRounds = 2; $script:MaxCycles = 0
  $script:untilAt = [datetime]::MaxValue; $script:nightBranch = ''
  $script:firstGoal = $goal
  Reset-JobSel
  Initialize-RunContext
  Initialize-RunReport
}
# Runs the real main block; returns what it printed.
function Invoke-Main { return ((& $script:mainBlock 6>&1 | Out-String)) }
function Read-Lines([string]$rel) { return [IO.File]::ReadAllText((Join-Path $script:Folder ($rel -replace '/', '\'))) }
function Read-Jsonl { return @([IO.File]::ReadAllLines((Join-Path $script:Folder '.ai\reports\runs.jsonl')) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json }) }
function Get-Reports { return @(Get-ChildItem (Join-Path $script:Folder '.ai\reports') -Filter '*.md' -ErrorAction SilentlyContinue | Sort-Object Name) }
function Counts($j) { return "$($j.counts.done)/$($j.counts.needsYou)/$($j.counts.notApproved)/$($j.counts.notStarted)" }
function Section([string]$md, [string]$head) {
  $m = [regex]::Match($md, "(?s)### $head\n(.*?)(\n\n###|\n\n---|\s*$)")
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  return '(missing)'
}
$script:testDefaults = $null
$today = (Get-Date).ToString('yyyy-MM-dd')

if ($Interrupt) {
  $script:Folder = $Interrupt; $script:onJobMarker = Join-Path $Interrupt 'started'
  Start-Run
  $script:singleId = 'T-001'
  $script:onJob = { param($id) [IO.File]::WriteAllText($script:onJobMarker, 'x'); Start-Sleep -Seconds 60 }
  try { & $script:mainBlock } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
  return
}

try {
  # ============================================================ the builder
  Write-Host "`nThe builder (pure)" -ForegroundColor Cyan
  $end = [datetime]'2026-03-04T17:05:00'
  function T($id, $state, $more = @{}) { $t = @{ id = $id; title = "Title $id"; team = 'coding'; file = ".ai/tasks/$id-x.md"; state = $state; verdict = ''; rounds = 0; why = ''; needsYou = $false }; foreach ($k in $more.Keys) { $t[$k] = $more[$k] }; return $t }
  function S($n, $id, $more = @{}) { $s = [ordered]@{ n = $n; role = 'executor'; task = $id; team = 'coding'; agent = 'claude'; model = 'claude-opus-5-5'; state = 'done'; minutes = 10; free = $false; usage = $null }; foreach ($k in $more.Keys) { $s[$k] = $more[$k] }; return $s }
  $base = @{ project = 'demo'; goal = ('Ship the export ' * 12); runTeam = 'coding'; start = [datetime]'2026-03-04T15:00:00'; end = $end; stopped = ''; error = ''; single = $false; hide = $false
             planStart = @{ claude = @{ fiveHour = @{ used = 12.4 }; week = @{ used = 30 } } }; planEnd = @{ claude = @{ fiveHour = @{ used = 40 } } }
             uncommitted = @(); uncommittedBefore = 0; branch = 'main'; base = 'aaa1111'; head = 'bbb2222'; commits = '3 commit(s)'; nightReport = ''
             tasks = @((T 'T-001' 'done' @{ verdict = 'APPROVED'; rounds = 1 }), (T 'T-002' 'not approved' @{ verdict = 'CHANGES_REQUESTED'; rounds = 2 }),
                       (T 'T-003' 'blocked' @{ needsYou = $true; why = "pick a name`n## Done" }), (T 'T-004' 'blocked' @{ why = 'T-002 not approved' }),
                       (T 'T-005' 'pending'), (T 'T-006' 'skipped'), (T 'T-007' 'not started (time)'), (T 'T-008' 'not approved' @{ verdict = 'CHANGES_REQUESTED'; awaiting = $true }))
             stages = @((S 1 '' @{ role = 'planner' }), (S 2 'T-001' @{ qualityNote = 'no second opinion: no different model fits' }),
                        (S 3 'T-002' @{ agent = 'codex'; model = ''; outsideChain = $true; role = 'tester' }),
                        (S 4 'T-002' @{ agent = 'opencode'; model = 'z-ai/glm-5.3'; usage = @{ cost = 0.12 }; state = 'skipped'; wip = 'abc9999' }),
                        (S 5 'T-001' @{ state = 'not needed'; minutes = 0 })) }
  $r = @(New-RunReports $base)
  $md = $r[0].block; $j = $r[0].json
  # A stable copy of the clean report from before T-065, including the existing cuts.
  $golden = $base.Clone()
  $golden.start = [datetimeoffset]'2026-03-04T15:00:00+05:30'
  $golden.end = [datetimeoffset]'2026-03-04T17:05:00+05:30'
  # A fractional duration has the same JSON representation in PowerShell 5.1 and 7.
  $golden.stages = $base.stages.Clone()
  $golden.stages[1] = S 2 'T-001' @{ minutes = 10.5; qualityNote = $base.stages[1].qualityNote }
  $goldenDir = Join-Path $tmp 'golden'
  $written = @(Save-RunReports $goldenDir @(New-RunReports $golden))
  $hashes = @($written | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $goldenDir $_)).Hash })
  $expectedMd = 'F8F66550996A1C5CAE4A78336F57F6D93777379D09533EFBA73CEA2BB323C24F'
  $expectedJsonl = '4EF44FBC809F799452A6D594300096B65F49367F34716B20B7037F5287B7183A'
  Check 'T-065 clean report and JSONL match the previous bytes' ($hashes -join '|') "$expectedMd|$expectedJsonl"
  Check 'one report, for the run team, named by the end date' "$($r.Count)|$($r[0].team)|$($r[0].file)" '1|coding|.ai/reports/2026-03-04-coding.md'
  Check 'header' $r[0].header '# coding reports, 2026-03-04 (demo)'
  $lines = $md -split "`n"
  Check 'run line: times and the goal cut to 80' "$($lines[0].StartsWith('## Run 15:00-17:05 Ship the export'))|$($lines[0].Length -le 99)|$($lines[0].EndsWith('...'))" 'True|True|True'
  Check 'outcome first' $lines[2] '**Outcome:** 1 done, 2 need you, 0 unfinished, 1 not approved, 4 not started'
  Check 'sections in the fixed order' ((@($lines | Where-Object { $_ -like '### *' }) -join ' ')) '### Needs you ### Done ### Risks ### Cost ### Links ### Carry on'
  Check 'needs you: the blocked text on one line, the pause' (Section $md 'Needs you') "- T-003: pick a name ## Done`n- T-008: awaits approval: the run ended while it was paused for it"
  Check 'done: id, title, verdict, fix rounds' (Section $md 'Done') '- T-001 Title T-001 - APPROVED, 1 fix round(s)'
  $risk = Section $md 'Risks'
  Check 'risks: not approved and why' ($risk.Contains('- T-002 not approved: CHANGES_REQUESTED after 2 fix round(s)')) 'True'
  Check 'risks: not started and why' "$($risk.Contains('- T-004 not started: T-002 not approved'))|$($risk.Contains('- T-005 not started: the run ended first'))|$($risk.Contains('- T-006 not started: skipped: you stopped the queue'))|$($risk.Contains('- T-007 not started: the overnight time was up'))" 'True|True|True|True'
  Check 'risks: quality note, outside chain, unfinished stage' "$($risk.Contains('- stage 2 executor (T-001): no second opinion: no different model fits'))|$($risk.Contains('- stage 3 tester (T-002) ran on codex, outside its task''s chain'))|$($risk.Contains('- stage 4 executor (T-002) did not finish (its work is committed as abc9999)'))" 'True|True|True'
  $cost = Section $md 'Cost'
  Check 'cost: stages (not the not-needed one) and minutes' ($cost.Contains('- 4 stage(s), 40 min')) 'True'
  Check 'cost: models and how many stages each' ($cost.Contains('- models: claude claude-opus-5-5 x2, codex default x1, opencode z-ai/glm-5.3 x1')) 'True'
  Check 'cost: plan use of agents that ran' ($cost.Contains('- plan use (start -> end): claude 5h 12% -> 40%, week 30% -> ?')) 'True'
  Check 'cost: OpenRouter spend' ($cost.Contains('- OpenRouter: $0.12')) 'True'
  Check 'links: task files, branch and range' "$((Section $md 'Links').Contains('.ai/tasks/T-001-x.md, .ai/tasks/T-002-x.md'))|$((Section $md 'Links').Contains('- branch: main, commits aaa1111..bbb2222 (3 commit(s))'))" 'True|True'
  Check 'jsonl: the fields, in order' (@($j.Keys) -join ',') 'date,start,end,project,team,goal,counts,needsYou,risks,minutes,branch,report,done,unfinishedTasks,remaining'
  # T-052 B1: the carry-on section, in queue order; the tasks that need you apart; no path in it.
  $carryText = Section $md 'Carry on'
  Check 'B1 carry on: relay resume, the -Tasks list in queue order, the tasks that wait for you' $carryText ((
    "- in this project's folder: ``relay resume`` (this run's options again; the tasks still left, in queue order: T-002, T-004, T-005, T-006, T-007; a task in 'testing' skips its build)",
    "- or add ``-Tasks `"T-002,T-004,T-005,T-006,T-007`"`` to a run you start yourself",
    "- after you act: T-003, T-008 (needs you)") -join "`n")
  Check 'B1 runs.jsonl remaining: the same ids, in order' (@($j.remaining) -join ',') 'T-002,T-004,T-005,T-006,T-007'
  Check 'B1 no absolute path in the committed report or its json line' "$($md -match '[A-Za-z]:[\\/]')|$((ConvertTo-Json -InputObject $j -Compress -Depth 5) -match '[A-Za-z]:[\\/]')" 'False|False'
  Check 'jsonl: the done task ids (T-036 roll-up)' (@($j.done) -join ',') 'T-001'
  Check 'jsonl: counts, needsYou, risks, minutes' "$(Counts $j)|$((@($j.needsYou) | ForEach-Object { $_.task }) -join ',')|$($j.risks -eq @($risk -split "`n").Count)|$($j.minutes)" '1/2/1/4|T-003,T-008|True|40'
  # T-052 B1: Get-CarryOn, the console wording, a run with nothing left, a run without a queue.
  $co = Get-CarryOn @(@{ id = 'T-1'; state = 'done' }, @{ id = 'T-2'; state = 'needsYou' }, @{ id = 'T-3'; state = 'unfinished' }, @{ id = ''; state = 'unfinished' },
                      @{ id = 'T-3'; state = 'notStarted' }, @{ id = 'T-4'; state = 'notApproved' }, @{ id = 'T-5'; state = 'notStarted' })
  Check 'B1 Get-CarryOn: queue order, each id once, needs-you apart, no id counts for nothing' "$(@($co.remaining) -join ',')|$(@($co.waiting) -join ',')" 'T-3,T-4,T-5|T-2'
  $none = Get-CarryOn @(@{ id = 'T-1'; state = 'done' })
  Check 'B1 nothing left: no ids and no lines' "$(@($none.remaining).Count)|$(@(Format-CarryOn $none.remaining $none.waiting).Count)" '0|0'
  $okRun = $base.Clone(); $okRun.tasks = @((T 'T-001' 'done' @{ verdict = 'APPROVED' })); $okRun.stages = @((S 2 'T-001'))
  $nr = @(New-RunReports $okRun)
  Check 'B1 a run with nothing left: no Carry on section, remaining is empty' "$($nr[0].block.Contains('### Carry on'))|$(@($nr[0].json.remaining).Count)" 'False|0'
  $console = @(Format-CarryOn @('T-2', 'T-3') @() 'relay resume -Folder "C:/p"')
  Check 'B1 the console wording names the folder, and the -Tasks list is the same ids' "$($console.Count)|$($console[0].Contains('relay resume -Folder "C:/p"'))|$($console[1].Contains('T-2,T-3'))" '2|True|True'
  $one = $base.Clone(); $one.single = $true; $one.tasks = @((T 'T-009' 'single' @{ unfinished = $true })); $one.stages = @((S 1 'T-009'), (S 2 'T-009' @{ role = 'tester'; state = 'running' }))
  $nr = @(New-RunReports $one)
  Check 'B1 a run without a queue: its task id when it is not done' "$(@($nr[0].json.remaining) -join ',')|$($nr[0].block.Contains('### Carry on'))" 'T-009|True'
  $noid = $base.Clone(); $noid.single = $true; $noid.tasks = @((T '' 'single' @{ unfinished = $true })); $noid.stages = @((S 1 '' @{ state = 'running' }))
  $nr = @(New-RunReports $noid)
  Check 'B1 a run without a task id: nothing to carry on' "$(@($nr[0].json.remaining).Count)|$($nr[0].block.Contains('### Carry on'))" '0|False'
  $bare = @{ project = 'demo'; goal = 'g'; runTeam = 'coding'; start = $end; end = $end; tasks = @(); stages = @(); single = $false }
  $r = @(New-RunReports $bare)
  Check 'empty sections say none' ((@('Needs you', 'Done', 'Risks', 'Cost', 'Links') | ForEach-Object { Section $r[0].block $_ }) -join ',') 'none,none,none,none,none'
  Check 'empty needsYou stays a list in the line' ((ConvertTo-Json -InputObject $r[0].json -Compress -Depth 5).Contains('"needsYou":[]')) 'True'
  $e = $base.Clone(); $e.error = "boom`nsecond line"; $e.stopped = 'ignored'
  $r = @(New-RunReports $e)
  Check 'an error: in the outcome line and under Needs you' "$(($r[0].block -split "`n")[2] -match '; error: boom second line$')|$((Section $r[0].block 'Needs you').Contains('- error: boom second line'))" 'True|True'
  Check 'the error is not counted as a task' "$($r[0].json.counts.needsYou)|$(@($r[0].json.needsYou).Count)" '2|3'
  $e = $base.Clone(); $e.hide = $true; $e.error = 'token xyz'
  $r = @(New-RunReports $e)
  Check 'hide: no agent text quoted' "$($r[0].block -match 'token xyz|pick a name|Ship the export|Title T-001')|$($r[0].block.Contains('withheld'))" 'False|True'
  # T-051: a stage still running when the run ended is listed once, in the first team's block, with its json field.
  $e = $base.Clone(); $e.stillWorking = @("stage 7 (executor) still runs in terminal t5; 'relay cleanup' ends it.")
  $r = @(New-RunReports $e)
  Check 'still running: a section after the fixed ones, with the line and relay cleanup' ((Section $r[0].block 'Still running')) "- stage 7 (executor) still runs in terminal t5; 'relay cleanup' ends it."
  Check '... and in the jsonl line' (@($r[0].json.stillRunning) -join '|') "stage 7 (executor) still runs in terminal t5; 'relay cleanup' ends it."
  Check '... none of it when nothing was left running' "$((@(New-RunReports $base))[0].block.Contains('Still running'))|$((@(New-RunReports $base))[0].json.Contains('stillRunning'))" 'False|False'
  $e2 = $e.Clone(); $e2.hide = $true
  Check '... a withheld run quotes nothing of it' ((@(New-RunReports $e2))[0].block.Contains('t5')) 'False'
  $e2.resumes = @([ordered]@{ at = '2026-03-04T16:00:00+05:30'; downMin = 2; stage = 7
                             how = 'rejoined the previous agent'; text = 'resumed stage 7' })
  $hidden = @(New-RunReports $e2)[0]
  Check 'T-065 still-running text is withheld in JSONL too' ($hidden.json.stillRunning[0] -like '(withheld:*') 'True'
  Check 'T-065 restart prose is withheld in Markdown and JSONL' ($hidden.block -notmatch 'resumed stage 7' -and $hidden.json.resumes[0].how -like '(withheld:*' -and $hidden.json.resumes[0].text -like '(withheld:*') 'True'
  # T-051: a stage that ran out of memory is named in the risks and the task's reason; a done stage's low-memory note is a risk line.
  $m = $base.Clone()
  $m.stages = @((S 1 '' @{ role = 'planner' }), (S 2 'T-001' @{ memoryLow = 'Claude Code stopped 1 background command for low memory ("Run the suites")' }),
                (S 3 'T-002' @{ role = 'tester'; state = 'skipped'; cause = 'memory'; causeText = 'not enough memory (Windows event 2004 at 21:24)' }))
  $r = @(New-RunReports $m); $risk = Section $r[0].block 'Risks'
  Check 'risks: a stage without its marker that ran out of memory says why, not "did not finish"' "$($risk.Contains('- stage 3 tester (T-002) failed: not enough memory (Windows event 2004 at 21:24)'))|$($risk.Contains('stage 3 tester (T-002) did not finish'))" 'True|False'
  Check 'risks: a done stage''s low-memory note is a line of its own, the task stays done' "$($risk.Contains('- stage 2 executor (T-001): Claude Code stopped 1 background command for low memory (""Run the suites"")'.Replace('""', '""')))|$((Section $r[0].block 'Done').Contains('T-001'))" 'True|True'
  Check 'the task whose stage ran out of memory: its reason says so' ($risk.Contains('- T-002 not approved: CHANGES_REQUESTED after 2 fix round(s); stage 3 ran out of memory')) 'True'
  $mem1 = @{ n = 2; state = 'skipped'; cause = 'memory' }
  Check 'a run without a judge, one stage did not finish for lack of memory: "a stage ran out of memory"' (Get-ReportTaskState @{ state = 'single'; stages = @($mem1) }).why 'nothing finished yet; stage 2 ran out of memory'
  Check '... for another reason: as before' (Get-ReportTaskState @{ state = 'single'; stages = @(@{ n = 2; state = 'skipped' }) }).why 'nothing finished yet; stage 2 did not finish'
  Check '... a done stage that only had a note is no failure' (Get-ReportTaskState @{ state = 'single'; stages = @(@{ n = 2; state = 'done'; memoryLow = 'x' }) }).state 'done'
  $two = $base.Clone(); $two.tasks = @((T 'T-001' 'done'), (T 'T-002' 'done' @{ team = 'marketing' })); $two.stages = @((S 1 '' @{ role = 'planner'; team = 'planteam' }), (S 2 'T-001'), (S 3 'T-002' @{ team = 'marketing' }))
  $r = @(New-RunReports $two)
  Check 'two teams: one report each, only its tasks and stages' "$(($r | ForEach-Object { $_.team }) -join ',')|$(Counts $r[1].json)|$($r[0].block.Contains('T-002'))|$($r[1].block.Contains('T-001'))" 'coding,marketing|1/0/0/0|False|False'
  Check 'a stage of a team with no task is counted once, in the first' "$((Section $r[0].block 'Cost').Contains('- 2 stage(s)'))|$((Section $r[1].block 'Cost').Contains('- 1 stage(s)'))" 'True|True'
  $state = { param($t) $x = Get-ReportTaskState $t; "$($x.state)" }
  $ok = @{ state = 'done' }; $skip = @{ state = 'skipped' }
  Check 'single: approved / changes / no judge / unfinished stage' "$(& $state @{ state = 'single'; verdict = 'APPROVED'; stages = @($ok) }),$(& $state @{ state = 'single'; verdict = 'CHANGES_REQUESTED'; stages = @($ok) }),$(& $state @{ state = 'single'; stages = @($ok) }),$(& $state @{ state = 'single'; stages = @($skip) })" 'done,notApproved,done,unfinished'
  Check 'cut short: unfinished, or not started without a stage' "$(& $state @{ state = 'running'; unfinished = $true; stages = @($ok) }),$(& $state @{ state = 'running'; unfinished = $true; stages = @() })" 'unfinished,notStarted'
  Check 'an unfinished second opinion does not count as done' (& $state @{ state = 'running'; verdict = 'APPROVED'; stages = @($ok, @{ state = 'running'; secondOpinion = $true }) }) 'unfinished'
  Check 'title from the task file' (Get-ReportTitle "# T-010 Static assets $([char]0x2014) status: planned`n" 'T-010') 'Static assets'

  # ---- T-052 (D-099) part A: unfinished is not "not approved" ----
  Write-Host "`nUnfinished versus not approved (T-052 A1, A2, A7, A8)" -ForegroundColor Cyan
  function Kd($n, $role, $kind, $round = 0, $st = 'done', $more = @{}) { $e = @{ n = $n; role = $role; kind = $kind; round = $round; state = $st; task = 'T-009' }; foreach ($k in $more.Keys) { $e[$k] = $more[$k] }; return $e }
  $stopped = { param($stages, $more = @{}) $t = @{ state = 'running'; unfinished = $true; verdict = ''; rounds = 0; stages = $stages }; foreach ($k in $more.Keys) { $t[$k] = $more[$k] }; $x = Get-ReportTaskState $t; "$($x.state): $($x.why)" }
  $plan1 = Kd 1 'planner' 'plan'; $build2 = Kd 2 'executor' 'build'
  Check 'A1 stopped, build done, tester running: built, not tested' (& $stopped @($plan1, $build2, (Kd 3 'tester' 'check' 0 'running'))) 'unfinished: built, not tested; the run stopped during stage 3 (tester)'
  Check 'A1 ... tester done, reviewer running: tested, not reviewed' (& $stopped @($plan1, $build2, (Kd 3 'tester' 'check'), (Kd 4 'reviewer' 'judge' 0 'running'))) 'unfinished: tested, not reviewed; the run stopped during stage 4 (reviewer)'
  Check 'A1 ... planner only: planned, not built' (& $stopped @($plan1, (Kd 2 'executor' 'build' 0 'running'))) 'unfinished: planned, not built; the run stopped during stage 2 (executor)'
  Check 'A1 ... reviewer done with no verdict: reviewed, no verdict' (& $stopped @($plan1, $build2, (Kd 3 'tester' 'check'), (Kd 4 'reviewer' 'judge'))) 'unfinished: reviewed, no verdict; the run ended before its next stage'
  Check 'A1 ... nothing done yet' (& $stopped @((Kd 1 'planner' 'plan' 0 'running'))) 'unfinished: nothing finished yet; the run stopped during stage 1 (planner)'
  Check 'A1 ... fix round 1, build done: names the round and the last verdict' (& $stopped @($plan1, $build2, (Kd 3 'tester' 'check'), (Kd 4 'reviewer' 'judge'), (Kd 5 'executor' 'build' 1), (Kd 6 'tester' 'check' 1 'running')) @{ verdict = 'CHANGES_REQUESTED'; rounds = 1 }) 'unfinished: fix round 1: built, not tested (last verdict CHANGES_REQUESTED); the run stopped during stage 6 (tester)'
  Check 'A1 ... a second opinion not finished' (& $stopped @($plan1, $build2, (Kd 3 'reviewer' 'judge' 0 'done' @{ verdict = 'APPROVED' }), (Kd 4 'reviewer' 'judge' 0 'running' @{ secondOpinion = $true })) @{ verdict = 'APPROVED' }) 'unfinished: approved, second opinion not finished'
  Check 'A8 a build skipped as "not needed", tester running: built, not tested' (& $stopped @((Kd 1 'executor' 'build' 0 'not needed' @{ minutes = 0 }), (Kd 2 'tester' 'check' 0 'running'))) 'unfinished: built, not tested; the run stopped during stage 2 (tester)'
  Check 'A8 ... the old stage list (no not-needed entries): unchanged cost lines' "$((@(New-RunReports $base))[0].block.Contains('- 4 stage(s), 40 min'))" 'True'
  Check 'A1 a team with no check role: built, not reviewed' (& $stopped @($plan1, $build2) @{ noCheck = $true }) 'unfinished: built, not reviewed; the run ended before its next stage'
  Check 'A1 roles without a kind (the refiner) are ignored; the legacy role names still count' (& $stopped @((Kd 1 'refiner' ''), @{ n = 2; role = 'executor'; state = 'done'; round = 0 })) 'unfinished: built, not tested; the run ended before its next stage'
  $qs = { param($state, $verdict, $stages, $more = @{}) $t = @{ state = $state; verdict = $verdict; rounds = 2; stages = $stages }; foreach ($k in $more.Keys) { $t[$k] = $more[$k] }; $x = Get-ReportTaskState $t; "$($x.state): $($x.why)" }
  Check 'A1 CHANGES_REQUESTED after the last round: not approved' (& $qs 'not approved' 'CHANGES_REQUESTED' @($plan1, $build2, (Kd 3 'tester' 'check'), (Kd 4 'reviewer' 'judge'))) 'notApproved: CHANGES_REQUESTED after 2 fix round(s)'
  Check 'A1 queue "not approved" with no verdict (a failed stage): unfinished with that stage' (& $qs 'not approved' '' @($plan1, $build2, (Kd 3 'tester' 'check' 0 'skipped'))) 'unfinished: built, not tested; stage 3 (tester) did not finish'
  Check 'A1 ... memory cause kept' (& $qs 'not approved' '' @($plan1, $build2, (Kd 3 'tester' 'check' 0 'skipped' @{ cause = 'memory' }))) 'unfinished: built, not tested; stage 3 (tester) ran out of memory'
  Check 'A1 ... the queue entry''s own reason is kept' (& $qs 'not approved' '' @($plan1, $build2) @{ why = 'its lane was lost twice' }) 'unfinished: built, not tested; the run ended before its next stage; its lane was lost twice'
  Check 'A1 pending / skipped / blocked / time are not started, as before' "$((& $qs 'pending' '' @()) -replace ':.*'),$((& $qs 'skipped' '' @()) -replace ':.*'),$((& $qs 'blocked' '' @()) -replace ':.*'),$((& $qs 'not started (time)' '' @()) -replace ':.*')" 'notStarted,notStarted,notStarted,notStarted'
  # A7: a lane's task has no stages in the run relay: the lane's own words, never "not started"
  Check 'A7 a lane task says how far its lane got' (& $qs 'not approved' '' @() @{ lane = 1; progress = 'built, not tested; the run stopped during stage 3 (tester)' }) 'unfinished: built, not tested; the run stopped during stage 3 (tester)'
  Check 'A7 a lane task with no stages and no progress: its lane ended during it, never not started' (& $qs 'running' '' @() @{ lane = 1; unfinished = $true }) 'unfinished: its lane ended during it'
  Check 'A7 a lane that asked for changes is not approved' (& $qs 'not approved' 'CHANGES_REQUESTED' @() @{ lane = 1; progress = 'reviewed, changes requested' }) 'notApproved: CHANGES_REQUESTED after 2 fix round(s)'
  Check 'A7 a lane''s error text stays with its progress' (& $qs 'not approved' '' @() @{ lane = 1; why = 'its lane ended with an error: boom' }) 'unfinished: its lane ended with an error: boom'
  # A2: the whole report for a stopped run
  $st = $base.Clone()
  $st.tasks = @((T 'T-001' 'done' @{ verdict = 'APPROVED' }), (T 'T-026' 'running' @{ unfinished = $true }), (T 'T-027' 'pending'), (T 'T-028' 'not approved' @{ verdict = 'CHANGES_REQUESTED'; rounds = 2 }))
  $st.stages = @((Kd 1 'planner' 'plan' 0 'done' @{ task = '' }), (Kd 2 'executor' 'build' 0 'done' @{ task = 'T-001' }), (Kd 3 'executor' 'build' 0 'done' @{ task = 'T-026' }), (Kd 4 'tester' 'check' 0 'running' @{ task = 'T-026' }))
  foreach ($h in $st.stages) { foreach ($k in @('team', 'agent', 'model', 'minutes', 'free', 'usage')) { if (-not $h.ContainsKey($k)) { $h[$k] = @{ team = 'coding'; agent = 'claude'; model = 'claude-opus-5-5'; minutes = 1; free = $false; usage = $null }[$k] } } }
  $st.stopped = 'STOP asked by you'
  $r = @(New-RunReports $st); $lines = $r[0].block -split "`n"
  Check 'A2 the Outcome line has "unfinished" between need you and not approved' $lines[2] '**Outcome:** 1 done, 0 need you, 1 unfinished, 1 not approved, 1 not started; stopped: STOP asked by you'
  Check 'A2 Risks say "unfinished" for the stopped task and "not approved" only for the changed one' ((Section $r[0].block 'Risks').Contains('- T-026 unfinished: built, not tested; the run stopped during stage 4 (tester)') -and (Section $r[0].block 'Risks').Contains('- T-028 not approved: CHANGES_REQUESTED after 2 fix round(s)') -and -not (Section $r[0].block 'Risks').Contains('T-026 not approved')) 'True'
  Check 'A2 the jsonl line: counts.unfinished and unfinishedTasks, the old counts as before' "$($r[0].json.counts.unfinished)|$($r[0].json.counts.notApproved)|$(@($r[0].json.unfinishedTasks).Count)|$($r[0].json.unfinishedTasks[0].task)|$($r[0].json.unfinishedTasks[0].why)|$(@($r[0].json.counts.Keys) -join ',')" '1|1|1|T-026|built, not tested; the run stopped during stage 4 (tester)|done,needsYou,unfinished,notApproved,notStarted'
  $jl = ConvertTo-Json -InputObject $r[0].json -Compress -Depth 5
  Check 'A2 ... and it reads back (one line)' "$($jl.Contains('"unfinishedTasks":[{"task":"T-026"'))|$($jl.Contains("`n"))" 'True|False'

  # ============================================================ a queue in a git project
  Write-Host "`nA queue of 3 tasks in a git project (AC1)" -ForegroundColor Cyan
  New-Project 'queue' | Out-Null
  Write-Task 'T-001' 'First'; Write-Task 'T-002' 'Second'; Write-Task 'T-003' 'Third'
  [IO.File]::WriteAllText((Join-Path $script:Folder 'work.txt'), "mine`n", $utf8)
  Save-Start
  [IO.File]::WriteAllText((Join-Path $script:Folder 'work.txt'), "the user's uncommitted work`n", $utf8)
  Start-Run 'T-001,T-002,T-003'
  $script:outcome['T-002'] = 'CHANGES_REQUESTED'
  $script:answers = @('y', 'n')
  $script:onJob = { param($id) if ($id -eq 'T-001') { [IO.File]::WriteAllText((Join-Path $script:Folder 'new.txt'), "left`n", $utf8) } }
  $out = Invoke-Main
  $files = Get-Reports
  Check 'one day file for the team' (($files | ForEach-Object { $_.Name }) -join ',') "$today-coding.md"
  $md = Read-Lines ".ai/reports/$today-coding.md"
  Check 'header once, then one block' "$(($md -split "`n")[0])|$([regex]::Matches($md, '(?m)^## Run ').Count)" "# coding reports, $today (queue)|1"
  Check 'outcome line' ($md.Contains('**Outcome:** 2 done, 0 need you, 0 unfinished, 1 not approved, 0 not started')) 'True'
  Check 'sections in order' ((@($md -split "`n" | Where-Object { $_ -like '### *' }) -join ' ')) '### Needs you ### Done ### Risks ### Cost ### Links ### Carry on'
  Check 'B2 the run''s own end step worked out what is left, for the console summary' "$(@($script:carryOnRun.remaining) -join ',')|$((Section $md 'Carry on').Contains('the tasks still left, in queue order: T-002;'))" 'T-002|True'
  Check 'done lists both, with the file titles' (Section $md 'Done') "- T-001 First - APPROVED, 0 fix round(s)`n- T-003 Third - APPROVED, 0 fix round(s)"
  Check 'the not approved one under Risks' ((Section $md 'Risks').Contains('- T-002 not approved: CHANGES_REQUESTED after 2 fix round(s)')) 'True'
  Check 'new uncommitted files are a risk, older ones only counted' ((Section $md 'Risks').Contains('- uncommitted changes left: 1 file(s): new.txt; 1 more were uncommitted before the run')) 'True'
  Check 'plan use start and end' ((Section $md 'Cost').Contains('claude 5h 10% -> 20%, week 30% -> 30%')) 'True'
  $j = @(Read-Jsonl)
  Check 'one jsonl line with the counts' "$($j.Count)|$(Counts $j[0])|$($j[0].team)|$($j[0].report)|$($j[0].date)|$($j[0].project)" "1|2/0/1/0|coding|.ai/reports/$today-coding.md|$today|queue"
  $show = @((G @('show', '--name-only', '--format=%an|%s', 'HEAD')).Out.Trim() -split "`r?`n" | Where-Object { $_ })
  Check 'the commit: author and message' $show[0] "ai-relay|[ai-relay] report $today coding"
  Check 'it holds only the report files' ((@($show | Select-Object -Skip 1) | Sort-Object) -join ',') ".ai/reports/$today-coding.md,.ai/reports/runs.jsonl"
  $st = @((G @('status', '--porcelain', '-uall')).Out -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_.Trim() } | Sort-Object)
  Check 'other uncommitted files stay uncommitted' ($st -join ' ; ') '?? new.txt ; M work.txt'
  Check 'the path is printed, before the summary ran once' "$($out.Contains("run report: .ai/reports/$today-coding.md"))|$($script:summaries)" 'True|1'
  Check 'no probe file left' (Test-Path (Join-Path $script:relayDir 'report-check.txt')) 'False'
  Complete-RunReport 'again' 6>$null
  Check 'written once per run' @(Read-Jsonl).Count 1

  Write-Host "`nA second run the same day (AC2)" -ForegroundColor Cyan
  Start-Run 'T-002' 'Fix the second'
  $script:answers = @('y')
  Invoke-Main | Out-Null
  $md = Read-Lines ".ai/reports/$today-coding.md"
  Check 'two blocks, newest last, one separator' "$([regex]::Matches($md, '(?m)^## Run ').Count)|$([regex]::Matches($md, '(?m)^---$').Count)|$($md.IndexOf('Build the thing') -lt $md.IndexOf('Fix the second'))" '2|1|True'
  Check 'the header is not repeated' ([regex]::Matches($md, '(?m)^# coding reports').Count) 1
  $j = @(Read-Jsonl)
  Check 'two jsonl lines' "$($j.Count)|$(Counts $j[1])|$($j[1].goal)" '2|1/0/0/0|Fix the second'

  # ============================================================ several teams
  Write-Host "`nA multi-team queue (AC3)" -ForegroundColor Cyan
  Add-TestTeam 'marketing'
  New-Project 'teams' | Out-Null
  Write-Task 'T-001' 'Code it'; Write-Task 'T-002' 'Post it' "Team: marketing`nDepends: T-001"
  Save-Start
  Start-Run 'T-001,T-002'
  $script:answers = @('y')
  Invoke-Main | Out-Null
  Check 'one day file per team' (((Get-Reports) | ForEach-Object { $_.Name }) -join ',') "$today-coding.md,$today-marketing.md"
  $c = Read-Lines ".ai/reports/$today-coding.md"; $m = Read-Lines ".ai/reports/$today-marketing.md"
  Check 'each has only its tasks' "$($c.Contains('T-001'))$($c.Contains('T-002'))|$($m.Contains('T-001'))$($m.Contains('T-002'))" 'TrueFalse|FalseTrue'
  Check 'one line per team' ((Read-Jsonl | ForEach-Object { "$($_.team)=$(Counts $_)" }) -join ' ') 'coding=1/0/0/0 marketing=1/0/0/0'
  Check 'one commit for both' ((G @('log', '-1', '--format=%s')).Out.Trim()) "[ai-relay] report $today coding, marketing"
  Remove-Item -Recurse -Force (Join-Path $userTeams 'marketing')

  # ============================================================ stopped, error, paused
  Write-Host "`nStopped, error and paused runs (AC4)" -ForegroundColor Cyan
  New-Project 'stopped' | Out-Null
  Write-Task 'T-001' 'One'; Write-Task 'T-002' 'Two'
  Save-Start
  Start-Run 'T-001,T-002'
  $script:answers = @('y')
  $script:onJob = { param($id) New-Item -ItemType File -Path $script:stopFile -Force | Out-Null; Check-Controls }
  $msg = ''; try { Invoke-Main | Out-Null } catch { $msg = $_.Exception.Message }
  $md = Read-Lines ".ai/reports/$today-coding.md"
  Check 'STOP: the block says stopped' "$msg|$($md.Contains('**Outcome:** 0 done, 0 need you, 1 unfinished, 0 not approved, 1 not started; stopped: STOP asked by you'))" 'STOP-EXIT|True'
  Check 'STOP: why for both' "$((Section $md 'Risks').Contains('- T-001 unfinished: built, not tested; the run ended before its next stage'))|$((Section $md 'Risks').Contains('- T-002 not started: the run ended first'))" 'True|True'
  Check 'STOP: one block' ([regex]::Matches($md, '(?m)^## Run ').Count) 1

  New-Project 'error' | Out-Null
  Write-Task 'T-001' 'One'
  Save-Start
  Start-Run 'T-001'
  $script:answers = @('y')
  $script:onJob = { param($id) throw 'Herdr went away' }
  $msg = ''; try { & $script:trapped 6>$null | Out-Null } catch { $msg = $_.Exception.Message }
  $md = Read-Lines ".ai/reports/$today-coding.md"
  Check 'error: the run still fails with it' $msg 'Herdr went away'
  Check 'error: in the outcome line, not "interrupted"' "$($md.Contains('0 done, 0 need you, 1 unfinished, 0 not approved, 0 not started; error: Herdr went away'))|$($md.Contains('interrupted'))" 'True|False'
  Check 'error: under Needs you, one line in the jsonl' "$((Section $md 'Needs you'))|$(@(Read-Jsonl).Count)" '- error: Herdr went away|1'

  New-Project 'paused' | Out-Null
  Write-Task 'T-001' 'One'; Write-Task 'T-002' 'Two'
  Save-Start
  Start-Run 'T-001,T-002'
  $script:answers = @('y'); $script:PauseOnUnapproved = $true; $script:outcome['T-001'] = 'CHANGES_REQUESTED'
  $script:onJob = { param($id) New-Item -ItemType File -Path $script:stopFile -Force | Out-Null }
  try { Invoke-Main | Out-Null } catch {}
  $md = Read-Lines ".ai/reports/$today-coding.md"
  Check 'stopped while paused for approval: needs you' (Section $md 'Needs you') '- T-001: awaits approval: the run ended while it was paused for it'
  Check 'and counted so' ($md.Contains('0 done, 1 need you, 0 unfinished, 0 not approved, 1 not started; stopped: STOP asked by you')) 'True'

  New-Project 'quit' | Out-Null
  Write-Task 'T-001' 'One'; Write-Task 'T-002' 'Two'
  Save-Start
  Start-Run 'T-001,T-002'
  $script:answers = @('y', 'q'); $script:outcome['T-001'] = 'CHANGES_REQUESTED'
  Invoke-Main | Out-Null
  Check 'queue quit after a task was not approved' ((Read-Lines ".ai/reports/$today-coding.md").Contains('0 done, 0 need you, 0 unfinished, 1 not approved, 1 not started; stopped: you stopped the queue after T-001 was not approved')) 'True'

  # ---- T-052 (D-099) A5, A6: the relay's own words and status.json queueOutcomes ----
  Write-Host "`nThe relay's words for an unfinished task (T-052 A5, A6)" -ForegroundColor Cyan
  New-Project 'outcomes' | Out-Null
  Write-Task 'T-001' 'One'; Write-Task 'T-002' 'Two'; Write-Task 'T-003' 'Three'
  Save-Start
  Start-Run 'T-001,T-002,T-003'
  Add-Stage 'executor' 'T-001'; Add-Stage 'tester' 'T-001'; Add-Stage 'reviewer' 'T-001' @{ verdict = 'CHANGES_REQUESTED' }
  Add-Stage 'executor' 'T-002'; Add-Stage 'tester' 'T-002' @{ state = 'running' }
  $q1 = @{ id = 'T-001'; title = 'One'; team = 'coding'; state = 'not approved'; verdict = 'CHANGES_REQUESTED'; rounds = 2; why = ''; needsYou = $false }
  $q2 = @{ id = 'T-002'; title = 'Two'; team = 'coding'; state = 'running'; verdict = ''; rounds = 0; why = ''; needsYou = $false }
  $q3 = @{ id = 'T-003'; title = 'Three'; team = 'coding'; state = 'pending'; verdict = ''; rounds = 0; why = ''; needsYou = $false }
  $q4 = @{ id = 'T-004'; title = 'Four'; team = 'coding'; state = 'not approved'; verdict = ''; rounds = 0; why = ''; needsYou = $false }   # a failed stage: no verdict
  Add-Stage 'executor' 'T-004'; Add-Stage 'tester' 'T-004' @{ state = 'skipped' }
  $script:queueList.Clear(); foreach ($q in @($q1, $q2, $q3, $q4)) { [void]$script:queueList.Add($q) }
  $o1 = Get-TaskOutcome $q1; $o2 = Get-TaskOutcome $q2; $o4 = Get-TaskOutcome $q4
  Check 'A6 the judge asked for changes: "not approved"' "$($o1.state)|$($o1.text)|$($o1.said)" 'notApproved|not approved (CHANGES_REQUESTED after 2 fix round(s))|T-001 was not approved'
  Check 'A6 a task cut short: "unfinished (built, not tested; ...)", said as unfinished' "$($o2.state)|$($o2.text)|$($o2.said)" 'unfinished|unfinished (built, not tested; the run stopped during stage 5 (tester))|T-002 is unfinished (built, not tested; the run stopped during stage 5 (tester))'
  Check 'A6 a failed stage with no verdict is unfinished with that stage' "$($o4.state)|$($o4.why)" 'unfinished|built, not tested; stage 7 (tester) did not finish'
  $m = Get-QueueOutcomes 'running'
  Check 'A5 queueOutcomes while running: only the not-approved entries' ((@($m.Keys) | ForEach-Object { "$_=$($m[$_].state)" }) -join ',') 'T-001=notApproved,T-004=unfinished'
  $m = Get-QueueOutcomes 'stopped'
  Check 'A5 ... at the run''s end the entry still running is unfinished too' ((@($m.Keys) | ForEach-Object { "$_=$($m[$_].state)" }) -join ',') 'T-001=notApproved,T-002=unfinished,T-004=unfinished'
  Check 'A5 ... each has state and text' "$($m['T-002'].text)" 'unfinished (built, not tested; the run stopped during stage 5 (tester))'
  Check 'A5 ... a pending or done entry has none' (@($m.Keys) -contains 'T-003') 'False'
  $json = ConvertTo-Json -InputObject $m -Compress -Depth 4
  Check 'A5 ... and it is a JSON object in status.json' ($json.StartsWith('{"T-001":{"state":"notApproved"')) 'True'
  $script:queueList.Clear()
  Check 'A5 ... an empty queue: an empty map' (@((Get-QueueOutcomes 'stopped').Keys).Count) 0
  # the morning report's State column
  $script:Overnight = $true; $script:nightBranch = 'relay/overnight-x'; $script:nightBase = 'abc'; $script:nightStart = Get-Date; $script:pendingBranch = $false; $script:needsYou = [ordered]@{}
  foreach ($q in @($q1, $q2, $q3)) { [void]$script:queueList.Add($q) }
  Write-NightReport 'stopped by you' -IncludeCurrentQueue 6>$null
  $nr = [IO.File]::ReadAllText((Join-Path $script:relayDir 'overnight-report.md'))
  Check 'A6 the overnight report''s State column says unfinished or not approved with the words' "$($nr.Contains('| T-001 One | coding | not approved (CHANGES_REQUESTED after 2 fix round(s)) |'))|$($nr.Contains('| T-002 Two | coding | unfinished (built, not tested; the run stopped during stage 5 (tester)) |'))|$($nr.Contains('| T-003 Three | coding | pending |'))" 'True|True|True'
  $script:Overnight = $false; $script:queueList.Clear()

  Write-Host "`nCtrl+C (the main block's finally)" -ForegroundColor Cyan
  $p = New-Project 'ctrlc'
  Write-Task 'T-001' 'One'
  Save-Start
  $ps = [powershell]::Create()
  try {
    [void]$ps.AddCommand($PSCommandPath).AddParameter('Interrupt', $p)
    $async = $ps.BeginInvoke()
    for ($k = 0; $k -lt 600 -and -not (Test-Path (Join-Path $p 'started')) -and -not $async.IsCompleted; $k++) { Start-Sleep -Milliseconds 100 }
    $ps.Stop()
  } finally { $ps.Dispose() }
  $script:Folder = $p
  $md = if (Get-Reports) { Read-Lines ".ai/reports/$today-coding.md" } else { '' }
  Check 'an interrupted run writes its block' ($md.Contains('; stopped: the relay was interrupted')) 'True'

  New-Project 'planning' | Out-Null
  Save-Start
  Start-Run
  $script:Queue = $true; Initialize-RunReport
  $keepPass = ${function:Run-Pass}
  function Run-Pass($stages, [string]$label, [string]$context) { Add-Stage 'planner' '' @{ state = 'running' }; throw 'the planner tab vanished' }
  try { & $script:trapped 6>$null | Out-Null } catch {} finally { Set-Item function:Run-Pass $keepPass }
  $md = if (Get-Reports) { Read-Lines ".ai/reports/$today-coding.md" } else { '' }
  Check 'an error while the queue is planned: a block with no task, costed' "$($md.Contains('**Outcome:** 0 done, 0 need you, 0 unfinished, 0 not approved, 0 not started; error: the planner tab vanished'))|$((Section $md 'Cost').Contains('- 1 stage(s)'))" 'True|True'

  # A repository with no commit yet, and a file the user had already staged.
  New-Project 'staged' | Out-Null
  Write-Task 'T-001' 'One'
  [IO.File]::WriteAllText((Join-Path $script:Folder 'mine.txt'), "staged by the user`n", $utf8)
  [void](G @('add', 'mine.txt'))
  Start-Run 'T-001'
  $script:answers = @('y')
  Invoke-Main | Out-Null
  $show = @((G @('show', '--name-only', '--format=%s', 'HEAD')).Out.Trim() -split "`r?`n" | Where-Object { $_ })
  Check 'no commit before: the report is the first one, alone' (($show | Sort-Object) -join ',') ".ai/reports/$today-coding.md,.ai/reports/runs.jsonl,[ai-relay] report $today coding"
  Check 'a file the user had staged stays staged, not committed' ((G @('status', '--porcelain', '--', 'mine.txt')).Out.Trim()) 'A  mine.txt'

  # ============================================================ blocked tasks
  Write-Host "`nBlocked tasks (AC5)" -ForegroundColor Cyan
  New-Project 'blocked' | Out-Null
  Write-Task 'T-001' 'Waits' 'Blocked: add the API key to .env' 'blocked'; Write-Task 'T-002' 'Runs'; Write-Task 'T-003' 'Stops midway'; Write-Task 'T-004' 'After' 'Depends: T-001'
  Save-Start
  Start-Run 'T-001,T-002,T-003,T-004'
  $script:answers = @('y')
  # As a stage would: the file says blocked, then the relay notes it.
  $script:onJob = { param($id) if ($id -eq 'T-003') { Write-Task 'T-003' 'Stops midway' 'Blocked: choose the colour' 'blocked'; $script:job.blocked = @{ task = $id; role = 'executor'; why = (Set-NeedsYou $id 'choose the colour' 'executor') } } }
  Invoke-Main 6>$null | Out-Null
  $md = Read-Lines ".ai/reports/$today-coding.md"
  Check 'under Needs you with their text' (Section $md 'Needs you') "- T-001: add the API key to .env`n- T-003: choose the colour"
  $j = @(Read-Jsonl)
  Check 'counted as needsYou in the jsonl' "$(Counts $j[0])|$(($j[0].needsYou | ForEach-Object { "$($_.task)=$($_.why)" }) -join ';')" '1/2/0/1|T-001=add the API key to .env;T-003=choose the colour'

  New-Project 'single' | Out-Null
  Write-Task 'T-007' 'Alone' 'Blocked: approve the copy' 'blocked'
  Save-Start
  Start-Run '' 'Do T-007'
  $script:singleId = 'T-007'
  $script:onJob = { param($id) $script:job.blocked = @{ task = 'T-007'; role = 'executor'; why = 'approve the copy' } }
  Invoke-Main | Out-Null
  $md = Read-Lines ".ai/reports/$today-coding.md"
  Check 'a single run: its task, blocked' "$((Section $md 'Needs you'))|$(Counts (Read-Jsonl)[0])|$((Section $md 'Links').Contains('.ai/tasks/T-007-x.md'))" '- T-007: approve the copy|0/1/0/0|True'

  New-Project 'plain' | Out-Null
  Write-Task 'T-008' 'Plain one'
  Save-Start
  Start-Run '' 'Do T-008'
  $script:singleId = 'T-008'
  Invoke-Main | Out-Null
  Check 'a single approved run' ((Section (Read-Lines ".ai/reports/$today-coding.md") 'Done')) '- T-008 Plain one - APPROVED, 0 fix round(s)'

  New-Project 'nofile' | Out-Null
  Save-Start
  Start-Run '' 'Tidy the readme'
  Invoke-Main | Out-Null
  Check 'a run with no task file: the run team, the goal as its one task' ((Section (Read-Lines ".ai/reports/$today-coding.md") 'Done')) '- (no task file) Tidy the readme - APPROVED, 0 fix round(s)'

  # ============================================================ overnight
  Write-Host "`nOvernight: the detailed report names the new one" -ForegroundColor Cyan
  New-Project 'night' | Out-Null
  Write-Task 'T-001' 'One'
  Save-Start
  Start-Run 'T-001'
  $script:Overnight = $true; $script:nightBranch = 'relay/overnight-x'; $script:nightBase = 'abc'; $script:nightStart = Get-Date; $script:MaxCycles = 1
  Invoke-Main | Out-Null
  $night = [IO.File]::ReadAllText((Join-Path $script:relayDir 'overnight-report.md'))
  Check 'overnight report links the run report' ($night.Contains("## Run reports`r`n`r`n- .ai/reports/$today-coding.md")) 'True'
  Check 'run report links the overnight report' ((Section (Read-Lines ".ai/reports/$today-coding.md") 'Links').Contains('- overnight report: .ai/relay/overnight-report.md')) 'True'

  # ============================================================ secrets, no git, off, errors
  Write-Host "`nSecrets, no git, reports off (AC6)" -ForegroundColor Cyan
  New-Project 'secret' | Out-Null
  $fake = 'sk-' + ('a1' * 14)   # built here so this file holds nothing key-shaped
  Write-Task 'T-001' 'Waits' "Blocked: put $fake in .env" 'blocked'
  Save-Start
  Start-Run 'T-001,T-002'
  Write-Task 'T-002' 'Runs'
  $script:answers = @('y')
  $out = Invoke-Main
  $all = (Read-Lines ".ai/reports/$today-coding.md") + (Read-Lines '.ai/reports/runs.jsonl')
  Check 'a secret-looking text is not quoted' "$($all.Contains($fake))|$($all.Contains('withheld'))" 'False|True'
  Check 'and the report is still committed' ((G @('log', '-1', '--format=%s')).Out.Trim()) "[ai-relay] report $today coding"

  $github = 'ghp_' + ('b7' * 18)
  $password = 'password="' + ('e3' * 18) + '"'
  foreach ($case in @(
      @{ name = 'token straddles the cut'; text = ('x' * 268) + ' ' + $github; leak = 'ghp_' },
      @{ name = 'closing quote falls past the cut'; text = ('x' * 268) + ' ' + $password; leak = 'password="' },
      @{ name = 'token fits before the cut'; text = ('x' * 99) + ' ' + $github; leak = 'ghp_' },
      @{ name = 'uncut input exceeds the old file-scan limit'; text = ('x' * 2MB) + ' ' + $github; leak = ('x' * 20) }
    )) {
    New-Project 'uncut-secret' | Out-Null
    Write-Task 'T-001' 'Waits' "Blocked: $($case.text)" 'blocked'
    Write-Task 'T-002' 'Runs'
    Save-Start
    Start-Run 'T-001,T-002'
    $script:answers = @('y')
    Invoke-Main | Out-Null
    $report = Read-Lines ".ai/reports/$today-coding.md"
    $line = @(Read-Jsonl)
    $committed = (G @('show', 'HEAD', '--', '.ai/reports')).Out
    $withheld = $report.Contains('withheld') -and $line.Count -eq 1 -and $line[0].needsYou[0].why.Contains('withheld')
    $clean = -not ($report.Contains($case.leak) -or $line[0].needsYou[0].why.Contains($case.leak) -or $committed.Contains($case.leak))
    Check "T-065 $($case.name): withheld in Markdown, JSONL and the commit" ($withheld -and $clean -and $committed.Contains('withheld')) 'True'
  }

  New-Project 'lane-secret' | Out-Null
  Write-Task 'T-001' 'Lane task'
  Save-Start
  Start-Run 'T-001'
  [void]$script:queueList.Add((Read-QueueTask 'T-001'))
  $lane = @{ task = 'T-001'; k = 1; branch = 'relay/lane-1-t-001'; worktree = (Join-Path $tmp 'no-worktree') }
  & {
    function Close-LaneTabs { }
    Complete-Lane $lane ([pscustomobject]@{ state = 'error'; why = ('x' * 170) + ' ' + $github }) {} 6>$null
  }
  [void]$script:laneRecs.Add($lane)
  Add-Stage 'planner' ''
  Complete-RunReport 6>$null
  $report = Read-Lines ".ai/reports/$today-coding.md"
  $json = Read-Lines '.ai/reports/runs.jsonl'
  $committed = (G @('show', 'HEAD', '--', '.ai/reports')).Out
  Check 'T-065 lane error straddles the cut: withheld in the lane row, JSONL and the commit' (
    (Section $report 'Lanes').Contains('withheld') -and (Read-Jsonl)[0].unfinishedTasks[0].why.Contains('withheld') -and
    -not (($report + $json + $committed).Contains('ghp_')) -and $committed.Contains('withheld')) 'True'
  $script:laneRecs.Clear()

  New-Project 'memory-secret' | Out-Null
  Save-Start
  Start-Run
  $summary = 'Tool stopped for low on memory ' + ('x' * 36) + ' ' + $github
  $transcript = Join-Path $script:relayDir 'transcript.jsonl'
  $notification = @{ type = 'queue-operation'; operation = 'enqueue'
                     content = "<task-notification><status>killed</status><summary>$summary</summary></task-notification>" }
  [IO.File]::WriteAllText($transcript, ($notification | ConvertTo-Json -Compress), $utf8)
  $command = @(Get-TranscriptMemoryKills $transcript)[0]
  Add-Stage 'executor' '' @{ memoryLow = "Claude Code stopped a background command for low memory ($command)" }
  Complete-RunReport 6>$null
  $risk = Section (Read-Lines ".ai/reports/$today-coding.md") 'Risks'
  Check 'T-065 unusual memory summary straddles the old cut: withheld in the report' ($risk.Contains('withheld') -and -not $risk.Contains('ghp_')) 'True'

  New-Project 'metadata-secret' | Out-Null
  Save-Start
  Start-Run
  $path = 'sk-' + 'SK-' + 'translation-notes-2026.md'
  [IO.File]::WriteAllText((Join-Path $script:Folder $path), 'test content', $utf8)
  Add-Stage 'executor' ''
  $out = Complete-RunReport 6>&1 | Out-String
  Check 'T-065 suspect metadata skips the report and names the rule without quoting the match' (
    -not (Test-Path -LiteralPath (Join-Path $script:Folder '.ai\reports')) -and
    $out.Contains('no report was written') -and $out.Contains('OpenAI/OpenRouter-style key') -and -not $out.Contains($path)) 'True'

  New-Project 'nogit' -NoGit | Out-Null
  Write-Task 'T-001' 'One'
  Start-Run 'T-001'
  $script:answers = @('y')
  $msg = ''; $out = ''; try { $out = Invoke-Main } catch { $msg = $_.Exception.Message }
  Check 'not a git repo: files written, a note, no error' "$((Get-Reports).Count)|$(@(Read-Jsonl).Count)|$($out.Contains('run report not committed (not a git repository)'))|$msg" '1|1|True|'

  New-Project 'off' | Out-Null
  Write-Task 'T-001' 'One'
  Save-Start
  $script:testDefaults = '{ "reports": false }' | ConvertFrom-Json
  Start-Run 'T-001'
  $script:answers = @('y')
  Invoke-Main | Out-Null
  Check '"reports": false writes nothing' "$(Test-Path (Join-Path $script:Folder '.ai\reports'))|$($script:planReads)" 'False|0'
  $script:testDefaults = $null

  Start-Run 'T-001'
  Complete-RunReport 'x'
  Check 'no stage ran: nothing' (Test-Path (Join-Path $script:Folder '.ai\reports')) 'False'
  Add-Stage 'executor' 'T-001' @{ state = 'not needed' }
  Complete-RunReport
  Check 'only a "not needed" stage: nothing' (Test-Path (Join-Path $script:Folder '.ai\reports')) 'False'
  Add-Stage 'executor' 'T-001'
  foreach ($flag in @('Explain', 'Cleanup')) { Set-Variable -Scope Script -Name $flag -Value $true; Complete-RunReport; Set-Variable -Scope Script -Name $flag -Value $false }
  Check 'explain and cleanup: nothing' (Test-Path (Join-Path $script:Folder '.ai\reports')) 'False'
  [IO.File]::WriteAllText((Join-Path $script:Folder '.ai\reports'), 'a file in the way', $utf8)
  $msg = ''; $out = ''; try { $out = (Complete-RunReport 6>&1 | Out-String) } catch { $msg = $_.Exception.Message }
  Check 'a report error is printed, never thrown' "$($out.Contains("couldn't write the run report"))|$msg" 'True|'

  # ============================================================ commands, and every way a run ends
  Write-Host "`nCommands and the run-ending paths (AC7)" -ForegroundColor Cyan
  $p = New-Project 'commands'
  $run = { param([string[]]$a) Invoke-Native 'powershell' (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $relayFile) + $a) 120 }
  $t = & $run @('-TeamCmd', 'list', '-Folder', $p)
  $sw = & $run @('-Switch', 'executor=claude', '-Folder', $p)
  $q = & $run @('-Switch', 'quality=max', '-Folder', $p)
  Check 'team, switch and quality commands ran and wrote no report' "$($t.Code)|$($sw.Code)|$($q.Code)|$(Test-Path (Join-Path $p '.ai\reports'))" '0|1|1|False'
  $src = [IO.File]::ReadAllLines($relayFile)
  $ends = @(for ($k = 0; $k -lt $src.Count; $k++) { if ($src[$k] -match 'Show-Summary' -and $src[$k] -notmatch '^\s*function ') { $k } })
  $bare = @($ends | Where-Object { -not (($src[([math]::Max(0, $_ - 2))..$_] -join "`n") -match 'Complete-RunReport') })
  Check 'every place that shows the summary writes the report first' "$($ends.Count)|$($bare.Count)" '8|0'   # (T-057: a team that misses something)
  Check 'the trap writes it too' ($trapAst.Extent.Text.Contains('Complete-RunReport -errorText')) 'True'
  Check 'the relay loads relay-report.ps1' ([bool]([IO.File]::ReadAllText($relayFile) -match "\. \(Join-Path \`$PSScriptRoot 'relay-report\.ps1'\)")) 'True'
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
exit 0
