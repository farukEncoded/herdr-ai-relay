# relay-org.ps1 - org.md (T-034, D-044, D-063): the company's rules every team follows. Dot-sourced by ai-relay.ps1;
# also by tests/. Functions only: loading this file does nothing by itself.
#
# Two optional files, the project's read after the machine's: %USERPROFILE%\.agents\org.md and <project>\.ai\org.md.
# Every relay stage gets a short form of them (at most 12 lines) and their paths, never the whole text. No file = ''.
# Needs relay-teams.ps1 (Get-MarkdownSections, Test-HeadingStarts).
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

function Get-OrgPaths([string]$folder) {
  # %USERPROFILE%, as bin\relay.cmd uses it (the tests give both a fake home).
  $userHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
  $project = ''
  if ($folder) { $project = Join-Path ($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($folder)) '.ai\org.md' }
  return @{ machine = (Join-Path $userHome '.agents\org.md'); project = $project }
}

# A value still as the template has it: <name>, <one line: how we write>.
function Test-OrgPlaceholder([string]$text) { return ($text.Trim() -match '^<[^<>]*>[.;,]?$') }

# The list items of a section body. A line that follows an item without a blank line continues it; any other line is an
# item of its own, with or without a bullet: nothing of the never list may be dropped for how it was typed.
function Get-OrgItems([string]$body) {
  $items = @(); $cur = ''; $open = $false
  foreach ($line in (([string]$body) -split "`r?`n")) {
    $t = $line.Trim()
    if (-not $t -or $t -match '^(#|```|~~~|---)') { $open = $false; continue }
    $bullet = $t -match '^(?:[-*+]|\d{1,2}[.)])(?:\s+|$)'
    if ($bullet) { $t = $t.Substring($Matches[0].Length).Trim() }
    if ($bullet -or -not $open) {
      if ($cur) { $items += $cur }
      $cur = $t; $open = $true
    } else { $cur = "$cur $t" }
  }
  if ($cur) { $items += $cur }
  return @($items | ForEach-Object { ($_ -replace '\s+', ' ').Trim() } | Where-Object { $_ -and -not (Test-OrgPlaceholder $_) })
}

# One org.md's text -> @{ never = items; approvers = team -> who; tone = one line }.
function ConvertFrom-OrgText([string]$text) {
  $org = @{ never = @(); approvers = @{}; tone = '' }
  $clean = [regex]::Replace([string]$text, '(?s)<!--.*?-->', '')
  foreach ($s in @(Get-MarkdownSections $clean)) {
    if (Test-HeadingStarts $s.heading 'Never without a human') {
      $org.never += @(Get-OrgItems $s.body)
    } elseif (Test-HeadingStarts $s.heading 'Brand and tone') {
      # The first line only (not the first item: a wrapped paragraph stays one line of the file).
      foreach ($line in ($s.body -split "`r?`n")) {
        $t = ($line.Trim() -replace '^(?:[-*+]|\d{1,2}[.)])\s+', '').Trim()
        if (-not $t -or $t -match '^(#|```|~~~|---)' -or (Test-OrgPlaceholder $t)) { continue }
        if (-not $org.tone) { $org.tone = $t -replace '\s+', ' ' }
        break
      }
    } elseif (Test-HeadingStarts $s.heading 'People') {
      # "- coding: owner Sam, approves Alex"
      foreach ($item in @(Get-OrgItems $s.body)) {
        if (($item -replace '\*', '') -notmatch '^\s*([A-Za-z][A-Za-z0-9-]*)\s*:\s*(.*)$') { continue }
        $team = $Matches[1].ToLower(); $rest = $Matches[2]
        if ($rest -notmatch '(?i)\bapprove(?:s|r)?\b\s*:?\s*(.+?)\s*(?:[,;]\s*owner\b.*)?$') { continue }
        $who = $Matches[1].Trim().TrimEnd('.', ';', ',').Trim()
        if ($who -and -not (Test-OrgPlaceholder $who)) { $org.approvers[$team] = $who }
      }
    }
  }
  return $org
}

# Both files, merged: @{ files; never; approvers; tone; problems } or $null when there is no org.md at all. The never
# lists add up; the project's approver and tone replace the machine's.
function Get-OrgRules([string]$folder) {
  $paths = Get-OrgPaths $folder
  $rules = @{ files = @(); never = @(); approvers = @{}; tone = ''; problems = @() }
  $seen = @{}
  foreach ($p in @($paths.machine, $paths.project)) {
    if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
    if (@($rules.files) -contains $p) { continue }
    $rules.files += $p
    # A file that can't be read must not stop a relay: its path is still named, and the problem is said.
    try { $one = ConvertFrom-OrgText ([IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)) }
    catch { $rules.problems += "$p can't be read ($($_.Exception.Message))"; continue }
    foreach ($n in $one.never) {
      $key = $n.TrimEnd('.', ';', ',').ToLower()
      if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $rules.never += $n }
    }
    foreach ($team in @($one.approvers.Keys)) { $rules.approvers[$team] = $one.approvers[$team] }
    if ($one.tone) { $rules.tone = $one.tone }
  }
  if (-not $rules.files.Count) { return $null }
  return $rules
}

