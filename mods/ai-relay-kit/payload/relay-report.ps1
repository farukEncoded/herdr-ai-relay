# relay-report.ps1 - run reports (T-035, D-045, D-063): .ai/reports/<date>-<team>.md (outcome first) and one
# .ai/reports/runs.jsonl line per run and team. Dot-sourced by ai-relay.ps1 right after relay-queue.ps1 (it uses its
# Limit-Text); also by tests/. New-RunReports is pure: data in, text out. Save-RunReports writes the files. What the
# run did is collected, and the files are committed, by Complete-RunReport in ai-relay.ps1.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

# One line of a report: whatever agents wrote (Blocked: texts, errors, titles) is collapsed and cut, so it can't add
# headings or sections. $hide: the run's texts looked like they hold a secret, so none of them are quoted.
function Format-ReportText([string]$text, [int]$max = 300, [bool]$hide = $false) {
  if ($hide -and ([string]$text).Trim()) { return '(withheld: a text of this run looks like a secret; see the task files)' }
  return (Limit-Text $text $max)
}

# A task file's title without its id and status: "# T-010 Static assets - status: planned" -> "Static assets".
function Get-ReportTitle([string]$text, [string]$id) {
  $line = @([string]$text -split "`r?`n" | Where-Object { $_ -match '^\s*#' }) | Select-Object -First 1
  $t = ([string]$line) -replace '^\s*#+\s*', ''
  $t = $t -replace '\s*[^\w\s]+\s*status\s*:.*$', ''
  if ($id) { $t = $t -replace "^$([regex]::Escape($id))\b\W*", '' }
  return $t.Trim()
}

# T-052 (D-099): the kind of one stage entry: its own `kind` (plan | build | check | judge), else the legacy role names;
# '' for the refiner and any role with no kind (those don't count for progress).
function Get-StageKind($h) {
  $k = [string]$h.kind
  if ($k) { return $k }
  switch (([string]$h.role).Trim().ToLower()) { 'planner' { return 'plan' } 'executor' { return 'build' } 'tester' { return 'check' } 'reviewer' { return 'judge' } }
  return ''
}

# T-052 (D-099): how far one task got, in words, from its stage entries (a build skipped as 'not needed' = already built,
# round 0 only): the furthest step finished in its latest round, then what stopped it. Pure.
#   "built, not tested; the run stopped during stage 61 (tester)"
#   "fix round 1: built, not tested (last verdict CHANGES_REQUESTED); stage 64 (executor) did not finish"
# $verdict: the task's last verdict; $why: the queue entry's own reason (kept at the end); $noCheck: the task's team has no
# check kind (then a finished build reads "built, not reviewed"); $ended: the run ended during the task.
function Get-TaskProgress($stages, [string]$verdict = '', [string]$why = '', [bool]$noCheck = $false, [bool]$ended = $true) {
  $rank = @{ plan = 1; build = 2; check = 3; judge = 4 }
  $all = @($stages | Where-Object { $_ } | Sort-Object { [int]$_.n })
  $kinded = @($all | Where-Object { $rank[(Get-StageKind $_)] })
  $r = 0
  foreach ($h in $kinded) { if ([int]$h.round -gt $r) { $r = [int]$h.round } }
  $best = 0
  foreach ($h in $kinded) {
    if ([int]$h.round -ne $r -or ($h.state -ne 'done' -and $h.state -ne 'not needed')) { continue }
    $v = [int]$rank[(Get-StageKind $h)]
    if ($v -gt $best) { $best = $v }
  }
  $phrase = switch ($best) {
    4 { if ($verdict -eq 'CHANGES_REQUESTED') { 'reviewed, changes requested' } elseif ($verdict -eq 'APPROVED') { 'reviewed, approved' } else { 'reviewed, no verdict' } }
    3 { 'tested, not reviewed' }
    2 { if ($noCheck) { 'built, not reviewed' } else { 'built, not tested' } }
    1 { 'planned, not built' }
    default { 'nothing finished yet' }
  }
  if ($r -ge 1) { $phrase = "fix round ${r}: $phrase$(if ($verdict) { " (last verdict $verdict)" })" }
  # What stopped it: the task's last stage that is not done (a 'not needed' one is no stage that ran).
  $open = @($all | Where-Object { $_.state -ne 'done' -and $_.state -ne 'not needed' }) | Select-Object -Last 1
  $cause = ''
  if ($open) {
    $who = "stage $($open.n)$(if ($open.role) { " ($($open.role))" })"
    if ($open.cause -eq 'memory') { $cause = "$who ran out of memory" }
    elseif ($open.state -eq 'running') { $cause = "the run stopped during $who" }
    else { $cause = "$who did not finish" }
  } elseif ($ended) { $cause = 'the run ended before its next stage' }
  $text = $phrase
  if ($cause) { $text += "; $cause" }
  $w = ([string]$why).Trim()
  if ($w -and $text -notlike "*$w*") { $text += "; $w" }
  return $text
}

