# relay-queue.ps1 - the multi-team queue (T-007, D-054): the task-file header lines, the run order and what is blocked,
# handoff files, each task's stage lists and the queue planner's team list. Dot-sourced by ai-relay.ps1 right after
# relay-teams.ps1 (and by relay-select.ps1 when that is loaded alone); also by tests/. Functions only, and pure: no
# Herdr, no git, no screen output. Reading .ai/ files is all they do to a project.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

# ---------- task-file header lines ----------
# The lines before the first "## " heading: the only place Team:, Depends: and Handoff: count, so a Notes section that
# quotes "Team: marketing" changes nothing.
function Get-HeaderLines([string]$text) {
  $out = @(); $inCode = $false
  foreach ($line in ([string]$text -split "`r?`n")) {
    if ($line -match '^\s*(```|~~~)') { $inCode = -not $inCode; continue }
    if ($inCode) { continue }
    if ($line -match '^##\s') { break }
    $out += $line
  }
  return ,$out
}

# @{ team (lower case, '' = none); depends (task ids, itself left out); handoff (H-xxx or ''); self (it named itself);
# lane ('solo' or ''); quality; blocked (the 'Blocked:' text, '' = none; it counts only while the title says 'status: blocked', Get-TaskBlock) }.
# Markdown around a line (**Team:**, "- Team:", backticks) is accepted, as for Relay: lines.
function Read-TaskHeader([string]$text, [string]$id = '') {
  $h = @{ team = ''; depends = [string[]]@(); handoff = ''; self = $false; quality = ''; blocked = ''; lane = '' }
  $id = ([string]$id).ToUpper()
  $depSeen = $false
  foreach ($line in (Get-HeaderLines $text)) {
    if ($line -match '^\s*#') { if (-not $id -and $line -match '^\s*#\s*(T-\d+)') { $id = $Matches[1].ToUpper() }; continue }
    if ($line -match '^\s*<!--') { continue }
    if (-not $h.team -and $line -match '^[\W_]*Team[\W_]*:[\s*_`"'']*([A-Za-z0-9][A-Za-z0-9._-]*)') {
      $h.team = $Matches[1].TrimEnd('.', '_', '-').ToLower(); continue
    }
    if (-not $depSeen -and $line -match '^[\W_]*Depends(\s+on)?[\W_]*:(.*)$') {
      $depSeen = $true; $list = @()
      foreach ($m in [regex]::Matches($Matches[2], '(?i)\bT-\d+\b')) {
        $d = $m.Value.ToUpper()
        if ($d -eq $id) { $h.self = $true; continue }
        if ($list -notcontains $d) { $list += $d }
      }
      $h.depends = [string[]]$list; continue
    }
    if (-not $h.handoff -and $line -match '^[\W_]*Handoff[\W_]*:[\s*_`"'']*(H-\d+)') { $h.handoff = $Matches[1].ToUpper(); continue }
    # T-042: 'Lane: solo' = this task never shares time with another (parallel lanes, D-077).
    if (-not $h.lane -and $line -match '^[\W_]*Lane[\W_]*:[\s*_`"'']*([A-Za-z]+)') { $h.lane = $Matches[1].ToLower(); continue }
    if (-not $h.blocked) { $b = Get-BlockedText $line; if ($b) { $h.blocked = $b; continue } }   # T-027
    # T-017: the task's Quality level. Any word is returned; the relay warns about one it doesn't know.
    if (-not $h.quality -and $line -match '^[\W_]*Quality[\W_]*:[\s*_`"'']*([A-Za-z][A-Za-z0-9-]*)') { $h.quality = $Matches[1].ToLower() }
  }
  return $h
}

# ---------- a task that waits for the user (T-027, D-062) ----------
# The text of a "Blocked: <what the user must do>" line, markdown around the word accepted; '' for any other line.
function Get-BlockedText([string]$line) {
  if ($line -match '^[\W_]*Blocked(\*\*|__)?\s*:(.*)$') { return ($Matches[2] -replace '^\s*(\*\*|__)', '' -replace '(\*\*|__)\s*$', '').Trim() }
  return ''
}
# The task file of an id: .ai/tasks, else the archive; $null when there is none.
function Get-TaskFile([string]$folder, [string]$id) {
  foreach ($d in @('.ai\tasks', '.ai\archive\tasks')) {
    $f = Find-TaskFileIn (Join-Path $folder $d) $id
    if ($f) { return $f }
  }
  return $null
}
# One task file by its id in one folder, with the strict match (T-1 is never T-10's file: the id ends at a non-digit).
function Find-TaskFileIn([string]$dir, [string]$id) {
  if (-not $id) { return $null }
  return (@(Get-ChildItem -LiteralPath $dir -Filter "$id*.md" -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match "^$([regex]::Escape($id))(\D|$)" } | Sort-Object Name) | Select-Object -First 1)
}
# T-051 (D-097): is there a task file in .ai/tasks for every id of -Tasks? Returns '' or the message that stops the run
# (before the overnight pre-flight and before a queue's approval question). Only .ai/tasks: Read-QueueTask never looks in
# the archive, so an archived id would pass here and fail later.
function Test-QueuedTaskIds([string]$folder, [string]$tasks) {
  $ids = @($tasks -split '[,\s]+' | Where-Object { $_ })
  $missing = @($ids | Where-Object { -not (Find-TaskFileIn (Join-Path $folder '.ai\tasks') $_) })
  if (-not $missing.Count) { return '' }
  return "No task file for $($missing -join ', ') in .ai/tasks (asked: $($ids -join ',')). Nothing was started and no branch was made."
}
# Does this task wait for the user? Only its title's 'status: blocked' says so. Returns @{ text } (the header's Blocked:
# line, else the first one anywhere outside code blocks, else ''), or $null. The relay only reads task files (D-060).
function Get-TaskBlock([string]$folder, [string]$id) {
  if (-not $id -or (Get-TaskFileStatus $folder $id) -ne 'blocked') { return $null }
  $text = ''
  try { $text = [IO.File]::ReadAllText((Get-TaskFile $folder $id).FullName) } catch {}
  $why = [string](Read-TaskHeader $text $id).blocked
  if (-not $why) {
    $inCode = $false
    foreach ($line in ($text -split "`r?`n")) {
      if ($line -match '^\s*(```|~~~)') { $inCode = -not $inCode; continue }
      if ($inCode -or $line -match '^\s*#') { continue }
      $why = Get-BlockedText $line
      if ($why) { break }
    }
  }
  return @{ text = $why }
}
# Queue entries that wait for the user (needsYou) and whose file no longer says blocked go back to pending, and so does
# every entry blocked only because of one of them (Get-QueuePlan decides again). Changes the entries; writes the ids of
# the first kind (wrap the call in @()). $fileStatusOf as in Get-QueuePlan; a task file that is gone changes nothing.
function Reset-UnblockedEntries($list, [scriptblock]$fileStatusOf) {
  $entries = @($list | Where-Object { $_ })
  $reopened = @{}
  foreach ($e in $entries) {
    if (-not $e.needsYou) { continue }
    $s = & $fileStatusOf $e.id
    if ($null -eq $s -or [string]$s -eq 'blocked') { continue }
    $e.state = 'pending'; $e.why = ''; $e.needsYou = $false; $e.blockedBy = ''
    $reopened[([string]$e.id).ToUpper()] = $true
    [string]$e.id
  }
  if (-not $reopened.Count) { return }
  do {
    $changed = $false
    foreach ($e in $entries) {
      if ($e.state -ne 'blocked' -or $e.needsYou) { continue }
      if (([string]$e.why -match '^(T-\d+) blocked$' -and $reopened[$Matches[1].ToUpper()]) -or [string]$e.why -like 'waiting for *') {
        $e.state = 'pending'; $e.why = ''; $reopened[([string]$e.id).ToUpper()] = $true; $changed = $true
      }
    }
  } while ($changed)
}

