# relay-lanes.ps1 - parallel lanes, part 2: lanes run (T-047, D-077, D-080, D-086). Dot-sourced by ai-relay.ps1 (functions
# only), also by tests\relay-lanesrun.tests.ps1. With -Lanes N (N > 1) a queue run starts tasks the lane plan lets share time
# (relay-queue.ps1: Get-LanePlan, Get-NextLaneTask) at once, each as a CHILD relay (ai-relay.ps1 -LaneOf) in its own git
# worktree and branch; approved lanes are merged back into the run branch one at a time, and the run relay is the only writer
# of .ai/STATE.md and .ai/HANDOFF.md (the lane's LOG lines are carried over, its new DECISIONS are renumbered).
# Nothing here runs when lanes is 1 or unset: Run-Queue's own loop is then used as it always was.
# Git is only ever called through Invoke-LaneGit (tests record every call). Never: stash, rebase, reset, push, --force, branch -D.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

$script:laneOneWriter = @('.ai/STATE.md', '.ai/HANDOFF.md', '.ai/LOG.md', '.ai/DECISIONS.md')
$script:laneRecs = New-Object System.Collections.ArrayList   # this run's lanes (saved in run.json): see New-LaneRecord
$script:laneHeld = @{}                                    # reason key -> said (one line per reason, until it clears)
$script:laneDeadSince = @{}                               # task -> when its child was first missed
$script:lanesN = 1
$script:laneHeldTask = ''

# ---------- the switch ----------
# -Lanes (> 0) wins, else relay-defaults.json "lanes", else 1. A lane child never has lanes of its own.
function Get-EffectiveLanes {
  if ($script:LaneOf -or $LaneOf) { return 1 }
  $n = 0
  if ($Lanes -gt 0) { $n = [int]$Lanes } else { try { $n = [int](Default-Of 'lanes' 1) } catch { $n = 1 } }
  if ($n -lt 1) { $n = 1 }
  if ($n -gt 8) { $n = 8 }
  return $n
}

# ---------- text helpers (a file keeps its own line ends) ----------
function Get-LaneEol([string]$text) { if ([string]$text -match "`r`n") { return "`r`n" }; return "`n" }
function Split-LaneLines([string]$text) {
  if (-not $text) { return @() }
  $l = @([string]$text -split "`r?`n")
  if ($l.Count -and $l[$l.Count - 1] -eq '') { $l = @($l | Select-Object -First ($l.Count - 1)) }
  return $l
}
function Read-LaneText([string]$path) {
  try { if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) { return [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) } } catch {}
  return ''
}
function Write-LaneText([string]$path, [string]$text) {
  $dir = Split-Path $path -Parent
  if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}
# $text with the lines added at its end, in its own line ends.
function Add-LaneLines([string]$text, [string[]]$lines) {
  $lines = @($lines | Where-Object { $null -ne $_ })
  if (-not $lines.Count) { return $text }
  $eol = Get-LaneEol $text
  $t = [string]$text
  if ($t -and -not $t.EndsWith("`n")) { $t += $eol }
  return $t + (($lines -join $eol) + $eol)
}

# ---------- one writer: LOG ----------
# The LOG lines the lane added: its date-led lines that are neither in the base snapshot nor already in HEAD's LOG, in
# order, each once. (A lane that compacted its LOG adds only its new lines: compaction notes don't start with a date.)
function Get-LaneAddedLog([string]$base, [string]$lane, [string]$head) {
  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
  foreach ($l in @(Split-LaneLines $base)) { [void]$seen.Add($l.TrimEnd()) }
  foreach ($l in @(Split-LaneLines $head)) { [void]$seen.Add($l.TrimEnd()) }
  $out = New-Object System.Collections.ArrayList
  foreach ($l in @(Split-LaneLines $lane)) {
    $t = $l.TrimEnd()
    if ($t -notmatch '^\d{4}-\d{2}-\d{2}[ T]') { continue }
    if ($seen.Add($t)) { [void]$out.Add($t) }
  }
  return [string[]]$out.ToArray()
}

# ---------- one writer: DECISIONS (keep both, renumber the lane's new ones) ----------
# Every "## D-nnn ..." entry of the text: @{ id; head; text (lines joined with LF, trailing blank lines cut); title; status }.
function Get-LaneDecisions([string]$text) {
  $out = New-Object System.Collections.ArrayList
  $cur = $null
  foreach ($line in @(Split-LaneLines $text)) {
    if ($line -match '^##\s+D-(\d+)\b') {
      if ($cur) { [void]$out.Add($cur) }
      $cur = @{ id = [int]$Matches[1]; head = $line; lines = New-Object System.Collections.ArrayList }
      [void]$cur.lines.Add($line); continue
    }
    if ($line -match '^##\s') { if ($cur) { [void]$out.Add($cur); $cur = $null }; continue }
    if ($cur) { [void]$cur.lines.Add($line) }
  }
  if ($cur) { [void]$out.Add($cur) }
  foreach ($e in $out) {
    $ls = @($e.lines)
    while ($ls.Count -gt 1 -and -not ([string]$ls[$ls.Count - 1]).Trim()) { $ls = @($ls | Select-Object -First ($ls.Count - 1)) }
    $e.text = $ls -join "`n"
    $e.title = ''; $e.status = ''
    if ($e.head -match '^##\s+D-\d+\s+(.*?)\s+[^\w\s]+\s*(active|superseded[^\r\n]*|reverted)\s*$') { $e.title = $Matches[1]; $e.status = $Matches[2].ToLower() }
    elseif ($e.head -match '^##\s+D-\d+\s+(.*)$') { $e.title = $Matches[1] }
    $e.Remove('lines')
  }
  return $out.ToArray()
}
# D-nnn -> D-mmm for the numbers in $map (int -> int), all at once (87 -> 88 and 88 -> 89 never chain).
function Update-LaneIds([string]$text, $map) {
  if (-not $map -or -not $map.Count) { return $text }
  $ev = [Text.RegularExpressions.MatchEvaluator]{
    param($m)
    $n = [int]$m.Groups[1].Value
    if ($map.ContainsKey($n)) { return ('D-{0:000}' -f [int]$map[$n]) }
    return $m.Value
  }.GetNewClosure()
  return [regex]::Replace($text, '\bD-(\d{2,5})\b', $ev)
}
# The lane's new entries (ids not in the base) with the ids they get here: from the highest id in HEAD + 1, in the order
# written. -> @{ entries = @(@{ oldId; id; text; title; status }); map (old -> new, only those that changed); said ('D-087 was lane D-086') }
function Rename-LaneDecisions($laneEntries, $baseIds, [int]$headMax) {
  $base = @{}; foreach ($i in @($baseIds)) { $base[[int]$i] = $true }
  $new = @($laneEntries | Where-Object { $_ -and -not $base.ContainsKey([int]$_.id) })
  $ids = @{}; $next = $headMax + 1; $all = @{}
  foreach ($e in $new) { if (-not $all.ContainsKey([int]$e.id)) { $all[[int]$e.id] = $next; $next++ } }
  $changed = @{}; foreach ($k in $all.Keys) { if ([int]$all[$k] -ne [int]$k) { $changed[[int]$k] = [int]$all[$k] } }
  $entries = @(); $said = @()
  foreach ($e in $new) {
    $nid = [int]$all[[int]$e.id]
    # the new id is applied through the whole map (the entry may name another new entry of the same lane)
    $text = Update-LaneIds $e.text $changed
    $entries += @{ oldId = [int]$e.id; id = $nid; text = $text; title = $e.title; status = $e.status }
    if ($nid -ne [int]$e.id) { $said += ('D-{0:000} was lane D-{1:000}' -f $nid, [int]$e.id) }
  }
  return @{ entries = $entries; map = $changed; said = [string[]]$said }
}
# DECISIONS text with the entries added (blank line between) and the top "Active:" index line extended by the active ones.
function Add-LaneDecisions([string]$text, $entries) {
  $entries = @($entries | Where-Object { $_ })
  if (-not $entries.Count) { return $text }
  $eol = Get-LaneEol $text
  $t = [string]$text
  $dot = [string][char]0x00B7
  $idx = @()
  foreach ($e in $entries) { if ($e.status -eq 'active') { $idx += ('D-{0:000} {1}' -f [int]$e.id, $e.title) } }
  if ($idx.Count) {
    $lines = @($t -split "`r?`n")
    for ($i = 0; $i -lt $lines.Count; $i++) {
      if ($lines[$i] -match '^Active:\s*(.*)$') {
        $cur = $Matches[1].Trim()
        $lines[$i] = $(if (-not $cur -or $cur -ieq 'none') { 'Active: ' + ($idx -join " $dot ") } else { $lines[$i].TrimEnd() + " $dot " + ($idx -join " $dot ") })
        break
      }
    }
    $t = $lines -join $eol
  }
  $t = $t.TrimEnd("`r", "`n") + $eol
  foreach ($e in $entries) { $t += $eol + (([string]$e.text -split "`n") -join $eol) + $eol }
  return $t
}