# What one task counts as: done | needsYou | unfinished | notApproved | notStarted, with the why of everything but done.
# T-052 (D-099): "not approved" only after the judge asked for changes (CHANGES_REQUESTED); a task that simply did not
# get through (a STOP, a stage that failed, no verdict) is "unfinished" and says how far it got.
# $t: @{ state (a queue entry's state; 'single' for a run without a queue); needsYou; why; verdict; rounds; awaiting
# (this task waits for the judge's approval); unfinished (the run ended during it); stages (its stage entries; 'not needed'
# ones are ignored except for progress); progressStages (the same with the 'not needed' ones, for progress); progress
# (a lane's own words, for a task with no stages here); noCheck }.
function Get-ReportTaskState($t) {
  $progSrc = @($(if ($null -ne $t.progressStages) { $t.progressStages } else { $t.stages }) | Where-Object { $_ })
  $stages = @($t.stages | Where-Object { $_ -and $_.state -ne 'not needed' })
  $verdict = [string]$t.verdict
  if ($t.needsYou) { return @{ state = 'needsYou'; why = [string]$t.why } }
  if ($t.awaiting) { return @{ state = 'needsYou'; why = 'awaits approval: the run ended while it was paused for it' } }
  $rounds = "after $([int]$t.rounds) fix round(s)"
  # T-051: a stage that ended without its marker for lack of memory is named, not just "did not finish".
  $memStage = @($stages | Where-Object { $_.cause -eq 'memory' -and $_.state -ne 'done' }) | Select-Object -First 1
  $memNote = $(if ($memStage) { "; stage $($memStage.n) ran out of memory" } else { '' })
  $progress = { param([string]$own) Get-TaskProgress $progSrc $verdict $own ([bool]$t.noCheck) }
  switch ([string]$t.state) {
    'done' { return @{ state = 'done'; why = '' } }
    'pending' { return @{ state = 'notStarted'; why = $(if ($t.why) { [string]$t.why } else { 'the run ended first' }) } }
    'skipped' { return @{ state = 'notStarted'; why = 'skipped: you stopped the queue' } }
    'blocked' { return @{ state = 'notStarted'; why = [string]$t.why } }
    'not started (time)' { return @{ state = 'notStarted'; why = 'the overnight time was up' } }
  }
  # 'not approved' (the queue says so), 'running' (the run ended during it) and 'single' (a run without a queue).
  if (-not $progSrc.Count) {
    # A lane's task has no stages in this relay: the lane told how far it got (relay-lanes.ps1 Write-LaneResult).
    if ([string]$t.state -eq 'not approved' -and $verdict -eq 'CHANGES_REQUESTED') { return @{ state = 'notApproved'; why = "$verdict $rounds" } }
    $own = @([string]$t.progress, [string]$t.why | Where-Object { $_ }) -join '; '
    if ([string]$t.progress -or ($t.lane -and ([string]$t.state -eq 'running' -or [string]$t.state -eq 'not approved'))) {
      return @{ state = 'unfinished'; why = $(if ($own) { $own } else { 'its lane ended during it' }) }
    }
    if ([string]$t.state -eq 'not approved') {
      if ($verdict -eq 'CHANGES_REQUESTED') { return @{ state = 'notApproved'; why = "$verdict $rounds" } }
      return @{ state = 'unfinished'; why = 'the run ended during it' }
    }
    return @{ state = 'notStarted'; why = 'the run ended first' }
  }
  $second = @($stages | Where-Object { $_.secondOpinion -and $_.state -ne 'done' })
  if ($second.Count) { return @{ state = 'unfinished'; why = 'approved, second opinion not finished' } }
  if ($verdict -eq 'APPROVED' -and [string]$t.state -ne 'not approved') { return @{ state = 'done'; why = '' } }
  if ($t.unfinished) { return @{ state = 'unfinished'; why = (& $progress ([string]$t.why)) } }
  if ($verdict -eq 'CHANGES_REQUESTED') { return @{ state = 'notApproved'; why = "$verdict $rounds$memNote" } }
  if ($verdict -eq 'APPROVED') { return @{ state = 'notApproved'; why = "APPROVED $rounds$memNote" } }   # (kept: a 'not approved' queue entry that says approved)
  if ([string]$t.state -eq 'not approved' -or @($stages | Where-Object { $_.state -ne 'done' }).Count) {
    return @{ state = 'unfinished'; why = (& $progress ([string]$t.why)) }   # a stage failed, or the judge wrote no verdict
  }
  return @{ state = 'done'; why = '' }   # no judge in this run's stages: all of them ran
}