# ---------- run order and blocking (R4) ----------
# Does the pending task $start depend on itself through pending tasks? The path (start ... start), or nothing.
function Find-DependencyCycle([string]$start, $byId) {
  $stack = New-Object System.Collections.Stack
  $seen = @{}
  $stack.Push([string[]]@($start))
  while ($stack.Count) {
    $path = [string[]]$stack.Pop()
    $node = $byId[$path[$path.Count - 1]]
    foreach ($d in @($node.depends | Where-Object { $_ })) {
      $d = ([string]$d).ToUpper()
      if ($d -eq $start) { return ,([string[]](@($path) + $d)) }
      $n = $byId[$d]
      if ($n -and $n.state -eq 'pending' -and -not $seen[$d]) { $seen[$d] = $true; $stack.Push([string[]](@($path) + $d)) }
    }
  }
  return ,([string[]]@())
}

# $list: the queue's entries (id, state, depends). $fileStatusOf: id -> the task file's status ('' = none in its title)
# or $null when there is no file; asked only for ids that are not in this queue.
# Sets state 'blocked' and why on every pending entry that can't run in this run, and returns the next one to run: the
# first pending entry (queue order) whose dependencies are all done; $null when nothing is left.
# $inFlight (T-047, lanes): ids that are running elsewhere (in a lane): while there are any, "nothing can start" is not
# a verdict (they may finish), so the pending tasks are left pending.
function Get-QueuePlan($list, [scriptblock]$fileStatusOf, [string[]]$inFlight = @()) {
  $entries = @($list | Where-Object { $_ })
  $byId = @{}
  foreach ($e in $entries) { $byId[([string]$e.id).ToUpper()] = $e }
  # Cycles first (a task that depends on itself too): none of their members can ever start.
  $cycles = @()
  foreach ($e in $entries) {
    if ($e.state -ne 'pending') { continue }
    $c = Find-DependencyCycle ([string]$e.id).ToUpper() $byId
    if ($c.Count) { $cycles += ,@($e, ($c -join ' -> ')) }
  }
  foreach ($c in $cycles) { $c[0].state = 'blocked'; $c[0].why = "cycle: $($c[1])" }
  # Then every dependency that can't be done any more, passed on to whatever depends on that.
  do {
    $changed = $false
    foreach ($e in $entries) {
      if ($e.state -ne 'pending') { continue }
      foreach ($d in @($e.depends | Where-Object { $_ })) {
        $why = ''
        $dep = $byId[([string]$d).ToUpper()]
        if ($dep) {
          if ($dep.state -in @('not approved', 'skipped', 'blocked', 'not started (time)')) { $why = "$($dep.id) $($dep.state)" }
        } else {
          $s = & $fileStatusOf $d
          if ($null -eq $s) { $why = "$d has no task file" }
          elseif ([string]$s -ne 'done') { $why = "$d is not done and not in this queue$(if ($s) { " (status $s)" })" }
        }
        if ($why) { $e.state = 'blocked'; $e.why = $why; $changed = $true; break }
      }
    }
  } while ($changed)
  foreach ($e in $entries) {
    if ($e.state -ne 'pending') { continue }
    $ready = $true
    foreach ($d in @($e.depends | Where-Object { $_ })) {
      $dep = $byId[([string]$d).ToUpper()]
      if ($dep -and $dep.state -ne 'done') { $ready = $false; break }
    }
    if ($ready) { return $e }
  }
  # Nothing can start, yet tasks are pending: they wait on something this run can't finish.
  if (@($inFlight | Where-Object { $_ }).Count) { return $null }
  foreach ($e in $entries) {
    if ($e.state -eq 'pending') { $e.state = 'blocked'; $e.why = "waiting for $(@($e.depends) -join ', '), which can't finish in this run" }
  }
  return $null
}

