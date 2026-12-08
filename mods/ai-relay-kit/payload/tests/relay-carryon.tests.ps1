# Tests for 'relay resume' (T-052 part B, D-099): relay-carryon.ps1 (the plan, the start splat, the command) and its wiring in
# ai-relay.ps1 (-CarryOn). B3 (the plan equals the report's carry-on list, drops what is done or gone, refuses while a relay is
# live, no run.json), B4 (the start splat, nothing starts without a yes in an agent), B5 (a foreign folder, unbound effective
# options, the overnight end time), and a real child run of `ai-relay.ps1 -CarryOn -Json` on a fixture.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-carryon.tests.ps1
# No Pester needed. Everything is written to a temp folder; no agent, no Herdr, no network, nothing is started.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$what, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $what" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $what`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

# ---------- load ----------
. (Join-Path $root 'relay-queue.ps1')
. (Join-Path $root 'relay-report.ps1')
. (Join-Path $root 'relay-runresume.ps1')
. (Join-Path $root 'relay-carryon.ps1')
# What ai-relay.ps1 gives the commands: the live-relay check and the agent check (stubs), the real Set-NightLimits.
$script:live = $null; $script:agent = $null
function Get-LiveRelay([string]$folder) { return $script:live }
function Get-AgentAncestor { return $script:agent }
$script:asked = @(); $script:answer = 'n'
function Read-Host([string]$prompt) { $script:asked += $prompt; return $script:answer }
$script:started = @()
function Start-CarryOnRun([string]$scriptPath, $splat) { $script:started += , $splat; return 0 }
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in @('Set-NightLimits', 'Get-RunCarryOn') }, $true)) {
  . ([scriptblock]::Create($f.Extent.Text))
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-carryon-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$proj = Join-Path $tmp 'proj'
New-Item -ItemType Directory -Path (Join-Path $proj '.ai\tasks') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $proj '.ai\relay') -Force | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Write-Task([string]$id, [string]$status) { [IO.File]::WriteAllText((Join-Path $proj ".ai\tasks\$id-x.md"), "# $id Title $id $([char]0x2014) status: $status`n`nGoal`n", $utf8) }

