# Tests for the daily roll-up (T-036, D-063): tools/daily-rollup.ps1, the end-of-run hook (Invoke-RunRollup in
# ai-relay.ps1) and `relay report` (bin/relay.cmd). Run:  powershell -ExecutionPolicy Bypass -File tests\relay-rollup.tests.ps1
# Everything is written to a temp folder: a fake usage/ with relays.json and project folders. No agent, no Herdr, no network.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$what, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $what" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $what`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

# ---------- load: the roll-up's functions (dot-sourcing the tool runs no main part); the hook and its helpers from ai-relay ----------
$tool = Join-Path $root 'tools\daily-rollup.ps1'
. $tool
$relayFile = Join-Path $root 'ai-relay.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($relayFile, [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in @('Quote-Arg', 'Invoke-Native', 'Invoke-RunRollup')) { . ([scriptblock]::Create($f.Extent.Text)) }
}
$script:relayHome = $root

$utf8 = New-Object System.Text.UTF8Encoding($false)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("rollup-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
try {
  # ---------- fixture: two projects with runs, one with a stale start, one without runs.jsonl, one gone ----------
  $usage = Join-Path $tmp 'usage'
  $alpha = Join-Path $tmp 'alpha'; $beta = Join-Path $tmp 'beta'; $bare = Join-Path $tmp 'bare'
  $stale = Join-Path $tmp 'stale'; $gone = Join-Path $tmp 'gone'
  foreach ($d in @($usage, $alpha, $beta, $bare, $stale)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  function Write-Jsonl([string]$folder, [string[]]$lines) {
    $dir = Join-Path $folder '.ai\reports'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir 'runs.jsonl'), (($lines -join "`n") + "`n"), $utf8)
  }
  function Get-JsonLine($o) { return (ConvertTo-Json -InputObject $o -Compress -Depth 6) }
  function New-RunJson([string]$date, [string]$end, [string]$project, [string]$team, [int]$done, [int]$needs, [int]$notApproved,
                       [int]$notStarted, $needsYou, [int]$risks, [double]$minutes, [string]$report, [string[]]$doneIds, [int]$unfinished = -1, $unfinishedTasks = $null) {
    $c = [ordered]@{ done = $done; needsYou = $needs; notApproved = $notApproved; notStarted = $notStarted }
    if ($unfinished -ge 0) { $c = [ordered]@{ done = $done; needsYou = $needs; unfinished = $unfinished; notApproved = $notApproved; notStarted = $notStarted } }   # T-052: older lines have no such count
    $o = [ordered]@{ date = $date; start = $end; end = $end; project = $project; team = $team; goal = 'g'
      counts = $c; needsYou = @($needsYou); risks = $risks; minutes = $minutes; branch = 'main'; report = $report; done = @($doneIds) }
    if ($null -ne $unfinishedTasks) { $o.unfinishedTasks = @($unfinishedTasks) }
    return (Get-JsonLine $o)
  }
  $repA = '.ai/reports/2026-12-05-coding.md'
  Write-Jsonl $alpha @(
    (New-RunJson '2026-12-04' '2026-12-04T23:00:00+05:30' 'alpha' 'coding' 1 0 0 0 @() 0 15 '.ai/reports/2026-12-04-coding.md' @('T-001')),
    '{"date":"2026-12-05","team":',   # broken: not JSON
    (New-RunJson '2026-12-05' '2026-12-05T10:00:00+05:30' 'alpha' 'coding' 2 1 1 0 @(@{ task = 'T-004'; why = 'Blocked: need the logo' }) 2 30 $repA @('T-002', 'T-003')),
    (New-RunJson '2026-12-05' '2026-12-05T12:00:00+05:30' 'alpha' 'coding' 0 1 0 1 @(@{ task = ''; why = 'error: planner tab vanished' }) 1 5 $repA @() 1 @(@{ task = 'T-026'; why = 'built, not tested; the run stopped during stage 4 (tester)' })),
    '{"date":"2026-12-05","team":"coding"}'   # broken: no counts
  )
  Write-Jsonl $beta @(
    (New-RunJson '2026-12-04' '2026-12-04T21:00:00+05:30' 'beta' 'video' 1 0 0 0 @() 0 60 '.ai/reports/2026-12-04-video.md' @('T-009')),
    (New-RunJson '2026-12-05' '2026-12-05T06:00:00+05:30' 'beta' 'video' 0 1 0 0 @(@{ task = 'T-007'; why = 'put the raw footage in inputs/ep05' }) 0 40 '.ai/reports/2026-12-05-video.md' @())
  )
  Write-Jsonl $stale @((New-RunJson '2026-11-20' '2026-11-20T10:00:00+05:30' 'stale' 'coding' 1 0 0 0 @() 0 9 '.ai/reports/2026-11-20-coding.md' @('T-000')))
  $now = [datetime]'2026-12-05 13:00'
  # relays.json: alpha also under another spelling of its path (Windows paths are case-insensitive): one project.
  $reg = [ordered]@{}
  $reg[$alpha] = (Get-Date '2026-12-05 09:00').ToString('o')
  $reg[$alpha.ToUpperInvariant()] = (Get-Date '2026-12-05 09:05').ToString('o')
  $reg[$beta] = (Get-Date '2026-12-04 22:30').ToString('o')
  $reg[$bare] = (Get-Date '2026-12-05 08:00').ToString('o')
  $reg[$gone] = (Get-Date '2026-12-05 07:00').ToString('o')
  $reg[$stale] = (Get-Date '2026-11-20 10:00').ToString('o')
  [IO.File]::WriteAllText((Join-Path $usage 'relays.json'), (ConvertTo-Json -InputObject $reg -Compress), $utf8)

  # ---------- dates ----------
  Check 'a day word or yyyy-MM-dd resolves' "$((Resolve-RollupDate 'today' $now).ToString('yyyy-MM-dd'))|$((Resolve-RollupDate 'yesterday' $now).ToString('yyyy-MM-dd'))|$((Resolve-RollupDate '2026-12-04' $now).ToString('yyyy-MM-dd'))" '2026-12-05|2026-12-04|2026-12-04'
  Check 'a wrong day is refused' "$($null -eq (Resolve-RollupDate '2026-13-45' $now))|$($null -eq (Resolve-RollupDate 'soon' $now))" 'True|True'

  # ---------- which projects ----------
  $from5 = [datetime]'2026-12-05'
  $cands = @(Get-RollupProjects (Read-RollupRegistry (Join-Path $usage 'relays.json')) $from5)
  # (PowerShell 5.1's ConvertFrom-Json merges keys that differ only in case, so alpha may come back upper-cased.)
  Check 'projects: started on the day or the day before, on disk, each once' (($cands | ForEach-Object { (Split-Path -Leaf $_).ToLowerInvariant() }) -join ',') 'alpha,beta,bare'

  # ---------- the roll-up for one day ----------
  $r = Invoke-DailyRollup ([datetime]'2026-12-05') 1 $usage $now
  $j = $r.json
  Check 'needs you: newest first, across projects' ((@($j.needsYou) | ForEach-Object { "$($_.project)/$($_.task)" }) -join ',') 'alpha/,alpha/T-004,beta/T-007'
  Check 'needs you: the report path is the project''s' ((@($j.needsYou)[1].report) -eq (Join-Path $alpha '.ai\reports\2026-12-05-coding.md')) 'True'
  Check 'done: per project and team, its task ids' ((@($j.done) | ForEach-Object { "$($_.project)|$($_.team)|$($_.count)|$(@($_.tasks) -join ',')" }) -join ';') 'alpha|coding|2|T-002,T-003'
  Check 'not approved and not started counts' "$($j.notApproved)|$($j.notStarted)" '1|1'
  # T-052 (D-099): unfinished is its own count; lines of older relays (no counts.unfinished) count 0
  Check 'unfinished: summed (old lines count 0), apart from not approved' "$($j.unfinished)|$($j.notApproved)" '1|1'
  Check 'unfinished: the task with its project, team, why and report path' (@($j.unfinishedTasks | ForEach-Object { "$($_.project)/$($_.team)/$($_.task)/$($_.why)/$($_.report -eq (Join-Path $alpha '.ai\reports\2026-12-05-coding.md'))" }) -join ';') 'alpha/coding/T-026/built, not tested; the run stopped during stage 4 (tester)/True'
  Check 'unfinished: in the risk entry of its group' "$((@($j.risks) | Where-Object { $_.project -eq 'alpha' } | ForEach-Object { $_.unfinished }) -join ',')" '1'
  Check 'minutes of the day (stage time, all projects)' $j.minutes 75
  Check 'a broken line is skipped with a note; a missing or stale project is not' ((@($j.notes) | ForEach-Object { $_ -replace '^line (\d+) of .*skipped: ', '$1 ' }) -join ';') '2 not a JSON object;5 no counts'
  $md = Get-Content -LiteralPath $r.mdPath -Raw -Encoding UTF8
  Check 'md: the day heading' ($md.Split("`n")[0].Trim()) '# Relay day 2026-12-05'
  $order = @('## Needs you', '## Done', '## Risks', '## Time', '## Notes') | ForEach-Object { $md.IndexOf($_) }
  Check 'md: the sections in the fixed order' ((@($order | Where-Object { $_ -lt 0 }).Count -eq 0) -and ((@(0..3) | Where-Object { $order[$_] -ge $order[$_ + 1] }).Count -eq 0)) 'True'
  Check 'md: the needs-you line names the project, team and task' ($md.Contains('- alpha / coding / T-004: Blocked: need the logo')) 'True'
  Check 'md: a run error without a task is still a need' ($md.Contains('- alpha / coding / the run: error: planner tab vanished')) 'True'
  Check 'md: risks count the risk lines and the tasks not approved or started' ($md.Contains('- alpha / coding: 3 risk line(s), 1 unfinished, 1 not approved, 1 not started - report: ')) 'True'
  Check 'md: minutes per project and team' ($md.Contains("- alpha / coding: 35 min`n- beta / video: 40 min`n- total: 75 min")) 'True'
  $mdLower = (Get-Content -LiteralPath $r.mdPath -Raw -Encoding UTF8).TrimEnd().ToLowerInvariant()
  Check 'md: the broken lines are noted at the end' ($mdLower.EndsWith(('- line 5 of ' + (Join-Path $alpha '.ai\reports\runs.jsonl') + ' skipped: no counts').ToLowerInvariant())) 'True'
  $parsed = Get-Content -LiteralPath $r.jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $names = @($parsed.PSObject.Properties.Name)
  Check 'json: parses and has the fields of the spec' (@('date', 'generated', 'needsYou', 'done', 'notApproved', 'minutes', 'projects') | Where-Object { $names -notcontains $_ }).Count '0'
  Check 'json: date and the projects (name, folder, runs, teams)' "$($parsed.date)|$((@($parsed.projects) | ForEach-Object { "$($_.project):$($_.runs):$(@($_.teams) -join '+')" }) -join ',')" '2026-12-05|alpha:2:coding,beta:1:video'
  Check 'files: usage\daily\<date>.md and .json' ((Test-Path (Join-Path $usage 'daily\2026-12-05.md')) -and (Test-Path (Join-Path $usage 'daily\2026-12-05.json'))) 'True'

  # ---------- a window of two days, and a day with nothing ----------
  $r2 = Invoke-DailyRollup ([datetime]'2026-12-05') 2 $usage $now
  Check 'two days: done sums the days, the oldest task first' ((@($r2.json.done) | ForEach-Object { "$($_.project)|$($_.team)|$($_.count)|$(@($_.tasks) -join ',')" }) -join ';') 'alpha|coding|3|T-001,T-002,T-003;beta|video|1|T-009'
  Check 'two days: minutes, file name' "$($r2.json.minutes)|$(Split-Path -Leaf $r2.jsonPath)" '150|2026-12-04_to_2026-12-05.json'
  $r0 = Invoke-DailyRollup ([datetime]'2026-12-03') 1 $usage $now
  Check 'a day with no runs: zero, every section says none' "$($r0.json.runs)|$(@($r0.json.needsYou).Count)|$(([regex]::Matches($r0.md, '(?m)^none$')).Count)" '0|0|4'
  $r4 = Invoke-DailyRollup ([datetime]'2026-12-04') 1 $usage $now
  Check 'the day before: only the runs that ended that day' ((@($r4.json.done) | ForEach-Object { "$($_.project)|$($_.count)|$(@($_.tasks) -join ',')" }) -join ';') 'alpha|1|T-001;beta|1|T-009'
  # A single task id must stay a JSON array in the file (PS 5.1 can write a lone string); the panel reads this file.
  $rawR4 = [IO.File]::ReadAllText($r4.jsonPath, $utf8)
  Check 'json: a single task id is still a JSON array in the file' ([regex]::IsMatch($rawR4, '"tasks":\s*\[\s*"T-001"\s*\]')) 'True'

  # ---------- the command: exit codes and output (a child process, as relay report runs it) ----------
  function Invoke-Tool([string[]]$toolArgs) {
    return Invoke-Native 'powershell' (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $tool) + $toolArgs)
  }

  # ---------- values T-035 never writes, a file held open: a note for that line or file, never the whole roll-up ----------
  $usageB = Join-Path $tmp 'usage-bad'; $good = Join-Path $tmp 'good'; $bad = Join-Path $tmp 'bad'
  foreach ($d in @($usageB, $good, $bad)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  Write-Jsonl $good @((New-RunJson '2026-12-05' '2026-12-05T09:00:00+05:30' 'good' 'coding' 1 0 0 0 @() 0 20 '.ai/reports/2026-12-05-coding.md' @('T-010')))
  Write-Jsonl $bad @(
    '{"date":"2026-02-30","team":"coding","counts":{"done":1},"minutes":5}',              # 1: no such day
    '{"date":"2026-12-05","team":"coding","counts":{"done":"many"},"minutes":5}',         # 2: a count that is not a number
    '{"date":"2026-12-05","team":"coding","counts":{"done":1},"minutes":"abc"}',          # 3: minutes not a number
    '{"date":"2026-12-05","team":"coding","counts":{"done":1},"minutes":5,"risks":["a"]}', # 4: risks a list, not a count
    (New-RunJson '2026-12-05' '2026-12-05T11:00:00+05:30' 'bad' 'coding' 1 0 0 0 @() 0 10 '.ai/reports/2026-12-05-coding.md' @('T-020')),
    '{"date":"2026-12-01","team":"coding","counts":{"done":"many"},"minutes":5}',         # 6: bad, but another day's line
    '{"date":"2026-12-05","end":"2026-12-05T12:00:00+05:30","project":"bad","team":"coding","counts":{"done":"2"},"minutes":"7.5"}'   # 7: numbers in strings: fine
  )
  $regB = [ordered]@{}
  $regB[$good] = (Get-Date '2026-12-05 08:00').ToString('o'); $regB[$bad] = (Get-Date '2026-12-05 08:30').ToString('o')
  [IO.File]::WriteAllText((Join-Path $usageB 'relays.json'), (ConvertTo-Json -InputObject $regB -Compress), $utf8)
  $badJsonl = Join-Path $bad '.ai\reports\runs.jsonl'
  $short = { param($j) (@($j.notes) | ForEach-Object { $_ -replace '^line (\d+) of .*? skipped: (\S+).*$', '$1 $2' }) -join ';' }
  $threw = $false
  try { $rb = Invoke-DailyRollup ([datetime]'2026-12-05') 1 $usageB $now } catch { $threw = $true; $rb = $null }
  Check 'bad values: the roll-up still runs' $threw 'False'
  if ($rb) {
    Check 'bad values: each bad line noted, why named; another day''s line is not' (& $short $rb.json) '1 date;2 counts.done;3 minutes;4 risks'
    Check 'bad values: the good lines of both projects still count' "$($rb.json.runs)|$($rb.json.minutes)|$((@($rb.json.done) | ForEach-Object { "$($_.project):$($_.count):$(@($_.tasks) -join ',')" }) -join ';')" '3|37.5|bad:3:T-020;good:1:T-010'
    Check 'bad values: the note quotes the value' ((@($rb.json.notes)[1]) -match 'counts\.done is not a whole number from 0 to 1000000 \("many"\)$') 'True'
  }
  $r1 = Invoke-DailyRollup ([datetime]'2026-12-01') 1 $usageB ([datetime]'2026-12-01 13:00')
  Check 'bad values: a bad line is noted on its own day (and a day that is no day on every day)' (& $short $r1.json) '1 date;6 counts.done'
  $r3 = Invoke-DailyRollup ([datetime]'2026-12-04') 1 $usageB $now
  Check 'bad values: another day notes only the line whose day is unknown' (& $short $r3.json) '1 date'
  $cb = Invoke-Tool @('-Date', '2026-12-05', '-UsageDir', $usageB, '-Quiet')
  $cbJson = Join-Path $usageB 'daily\2026-12-05.json'
  Check 'bad values: the command exits 0 and writes the day' "$($cb.Code)|$((Get-Content -LiteralPath $cbJson -Raw -Encoding UTF8 | ConvertFrom-Json).runs)" '0|3'
  # A relay appending its line right now (a write handle that lets others read): the file is still read.
  $w = New-Object IO.FileStream($badJsonl, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::Read)
  try { $rw = Invoke-DailyRollup ([datetime]'2026-12-05') 1 $usageB $now } finally { $w.Dispose() }
  Check 'a runs.jsonl another process is writing is still read' $rw.json.runs 3
  # Held open with no sharing at all: that file is noted, the other project still counts, in here and as the command.
  $x = New-Object IO.FileStream($badJsonl, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  try {
    $threw = $false
    try { $rx = Invoke-DailyRollup ([datetime]'2026-12-05') 1 $usageB $now } catch { $threw = $true; $rx = $null }
    Remove-Item -LiteralPath $cbJson -Force
    $cx = Invoke-Tool @('-Date', '2026-12-05', '-UsageDir', $usageB, '-Quiet')
  } finally { $x.Dispose() }
  Check 'a runs.jsonl that can''t be read: no error' $threw 'False'
  if ($rx) {
    Check 'a runs.jsonl that can''t be read: noted, the other project still counts' "$($rx.json.runs)|$(@($rx.json.notes).Count)|$((@($rx.json.notes)[0]).StartsWith("$badJsonl skipped: it can't be read"))" '1|1|True'
  }
  Check 'a runs.jsonl that can''t be read: the command exits 0 and writes the day' "$($cx.Code)|$((Get-Content -LiteralPath $cbJson -Raw -Encoding UTF8 | ConvertFrom-Json).runs)" '0|1'
  Check 'numbers: a count with a fraction, below 0 or too big is refused; missing is 0' "$((@(1.5, -1, 2000000, 'x', $true) | ForEach-Object { try { [void](ConvertTo-RollupNumber $_ 'n' -Whole); 'ok' } catch { 'no' } }) -join ',')|$(ConvertTo-RollupNumber $null 'n' -Whole)|$(ConvertTo-RollupNumber '2.5' 'n')" 'no,no,no,no,no|0|2.5'
  # The real writer's lines (T-035's New-RunReports + Save-RunReports) pass the reader's value rules: no notes, with
  # filled lists and with empty ones (a run with no task: needsYou and done are []).
  . (Join-Path $root 'relay-queue.ps1')
  . (Join-Path $root 'relay-report.ps1')
  $wProj = Join-Path $tmp 'written'; $wUsage = Join-Path $tmp 'written-usage'
  foreach ($d in @($wProj, $wUsage)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  $wEnd = [datetime]'2026-12-05T11:00:00'
  $wRun = @{ project = 'written'; goal = 'g'; runTeam = 'coding'; start = $wEnd.AddHours(-1); end = $wEnd; single = $false; stages = @()
             tasks = @(@{ id = 'T-050'; title = 't'; team = 'coding'; file = ''; state = 'done'; verdict = 'PASS'; rounds = 0; why = ''; needsYou = $false },
                       @{ id = 'T-051'; title = 't'; team = 'coding'; file = ''; state = 'blocked'; verdict = ''; rounds = 0; why = 'pick a name'; needsYou = $true }) }
  [void](Save-RunReports $wProj @(New-RunReports $wRun))
  $wRun.tasks = @()
  [void](Save-RunReports $wProj @(New-RunReports $wRun))
  $wReg = @{}; $wReg[$wProj] = (Get-Date '2026-12-05 10:00').ToString('o')
  [IO.File]::WriteAllText((Join-Path $wUsage 'relays.json'), (ConvertTo-Json -InputObject $wReg -Compress), $utf8)
  $rr = Invoke-DailyRollup ([datetime]'2026-12-05') 1 $wUsage $now
  Check 'the real writer''s lines: both read, no notes' "$($rr.json.runs)|$(@($rr.json.notes).Count)" '2|0'
  Check 'the real writer''s lines: needs-you and done ids; empty lists add no entry' "$((@($rr.json.needsYou) | ForEach-Object { "$($_.task):$($_.why)" }) -join ';')|$((@($rr.json.done) | ForEach-Object { "$($_.count):$(@($_.tasks) -join ',')" }) -join ';')" 'T-051:pick a name|1:T-050'
  $q = Invoke-Tool @('-Date', '2026-12-05', '-UsageDir', $usage, '-Quiet')
  Check 'quiet: exit 0 and no output' "$($q.Code)|$(([string]$q.Out).Trim())" '0|'
  $p = Invoke-Tool @('-Date', '2026-12-05', '-UsageDir', $usage)
  Check 'printed: the day''s md' ((([string]$p.Out) -split "`r?`n")[0].Trim()) '# Relay day 2026-12-05'
  $b = Invoke-Tool @('-Date', '2026-13-45', '-UsageDir', $usage)
  Check 'a wrong day: the usage line, exit 1' "$($b.Code)|$(([string]$b.Out).Trim())" '1|Use: relay report [today|yesterday|yyyy-MM-dd] [-Open]'
  $b2 = Invoke-Tool @('-Date', 'soon', '-UsageDir', $usage, '-Quiet')
  Check 'a wrong word: exit 1' $b2.Code 1

  # ---------- the hook at the end of a run: fine, and a failure that prints one line and never throws ----------
  $hookUsage = Join-Path $tmp 'hook-usage'
  New-Item -ItemType Directory -Path $hookUsage -Force | Out-Null
  Copy-Item -LiteralPath (Join-Path $usage 'relays.json') -Destination $hookUsage
  $script:usageDir = $hookUsage
  Invoke-RunRollup
  Check 'hook: the day''s files are written in its usage folder' (Test-Path (Join-Path $hookUsage ('daily\' + (Get-Date).ToString('yyyy-MM-dd') + '.json'))) 'True'
  $blocker = Join-Path $tmp 'not-a-folder'
  [IO.File]::WriteAllText($blocker, 'x', $utf8)
  $script:usageDir = $blocker
  $threw = $false; $printed = ''
  try { $printed = (Invoke-RunRollup *>&1 | Out-String) } catch { $threw = $true }
  Check 'hook: a failure never throws' $threw 'False'
  Check 'hook: a failure prints one line' (@($printed -split "`r?`n" | Where-Object { $_ -match "couldn't write the day's roll-up" }).Count) '1'
  $hookAst = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-RunRollup' }, $true).Extent.Text
  Check 'hook: it does not change the exit code' ($hookAst -notmatch '\bexit\b') 'True'
  $completeAst = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Complete-RunReport' }, $true).Extent.Text
  Check 'the end of a run calls the roll-up after the report' ($completeAst.Contains('Invoke-RunRollup')) 'True'

  # ---------- relay report (bin\relay.cmd) with a stub tool in a fake home ----------
  $fakeHome = Join-Path $tmp 'home'
  $stubDir = Join-Path $fakeHome '.agents\protocol\tools'
  New-Item -ItemType Directory -Path $stubDir -Force | Out-Null
  $argsFile = Join-Path $tmp 'stub-args.txt'
  $stub = @'
param([string]$Date = '', [switch]$Open)
[IO.File]::WriteAllText('ARGS_FILE', ("{0}|{1}" -f $Date, [bool]$Open))
'@
  [IO.File]::WriteAllText((Join-Path $stubDir 'daily-rollup.ps1'), $stub.Replace('ARGS_FILE', $argsFile), $utf8)
  $relayCmd = Join-Path $root 'bin\relay.cmd'
  $savedProfile = $env:USERPROFILE
  $env:USERPROFILE = $fakeHome
  try {
    function Invoke-RelayReport([string[]]$words) {
      if (Test-Path -LiteralPath $argsFile) { Remove-Item -LiteralPath $argsFile -Force }
      $res = Invoke-Native 'cmd.exe' (@('/c', $relayCmd, 'report') + $words)
      $got = if (Test-Path -LiteralPath $argsFile) { Get-Content -LiteralPath $argsFile -Raw } else { 'no tool call' }
      return "$($res.Code)|$($got.Trim())"
    }
    Check 'relay report: no day means today' (Invoke-RelayReport @()) '0|today|False'
    Check 'relay report yesterday' (Invoke-RelayReport @('yesterday')) '0|yesterday|False'
    Check 'relay report with a date and -Open' (Invoke-RelayReport @('2026-12-04', '-Open')) '0|2026-12-04|True'
    Check 'relay report -Open alone: today, opened' (Invoke-RelayReport @('-Open')) '0|today|True'
    $u1 = Invoke-RelayReport @('bogus', 'extra')
    Check 'relay report with two words: the usage line, no tool call' $u1 '1|no tool call'
    $u2 = Invoke-Native 'cmd.exe' @('/c', $relayCmd, 'report', '2026-12-04', '-Foo')
    Check 'relay report with an unknown option: the usage line, exit 1' "$($u2.Code)|$(([string]$u2.Out).Contains('Use: relay report [today|yesterday|yyyy-MM-dd] [-Open]'))" '1|True'
    # An option in the day's place is not a day: the usage line, not PowerShell's "Missing an argument for parameter".
    Check 'relay report -Quiet / -Days / -open: the first two refused, no tool call' "$(Invoke-RelayReport @('-Quiet'));$(Invoke-RelayReport @('-Days'));$(Invoke-RelayReport @('-open'))" '1|no tool call;1|no tool call;0|today|True'
    $u3 = Invoke-Native 'cmd.exe' @('/c', $relayCmd, 'report', '-Quiet')
    Check 'relay report -Quiet: the usage line, nothing from PowerShell' "$(([string]$u3.Out).Contains('Use: relay report [today|yesterday|yyyy-MM-dd] [-Open]'))|$(([string]$u3.Out + [string]$u3.Err) -match 'Missing an argument')|$($u3.Code)" 'True|False|1'
  } finally {
    $env:USERPROFILE = $savedProfile
  }

  # ---------- the files: ASCII, PowerShell 5.1 parse, no stray state ----------
  foreach ($file in @($tool, $PSCommandPath)) {
    $errs = $null
    [void][Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errs)
    $nonAscii = [bool]([IO.File]::ReadAllBytes($file) | Where-Object { $_ -gt 127 } | Select-Object -First 1)
    Check "parses clean and is ASCII: $(Split-Path -Leaf $file)" "$($errs.Count -eq 0)|$(-not $nonAscii)" 'True|True'
  }
} finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
exit 0