# The pending tasks that depend on $id, directly or through others (writes their ids: wrap the call in @()).
function Get-Dependants($list, [string]$id) {
  $found = @{}
  $frontier = @(([string]$id).ToUpper())
  while ($frontier.Count) {
    $next = @()
    foreach ($e in @($list | Where-Object { $_ })) {
      $key = ([string]$e.id).ToUpper()
      if ($e.state -ne 'pending' -or $found[$key]) { continue }
      if (@(@($e.depends) | Where-Object { $_ -and $frontier -contains $_ }).Count) { $found[$key] = $true; [string]$e.id; $next += $key }
    }
    $frontier = $next
  }
}

# A dependency that isn't in the queue counts only when its task file says done: its status ('' = none in the title),
# or $null when there is no task file. A done task may already sit in the archive.
function Get-TaskFileStatus([string]$folder, [string]$id) {
  $f = Get-TaskFile $folder $id
  if (-not $f) { return $null }
  $head = @([IO.File]::ReadAllText($f.FullName) -split "`r?`n" | Where-Object { $_ -match '^\s*#' }) | Select-Object -First 1
  if ($head -match '(?i)status\s*:\s*([a-z\-]+)') { return $Matches[1].ToLower() }
  return ''
}

# ---------- stage lists per task (R4) ----------
# $ctx: a team context with .all (every role of the team, in order) and .loop (its fix-round roles), each a list of
# @{ Role; Agent }. A task of the run's own team (not from a handoff) runs the loop in both passes, as always; another
# team's task, or a handoff task, starts with all roles, so its plan role checks the task and its inputs first.
function Copy-StageList($list) {
  $o = @()
  foreach ($s in @($list)) { if ($s) { $o += [pscustomobject]@{ Role = [string]$s.Role; Agent = [string]$s.Agent } } }
  return ,$o
}
function Get-TaskStageLists($ctx, [bool]$isRunTeam, [bool]$isHandoffTask) {
  $first = if ($isRunTeam -and -not $isHandoffTask) { Copy-StageList $ctx.loop } else { Copy-StageList $ctx.all }
  return @{ first = $first; loop = (Copy-StageList $ctx.loop) }
}

# ---------- handoffs: .ai/handoffs/H-xxx.md (R5) ----------
# The body of each "## " section, code blocks kept inside the section they are in.
function Get-HandoffSection([string]$text, [string]$name) {
  $inCode = $false; $on = $false; $body = @()
  foreach ($line in ([string]$text -split "`r?`n")) {
    if ($line -match '^\s*(```|~~~)') { $inCode = -not $inCode }
    if (-not $inCode -and $line -match '^##\s+(.*)$') {
      if ($on) { break }
      $on = $Matches[1] -match "^$name\b"
      continue
    }
    if ($on) { $body += $line }
  }
  return (($body -join "`n").Trim("`r", "`n")).TrimEnd()
}

# One handoff file's text -> its fields. status: open | queued | done | rejected | another word, '' = none in the title.
function Read-Handoff([string]$text, [string]$file = '') {
  $h = @{ id = ''; file = $file; path = ''; rel = ''; title = ''; status = ''; statusTask = ''; from = ''; fromTask = ''; to = ''
          depends = [string[]]@(); due = ''; labels = ''; what = ''; inputs = ''; acceptance = ''; text = $text }
  $title = ''
  foreach ($line in ([string]$text -split "`r?`n")) { if ($line -match '^\s*#\s') { $title = $line -replace '^\s*#\s*', ''; break } }
  if ($title -match '\bH-\d+\b') { $h.id = $Matches[0].ToUpper() } elseif ($file -match '^(H-\d+)') { $h.id = $Matches[1].ToUpper() }
  # The status is what follows the LAST "status:" in the title (the title itself may use the word).
  $m = [regex]::Match($title, '(?i)\bstatus\s*:', [Text.RegularExpressions.RegexOptions]::RightToLeft)
  if ($m.Success) {
    $rest = $title.Substring($m.Index + $m.Length)
    if ($rest -match '^[\s*_`]*([A-Za-z]+)') { $h.status = $Matches[1].ToLower() }
    if ($rest -match '\bT-\d+\b') { $h.statusTask = $Matches[0].ToUpper() }
    $title = $title.Substring(0, $m.Index)
  }
  $title = $title -replace '^\s*H-\d+\b', ''
  $h.title = $title.Trim([char[]]@(' ', '-', '|', ':', '(', '[', '*', [char]0x2013, [char]0x2014))
  $depSeen = $false
  foreach ($line in (Get-HeaderLines $text)) {
    if ($line -match '^\s*#') { continue }
    if (-not $h.from -and $line -match '^[\W_]*From[\W_]*:[\s*_`"'']*([A-Za-z0-9][A-Za-z0-9._-]*)(.*)$') {
      $h.from = $Matches[1].TrimEnd('.', '_', '-').ToLower()
      if ($Matches[2] -match '\bT-\d+\b') { $h.fromTask = $Matches[0].ToUpper() }
      continue
    }
    if (-not $h.to -and $line -match '^[\W_]*To[\W_]*:[\s*_`"'']*([A-Za-z0-9][A-Za-z0-9._-]*)') { $h.to = $Matches[1].TrimEnd('.', '_', '-').ToLower(); continue }
    if (-not $depSeen -and $line -match '^[\W_]*Depends(\s+on)?[\W_]*:(.*)$') {
      $depSeen = $true
      $h.depends = [string[]]@([regex]::Matches($Matches[2], '(?i)\bT-\d+\b') | ForEach-Object { $_.Value.ToUpper() } | Select-Object -Unique)
      continue
    }
    if (-not $h.due -and $line -match '^[\W_]*Due[\W_]*:\s*(.+?)\s*$') { $h.due = $Matches[1]; continue }
    if (-not $h.labels -and $line -match '^[\W_]*Labels[\W_]*:') { $h.labels = $line.Trim() }
  }
  # No Depends: line at all: the work waits for the task it came from.
  if (-not $depSeen -and $h.fromTask) { $h.depends = [string[]]@($h.fromTask) }
  $h.what = Get-HandoffSection $text 'What'
  $h.inputs = Get-HandoffSection $text 'Inputs'
  $h.acceptance = Get-HandoffSection $text 'Acceptance'
  return $h
}

