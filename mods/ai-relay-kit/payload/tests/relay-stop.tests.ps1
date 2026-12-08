# Tests for D-039 (relay bugs of 2026-11-28 from a client project): quota/credit detection (bug 8), abandoned stages killed and
# their work kept (bugs 1-2), finished tabs closed and 'relay cleanup' (bug 3). D-048 (3 Dec): a done stage's tab closes
# right after the stage, the summary never opens a pager, earlier relays' 'AI Relay' tabs close, overnight runs close their own.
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
          'Save-StageWork', 'End-Stage', 'Select-DoneTabs', 'Invoke-RelayCleanup', 'Get-LiveRelay', 'Porc-Path',
          'Close-TabsMode', 'Close-StageTab', 'Close-RunTabs', 'Get-TypedInfo', 'Get-ClaudeTranscript', 'Test-RealPromptLine', 'Count-RealPrompts', 'Count-Lines', 'Select-OldRelayTabs', 'Close-OwnRelayTab', 'Show-Summary',
          'ConvertTo-LabelValue', 'Project-Label', 'Get-TerminalRefusal', 'Get-ProjectTerminals')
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

  Write-Host "`nD-048: tabs close as soon as their work is done" -ForegroundColor Cyan
  $modes = foreach ($v in @($null, $true, $false, 'stage', 'run', ' Run ', 'end', 'off', 'never', '0', 'whatever')) { Close-TabsMode $v }
  Check 'closeDoneTabs: missing/true/stage -> stage, run/end -> run, false/off/never/0 -> off, unknown -> stage' ($modes -join ',') 'stage,stage,off,stage,run,run,run,off,off,off,stage'
  & {
    # Stubs in this scope only (PowerShell looks names up through the caller's scopes): no Herdr, no hc, no waiting.
    $script:defs = @{ closeDoneGraceSeconds = 0 }
    function Default-Of($k, $d) { if ($script:defs.ContainsKey($k)) { return $script:defs[$k] }; return $d }
    function Find-Exe { 'hc' }
    function Invoke-Native($exe, $a, $t) { if ($a[0] -eq 'wait') { $script:waits++; return @{ Code = 0; Out = '' } }   # T-041
      $script:gets++; if ($script:hcDown) { throw 'hc not reachable' }
      $st = $(if ($script:working -gt 0) { $script:working--; 'working' } else { 'idle' })
      return @{ Code = 0; Out = (@{ turn = $script:turn; status = @{ app = 'claude-code'; state = $st } } | ConvertTo-Json -Compress) } }
    function Herdr([string[]]$cmdArgs) { $script:herdr += ,($cmdArgs -join ' ') }
    $script:countOf = @{}; $script:hcDown = $false
    function Find-TabOf([string]$t) { if ($t -eq 'gone') { return $null }
      return @{ id = "tab-$t"; name = $script:tabName; space = 's'; count = $(if ($script:countOf.ContainsKey($t)) { $script:countOf[$t] } else { $script:tabCount }) } }
    function Start-Sleep { }
    $script:sentTo = @{}; $script:turn = 1; $script:working = 0; $script:tabName = '1 tester - claude'; $script:tabCount = 1
    $run = { param($e, $t) $script:herdr = @(); [void](Close-StageTab $e $t 6>$null); ($script:herdr -join ' / ') }
    Check 'a done stage closes its tab at once' (& $run @{ n = 1; state = 'done'; here = $false } 't9') 'do tab.close --id tab-t9 --confirmed true'
    Check 'a skipped (failed) stage keeps its tab' (& $run @{ n = 2; state = 'skipped'; here = $false } 't9') ''
    Check 'your own session (a "me" stage) is never closed' (& $run @{ n = 3; state = 'done'; here = $true } 't9') ''
    $script:turn = 3
    Check 'a tab you typed into stays' (& $run @{ n = 4; state = 'done'; here = $false } 't9') ''
    $script:turn = 1; $script:sentTo['t8'] = 3; $script:turn = 3
    Check '... but the relay''s own nudges don''t count as typing' (& $run @{ n = 5; state = 'done'; here = $false } 't8') 'do tab.close --id tab-t8 --confirmed true'
    $script:turn = 1
    Check 'no tab any more: nothing to do' (& $run @{ n = 6; state = 'done'; here = $false } 'gone') ''
    $script:defs.closeDoneTabs = 'run'
    Check 'closeDoneTabs "run": only at the end of the run (as before)' (& $run @{ n = 7; state = 'done'; here = $false } 't9') ''
    $script:defs.closeDoneTabs = $false
    Check 'closeDoneTabs false: never' (& $run @{ n = 8; state = 'done'; here = $false } 't9') ''
    $script:defs.Remove('closeDoneTabs'); $script:defs.closeDoneGraceSeconds = 60; $script:working = 2; $script:gets = 0; $script:waits = 0
    Check 'still working after its marker: waits for it to settle, then closes' (& $run @{ n = 9; state = 'done'; here = $false } 't9') 'do tab.close --id tab-t9 --confirmed true'
    Check '... asking Herdr until it is idle' $script:gets 3
    Check '... and waiting with hc wait between the looks (T-041)' $script:waits 2
    $script:defs.closeDoneGraceSeconds = 0; $script:tabCount = 2
    Check 'a stage tab you added a pane to stays (review F2)' (& $run @{ n = 10; state = 'done'; here = $false } 't9') ''
    $script:tabCount = 1; $script:hcDown = $true
    Check 'a tab whose state Herdr can''t give stays (it might have been typed into; review N1)' (& $run @{ n = 11; state = 'done'; here = $false } 't9') ''
    $script:hcDown = $false

    # At the end of the run: only tabs still there; a split one and failed ones stay.
    $script:history = @(
      [ordered]@{ n = 1; state = 'done'; terminal = 't1'; here = $false }
      [ordered]@{ n = 2; state = 'done'; terminal = 'gone'; here = $false }
      [ordered]@{ n = 3; state = 'done'; terminal = 't3'; here = $false }
      [ordered]@{ n = 4; state = 'skipped'; terminal = 't4'; here = $false }
      [ordered]@{ n = 5; state = 'done'; terminal = ''; here = $false })
    $script:countOf = @{ t3 = 2 }; $script:herdr = @()
    $endMsg = (Close-RunTabs 6>&1 | Out-String -Width 500).Trim()
    Check 'run end: closes the done tab still open, not one already closed' ($script:herdr -join ' / ') 'do tab.close --id tab-t1 --confirmed true'
    Check '... and says what it kept and why' $endMsg "closed 1 finished stage tab(s); kept stage 4 (skipped), stage 3 (you added a pane); 'relay cleanup' closes them once the run is over."
    $script:countOf = @{}

    # The relay's own tab: an overnight/queue run closes it when it has finished; a daytime one stays.
    $own = { param($batch) $script:herdr = @(); [void](Close-OwnRelayTab $batch 6>$null); ($script:herdr -join ' / ') }
    $savedTid = $env:HC_TERMINAL_ID; $env:HC_TERMINAL_ID = 'tr1'; $script:tabName = 'AI Relay'; $script:tabCount = 1
    Check 'an overnight or queue run closes its own AI Relay tab' (& $own $true) 'do tab.close --id tab-tr1 --confirmed true'
    Check 'a daytime run keeps it (you read the summary)' (& $own $false) ''
    $script:defs.closeRelayTab = 'always'
    Check 'closeRelayTab "always": daytime too' (& $own $false) 'do tab.close --id tab-tr1 --confirmed true'
    $script:defs.closeRelayTab = 'never'
    Check 'closeRelayTab "never": not even overnight' (& $own $true) ''
    $script:defs.Remove('closeRelayTab'); $script:tabName = 'my shell'
    Check 'a tab that isn''t the relay''s own (you ran relay in your shell) stays' (& $own $true) ''
    $script:tabName = 'AI Relay'; $script:tabCount = 2
    Check 'an AI Relay tab you split (more than this terminal) stays' (& $own $true) ''
    if ($null -eq $savedTid) { Remove-Item Env:HC_TERMINAL_ID -ErrorAction SilentlyContinue } else { $env:HC_TERMINAL_ID = $savedTid }
  }

  # Earlier relays' 'AI Relay' tabs: which the next relay for the project closes.
  $P = 'C:\work\proj'
  $tabOf = { param($id, $name, $terms) [pscustomobject]@{ id = $id; name = $name; terminals = @($terms | ForEach-Object { [pscustomobject]@{ terminal = $_ } }) } }
  $ls = [pscustomobject]@{ spaces = @([pscustomobject]@{ tabs = @(
    (& $tabOf 'a' 'AI Relay' @('r1')), (& $tabOf 'b' 'AI Relay' @('me')), (& $tabOf 'c' 'AI Relay' @('r3')), (& $tabOf 'd' 'AI Relay' @('r4')),
    (& $tabOf 'e' 'Codex' @('r5')), (& $tabOf 'f' 'AI Relay' @('r6')), (& $tabOf 'g' 'AI Relay' @('r7')), (& $tabOf 'h' 'AI Relay' @('r8')),
    (& $tabOf 'i' 'AI Relay' @('r1b', 'r3b')), (& $tabOf 'j' 'AI Relay' @()), (& $tabOf 'k' 'AI Relay' @('r11'))) }) }
  $ls.spaces[0].tabs += @((& $tabOf 'l' 'AI Relay' @('r12')), (& $tabOf 'm' 'AI Relay' @('r13')), (& $tabOf 'n' 'AI Relay' @('r14')),
    (& $tabOf 'o' 'AI Relay' @('r15')), (& $tabOf 'p' 'AI Relay' @('r16')), (& $tabOf 'q' 'AI Relay' @('r17')))
  # hc get: an agent-started relay runs as a child of 'powershell -NoExit' (its tab's own process, pid 100); once it has
  # ended, Herdr's foreground process is that shell again. A launcher relay is the tab's own process.
  $noExit = @('powershell.exe', '-NoExit', '-Command', "& 'powershell.exe' '-File' 'ai-relay.ps1'")
  $direct = @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'ai-relay.ps1')
  $ri = { param($cwd, $state = 'live', $fg = 100, $argv = $noExit, $app = $null)
    [pscustomobject]@{ cwd = $cwd; state = $state; pid = 100; argv = $argv
      foreground = $(if ($null -ne $fg) { [pscustomobject]@{ pid = $fg; name = 'x.exe' } })
      status = $(if ($app) { [pscustomobject]@{ app = $app; state = 'idle' } }) } }
  $infoOf = @{
    r1 = (& $ri $P); me = (& $ri $P); r3 = (& $ri 'C:\work\other'); r4 = (& $ri $P 'live' 100 $noExit 'claude-code')
    r5 = (& $ri $P); r6 = (& $ri $P); r7 = (& $ri ($P + '\web')); r1b = (& $ri $P); r3b = (& $ri 'C:\work\other')
    r11 = (& $ri 'C:/Work/Proj/')
    r12 = (& $ri $P 'live' 200)             # its relay still runs (a child of the shell)
    r13 = (& $ri $P 'live' 300)             # you started npm run dev in the old tab
    r14 = (& $ri $P 'live' 100 $direct)     # a launcher relay, running: it is the tab's own process
    r15 = (& $ri $P 'finished' 100 $direct) # a launcher relay that has ended
    r16 = (& $ri $P 'live' $null)           # Herdr can't say what runs in it
    r17 = (& $ri $P $null 100 $noExit)      # no state given
    r18 = (& $ri $P); r19 = (& $ri $P); r20 = (& $ri $P)
    r21 = (& $ri $P 'exited' 100 $noExit) } # a state Herdr may add one day
  $ls.spaces[0].tabs += @((& $tabOf 'r' 'AI Relay' @('r18')), (& $tabOf 's' 'AI Relay' @('r19')), (& $tabOf 't' 'AI Relay' @('r20')),
    (& $tabOf 'u' 'AI Relay' @('r21')))
  # The screen's last non-empty line: a bare prompt once the shell is idle.
  $screenOf = @{}; foreach ($k in @($infoOf.Keys)) { $screenOf[$k] = 'PS C:\work\proj>' }
  $screenOf['r11'] = 'PS C:\Work\Proj> '
  $screenOf['r18'] = 'PS C:\work\proj> Start-Sleep -Seconds 25'   # in-process: the shell stays the foreground (re-review F1b)
  $screenOf['r19'] = '  done by claude-cli/opus-5.5  |  verdict: APPROVED'   # a .ps1 typed into it, still printing
  $screenOf.Remove('r20')                                         # no screen
  $old = Select-OldRelayTabs $ls $infoOf $screenOf $P 'me' 'r6'
  Check 'earlier relays'' AI Relay tabs for this project close once nothing runs in them (any path spelling)' ($old -join ',') 'a,k,o'
  Check '... never this relay''s own, another or a nested project''s (review F1), one running an agent, a live relay''s, an unknown or other tab' `
    ([bool](@($old | Where-Object { $_ -in @('b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j') }).Count)) 'False'
  Check '... nor one where a relay or your own command still runs, or Herdr can''t tell (review F1)' `
    ([bool](@($old | Where-Object { $_ -in @('l', 'm', 'n', 'p', 'q') }).Count)) 'False'
  Check '... nor a PowerShell command running inside the old shell, or no screen to tell (re-review F1b)' `
    ([bool](@($old | Where-Object { $_ -in @('r', 's', 't') }).Count)) 'False'
  Check '... nor a state other than live or finished (re-review N1)' ([bool]('u' -in $old)) 'False'

  # Show-Summary: no pager, last 15 commits (a finished relay waited in 'less' forever, 3 Dec).
  $sumDir = Join-Path $tmp 'sum'; New-Item -ItemType Directory $sumDir -Force | Out-Null
  $keepFolder = $Folder; $Folder = $sumDir
  Git @('init', '-q'); Git @('config', 'user.email', 't@t'); Git @('config', 'user.name', 't')
  for ($k = 1; $k -le 20; $k++) { Git @('commit', '-q', '--allow-empty', '-m', "c$k") | Out-Null }
  # (this file's own Git helper would shadow git.exe inside Show-Summary: names are case-insensitive)
  $sumOut = @(& { function git { & $script:gitExe @args }; Show-Summary 6>$null } | Where-Object { "$_" -match '^  t \| c\d+$' })
  $Folder = $keepFolder
  Check 'the summary lists the last 15 commits, newest first' "$($sumOut.Count) $($sumOut[0].Trim())" '15 t | c20'
  $sumAst = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Show-Summary' }, $true)
  Check '... and never opens a pager' ([bool]($sumAst.Extent.Text -match 'git --no-pager log -n 15')) 'True'

  # Where the relay calls them.
  $src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  $runStage = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Run-Stage' }, $true).Extent.Text
  $iDone = $runStage.IndexOf('"  done by {0}'); $iClose = $runStage.IndexOf('Close-StageTab $entry ([string]$tab.terminal)')
  Check 'Run-Stage closes the tab after it has read the result (the "done by" line)' ($iDone -gt 0 -and $iClose -gt $iDone) 'True'
  $lines = @($src -split "`r?`n")
  $at = { param($text) for ($k = 0; $k -lt $lines.Count; $k++) { if ($lines[$k] -eq $text) { return $k } }; return -1 }
  $h = & $at 'Write-Host "`nRelay for ''$name''" -ForegroundColor Cyan'
  # (T-045: not a run that came back after a restart.)
  Check 'a relay closes earlier AI Relay tabs when it starts' ($h -gt 0 -and $lines[$h + 1].StartsWith('if (-not $ResumeFrom) { try { Close-OldRelayTabs }')) 'True'
  $q = & $at '  Close-OwnRelayTab $true   # D-048: an overnight or queue run leaves nothing running'
  Check 'a queue closes its own tab after its summary' ($q -gt 0 -and $lines[$q - 1] -eq '  Show-Summary') 'True'
  $last = @($lines | Where-Object { $_.Trim() })[-1]
  Check 'a plain run does when it is overnight (its last step)' ($last.StartsWith('Close-OwnRelayTab ([bool]$Overnight)')) 'True'

  # T-026: what End-Stage takes for the stage's processes, and when it says they are gone. No Herdr, no real process: the
  # process table is stubbed, one table per query (snapshot, orphan search, then each look; the last one repeats).
  Write-Host "`nT-026: End-Stage counts only its own processes, and waits for them to go" -ForegroundColor Cyan
  & {
    function Stop-Agent { }
    function Start-Sleep { }
    function Find-Exe { 'hc' }
    function Invoke-Native($exe, $a, $t) {
      if ($exe -eq 'taskkill.exe') { $script:taskkilled += [int]$a[1] }
      $out = $(if ($exe -eq 'hc' -and $a[0] -eq 'get') { $script:hcGet } else { '' })
      return @{ Code = 0; Out = $out; Err = '' }
    }
    function Get-CimInstance { $i = [Math]::Min($script:query, $script:tables.Count - 1); $script:query++; return $script:tables[$i] }
    $born = (Get-Date).AddMinutes(-10)
    $proc = { param($id, $parent, $minute) [pscustomobject]@{ ProcessId = $id; ParentProcessId = $parent; CreationDate = $born.AddMinutes($minute); Name = 'x.exe'; CommandLine = '' } }
    $shellP = & $proc 100 4 5; $agentP = & $proc 101 100 6; $childP = & $proc 102 101 7
    $end = { param($tables, $hcGet = '{"pid":100}')
      $script:tables = $tables; $script:query = 0; $script:taskkilled = @(); $script:hcGet = $hcGet
      return (End-Stage 't1' $false (Get-Date).AddMinutes(-1)) }
    $up = @($shellP, $agentP, $childP)

    $e = & $end @($up, $up, @())
    Check 'ends the tree below the terminal''s shell' "$($e.killed) $(($script:taskkilled | Sort-Object) -join ',')" 'True 101,102'
    # A stranger whose dead parent had the id the new shell got (as csrss or OneDrive could): older than the shell.
    $stranger = & $proc 50 100 1; $strangersChild = & $proc 51 50 2
    $e = & $end @(($up + $stranger + $strangersChild), ($up + $stranger + $strangersChild), @($stranger, $strangersChild))
    Check 'a process older than the shell it names as parent is not touched' "$($e.killed) $(($script:taskkilled | Sort-Object) -join ',')" 'True 101,102'
    $e = & $end @($up, $up, @((& $proc 101 7 9), (& $proc 102 7 9)))
    Check 'an id given to another process since is not counted' "$($e.killed)" 'True'
    $e = & $end @($up, $up, $up, @($agentP), @())
    Check 'a process that takes a moment to go is waited for' "$($e.killed) $($script:query)" 'True 5'
    $e = & $end @($up, $up, $up)
    Check 'one that stays: not killed, after ten more looks' "$($e.killed) $($script:query)" 'False 13'
    Check '... and named' ([bool]($e.text -match 'STILL RUNNING: pid (?=.*\b100\b)(?=.*\b101\b)(?=.*\b102\b)')) 'True'
    $e = & $end @($up, $up, @($shellP))
    Check 'a shell that hc kill left running: not killed' "$($e.killed) $([bool]($e.text -match 'STILL RUNNING: pid 100 '))" 'False True'
    $idle = & $proc 0 0 0
    $e = & $end @(@($idle), @($idle), @($idle)) 'not json'
    Check 'no shell known: nothing ended, the idle process (0) is not taken for it' "$($e.killed) $($script:taskkilled.Count)" 'True 0'
  }

  if (-not $NoLive -and (Get-Command hc -ErrorAction SilentlyContinue)) {
    Write-Host "`nBug 1 (live): a stage that ignores interrupts is ended for good" -ForegroundColor Cyan
    $busy = Join-Path $tmp 'busy.ps1'; $shell = Join-Path $tmp 'shell.ps1'; $childFile = Join-Path $tmp 'child.txt'
    Set-Content $busy ('[Console]::TreatControlCAsInput = $true; $c = Start-Process ping -ArgumentList "-t","127.0.0.1" -WindowStyle Hidden -PassThru; ' +
                       'Set-Content "' + $childFile + '" $c.Id; $i = 0; while ($true) { $i++; Write-Host "working $i"; Start-Sleep -Milliseconds 700 }') -Encoding ASCII
    Set-Content $shell "& powershell -NoProfile -ExecutionPolicy Bypass -File '$busy'" -Encoding ASCII
    $name = 'relaystoptest' + (Get-Random)
    $out = (& hc run --bg --name $name powershell -NoExit -ExecutionPolicy Bypass -File $shell 2>&1 | Out-String) | ConvertFrom-Json
    $term = [string]$out.address
    $child = 0
    try {
      # Wait for the child's id to be written, not just for the file (a busy machine is slow to start two PowerShells).
      $t0 = Get-Date
      while (-not $child -and ((Get-Date) - $t0).TotalSeconds -lt 60) { Start-Sleep -Milliseconds 500; try { $child = [int](Get-Content $childFile -ErrorAction Stop) } catch {} }
      $g = (& hc get $term --json | ConvertFrom-Json); $shellPid = [int]$g.pid
      $agent = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$shellPid" | ForEach-Object { [int]$_.ProcessId })
      Check 'the agent and its child run before End-Stage' "$([bool]$agent.Count) $([bool]($child -and (Get-Process -Id $child -ErrorAction SilentlyContinue)))" 'True True'
      $e = End-Stage $term $false (Get-Date).AddMinutes(-1)   # it returns once they are gone, or after 10 s of looking
      Check 'End-Stage reports it killed' $e.killed 'True'
      if (-not $e.killed) { Write-Host "       $($e.text)" -ForegroundColor Red }
      Check 'the agent is gone' ([bool](@($agent | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count)) 'False'
      Check 'what it started (child) is gone' ([bool](Get-Process -Id $child -ErrorAction SilentlyContinue)) 'False'
      Check 'its terminal is ended (hc kill)' ([bool](Get-Process -Id $shellPid -ErrorAction SilentlyContinue)) 'False'
    } finally {
      if ($child -and (Get-Process -Id $child -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -eq 'PING' })) { Stop-Process -Id $child -Force -ErrorAction SilentlyContinue }
      # hc rm refuses a terminal that still runs (End-Stage failed), and under 'Stop' that message would end the suite
      # before its summary: end the terminal first (an error when it already ended), then remove it.
      try { & hc kill $name 2>&1 | Out-Null } catch {}
      Microsoft.PowerShell.Utility\Start-Sleep -Seconds 1
      try { & hc rm $name 2>&1 | Out-Null } catch {}
    }
  } else { Write-Host "`n(live part skipped)" -ForegroundColor DarkGray }
} finally {
  Get-ChildItem $tmp -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Attributes = 'Normal' } catch {} }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host ("`n{0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
