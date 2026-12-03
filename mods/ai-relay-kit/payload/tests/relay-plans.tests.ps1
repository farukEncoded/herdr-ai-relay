# Tests for D-042 (relay bugs of 2026-12-03 from a client project, and the plan-aware relay): quota waits judged from
# fresh numbers and handed down the stage's chain (B1), the quota-wait cap (B2), no nudges into menus (B3), STOP during
# a wait and dead relays (B4), WIP commits without older dirty files (B5), the queue's task (B6), and subscriptions.json
# (models not on a plan, chains on one quota, stale numbers shown as unknown).
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-plans.tests.ps1
# The real functions are loaded from ai-relay.ps1; Herdr (hc), plan numbers and agents are stubs; nothing calls agy.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

. (Join-Path $root 'relay-select.ps1')
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$skip = @('Agent-Fits', 'Agent-Installed', 'OR-Key', 'Get-ORModels', 'Pick-OpenCodeModel', 'Free-Allowed', 'OR-Budget',
          'Notify-User', 'Write-Status', 'Pick-FreeModel', 'Stat-Rows', 'Get-Demoted', 'Get-PlanUsage', 'Get-AgyUsage',
          'Send-Agent', 'Start-Takeover', 'Switch-AgyModel', 'Find-Exe', 'Herdr')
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
$script:fbWait = 20; $script:fbMaxWait = 30; $script:quotaWaitMax = 60
$script:dominated = @(); $script:agyDefaultRaw = 'gemini-4-hydrogen'; $agy = $null
$script:teamRoles = @([pscustomobject]@{ role = 'executor'; agent = 'codex'; effort = 'high'; once = $false; judge = $false })
$script:judgeRole = 'reviewer'
$first = @(); $loopStages = @([pscustomobject]@{ Role = 'executor'; Agent = 'codex' })
$script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}; $Effort = 'recommended'; $RunProfile = ''; $HereTerminal = ''; $goalText = 'g'
$script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
$script:overrides = [ordered]@{}; $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
$script:currentTask = ''; $script:relayStart = $null; $script:round = 0; $script:selNoFree = $false
$script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
$script:agents = @{ claude = @('claude'); codex = @('codex'); antigravity = @('agy'); opencode = @('opencode') }
$script:stageTask = $null; $script:stageFinal = $false; $script:stageAgyAllowed = @()
$script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''; explore = $false }
$script:history = New-Object System.Collections.ArrayList; $script:queueList = New-Object System.Collections.ArrayList
$script:stageWaitMin = 0.0; $script:menuNoted = @{}; $script:replWhy = @()
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-plans-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory $script:usageDir -Force | Out-Null
$script:quotaFile = Join-Path $script:usageDir 'quota.json'
$script:subsFile = Join-Path $tmp 'subscriptions.json'; $script:subs = $null
$Folder = Join-Path $tmp 'proj'; $relayDir = Join-Path $Folder '.ai\relay'; New-Item -ItemType Directory (Join-Path $Folder '.ai\tasks'), $relayDir -Force | Out-Null
$stopFile = Join-Path $relayDir 'STOP'
$script:gitExe = (Get-Command git | Select-Object -First 1).Source

