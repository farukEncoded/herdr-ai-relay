# Tests for D-037: Antigravity's real quota per model group, unknown resets, the project's deny list and fallback
# order, final chains, waiting instead of silent substitution, and the outside-chain flag.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-fallback.tests.ps1
# The real functions are loaded from ai-relay.ps1; plan quota and agent availability are stubs; nothing calls agy.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

. (Join-Path $root 'relay-select.ps1')
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$skip = @('Agent-Fits', 'Plan-5h', 'Agent-Installed', 'OR-Key', 'Get-ORModels', 'Pick-OpenCodeModel', 'Free-Allowed', 'OR-Budget',
          'Plan-UsedPercent', 'Claude-Cap', 'Notify-User', 'Write-Status', 'Pick-FreeModel', 'Stat-Rows', 'Get-Demoted')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent -isnot [Management.Automation.Language.FunctionMemberAst] }, $true)) {
  if ($f.Name -notin $skip) { try { . ([scriptblock]::Create($f.Extent.Text)) } catch {} }
}
$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra'; terra = 'gpt-6.1-terra'; luna = 'gpt-6-luna' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash'; opus = 'claude-opus-4-6-thinking'; sonnet = 'claude-sonnet-4-6'; 'gpt-oss' = 'gpt-oss-120b-medium' }
  'opencode'    = [ordered]@{ deepseek = 'deepseek/deepseek-v4.1-flash' }
}
$defs = (Get-Content (Join-Path $root 'relay-defaults.json') -Raw) | ConvertFrom-Json
$script:sel = $defs.selection; $script:fb = $defs.fallback; $script:fbOn = $true; $script:defaults = $defs
$script:dominated = @(); $script:agyDefaultRaw = 'gemini-4-hydrogen'; $agy = $null
$script:teamRoles = @(
  [pscustomobject]@{ role = 'executor'; agent = 'claude'; effort = 'high'; once = $false; judge = $false }
  [pscustomobject]@{ role = 'tester';   agent = 'claude'; effort = 'medium'; once = $false; judge = $false }
  [pscustomobject]@{ role = 'reviewer'; agent = 'claude'; effort = 'high'; once = $false; judge = $true })
$script:judgeRole = 'reviewer'
$first = @(); $loopStages = @('executor', 'tester', 'reviewer' | ForEach-Object { [pscustomobject]@{ Role = $_; Agent = 'claude' } })
$script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}; $Effort = 'recommended'; $RunProfile = ''; $HereTerminal = ''; $goalText = 'g'
$script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
$script:overrides = [ordered]@{}; $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
$script:currentTask = ''; $script:relayStart = $null; $script:round = 0; $script:selNoFree = $false
$script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
$script:agents = @{ claude = @('claude'); codex = @('codex'); antigravity = @('agy'); opencode = @('opencode') }
$script:stageTask = $null; $script:stageFinal = $false; $script:stageAgyAllowed = @()
$script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''; explore = $false }
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-fallback-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory $script:usageDir -Force | Out-Null
$script:quotaFile = Join-Path $script:usageDir 'quota.json'
$Folder = Join-Path $tmp 'proj'; New-Item -ItemType Directory (Join-Path $Folder '.ai\tasks') -Force | Out-Null
# Stubs: which agents fit is set per test; OpenRouter and free models are out of the picture.
$script:fitting = @{ claude = $true; codex = $true }
function Agent-Fits([string]$a, [string]$r) { return [bool]$script:fitting[$a] }
function Plan-5h([string]$a) { return @{ used = 80; resets = (Get-Date).AddHours(1) } }
function Plan-UsedPercent([string]$a) { return 10 }
function Claude-Cap([string]$r) { return 75 }
function Agent-Installed([string]$a) { return $true }
function OR-Key { return '' }
function Get-ORModels { return @{} }
function Pick-OpenCodeModel([string]$r) { return '' }
function Pick-FreeModel([string]$r) { return '' }
function Free-Allowed { return $false }
function OR-Budget { return $null }
function Stat-Rows { return @() }
function Get-Demoted([string]$r) { return @{} }
$script:notes = @()
function Notify-User($t, $b, $l, $x) { $script:notes += "$t | $b" }
function Write-Status { }
function Profile([string]$json) { [IO.File]::WriteAllText((Join-Path $Folder '.ai\relay-profile.json'), $json); $script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue }
function Task([string]$id, [string]$head, [string]$lines) { [IO.File]::WriteAllText((Join-Path $Folder ".ai\tasks\$id.md"), "# $id $head`r`n$lines`r`n## Goal`r`nx`r`n") }

