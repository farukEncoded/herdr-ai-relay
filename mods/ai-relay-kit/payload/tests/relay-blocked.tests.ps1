# Tests for the blocked state (T-027, D-062): a stage marks its task 'status: blocked' with a 'Blocked:' line; the
# relay stops that task, tells the user and goes on with the queue.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-blocked.tests.ps1
# No Pester needed. Everything is written to a temp folder; no agent, no Herdr, no network. Every function of
# ai-relay.ps1 loads from the script; only what would start an agent, ask quota or touch Herdr is a stub. A stage
# "runs" by doing what $script:acts says for its task and role, then writing its done marker.
$ErrorActionPreference = 'Stop'
$env:HC_TERMINAL_ID = ''   # T-040: this suite loads every relay function; no state reports into your own tab
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

# ---------- load ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-org.ps1')   # Stage-Message asks Get-OrgLine (T-034)
. (Join-Path $root 'relay-queue.ps1')
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent -isnot [Management.Automation.Language.FunctionMemberAst] }, $true)) {
  . ([scriptblock]::Create($f.Extent.Text))
}
foreach ($name_ in @('$script:builtinCoding', '$builtinStrengths')) {
  $a = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $name_ }, $true)
  . ([scriptblock]::Create($a.Extent.Text))
}
$tunerAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'tools\selection-tuner.ps1'), [ref]$null, [ref]$null)
foreach ($f in $tunerAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in @('Get-Units', 'Short-Model', 'Role-KindKey')) { . ([scriptblock]::Create($f.Extent.Text)) }
}

# ---------- fixed settings ----------
$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3' }
}
$script:agentNames = @('claude', 'codex', 'antigravity', 'opencode')
$selJson = '{ "profile": "team", "agentModels": { "claude": { "planner": "opus", "executor": "sonnet", "tester": "sonnet", "reviewer": "opus", "*": "sonnet" } } }'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-blocked-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$noTeams = Join-Path $tmp 'user-teams'; New-Item -ItemType Directory -Path $noTeams -Force | Out-Null
$script:teamDirsOverride = @{ user = $noTeams; 'built-in' = (Join-Path $root 'teams') }
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$script:gitExe = (Get-Command git | Select-Object -First 1).Source
$script:relayHome = $root
$HereTerminal = ''; $HereAgent = ''; $goalText = 'test goal'; $Effort = 'recommended'; $RunProfile = ''; $Quality = ''
$NoRulesCheck = $false; $TimeoutMin = 60; $AskEachRound = $false; $Queue = $false; $name = 'proj'
$SENTENCE = "If you can't go on without the user (a missing input, a choice only they can make), set this task's status to blocked, add a header line 'Blocked: <what the user must do>', say why in Notes, and end your stage."

# ---------- stubs: nothing here starts an agent, asks quota or waits for a person ----------
function Agent-Fits([string]$a, [string]$r) { return $true }
function Plan-5h([string]$a) { return $null }
function Agent-Installed([string]$a) { return $true }
function Quota-Out([string]$k) { return $null }
function Quota-Key([string]$a, [string]$s) { return "$a/$s" }
function Model-Short([string]$a, [string]$t) { return $t }
function OR-Key { return 'x' }
function Free-Allowed { return $true }
function OR-Budget { return @{ paidOk = $true; pace = 'weekly' } }
function Get-ORModels { return @{} }
function Get-ORKeyInfo { return @{ limit = $null } }
function Pick-OpenCodeModel([string]$r, [string[]]$s = @()) { return 'z-ai/glm-5.3' }
function Plan-UsedPercent([string]$a) { return 10.0 }
function Claude-Cap([string]$r) { return 75.0 }
function Stat-Rows { return @() }
function Refresh-PlanData { }
function Get-Porcelain { return @() }
function Plan-Stage($st, [string]$model, [string]$lvl) { return @{ agent = [string]$st.Agent; model = $model; effort = $lvl; notes = @(); info = @() } }
function New-AgentLaunch($agent, $role, $modelName, $lvl, $msg, $stage) { return @{ argv = @($agent); taskArgs = @(); session = ''; model = $modelName; effort = $lvl } }
function Get-PlanUsage { return @{} }
function Get-Outlook { return $null }
function Stage-Usage($h) { return $null }
function Mark-TabDone { }
function End-DoneAgent { return '' }
function Stop-StageLeftovers { return @() }
function Close-StageTab { }
function Close-RunTabs { }
function Complete-RunEnd { }   # T-051: the one end step (Close-RunTabs is called only from it)
function Check-StageQuota { return $null }
function Watch-Stage { return 'ok' }
function Check-Controls { if (Test-Path $script:stopFile) { throw 'STOPPED' } }
function Convert-ToOvernight { Remove-Item $script:overnightFile -Force -ErrorAction SilentlyContinue; $script:Overnight = $true }
function Show-ChainPlanChecks { return 0 }
function Read-Choice([string]$prompt, [string]$nightAnswer) { $script:asked += ,$prompt; return $nightAnswer }
function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '') { $script:told += ,"$title|$body" }
function Wait-QueueApproval($task) { $script:approvalAsked += ,$task.id; return $true }
# The relay only sleeps here while a queue is paused: $script:onSleep plays the user.
function Start-Sleep { param($Seconds, $Milliseconds) $script:sleeps++; if ($script:sleeps -gt 40) { throw 'the relay waits forever' }; if ($script:onSleep) { & $script:onSleep } }
# A stage: record it, do what $script:acts has for "task/role" (once per entry in its list), write the marker.
function New-RelayStageTab($space, $tabName, $tabArgs) {
  $null = $tabName -match '^(\d+) (\S+) - '
  $n = $Matches[1]; $role = $Matches[2]
  if ($tabName -like '*(second opinion)') { $role = "$role+second" }
  $id = [string]$script:currentTask
  if (-not $id) { $id = $script:soloTask }
  $script:ran += ,"$($id):$role"
  $key = "$id/$role"
  $script:times[$key] = 1 + [int]$script:times[$key]
  $acts = @($script:acts[$key])
  $act = $null
  if ($acts.Count -ge $script:times[$key]) { $act = $acts[$script:times[$key] - 1] }
  if ($act) { & $act }
  $second = [string]$script:marks[$key]
  if (-not $second -and $role -like 'reviewer*') { $second = 'APPROVED' }
  if (-not $second -and $role -eq 'tester') { $second = 'PASS' }
  [IO.File]::WriteAllText((Join-Path $script:relayDir "stage-$n.done"), "claude-cli/test`n$second`n")
  return [pscustomobject]@{ terminal = "t$n" }
}

