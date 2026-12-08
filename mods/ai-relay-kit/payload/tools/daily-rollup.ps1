# daily-rollup.ps1 - the day's roll-up across every project and team the relay worked on (T-036, D-063).
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\daily-rollup.ps1 [-Date today|yesterday|yyyy-MM-dd]
#              [-Days 1] [-Open] [-Quiet] [-UsageDir <folder>]
#   relay report [today|yesterday|yyyy-MM-dd] [-Open]     (bin\relay.cmd calls this file)
# Reads usage\relays.json (folder -> time of its last start), then each such project's .ai\reports\runs.jsonl (T-035),
# and writes usage\daily\<date>.md and <date>.json (usage\ is git-ignored; a window of several days: <from>_to_<to>).
# ai-relay.ps1 runs it at the end of every run that wrote a report (Invoke-RunRollup), as its own process, so nothing
# in here can change how a run ended. It reads small files only: a broken line is skipped with a note, a project that
# is gone or has no runs.jsonl is skipped quietly; a line dated outside the window is not read further. A line with a
# value that is not what T-035 writes (a day that doesn't exist, a count that isn't a number), or a runs.jsonl that
# can't be read, is skipped with a note: it never stops the roll-up of the other lines and projects.
# Dot-sourcing this file loads the functions only (the tests do that). Keep it ASCII (Windows PowerShell 5.1).
param(
  [string]$Date = 'today',   # today | yesterday | yyyy-MM-dd: the day the roll-up ends on
  [int]$Days = 1,            # the window: this many days, ending on -Date
  [switch]$Open,             # then open the .md in its default program
  [switch]$Quiet,            # write the files and print nothing (the end-of-run call)
  [string]$UsageDir = ''     # the usage folder (default: usage\ next to the relay)
)

$script:rollupInv = [Globalization.CultureInfo]::InvariantCulture

# Text as one line of at most $max characters: what an agent wrote can't add headings or sections.
function Format-RollupText($text, [int]$max = 300) {
  $t = (([string]$text) -replace '\s+', ' ').Trim()
  if ($t.Length -gt $max) { $t = $t.Substring(0, $max - 3) + '...' }
  return $t
}