# Every .ai/handoffs/H-*.md of a project, lowest number first. Read as UTF-8 (5.1 would read ANSI).
# Writes each one to the pipeline: wrap the call in @().
function Get-HandoffList([string]$folder) {
  $dir = Join-Path $folder '.ai\handoffs'
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return }
  $files = @(Get-ChildItem -LiteralPath $dir -Filter 'H-*.md' -File -ErrorAction SilentlyContinue |
             Sort-Object @{ Expression = { if ($_.Name -match '^H-(\d+)') { [int]$Matches[1] } else { 0 } } }, Name)
  foreach ($f in $files) {
    if ($f.Name -notmatch '^H-\d+') { continue }
    $h = Read-Handoff ([IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)) $f.Name
    $h.path = $f.FullName; $h.rel = ".ai/handoffs/$($f.Name)"
    $h
  }
}

# Text in, text out: the title's status. Everything else, line endings included, stays as it is.
function Set-HandoffStatus([string]$text, [string]$status) {
  $m = [regex]::Match($text, '(?m)^[ \t]*#[ \t][^\r\n]*')
  if (-not $m.Success) { return $text }
  $line = $m.Value
  if ($line -match '(?i)\bstatus\s*:') { $line = $line -replace '(?i)^(.*\bstatus\s*:\s*).*$', ('${1}' + $status) }
  else { $line = "$($line.TrimEnd()) $([char]0x2014) status: $status" }
  return $text.Substring(0, $m.Index) + $line + $text.Substring($m.Index + $m.Length)
}

# The next free number of one kind of file, looking in its folder and in the archive: T-012, H-004.
function Get-NextFileId([string]$folder, [string]$prefix, [string[]]$dirs) {
  $max = 0
  foreach ($d in $dirs) {
    $p = Join-Path $folder $d
    if (-not (Test-Path -LiteralPath $p -PathType Container)) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $p -File -Filter "$prefix-*.md" -ErrorAction SilentlyContinue)) {
      if ($f.Name -match "^$prefix-(\d+)") { $n = [int]$Matches[1]; if ($n -gt $max) { $max = $n } }
    }
  }
  return ('{0}-{1:D3}' -f $prefix, ($max + 1))
}
function Get-NextTaskId([string]$folder) { return (Get-NextFileId $folder 'T' @('.ai\tasks', '.ai\archive\tasks')) }
function Get-NextHandoffId([string]$folder) { return (Get-NextFileId $folder 'H' @('.ai\handoffs', '.ai\archive\handoffs')) }

