# Tests for the start-up option checks in ai-relay.ps1: the fix loop's agents are checked only when the loop can run
# (c51cae4), and an agent-started relay checks its options before it relaunches into its own Herdr tab (Read-RunOptions). The real loop and the real Parse-Stages / Parse-Model / Model-Args are loaded through the parser; nothing
# starts a relay. Run:  powershell -ExecutionPolicy Bypass -File tests\relay-modelcheck.tests.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in @('Parse-Stages', 'Parse-Model', 'Model-Args', 'Parse-Effort', 'Read-RunOptions')) { . ([scriptblock]::Create($f.Extent.Text)) }
}
$loop = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.ForEachStatementAst] -and
                         $n.Body.Extent.Text -match 'Model-Args \$st\.Agent' -and $n.Condition.Extent.Text -match '\$first' }, $true))
Check 'the engine has one start-up model check loop' $loop.Count 1
$checkLoop = [scriptblock]::Create($loop[0].Extent.Text)

$script:agents = @{ claude = @('claude'); codex = @('codex'); antigravity = @('agy'); opencode = @('opencode') }
$script:agentNames = @('claude', 'codex', 'antigravity', 'opencode')
$script:effortLevels = @('low', 'medium', 'high', 'xhigh', 'max', 'default')
$script:effortRecommended = 'tester=medium,reviewer=high'
$script:judgeRole = 'reviewer'; $Team = 'coding'
$script:modelNames = @{
  'claude'      = [ordered]@{ opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5' }
  'codex'       = [ordered]@{ astra = 'gpt-6.2-astra' }
  'antigravity' = [ordered]@{ flash = 'gemini-3.8-flash' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3' }
}
$script:effortByRole = [ordered]@{}

# 'ok', or the error the engine would stop with.
function Try-Check([string]$stages, [string]$loopSpec, [string]$model, [int]$MaxRounds) {
  $script:modelByRole = Parse-Model $model
  $first = Parse-Stages $stages
  $loopStages = Parse-Stages $loopSpec
  try { . $checkLoop; return 'ok' } catch { return "$($_.Exception.Message)" }
}

$defaultLoop = 'executor=antigravity,tester=opencode,reviewer=claude'
Check '3 Dec case: -MaxRounds 0 ignores the loop tester (opencode)' (Try-Check 'tester=claude,reviewer=claude' $defaultLoop 'tester=sonnet,reviewer=opus' 0) 'ok'
Check 'with fix rounds the loop agents are still checked' ((Try-Check 'tester=claude' $defaultLoop 'tester=sonnet' 3) -like "Model 'sonnet' isn't a opencode model*") 'True'
Check '-MaxRounds 0 still checks the first pass' ((Try-Check 'tester=codex' $defaultLoop 'tester=sonnet' 0) -like "Model 'sonnet' isn't a codex model*") 'True'
Check '-MaxRounds 0 with one first stage and one loop stage' (Try-Check 'tester=claude' 'tester=opencode' 'tester=sonnet' 0) 'ok'
Check 'a one-stage loop is checked when it can run' ((Try-Check 'none' 'tester=opencode' 'tester=sonnet' 1) -like "Model 'sonnet'*") 'True'
Check 'no stages at all is fine' (Try-Check 'none' 'none' '' 0) 'ok'

# ---------- Read-RunOptions: the same checks, run before an agent-started relay relaunches ----------
# 'ok: <first stages>', or the error the start stops with. The helper's locals stand in for the script's parameters.
function Try-Options([string]$Stages, [string]$Loop, [string]$Effort, [string]$Model, [int]$MaxRounds) {
  try { $o = Read-RunOptions -Quiet; return 'ok: ' + ((@($o.first) | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ',') }
  catch { return "$($_.Exception.Message)" }
}
$bad3Dec = 'L1-L3 and the L1-L3 items in its Review). Reviewer: review 9d82d00 against those items'
Check '3 Dec: a goal tail in -Stages stops the start' ((Try-Options $bad3Dec $defaultLoop '' '' 0) -like "Bad stage 'L1-L3 and the*") 'True'
Check 'a good review-only run passes' (Try-Options 'reviewer=claude' $defaultLoop 'reviewer=high' 'reviewer=opus' 0) 'ok: reviewer=claude'
Check 'an opencode stage is a valid stage' (Try-Options 'tester=opencode,reviewer=claude' $defaultLoop '' '' 0) 'ok: tester=opencode,reviewer=claude'
Check 'the bad-stage message names every agent' ((Try-Options 'tester=gpt' $defaultLoop '' '' 0) -like '*claude, codex, antigravity, opencode or here*') 'True'
Check 'a bad -Effort stops the start' ((Try-Options 'tester=claude' $defaultLoop 'tester=hard' '' 0) -like "Bad -Effort part*") 'True'
Check 'a model that does not fit stops the start' ((Try-Options 'tester=codex' $defaultLoop '' 'tester=sonnet' 0) -like "Model 'sonnet' isn't a codex model*") 'True'
Check 'fix rounds need the judge in -Loop' ((Try-Options 'tester=claude' 'executor=claude,tester=claude' '' '' 2) -like '-Loop must include the reviewer*') 'True'

# The relaunch block (an agent started the relay) checks the options before it builds the new tab's command.
$relaunch = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and
  $n.Clauses.Count -eq 1 -and $n.Clauses[0].Item1.Extent.Text -eq '$agent' -and $n.Extent.Text -match "'tab\.new'" }, $true))
Check 'the engine has one relaunch block' $relaunch.Count 1
$rt = $relaunch[0].Extent.Text
$at = $rt.IndexOf('Read-RunOptions'); $tab = $rt.IndexOf("'tab.new'"); $args0 = $rt.IndexOf('$relArgs = Get-RelaunchArgv')
Check 'the relaunch checks the options before it opens the tab' ($at -ge 0 -and $at -lt $args0 -and $at -lt $tab) 'True'
$main = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text -match '^\$ro = Read-RunOptions$' })
Check 'the main run uses the same check' $main.Count 1

Write-Host "`n$($script:pass) passed, $($script:fail) failed"
if ($script:fail) { exit 1 }