# Stubs: which Claude/Codex plans fit is set per test; agents installed; no OpenRouter.
$script:fitting = @{ claude = $true; codex = $true }
function Agent-Fits([string]$a, [string]$r) { return [bool]$script:fitting[$a] }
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
function Find-Exe([string]$n, [string[]]$d) { return 'hc' }
function Start-Sleep { }
function Switch-AgyModel([string]$t, [string]$s) { return $false }
function Herdr([string[]]$a) { return [pscustomobject]@{ spaces = @() } }
# Plan numbers: what Get-PlanUsage returns now (the real one reads ~/.codex and usage/claude.json).
$script:planUsage = [ordered]@{}
function Get-PlanUsage { return $script:planUsage }
function Get-AgyUsage([switch]$Fresh) { return (Read-Json (Join-Path $script:usageDir 'antigravity.json')) }
# Herdr: the screen and status of the stage terminal; what was typed into it; who took over.
$script:screen = ''; $script:hcState = 'idle'; $script:sent = @(); $script:takeover = $null
$script:realNative = ${function:Invoke-Native}
function Invoke-Native([string]$exe, [string[]]$argList, [int]$timeoutSec = 60) {
  if ($exe -ne 'hc') { return (& $script:realNative $exe $argList $timeoutSec) }
  if ($argList[0] -eq 'read') { return @{ Code = 0; Out = $script:screen; Err = '' } }
  if ($argList[0] -eq 'get') { return @{ Code = 0; Out = (@{ status = @{ state = $script:hcState; msg = '' } } | ConvertTo-Json -Compress); Err = '' } }
  return @{ Code = 0; Out = ''; Err = '' }
}
function Send-Agent([string]$terminal, [string]$text) { $script:sent += $text }
function Start-Takeover($terminal, $kind, $entry, $st, $i, $msg, $p, $why) { $script:takeover = @{ p = $p; why = $why }; Close-QuotaWait; return 't-new' }
function Agy-Cache([double]$geminiUsed, [switch]$NoOther) {
  $g = [ordered]@{ gemini = [ordered]@{ fiveHour = @{ used = $geminiUsed; resets = (Get-Date).AddHours(3).ToString('o') }; week = @{ used = 37; resets = (Get-Date).AddDays(5).ToString('o') } } }
  if (-not $NoOther) { $g.other = [ordered]@{ week = @{ used = 10; resets = (Get-Date).AddDays(5).ToString('o') } } }
  [IO.File]::WriteAllText((Join-Path $script:usageDir 'antigravity.json'), (([ordered]@{ at = (Get-Date).ToString('o'); groups = $g }) | ConvertTo-Json -Depth 6))
}
function New-Entry([string]$agent, [string]$model, [string]$chain) {
  return [ordered]@{ n = 17; role = 'executor'; agent = $agent; model = $model; effort = 'high'; switches = @(); chain = $chain; state = 'running' }
}
$st = [pscustomobject]@{ Role = 'executor'; Agent = 'codex' }
# A Codex screen that still shows the usage-limit message from hours ago, the agent idle at its prompt.
$sq = [string][char]0x25A0; $dot = [string][char]0x00B7; $mk = [string][char]0x203A
$codexLimit = @(
  '> Running the Playwright suite for T-049 ...',
  "$sq You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), or try again later.",
  '',
  '> ',
  "  gpt-6.2-sol high  $dot  100% context left") -join "`n"
$codexMenu = @(
  "$sq You've hit your usage limit.",
  '  Approaching rate limits',
  '  Switch to gpt-6-luna for lower credit usage?',
  "$mk 1. Switch to gpt-6-luna",
  '  2. Keep current model',
  '  3. Keep current model (never show again)',
  '  Press enter to confirm or esc to go back') -join "`n"

