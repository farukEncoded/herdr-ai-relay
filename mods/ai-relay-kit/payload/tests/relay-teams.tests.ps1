# Tests for team-agnostic role behaviour (D-040, T-001).
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-teams.tests.ps1
# No Pester needed. The real functions load from the scripts (ai-relay.ps1's by name, through the parser); quota,
# plan and OpenRouter look-ups are stubs, so nothing here starts an agent or uses the network.
#
# Section 1 (coding golden) pins the Select-StageModel results for the four coding roles in round 0 and round 1.
# It is written and passing BEFORE the refactor, so it proves the coding team behaves exactly as before after it.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
function Throws([string]$name, [scriptblock]$sb) {
  try { & $sb; $script:fail++; Write-Host "  FAIL $name (no error)" -ForegroundColor Red } catch { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
}
function Throws-Re([string]$name, [string]$pat, [scriptblock]$sb) {
  try { & $sb; $script:fail++; Write-Host "  FAIL $name (no error)" -ForegroundColor Red }
  catch { if ($_.Exception.Message -match $pat) { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
          else { $script:fail++; Write-Host "  FAIL $name`n       msg: $($_.Exception.Message)" -ForegroundColor Red } }
}

# ---------- load ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')   # Get-Team calls ConvertTo-TeamRoles
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Quote-Arg', 'Invoke-Native', 'Model-Args', 'Sel-Of', 'Get-ProjectProfile', 'Sel-Budget', 'Find-RunTask',
          'Get-SelLayers', 'Get-RunQuality', 'Get-QualityTable', 'Quality-Refusal', 'Set-StageQuality', 'Candidate-Fits', 'Get-Demoted', 'Select-StageModel', 'OR-BudgetReason', 'Read-QueueTask',
          'Read-SwitchFile', 'Pick-Replacement', 'Get-Tuning', 'Pool-Headroom', 'Planner-Guide', 'Profile-List',
          'Model-ValueText', 'Read-Json', 'Test-SkipPermissions', 'Agent-Denied', 'Default-Of', 'Get-Team',
          'Role-Kind', 'Role-Has', 'Role-MayFree', 'Team-SelectionLabels', 'Team-Labels',
          'Model-OnPlan', 'Plan-Of', 'Plan-Name', 'Get-Subscriptions', 'Agy-Group', 'Agy-GroupName')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) }
}
$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra'; terra = 'gpt-6.1-terra'; luna = 'gpt-6-luna' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash'; opus = 'claude-opus-4-6-thinking'; sonnet = 'claude-sonnet-4-6'; 'gpt-oss' = 'gpt-oss-120b-medium' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3'; deepseek = 'deepseek/deepseek-v4.1-flash'; nemotron = 'nvidia/nemotron-3-ultra-550b-a55b:free' }
}
$script:sel = ((Get-Content (Join-Path $root 'relay-defaults.json') -Raw) | ConvertFrom-Json).selection
$script:dominated = @($script:sel.dominated)
$script:teamRoles = @(
  [pscustomobject]@{ role = 'planner';  agent = 'claude'; effort = 'high';   once = $true;  judge = $false }
  [pscustomobject]@{ role = 'executor'; agent = 'claude'; effort = 'high';   once = $false; judge = $false }
  [pscustomobject]@{ role = 'tester';   agent = 'claude'; effort = 'medium'; once = $false; judge = $false }
  [pscustomobject]@{ role = 'reviewer'; agent = 'claude'; effort = 'high';   once = $false; judge = $true })
$script:judgeRole = 'reviewer'
$first = @(); $loopStages = @('executor', 'tester', 'reviewer' | ForEach-Object { [pscustomobject]@{ Role = $_; Agent = 'claude' } })
$script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{ planner = 'high'; executor = 'high'; tester = 'medium'; reviewer = 'high' }
$Effort = 'recommended'; $RunProfile = ''; $HereTerminal = ''; $goalText = 'test goal'
$script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
$script:overrides = [ordered]@{}; $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
$script:currentTask = ''; $script:relayStart = $null; $script:round = 0; $script:selNoFree = $false
$script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue
function Reset-JobSel { $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = '' } }
Reset-JobSel
$script:gitExe = (Get-Command git | Select-Object -First 1).Source
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-teams-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$Folder = Join-Path $tmp 'proj'; New-Item -ItemType Directory -Path (Join-Path $Folder '.ai\tasks') -Force | Out-Null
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
function Pick-OpenCodeModel([string]$r, [string[]]$s = @()) { if ($script:selNoFree) { return 'deepseek/deepseek-v4.1-flash' }; return 'nvidia/nemotron-3-ultra-550b-a55b:free' }
function Pick-Agent([string]$r, [string]$x) { return @{ agent = 'codex'; model = '' } }
$script:used = @{ claude = 10; codex = 10 }
function Plan-UsedPercent([string]$a) { return [double]$script:used[$a] }
function Claude-Cap([string]$r) { return 75.0 }
$script:tuning = $null; $script:tuningAt = [datetime]::MinValue
$script:rows = @()
function Stat-Rows { return $script:rows }
function Git-Run([string[]]$a) { $r = Invoke-Native $script:gitExe (@('-C', $Folder) + $a) 30; if ($r.Code -ne 0) { throw "git $($a -join ' '): $($r.Err)" }; return $r.Out }
function Task([string]$id, [string]$head, [string]$relay, [string]$body = '') {
  $t = "# $id $head`r`n`r`n" + $(if ($relay) { "$relay`r`n" } else { '' }) + "`r`n## Goal`r`nx`r`n$body"
  [IO.File]::WriteAllText((Join-Path $Folder ".ai\tasks\$id.md"), $t)
}
function Pick([string]$role, [string]$agent = 'claude') { $s = Select-StageModel ([pscustomobject]@{ Role = $role; Agent = $agent }); return (Format-Cand $s) }

