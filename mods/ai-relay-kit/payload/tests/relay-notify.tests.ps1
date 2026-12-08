# Tests for the notifications' shape (T-012): Notify-User writes kind, and key for what needs you; the same needs-you is
# written once per run; every call in ai-relay.ps1 says which kind it is. The panel's side: tests/notify.tests.mjs.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-notify.tests.ps1
# No Pester needed. Everything is written to a temp folder; no agent, no Herdr, no network.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$def = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Notify-User' }, $true)
. ([scriptblock]::Create($def.Extent.Text))

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-notify-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$Folder = Join-Path $tmp 'proj'
$file = Join-Path $script:usageDir 'notify.jsonl'
function Lines { if (-not (Test-Path $file)) { return @() }; return @([IO.File]::ReadAllLines($file) | ForEach-Object { $_ | ConvertFrom-Json }) }
function Last { return @(Lines)[-1] }

try {
  Write-Host "`nThe line" -ForegroundColor Cyan
  Notify-User 'proj: queue finished' '2 of 2 task(s) done.' 'success' 't1' -Kind 'info'
  $n = Last
  Check 'an info line: the fields' (($n.PSObject.Properties.Name) -join ',') 'id,at,project,title,body,level,terminal,kind'
  Check 'an info line: title, body, level, terminal, project unchanged' "$($n.title)|$($n.body)|$($n.level)|$($n.terminal)|$($n.project)" 'proj: queue finished|2 of 2 task(s) done.|success|t1|proj'
  Check 'an info line: kind' $n.kind 'info'
  Notify-User 'proj: stage 12 waits for you' 'The tester (claude) asks a question in its tab.' 'info' 't2' -Kind 'needs-you' -Key 'stage-12|question'
  $n = Last
  Check 'a needs-you line: kind and key (project + what)' "$($n.kind)|$($n.key)" 'needs-you|proj|stage-12|question'
  Check 'a needs-you line: its level is the caller''s' $n.level 'info'
  Notify-User 'proj: no key given' 'x' 'warning' '' -Kind 'needs-you'
  Check 'needs-you without a key gets one from its title' (Last).key 'proj|proj: no key given'
  Notify-User 'proj: plain call' 'x'
  Check 'no kind given: info, level warning as before' "$((Last).kind)|$((Last).level)" 'info|warning'
  Notify-User 'proj: odd kind' 'x' 'info' '' -Kind 'urgent'
  Check 'an unknown kind is info, and nothing fails' (Last).kind 'info'

  Write-Host "`nOnce per run" -ForegroundColor Cyan
  $before = @(Lines).Count
  1..3 | ForEach-Object { Notify-User 'proj: stage 3 shows a menu' 'menu A' 'warning' 't3' -Kind 'needs-you' -Key 'stage-3|menu' }
  Check 'the same key and body: written once' (@(Lines).Count - $before) 1
  Notify-User 'proj: stage 3 shows a menu' 'menu B' 'warning' 't3' -Kind 'needs-you' -Key 'stage-3|menu'
  Check 'the body changed: written again' (@(Lines).Count - $before) 2
  Notify-User 'proj: stage 3 shows a menu' 'menu A' 'warning' 't3' -Kind 'needs-you' -Key 'stage-3|menu'
  Check 'a body already written in this run: not again' (@(Lines).Count - $before) 2
  Notify-User 'proj: stage 3 shows a menu' 'MENU A' 'warning' 't3' -Kind 'needs-you' -Key 'stage-3|menu'
  Check 'bodies are compared exactly' (@(Lines).Count - $before) 3
  Notify-User 'proj: stage 4 shows a menu' 'menu A' 'warning' 't4' -Kind 'needs-you' -Key 'stage-4|menu'
  Check 'another key: written' (@(Lines).Count - $before) 4
  $before = @(Lines).Count
  1..2 | ForEach-Object { Notify-User 'proj: executor on codex' 'same' 'warning' '' -Kind 'info' -Key 'x' }
  Check 'info lines are never held back' (@(Lines).Count - $before) 2
  # A line that couldn't be written is tried again.
  $keep = $script:usageDir; $script:usageDir = Join-Path $tmp 'not-there'
  Notify-User 'proj: stage 5 is stuck' 'stuck' 'error' '' -Kind 'needs-you' -Key 'stage-5|stuck'
  $script:usageDir = $keep; $before = @(Lines).Count
  Notify-User 'proj: stage 5 is stuck' 'stuck' 'error' '' -Kind 'needs-you' -Key 'stage-5|stuck'
  Check 'a failed write does not count as written' (@(Lines).Count - $before) 1

  Write-Host "`nThe file" -ForegroundColor Cyan
  $bytes = [IO.File]::ReadAllBytes($file)
  Check 'UTF-8 without a BOM' ($bytes[0] -eq 0xEF) 'False'
  [IO.File]::WriteAllLines($file, [string[]](1..400 | ForEach-Object { "{`"id`":`"$_`"}" }))
  Notify-User 'proj: trim' 'x'
  Check 'over 400 lines: the last 200 are kept' "$(@(Lines).Count)|$((Last).title)" '200|proj: trim'

  Write-Host "`nThe callers" -ForegroundColor Cyan
  $calls = @($ast.FindAll({ param($c) $c -is [Management.Automation.Language.CommandAst] -and $c.GetCommandName() -eq 'Notify-User' }, $true))
  # T-045: the resume code has its own file; its calls follow the engine's.
  $resumeAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'relay-runresume.ps1'), [ref]$null, [ref]$null)
  $calls += @($resumeAst.FindAll({ param($c) $c -is [Management.Automation.Language.CommandAst] -and $c.GetCommandName() -eq 'Notify-User' }, $true))
  $got = foreach ($c in $calls) {
    $kind = ''; $key = ''
    $els = $c.CommandElements
    for ($i = 1; $i -lt $els.Count - 1; $i++) {
      if ($els[$i] -is [Management.Automation.Language.CommandParameterAst]) {
        if ($els[$i].ParameterName -eq 'Kind') { $kind = $els[$i + 1].Extent.Text.Trim("'") }
        if ($els[$i].ParameterName -eq 'Key') { $key = $els[$i + 1].Extent.Text.Trim('"') }
      }
    }
    "$kind $key".Trim()
  }
  $want = @(
    'needs-you teamcheck|$($c.team)'                # a team misses something: its work is not started (T-057)
    'info'                                          # ... or runs anyway (teamCheck warn, T-057)
    'needs-you stage-$i|question'                   # a stage asks a question
    'needs-you $key'                                # every wait for you (T-040: Enter-UserWait)
    'needs-you relay|error'                         # the relay stopped by an error (T-040)
    'needs-you $id|blocked'                         # a task waits for you (T-027)
    'info'                                          # a stage's terminal was restarted (T-044)
    'needs-you stage-$i|transient'                  # your own session stopped on a temporary error (T-064)
    'needs-you stage-$i|transient'                  # a stage still fails after the relay's retries (T-064)
    'info'                                          # Antigravity switched model
    'needs-you stage-$i|quota'                      # quota wait, nobody to take over
    'needs-you stage-$i|menu'                       # a menu or question is open
    'needs-you stage-$i|nudge'                      # a relay message was not taken (T-041)
    'info'                                          # the session shows another model after a nudge
    'info'                                          # another agent took over
    'info'                                          # a stage could not go to its machine: it runs here (T-050)
    'needs-you stage-$i|machine-sync'               # a stage's work could not come back from its machine (T-050)
    'needs-you machine|$($r.m.name)'                # a machine is unreachable while a stage runs there (T-050)
    'info'                                          # a stage on a machine was stopped; its work stays there (T-050)
    'info'                                          # a stage uses another agent
    'info'                                          # overnight: a stage ended after waiting for quota
    'needs-you stage-$i|stuck'                      # a stuck stage
    'info'                                          # a stage outside its task's chain
    'needs-you $($sel.task)|$($st.Role)|$label|no-agent'   # no allowed agent free
    'info'                                          # a machine is not used in this run (T-050)
    'info'                                          # queue finished
    'info'                                          # relay finished
    'info'                                          # the run resumed after a restart (T-045)
    'needs-you run|resume-failed'                   # a run that can't be resumed (T-045)
  )
  Check 'every call says its kind' @($got | Where-Object { $_ -notmatch '^(needs-you|info)\b' }).Count 0
  Check 'the calls, in order, with their kinds and keys' (@($got) -join "`n") ($want -join "`n")
  Check 'every needs-you call has a key' @($got | Where-Object { $_ -eq 'needs-you' }).Count 0
  Write-Host "`nWith its real callers" -ForegroundColor Cyan
  $sn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Set-NeedsYou' }, $true)
  . ([scriptblock]::Create($sn.Extent.Text))
  $script:needsYou = $null; $script:needsYouTold = $null
  $before = @(Lines).Count
  [void](Set-NeedsYou 'T-007' 'Put the key in .env.' 'tester')
  [void](Set-NeedsYou 'T-007' 'Put the key in .env.' 'reviewer')
  Check 'a blocked task: one line however often it is set' (@(Lines).Count - $before) 1
  Check 'a blocked task: kind and key' "$((Last).kind)|$((Last).key)" 'needs-you|proj|T-007|blocked'
  # The panel (lib.js NOTICE_FINISHED) shows the digest right away for titles that end like these.
  $calls0 = @($ast.FindAll({ param($c) $c -is [Management.Automation.Language.CommandAst] -and $c.GetCommandName() -eq 'Notify-User' }, $true))
  $finished = @($calls0 | ForEach-Object { $_.CommandElements[1].Extent.Text.Trim('"') } | Where-Object { $_ -match ': (queue|relay) finished$' })
  Check 'the two finished titles end as the panel expects' $finished.Count 2
} finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed"
if ($script:fail) { exit 1 }
