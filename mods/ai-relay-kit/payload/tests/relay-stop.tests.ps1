# Tests for D-039 (relay bugs of 2026-11-28 from a client project): quota/credit detection (bug 8), abandoned stages killed and
# their work kept (bugs 1-2), finished tabs closed and 'relay cleanup' (bug 3).
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-stop.tests.ps1 [-NoLive]
# The real functions are loaded from ai-relay.ps1. The live part starts a throwaway Herdr terminal (hc) whose "agent"
# ignores interrupts and starts a child process, and checks End-Stage ends both; -NoLive skips it.
param([switch]$NoLive)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Quote-Arg', 'Invoke-Native', 'Find-Exe', 'Stop-Agent', 'Test-QuotaSignal', 'Get-Porcelain', 'Get-StagePaths', 'Find-Secrets',
          'Save-StageWork', 'End-Stage', 'Select-DoneTabs', 'Invoke-RelayCleanup', 'Get-LiveRelay', 'Porc-Path')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) } }
$script:gitExe = (Get-Command git | Select-Object -First 1).Source
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-stop-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$Folder = Join-Path $tmp 'proj'; $relayDir = Join-Path $Folder '.ai\relay'
New-Item -ItemType Directory $relayDir -Force | Out-Null
function Git([string[]]$a) { $r = Invoke-Native $script:gitExe (@('-C', $Folder) + $a) 60; if ($r.Code -ne 0) { throw "git $($a -join ' '): $($r.Err)" }; return $r.Out }