# T-052 (D-099): one task's state from the run's stage entries: its own stages (the entry's `task`; a run without a queue owns
# them all), with the ones skipped as 'not needed' kept for progress only. $t: the report's task (see Get-ReportTaskState).
# The report, the console summary and 'relay resume' all read states through this one function.
function Get-ReportTaskStateFor($t, $allStages, [bool]$single) {
  $ownAll = @($allStages | Where-Object { $_ -and ($single -or ($t.id -and $_.task -eq $t.id)) })
  $own = @($ownAll | Where-Object { $_.state -ne 'not needed' })
  return (Get-ReportTaskState @{ state = $t.state; needsYou = $t.needsYou; why = $t.why; verdict = $t.verdict; rounds = $t.rounds
                                 awaiting = $t.awaiting; unfinished = $t.unfinished; stages = $own; progressStages = $ownAll
                                 progress = $t.progress; lane = $t.lane; noCheck = $t.noCheck })
}

# T-052 (D-099): what is left to carry on, in queue order. $rows: @{ id; state } per task, the state being
# Get-ReportTaskState's (done | needsYou | unfinished | notApproved | notStarted). `remaining`: the ids that are unfinished,
# not approved or not started; `waiting`: the ids that need you first (listed apart); a task with no id counts for nothing
# (a run without a task file). Each id once, the first place it has. Pure.
function Get-CarryOn($rows) {
  $remaining = @(); $waiting = @(); $seen = @{}
  foreach ($r in @($rows | Where-Object { $_ })) {
    $id = ([string]$r.id).Trim()
    if (-not $id -or $seen.ContainsKey($id)) { continue }
    $seen[$id] = $true
    $st = [string]$r.state
    if ($st -eq 'needsYou') { $waiting += $id }
    elseif ($st -in @('unfinished', 'notApproved', 'notStarted')) { $remaining += $id }
  }
  return @{ remaining = @($remaining); waiting = @($waiting) }
}

