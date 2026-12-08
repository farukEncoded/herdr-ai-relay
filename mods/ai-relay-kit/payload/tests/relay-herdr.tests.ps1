# Tests for T-040: the AI Relay tab reports its state to Herdr (OSC 7501), every wait for you is one needs-you notice,
# and a fatal error says why. The real functions and the real trap are taken from ai-relay.ps1.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-herdr.tests.ps1
# No Pester needed. Everything is written to a temp folder; no agent, no Herdr, no network.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

$script:ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Notify-User', 'Format-RelayReport', 'Send-RelayState', 'Enter-UserWait', 'Exit-UserWait', 'Sync-RelayState',
          'Send-FatalNotice', 'Read-Choice', 'Set-NeedsYou', 'Wait-QueueApproval', 'Wait-QueueNeedsYou', 'Start-Overnight',
          'Select-OldRelayTabs', 'Get-NightBranchPlan', 'Ovn-Of', 'New-RelayPause')   # (T-051: the pre-flight only plans the branch)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -notin $want) { continue }
  $text = $f.Extent.Text
  # No test may wait for a real key: Read-Choice takes its plain Read-Host path, stubbed below.
  if ($f.Name -eq 'Read-Choice') { $text = $text.Replace('[void][Console]::KeyAvailable', "throw 'no keys'") }
  # The report goes into $out here (swapping the console's writer would swallow this file's own output too); the real
  # console write is checked in a child process below.
  if ($f.Name -eq 'Send-RelayState') { $text = $text.Replace('[Console]::Out.Write(', '[void]$script:out.Append(').Replace('[Console]::Out.Flush(); ', '') }
  . ([scriptblock]::Create($text))
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-herdr-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$Folder = Join-Path $tmp 'proj'; $relayDir = Join-Path $Folder '.ai\relay'; New-Item -ItemType Directory -Path $relayDir -Force | Out-Null
$pauseFile = Join-Path $relayDir 'PAUSE'; $stopFile = Join-Path $relayDir 'STOP'; $overnightFile = Join-Path $relayDir 'OVERNIGHT'
$file = Join-Path $script:usageDir 'notify.jsonl'
$Overnight = $false; $Explain = $false; $Cleanup = $false
$keepId = $env:HC_TERMINAL_ID
$script:out = New-Object System.Text.StringBuilder

function Lines { if (-not (Test-Path $file)) { return @() }; return @([IO.File]::ReadAllLines($file) | ForEach-Object { $_ | ConvertFrom-Json }) }
# The states printed since the last Reset, e.g. 'blocked,working'.
function States { return (@([regex]::Matches($out.ToString(), "\x1b\]7501;app=ai-relay:state=([^\x07]*)\x07") | ForEach-Object { $_.Groups[1].Value }) -join ',') }
function Reset([string]$state = 'working') {
  $script:relayState = $state; $script:userWait = $false; $script:notified = $null
  [void]$script:out.Clear()
  Remove-Item -LiteralPath $file, $pauseFile -Force -ErrorAction SilentlyContinue
}

# ---------- stubs: nothing here waits for a person ----------
function Read-Host([string]$prompt) {
  $script:atAsk += ,"$(States)"
  if ($script:answers.Count) { $a = $script:answers[0]; $script:answers = @($script:answers | Select-Object -Skip 1); return $a }
  return ''
}
function Write-Status([string]$state, $st = $null, [string]$label = '', [string]$terminal = '', [string]$waiting = '') { Sync-RelayState $state }
function Write-NightReport([string]$how, [switch]$IncludeCurrentQueue) { }
function Check-Controls { }
function Convert-ToOvernight { }
function Complete-RunReport { }
function Start-Sleep { if ($script:onSleep) { & $script:onSleep } }