try {
  Write-Host "`nBug 8: credits and quota detection" -ForegroundColor Cyan
  $credits = "x Explored 3 files ... Your AI credits balance is too low to continue. Error ID: b76dac08-d569-4c6d-830e-29e8c96eace6-96-2008"
  $s = Test-QuotaSignal $credits 'error' 'Your AI credits balance is too low to continue.' 'antigravity' $true @{} $false
  Check 'Herdr "error" + credits message = limit at once (even while the screen changes)' $s.isLimit 'True'
  Check '... known to be about credits (no waiting it out)' $s.credits 'True'
  # The 2026-11-28 sequence: minute 1 the screen still changes (counts as working), minute 2 it doesn't.
  $seen = @{}
  $s1 = Test-QuotaSignal $credits 'working' '' 'antigravity' $true $seen $false
  Check 'minute 1: screen still changing -> not yet' $s1.isLimit 'False'
  Check '... and the Error ID is NOT recorded as handled' $seen.Count 0
  $s2 = Test-QuotaSignal $credits 'working' '' 'antigravity' $false $seen $false
  Check 'minute 2: same message, unchanged screen -> limit (was missed before)' $s2.isLimit 'True'
  foreach ($x in $s2.ids) { $seen[$x] = $true }   # the relay acted on it
  Check 'an acted-on message on screen does not count twice' (Test-QuotaSignal $credits 'idle' '' 'antigravity' $false $seen $false).isLimit 'False'
  Check '... unless Herdr reports the error state now' (Test-QuotaSignal $credits 'error' 'Your AI credits balance is too low to continue.' 'antigravity' $false $seen $false).isLimit 'True'
  Check 'Herdr "error" for something else is no quota limit' (Test-QuotaSignal 'npm ERR! build failed' 'error' 'Process exited' 'antigravity' $false @{} $false).isLimit 'False'
  Check 'Claude usage limit at the prompt' (Test-QuotaSignal "You've hit your usage limit. Resets 9pm" 'idle' '' 'claude' $false @{} $false).isLimit 'True'
  Check 'a working agent writing about limits is no limit' (Test-QuotaSignal 'implementing the rate limit reached handler' 'working' '' 'claude' $true @{} $false).isLimit 'False'
  Check 'OpenRouter free-model limit (screen unchanged)' (Test-QuotaSignal 'Error: free-models-per-day exceeded' '' '' 'opencode' $false @{} $false).isLimit 'True'
  Check 'quota, not credits' (Test-QuotaSignal 'Individual quota reached. Resets in 2h45m' 'idle' '' 'antigravity' $false @{} $false).credits 'False'

  Write-Host "`nBugs 1-2: an abandoned stage's work is kept (WIP commit, secrets checked)" -ForegroundColor Cyan
  [void](Git @('init', '-q')); [void](Git @('config', 'user.email', 't@t')); [void](Git @('config', 'user.name', 't'))
  Set-Content (Join-Path $Folder '.gitignore') "node_modules/`n" -Encoding ASCII
  New-Item -ItemType Directory (Join-Path $Folder 'web') -Force | Out-Null
  Set-Content (Join-Path $Folder 'web\layout.tsx') 'v1' -Encoding ASCII; Set-Content (Join-Path $Folder 'web\postbuild.mjs') 'v1' -Encoding ASCII
  [void](Git @('add', '-A')); [void](Git @('commit', '-qm', 'base'))
  Set-Content (Join-Path $Folder 'notes-from-before.md') 'older uncommitted work (not this stage''s)' -Encoding ASCII
  (Get-Item (Join-Path $Folder 'notes-from-before.md')).LastWriteTime = (Get-Date).AddHours(-2)
  $porc0 = @(Get-Porcelain); $since = Get-Date; Start-Sleep -Milliseconds 1200
  Set-Content (Join-Path $Folder 'web\postbuild.mjs') 'v2 by the stage' -Encoding ASCII
  Set-Content (Join-Path $Folder 'web\new-chunk.ts') 'export const x = 1' -Encoding ASCII
  Set-Content (Join-Path $relayDir 'stage-4.task.txt') 'relay file' -Encoding ASCII
  $paths = @(Get-StagePaths $since $porc0 | Sort-Object)
  Check "the stage's own files only (not older work, not .ai/relay)" ($paths -join ',') 'web/new-chunk.ts,web/postbuild.mjs'
  $r = Save-StageWork 4 'executor' 'antigravity' 'ran 120 min (the stage limit)' $since $porc0
  Check 'committed as WIP' ([bool]$r.hash) 'True'
  Check 'commit message' ((Git @('log', '-1', '--format=%an|%s')).Trim()) 'ai-relay|WIP: stage 4 (executor, antigravity) ran 120 min (the stage limit) [ai-relay]'
  Check 'only its files are in the commit' (((Git @('show', '--name-only', '--format=', 'HEAD')).Trim() -split "`r?`n" | Sort-Object) -join ',') 'web/new-chunk.ts,web/postbuild.mjs'
  Check 'older uncommitted work is left alone' ([bool]((Git @('status', '--porcelain')) -match 'notes-from-before\.md')) 'True'
  Check 'the note says where the work is' ([bool]($r.note -match "committed as $($r.hash)")) 'True'
  $porc0 = @(Get-Porcelain); $since = Get-Date; Start-Sleep -Milliseconds 1200
  Set-Content (Join-Path $Folder 'web\config.ts') ('const k = "AKIA' + 'ABCDEFGHIJKLMNOP"') -Encoding ASCII
  $r2 = Save-StageWork 7 'executor' 'antigravity' 'it was stuck' $since $porc0
  Check 'something like a secret: nothing committed' $r2.hash ''
  Check '... and it says why' ([bool]($r2.note -match 'NOT committed.*AWS key')) 'True'
  Check '... the file stays on disk' (Test-Path (Join-Path $Folder 'web\config.ts')) 'True'
  Remove-Item (Join-Path $Folder 'web\config.ts')
  $porc0 = @(Get-Porcelain); $since = Get-Date
  Check 'nothing changed: nothing to save' ((Save-StageWork 9 'tester' 'claude' 'x' $since $porc0).note -replace ';.*$', '') 'it left nothing uncommitted'
  Set-Content (Join-Path $Folder '.env') 'TOKEN=abc' -Encoding ASCII
  Check 'an .env file is never committed' ([bool]((Find-Secrets @('.env')) -join '' -match 'file name')) 'True'

  Write-Host "`nBug 3: which finished stage tabs close" -ForegroundColor Cyan
  $hist = @(
    [ordered]@{ n = 1; state = 'done'; terminal = 't1'; here = $false }
    [ordered]@{ n = 2; state = 'skipped'; terminal = 't2'; here = $false }
    [ordered]@{ n = 3; state = 'done'; terminal = 't3'; here = $false }
    [ordered]@{ n = 4; state = 'done'; terminal = 't4'; here = $true }
    [ordered]@{ n = 5; state = 'done'; terminal = 't5'; here = $false })
  $pick = Select-DoneTabs $hist @{ t1 = 1; t3 = 3; t5 = 2 } @{ t5 = 2 }
  Check 'done tabs close; failed, typed-into and your own stay' (($pick.close | ForEach-Object { $_.n }) -join ',') '1,5'
  Check '... and it says why it kept them' ($pick.keep -join '; ') 'stage 2 (skipped); stage 3 (you typed into it)'
  [IO.File]::WriteAllText((Join-Path $relayDir 'status.json'), (@{ state = 'running'; stage = 3; updated = (Get-Date).ToString('o') } | ConvertTo-Json))
  $code = Invoke-RelayCleanup 6>$null
  Check 'relay cleanup refuses while a relay runs' $code 1

  if (-not $NoLive -and (Get-Command hc -ErrorAction SilentlyContinue)) {
    Write-Host "`nBug 1 (live): a stage that ignores interrupts is ended for good" -ForegroundColor Cyan
    $busy = Join-Path $tmp 'busy.ps1'; $shell = Join-Path $tmp 'shell.ps1'; $childFile = Join-Path $tmp 'child.txt'
    Set-Content $busy ('[Console]::TreatControlCAsInput = $true; $c = Start-Process ping -ArgumentList "-t","127.0.0.1" -WindowStyle Hidden -PassThru; ' +
                       'Set-Content "' + $childFile + '" $c.Id; $i = 0; while ($true) { $i++; Write-Host "working $i"; Start-Sleep -Milliseconds 700 }') -Encoding ASCII
    Set-Content $shell "& powershell -NoProfile -ExecutionPolicy Bypass -File '$busy'" -Encoding ASCII
    $name = 'relaystoptest' + (Get-Random)
    $out = (& hc run --bg --name $name powershell -NoExit -ExecutionPolicy Bypass -File $shell 2>&1 | Out-String) | ConvertFrom-Json
    $term = [string]$out.address
    $t0 = Get-Date; while (-not (Test-Path $childFile) -and ((Get-Date) - $t0).TotalSeconds -lt 20) { Start-Sleep -Milliseconds 500 }
    $child = [int](Get-Content $childFile); $g = (& hc get $term --json | ConvertFrom-Json); $shellPid = [int]$g.pid
    $agent = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$shellPid" | ForEach-Object { [int]$_.ProcessId })
    $e = End-Stage $term $false (Get-Date).AddMinutes(-1)
    Start-Sleep -Seconds 2
    Check 'End-Stage reports it killed' $e.killed 'True'
    Check 'the agent is gone' ([bool](@($agent | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count)) 'False'
    Check 'what it started (child) is gone' ([bool](Get-Process -Id $child -ErrorAction SilentlyContinue)) 'False'
    Check 'its terminal is ended (hc kill)' ([bool](Get-Process -Id $shellPid -ErrorAction SilentlyContinue)) 'False'
    & hc rm $name 2>&1 | Out-Null
  } else { Write-Host "`n(live part skipped)" -ForegroundColor DarkGray }
} finally {
  Get-ChildItem $tmp -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Attributes = 'Normal' } catch {} }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host ("`n{0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