try {
  Write-Host "`nB1: an old limit message on screen; fresh numbers decide" -ForegroundColor Cyan
  Reset-Watch
  $lines = @($codexLimit -split "`n")
  $s1 = Test-QuotaSignal $codexLimit 'idle' '' 'codex' $false $script:watch.seen $false $lines
  Check 'first time: a limit' $s1.isLimit 'True'
  foreach ($k in $s1.lineCounts.Keys) { $script:watch.seen["L:$k"] = $s1.lineCounts[$k] }   # the relay acted on it
  Check 'the same message still on screen later: not a new limit' (Test-QuotaSignal $codexLimit 'idle' '' 'codex' $false $script:watch.seen $false $lines).isLimit 'False'
  $again = $codexLimit + "`n> carry on`n$sq You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), or try again later."
  Check 'a second, new limit message: a limit again' (Test-QuotaSignal $again 'idle' '' 'codex' $false $script:watch.seen $false @($again -split "`n")).isLimit 'True'

  # Stage 17 of 3 Dec: waiting since 01:49 on the old message; the 09:20 reading showed Codex's 5-hour window at 3 %.
  Agy-Cache 5
  $script:screen = $codexLimit; $script:hcState = 'idle'; $script:sent = @(); $script:takeover = $null
  Reset-Watch; $w = $script:watch
  $s0 = Test-QuotaSignal $codexLimit 'idle' '' 'codex' $false $w.seen $false $lines; foreach ($k in $s0.lineCounts.Keys) { $w.seen["L:$k"] = $s0.lineCounts[$k] }
  $w.limit = $true; $w.limitSince = (Get-Date).AddMinutes(-40); $w.limitNudge = (Get-Date).AddMinutes(-10); $w.handoverAfter = (Get-Date).AddMinutes(30)
  $script:planUsage = [ordered]@{ codex = [ordered]@{ fiveHour = @{ used = 3; resets = (Get-Date).AddHours(4).ToString('o') }; week = @{ used = 45; resets = (Get-Date).AddDays(6).ToString('o') }; at = (Get-Date).AddMinutes(-2).ToString('o'); plan = 'Plus' } }
  $script:stageFinal = $true
  $e = New-Entry 'codex' 'gpt-6.2-sol' 'codex:sol@high | antigravity:hydrogen@high'
  $r = Check-StageQuota 't1' 'codex' $e $st 17 'msg' $false
  Check 'fresh numbers show quota: the agent is told to carry on within one check' ([bool](@($script:sent) -match 'limit has reset').Count) 'True'
  Check '... no takeover needed' ([bool]$script:takeover) 'False'
  Check 'Limit-StateNow: a reading after the limit with 3 % = over' (Limit-StateNow 'codex' (Get-Date).AddMinutes(-40) $null $script:planUsage) 'over'
  Check '... a reading from before the limit = unknown' (Limit-StateNow 'codex' (Get-Date) $null $script:planUsage) 'unknown'
  Check '... the reset time it showed has passed = over' (Limit-StateNow 'codex' (Get-Date) (Get-Date).AddMinutes(-1) $null) 'over'
  $hi = [ordered]@{ codex = [ordered]@{ fiveHour = @{ used = 100; resets = '' }; at = (Get-Date).ToString('o') } }
  Check '... a fresh reading at 100 % = on' (Limit-StateNow 'codex' (Get-Date).AddMinutes(-5) $null $hi) 'on'

  # No fresh numbers: the stage's own (final) chain hands over to Antigravity, which has quota.
  $script:sent = @(); $script:takeover = $null
  $script:planUsage = [ordered]@{ codex = [ordered]@{ fiveHour = @{ used = 60; resets = '' }; at = (Get-Date).AddHours(-1).ToString('o') } }
  $w.qchecked = [datetime]::MinValue; $w.handoverAfter = (Get-Date).AddSeconds(-5)
  $r = Check-StageQuota 't1' 'codex' $e $st 17 'msg' $false
  Check 'no fresh numbers: the next member of the final chain takes over' "$r/$($script:takeover.p.agent)" 't-new/antigravity'
  Check '... named as the chain member' ([bool]($script:takeover.p.why -match 'chain')) 'True'

  # The same on the very first sight of the limit (reset time unknown): no waiting at all.
  $script:takeover = $null; Reset-Watch; Remove-Item $script:quotaFile -ErrorAction SilentlyContinue
  $r = Check-StageQuota 't1' 'codex' (New-Entry 'codex' 'gpt-6.2-sol' 'codex:sol@high | antigravity:hydrogen@high') $st 17 'msg' $false
  Check 'first sight, final chain codex|antigravity: Antigravity takes over at once' "$r/$($script:takeover.p.agent)" 't-new/antigravity'
  # Nobody has quota: it waits and says exactly why (not "no other agent has quota left").
  Agy-Cache 100
  $script:takeover = $null; Reset-Watch; Remove-Item $script:quotaFile -ErrorAction SilentlyContinue
  $r = Check-StageQuota 't1' 'codex' (New-Entry 'codex' 'gpt-6.2-sol' 'codex:sol@high | antigravity:hydrogen@high') $st 17 'msg' $false
  Check 'nobody free: it waits' "$r/$([bool]$script:watch.limit)" '/True'
  Check '... and says why per member' ([bool](($script:replWhy -join ';') -match 'antigravity:hydrogen@high: Antigravity hydrogen is out')) 'True'
  Check '... and that the chain is final' ([bool](($script:replWhy -join ';') -match 'final chain')) 'True'
  Check 'Reset-Minutes reads "try again at 9:05 PM"' ([bool]((Reset-Minutes 'codex' 'try again at 9:05 PM.') -gt 0)) 'True'
  $script:stageFinal = $false

  Write-Host "`nB2: quota waits have their own cap and don't eat the stage's time limit" -ForegroundColor Cyan
  Reset-Watch; $script:stageWaitMin = 0.0
  # Stage 11 of 2 Dec: 346 min in all, ~300 of them waiting.
  $script:watch.limit = $true; $script:watch.limitSince = (Get-Date).AddMinutes(-300)
  $c = Stage-Clock ((Get-Date).AddMinutes(-346)) 0 60
  Check 'waited ~300 min' ([int][math]::Round($c.waited)) 300
  Check 'worked ~46 min (the stage limit counts this)' ([int][math]::Round($c.worked)) 46
  Check 'a wait longer than quotaWaitMaxMinutes ends the wait' $c.waitOver 'True'
  $script:watch.limitSince = (Get-Date).AddMinutes(-20)
  Check 'a 20-min wait does not' (Stage-Clock ((Get-Date).AddMinutes(-30)) 0 60).waitOver 'False'
  $script:stageWaitMin = 50.0
  Check 'earlier waits of the stage add up' (Stage-Clock ((Get-Date).AddMinutes(-90)) 0 60).waitOver 'True'
  Close-QuotaWait
  Check 'a finished wait is added to the stage''s waiting time' ([int][math]::Round($script:stageWaitMin)) 70
  Check '... and no wait is running' (Stage-Clock (Get-Date) 0 60).waitOver 'False'
  $script:stageWaitMin = 0.0

  Write-Host "`nB3: no nudge into a menu; the model is checked after a nudge" -ForegroundColor Cyan
  Check "Codex's rate-limit menu is a menu" ([bool](Test-ScreenMenu $codexMenu)) 'True'
  Check "Codex's /model picker is a menu" ([bool](Test-ScreenMenu "Select Model and Effort`n$mk 1. gpt-6.2-sol`n  2. gpt-6-luna`nPress enter to confirm or esc to go back")) 'True'
  Check 'a numbered list in the agent''s own output is no menu' (Test-ScreenMenu "Done:`n1. fixed the header`n2. added tests`n> ") ''
  Check 'the plain limit screen is no menu' (Test-ScreenMenu $codexLimit) ''
  $script:screen = $codexMenu; $script:sent = @(); $script:notes = @()
  $e = New-Entry 'codex' 'gpt-6.2-sol' 'codex:sol@high'
  $ok = Send-Nudge 't1' 'carry on' $e 'codex' 17 'quota reminder'
  Check 'a nudge is withheld while a menu is on screen' "$ok/$(@($script:sent).Count)" 'False/0'
  Check '... noted in the stage record' ([bool](@($e.switches) -match 'withheld')) 'True'
  Check '... and you are told' ([bool](@($script:notes) -match 'shows a menu')) 'True'
  $script:screen = "> carry on`n  working`n  gpt-6-luna medium  $dot  98% context left"
  $ok = Send-Nudge 't2' 'carry on' $e 'codex' 17 'quota reminder'
  Check 'no menu: the nudge is typed' "$ok/$(@($script:sent).Count)" 'True/1'
  Check 'the session now shows another model: flagged' ([bool](@($e.switches) -match 'shows model luna, not the stage''s sol')) 'True'

  Write-Host "`nB4: STOP during a wait; a dead relay is not live" -ForegroundColor Cyan
  $script:watch.limit = $true
  Check 'no STOP file: the wait goes on' (Stop-EndsWait) 'False'
  Set-Content $stopFile 'stop' -Encoding ASCII
  Check 'STOP during a quota wait ends the stage now' (Stop-EndsWait) 'True'
  $script:watch.limit = $false
  Check 'STOP while working still waits for the stage to finish' (Stop-EndsWait) 'False'
  Remove-Item $stopFile
  $dead = 999999; while (Get-Process -Id $dead -ErrorAction SilentlyContinue) { $dead-- }
  $sf = Join-Path $relayDir 'status.json'
  $status = [ordered]@{ state = 'waiting'; stage = 17; updated = (Get-Date).ToString('o'); pid = $dead; stopRequested = $true; waiting = 'x'; error = '' }
  [IO.File]::WriteAllText($sf, ($status | ConvertTo-Json))
  Check 'Get-LiveRelay: a fresh heartbeat but a dead pid = no live relay' ([bool](Get-LiveRelay $Folder)) 'False'
  $status.pid = $PID; [IO.File]::WriteAllText($sf, ($status | ConvertTo-Json))
  Check '... its own pid alive = live' ([bool](Get-LiveRelay $Folder)) 'True'
  $status.pid = $dead; [IO.File]::WriteAllText($sf, ($status | ConvertTo-Json))
  [void](Invoke-RelayCleanup *>&1)
  $after = Get-Content $sf -Raw | ConvertFrom-Json
  Check 'relay cleanup marks the dead relay stopped' "$($after.state)/$($after.stopRequested)" 'stopped/False'

  Write-Host "`nB5: the WIP commit leaves files that were dirty before the stage" -ForegroundColor Cyan
  function Git([string[]]$a) { $r = & $script:realNative $script:gitExe (@('-C', $Folder) + $a) 60; if ($r.Code -ne 0) { throw "git $($a -join ' '): $($r.Err)" }; return $r.Out }
  [void](Git @('init', '-q')); [void](Git @('config', 'user.email', 't@t')); [void](Git @('config', 'user.name', 't'))
  Set-Content (Join-Path $Folder '.gitignore') ".ai/relay/`n" -Encoding ASCII
  New-Item -ItemType Directory (Join-Path $Folder 'web\qa') -Force | Out-Null
  Set-Content (Join-Path $Folder 'web\page.tsx') 'v1' -Encoding ASCII
  [void](Git @('add', '-A')); [void](Git @('commit', '-qm', 'base'))
  Set-Content (Join-Path $Folder 'web\qa\t016-shot.txt') 'another agent''s QA file' -Encoding ASCII
  $porc0 = @(Get-Porcelain); $since = Get-Date
  Set-Content (Join-Path $Folder 'web\page.tsx') 'v2 by the stage' -Encoding ASCII
  Add-Content (Join-Path $Folder 'web\qa\t016-shot.txt') 'touched again during the stage (by the other agent)' -Encoding ASCII
  Check 'only the stage''s own path' ((Get-StagePaths $since $porc0) -join ',') 'web/page.tsx'
  $res = Save-StageWork 11 'executor' 'codex' 'it waited 60 min for quota' $since $porc0
  Check 'committed as WIP' ([bool]$res.hash) 'True'
  Check 'the commit holds only the stage''s file' (((Git @('show', '--name-only', '--format=', 'HEAD')).Trim() -split "`r?`n") -join ',') 'web/page.tsx'
  Check 'the older dirty file is still uncommitted' ([bool]((Git @('status', '--porcelain', '-uall')) -match 't016-shot')) 'True'
  Check '... and the note says so' ([bool]($res.note -match 'already uncommitted before the stage')) 'True'

  Write-Host "`nB6: a queue's running task is the queue's" -ForegroundColor Cyan
  foreach ($id in 'T-049', 'T-050') { [IO.File]::WriteAllText((Join-Path $Folder ".ai\tasks\$id.md"), "# $id x - status: planned`r`n## Goal`r`nx`r`n") }
  $script:relayStart = (Get-Date).AddMinutes(-30)
  (Get-Item (Join-Path $Folder '.ai\tasks\T-050.md')).LastWriteTime = Get-Date   # the planner edits T-050 now
  $goalText = 'run T-049 then T-050'
  [void]$script:queueList.Add([ordered]@{ id = 'T-049'; state = 'running' }); [void]$script:queueList.Add([ordered]@{ id = 'T-050'; state = 'pending' })
  $script:currentTask = ''
  Check 'queue with T-049 running and T-050 just edited: T-049' (Find-RunTask) 'T-049'
  $script:queueList.Clear()
  Check 'no queue, two tasks named: the first not done, not the newest file' (Find-RunTask) 'T-049'
  [IO.File]::WriteAllText((Join-Path $Folder '.ai\tasks\T-049.md'), "# T-049 x - status: done`r`n## Goal`r`nx`r`n")
  Check '... T-049 done: T-050' (Find-RunTask) 'T-050'
  $script:relayStart = $null; $goalText = 'g'

  Write-Host "`nPlans: subscriptions.json and what is detected" -ForegroundColor Cyan
  Agy-Cache 21 -NoOther
  Check 'no subscriptions.json, but agy /usage lists no Claude/GPT group: agy sonnet unavailable' ([bool](Model-OnPlan 'antigravity' 'sonnet')) 'True'
  Check '... hydrogen is fine' (Model-OnPlan 'antigravity' 'hydrogen') ''
  Agy-Cache 21
  Check 'with the Claude/GPT group listed and no file: sonnet allowed' (Model-OnPlan 'antigravity' 'sonnet') ''
  $subs = [ordered]@{ claude = [ordered]@{ plan = 'Max'; confirmed = '2026-12-03'; relayCapPercent = 80 }
                      codex = [ordered]@{ plan = 'Plus'; confirmed = '2026-12-03' }
                      antigravity = [ordered]@{ plan = 'Gemini'; models = @('hydrogen', 'flash'); groups = @{ gemini = @('hydrogen', 'flash') }; confirmed = '2026-12-03' } }
  [IO.File]::WriteAllText($script:subsFile, ($subs | ConvertTo-Json -Depth 5)); $script:subs = $null
  Check 'Gemini-only plan: agy sonnet is not on it' ([bool]((Model-OnPlan 'antigravity' 'sonnet') -match 'not on your Gemini plan')) 'True'
  Check '... Candidate-Fits skips it' ([bool]((Candidate-Fits @{ agent = 'antigravity'; model = 'sonnet' } 'executor') -match 'not on your')) 'True'
  Check '... the automatic Antigravity fallback never picks it' ([bool]((Pick-AgyModel 'tester') -in @('hydrogen', 'flash'))) 'True'
  Check 'Claude: no model list = every model' (Model-OnPlan 'claude' 'opus') ''
  Check 'Claude Max sets its own relay share' (Claude-Cap 'executor') 80
  $script:usage = $null
  Check 'plan names' ("$(Plan-Name 'claude')/$(Plan-Name 'codex')/$(Plan-Name 'antigravity')") 'Max/Plus/Gemini'

  $chk = Test-ChainPlan (Parse-Chain 'agy:hydrogen@high|agy:sonnet@high') $false 'executor'
  Check 'explain: agy:sonnet on a Gemini-only plan is an error' ([bool](($chk.errors -join ';') -match 'antigravity:sonnet@high: antigravity sonnet is not on your Gemini plan')) 'True'
  $chk = Test-ChainPlan (Parse-Chain 'agy:hydrogen|agy:flash') $false 'executor'
  Check 'explain: agy:hydrogen|agy:flash warns (one quota)' ([bool](($chk.warnings -join ';') -match 'one quota \(antigravity/gemini\)')) 'True'
  Check '... but no error' $chk.errors.Count 0
  Check 'codex:sol|agy:hydrogen: no warning' (Test-ChainPlan (Parse-Chain 'codex:sol|agy:hydrogen') $false 'executor').warnings.Count 0
  $script:planUsage = [ordered]@{ codex = [ordered]@{ fiveHour = @{ used = 7; resets = (Get-Date).AddHours(3).ToString('o') }; at = (Get-Date).ToString('o'); plan = 'Plus' } }
  $chk = Test-ChainPlan (Parse-Chain 'agy:hydrogen|agy:flash!') $true 'executor'
  Check 'a final chain on one quota gets a fallback from another vendor with quota' ([bool]($chk.suggest -match '^add codex .*Codex Plus: 5h 7%')) 'True'

  # The whole path relay explain and the queue start use: a task's Relay: line -> selection -> plan check.
  [IO.File]::WriteAllText((Join-Path $Folder '.ai\tasks\T-009.md'), "# T-009 x - status: planned`r`nRelay: executor=agy:hydrogen@high|agy:sonnet@high!`r`n## Goal`r`nx`r`n")
  $script:currentTask = 'T-009'
  $out = Show-ChainPlanChecks @([pscustomobject]@{ Role = 'executor'; Agent = 'codex' }) '  ' *>&1
  $nErr = @($out | Where-Object { $_ -is [int] })[0]
  Check 'a task line naming agy:sonnet: one plan error from the real selection' $nErr 1
  Check '... and, its chain being final, a fallback from another vendor is suggested' ([bool](@($out | ForEach-Object { "$_" }) -match 'suggestion: add codex')) 'True'
  $script:currentTask = ''

  Write-Host "`nPlans: stale numbers are unknown, not current" -ForegroundColor Cyan
  Remove-Item Function:\Get-PlanUsage
  . ([scriptblock]::Create(($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-PlanUsage' }, $true) | Select-Object -First 1).Extent.Text))
  function Codex-Rollouts { return @() }
  $cl = [ordered]@{ at = '2026-12-01T15:14:13+05:30'; rate_limits = [ordered]@{ five_hour = @{ used_percentage = 71; resets_at = 1764588000 }; seven_day = @{ used_percentage = 74; resets_at = ([DateTimeOffset](Get-Date).AddDays(2)).ToUnixTimeSeconds() } } }
  [IO.File]::WriteAllText((Join-Path $script:usageDir 'claude.json'), ($cl | ConvertTo-Json -Depth 5))
  $u = Get-PlanUsage
  Check 'Claude data of 1 Dec, 5-hour reset long past: 5h unknown' ([bool]$u.claude.fiveHour) 'False'
  Check '... flagged stale' $u.claude.stale 'True'
  Check '... the plan line says so' ([bool]((Vendor-Text 'claude' $u) -match '^Claude Max: 5h \?% \(no data since 1 Dec')) 'True'
  Check 'Antigravity line: its groups and what is not on the plan' ([bool]((Vendor-Text 'antigravity' ([ordered]@{ antigravity = [ordered]@{ at = (Get-Date).ToString('o'); gemini = [ordered]@{ fiveHour = @{ used = 21 }; week = @{ used = 37 } }; other = $null } })) -match '^Antigravity Gemini: Gemini 5h 21%, week 37% \(now\); Claude/GPT models: not on this plan$')) 'True'
  $cl.at = (Get-Date).AddMinutes(-3).ToString('o'); $cl.rate_limits.five_hour.resets_at = ([DateTimeOffset](Get-Date).AddHours(2)).ToUnixTimeSeconds()
  [IO.File]::WriteAllText((Join-Path $script:usageDir 'claude.json'), ($cl | ConvertTo-Json -Depth 5))
  Check 'fresh Claude data is shown with its age' ([bool]((Vendor-Text 'claude' (Get-PlanUsage)) -match '^Claude Max: 5h 71%, week 74% \(3 min old\)$')) 'True'
}
finally {
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