# The task a handoff becomes for its receiving team: @{ id; file (in .ai/tasks); text }.
function ConvertTo-HandoffTask($h, [string]$taskId) {
  $title = ([string]$h.title).Trim()
  if (-not $title) { $title = "Work from handoff $($h.id)" }
  $slug = ($title.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
  if ($slug.Length -gt 40) { $slug = $slug.Substring(0, 40).TrimEnd('-') }
  if (-not $slug) { $slug = ([string]$h.id).ToLower() }
  $from = if ($h.from) { [string]$h.from } else { 'another team' }
  $labels = if ($h.labels) { [string]$h.labels } else { 'Labels: size=M, risk=low' }
  $L = @("# $taskId $title $([char]0x2014) status: planned", '', $labels, "Team: $($h.to)", "Handoff: $($h.id)")
  if (@($h.depends | Where-Object { $_ }).Count) { $L += "Depends: $(@($h.depends) -join ', ')" }
  $L += @('', '## Goal', [string]$h.what, '', '## Inputs')
  $L += $(if ($h.inputs) { [string]$h.inputs } else { "(none named in $($h.id))" })
  $L += @('', '## Acceptance criteria')
  $L += $(if ($h.acceptance) { [string]$h.acceptance } else { "(none given in $($h.id): the plan role writes them first)" })
  $L += @('', '## Notes', "From team $from via $($h.id); do not edit $from's deliverables.",
          "Handoff file: $($h.rel)$(if ($h.fromTask) { ", from task $($h.fromTask)" })$(if ($h.due) { ", due: $($h.due)" }).",
          '', '## Test report', '', '## Review', '')
  return @{ id = $taskId; file = "$taskId-$slug.md"; text = (($L -join "`n") -replace "`r`n", "`n") }
}

# ---------- the queue planner's team list (R6) ----------
function Limit-Text([string]$s, [int]$max) {
  $s = ([string]$s -replace '\s+', ' ').Trim()
  if ($s.Length -le $max) { return $s }
  return $s.Substring(0, $max - 3).TrimEnd() + '...'
}
# One team in one line: what it is for, what it needs and what it delivers (at most 3 items each, 80 characters an item,
# 400 the line). A team without a description (relay-defaults.json, the built-in code) shows its roles.
# The four parts share the 400: every long text is shortened a little more until the line fits, short ones keep all
# their words, so the end of the line (needs, delivers) is never what gets lost.
function Format-TeamLine($e) {
  $head = [string]$e.description
  if (-not $head) { $head = "roles $((@($e.roles) | Where-Object { $_ } | ForEach-Object { ([string]$_.role).ToLower() }) -join ' -> ')" }
  $lists = @()
  foreach ($x in @(@('use when', 'useWhen'), @('needs', 'inputs'), @('delivers', 'outputs'))) {
    $items = @(@($e.($x[1])) | Where-Object { [string]$_ } | Select-Object -First 3)
    if ($items.Count) { $lists += @{ label = $x[0]; items = $items } }
  }
  # $cap: the longest an item may be; the description gets twice that.
  for ($cap = 80; $cap -ge 12; $cap--) {
    $parts = @(Limit-Text $head (2 * $cap))
    foreach ($l in $lists) { $parts += "$($l.label): $((@($l.items) | ForEach-Object { Limit-Text ([string]$_) $cap }) -join ' / ')" }
    $line = "$($e.name): $($parts -join '; ')"
    if ($line.Length -le 400) { return $line }
  }
  return (Limit-Text $line 400)   # only a team name of hundreds of characters gets here
}
# $catalog: Get-TeamCatalog's entries. $labelTeams: the teams whose tasks carry kind= labels. One paragraph (a stage's
# first message is one line), or '' when fewer than two teams load: a single-team user's prompt stays as it was.
function Format-TeamsGuide($catalog, [string]$runTeam, [string[]]$labelTeams = @()) {
  $ok = @($catalog | Where-Object { $_ -and -not $_.error -and -not ([string]$_.name).StartsWith('_') })
  if ($ok.Count -lt 2) { return '' }
  $teams = @($ok | ForEach-Object { "[$(Format-TeamLine $_)]" })
  $labels = @($labelTeams | Where-Object { $_ })
  $labelRule = if ($labels.Count) { "Labels kind= applies to $($labels -join ', ') only; other teams' tasks get 'Labels: size=..., risk=...'." }
               else { "Every task gets 'Labels: size=..., risk=...' (no kind=)." }
  return ("SEVERAL TEAMS can work through this queue: $($teams -join ' ') " +
          "One task = one team. Write 'Team: <name>' in the header of every task that is not for team $runTeam (the header = the lines before its first '## ' heading). " +
          "When the goal needs several teams, split it into tasks in dependency order and give each task that uses another task's output a header line " +
          "'Depends: T-xxx' plus, in its Inputs, the files it takes from that task. $labelRule Write queue.txt in dependency order. ")
}

# ---------- parallel lanes, part 1: which queued tasks may share time (T-042, D-077, D-080) ----------
# Pure planning only: nothing here starts a lane (that is T-047). A pair of tasks may share time only when neither
# depends on the other (transitively), their `## Files` lists don't overlap, and neither lists a shared path or has to
# run alone. The plan is deterministic: the same task files and N give the same plan.

# The files every task of a project touches at the end of a stage, and the lock files: a task that lists one of them
# can't share time with anything (the relay is the only writer of the .ai files in a lane run, D-077).
function Get-LaneSharedNames { return @('.ai/state.md', '.ai/handoff.md', '.ai/log.md', '.ai/decisions.md') }
function Get-LaneLockNames { return @('package-lock.json', 'pnpm-lock.yaml', 'yarn.lock', 'cargo.lock', 'poetry.lock') }

# A path as it is compared: forward slashes, no '.' segments ('src/./a' = 'src/a', T-047 F1), '..' resolved ('src/../a' =
# 'a'; one that climbs above the root stays '../x', which is outside the repo, R1), no trailing slash (case is kept for
# show; compare with -ieq: Windows). A path that starts outside the repo (/, C:, ~, $HOME, %VAR%) only loses its '.' segments.
function ConvertTo-LanePath([string]$p) {
  $p = ([string]$p).Trim().Trim([char[]]@('`', '"', "'", '*')).Trim()
  $p = $p -replace '\\', '/'
  $p = $p -replace '/{2,}', '/'
  $outside = $p -match '^([A-Za-z]:|/|~|\$|%)'
  $segs = New-Object System.Collections.ArrayList; $popped = $false
  foreach ($s in ($p -split '/')) {
    if ($s -eq '' -or $s -eq '.') { continue }
    if ($s -eq '..' -and -not $outside) {
      if ($segs.Count -and $segs[$segs.Count - 1] -ne '..') { $segs.RemoveAt($segs.Count - 1); $popped = $true; continue }
    }
    [void]$segs.Add($s)
  }
  $r = $segs -join '/'
  if ($p.StartsWith('/') -and $r) { $r = "/$r" }
  if (-not $r -and $popped) { $r = '.' }   # 'src/..' is the project's top
  return $r
}

# Why a (normalised) path can't be shared between lanes: '' = it can. Anything that isn't inside this repo counts
# (an absolute path, ~, $HOME, a %VAR%, a parent folder, Herdr's mods, usage/), as do the .ai state files and lock files.
function Get-LaneSharedWhy([string]$p) {
  if (-not $p) { return '' }
  $p = $p.ToLower()
  if ((Get-LaneSharedNames) -contains $p) { return 'shared .ai file' }
  # R2: a folder that holds one of them (.ai, .ai/) is shared too ('.' = any file stays an overlap, not a shared path)
  foreach ($n in (Get-LaneSharedNames)) { if ($n.StartsWith("$p/")) { return 'shared .ai file' } }
  $leaf = ($p -split '/')[-1]
  if ((Get-LaneLockNames) -contains $leaf) { return 'lock file' }
  if ($p -match '^([a-z]:(/|$)|/|~|\$home|\$env:|%|\.\.(/|$))' -or $p -match '(^|/)\.config/herdr-app(/|$)' -or $p -eq 'usage' -or $p.StartsWith('usage/')) { return 'outside the repo' }
  return ''
}

# The files a task file lists: @{ hasList; paths (normalised, in the order written; '.' = a wildcard at the top, i.e.
# any file) }. Only the "## Files" section counts; the "Do not touch:" part, text in (parentheses) and prose are not
# files. A word without a dot or slash counts only when it stands alone in the list and $folder has a folder of
# that name (e.g. "docs").
function Read-LaneFiles([string]$text, [string]$folder = '') {
  $r = @{ hasList = $false; paths = [string[]]@() }
  $buf = @(); $in = $false
  foreach ($line in ([string]$text -split "`r?`n")) {
    if (-not $in) { if ($line -match '^##\s+Files\b') { $in = $true }; continue }
    if ($line -match '^##\s') { break }
    if ($line -match '^\s*(```|~~~)') { continue }
    $buf += $line
  }
  $s = $buf -join "`n"
  $m = [regex]::Match($s, '(?i)\bdo[\s-]+not[\s-]+touch\b'); if ($m.Success) { $s = $s.Substring(0, $m.Index) }
  # O1: "kit via kit-sync", "kit (via tools/kit-sync.ps1)", a bare "kit-sync": the kit sync edits the kit folder (its
  # CHANGELOG.md), so the task holds mod/ai-relay-kit. Listing tools/kit-sync.ps1 itself (editing the tool) does not.
  $kitSync = ($s -match '(?i)\bkit\b\s*\(?\s*via\s+(tools[\\/])?kit-sync\b') -or ($s -match '(?i)(?<![\w/\\.-])kit-sync(?![\w.-])')
  do { $prev = $s; $s = [regex]::Replace($s, '\([^()]*\)', ' ') } while ($s -ne $prev)
  $s = [regex]::Replace($s, '(?m)^\s*([-*+]|\d+\.)\s+', ' ')
  $seen = @{}; $out = @()
  foreach ($piece in ($s -split '[,;\n]|\s+(?:or|and|plus)\s+')) {
    $words = @($piece -split '\s+' | Where-Object { $_ })
    # a word alone in the list is a folder when the project has one of that name ("docs")
    $pc = $piece.Trim([char[]]@(' ', "`t", "`r", '`', '*', '_', '.'))
    $cands = @()
    if ($words.Count -eq 1 -and $pc -match '^[A-Za-z0-9_-]+$' -and $folder -and (Test-Path -LiteralPath (Join-Path $folder $pc) -PathType Container)) { $cands += $pc }
    foreach ($tok in $words) {
      $t = $tok -replace '^(\*\*|__)(.+)\1$', '$2'
      $t = $t.Trim([char[]]@('`', '"', "'", '(', ')', '[', ']', '<', '>')).TrimEnd([char[]]@('.', ',', ';', ':', '!', '?'))
      if (-not $t -or $t -match '://' -or $t -match '^[\d.]+$' -or $t -match '^(?i:e\.g|i\.e|etc|vs|cf)$') { continue }
      if ($t -notmatch '^[A-Za-z0-9_~$%.:{}\[\]*?/\\-]+$') { continue }
      $slash = $t -match '[\\/]'
      $ext = $t -match '[A-Za-z0-9_*?-]\.[A-Za-z0-9]{1,6}$' -or $t -match '^\.[A-Za-z][A-Za-z0-9._-]*$'
      if ($slash -or $ext -or $t.StartsWith('~')) { $cands += $t }
      # R3: a bare word that is a file of the project (Makefile, Dockerfile, LICENSE) is a path, as a folder's name is
      elseif ($folder -and $t -match '^[A-Za-z0-9_-]{3,}$' -and (Test-Path -LiteralPath (Join-Path $folder $t) -PathType Leaf)) { $cands += $t }
    }
    foreach ($t in $cands) {
      $n = ConvertTo-LanePath $t
      if ($t -match '[*?]') {   # a wildcard: its folder is what the task holds (the top = any file)
        $n = ConvertTo-LanePath ($t -replace '[\\/]?[^\\/]*[*?].*$', '')
        if (-not $n) { $n = '.' }
      }
      if (-not $n -or $seen.ContainsKey($n)) { continue }
      $seen[$n] = $true; $out += $n
    }
  }
  if ($kitSync -and $out.Count -and -not $seen.ContainsKey('mod/ai-relay-kit')) { $seen['mod/ai-relay-kit'] = $true; $out += 'mod/ai-relay-kit' }
  $r.paths = [string[]]$out; $r.hasList = $out.Count -gt 0
  return $r
}

# Does the first path equal the second, or hold it (a folder), or sit in it? Returns the shorter (holding) path, or ''.
function Get-LanePathOverlap([string]$a, [string]$b) {
  if ($a -eq '.' -or $b -eq '.') { return '.' }
  if ($a -ieq $b) { return $a }
  if ($b.StartsWith("$a/", [StringComparison]::OrdinalIgnoreCase)) { return $a }
  if ($a.StartsWith("$b/", [StringComparison]::OrdinalIgnoreCase)) { return $b }
  return ''
}

# Everything that depends on $id, directly or through other tasks: $direct maps id -> its Depends: ids.
function Get-LaneDepClosure([string]$id, $direct) {
  $seen = @{}; $stack = New-Object System.Collections.Stack
  foreach ($d in @($direct[$id])) { if ($d) { $stack.Push($d) } }
  $out = @()
  while ($stack.Count) {
    $d = [string]$stack.Pop()
    if ($seen.ContainsKey($d) -or $d -eq $id) { continue }
    $seen[$d] = $true; $out += $d
    foreach ($x in @($direct[$d])) { if ($x) { $stack.Push($x) } }
  }
  return ,[string[]]@($out | Sort-Object)
}

# One task for the lane planner, from its file text: id, depends (direct, filled in by Get-LaneTasks), solo (a
# 'Lane: solo' header line), files (Read-LaneFiles) and shared (first shared path and why, or '').
function Read-LaneTask([string]$text, [string]$id, [string]$folder = '') {
  $h = Read-TaskHeader $text $id
  $f = Read-LaneFiles $text $folder
  $shared = @(); foreach ($p in $f.paths) { $w = Get-LaneSharedWhy $p; if ($w) { $shared += @{ path = $p; why = $w } } }
  $sh = $shared | Select-Object -First 1
  return @{
    id = $id.ToUpper(); depends = [string[]]@($h.depends); solo = ($h.lane -eq 'solo')
    hasFiles = [bool]$f.hasList; paths = [string[]]@($f.paths)
    sharedPath = $(if ($sh) { [string]$sh.path } else { '' }); sharedWhy = $(if ($sh) { [string]$sh.why } else { '' })
  }
}

# The planner's input for some task ids of a project: each task with its Depends: closure (also through tasks that
# aren't in $ids, e.g. done ones). A task with no file is one with no Files list.
function Get-LaneTasks([string]$folder, [string[]]$ids) {
  $info = @{}; $direct = @{}
  $queue = New-Object System.Collections.Queue
  foreach ($i in $ids) { $queue.Enqueue([string]$i.ToUpper()) }
  while ($queue.Count) {
    $id = [string]$queue.Dequeue()
    if ($info.ContainsKey($id)) { continue }
    $file = Get-TaskFile $folder $id
    $text = ''
    if ($file) { try { $text = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8) } catch {} }
    $t = Read-LaneTask $text $id $folder
    $info[$id] = $t; $direct[$id] = $t.depends
    foreach ($d in $t.depends) { if (-not $info.ContainsKey($d)) { $queue.Enqueue($d) } }
  }
  $out = @()
  foreach ($i in $ids) {
    $id = [string]$i.ToUpper(); $t = $info[$id]
    $t.depends = Get-LaneDepClosure $id $direct
    $out += $t
  }
  return ,$out
}

