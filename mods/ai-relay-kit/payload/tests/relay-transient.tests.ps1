# Tests for T-064 (D-106): a stage whose agent stops on a temporary error (overloaded, 5xx, network, timeout, broken
# stream; 429 for Claude and Codex) is told to continue: detection, back-off with a fake clock, reset, give-up, the
# stall watchdog, what is never typed into, the setting, the record (resume, report).
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-transient.tests.ps1
# The real functions are loaded from ai-relay.ps1; hc, Send-Agent and Notify-User are stubs. No Herdr, no agent.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-report.ps1')
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Default-Of', 'Reset-Watch', 'Test-QuotaSignal', 'Test-TransientSignal', 'Get-TransientRetry', 'Step-Transient', 'Invoke-TransientRetry',
          'Test-ScreenMenu', 'Send-Nudge', 'Check-StageQuota', 'Close-QuotaWait', 'Watch-Stage', 'Stall-Minutes', 'Limit-StateNow')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) } }
$resumeAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'relay-runresume.ps1'), [ref]$null, [ref]$null)
foreach ($f in $resumeAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in @('ConvertTo-RunMap', 'ConvertTo-HistoryEntry')) { . ([scriptblock]::Create($f.Extent.Text)) } }

$Folder = Join-Path ([IO.Path]::GetTempPath()) 'relay-transient-proj'   # only its name is used; nothing is written
$Overnight = $false
$script:history = New-Object System.Collections.ArrayList
$script:defaults = $null; $script:usage = $null; $script:stageWait = ''; $script:stageWaitMin = 0.0
$script:typed = @(); $script:told = @(); $script:hcScreen = ''; $script:hcState = 'idle'; $script:hcMsg = ''; $script:sendAnswer = $null
function Find-Exe([string]$n, [string[]]$d) { return 'hc' }
function Invoke-Native([string]$exe, [string[]]$a, [int]$t = 60) {
  if ($a[0] -eq 'read') { return @{ Code = 0; Out = $script:hcScreen; Err = '' } }
  if ($a[0] -eq 'get') { return @{ Code = 0; Out = (@{ state = 'live'; status_ms = 1; status = @{ state = $script:hcState; msg = $script:hcMsg } } | ConvertTo-Json -Compress); Err = '' } }
  return @{ Code = 0; Out = ''; Err = '' }
}
function Send-Agent([string]$terminal, [string]$text) { $script:typed += $text; return $script:sendAnswer }
function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '', [string]$kind = 'info', [string]$key = '') { $script:told += "$kind|$key|$title|$body" }
function Start-Sleep { }
function Stop-Agent { $script:interrupted++ }
function Sel-Of($k, $d) { return $d }
function Fb-Of($k, $d) { return $d }
function Get-PlanUsage { return $null }

# ---------- screens (the wording of real transcripts where one exists) ----------
$el = [string][char]0x23BF; $dot = [string][char]0x25CF; $star = [string][char]0x273B; $dash = [string]::new([char]0x2500, 24)
$sq = [string][char]0x25A0; $md = [string][char]0x2014; $mid = [string][char]0x00B7; $ell = [string][char]0x2026; $bar = [string][char]0x2503
function Claude-Screen([string[]]$body) {
  return (@('> Implement T-057', "$dot Reading the files", '') + $body + @('', "$star Crunched for 4m 12s", '', $dash, '> ', $dash, "  protocol $mid opus $mid 5h 22%", '  >> bypass permissions on (shift+tab to cycle)')) -join "`n"
}
function Codex-Screen([string[]]$body) { return (@('> Implement the task', '') + $body + @('', '> Type a message', "  gpt-6.2-sol high $mid 80% context left")) -join "`n" }
$e529 = "  $el  API Error: 529 Overloaded. This is a server-side issue, usually temporary $md try again in a moment. If it persists, check https://status.claude.com."
$claude529 = Claude-Screen @($e529)
$msg529 = 'API Error: 529 Overloaded. This is a server-side issue, usually temporary'
function Sig([string]$screen, [string]$state = 'idle', [string]$msg = '', [string]$kind = 'claude', [bool]$changed = $false, $seen = @{}) {
  return Test-TransientSignal (($screen -replace '\s+', ' ').Trim()) $state $msg $kind $changed $seen @($screen -split "`r?`n")
}
function Is([string]$screen, [string]$state = 'idle', [string]$msg = '', [string]$kind = 'claude', [bool]$changed = $false) { return (Sig $screen $state $msg $kind $changed).isTransient }

