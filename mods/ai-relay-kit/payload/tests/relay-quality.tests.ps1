# Tests for Quality levels (T-017, D-043/D-055): the table, the merge, the resolver, -Quality / Quality: line, explain.
# T-018: refiner, step-down, budget share, headroom downgrade, escalation, 'relay quality' and status.json at run time.
# T-019: the judge's second opinion at Max on risky tasks.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-quality.tests.ps1
# No Pester needed. The real functions load from the scripts (ai-relay.ps1's by name, through the parser); quota, plan
# and OpenRouter look-ups are stubs, so nothing here starts an agent or uses the network.
#
# -RecordGolden writes tests\fixtures\quality-golden.json: what every role of two team shapes resolves to over the
# selection fixtures (no switch, Relay: line, labels, -Model, -Effort, profiles, re-check, queue preview). It was
# recorded from the code BEFORE T-017, so the golden checks prove that no level and level 'high' change nothing.
# The selection settings are a snapshot (fixtures\quality-selection.json), never the user's relay-defaults.json.
param([switch]$RecordGolden)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$goldenFile = Join-Path $PSScriptRoot 'fixtures\quality-golden.json'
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
. (Join-Path $root 'relay-report.ps1')   # T-052: Get-ReportTaskState (Get-TaskOutcome)
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
# Names that don't exist (yet) are simply not loaded.
$want = @('Quote-Arg', 'Invoke-Native', 'Model-Args', 'Sel-Of', 'Get-ProjectProfile', 'Sel-Budget', 'Find-RunTask',
          'Get-SelLayers', 'Candidate-Fits', 'Get-Demoted', 'Select-StageModel', 'OR-BudgetReason', 'Read-QueueTask',
          'Get-Tuning', 'Pool-Headroom', 'Read-Json', 'Agent-Denied', 'Default-Of', 'Get-Team', 'Team-Kinds',
          'Role-Kind', 'Role-Has', 'Role-MayFree', 'Team-SelectionLabels', 'Team-Labels',
          'Model-OnPlan', 'Plan-Of', 'Plan-Name', 'Get-Subscriptions', 'Agy-Group', 'Agy-GroupName',
          # T-017
          'Get-RunQuality', 'Get-QualityTable', 'Quality-Refusal', 'Set-StageQuality', 'Save-TeamContext', 'Use-TeamContext')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) }
}
$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra'; terra = 'gpt-6.1-terra'; luna = 'gpt-6-luna' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash'; opus = 'claude-opus-4-6-thinking'; sonnet = 'claude-sonnet-4-6'; 'gpt-oss' = 'gpt-oss-120b-medium' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3'; deepseek = 'deepseek/deepseek-v4.1-flash'; nemotron = 'nvidia/nemotron-3-ultra-550b-a55b:free' }
}
$selFixture = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\quality-selection.json'))
$script:sel = $selFixture | ConvertFrom-Json
$script:dominated = @($script:sel.dominated)
$script:defaults = $null

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-quality-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$Folder = Join-Path $tmp 'proj'; New-Item -ItemType Directory -Path (Join-Path $Folder '.ai\tasks') -Force | Out-Null
$script:gitExe = (Get-Command git | Select-Object -First 1).Source

# ---------- stubs ----------
$script:unfit = @{}
function Agent-Fits([string]$a, [string]$r) { return -not $script:unfit[$a] }
function Plan-5h([string]$a) { return @{ used = 99; resets = (Get-Date).AddHours(2) } }
function Agent-Installed([string]$a) { return $true }
function Quota-Out([string]$k) { return $null }
function Quota-Key([string]$a, [string]$s) { return "$a/$s" }
function Model-Short([string]$a, [string]$t) { return '' }
function OR-Key { return 'x' }
function Free-Allowed { return $true }
function OR-Budget { return @{ paidOk = $true; pace = 'weekly' } }
$script:live = @{
  'deepseek/deepseek-v4.1-flash' = [pscustomobject]@{ tools = $true; inPrice = 0.3; outPrice = 1.2; cachePrice = 0.03 }
  'z-ai/glm-5.3' = [pscustomobject]@{ tools = $true; inPrice = 0.6; outPrice = 2.2; cachePrice = 0 }
  'nvidia/nemotron-3-ultra-550b-a55b:free' = [pscustomobject]@{ tools = $true; inPrice = 0; outPrice = 0; cachePrice = 0 } }
function Get-ORModels { return $script:live }
$script:keyLimit = $null
function Get-ORKeyInfo { return @{ limit = $script:keyLimit } }   # T-018: only asked for a level whose budget share isn't 1
function Pick-OpenCodeModel([string]$r, [string[]]$s = @()) { return 'deepseek/deepseek-v4.1-flash' }
function Plan-UsedPercent([string]$a) { return 10.0 }
function Claude-Cap([string]$r) { return 75.0 }
function Stat-Rows { return @() }
function Git-Run([string[]]$a) { $r = Invoke-Native $script:gitExe (@('-C', $Folder) + $a) 30; if ($r.Code -ne 0) { throw "git $($a -join ' '): $($r.Err)" }; return $r.Out }

# ---------- team shapes ----------
function Role($role, $kind, $agent, $effort, [bool]$once, [bool]$judge) {
  return [pscustomobject]@{ role = $role; kind = $kind; agent = $agent; effort = $effort; once = $once; judge = $judge; caps = @{}; job = '' }
}
$script:shapes = [ordered]@{
  coding = @((Role 'planner' 'plan' 'claude' 'high' $true $false), (Role 'executor' 'build' 'claude' 'high' $false $false),
             (Role 'tester' 'check' 'claude' 'medium' $false $false), (Role 'reviewer' 'judge' 'claude' 'high' $false $true))
  marketing = @((Role 'strategist' 'plan' 'claude' 'high' $true $false), (Role 'creative' 'build' 'codex' 'high' $false $false),
                (Role 'director' 'judge' 'codex' 'high' $false $true))
}
function Use-Shape([string]$name) {
  $script:Team = $name
  $script:teamRoles = $script:shapes[$name]
  $script:judgeRole = ($script:teamRoles | Where-Object judge).role
  $script:first = @()
  $script:loopStages = @($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { [pscustomobject]@{ Role = $_.role; Agent = $_.agent } })
}

# ---------- state of one scenario ----------
$script:extraHeader = ''   # a header line added to every task file ('Quality: high' in one golden pass)
$script:forceQuality = ''  # -Quality for every scenario ('high' in one golden pass)
function Task([string]$relay = '', [string]$labels = '') {
  $head = @($script:extraHeader, $labels, $relay) | Where-Object { $_ }
  [IO.File]::WriteAllText((Join-Path $Folder '.ai\tasks\T-001.md'), "# T-001 Thing - status: planned`r`n$($head -join "`r`n")`r`n`r`n## Goal`r`nx`r`n")
}
function Set-Profile([string]$json) {
  $p = Join-Path $Folder '.ai\relay-profile.json'
  $script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue
  if ($json) { [IO.File]::WriteAllText($p, $json) } else { Remove-Item $p -ErrorAction SilentlyContinue }
}
function Reset-JobSel { $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''; explore = $null } }
function Reset-State {
  Reset-JobSel
  $script:modelByRole = [ordered]@{}
  $script:effortByRole = [ordered]@{}
  foreach ($s in $script:shapes.Values) { foreach ($r in $s) { $script:effortByRole[$r.role] = $r.effort } }
  $script:Effort = 'recommended'; $script:RunProfile = ''; $script:Quality = $script:forceQuality
  $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
  $script:overrides = [ordered]@{}; $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
  $script:currentTask = 'T-001'; $script:relayStart = $null; $script:round = 0; $script:selNoFree = $false
  $script:teamModels = $null; $script:teamQuality = @()
  $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
  $script:defaults = $null
  $script:sel = $selFixture | ConvertFrom-Json
  Remove-Item (Join-Path $script:usageDir 'explore-counter.json') -ErrorAction SilentlyContinue
  Set-Profile ''
  Task
}
$HereTerminal = ''; $goalText = 'test goal'
function Sel([string]$role) {
  $r = $script:teamRoles | Where-Object { $_.role -eq $role }
  return (Select-StageModel ([pscustomobject]@{ Role = $role; Agent = $r.agent }))
}

# ---------- the selection fixtures of the golden test ----------
$allEffort = { param($level) $m = [ordered]@{}; foreach ($s in $script:shapes.Values) { foreach ($r in $s) { $m[$r.role] = $level } }; $m }
$script:scenarios = [ordered]@{
  'plain'        = { }
  'relay-line'   = { Task 'Relay: planner=claude:sonnet, executor=claude:sonnet@high|codex:sol, tester=claude:haiku, reviewer=claude:opus@medium' }
  'relay-profile' = { Task 'Relay: profile=hard-debug' }
  'labels-logic' = { Task '' 'Labels: kind=logic, size=M, risk=medium' }
  'labels-big'   = { Task '' 'Labels: kind=ui, size=L, risk=high' }
  'labels-low'   = { Task '' 'Labels: kind=docs, size=S, risk=low' }
  'run-model'    = { $script:runModelBound = $true; $script:modelByRole = [ordered]@{ planner = 'sonnet'; executor = 'haiku'; tester = 'sonnet'; reviewer = 'sonnet'; strategist = 'sonnet'; creative = 'astra'; director = 'astra' } }
  'run-effort'   = { $script:runEffortBound = $true; $script:Effort = 'x'; $script:effortByRole = & $allEffort 'xhigh' }
  'run-effort-low' = { $script:runEffortBound = $true; $script:Effort = 'x'; $script:effortByRole = & $allEffort 'low' }
  'run-effort-none' = { $script:runEffortBound = $true; $script:Effort = 'none' }
  'run-profile'  = { $script:RunProfile = 'bulk-content' }
  'run-agents'   = { $script:runLoopBound = $true; $script:loopStages[0].Agent = 'antigravity' }
  'project'      = { Set-Profile '{ "projectType": "api-backend", "complexity": "L", "risk": "medium", "default": "full-app", "deny": { "antigravity": true } }' }
  'switch'       = { $script:overrides['executor'] = @{ chain = (Parse-Chain 'codex:sol@xhigh'); scope = 'next' }; $script:overrides['creative'] = @{ chain = (Parse-Chain 'claude:opus@xhigh'); scope = 'next' } }
  'global-defaults' = { $script:modelByRole = [ordered]@{ tester = 'haiku' }; $script:Effort = 'planner=max,strategist=max'; $script:effortByRole = [ordered]@{ planner = 'max'; strategist = 'max' } }
  'recheck'      = { $script:round = 1; $script:job.roundBase = $script:roundBase }
  'unfit-claude' = { Task 'Relay: executor=claude:sonnet@high|codex:sol@high'; $script:unfit['claude'] = $true }
}

# Every role of both shapes, in every scenario: what it resolves to (and, for a few, what the queue preview shows).
function Get-Picks {
  $out = [ordered]@{}
  foreach ($scn in $script:scenarios.Keys) {
    foreach ($shape in $script:shapes.Keys) {
      Use-Shape $shape
      Reset-State
      & $script:scenarios[$scn]
      foreach ($r in $script:teamRoles) {
        $s = Sel $r.role
        $out["$scn/$shape/$($r.role)"] = "$(Format-Cand $s) || chain $($s.chain) || $($s.source)"
      }
      if ($scn -in @('plain', 'relay-line', 'labels-logic', 'project', 'run-model')) {
        $out["$scn/$shape/queue"] = [string](Read-QueueTask 'T-001').agents
      }
      $script:unfit = @{}
    }
  }
  return $out
}

function Compare-Golden($picks, $golden, [string]$title) {
  $bad = @()
  foreach ($p in $golden.PSObject.Properties) { if ([string]$picks[$p.Name] -cne [string]$p.Value) { $bad += "$($p.Name): got $($picks[$p.Name]) / want $($p.Value)" } }
  $n = @($golden.PSObject.Properties).Count
  Check "$title ($n picks as before T-017)" "$($bad.Count) differ; $($picks.Count) picks$(if ($bad) { ': ' + ($bad[0..([math]::Min(3, $bad.Count - 1))] -join ' ;; ') })" "0 differ; $n picks"
}