# ---------- one writer: STATE (Updated: line and the lanes block) ----------
# The lanes block (replaced each fold, created when missing, right under "## Status") and the Updated: line. $max lines
# are kept: when the block would make STATE longer, its oldest lines are folded into one.
function Update-LaneStateBlock([string]$state, [string[]]$blockLines, [string]$updated = '', [int]$max = 60) {
  $eol = Get-LaneEol $state
  $keepEnd = ([string]$state).EndsWith("`n")
  $lines = New-Object System.Collections.ArrayList
  $skip = $false
  foreach ($l in @(Split-LaneLines $state)) {
    if ($l -match '^\s*<!--\s*relay lanes\s*-->') { $skip = $true; continue }
    if ($skip) { if ($l -match '^\s*<!--\s*/relay lanes\s*-->') { $skip = $false }; continue }
    [void]$lines.Add($l)
  }
  if ($updated) { for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^Updated:') { $lines[$i] = $updated; break } } }
  $blockLines = @($blockLines | Where-Object { $_ })
  if ($blockLines.Count) {
    $room = $max - $lines.Count - 2
    if ($room -lt 1) { $room = 1 }
    if ($blockLines.Count -gt $room) {
      $cut = $blockLines.Count - $room + 1
      $blockLines = @("- ($cut earlier lanes merged: see .ai/relay/lanes/ and LOG.md)") + @($blockLines | Select-Object -Skip $cut)
    }
    $block = @('<!-- relay lanes -->') + $blockLines + @('<!-- /relay lanes -->')
    $at = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^##\s+Status\b') { $at = $i; break } }
    if ($at -ge 0) { $lines.InsertRange($at + 1, [string[]]$block) } else { $lines.AddRange([string[]]$block) }
  }
  $r = $lines -join $eol
  if ($keepEnd) { $r += $eol }
  return $r
}

# ---------- one writer: HANDOFF (the last merge's, at most 40 lines) ----------
function Format-LaneHandoff([int]$k, [string]$task, [string]$when, [string]$note, [string[]]$merged, [string]$eol = "`r`n", [int]$max = 40) {
  $head = @("# Handoff - $when from ai-relay (lane $k merge) -> next: anyone", "Task: $task   Result: done", '')
  $tail = @()
  if (@($merged).Count) {
    $m = 'Lanes merged this run: ' + (@($merged) -join ', ')
    if ($m.Length -gt 220) { $m = $m.Substring(0, 217) + '...' }
    $tail = @('', $m)
  }
  $body = @(Split-LaneLines $note | ForEach-Object { $_ })
  # The heading and the Task: line above are the relay's: the note's own title and Task: line are left out, one of each
  # (T-047 N2, N6). Its first heading is a title when it is a '# ' heading, names the handoff, or a Task: line follows it;
  # a section heading that leads the note ('## Did') stays, and so does every heading further down.
  $nextLine = { param($from) $j = $from; while ($j -lt $body.Count -and -not $body[$j].Trim()) { $j++ }; $j }
  $i = & $nextLine 0
  if ($i -lt $body.Count -and $body[$i] -match '^\s*#{1,6}\s') {
    $j = & $nextLine ($i + 1)
    if ($body[$i] -match '^\s*#\s' -or $body[$i] -match '(?i)\bhandoff\b' -or ($j -lt $body.Count -and $body[$j] -match '^\s*Task:\s')) { $i = $j }
  }
  if ($i -lt $body.Count -and $body[$i] -match '^\s*Task:\s') { $i = & $nextLine ($i + 1) }
  $body = @($body | Select-Object -Skip $i)
  while ($body.Count -and -not $body[$body.Count - 1].Trim()) { $body = @($body | Select-Object -First ($body.Count - 1)) }
  if (-not $body.Count) { $body = @("(the lane left no note: see .ai/relay/lanes/$task.md or its Notes in the task file)") }
  $room = $max - $head.Count - $tail.Count
  if ($body.Count -gt $room) {
    $body = @($body | Select-Object -First ($room - 1)) + @("(cut; full note: .ai/relay/lanes/$task.md)")
  }
  return (@($head) + @($body) + @($tail)) -join $eol
}

# ---------- reports ----------
# One row per lane: "- T-xxx: lane k, branch b, <result>". $lanes: lane records (outcome says how it ended). A lane whose
# worktree is kept says where it is (the report is what you read to clean up).
function Format-LaneReport($lanes) {
  $rows = @($lanes | Where-Object { $_ })
  $out = @()
  foreach ($l in $rows) {
    $res = [string]$l.outcome
    if (-not $res) { $res = switch ([string]$l.state) { 'running' { 'still running' } 'merging' { 'merging' } 'merged' { "merged $($l.sha)" } 'conflict' { 'conflict, ran alone' } 'lost' { 'lost' } default { [string]$l.state } } }
    $keep = ''
    if ($l.state -in @('kept', 'lost', 'conflict', 'running', 'merging') -and $l.worktree -and (Test-Path -LiteralPath ([string]$l.worktree))) { $keep = "; worktree kept at $($l.worktree)" }
    $out += "- $($l.task): lane $($l.k), branch $($l.branch), $res$keep"
  }
  return $out
}

# ---------- git (every call goes through here) ----------
function Invoke-LaneGit([string[]]$gitArgs, [string]$cwd = '') {
  if (-not $cwd) { $cwd = [string]$Folder }
  return (Invoke-Native $script:gitExe (@('-C', $cwd) + $gitArgs) 120)
}
function Get-LaneGitOut($r) { return ([string]$r.Out).Trim() }

# The folder a lane works in: <parent of the repo>\<repo>-lane<k>; -2, -3 ... when that folder exists and isn't ours.
function Get-LanePath([string]$runFolder, [int]$k, $ours = @()) {
  $root = $runFolder.TrimEnd('\', '/')
  $parent = Split-Path $root -Parent; $leaf = Split-Path $root -Leaf
  $mine = @($ours | ForEach-Object { ([string]$_).TrimEnd('\').ToLower() })
  $p = Join-Path $parent "$leaf-lane$k"; $i = 1
  while ((Test-Path -LiteralPath $p) -and $mine -notcontains $p.ToLower()) { $i++; $p = Join-Path $parent "$leaf-lane$k-$i" }
  return $p
}
# relay/lane-<k>-<task>-<yyyyMMdd-HHmm>, unique among the branches (a kept branch of an old lane never blocks -b).
function Get-LaneBranch([int]$k, [string]$task, [datetime]$now = (Get-Date)) {
  $b = "relay/lane-$k-$($task.ToLower())-$($now.ToString('yyyyMMdd-HHmm'))"
  $i = 1
  while ((Invoke-LaneGit @('rev-parse', '--verify', '--quiet', "refs/heads/$b")).Code -eq 0) { $i++; $b = "relay/lane-$k-$($task.ToLower())-$($now.ToString('yyyyMMdd-HHmm'))-$i" }
  return $b
}
function Test-LaneMergeHead([string]$cwd = '') {
  if (-not $cwd) { $cwd = [string]$Folder }
  $r = Invoke-LaneGit @('rev-parse', '--git-path', 'MERGE_HEAD') $cwd
  $p = Get-LaneGitOut $r
  if (-not $p) { return $false }
  if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $cwd $p }
  return (Test-Path -LiteralPath $p)
}
function Get-LaneRepoOk { $r = Invoke-LaneGit @('rev-parse', '--is-inside-work-tree'); return ($r.Code -eq 0 -and (Get-LaneGitOut $r) -eq 'true') }

# Files a lane needs that the run may only have in its working tree (the task file, the project's selection profile) are
# committed first (alone, after the secret check): a worktree starts from HEAD. Returns the paths it committed.
function Save-LanePrereqs([string]$task) {
  $paths = @()
  $f = Get-TaskFile $Folder $task
  if ($f) { $paths += ('.ai/tasks/' + $f.Name) }
  if (Test-Path -LiteralPath (Join-Path $Folder '.ai\relay-profile.json')) { $paths += '.ai/relay-profile.json' }
  $dirty = @()
  foreach ($p in $paths) {
    $s = Invoke-LaneGit @('status', '--porcelain', '--', $p)
    if ((Get-LaneGitOut $s)) { $dirty += $p }
  }
  if (-not $dirty.Count) { return @() }
  if (Get-Command Find-Secrets -ErrorAction SilentlyContinue) {
    $sec = Find-Secrets $dirty   # (returns its list wrapped: used as it is)
    if ($sec -and $sec.Count) { throw "not committing $($dirty -join ', ') for the lane: it may hold secrets ($(($sec | Select-Object -First 2) -join '; '))" }
  }
  [void](Invoke-LaneGit (@('add', '--') + $dirty))
  $c = Invoke-LaneGit (@('commit', '--author=ai-relay <ai@localhost>', '-m', "[ai-relay] ${task}: task file for its lane", '--') + $dirty)
  if ($c.Code -ne 0) { throw "couldn't commit $($dirty -join ', ') for the lane ($(([string]($c.Err + $c.Out)).Trim().Split("`n")[0]))" }
  return $dirty
}

# One lane's worktree and branch, from the run branch's HEAD; the base of LOG.md and DECISIONS.md is kept in the run
# folder's .ai/relay/lanes/<task>.base/ (read from disk, not git's stdout: code pages). Returns the lane record.
function New-LaneWorktree([string]$task, [int]$k) {
  $ours = @($script:laneRecs | ForEach-Object { $_.worktree })
  $path = Get-LanePath $Folder $k $ours
  $branch = Get-LaneBranch $k $task
  $r = Invoke-LaneGit @('worktree', 'add', '-b', $branch, $path, 'HEAD')
  if ($r.Code -ne 0) { throw "couldn't create the worktree for ${task}: $(([string]($r.Err + $r.Out)).Trim().Split("`n")[0])" }
  $base = Get-LaneGitOut (Invoke-LaneGit @('rev-parse', 'HEAD'))
  $dir = Join-Path $Folder ".ai\relay\lanes\$task.base"
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  foreach ($n in @('LOG.md', 'DECISIONS.md')) { Write-LaneText (Join-Path $dir $n) (Read-LaneText (Join-Path $path ".ai\$n")) }
  return [ordered]@{ k = $k; task = $task; worktree = $path; branch = $branch; base = $base; state = 'running'; created = (Get-Date).ToString('o')
                     terminal = ''; tab = ''; born = [int64]0; finished = ''; outcome = ''; sha = ''; why = ''; merged = $false; fix = 0; trust = @(); machine = '' }
}
# Takes the lane's worktree away once its work is merged or given up: dirty = kept (said), a failed removal = kept.
# Returns @{ removed; why }. Tabs are closed by the caller first (a shell's cwd inside the folder blocks Windows).
function Remove-LaneWorktree($lane) {
  $r = Remove-LaneWorktreeOnly $lane
  # T-050: the lane's worktree on its machine goes with it (never --force: work left there is kept and said)
  if ($r.removed -and [string]$lane.machine) {
    try {
      $mrow = @(Get-MachineSettings | Where-Object { $_.name -ieq [string]$lane.machine } | Select-Object -First 1)
      if ($mrow.Count) { $rr = Remove-RemoteWorktree $mrow[0] (Get-RemoteLaneSlug ([string]$lane.branch)); if (-not $rr.removed -and $rr.why) { Write-Host "  machine $($lane.machine): $($rr.why)." -ForegroundColor DarkYellow } }   # (named by the lane's branch, as its child relay named it: D-090)
    } catch { Write-Host "  machine $($lane.machine): its worktree for lane $($lane.k) was not removed ($($_.Exception.Message))." -ForegroundColor DarkYellow }
  }
  # T-048 B: the folder is gone, so the trust entries the relay made for it go too; a kept folder keeps them (said)
  if ($r.removed) { try { Remove-LaneTrust $lane } catch {} }
  else { $note = Get-LaneTrustNote $lane; if ($note) { $r.why = "$($r.why); $note" } }
  return $r
}
function Remove-LaneWorktreeOnly($lane) {
  $path = [string]$lane.worktree
  if (-not (Test-Path -LiteralPath $path)) { return @{ removed = $true; why = '' } }
  $st = Invoke-LaneGit @('status', '--porcelain') $path
  $dirty = @((Get-LaneGitOut $st) -split "`r?`n" | Where-Object { $_ })
  if ($dirty.Count) { return @{ removed = $false; why = "dirty $((($dirty[0]).Substring([math]::Min(3, $dirty[0].Length))).Trim())" } }
  $err = ''
  for ($i = 0; $i -lt 3; $i++) {
    $r = Invoke-LaneGit @('worktree', 'remove', $path)
    if ($r.Code -eq 0) { return @{ removed = $true; why = '' } }
    $err = ([string]($r.Err + $r.Out)).Trim().Split("`n")[0]
    if (-not (Test-Path -LiteralPath $path)) { [void](Invoke-LaneGit @('worktree', 'prune')); return @{ removed = $true; why = '' } }
    if ($i -lt 2) { Start-Sleep -Seconds 2 }
  }
  return @{ removed = $false; why = "couldn't remove it ($err)" }
}

# ---------- merge, one lane at a time ----------
# Returns @{ ok = $true; sha (the lane's head, short); said = @('D-087 was lane D-086') } or @{ ok = $false; why }. A conflict
# anywhere but in the one-writer files aborts the merge and leaves HEAD, the tree and the lane branch as they were.
function Merge-Lane($lane, $result) {
  $branch = [string]$lane.branch; $wt = [string]$lane.worktree; $task = [string]$lane.task
  $before = Get-LaneGitOut (Invoke-LaneGit @('rev-parse', 'HEAD'))
  $laneHead = Get-LaneGitOut (Invoke-LaneGit @('rev-parse', '--short', $branch))
  # Already in the run branch (the run was stopped after the merge commit, before it could say so): nothing to merge twice.
  if ((Invoke-LaneGit @('merge-base', '--is-ancestor', $branch, 'HEAD')).Code -eq 0) { return @{ ok = $true; sha = $laneHead; said = @(); before = $before; already = $true } }
  $abort = {
    param($why)
    if (Test-LaneMergeHead) { [void](Invoke-LaneGit @('merge', '--abort')) }
    return @{ ok = $false; why = $why }
  }
  $m = Invoke-LaneGit @('merge', '--no-ff', '--no-commit', $branch)
  if ($m.Code -ne 0) {
    $u = @((Get-LaneGitOut (Invoke-LaneGit @('diff', '--name-only', '--diff-filter=U'))) -split "`r?`n" | Where-Object { $_ })
    $other = @($u | Where-Object { $script:laneOneWriter -notcontains $_ })
    if (-not $u.Count) { return (& $abort ("git refused the merge: " + (([string]($m.Err + $m.Out)).Trim().Split("`n")[0]))) }
    if ($other.Count) { return (& $abort ("conflict in $((($other | Select-Object -First 3) -join ', '))")) }
  }
  # ours for the one-writer files the merge changed (the fold below writes them). Only those: a one-writer file the lane
  # left alone is never touched, so what is uncommitted in it (and the merge never looked at) stays.
  $changed = @((Get-LaneGitOut (Invoke-LaneGit @('diff', '--cached', '--name-only', 'HEAD'))) -split "`r?`n" | Where-Object { $_ })
  $inHead = @($changed | Where-Object { $script:laneOneWriter -contains $_ })
  $gone = @($inHead | Where-Object { (Invoke-LaneGit @('cat-file', '-e', "HEAD:$_")).Code -ne 0 })   # the lane added it, the run has none
  foreach ($g in $gone) { [void](Invoke-LaneGit @('rm', '--cached', '-q', '--', $g)); Remove-Item -LiteralPath (Join-Path $Folder $g) -Force -ErrorAction SilentlyContinue }
  $inHead = @($inHead | Where-Object { $gone -notcontains $_ })
  if ($inHead.Count) {
    $co = Invoke-LaneGit (@('checkout', 'HEAD', '--') + $inHead)
    if ($co.Code -ne 0) { return (& $abort "couldn't keep the run's own .ai files ($(([string]($co.Err + $co.Out)).Trim().Split("`n")[0]))") }
  }
  $touch = @()
  $stamp = (Get-Date)
  $baseDir = Join-Path $Folder ".ai\relay\lanes\$task.base"
  # LOG: the lane's own lines, then one line of the relay's
  $logPath = Join-Path $Folder '.ai\LOG.md'
  $head = Read-LaneText $logPath
  $added = @(Get-LaneAddedLog (Read-LaneText (Join-Path $baseDir 'LOG.md')) (Read-LaneText (Join-Path $wt '.ai\LOG.md')) $head)
  # DECISIONS: keep both, renumber the lane's new entries
  $decPath = Join-Path $Folder '.ai\DECISIONS.md'
  $decHead = Read-LaneText $decPath
  $said = @(); $map = @{}
  if (Test-Path -LiteralPath (Join-Path $wt '.ai\DECISIONS.md')) {
    $laneDec = @(Get-LaneDecisions (Read-LaneText (Join-Path $wt '.ai\DECISIONS.md')))
    $baseIds = @(Get-LaneDecisions (Read-LaneText (Join-Path $baseDir 'DECISIONS.md')) | ForEach-Object { $_.id })
    $headMax = 0; foreach ($e in @(Get-LaneDecisions $decHead)) { if ([int]$e.id -gt $headMax) { $headMax = [int]$e.id } }
    $rn = Rename-LaneDecisions $laneDec $baseIds $headMax
    if (@($rn.entries).Count) {
      Write-LaneText $decPath (Add-LaneDecisions $decHead $rn.entries)
      $touch += '.ai/DECISIONS.md'
    }
    $said = @($rn.said); $map = $rn.map
  }
  $sayText = $(if ($said.Count) { '; ' + ($said -join ', ') } else { '' })
  $line = "$($stamp.ToString('yyyy-MM-dd HH:mm')) | ai-relay | merge | $task | lane $($lane.k) merged (APPROVED, $laneHead)$sayText"
  Write-LaneText $logPath (Add-LaneLines $head (@($added) + @($line)))
  $touch += '.ai/LOG.md'
  # the lane's task file names the ids it was given here
  if ($map.Count) {
    $tf = Get-TaskFile $Folder $task
    if ($tf) {
      $tt = Read-LaneText $tf.FullName
      $nt = Update-LaneIds $tt $map
      if ($nt -cne $tt) { Write-LaneText $tf.FullName $nt; $touch += ('.ai/tasks/' + $tf.Name) }
    }
  }
  # STATE: Updated: and the lanes block; HANDOFF: this merge's
  $mergedLines = @($script:laneRecs | Where-Object { $_.merged -or $_.task -eq $task } | ForEach-Object {
    $s = $(if ($_.task -eq $task) { $laneHead } else { $_.sha })
    "- lane $($_.k) merged: $($_.task) (APPROVED, $s)" })
  $statePath = Join-Path $Folder '.ai\STATE.md'
  if (Test-Path -LiteralPath $statePath) {
    Write-LaneText $statePath (Update-LaneStateBlock (Read-LaneText $statePath) $mergedLines "Updated: $($stamp.ToString('yyyy-MM-dd HH:mm')) by ai-relay (lane $($lane.k) merge of $task)")
    $touch += '.ai/STATE.md'
  }
  $notePath = Join-Path $wt ".ai\relay\lanes\$task.md"
  $note = Read-LaneText $notePath
  if (-not $note) { $note = Read-LaneText (Join-Path $wt '.ai\HANDOFF.md') }
  $hp = Join-Path $Folder '.ai\HANDOFF.md'
  $eol = $(if (Test-Path -LiteralPath $hp) { Get-LaneEol (Read-LaneText $hp) } else { "`n" })
  $merged = @($script:laneRecs | Where-Object { $_.merged -or $_.task -eq $task } | ForEach-Object { "$($_.task) (lane $($_.k))" })
  Write-LaneText $hp ((Format-LaneHandoff ([int]$lane.k) $task $stamp.ToString('yyyy-MM-dd HH:mm') $note $merged $eol) + $eol)
  $touch += '.ai/HANDOFF.md'
  $touch = @($touch | Select-Object -Unique)
  $ad = Invoke-LaneGit (@('add', '--') + $touch)
  if ($ad.Code -ne 0) { return (& $abort "couldn't stage the merge ($(([string]($ad.Err + $ad.Out)).Trim().Split("`n")[0]))") }
  $c = Invoke-LaneGit @('commit', '--author=ai-relay <ai@localhost>', '-m', "[ai-relay] ${task}: merge lane $($lane.k) (APPROVED)")
  if ($c.Code -ne 0) { return (& $abort "couldn't commit the merge ($(([string]($c.Err + $c.Out)).Trim().Split("`n")[0]))") }
  # the lane's note stays in the run folder
  if ($note) { Write-LaneText (Join-Path $Folder ".ai\relay\lanes\$task.md") $note }
  return @{ ok = $true; sha = $laneHead; said = $said; before = $before }
}

# ---------- the lane's relay (a child ai-relay.ps1) ----------
# What a lane's relay writes when it ends (in its worktree: .ai/relay/lane-result.json, git-ignored): the run relay reads it.
# state: done | not approved | blocked | stopped | error. Written whole, then moved into place (the reader never sees half).
function Write-LaneResult([string]$state = '', [string]$why = '') {
  if (-not $LaneOf) { return }
  try {
    $t = @($script:queueList) | Select-Object -First 1
    $id = $(if ($t) { [string]$t.id } else { ([string]$Tasks).Trim().ToUpper() })
    if (-not $state) {
      $state = $(if ($t -and $t.state -eq 'done') { 'done' } elseif ($t -and $t.state -eq 'blocked') { 'blocked' } else { 'not approved' })
      if ($t -and $t.state -eq 'blocked' -and -not $why) { $why = [string]$t.why }
    }
    $head = ''; try { $head = (Get-LaneGitOut (Invoke-LaneGit @('rev-parse', '--short', 'HEAD') ([string]$Folder))) } catch {}
    # T-052 (D-099): how far the task got, in the report's words, for the run relay (it has none of this lane's stages)
    $prog = ''
    try {
      if ($state -ne 'done' -and (Get-Command Get-TaskProgress -ErrorAction SilentlyContinue)) {
        $own = @($script:history | Where-Object { $_ -and [string]$_.task -eq $id })
        if ($own.Count) { $prog = [string](Get-TaskProgress $own $(if ($t) { [string]$t.verdict } else { '' }) '' (Test-TaskNoCheck $t) $true) }
      }
    } catch {}
    $o = [ordered]@{ task = $id; state = $state; verdict = $(if ($t) { [string]$t.verdict } else { '' }); rounds = $(if ($t) { [int]$t.rounds } else { 0 })
                     why = $why; head = $head; lane = [int]$Lane; finished = (Get-Date).ToString('o'); progress = $prog }
    $dir = Join-Path ([string]$Folder) '.ai\relay'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = Join-Path $dir 'lane-result.json.tmp'; $dst = Join-Path $dir 'lane-result.json'
    [IO.File]::WriteAllText($tmp, ($o | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $dst -Force
  } catch { Write-Host "  couldn't write the lane result: $($_.Exception.Message)" -ForegroundColor Yellow }
}
function Get-LaneResultPath($lane) { return (Join-Path ([string]$lane.worktree) '.ai\relay\lane-result.json') }
# @{ task; state; verdict; rounds; why; head; finished } of a lane that has ended, or $null (none yet, or not this task's).
function Read-LaneResult($lane) {
  $p = Get-LaneResultPath $lane
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
  try { $o = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $null }
  if (-not $o -or -not $o.state -or [string]$o.task -ne [string]$lane.task) { return $null }
  return $o
}
function Send-LaneControl($lane, [string]$name) {
  try {
    $dir = Join-Path ([string]$lane.worktree) '.ai\relay'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText((Join-Path $dir $name), '', (New-Object System.Text.UTF8Encoding($false)))
  } catch {}
}
function Clear-LaneControl($lane, [string]$name) {
  try { Remove-Item -LiteralPath (Join-Path ([string]$lane.worktree) ".ai\relay\$name") -Force -ErrorAction SilentlyContinue } catch {}
}
function Test-LaneControl($lane, [string]$name) { return (Test-Path -LiteralPath (Join-Path ([string]$lane.worktree) ".ai\relay\$name")) }
# The lane's relay in its own Herdr tab ("AI Relay lane <k>", not focused): the run's own choices (Get-RunArgs), the one
# task, and the internal lane parameters; no questions, no run-level steps (ai-relay.ps1 -LaneOf).
function Start-LaneRelay($lane) {
  $engine = Join-Path $PSScriptRoot 'ai-relay.ps1'
  $psExe = Join-Path $PSHOME 'powershell.exe'; if (-not (Test-Path $psExe)) { $psExe = (Get-Process -Id $PID).Path }
  $q = { param($s) ([string]$s).Replace('"', "'") }
  $a = Get-RunArgs
  foreach ($drop in @('Tasks', 'Queue', 'HereTerminal', 'HereAgent', 'AskEachRound', 'PauseOnUnapproved', 'Lanes', 'Folder', 'InHerdrTab', 'LaneOf', 'Lane', 'LaneSpace', 'LaneFix', 'LaneMachine')) { if ($a.Contains($drop)) { $a.Remove($drop) } }
  $a.Folder = [string]$lane.worktree; $a.Queue = $true; $a.Tasks = [string]$lane.task; $a.InHerdrTab = $true
  if ([int]$lane.fix -ge 1) { $a.LaneFix = $true }   # T-048: its one fix pass for a merge conflict
  $a.LaneOf = [string]$Folder; $a.Lane = [int]$lane.k; $a.LaneSpace = [string]$script:spaceId
  if ([string]$lane.machine) { $a.LaneMachine = [string]$lane.machine }   # T-050: every stage of this lane runs on that machine
  $relArgs = @($psExe, '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $engine)
  foreach ($e in $a.GetEnumerator()) {
    $relArgs += $(if ($e.Key -eq 'RunProfile') { '-Profile' } else { "-$($e.Key)" })
    if ($e.Value -is [bool]) { continue }
    $relArgs += $(if ($e.Key -in @('Goal', 'Stages', 'Loop', 'Effort', 'Model')) { & $q $e.Value } else { [string]$e.Value })
  }
  $argvJson = ConvertTo-Json -InputObject ([object[]]$relArgs) -Compress
  $tab = Herdr @('do', 'tab.new', '--space', [string]$script:spaceId, '--name', "AI Relay lane $($lane.k)", '--folder', [string]$lane.worktree, '--argv', $argvJson, '--focus', 'false')
  $lane.terminal = [string]$tab.terminal; $lane.tab = [string]$tab.tab
  try { $g = (Get-TerminalJson $lane.terminal) | ConvertFrom-Json; if ($g -and $g.created_ms) { $lane.born = [int64]$g.created_ms } } catch {}
  return $lane
}
# Closes the lane relay's tab and the tabs of its stages (a shell inside the worktree blocks its removal on Windows).
function Close-LaneTabs($lane) {
  $ids = @()
  if ($lane.tab) {
    $same = $true
    try {
      if ($lane.terminal -and $lane.born) { $g = (Get-TerminalJson ([string]$lane.terminal)) | ConvertFrom-Json; if ($g -and $g.created_ms -and [int64]$g.created_ms -ne [int64]$lane.born) { $same = $false } }
    } catch {}
    if ($same) { $ids += [string]$lane.tab }
  }
  try {
    $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
    $r = Invoke-Native $hcExe @('ls', '--all', '--label', "relay.lane=$($lane.k)", '--json') 30
    $norm = { param($p) ([string]$p).Replace('/', '\').TrimEnd('\').ToLower() }
    if ($r.Code -eq 0) {
      foreach ($t in @(($r.Out | ConvertFrom-Json).terminals)) {
        if (-not $t.address) { continue }
        $g = $null; try { $g = (Get-TerminalJson ([string]$t.address)) | ConvertFrom-Json } catch {}
        if ($g -and $g.cwd -and (& $norm $g.cwd) -like ((& $norm $lane.worktree) + '*')) { $tb = Find-TabOf ([string]$t.address); if ($tb -and $tb.id) { $ids += [string]$tb.id } }
      }
    }
  } catch {}
  foreach ($id in @($ids | Select-Object -Unique)) { try { [void](Herdr @('do', 'tab.close', '--id', $id, '--confirmed', 'true')) } catch {} }
}

# ---------- room for another lane (D-029 Claude reserve over all lanes, free RAM) ----------
function Get-FreeRamGB {
  try { $o = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop; return [math]::Round(([double]$o.FreePhysicalMemory) / 1MB, 2) } catch { return $null }
}
function Get-LaneRamFloor {
  $f = 0.0
  if ($env:RELAY_LANES_RAM_FLOOR_GB -and [double]::TryParse([string]$env:RELAY_LANES_RAM_FLOOR_GB, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$f)) { return $f }
  try { return [double](Default-Of 'lanesRamFloorGB' 3) } catch { return 3.0 }
}
# @{ ok; key; why }: Claude's 5-hour use + (running lanes + 1) x a typical executor stage stays under the executor's cap
# (no numbers = room, as Agent-Fits), and free RAM is at least the floor (unknown = room).
function Test-LaneRoom([int]$running, [switch]$Remote) {
  $w = Plan-5h 'claude'
  if ($w) {
    $cap = [double](Claude-Cap 'executor')
    $need = [double]$w.used + ($running + 1) * [double](Predict-Use 'claude' 'executor')
    if ($need -gt $cap) { return @{ ok = $false; key = 'claude'; why = "Claude at $([math]::Round($need)) %, reserve $([math]::Round($cap)) %" } }
  }
  # T-050: a lane that runs on a machine uses that machine's memory, not this PC's (Claude's reserve above counts every lane: same quota)
  if ($Remote) { return @{ ok = $true; key = ''; why = '' } }
  $floor = Get-LaneRamFloor; $free = Get-FreeRamGB
  if ($null -ne $free -and $free -lt $floor) { return @{ ok = $false; key = 'ram'; why = "free RAM $([math]::Round([double]$free, 1)) GB < $([math]::Round($floor, 1)) GB" } }
  return @{ ok = $true; key = ''; why = '' }
}

# ---------- status.json and run.json ----------
# The panel's rows (T-049 draws them): lane, task, worktree, branch, state, and the child's current stage row.
function Get-LaneStatusRows {
  $rows = @()
  foreach ($l in @($script:laneRecs)) {
    $stage = $null
    if ($l.state -in @('running', 'merging')) {
      try {
        $s = [IO.File]::ReadAllText((Join-Path ([string]$l.worktree) '.ai\relay\status.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
        $stage = [ordered]@{ state = [string]$s.state; stage = [int]$s.stage; role = [string]$s.role; agent = [string]$s.agent; label = [string]$s.label; round = [int]$s.round; verdict = [string]$s.verdict; pool = [string]$s.pool }
      } catch {}
    }
    $rows += [ordered]@{ lane = [int]$l.k; task = [string]$l.task; worktree = [string]$l.worktree; branch = [string]$l.branch; state = [string]$l.state; stage = $stage; machine = [string]$l.machine }
  }
  if ($script:laneHeldTask) { $rows += [ordered]@{ lane = 0; task = [string]$script:laneHeldTask; worktree = ''; branch = ''; state = 'held'; stage = $null } }
  return $rows
}
# T-048 C: which quota pools the OTHER lanes' stages draw on right now. Read from the run's status.json (its lane rows) and
# each running lane's own status.json (fresh = written within 10 minutes, a stage in progress). Unreadable = not busy.
# Returns @{ lane; pool; role } rows; the run relay's own stage counts too when it runs one.
function Get-LaneBusyPools([string]$runFolder = $LaneOf, [int]$me = $Lane) {
  $busy = @()
  if (-not $runFolder) { return @() }
  $fresh = { param($s) try { ($s.state -in @('running', 'working')) -and [string]$s.role -and [string]$s.pool -and (((Get-Date) - [datetime]$s.updated).TotalMinutes -le 10) } catch { $false } }
  try {
    $run = [IO.File]::ReadAllText((Join-Path $runFolder '.ai\relay\status.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    if (& $fresh $run) { $busy += [pscustomobject]@{ lane = 0; pool = [string]$run.pool; role = [string]$run.role } }
    foreach ($row in @($run.lanes)) {
      if (-not $row -or [int]$row.lane -eq $me -or [int]$row.lane -lt 1 -or [string]$row.state -ne 'running' -or -not $row.worktree) { continue }
      try {
        $s = [IO.File]::ReadAllText((Join-Path ([string]$row.worktree) '.ai\relay\status.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
        if (& $fresh $s) { $busy += [pscustomobject]@{ lane = [int]$row.lane; pool = [string]$s.pool; role = [string]$s.role } }
      } catch {}
    }
  } catch {}
  return $busy
}
function Get-LaneSnapshot { return @($script:laneRecs | ForEach-Object { $_ }) }
function Restore-LaneRecords($saved) {
  $script:laneRecs.Clear()
  foreach ($s in @($saved | Where-Object { $_ })) {
    $m = [ordered]@{}
    foreach ($p in $s.PSObject.Properties) { $m[$p.Name] = $p.Value }
    foreach ($k in @('k')) { $m[$k] = [int]$m[$k] }
    $m.born = [int64]$m.born; $m.merged = [bool]$m.merged
    $m.fix = $(if ($m.Contains('fix')) { [int]$m.fix } else { 0 })   # T-048
    if (-not $m.Contains('trust')) { $m.trust = @() }
    if (-not $m.Contains('machine')) { $m.machine = '' }   # T-050
    [void]$script:laneRecs.Add($m)
  }
}
# The task ids that are in a lane now (so a restored queue doesn't reset them to pending).
function Get-LaneRunningIds { return @($script:laneRecs | Where-Object { $_.state -in @('running', 'merging') } | ForEach-Object { [string]$_.task }) }

# ---------- one step of the lane scheduler (called by Run-Queue's loop when lanes > 1) ----------
# Handles STOP/PAUSE, lanes that ended, then starts what may start. Returns @{ action = 'wait' | 'run'; task } : 'wait' =
# nothing for the caller to do (the step has slept); 'run' = run this task in place now (task $null: nothing is left).
function Step-LaneQueue([scriptblock]$statusOf) {
  Update-LaneControls
  Receive-LaneResults $statusOf
  $running = @(Get-LaneRunningIds)
  $noNew = (Test-Path $pauseFile) -or ($Overnight -and (Get-Date) -ge $script:untilAt)
  $qp = Get-QueuePlan $script:queueList $statusOf $running
  $info = @{}
  try { $lt = Get-LaneTasks $Folder @($script:queueList | ForEach-Object { [string]$_.id }); foreach ($x in $lt) { $info[[string]$x.id] = $x } } catch {}
  $pick = Get-NextLaneTask $script:queueList $running $script:lanesN $info
  if ($pick.how -eq 'none') {
    if ($running.Count) { return (Wait-LaneStep) }
    return @{ action = 'run'; task = $null }
  }
  if ($pick.how -eq 'place') { $script:laneHeldTask = ''; return @{ action = 'run'; task = $pick.task } }
  # Nothing is running and nothing may start (what is pending waits on something this run can't finish): the loop ends as it
  # does today. (A pause or the overnight deadline with nothing running: the in-place loop checks the time itself.)
  if ($pick.how -eq 'wait' -and -not $running.Count) { return @{ action = 'run'; task = $null } }
  if ($pick.how -eq 'lane' -and $noNew -and -not $running.Count) { return @{ action = 'run'; task = $pick.task } }
  if ($pick.how -eq 'lane' -and -not $noNew) {
    # T-050: a lane may go to a machine that is ready and has a free slot (its own RAM, not this PC's floor)
    $slot = $null
    if ($script:machineRun) { try { $slot = Get-LaneMachineSlot $script:laneRecs $script:machineRun $(if ($pick.task.team) { [string]$pick.task.team } else { [string]$script:Team }) $(if (-not $pick.task.team -or [string]$pick.task.team -eq [string]$script:Team) { [string]$script:teamDir } else { '' }) } catch {} }
    $room = Test-LaneRoom $running.Count -Remote:([bool]$slot)
    if (-not $room.ok) {
      if (-not $script:laneHeld[$room.key]) { $script:laneHeld[$room.key] = $true; Write-Host "  lane held: $($room.why)" -ForegroundColor DarkYellow }
      $script:laneHeldTask = [string]$pick.task.id
      if (-not $running.Count) { Write-Host "  nothing is running, so $($pick.task.id) runs in place (no deadlock)." -ForegroundColor DarkYellow; $script:laneHeldTask = ''; return @{ action = 'run'; task = $pick.task } }
      return (Wait-LaneStep)
    }
    $script:laneHeld = @{}; $script:laneHeldTask = ''
    if (Start-Lane $pick.task $slot) { return @{ action = 'wait'; task = $null } }   # (it sleeps no more: look again at once)
    return @{ action = 'wait'; task = $null }
  }
  return (Wait-LaneStep)
}
# What the queue start says about lanes: how many at once and which queued tasks may share time (T-042's plan; without
# relay explain's "planned here only" line, N1: here they run).
function Show-LaneInfo {
  Write-Host "  lanes: up to $($script:lanesN) tasks at once, each in its own worktree and branch; approved lanes merge back one at a time." -ForegroundColor DarkCyan
  try {
    $ids = @($script:queueList | Where-Object { $_.state -eq 'pending' } | ForEach-Object { [string]$_.id })
    if ($ids.Count -gt 1) { foreach ($ln in (Format-LanePlan (Get-LanePlan (Get-LaneTasks $Folder $ids) $script:lanesN) -InRun)) { Write-Host "  $ln" -ForegroundColor DarkCyan } }
  } catch { Write-Host "  (lane plan skipped: $($_.Exception.Message))" -ForegroundColor DarkGray }
}
# A run that is no queue has one job: lanes (more than 1) don't apply to it. Said once, where such a run starts it (N4).
function Show-LanesQueueOnly {
  if ((Get-EffectiveLanes) -gt 1) { Write-Host "  lanes: queue runs only (-Queue or -Tasks); this run is one job, so it runs as it always does." -ForegroundColor DarkYellow }
}
function Wait-LaneStep {
  $names = @(Get-LaneRunningIds)
  Write-Status 'running' $null $(if ($names.Count) { "lanes: $($names -join ', ')" } else { '' })
  Start-Sleep -Seconds ([int]$script:laneWaitSeconds)
  return @{ action = 'wait'; task = $null }
}
$script:laneWaitSeconds = 10

# STOP and PAUSE in the run folder reach every running lane. PAUSE: forwarded, and the run waits HERE, not in Check-Controls'
# own pause (F1: a STOP made while paused ended the run there and never reached the lanes); on resume PAUSE is taken away
# from the lanes again. STOP (also one made while paused): Stop-LaneRelays, then the run ends as it does today.
# F3: while it waits, a lane whose PAUSE is gone gets it again (a lane relay keeps a forwarded PAUSE at its start; this also
# covers anything else that takes it away while the run is paused).
function Update-LaneControls {
  if ((Test-Path $pauseFile) -and -not (Test-Path $stopFile)) {
    foreach ($fn in @('Convert-ToOvernight', 'Read-Switches')) { if (Get-Command $fn -ErrorAction SilentlyContinue) { & $fn } }   # as Check-Controls does before it pauses
    $live = @($script:laneRecs | Where-Object { $_.state -eq 'running' })
    foreach ($l in $live) { Send-LaneControl $l 'PAUSE' }
    Write-Status 'paused'
    Write-Host "  PAUSED - delete $pauseFile to continue (or create STOP to end).$(if ($live.Count) { " Lanes $(@($live | ForEach-Object { $_.task }) -join ', ') pause after their stage." })" -ForegroundColor Magenta
    # the heartbeat, as Check-Controls keeps it (or the panel shows a paused relay as "not responding")
    while ((Test-Path $pauseFile) -and -not (Test-Path $stopFile)) {
      Start-Sleep -Seconds ([int]$script:lanePauseSeconds)
      foreach ($l in @($script:laneRecs | Where-Object { $_.state -eq 'running' })) { if (-not (Test-LaneControl $l 'PAUSE')) { Send-LaneControl $l 'PAUSE' } }
      Write-Status 'paused'
    }
    if (-not (Test-Path $stopFile)) {
      foreach ($l in @($script:laneRecs | Where-Object { $_.state -eq 'running' })) { Clear-LaneControl $l 'PAUSE' }
      Write-Host '  resumed.' -ForegroundColor Magenta
      Write-Status 'running'
    }
  }
  if (Test-Path $stopFile) {
    Stop-LaneRelays
    Check-Controls   # prints STOP, closes tabs, reports and exits
  }
}
$script:lanePauseSeconds = 5
# STOP for the lanes: written into every running lane's .ai/relay (a paused lane sees it too and ends; its PAUSE is left, as
# STOP wins there); up to $script:laneStopWaitSeconds are waited for their answers; nothing is merged; worktrees and branches
# are kept and said. Lanes that are not running are left as they are (a second call does nothing).
# A lane ends when its stage ends (stages are not killed), so the wait is said at once and the heartbeat is kept meanwhile
# (N5: the panel shows the run as stopping, not as "not responding"); a lane whose STOP is gone gets it again (F3). A lane
# that has not answered when the wait ends still stops by itself when its stage ends: its STOP stays.
function Stop-LaneRelays {
  $live = @($script:laneRecs | Where-Object { $_.state -eq 'running' })
  if (-not $live.Count) { return }
  foreach ($l in $live) { Send-LaneControl $l 'STOP' }
  $wait = [int]$script:laneStopWaitSeconds
  $names = { "lane$(if (@($live).Count -gt 1) { 's' }) $(@($live | ForEach-Object { $_.task }) -join ', ')" }
  Write-Host "  STOP: waiting up to $(if ($wait -ge 60 -and $wait % 60 -eq 0) { "$($wait / 60) min" } else { "$wait s" }) for $(& $names) to end their stage; nothing is merged." -ForegroundColor Magenta
  $until = (Get-Date).AddSeconds($wait)
  while ($live.Count -and (Get-Date) -lt $until) {
    foreach ($l in @($live)) {
      $r = Read-LaneResult $l
      if ($r) {
        $l.state = 'kept'; $l.finished = (Get-Date).ToString('o')
        # (what the lane had come to when STOP reached it: an approved lane is not merged after a STOP either)
        $l.outcome = switch ([string]$r.state) { 'done' { "$(if ([string]$r.verdict -eq 'APPROVED') { 'approved, not merged (STOP)' } else { 'done, not merged (STOP)' }): branch kept" }
                                                  'not approved' { "$(if ([string]$r.verdict -eq 'CHANGES_REQUESTED') { 'not approved' } else { 'unfinished' }): branch kept" }
                                                  'blocked' { 'blocked: branch kept' }
                                                  'error' { "error: $(Get-LaneWhy $r.why); branch kept" }
                                                  default { 'stopped: branch kept' } }
        $live = @($live | Where-Object { $_ -ne $l })
      }
    }
    if ($live.Count) {
      Write-Status 'running' $null "STOP: waiting for $(& $names)"
      Start-Sleep -Seconds ([int]$script:laneStopPollSeconds)
      foreach ($l in @($live)) { if (-not (Test-LaneControl $l 'STOP')) { Send-LaneControl $l 'STOP' } }
    }
  }
  foreach ($l in $live) { $l.state = 'kept'; $l.outcome = 'stopped: no answer, branch kept'; $l.finished = (Get-Date).ToString('o') }
  if ($live.Count) { Write-Host "  lanes: $(@($live | ForEach-Object { $_.task }) -join ', ') didn't answer in time; each still stops when its stage ends (its STOP stays). Their worktrees and branches are kept." -ForegroundColor DarkYellow }
  foreach ($l in @($script:laneRecs)) { if ($l.state -eq 'kept') { Write-Host "  lane $($l.k): $($l.task) $($l.outcome) ($($l.branch), $($l.worktree))" -ForegroundColor DarkYellow } }
}
$script:laneStopWaitSeconds = 300
$script:laneStopPollSeconds = 2
# A lane's why in one short line (an error's text may be long or span lines).
function Get-LaneWhy([string]$why) {
  $w = ([string]$why).Trim()
  if ($w) { $w = ($w -split "`r?`n")[0].Trim() }
  if ((Get-Command Find-Secrets -ErrorAction SilentlyContinue) -and (Find-Secrets @() -texts $w).Count) {
    return '(withheld: the lane error looks like a secret)'
  }
  if ($w.Length -gt 200) { $w = $w.Substring(0, 197) + '...' }
  if (-not $w) { $w = 'no reason given' }
  return $w
}

# Lanes whose child has written its result are finished (merged first come first), and ones whose child is gone are lost.
function Receive-LaneResults([scriptblock]$statusOf) {
  $done = @()
  foreach ($l in @($script:laneRecs | Where-Object { $_.state -eq 'running' })) {
    $r = Read-LaneResult $l
    if ($r) { $done += , @($l, $r); continue }
    $alive = $false
    try { $alive = [bool](Get-LiveRelay ([string]$l.worktree)) } catch {}
    $since = $(try { [datetime]$l.created } catch { Get-Date })
    if ($alive -or ((Get-Date) - $since).TotalSeconds -lt [int]$script:laneLostGraceSeconds) { $script:laneDeadSince.Remove([string]$l.task); continue }
    if (-not $script:laneDeadSince.ContainsKey([string]$l.task)) { $script:laneDeadSince[[string]$l.task] = Get-Date; continue }
    if (((Get-Date) - $script:laneDeadSince[[string]$l.task]).TotalSeconds -ge [int]$script:laneLostGraceSeconds) { Set-LaneLost $l }
  }
  foreach ($pair in @($done | Sort-Object { try { [datetime]$_[1].finished } catch { Get-Date } })) { Complete-Lane $pair[0] $pair[1] $statusOf }
}
$script:laneLostGraceSeconds = 180

function Find-LaneTask([string]$id) { return (@($script:queueList | Where-Object { [string]$_.id -eq $id }) | Select-Object -First 1) }

# A lane whose child is gone with no result: the branch and worktree are kept, the task runs again alone (once).
function Set-LaneLost($lane) {
  $t = Find-LaneTask ([string]$lane.task)
  $lane.state = 'lost'; $lane.outcome = 'lost: its relay ended without a result; branch and worktree kept'; $lane.finished = (Get-Date).ToString('o')
  Write-Host "  lane $($lane.k): $($lane.task) was lost (its relay is gone, no result); branch $($lane.branch) and its worktree are kept." -ForegroundColor Yellow
  Close-LaneTabs $lane
  if ($t) {
    $lost = [int]$t.laneLost + 1; $t.laneLost = $lost
    if ($lost -le 1) { $t.state = 'pending'; $t.laneAlone = $true; Move-LaneTaskLast $t; Write-Host "  $($t.id) runs again, alone, after the others." -ForegroundColor Yellow }
    else { $t.state = 'not approved'; $t.verdict = ''; $t.why = 'its lane was lost twice' }
  }
}
function Move-LaneTaskLast($t) {
  [void]$script:queueList.Remove($t)
  [void]$script:queueList.Add($t)
}

# The run-alone fallback of a lane that cannot be merged (T-047), also after its fix round (T-048): the branch is kept, the
# worktree removed, the task goes last and runs in place. $kind: '' (today's text) or what happened before ("conflict again
# after its fix round"), said in the lane's outcome.
function Set-LaneAlone($lane, $t, [string]$kind, [string]$why) {
  $lane.state = 'conflict'
  if ($kind) {
    $lane.outcome = "$kind, ran alone ($why); branch $($lane.branch) kept"
    Write-Host "  lane $($lane.k): $($lane.task): $kind ($why). The branch is kept; the task runs again, alone, after the others." -ForegroundColor Yellow
  } else {
    $lane.outcome = "conflict, ran alone ($why); branch $($lane.branch) kept"
    Write-Host "  lane $($lane.k): $($lane.task) could not be merged ($why). The branch is kept; the task runs again, alone, after the others." -ForegroundColor Yellow
  }
  $rm = Remove-LaneWorktree $lane
  if (-not $rm.removed) { $lane.outcome += "; worktree kept: $($rm.why)" }
  if ($t) { $t.state = 'pending'; $t.laneAlone = $true; $t.verdict = ''; Move-LaneTaskLast $t }
}

# T-048 A (D-087): a lane's first merge conflict gets ONE fix round in the lane. The run's head is merged into the lane's
# branch in its worktree (the merge is left in progress, never committed here), the one-writer .ai files are put back on the
# lane's side (the fold at the final merge needs the lane's lines), and the lane's relay is started again with -LaneFix: one
# fix pass of the loop roles, whose executor resolves and commits the merge. Returns $true when the lane runs again, $false
# (merge aborted, nothing changed) when the fix round can't be set up: the caller then runs the task alone, as before.
function Start-LaneFix($lane, $m) {
  $wt = [string]$lane.worktree; $task = [string]$lane.task
  $abort = { if (Test-LaneMergeHead $wt) { [void](Invoke-LaneGit @('merge', '--abort') $wt) } }
  try {
    if (-not (Test-Path -LiteralPath $wt)) { return $false }
    $runHead = Get-LaneGitOut (Invoke-LaneGit @('rev-parse', 'HEAD'))
    $laneHead = Get-LaneGitOut (Invoke-LaneGit @('rev-parse', 'HEAD') $wt)
    if (-not $runHead -or -not $laneHead) { return $false }
    $mg = Invoke-LaneGit @('merge', '--no-ff', '--no-commit', $runHead) $wt
    if (-not (Test-LaneMergeHead $wt)) { return $false }   # (up to date, or git refused: nothing to fix)
    # the one-writer files: the lane's version, whatever git made of them (a clean merge of LOG or DECISIONS would carry the
    # run's new lines into the lane, and the final merge would add them twice)
    foreach ($p in $script:laneOneWriter) {
      if ((Invoke-LaneGit @('cat-file', '-e', "${laneHead}:$p") $wt).Code -eq 0) {
        $co = Invoke-LaneGit @('checkout', $laneHead, '--', $p) $wt
        if ($co.Code -ne 0) { & $abort; return $false }
      } else {
        $rm = Invoke-LaneGit @('rm', '-f', '-q', '--ignore-unmatch', '--', $p) $wt
        if ($rm.Code -ne 0) { & $abort; return $false }
      }
    }
    $files = @((Get-LaneGitOut (Invoke-LaneGit @('diff', '--name-only', '--diff-filter=U') $wt)) -split "`r?`n" | Where-Object { $_ -and $script:laneOneWriter -notcontains $_ })
    $dir = Join-Path $wt '.ai\relay'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Remove-Item -LiteralPath (Get-LaneResultPath $lane) -Force -ErrorAction SilentlyContinue   # else the old APPROVED is read at once
    $info = [ordered]@{ task = $task; runHead = $runHead; files = @($files); n = 1 }
    [IO.File]::WriteAllText((Join-Path $dir 'lane-fix.json'), ($info | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
  } catch { & $abort; return $false }
  $lane.fix = 1; $lane.state = 'running'; $lane.finished = ''; $lane.created = (Get-Date).ToString('o')
  $lane.outcome = 'conflict: fix round in the lane'
  $script:laneDeadSince.Remove($task)
  Write-Host "  lane $($lane.k): $task conflicts with the run branch in $(if ($files.Count) { ($files | Select-Object -First 3) -join ', ' } else { 'its merge' }): one fix round in its lane." -ForegroundColor Yellow
  try { Start-LaneRelay $lane | Out-Null }
  catch {
    Write-Host "  lane $($lane.k): the fix round could not start ($($_.Exception.Message))." -ForegroundColor Yellow
    & $abort; $lane.fix = 0; $lane.state = 'merging'
    return $false
  }
  Write-Status 'running' $null "lanes: $((@(Get-LaneRunningIds)) -join ', ')"
  return $true
}
# What the lane's fix child reads (its own worktree's .ai/relay/lane-fix.json): @{ task; runHead; files; n } or $null.
function Read-LaneFixInfo([string]$folder) {
  $p = Join-Path $folder '.ai\relay\lane-fix.json'
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
  try { return ([IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { return $null }
}
# The paragraph the fix pass's agents are told (the conflicting files, what to keep, how to commit during a merge).
function Get-LaneFixContext($info) {
  $files = @()
  if ($info) { $files = @(@($info.files) | Where-Object { $_ }) }
  $where = $(if ($files.Count) { "conflicts in $($files -join ', ')" } else { 'is in progress' })
  return ("MERGE-CONFLICT FIX ROUND: this task was approved in its lane, but the run branch moved on (other approved tasks were merged meanwhile), " +
          "and merging the run branch into this lane's branch $where. That merge is in progress in this worktree: resolve each conflict keeping both sides' intent " +
          "(do not drop the run branch's changes), leave the .ai/STATE.md, HANDOFF.md, LOG.md and DECISIONS.md the relay already resolved, run the task's tests, then " +
          "git add the files and git commit WITHOUT paths (a commit with paths is impossible during a merge) to finish the merge. " +
          "The check roles then verify the merged result against this task's acceptance criteria. ")
}

# A lane that has ended: merge it if it is approved, keep it otherwise.
function Complete-Lane($lane, $r, [scriptblock]$statusOf) {
  $t = Find-LaneTask ([string]$lane.task)
  $lane.finished = (Get-Date).ToString('o')
  if ($t) { $t.rounds = [int]$r.rounds; $t.verdict = [string]$r.verdict; $t.lane = [int]$lane.k; $t.progress = $(if ($r.PSObject.Properties['progress']) { [string]$r.progress } else { '' }) }   # T-052: how far it got
  $state = [string]$r.state
  # T-048 A: a lane that ended its fix round. A merge still in progress in its worktree is aborted first (nothing of a
  # half-done merge is kept); then what is left is today's: merged when approved, else it runs alone.
  $fixDone = ([int]$lane.fix -ge 1)
  $mergeLeft = $false
  if ($fixDone -and (Test-Path -LiteralPath ([string]$lane.worktree))) {
    if (Test-LaneMergeHead ([string]$lane.worktree)) { $mergeLeft = $true; [void](Invoke-LaneGit @('merge', '--abort') ([string]$lane.worktree)) }
  }
  if ($fixDone -and -not ($state -eq 'done' -and [string]$r.verdict -eq 'APPROVED' -and -not $mergeLeft) -and $state -notin @('blocked', 'stopped')) {
    # its fix pass was not approved, ended with an error, or left the merge undone: the task runs alone (not the not-approved question)
    Close-LaneTabs $lane
    $why = $(if ($state -eq 'error') { "its fix pass ended with an error: $(Get-LaneWhy $r.why)" } elseif ($state -ne 'done' -or [string]$r.verdict -ne 'APPROVED') { "its fix pass was not approved ($([string]$r.verdict))" } else { 'the merge was not finished in the lane' })
    Set-LaneAlone $lane $t "conflict again after its fix round" $why
    return
  }
  if ($state -eq 'done' -and [string]$r.verdict -eq 'APPROVED') {
    $lane.state = 'merging'; Write-Status 'running' $null "merging $($lane.task)"
    Close-LaneTabs $lane
    $m = $null
    try { $m = Merge-Lane $lane $r } catch { $m = @{ ok = $false; why = $_.Exception.Message; error = $true } }
    if ($m.ok) {
      $lane.merged = $true; $lane.sha = [string]$m.sha; $lane.state = 'merged'
      $lane.outcome = "merged $($m.sha)"
      if ($t) { $t.state = 'done' }
      Write-Host "  lane $($lane.k): $($lane.task) APPROVED and merged ($($m.sha))." -ForegroundColor Green
      foreach ($s in @($m.said)) { Write-Host "    decision: $s" -ForegroundColor DarkCyan }
      $rm = Remove-LaneWorktree $lane
      if ($rm.removed) {
        $b = Invoke-LaneGit @('branch', '-d', [string]$lane.branch)
        if ($b.Code -ne 0) { $lane.outcome += "; branch kept ($(([string]($b.Err + $b.Out)).Trim().Split("`n")[0]))" }
      } else { $lane.state = 'kept'; $lane.outcome += ", kept: $($rm.why)"; Write-Host "  lane $($lane.k): worktree kept ($($rm.why)): $($lane.worktree)" -ForegroundColor DarkYellow }
      if ($t -and $t.handoff) { }   # the lane closed its own handoff; it came back with the merge
      foreach ($newId in @(Add-HandoffTasks)) {
        try { [void]$script:queueList.Add((Read-QueueTask $newId)) } catch { Write-Host "  couldn't queue ${newId}: $($_.Exception.Message)" -ForegroundColor Yellow }
      }
    } else {
      # T-048 A: a real conflict gets one fix round in the lane first; only a second conflict runs the task alone.
      if (-not $m.error -and [string]$m.why -like 'conflict in*' -and -not $fixDone) {
        if (Start-LaneFix $lane $m) { return }
      }
      if ($fixDone) { Set-LaneAlone $lane $t 'conflict again after its fix round' ([string]$m.why) }
      else { Set-LaneAlone $lane $t '' ([string]$m.why) }
    }
    return
  }
  # never merged: not approved, blocked, stopped
  Close-LaneTabs $lane
  $lane.state = 'kept'
  if ($state -eq 'blocked') {
    $lane.outcome = 'blocked: branch kept'
    if ($t) {
      $t.state = 'blocked'; $t.why = [string]$r.why; $t.needsYou = $true; $t.blockedBy = ''
      if (-not $script:needsYou) { $script:needsYou = [ordered]@{} }
      $script:needsYou[[string]$t.id] = [ordered]@{ task = [string]$t.id; why = [string]$r.why; role = '' }
      if (-not $script:needsYouTold) { $script:needsYouTold = @{} }
      $script:needsYouTold[[string]$t.id] = $true   # its lane told you
    }
    Write-Host "  lane $($lane.k): $($lane.task) needs you: $($r.why)" -ForegroundColor Magenta
  } elseif ($state -eq 'stopped') {
    $lane.outcome = 'stopped: branch kept'
    if ($t) { $t.state = 'pending'; $t.laneAlone = $true; Move-LaneTaskLast $t }
  } elseif ($state -eq 'error') {
    # The lane's relay ended with an error (its trap): said as such (N3). For the queue it counts as not approved, so
    # what depends on it doesn't run, and you are asked as for a task that was not approved.
    $ew = Get-LaneWhy $r.why
    $lane.outcome = "error: ${ew}; branch kept"
    if ($t) { $t.state = 'not approved'; $t.why = "its lane ended with an error: $ew" }
    Write-Host "  lane $($lane.k): $($lane.task) ended with an error: $ew. Its branch $($lane.branch) is kept." -ForegroundColor Yellow
  } else {
    # T-052: "not approved" only after CHANGES_REQUESTED; a lane that ended with no verdict (a failed stage) is unfinished
    if ([string]$r.verdict -eq 'CHANGES_REQUESTED') {
      $lane.outcome = 'not approved: branch kept'
      if ($t) { $t.state = 'not approved' }
      Write-Host "  lane $($lane.k): $($lane.task) was not approved ($($r.verdict) after $($r.rounds) fix round(s)); its branch $($lane.branch) is kept." -ForegroundColor Yellow
    } else {
      $lane.outcome = 'unfinished: branch kept'
      if ($t) { $t.state = 'not approved' }   # (the queue's own word: what depends on it still can't run)
      $po = $(if ($t) { Get-TaskOutcome $t } else { $null })
      Write-Host "  lane $($lane.k): $($lane.task) is unfinished$(if ($po -and $po.why) { " ($($po.why))" }); its branch $($lane.branch) is kept." -ForegroundColor Yellow
    }
  }
  $rm = Remove-LaneWorktree $lane
  if (-not $rm.removed) { $lane.outcome += "; worktree kept: $($rm.why)" }
  if ($t -and $t.state -eq 'not approved') { Ask-LaneNotApproved $t $(if ($state -eq 'error') { 'ended with an error in its lane' } else { '' }) }
}

# The not-approved question, as today's loop asks it (running lanes go on meanwhile). $how: what happened, when it was not
# a verdict ('ended with an error in its lane'); empty = it was not approved.
function Ask-LaneNotApproved($t, [string]$how = '') {
  $waiting = @(Get-Dependants $script:queueList $t.id)
  $left = @($script:queueList | Where-Object { $_.state -eq 'pending' -and $waiting -notcontains $_.id }).Count
  if (-not $left) { return }
  $note = if ($waiting.Count) { " $($waiting -join ', ') depend$(if ($waiting.Count -eq 1) { 's' }) on it and can't run." } else { '' }
  $oc = Get-TaskOutcome $t   # T-052: "unfinished (...)" unless the judge asked for changes
  $said = $(if ($how) { "$($t.id) $how" } else { $oc.said })
  if ($Overnight) {
    Write-Host "  overnight: $said;$note going on with the next task (it's listed in the morning report)." -ForegroundColor DarkYellow
    return
  }
  $script:askNotApproved = [string]$t.id
  Write-Status 'waiting' $null '' '' "$said$(if (-not $how -and $oc.state -ne 'unfinished') { " after $($t.rounds) fix round(s)" }).$note n = go on with the next task, q = stop the queue."
  $a = (Read-Choice "`n$said.$note [n]ext task anyway / [q]uit" 'n' "$($t.id)|not-approved" $said).Trim().ToLower()
  $script:askNotApproved = ''
  if ($a -ne 'n') { $script:queueStopped = "you stopped the queue after $($t.id) $(if ($oc.state -eq 'unfinished') { 'was left unfinished' } else { 'was not approved' })"; foreach ($r in $script:queueList) { if ($r.state -eq 'pending') { $r.state = 'skipped' } } }
}

# A new lane for $t: its prerequisites committed, a worktree, a child relay. $false when it could not start (the task then
# runs in place, alone, later).
function Start-Lane($t, $machine = $null) {
  $used = @($script:laneRecs | Where-Object { $_.state -in @('running', 'merging') } | ForEach-Object { [int]$_.k })
  $k = 1; while ($used -contains $k) { $k++ }
  $lane = $null
  try {
    [void](Save-LanePrereqs ([string]$t.id))
    $lane = New-LaneWorktree ([string]$t.id) $k
    if ($machine) { $lane.machine = [string]$machine.name }   # T-050
    [void]$script:laneRecs.Add($lane)
    Add-LaneTrust $lane   # T-048 B: the agents' folder-trust questions, before the lane's relay starts
    $t.state = 'running'
    $script:queueStarted = @(@($script:queueStarted) + @([string]$t.id) | Where-Object { $_ } | Select-Object -Unique)
    $script:cursorPhase = 'task'
    $script:cursor = @{ phase = 'task'; task = ''; round = 0; k = 0; role = ''; slot = 'main'; done = $true; nBefore = $script:n; judge = $null }
    Start-LaneRelay $lane | Out-Null
    Write-Host "`n##### Lane $k`: $($t.id) $($t.title)   (branch $($lane.branch), $($lane.worktree)$(if ($lane.machine) { ", on machine $($lane.machine)" }))" -ForegroundColor Cyan
    Write-Status 'running' $null "lanes: $((@(Get-LaneRunningIds)) -join ', ')"
    return $true
  } catch {
    Write-Host "  lane $k for $($t.id) could not start: $($_.Exception.Message). It runs in place, alone, later." -ForegroundColor Yellow
    if ($lane) {
      Close-LaneTabs $lane
      [void]$script:laneRecs.Remove($lane)
      $rm = Remove-LaneWorktree $lane
      if ($rm.removed) { [void](Invoke-LaneGit @('branch', '-d', [string]$lane.branch)) }
    }
    $t.state = 'pending'; $t.laneAlone = $true; Move-LaneTaskLast $t
    return $false
  }
}

# After a restart: lanes that were being merged are looked at again (an unfinished merge is aborted first).
function Repair-LaneRecords {
  foreach ($l in @($script:laneRecs | Where-Object { $_.state -eq 'merging' })) {
    if (Test-LaneMergeHead) { [void](Invoke-LaneGit @('merge', '--abort')) }
    $l.state = 'running'
  }
}

# ---------- T-048 B (D-087): folder trust per agent, so a lane never stops at "trust this folder?" ----------
# Claude Code stores the yes at the REPOSITORY root (~/.claude.json projects["C:/repo"].hasTrustDialogAccepted): kept once set,
# it is the entry the user's own yes writes. Codex (~/.codex/config.toml [projects.'<path>']) and the Antigravity CLI
# (~/.gemini/antigravity-cli/settings.json trustedWorkspaces) get the lane's worktree path, removed with the worktree.
# Only the run relay writes these files, only for agents that are installed and not denied for every kind, after a backup
# (usage/agent-config-backups, newest 10 per agent), atomically and checked. A failure is said and never fatal.
# The paths can be injected (tests): $script:agentCfg = @{ claude = ...; codex = ...; agy = ...; backups = ... }.
$script:agentCfg = @{}
$script:laneBackedUp = @{}
$script:laneClaudeSaid = $false
function Get-AgentCfgPath([string]$agent) {
  if ($script:agentCfg -and $script:agentCfg[$agent]) { return [string]$script:agentCfg[$agent] }
  switch ($agent) {
    'claude' { return (Join-Path $HOME '.claude.json') }
    'codex'  { return (Join-Path $HOME '.codex\config.toml') }
    'agy'    { return (Join-Path $HOME '.gemini\antigravity-cli\settings.json') }
  }
  return ''
}
# The agents whose config the relay may touch: installed, and not denied for every kind of task by the project's profile.
function Get-LaneTrustAgents {
  $out = @()
  # (outside the engine, e.g. in a suite that loads these functions alone, there is no Agent-Installed: no agent file is ever touched)
  if (-not (Get-Command Agent-Installed -ErrorAction SilentlyContinue)) { return @() }
  foreach ($pair in @(@('claude', 'claude'), @('codex', 'codex'), @('agy', 'antigravity'))) {
    $cfgName = $pair[0]; $agent = $pair[1]
    try {
      if (-not (Agent-Installed $agent)) { continue }
      if (Get-Command Agent-Denied -ErrorAction SilentlyContinue) {
        $saved = $script:stageTask; $script:stageTask = $null
        try { $d = [string](Agent-Denied $agent) } finally { $script:stageTask = $saved }
        if ($d -and $d -notmatch 'except for') { continue }   # denied for every kind (an "except" still lets a kind through)
      }
      $out += $cfgName
    } catch {}
  }
  return $out
}

# --- reading and writing one config file ---
function Read-AgentCfg([string]$path) {
  if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  $b = [IO.File]::ReadAllBytes($path)
  $bom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
  $skip = $(if ($bom) { 3 } else { 0 })
  return @{ text = (New-Object System.Text.UTF8Encoding($false)).GetString($b, $skip, $b.Length - $skip); bom = $bom }
}
# Whole file written to a temp file beside it, then swapped in; UTF-8, the file's own BOM choice.
function Write-AgentCfg([string]$path, [string]$text, [bool]$bom) {
  $tmp = Join-Path (Split-Path $path -Parent) ('.relay-trust-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp')
  $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($text)
  if ($bom) { $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + @($bytes)) }
  [IO.File]::WriteAllBytes($tmp, $bytes)
  try { [IO.File]::Replace($tmp, $path, [NullString]::Value) } catch { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; throw }
}
# A copy of the file before the run's first write to it: usage/agent-config-backups/<agent>-<stamp>.<ext>; newest 10 kept.
function Backup-AgentCfg([string]$agent, [string]$path) {
  if ($script:laneBackedUp[$agent]) { return }
  $dir = $(if ($script:agentCfg -and $script:agentCfg['backups']) { [string]$script:agentCfg['backups'] } else { Join-Path ([string]$script:usageDir) 'agent-config-backups' })
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $ext = [IO.Path]::GetExtension($path); if (-not $ext) { $ext = '.bak' }
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff'); $dst = Join-Path $dir "$agent-$stamp$ext"; $i = 1
  while (Test-Path -LiteralPath $dst) { $i++; $dst = Join-Path $dir "$agent-$stamp-$i$ext" }
  Copy-Item -LiteralPath $path -Destination $dst -Force
  $script:laneBackedUp[$agent] = $true
  $old = @(Get-ChildItem -LiteralPath $dir -File -Filter "$agent-*" -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -Skip 10)
  foreach ($f in $old) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
}
# Claude rewrites its file from memory and may hold a lock beside it: wait (at most 5 s) for that to go.
function Wait-AgentCfgLock([string]$path) {
  $until = (Get-Date).AddSeconds(5)
  while ((Test-Path -LiteralPath "$path.lock") -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 200 }
}
# One change to a config file. $edit = { param($text, $arg) @{ status = 'changed' | 'same' | 'fail'; text; why } }, $verify = { param($text, $arg) $bool }
# (the changed file must read back as wanted). Returns @{ ok; changed; why }. Retried once; never throws.
function Update-AgentCfg([string]$agent, [string]$path, [scriptblock]$edit, [scriptblock]$verify, $arg = $null) {
  $why = ''
  for ($try = 1; $try -le 2; $try++) {
    try {
      $cfg = Read-AgentCfg $path
      if (-not $cfg) { return @{ ok = $false; changed = $false; why = "no $agent config file" } }
      $r = & $edit $cfg.text $arg
      if ($r.status -eq 'fail') { return @{ ok = $false; changed = $false; why = [string]$r.why } }
      if ($r.status -eq 'same') { return @{ ok = $true; changed = $false; why = '' } }
      Backup-AgentCfg $agent $path
      Wait-AgentCfgLock $path
      Write-AgentCfg $path ([string]$r.text) ([bool]$cfg.bom)
      $back = Read-AgentCfg $path
      if ($back -and (& $verify $back.text $arg)) { return @{ ok = $true; changed = $true; why = '' } }
      $why = 'the file did not read back as expected'
      # we were the last writer: put the old text back (never over somebody else's newer write)
      if ($back -and $back.text -ceq [string]$r.text) { try { Write-AgentCfg $path $cfg.text ([bool]$cfg.bom) } catch {} }
    } catch { $why = $_.Exception.Message }
  }
  return @{ ok = $false; changed = $false; why = $why }
}

# --- JSON, edited as text (so every other byte stays), checked by a real parse after ---
function Get-JsonTokens([string]$text) {
  $list = New-Object System.Collections.ArrayList
  foreach ($m in [regex]::Matches($text, '"(?:[^"\\]|\\.)*"|[\{\}\[\]]')) {
    $c = $m.Value[0]
    $t = $(if ($c -eq '"') { 's' } elseif ($c -eq '{' -or $c -eq '[') { 'o' } else { 'c' })
    [void]$list.Add(@{ t = $t; p = $m.Index; n = $m.Length; m = -1 })
  }
  $stack = New-Object System.Collections.Stack
  for ($i = 0; $i -lt $list.Count; $i++) {
    if ($list[$i].t -eq 'o') { $stack.Push($i) }
    elseif ($list[$i].t -eq 'c') { if (-not $stack.Count) { return $null }; $o = $stack.Pop(); $list[$o].m = $i }
  }
  if ($stack.Count) { return $null }
  return ,@($list.ToArray())
}
function ConvertFrom-JsonLiteral([string]$lit) {
  $s = $lit.Substring(1, $lit.Length - 2)
  if ($s.IndexOf('\') -lt 0) { return $s }
  return [regex]::Replace($s, '\\(u[0-9a-fA-F]{4}|.)', {
    param($m)
    $g = $m.Groups[1].Value
    if ($g.Length -eq 5) { return [string][char][Convert]::ToInt32($g.Substring(1), 16) }
    switch -CaseSensitive ($g) { 'n' { return "`n" } 'r' { return "`r" } 't' { return "`t" } 'b' { return "`b" } 'f' { return "`f" } default { return $g } }
  })
}
function ConvertTo-JsonLiteral([string]$s) {
  $sb = New-Object System.Text.StringBuilder; [void]$sb.Append('"')
  foreach ($ch in $s.ToCharArray()) {
    if ($ch -ceq '"') { [void]$sb.Append('\"') }
    elseif ($ch -ceq '\') { [void]$sb.Append('\\') }
    elseif ([int]$ch -lt 32) { [void]$sb.Append(('\u{0:x4}' -f [int]$ch)) }
    else { [void]$sb.Append($ch) }
  }
  [void]$sb.Append('"'); return $sb.ToString()
}
# The members of the object whose '{' is token $oi: @( @{ name; kp (key start); vp; ve (value start, end exclusive); kind = o|s|x; vi } ), or $null.
function Get-JsonMembers([string]$text, $tok, [int]$oi) {
  $res = @(); $end = [int]$tok[$oi].m; $i = $oi + 1
  $colon = [regex]'\G\s*:\s*'; $scalar = [regex]'\G[^,\}\]\s]+'
  while ($i -lt $end) {
    $k = $tok[$i]
    if ($k.t -ne 's') { return $null }
    $cm = $colon.Match($text, $k.p + $k.n)
    if (-not $cm.Success) { return $null }
    $vp = $k.p + $k.n + $cm.Length
    $name = ConvertFrom-JsonLiteral $text.Substring($k.p, $k.n)
    if ($text[$vp] -eq '"') { $v = $tok[$i + 1]; $res += @{ name = $name; kp = $k.p; vp = $vp; ve = $v.p + $v.n; kind = 's'; vi = $i + 1 }; $i += 2 }
    elseif ($text[$vp] -eq '{' -or $text[$vp] -eq '[') { $v = $tok[$i + 1]; $c = $tok[[int]$v.m]; $res += @{ name = $name; kp = $k.p; vp = $vp; ve = $c.p + 1; kind = 'o'; vi = $i + 1 }; $i = [int]$v.m + 1 }
    else { $sm = $scalar.Match($text, $vp); if (-not $sm.Success) { return $null }; $res += @{ name = $name; kp = $k.p; vp = $vp; ve = $vp + $sm.Length; kind = 'x'; vi = -1 }; $i += 1 }
  }
  return ,$res
}
# The string items of the array whose '[' is token $oi: @( @{ value; p; e } ) (other kinds of item are skipped).
function Get-JsonStringItems([string]$text, $tok, [int]$oi) {
  $res = @(); $end = [int]$tok[$oi].m; $i = $oi + 1
  while ($i -lt $end) {
    $k = $tok[$i]
    if ($k.t -eq 's') { $res += @{ value = (ConvertFrom-JsonLiteral $text.Substring($k.p, $k.n)); p = $k.p; e = $k.p + $k.n }; $i++ }
    elseif ($k.t -eq 'o') { $i = [int]$k.m + 1 }
    else { $i++ }
  }
  return $res   # (callers wrap it in @())
}
# Puts a new first member into the object at token $oi: returns the new text. $member = '"name": value' (one piece).
function Add-JsonFirstMember([string]$text, $tok, [int]$oi, [string]$member, [bool]$hasMembers) {
  $o = $tok[$oi]; $close = $tok[[int]$o.m]
  if ($hasMembers) {
    $ws = ([regex]'\G\s*').Match($text, $o.p + 1).Value
    return $text.Substring(0, $o.p + 1) + $ws + $member + ',' + $text.Substring($o.p + 1)
  }
  $eol = Get-LaneEol $text
  $lineStart = $text.LastIndexOf("`n", $o.p) + 1
  $indent = ([regex]'^\s*').Match($text.Substring($lineStart, $o.p - $lineStart)).Value
  return $text.Substring(0, $o.p + 1) + $eol + $indent + '  ' + $member + $eol + $indent + $text.Substring($close.p)
}
# What to delete to take a member (from its key at $kp to its value's end $ve) or an array item out with its comma: @(from, to).
function Get-JsonRemoveRange([string]$text, [int]$kp, [int]$ve) {
  $ws = $kp; while ($ws -gt 0 -and [char]::IsWhiteSpace($text[$ws - 1])) { $ws-- }
  $cm = ([regex]'\G\s*,').Match($text, $ve)
  if ($cm.Success) { return @($ws, ($ve + $cm.Length)) }
  if ($ws -gt 0 -and $text[$ws - 1] -eq ',') { return @(($ws - 1), $ve) }
  return @($ws, $ve)
}
# What a config file's JSON holds that matters here, read by a real parser: @{ ok; top = names; projects = @(@{ key; trusted }); workspaces = strings }.
function Read-JsonShape([string]$text) {
  try {
    if ($PSVersionTable.PSVersion.Major -ge 7) {
      $doc = [System.Text.Json.JsonDocument]::Parse($text)
      try {
        $top = @(); $proj = @(); $ws = @()
        foreach ($p in $doc.RootElement.EnumerateObject()) {
          $top += $p.Name
          if ($p.Name -ceq 'projects' -and "$($p.Value.ValueKind)" -eq 'Object') {
            foreach ($q in $p.Value.EnumerateObject()) {
              $t = $false
              if ("$($q.Value.ValueKind)" -eq 'Object') { foreach ($r in $q.Value.EnumerateObject()) { if ($r.Name -ceq 'hasTrustDialogAccepted' -and "$($r.Value.ValueKind)" -eq 'True') { $t = $true } } }
              $proj += @{ key = [string]$q.Name; trusted = $t }
            }
          }
          if ($p.Name -ceq 'trustedWorkspaces' -and "$($p.Value.ValueKind)" -eq 'Array') { foreach ($e in $p.Value.EnumerateArray()) { if ("$($e.ValueKind)" -eq 'String') { $ws += $e.GetString() } } }
        }
        return @{ ok = $true; top = $top; projects = $proj; workspaces = $ws }
      } finally { $doc.Dispose() }
    }
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue; $ser.RecursionLimit = 256
    $o = $ser.DeserializeObject($text)
    if ($o -isnot [System.Collections.IDictionary]) { return @{ ok = $false } }
    $top = @(); $proj = @(); $ws = @()
    foreach ($k in @($o.Keys)) {
      $top += [string]$k
      if ($k -ceq 'projects' -and $o[$k] -is [System.Collections.IDictionary]) {
        foreach ($pk in @($o[$k].Keys)) {
          $e = $o[$k][$pk]
          $proj += @{ key = [string]$pk; trusted = [bool]($e -is [System.Collections.IDictionary] -and $e.ContainsKey('hasTrustDialogAccepted') -and $e['hasTrustDialogAccepted'] -eq $true) }
        }
      }
      if ($k -ceq 'trustedWorkspaces' -and $o[$k] -is [System.Collections.IEnumerable] -and $o[$k] -isnot [string]) { foreach ($e in $o[$k]) { if ($e -is [string]) { $ws += $e } } }
    }
    return @{ ok = $true; top = $top; projects = $proj; workspaces = $ws }
  } catch { return @{ ok = $false } }
}
function ConvertTo-ClaudeKey([string]$path) { return (([string]$path).Replace('\', '/').TrimEnd('/')) }
# Is $key (a folder) trusted by an entry for it or for a parent folder? (compared without case, / and \ alike)
function Test-ClaudeTrusted($shape, [string]$key) {
  $want = (ConvertTo-ClaudeKey $key).ToLower()
  foreach ($p in @($shape.projects)) {
    if (-not $p.trusted) { continue }
    $have = (ConvertTo-ClaudeKey ([string]$p.key)).ToLower()
    if ($want -eq $have -or $want.StartsWith($have + '/')) { return $true }
  }
  return $false
}

# --- Claude Code: projects["<key>"].hasTrustDialogAccepted = true (a targeted edit of the text) ---
# status: changed (text), same (already true), fail (why).
function Set-ClaudeTrustText([string]$text, [string]$key) {
  $tok = Get-JsonTokens $text
  if (-not $tok -or $tok.Count -lt 2 -or $tok[0].t -ne 'o' -or $text[$tok[0].p] -ne '{') { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $kl = ConvertTo-JsonLiteral $key
  $top = Get-JsonMembers $text $tok 0
  if ($null -eq $top) { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $proj = @($top | Where-Object { $_.name -ceq 'projects' }) | Select-Object -First 1
  if (-not $proj) {
    $ws = ([regex]'\G\s*').Match($text, $tok[0].p + 1).Value
    $member = '"projects": {' + $ws + '  ' + $kl + ': {' + $ws + '    "hasTrustDialogAccepted": true' + $ws + '  }' + $ws + '}'
    return @{ status = 'changed'; text = (Add-JsonFirstMember $text $tok 0 $member ($top.Count -gt 0)) }
  }
  if ($proj.kind -ne 'o' -or $text[$proj.vp] -ne '{') { return @{ status = 'fail'; why = 'its "projects" is not an object' } }
  $pm = Get-JsonMembers $text $tok $proj.vi
  if ($null -eq $pm) { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $want = ConvertTo-ClaudeKey $key   # (the exact spelling: that is the entry Claude reads)
  $entry = @($pm | Where-Object { (ConvertTo-ClaudeKey $_.name) -ceq $want }) | Select-Object -First 1
  if (-not $entry) {
    $ws = ([regex]'\G\s*').Match($text, $proj.vp + 1).Value
    if (-not $ws) { $ws = (Get-LaneEol $text) + '    ' }
    return @{ status = 'changed'; text = (Add-JsonFirstMember $text $tok $proj.vi ($kl + ': {' + $ws + '  "hasTrustDialogAccepted": true' + $ws + '}') ($pm.Count -gt 0)) }
  }
  if ($entry.kind -ne 'o') { return @{ status = 'fail'; why = "its entry for $key is not an object" } }
  $em = Get-JsonMembers $text $tok $entry.vi
  if ($null -eq $em) { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $has = @($em | Where-Object { $_.name -ceq 'hasTrustDialogAccepted' }) | Select-Object -First 1
  if ($has) {
    if ($text.Substring($has.vp, $has.ve - $has.vp) -ceq 'true') { return @{ status = 'same' } }
    if ($has.kind -ne 'x') { return @{ status = 'fail'; why = 'its hasTrustDialogAccepted is not true or false' } }
    return @{ status = 'changed'; text = $text.Substring(0, $has.vp) + 'true' + $text.Substring($has.ve) }
  }
  return @{ status = 'changed'; text = (Add-JsonFirstMember $text $tok $entry.vi '"hasTrustDialogAccepted": true' ($em.Count -gt 0)) }
}
# Takes a project entry out of ~/.claude.json again (only ever one the relay added for a worktree folder).
function Remove-ClaudeKeyText([string]$text, [string]$key) {
  $tok = Get-JsonTokens $text
  if (-not $tok -or $tok.Count -lt 2) { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $top = Get-JsonMembers $text $tok 0
  $proj = @($top | Where-Object { $_.name -ceq 'projects' -and $_.kind -eq 'o' }) | Select-Object -First 1
  if (-not $proj) { return @{ status = 'same' } }
  $pm = Get-JsonMembers $text $tok $proj.vi
  $want = ConvertTo-ClaudeKey $key   # (the exact spelling: that is the entry Claude reads)
  $entry = @($pm | Where-Object { (ConvertTo-ClaudeKey $_.name) -ceq $want }) | Select-Object -First 1
  if (-not $entry) { return @{ status = 'same' } }
  $rg = Get-JsonRemoveRange $text $entry.kp $entry.ve
  return @{ status = 'changed'; text = $text.Substring(0, $rg[0]) + $text.Substring($rg[1]) }
}

# --- Antigravity CLI: "trustedWorkspaces": [ "<path>", ... ] ---
function Add-AgyWorkspaceText([string]$text, [string]$path) {
  $tok = Get-JsonTokens $text
  if (-not $tok -or $tok.Count -lt 2 -or $tok[0].t -ne 'o' -or $text[$tok[0].p] -ne '{') { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $lit = ConvertTo-JsonLiteral $path
  $top = Get-JsonMembers $text $tok 0
  if ($null -eq $top) { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $tw = @($top | Where-Object { $_.name -ceq 'trustedWorkspaces' }) | Select-Object -First 1
  if (-not $tw) { return @{ status = 'changed'; text = (Add-JsonFirstMember $text $tok 0 ('"trustedWorkspaces": [' + $lit + ']') ($top.Count -gt 0)) } }
  if ($tw.kind -ne 'o' -or $text[$tw.vp] -ne '[') { return @{ status = 'fail'; why = 'its trustedWorkspaces is not a list' } }
  $items = @(Get-JsonStringItems $text $tok $tw.vi)
  $want = ([string]$path).TrimEnd('\', '/').ToLower()
  if (@($items | Where-Object { ([string]$_.value).TrimEnd('\', '/').ToLower() -eq $want }).Count) { return @{ status = 'same' } }
  if (-not $items.Count) { return @{ status = 'changed'; text = $text.Substring(0, $tw.vp + 1) + $lit + $text.Substring($tw.vp + 1) } }
  $last = $items[$items.Count - 1]
  $sep = $(if ($items.Count -ge 2) { $text.Substring($items[$items.Count - 2].e, $last.p - $items[$items.Count - 2].e) } else { ',' + $text.Substring($tw.vp + 1, $last.p - ($tw.vp + 1)) })
  return @{ status = 'changed'; text = $text.Substring(0, $last.e) + $sep + $lit + $text.Substring($last.e) }
}
function Remove-AgyWorkspaceText([string]$text, [string]$path) {
  $tok = Get-JsonTokens $text
  if (-not $tok -or $tok.Count -lt 2) { return @{ status = 'fail'; why = 'its JSON could not be read' } }
  $top = Get-JsonMembers $text $tok 0
  $tw = @($top | Where-Object { $_.name -ceq 'trustedWorkspaces' -and $_.kind -eq 'o' }) | Select-Object -First 1
  if (-not $tw) { return @{ status = 'same' } }
  $items = @(Get-JsonStringItems $text $tok $tw.vi)
  $hit = @($items | Where-Object { [string]$_.value -ceq $path }) | Select-Object -First 1
  if (-not $hit) { return @{ status = 'same' } }
  $rg = Get-JsonRemoveRange $text $hit.p $hit.e
  return @{ status = 'changed'; text = $text.Substring(0, $rg[0]) + $text.Substring($rg[1]) }
}

# --- Codex: [projects.'<path>'] / trust_level = "trusted" (appended; removed only as the exact text we wrote) ---
function Get-CodexTrustBlock([string]$path, [string]$eol = "`n") {
  return ("[projects.'" + $path.TrimEnd('\') + "']" + $eol + 'trust_level = "trusted"')
}
function Test-CodexTrustedText([string]$text, [string]$path) {
  $want = $path.TrimEnd('\').ToLower()
  foreach ($m in [regex]::Matches($text, "(?m)^\[projects\.'([^']+)'\]\s*\r?\ntrust_level\s*=\s*`"trusted`"")) {
    if ($m.Groups[1].Value.TrimEnd('\').ToLower() -eq $want) { return $true }
  }
  return $false
}

# --- adding and releasing a lane's entries ---
# Called by Start-Lane for the new worktree, before its relay starts. Records the entries it ADDED on the lane (lane.trust) so
# Remove-LaneTrust takes out exactly those. Says what it did; never throws.
function Add-LaneTrust($lane) {
  $lane.trust = @()
  $wt = [string]$lane.worktree
  foreach ($agent in @(Get-LaneTrustAgents)) {
    try {
      $path = Get-AgentCfgPath $agent
      if ($agent -eq 'claude') {
        $root = ''
        try { $root = ConvertTo-ClaudeKey (Get-LaneGitOut (Invoke-LaneGit @('rev-parse', '--show-toplevel'))) } catch {}
        if (-not $root) { continue }
        $cfg = Read-AgentCfg $path
        if (-not $cfg) { continue }   # (Claude Code never ran here: nothing to edit)
        $shape = Read-JsonShape $cfg.text
        if (-not $shape.ok) { Write-Host "  claude may ask its trust question in lane $($lane.k) (its settings file could not be read)." -ForegroundColor Yellow; continue }
        if (Test-ClaudeTrusted $shape $root) { continue }
        $edit = { param($t, $a) Set-ClaudeTrustText $t $a.key }
        $verify = { param($t, $a) $s = Read-JsonShape $t; [bool]($s.ok -and (Test-ClaudeTrusted $s $a.key)) }
        $res = Update-AgentCfg 'claude' $path $edit $verify @{ key = $root }
        if ($res.ok -and $res.changed) {
          if (-not $script:laneClaudeSaid) { $script:laneClaudeSaid = $true; Write-Host "  marked $root trusted in Claude Code, so its lanes don't stop at the trust question." -ForegroundColor DarkGray }
        } elseif (-not $res.ok) { Write-Host "  claude may ask its trust question in lane $($lane.k) ($($res.why))." -ForegroundColor Yellow }
      }
      elseif ($agent -eq 'codex') {
        if ($wt.Contains("'")) { Write-Host "  codex may ask its trust question in lane $($lane.k) (its folder name holds a quote)." -ForegroundColor Yellow; continue }
        $cfg = Read-AgentCfg $path
        if (-not $cfg) { Write-Host "  codex may ask its trust question in lane $($lane.k) (no Codex config file yet)." -ForegroundColor DarkYellow; continue }
        if (Test-CodexTrustedText $cfg.text $wt) { continue }
        $eol = Get-LaneEol $cfg.text
        # exactly what is appended (a missing last line end first), so the removal gives the file back byte for byte
        $block = $(if ($cfg.text.Length -and -not $cfg.text.EndsWith("`n")) { $eol } else { '' }) + $eol + (Get-CodexTrustBlock $wt $eol) + $eol
        $edit = { param($t, $a) @{ status = 'changed'; text = ($t + $a.block) } }
        $verify = { param($t, $a) [bool]$t.EndsWith($a.block) }
        $res = Update-AgentCfg 'codex' $path $edit $verify @{ block = $block }
        if ($res.ok -and $res.changed) { $lane.trust = @($lane.trust) + @([ordered]@{ agent = 'codex'; file = $path; key = $wt; block = $block }) }
        elseif (-not $res.ok) { Write-Host "  codex may ask its trust question in lane $($lane.k) ($($res.why))." -ForegroundColor Yellow }
      }
      elseif ($agent -eq 'agy') {
        $cfg = Read-AgentCfg $path
        if (-not $cfg) { continue }
        $edit = { param($t, $a) Add-AgyWorkspaceText $t $a.key }
        $verify = { param($t, $a) $s = Read-JsonShape $t; [bool]($s.ok -and (@($s.workspaces) -ccontains $a.key)) }
        $res = Update-AgentCfg 'agy' $path $edit $verify @{ key = $wt }
        if ($res.ok -and $res.changed) { $lane.trust = @($lane.trust) + @([ordered]@{ agent = 'agy'; file = $path; key = $wt }) }
        elseif (-not $res.ok) { Write-Host "  antigravity may ask its trust question in lane $($lane.k) ($($res.why))." -ForegroundColor Yellow }
      }
    } catch { Write-Host "  $agent may ask its trust question in lane $($lane.k) ($($_.Exception.Message))." -ForegroundColor Yellow }
  }
}
# After the worktree is gone: exactly the entries the relay added for it come out (nothing else is ever touched). An entry that
# could not be taken out stays on the lane record (said).
function Remove-LaneTrust($lane) {
  $left = @()
  foreach ($e in @($lane.trust)) {
    if (-not $e) { continue }
    $agent = [string]$e.agent; $path = [string]$e.file; $key = [string]$e.key; $block = [string]$e.block
    try {
      $res = $null
      if ($agent -eq 'codex') {
        $edit = { param($t, $a) $i = $t.LastIndexOf($a.block); if ($i -lt 0) { return @{ status = 'same' } }; return @{ status = 'changed'; text = $t.Remove($i, $a.block.Length) } }
        $res = Update-AgentCfg 'codex' $path $edit { param($t, $a) $true } @{ block = $block }
        $now = Read-AgentCfg $path
        if ($res.ok -and -not $res.changed -and $now -and (Test-CodexTrustedText $now.text $key)) {
          Write-Host "  codex: its trust entry for $key was changed by Codex itself, so it stays in $path." -ForegroundColor DarkYellow; $left += $e
        }
      } elseif ($agent -eq 'agy') {
        $edit = { param($t, $a) Remove-AgyWorkspaceText $t $a.key }
        $verify = { param($t, $a) $s = Read-JsonShape $t; [bool]($s.ok -and (@($s.workspaces) -cnotcontains $a.key)) }
        $res = Update-AgentCfg 'agy' $path $edit $verify @{ key = $key }
      } elseif ($agent -eq 'claude') {
        $edit = { param($t, $a) Remove-ClaudeKeyText $t $a.key }
        $verify = { param($t, $a) $s = Read-JsonShape $t; $k = $a.key; [bool]($s.ok -and -not @($s.projects | Where-Object { $_.key -ceq $k }).Count) }
        $res = Update-AgentCfg 'claude' $path $edit $verify @{ key = $key }
      }
      if ($res -and -not $res.ok) { Write-Host "  ${agent}: its trust entry for $key could not be removed ($($res.why)); it stays in $path." -ForegroundColor Yellow; $left += $e }
    } catch { Write-Host "  ${agent}: its trust entry for $key could not be removed ($($_.Exception.Message))." -ForegroundColor Yellow; $left += $e }
  }
  $lane.trust = @($left)
}
function Get-LaneTrustNote($lane) {
  $ag = @(@($lane.trust) | Where-Object { $_ } | ForEach-Object { [string]$_.agent } | Select-Object -Unique)
  if (-not $ag.Count) { return '' }
  return "folder trust for $($ag -join ', ') stays"
}