# The tasks worth planning when none are named: .ai/relay/queue.txt, else every task file; done and blocked ones left out.
function Get-LaneQueueIds([string]$folder) {
  $ids = @()
  $q = Join-Path $folder '.ai\relay\queue.txt'
  if (Test-Path -LiteralPath $q) {
    foreach ($l in @([IO.File]::ReadAllLines($q))) { if ($l -match '\bT-\d+\b') { $ids += $Matches[0].ToUpper() } }
  }
  if (-not $ids.Count) {
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $folder '.ai\tasks') -Filter 'T-*.md' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
      if ($f.Name -match '^(T-\d+)') { $ids += $Matches[1].ToUpper() }
    }
  }
  $keep = @()
  foreach ($i in @($ids | Select-Object -Unique)) {
    $st = Get-TaskFileStatus $folder $i
    if ($st -match '^(done|blocked)$') { continue }
    $keep += $i
  }
  return [string[]]$keep
}

# Why two tasks can't share time, or $null: @{ kind (depends|solo|nofiles|shared|overlap); text; path; who (the task
# the reason is about, '' for depends/overlap) }. First match wins, in that order.
function Get-LaneConflict($a, $b) {
  if (@($b.depends) -contains $a.id -or @($a.depends) -contains $b.id) { return @{ kind = 'depends'; text = 'depends'; path = ''; who = '' } }
  foreach ($t in @($a, $b)) { if ($t.solo) { return @{ kind = 'solo'; text = 'solo'; path = ''; who = $t.id } } }
  foreach ($t in @($a, $b)) { if (-not $t.hasFiles) { return @{ kind = 'nofiles'; text = 'no Files list'; path = ''; who = $t.id } } }
  foreach ($t in @($a, $b)) { if ($t.sharedPath) { return @{ kind = 'shared'; text = "shared: $($t.sharedPath)"; path = $t.sharedPath; who = $t.id } } }
  foreach ($x in @($a.paths)) { foreach ($y in @($b.paths)) {
    $o = Get-LanePathOverlap $x $y
    if ($o) { return @{ kind = 'overlap'; text = "overlap: $(if ($o -eq '.') { 'any file' } else { $o })"; path = $o; who = '' } }
  } }
  return $null
}