# The "Carry on" lines (no bullets) for a run that left tasks: the report and the console say the same. $resumeCommand is
# 'relay resume' in the committed report (no path in it) and 'relay resume -Folder "<full path>"' on the console.
# The -Tasks list is in double quotes (cmd keeps single quotes literally).
function Format-CarryOn([string[]]$remaining, [string[]]$waiting, [string]$resumeCommand = 'relay resume') {
  $L = @()
  $rem = @($remaining | Where-Object { $_ })
  if (-not $rem.Count) { return $L }
  $L += "in this project's folder: ``$resumeCommand`` (this run's options again; the tasks still left, in queue order: $($rem -join ', '); a task in 'testing' skips its build)"
  $L += "or add ``-Tasks `"$($rem -join ',')`"`` to a run you start yourself"
  $wait = @($waiting | Where-Object { $_ })
  if ($wait.Count) { $L += "after you act: $($wait -join ', ') (needs you)" }
  return $L
}

# Plan use of the agents that ran, at the run's start and end ($a, $b: Get-PlanUsage's shape). Lines, or nothing.
function Format-ReportPlanUse($a, $b, [string[]]$agents) {
  $num = { param($w) if ($w -and -not $w.disabled -and $null -ne $w.used) { "$([int][math]::Round([double]$w.used))%" } else { '' } }
  $L = @()
  foreach ($agent in @($agents | Where-Object { $_ -in @('claude', 'codex', 'antigravity') } | Sort-Object -Unique)) {
    $groups = if ($agent -eq 'antigravity') { @('gemini', 'other') } else { @('') }
    foreach ($g in $groups) {
      $x = if ($a) { $a.$agent } else { $null }; $y = if ($b) { $b.$agent } else { $null }
      if ($g) { $x = if ($x) { $x.$g } else { $null }; $y = if ($y) { $y.$g } else { $null } }
      $parts = @()
      foreach ($w in @(@('5h', 'fiveHour'), @('week', 'week'))) {
        $from = & $num $(if ($x) { $x.($w[1]) } else { $null }); $to = & $num $(if ($y) { $y.($w[1]) } else { $null })
        if ($from -or $to) { $parts += "$($w[0]) $(if ($from) { $from } else { '?' }) -> $(if ($to) { $to } else { '?' })" }
      }
      if ($parts.Count) { $L += "$agent$(if ($g) { " ($g)" }) $($parts -join ', ')" }
    }
  }
  return $L
}

# $run: @{ project; goal; runTeam; judge; start; end (datetimes); stopped; error ('' = neither); hide;
#   tasks  = @{ id; title; team; file (relative, '' = none); state; needsYou; why; verdict; rounds; awaiting; unfinished }
#   stages = the run's history entries (task '' = no task file, e.g. the queue's planning stage)
#   single = a run without a queue: its one task owns every stage
#   planStart; planEnd; uncommitted (new since the run started); uncommittedBefore (count); branch; base; head; commits;
#   nightReport (relative path or '') }
# Returns one @{ team; file (relative .md); header; block; json (ordered) } per team that had a task in the run (or the
# run's team when there is none).
function New-RunReports($run, [switch]$NoCut) {
  $hide = [bool]$run.hide
  $titleLimit = 80; $noteLimit = 200; $reasonLimit = 300
  if ($NoCut) { $titleLimit = $noteLimit = $reasonLimit = [int]::MaxValue }
  $stages = @($run.stages | Where-Object { $_ -and $_.state -ne 'not needed' })
  $allStages = @($run.stages | Where-Object { $_ })   # T-052 (R1): with the builds skipped as 'not needed': progress only
  $tasks = @($run.tasks | Where-Object { $_ })
  $runTeam = [string]$run.runTeam
  $teamOf = { param($x) if ($x.team) { [string]$x.team } else { $runTeam } }
  $teams = @()
  foreach ($t in $tasks) { $n = & $teamOf $t; if ($teams -notcontains $n) { $teams += $n } }
  if (-not $teams.Count) { $teams = @($runTeam) }
  $date = $run.end.ToString('yyyy-MM-dd')
  $goal = Format-ReportText ([string]$run.goal) $titleLimit $hide
  $errorText = Format-ReportText ([string]$run.error) $reasonLimit $hide
  $stoppedText = Format-ReportText ([string]$run.stopped) $noteLimit $hide
  $firstReport = $true
  foreach ($teamName in $teams) {
    $mine = @($tasks | Where-Object { (& $teamOf $_) -eq $teamName })
    # A stage of a team with no task here (the queue's planning stage) is counted once, in the first report.
    $mineStages = @($stages | Where-Object { $n = & $teamOf $_; $n -eq $teamName -or ($firstReport -and $teams -notcontains $n) })
    $isFirst = $firstReport; $firstReport = $false
    $counts = [ordered]@{ done = 0; needsYou = 0; unfinished = 0; notApproved = 0; notStarted = 0 }   # (all keys first: the order is the Outcome line's)
    $need = @(); $done = @(); $risks = @(); $doneIds = @(); $unfinishedTasks = @(); $rows = @()
    foreach ($t in $mine) {
      $s = Get-ReportTaskStateFor $t $allStages ([bool]$run.single)
      $counts[$s.state]++
      $rows += @{ id = [string]$t.id; state = [string]$s.state }
      $id = if ($t.id) { [string]$t.id } else { '(no task file)' }
      $title = Format-ReportText ([string]$t.title) $titleLimit $hide
      $why = Format-ReportText $s.why $reasonLimit $hide
      switch ($s.state) {
        'done' { $done += "- $id $title - $(if ($t.verdict) { $t.verdict } else { 'done' }), $([int]$t.rounds) fix round(s)"; if ($t.id) { $doneIds += [string]$t.id } }
        'needsYou' { $need += [ordered]@{ task = [string]$t.id; why = $why } }
        'unfinished' { $risks += "- $id unfinished: $why"; $unfinishedTasks += [ordered]@{ task = [string]$t.id; why = $why } }
        'notApproved' { $risks += "- $id not approved: $why" }
        'notStarted' { $risks += "- $id not started: $why" }
      }
    }
    if ($run.error) { $need += [ordered]@{ task = ''; why = "error: $errorText" } }

    foreach ($h in $mineStages) {
      $who = "stage $($h.n) $($h.role)$(if ($h.task) { " ($($h.task))" })$(if ([string]$h.machine) { " on machine $($h.machine)" })"
      if ($h.qualityNote) { $risks += "- ${who}: $(Format-ReportText ([string]$h.qualityNote) $noteLimit $hide)" }
      if ($h.outsideChain) { $risks += "- $who ran on $($h.agent), outside its task's chain" }
      if ($h.cause -eq 'memory' -and $h.state -ne 'done') { $risks += "- $who failed: $(Format-ReportText ([string]$h.causeText) $noteLimit $hide)$(if ($h.wip) { " (its work is committed as $($h.wip))" })" }   # T-051
      elseif ($h.state -ne 'done') { $risks += "- $who did not finish$(if ($h.wip) { " (its work is committed as $($h.wip))" })" }
      if ($h.memoryLow) { $risks += "- ${who}: $(Format-ReportText ([string]$h.memoryLow) $noteLimit $hide)" }
      # T-064: one line for a stage that stopped on temporary API errors.
      if ($h.transient -and ([int]$h.transient.total -gt 0 -or $h.transient.gaveUp)) {
        $risks += "- ${who}: stopped on a temporary error; the relay sent a retry $([int]$h.transient.total) time(s)$(if ($h.transient.gaveUp) { ' and gave up' })"
      }
    }
    $dirty = @($run.uncommitted | Where-Object { $_ })
    if ($dirty.Count) {
      $list = (@($dirty | Select-Object -First 5) -join ', ') + $(if ($dirty.Count -gt 5) { " (+$($dirty.Count - 5) more)" })
      $older = if ([int]$run.uncommittedBefore) { "; $([int]$run.uncommittedBefore) more were uncommitted before the run" } else { '' }
      $risks += "- uncommitted changes left: $($dirty.Count) file(s): $list$older"
    }

    $minutes = 0.0; $models = [ordered]@{}; $orCost = 0.0; $orStages = 0; $orKnown = 0
    foreach ($h in $mineStages) {
      $m = [double]$h.minutes
      if ($h.state -eq 'running' -and $h.started) { try { $m = ($run.end - [datetime]::Parse($h.started)).TotalMinutes } catch {} }
      $minutes += $m
      $key = "$($h.agent) $(if ($h.model) { $h.model } else { 'default' })"
      $models[$key] = 1 + [int]$models[$key]
      if ($h.agent -eq 'opencode' -and -not $h.free) {
        $orStages++
        if ($h.usage -and $null -ne $h.usage.cost) { $orKnown++; $orCost += [double]$h.usage.cost }
      }
    }
    $minutes = [math]::Round([math]::Max(0.0, $minutes), 1)
    $cost = @()
    if ($mineStages.Count) {
      $cost += "- $($mineStages.Count) stage(s), $([int][math]::Round($minutes)) min"
      $cost += "- models: $((@($models.Keys) | ForEach-Object { "$_ x$($models[$_])" }) -join ', ')"
      # T-050: a Machine line only when some stage ran on another machine
      $onMachine = @($mineStages | Where-Object { [string]$_.machine })
      if ($onMachine.Count) {
        $by = [ordered]@{}
        foreach ($h in $mineStages) { $k = $(if ([string]$h.machine) { [string]$h.machine } else { 'this PC' }); $by[$k] = 1 + [int]$by[$k] }
        $cost += "- machine: $((@($by.Keys) | ForEach-Object { "$_ x$($by[$_])" }) -join ', ')"
      }
      $use = @(Format-ReportPlanUse $run.planStart $run.planEnd @($mineStages | ForEach-Object { [string]$_.agent }))
      $cost += "- plan use (start -> end): $(if ($use.Count) { $use -join '; ' } else { 'unknown' })"
      if ($orStages) {
        $money = if ($orKnown) { '$' + $orCost.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture) } else { 'unknown' }
        $cost += "- OpenRouter: $money$(if ($orKnown -and $orKnown -lt $orStages) { " ($($orStages - $orKnown) stage(s) unknown)" })"
      }
    }

    $links = @()
    $files = @($mine | ForEach-Object { [string]$_.file } | Where-Object { $_ } | Select-Object -Unique)
    if ($files.Count) { $links += "- task files: $($files -join ', ')" }
    if ($run.branch) {
      $range = if ($run.base -and $run.head -and $run.base -ne $run.head) { ", commits $($run.base)..$($run.head)$(if ($run.commits) { " ($($run.commits))" })" }
               else { ', no new commits' }
      $links += "- branch: $($run.branch)$range"
    }
    if ($run.nightReport) { $links += "- overnight report: $($run.nightReport)" }

    $outcome = "**Outcome:** $($counts.done) done, $($counts.needsYou) need you, $($counts.unfinished) unfinished, $($counts.notApproved) not approved, $($counts.notStarted) not started"
    if ($run.error) { $outcome += "; error: $errorText" }
    elseif ($run.stopped) { $outcome += "; stopped: $stoppedText" }
    $needLines = @($need | ForEach-Object { if ($_.task) { "- $($_.task): $($_.why)" } else { "- $($_.why)" } })
    $L = @("## Run $($run.start.ToString('HH:mm'))-$($run.end.ToString('HH:mm')) $goal".TrimEnd(), '', $outcome)
    foreach ($sec in @(@('Needs you', $needLines), @('Done', $done), @('Risks', $risks), @('Cost', $cost), @('Links', $links))) {
      $body = @($sec[1] | Where-Object { $_ })
      $L += @('', "### $($sec[0])") + $(if ($body.Count) { $body } else { 'none' })
    }
    # T-052: what is left, in queue order, and how to carry on (only said when something is left). No path in it: the
    # report is committed; the console summary adds the folder.
    $carry = Get-CarryOn $rows
    if (@($carry.remaining).Count) { $L += @('', '### Carry on') + @(Format-CarryOn $carry.remaining $carry.waiting 'relay resume' | ForEach-Object { "- $_" }) }
    # T-045: the relay came back after a reboot or core restart (only said when it did).
    $resumes = @($run.resumes | Where-Object { $_ })
    if ($hide) {
      $resumes = @($resumes | ForEach-Object {
        [ordered]@{ at = $_.at; downMin = $_.downMin; stage = $_.stage
                    how = (Format-ReportText $_.how $reasonLimit $true); text = (Format-ReportText $_.text $reasonLimit $true) }
      })
    }
    if ($resumes.Count) { $L += @('', '### Restarts') + @($resumes | ForEach-Object { "- $($_.text)" }) }
    # T-047: parallel lanes (only said when the run had some): which task ran in which lane, and how each ended.
    $laneRows = @($run.lanes | Where-Object { $_ })
    if ($laneRows.Count) { $L += @('', '### Lanes') + @($laneRows | ForEach-Object { Format-ReportText ([string]$_) $reasonLimit $hide }) }
    # T-051: the run ended with a stage's agent still running (an error, Ctrl+C or 'q' never kill one): said once, in the
    # first team's block (the list is the run's); 'relay cleanup' ends it.
    $still = @(); if ($isFirst) { $still = @($run.stillWorking | Where-Object { $_ }) }
    if ($still.Count) {
      $stillText = @($still | ForEach-Object { Format-ReportText ([string]$_) $reasonLimit $hide })
      $L += @('', '### Still running') + @($stillText | ForEach-Object { "- $_" })
      if ($hide) { $still = $stillText }
    }
    $safe = ($teamName -replace '[^A-Za-z0-9._-]', '-')
    if (-not $safe) { $safe = 'team' }
    $file = ".ai/reports/$date-$safe.md"
    $json = [ordered]@{ date = $date; start = $run.start.ToString('yyyy-MM-ddTHH:mm:sszzz'); end = $run.end.ToString('yyyy-MM-ddTHH:mm:sszzz')
                        project = [string]$run.project; team = $teamName; goal = $goal; counts = $counts; needsYou = @($need)
                        risks = @($risks).Count; minutes = $minutes; branch = [string]$run.branch; report = $file; done = @($doneIds)
                        unfinishedTasks = @($unfinishedTasks); remaining = @($carry.remaining) }
    if ($resumes.Count) { $json.resumes = $resumes }
    if ($still.Count) { $json.stillRunning = $still }
    @{ team = $teamName; file = $file; header = "# $teamName reports, $date ($($run.project))"; block = ($L -join "`n"); json = $json }
  }
}