# The short form one team's stages get: at most 12 lines. The never list is never cut; when it does not all fit, items
# share lines, the tone and then the approver go first, and the last line says there is more.
function Format-OrgShort($rules, [string]$team) {
  if (-not $rules) { return @() }
  $team = ([string]$team).Trim().ToLower()
  $head = 'Company rules (org.md; the team charter, the project and the task win where they differ'
  $head += $(if (@($rules.never).Count) { ', except this never-without-a-human list):' } else { ').' })
  $never = @($rules.never | ForEach-Object { '- ' + $_.TrimEnd('.', ';', ',') + ';' })
  if ($never.Count) { $never[-1] = $never[-1].TrimEnd(';') + '.' }
  $extra = @()
  $who = [string]$rules.approvers[$team]
  if ($who) { $extra += "Approver for team ${team}: $who." }
  if ($rules.tone) { $extra += "Brand and tone: $(([string]$rules.tone).TrimEnd('.'))." }
  $paths = @($rules.files) -join ', '
  $room = 10   # 12 lines less the first and the last
  if ($never.Count + $extra.Count -le $room) { return @(@($head) + $never + $extra + "Full rules: $paths") }
  if ($never.Count -gt $room) {
    $per = [int][Math]::Ceiling($never.Count / $room)
    $never = @(for ($i = 0; $i -lt $never.Count; $i += $per) { $never[$i..([Math]::Min($i + $per, $never.Count) - 1)] -join ' ' })
  }
  $kept = @($extra | Select-Object -First ([Math]::Max(0, $room - $never.Count)))
  return @(@($head) + $never + $kept + "(more in $paths)")
}

# The sentence(s) a stage message gets: the short form on one line (the message goes through argv and 'hc send', where
# a line break would cut or submit it), or '' without an org.md.
function Get-OrgLine([string]$team, [string]$folder) {
  $rules = Get-OrgRules $folder
  if (-not $rules) { return '' }
  foreach ($p in $rules.problems) { Write-Warning "org.md: $p" }
  return ((@(Format-OrgShort $rules $team) -join ' ') + '. ')
}

# 'relay org show | init [-Project]'. Returns the exit code.
function Invoke-OrgCommand {
  param([string]$Cmd, [switch]$Project, [string]$Folder, [string[]]$Teams)
  $usage = 'Use: relay org show [-Folder X]   or   relay org init [-Project] [-Folder X]'
  try {
    $paths = Get-OrgPaths $Folder
    switch (([string]$Cmd).Trim().ToLower()) {
      'show' {
        $rules = Get-OrgRules $Folder
        if (-not $rules) {
          Write-Host 'No org.md: stages get no company rules.'
          Write-Host "  machine : $($paths.machine)"
          Write-Host "  project : $($paths.project)"
          Write-Host "Make one with 'relay org init' (this computer) or 'relay org init -Project' (this project)."
          return 0
        }
        Write-Host 'org.md files (the project''s adds to and overrides the machine''s):'
        Write-Host "  machine : $($paths.machine)$(if (@($rules.files) -notcontains $paths.machine) { '  (none)' })"
        Write-Host "  project : $($paths.project)$(if (@($rules.files) -notcontains $paths.project) { '  (none)' })"
        foreach ($p in $rules.problems) { Write-Host "warning: $p" -ForegroundColor Yellow }
        foreach ($t in @($Teams)) {
          Write-Host "`nteam $t, every stage gets:"
          foreach ($l in @(Format-OrgShort $rules $t)) { Write-Host "  $l" }
        }
        return 0
      }
      'init' {
        $to = if ($Project) { $paths.project } else { $paths.machine }
        if (Test-Path -LiteralPath $to) { Write-Host "$to is already there; nothing was changed." -ForegroundColor Red; return 1 }
        $template = Join-Path $PSScriptRoot 'teams\_template\org.md'
        if (-not (Test-Path -LiteralPath $template -PathType Leaf)) { throw "The org.md template is missing: $template" }
        $dir = Split-Path -Parent $to
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [IO.File]::Copy($template, $to, $false)
        Write-Host "Created $to"
        Write-Host "Edit it (replace the <...> parts, check the never-without-a-human list): relay stages get its short form from now on."
        Write-Host "See what each team gets: relay org show"
        return 0
      }
      default { Write-Host $usage; return 1 }
    }
  } catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    return 1
  }
}