try {
  Write-Host "`nAntigravity's real quota (agy -p /usage)" -ForegroundColor Cyan
  # Reset times relative to now (a fixed date in the past made "out" false once it passed: 2026-12-03).
  $iso = { param($d) $d.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
  $otherReset = (Get-Date).AddDays(2).AddSeconds(-(Get-Date).Second)
  $sample = "Gemini Models`tWeekly Limit Remaining`t40%`t$(& $iso (Get-Date).AddDays(5))`r`nGemini Models`tFive Hour Limit Remaining`t97%`t$(& $iso (Get-Date).AddHours(3))`r`nClaude and GPT models`tWeekly Limit Remaining`t0%`t$(& $iso $otherReset)`r`nClaude and GPT models`tFive Hour Limit Remaining`tdisabled"
  $g = Parse-AgyUsage $sample
  Check 'gemini 5 h used' $g.gemini.fiveHour.used 3
  Check 'gemini week used' $g.gemini.week.used 60
  Check 'other week used' $g.other.week.used 100
  Check 'other 5 h disabled' $g.other.fiveHour.disabled 'True'
  Check 'group of a model' ((Agy-Group 'hydrogen'), (Agy-Group 'opus'), (Agy-Group 'gpt-oss') -join ',') 'gemini,other,other'
  Check 'quota keys per group' ((Quota-Key 'antigravity' 'flash'), (Quota-Key 'antigravity' 'sonnet') -join ',') 'antigravity/gemini,antigravity/other'
  $cache = [ordered]@{ at = (Get-Date).ToString('o'); groups = $g }
  [IO.File]::WriteAllText((Join-Path $script:usageDir 'antigravity.json'), ($cache | ConvertTo-Json -Depth 6))
  Check 'gemini group has quota' (Agy-GroupState 'gemini').out 'False'
  $os = Agy-GroupState 'other'
  Check 'Claude/GPT group out' $os.out 'True'
  Check 'out until its real reset' ($os.until.ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) ($otherReset.ToUniversalTime().ToString('yyyy-MM-dd HH:mm'))

  Write-Host "`nNo guessed windows: stale and unknown marks" -ForegroundColor Cyan
  Set-Quota 'antigravity/gemini' ((Get-Date).AddMinutes(60))
  Check 'a guessed mark is overruled by the real quota' (Quota-Out 'antigravity/gemini') ''
  Check '... and removed from quota.json' ((Read-QuotaInfo).ContainsKey('antigravity/gemini')) 'False'
  Check 'the real reset wins for an out group' ((Quota-Out 'antigravity/other').ToUniversalTime().ToString('MM-dd HH:mm')) ($otherReset.ToUniversalTime().ToString('MM-dd HH:mm'))
  Remove-Item (Join-Path $script:usageDir 'antigravity.json')
  function Get-AgyUsage([switch]$Fresh) { return $null }   # no reading: the marks decide
  Set-Quota 'antigravity/gemini' ((Get-Date).AddMinutes(10)) -Unknown
  Check 'unknown reset: out until it is looked at again' ([bool](Quota-Out 'antigravity/gemini')) 'True'
  Check '... flagged unknown' (Read-QuotaInfo)['antigravity/gemini'].unknown 'True'
  Set-Quota 'antigravity/gemini' ((Get-Date).AddSeconds(-5)) -Unknown
  Check 'after the re-check time it may be tried again' (Quota-Out 'antigravity/gemini') ''
  Set-Quota 'claude' ((Get-Date).AddHours(1)); Set-Quota 'antigravity/other' ((Get-Date).AddHours(2))
  Check 'Clear-Quota' (Clear-Quota 'antigravity/other') 'True'
  Check 'other marks stay' ([bool](Quota-Out 'claude')) 'True'
  [void](Clear-Quota 'claude')
  Check 'old plain-string format still read' $(Set-Content $script:quotaFile ('{"codex":"' + (Get-Date).AddHours(1).ToString('o') + '"}'); [bool](Quota-Out 'codex')) 'True'
  Remove-Item $script:quotaFile

  Write-Host "`nModel from Antigravity's status line" -ForegroundColor Cyan
  $dot = [string][char]0x00B7   # the separator Antigravity prints (kept out of this ASCII file)
  Check 'Gemini' (Agy-ScreenModel "stuff`r`n  auto $dot Gemini 4 Hydrogen $dot high $dot 1 task(s) $dot /tasks") 'hydrogen'
  Check 'Claude Opus inside Antigravity' (Agy-ScreenModel "x`r`n  auto $dot Claude Opus 4.6 (Thinking) $dot 1 task(s)") 'opus'
  Check 'no status line' (Agy-ScreenModel 'just output') ''

  Write-Host "`nProject deny list" -ForegroundColor Cyan
  Profile '{ "deny": { "codex": "except asset tasks" } }'
  $script:stageTask = @{ labels = @{ kind = 'assets' }; head = '# T-1 Logo' }
  Check 'codex allowed for an asset task' (Agent-Denied 'codex') ''
  $script:stageTask = @{ labels = @{ kind = 'ui' }; head = '# T-2 Layout' }
  Check 'codex denied for a ui task' ([bool](Agent-Denied 'codex')) 'True'
  $script:stageTask = @{ labels = @{ kind = '' }; head = '# T-3 Favicon and OG images - status: planned' }
  Check 'unlabelled task about images counts as assets' (Agent-Denied 'codex') ''
  $script:stageTask = @{ labels = @{ kind = '' }; head = '# T-4 Review copy' }
  Check 'unlabelled other task: denied' ([bool](Agent-Denied 'codex')) 'True'
  Check 'other agents unaffected' (Agent-Denied 'claude') ''
  Profile '{ "deny": ["opencode"] }'; Check 'a list' ([bool](Agent-Denied 'opencode')) 'True'
  Profile '{ "deny": { "codex": true } }'; Check 'true = always' ([bool](Agent-Denied 'codex')) 'True'
  Profile '{ "deny": { "codex": { "except": ["tests"] } } }'; $script:stageTask = @{ labels = @{ kind = 'tests' }; head = '' }
  Check 'object form' (Agent-Denied 'codex') ''
  Check 'allowed kind: Candidate-Fits lets it through' ([bool]((Candidate-Fits @{ agent = 'codex'; model = 'sol' } 'reviewer') -match 'denied')) 'False'
  Profile '{ "deny": { "codex": "except assets" } }'; $script:stageTask = @{ labels = @{ kind = 'logic' }; head = '' }
  Check 'Candidate-Fits refuses a denied agent' ([bool]((Candidate-Fits @{ agent = 'codex'; model = 'sol' } 'reviewer') -match 'denied')) 'True'

  Write-Host "`nFallback: never a denied agent; the project's order; final chains" -ForegroundColor Cyan
  $script:fitting = @{ claude = $false; codex = $true }
  Profile '{ "deny": { "codex": "except asset tasks" } }'
  $script:stageTask = @{ labels = @{ kind = 'ui' }; head = '' }
  Check 'global list skips denied codex: Antigravity next' ([string](Pick-Agent 'reviewer' 'claude').agent) 'antigravity'
  Profile '{ "deny": { "codex": "except asset tasks", "antigravity": true } }'
  Check 'nothing allowed is free: no fallback at all' ([bool](Pick-Agent 'reviewer' 'claude')) 'False'
  Profile '{ "deny": { "codex": "except asset tasks" }, "fallback": ["claude:sonnet", "agy:hydrogen"] }'
  $p = Pick-Agent 'reviewer' ''
  Check 'project fallback order replaces the global one' "$($p.agent):$($p.model)" 'antigravity:hydrogen'
  Check '... and says so' $p.why 'project fallback (agy:hydrogen)'
  $script:fitting = @{ claude = $true; codex = $true }
  Check 'project fallback: first that fits' "$((Pick-Agent 'reviewer' '').agent)" 'claude'
  $script:stageFinal = $true
  Check 'a final chain allows no fallback' ([bool](Pick-Agent 'reviewer' '')) 'False'
  $script:stageFinal = $false

  Write-Host "`nSelection: final chains and fits" -ForegroundColor Cyan
  $c = Parse-Chain 'claude:opus|claude:sonnet!'
  Check '"!" marks the chain final' (($c | ForEach-Object { $_.final }) -join ',') 'True,True'
  Check '"!" is not part of the model' ($c[1].model) 'sonnet'
  Check 'no "!": not final' ((Parse-Chain 'claude:opus')[0].final) 'False'
  Profile '{ }'
  $script:currentTask = 'T-013'
  Task 'T-013' 'Concierge - status: planned' 'Relay: reviewer=claude:opus!'
  $script:fitting = @{ claude = $false; codex = $true }
  $s = Select-StageModel ([pscustomobject]@{ Role = 'reviewer'; Agent = 'claude' })
  Check 'nothing fits' $s.fits 'False'
  Check 'final chain seen' $script:stageFinal 'True'
  Check 'so no fallback (Bug B: Codex reviewed T-013 twice)' ([bool](Pick-Agent 'reviewer' '')) 'False'
  Check 'why it waits' ([bool](($s.whyNot -join ' ') -match '5-hour limit')) 'True'
  Task 'T-013' 'Concierge - status: planned' 'Relay: reviewer=claude:opus'
  Profile '{ "deny": { "codex": "except asset tasks" } }'
  $s = Select-StageModel ([pscustomobject]@{ Role = 'reviewer'; Agent = 'claude' })
  Check 'not final, codex denied: the next allowed agent' ([string](Pick-Agent 'reviewer' '').agent) 'antigravity'
  $script:fitting = @{ claude = $true; codex = $true }
  Check 'quota back: it fits again' (Select-StageModel ([pscustomobject]@{ Role = 'reviewer'; Agent = 'claude' })).fits 'True'

  Write-Host "`nBug 6/8 (2026-11-28): a denied agent is never in a chain, shown or used" -ForegroundColor Cyan
  $script:fitting = @{ claude = $true; codex = $true }
  Profile '{ "deny": { "codex": "except asset tasks" }, "fallback": ["claude:sonnet", "agy:hydrogen"] }'
  Task 'T-042' 'Positioning - status: planned' "Labels: kind=content, size=L, risk=medium`r`nRelay: executor=codex:sol@high|claude:sonnet@high"
  $script:currentTask = 'T-042'
  $s = Select-StageModel ([pscustomobject]@{ Role = 'executor'; Agent = 'claude' })
  Check 'task chain without codex' $s.chain 'claude:sonnet@high'
  Check 'it says codex was left out' ([bool](($s.info -join ' ') -match 'left out codex:sol@high: codex is denied')) 'True'
  $s = Select-StageModel ([pscustomobject]@{ Role = 'refiner'; Agent = 'claude' })
  Check 'refiner chain from the kind matrix without codex (was claude:opus | codex:sol)' $s.chain 'claude:opus@high'
  $q = Read-QueueTask 'T-042'
  Check 'the queue list never shows codex' ([bool]($q.agents -match 'codex')) 'False'
  Task 'T-041' 'Wave C images - status: planned' "Labels: kind=assets, size=M, risk=low`r`nRelay: executor=codex:sol@high"
  $script:currentTask = 'T-041'
  Check 'an asset task keeps codex (the exception)' (Select-StageModel ([pscustomobject]@{ Role = 'executor'; Agent = 'claude' })).chain 'codex:sol@high'
  $script:currentTask = 'T-042'
  $script:fitting = @{ claude = $false; codex = $true }
  $s = Select-StageModel ([pscustomobject]@{ Role = 'executor'; Agent = 'claude' })
  $fb = Pick-Agent 'executor' ''
  Check 'Claude out: the project fallback, never codex' "$($fb.agent):$($fb.model)" 'antigravity:hydrogen'
  Profile '{ "deny": { "codex": "except asset tasks", "antigravity": true }, "fallback": ["claude:sonnet"] }'
  Check 'nothing allowed free: no substitute (the stage waits)' ([bool](Pick-Agent 'executor' '')) 'False'
  $script:fitting = @{ claude = $true; codex = $true }

  Write-Host "`nStages outside their task's chain are flagged" -ForegroundColor Cyan
  $e = @{ role = 'reviewer'; chainAgents = @('claude'); outsideChain = $false; reason = 'global fallback'; terminal = '' }
  Mark-OutsideChain $e 'codex' 7
  Check 'flagged' $e.outsideChain 'True'
  Check 'you are told' ([bool]($script:notes -match 'outside its task''s chain')) 'True'
  $e2 = @{ role = 'reviewer'; chainAgents = @('claude'); outsideChain = $false; reason = ''; terminal = '' }
  Mark-OutsideChain $e2 'claude' 8
  Check 'same agent: not flagged' $e2.outsideChain 'False'

  Write-Host "`nhc run --bg detection" -ForegroundColor Cyan
  Check 'a visible terminal has a space' ([bool](Get-TerminalSpace '')) 'False'
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host ("`n{0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