# ---------- helpers ----------
function New-Project([string]$p) {
  $d = Join-Path $tmp $p
  if (Test-Path $d) { Remove-Item -Recurse -Force $d }
  New-Item -ItemType Directory -Path (Join-Path $d '.ai\tasks'), (Join-Path $d '.ai\relay') -Force | Out-Null
  return $d
}
function Write-Task([string]$id, [string]$header = 'Labels: size=S, risk=low', [string]$status = 'planned', [string]$notes = '') {
  $t = "# $id Thing - status: $status`r`n`r`n$header`r`n`r`n## Goal`r`nx`r`n`r`n## Notes`r`n$notes`r`n"
  [IO.File]::WriteAllText((Join-Path $script:Folder ".ai\tasks\$id-x.md"), $t, $utf8)
}
# What a stage does when it can't go on: status blocked, a Blocked: line in the header.
function Block-Task([string]$id, [string]$what = '') {
  $f = (Get-TaskFile $script:Folder $id).FullName   # a handoff task has its own file name
  $t = [IO.File]::ReadAllText($f) -replace '(?m)^(# .*status: )[a-z\-]+', '${1}blocked'
  if ($what) { $t = $t -replace '(?m)^## Goal', "Blocked: $what`r`n`r`n## Goal" }
  [IO.File]::WriteAllText($f, $t, $utf8)
}
# What the user does: status back to planned, the Blocked: line gone.
function Free-Task([string]$id) {
  $f = Join-Path $script:Folder ".ai\tasks\$id-x.md"
  $t = [IO.File]::ReadAllText($f) -replace '(?m)^(# .*status: )blocked', '${1}planned' -replace '(?m)^Blocked:.*\r?\n', ''
  [IO.File]::WriteAllText($f, $t, $utf8)
}
function Start-Run([string]$project, [int]$rounds = 1) {
  $script:Folder = $project
  $script:relayDir = Join-Path $project '.ai\relay'
  $script:stopFile = Join-Path $script:relayDir 'STOP'; $script:pauseFile = Join-Path $script:relayDir 'PAUSE'
  $script:overnightFile = Join-Path $script:relayDir 'OVERNIGHT'; $script:switchFile = Join-Path $script:relayDir 'SWITCH.json'
  $script:defaults = $script:testDefaults
  $script:sel = $selJson | ConvertFrom-Json
  $script:roleKinds = Merge-RoleKinds $null
  $script:teamShadow = @{}
  Set-RunTeam 'coding'
  $script:Stages = ($script:teamRoles | ForEach-Object { "$($_.role)=claude" }) -join ','
  $script:Loop = ($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { "$($_.role)=claude" }) -join ','
  $script:first = Parse-Stages $script:Stages
  $script:loopStages = Parse-Stages $script:Loop
  $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
  $script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}
  $script:overrides = [ordered]@{}; $script:projProfile = $null; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
  $script:currentTask = ''; $script:relayStart = Get-Date; $script:round = 0; $script:n = 0
  $script:history = New-Object System.Collections.ArrayList
  $script:queueList = New-Object System.Collections.ArrayList
  $script:allTasks = New-Object System.Collections.ArrayList
  $script:needsYou = [ordered]@{}; $script:needsYouTold = @{}; $script:queuePlanning = $false
  $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
  $script:qualityRun = ''; $script:qualityNext = ''; $script:usageAt = Get-Date; $script:carryNote = ''; $script:pendingBranch = $false
  $script:verdict = $null; $script:queueHeld = $false; $script:openHandoffs = $null
  $script:Tasks = ''; $script:Overnight = $false; $script:PauseOnUnapproved = $false; $script:MaxRounds = $rounds
  $script:untilAt = [datetime]::MaxValue
  $script:ran = @(); $script:told = @(); $script:asked = @(); $script:approvalAsked = @(); $script:sleeps = 0
  $script:acts = @{}; $script:marks = @{}; $script:times = @{}; $script:onSleep = $null; $script:soloTask = ''; $script:goalText = 'test goal'
  Reset-JobSel
  Initialize-RunContext
}
$script:testDefaults = $null
function Run-TheQueue([string]$ids) { $script:Tasks = $ids; return (Run-Queue 6>&1 | Out-String -Width 4096) }
function States { return (@($script:queueList | ForEach-Object { "$($_.id)=$($_.state)/$($_.needsYou)/$($_.blockedBy)" }) -join ' ') }
function Notes-NeedsYou { return @($script:told | Where-Object { $_ -match ' needs you\|' }) }
function Status-Text { return [IO.File]::ReadAllText((Join-Path $script:relayDir 'status.json')) }
function Prompts { return @(Get-ChildItem (Join-Path $script:relayDir 'stage-*.task.txt') | Sort-Object { [int]($_.Name -replace '\D', '') } | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) }
function Rows([string]$file) {
  $p = Join-Path $script:usageDir $file
  if (-not (Test-Path $p)) { return @() }
  return @([IO.File]::ReadAllLines($p) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
}
function Clear-Usage { Get-ChildItem $script:usageDir -Filter '*.jsonl' | Remove-Item -Force }

try {
  Write-Host "`nHeader and title forms (AC1)" -ForegroundColor Cyan
  $dash = [string][char]0x2014
  $forms = @('Blocked: add the file', '**Blocked:** add the file', '- Blocked : add the file', '**Blocked**: add the file', '**Blocked: add the file**')
  Check 'header forms' (@($forms | ForEach-Object { (Read-TaskHeader "# T-001 x`n$_`n").blocked }) -join '|') ((@('add the file') * $forms.Count) -join '|')
  Check 'not a Blocked: line' "$((Read-TaskHeader "# T-001 x`nBlocked by T-002`nUnblocked: no`n").blocked)|$((Read-TaskHeader "# T-001 x`n## Notes`nBlocked: later`n").blocked)" '|'
  Check 'the other header fields are read as before' "$((Read-TaskHeader "# T-001 x`nBlocked: Team: video`nTeam: marketing`n").team)" 'marketing'
  $script:Folder = New-Project 'forms'
  Write-Task 'T-001' 'Blocked: put the footage in inputs/' 'blocked'
  Check 'title blocked, header line' (Get-TaskBlock $script:Folder 'T-001').text 'put the footage in inputs/'
  Write-Task 'T-002' '' 'blocked' "``````r`nBlocked: an example`r`n``````r`nBlocked: <why>. You: do it."
  Check 'title blocked, the first line anywhere outside code' (Get-TaskBlock $script:Folder 'T-002').text '<why>. You: do it.'
  Write-Task 'T-003' '' 'blocked'
  Check 'title blocked, no line: still blocked' "$($null -ne (Get-TaskBlock $script:Folder 'T-003'))|$((Get-TaskBlock $script:Folder 'T-003').text)" 'True|'
  Write-Task 'T-004' 'Blocked: stale line' 'planned'
  Check 'only the title status counts' "$($null -eq (Get-TaskBlock $script:Folder 'T-004'))|$($null -eq (Get-TaskBlock $script:Folder 'T-099'))|$($null -eq (Get-TaskBlock $script:Folder ''))" 'True|True|True'

  Write-Host "`nThe re-check helper and the run order" -ForegroundColor Cyan
  function E($id, $state, $why, $needs, $deps) { return [ordered]@{ id = $id; state = $state; why = $why; needsYou = $needs; blockedBy = $(if ($needs) { 'tester' } else { '' }); depends = @($deps) } }
  $list = @((E 'T-001' 'blocked' 'add it' $true @()), (E 'T-002' 'blocked' 'T-001 blocked' $false @('T-001')), (E 'T-003' 'blocked' 'T-002 blocked' $false @('T-002')),
            (E 'T-004' 'blocked' "team 'design' can't be loaded" $false @()), (E 'T-005' 'blocked' 'other' $true @()), (E 'T-006' 'pending' '' $false @('T-005')))
  $now = @{ 'T-001' = 'blocked'; 'T-005' = 'blocked' }
  Check 'still blocked: nothing changes' "$(@(Reset-UnblockedEntries $list { param($d) $now[$d] }).Count)|$(@($list | Where-Object { $_.state -eq 'pending' }).Count)" '0|1'
  $now['T-001'] = $null
  Check 'a task file that is gone changes nothing' @(Reset-UnblockedEntries $list { param($d) $now[$d] }).Count 0
  $now['T-001'] = 'planned'
  Check 'freed: the id' (@(Reset-UnblockedEntries $list { param($d) $now[$d] }) -join ',') 'T-001'
  Check 'it and what only waited for it are pending again' (@($list | ForEach-Object { "$($_.state)" }) -join ',') 'pending,pending,pending,blocked,blocked,pending'
  Check 'and no longer needs you' "$($list[0].needsYou)|$($list[0].why)|$($list[0].blockedBy)" 'False||'
  $next = Get-QueuePlan $list { param($d) 'done' }
  Check 'the run order decides again: a dependant of a still-blocked task stays blocked' "$($next.id)|$($list[5].why)|$($list[5].needsYou)" 'T-001|T-005 blocked|False'

  Write-Host "`nThe tester blocks the first of three tasks (AC2, AC7, AC8)" -ForegroundColor Cyan
  Clear-Usage
  $p = New-Project 'three'; Start-Run $p 2
  Write-Task 'T-001'; Write-Task 'T-002'; Write-Task 'T-003' "Labels: size=S, risk=low`r`nDepends: T-001"
  $script:Overnight = $true
  $script:acts['T-001/tester'] = @({ Block-Task 'T-001' 'put the footage in inputs/' })
  $script:marks['T-001/tester'] = 'FAIL'
  $out = Run-TheQueue 'T-001,T-002,T-003'
  Check 'no later stage, fix round or raise for it; the next task runs' ($script:ran -join ' ') 'T-001:executor T-001:tester T-002:executor T-002:tester T-002:reviewer'
  Check 'queue states' (States) 'T-001=blocked/True/tester T-002=done/False/ T-003=blocked/False/'
  Check 'why' (@($script:queueList | ForEach-Object { [string]$_.why }) -join '|') 'put the footage in inputs/||T-001 blocked'
  Check 'its task has no verdict' "$($script:queueList[0].verdict)|$($script:queueList[0].rounds)" '|0'
  Check 'the blocked stage is done' "$($script:history[1].state)|$($script:history[1].blocked)|$($null -eq $script:history[0].blocked)" 'done|True|True'
  Check 'a log line says so' ([bool]($out -match 'T-001 needs you: put the footage in inputs/')) 'True'
  Check 'one notification' ((Notes-NeedsYou) -join ';') 'three: T-001 needs you|put the footage in inputs/'
  $sj = Status-Text | ConvertFrom-Json
  Check 'status.json: needsYou' (@($sj.needsYou | ForEach-Object { "$($_.task)/$($_.role)/$($_.why)" }) -join ';') 'T-001/tester/put the footage in inputs/'
  Check 'status.json: entries carry needsYou and blockedBy' (@($sj.queue | ForEach-Object { "$($_.id)=$($_.needsYou)/$($_.blockedBy)" }) -join ' ') 'T-001=True/tester T-002=False/ T-003=False/'
  Check 'status.json: one task still is a list' ([bool]((Status-Text) -match '"needsYou":\[\{"task":"T-001"')) 'True'
  $outcomes = Rows 'task-outcomes.jsonl'
  Check 'task outcomes: blocked, not a failure' (@($outcomes | ForEach-Object { "$($_.task)=$($_.verdict)/$($_.approvedFirst)/$($_.blocked)" }) -join ' ') 'T-001=BLOCKED/False/True T-002=APPROVED/True/'
  Check 'stage stats: the blocked stage is marked' (@(Rows 'model-stats.jsonl' | ForEach-Object { "$($_.task):$($_.role):$($_.blocked)" }) -join ' ') 'T-001:executor: T-001:tester:True T-002:executor: T-002:tester: T-002:reviewer:'
  Check 'no tester miss' (Rows 'tester-misses.jsonl').Count 0
  Check 'every stage prompt with a task carries the sentence' "$(@(Prompts).Count)|$(@(@(Prompts) | Where-Object { $_.Contains($SENTENCE) }).Count)" '5|5'
  Check 'once each' (@(@(Prompts)[0] -split [regex]::Escape($SENTENCE)).Count) 2

  $summary = (Show-Summary 6>&1 | Out-String -Width 4096)
  Check 'summary: needs you first' "$($summary.IndexOf('Needs you (BLOCKED):') -ge 0 -and $summary.IndexOf('Needs you') -lt $summary.IndexOf('Git history'))|$($summary.Contains('T-001: put the footage in inputs/'))" 'True|True'
  $script:nightBranch = 'relay/overnight-x'; $script:nightBase = 'abc'; $script:nightStart = Get-Date; $script:cycle = 1; $script:firstGoal = 'g'
  foreach ($t in $script:queueList) { [void]$script:allTasks.Add($t) }
  Write-NightReport 'finished' 6>$null
  $rep = [IO.File]::ReadAllText((Join-Path $script:relayDir 'overnight-report.md'))
  Check 'night report: Needs you before Tasks' "$($rep.IndexOf('## Needs you') -gt 0 -and $rep.IndexOf('## Needs you') -lt $rep.IndexOf('## Tasks'))|$($rep.Contains('- T-001: put the footage in inputs/'))" 'True|True'
  Check 'night report: the task row' ([bool]($rep -match '\| T-001 Thing \| coding \| blocked: put the footage in inputs/ \|')) 'True'

  # The tuner reads the stage rows: the blocked attempt counts for nobody.
  $rows = @(
    [pscustomobject]@{ relay = 'r'; task = 'T-1'; round = 0; n = 1; role = 'executor'; roleKind = 'build'; kind = 'logic'; agent = 'claude'; model = 'sonnet'; state = 'done'; judge = $false; verdict = '' }
    [pscustomobject]@{ relay = 'r'; task = 'T-1'; round = 0; n = 2; role = 'tester'; roleKind = 'check'; kind = 'logic'; agent = 'claude'; model = 'haiku'; state = 'done'; judge = $false; verdict = ''; blocked = $true }
    [pscustomobject]@{ relay = 'r'; task = 'T-1'; round = 0; n = 3; role = 'executor'; roleKind = 'build'; kind = 'logic'; agent = 'claude'; model = 'sonnet'; state = 'done'; judge = $false; verdict = '' }
    [pscustomobject]@{ relay = 'r'; task = 'T-1'; round = 0; n = 4; role = 'reviewer'; roleKind = 'judge'; kind = 'logic'; agent = 'claude'; model = 'opus'; state = 'done'; judge = $true; verdict = 'APPROVED' }
  )
  Check 'blocked attempt: its rows' ((@((Get-BlockedStages $rows).Keys) | Sort-Object) -join ' ') 'r|T-1|1 r|T-1|2'
  $units = Get-Units $rows @()
  Check 'tuner: only the later run counts' (@($units.Keys | Sort-Object | ForEach-Object { "$_=$($units[$_].ok)/$($units[$_].n)" }) -join ' ') 'logic|executor|claude:sonnet=1/1 logic|reviewer|claude:opus=1/1'
  Check 'the report uses the same filter' ([bool]([IO.File]::ReadAllText((Join-Path $root 'tools\model-report.ps1')) -match 'Get-BlockedStages \$rows')) 'True'

  Write-Host "`nThe judge blocks: no verdict, no fix round, no tester miss, no second opinion" -ForegroundColor Cyan
  $script:testDefaults = '{ "quality": { "levels": { "max": { "judge": { "secondOpinionSpec": "claude:sonnet" } } } } }' | ConvertFrom-Json
  $risky = "Labels: size=S, risk=high`r`nQuality: max"
  Clear-Usage
  $p = New-Project 'control'; Start-Run $p
  Write-Task 'T-001' $risky
  $script:Overnight = $true
  $null = Run-TheQueue 'T-001'
  Check 'control: an approval at max gets a second opinion' ([bool]($script:ran -contains 'T-001:reviewer+second')) 'True'
  foreach ($mark in @('APPROVED', 'CHANGES_REQUESTED')) {
    Clear-Usage
    $p = New-Project "judge-$mark"; Start-Run $p 2
    Write-Task 'T-001' $risky
    $script:Overnight = $true
    $script:acts['T-001/reviewer'] = @({ Block-Task 'T-001' 'choose a licence' })
    $script:marks['T-001/reviewer'] = $mark
    $null = Run-TheQueue 'T-001'
    Check "$mark + blocked: the judge was the last stage" ($script:ran[-1]) 'T-001:reviewer'
    Check "$mark + blocked: state, verdict" "$(States)|$($script:queueList[0].verdict)|$($script:history[-1].verdict)|$($script:verdict)" 'T-001=blocked/True/reviewer|||'
    Check "$mark + blocked: no tester miss" (Rows 'tester-misses.jsonl').Count 0
  }
  Clear-Usage
  $p = New-Project 'second-blocks'; Start-Run $p 2
  Write-Task 'T-001' $risky
  $script:Overnight = $true
  $script:acts['T-001/reviewer+second'] = @({ Block-Task 'T-001' 'ask the client' })
  $script:marks['T-001/reviewer+second'] = 'CHANGES_REQUESTED'
  $null = Run-TheQueue 'T-001'
  Check 'the second judge blocks: nothing after it' "$($script:ran[-1])|$(States)|$($script:job.secondOpen)" 'T-001:reviewer+second|T-001=blocked/True/reviewer|False'
  $script:testDefaults = $null

  Write-Host "`nA task that already says blocked is not started (AC3)" -ForegroundColor Cyan
  $p = New-Project 'before'; Start-Run $p
  Write-Task 'T-001' '' 'blocked'; Write-Task 'T-002'; Write-Task 'T-003' "Depends: T-001"
  $script:Overnight = $true
  $null = Run-TheQueue 'T-001,T-002,T-003'
  Check 'not started, the queue goes on' (@($script:ran | Where-Object { $_ -like 'T-001:*' -or $_ -like 'T-003:*' }).Count) 0
  Check 'states' (States) 'T-001=blocked/True/ T-002=done/False/ T-003=blocked/False/'
  Check 'why without a line' $script:queueList[0].why 'blocked before it started; no Blocked: line'
  Check 'told once' (Notes-NeedsYou).Count 1
  Check 'overnight: no pause' "$(Test-Path $script:pauseFile)|$($script:sleeps)" 'False|0'

  Write-Host "`nSet back while the queue runs: it runs before the queue ends (AC4)" -ForegroundColor Cyan
  $p = New-Project 'during'; Start-Run $p
  Write-Task 'T-001'; Write-Task 'T-002'; Write-Task 'T-003' "Depends: T-001"
  $script:acts['T-001/executor'] = @({ Block-Task 'T-001' 'add the key' })
  $script:acts['T-002/tester'] = @({ Free-Task 'T-001' })
  $null = Run-TheQueue 'T-001,T-002,T-003'
  Check 'order' ($script:ran -join ' ') 'T-001:executor T-002:executor T-002:tester T-002:reviewer T-001:executor T-001:tester T-001:reviewer T-003:executor T-003:tester T-003:reviewer'
  Check 'all done, nothing needs you' "$(States)|$($script:needsYou.Count)|$($script:sleeps)" 'T-001=done/False/ T-002=done/False/ T-003=done/False/|0|0'
  Check 'status.json: the list is empty again' ([bool]((Status-Text) -match '"needsYou":\[\]')) 'True'

  Write-Host "`nA queue ending with a blocked task pauses (AC4)" -ForegroundColor Cyan
  $p = New-Project 'pause'; Start-Run $p
  Write-Task 'T-001'; Write-Task 'T-002'
  $script:acts['T-001/executor'] = @({ Block-Task 'T-001' 'add the key.' }, { Block-Task 'T-001' 'add the second key' })
  $script:seen = @()
  $script:onSleep = {
    $s = Status-Text | ConvertFrom-Json
    $script:seen += ,"$($s.state)|$($s.waiting)|$(Test-Path $script:pauseFile)"
    if ($script:sleeps -eq 2) { Remove-Item $script:pauseFile }                      # Resume without doing anything
    if ($script:sleeps -eq 3) { Free-Task 'T-001'; Remove-Item $script:pauseFile }   # done: runs, blocks again
    if ($script:sleeps -eq 4) { Free-Task 'T-001'; Remove-Item $script:pauseFile }   # done: runs to the end
  }
  $out = Run-TheQueue 'T-001,T-002'
  Check 'paused with the needs-you text' $script:seen[0] 'paused|T-001 needs you: add the key. Do it, set its status back (e.g. planned), then Resume. Stop ends this run.|True'
  Check 'Resume with the file unchanged: paused again' "$([bool]($out -match 'Still paused: T-001 needs you'))|$($script:seen[2].StartsWith('paused|'))" 'True|True'
  Check 'blocked again after its run: paused with the new text' ([bool]($script:seen[3] -match '^paused\|T-001 needs you: add the second key\.')) 'True'
  Check 'ran after Resume' ($script:ran -join ' ') 'T-001:executor T-002:executor T-002:tester T-002:reviewer T-001:executor T-001:executor T-001:tester T-001:reviewer'
  Check 'ends done' "$(States)|$($script:needsYou.Count)|$($script:sleeps)|$(Test-Path $script:pauseFile)" 'T-001=done/False/ T-002=done/False/|0|4|False'
  Check 'one notification, although it blocked twice' (Notes-NeedsYou).Count 1

  $p = New-Project 'pause-stop'; Start-Run $p
  Write-Task 'T-001' '' 'blocked'
  $script:onSleep = { [IO.File]::WriteAllText($script:stopFile, '') }
  $stopped = ''
  try { $null = Run-TheQueue 'T-001' } catch { $stopped = $_.Exception.Message }
  Check 'Stop ends the pause' $stopped 'STOPPED'
  $p = New-Project 'pause-night'; Start-Run $p
  Write-Task 'T-001' '' 'blocked'
  $script:onSleep = { [IO.File]::WriteAllText($script:overnightFile, '') }
  $null = Run-TheQueue 'T-001'
  Check 'switched to overnight while paused: no more waiting' "$($script:sleeps)|$(Test-Path $script:pauseFile)|$($script:queueList[0].state)" '1|False|blocked'

  Write-Host "`n-PauseOnUnapproved does not pause on a blocked task (AC5)" -ForegroundColor Cyan
  $p = New-Project 'unapproved'; Start-Run $p
  Write-Task 'T-001'; Write-Task 'T-002'
  $script:PauseOnUnapproved = $true
  $script:acts['T-001/reviewer'] = @({ Block-Task 'T-001' 'decide' })
  $script:marks['T-001/reviewer'] = 'CHANGES_REQUESTED'
  $script:onSleep = { [IO.File]::WriteAllText($script:overnightFile, '') }
  $null = Run-TheQueue 'T-001,T-002'
  Check 'no approval pause, no question; the next task ran' "$($script:approvalAsked.Count)|$(@($script:asked | Where-Object { $_ -match 'not approved' }).Count)|$($script:queueList[1].state)" '0|0|done'

  Write-Host "`nA run that is not a queue (AC6)" -ForegroundColor Cyan
  $p = New-Project 'solo'; Start-Run $p 2
  Write-Task 'T-001'
  $script:goalText = 'Do T-001'; $script:soloTask = 'T-001'
  $script:acts['T-001/executor'] = @({ Block-Task 'T-001' 'pick a name' })
  $null = Run-Job $script:loopStages $script:loopStages '' '' 6>&1
  Check 'one stage only' ($script:ran -join ' ') 'T-001:executor'
  Check 'blocked, no verdict' "$($script:job.blocked.task)|$($script:job.blocked.role)|$($script:verdict)" 'T-001|executor|'
  $summary = (Show-Summary 6>&1 | Out-String -Width 4096)
  Check 'the summary says BLOCKED with the text' "$($summary.Contains('Needs you (BLOCKED):'))|$($summary.Contains('T-001: pick a name'))" 'True|True'
  Check 'its prompt had the sentence' @(Prompts)[0].Contains($SENTENCE) 'True'
  Check 'outcome recorded as blocked' (@(Rows 'task-outcomes.jsonl' | Where-Object { $_.project -eq 'solo' } | ForEach-Object { "$($_.task)=$($_.verdict)" }) -join ' ') 'T-001=BLOCKED'
  # A task found only after a stage (a planner that writes it): no sentence before, blocked after.
  $p = New-Project 'solo-new'; Start-Run $p
  $script:soloTask = 'T-007'; $script:relayStart = (Get-Date).AddMinutes(-1)
  $script:acts['T-007/planner'] = @({ Write-Task 'T-007'; Block-Task 'T-007' 'say which market' })
  $null = Run-Job $script:first $script:loopStages '' '' 6>&1
  Check 'the planner that blocks its new task ends the run' "$($script:ran -join ' ')|$($script:job.blocked.task)|$($script:history[0].task)" 'T-007:planner|T-007|T-007'
  Check 'a prompt without a task file has no sentence' @(Prompts)[0].Contains('set this task') 'False'

  Write-Host "`nA queue's planning stage works on no task (AC9)" -ForegroundColor Cyan
  $p = New-Project 'planning'; Start-Run $p
  Write-Task 'T-001' '' 'blocked'
  $script:goalText = 'Plan T-001 and more'; $script:Queue = $true; $script:Overnight = $true; $script:soloTask = 'plan'
  $script:acts['plan/planner'] = @({ Write-Task 'T-002'; [IO.File]::WriteAllText((Join-Path $script:relayDir 'queue.txt'), "T-002`r`n") })
  $null = Run-TheQueue ''
  Check 'planned, then its task ran' ($script:ran -join ' ') 'plan:planner T-002:executor T-002:tester T-002:reviewer'
  Check 'no sentence in the planning prompt, one in each task prompt' (@(@(Prompts) | ForEach-Object { "$($_.Contains($SENTENCE))" }) -join ',') 'False,True,True,True'
  $script:Queue = $false

  Write-Host "`nNothing blocked: as before, with an empty list (AC7, AC10)" -ForegroundColor Cyan
  Clear-Usage
  $p = New-Project 'plain'; Start-Run $p
  Write-Task 'T-001'
  $script:Overnight = $true
  $null = Run-TheQueue 'T-001'
  $text = Status-Text
  Check 'status.json: needsYou is an empty list' ([bool]($text -match '"needsYou":\[\]')) 'True'
  $keys = 'state team quality waiting error stage role agent pool label terminal round maxRounds verdict goal started updated relayStarted relayTerminal pid pidStarted overnight permissionsSkipped pauseRequested stopRequested until maxCycles queueMode cycle nightBranch nightBranchPending firstPass loopSize plannedMax timeoutMin config stages queue queueOutcomes needsYou currentTask usage outlook spend switches'
  Check 'status.json: the other keys as before' (@(($text | ConvertFrom-Json).PSObject.Properties.Name) -join ' ') $keys
  Check 'no blocked field on stages, rows or outcomes' "$(@($script:history | Where-Object { $_.Contains('blocked') }).Count)|$([bool]([IO.File]::ReadAllText((Join-Path $script:usageDir 'model-stats.jsonl')) -match '"blocked"'))|$([bool]([IO.File]::ReadAllText((Join-Path $script:usageDir 'task-outcomes.jsonl')) -match '"blocked"'))" '0|False|False'
  $script:nightBranch = 'relay/overnight-x'; $script:allTasks = New-Object System.Collections.ArrayList
  foreach ($t in $script:queueList) { [void]$script:allTasks.Add($t) }
  Write-NightReport 'finished' 6>$null
  $rep = [IO.File]::ReadAllText((Join-Path $script:relayDir 'overnight-report.md'))
  Check 'night report: the sections as before' (@([regex]::Matches($rep, '(?m)^## [^\r\n]+') | ForEach-Object { $_.Value }) -join ',') '## Tasks,## Stages,## Commits on the branch'
  Check 'summary: no Needs you' ([bool]((Show-Summary 6>&1 | Out-String) -match 'Needs you')) 'False'
  Check 'no needs-you notification' (Notes-NeedsYou).Count 0

  Write-Host "`nTester probes: line forms agents write" -ForegroundColor Cyan
  $script:Folder = New-Project 'probe-forms'
  Write-Task 'T-001' '> Blocked: quoted' 'blocked'
  Write-Task 'T-002' '`Blocked: ticked`' 'blocked'
  Write-Task 'T-003' "Blocked:`r`n" 'blocked' '- Blocked: the Notes say it. You: add the key.'
  Write-Task 'T-004' '' 'blocked' '- [ ] Blocked: from a checklist'
  Check 'quote, backticks' "$((Get-TaskBlock $script:Folder 'T-001').text)|$((Get-TaskBlock $script:Folder 'T-002').text.Trim('`'))" 'quoted|ticked'
  Check 'an empty header line falls back to Notes' (Get-TaskBlock $script:Folder 'T-003').text 'the Notes say it. You: add the key.'
  Check 'a checklist line in Notes' (Get-TaskBlock $script:Folder 'T-004').text 'from a checklist'
  $f = Join-Path $script:Folder '.ai\tasks\T-005-x.md'
  [IO.File]::WriteAllText($f, "# T-005 Thing $([char]0x2014) Status: Blocked`r`n`r`nBlocked: caps`r`n", $utf8)
  Check 'capital Status: Blocked in the title' (Get-TaskBlock $script:Folder 'T-005').text 'caps'

  Write-Host "`nTester probes: two tasks wait, one is done at a time" -ForegroundColor Cyan
  $p = New-Project 'two'; Start-Run $p
  Write-Task 'T-001'; Write-Task 'T-002'; Write-Task 'T-003' 'Depends: T-001, T-002'; Write-Task 'T-004' 'Depends: T-003'
  $script:acts['T-001/executor'] = @({ Block-Task 'T-001' 'first' })
  $script:acts['T-002/executor'] = @({ Block-Task 'T-002' 'second' })
  $script:seen = @()
  $script:onSleep = {
    $s = Status-Text | ConvertFrom-Json
    $script:seen += ,"$($s.waiting)|$(@($s.needsYou | ForEach-Object { $_.task }) -join '+')"
    if ($script:sleeps -eq 1) { Free-Task 'T-002'; Remove-Item $script:pauseFile }
    if ($script:sleeps -eq 2) { Free-Task 'T-001'; Remove-Item $script:pauseFile }
  }
  $null = Run-TheQueue 'T-001,T-002,T-003,T-004'
  Check 'the pause names both' $script:seen[0] 'T-001 needs you: first. T-002 needs you: second. Do it, set its status back (e.g. planned), then Resume. Stop ends this run.|T-001+T-002'
  Check 'one freed: it runs, then paused for the other' $script:seen[1] 'T-001 needs you: first. Do it, set its status back (e.g. planned), then Resume. Stop ends this run.|T-001'
  Check 'order: dependants wait for both' (@($script:ran | Where-Object { $_ -like '*:executor' } | ForEach-Object { $_.Split(':')[0] }) -join ' ') 'T-001 T-002 T-002 T-001 T-003 T-004'
  Check 'all done' "$(States)|$($script:needsYou.Count)|$((Notes-NeedsYou).Count)" 'T-001=done/False/ T-002=done/False/ T-003=done/False/ T-004=done/False/|0|2'

  Write-Host "`nTester probes: blocked in a fix round" -ForegroundColor Cyan
  Clear-Usage
  $p = New-Project 'fixround'; Start-Run $p 3
  Write-Task 'T-001'; Write-Task 'T-002'
  $script:Overnight = $true; $script:PauseOnUnapproved = $true
  $script:marks['T-001/reviewer'] = 'CHANGES_REQUESTED'
  $script:acts['T-001/tester'] = @($null, { Block-Task 'T-001' 'need a licence' })
  $null = Run-TheQueue 'T-001,T-002'
  Check 'round 1 stops at the tester; no round 2' ($script:ran -join ' ') 'T-001:executor T-001:tester T-001:reviewer T-001:executor T-001:tester T-002:executor T-002:tester T-002:reviewer'
  Check 'the earlier verdict is dropped; overnight + PauseOnUnapproved goes on' "$(States)|$($script:queueList[0].verdict)|$($script:queueList[0].rounds)|$($script:sleeps)|$($script:approvalAsked.Count)" 'T-001=blocked/True/tester T-002=done/False/||1|0|0'

  Write-Host "`nTester probes: a later overnight cycle runs a task you set back" -ForegroundColor Cyan
  $p = New-Project 'cycles'; Start-Run $p
  Write-Task 'T-001'
  $script:Overnight = $true
  $script:acts['T-001/executor'] = @({ Block-Task 'T-001' 'add it' })
  $null = Run-TheQueue 'T-001'
  Free-Task 'T-001'
  $null = Run-TheQueue 'T-001'
  Check 'runs and leaves the list' "$(States)|$($script:needsYou.Count)|$(Notes-NeedsYou | Measure-Object | ForEach-Object Count)" 'T-001=done/False/|0|1'
  Check 'status.json: empty again' ([bool]((Status-Text) -match '"needsYou":\[\]')) 'True'

  Write-Host "`nTester probes: another team's handoff task blocks" -ForegroundColor Cyan
  # A second team of our own (the public kit ships only 'coding'): a copy of the coding pack under another name.
  $other = Join-Path $noTeams 'probe'
  Copy-Item -Recurse (Join-Path $root 'teams\coding') $other
  $tj = [IO.File]::ReadAllText((Join-Path $other 'team.json')) -replace '"name"\s*:\s*"coding"', '"name": "probe"'
  [IO.File]::WriteAllText((Join-Path $other 'team.json'), $tj, $utf8)
  $p = New-Project 'handoff'; Start-Run $p
  Write-Task 'T-001'; Write-Task 'T-003'
  New-Item -ItemType Directory -Path (Join-Path $p '.ai\handoffs') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.ai\handoffs\H-001.md'),
    "# H-001 Announce it - status: open`r`nFrom: coding`r`nTo: probe`r`n`r`n## What`r`nx`r`n## Acceptance`r`n- [ ] y`r`n", $utf8)
  function Git-Test([string[]]$a) { $null = Invoke-Native (Get-Command git | Select-Object -First 1).Source (@('-C', $p, '-c', 'user.name=t', '-c', 'user.email=t@localhost') + $a) 30 }
  Git-Test @('init', '-q'); Git-Test @('config', 'user.name', 't'); Git-Test @('config', 'user.email', 't@localhost')
  Git-Test @('add', '--', '.ai/handoffs'); Git-Test @('commit', '-q', '-m', 'handoff')
  $script:Overnight = $true
  # Block the probe task (T-004, the next free id) in whichever of its roles runs first.
  foreach ($r in @((Get-TeamContext 'probe').roles | ForEach-Object { [string]$_.role })) {
    $script:acts["T-004/$r"] = @({ Block-Task 'T-004' 'approve the copy' })
  }
  $null = Run-TheQueue 'T-001,T-003'
  $t4 = @($script:queueList | Where-Object { $_.handoff })[0]
  Check 'the other team''s task waits for you' "$($t4.id)|$($t4.team)|$($t4.state)|$($t4.needsYou)|$($t4.why)" 'T-004|probe|blocked|True|approve the copy'
  Check 'only its first stage ran' @($script:ran | Where-Object { $_ -like 'T-004:*' }).Count 1
  Check 'its handoff is not closed' ([bool]([IO.File]::ReadAllText((Join-Path $p '.ai\handoffs\H-001.md')) -match 'status: queued \(T-004\)')) 'True'
  Check 'the run''s own team is the team again' "$($script:Team)|$($script:job.blocked.task)" 'coding|T-004'

  $p = New-Project 'team-first'; Start-Run $p
  Write-Task 'T-001' 'Team: probe'; Write-Task 'T-002'
  $script:Overnight = $true
  foreach ($r in @((Get-TeamContext 'probe').roles | ForEach-Object { [string]$_.role })) {
    $script:acts["T-001/$r"] = @({ Block-Task 'T-001' 'approve the copy' })
  }
  $null = Run-TheQueue 'T-001,T-002'
  Check 'after a blocked team task the run''s roles are back' (@($script:ran | Where-Object { $_ -like 'T-002:*' }) -join ' ') 'T-002:executor T-002:tester T-002:reviewer'
} finally {
  Set-Location $root
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host "`n$($script:pass) passed, $($script:fail) failed"
if ($script:fail) { exit 1 }