try {
  Write-Host "`nCoding golden: round 0 (pinned before the D-040 refactor)" -ForegroundColor Cyan
  Check 'planner  r0' (Pick 'planner')  'claude:opus@high'
  Check 'executor r0' (Pick 'executor') 'claude:sonnet@high'
  Check 'tester   r0' (Pick 'tester')   'claude:sonnet@medium'
  Check 'reviewer r0' (Pick 'reviewer') 'claude:opus@high'

  Write-Host "`nCoding golden: round 1, small fix (step-down pinned before the refactor)" -ForegroundColor Cyan
  Set-Location $Folder; [void](Git-Run @('init', '-q')); [void](Git-Run @('config', 'user.email', 't@t')); [void](Git-Run @('config', 'user.name', 't'))
  New-Item -ItemType Directory (Join-Path $Folder 'src') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $Folder 'src\a.txt'), "one`n"); [void](Git-Run @('add', '-A')); [void](Git-Run @('commit', '-qm', 'base'))
  $script:job.roundBase = (Git-Run @('rev-parse', 'HEAD')).Trim()
  [IO.File]::WriteAllText((Join-Path $Folder 'src\a.txt'), "one`ntwo`n"); [void](Git-Run @('commit', '-qam', 'small fix'))
  $script:round = 1
  Check 'executor r1 never steps down' (Pick 'executor') 'claude:sonnet@high'
  Check 'planner  r1 never steps down' (Pick 'planner')  'claude:opus@high'
  Check 'tester   r1 sonnet -> haiku'   (Pick 'tester')   'claude:haiku@medium'
  Check 'reviewer r1 opus -> sonnet'    (Pick 'reviewer') 'claude:sonnet@high'

  Write-Host "`nRole helpers (D-040)" -ForegroundColor Cyan
  Check 'Infer explicit kind' (Infer-RoleKind 'x' ([pscustomobject]@{ kind = 'check' })) 'check'
  Check 'Infer judge flag'    (Infer-RoleKind 'x' ([pscustomobject]@{ judge = $true })) 'judge'
  Check 'Infer once flag'     (Infer-RoleKind 'x' ([pscustomobject]@{ once = $true })) 'plan'
  Check 'Infer legacy names'  ((@('planner', 'executor', 'tester', 'reviewer') | ForEach-Object { Infer-RoleKind $_ $null }) -join ',') 'plan,build,check,judge'
  Check 'Infer refiner empty' (Infer-RoleKind 'refiner' $null) ''
  Check 'Infer unknown empty' (Infer-RoleKind 'wibble' $null) ''
  Check 'Legacy keys' ((@('plan', 'build', 'check', 'judge', '?') | ForEach-Object { Legacy-KindKey $_ }) -join ',') 'planner,executor,tester,reviewer,'
  Check 'Role-Keys refiner' ((Role-Keys 'refiner' '') -join ',') 'refiner,*'
  Check 'Role-Keys cutter'  ((Role-Keys 'cutter' 'build') -join ',') 'cutter,executor,*'
  Check 'Role-Keys executor' ((Role-Keys 'executor' 'build') -join ',') 'executor,*'
  Check 'Pick-ByRole name first'   (Pick-ByRole ([pscustomobject]@{ editor = 'E'; executor = 'X'; '*' = 'S' }) 'editor' 'build' 'd') 'E'
  Check 'Pick-ByRole legacy next'  (Pick-ByRole ([pscustomobject]@{ executor = 'X'; '*' = 'S' }) 'editor' 'build' 'd') 'X'
  Check 'Pick-ByRole star last'    (Pick-ByRole ([pscustomobject]@{ '*' = 'S' }) 'editor' 'build' 'd') 'S'
  Check 'Pick-ByRole default'      (Pick-ByRole ([pscustomobject]@{ z = 1 }) 'editor' 'build' 'd') 'd'
  Check 'Pick-ByRole hashtable'    (Pick-ByRole @{ executor = 'X' } 'editor' 'build' 'd') 'X'
  Check 'Role-InList legacy' (Role-InList 'editor' 'build' @('executor')) 'True'
  Check 'Role-InList star'   (Role-InList 'editor' 'build' @('*')) 'True'
  Check 'Role-InList no'     (Role-InList 'editor' 'build' @('tester')) 'False'

  Write-Host "`nRole kind inference and validation" -ForegroundColor Cyan
  function Use-Team([string]$json) { $script:defaults = $json | ConvertFrom-Json }
  Use-Team '{"teams":{"legacy":[{"role":"planner","once":true},{"role":"executor"},{"role":"tester"},{"role":"reviewer","judge":true}]}}'
  $tm = Get-Team 'legacy'
  Check 'legacy names give kinds' (($tm | ForEach-Object { $_.kind }) -join ',') 'plan,build,check,judge'
  Use-Team '{"teams":{"jf":[{"role":"b","kind":"build"},{"role":"boss","judge":true}]}}'
  $tm = Get-Team 'jf'
  Check 'judge flag gives judge kind' (($tm | Where-Object role -eq 'boss').kind) 'judge'
  Use-Team '{"teams":{"of":[{"role":"b","kind":"build"},{"role":"p","once":true},{"role":"j","kind":"judge"}]}}'
  $tm = Get-Team 'of'
  Check 'once flag gives plan kind' (($tm | Where-Object role -eq 'p').kind) 'plan'
  Use-Team '{"teams":{"nk":[{"role":"b","kind":"build"},{"role":"director"}]}}'
  $tm = Get-Team 'nk'
  Check 'no judge, untyped last: judge' (($tm | Where-Object role -eq 'director').judge) 'True'
  Check 'and it becomes kind judge' (($tm | Where-Object role -eq 'director').kind) 'judge'
  Use-Team '{"teams":{"nj":[{"role":"b","kind":"build"},{"role":"d","kind":"check"}]}}'
  Throws 'no judge, typed non-judge last: error' { Get-Team 'nj' }
  Use-Team '{"teams":{"nb":[{"role":"p","kind":"plan"},{"role":"j","kind":"judge"}]}}'
  Throws 'no build role: error' { Get-Team 'nb' }
  Use-Team '{"teams":{"tj":[{"role":"b","kind":"build"},{"role":"j1","kind":"judge"},{"role":"j2","kind":"judge"}]}}'
  Throws 'two judges: error' { Get-Team 'tj' }
  Use-Team '{"teams":{"jc":[{"role":"b","kind":"build"},{"role":"x","kind":"build","judge":true}]}}'
  Throws 'judge:true with kind build: error' { Get-Team 'jc' }
  Use-Team '{"teams":{"uk":[{"role":"wibble"},{"role":"b","kind":"build"},{"role":"j","kind":"judge"}]}}'
  Throws-Re 'unknown name: error names team and role' "Team 'uk'.*wibble" { Get-Team 'uk' }

  Write-Host "`nCapabilities, caps override and roleKinds (D-040)" -ForegroundColor Cyan
  Use-Team '{"teams":{"video":[{"role":"producer","kind":"plan"},{"role":"cutter","kind":"build"},{"role":"editor","kind":"build"},{"role":"qc","kind":"check","caps":{"freeModels":false,"trials":false}},{"role":"director","kind":"judge"}]}}'
  $script:teamRoles = Get-Team 'video'
  $script:roleKinds = Merge-RoleKinds $null
  Check 'video kinds' (($script:teamRoles | ForEach-Object { "$($_.role)=$($_.kind)" }) -join ',') 'producer=plan,cutter=build,editor=build,qc=check,director=judge'
  Check 'producer planGuide' (Role-Has 'producer' 'planGuide') 'True'
  Check 'cutter effortFloor' (Role-Has 'cutter' 'effortFloor') 'high'
  Check 'editor commitNudge' (Role-Has 'editor' 'commitNudge') 'True'
  Check 'qc passFail' (Role-Has 'qc' 'passFail') 'True'
  Check 'qc freeModels overridden' (Role-Has 'qc' 'freeModels') 'False'
  Check 'qc trials overridden' (Role-Has 'qc' 'trials') 'False'
  Check 'director stepDown' (Role-Has 'director' 'stepDown') 'True'
  Check 'director freeModels (V3: every kind may)' (Role-Has 'director' 'freeModels') 'True'
  Check 'refiner may take free models (no kind = today)' (Role-MayFree 'refiner') 'True'
  Check 'refiner no kind' (Role-Kind 'refiner') ''
  Check 'refiner no caps' (Role-Has 'refiner' 'planGuide') 'False'
  Check 'unknown role no kind' (Role-Kind 'nobody') ''
  Use-Team '{"teams":{"tt":[{"role":"maker","kind":"build"},{"role":"checker","kind":"check"},{"role":"boss","kind":"judge"}]}}'
  $script:teamRoles = Get-Team 'tt'
  $script:roleKinds = Merge-RoleKinds ('{"check":{"freeModels":false},"build":{"effortFloor":"xhigh"}}' | ConvertFrom-Json)
  Check 'roleKinds cell: check freeModels' (Role-Has 'checker' 'freeModels') 'False'
  Check 'roleKinds cell: build floor' (Role-Has 'maker' 'effortFloor') 'xhigh'
  Check 'roleKinds untouched cell stays' (Role-Has 'checker' 'passFail') 'True'

  Write-Host "`nLookup order: name, then legacy key, then * (D-040)" -ForegroundColor Cyan
  $base = @{ agent = 'claude'; effort = 'medium' }
  $Lo = @{ source = 'task';    roles = @{ editor = (Parse-Chain 'claude:sonnet@high'); executor = (Parse-Chain 'claude:opus@high') } }
  $Ll = @{ source = 'project'; roles = @{ editor = (Parse-Chain 'claude:haiku@low') } }
  $r = Resolve-Role 'editor' @($Lo, $Ll) $base $null (Role-Keys 'editor' 'build')
  Check 'within a layer the exact name beats the legacy key' (Format-Cand $r.candidates[0]) 'claude:sonnet@high'
  $Lo2 = @{ source = 'task'; roles = @{ executor = (Parse-Chain 'claude:sonnet@high') } }
  $r = Resolve-Role 'editor' @($Lo2, $Ll) $base $null (Role-Keys 'editor' 'build')
  Check 'a specific layer legacy key beats a lower exact name' (Format-Cand $r.candidates[0]) 'claude:sonnet@high'
  Check 'and it came from the specific layer' $r.candidates[0].agentFrom 'task'
  $Lp = @{ source = 'task'; roles = @{ planner = (Parse-Chain 'claude:opus@high') } }
  $r = Resolve-Role 'refiner' @($Lp) $base $null (Role-Keys 'refiner' '')
  Check 'the refiner never falls back to a planner chain' $r.candidates[0].agentFrom 'team'
  Check 'refiner uses only the base agent' (Format-Cand $r.candidates[0]) 'claude@medium'

  Write-Host "`nTuner/report group by role kind (D-040)" -ForegroundColor Cyan
  . (Join-Path $root 'tools\selection-tuner.ps1') -LibOnly
  $fx = @(
    [pscustomobject]@{ kind = 'content'; role = 'tester'; agent = 'claude'; model = 'claude-sonnet-5-5'; state = 'done'; judge = $false; verdict = ''; stalled = $false; cost = 0.1; minutes = 5; relay = 'r'; task = 'T1'; round = 0; n = 1 },
    [pscustomobject]@{ kind = 'content'; role = 'qc'; roleKind = 'check'; agent = 'claude'; model = 'claude-sonnet-5-5'; state = 'done'; judge = $false; verdict = ''; stalled = $false; cost = 0.1; minutes = 5; relay = 'r'; task = 'T2'; round = 0; n = 2 },
    [pscustomobject]@{ kind = 'content'; role = 'cutter'; roleKinds = ([pscustomobject]@{ cutter = 'build' }); agent = 'claude'; model = 'claude-sonnet-5-5'; state = 'done'; judge = $false; verdict = ''; stalled = $false; cost = 0.1; minutes = 5; relay = 'r'; task = 'T3'; round = 0; n = 3 }
  )
  $u = Get-Units $fx @()
  Check 'a legacy tester row groups under tester' ($u['content|tester|claude:sonnet'].n) 2
  Check 'a video qc row shares check evidence' ($u['content|tester|claude:sonnet'].n) 2
  Check 'roleKinds cutter groups under executor' ($u['content|executor|claude:sonnet'].n) 1
  Check 'a kind-less role keeps its own name' (Role-KindKey ([pscustomobject]@{ role = 'refiner' })) 'refiner'

  # ---------- tester: video team ~ coding team, through the real functions ----------
  Write-Host "`nEquivalence: video roles behave as their coding pairs (D-040)" -ForegroundColor Cyan
  . (Join-Path $root 'relay-select.ps1')   # the tuner's -LibOnly load above redefines Infer-RoleKind/Legacy-KindKey
  foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($f.Name -in @('Plan-Stage', 'New-AgentLaunch', 'Pick-AgyModel', 'Pick-TrialModel', 'Pick-OpenCodeModel',
                      'Run-Pass', 'Get-BuildSkip', 'Fb-Of', 'Oc-Of')) { . ([scriptblock]::Create($f.Extent.Text)) }
  }
  $full = Get-Content (Join-Path $root 'relay-defaults.json') -Raw | ConvertFrom-Json
  $full.teams | Add-Member -NotePropertyName video -NotePropertyValue (('{"v":[{"role":"producer","kind":"plan","effort":"high"},{"role":"cutter","kind":"build","effort":"high"},{"role":"editor","kind":"build","effort":"high"},{"role":"qc","kind":"check","effort":"medium"},{"role":"director","kind":"judge","effort":"high"}]}' | ConvertFrom-Json).v) -Force
  $script:defaults = $full
  $script:sel = $full.selection; $script:fb = $full.fallback; $script:oc = $full.opencode; $script:fbOn = $true; $script:fbMaxWait = 30
  $script:roleKinds = Merge-RoleKinds $full.roleKinds
  $script:agents = @{ claude = @('claude'); codex = @('codex') }
  function Model-Args($a, $m) { return @() }
  $script:stageFinal = $false; $script:stageAgyAllowed = @()
  $codingTeam = Get-Team 'coding'; $videoTeam = Get-Team 'video'
  function As-Team($t) {
    $script:teamRoles = $t
    foreach ($x in $script:teamRoles) { $x.agent = 'claude' }
    $script:judgeRole = [string](@($t | Where-Object judge)[0].role)
  }
  $pairs = @(@('producer', 'planner'), @('cutter', 'executor'), @('editor', 'executor'), @('qc', 'tester'), @('director', 'reviewer'))
  function Same([string]$name, [scriptblock]$sb) {
    foreach ($p in $pairs) {
      As-Team $codingTeam; $want = "$(& $sb $p[1])"
      As-Team $videoTeam;  $got = "$(& $sb $p[0])"
      Check "$name : $($p[0]) ~ $($p[1])" $got $want
    }
  }
  $caps = @('effortFloor', 'lowerEffort', 'passFail', 'escalateOnMiss', 'freeModels', 'basicModels', 'trials', 'stepDown',
            'skipWhenDone', 'refinerBefore', 'commitNudge', 'explore', 'planGuide', 'queuePlanner')
  Same 'caps' { param($r) ($caps | ForEach-Object { "$_=$([bool](Role-Has $r $_))" }) -join ' ' }
  Same 'commit nudge list' { param($r) [bool](Role-Has $r 'commitNudge') -and (Role-InList $r (Role-Kind $r) @($script:sel.commitNudgeRoles)) }
  Same 'effort floor (launch)' { param($r) (New-AgentLaunch 'claude' $r '' 'low' 'm').effort }
  $script:used.claude = 90
  foreach ($rd in 0, 1) {
    $script:round = $rd
    Same "near-limit lowering r$rd" { param($r) (Plan-Stage ([pscustomobject]@{ Role = $r; Agent = 'claude' }) '' 'high').effort }
  }
  $script:used.claude = 10

  function Quota-Out([string]$k) { if ($k -match 'gpt-oss') { return $null } return (Get-Date).AddHours(1) }
  Same 'basic Antigravity models' { param($r) Pick-AgyModel $r }
  function Quota-Out([string]$k) { return $null }

  $full.scout | Add-Member -NotePropertyName trialEvery -NotePropertyValue 1 -Force
  $freeId = 'nvidia/nemotron-3-ultra-550b-a55b:free'
  [IO.File]::WriteAllText((Join-Path $script:usageDir 'model-scout.json'), ('{"roles":{"tester":{"trial":"' + $freeId + '"}}}'))
  $script:selNoFree = $false
  Same 'trial pick' { param($r) Pick-TrialModel $r }

  $script:round = 1; Reset-JobSel; $script:job.roundBase = (Git-Run @('rev-parse', 'HEAD~1')).Trim()
  Same 'step-down r1' { param($r) Pick $r }
  Reset-JobSel; $script:job.testerEscalate = $true
  Same 'escalation after a miss' { param($r) Pick $r }

  # Exploration: a low-risk small task, every = 1, round 0.
  $script:round = 0; $script:currentTask = 'T-900'
  Task 'T-900' 'low risk' '' "`r`nLabels: size=S, risk=low`r`n"
  $script:sel.explore.every = 1
  Same 'exploration' { param($r) Reset-JobSel; Pick $r }

  # Criterion 5 (tester, fix round): name, then legacy key, then * for the floors, escalate and lowerEffortRoles.
  Write-Host "`nLookup order through the real stage pick: floors, escalate, lowerEffortRoles" -ForegroundColor Cyan
  As-Team $videoTeam
  function J([string]$s) { return ($s | ConvertFrom-Json) }
  $keepExFloor = $script:sel.explore.floor
  $script:sel.explore.floor = J '{"cutter":{"claude":"sonnet"},"executor":{"claude":"haiku"}}'
  Reset-JobSel; Check 'explore floor: the exact name beats the legacy key' (Pick 'cutter') 'claude:sonnet@high'
  Reset-JobSel; Check 'explore floor: no own floor takes the legacy key' (Pick 'editor') 'claude:haiku@high'
  $script:sel.explore.floor = J '{"*":{"claude":"sonnet"}}'
  Reset-JobSel; Check 'explore floor: * last' (Pick 'editor') 'claude:sonnet@high'
  $script:sel.explore.floor = $keepExFloor
  $script:currentTask = ''
  $script:round = 1; $keepFloor = $script:sel.stepDown.floor
  $script:sel.stepDown.floor = J '{"qc":{"claude":"sonnet"},"tester":{"claude":"haiku"}}'
  Reset-JobSel; $script:job.roundBase = (Git-Run @('rev-parse', 'HEAD~1')).Trim()
  Check 'stepDown floor: the exact name beats the legacy key' (Pick 'qc') 'claude:sonnet@medium'
  $script:sel.stepDown.floor = J '{"tester":{"claude":"sonnet"},"*":{"claude":"haiku"}}'
  Check 'stepDown floor: the legacy key beats *' (Pick 'qc') 'claude:sonnet@medium'
  $script:sel.stepDown.floor = J '{"*":{"claude":"sonnet"}}'
  Check 'stepDown floor: * last' (Pick 'qc') 'claude:sonnet@medium'
  $script:sel.stepDown.floor = $keepFloor
  $keepEsc = $script:sel.escalate
  Reset-JobSel; $script:job.testerEscalate = $true
  $script:job.missedModels = @('claude:sonnet', 'claude:claude-sonnet-5-5')   # escalate applies once every candidate missed
  $script:sel.escalate = J '{"qc":"claude:opus@high","tester":"claude:haiku@low","*":"claude:fable@max"}'
  Check 'escalate: the exact name beats the legacy key' (Pick 'qc') 'claude:opus@high'
  $script:sel.escalate = J '{"tester":"claude:opus@medium","*":"claude:fable@max"}'
  Check 'escalate: the legacy key beats *' (Pick 'qc') 'claude:opus@medium'
  $script:sel.escalate = J '{"*":"claude:fable@max"}'
  Check 'escalate: * last' (Pick 'qc') 'claude:fable@max'
  $script:sel.escalate = $keepEsc
  $script:round = 0; Reset-JobSel; $script:used.claude = 90
  $keepLer = $script:fb.lowerEffortRoles
  $low = { param($r) (Plan-Stage ([pscustomobject]@{ Role = $r; Agent = 'claude' }) '' 'high').effort }
  $script:fb.lowerEffortRoles = @('qc')
  Check 'lowerEffortRoles: the exact name qualifies' (& $low 'qc') 'medium'
  $script:fb.lowerEffortRoles = @('*')
  Check 'lowerEffortRoles: * qualifies a check role' (& $low 'qc') 'medium'
  Check 'lowerEffortRoles: * does not give a build role the cap' (& $low 'cutter') 'high'
  $script:fb.lowerEffortRoles = @('executor')
  Check 'lowerEffortRoles: a list without qc or tester leaves qc' (& $low 'qc') 'high'
  $script:fb.lowerEffortRoles = $keepLer; $script:used.claude = 10

  # Refiner before the FIRST build role only.
  Reset-JobSel
  function Read-TaskInfo($f, $id) { return @{ id = 'T-901'; labels = @{ size = 'L'; risk = 'high'; kind = '' } } }
  function Find-RunTask { return 'T-901' }
  function Needs-Refiner($l, $s) { return $true }
  function Test-ExecutorDone($f, $i, $g) { return $false }
  function Run-Stage($st, $label, $next, $context) { $script:ran += "$($st.Role)>$next" }
  As-Team $videoTeam; $script:ran = @(); $script:job.refined = $false
  Run-Pass @('cutter', 'editor', 'qc' | ForEach-Object { [pscustomobject]@{ Role = $_; Agent = 'claude' } }) 'l' ''
  Check 'one refiner, before cutter only' ($script:ran -join ' ') 'refiner>cutter cutter>editor editor>qc qc>next agent or the user'

  # V5: two build roles; skip-when-done is decided once per pass, at the first build role.
  function Needs-Refiner($l, $s) { return $false }
  function Test-ExecutorDone($f, $i, $g) { return [bool]$script:built }
  function Run-Stage($st, $label, $next, $context) {
    if (Get-BuildSkip $st.Role) { $script:ran += "$($st.Role)=skip" }
    else { $script:ran += "$($st.Role)=run"; if (Role-Has $st.Role 'skipWhenDone') { $script:built = $true } }
  }
  $vStages = @('cutter', 'editor', 'qc' | ForEach-Object { [pscustomobject]@{ Role = $_; Agent = 'claude' } })
  $script:round = 0; $script:built = $false; $script:ran = @(); Reset-JobSel
  Run-Pass $vStages 'l' ''
  Check 'V5: cutter commits, the editor still runs' ($script:ran -join ' ') 'cutter=run editor=run qc=run'
  $script:built = $true; $script:ran = @(); Reset-JobSel
  Run-Pass $vStages 'l' ''
  Check 'V5: build done before the pass: both build roles skipped' ($script:ran -join ' ') 'cutter=skip editor=skip qc=run'
  $script:built = $true; $script:ran = @(); $script:round = 1; Reset-JobSel
  Run-Pass $vStages 'l' ''
  Check 'V5: fix rounds never skip' ($script:ran -join ' ') 'cutter=run editor=run qc=run'
  $script:round = 0
  # Tester (fix round): the first build role may be outside skip-when-done (switched, or the cap turned off). Its own
  # commit must still not skip the build role after it.
  $script:overrides['cutter'] = @{ chain = @(); scope = 'run' }
  $script:built = $false; $script:ran = @(); Reset-JobSel
  Run-Pass $vStages 'l' ''
  Check "V5: 'relay switch cutter=...' does not get the editor skipped" ($script:ran -join ' ') 'cutter=run editor=run qc=run'
  $script:overrides.Remove('cutter')
  $cutter = @($script:teamRoles | Where-Object role -eq 'cutter')[0]; $cutter.caps = @{ skipWhenDone = $false }
  function Run-Stage($st, $label, $next, $context) {
    if (Get-BuildSkip $st.Role) { $script:ran += "$($st.Role)=skip" }
    else { $script:ran += "$($st.Role)=run"; if ((Role-Kind $st.Role) -eq 'build') { $script:built = $true } }
  }
  $script:built = $false; $script:ran = @(); Reset-JobSel
  Run-Pass $vStages 'l' ''
  Check 'V5: cutter with skipWhenDone=false does not get the editor skipped' ($script:ran -join ' ') 'cutter=run editor=run qc=run'
  $cutter.caps = @{}
  As-Team $codingTeam; $script:built = $true; $script:ran = @(); Reset-JobSel
  Run-Pass @('executor', 'tester' | ForEach-Object { [pscustomobject]@{ Role = $_; Agent = 'claude' } }) 'l' ''
  Check 'V5: coding executor still skipped when done' ($script:ran -join ' ') 'executor=skip tester=run'

  Write-Host "`nCaps overrides and lookups have an effect" -ForegroundColor Cyan
  As-Team $videoTeam
  $qc = @($script:teamRoles | Where-Object role -eq 'qc')[0]; $qc.caps = @{ freeModels = $false; trials = $false }
  $script:selNoFree = $false
  Check 'qc trials=false: no trial model' (Pick-TrialModel 'qc') ''
  $script:oc.models.tester = @($freeId, 'deepseek/deepseek-v4.1-flash')
  $qc.caps = @{}
  Check 'control: qc with the cap on gets the free model' (Pick-OpenCodeModel 'qc') $freeId
  $qc.caps = @{ freeModels = $false; trials = $false }
  Check 'qc freeModels=false: OpenCode picks no free model' ([bool]((Pick-OpenCodeModel 'qc') -like '*:free')) 'False'
  Check 'qc freeModels=false: a free candidate does not fit' ([bool]((Candidate-Fits @{ agent = 'opencode'; model = $freeId } 'qc') -like '*freeModels*')) 'True'
  Check 'V4: refiner (no opencode.models key) falls back to the tester chain' (Pick-OpenCodeModel 'refiner') $freeId
  $vRole = @{ role = 'scribe'; kind = 'build'; agent = 'opencode' }; $script:teamRoles += [pscustomobject]$vRole
  Check 'V4: a team role missing from opencode.models gets the build chain' ([bool](Pick-OpenCodeModel 'scribe')) 'True'
  $script:teamRoles = @($script:teamRoles | Where-Object role -ne 'scribe')
  $qc.caps = @{}
  $tok = '{"executor":3000000,"tester":1500000}' | ConvertFrom-Json
  $lv = @{ 'x/y' = [pscustomobject]@{ inPrice = 1.0; outPrice = 1.0; cachePrice = 0 } }
  Check 'typicalTokens: editor falls back to executor' (Estimate-ORCost 'x/y' 'editor' @() $lv $tok (Role-Kind 'editor')) (Estimate-ORCost 'x/y' 'executor' @() $lv $tok)
  Check 'typicalTokens: qc falls back to tester' (Estimate-ORCost 'x/y' 'qc' @() $lv $tok (Role-Kind 'qc')) (Estimate-ORCost 'x/y' 'tester' @() $lv $tok)
  Check 'typicalTokens: no kind, unknown role = 2M tokens (old callers)' (Estimate-ORCost 'x/y' 'editor' @() $lv $tok) 2.04

  $dump = { param($t) ($t.Keys | ForEach-Object { $k = $_; "$k(" + (($t[$k].Keys | Sort-Object | ForEach-Object { "$_=$(if ($_ -eq 'lowerEffort') { "$($t[$k][$_].floor)/$([bool]$t[$k][$_].fixRoundsOnly)" } else { $t[$k][$_] })" }) -join ';') + ')' }) -join ' ' }
  # The documented roleKinds block lives in the kit's relay-defaults.json (the user's own file needs none).
  $kitDef = Join-Path $root 'mod\ai-relay-kit\mods\ai-relay-kit\payload\relay-defaults.json'
  if (Test-Path $kitDef) {
    $kitRk = (Get-Content $kitDef -Raw | ConvertFrom-Json).roleKinds
    Check 'kit relay-defaults.json has roleKinds' ([bool]$kitRk) 'True'
    Check 'kit relay-defaults.json roleKinds equals the built-in table' (& $dump (Merge-RoleKinds $kitRk)) (& $dump (Merge-RoleKinds $null))
  }
  Check 'relay-defaults.json without roleKinds equals the built-in table' (& $dump (Merge-RoleKinds $full.roleKinds)) (& $dump (Merge-RoleKinds $null))
  $am = '{"claude":{"editor":"haiku","executor":"opus","*":"sonnet"}}' | ConvertFrom-Json
  foreach ($c in @(@('editor', 'build', 'haiku'), @('cutter', 'build', 'opus'), @('qc', 'check', 'sonnet'), @('refiner', '', 'sonnet'))) {
    $x = Resolve-Role $c[0] @() @{ agent = 'claude'; effort = 'high' } $am (Role-Keys $c[0] $c[1])
    Check "agentModels order: $($c[0])" $x.candidates[0].model $c[2]
  }

  $script:defaults = '{"teams":{"typo":[{"role":"b","kind":"build"},{"role":"c","kind":"chekc"},{"role":"j","kind":"judge"}]}}' | ConvertFrom-Json
  Throws 'a misspelled kind is an error' { Get-Team 'typo' }
  Throws-Re 'the error names team, role and kind' "Team 'typo'.*'c'.*'chekc'" { Get-Team 'typo' }
  $script:defaults = '{"teams":{"capt":[{"role":"b","kind":"build","caps":{"freeModel":false}},{"role":"j","kind":"judge"}]}}' | ConvertFrom-Json
  $wv = @(Get-Team 'capt' 3>&1 | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
  Check 'a misspelled cap warns' ([bool]("$wv" -match "unknown cap 'freeModel'")) 'True'

  # L1 (marketing live run, 3 Dec): the strategist wrote 'Kind: content'; the creative and director must keep the
  # team's own agent (codex), because selection.kinds are code kinds and only selectionLabels teams use them.
  $script:defaults = $full; $oldTeam = $script:Team; $script:round = 0; $script:overrides = [ordered]@{}
  $full.teams | Add-Member -NotePropertyName marketing -NotePropertyValue (('{"v":[{"role":"strategist","kind":"plan","agent":"claude","effort":"high"},{"role":"creative","kind":"build","agent":"codex","effort":"high"},{"role":"director","kind":"judge","agent":"codex","effort":"high"}]}' | ConvertFrom-Json).v) -Force
  function Read-TaskInfo($f, $id) { return @{ id = 'T-901'; labels = @{ size = 'M'; risk = 'low'; kind = 'content' } } }
  $script:teamRoles = Get-Team 'marketing'; $script:judgeRole = 'director'; $script:Team = 'marketing'; Reset-JobSel
  Check 'L1: marketing creative keeps codex despite Kind: content' ((Pick 'creative' 'codex') -like 'codex*') 'True'
  Check 'L1: marketing director keeps codex despite Kind: content' ((Pick 'director' 'codex') -like 'codex*') 'True'
  $fs = Select-StageModel ([pscustomobject]@{ Role = 'creative'; Agent = 'codex' })
  Check 'F1: a marketing stage records no task kind (the tuner never learns from it)' "[$($fs.labels.kind)]" '[]'
  Check 'F1: size and risk are still recorded' "$($fs.labels.size)/$($fs.labels.risk)" 'M/low'
  $script:teamRoles = Get-Team 'coding'; foreach ($x in $script:teamRoles) { $x.agent = 'codex' }; $script:judgeRole = 'reviewer'; $script:Team = 'coding'; Reset-JobSel
  # (Only the agent is pinned: the content chain is claude, and step-down/exploration may move the model within it.)
  Check 'L1 control: the coding executor still takes the content kind chain' ((Pick 'executor' 'codex') -like 'claude:*') 'True'
  Check 'F1 control: a coding stage still records its task kind' (Select-StageModel ([pscustomobject]@{ Role = 'executor'; Agent = 'codex' })).labels.kind 'content'
  function Read-TaskInfo($f, $id) { return @{ id = 'T-901'; labels = @{ size = 'M'; risk = 'low'; kind = '' } } }
  Check 'L1 control: no kind, the coding executor keeps codex' ((Pick 'executor' 'codex') -like 'codex*') 'True'
  $script:Team = $oldTeam

  # V11: a non-coding team's planner guide asks for size and risk only (no code kinds to invent).
  $script:defaults = $full; $oldTeam = $script:Team
  $script:Team = 'video'; $gv = Planner-Guide
  Check 'V11: non-coding guide asks size and risk' ([bool]($gv -match 'Labels: size=<S\|M\|L>, risk=<low\|medium\|high>')) 'True'
  Check 'V11: non-coding guide asks no kind label' ([bool]($gv -match 'kind=<kind>')) 'False'
  $script:Team = 'coding'; $gc = Planner-Guide
  Check 'V11: coding guide still asks the kind label' ([bool]($gc -match 'Labels: kind=<kind>')) 'True'
  $script:Team = $oldTeam
} finally {
  Set-Location $root
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host ("`n{0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