try {
  # ---------- the fixture: a stopped queue (one source for the run.json and for the report it is compared with) ----------
  # T-001 done; T-002 running (build done, tester running); T-003 pending; T-004 needs you; T-005 not approved (CHANGES_REQUESTED);
  # T-006 pending but its file now says done; T-007 pending and its file is gone.
  function Hs($n, $role, $kind, $task, $state = 'done', $round = 0, $more = @{}) {
    $e = [ordered]@{ n = $n; role = $role; kind = $kind; round = $round; state = $state; task = $task; team = 'coding'; agent = 'claude'; model = 'claude-opus-5-5'; minutes = 5; free = $false; usage = $null }
    foreach ($k in $more.Keys) { $e[$k] = $more[$k] }
    return $e
  }
  $history = @((Hs 1 'planner' 'plan' ''), (Hs 2 'executor' 'build' 'T-001'), (Hs 3 'tester' 'check' 'T-001'), (Hs 4 'reviewer' 'judge' 'T-001' 'done' 0 @{ verdict = 'APPROVED' }),
               (Hs 5 'executor' 'build' 'T-002'), (Hs 6 'tester' 'check' 'T-002' 'running'),
               (Hs 7 'executor' 'build' 'T-005'), (Hs 8 'tester' 'check' 'T-005'), (Hs 9 'reviewer' 'judge' 'T-005' 'done' 0 @{ verdict = 'CHANGES_REQUESTED' }))
  $kinds = [ordered]@{ planner = 'plan'; executor = 'build'; tester = 'check'; reviewer = 'judge' }
  function Q($id, $state, $more = @{}) {
    $q = [ordered]@{ id = $id; title = "Title $id"; file = ''; agents = ''; src = ''; state = $state; verdict = ''; rounds = 0; why = ''; needsYou = $false; blockedBy = ''; team = 'coding'
                     depends = @(); handoff = ''; first = @(); stages = @(); kinds = $kinds }
    foreach ($k in $more.Keys) { $q[$k] = $more[$k] }
    return $q
  }
  $queue = @((Q 'T-001' 'done' @{ verdict = 'APPROVED' }), (Q 'T-002' 'running'), (Q 'T-003' 'pending'), (Q 'T-004' 'blocked' @{ needsYou = $true; why = 'pick a name' }),
            (Q 'T-005' 'not approved' @{ verdict = 'CHANGES_REQUESTED'; rounds = 2 }), (Q 'T-006' 'pending'), (Q 'T-007' 'pending'))
  foreach ($id in @('T-001', 'T-002', 'T-003', 'T-005')) { Write-Task $id 'planned' }
  Write-Task 'T-004' 'blocked'; Write-Task 'T-006' 'done'     # T-007: no file at all
  function Write-RunJson($args0, $bound, [bool]$ended = $true, $path = (Join-Path $proj '.ai\relay\run.json')) {
    $cp = [ordered]@{ updated = (Get-Date).ToString('o'); v = 1; runId = 'abc123def456'; ended = $ended; folder = 'C:\elsewhere\proj'; args = $args0; bound = $bound
                      reportStart = [ordered]@{ queue = $true; plan = $null; head = ''; porc = @() }; verdict = ''; jobRounds = 0; awaitingApproval = ''
                      history = $history; queue = $queue; allTasks = $queue }
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $cp -Depth 12), $utf8)
  }
  $argsFull = [ordered]@{ Folder = 'C:\elsewhere\proj'; Goal = 'Pending roadmap'; MaxRounds = 3; TimeoutMin = 60; Team = 'coding'; InHerdrTab = $true
                          Stages = 'executor=claude,tester=claude'; Loop = 'executor=claude,tester=claude'; Effort = 'recommended'; Model = 'default'
                          Quality = 'high'; Queue = $true; PauseOnUnapproved = $true; Tasks = 'T-001,T-002,T-003,T-004,T-005,T-006,T-007'
                          HereTerminal = 't9'; HereAgent = 'claude'; Overnight = $true; Until = '08:00'; MaxCycles = 3; Lanes = 2 }
  $bound = [ordered]@{ stages = $false; loop = $false; model = $false; effort = $false; timeout = $false; agentRoles = @() }
  Write-RunJson $argsFull $bound

  # the same run, as the report builder takes it (written by hand from the same lists)
  $T = { param($id, $state, $more = @{}) $t = @{ id = $id; title = "Title $id"; team = 'coding'; file = ''; state = $state; verdict = ''; rounds = 0; why = ''; needsYou = $false }; foreach ($k in $more.Keys) { $t[$k] = $more[$k] }; $t }
  $now = [datetime]'2026-12-07T02:30:00'
  $reportRun = @{ project = 'proj'; goal = 'g'; runTeam = 'coding'; start = $now.AddHours(-3); end = $now; stopped = 'STOP asked by you'; error = ''; single = $false; hide = $false
                  tasks = @((& $T 'T-001' 'done' @{ verdict = 'APPROVED' }), (& $T 'T-002' 'running' @{ unfinished = $true }), (& $T 'T-003' 'pending'),
                            (& $T 'T-004' 'blocked' @{ needsYou = $true; why = 'pick a name' }), (& $T 'T-005' 'not approved' @{ verdict = 'CHANGES_REQUESTED'; rounds = 2 }),
                            (& $T 'T-006' 'pending'), (& $T 'T-007' 'pending'))
                  stages = $history; uncommitted = @(); uncommittedBefore = 0; branch = ''; base = ''; head = ''; commits = ''; nightReport = '' }
  $report = @(New-RunReports $reportRun)[0]

  Write-Host "`nThe plan (B3)" -ForegroundColor Cyan
  $r = Get-CarryOnResult $proj '' $now
  Check 'B3 code 0, a plan and a start' "$($r.code)|$([bool]$r.splat)" '0|True'
  $ids = @($r.json.remaining | ForEach-Object { $_.id })
  Check 'B3 the tasks left, in queue order: what is done or gone is left out' ($ids -join ',') 'T-002,T-003,T-005'
  $reportLeft = @($report.json.remaining | Where-Object { $_ -notin @('T-006', 'T-007') })
  Check 'B3 ... the same ids in the same order as the report built from that run (minus what the files say is done or gone)' ($reportLeft -join ',') ($ids -join ',')
  Check 'B3 the report itself lists all five, in order' (@($report.json.remaining) -join ',') 'T-002,T-003,T-005,T-006,T-007'
  Check 'B3 states and why: unfinished says how far it got, not approved says CHANGES_REQUESTED' "$($r.json.remaining[0].state): $($r.json.remaining[0].why)|$($r.json.remaining[1].state)|$($r.json.remaining[2].state): $($r.json.remaining[2].why)" 'unfinished: built, not tested; the run stopped during stage 6 (tester)|notStarted|notApproved: CHANGES_REQUESTED after 2 fix round(s)'
  Check 'B3 the one that needs you is listed apart' (@($r.json.waiting) -join ',') 'T-004'
  Check 'B3 dropped, with why (said, not silent)' (@($r.json.dropped | ForEach-Object { "$($_.id): $($_.why)" }) -join '|') 'T-006: its task file now says status: done|T-007: its task file is not in .ai/tasks any more'
  Check 'B3 the printed plan says them too' "$(($r.lines -join "`n").Contains('Left out: T-006 (its task file now says status: done).'))|$(($r.lines -join "`n").Contains('Left out: T-007'))|$(($r.lines -join "`n").Contains('Waiting for you first: T-004'))" 'True|True|True'
  Check 'B3 the plain -Tasks equivalent is in the plan, in order' (($r.lines -join "`n").Contains('relay -Queue -Tasks "T-002,T-003,T-005"')) 'True'
  Check 'B3 the run ended: no "never ended" note' (($r.lines -join "`n").Contains('never ended')) 'False'
  Check 'B3 nothing was written or changed' "$(Test-Path (Join-Path $proj '.ai\relay\status.json'))|$(Test-Path (Join-Path $proj '.ai\relay\run.json'))" 'False|True'

  # a run that did not end (its tab never came back): the tab's resume is named, the carry-on is offered as a new run
  Write-RunJson $argsFull $bound $false
  $r = Get-CarryOnResult $proj '' $now
  Check 'B3 a run that never ended: says its tab''s resume brings it back, still offers the new run' "$(($r.lines -join "`n").Contains('never ended'))|$(($r.lines -join "`n").Contains('tab''s resume command'))|$([bool]$r.splat)" 'True|True|True'
  Write-RunJson $argsFull $bound

  # refuses while a relay is live (status.json heartbeat via Get-LiveRelay, or the run lock)
  $script:live = [pscustomobject]@{ stage = 4; relayTerminal = 't2' }
  $r = Get-CarryOnResult $proj '' $now
  Check 'B3 a live relay: exit 1, says so, no plan' "$($r.code)|$($r.error.Contains('A relay is running for proj (stage 4)'))|$([bool]$r.splat)" '1|True|False'
  $script:live = $null
  $lock = New-Object IO.FileStream((Join-Path $proj '.ai\relay\run.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  try { $r = Get-CarryOnResult $proj '' $now } finally { $lock.Dispose() }
  Check 'B3 a held run.lock: exit 1 as well' "$($r.code)|$($r.error.Contains('run.lock'))" '1|True'
  $r = Get-CarryOnResult $proj '' $now
  Check 'B3 ... and free again once the lock is gone' $r.code 0
  Remove-Item -LiteralPath (Join-Path $proj '.ai\relay\run.lock') -Force

  # no run.json, garbage, another version
  $runJson = Join-Path $proj '.ai\relay\run.json'
  Move-Item -LiteralPath $runJson -Destination "$runJson.keep"
  $r = Get-CarryOnResult $proj '' $now
  Check 'B3 no run.json: exit 1 with a reason' "$($r.code)|$($r.error.Contains('run.json is missing, unreadable or of another version'))" '1|True'
  [IO.File]::WriteAllText($runJson, '{ not json', $utf8)
  Check 'B3 unreadable run.json: exit 1' (Get-CarryOnResult $proj '' $now).code 1
  [IO.File]::WriteAllText($runJson, '{"v":2,"runId":"x","args":{}}', $utf8)
  Check 'B3 another version: exit 1' (Get-CarryOnResult $proj '' $now).code 1
  Remove-Item -LiteralPath $runJson -Force; Move-Item -LiteralPath "$runJson.keep" -Destination $runJson

  # an ended run with nothing left
  $all = $queue; $queue = @((Q 'T-001' 'done' @{ verdict = 'APPROVED' }), (Q 'T-006' 'done' @{ verdict = 'APPROVED' }))
  Write-RunJson $argsFull $bound
  $r = Get-CarryOnResult $proj '' $now
  Check 'B3 an ended run with nothing left: "nothing to carry on", code 0, nothing to start' "$($r.code)|$([bool]$r.splat)|$(($r.lines -join "`n").Contains('Nothing to carry on in proj'))|$(@($r.json.remaining).Count)" '0|False|True|0'
  $queue = $all; Write-RunJson $argsFull $bound

  # ---------- the start splat (B4) ----------
  Write-Host "`nThe start (B4)" -ForegroundColor Cyan
  $r = Get-CarryOnResult $proj '' $now
  $sp = $r.splat
  Check 'B4 no tab, id, resume, lane or "me" keys' ((@('InHerdrTab', 'RunId', 'ResumeFrom', 'ResumeRun', 'LaneOf', 'Lane', 'LaneSpace', 'LaneFix', 'HereTerminal', 'HereAgent', 'CarryOn', 'Json', 'Yes') | Where-Object { $sp.Contains($_) }) -join ',') ''
  Check 'B4 effective Stages/Loop/Effort/Model/TimeoutMin only when bound: none here' ((@('Stages', 'Loop', 'Effort', 'Model', 'TimeoutMin') | Where-Object { $sp.Contains($_) }) -join ',') ''
  Check 'B4 the saved options stay (team, Quality, MaxRounds, pause, overnight, lanes, goal)' "$($sp.Team)|$($sp.Quality)|$($sp.MaxRounds)|$($sp.PauseOnUnapproved)|$($sp.Overnight)|$($sp.Until)|$($sp.MaxCycles)|$($sp.Lanes)|$($sp.Goal)" 'coding|high|3|True|True|08:00|3|2|Pending roadmap'
  Check 'B4 Queue and Tasks: the plan''s, in order' "$($sp.Queue)|$($sp.Tasks)" 'True|T-002,T-003,T-005'
  # what the run chose is kept
  $bound2 = [ordered]@{ stages = $true; loop = $true; model = $true; effort = $false; timeout = $true; agentRoles = @() }
  Write-RunJson $argsFull $bound2
  $sp = (Get-CarryOnResult $proj '' $now).splat
  Check 'B4 ... chosen Stages/Loop/Model/TimeoutMin are kept, an unchosen Effort is not' ((@('Stages', 'Loop', 'Effort', 'Model', 'TimeoutMin') | Where-Object { $sp.Contains($_) }) -join ',') 'Stages,Loop,Model,TimeoutMin'
  Write-RunJson $argsFull $bound

  # the command: an agent without -Yes starts nothing; with -Yes it starts once; a terminal asks
  $script:started = @(); $script:asked = @()
  $script:agent = 'claude.exe'
  $out = (Invoke-CarryOn $proj 'ai-relay.ps1' $false $false '' 6>&1 | Out-String)
  Check 'B4 in an agent without -Yes: the plan only, nothing started, no question' "$($script:started.Count)|$($script:asked.Count)|$($out.Contains('Not started: claude.exe runs this'))|$($out.Contains('-Yes'))" '0|0|True|True'
  $code = Invoke-CarryOn $proj 'ai-relay.ps1' $false $true '' 6>&1 | Where-Object { $_ -is [int] } | Select-Object -Last 1
  Check 'B4 in an agent with -Yes: it starts, once, with the splat' "$($script:started.Count)|$($script:started[0].Tasks)|$($script:started[0].Folder)" "1|T-002,T-003,T-005|$proj"
  $script:started = @(); $script:agent = $null; $script:answer = 'n'
  $null = (Invoke-CarryOn $proj 'ai-relay.ps1' $false $false '' 6>&1 | Out-String)
  Check 'B4 in a terminal: asks y/N, a no starts nothing' "$($script:asked.Count)|$($script:started.Count)" '1|0'
  $script:answer = 'y'
  $null = (Invoke-CarryOn $proj 'ai-relay.ps1' $false $false '' 6>&1 | Out-String)
  Check 'B4 ... a yes starts it' "$($script:asked.Count)|$($script:started.Count)" '2|1'
  $script:started = @(); $script:asked = @()
  $sw = New-Object IO.StringWriter; $was = [Console]::Out; [Console]::SetOut($sw)   # (-Json writes straight to the console)
  try { $null = (Invoke-CarryOn $proj 'ai-relay.ps1' $true $true '' 6>&1 | Out-String) } finally { [Console]::SetOut($was) }
  $jj = $null; try { $jj = $sw.ToString() | ConvertFrom-Json } catch {}
  Check 'B4 -Json starts nothing and asks nothing (even with -Yes), and prints the plan as JSON' "$($script:started.Count)|$($script:asked.Count)|$(@($jj.remaining).Count)" '0|0|3'
  $script:live = [pscustomobject]@{ stage = 4; relayTerminal = 't2' }
  $script:started = @()
  $null = (Invoke-CarryOn $proj 'ai-relay.ps1' $false $true '' 6>&1 | Out-String)
  Check 'B4 a live relay: not even -Yes starts anything' $script:started.Count 0
  $script:live = $null

  # ---------- a foreign folder, unbound effective options, the overnight end time (B5) ----------
  Write-Host "`nThe options and the end time (B5)" -ForegroundColor Cyan
  $r = Get-CarryOnResult $proj '' $now
  Check 'B5 the splat has the folder given, not the one run.json saved' "$($r.splat.Folder)|$($r.json.args.Folder)" "$proj|$proj"
  Check 'B5 no effective Stages / Model in the splat or the JSON args' "$($r.splat.Contains('Stages'))|$($r.splat.Contains('Model'))|$($r.json.args.Contains('Stages'))" 'False|False|False'
  Check 'B5 the plan names the end time the relay''s own Until parser gives now (02:30 -> Mon 08:00 today, in 5 h 30 min)' (($r.lines -join "`n").Contains('overnight until Mon 07 Dec 08:00 (in 5 h 30 min)')) 'True'
  $late = [datetime]'2026-12-07T09:00:00'
  $r2 = Get-CarryOnResult $proj '' $late
  Check 'B5 after 08:00 it is tomorrow''s 08:00, and the plan says how far that is' (($r2.lines -join "`n").Contains('overnight until Tue 08 Dec 08:00 (in 23 h 0 min)')) 'True'
  $r3 = Get-CarryOnResult $proj '12:00' $late
  Check 'B5 -Until replaces the saved time for an overnight run' "$($r3.splat.Until)|$(($r3.lines -join "`n").Contains('overnight until Mon 07 Dec 12:00'))" '12:00|True'
  $r4 = Get-CarryOnResult $proj 'done' $now
  Check 'B5 -Until done: until all tasks are done' (($r4.lines -join "`n").Contains('overnight, until all tasks are done')) 'True'
  $r5 = Get-CarryOnResult $proj 'half past eight' $now
  Check 'B5 an unreadable -Until stops with a reason' "$($r5.code)|$($r5.error.Contains('Can''t read -Until'))" '1|True'
  # -Until on a run that was not overnight changes nothing
  $argsDay = [ordered]@{}; foreach ($k in $argsFull.Keys) { if ($k -notin @('Overnight', 'Until', 'MaxCycles')) { $argsDay[$k] = $argsFull[$k] } }
  Write-RunJson $argsDay $bound
  $r6 = Get-CarryOnResult $proj '12:00' $now
  Check 'B5 a daytime run: -Until is ignored, no overnight in the plan' "$($r6.splat.Contains('Until'))|$(($r6.lines -join "`n").Contains('overnight'))" 'False|False'
  Write-RunJson $argsFull $bound

  Write-Host "`nThe -Until reader (shared with the overnight run)" -ForegroundColor Cyan
  $x = Resolve-NightUntil '7' $now;      Check 'Until "7" is 07:00' $x.at.ToString('HH:mm') '07:00'
  $x = Resolve-NightUntil '02:00' $now;  Check 'a time already past is tomorrow''s' $x.at.ToString('dd HH:mm') '08 02:00'
  $x = Resolve-NightUntil 'DONE' $now;   Check 'done = no limit' "$($x.until)|$($x.at -eq [datetime]::MaxValue)" 'done|True'
  Check 'garbage = $null' ($null -eq (Resolve-NightUntil 'nope' $now)) 'True'
  $script:Until = '08:00'; $script:untilAt = $null; Set-NightLimits
  Check 'Set-NightLimits still sets the end from it' "$($script:Until)|$($script:untilAt.ToString('HH:mm'))" '08:00|08:00'
  $script:Until = 'until done'; Set-NightLimits
  Check 'Set-NightLimits: "until done" = done, no limit' "$($script:Until)|$($script:untilAt -eq [datetime]::MaxValue)" 'done|True'
  $script:Until = 'soon'; $err = ''; try { Set-NightLimits } catch { $err = $_.Exception.Message }
  Check 'Set-NightLimits: unreadable still throws the same message' $err "Overnight: can't read -Until 'soon' (use a time like 08:00, or 'done')."

  # ---------- a single run (no queue) ----------
  Write-Host "`nA run without a queue" -ForegroundColor Cyan
  $cp1 = [ordered]@{ updated = (Get-Date).ToString('o'); v = 1; runId = 'single000001'; ended = $false; args = [ordered]@{ Folder = $proj; Goal = 'one task'; Team = 'coding' }; bound = $bound
                     reportStart = [ordered]@{ queue = $false }; verdict = ''; jobRounds = 0; awaitingApproval = ''; history = @((Hs 1 'executor' 'build' 'T-003'), (Hs 2 'tester' 'check' 'T-003' 'running')) }
  [IO.File]::WriteAllText($runJson, (ConvertTo-Json -InputObject $cp1 -Depth 12), $utf8)
  $r = Get-CarryOnResult $proj '' $now
  Check 'a run that never ended with one task: that task is left; a queue run with it is offered' "$(@($r.json.remaining | ForEach-Object { $_.id }) -join ',')|$($r.splat.Tasks)|$($r.splat.Queue)" 'T-003|T-003|True'
  $cp1.ended = $true; $cp1.verdict = 'APPROVED'
  [IO.File]::WriteAllText($runJson, (ConvertTo-Json -InputObject $cp1 -Depth 12), $utf8)
  Check 'an approved single run: nothing to carry on' ((Get-CarryOnResult $proj '' $now).splat -eq $null) 'True'
  Write-RunJson $argsFull $bound

  # ---------- Show-Summary and the report's own list (B2): the same words, with the folder ----------
  Write-Host "`nThe console summary (B2)" -ForegroundColor Cyan
  $co = Get-CarryOn @(@{ id = 'T-002'; state = 'unfinished' }, @{ id = 'T-003'; state = 'notStarted' }, @{ id = 'T-004'; state = 'needsYou' })
  $cmdText = 'relay resume -Folder "' + $proj + '"'
  $lines = @(Format-CarryOn $co.remaining $co.waiting $cmdText)
  Check 'B2 the console line has the folder in the command, the -Tasks list the plain ids, the waiting ones last' "$($lines[0].Contains($cmdText))|$($lines[1].Contains('-Tasks "T-002,T-003"'))|$($lines[2])" 'True|True|after you act: T-004 (needs you)'
  # the real Show-Summary (git history and LOG lines are empty in a temp folder)
  $ss = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Show-Summary' }, $true)
  . ([scriptblock]::Create($ss.Extent.Text))
  $Folder = $proj; $script:history = @(); $script:needsYou = $null
  $script:carryOnRun = $co
  $sum = (Show-Summary 6>&1 | Out-String -Width 4096)
  Check 'B2 Show-Summary prints "Carry on:" with the exact command, the -Tasks list and who must act first' "$($sum.Contains('Carry on:'))|$($sum.Contains($cmdText))|$($sum.Contains('-Tasks "T-002,T-003"'))|$($sum.Contains('after you act: T-004 (needs you)'))" 'True|True|True|True'
  $script:carryOnRun = @{ remaining = @(); waiting = @('T-004') }
  Check 'B2 ... and nothing about it when nothing is left' ((Show-Summary 6>&1 | Out-String).Contains('Carry on')) 'False'
  $script:carryOnRun = $null
  Check 'B2 ... or when the report step did not run' ((Show-Summary 6>&1 | Out-String).Contains('Carry on')) 'False'

  # ---------- the real script: -CarryOn -Json on the fixture, in a child process ----------
  Write-Host "`nThe real command (child process)" -ForegroundColor Cyan
  $psExe = Join-Path $PSHOME 'powershell.exe'; if (-not (Test-Path $psExe)) { $psExe = (Get-Process -Id $PID).Path }
  $relay = Join-Path $root 'ai-relay.ps1'
  $before = [IO.File]::ReadAllText($runJson)
  $o = & $psExe -NoProfile -ExecutionPolicy Bypass -File $relay -CarryOn -Json -Folder $proj 2>&1 | Out-String
  $code = $LASTEXITCODE
  $j = $null; try { $j = $o | ConvertFrom-Json } catch {}
  Check 'child: -CarryOn -Json exits 0 and prints only JSON' "$code|$([bool]$j)" '0|True'
  Check 'child: the JSON lists the ids in order, the folder given is in args' "$(@($j.remaining | ForEach-Object { $_.id }) -join ',')|$($j.args.Folder -eq $proj)|$(@($j.waiting) -join ',')" 'T-002,T-003,T-005|True|T-004'
  Check 'child: run.json is untouched, nothing was started (no status.json, no run.lock, no .gitignore made)' "$([IO.File]::ReadAllText($runJson) -ceq $before)|$(Test-Path (Join-Path $proj '.ai\relay\status.json'))|$(Test-Path (Join-Path $proj '.ai\relay\run.lock'))|$(Test-Path (Join-Path $proj '.ai\relay\.gitignore'))" 'True|False|False|False'
  $env:CLAUDECODE = '1'
  try { $o2 = & $psExe -NoProfile -ExecutionPolicy Bypass -File $relay -CarryOn -Folder $proj 2>&1 | Out-String; $code2 = $LASTEXITCODE } finally { Remove-Item Env:CLAUDECODE -ErrorAction SilentlyContinue }
  Check 'child: in an agent without -Yes: the plan, "Not started", exit 0, run.json still there' "$code2|$($o2.Contains('Not started'))|$($o2.Contains('T-002'))|$(Test-Path $runJson)|$(Test-Path (Join-Path $proj '.ai\relay\status.json'))" '0|True|True|True|False'
  $empty = Join-Path $tmp 'empty'; New-Item -ItemType Directory -Path $empty -Force | Out-Null
  $o3 = & $psExe -NoProfile -ExecutionPolicy Bypass -File $relay -CarryOn -Json -Folder $empty 2>&1 | Out-String
  $code3 = $LASTEXITCODE
  $j3 = $null; try { $j3 = $o3 | ConvertFrom-Json } catch {}
  Check 'child: a folder with no run.json: exit 1, JSON error' "$code3|$([string]$j3.error -like '*run.json*')" '1|True'
  Check 'child: ... and it did not make .ai\relay there' (Test-Path (Join-Path $empty '.ai')) 'False'
  Check 'the wrapper has the command and its help' "$([bool](Select-String -Path (Join-Path $root 'bin\relay.cmd') -SimpleMatch ':resume' -Quiet))|$([bool](Select-String -Path (Join-Path $root 'bin\relay.cmd') -SimpleMatch 'relay resume [-Folder X]' -Quiet))" 'True|True'
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
exit 0