try {
  # A small fix in git, for the re-check scenario.
  Set-Location $Folder; [void](Git-Run @('init', '-q')); [void](Git-Run @('config', 'user.email', 't@t')); [void](Git-Run @('config', 'user.name', 't'))
  New-Item -ItemType Directory (Join-Path $Folder 'src') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $Folder 'src\a.txt'), "one`n"); [void](Git-Run @('add', 'src')); [void](Git-Run @('commit', '-qm', 'base'))
  $script:roundBase = (Git-Run @('rev-parse', 'HEAD')).Trim()
  [IO.File]::WriteAllText((Join-Path $Folder 'src\a.txt'), "one`ntwo`n"); [void](Git-Run @('commit', '-qam', 'small fix'))

  if ($RecordGolden) {
    $picks = Get-Picks
    [IO.File]::WriteAllText($goldenFile, (($picks | ConvertTo-Json) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "Recorded $($picks.Count) picks in $goldenFile"
    return
  }

  Write-Host "`nGolden: no -Quality, no quality block" -ForegroundColor Cyan
  $golden = [IO.File]::ReadAllText($goldenFile) | ConvertFrom-Json
  Compare-Golden (Get-Picks) $golden 'no Quality anywhere'

  Write-Host "`nGolden: level 'high' changes nothing" -ForegroundColor Cyan
  $script:forceQuality = 'high'
  Compare-Golden (Get-Picks) $golden '-Quality high'
  $script:forceQuality = ''; $script:extraHeader = 'Quality: high'
  Compare-Golden (Get-Picks) $golden 'a Quality: high line in the task'
  $script:extraHeader = ''

  # ---------- helpers for the sections below ----------
  function Start-Case([string]$shape, [string]$level = '') { Use-Shape $shape; Reset-State; $script:Quality = $level }
  function One([string]$role) { return (Format-Cand (Sel $role)) }
  function All-Roles { return (@($script:teamRoles | ForEach-Object { "$($_.role)=$(One $_.role)" }) -join ' ') }
  function Block([string]$json) { $script:defaults = [pscustomobject]@{ quality = ($json | ConvertFrom-Json) } }
  function Notes([string]$role) { return (@((Sel $role).info) -join ' ;; ') }
  # The marketing shape on Claude, so every role has a ladder to step on.
  $script:shapes['marketing-claude'] = @((Role 'strategist' 'plan' 'claude' 'high' $true $false), (Role 'creative' 'build' 'claude' 'high' $false $false),
                                         (Role 'director' 'judge' 'claude' 'high' $false $true))
  # The coding shape plus the marketing one with a check role, for the check column of the table.
  $script:shapes['video'] = @((Role 'producer' 'plan' 'claude' 'high' $true $false), (Role 'cutter' 'build' 'claude' 'high' $false $false),
                              (Role 'qc' 'check' 'claude' 'medium' $false $false), (Role 'director' 'judge' 'claude' 'high' $false $true))

  Write-Host "`nThe built-in table and the merge" -ForegroundColor Cyan
  $t = Merge-Quality $null
  $row = { param($k) (@('standard', 'high', 'max') | ForEach-Object { "$($t.levels[$_][$k].chain)$($t.levels[$_][$k].effortShift)" }) -join ' ' }
  Check 'default level' $t.default 'high'
  Check 'plan row'  (& $row 'plan')  'inherit-1 inherit0 up1'
  Check 'build row' (& $row 'build') 'down0 inherit0 up1'
  Check 'check row' (& $row 'check') 'down-1 inherit0 inherit1'
  Check 'judge row' (& $row 'judge') 'inherit-1 inherit0 up1'
  Check 'refiner / stepDown / budgetShare' ((@('standard', 'high', 'max') | ForEach-Object { "$($t.levels[$_].refiner),$($t.levels[$_].stepDown),$($t.levels[$_].budgetShare)" }) -join ' ') 'never,True,0.5 auto,True,1 always,False,1.5'
  Check 'secondOpinion only max judge' "$($t.levels.standard.judge.secondOpinion)/$($t.levels.high.judge.secondOpinion)/$($t.levels.max.judge.secondOpinion)" 'False/False/True'
  $over = '{ "_help": "x", "default": "max", "levels": { "_x": 1, "max": { "build": { "effortShift": 0, "_why": "y" }, "stepDown": true } } }' | ConvertFrom-Json
  $t = Merge-Quality @($over, @{ levels = @{ max = @{ build = @{ chain = 'inherit' } } } })
  Check 'cells merge one by one (object, then hashtable)' "$($t.default) $($t.levels.max.build.chain) $($t.levels.max.build.effortShift) $($t.levels.max.stepDown)" 'max inherit 0 True'
  Check '... other cells stay' "$($t.levels.max.plan.chain)/$($t.levels.max.refiner)" 'up/always'
  Check "'_' keys are ignored" "$($t.levels.ContainsKey('_x'))/$($t.levels.max.build.ContainsKey('_why'))" 'False/False'
  Check 'null and bad values change nothing' (Merge-Quality @($null, ('{"default":"ultra"}' | ConvertFrom-Json))).default 'high'
  $lad = $script:sel.stepDown.ladders
  Check 'Step-Up' "$(Step-Up 'claude' 'sonnet' $lad),$(Step-Up 'claude' 'claude-haiku-5-5' $lad),$(Step-Up 'codex' 'terra' $lad)" 'opus,sonnet,astra'
  Check 'Step-Up at the top, off a ladder, no model' "[$(Step-Up 'claude' 'fable' $lad)][$(Step-Up 'antigravity' 'hydrogen' $lad)][$(Step-Up 'codex' '' $lad)]" '[][][]'
  Check 'Shift-Effort clamps' "$(Shift-Effort 'max' 1 ''),$(Shift-Effort 'low' -1 ''),$(Shift-Effort 'high' 1 ''),$(Shift-Effort 'high' -1 '')" 'max,low,xhigh,medium'
  Check 'Shift-Effort floor: stops there, never raises' "$(Shift-Effort 'medium' -1 'medium'),$(Shift-Effort 'high' -1 'medium'),$(Shift-Effort 'low' -1 'medium')" 'medium,medium,low'
  Check 'Shift-Effort off the ladder' "[$(Shift-Effort '' 1 '')][$(Shift-Effort 'default' 1 '')]" '[][]'

  Write-Host "`nStandard and Max per kind, both team shapes" -ForegroundColor Cyan
  Start-Case 'coding' 'standard'
  Check 'coding standard' (All-Roles) 'planner=claude:opus@medium executor=claude:haiku@high tester=claude:haiku@low reviewer=claude:opus@medium'
  Start-Case 'coding' 'max'
  Check 'coding max' (All-Roles) 'planner=claude:fable@xhigh executor=claude:opus@xhigh tester=claude:sonnet@high reviewer=claude:fable@xhigh'
  Start-Case 'marketing' 'standard'
  Check 'marketing standard (codex has no model to step)' (All-Roles) 'strategist=claude:opus@medium creative=codex@high director=codex@medium'
  Start-Case 'marketing' 'max'
  Check 'marketing max' (All-Roles) 'strategist=claude:fable@xhigh creative=codex@xhigh director=codex@xhigh'
  Check '... and the notes say why codex keeps its model' ([bool]((Notes 'creative') -match "Quality max: codex uses its own default model: no ladder step")) 'True'
  Start-Case 'marketing-claude' 'standard'
  Check 'marketing on claude, standard' (All-Roles) 'strategist=claude:opus@medium creative=claude:haiku@high director=claude:opus@medium'
  Start-Case 'marketing-claude' 'max'
  Check 'marketing on claude, max' (All-Roles) 'strategist=claude:fable@xhigh creative=claude:opus@xhigh director=claude:fable@xhigh'
  Start-Case 'video' 'standard'
  Check 'a team with its own role names: kinds decide' (All-Roles) 'producer=claude:opus@medium cutter=claude:haiku@high qc=claude:haiku@low director=claude:opus@medium'
  $s = Sel 'cutter'
  Check 'the result records the level and its source' "$($s.quality)/$($s.qualitySource)" 'standard/run'
  Check 'the pick says quality chose it' $s.source 'agent from team, model from quality, effort from team'
  Check 'the change is noted' ([bool]((@($s.info) -join ' ') -match 'Quality standard: claude sonnet -> haiku')) 'True'
  Start-Case 'coding'
  Check 'no level: high from global, no notes' "$((Sel 'executor').quality)/$((Sel 'executor').qualitySource)/[$(Notes 'executor')]" 'high/global/[]'

  Write-Host "`nA build role never below high" -ForegroundColor Cyan
  $low = @()
  foreach ($shape in @($script:shapes.Keys)) {
    foreach ($level in @('standard', 'high', 'max')) {
      Start-Case $shape $level
      foreach ($r in @($script:teamRoles | Where-Object { $_.kind -eq 'build' })) { if ((Sel $r.role).effort -notin @('high', 'xhigh', 'max')) { $low += "$shape/$level/$($r.role)" } }
    }
  }
  Check 'every shape and level' ($low -join ',') ''
  foreach ($level in @('standard', 'max')) {
    Start-Case 'coding' $level; $script:shapes.coding[1].effort = 'medium'
    Check "team effort medium, $level" ([bool]((Sel 'executor').effort -in @('high', 'xhigh'))) 'True'
    $script:shapes.coding[1].effort = 'high'
    Start-Case 'coding' $level; $script:runEffortBound = $true; $script:Effort = 'x'; $script:effortByRole = [ordered]@{ executor = 'low' }
    Check "-Effort executor=low, $level" (Sel 'executor').effort 'high'
    Start-Case 'coding' $level; $script:runEffortBound = $true; $script:Effort = 'none'
    Check "-Effort none, $level" (Sel 'executor').effort 'high'
  }
  Block '{ "levels": { "standard": { "build": { "effortShift": -1 } } } }'; $script:Quality = 'standard'
  Check 'even a level that lowers build effort' (Sel 'executor').effort 'high'

  Write-Host "`nExplicit settings beat Quality (level from -Quality max)" -ForegroundColor Cyan
  Start-Case 'coding' 'max'; $script:overrides['tester'] = @{ chain = (Parse-Chain 'claude:haiku@low'); scope = 'next' }
  Check 'relay switch' (One 'tester') 'claude:haiku@low'
  Start-Case 'coding' 'max'; Task 'Relay: tester=claude:haiku@low, reviewer=claude:sonnet@medium'
  Check "task Relay: line" "$(One 'tester') $(One 'reviewer')" 'claude:haiku@low claude:sonnet@medium'
  Check '... the other roles still follow Max' (One 'executor') 'claude:opus@xhigh'
  Start-Case 'coding' 'max'; $script:runModelBound = $true; $script:modelByRole = [ordered]@{ reviewer = 'sonnet'; executor = 'haiku' }
  Check '-Model keeps the model (effort still moves)' "$(One 'executor') $(One 'reviewer')" 'claude:haiku@xhigh claude:sonnet@xhigh'
  Check '... and says so' ([bool]((Notes 'reviewer') -match 'claude sonnet kept \(model named by a run option\)')) 'True'
  Start-Case 'coding' 'max'; $script:runEffortBound = $true; $script:Effort = 'x'; $script:effortByRole = [ordered]@{ tester = 'medium'; reviewer = 'low' }
  Check '-Effort keeps the effort (model still moves)' "$(One 'tester') $(One 'reviewer')" 'claude:sonnet@medium claude:fable@low'
  Start-Case 'coding' 'max'; $script:RunProfile = 'bulk-content'
  Check '-Profile' "$(One 'planner') $(One 'executor') $(One 'tester') $(One 'reviewer')" 'claude:sonnet@medium claude:sonnet@high claude:haiku@low claude:sonnet@medium'
  Start-Case 'coding' 'max'; Task 'Relay: profile=hard-debug'
  Check "a task's Relay: profile=" (One 'reviewer') 'claude:opus@xhigh'
  Start-Case 'coding' 'standard'; Task '' 'Labels: kind=logic, size=M, risk=medium'
  Check "the task's labels beat -Quality" (One 'reviewer') 'claude:opus@high'
  Check '... and the notes say so' ([bool]((Notes 'reviewer') -match "effort high kept \(named by the task's labels\)")) 'True'
  Start-Case 'coding'; Task 'Quality: standard' 'Labels: kind=logic, size=M, risk=medium'
  Check "the task's own Quality: line beats its labels" (One 'reviewer') 'claude:opus@medium'

  # D-055 order: a task's own Quality: line ranks ABOVE the run options, so it moves a -Model pick too.
  Start-Case 'coding'; Task 'Quality: max'; $script:runModelBound = $true; $script:modelByRole = [ordered]@{ reviewer = 'sonnet' }
  Check "the task's Quality: line ranks above -Model (D-055)" (One 'reviewer') 'claude:opus@xhigh'

  Write-Host "`nWhat lies below the level" -ForegroundColor Cyan
  $profileJson = '{ "default": "full-app" }'
  Start-Case 'coding' 'standard'; Set-Profile $profileJson
  Check '-Quality changes the project profile''s picks' (Sel 'reviewer').chain 'claude:opus@medium | codex:sol@medium'
  Start-Case 'coding'; Set-Profile $profileJson; Block '{ "default": "standard" }'
  Check 'a global level does not change the project profile' "$(One 'reviewer') $((Sel 'reviewer').qualitySource)" 'claude:opus@high global'
  Start-Case 'coding'; Set-Profile $profileJson; $script:teamQuality = @('{ "default": "standard" }' | ConvertFrom-Json)
  Check 'a team level does not change the project profile' "$(One 'reviewer') $((Sel 'reviewer').qualitySource)" 'claude:opus@high team'
  Start-Case 'coding'; Block '{ "default": "standard" }'
  Check 'a global level changes the team''s own picks' "$(One 'reviewer') $((Sel 'reviewer').qualitySource)" 'claude:opus@medium global'
  Start-Case 'coding' 'standard'; Set-Profile '{ "complexity": "L" }'
  Check 'project size raises the planner before the level shifts it' (One 'planner') 'claude:opus@high'
  Start-Case 'coding' 'max'; Set-Profile '{ "complexity": "L" }'
  Check '... Max goes one above it' (One 'planner') 'claude:fable@max'

  Write-Host "`nWhich level wins" -ForegroundColor Cyan
  function Level { $s = Sel 'reviewer'; return "$($s.quality)/$($s.qualitySource)" }
  Start-Case 'coding' 'standard'; Task 'Quality: max'
  Check 'Quality: in the task beats -Quality' "$(Level) $(One 'reviewer')" 'max/task claude:fable@xhigh'
  Start-Case 'coding' 'standard'; $script:teamQuality = @('{ "default": "max" }' | ConvertFrom-Json); Block '{ "default": "max" }'
  Check '-Quality beats the team map and the global default' (Level) 'standard/run'
  Start-Case 'coding'; $script:teamQuality = @('{ "default": "max" }' | ConvertFrom-Json); Block '{ "default": "standard" }'
  Check 'the team map beats relay-defaults quality.default' (Level) 'max/team'
  Start-Case 'coding'; Block '{ "default": "standard" }'
  Check 'relay-defaults quality.default' (Level) 'standard/global'
  Start-Case 'coding'; $script:teamQuality = @(('{ "default": "standard" }' | ConvertFrom-Json), ('{ "default": "max" }' | ConvertFrom-Json))
  Check 'the later team map wins (yours over the pack''s)' (Level) 'max/team'
  Start-Case 'coding' 'standard'; Task 'Quality: ultra'
  Check 'an unknown level in the task is ignored' (Level) 'standard/run'
  Check '... with a warning' ([bool]((Notes 'reviewer') -match "unknown level in the task's Quality: line \('ultra'")) 'True'
  Start-Case 'coding'; Task '' "## Notes`r`nQuality: max"
  Check 'a Quality: line under a heading does not count' (Level) 'high/global'
  Check 'header forms' ((@('**Quality:** max', '- Quality: `Standard`', 'Quality : HIGH') | ForEach-Object { (Read-TaskHeader "# T-001 x`n$_`n").quality }) -join ',') 'max,standard,high'

  Write-Host "`nNever past the plan, the deny list or dominated models; ladder ends" -ForegroundColor Cyan
  Start-Case 'coding' 'max'
  [IO.File]::WriteAllText((Join-Path $tmp 'subscriptions.json'), '{ "claude": { "plan": "Pro", "models": ["opus", "sonnet", "haiku"] } }')
  $script:subs = $null; $script:subsFile = ''
  Check 'off the plan: the step is not taken' (One 'reviewer') 'claude:opus@xhigh'
  Check '... and noted' ([bool]((Notes 'reviewer') -match 'claude opus stays: fable may not be picked \(claude fable is not on your Pro plan')) 'True'
  Check '... a step inside the plan is' (One 'executor') 'claude:opus@xhigh'
  Remove-Item (Join-Path $tmp 'subscriptions.json'); $script:subs = $null
  Start-Case 'coding' 'max'; $script:dominated = @($script:dominated) + 'claude-fable-5-2'
  Check 'a dominated model is not picked' (One 'reviewer') 'claude:opus@xhigh'
  Check '... and noted' ([bool]((Notes 'reviewer') -match 'outclassed')) 'True'
  $script:dominated = @(($selFixture | ConvertFrom-Json).dominated)
  Start-Case 'coding' 'max'; Task 'Relay: reviewer=claude'; Block '{ "levels": { "max": { "judge": { "chain": "codex:sol|claude:fable" } } } }'
  Check 'a level chain gives only a model to an agent named above it' (One 'reviewer') 'claude:fable@xhigh'
  Start-Case 'coding' 'max'; Block '{ "levels": { "max": { "build": { "chain": "codex:sol|claude:fable", "effortShift": 0 } } } }'
  Check 'a level with its own chain' (Sel 'executor').chain 'codex:sol@high | claude:fable@high'
  Set-Profile '{ "deny": { "codex": true } }'
  Check 'its denied agent is left out' (Sel 'executor').chain 'claude:fable@high'
  Check '... and noted' ([bool]((Notes 'executor') -match 'left out codex:sol of its chain: codex is denied')) 'True'
  Block '{ "levels": { "max": { "build": { "chain": "codex:sol", "effortShift": 0 } } } }'
  Check 'nothing of its chain allowed: unchanged' (Sel 'executor').chain 'claude:sonnet@high'
  Start-Case 'coding' 'max'; Task 'Relay: reviewer=claude'; $script:sel.agentModels.claude.reviewer = 'fable'
  Check 'top of the ladder: unchanged' (One 'reviewer') 'claude:fable@xhigh'
  Check '... noted' ([bool]((Notes 'reviewer') -match 'claude fable: no step up from here')) 'True'
  Start-Case 'coding' 'standard'; $script:sel.agentModels.claude.executor = 'haiku'
  Check 'bottom of the ladder: unchanged' (One 'executor') 'claude:haiku@high'
  Check '... noted' ([bool]((Notes 'executor') -match 'claude haiku: no step down from here')) 'True'
  Start-Case 'coding' 'standard'; $script:sel.agentModels.claude.reviewer = 'sonnet'; Block '{ "levels": { "standard": { "judge": { "chain": "down" } } } }'
  Check 'down never goes under the role''s floor' (One 'reviewer') 'claude:sonnet@medium'

  Write-Host "`nStep-down and re-checks still work on the level's picks" -ForegroundColor Cyan
  Start-Case 'coding' 'standard'; $script:round = 1; $script:job.roundBase = $script:roundBase
  Check 'standard tester in a small fix round: already at the floor' (One 'tester') 'claude:haiku@low'
  Start-Case 'coding' 'standard'; Task 'Relay: profile=content-site'; $script:round = 1; $script:job.roundBase = $script:roundBase
  Check 'a profile re-check pick from the task still wins' (One 'tester') 'claude:haiku@low'
  Start-Case 'coding' 'max'; $script:job.testerEscalate = $true
  Check 'an escalated tester is not changed' (One 'tester') 'claude:sonnet@high'

  Write-Host "`nQueue preview" -ForegroundColor Cyan
  Start-Case 'coding' 'max'
  Check 'the preview shows the level''s picks' (Read-QueueTask 'T-001').agents 'executor=claude:opus@xhigh, tester=claude:sonnet@high, reviewer=claude:fable@xhigh'
  Task 'Quality: standard'
  $q = Read-QueueTask 'T-001'
  Check 'the task''s own level in the preview' $q.agents 'executor=claude:haiku@high, tester=claude:haiku@low, reviewer=claude:opus@medium'
  Check 'a changed Quality: line counts as an edit of the task' ([bool]($q.src -match '\|q=standard')) 'True'

  Write-Host "`nTeams: team.json and relay-defaults.json teams.<name>.quality" -ForegroundColor Cyan
  Reset-State
  $packs = Join-Path $tmp 'packs'; New-Item -ItemType Directory -Path (Join-Path $packs 'none') -Force | Out-Null
  # The AI Relay Kit ships no marketing pack: where it is absent, a small stand-in that validates is written instead.
  $market = Join-Path $packs 'marketing'
  if (Test-Path (Join-Path $root 'teams\marketing\team.json')) { Copy-Item (Join-Path $root 'teams\marketing') $market -Recurse }
  else {
    New-Item -ItemType Directory -Path $market -Force | Out-Null
    $standRoles = @('strategist|plan|claude', 'creative|build|codex', 'director|judge|codex' | ForEach-Object {
        $r, $kind, $agent = $_.Split('|')
        $o = [ordered]@{ role = $r; kind = $kind; agent = $agent; effort = 'high'; job = "Do the $r part of the task file." }
        if ($kind -eq 'plan') { $o.once = $true }
        if ($kind -eq 'judge') { $o.judge = $true }
        $o
      })
    $standIn = [ordered]@{ name = 'marketing'; version = '1.0.0'; description = 'Stand-in marketing team.'; roles = $standRoles
                           useWhen = @('marketing work'); inputs = @('a brief'); outputs = @('the result'); humanGates = @('check the result') }
    [IO.File]::WriteAllText((Join-Path $market 'team.json'), (ConvertTo-Json -InputObject $standIn -Depth 5))
    foreach ($doc in @(@{ file = 'CHARTER.md'; heads = @(Get-CharterHeadings) }, @{ file = 'GUIDE.md'; heads = @(Get-GuideHeadings) })) {
      $text = "# marketing team`n`n" + (($doc.heads | ForEach-Object { "## $_`n`nStand-in.`n" }) -join "`n")
      [IO.File]::WriteAllText((Join-Path $market $doc.file), $text)
    }
  }
  $script:teamDirsOverride = @{ user = (Join-Path $packs 'none'); 'built-in' = $packs }
  $teamJson = Join-Path $packs 'marketing\team.json'
  $plain = [IO.File]::ReadAllText($teamJson)
  function Set-PackQuality([string]$q) { [IO.File]::WriteAllText($teamJson, ($plain -replace '"humanGates"', "`"quality`": $q,`r`n  `"humanGates`"")) }
  function Problems { return (@((Test-TeamPack (Join-Path $packs 'marketing')).errors) -join ' ;; ') }
  Set-PackQuality '{ "default": "max", "levels": { "max": { "judge": { "chain": "claude:fable|codex:sol", "effortShift": 1, "secondOpinion": false }, "refiner": "auto", "stepDown": true, "budgetShare": 2 } } }'
  Check 'a team.json with a quality map validates' "$(Problems)|$(@((Test-TeamPack (Join-Path $packs 'marketing')).warnings).Count)" '|0'
  $null = Get-Team 'marketing'
  Check 'Get-Team takes the pack''s map' "$(@($script:teamQuality).Count) $($script:teamQuality[0].default)" '1 max'
  $script:defaults = [pscustomobject]@{ teams = ('{ "marketing": { "quality": { "default": "standard" } } }' | ConvertFrom-Json) }
  $roles = Get-Team 'marketing'
  Check 'a relay-defaults entry with only quality keeps the pack''s roles' "$($script:teamSource) $($roles.Count)" 'built-in 3'
  Check '... and its map wins over the pack''s' "$(@($script:teamQuality).Count) $((Resolve-QualityLevel '' '' $script:teamQuality $null).level)" '2 standard'
  Check '... the catalog still lists it as the pack' (@(Get-TeamCatalog $Folder $script:defaults.teams | Where-Object { $_.name -eq 'marketing' })[0].source) 'built-in'
  $script:defaults = [pscustomobject]@{ teams = ('{ "marketing": { "roles": [ { "role": "maker", "kind": "build" }, { "role": "boss", "kind": "judge" } ], "quality": { "default": "max" } } }' | ConvertFrom-Json) }
  $roles = Get-Team 'marketing'
  Check 'relay-defaults roles + quality' "$($script:teamSource) $(($roles | ForEach-Object { $_.role }) -join ',') $($script:teamQuality[0].default) $(@($script:teamQuality).Count)" 'relay-defaults maker,boss max 1'
  Check '... listed with its roles' (@(Get-TeamCatalog $Folder $script:defaults.teams | Where-Object { $_.name -eq 'marketing' })[0].roles.Count) '2'
  $script:defaults = [pscustomobject]@{ teams = ('{ "marketing": [ { "role": "maker", "kind": "build" }, { "role": "boss", "kind": "judge" } ] }' | ConvertFrom-Json) }
  $roles = Get-Team 'marketing'
  Check 'the old list form is unchanged (no map)' "$($script:teamSource) $($roles.Count) $(@($script:teamQuality).Count)" 'relay-defaults 2 0'
  $script:defaults = $null
  Set-PackQuality '{ "default": "ultra", "levels": { "turbo": {} } }'
  Check 'an invalid level name fails with a message (default)' ([bool]((Problems) -match "marketing/team.json: quality.default: unknown level 'ultra' \(use standard, high, max\)")) 'True'
  Check '... (levels)' ([bool]((Problems) -match "quality.levels.turbo: unknown level 'turbo'")) 'True'
  Set-PackQuality '{ "levels": { "max": { "boss": {}, "build": { "chain": "banana", "effortShift": 3, "effort": "max" }, "refiner": "sometimes" } } }'
  $p = Problems
  Check 'bad cells are named' "$($p -match 'max\.boss: unknown key')/$($p -match 'build\.chain')/$($p -match 'effortShift: use -1, 0 or 1')/$($p -match 'build\.effort: unknown setting')/$($p -match 'refiner: use never')" 'True/True/True/True/True'
  $script:teamDirsOverride = $null
  # T-007: a queued task of another team resolves with that team's map, and the run's map comes back afterwards.
  Start-Case 'coding'; $script:teamQuality = @('{ "default": "max" }' | ConvertFrom-Json)
  $ctx = Save-TeamContext
  $script:teamQuality = @()
  $there = (Sel 'reviewer').quality
  Use-TeamContext $ctx
  Check 'a team context carries its quality map' "$there then $((Sel 'reviewer').quality)" 'high then max'

  Write-Host "`nTester: what actually launches, and refusals with the real Model-Short" -ForegroundColor Cyan
  & {   # a child scope: the real functions don't replace the stubs for the sections after this one
    foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
      if ($f.Name -in @('Model-Short', 'New-AgentLaunch')) { . ([scriptblock]::Create($f.Extent.Text)) }
    }
    $script:agents = @{ claude = @('claude'); codex = @('codex') }; $script:claudeSettings = 'x'
    # At high the resolver is untouched (golden), so the floor has to hold where the agent is started (D-008).
    foreach ($level in @('standard', 'high', 'max')) {
      Start-Case 'coding' $level; $script:overrides['executor'] = @{ chain = (Parse-Chain 'claude:sonnet@low'); scope = 'next' }
      $s = Sel 'executor'
      Check "relay switch executor@low, $($level): launched at high" (New-AgentLaunch $s.agent 'executor' $s.model $s.effort 'm').effort 'high'
    }
    Start-Case 'coding' 'standard'; $script:dominated = @($script:dominated) + 'claude-haiku-5-5'
    Check 'down never lands on a dominated model' (One 'executor') 'claude:sonnet@high'
    Check '... and noted' ([bool]((Notes 'executor') -match 'sonnet stays: haiku may not be picked')) 'True'
    $script:dominated = @(($selFixture | ConvertFrom-Json).dominated)
    Start-Case 'coding' 'max'; Task 'Relay: executor=codex'
    $script:sel.agentModels.codex | Add-Member -NotePropertyName executor -NotePropertyValue 'terra' -Force
    [IO.File]::WriteAllText((Join-Path $tmp 'subscriptions.json'), '{ "codex": { "plan": "Plus", "models": ["terra", "luna"] } }')
    $script:subs = $null; $script:subsFile = ''
    Check 'codex up onto a model off the plan: not taken' (One 'executor') 'codex:terra@xhigh'
    Check '... and noted' ([bool]((Notes 'executor') -match 'astra may not be picked \(codex astra is not on your Plus plan')) 'True'
    Remove-Item (Join-Path $tmp 'subscriptions.json'); $script:subs = $null
  }

  # ---------- T-018: what the level does while a relay runs ----------
  Write-Host "`nT-018 helpers" -ForegroundColor Cyan
  Check 'one level above, never above max' "$(Get-LevelAbove 'standard' 1),$(Get-LevelAbove 'high' 1),$(Get-LevelAbove 'max' 1),$(Get-LevelAbove 'standard' 5)" 'high,max,max,max'
  Check 'one level below' "$(Get-LevelBelow 'max'),$(Get-LevelBelow 'high'),[$(Get-LevelBelow 'standard')]" 'high,standard,[]'
  Check 'budget: standard halves, max x1.5' "$(Scale-Budget 3.0 0.5 $null),$(Scale-Budget 1.5 0.5 10),$(Scale-Budget 3.0 1.5 10),$(Scale-Budget 1.5 1.5 $null)" '1.5,0.75,4.5,2.25'
  Check 'budget: never above the key limit' "$(Scale-Budget 3.0 1.5 4),$(Scale-Budget 3.0 0.5 1)" '4,1'
  Check 'budget: high is unchanged, even above the limit' "$(Scale-Budget 3.0 1.0 2),$(Scale-Budget 3.0 $null 2)" '3,3'
  $t = Merge-Quality $null
  Check 'budget shares of the table' "$(Get-BudgetShare $t 'standard'),$(Get-BudgetShare $t 'high'),$(Get-BudgetShare $t 'max'),$(Get-BudgetShare (Merge-Quality @{ levels = @{ max = @{ budgetShare = 'x' } } }) 'max')" '0.5,1,1.5,1'
  $j = @{ roundFailed = $true; raise = 0 }
  Check 'a failed round raises once' "$(Step-QualityRaise $j) $($j.raise) $(Step-QualityRaise $j) $($j.raise)" 'True 1 False 1'
  Check 'F1: a bad default or level in relay-defaults is named' ((Get-BadQualityLevels ('{"default":"ultra","levels":{"turbo":{},"Max":{}}}' | ConvertFrom-Json) 'q') -join ' ;; ') 'q.default: unknown level ''ultra'' (use standard, high, max): ignored ;; q.levels.turbo: unknown level (use standard, high, max): ignored'
  Check 'F1: a bare string is named' ([bool]((Get-BadQualityLevels 'max' 'q') -match 'q must be an object')) 'True'
  Check 'F1: good and missing blocks say nothing' "$(@(Get-BadQualityLevels ('{"default":"Max"}' | ConvertFrom-Json) 'q').Count),$(@(Get-BadQualityLevels $null 'q').Count)" '0,0'
  Reset-State
  $script:defaults = [pscustomobject]@{ teams = ('{ "coding": { "quality": { "default": "ultra" } } }' | ConvertFrom-Json) }
  $warned = @(Get-Team 'coding' 3>&1 | Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object { $_.Message })
  Check 'F1: Get-Team warns about teams.<name>.quality' ([bool](($warned -join ' ') -match 'teams\.coding\.quality\.default: unknown level')) 'True'

  Write-Host "`nBudget share of the stage's level" -ForegroundColor Cyan
  $budgetJson = '{ "budget": { "runCapUsd": 2.0, "stageCapUsd": 0.2 } }'
  function Budget-Why([string]$level, [double]$spent, $limit = $null) {
    Start-Case 'coding' $level; Set-Profile $budgetJson; $script:keyLimit = $limit
    $null = Sel 'tester'
    $script:spend.openrouter = $spent
    return [string](OR-BudgetReason 'deepseek/deepseek-v4.1-flash' 'tester')
  }
  Check 'standard halves the run cap' ([bool]((Budget-Why 'standard' 1.0) -match 'budget \(\$1\) is spent')) 'True'
  Check 'high: the run cap as set' ([bool]((Budget-Why 'high' 1.9) -notmatch 'is spent')) 'True'
  Check 'max: x1.5' ([bool]((Budget-Why 'max' 3.0) -match 'budget \(\$3\) is spent')) 'True'
  Check 'max: never above the key limit' ([bool]((Budget-Why 'max' 2.5 2.5) -match 'budget \(\$2\.5\) is spent')) 'True'
  Check 'standard halves the stage cap' ([bool]((Budget-Why 'standard' 0) -match 'over the stage cap \(\$0\.1\)')) 'True'
  Check 'high: the stage cap holds the same stage' (Budget-Why 'high' 0) ''
  $script:keyLimit = $null; Reset-State

  Write-Host "`nStep-down in fix rounds, by level" -ForegroundColor Cyan
  function Fix-Case([string]$level) { Start-Case 'coding' $level; $script:round = 1; $script:job.roundBase = $script:roundBase }
  Fix-Case 'high'
  Check 'high: as today (tester and reviewer step down)' "$(One 'tester') $(One 'reviewer')" 'claude:haiku@medium claude:sonnet@high'
  Fix-Case 'standard'
  Check 'standard: as today for a pick the level did not move' (One 'reviewer') 'claude:sonnet@medium'
  Fix-Case 'max'
  Check 'max: no step-down' "$(One 'tester') $(One 'reviewer')" 'claude:sonnet@high claude:fable@xhigh'
  Check '... and says why' ([bool]((Notes 'reviewer') -match 'no step-down after a small fix \(1 changed lines\): Quality max')) 'True'
  Fix-Case 'max'; Set-Profile '{ "default": "r", "profiles": { "r": { "reviewer.recheck": "claude:haiku@low" } } }'
  Check "max: a project profile's re-check chain does not step down either" (One 'reviewer') 'claude:fable@xhigh'
  Fix-Case 'max'; Task 'Relay: reviewer.recheck=claude:sonnet@low'
  Check "max: a task's own re-check chain still applies" (One 'reviewer') 'claude:sonnet@low'
  Fix-Case 'standard'; Task 'Relay: tester=codex'; $script:sel.agentModels.codex | Add-Member -NotePropertyName tester -NotePropertyValue 'sol' -Force
  Check "F2: the level's 'down' is the stage's one step" (One 'tester') 'codex:astra@low'
  Fix-Case 'high'; Task 'Relay: tester=codex'; $script:sel.agentModels.codex | Add-Member -NotePropertyName tester -NotePropertyValue 'sol' -Force
  Check '... at high the re-check step is still taken' (One 'tester') 'codex:astra@medium'

  Write-Host "`nPlan-aware: Max without headroom runs that stage at High" -ForegroundColor Cyan
  $maxCodex = '{ "levels": { "max": { "build": { "chain": "codex:sol|claude:fable", "effortShift": 0 } } } }'
  Start-Case 'coding' 'max'; Block $maxCodex; $script:unfit['codex'] = $true
  $s = Sel 'executor'
  Check 'the stage runs at high' "$($s.quality) $(Format-Cand $s)" 'high claude:sonnet@high'
  Check '... never silently: the note says why' ([bool]($s.qualityNote -match 'Quality max -> high for this stage only: codex:sol@high has no headroom \(codex is at 99 % of its 5-hour limit\); claude:sonnet@high fits')) 'True'
  $script:unfit = @{}
  $s = Sel 'executor'
  Check '... the next stage starts at max again' "$($s.quality) $(Format-Cand $s) [$($s.qualityNote)]" 'max codex:sol@high []'
  Start-Case 'coding' 'max'; Block $maxCodex; $script:unfit['codex'] = $true; $script:unfit['claude'] = $true
  $s = Sel 'executor'
  Check "high's first pick has no headroom either: stays max, no note" "$($s.quality) [$($s.qualityNote)]" 'max []'
  $script:unfit = @{}; Start-Case 'coding' 'high'; $script:unfit['claude'] = $true; Task 'Relay: executor=claude:sonnet|codex:sol'
  $s = Sel 'executor'
  Check 'high never drops to standard: the chain takes over as today' "$($s.quality) $($s.agent) [$($s.qualityNote)]" 'high codex []'
  $script:unfit = @{}

  # Tester (T-018): a level chain with one member, and a budget that Max's larger share can't be the cure for.
  Start-Case 'coding' 'max'; Block '{ "levels": { "max": { "build": { "chain": "codex:sol", "effortShift": 0 } } } }'; $script:unfit['codex'] = $true
  $s = Sel 'executor'
  Check 'a one-member max chain without headroom also drops to high' "$($s.quality) $(Format-Cand $s) $($s.fits) $([bool]$s.qualityNote)" 'high claude:sonnet@high True True'
  $script:unfit = @{}; Start-Case 'coding' 'max'; Task 'Relay: tester=opencode:glm'; $script:spend.openrouter = 4.6
  $s = Sel 'tester'
  Check 'budget spent even at x1.5: no downgrade to a smaller cap, no note' "$($s.quality) $($s.fits) [$($s.qualityNote)]" 'max False []'
  $script:spend.openrouter = 0.0

  Write-Host "`nEscalation after a failed round" -ForegroundColor Cyan
  function Raised([string]$level, [int]$by) { Start-Case 'coding' $level; $script:round = 1; $script:job.raise = $by }
  Raised '' 1
  $s = Sel 'executor'
  Check 'default high: build runs at max' "$($s.quality)/$($s.qualitySource) $(Format-Cand $s)" 'max/escalation claude:opus@xhigh'
  Check '... and says so' ([bool]($s.qualityNote -match 'Quality raised from high to max')) 'True'
  Check '... the judge too' (One 'reviewer') 'claude:fable@xhigh'
  Check '... the check role keeps its level' "$((Sel 'tester').quality) $((Sel 'tester').qualitySource)" 'high global'
  Raised 'standard' 1
  Check 'standard: one failure = high' "$(All-Roles)" 'planner=claude:opus@medium executor=claude:sonnet@high tester=claude:haiku@low reviewer=claude:opus@high'
  Raised 'standard' 2
  Check '... a second = max' "$(One 'executor') $(One 'reviewer')" 'claude:opus@xhigh claude:fable@xhigh'
  Raised 'standard' 7
  Check '... never above max' "$((Sel 'executor').quality) $(One 'executor')" 'max claude:opus@xhigh'
  Raised '' 1; Task '' 'Labels: kind=logic, size=M, risk=medium'
  Check "labelled picks are raised too (unraised: codex:sol@high, claude:opus@high)" "$(One 'executor') $(One 'reviewer')" 'codex:sol@xhigh claude:fable@xhigh'
  Raised '' 1; $script:overrides['reviewer'] = @{ chain = (Parse-Chain 'claude:sonnet@low'); scope = 'run' }
  Check 'relay switch wins over the raise' (One 'reviewer') 'claude:sonnet@low'
  Raised '' 1; Task 'Relay: reviewer=claude:sonnet@low'
  Check "a task's Relay: line wins" (One 'reviewer') 'claude:sonnet@low'
  Raised '' 1; $script:runModelBound = $true; $script:modelByRole = [ordered]@{ reviewer = 'sonnet' }
  Check '-Model wins' ([bool]((One 'reviewer') -like 'claude:sonnet@*')) 'True'
  Raised '' 1; $script:runEffortBound = $true; $script:Effort = 'x'; $script:effortByRole = [ordered]@{ reviewer = 'low' }
  Check '-Effort wins' (One 'reviewer') 'claude:fable@low'
  Raised '' 1; Task 'Quality: high'; $script:runModelBound = $true; $script:modelByRole = [ordered]@{ reviewer = 'sonnet' }
  Check "-Model wins over a raise on a task with a Quality: line too" ([bool]((One 'reviewer') -like 'claude:sonnet@*')) 'True'
  Raised '' 1; $script:job.testerEscalate = $true; $script:job.missedModels = @('claude:sonnet')
  Check 'the escalate.tester rule stays as it is' "$((Sel 'tester').quality) $(One 'tester')" 'high claude:sonnet@high'

  Write-Host "`nT-030: quality.escalate" -ForegroundColor Cyan
  function QJson([string]$json) { return ($json | ConvertFrom-Json) }
  $vals = @('{}', '{"escalate":true}', '{"escalate":false}', '{"escalate":"no"}', '{"escalate":"false"}', '{"escalate":0}')
  Check 'on unless exactly false (missing, true, false, "no", "false", 0)' (@($vals | ForEach-Object { Get-QualityEscalate (QJson $_) }) -join ',') 'True,True,False,True,True,True'
  Check 'no quality block at all: on' (Get-QualityEscalate $null) 'True'
  Check 'the merge keeps the key; built in it is on' "$((Merge-Quality $null).escalate) $((Merge-Quality @((QJson '{"escalate":false}'))).escalate)" 'True False'
  $j = @{ roundFailed = $true; raise = 0 }
  Check 'off: nothing is raised and the failure is used up' "$(Step-QualityRaise $j $false) $($j.raise) $($j.roundFailed)" 'False 0 False'
  Check 'a non-boolean value is warned about' (@('{"escalate":"no"}', '{"escalate":0}' | ForEach-Object { Get-BadQualityLevels (QJson $_) 'q' }) -join ' ;; ') 'q.escalate: use true or false: ignored, so a failed round still raises the level ;; q.escalate: use true or false: ignored, so a failed round still raises the level'
  Check '... true, false and missing are not' "$(@($vals[0..2] | ForEach-Object { Get-BadQualityLevels (QJson $_) 'q' }).Count)" '0'
  Check "... nor in a team's map, which gets the 'ignored' warning instead" "$(@(Get-BadQualityLevels (QJson '{"escalate":"no"}') 'q' $false).Count)" '0'
  function Warnings([scriptblock]$do) { return @(& $do 3>&1 | Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object { $_.Message }) }
  $script:escalateWarned = @{}
  $w = Warnings { Warn-EscalateElsewhere (QJson '{"escalate":false}') '.ai/relay-profile.json quality'; Warn-EscalateElsewhere (QJson '{"escalate":false}') '.ai/relay-profile.json quality' }
  Check "a project's quality.escalate: one warning" "$($w.Count) $([bool](($w -join ' ') -match '^\.ai/relay-profile\.json quality\.escalate is ignored'))" '1 True'
  Check '... none without the key' "$(@(Warnings { Warn-EscalateElsewhere (QJson '{"default":"max"}') 'x'; Warn-EscalateElsewhere $null 'y' }).Count)" '0'
  Reset-State; $script:escalateWarned = @{}
  $script:defaults = [pscustomobject]@{ teams = (QJson '{ "coding": { "quality": { "escalate": false } } }') }
  $w = Warnings { $null = Get-Team 'coding'; $null = Get-Team 'coding' }
  Check 'teams.<name>.quality.escalate: one warning' "$($w.Count) $([bool](($w -join ' ') -match 'teams\.coding\.quality\.escalate is ignored'))" '1 True'
  Check '... and it is not read' "$(Get-QualityEscalate (Default-Of 'quality' $null))" 'True'
  $script:escalateWarned = @{}; $script:defaults = $null
  $script:teamDirsOverride = @{ user = (Join-Path $packs 'none'); 'built-in' = $packs }
  Set-PackQuality '{ "escalate": false }'
  $w = Warnings { $null = Get-Team 'marketing'; $null = Get-Team 'marketing' }
  Check "a team pack's quality.escalate: one warning, and not read" "$($w.Count) $([bool](($w -join ' ') -match 'team\.json quality\.escalate is ignored')) $(Get-QualityEscalate (Default-Of 'quality' $null))" '1 True True'
  $v = Test-TeamPack (Join-Path $packs 'marketing')
  Check "... 'relay team validate' warns, no error" "$(@($v.errors).Count) $([bool]((@($v.warnings) -join ' ') -match 'quality\.escalate: ignored'))" '0 True'
  $script:teamDirsOverride = $null

  Reset-State
  $off = '{ "escalate": false }'
  Fix-Case 'high'; Block $off; $j = $script:job; $j.roundFailed = $true; $j.raise = 0
  $null = Step-QualityRaise $j (Get-QualityEscalate (Default-Of 'quality' $null))
  Check 'off: build and judge keep level and step-down in a fix round' "$((Sel 'executor').quality) $((Sel 'reviewer').qualitySource) $(One 'tester') $(One 'reviewer')" 'high run claude:haiku@medium claude:sonnet@high'

  Write-Host "`nrelay quality: what it may change" -ForegroundColor Cyan
  Start-Case 'coding'; Task '' 'Labels: kind=logic, size=M, risk=medium'; $script:qualityRun = 'max'
  Check "a live level moves labelled picks" "$(One 'executor') $(One 'reviewer')" 'codex:sol@xhigh claude:fable@xhigh'
  Start-Case 'coding'; Task 'Quality: standard'; $script:qualityRun = 'max'
  Check "... beats the task's Quality: line" "$((Sel 'reviewer').quality)/$((Sel 'reviewer').qualitySource)" 'max/switch'
  Start-Case 'coding'; $script:qualityRun = 'max'; $script:runModelBound = $true; $script:modelByRole = [ordered]@{ reviewer = 'sonnet' }
  Check '... but -Model still wins' (One 'reviewer') 'claude:sonnet@xhigh'
  Start-Case 'coding'; $script:qualityRun = 'max'; Task 'Relay: reviewer=claude:sonnet@low'
  Check "... and a task's Relay: line" (One 'reviewer') 'claude:sonnet@low'
  Start-Case 'coding'; $script:qualityRun = 'max'; $script:overrides['reviewer'] = @{ chain = (Parse-Chain 'claude:haiku@low'); scope = 'run' }
  Check '... and relay switch' (One 'reviewer') 'claude:haiku@low'
  $script:qualityRun = ''

  Write-Host "`nrelay quality: the switch file" -ForegroundColor Cyan
  $rp = Join-Path $tmp 'sw'; New-Item -ItemType Directory (Join-Path $rp '.ai\relay') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $rp '.ai\relay\status.json'), '{"state":"running"}')
  $swf = Join-Path $rp '.ai\relay\SWITCH.json'
  function Relay-Cli([string[]]$more) {
    return (Invoke-Native (Get-Command powershell).Source (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'ai-relay.ps1'), '-Folder', $rp) + $more) 120)
  }
  $r = Relay-Cli @('-SwitchQuality', 'ultra')
  Check 'a bad level: error, nothing written' "$($r.Code) $([bool]($r.Out -match "Bad Quality 'ultra': use standard, high or max")) $(Test-Path $swf)" '1 True False'
  $r = Relay-Cli @('-SwitchQuality', 'Max')
  $sw = Read-SwitchFile $swf
  Check 'relay quality max writes the switch file (next stage)' "$($r.Code) $($sw.quality) $($sw.qualityScope) $($sw.roles.Count)" '0 max next 0'
  $r = Relay-Cli @('-Switch', 'tester=claude:haiku', '-SwitchScope', 'run')
  $sw = Read-SwitchFile $swf
  Check 'a role switch before the relay read it keeps the level' "$($r.Code) $($sw.quality) $($sw.qualityScope) $($sw.scope) $(@($sw.roles.Keys) -join ',')" '0 max next run tester'
  $r = Relay-Cli @('-SwitchQuality', 'standard', '-SwitchScope', 'run')
  $sw = Read-SwitchFile $swf
  Check '... and a new level keeps the role switch' "$($sw.quality) $($sw.qualityScope) $($sw.scope) $(@($sw.roles.Keys) -join ',')" 'standard run run tester'
  $null = Relay-Cli @('-Switch', 'clear'); $sw = Read-SwitchFile $swf
  Check 'relay switch clear drops both' "$($sw.clear) [$($sw.quality)] $($sw.roles.Count)" 'True [] 0'
  $null = Relay-Cli @('-SwitchQuality', 'max'); $sw = Read-SwitchFile $swf
  Check 'a level after an unread clear keeps the clear' "$($sw.clear) $($sw.quality)" 'True max'
  Remove-Item $swf
  # Tester (T-018): the error paths, and a paused relay.
  $r = Relay-Cli @('-SwitchQuality', '""')
  Check 'an empty level: error, nothing written' "$($r.Code -ne 0) $(Test-Path $swf)" 'True False'
  [IO.File]::WriteAllText((Join-Path $rp '.ai\relay\status.json'), '{"state":"finished"}')
  $r = Relay-Cli @('-SwitchQuality', 'max')
  Check 'a finished relay: error, nothing written' "$($r.Code) $([bool]($r.Out -match "isn't running")) $(Test-Path $swf)" '1 True False'
  [IO.File]::WriteAllText((Join-Path $rp '.ai\relay\status.json'), '{"state":"paused"}')
  $r = Relay-Cli @('-SwitchQuality', 'standard', '-SwitchScope', 'run')
  $sw = Read-SwitchFile $swf
  Check 'a paused relay takes it' "$($r.Code) $($sw.quality) $($sw.qualityScope)" '0 standard run'
  Remove-Item $swf
  $cmd = [IO.File]::ReadAllText((Join-Path $root 'bin\relay.cmd'))
  Check 'relay.cmd has the quality verb' ([bool]($cmd -match 'if /i "%~1"=="quality" goto :quality' -and $cmd -match '-SwitchQuality "%~2"')) 'True'
  # T-025: relay.cmd itself. Under a fake home a stub ai-relay.ps1 records what it is given, and the current folder is
  # an empty scratch one, so no relay can be reached. The fake home needs AppData\Local, or PowerShell caches into it.
  $fh = Join-Path $tmp 'cmd-home'; $cw = Join-Path $tmp 'cmd-cwd'
  foreach ($d in @((Join-Path $fh '.agents\protocol'), (Join-Path $fh 'AppData\Local'), $cw)) { New-Item -ItemType Directory $d -Force | Out-Null }
  $seen = Join-Path $fh '.agents\protocol\args.txt'
  [IO.File]::WriteAllText((Join-Path $fh '.agents\protocol\ai-relay.ps1'), '[IO.File]::WriteAllText((Join-Path $PSScriptRoot ''args.txt''), ($args -join ''|''))')
  function Relay-Cmd([string[]]$words) {
    Remove-Item $seen -ErrorAction SilentlyContinue
    $oldHome = $env:USERPROFILE
    Push-Location $cw
    try { $env:USERPROFILE = $fh; $out = (& (Join-Path $root 'bin\relay.cmd') @words) -join "`n"; $code = $LASTEXITCODE }
    finally { $env:USERPROFILE = $oldHome; Pop-Location }
    return @{ code = $code; out = $out.Trim(); given = $(if (Test-Path $seen) { [IO.File]::ReadAllText($seen) } else { '(not called)' }) }
  }
  $usage = 'Use: relay quality standard|high|max [-SwitchScope run]'
  $r = Relay-Cmd @('quality', '-SwitchScope', 'run')
  Check 'relay quality -SwitchScope run: the usage line, exit 1' "$($r.code) $($r.out) $($r.given)" "1 $usage (not called)"
  $r = Relay-Cmd @('quality')
  Check 'relay quality: the usage line, exit 1' "$($r.code) $($r.out) $($r.given)" "1 $usage (not called)"
  $r = Relay-Cmd @('quality', 'max', '-SwitchScope', 'run')
  Check 'relay quality max -SwitchScope run reaches ai-relay.ps1' "$($r.code) $($r.given)" '0 -SwitchQuality|max|-SwitchScope|run'
  $r = Relay-Cmd @('quality', 'high')
  Check 'relay quality high reaches ai-relay.ps1' "$($r.code) $($r.given)" '0 -SwitchQuality|high'
  $r = Relay-Cmd @('quality', '-Folder', $cw)
  Check 'relay quality -Folder, no level: the usage line, exit 1' "$($r.code) $($r.out) $($r.given)" "1 $usage (not called)"
  $spaced = Join-Path $tmp 'a b'
  $r = Relay-Cmd @('quality', 'high', '-Folder', $spaced, '-SwitchScope', 'run')
  Check 'relay quality passes a folder with a space through' "$($r.code) $($r.given)" "0 -SwitchQuality|high|-Folder|$spaced|-SwitchScope|run"

  # T-026: 'relay switch' and 'relay explain' typed in PowerShell, where cmd cuts words at '=' and ','. Each line goes
  # to relay.cmd as typed: PowerShell passes a word without spaces on unquoted.
  $usage = 'Use: relay switch role=agent[:model][@effort][,role=...] [-SwitchScope run]   or   relay switch clear'
  foreach ($w in @(@('switch'), @('switch', '-SwitchScope', 'run'), @('switch', '-x'), @('switch', '-Folder', $cw))) {
    $r = Relay-Cmd $w
    Check "relay $($w -join ' '): the usage line, exit 1, no engine" "$($r.code) $($r.out) $($r.given)" "1 $usage (not called)"
  }
  foreach ($c in @(
    @(@('switch', 'executor=claude:sonnet@high'), '-Switch|executor;claude:sonnet@high'),
    @(@('switch', 'executor=claude:sonnet@high,tester=haiku', '-SwitchScope', 'run'), '-Switch|executor;claude:sonnet@high;tester;haiku|-SwitchScope|run'),
    @(@('switch', 'executor=claude:sonnet@high', 'tester=haiku'), '-Switch|executor;claude:sonnet@high;tester;haiku'),
    @(@('switch', 'executor=claude:sonnet', '-SwitchScope', 'run', '-Folder', $spaced, '-Team', 'video'), "-Switch|executor;claude:sonnet|-SwitchScope|run|-Folder|$spaced|-Team|video"),
    @(@('switch', 'clear'), '-Switch|clear'),
    @(@('switch', 'clear', '-Folder', $spaced), "-Switch|clear|-Folder|$spaced"),
    @(@('explain'), '-Explain'),
    @(@('explain', 'T-001'), '-Explain|-Tasks|T-001'),
    @(@('explain', 'T-001,T-002'), '-Explain|-Tasks|T-001,T-002'),
    @(@('explain', 'T-001', 'T-002'), '-Explain|-Tasks|T-001,T-002'),
    @(@('explain', 'T-001,T-002', '-Quality', 'max', '-Folder', $spaced), "-Explain|-Tasks|T-001,T-002|-Quality|max|-Folder|$spaced"),
    @(@('explain', '-Tasks', 'T-001,T-002'), '-Explain|-Tasks|T-001,T-002'),
    @(@('explain', '-Tasks'), '-Explain|-Tasks'),
    @(@('explain', '-Team', 'video'), '-Explain|-Team|video'),
    @(@('explain', '-Folder', $spaced, '-Quality', 'high'), "-Explain|-Folder|$spaced|-Quality|high"),
    @(@('overnight', '-Until', '08:00', '-MaxCycles', '3'), '-MakeOvernight|-Until|08:00|-MaxCycles|3'),
    @(@('cleanup', '-Folder', $spaced), "-Cleanup|-Folder|$spaced"),
    @(@('team', 'install', 'video'), '-TeamCmd|install|-TeamArg|video'),
    @(@('-Tasks', 'T-001,T-002', '-Goal', 'x, y=z'), '-Tasks|T-001,T-002|-Goal|x, y=z')
  )) {
    $r = Relay-Cmd $c[0]
    Check "relay $($c[0] -join ' ') -> engine" "$($r.code) $($r.given)" "0 $($c[1])"
  }
  # The real engine behind relay.cmd (a second fake home forwards to it): typed in PowerShell and quoted in cmd write
  # the same switch request; a role without a spec writes nothing.
  $rh = Join-Path $tmp 'real-home'
  foreach ($d in @((Join-Path $rh '.agents\protocol'), (Join-Path $rh 'AppData\Local'))) { New-Item -ItemType Directory $d -Force | Out-Null }
  [IO.File]::WriteAllText((Join-Path $rh '.agents\protocol\ai-relay.ps1'), "& '$((Join-Path $root 'ai-relay.ps1').Replace("'", "''"))' @args`r`nexit `$LASTEXITCODE`r`n")
  [IO.File]::WriteAllText((Join-Path $rp '.ai\relay\status.json'), '{"state":"running"}')
  function Switch-Asked([string]$how, [string[]]$words) {
    Remove-Item $swf -ErrorAction SilentlyContinue
    $oldHome = $env:USERPROFILE
    Push-Location $cw
    try {
      $env:USERPROFILE = $rh
      if ($how -eq 'ps') { $null = & (Join-Path $root 'bin\relay.cmd') @words }
      else {   # the words are the command line as typed in cmd, quotes included
        $bat = Join-Path $cw 'typed.cmd'
        [IO.File]::WriteAllText($bat, "@echo off`r`ncall `"$(Join-Path $root 'bin\relay.cmd')`" $($words -join ' ')`r`nexit /b %errorlevel%`r`n")
        $null = & $bat
      }
      $code = $LASTEXITCODE
    } finally { $env:USERPROFILE = $oldHome; Pop-Location }
    if (-not (Test-Path $swf)) { return "$code (no file)" }
    $o = [IO.File]::ReadAllText($swf) | ConvertFrom-Json
    return "$code $($o.scope) " + (@($o.roles.PSObject.Properties | Where-Object { $_ } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ') + $(if ($o.clear) { ' clear' })
  }
  $q = "`"$rp`""
  $asked = Switch-Asked 'ps' @('switch', 'executor=claude:sonnet@high', '-Folder', $rp)
  Check 'typed in PowerShell: relay switch executor=claude:sonnet@high' $asked '0 next executor=claude:sonnet@high'
  Check '... the same as the quoted form in cmd' (Switch-Asked 'cmd' @('switch', '"executor=claude:sonnet@high"', '-Folder', $q)) $asked
  $asked = Switch-Asked 'ps' @('switch', 'executor=claude:sonnet@high,tester=haiku', '-SwitchScope', 'run', '-Folder', $rp)
  Check 'typed in PowerShell: two roles for the run' $asked '0 run executor=claude:sonnet@high tester=haiku'
  Check '... the same as the quoted form in cmd' (Switch-Asked 'cmd' @('switch', '"executor=claude:sonnet@high,tester=haiku"', '-SwitchScope', 'run', '-Folder', $q)) $asked
  Check 'a quoted chain from cmd keeps its |' (Switch-Asked 'cmd' @('switch', '"tester=claude:haiku|claude:sonnet"', '-Folder', $q)) '0 next tester=claude:haiku|claude:sonnet'
  Check 'relay switch clear' (Switch-Asked 'ps' @('switch', 'clear', '-Folder', $rp)) '0 next  clear'
  Check 'a role without a spec: error, nothing written' (Switch-Asked 'ps' @('switch', 'executor', '-Folder', $rp)) '1 (no file)'
  Check 'a role followed by role=spec: error, nothing written' (Switch-Asked 'ps' @('switch', 'executor', 'tester=haiku', '-Folder', $rp)) '1 (no file)'
  Remove-Item $swf -ErrorAction SilentlyContinue
  Remove-Item (Join-Path $Folder '.ai\relay') -Recurse -Force -ErrorAction SilentlyContinue

  Write-Host "`nThe real fix loop (Herdr, agents and quota stubbed): status.json, escalation, switches, refiner" -ForegroundColor Cyan
  & {   # a child scope: every function of the relay, then stubs for what would start or ask something
    foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent -isnot [Management.Automation.Language.FunctionMemberAst] }, $true)) {
      if ($f.Name -notin @('Agent-Fits', 'Plan-5h', 'Agent-Installed', 'Quota-Out', 'Quota-Key', 'Model-Short', 'OR-Key', 'Free-Allowed', 'OR-Budget',
                           'Get-ORModels', 'Get-ORKeyInfo', 'Pick-OpenCodeModel', 'Plan-UsedPercent', 'Claude-Cap', 'Stat-Rows')) { . ([scriptblock]::Create($f.Extent.Text)) }
    }
    function Refresh-PlanData { }
    function Get-Porcelain { return @() }
    function Plan-Stage($st, [string]$model, [string]$lvl) { return @{ agent = [string]$st.Agent; model = $model; effort = $lvl; notes = @(); info = @() } }
    function New-AgentLaunch($agent, $role, $modelName, $lvl, $msg, $stage) { return @{ argv = @($agent); taskArgs = @(); session = ''; model = $modelName; effort = $lvl } }
    function Notify-User { }
    function Get-PlanUsage { return @{} }
    function Get-Outlook { return $null }
    function Stage-Usage($h) { return $null }
    function Write-StageStats($e) { }
    function Write-TaskOutcome($id) { }
    function Mark-TabDone { }
    function End-DoneAgent { return '' }
    function Stop-StageLeftovers { return @() }
    function Close-StageTab { }
    # A stage "runs" by writing its marker at once; $script:marks says what its second line is, by role and round.
    function New-RelayStageTab($space, $tabName, $tabArgs) {
      $null = $tabName -match '^(\d+) (\S+) - '
      $n = $Matches[1]; $role = $Matches[2]
      $key = "$role/$($script:round)"
      if ($tabName -like '*(second opinion)') { $key = "$key/2" }
      $second = [string]$script:marks[$key]
      $script:tabNames += $tabName
      if ($second -ne 'NOMARK') { [IO.File]::WriteAllText((Join-Path $relayDir "stage-$n.done"), "claude-cli/test`n$second`n") }
      if ($script:during["$role/$($script:round)"]) { & $script:during["$role/$($script:round)"] }
      return [pscustomobject]@{ terminal = "t$n" }
    }
    $relayDir = Join-Path $Folder '.ai\relay'; $switchFile = Join-Path $relayDir 'SWITCH.json'
    $stopFile = Join-Path $relayDir 'STOP'; $pauseFile = Join-Path $relayDir 'PAUSE'; $overnightFile = Join-Path $relayDir 'OVERNIGHT'
    $Team = 'coding'; $name = 'proj'; $Overnight = $false; $AskEachRound = $false; $NoRulesCheck = $false; $TimeoutMin = 60
    function Start-Loop([string]$level = '', [int]$rounds = 2) {
      Start-Case 'coding' $level
      Remove-Item $relayDir -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory $relayDir -Force | Out-Null
      $script:jobOf = @{}; $script:n = 0; $script:relayStart = Get-Date; $script:history = New-Object System.Collections.ArrayList
      $script:queueList = New-Object System.Collections.ArrayList; $script:qualityRun = ''; $script:qualityNext = ''
      $script:marks = @{}; $script:during = @{}; $script:loopRounds = $rounds; $script:usageAt = Get-Date; $script:tabNames = @()
    }
    function Run-Loop {
      $stages = @($script:loopStages | Where-Object { $_.Role -ne 'planner' })
      $MaxRounds = $script:loopRounds
      return (Run-Job $stages $stages '' '' 6>&1 | Out-String)
    }
    function Row([int]$round) { return (@($script:history | Where-Object { $_.round -eq $round -and $_.role -ne 'refiner' } | ForEach-Object { "$($_.role)=$($_.quality):$($_.model)" }) -join ' ') }
    function Status { return ([IO.File]::ReadAllText((Join-Path $relayDir 'status.json')) | ConvertFrom-Json) }

    Start-Loop
    $script:marks = @{ 'reviewer/0' = 'CHANGES_REQUESTED'; 'tester/0' = 'PASS'; 'tester/1' = 'PASS'; 'reviewer/1' = 'CHANGES_REQUESTED'; 'tester/2' = 'PASS'; 'reviewer/2' = 'APPROVED' }
    $out = Run-Loop
    Check 'first pass at high' (Row 0) 'executor=high:sonnet tester=high:sonnet reviewer=high:opus'
    Check 'after CHANGES_REQUESTED build and judge run one level higher' ([bool]((Row 1) -match '^executor=max:opus tester=high:\S+ reviewer=max:fable$')) 'True'
    Check 'a second failure never goes above max' ([bool]((Row 2) -match '^executor=max:opus tester=high:\S+ reviewer=max:fable$')) 'True'
    Check '... the log says it' ([bool]($out -match 'quality: the last round failed' -and $out -match 'quality: Quality raised from high to max')) 'True'
    $st = Status
    Check 'status.json: run quality' $st.quality 'high'
    Check 'status.json: every stage has quality and qualitySource' (@($st.stages | Where-Object { -not $_.quality -or -not $_.qualitySource }).Count) '0'
    Check 'status.json: qualityNote only where something changed' "$(@($st.stages | Where-Object { $_.PSObject.Properties['qualityNote'] }).Count) $($st.stages[3].qualitySource)" '4 escalation'

    Start-Loop 'standard'
    $script:marks = @{ 'tester/0' = 'FAIL'; 'tester/1' = 'PASS'; 'tester/2' = 'PASS' }   # the judge asks for neither: only the check FAIL counts
    $null = Run-Loop
    Check 'after a check FAIL the next round runs one level higher' ([bool]((Row 1) -match '^executor=high:sonnet tester=standard:haiku reviewer=high:opus$')) 'True'
    Check '... a pass never lowers it, and does not raise it again' ([bool]((Row 2) -match '^executor=high:sonnet tester=standard:haiku reviewer=high:opus$')) 'True'
    Check 'status.json: the run quality is the run option' (Status).quality 'standard'
    Start-Loop 'standard'
    $script:marks = @{ 'tester/0' = 'FAIL'; 'reviewer/0' = 'CHANGES_REQUESTED'; 'tester/1' = 'FAIL' }
    $null = Run-Loop
    Check 'FAIL and CHANGES_REQUESTED in one round raise once, the next failed round again' "$((Row 1) -split ' ' | Select-Object -First 1) $((Row 2) -split ' ' | Select-Object -First 1)" 'executor=high:sonnet executor=max:opus'

    Start-Loop '' 0
    $script:during['executor/0'] = { $null = Relay-Cli-Write 'max' 'next' }
    function Relay-Cli-Write($level, $scope) {
      [IO.File]::WriteAllText($switchFile, ((Add-PendingSwitch $switchFile ([ordered]@{ scope = $scope; quality = $level; qualityScope = $scope })) | ConvertTo-Json -Compress))
    }
    $null = Run-Loop
    Check "relay quality max changes the next stage's level only" (@($script:history | ForEach-Object { "$($_.role)=$($_.quality)/$($_.qualitySource)" }) -join ' ') 'executor=high/global tester=max/switch reviewer=high/global'
    Check '... and the switch file is used up' (Test-Path $switchFile) 'False'
    Start-Loop '' 0
    $script:during['executor/0'] = { $null = Relay-Cli-Write 'max' 'run' }
    $null = Run-Loop
    Check '-SwitchScope run keeps it for the rest of the run' "$(@($script:history | ForEach-Object { $_.quality }) -join ',') $((Status).quality)" 'high,max,max max'
    Start-Loop '' 1
    $script:marks = @{ 'reviewer/0' = 'CHANGES_REQUESTED' }
    $script:during['reviewer/0'] = { $null = Relay-Cli-Write 'standard' 'run' }
    $null = Run-Loop
    Check 'a relay quality wins over the raised level' (@($script:history | Where-Object { $_.round -eq 1 } | ForEach-Object { "$($_.quality)/$($_.qualitySource)" }) -join ',') 'standard/switch,standard/switch,standard/switch'

    Start-Loop 'max' 0; Block $maxCodex; $script:unfit['codex'] = $true
    $script:during['executor/0'] = { $script:unfit = @{} }
    $out = Run-Loop
    $st = Status
    # Stage 1 is the refiner (max always refines); stage 2 is the executor.
    Check 'downgrade: status.json says why on that stage' "$($st.stages[1].role) $($st.stages[1].quality) $([bool]($st.stages[1].qualityNote -match 'max -> high for this stage only: .* has no headroom'))" 'executor high True'
    Check '... one log line' (@([regex]::Matches($out, 'quality: Quality max -> high')).Count) '1'
    Check '... later stages start at max again' "$($st.stages[2].quality),$($st.stages[3].quality) $($st.quality)" 'max,max max'
    $summary = (Show-Summary 6>&1 | Out-String)
    Check '... and the run summary repeats it' ([bool]($summary -match 'Quality changes:' -and $summary -match 'stage 2 executor: Quality max -> high')) 'True'
    $script:unfit = @{}

    # Tester (T-018): the raise belongs to one task; a clean run says nothing about Quality changes.
    Start-Loop '' 1
    $script:marks = @{ 'reviewer/0' = 'CHANGES_REQUESTED'; 'reviewer/1' = 'APPROVED' }
    $null = Run-Loop
    $before = $script:history.Count
    $script:marks = @{ 'reviewer/0' = 'APPROVED' }
    $null = Run-Loop
    Check "the next task starts unraised again" (@($script:history | Select-Object -Skip $before | ForEach-Object { "$($_.quality)/$($_.qualitySource)" }) -join ',') 'high/global,high/global,high/global'
    Start-Loop '' 1
    $script:marks = @{ 'tester/0' = 'PASS'; 'reviewer/0' = 'APPROVED' }
    $out = Run-Loop
    $summary = (Show-Summary 6>&1 | Out-String)
    Check 'no Quality and no failure: no note, no line, no summary section' "$(@($script:history | Where-Object { $_.qualityNote }).Count) $([bool]($out -match 'quality:')) $([bool]($summary -match 'Quality changes'))" '0 False False'

    # T-030: the same loop with the raise switched off.
    function No-Raise-Lines([string]$text) { return @([regex]::Matches($text, 'quality: the last round failed; no raise: quality\.escalate is off\.')).Count }
    Start-Loop; Block '{ "escalate": false }'
    $script:marks = @{ 'tester/0' = 'PASS'; 'reviewer/0' = 'CHANGES_REQUESTED'; 'tester/1' = 'FAIL'; 'tester/2' = 'PASS'; 'reviewer/1' = 'CHANGES_REQUESTED'; 'reviewer/2' = 'APPROVED' }
    $out = Run-Loop
    Check 'off: after CHANGES_REQUESTED and after FAIL, build and judge stay at high' (@($script:history | Where-Object { $_.role -ne 'tester' -and $_.role -ne 'refiner' } | ForEach-Object { "$($_.quality)/$($_.qualitySource)" } | Select-Object -Unique) -join ',') 'high/global'
    Check '... no stage reason or note names an escalation of the level' "$(@($script:history | Where-Object { $_.qualitySource -eq 'escalation' -or $_.qualityNote }).Count) $([bool]($out -match 'Quality raised|one level higher'))" '0 False'
    Check '... said once for the task, over two failed rounds' (No-Raise-Lines $out) '1'
    Check '... the stronger tester after a missed failure still runs (escalate.tester)' "$($script:job.testerEscalate) $((Row 1) -match 'tester=high:sonnet') $([bool]($out -match 'escalated: this task'))" 'True True True'
    $script:marks = @{ 'reviewer/0' = 'CHANGES_REQUESTED'; 'reviewer/1' = 'APPROVED' }
    Check '... and the next task says it again' (No-Raise-Lines (Run-Loop)) '1'
    Start-Loop '' 1; Block '{ "escalate": false }'
    $script:marks = @{ 'reviewer/0' = 'APPROVED' }
    Check 'off with no failed round: nothing is said' (No-Raise-Lines (Run-Loop)) '0'
    # T-030, tester: the values that must keep the raise, through the loop; and off after a check FAIL alone.
    foreach ($v in @('true', '"no"', '"false"', '0', 'null')) {
      Start-Loop '' 1; Block "{ `"escalate`": $v }"
      $script:marks = @{ 'reviewer/0' = 'CHANGES_REQUESTED'; 'reviewer/1' = 'APPROVED' }
      $out = Run-Loop
      Check "escalate $v in the loop: raised as today, nothing said about 'no raise'" "$([bool]((Row 1) -match '^executor=max:opus tester=high:\S+ reviewer=max:fable$')) $(No-Raise-Lines $out)" 'True 0'
    }
    Start-Loop 'standard'; Block '{ "escalate": false }'
    $script:marks = @{ 'tester/0' = 'FAIL'; 'tester/1' = 'FAIL'; 'tester/2' = 'PASS' }
    $out = Run-Loop
    Check 'off at standard, check FAIL only: every stage stays at standard' "$(@($script:history | ForEach-Object { $_.quality } | Select-Object -Unique) -join ',') $(No-Raise-Lines $out) $($script:job.raise)" 'standard 1 0'
    Check "... and the status.json stages carry no escalation" (@((Status).stages | Where-Object { $_.qualitySource -eq 'escalation' -or $_.PSObject.Properties['qualityNote'] }).Count) '0'

    # ---------- T-019: the second opinion ----------
    Write-Host "`nSecond opinion: the rules" -ForegroundColor Cyan
    $cell = (Merge-Quality $null).levels.max.judge
    $high = @{ risk = 'high' }; $med = @{ risk = 'medium' }
    Check 'max, risk=high, APPROVED' (Test-SecondOpinion 'max' $cell $high '' 'APPROVED') 'True'
    Check 'max with a Quality: max line (any risk)' (Test-SecondOpinion 'max' $cell @{ risk = 'low' } 'Max' 'APPROVED') 'True'
    Check 'max, medium or no risk, no line: no' "$(Test-SecondOpinion 'max' $cell $med '' 'APPROVED') $(Test-SecondOpinion 'max' $cell $null '' 'APPROVED') $(Test-SecondOpinion 'max' $cell $med 'standard' 'APPROVED')" 'False False False'
    Check 'standard and high: never' "$(Test-SecondOpinion 'standard' $cell $high 'max' 'APPROVED') $(Test-SecondOpinion 'high' $cell $high 'max' 'APPROVED')" 'False False'
    Check 'not after CHANGES_REQUESTED' (Test-SecondOpinion 'max' $cell $high 'max' 'CHANGES_REQUESTED') 'False'
    Check 'not when the cell says no' (Test-SecondOpinion 'max' (Merge-Quality @{ levels = @{ max = @{ judge = @{ secondOpinion = $false } } } }).levels.max.judge $high 'max' 'APPROVED') 'False'
    $ids = { param($a, $m) if ($m) { "$a-$m" } else { '' } }
    $none = { param($c) '' }
    function Second-Of([string]$chain, [string]$agent, [string]$id, $fits = $none) {
      $list = Parse-Chain $chain
      $r = Pick-SecondJudge $list @{ agent = $agent; id = $id } $ids $fits
      return $(if ($r.pick) { Format-Cand $r.pick } else { "none ($(@($r.why).Count))" })
    }
    Check 'the next different model of the chain' (Second-Of 'claude:opus@high|claude:sonnet@high' 'claude' 'claude-opus') 'claude:sonnet@high'
    Check 'a chain with only the first model: none' (Second-Of 'claude:opus@high' 'claude' 'claude-opus') 'none (1)'
    Check 'one that does not fit is passed over' (Second-Of 'claude:opus|codex:sol|claude:haiku' 'claude' 'claude-opus' { param($c) if ($c.agent -eq 'codex') { 'denied' } else { '' } }) 'claude:haiku'
    Check "the agent's own default could be the same model" (Second-Of 'claude|claude:sonnet' 'claude' 'claude-opus') 'claude:sonnet'
    Check "... also when the first judge's model is unknown" (Second-Of 'codex:sol|codex' 'codex' '') 'none (2)'
    Check '... another agent is a different judge' (Second-Of 'codex|claude:opus' 'codex' '') 'claude:opus'
    Check 'full names tell one model by two names' "$(Judge-ModelId 'claude' 'opus')/$(Judge-ModelId 'claude' 'claude-opus-5-5')/$(Judge-ModelId 'opencode' 'glm')/[$(Judge-ModelId 'codex' 'default')]" 'claude-opus-5-5/claude-opus-5-5/z-ai/glm-5.3/[]'
    $q = { param($json) @(Test-QualityMap ($json | ConvertFrom-Json) | ForEach-Object { "$($_.field)" }) -join ',' }
    Check 'secondOpinionSpec is a judge setting' "[$(& $q '{"levels":{"max":{"judge":{"secondOpinionSpec":"claude:sonnet@high"}}}}')]" '[]'
    Check '... not a build one' (& $q '{"levels":{"max":{"build":{"secondOpinionSpec":"claude:sonnet"}}}}') 'quality.levels.max.build.secondOpinionSpec'
    Check '... and must name an agent' (& $q '{"levels":{"max":{"judge":{"secondOpinionSpec":"banana"}}}}') 'quality.levels.max.judge.secondOpinionSpec'
    Check 'team.schema.json knows it' ([bool]((([IO.File]::ReadAllText((Join-Path $root 'teams\team.schema.json'))) | ConvertFrom-Json).definitions.qualityCell.properties.secondOpinionSpec)) 'True'

    Write-Host "`nSecond opinion: in the real fix loop" -ForegroundColor Cyan
    $risky = 'Labels: kind=logic, size=M, risk=high'
    $two = 'Relay: reviewer=claude:opus@high|claude:sonnet@high'
    function Judges { return (@($script:history | Where-Object { $_.role -eq $script:judgeRole } | ForEach-Object { "r$($_.round):$($_.model)$(if ($_.secondOpinion) { '(2nd)' })=$($_.verdict)" }) -join ' ') }
    function Seconds { return @($script:history | Where-Object { $_.secondOpinion }).Count }
    function Judge-Notes { return (@($script:history | Where-Object { $_.role -eq $script:judgeRole } | ForEach-Object { [string]$_.qualityNote }) -join ' ;; ') }
    function Stage-Text([int]$n) { return [IO.File]::ReadAllText((Join-Path $relayDir "stage-$n.task.txt")) }

    Start-Loop 'max'; Task $two $risky
    $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'APPROVED' }
    $out = Run-Loop
    $firstModel = [string]@($script:history | Where-Object { $_.role -eq 'reviewer' })[0].model
    Check 'max + risk=high + APPROVED: one more judge stage, another model' (Judges) 'r0:opus=APPROVED r0:sonnet(2nd)=APPROVED'
    Check '... and both approving approves' "$($script:verdict) $($script:jobRounds)" 'APPROVED 0'
    $st = Status
    $last = $st.stages[$st.stages.Count - 1]
    Check 'status.json marks only that stage' "$(@($st.stages | Where-Object { $_.PSObject.Properties['secondOpinion'] }).Count) $($last.secondOpinion) $($last.role) $($last.quality) $($last.source)" '1 True reviewer max second-opinion'
    Check '... and counts it in plannedMax' ($st.plannedMax - $st.firstPass - $st.loopSize * $st.maxRounds) '1'
    Check 'its stage numbers go on (done files)' "$($last.n) $(Test-Path (Join-Path $relayDir "stage-$($last.n).done"))" "$($script:n) True"
    $msg = Stage-Text $last.n
    Check 'its task: the same job plus the second-opinion line' ([bool]($msg -match 'You are the reviewer' -and $msg -match "Second opinion: review the same diff independently; write your findings under '### Second opinion' in the task's Review" -and $msg -match 'APPROVED or CHANGES_REQUESTED')) 'True'
    $shape = "'### Second opinion <date time> - <signature> | APPROVED' or '### Second opinion <date time> - <signature> | CHANGES_REQUESTED'"
    Check 'T-021: the ask names the heading shape, verdict in the heading' ([bool]($msg -match [regex]::Escape($shape))) 'True'
    Check '... and still asks to end with the verdict word' ([bool]($msg -match 'with the findings below it, ending with APPROVED or CHANGES_REQUESTED again')) 'True'
    Check "... which the first judge's task does not have" ([bool]((Stage-Text ($last.n - 1)) -match 'Second opinion')) 'False'
    Check 'its tab says so' ([bool]($script:tabNames[-1] -match '^\d+ reviewer - claude \(second opinion\)$')) 'True'
    $summary = (Show-Summary 6>&1 | Out-String)
    Check 'the run summary names it' ([bool]($summary -match "Second opinions:\s+stage $($last.n) reviewer \(T-001\): claude sonnet -> APPROVED")) 'True'

    foreach ($level in @('standard', 'high')) {
      Start-Loop $level 0; Task $two $risky; $script:marks = @{ 'reviewer/0' = 'APPROVED' }; $null = Run-Loop
      Check "$($level), risk=high: no second opinion" "$(Seconds) [$(Judge-Notes)]" '0 []'
    }
    foreach ($r in @('low', 'medium')) {
      Start-Loop 'max' 0; Task $two "Labels: kind=logic, size=M, risk=$r"; $script:marks = @{ 'reviewer/0' = 'APPROVED' }; $null = Run-Loop
      Check "max, risk=$r, no Quality: line: none" (Seconds) '0'
    }
    Start-Loop '' 0; Task "Quality: max`r`n$two" 'Labels: kind=logic, size=M, risk=low'; $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'APPROVED' }; $null = Run-Loop
    Check "the task's own Quality: max line makes it risky" (Seconds) '1'
    Start-Loop 'max' 0; Task "Quality: high`r`n$two" $risky; $script:marks = @{ 'reviewer/0' = 'APPROVED' }; $null = Run-Loop
    Check 'a task line at high beats -Quality max: none' (Seconds) '0'

    Start-Loop 'max' 2; Task $two $risky
    $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'CHANGES_REQUESTED'; 'tester/0' = 'PASS'; 'reviewer/1' = 'APPROVED'; 'reviewer/1/2' = 'APPROVED' }
    $out = Run-Loop
    Check 'its CHANGES_REQUESTED starts a fix round; the final approval asks again' (Judges) 'r0:opus=APPROVED r0:sonnet(2nd)=CHANGES_REQUESTED r1:opus=APPROVED r1:sonnet(2nd)=APPROVED'
    Check '... approved after one round' "$($script:verdict) $($script:jobRounds)" 'APPROVED 1'
    Check "T-021: a later second opinion that approves leaves nothing open" $script:job.secondOpen 'False'
    $fixN = [int]@($script:history | Where-Object { $_.round -eq 1 -and $_.role -eq 'executor' })[0].n
    Check '... the fix round is told where the findings are' ([bool]((Stage-Text $fixN) -match "The second opinion asked for changes: fix what it lists under '### Second opinion'")) 'True'
    Check "... and a tester that had passed counts as a miss" ([bool]($out -match 'said PASS, but the reviewer asked for changes')) 'True'
    Start-Loop 'max' 2; Task $two $risky
    $script:marks = @{ 'reviewer/0' = 'CHANGES_REQUESTED'; 'reviewer/1' = 'APPROVED'; 'reviewer/1/2' = 'APPROVED' }
    $null = Run-Loop
    Check "the first judge's own CHANGES_REQUESTED asks for none; the approving round does" (Judges) 'r0:opus=CHANGES_REQUESTED r1:opus=APPROVED r1:sonnet(2nd)=APPROVED'
    $fixN = [int]@($script:history | Where-Object { $_.round -eq 1 -and $_.role -eq 'executor' })[0].n
    Check '... and that fix round has no second-opinion line' ([bool]((Stage-Text $fixN) -match 'second opinion asked')) 'False'
    Start-Loop 'max' 1; Task $two $risky
    $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'CHANGES_REQUESTED'; 'reviewer/1' = 'APPROVED'; 'reviewer/1/2' = 'CHANGES_REQUESTED' }
    $null = Run-Loop
    Check 'out of rounds: its CHANGES_REQUESTED stands' "$($script:verdict) $(Seconds)" 'CHANGES_REQUESTED 2'
    Start-Loop '' 1; Task $two $risky
    $script:marks = @{ 'reviewer/0' = 'CHANGES_REQUESTED'; 'reviewer/1' = 'APPROVED'; 'reviewer/1/2' = 'APPROVED' }
    $null = Run-Loop
    Check 'a round raised to max by a failure gets one too' "$(Seconds) $(@($script:history | Where-Object { $_.secondOpinion })[0].qualitySource)" '1 escalation'

    # Nobody suitable: the approval stands and the first judge's stage says why.
    function No-Second([string]$title, [string]$relay, [string]$why, [scriptblock]$before = { }) {
      Start-Loop 'max' 0; Task $relay $risky; & $before; $script:marks = @{ 'reviewer/0' = 'APPROVED' }
      $out = Run-Loop
      Check "$($title): no extra stage, the approval stands" "$(Seconds) $($script:verdict)" '0 APPROVED'
      Check '... status.json qualityNote and one log line say why' "$([bool]((Judge-Notes) -match $why)) $(@([regex]::Matches($out, 'quality: no second opinion')).Count) $([bool]((Status).stages[-1].qualityNote -match 'no second opinion'))" 'True 1 True'
    }
    No-Second 'one model in the chain' 'Relay: reviewer=claude:opus@high' "no different model fits \(claude:opus@high: the first judge's model"
    # (A denied agent is already out of the judge's chain, D-039, so the note names only what is left.)
    No-Second 'the other model is denied' 'Relay: reviewer=claude:opus|codex:sol' "no different model fits \(claude:opus@xhigh: the first judge's model" { Set-Profile '{ "deny": { "codex": true } }' }
    No-Second 'the other agent is out of quota' 'Relay: reviewer=claude:opus|codex:sol' 'codex is at 99 %' { $script:unfit['codex'] = $true }
    $script:unfit = @{}
    & {   # the plan check needs the real Model-Short (a stub elsewhere in this file)
      . ([scriptblock]::Create($ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Model-Short' }, $true).Extent.Text))
      No-Second 'a model off the plan' 'Relay: reviewer=claude:opus|codex:sol' 'codex sol is not on your Plus plan' {
        [IO.File]::WriteAllText((Join-Path $tmp 'subscriptions.json'), '{ "codex": { "plan": "Plus", "models": ["terra"] } }'); $script:subs = $null; $script:subsFile = '' }
    }
    Remove-Item (Join-Path $tmp 'subscriptions.json') -ErrorAction SilentlyContinue; $script:subs = $null
    $spec = '{ "levels": { "max": { "judge": { "secondOpinionSpec": "codex:sol@medium" } } } }'
    Start-Loop 'max' 0; Block $spec; Task 'Relay: reviewer=claude:opus@high|claude:sonnet@high' $risky; $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'APPROVED' }; $null = Run-Loop
    $s2 = @($script:history | Where-Object { $_.secondOpinion })[0]
    Check 'secondOpinionSpec comes before the chain' "$($s2.agent):$($s2.model)@$($s2.effort) outside=$($s2.outsideChain)" 'codex:sol@medium outside=False'
    No-Second 'a secondOpinionSpec naming the same model' 'Relay: reviewer=claude:opus|claude:sonnet' 'no different model fits' { Block '{ "levels": { "max": { "judge": { "secondOpinionSpec": "claude:opus" } } } }' }
    No-Second 'a denied secondOpinionSpec (the chain is not used instead)' 'Relay: reviewer=claude:opus|claude:sonnet' 'codex is denied' { Block $spec; Set-Profile '{ "deny": { "codex": true } }' }

    # 'relay quality' sent while the first judge runs is for the next ordinary stage, not the second opinion.
    Start-Loop 'max' 0; Task $two $risky; $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'APPROVED' }
    $script:during['reviewer/0'] = { [IO.File]::WriteAllText($switchFile, '{"scope":"next","quality":"standard","qualityScope":"next"}') }
    $null = Run-Loop
    Check "a pending 'relay quality' is left for the next ordinary stage" "$(@($script:history | Where-Object { $_.secondOpinion })[0].quality) $($script:qualityNext)" 'max standard'
    $script:qualityNext = ''

    Write-Host "`nSecond opinion: your own terminal, an unfinished stage, another team" -ForegroundColor Cyan
    Start-Loop 'max' 0; Task $two $risky; $script:verdict = 'APPROVED'; $script:job.secondRound = -1
    $e = [ordered]@{ n = 1; role = 'reviewer'; agent = 'claude'; here = $true; model = 'its own'; quality = 'max'; task = 'T-001'; chain = '' }
    $script:judgeDone = @{ entry = $e; sel = @{} }
    $out = (Invoke-SecondOpinion ([pscustomobject]@{ Role = 'reviewer'; Agent = 'here' }) 'l' 'n' '' 6>&1 | Out-String)
    Check 'a judge in your own terminal: skipped with a note' "$($script:history.Count) $([bool]($e.qualityNote -match 'no second opinion: the reviewer ran in your own terminal')) $([bool]($out -match 'your own terminal'))" '0 True True'

    & {   # a child scope: the stage never writes its marker and the overnight limit ends it
      function Start-Sleep { }
      function Check-StageQuota { return $null }
      function Watch-Stage { return 'ok' }
      function Abandon-Stage { return 'stub: ended' }
      Start-Loop 'max' 0; Task $two $risky; $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'NOMARK' }
      $Overnight = $true; $TimeoutMin = 0
      # Every other stage writes its marker at once, so only the second opinion reaches the limit.
      $null = Run-Loop
      $s2 = @($script:history | Where-Object { $_.secondOpinion })[0]
      Check 'an unfinished second opinion does not approve' "$($s2.state) $($script:verdict) $([bool]($s2.qualityNote -match 'did not finish'))" 'skipped CHANGES_REQUESTED True'
    }

    # Another team: the judge is 'director' (marketing shape), by its kind and the team's judge flag, not its name.
    function Run-Marketing([string]$verdict2) {
      Start-Loop 'max' 1; Use-Shape 'marketing-claude'
      Task 'Relay: director=claude:opus|claude:sonnet' 'Labels: risk=high'
      $script:marks = @{ 'director/0' = 'APPROVED'; 'director/0/2' = $verdict2; 'director/1' = 'APPROVED'; 'director/1/2' = 'APPROVED' }
      $null = Run-Loop
    }
    $savedTeam = $Team; $Team = 'marketing-claude'
    Run-Marketing 'APPROVED'
    Check 'another team: its director gets a second opinion' (Judges) 'r0:opus=APPROVED r0:sonnet(2nd)=APPROVED'
    Run-Marketing 'CHANGES_REQUESTED'
    Check '... and its CHANGES_REQUESTED runs the fix round' (Judges) 'r0:opus=APPROVED r0:sonnet(2nd)=CHANGES_REQUESTED r1:opus=APPROVED r1:sonnet(2nd)=APPROVED'
    $Team = $savedTeam

    # ---------- T-019, tester: the paths the build's tests did not drive ----------
    Write-Host "`nSecond opinion: tester checks" -ForegroundColor Cyan
    Start-Loop 'max' 0; Task $two 'Labels: kind=logic, size=M'; $script:marks = @{ 'reviewer/0' = 'APPROVED' }; $null = Run-Loop
    Check 'no risk label at all: none' (Seconds) '0'
    Start-Loop 'max' 0; Task $two 'no labels here'; $script:marks = @{ 'reviewer/0' = 'APPROVED' }; $null = Run-Loop
    Check 'no Labels line at all: none' (Seconds) '0'
    Start-Loop '' 0; Task "Quality: max`r`n$two" $risky; $script:qualityRun = 'high'; $script:marks = @{ 'reviewer/0' = 'APPROVED' }; $null = Run-Loop
    Check "'relay quality high' beats the task's Quality: max line: none" (Seconds) '0'
    $script:qualityRun = ''
    Start-Loop 'max' 0; Task $two $risky; $script:marks = @{ 'reviewer/0' = 'nothing readable' }; $null = Run-Loop
    Check 'a judge marker without a verdict: none' "$(Seconds) $($script:verdict)" '0 CHANGES_REQUESTED'

    & {   # a "me" first judge through the real Run-Stage: hc is a stub that "answers" by writing the marker
      function Start-Sleep { }
      function Check-StageQuota { return $null }
      function Watch-Stage { return 'ok' }
      function Find-Exe($n, $d) { return $(if ($n -eq 'hc') { 'hc-stub' } else { (Get-Command $n | Select-Object -First 1).Source }) }
      $real = ${function:Invoke-Native}
      function Invoke-Native($exe, $a, $t) {
        if ($exe -ne 'hc-stub') { return (& $real $exe $a $t) }
        if ($a[0] -eq 'send' -and $a[2] -match 'stage-(\d+)\.done') {
          $script:sent += $a[2]
          [IO.File]::WriteAllText((Join-Path $relayDir "stage-$($Matches[1]).done"), "claude-cli/me`nAPPROVED`n")
        }
        return @{ Code = 0; Out = '{"status":{"state":"idle"}}'; Err = '' }
      }
      $HereTerminal = 'tme'; $HereAgent = 'claude'; $script:sent = @()
      Start-Loop 'max' 0; Task 'Relay: reviewer=here' $risky
      $out = Run-Loop
      Check 'a "me" judge for real: one task typed there, no second stage anywhere' "$($script:sent.Count) $(Seconds) $($script:verdict)" '1 0 APPROVED'
      Check '... and the note is on its stage and in status.json' "$([bool]((Judge-Notes) -match 'ran in your own terminal')) $([bool]((Status).stages[-1].qualityNote -match 'your own terminal'))" 'True True'
    }

    & {   # the second judge runs out of quota or stalls: nobody may take it over (its chain is final)
      function Start-Sleep { }
      function Watch-Stage { return 'ok' }
      function Check-StageQuota($terminal, $kind, $entry, $st, $i, $msg, $here) {
        if (-not $entry.secondOpinion) { return $null }
        $script:seen = "$($script:stageFinal) repl=$([bool](Pick-Replacement $st $entry $false)) other=$([bool](Pick-Agent $st.Role $entry.agent))"
        [IO.File]::WriteAllText((Join-Path $relayDir "stage-$i.done"), "claude-cli/test`nAPPROVED`n")
        return $null
      }
      Start-Loop 'max' 0; Task $two $risky; $script:seen = ''
      $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'NOMARK' }
      $null = Run-Loop
      Check 'a second judge at its limit has no replacement' $script:seen 'True repl=False other=False'
      $script:marks = @{ 'reviewer/0' = 'APPROVED' }
      Task 'Relay: reviewer=claude:opus' 'Labels: risk=low'; $null = Run-Loop
      Check '... and the next ordinary stage is not final' $script:stageFinal 'False'
    }

    # The "done" detection after the second judge: the build skip and -PauseOnUnapproved read the task file.
    function Reviewed([string]$status, [string]$second) {
      [IO.File]::WriteAllText((Join-Path $Folder '.ai\tasks\T-001.md'),
        "# T-001 x - status: $status`r`n`r`n## Review`r`n### Review round 1 | APPROVED`r`nfine`r`n$second")
      return "$((Read-TaskInfo $Folder 'T-001').lastVerdict) $(Test-QueueApproval @{ file = 'T-001.md' })"
    }
    Check "a second opinion's CHANGES_REQUESTED is the task's last verdict" (Reviewed 'in-progress' "`r`n### Second opinion`r`nF1`r`nCHANGES_REQUESTED`r`n") 'CHANGES_REQUESTED False'
    Check '... both approved: approved' (Reviewed 'done' "`r`n### Second opinion`r`nok`r`nAPPROVED`r`n") 'APPROVED True'

    # Queue mode through the real Run-Queue: the extra stage is numbered and counted per task.
    $saved = @($Tasks, $Overnight, $script:untilAt, $PauseOnUnapproved)
    Start-Loop 'max' 0
    foreach ($id in @('T-001', 'T-002')) {
      [IO.File]::WriteAllText((Join-Path $Folder ".ai\tasks\$id.md"), "# $id x - status: planned`r`n$two`r`n$risky`r`n")
    }
    $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'APPROVED' }
    $script:during['reviewer/0'] = { }
    $Tasks = 'T-001,T-002'; $Overnight = $true; $script:untilAt = (Get-Date).AddHours(2); $PauseOnUnapproved = $false
    $script:relayHome = $root; $MaxRounds = 0; $first = @(); $loopStages = @($script:loopStages | Where-Object { $_.Role -ne 'planner' })
    function Read-QueueTask($id) {
      return [ordered]@{ id = $id; file = "$id.md"; title = 'x'; state = 'pending'; why = ''; first = @($loopStages); stages = @($loopStages); agents = ''
                         src = ''; team = ''; depends = @(); handoff = ''; kinds = @(); rounds = 0; verdict = '' }
    }
    function Load-Queue($ids) { $script:queueList.Clear(); foreach ($id in $ids) { [void]$script:queueList.Add((Read-QueueTask $id)) } }
    function Show-Queue { }
    function Show-ChainPlanChecks { return 0 }
    $null = (Run-Queue 6>&1 | Out-String)
    Check 'queue: each task gets its own second opinion' (@($script:history | Where-Object { $_.secondOpinion } | ForEach-Object { $_.task }) -join ',') 'T-001,T-002'
    Check '... both tasks end approved' (@($script:queueList | ForEach-Object { "$($_.id)=$($_.state)/$($_.verdict)" }) -join ' ') 'T-001=done/APPROVED T-002=done/APPROVED'
    $ns = @($script:history | ForEach-Object { [int]$_.n })
    Check '... stage numbers run on with no gap or repeat, each with its done file' "$(($ns -join ',') -eq ((1..$ns.Count) -join ',')) $(@($ns | Where-Object { -not (Test-Path (Join-Path $relayDir "stage-$_.done")) }).Count)" 'True 0'
    Start-Loop 'max' 0; Task $two $risky
    $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'CHANGES_REQUESTED' }
    $null = (Run-Queue 6>&1 | Out-String)
    Check "queue: the second judge's CHANGES_REQUESTED leaves the task not approved" (@($script:queueList | ForEach-Object { "$($_.state)/$($_.verdict)" }) -join ' ') 'not approved/CHANGES_REQUESTED not approved/CHANGES_REQUESTED'
    $Tasks = $saved[0]; $Overnight = $saved[1]; $script:untilAt = $saved[2]; $PauseOnUnapproved = $saved[3]
    Remove-Item (Join-Path $Folder '.ai\tasks\T-002.md') -ErrorAction SilentlyContinue

    # ---------- T-021: the second opinion's verdict counts on Resume; relay explain says if one would run ----------
    Write-Host "`nT-021: what a recorded approval is" -ForegroundColor Cyan
    $ra = "### Review 2026-12-04 10:00 - claude-cli/a | APPROVED`r`nfine`r`n"
    $rc = "### Review 2026-12-04 10:00 - claude-cli/a | CHANGES_REQUESTED`r`nF1`r`n"
    $sa = "### Second opinion 2026-12-04 10:30 - claude-cli/b | APPROVED`r`nfine`r`n"
    $sc = "### Second opinion 2026-12-04 10:30 - claude-cli/b | CHANGES_REQUESTED`r`nF2`r`n"
    $mine = "### Review by hand | APPROVED`r`n"
    function Approval([string]$headings, [string]$status = 'done', [int]$after = 0) {
      [IO.File]::WriteAllText((Join-Path $Folder '.ai\tasks\T-001.md'), "# T-001 x - status: $status`r`n`r`n## Review`r`n$headings")
      return (Test-QueueApproval @{ file = 'T-001.md' } $after)
    }
    Check 'Review APPROVED, then Second opinion CHANGES_REQUESTED, status done: not approved' (Approval "$ra$sc") 'False'
    $null = Approval "$ra${sc}Not APPROVED until F2 is fixed.`r`nCHANGES_REQUESTED`r`n"
    Check "... in the shape asked for, it is also the build skip's last verdict" (Read-TaskInfo $Folder 'T-001').lastVerdict 'CHANGES_REQUESTED'
    Check '... both APPROVED: approved' (Approval "$ra$sa") 'True'
    Check '... a later Review APPROVED (your override) wins' (Approval "$ra$sc$mine") 'True'
    Check '... status: done is still needed' (Approval "$ra$sa" 'in-progress') 'False'
    Check 'only Review headings: the last one counts, as before' "$(Approval "$rc$ra") $(Approval "$ra$rc") $(Approval $ra 'in-progress') $(Approval "APPROVED, no verdict heading`r`n") $(Approval ($ra -replace "`r", ''))" 'True False False False True'
    Check "... also a heading that only starts like 'Review'" (Approval "#### Reviewer notes | APPROVED`r`n") 'True'
    Check 'after a pause: a heading must have been added, and the last one must approve' "$(Approval $ra 'done' 1) $(Approval "$ra$mine" 'done' 1) $(Approval "$ra$rc" 'done' 1)" 'False True False'
    $v = Get-VerdictHeadings "$ra$sc"
    Check 'the headings are counted over both kinds' "$($v.count) $($v.last)" '2 CHANGES_REQUESTED'
    $v = Get-VerdictHeadings "- [ ] the ask names ``### Second opinion x | APPROVED```r`n## Review | APPROVED`r`n### Second opinion`r`nAPPROVED`r`n"
    Check '... not a quoted shape, the section heading, or a heading without a verdict' "$($v.count) [$($v.last)]" '0 []'

    Write-Host "`nT-021: Resume after a second opinion, in the real pause loop" -ForegroundColor Cyan
    & {   # Start-Sleep plays 'you' while PAUSE exists: run the next step, then Resume. No step left: the night is over.
      function Check-StageQuota { return $null }
      function Watch-Stage { return 'ok' }
      function Abandon-Stage { return 'stub: ended' }
      function Start-Sleep {
        if (-not (Test-Path -LiteralPath $pauseFile)) { return }   # a stage's own wait
        $script:pauses++
        if ($script:pauses -gt @($script:onPause).Count) { $script:untilAt = (Get-Date).AddMinutes(-1); return }
        & $script:onPause[$script:pauses - 1]
        Remove-Item -LiteralPath $pauseFile -Force
      }
      function Task-File([string]$id, [string]$status, [string]$labels, [string]$headings) {
        [IO.File]::WriteAllText((Join-Path $Folder ".ai\tasks\$id.md"), "# $id x - status: $status`r`n$two`r`n$labels`r`n`r`n## Review`r`n$headings")
      }
      # One queued task: the first judge approves and records it (status done); $second is the second judge's marker.
      function Paused-Run([string]$mark2, [object[]]$steps, [string]$level = 'max', [string]$mark1 = 'APPROVED') {
        Start-Loop $level 0; Task-File 'T-001' 'planned' $risky ''
        $script:marks = @{ 'reviewer/0' = $mark1; 'reviewer/0/2' = $mark2 }
        $script:during['reviewer/0'] = { Task-File 'T-001' 'done' $risky $ra }
        $script:pauses = 0; $script:onPause = $steps; $script:queueHeld = $false; $script:untilAt = (Get-Date).AddHours(2)
        return (Run-Queue 6>&1 | Out-String -Width 4096)
      }
      function Task-End { return "$($script:pauses) $(@($script:queueList | ForEach-Object { "$($_.state)/$($_.verdict)" }) -join ' ') $([bool]$script:queueHeld)" }
      $Tasks = 'T-001'; $Overnight = $true; $TimeoutMin = 0; $PauseOnUnapproved = $true

      $out = Paused-Run 'NOMARK' @({ }, { Task-File 'T-001' 'done' $risky "$ra$sc" }, { Task-File 'T-001' 'done' $risky "$ra$sc$mine" })
      Check 'unfinished second opinion: the old Review APPROVED does not resume it; a new APPROVED heading does' (Task-End) '3 done/APPROVED False'
      Check '... the pause says what is needed' ([bool]($out -match "PAUSED: T-001 needs reviewer approval\. Its second opinion did not approve: add a new heading '### Review <date time> - <you> \| APPROVED'")) 'True'
      $null = Paused-Run 'NOMARK' @({ }, { })
      Check '... without one the queue stays held' (Task-End) '3 not approved/CHANGES_REQUESTED True'
      $null = Paused-Run 'CHANGES_REQUESTED' @({ }, { Task-File 'T-001' 'done' $risky "$ra$mine" })
      Check "changes asked, but nothing written and 'status: done' left: the same rule" (Task-End) '2 done/APPROVED False'
      $out = Paused-Run '' @({ }) 'high' 'CHANGES_REQUESTED'
      Check 'no second opinion in the run: an approval already recorded resumes at once, as before' (Task-End) '1 done/APPROVED False'
      Check '... with the same pause text as before' ([bool]($out -match 'PAUSED: T-001 needs reviewer approval\. Record approval in its task file, then Resume\.')) 'True'

      # Tester (T-021): the pause also takes a new Second opinion APPROVED heading; an added heading the relay can't
      # read ('| APPROVED (with notes)') does not count.
      $null = Paused-Run 'NOMARK' @({ Task-File 'T-001' 'done' $risky "$ra$sc" }, { Task-File 'T-001' 'done' $risky "$ra$sc### Review mine | APPROVED (with notes)`r`n" }, { Task-File 'T-001' 'done' $risky "$ra$sc$sa" })
      Check 'unfinished: trailing text after the verdict is not read; a later Second opinion APPROVED is' (Task-End) '3 done/APPROVED False'
      $null = Paused-Run 'NOMARK' @({ Task-File 'T-001' 'in-progress' $risky "$ra$mine" }, { })
      Check '... a new APPROVED heading with the status not done keeps the queue held' (Task-End) '3 not approved/CHANGES_REQUESTED True'

      # Tester (T-021): the same hold in a team whose judge is 'director'.
      $savedTeam = $Team; $savedStages = $loopStages; $Team = 'marketing-claude'
      Start-Loop 'max' 0; Use-Shape 'marketing-claude'
      $loopStages = @($script:loopStages | Where-Object { $_.Role -ne 'strategist' })   # the stub queue runs these
      Task-File 'T-001' 'planned' 'Relay: director=claude:opus|claude:sonnet' ''
      [IO.File]::WriteAllText((Join-Path $Folder '.ai\tasks\T-001.md'), "# T-001 x - status: planned`r`nRelay: director=claude:opus|claude:sonnet`r`nLabels: risk=high`r`n`r`n## Review`r`n")
      $script:marks = @{ 'director/0' = 'APPROVED'; 'director/0/2' = 'NOMARK' }
      $script:during['director/0'] = { Task-File 'T-001' 'done' 'Labels: risk=high' $ra }
      $script:pauses = 0; $script:onPause = @({ }, { Task-File 'T-001' 'done' 'Labels: risk=high' "$ra$mine" }); $script:queueHeld = $false; $script:untilAt = (Get-Date).AddHours(2)
      $out = (Run-Queue 6>&1 | Out-String -Width 4096)
      Check "another team's judge (director): held until a new heading" "$(Task-End) $(Judges)" '2 done/APPROVED False r0:opus=APPROVED r0:sonnet(2nd)=CHANGES_REQUESTED'
      Check '... and the pause names the director' ([bool]($out -match 'T-001 needs director approval\. Its second opinion did not approve')) 'True'
      $Team = $savedTeam; $loopStages = $savedStages

      # Two tasks: what one task's second opinion left open does not hold the next one.
      $Tasks = 'T-001,T-002'
      Start-Loop 'max' 0
      $low = 'Labels: kind=logic, size=M, risk=low'
      Task-File 'T-001' 'planned' $risky ''; Task-File 'T-002' 'planned' $low ''
      $script:during['executor/0'] = { $script:marks = @{ 'reviewer/0' = $(if ($script:currentTask -eq 'T-001') { 'APPROVED' } else { 'CHANGES_REQUESTED' }); 'reviewer/0/2' = 'CHANGES_REQUESTED' } }
      $script:during['reviewer/0'] = { Task-File $script:currentTask 'done' $(if ($script:currentTask -eq 'T-001') { $risky } else { $low }) $ra }
      $script:pauses = 0; $script:onPause = @({ Task-File 'T-001' 'done' $risky "$ra$mine" }, { }); $script:queueHeld = $false; $script:untilAt = (Get-Date).AddHours(2)
      $null = Run-Queue 6>&1
      Check "the next task's pause is not held by the last task's second opinion" (Task-End) '2 done/APPROVED done/APPROVED False'
      Remove-Item (Join-Path $Folder '.ai\tasks\T-002.md') -ErrorAction SilentlyContinue
    }

    Write-Host "`nT-021: relay explain says who gives the second opinion" -ForegroundColor Cyan
    # The script's own 'if ($Explain)' block, run here with the stubs (its 'exit 0' made a return).
    $explainIf = $ast.Find({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$Explain' }, $true)
    $explainText = $explainIf.Clauses[0].Item2.Extent.Text
    $explainText = $explainText.Substring(1, $explainText.Length - 2) -replace '\bexit 0\b', 'return'
    if ($explainText -match '\bexit\b') { throw 'the explain block still has an exit: it would end the tests' }
    $explainRun = [scriptblock]::Create($explainText)
    function Explain-Out([string]$level, [string]$relay, [string]$labels, [string]$id = 'T-001', [scriptblock]$before = { }, [string]$shape = 'coding') {
      Start-Case $shape $level; Task $relay $labels; & $before
      $Team = $shape; $script:runCtx = @{ name = $shape; source = 'test'; dir = ''; error = '' }; $script:teamShadow = @{}
      $script:queueList = New-Object System.Collections.ArrayList; $script:history = New-Object System.Collections.ArrayList
      $Tasks = $id; $first = @(); $loopStages = $script:loopStages; $RunProfile = ''; $script:currentTask = ''
      return (& $explainRun 6>&1 | Out-String -Width 4096)
    }
    function Second-Lines([string]$text) { return (@($text -split "`r?`n" | Where-Object { $_ -match 'second opinion:' } | ForEach-Object { $_.Trim() }) -join ' ;; ') }
    $savedCtx = $script:runCtx
    $out = Explain-Out 'max' $two $risky
    Check '-Quality max, risk=high: the second judge is named' (Second-Lines $out) 'second opinion: claude:sonnet@high'
    Check "... under the judge's own lines, and nothing is started" "$([bool]($out -match '(?s)reviewer\s+-> claude:opus@high.*second opinion:')) $($script:history.Count)" 'True 0'
    Check 'one model in the chain: none, why, and the setting' (Second-Lines (Explain-Out 'max' 'Relay: reviewer=claude:opus@high' $risky)) "second opinion: none (no different model fits (claude:opus@high: the first judge's model, or it may be); set quality.levels.max.judge.secondOpinionSpec)"
    $out = Explain-Out 'max' 'Relay: reviewer=claude:opus@high' $risky 'T-001' { Block '{ "levels": { "max": { "judge": { "secondOpinionSpec": "codex:sol@medium" } } } }' }
    Check 'secondOpinionSpec: its model' (Second-Lines $out) 'second opinion: codex:sol@medium'
    $out = Explain-Out 'max' $two $risky 'T-001' { $script:unfit['codex'] = $true; Block '{ "levels": { "max": { "judge": { "secondOpinionSpec": "codex:sol" } } } }' }
    Check "the same fit checks as the run: no quota = none" ([bool]((Second-Lines $out) -match '^second opinion: none \(no different model fits \(codex:sol: codex is at 99 %.*secondOpinionSpec\)$')) 'True'
    $script:unfit = @{}
    $out = Explain-Out 'max' 'Relay: reviewer=claude:opus|codex:sol' $risky 'T-001' { Set-Profile '{ "deny": { "codex": true } }' }
    Check '... a denied agent is not named' ([bool]((Second-Lines $out) -match '^second opinion: none ')) 'True'
    foreach ($level in @('standard', 'high', '')) {
      Check "level '$level', risk=high: no second-opinion line" "[$(Second-Lines (Explain-Out $level $two $risky))]" '[]'
    }
    Check 'max, risk=medium, no Quality: line: no line' "[$(Second-Lines (Explain-Out 'max' $two 'Labels: kind=logic, size=M, risk=medium'))]" '[]'
    Check '... -Quality max with the task at Quality: high: no line' "[$(Second-Lines (Explain-Out 'max' "Quality: high`r`n$two" $risky))]" '[]'
    Check "... the task's own Quality: max line makes it risky" (Second-Lines (Explain-Out '' "Quality: max`r`n$two" 'Labels: kind=logic, size=M, risk=low')) 'second opinion: claude:sonnet@high'
    $out = Explain-Out 'max' '' '' ''
    Check 'no task: said for risky tasks only' ([bool]((Second-Lines $out) -match '^second opinion: .+ \(risky tasks only: Labels risk=high or Quality: max\)$')) 'True'
    $out = Explain-Out 'max' $two $risky 'T-001' { Block '{ "levels": { "max": { "judge": { "secondOpinion": false } } } }' }
    Check 'second opinions switched off: said so' (Second-Lines $out) 'second opinion: none (quality.levels.max.judge.secondOpinion is off)'
    $HereTerminal = 'tme'
    Check 'a judge in your own terminal: none' (Second-Lines (Explain-Out 'max' 'Relay: reviewer=here' $risky)) 'second opinion: none (the reviewer runs in your own terminal)'
    $HereTerminal = ''
    $out = Explain-Out 'max' 'Relay: director=claude:opus@high|claude:sonnet@high' $risky 'T-001' { } 'marketing-claude'
    Check "another team's judge by its own name (director)" "$(Second-Lines $out) $([bool]($out -match '(?s)director\s+-> claude:opus@high.*second opinion:'))" 'second opinion: claude:sonnet@high True'
    # Tester (T-021): what explain names is what the run then starts (effort inherited; fallback judge too).
    function Run-Second([string]$relay, [scriptblock]$before = { }) {
      $Team = 'coding'; Start-Loop 'max' 0; Task $relay $risky; & $before
      $script:marks = @{ 'reviewer/0' = 'APPROVED'; 'reviewer/0/2' = 'APPROVED' }; $null = Run-Loop
      $x = @($script:history | Where-Object { $_.secondOpinion })
      if (-not $x.Count) { return 'second opinion: none' }
      return "second opinion: $($x[0].agent):$($x[0].model)@$($x[0].effort)"
    }
    $inherit = 'Relay: reviewer=claude:opus@xhigh|claude:sonnet'
    $said = Second-Lines (Explain-Out 'max' $inherit $risky)
    Check 'tester: a chain member without effort: explain and run agree' "$said / $(Run-Second $inherit)" 'second opinion: claude:sonnet@xhigh / second opinion: claude:sonnet@xhigh'
    $gone = { $script:unfit['codex'] = $true }
    $said = Second-Lines (Explain-Out 'max' 'Relay: reviewer=codex:sol@high' $risky 'T-001' $gone)
    $ran = Run-Second 'Relay: reviewer=codex:sol@high' $gone
    Check 'tester: nothing in the chain fits (fallback judge): explain and run agree on none' "$([bool]($said -match '^second opinion: none ')) $ran" 'True second opinion: none'
    $script:unfit = @{}
    function Raise-Lines([string]$text) { return (@($text -split "`r?`n" | Where-Object { $_ -match 'raise after a failed round' } | ForEach-Object { $_.Trim() }) -join ' ;; ') }
    Check 'explain: on, not set' (Raise-Lines (Explain-Out '' '' '')) 'raise after a failed round: on (relay-defaults.json quality.escalate: not set, so on)'
    Check 'explain: off' (Raise-Lines (Explain-Out '' '' '' 'T-001' { Block '{ "escalate": false }' })) 'raise after a failed round: off (relay-defaults.json quality.escalate)'
    Check 'explain: set on' (Raise-Lines (Explain-Out '' '' '' 'T-001' { Block '{ "escalate": true }' })) 'raise after a failed round: on (relay-defaults.json quality.escalate)'
    Check 'explain: a bad value' (Raise-Lines (Explain-Out '' '' '' 'T-001' { Block '{ "escalate": "no" }' })) 'raise after a failed round: on (relay-defaults.json quality.escalate: not true or false, so on)'
    $script:runCtx = $savedCtx

    # The refiner by level (Run-Pass with the stages themselves stubbed).
    function Run-Stage($st, $label, $next, $context) { $script:ran += $st.Role }
    function Refined([string]$level, [string]$labels, [string]$header = '') {
      Start-Case 'coding' $level; Task $header $labels; $script:ran = @(); $script:job.refined = $false
      Run-Pass @([pscustomobject]@{ Role = 'executor'; Agent = 'claude' }) 'l' ''
      return ($script:ran -join ',')
    }
    $big = 'Labels: kind=logic, size=L, risk=high'; $small = 'Labels: kind=logic, size=S, risk=low'
    Check 'refiner: standard never runs it' (Refined 'standard' $big) 'executor'
    Check 'refiner: max always runs it' (Refined 'max' $small) 'refiner,executor'
    Check 'refiner: high as today (big task yes, small no)' "$(Refined 'high' $big) / $(Refined 'high' $small)" 'refiner,executor / executor'
    Check "refiner: the task's Quality: line counts" "$(Refined 'max' $big 'Quality: standard') / $(Refined '' $small 'Quality: max')" 'executor / refiner,executor'
    Start-Case 'coding'; Task '' $small; $script:qualityNext = 'max'; $script:ran = @(); $script:job.refined = $false
    Run-Pass @([pscustomobject]@{ Role = 'executor'; Agent = 'claude' }) 'l' ''
    Check "refiner: a pending relay quality counts" ($script:ran -join ',') 'refiner,executor'
    $script:qualityNext = ''
  }
  Remove-Item (Join-Path $Folder '.ai\relay') -Recurse -Force -ErrorAction SilentlyContinue
  Task

  Write-Host "`nBad -Quality, and the explain line" -ForegroundColor Cyan
  # -Explain too: even a broken check could then start nothing.
  $r = Invoke-Native (Get-Command powershell).Source @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'ai-relay.ps1'), '-Explain', '-Quality', 'ultra', '-Folder', $Folder) 120
  Check 'bad value: non-zero exit' $r.Code '1'
  Check '... names the three levels' ([bool]($r.Out -match "Bad -Quality 'ultra': use standard, high or max")) 'True'
  Check '... and nothing else happens' "$(Test-Path (Join-Path $Folder '.ai\relay'))/$($r.Out -match 'Model selection')" 'False/False'
  $src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  Check 'explain prints the level and its source' ([bool]($src -match 'Write-Host "  Quality: \$\(\$rq\.level\) \(from \$\(\$rq\.source\)\)"')) 'True'
  Check "the project profile's quality.escalate is checked at start" ([bool]($src -match "Warn-EscalateElsewhere \(Get-ProjectProfile\)\.quality '\.ai/relay-profile\.json quality'")) 'True'
  # T-045: the relaunch builds its options with Get-RunArgs (relay-runresume.ps1), one '-<name> <value>' per entry.
  $kept = & { . (Join-Path $root 'relay-runresume.ps1'); $Quality = 'high'; (Get-RunArgs)['Quality'] }
  Check 'the relaunched relay keeps -Quality' "$kept|$([bool]($src -match 'Get-RelaunchArgv \$psExe'))" 'high|True'   # (T-051: the relaunch argv is built by Get-RelaunchArgv, which uses Get-RunArgs)
} finally {
  Set-Location $root
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed." -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
exit $(if ($script:fail) { 1 } else { 0 })