# Appends each report's block to its day file (newest last; the header only once) and its line to runs.jsonl.
# Returns the relative paths written. UTF-8 without BOM, LF.
function Save-RunReports([string]$folder, $reports) {
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $dir = Join-Path $folder '.ai\reports'
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $written = @()
  $jsonl = Join-Path $dir 'runs.jsonl'
  foreach ($r in @($reports | Where-Object { $_ })) {
    $path = Join-Path $folder ($r.file -replace '/', '\')
    $old = ''
    if (Test-Path -LiteralPath $path) { $old = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8).Replace("`r`n", "`n").TrimEnd() }
    $text = if ($old) { "$old`n`n---`n`n$($r.block)`n" } else { "$($r.header)`n`n$($r.block)`n" }
    [IO.File]::WriteAllText($path, $text, $utf8)
    $written += $r.file
    $line = ConvertTo-Json -InputObject $r.json -Compress -Depth 5
    $had = ''
    if (Test-Path -LiteralPath $jsonl) { $had = [IO.File]::ReadAllText($jsonl, [Text.Encoding]::UTF8) }
    $lead = if ($had -and -not $had.EndsWith("`n")) { "`n" } else { '' }
    [IO.File]::AppendAllText($jsonl, "$lead$line`n", $utf8)
  }
  if ($written.Count) { $written += '.ai/reports/runs.jsonl' }
  return @($written | Select-Object -Unique)
}