try {
  $env:HC_TERMINAL_ID = 't9'
  $esc = [char]27; $bel = [char]7

  Write-Host "`nThe report" -ForegroundColor Cyan
  Check 'the OSC 7501 line' (Format-RelayReport 'blocked') "$esc]7501;app=ai-relay:state=blocked$bel"
  Check 'values never hold : ; or control characters' (Format-RelayReport "bl:oc;ked$bel$esc") "$esc]7501;app=ai-relay:state=blocked$bel"
  Reset ''
  Send-RelayState 'working'; Send-RelayState 'working'; Send-RelayState 'done'
  Check 'printed when the state changes, once each' (States) 'working,done'
  Reset ''; $env:HC_TERMINAL_ID = ''
  Send-RelayState 'blocked'; Enter-UserWait 'k' 't' 'b'; Exit-UserWait; Sync-RelayState 'finished'
  Check 'no HC_TERMINAL_ID: nothing is printed' $script:out.Length 0
  Check '... the notice is still written' @(Lines).Count 1
  $env:HC_TERMINAL_ID = 't9'

  # The real function in its own process: what reaches the terminal's output.
  $child = Join-Path $tmp 'child.ps1'
  $defs = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in @('Format-RelayReport', 'Send-RelayState') }, $true) | ForEach-Object { $_.Extent.Text })
  [IO.File]::WriteAllText($child, ($defs -join "`r`n") + "`r`nSend-RelayState 'blocked'`r`n")
  $raw = (& powershell -NoProfile -ExecutionPolicy Bypass -File $child | Out-String)
  Check 'it reaches the process output' ($raw.Trim() -ceq "$esc]7501;app=ai-relay:state=blocked$bel") 'True'

  Write-Host "`nA wait" -ForegroundColor Cyan
  Reset
  Enter-UserWait 'stage-3|time-limit' 'stage 3 hit its time limit' 'wait or next?'
  Check 'blocked inside the wait' (States) 'blocked'
  Write-Status 'running'; Write-Status 'waiting'; Write-Status 'paused'
  Check '... and the heartbeat does not end it' (States) 'blocked'
  Exit-UserWait
  Check 'working after it' (States) 'blocked,working'
  Exit-UserWait
  Check 'an exit without a wait prints nothing' (States) 'blocked,working'
  $n = @(Lines)
  Check 'one needs-you notice: key, title, body, tab' "$($n.Count)|$($n[0].kind)|$($n[0].key)|$($n[0].title)|$($n[0].body)|$($n[0].terminal)" `
    '1|needs-you|proj|stage-3|time-limit|proj: stage 3 hit its time limit|wait or next?|t9'
  Enter-UserWait 'stage-3|time-limit' 'stage 3 hit its time limit' 'wait or next?'; Exit-UserWait
  Check 'the same wait again: no second notice, still blocked while it waits' "$(@(Lines).Count)|$(States)" '1|blocked,working,blocked,working'
  Enter-UserWait 'stage-4|time-limit' 'stage 4 hit its time limit' 'wait or next?' 't5'; Exit-UserWait
  Check 'a different wait: its own notice, answered where it says' "$(@(Lines).Count)|$(@(Lines)[-1].terminal)" '2|t5'

  Write-Host "`nThe run's states" -ForegroundColor Cyan
  Reset ''
  Write-Status 'waiting'; Write-Status 'paused'
  Check 'before the first stage: nothing' (States) ''
  Write-Status 'running'; Write-Status 'running'; Write-Status 'waiting'; Write-Status 'finished'
  Check 'stages run: working; the run ends: done' (States) 'working,done'
  Reset
  Enter-UserWait 'k' 't' 'b'; Write-Status 'stopped'; Exit-UserWait
  Check 'a stop inside a wait ends done, not working' (States) 'blocked,done'
  Reset ''; $Explain = $true
  Write-Status 'running'; Write-Status 'stopped'; Send-FatalNotice 'x'
  $Explain = $false
  Check '-Explain reports no state and raises no notice' "$(States)|$(@(Lines).Count)" '|0'

  Write-Host "`nA question (Read-Choice)" -ForegroundColor Cyan
  Reset; $script:answers = @('n'); $script:atAsk = @()
  $a = Read-Choice "`nStart the fix round? [y]es / [n]o" 'y' 'T-001|fix-round-1' 'T-001: start a fix round?'
  Check 'the answer comes back' $a 'n'
  Check 'blocked while it asks, working after' "$($script:atAsk -join ';')|$(States)" 'blocked|blocked,working'
  Check '... one notice with the question' "$(@(Lines).Count)|$(@(Lines)[0].key)|$(@(Lines)[0].body)" '1|proj|T-001|fix-round-1|Start the fix round? [y]es / [n]o'
  Reset; $Overnight = $true; $script:atAsk = @()
  $a = Read-Choice 'Start the fix round?' 'y' 'k' 't'
  $Overnight = $false
  Check 'overnight asks nothing: no wait, no state, no notice' "$a|$($script:atAsk.Count)|$(States)|$(@(Lines).Count)" 'y|0||0'

  Write-Host "`nThe approval hold" -ForegroundColor Cyan
  Reset
  $script:judgeRole = 'reviewer'; $script:job = $null
  function Test-QueueApproval($task, [int]$after = 0) { return $true }
  $script:atHold = @()
  $script:onSleep = { $script:atHold += ,"$(States)"; Remove-Item -LiteralPath $pauseFile -Force -ErrorAction SilentlyContinue }
  $t = @{ id = 'T-002'; file = 'T-002.md' }
  $ok = Wait-QueueApproval $t 6>$null
  Check 'blocked while it holds, working when approved' "$ok|$($script:atHold[0])|$(States)" 'True|blocked|blocked,working'
  Check '... one needs-you notice' "$(@(Lines).Count)|$(@(Lines)[0].kind)|$(@(Lines)[0].key)" '1|needs-you|proj|T-002|approval'

  Write-Host "`nA queue paused on a blocked task" -ForegroundColor Cyan
  Reset
  $script:needsYou = $null; $script:needsYouTold = $null
  $why = Set-NeedsYou 'T-003' 'Put the key in .env.' 'tester' 6>$null
  $script:queueList = @(@{ id = 'T-003'; needsYou = $true; why = $why })
  function Update-NeedsYou([scriptblock]$statusOf) { return $true }
  $script:atHold = @()
  $r = Wait-QueueNeedsYou { 'planned' } 6>$null
  Check 'blocked while it holds, working on Resume' "$r|$($script:atHold[0])|$(States)" 'True|blocked|blocked,working'
  Check '... you are told once in all' "$(@(Lines).Count)|$(@(Lines)[0].key)" '1|proj|T-003|blocked'
  $script:queueList = @(@{ id = 'T-003'; needsYou = $true; why = 'Add the second key.' })
  $null = Wait-QueueNeedsYou { 'planned' } 6>$null
  Check 'blocked again with a new text: still one notice for the task (T-027)' @(Lines).Count 1
  Reset
  $script:needsYou = $null; $script:needsYouTold = $null
  $script:queueList = @(@{ id = 'T-004'; needsYou = $true; why = 'Decide.' })
  $null = Wait-QueueNeedsYou { 'planned' } 6>$null
  Check 'a pause for a task you were not told about: its notice' "$(@(Lines).Count)|$(@(Lines)[0].key)" '1|proj|T-004|blocked'
  $script:onSleep = $null

  Write-Host "`nThe overnight pre-flight" -ForegroundColor Cyan
  Reset ''
  function Git-Out([string[]]$gitArgs) { if ($gitArgs -contains '--is-inside-work-tree') { return 'true' }; if ($gitArgs -contains '--short') { return 'abc1234' }; return '' }
  function Night-LimitText { return 'until done' }
  function Codex-Trusts([string]$dir) { return $false }
  function Add-Content { }                                  # never the real ~/.codex/config.toml
  function Add-Type { }                                     # nor keep this PC awake
  function Refresh-PlanData { }
  function Plan-Lines { return @('claude 10%') }
  function Invoke-Native { return [pscustomobject]@{ Code = 0; Out = ''; Err = '' } }
  $script:skipPerms = $false; $script:stallMin = 20; $script:quotaWaitMax = 30; $TimeoutMin = 120
  $script:answers = @('y', 'y'); $script:atAsk = @(); $Overnight = $true
  Start-Overnight 6>$null
  $Overnight = $false
  Check 'both questions are asked blocked, then working' "$($script:atAsk -join ';')|$(States)" 'blocked;blocked|blocked,working'
  Check '... one notice for the pre-flight' "$(@(Lines).Count)|$(@(Lines)[0].key)" '1|proj|preflight'
  Remove-Item function:Add-Content, function:Add-Type, function:Invoke-Native

  Write-Host "`nA fatal error (the real trap)" -ForegroundColor Cyan
  Reset
  $trap = $ast.Find({ param($n) $n -is [Management.Automation.Language.TrapStatementAst] }, $true)
  $script:fatal = $null
  $run = [scriptblock]::Create("$($trap.Extent.Text)`nthrow 'herdr-app did not answer'")
  $caught = ''
  try { & $run 6>$null } catch { $caught = $_.Exception.Message }
  Check 'the error still ends the run' $caught 'herdr-app did not answer'
  $n = @(Lines)
  Check 'one error-level notice with the reason' "$($n.Count)|$($n[0].level)|$($n[0].kind)|$($n[0].key)|$($n[0].title)|$($n[0].body)" `
    '1|error|needs-you|proj|relay|error|proj: relay stopped by an error|herdr-app did not answer'
  Check 'the state is done' (States) 'done'
  Reset
  Send-FatalNotice ("a`r`nb " + ('x' * 400))
  Check 'a long reason is one line, cut at 300' "$((@(Lines)[0].body).Length)|$((@(Lines)[0].body) -match '[\r\n]')" '303|False'

  # T-040 tester: how a wait can end besides an answer.
  Write-Host "`nA wait that ends another way" -ForegroundColor Cyan
  Reset; $script:answers = @()
  function Read-Host([string]$prompt) { throw 'interrupted' }
  $caught = ''
  try { $null = Read-Choice 'Wait?' 'w' 'stage-1|time-limit' 'stage 1 hit its time limit' } catch { $caught = $_.Exception.Message }
  Check 'a question that is interrupted still leaves the wait' "$caught|$($script:userWait)|$(States)" 'interrupted|False|blocked,working'
  function Read-Host([string]$prompt) {
    $script:atAsk += ,"$(States)"
    if ($script:answers.Count) { $a = $script:answers[0]; $script:answers = @($script:answers | Select-Object -Skip 1); return $a }
    return ''
  }

  Reset
  function Check-Controls { Write-Status 'stopped'; throw 'stopped by STOP' }
  New-Item -ItemType File -Path $stopFile -Force | Out-Null
  $caught = ''
  try { $null = Wait-QueueApproval @{ id = 'T-005'; file = 'T-005.md' } 6>$null } catch { $caught = $_.Exception.Message }
  Check 'STOP during the approval hold ends done, not working' "$caught|$(States)" 'stopped by STOP|blocked,done'
  Remove-Item -LiteralPath $stopFile -Force
  function Check-Controls { }

  Reset
  $script:onSleep = { Remove-Item -LiteralPath $pauseFile -Force -ErrorAction SilentlyContinue }
  $null = Wait-QueueApproval @{ id = 'T-006'; file = 'T-006.md' } 6>$null
  $null = Wait-QueueApproval @{ id = 'T-006'; file = 'T-006.md' } 6>$null
  Check 'the same hold twice: blocked both times, one notice' "$(@(Lines).Count)|$(States)" '1|blocked,working,blocked,working'
  $script:onSleep = $null

  Reset ''
  function Add-Content { }
  function Codex-Trusts([string]$dir) { return $true }
  # 'exit' would end this file: the answer n is run with it turned into a return.
  $pre = ($ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-Overnight' }, $true)).Extent.Text
  . ([scriptblock]::Create($pre.Replace('function Start-Overnight', 'function Start-OvernightNo').Replace('exit 0 }', 'return }')))
  function Invoke-Native { throw 'a declined pre-flight must not create a branch' }
  $script:answers = @('n'); $script:atAsk = @(); $Overnight = $true
  Start-OvernightNo 6>$null
  $Overnight = $false
  Check 'a declined pre-flight ends done' (States) 'blocked,working,done'
  Remove-Item function:Add-Content, function:Invoke-Native

  $keys = @($ast.FindAll({ param($c) $c -is [Management.Automation.Language.CommandAst] -and $c.GetCommandName() -eq 'Read-Choice' }, $true) |
    ForEach-Object { $_.CommandElements[3].Extent.Text })
  Check 'every question has a key of its own' @($keys | Sort-Object -Unique).Count 6   # (T-057 added 'teamcheck')

  Write-Host "`nAn earlier relay's tab that reported its state" -ForegroundColor Cyan
  $ls = [pscustomobject]@{ spaces = @([pscustomobject]@{ tabs = @(
    [pscustomobject]@{ id = 'a'; name = 'AI Relay'; terminals = @([pscustomobject]@{ terminal = 'r1' }) },
    [pscustomobject]@{ id = 'b'; name = 'AI Relay'; terminals = @([pscustomobject]@{ terminal = 'r2' }) }) }) }
  $info = { param($app) [pscustomobject]@{ cwd = 'C:\work\proj'; state = 'live'; pid = 1; argv = @('powershell', '-NoExit')
    foreground = [pscustomobject]@{ pid = 1 }; status = [pscustomobject]@{ app = $app; state = 'done' } } }
  $infoOf = @{ r1 = (& $info 'ai-relay'); r2 = (& $info 'claude-code') }
  $screenOf = @{ r1 = 'PS C:\work\proj>'; r2 = 'PS C:\work\proj>' }
  Check 'it still closes; a tab with an agent stays' (@(Select-OldRelayTabs $ls $infoOf $screenOf 'C:\work\proj' 'me' '') -join ',') 'a'

  Write-Host "`nEvery wait calls the helper" -ForegroundColor Cyan
  # Read-Host and Read-Choice in the relay's own run. Not scanned: the one-off commands that ask in your own terminal
  # (relay config / guide / team). Not a wait: 'Ask', the set-up questions before a run exists (you just typed 'relay').
  function Find-Waits($tree, [string]$file) {
    $cmds = @($tree.FindAll({ param($c) $c -is [Management.Automation.Language.CommandAst] -and $c.GetCommandName() -in @('Read-Host', 'Read-Choice') }, $true))
    foreach ($c in $cmds) {
      $fn = $c.Parent
      while ($fn -and $fn -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }
      $in = if ($fn) { $fn.Name } else { '' }
      $scope = if ($fn) { $fn } else { $tree }
      $name = $c.GetCommandName()
      $ok = $false
      if ($name -eq 'Read-Choice') {
        $ok = ($c.CommandElements.Count -ge 5)   # prompt, night answer, key, title
      } elseif ($in -eq 'Ask') { $ok = $true }
      else {
        $near = @($scope.FindAll({ param($x) $x -is [Management.Automation.Language.CommandAst] -and $x.GetCommandName() -in @('Enter-UserWait', 'Exit-UserWait') }, $true))
        $before = @($near | Where-Object { $_.Extent.StartOffset -lt $c.Extent.StartOffset } | Sort-Object { $_.Extent.StartOffset }) | Select-Object -Last 1
        $ok = [bool]($before -and $before.GetCommandName() -eq 'Enter-UserWait')
        # An exit follows (Read-Choice's is in its finally).
        $ok = $ok -and @($near | Where-Object { $_.GetCommandName() -eq 'Exit-UserWait' -and $_.Extent.StartOffset -gt $c.Extent.StartOffset }).Count -gt 0
      }
      # Two waits of the pre-flight share one Enter: an answer read between them must not have left the wait.
      [pscustomobject]@{ file = $file; line = $c.Extent.StartLineNumber; call = $name; in = $in; ok = $ok }
    }
  }
  $commands = @('relay-config-write.ps1', 'relay-guide.ps1', 'relay-teams.ps1', 'relay-templates.ps1', 'relay-carryon.ps1')   # (relay templates install asks in your own terminal, T-046; so does relay resume, T-052)
  $waits = @(Find-Waits $ast 'ai-relay.ps1')
  foreach ($f in @(Get-ChildItem $root -Filter '*.ps1' | Where-Object { $_.Name -ne 'ai-relay.ps1' -and $_.Name -notin $commands }) +
                 @(Get-ChildItem (Join-Path $root 'bin') -Filter '*.ps1')) {
    $waits += @(Find-Waits ([Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)) $f.Name)
  }
  foreach ($w in $waits) { Write-Host "       $($w.file):$($w.line) $($w.call) in '$($w.in)'" -ForegroundColor DarkGray }
  Check 'every Read-Host / Read-Choice wait has its Enter-UserWait' (@($waits | Where-Object { -not $_.ok } | ForEach-Object { "$($_.file):$($_.line)" }) -join ',') ''
  Check 'the call sites, by function' (@($waits | ForEach-Object { "$($_.call) $($_.in)" }) -join "`n") (@(
    'Read-Choice Request-TeamAnyway'      # a team misses something: start anyway? (T-057)
    'Read-Host Ask'                       # set-up questions
    'Read-Host Read-Choice'               # no console keys
    'Read-Choice Run-Stage'               # quota wait
    'Read-Choice Run-Stage'               # time limit
    'Read-Choice Run-Job'                 # fix round
    'Read-Choice Run-Queue'               # approve the queue
    'Read-Choice Run-Queue'               # not approved
    'Read-Host Start-Overnight'           # pre-flight: Codex trust
    'Read-Host Start-Overnight'           # pre-flight: start
    'Read-Choice Ask-LaneNotApproved'     # a lane's task was not approved (T-047; the run relay asks, never a lane)
  ) -join "`n")
  $bad = [Management.Automation.Language.Parser]::ParseInput(
    "function A { `$x = Read-Host 'q' }`nfunction B { `$y = Read-Choice 'q' 'y' }`nfunction C { Enter-UserWait a b c; Exit-UserWait; `$z = Read-Host 'q'; Exit-UserWait }", [ref]$null, [ref]$null)
  Check 'the check catches a wait without the helper' (@(Find-Waits $bad 'x' | Where-Object { -not $_.ok }).Count) 3
  # The holds that read no key.
  $text = @{}; foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $text[$f.Name] = $f.Extent.Text }
  foreach ($name in @('Wait-QueueApproval', 'Wait-QueueNeedsYou', 'Run-Stage')) {
    Check "$name enters and leaves a wait" "$($text[$name] -match 'Enter-UserWait')|$($text[$name] -match 'Exit-UserWait')" 'True|True'
  }
  Check 'your own session''s question is a wait' ($text['Run-Stage'] -match 'Enter-UserWait "stage-\$i\|own-session"') 'True'
  Check 'only Read-Choice reads keys' @($text.Keys | Where-Object { $_ -ne 'Read-Choice' -and $text[$_] -match '\[Console\]::ReadKey' }).Count 0

  # ---------- T-041: labels, the terminal's identity, hc events, nudges judged by hc ----------
  & {   # a child scope: its stubs and the functions it loads end with it
    $need = @('Quote-Arg', 'ConvertTo-LabelValue', 'Project-Label', 'Register-StageTerminal', 'Get-TerminalRefusal', 'Get-ProjectTerminals',
              'Get-TerminalJson', 'Open-EventReader', 'Start-StageEvents', 'Stop-StageEvents', 'Test-StageEvent', 'Wait-StageEvent',
              'Read-SendAnswer', 'Send-Agent', 'Send-Nudge', 'Test-ScreenMenu', 'Close-StageTab', 'Close-TabsMode', 'Select-DoneTabs',
              'Close-RunTabs', 'End-Stage', 'Stop-Agent', 'Invoke-RelayCleanup', 'Get-TypedInfo', 'Get-ClaudeTranscript', 'Test-RealPromptLine', 'Count-RealPrompts', 'Count-Lines')
    foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in $need) { . ([scriptblock]::Create($f.Extent.Text)) } }
    $env:HC_TERMINAL_ID = 't9'
    function Find-Exe { return 'hc' }
    function Default-Of($k, $d) { if ($k -eq 'closeDoneGraceSeconds') { return $script:grace }; return $d }
    function Start-Sleep { param($Seconds, $Milliseconds) if ($Seconds) { $script:slept += ,[int]$Seconds }; if ($script:onSleep) { & $script:onSleep } }
    # hc: every call is kept; $script:hc answers it.
    function Invoke-Native($exe, $a, $t) {
      if ($exe -eq 'taskkill.exe') { $script:taskkilled += [int]$a[1]; return @{ Code = 0; Out = ''; Err = '' } }
      $script:calls += ,($a -join ' ')
      $r = & $script:hcAnswer $a
      if ($r -is [string]) { return @{ Code = 0; Out = $r; Err = '' } }
      return $r
    }
    function Calls([string]$verb) { return @($script:calls | Where-Object { $_ -eq $verb -or $_ -like "$verb *" }) }
    function Rec($born, $labels = $null, $cwd = $Folder, $state = 'idle', $turn = 1) {
      $o = [ordered]@{ address = 't5'; cwd = $cwd.Replace('\', '/'); created_ms = $born; pid = 100; state = 'live'; turn = $turn; status = @{ state = $state } }
      if ($labels) { $o.labels = $labels }
      return ($o | ConvertTo-Json -Compress -Depth 4)
    }
    $L = { param($project, $stage) @{ 'relay.project' = $project; 'relay.stage' = $stage } }
    $script:grace = 0; $script:onSleep = $null; $script:slept = @()

    Write-Host "`nT-041: labels" -ForegroundColor Cyan
    Check 'a value has no spaces or odd characters' (ConvertTo-LabelValue 'My App (v2)  = x') 'My-App-v2-x'
    Check '... a task id and a role stay as they are' "$(ConvertTo-LabelValue 'T-041') $(ConvertTo-LabelValue 'second-opinion.1_a')" 'T-041 second-opinion.1_a'
    Check '... nothing left: a dash' "$(ConvertTo-LabelValue '')|$(ConvertTo-LabelValue ' / ')|$(ConvertTo-LabelValue '-')" '-|-|-'
    Check '... never longer than 60' (ConvertTo-LabelValue ('a' * 90)).Length 60
    $script:stageTerms = $null; $script:calls = @(); $script:hcAnswer = { param($a) '' }
    Register-StageTerminal 't5' 3 'executor' 'T-041' (Rec 1000)
    Check 'the four labels, on the new terminal' ($script:calls -join ' / ') 'label t5 relay.project=proj relay.stage=3 relay.role=executor relay.task=T-041'
    Check '... remembered with its creation time' "$($script:stageTerms['t5'].born) $($script:stageTerms['t5'].stage) $($script:stageTerms['t5'].labelled)" '1000 3 True'
    $script:calls = @(); Register-StageTerminal 't6' 4 'tester' '' (Rec 1001)
    Check 'no task: relay.task=-' ($script:calls -join ' / ') 'label t6 relay.project=proj relay.stage=4 relay.role=tester relay.task=-'
    $keepFolder = $Folder; $Folder = Join-Path $tmp 'a project (2)'
    $script:calls = @(); Register-StageTerminal 't7' 1 'executor' 'T-1' (Rec 1002)
    Check 'a folder name with spaces is sanitised' ($script:calls -join ' / ') 'label t7 relay.project=a-project-2 relay.stage=1 relay.role=executor relay.task=T-1'
    $Folder = $keepFolder
    $script:calls = @(); Register-StageTerminal 't8' 1 'executor' 'T-1' (Rec 1003 $null 'C:\somewhere\else')
    Register-StageTerminal 't10' 1 'executor' 'T-1' 'not json'
    Check 'a terminal hc does not show in this project is not labelled' "$($script:calls.Count) $([bool]$script:stageTerms['t8']) $([bool]$script:stageTerms['t10'])" '0 False False'
    $script:hcAnswer = { param($a) @{ Code = 3; Out = ''; Err = '{"error":{"kind":"not_found"}}' } }
    Register-StageTerminal 't11' 5 'executor' 'T-1' (Rec 1004) 6>$null
    Check 'labelling that fails stops nothing: kept, marked unlabelled' "$($script:stageTerms['t11'].born) $($script:stageTerms['t11'].labelled)" '1004 False'
    $text41 = @{}; foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $text41[$f.Name] = $f.Extent.Text }
    Check 'new stages and takeovers are registered' "$($text41['Run-Stage'] -match 'Register-StageTerminal') $($text41['Start-Takeover'] -match 'Register-StageTerminal')" 'True True'

    Write-Host "`nT-041: the terminal's identity (D-064)" -ForegroundColor Cyan
    $script:stageTerms = @{ t5 = @{ stage = 3; born = [int64]1000; labelled = $true } }
    Check 'the stage''s own terminal' (Get-TerminalRefusal 't5' (Rec 1000 (& $L 'proj' '3'))) ''
    Check 'the same id, created at another time: refused' ([bool]((Get-TerminalRefusal 't5' (Rec 2000 (& $L 'proj' '3'))) -match 'another terminal')) 'True'
    Check '... even without labels' ([bool](Get-TerminalRefusal 't5' (Rec 2000))) 'True'
    Check 'labelled for another project: refused' (Get-TerminalRefusal 't5' (Rec 1000 (& $L 'other' '3'))) 'is labelled for project other'
    Check 'labelled for another stage: refused' (Get-TerminalRefusal 't5' (Rec 1000 (& $L 'proj' '4'))) 'is labelled for stage 4, not 3'
    Check 'an older run''s terminal without labels, unknown to this relay: as before' (Get-TerminalRefusal 't50' (Rec 77)) ''
    Check 'hc cannot answer: as before' "$(Get-TerminalRefusal 't5' '')$(Get-TerminalRefusal 't5' 'oops')" ''

    function Get-CimInstance { return @([pscustomobject]@{ ProcessId = 100; ParentProcessId = 4; CreationDate = (Get-Date).AddMinutes(-5); Name = 'x.exe'; CommandLine = '' },
                                        [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = (Get-Date).AddMinutes(-4); Name = 'x.exe'; CommandLine = '' }) }
    $script:calls = @(); $script:taskkilled = @(); $script:hcAnswer = { param($a) if ($a[0] -eq 'get') { return (Rec 2000 (& $L 'proj' '3')) }; '' }
    $e = End-Stage 't5' $false (Get-Date).AddMinutes(-1)
    Check 'End-Stage leaves another terminal alone: no interrupt, no kill, no process' "$($e.killed) $(@(Calls 'interrupt').Count) $(@(Calls 'kill').Count) $($script:taskkilled.Count)" 'False 0 0 0'
    Check '... and says so' ([bool]($e.text -match '^left alone: terminal t5 is another terminal')) 'True'
    $script:calls = @(); $script:hcAnswer = { param($a) if ($a[0] -eq 'get') { return (Rec 1000 (& $L 'proj' '3')) }; '' }
    $null = End-Stage 't5' $false (Get-Date).AddMinutes(-1)
    Check '... its own is ended as before' "$(@(Calls 'interrupt').Count) $(@(Calls 'kill').Count) $($script:taskkilled -contains 101)" '1 1 True'

    $script:sentTo = @{}; $script:herdr = @()
    function Herdr([string[]]$cmdArgs) { $script:herdr += ,($cmdArgs -join ' ') }
    function Find-TabOf([string]$t) { return @{ id = "tab-$t"; name = '3 executor - claude'; space = 's'; count = 1 } }
    $done = @{ n = 3; state = 'done'; here = $false }
    $script:hcAnswer = { param($a) Rec 2000 }
    $null = Close-StageTab $done 't5' 6>$null
    Check 'Close-StageTab keeps the tab of a terminal that is not the stage''s' $script:herdr.Count 0
    $script:hcAnswer = { param($a) Rec 1000 (& $L 'proj' '3') }
    $null = Close-StageTab $done 't5' 6>$null
    Check '... and closes the stage''s own' ($script:herdr -join ' / ') 'do tab.close --id tab-t5 --confirmed true'
    $script:grace = 60; $script:calls = @(); $script:herdr = @(); $script:states = @('working', 'idle'); $script:slept = @()
    $script:hcAnswer = { param($a) if ($a[0] -ne 'get') { return '' }; $s = $script:states[0]; $script:states = @($script:states | Select-Object -Skip 1); if (-not $s) { $s = 'idle' }; Rec 1000 (& $L 'proj' '3') $Folder $s }
    $null = Close-StageTab $done 't5' 6>$null
    Check 'an agent still working is waited for with hc wait, then its tab closes' "$(@(Calls 'wait') -replace '\d+$', 'N') $($script:herdr.Count)" 'wait t5 --timeout N 1'
    Check '... an hc wait that comes back at once does not spin' ($script:slept -join ',') '2'
    $script:grace = 0
    $script:history = @([ordered]@{ n = 3; state = 'done'; terminal = 't5'; here = $false }, [ordered]@{ n = 9; state = 'done'; terminal = 't12'; here = $false })
    $script:herdr = @(); $script:hcAnswer = { param($a) if ($a[1] -eq 't5') { return (Rec 2000) }; Rec 5 }
    $msg = (Close-RunTabs 6>&1 | Out-String).Trim()
    Check 'run end: the same rule' "$($script:herdr -join ' / ')" 'do tab.close --id tab-t12 --confirmed true'
    Check '... with the reason' ([bool]($msg -match 'kept stage 3 \(its terminal is another terminal')) 'True'

    Write-Host "`nT-041: relay cleanup finds stage terminals by label" -ForegroundColor Cyan
    function Get-LiveRelay { return $null }
    function Select-OrphanLaunchers { return @() }
    $born = [DateTimeOffset]::Now.AddMinutes(-3).ToUnixTimeMilliseconds()
    $tabOf = { param($id, $name, $terms) [pscustomobject]@{ id = $id; name = $name; terminals = @($terms | ForEach-Object { [pscustomobject]@{ terminal = $_ } }) } }
    $script:lsTabs = @(
      (& $tabOf 'renamed' 'keep an eye on this' @('l1')),     # labelled, any name
      (& $tabOf 'old' '2 tester - codex' @('o1')),            # an older run: no labels, found by name
      (& $tabOf 'mixed' 'my work' @('l2', 'u1')),             # a labelled pane inside your own tab: not touched
      (& $tabOf 'foreign' '4 executor - claude' @('f1')),     # labelled for another project
      (& $tabOf 'shell' 'my shell' @('u2')))
    function Herdr([string[]]$cmdArgs) { if ($cmdArgs[0] -eq 'ls') { return [pscustomobject]@{ spaces = @([pscustomobject]@{ tabs = $script:lsTabs }) } }; $script:herdr += ,($cmdArgs -join ' ') }
    $script:hcAnswer = { param($a)
      if ($a[0] -eq 'ls') { return '{"terminals":[{"address":"l1"},{"address":"l2"}]}' }
      $x = $a[1]
      if ($x -eq 'f1') { return (Rec $born (& $L 'other' '4')) }
      if ($x -in @('l1', 'l2')) { return (Rec $born (& $L 'proj' '1') $Folder $(if ($x -eq 'l1') { 'working' } else { 'idle' })) }
      return (Rec $born)
    }
    function Get-CimInstance { param($ClassName, $Filter, $ErrorAction)
      if ($Filter -eq 'ParentProcessId=100') {
        return @([pscustomobject]@{ ProcessId = 201; CreationDate = (Get-Date).AddMinutes(-1) },
                 [pscustomobject]@{ ProcessId = 202; CreationDate = (Get-Date).AddDays(-2) })   # older than the terminal: a stranger
      }
      return @()
    }
    $script:herdr = @(); $script:calls = @(); $script:taskkilled = @()
    $null = Invoke-RelayCleanup 6>$null
    Check 'asks hc for the project''s labelled terminals' (@(Calls 'ls')[0]) 'ls --all --label relay.project=proj --json'
    Check 'closes the labelled tab and the old unlabelled one; not a mixed tab, another project''s or your shell' `
      (($script:herdr | ForEach-Object { $_ -replace '^do tab\.close --id (\S+).*', '$1' }) -join ',') 'renamed,old'
    Check '... a working one: only processes started since the terminal are ended (D-064)' ($script:taskkilled -join ',') '201'
    $script:hcAnswer = { param($a) if ($a[0] -eq 'ls') { return @{ Code = 1; Out = ''; Err = 'no core' } }; if ($a[1] -eq 'f1') { return (Rec $born (& $L 'other' '4')) }; Rec $born }
    $script:herdr = @(); $null = Invoke-RelayCleanup 6>$null
    Check 'hc ls fails: tabs are found by name, as before' (($script:herdr | ForEach-Object { $_ -replace '^do tab\.close --id (\S+).*', '$1' }) -join ',') 'old'

    Write-Host "`nT-041: what an hc events line says" -ForegroundColor Cyan
    $state = @{}
    $snap = '{"channel":null,"seq":1,"terminals":[{"address":"t5","status":{"app":"claude-code","state":"working"}}]}'
    $ev = { param($type, $data, $term = 't5') '{"jsonrpc":"2.0","method":"event","params":{"data":' + $data + ',"seq":2,"terminal":"' + $term + '","type":"' + $type + '"}}' }
    $status = { param($s, $term = 't5') & $ev 'status' ('{"status":{"app":"claude-code","state":"' + $s + '"}}') $term }
    $got = @($snap, '{"jsonrpc":"2.0","method":"heartbeat","params":{"seq":2}}', (& $status 'working'), (& $status 'done'), (& $status 'done'),
             (& $ev 'turn' '{"state":"done","turn":2}'), (& $ev 'labels' '{}'), (& $status 'blocked' 't77'), 'not json', (& $ev 'finished' '{}'),
             (& $ev 'lost' '{}'), (& $ev 'restarted' '{}'), (& $status 'error')) | ForEach-Object { "$(Test-StageEvent $_ 't5' $state)"[0] }
    Check 'a change counts; snapshot, heartbeat, a repeat, labels, another terminal and junk do not' ($got -join '') 'FFFTFTFFFTTTT'

    Write-Host "`nT-041: the stage loop's wait" -ForegroundColor Cyan
    $stream = Join-Path $tmp 'events.jsonl'; $script:opened = @()
    $script:realOpen = ${function:Open-EventReader}
    function Open-EventReader([string]$label) { $script:opened += ,$label; return @{ proc = $null; reader = (New-Object System.IO.StreamReader($stream)) } }
    $script:stageTerms = @{ t5 = @{ stage = 3; born = [int64]1000; labelled = $true }; t6 = @{ stage = 4; born = [int64]1; labelled = $false } }
    $script:stageEvents = $null; $script:eventsRetryAt = $null; $script:slept = @()
    Check 'an unlabelled terminal: a plain sleep, no stream' "$(Wait-StageEvent 't6' 10) $(Wait-StageEvent 'gone' 10) $($script:slept -join ',') $($script:opened.Count)" 'poll poll 10,10 0'
    [IO.File]::WriteAllText($stream, (($snap, (& $status 'done'), (& $ev 'turn' '{"turn":2}')) -join "`n") + "`n")
    $script:slept = @(); $t0 = Get-Date
    $r = Wait-StageEvent 't5' 10
    Check 'an event ends the wait at once' "$r $(((Get-Date) - $t0).TotalSeconds -lt 5) $($script:slept.Count)" 'event True 0'
    Check '... the stream is this project''s' ($script:opened -join ',') 'relay.project=proj'
    Stop-StageEvents
    [IO.File]::WriteAllText($stream, '{"jsonrpc":"2.0","method":"heartbeat","params":{"seq":2}}' + "`n")
    $script:slept = @(); $script:opened = @(); $script:eventsRetryAt = $null
    $r = Wait-StageEvent 't5' 10
    Check 'a stream that ends (core restart): the rest of the poll interval is slept' "$r $($script:slept[-1] -in @(9, 10)) $([bool]$script:stageEvents)" 'poll True False'
    $script:slept = @(); $r = Wait-StageEvent 't5' 10
    Check '... then plain polls, without reopening at once' "$r $($script:slept -join ',') $($script:opened.Count)" 'poll 10 1'
    [IO.File]::WriteAllText($stream, $snap + "`n" + (& $status 'blocked') + "`n")
    $script:eventsRetryAt = (Get-Date).AddSeconds(-1)
    Check '... and it attaches again later' "$(Wait-StageEvent 't5' 10) $($script:opened.Count)" 'event 2'
    Stop-StageEvents
    function Open-EventReader([string]$label) { throw 'no hc' }
    $script:slept = @(); $script:eventsRetryAt = $null
    Check 'hc events cannot start: a plain poll' "$(Wait-StageEvent 't5' 10) $($script:slept -join ',')" 'poll 10'

    # The real reader on a real process: nothing blocks while the program stays quiet.
    ${function:Open-EventReader} = $script:realOpen
    $fakeDir = Join-Path $tmp 'fake hc'; New-Item -ItemType Directory $fakeDir -Force | Out-Null
    $fake = Join-Path $fakeDir 'hc.cmd'
    [IO.File]::WriteAllText($fake, "@powershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0emit.ps1`" %*`r`n")
    [IO.File]::WriteAllText((Join-Path $fakeDir 'emit.ps1'), "[IO.File]::WriteAllText((Join-Path `$PSScriptRoot 'args.txt'), (`$args -join ' '))`r`n" +
      "[Console]::Out.WriteLine('$snap')`r`n[Console]::Out.Flush()`r`nStart-Sleep -Seconds 4`r`n[Console]::Out.WriteLine('$(& $status 'done')')`r`n[Console]::Out.Flush()`r`nStart-Sleep -Seconds 6`r`n")
    function Find-Exe { return $fake }
    $script:eventsRetryAt = $null; $script:stageEvents = $null
    try {
      $t0 = Get-Date; $r = Wait-StageEvent 't5' 1
      Check 'a quiet stream: back at the time asked' "$r $(((Get-Date) - $t0).TotalSeconds -lt 3)" 'timeout True'
      $t0 = Get-Date; $r = Wait-StageEvent 't5' 30
      Check 'a line that comes later ends the wait then' "$r $(((Get-Date) - $t0).TotalSeconds -lt 15)" 'event True'
      Check '... hc was asked for events by label' ([IO.File]::ReadAllText((Join-Path $fakeDir 'args.txt'))) 'events --label relay.project=proj'
      $p = $script:stageEvents.proc
      Stop-StageEvents
      Check 'stopping ends the process' $p.HasExited 'True'
    } finally {
      Stop-StageEvents
      Get-WmiObject Win32_Process -Filter "Name='powershell.exe'" | Where-Object { "$($_.CommandLine)" -like "*$fakeDir*emit.ps1*" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    Check 'the stage loop waits this way and ends the stream with the stage' "$($text41['Run-Stage'] -match '\[void\]\(Wait-StageEvent \(\[string\]\$tab\.terminal\) 10\)') $($text41['Run-Stage'] -match 'Stop-StageEvents   # T-041')" 'True True'

    Write-Host "`nT-041: nudges judged by hc" -ForegroundColor Cyan
    function Find-Exe { return 'hc' }
    function Screen-Model { return '' }
    $script:screen = '> ready'; $script:answer = ''; $script:after = (Rec 1 $null $Folder 'idle' 1)
    $script:hcAnswer = { param($a)
      if ($a[0] -eq 'read') { return $script:screen }
      if ($a[0] -eq 'send') { return $script:answer }
      if ($a[0] -eq 'get') { return $script:after }
      return ''
    }
    function Go([string]$what = 'test') { $script:calls = @(); $script:slept = @(); return (Send-Nudge 't5' 'carry on' $script:e 'claude' 3 $what 6>$null) }
    function Fresh { $script:e = @{ n = 3; role = 'executor'; model = 'default'; switches = @() }; $script:sentTo = @{}; $script:nudgeMiss = @{}; $script:menuNoted = @{}; Reset }
    function Keys { return @(Calls 'keys').Count }
    Fresh; $script:answer = '{"started":true,"status":"idle","turn":1,"wait":{"reason":"timeout","status":"working"}}'
    Check 'hc says taken: sent' "$(Go)" 'True'
    Check '... with --wait, never --force' (@(Calls 'send')[0]) 'send t5 carry on --wait --timeout 5'
    Check '... no extra Enter, and counted as the relay''s own message' "$(Keys) $($script:sentTo['t5'])" '0 2'
    Fresh; $script:answer = @{ Code = 9; Out = ''; Err = '{"error":{"kind":"blocked","message":"t5 is blocked (waiting)"}}' }
    Check 'hc says blocked: not sent, no Enter into its question' "$(Go) $(Keys) $($script:sentTo.Count)" 'False 0 0'
    Check '... noted on the stage and told once as needs-you' "$([bool]($script:e.switches -match 'withheld')) $(@(Lines)[-1].key)" 'True proj|stage-3|menu'
    Fresh; $script:screen = "Do you want to proceed?`n> 1. Yes`n  2. No"; $script:answer = '{"started":true}'
    Check 'a menu on screen: nothing is typed at all' "$(Go) $(@(Calls 'send').Count) $(Keys)" 'False 0 0'
    $script:screen = '> ready'
    # get answers in turn: $script:gets, then $script:after.
    $script:hcPlain = $script:hcAnswer
    $script:hcAnswer = { param($a)
      if ($a[0] -eq 'get' -and $script:gets.Count) { $g = $script:gets[0]; $script:gets = @($script:gets | Select-Object -Skip 1); return $g }
      return (& $script:hcPlain $a) }
    Fresh; $script:answer = '{"started":false,"status":"idle","turn":1,"wait":{"reason":"not_started"}}'
    $script:gets = @((Rec 1 $null $Folder 'idle' 1), (Rec 1 $null $Folder 'working' 1))
    Check 'not started, then one Enter starts it (Codex): sent' "$(Go) $(Keys) $($script:sentTo['t5'])" 'True 1 2'
    $script:gets = @((Rec 1 $null $Folder 'idle' 1), (Rec 1 $null $Folder 'done' 2))
    Check '... or its turn already ended' "$(Go) $(Keys)" 'True 1'
    $script:gets = @((Rec 1 $null $Folder 'working' 1))
    Check 'it started just after hc looked: no Enter' "$(Go) $(Keys)" 'True 0'
    Fresh; $script:gets = @((Rec 1 $null $Folder 'blocked' 1))
    Check 'it asks something because of the message: no Enter into the question' "$(Go) $(Keys) $([bool]($script:e.switches -match 'withheld'))" 'False 0 True'
    Check '... the message went in: counted as the relay''s own, and the notice says so' "$($script:sentTo['t5']) $([bool](@(Lines)[-1].body -match 'pressed nothing after its message'))" '2 True'
    $script:gets = @(); $script:hcAnswer = $script:hcPlain
    Fresh; $script:after = (Rec 1 $null $Folder 'idle' 1)
    Check 'never started: not sent, not counted' "$(Go) $(Keys) $($script:sentTo.Count)" 'False 1 0'
    Check '... noted, and told as needs-you' "$([bool]($script:e.switches -match 'nudge not taken \(test\)')) $(@(Lines)[-1].key) $(@(Lines)[-1].kind)" 'True proj|stage-3|nudge needs-you'
    Check '... not typed again right away' "$(Go) $(@(Calls 'send').Count) $(@(Calls 'read').Count)" 'False 0 0'
    Check '... another message is its own' "$(Go 'other') $(@(Calls 'send').Count)" 'False 1'
    $script:nudgeMiss['t5|test'].until = (Get-Date).AddSeconds(-1)
    Check 'two minutes later it is tried again' "$(Go) $(@(Calls 'send').Count) $($script:nudgeMiss['t5|test'].count) $([int][math]::Round(($script:nudgeMiss['t5|test'].until - (Get-Date)).TotalMinutes))" 'False 1 2 2'
    $script:nudgeMiss['t5|test'].until = (Get-Date).AddSeconds(-1); $null = Go
    Check '... after three misses only every 30 minutes' "$([int][math]::Round(($script:nudgeMiss['t5|test'].until - (Get-Date)).TotalMinutes))" '30'
    $script:nudgeMiss['t5|test'].until = (Get-Date).AddSeconds(-1); $script:answer = '{"started":true,"status":"working","turn":1}'
    Check 'taken at last: the misses are forgotten' "$(Go) $($script:nudgeMiss.ContainsKey('t5|test'))" 'True False'
    Fresh; $script:answer = '{"started":null,"status":null,"turn":0}'
    Check 'a program that reports no state: Enter and counted as sent, as before' "$(Go) $(Keys)" 'True 1'
    Fresh; $script:answer = '{"started":false,"status":"idle","turn":1}'; $script:reads = 0
    $script:hcAnswer = { param($a) if ($a[0] -eq 'read') { $script:reads++; if ($script:reads -gt 1) { return "Do you want to proceed?`n> 1. Yes`n  2. No" }; return '> ready' }; if ($a[0] -eq 'send') { return $script:answer }; return '' }
    Check 'a menu that opened after the send: no Enter into it' "$(Go) $(Keys) $([bool]($script:e.switches -match 'withheld'))" 'False 0 True'
    Fresh; $script:hcAnswer = { param($a) if ($a[0] -eq 'send') { return @{ Code = 11; Out = ''; Err = '{"error":{"kind":"finished"}}' } }; return '> ready' }
    Check 'the terminal has ended: not sent' "$(Go) $(Keys) $([bool]($script:e.switches -match 'hc: finished'))" 'False 0 True'
    Check 'interrupts still go through hc interrupt' ([bool]($text41['Stop-Agent'] -match "@\('interrupt', \`$terminal\)")) 'True'

    Write-Host "`nT-041: answers and screens seen live (hc 0.1.23, Claude Code 2.1)" -ForegroundColor Cyan
    # A message to an agent in the middle of a turn: queued by the agent, hc answers started true after its timeout.
    Fresh; $script:hcAnswer = $script:hcPlain; $script:screen = '> ready'
    $script:answer = '{"started":true,"status":"working","turn":0,"wait":{"children":[],"ended":false,"exit_code":null,"reason":"timeout","signal":null,"status":"working","terminal":"t5","turn":0}}'
    Check 'mid-turn: taken, no extra Enter' "$(Go) $(Keys)" 'True 0'
    # The agent asked something because of the message: hc's status is still the old 'done', get says blocked.
    Fresh; $script:after = (Rec 1 $null $Folder 'blocked' 1)
    $script:answer = '{"started":false,"status":"done","turn":1,"wait":{"children":[],"ended":false,"exit_code":null,"reason":"not_started","signal":null,"status":"blocked","terminal":"t5","turn":1}}'
    Check 'not_started with a question open: no Enter' "$(Go) $(Keys)" 'False 0'
    $script:after = (Rec 1 $null $Folder 'idle' 1)
    $mark = [string][char]0x276F
    Check 'Claude''s folder-trust dialog is a menu' ([bool](Test-ScreenMenu " Security guide`n`n $mark No, exit`n   Yes, I trust this folder`n`n Enter to confirm - Esc to cancel")) 'True'
    Check 'Claude''s dialog after a turn is a menu' ([bool](Test-ScreenMenu "  Teach auto mode about your environment?`n  $mark 1. Yes`n    2. Not now`n    3. Don't show again`n`n  Enter to confirm - Esc to cancel`n$mark`n")) 'True'
    # Several changes already in the stream wake the loop once, not once each.
    ${function:Open-EventReader} = { param([string]$label) @{ proc = $null; reader = (New-Object System.IO.StringReader((($snap, (& $status 'working'), (& $status 'done'), (& $ev 'turn' '{"turn":2}'), (& $status 'idle')) -join "`n") + "`n")) } }
    $script:stageTerms = @{ t5 = @{ stage = 3; born = [int64]1000; labelled = $true } }
    $script:stageEvents = $null; $script:eventsRetryAt = $null; $script:slept = @()
    $first = Wait-StageEvent 't5' 10
    Check 'a burst of changes is taken in one wake' "$first $([bool]$script:stageEvents) $($script:slept.Count)" 'event False 0'
    Stop-StageEvents
  }
} finally {
  $env:HC_TERMINAL_ID = $keepId
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed"
if ($script:fail) { exit 1 }