# Puts $t into $list after its dependencies (those in $all, in $all's order); a cycle is cut where it closes.
function Add-LaneOrdered($t, $all, $done, $busy, $list) {
  if ($done.ContainsKey($t.id) -or $busy.ContainsKey($t.id)) { return }
  $busy[$t.id] = $true
  foreach ($d in @($all | Where-Object { @($t.depends) -contains $_.id })) { Add-LaneOrdered $d $all $done $busy $list }
  $done[$t.id] = $true; [void]$list.Add($t)
}

# The lane plan. $tasks come from Get-LaneTasks (or hand-made with the same fields); N is how many may run at once.
# Tasks are taken in the order given, except that a task's dependencies come first. A task goes into the earliest
# round that is after every earlier task it can't share time with and has fewer than N tasks. Returns
# @{ lanes; rounds = @(@{ round; tasks }); tasks = @(@{ id; round; lane; capped; ... }); pairs = @(@{ a; b; kind;
# reason; path; who }) } where a comes before b in the plan's order and each pair listed is kept apart.
function Get-LanePlan($tasks, [int]$n) {
  if ($n -lt 1) { $n = 1 }
  $all = @($tasks | Where-Object { $_ })
  $list = New-Object System.Collections.ArrayList
  $doneIds = @{}; $busyIds = @{}
  foreach ($t in $all) { Add-LaneOrdered $t $all $doneIds $busyIds $list }
  $order = @($list)
  $roundOf = @{}; $rounds = @(); $rows = @(); $pairs = @()
  for ($j = 0; $j -lt $order.Count; $j++) {
    $b = $order[$j]; $min = 1
    for ($i = 0; $i -lt $j; $i++) {
      $a = $order[$i]; $c = Get-LaneConflict $a $b
      if ($c) {
        $pairs += [pscustomobject]@{ a = $a.id; b = $b.id; kind = $c.kind; reason = $c.text; path = $c.path; who = $c.who }
        if ($roundOf[$a.id] + 1 -gt $min) { $min = $roundOf[$a.id] + 1 }
      }
    }
    $w = $min
    while ($w -le $rounds.Count -and @($rounds[$w - 1]).Count -ge $n) { $w++ }
    if ($w -gt $rounds.Count) { $rounds += , @() }
    $rounds[$w - 1] = @($rounds[$w - 1]) + @($b.id)
    $roundOf[$b.id] = $w
    $rows += [pscustomobject]@{ id = $b.id; round = $w; lane = @($rounds[$w - 1]).Count; capped = ($w -gt $min); solo = [bool]$b.solo
                               files = [string[]]@($b.paths); hasFiles = [bool]$b.hasFiles; depends = [string[]]@($b.depends | Where-Object { $_ }) }
  }
  $rl = @(); for ($k = 0; $k -lt $rounds.Count; $k++) { $rl += [pscustomobject]@{ round = $k + 1; tasks = [string[]]@($rounds[$k]) } }
  return [pscustomobject]@{ lanes = $n; rounds = $rl; tasks = $rows; pairs = $pairs }
}