# 'today', 'yesterday' or yyyy-MM-dd -> that day at midnight; anything else -> $null.
function Resolve-RollupDate([string]$text, [datetime]$now) {
  $t = ([string]$text).Trim().ToLowerInvariant()
  if ($t -eq '' -or $t -eq 'today') { return $now.Date }
  if ($t -eq 'yesterday') { return $now.Date.AddDays(-1) }
  $d = [datetime]::MinValue
  if ($t -match '^\d{4}-\d{2}-\d{2}$' -and [datetime]::TryParseExact($t, 'yyyy-MM-dd', $script:rollupInv, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
  return $null
}

# usage\relays.json: { "<folder>": "<time of its last start>" }. Missing or unreadable: $null.
function Read-RollupRegistry([string]$path) {
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  try { return ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { return $null }
}

# The folders that may have a run in the window: last start on the day before $from or later (a run that started the
# evening before and ended in the window still counts), still on disk, each folder once (Windows paths: any case).
function Get-RollupProjects($registry, [datetime]$from) {
  $out = @(); $seen = @{}
  if ($null -eq $registry) { return $out }
  $cut = $from.AddDays(-1)
  foreach ($p in @($registry.PSObject.Properties)) {
    $folder = ([string]$p.Name).Trim()
    if (-not $folder) { continue }
    $start = $null
    try { $start = [DateTimeOffset]::Parse([string]$p.Value, $script:rollupInv).LocalDateTime } catch {}
    if ($null -eq $start -or $start -lt $cut) { continue }
    $key = $folder.TrimEnd('\').ToLowerInvariant()
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    $there = $false
    try { $there = Test-Path -LiteralPath $folder -PathType Container } catch {}
    if ($there) { $out += $folder }
  }
  return $out
}

# A line's date as that day, or $null when it is not a real yyyy-MM-dd day (2026-02-30 is not).
function Get-RollupLineDay($o) {
  $t = [string]$o.date
  $d = [datetime]::MinValue
  if ($t -match '^\d{4}-\d{2}-\d{2}$' -and [datetime]::TryParseExact($t, 'yyyy-MM-dd', $script:rollupInv, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
  return $null
}

# Why a parsed runs.jsonl line can't be used ('' = it can).
function Test-RollupLine($o) {
  if ($null -eq $o -or $o -isnot [pscustomobject]) { return 'not a JSON object' }
  if (([string]$o.date) -notmatch '^\d{4}-\d{2}-\d{2}$') { return 'no date (yyyy-MM-dd)' }
  if ($null -eq (Get-RollupLineDay $o)) { return "date $(Format-RollupText $o.date 20) is not a real day" }
  if (-not ([string]$o.team).Trim()) { return 'no team' }
  if ($null -eq $o.counts -or $o.counts -isnot [pscustomobject]) { return 'no counts' }
  return ''
}

# A count or the minutes of a line: a JSON number (or a number in a string) from 0 to 1000000; missing = 0. Anything
# else throws '<name> is not ...' (Read-RunsLines notes it and skips the line). -Whole: no fraction (a count).
function ConvertTo-RollupNumber($value, [string]$name, [switch]$Whole) {
  if ($null -eq $value) { return 0 }
  $d = [double]::NaN
  $numeric = @('Byte', 'SByte', 'Int16', 'UInt16', 'Int32', 'UInt32', 'Int64', 'UInt64', 'Single', 'Double', 'Decimal', 'BigInteger')
  if ($value -is [string]) {
    $p = 0.0
    if ([double]::TryParse($value.Trim(), [Globalization.NumberStyles]::Float, $script:rollupInv, [ref]$p)) { $d = $p }
  } elseif ($numeric -contains $value.GetType().Name) {
    try { $d = [double]$value } catch { $d = [double]::NaN }
  }
  $kind = if ($Whole) { 'a whole number' } else { 'a number' }
  if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -lt 0 -or $d -gt 1000000 -or ($Whole -and $d -ne [math]::Floor($d))) {
    throw "$name is not $kind from 0 to 1000000 ($(Format-RollupText (ConvertTo-Json -InputObject $value -Compress -Depth 2) 40))"
  }
  if ($Whole) { return [int]$d }
  return $d
}

# A valid line as a row: plain values, one line of text each; a report path is absolute. Throws on a value that is not
# what T-035 writes (Read-RunsLines catches it).
function ConvertTo-RollupRow($o, [string]$folder) {
  $day = Get-RollupLineDay $o
  if ($null -eq $day) { throw "date $(Format-RollupText $o.date 20) is not a real day" }
  $at = $day
  try { $at = [DateTimeOffset]::Parse([string]$o.end, $script:rollupInv).UtcDateTime } catch {}
  $name = if ([string]$o.project) { [string]$o.project } else { Split-Path -Leaf $folder }
  $rel = [string]$o.report
  $ids = @(@($o.done) | Where-Object { $null -ne $_ -and ([string]$_).Trim() } | ForEach-Object { Format-RollupText $_ 40 })
  $needs = @(@($o.needsYou) | Where-Object { $_ -is [pscustomobject] } | ForEach-Object {
    [pscustomobject]@{ task = (Format-RollupText ($_.task) 40); why = (Format-RollupText ($_.why) 300) } })
  # T-052: tasks that did not get through (a STOP, a stage that failed) are told apart from the ones the judge sent back;
  # lines of older relays have neither field (0 and none).
  $unf = @(@($o.unfinishedTasks) | Where-Object { $_ -is [pscustomobject] } | ForEach-Object {
    [pscustomobject]@{ task = (Format-RollupText ($_.task) 40); why = (Format-RollupText ($_.why) 300) } })
  return [pscustomobject]@{
    folder = $folder; project = (Format-RollupText $name 80); team = (Format-RollupText ($o.team) 80)
    day = $day; at = $at; minutes = [double](ConvertTo-RollupNumber $o.minutes 'minutes')
    done = (ConvertTo-RollupNumber $o.counts.done 'counts.done' -Whole); needsYou = (ConvertTo-RollupNumber $o.counts.needsYou 'counts.needsYou' -Whole)
    notApproved = (ConvertTo-RollupNumber $o.counts.notApproved 'counts.notApproved' -Whole)
    unfinished = (ConvertTo-RollupNumber $o.counts.unfinished 'counts.unfinished' -Whole)
    notStarted = (ConvertTo-RollupNumber $o.counts.notStarted 'counts.notStarted' -Whole); risks = (ConvertTo-RollupNumber $o.risks 'risks' -Whole)
    reportPath = $(if ($rel) { Join-Path $folder ($rel -replace '/', '\') } else { '' })
    doneIds = $ids; needs = $needs; unfinishedTasks = $unf
  }
}

# A text file's lines, read while another process may be writing it (a relay appending its runs.jsonl line).
function Read-RollupLines([string]$path) {
  $fs = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
  try {
    $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8, $true)
    $text = $sr.ReadToEnd()
  } finally { $fs.Dispose() }
  return @($text -split "\r?\n")
}

# One project's runs.jsonl: its valid lines as rows and a note for each broken one. No file: nothing, quietly.
# With $from/$to (days), a line whose date is a real day outside them is skipped quietly, before any other check: it
# belongs to another day's roll-up. A file that can't be read or a value that can't be used: a note, never an error.
function Read-RunsLines([string]$folder, $from = $null, $to = $null) {
  $path = Join-Path $folder '.ai\reports\runs.jsonl'
  $rows = @(); $notes = @()
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @{ rows = $rows; notes = $notes } }
  $lines = @()
  try { $lines = @(Read-RollupLines $path) }
  catch { $notes += "$path skipped: it can't be read ($(Format-RollupText $_.Exception.Message 160))"; return @{ rows = $rows; notes = $notes } }
  $n = 0
  foreach ($line in $lines) {
    $n++
    if (-not ([string]$line).Trim()) { continue }
    $o = $null
    try { $o = $line | ConvertFrom-Json -ErrorAction Stop } catch { $o = $null }
    if ($null -ne $o -and $o -is [pscustomobject] -and $null -ne $from -and $null -ne $to) {
      $day = Get-RollupLineDay $o
      if ($null -ne $day -and ($day -lt ([datetime]$from).Date -or $day -gt ([datetime]$to).Date)) { continue }
    }
    $why = Test-RollupLine $o
    if ($why) { $notes += "line $n of $path skipped: $why"; continue }
    try { $rows += ConvertTo-RollupRow $o $folder }
    catch { $notes += "line $n of $path skipped: $(Format-RollupText $_.Exception.Message 160)" }
  }
  return @{ rows = $rows; notes = $notes }
}

function Sum-RollupRows($rows, [string]$prop) {
  $s = 0
  foreach ($r in @($rows)) { $s += $r.$prop }
  return $s
}

# The roll-up of $rows (every project's, from ConvertTo-RollupRow) for the days $from..$to. Pure: no files.
# Returns @{ md; json; from; to } - the .md is the day's page, the json is what the panel's morning card reads.
function New-DailyRollup([datetime]$from, [datetime]$to, $rows, [datetime]$now, $notes) {
  $f = $from.ToString('yyyy-MM-dd', $script:rollupInv); $t = $to.ToString('yyyy-MM-dd', $script:rollupInv)
  $win = @(@($rows) | Where-Object { $_.day -ge $from -and $_.day -le $to } | Sort-Object -Property at -Descending)
  $asc = @($win | Sort-Object -Property at)
  # Needs you: newest first (the rows are sorted that way).
  $needs = @(); $unfinishedList = @()
  foreach ($r in $win) {
    foreach ($n in @($r.needs)) { $needs += [pscustomobject]@{ project = $r.project; team = $r.team; task = $n.task; why = $n.why; report = $r.reportPath } }
    foreach ($n in @($r.unfinishedTasks)) { $unfinishedList += [pscustomobject]@{ project = $r.project; team = $r.team; task = $n.task; why = $n.why; report = $r.reportPath } }
  }
  # Per project (folder) and per project and team: counts, minutes, done ids (oldest first), reports.
  $projects = [ordered]@{}; $groups = [ordered]@{}
  foreach ($r in $asc) {
    $pk = $r.folder.ToLowerInvariant()
    if (-not $projects.Contains($pk)) { $projects[$pk] = @{ project = $r.project; folder = $r.folder; runs = 0; teams = @(); minutes = 0.0 } }
    $pj = $projects[$pk]
    $pj.runs = $pj.runs + 1; $pj.minutes = $pj.minutes + $r.minutes
    if (@($pj.teams) -notcontains $r.team) { $pj.teams = @($pj.teams) + $r.team }
    $gk = "$pk|$($r.team.ToLowerInvariant())"
    if (-not $groups.Contains($gk)) { $groups[$gk] = @{ project = $r.project; team = $r.team; runs = 0; minutes = 0.0; done = 0; ids = @(); unfinished = 0; notApproved = 0; notStarted = 0; risks = 0; reports = @() } }
    $g = $groups[$gk]
    $g.runs = $g.runs + 1; $g.minutes = $g.minutes + $r.minutes; $g.done = $g.done + $r.done
    $g.unfinished = $g.unfinished + $r.unfinished
    $g.notApproved = $g.notApproved + $r.notApproved; $g.notStarted = $g.notStarted + $r.notStarted; $g.risks = $g.risks + $r.risks
    $g.ids = @($g.ids) + @($r.doneIds)
    if ($r.reportPath -and @($g.reports) -notcontains $r.reportPath) { $g.reports = @($g.reports) + $r.reportPath }
  }
  $list = @($groups.Values | Sort-Object { $_.project }, { $_.team })
  $projList = @($projects.Values | Sort-Object { $_.project })
  $totalMin = [math]::Round([double](Sum-RollupRows $win 'minutes'), 1)
  $unfinished = [int](Sum-RollupRows $win 'unfinished')
  $notApproved = [int](Sum-RollupRows $win 'notApproved'); $notStarted = [int](Sum-RollupRows $win 'notStarted')
  $doneList = @($list | Where-Object { $_.done -gt 0 })
  $riskList = @($list | Where-Object { $_.risks -gt 0 -or $_.unfinished -gt 0 -or $_.notApproved -gt 0 -or $_.notStarted -gt 0 })
  $min = { param($x) [int][math]::Round([double]$x) }

  $title = if ($f -eq $t) { "# Relay day $t" } else { "# Relay days $f to $t" }
  $L = @($title, '', "$($win.Count) run(s) in $($projList.Count) project(s), $(& $min $totalMin) min of stage time. Generated $($now.ToString('yyyy-MM-dd HH:mm')).")
  $needLines = @($needs | ForEach-Object { "- $($_.project) / $($_.team) / $(if ($_.task) { $_.task } else { 'the run' }): $($_.why)" })
  $doneLines = @($doneList | ForEach-Object { "- $($_.project) / $($_.team): $($_.done) done$(if (@($_.ids).Count) { ' (' + ((@($_.ids) | Select-Object -Unique) -join ', ') + ')' })" })
  $riskLines = @($riskList | ForEach-Object { "- $($_.project) / $($_.team): $($_.risks) risk line(s), $($_.unfinished) unfinished, $($_.notApproved) not approved, $($_.notStarted) not started$(if (@($_.reports).Count) { ' - report: ' + (@($_.reports) -join ', ') })" })
  $timeLines = @($list | ForEach-Object { "- $($_.project) / $($_.team): $(& $min $_.minutes) min" })
  if ($timeLines.Count) { $timeLines += "- total: $(& $min $totalMin) min" }
  foreach ($sec in @(@('Needs you', $needLines), @('Done', $doneLines), @('Risks', $riskLines), @('Time', $timeLines))) {
    $L += ''; $L += "## $($sec[0])"
    if (@($sec[1]).Count) { $L += @($sec[1]) } else { $L += 'none' }
  }
  $notesList = @($notes | Where-Object { $_ })
  if ($notesList.Count) { $L += ''; $L += '## Notes'; $L += @($notesList | ForEach-Object { "- $_" }) }

  $json = [ordered]@{
    date = $t; from = $f; generated = $now.ToString('o'); runs = $win.Count; minutes = $totalMin
    needsYou = @($needs | ForEach-Object { [ordered]@{ project = $_.project; team = $_.team; task = $_.task; why = $_.why; report = $_.report } })
    unfinishedTasks = @($unfinishedList | ForEach-Object { [ordered]@{ project = $_.project; team = $_.team; task = $_.task; why = $_.why; report = $_.report } })
    done = @($doneList | ForEach-Object { [ordered]@{ project = $_.project; team = $_.team; count = $_.done; tasks = @(@($_.ids) | Select-Object -Unique) } })
    unfinished = $unfinished; notApproved = $notApproved; notStarted = $notStarted
    risks = @($riskList | ForEach-Object { [ordered]@{ project = $_.project; team = $_.team; risks = $_.risks; unfinished = $_.unfinished; notApproved = $_.notApproved; notStarted = $_.notStarted; reports = @($_.reports) } })
    time = @($list | ForEach-Object { [ordered]@{ project = $_.project; team = $_.team; minutes = [math]::Round([double]$_.minutes, 1) } })
    projects = @($projList | ForEach-Object { [ordered]@{ project = $_.project; folder = $_.folder; runs = $_.runs; teams = @($_.teams); minutes = [math]::Round([double]$_.minutes, 1) } })
    notes = @($notesList)
  }
  return @{ md = (($L -join "`n") + "`n"); json = $json; from = $f; to = $t }
}

# Reads the projects of usage\relays.json for the window and writes usage\daily\<date>.md and .json. Returns the
# New-DailyRollup result with the two paths. Throws only when the files can't be written (the caller decides).
function Invoke-DailyRollup([datetime]$to, [int]$days, [string]$usageDir, [datetime]$now) {
  $from = $to.AddDays(-([math]::Max(1, $days) - 1))
  $registry = Read-RollupRegistry (Join-Path $usageDir 'relays.json')
  $rows = @(); $notes = @()
  foreach ($folder in @(Get-RollupProjects $registry $from)) {
    # One project's trouble never stops the others (Read-RunsLines already notes what it knows of).
    try { $read = Read-RunsLines $folder $from $to }
    catch { $notes += "$folder skipped: $(Format-RollupText $_.Exception.Message 160)"; continue }
    $rows += @($read.rows); $notes += @($read.notes)
  }
  $r = New-DailyRollup $from $to $rows $now $notes
  $dir = Join-Path $usageDir 'daily'
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $base = if ($r.from -eq $r.to) { $r.to } else { "$($r.from)_to_$($r.to)" }
  $r.mdPath = Join-Path $dir "$base.md"; $r.jsonPath = Join-Path $dir "$base.json"
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [IO.File]::WriteAllText($r.mdPath, $r.md, $utf8)
  [IO.File]::WriteAllText($r.jsonPath, (ConvertTo-Json -InputObject $r.json -Depth 8), $utf8)
  return $r
}

if ($MyInvocation.InvocationName -ne '.') {
  $ErrorActionPreference = 'Stop'
  $usage = if ($UsageDir) { $UsageDir } else { Join-Path (Split-Path -Parent $PSScriptRoot) 'usage' }
  $now = Get-Date
  $to = Resolve-RollupDate $Date $now
  if ($null -eq $to -or $Days -lt 1 -or $Days -gt 366) {
    Write-Host 'Use: relay report [today|yesterday|yyyy-MM-dd] [-Open]'
    exit 1
  }
  try { $r = Invoke-DailyRollup $to $Days $usage $now }
  catch { Write-Host "couldn't write the day's roll-up: $($_.Exception.Message)" -ForegroundColor Yellow; exit 1 }
  if (-not $Quiet) { Write-Host $r.md.TrimEnd() }
  if ($Open) { Invoke-Item -LiteralPath $r.mdPath }
  exit 0
}