Write-Host "`nA1: which screens are a temporary error" -ForegroundColor Cyan
Check 'Claude 529 (the 7 Dec screen), idle' (Is $claude529) 'True'
Check '... with Herdr state error' (Is $claude529 'error' $msg529) 'True'
Check '... Herdr error alone (the line scrolled away)' (Is (Claude-Screen @('  done')) 'error' $msg529) 'True'
Check '... named "API 529 overloaded"' (Sig $claude529).reason 'API 529 overloaded'
Check 'Claude 500 Internal server error' (Is (Claude-Screen @("  $el  API Error: 500 {`"type`":`"error`",`"error`":{`"type`":`"api_error`",`"message`":`"Internal server error`"}}"))) 'True'
Check 'Claude overloaded_error' (Is (Claude-Screen @("  $el  API Error: {`"type`":`"overloaded_error`",`"message`":`"Overloaded`"}"))) 'True'
Check 'Claude 429 rate limit' (Is (Claude-Screen @("  $el  API Error: 429 {`"type`":`"error`",`"error`":{`"type`":`"rate_limit_error`",`"message`":`"This request would exceed your organization's rate limit of 50 requests per minute`"}}"))) 'True'
Check 'Claude request timed out' (Is (Claude-Screen @("  $el  API Error: Request timed out."))) 'True'
Check 'Claude connection error' (Is (Claude-Screen @("$dot API Error: Connection error."))) 'True'
Check 'Claude cannot reach the API (ENOTFOUND)' (Is (Claude-Screen @("  $el  API Error: Can't reach the API server $md check your internet or DNS (ENOTFOUND)"))) 'True'
Check 'Claude connection lost mid-response' (Is (Claude-Screen @("  $el  API Error: Connection lost mid-response. The response above may be incomplete."))) 'True'
Check 'Codex stream disconnected' (Is (Codex-Screen @("$sq stream disconnected before completion: stream closed before response.completed")) 'idle' '' 'codex') 'True'
Check 'Codex retry limit 429' (Is (Codex-Screen @("$sq exceeded retry limit, last status: 429 Too Many Requests")) 'idle' '' 'codex') 'True'
Check 'Codex unexpected status 503' (Is (Codex-Screen @("$sq unexpected status 503 Service Unavailable: upstream connect error")) 'idle' '' 'codex') 'True'
Check 'Codex after its own reconnects ended' (Is (Codex-Screen @("  Reconnecting... 5/5", "$sq stream disconnected before completion: error sending request")) 'idle' '' 'codex') 'True'
Check 'OpenCode provider error' (Is (Codex-Screen @("$bar  Error: Provider returned error")) '' '' 'opencode') 'True'
Check 'OpenCode 502' (Is (Codex-Screen @("$bar  AI_APICallError: 502 Bad Gateway")) 'idle' '' 'opencode') 'True'
Check 'OpenCode upstream 503' (Is (Codex-Screen @("$bar  Error: Upstream error from DeepSeek: 503 Service Unavailable")) '' '' 'opencode') 'True'
Check 'Antigravity high traffic' (Is (Codex-Screen @('Our servers are experiencing high traffic right now, please try again in a minute.')) 'idle' '' 'antigravity') 'True'

Write-Host "`nA1: not while it works or retries by itself" -ForegroundColor Cyan
Check 'Claude working' (Is $claude529 'working') 'False'
Check 'Claude retrying by itself' (Is (Claude-Screen @("  $el  API Error: 529 Overloaded $mid Retrying in 5 seconds$ell (attempt 3/10)"))) 'False'
Check '... counted as its own retry' (Sig (Claude-Screen @("  $el  API Error: 529 Overloaded $mid Retrying in 5 seconds$ell (attempt 3/10)"))).selfRetry 'True'
Check 'Codex "Reconnecting... 2/5" below the error' (Is (Codex-Screen @("$sq stream disconnected before completion", '  Reconnecting... 2/5')) 'idle' '' 'codex') 'False'
Check 'Codex "stream error: ...; retrying 2/5"' (Is (Codex-Screen @("$sq stream error: stream disconnected before completion; retrying 2/5 in 400ms$ell")) 'idle' '' 'codex') 'False'
Check 'a running turn (esc to interrupt)' (Is (Claude-Screen @($e529, '> continue', "$star Working$ell (esc to interrupt)")) '') 'False'
Check 'OpenCode screen still changing' (Is (Codex-Screen @("$bar  Error: Provider returned error")) '' '' 'opencode' $true) 'False'
Check 'Antigravity screen still changing' (Is (Codex-Screen @('Error: 503 Service Unavailable')) 'idle' '' 'antigravity' $true) 'False'

Write-Host "`nA1: limits stay limits; what a continue cannot fix" -ForegroundColor Cyan
$lim = @(
  @('Claude 5-hour limit', 'claude', "  $el  You've hit your 5-hour limit $mid resets 3pm (Asia/Kolkata)"),
  @('Claude 429 that says usage limit reached', 'claude', "  $el  API Error: 429 usage limit reached"),
  @('Codex usage limit', 'codex', "$sq You've hit your usage limit. Upgrade to Pro, or try again later."),
  @('Antigravity credits too low', 'antigravity', 'Error: Your AI credits balance is too low to continue.'),
  @('OpenRouter rate limit exceeded', 'opencode', "$bar  Error: Rate limit exceeded: free-models-per-day"))
foreach ($c in $lim) {
  $s = Codex-Screen @($c[2])
  Check "$($c[0]): a limit, not temporary" "$((Test-QuotaSignal $s 'idle' '' $c[1] $false @{} $false).isLimit)|$(Is $s 'idle' '' $c[1])" 'True|False'
}
Check '... nor from Herdr''s error message' (Is (Claude-Screen @('  x')) 'error' "You've hit your 5-hour limit") 'False'
Check '400 prompt is too long' (Is (Claude-Screen @("  $el  API Error: 400 {`"type`":`"error`",`"error`":{`"type`":`"invalid_request_error`",`"message`":`"prompt is too long: 205000 tokens`"}}"))) 'False'
Check '401 / login' (Is (Claude-Screen @("  $el  API Error: 401 {`"type`":`"authentication_error`"} $mid Please run /login"))) 'False'
Check '... a later "prompt is too long" wins over an old 529' (Is (Claude-Screen @($e529, '> continue', "  $el  Prompt is too long"))) 'False'
Check 'billing problem' (Is (Claude-Screen @("  $el  Claude Code can't use your Claude subscription, usually because a payment is past due"))) 'False'
Check 'a permission prompt (menu)' (Is (Claude-Screen @($e529, ' Do you want to proceed?', ' > 1. Yes', '   2. No'))) 'False'
Check 'Herdr says it asks something' (Is $claude529 'blocked') 'False'
Check 'the agent ended: back at the shell' (Is (@($e529, 'PS C:\Users\x\proj>') -join "`n")) 'False'
Check 'code that talks about the error' (Is (Claude-Screen @("      12 +  `$e = 'API Error: 529 Overloaded'", '  ok   Claude 529: API Error: 529 Overloaded'))) 'False'
Check 'an ordinary failing build' (Is (Claude-Screen @('npm ERR! build failed', 'Error: connect ECONNREFUSED 127.0.0.1:5432'))) 'False'

# ---------- the flows, with a fake clock ----------
$st = [pscustomobject]@{ Role = 'executor'; Agent = 'claude' }
$t0 = Get-Date '2026-12-07 17:00'
function New-Entry { return [ordered]@{ n = 5; role = 'executor'; agent = 'claude'; model = 'default'; switches = @(); state = 'running' } }
function Start-Case { Reset-Watch; $script:typed = @(); $script:told = @(); $script:sendAnswer = $null; $script:e = New-Entry }
# One minute check at $min minutes after $t0.
function Tick([double]$min, [string]$screen, [string]$state = 'idle', [string]$msg = '', [int64]$statusMs = 1, [bool]$here = $false, [bool]$changed = $false) {
  $script:hcScreen = $screen
  $g = @{ state = 'live'; status_ms = $statusMs } | ConvertTo-Json -Compress
  Invoke-TransientRetry 't1' 'claude' $script:e $st 5 $here $screen $state $msg $changed $g ($t0.AddMinutes($min))
}
function Ms([double]$min) { return ([DateTimeOffset]$t0.AddMinutes($min)).ToUnixTimeMilliseconds() }
function Errors([int]$n) { $b = @($e529); for ($k = 1; $k -lt $n; $k++) { $b += '> continue', $e529 }; return (Claude-Screen $b) }
$busy = Claude-Screen @($e529, '> continue', "$dot Reading ai-relay.ps1", "$star Working$ell (esc to interrupt)")
$busyClean = Claude-Screen @("$dot Reading ai-relay.ps1", "$star Working$ell (esc to interrupt)")

Write-Host "`nA2: the back-off" -ForegroundColor Cyan
Start-Case
Tick 0 (Errors 1)
Check 'first sight: nothing typed yet' $script:typed.Count 0
Check '... the stall watchdog is paused' $script:watch.tPending 'True'
Check '... no record yet' ([bool]$script:e.transient) 'False'
Tick 1 (Errors 1)
Check 'after delaysMin[0] = 1 min: continue' ($script:typed -join ',') 'continue'
Check '... record 1 try' "$($script:e.transient.tries)|$($script:e.transient.total)|$($script:e.transient.gaveUp)" '1|1|False'
Check '... a switches line with the count' ([bool]($script:e.switches -match '17:01 API 529 overloaded: sent continue \(1/5\)')) 'True'
Tick 2 (Errors 2)
Tick 3 (Errors 2)
Check 'a second, new error: not before delaysMin[1] = 2 min' $script:typed.Count 1
Tick 4 (Errors 2)
Check '... then the second continue' "$($script:typed.Count)|$($script:e.transient.tries)" '2|2'
Tick 5 (Errors 3); Tick 9 (Errors 3)
Check 'the third waits 5 min' $script:typed.Count 2
Tick 10 (Errors 3)
Check '... and comes' $script:typed.Count 3

Start-Case
Tick 0 (Errors 1) 'error' $msg529 (Ms 0); Tick 1 (Errors 1) 'error' $msg529 (Ms 0)
Tick 2 $busy 'working'
foreach ($m in 3..12) { Tick $m (Errors 1) 'idle' }
Check 'the old message still on screen after it worked: not retried again' $script:typed.Count 1
Check '... and the stall watchdog applies again' $script:watch.tPending 'False'
foreach ($m in 13..16) { Tick $m (Claude-Screen @('  done')) 'error' $msg529 (Ms 0) }
Check 'a stale Herdr error state alone is not a new error' $script:typed.Count 1
Tick 17 (Claude-Screen @('  done')) 'error' $msg529 (Ms 16.5); Tick 19 (Claude-Screen @('  done')) 'error' $msg529 (Ms 16.5)
Check 'an error state set after the retry is one' $script:typed.Count 2

Start-Case
Tick 0 (Errors 1); Tick 1 (Errors 1)
foreach ($m in 2..3) { Tick $m (Errors 1) }
Check 'the retry brought no work: counted as unanswered' $script:typed.Count 1
Tick 4 (Errors 1)
Check '... retried after the next delay' $script:typed.Count 2

Start-Case
Tick 0 (Errors 1); Tick 1 (Errors 1)
# Fix round 1 (R1): the turn's output below the error is what says it worked, not Herdr's state time alone.
$shortTurn = Claude-Screen @($e529, '> continue', "$dot Done: the step is finished and the tests pass.")
foreach ($m in 2..12) { Tick $m $shortTurn 'idle' '' (Ms 1.2) }
Check 'a short turn between two looks (output below the error): the old message is not retried' "$($script:typed.Count)|$($script:watch.tPending)" '1|False'
Start-Case
Tick 0 (Errors 1); Tick 1 (Errors 1)
foreach ($m in 2..3) { Tick $m (Errors 2) 'idle' '' (Ms 1.2) }
Check 'a turn between two looks that ended on the error again: pending' "$($script:typed.Count)|$($script:watch.tPending)" '1|True'
Tick 4 (Errors 2) 'idle' '' (Ms 1.2)
Check '... retried after the next delay' $script:typed.Count 2
Start-Case
Tick 0 (Errors 1); Tick 1 (Errors 1)
foreach ($m in 2..3) { Tick $m (Errors 1) 'idle' '' (Ms 1.2) }
Check 'state set after the retry but the screen still ends on the error: not taken as work' "$($script:typed.Count)|$($script:watch.tPending)" '1|True'

Write-Host "`nR3: an error the agent got past is never answered" -ForegroundColor Cyan
$past = Claude-Screen @($e529, '> continue', "$dot I continued: the tests pass now.", '  Next I will update the docs.')
Check 'error, then agent output below it: not a temporary error' "$((Sig $past).isTransient)|$((Sig $past).atBottom)" 'False|False'
Start-Case
foreach ($m in 0..12) { Tick $m $past 'idle' }
Check '... idle with that screen: no retry, nothing pending' "$($script:typed.Count)|$($script:watch.tPending)|$([bool]$script:e.transient)" '0|False|False'
Start-Case
Tick 0 (Errors 1)
Check 'an error pending a retry ...' $script:watch.tPending 'True'
foreach ($m in 1..6) { Tick $m $past 'idle' }
Check '... that you got past by hand before the delay: nothing typed' "$($script:typed.Count)|$($script:watch.tPending)" '0|False'
$codexPast = Codex-Screen @("$sq stream disconnected before completion", '> continue', "$([char]0x2022) Ran tests", "  $([char]0x2514) 12 passed")
Check 'Codex: error, then its own output below it' (Is $codexPast 'idle' '' 'codex') 'False'
Check 'Claude: a tool result below the error' (Is (Claude-Screen @($e529, "  $el  Read 40 lines"))) 'False'
Check 'the error is the latest output: at the bottom' (Sig $claude529).atBottom 'True'
Check '... also with your continue and a summary below it' (Sig (Claude-Screen @($e529, '> continue', "  $el  API Error: Connection error.", "$star Worked for 1s"))).atBottom 'True'
Check '... a long error wrapped over several lines' (Is (Claude-Screen @("  $el  API Error: 500 {`"type`":`"error`",", '     "error":{"type":"api_error",', '     "message":"Internal server error"}}'))) 'True'
Check 'more than 8 unmarked lines below it: got past it' (Is (Claude-Screen (@($e529) + @(1..9 | ForEach-Object { "  line $_ of a long answer" })))) 'False'

Write-Host "`nA3: only real work resets the count" -ForegroundColor Cyan
Start-Case
Tick 0 (Errors 1); Tick 1 (Errors 1)
foreach ($m in 2..9) { Tick $m $busyClean 'working' }
Check '8 minutes of work: not reset yet' $script:e.transient.tries 1
Tick 10 (Errors 1)
Tick 11 (Errors 1); Tick 13 (Errors 1)
Check '... a new error then is the second try' "$($script:typed.Count)|$($script:e.transient.tries)" '2|2'
foreach ($m in 14..18) { Tick $m $busyClean 'working' }
Tick 19 (Claude-Screen @('  idle'))
foreach ($m in 20..26) { Tick $m $busyClean 'working' }
Check 'two short spells are not one long one' $script:e.transient.tries 2
foreach ($m in 27..30) { Tick $m $busyClean 'working' }
Check '10 minutes in a row: the count starts over' "$($script:e.transient.tries)|$($script:e.transient.total)|$($script:e.transient.gaveUp)" '0|2|False'
Start-Case
Tick 0 (Errors 1); Tick 1 (Errors 1)
$selfScreen = Claude-Screen @("  $el  API Error: 529 Overloaded $mid Retrying in 9 seconds$ell (attempt 7/10)")
foreach ($m in 2..20) { Tick $m $selfScreen 'working' }
Check 'the agent''s own retries never reset it' $script:e.transient.tries 1

Write-Host "`nA5: give up once" -ForegroundColor Cyan
Start-Case
$m = 0.0; $n = 1
Tick $m (Errors 1) 'error' $msg529 (Ms $m)
foreach ($d in 1, 2, 5, 10, 15) {
  $m += $d; Tick $m (Errors $n) 'error' $msg529 (Ms ($m - $d))
  $m += 1; $n = [math]::Min($n + 1, 3); Tick $m (Errors $n) 'error' $msg529 (Ms ($m - 0.5))
}
Check 'five continues in all' $script:typed.Count 5
foreach ($k in 1..40) { $m += 1; Tick $m (Errors 3) 'error' $msg529 (Ms ($m - 0.5)) }
Check '... no sixth' $script:typed.Count 5
Check '... exactly one needs-you' @($script:told | Where-Object { $_ -like 'needs-you|stage-5|transient|*' }).Count 1
Check '... no other notice' $script:told.Count 1
Check '... the record says so' "$($script:e.transient.tries)|$($script:e.transient.gaveUp)" '5|True'
Check '... and the switches' ([bool]($script:e.switches -match 'gave up after 5 retries')) 'True'
Check '... the stage goes on (state untouched)' $script:e.state 'running'
Check '... the stall rules apply again' $script:watch.tPending 'False'
Start-Case
$script:defaults = '{ "transientRetry": { "maxTries": 8, "delaysMin": [1] } }' | ConvertFrom-Json
$m = 0
foreach ($k in 1..30) { Tick $k (Errors 1) }
Check 'maxTries above the list repeats the last delay' "$($script:typed.Count)|$($script:e.transient.gaveUp)" '8|True'
$script:defaults = $null

Write-Host "`nA5 (tester): a lasting outage that fills the screen with the same message" -ForegroundColor Cyan
# Every 'continue' fails at once with the same lines and Herdr says idle (set after the retry). Once the old copies
# scroll out of the window the count of equal lines stops growing: the relay must still go on, then give up once.
$sq1 = "$sq stream disconnected before completion: error sending request"
$block = @($sq1, '  for url (https://chatgpt.com/backend-api/codex/responses)', '  request id: abc', '  - Worked for 1s')
Start-Case; $body = @() + $block; $since = 0.5
foreach ($k in 1..120) {
  $screen = Codex-Screen $body; $script:hcScreen = $screen; $before = $script:typed.Count
  $g = @{ state = 'live'; status_ms = (Ms $since) } | ConvertTo-Json -Compress
  Invoke-TransientRetry 't1' 'codex' $script:e $st 5 $false $screen 'idle' '' $false $g ($t0.AddMinutes($k))
  if ($script:typed.Count -gt $before) { $body += @('> continue') + $block; $since = $k + 0.3 }
}
Check 'five continues, as maxTries says' $script:typed.Count 5
Check '... then it gives up' ([bool]$script:e.transient.gaveUp) 'True'
Check '... with exactly one needs-you' @($script:told | Where-Object { $_ -like 'needs-you|stage-5|transient|*' }).Count 1
# Fix round 1 (R1): 4, 5 and 6 lines per failure, Claude, Codex and OpenCode wording; Herdr idle with its state set
# after each retry, and once more with Herdr's state time unknown (0).
$wording = @{
  claude   = @("  $el  API Error: 529 Overloaded. This is a server-side issue, usually temporary", '     try again in a moment.', '     If it persists, check https://status.claude.com.', '     (request req_011)', '     status 529', "$star Worked for 2s")
  codex    = @($sq1, '  for url (https://chatgpt.com/backend-api/codex/responses)', '  request id: abc', '  status: 503', '  retry after: 1s', '  - Worked for 1s')
  opencode = @("$bar  AI_APICallError: 502 Bad Gateway", "$bar  at https://openrouter.ai/api/v1/chat/completions", "$bar  provider: DeepSeek", "$bar  request: gen-123", "$bar  code: 502", "$bar  try again later")
}
foreach ($kind in 'claude', 'codex', 'opencode') {
  foreach ($size in 4, 5, 6) {
    foreach ($known in $true, $false) {
      $blk = @($wording[$kind][0..($size - 1)])
      Start-Case; $body = @() + $blk; $since = 0.5
      foreach ($k in 1..120) {
        $screen = $(if ($kind -eq 'claude') { Claude-Screen $body } else { Codex-Screen $body }); $script:hcScreen = $screen; $before = $script:typed.Count
        $g = @{ state = 'live'; status_ms = $(if ($known) { Ms $since } else { 0 }) } | ConvertTo-Json -Compress
        Invoke-TransientRetry 't1' $kind $script:e $st 5 $false $screen 'idle' '' $false $g ($t0.AddMinutes($k))
        if ($script:typed.Count -gt $before) { $body += @('> continue') + $blk; $since = $k + 0.3 }
      }
      $one = @($script:told | Where-Object { $_ -like 'needs-you|stage-5|transient|*' }).Count
      Check "$kind, $size lines per failure$(if (-not $known) { ', state time unknown' }): 5 continues, gave up, one needs-you" "$($script:typed.Count)|$([bool]$script:e.transient.gaveUp)|$one" '5|True|1'
    }
  }
}

Write-Host "`nA1 (tester): connection errors as Claude Code words them (strings in claude.exe)" -ForegroundColor Cyan
Check 'Claude "Unable to connect to API (ConnectionRefused)"' (Is (Claude-Screen @("  $el  API Error: Unable to connect to API (ConnectionRefused)"))) 'True'
Check 'Claude socket closed unexpectedly' (Is (Claude-Screen @("  $el  API Error: The socket connection was closed unexpectedly."))) 'True'
Check 'Claude FailedToOpenSocket' (Is (Claude-Screen @("  $el  API Error: Unable to connect to API (FailedToOpenSocket)"))) 'True'
Check '... named "connection error"' (Sig (Claude-Screen @("  $el  API Error: Unable to connect to API (ConnectionRefused)"))).reason 'connection error'
Check 'Cloudflare 522 (N1)' "$(Is (Claude-Screen @("  $el  API Error: 522 <html>Connection timed out</html>")))|$((Sig (Claude-Screen @("  $el  API Error: 522 <html>Connection timed out</html>"))).reason)" 'True|API 522'
Check 'none of them is a limit' (@("API Error: Unable to connect to API (ConnectionRefused)", 'API Error: The socket connection was closed unexpectedly', 'API Error: 522') | Where-Object { (Test-QuotaSignal $_ 'idle' '' 'claude' $false @{} $false).isLimit }).Count 0

Write-Host "`nA9 (tester): relay config knows the keys and rejects a bad delay list" -ForegroundColor Cyan
. (Join-Path $root 'relay-config.ps1')
$cat = @(Get-ConfigCatalog | Where-Object { $_.key -like 'transientRetry.*' })
Check 'five transientRetry keys in the catalog' $cat.Count 5
$dl = @($cat | Where-Object { $_.type -eq 'numberList' })[0]
foreach ($j in '[1,2,5,10,15]', '[0.5]') { Check "delaysMin $j is accepted" @(Test-ConfigValue $dl (('{"d":' + $j + '}') | ConvertFrom-Json).d $null).Count 0 }
foreach ($j in '[]', '[0]', '[1,-2]', '["1"]', '[1,null]', '5', '"1,2"') { Check "delaysMin $j is rejected" (@(Test-ConfigValue $dl (('{"d":' + $j + '}') | ConvertFrom-Json).d $null)[0].level) 'error' }

Write-Host "`nA4: the stall watchdog" -ForegroundColor Cyan
function Stall-Check { $script:watch.checked = [datetime]::MinValue; return (Watch-Stage 't1' 'claude' 5 $st 'x') }
Start-Case; $script:interrupted = 0
Tick 0 (Errors 1)
$script:hcScreen = Errors 1; $script:watch.last = ($script:hcScreen -replace '\s+', ' ').Trim()
$script:watch.changed = (Get-Date).AddMinutes(-200)
Check 'while a retry is pending: ok' (Stall-Check) 'ok'
Check '... no interrupt, nothing typed' "$($script:interrupted)|$($script:typed.Count)" '0|0'
Check '... and the stall time starts again' ([bool](((Get-Date) - $script:watch.changed).TotalMinutes -lt 1)) 'True'
$script:watch.tPending = $false; $script:watch.changed = (Get-Date).AddMinutes(-200)   # gave up
Check 'after giving up: the stall nudge, as before' "$(Stall-Check)|$($script:interrupted)|$($script:typed.Count)" 'ok|1|1'
$script:watch.changed = (Get-Date).AddMinutes(-200)
Check '... then stuck' (Stall-Check) 'stuck'

Write-Host "`nA6: never into a menu, a working agent or your own session" -ForegroundColor Cyan
Start-Case
$menu = Claude-Screen @($e529, ' Do you want to proceed?', ' > 1. Yes', '   2. No')
foreach ($m in 0..20) { Tick $m $menu 'idle' }
Check 'a menu: nothing' $script:typed.Count 0
foreach ($m in 21..40) { Tick $m (Errors 1) 'working' }
Check 'a working agent: nothing' $script:typed.Count 0
foreach ($m in 41..50) { Tick $m (Errors 1) 'blocked' }
Check 'an agent that asks: nothing' $script:typed.Count 0
Start-Case
Tick 0 (Errors 1)
$script:hcScreen = $menu   # a menu opens between the look and the typing: Send-Nudge looks again
Invoke-TransientRetry 't1' 'claude' $script:e $st 5 $false (Errors 1) 'idle' '' $false '{"state":"live"}' ($t0.AddMinutes(1))
Check 'a menu that just opened: Send-Nudge types nothing' "$($script:typed.Count)|$([bool]$script:e.transient)" '0|False'
Start-Case
Tick 0 (Errors 1) 'idle' '' 1 $true; Tick 1 (Errors 1) 'idle' '' 1 $true; Tick 2 (Errors 1) 'idle' '' 1 $true; Tick 3 (Errors 1) 'idle' '' 1 $true
Check 'your own session: nothing typed' $script:typed.Count 0
Check '... told once' @($script:told | Where-Object { $_ -like 'needs-you|stage-5|transient|*' }).Count 1
Start-Case
foreach ($m in 0..8) { Tick $m ((Errors 1) -replace '5h 22%', "5h $(22 + $m)%") 'idle' '' 1 $true }
Check '... also while its status line changes every minute' "$($script:typed.Count)|$(@($script:told | Where-Object { $_ -like 'needs-you|stage-5|transient|*' }).Count)" '0|1'
Start-Case
Tick 0 (Errors 1)
Invoke-TransientRetry 't1' 'claude' $script:e $st 5 $false (Errors 1) 'idle' '' $false '{"state":"finished"}' ($t0.AddMinutes(5))
Check 'an ended terminal: nothing' $script:typed.Count 0
Start-Case; $script:sendAnswer = @{ taken = $false; blocked = $false; why = 'it did not start on it'; typed = $true }
$script:nudgeMiss = @{}
Tick 0 (Errors 1); Tick 1 (Errors 1)
Check 'typed but not seen to start: it counts as a try' "$($script:typed.Count)|$($script:e.transient.tries)" '1|1'
$script:nudgeMiss = @{}
Start-Case; $script:sendAnswer = @{ taken = $false; blocked = $false; why = 'hc send failed' }
Tick 0 (Errors 1); Tick 1 (Errors 1)
Check 'nothing could be typed: not a try' "$($script:typed.Count)|$([bool]$script:e.transient)" '1|False'
$script:nudgeMiss = @{}; Tick 32 (Errors 1)
Check '... after half an hour of that: give up, say so' "$($script:e.transient.gaveUp)|$([bool]($script:told -match 'could not type'))" 'True|True'
$script:nudgeMiss = @{}; $script:sendAnswer = $null

Write-Host "`nA7: the setting" -ForegroundColor Cyan
$d = Get-TransientRetry
Check 'defaults' "$($d.enabled)|$($d.delaysMin -join ',')|$($d.maxTries)|$($d.resetAfterMin)|$($d.text)" 'True|1,2,5,10,15|5|10|continue'
$script:defaults = '{ "transientRetry": { "delaysMin": ["x", -1], "maxTries": "y", "resetAfterMin": 0, "text": "  " } }' | ConvertFrom-Json
$d = Get-TransientRetry
Check 'bad values fall back to the defaults' "$($d.delaysMin -join ',')|$($d.maxTries)|$($d.resetAfterMin)|$($d.text)" '1,2,5,10,15|5|10|continue'
$script:defaults = '{ "transientRetry": { "delaysMin": [0.5], "maxTries": 2, "resetAfterMin": 3, "text": "go on" } }' | ConvertFrom-Json
Start-Case; Tick 0 (Errors 1); Tick 1 (Errors 1)
Check 'own text and delay' ($script:typed -join ',') 'go on'
$script:defaults = '{ "transientRetry": { "enabled": false } }' | ConvertFrom-Json
Start-Case; foreach ($m in 0..30) { Tick $m (Errors 1) 'error' $msg529 (Ms $m) }
Check 'enabled false: no nudge, no notice, no field' "$($script:typed.Count)|$($script:told.Count)|$($script:e.Contains('transient'))|$($script:watch.tPending)" '0|0|False|False'
$script:defaults = $null

Write-Host "`nThe minute check itself (Check-StageQuota)" -ForegroundColor Cyan
function Run-Check { $script:watch.qchecked = [datetime]::MinValue; return (Check-StageQuota 't1' 'claude' $script:e $st 5 'msg' $false) }
Start-Case; $script:hcScreen = Errors 1; $script:hcState = 'error'; $script:hcMsg = $msg529
[void](Run-Check)
Check 'the 529 is seen, a retry pending' $script:watch.tPending 'True'
$script:watch.tErrAt = (Get-Date).AddMinutes(-2); [void](Run-Check)
Check '... and typed by the minute check' ($script:typed -join ',') 'continue'
Start-Case
$script:watch.tPending = $true; $script:watch.limit = $true; $script:watch.limitSince = Get-Date; $script:watch.limitNudge = Get-Date
$script:hcScreen = Claude-Screen @("  $el  You've hit your 5-hour limit"); $script:hcState = 'idle'; $script:hcMsg = ''
$script:fbOn = $false; [void](Run-Check)
Check 'a limit screen: no temporary-error retry' "$($script:typed.Count)|$($script:watch.tPending)" '0|False'
$script:hcState = 'idle'

Write-Host "`nA5/A8: the record after a run resume, and in the report" -ForegroundColor Cyan
Start-Case; Tick 0 (Errors 1); Tick 1 (Errors 1)
$json = ([ordered]@{ history = @($script:e) } | ConvertTo-Json -Depth 8) | ConvertFrom-Json
$script:e = ConvertTo-HistoryEntry $json.history[0]
Check 'restored: the record is a map again' "$($script:e.transient -is [System.Collections.IDictionary])|$($script:e.transient.tries)|$($script:e.transient.last -is [string])" 'True|1|True'
Reset-Watch; $script:typed = @()
Tick 10 (Errors 1); Tick 12 (Errors 1)
Check '... the count goes on from there' "$($script:typed.Count)|$($script:e.transient.tries)|$($script:e.transient.total)" '1|2|2'
$run = @{ project = 'p'; goal = 'g'; runTeam = 'coding'; judge = 'reviewer'; start = $t0; end = $t0.AddHours(1); stopped = ''; error = ''; hide = $false
          tasks = @(@{ id = 'T-001'; title = 't'; team = 'coding'; file = ''; state = 'done'; needsYou = ''; why = ''; verdict = 'APPROVED'; rounds = 0; awaiting = $false; unfinished = $false })
          stages = @([ordered]@{ n = 5; role = 'executor'; agent = 'claude'; model = 'x'; task = 'T-001'; team = 'coding'; state = 'done'; minutes = 3; transient = [ordered]@{ tries = 0; total = 3; gaveUp = $false } }
                     [ordered]@{ n = 6; role = 'tester'; agent = 'claude'; model = 'x'; task = 'T-001'; team = 'coding'; state = 'done'; minutes = 3; transient = ([pscustomobject]@{ tries = 5; total = 5; gaveUp = $true }) }
                     [ordered]@{ n = 7; role = 'reviewer'; agent = 'claude'; model = 'x'; task = 'T-001'; team = 'coding'; state = 'done'; minutes = 3 })
          single = $false; planStart = $null; planEnd = $null; uncommitted = @(); uncommittedBefore = 0; branch = ''; base = ''; head = ''; commits = 0; nightReport = '' }
$block = @(New-RunReports $run)[0].block
$risk = @($block -split "`n" | Where-Object { $_ -match 'temporary error' })
Check 'one report line per stage that had retries' $risk.Count 2
Check '... with the count' ([bool]($risk[0] -match 'stage 5 executor \(T-001\): .*sent a retry 3 time\(s\)\s*$')) 'True'
Check '... and that it gave up' ([bool]($risk[1] -match 'stage 6 .*5 time\(s\) and gave up')) 'True'

Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