# ---------- parallel lanes, part 2: which queued task may start now (T-047, D-086) ----------
# Pure. $queue: the run's entries (id, state, depends, laneAlone); $running: ids that are in a lane now; $n: lanes at once;
# $info: id -> Get-LaneTasks' task (files, solo, ...). Returns @{ task; how; why }:
#   how 'lane'  the task may start in a lane now: it is shareable (has Files, not `Lane: solo`, no shared path, not laneAlone),
#               fewer than N run, and it conflicts with no running lane's task and no earlier task that is still pending;
#   how 'place' it runs in place (today's Run-Job): it is not shareable and no lane runs, or nothing running and nothing
#               else can start (no deadlock: the first ready task goes);
#   how 'wait'  something is running and nothing may start yet;   how 'none'  no pending task is left.
# A task that is ready (every Depends is done) is looked at in queue order; one that isn't ready still counts as an earlier
# pending task, so tasks that overlap keep their queue order. "Depends" conflicts don't count there (they are readiness).
function Get-NextLaneTask($queue, [string[]]$running, [int]$n, $info) {
  if ($n -lt 1) { $n = 1 }
  $entries = @($queue | Where-Object { $_ })
  $byId = @{}; foreach ($e in $entries) { $byId[([string]$e.id).ToUpper()] = $e }
  $run = @($running | Where-Object { $_ } | ForEach-Object { ([string]$_).ToUpper() })
  $pending = @($entries | Where-Object { $_.state -eq 'pending' })
  if (-not $pending.Count) { return @{ task = $null; how = 'none'; why = '' } }
  $laneOf = { param($e) if ($info -and $info.ContainsKey(([string]$e.id).ToUpper())) { $info[([string]$e.id).ToUpper()] } else { $null } }
  $ready = { param($e)
    foreach ($d in @($e.depends | Where-Object { $_ })) { $x = $byId[([string]$d).ToUpper()]; if ($x -and $x.state -ne 'done') { return $false } }
    return $true }
  $clash = { param($a, $b) $c = Get-LaneConflict $a $b; if ($c -and $c.kind -ne 'depends') { return $c }; return $null }
  $earlier = @(); $firstReady = $null; $why = ''
  foreach ($e in $pending) {
    $isReady = & $ready $e
    if ($isReady -and -not $firstReady) { $firstReady = $e }
    if ($isReady) {
      $lt = & $laneOf $e
      $shareable = ($lt -and $lt.hasFiles -and -not $lt.solo -and -not $lt.sharedPath -and -not $e.laneAlone)
      if (-not $shareable) {
        if ($run.Count -eq 0) { return @{ task = $e; how = 'place'; why = $(if ($e.laneAlone) { 'alone after a conflict or a lost lane' } else { 'not shareable' }) } }
        return @{ task = $null; how = 'wait'; why = "$($e.id) runs alone: waiting for the lanes to finish" }
      }
      if ($run.Count -ge $n) { return @{ task = $null; how = 'wait'; why = "only $n at once" } }
      $blocked = ''
      foreach ($rid in $run) { $rt = & $laneOf $byId[$rid]; if ($rt) { $c = & $clash $rt $lt; if ($c) { $blocked = "$($c.text) with running $rid"; break } } }
      if (-not $blocked) {
        foreach ($p in $earlier) { $pt = & $laneOf $p; if ($p.laneAlone) { $blocked = "earlier $($p.id) runs alone"; break }; if ($pt) { $c = & $clash $pt $lt; if ($c) { $blocked = "$($c.text) with earlier $($p.id)"; break } } else { $blocked = "earlier $($p.id) has no lane info"; break } }
      }
      if (-not $blocked) { return @{ task = $e; how = 'lane'; why = '' } }
      if (-not $why) { $why = "$($e.id): $blocked" }
    }
    $earlier += $e
  }
  if ($run.Count -eq 0 -and $firstReady) { return @{ task = $firstReady; how = 'place'; why = 'nothing else can start' } }
  return @{ task = $null; how = 'wait'; why = $why }
}

# The plan in plain words (one string per line, no colour): the rounds, then why tasks are kept apart. -InRun: shown by a
# queue run that runs the lanes (T-047 N1), so without relay explain's last line ("planned here only").
function Format-LanePlan($plan, [switch]$InRun) {
  $out = @()
  $nt = @($plan.tasks).Count; $nr = @($plan.rounds).Count
  if (-not $nt) { return @('Lane plan: no tasks to plan.') }
  $out += "Lane plan for $nt task$(if ($nt -ne 1) { 's' }), up to $($plan.lanes) at once: $nr round$(if ($nr -ne 1) { 's' }) (one after the other would be $nt)."
  foreach ($r in $plan.rounds) {
    $ts = @($r.tasks)
    $out += "  round $($r.round): $($ts -join ', ')$(if ($ts.Count -gt 1) { '   <- share time' } else { '   (alone)' })"
  }
  $out += 'Kept apart (the later task waits for the earlier one):'
  $any = $false
  foreach ($t in $plan.tasks) {
    $mine = @($plan.pairs | Where-Object { $_.b -eq $t.id })
    $bits = @()
    foreach ($p in $mine) { $bits += "$($p.a): $($p.reason)$(if ($p.who) { " in $($p.who)" })" }
    if ($t.capped) { $bits += "only $($plan.lanes) at once" }
    if ($bits.Count) {
      $any = $true
      $shown = @($bits | Select-Object -First 6)
      $out += "  $($t.id) - $($shown -join '; ')$(if ($bits.Count -gt 6) { "; and $($bits.Count - 6) more" })"
    }
  }
  if (-not $any) { $out += '  nothing: every task can share time.' }
  if (-not $InRun) { $out += 'Lanes are planned here only; nothing runs in parallel yet.' }
  return $out
}
