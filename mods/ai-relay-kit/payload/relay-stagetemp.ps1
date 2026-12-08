# relay-stagetemp.ps1 - a Claude stage's own temp folder (T-052 part C, D-099). Dot-sourced by ai-relay.ps1 (functions only).
#
# Why: a Claude stage keeps its scratch files (its scratchpad, test output, and any copy of the project it makes to check
# something) under %TEMP%\claude\..., shared with every other Claude session, so the relay could never tell which were its
# own. On 5-6 Dec 296 such folders had piled up (copies with node_modules). Now a Claude stage started through
# bin/agent-stage.ps1 gets CLAUDE_CODE_TMPDIR = %TEMP%\ai-relay-stages\<runId>-<stage> (short names: Claude warns about long
# socket paths), proven to move its scratchpad too (C2, 7 Dec: an interactive haiku wrote probe.txt there, nothing new under
# %TEMP%\claude). Each folder holds a marker .relay-stage.json naming the project and, once the launcher has started the
# agent, the launcher's and the agent's process ids and start times. The relay removes a folder when its stage is over;
# 'relay cleanup' and a new start remove the ones of this project that nothing uses any more.
#
# Safety, in this order: only folders directly under the root, with a marker of THIS project, never a link; never while a
# recorded process (id + start time, D-064) lives; every git worktree of the project registered under the folder is removed
# with git first (never a global 'git worktree prune': lanes' worktrees); deleting never follows a junction or symlink
# (they are removed as links), handles paths over 260 characters (\\?\) and read-only files; a file a process still holds
# keeps the folder, with what is left said. Nothing outside the root is ever touched (%TEMP%\claude included).
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

$script:stageTempMarkerName = '.relay-stage.json'

# %TEMP%\ai-relay-stages (a parameter of every function below, so a test never touches the real one).
function Get-StageTempRoot { return (Join-Path ([IO.Path]::GetTempPath().TrimEnd('\')) 'ai-relay-stages') }

# A path as compared: full, backslashes, no trailing one, lower case.
function Format-StageTempPath([string]$p) {
  if (-not $p) { return '' }
  $full = $p
  try { $full = [IO.Path]::GetFullPath(($p -replace '^\\\\\?\\', '')) } catch {}
  return $full.Replace('/', '\').TrimEnd('\').ToLower()
}
# Is $path a folder directly under $root (one level: runId-stage)?
function Test-StageTempChild([string]$path, [string]$root) {
  $p = Format-StageTempPath $path; $r = Format-StageTempPath $root
  if (-not $p -or -not $r -or -not $p.StartsWith($r + '\')) { return $false }
  return ($p.Substring($r.Length + 1) -notmatch '\\')
}
function Get-StageTempDir([string]$root, [string]$runId, [int]$stage) { return (Join-Path $root "$runId-$stage") }

# ---------- the marker ----------
function Read-StageTempMarker([string]$dir) {
  $p = Join-Path $dir $script:stageTempMarkerName
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
  try { $m = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $null }
  if (-not $m -or [string]$m.v -ne '1' -or -not $m.project) { return $null }
  return $m
}
# Makes the stage's folder and its marker (the process fields are written by bin/agent-stage.ps1 when it starts the agent).
# $project: the MAIN project folder (a lane's: the run's, not its worktree); $folder: the stage's own working folder.
function New-StageTempFolder([string]$root, [string]$runId, [int]$stage, [string]$project, [string]$folder, [string]$agent) {
  $dir = Get-StageTempDir $root $runId $stage
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $m = [ordered]@{ v = 1; project = (Format-StageTempPath $project); folder = [string]$folder; runId = $runId; stage = $stage; agent = $agent
                   created = (Get-Date).ToString('o'); launcherPid = 0; launcherStart = ''; agentPid = 0; agentStart = '' }
  [IO.File]::WriteAllText((Join-Path $dir $script:stageTempMarkerName), ($m | ConvertTo-Json -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
  return $dir
}

# ---------- is anything still using it? ----------
# A recorded process counts as alive only when its id exists AND (if its start time was recorded) it started then (D-064:
# Windows gives ids out again).
function Test-StageProcessAlive([int]$procId, [string]$started) {
  if ($procId -le 0) { return $false }
  $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
  if (-not $p) { return $false }
  if ($started) {
    try {
      $t = [datetime]::Parse($started, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
      if ([math]::Abs(($p.StartTime - $t).TotalSeconds) -gt 2) { return $false }
    } catch {}
  }
  return $true
}
# 'launcher 123', 'agent 456' for the recorded processes that run; '' when none does.
function Get-StageProcessesAlive($marker) {
  $alive = @()
  if (Test-StageProcessAlive ([int]$marker.launcherPid) ([string]$marker.launcherStart)) { $alive += "launcher $([int]$marker.launcherPid)" }
  if (Test-StageProcessAlive ([int]$marker.agentPid) ([string]$marker.agentStart)) { $alive += "agent $([int]$marker.agentPid)" }
  return ($alive -join ', ')
}

# ---------- git worktrees under the folder ----------
function Invoke-StageGit([string]$project, [string[]]$gitArgs) {
  $out = @()
  try { $out = @(& git -C $project.TrimEnd('\') @gitArgs 2>&1 | ForEach-Object { [string]$_ }) } catch { return @{ code = 1; out = @([string]$_.Exception.Message) } }
  return @{ code = [int]$LASTEXITCODE; out = $out }
}
# Removes, with git, every worktree of $project that sits under $dir. @{ removed = @(paths); failed = @('path: why') }.
# Not a git project, or none registered there: nothing to do. Never 'git worktree prune'.
function Remove-StageWorktrees([string]$project, [string]$dir) {
  $res = @{ removed = @(); failed = @() }
  if (-not $project -or -not (Test-Path -LiteralPath $project -PathType Container)) { return $res }
  $list = Invoke-StageGit $project @('worktree', 'list', '--porcelain')
  if ($list.code -ne 0) { return $res }
  $base = Format-StageTempPath $dir
  foreach ($line in $list.out) {
    if ($line -notmatch '^worktree (.+)$') { continue }
    $wt = $Matches[1].Trim()
    $n = Format-StageTempPath $wt
    if ($n -ne $base -and -not $n.StartsWith($base + '\')) { continue }
    $r = Invoke-StageGit $project @('worktree', 'remove', '--force', ($wt -replace '/', '\'))
    if ($r.code -eq 0) { $res.removed += $wt } else { $res.failed += "$wt`: $((@($r.out) -join ' ').Trim())" }
  }
  return $res
}

# ---------- deleting, never through a link ----------
function ConvertTo-StageLongPath([string]$p) {
  $full = [IO.Path]::GetFullPath(($p -replace '^\\\\\?\\', ''))
  if ($full.StartsWith('\\')) { return '\\?\UNC\' + $full.Substring(2) }
  return '\\?\' + $full
}
# Removes everything under $dir and $dir itself. A junction or symlink (to a file or a folder) is removed AS A LINK: what it
# points at is never listed, entered or deleted. Read-only files and paths over 260 characters are handled. Whatever can't
# go (a file a process holds) stays and is named. @{ bytes; files; left = @('path (why)') }.
function Remove-StageTempTree([string]$dir) {
  $res = @{ bytes = [int64]0; files = 0; left = @() }
  $dirs = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack
  $top = ConvertTo-StageLongPath $dir
  $stack.Push($top)
  $short = { param($p) ([string]$p) -replace '^\\\\\?\\', '' }
  while ($stack.Count) {
    $d = [string]$stack.Pop()
    [void]$dirs.Add($d)
    $entries = @()
    try { $entries = @([IO.Directory]::GetFileSystemEntries($d)) } catch { $res.left += "$(& $short $d) (can't be read: $($_.Exception.Message))"; continue }
    foreach ($e in $entries) {
      # The marker goes last, and only when everything else did: a folder with something left keeps it, so it is found again.
      if ($d -eq $top -and [IO.Path]::GetFileName($e) -eq $script:stageTempMarkerName) { continue }
      $attr = $null
      try { $attr = [IO.File]::GetAttributes($e) } catch { $res.left += "$(& $short $e) ($($_.Exception.Message))"; continue }
      $isLink = (($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0)
      $isDir = (($attr -band [IO.FileAttributes]::Directory) -ne 0)
      if ($isDir -and -not $isLink) { $stack.Push($e); continue }
      try {
        if (($attr -band [IO.FileAttributes]::ReadOnly) -ne 0) { [IO.File]::SetAttributes($e, [IO.FileAttributes]::Normal) }
        if ($isDir) { [IO.Directory]::Delete($e, $false) }   # a link to a folder: the link only
        else {
          $len = 0; if (-not $isLink) { try { $len = (New-Object IO.FileInfo($e)).Length } catch {} }
          [IO.File]::Delete($e); $res.bytes += $len; $res.files++
        }
      } catch { $res.left += "$(& $short $e) ($($_.Exception.Message))" }
    }
  }
  for ($k = $dirs.Count - 1; $k -ge 1; $k--) {
    try {
      $a = [IO.File]::GetAttributes([string]$dirs[$k])
      if (($a -band [IO.FileAttributes]::ReadOnly) -ne 0) { [IO.File]::SetAttributes([string]$dirs[$k], [IO.FileAttributes]::Directory) }
      [IO.Directory]::Delete([string]$dirs[$k], $false)
    } catch { if ([IO.Directory]::Exists([string]$dirs[$k])) { $res.left += "$(& $short $dirs[$k]) ($($_.Exception.Message))" } }
  }
  if (-not $res.left.Count) {
    $mk = $top + '\' + $script:stageTempMarkerName   # (not Join-Path: this is a long-path name)
    try {
      if ([IO.File]::Exists($mk)) { [IO.File]::SetAttributes($mk, [IO.FileAttributes]::Normal); [IO.File]::Delete($mk) }
      [IO.Directory]::Delete($top, $false)
    } catch { $res.left += "$(& $short $top) ($($_.Exception.Message))" }
  }
  return $res
}

# ---------- removing one stage's folder ----------
# $stageRunning: the caller knows this stage still runs (it has recorded no process yet, or the run is ending with it running).
# $relayLive: another relay of the project may be live (callers that checked there is none pass $false). $waitSeconds: after a
# tab was closed or an agent killed, its processes take a moment to go: wait up to that long for the recorded ones.
# Returns @{ path; removed; why; bytes; left }: removed (or already gone), else why it stays.
function Remove-StageTemp([string]$dir, [string]$project, [string]$root, [bool]$stageRunning = $false, [bool]$relayLive = $false, [int]$waitSeconds = 0) {
  $r = @{ path = $dir; removed = $false; why = ''; bytes = [int64]0; left = @() }
  if (-not (Test-StageTempChild $dir $root)) { $r.why = 'not a stage folder under the stage temp root: left alone'; return $r }
  if (-not (Test-Path -LiteralPath $dir)) { $r.removed = $true; $r.why = 'already gone'; return $r }
  $attr = [IO.File]::GetAttributes($dir)
  if (($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0) { $r.why = 'is a link, not a folder the relay made: left alone'; return $r }
  $mk = Read-StageTempMarker $dir
  if (-not $mk) { $r.why = 'has no relay marker: not made by a relay, left alone'; return $r }
  if ((Format-StageTempPath ([string]$mk.project)) -ne (Format-StageTempPath $project)) { $r.why = "belongs to another project ($($mk.project)): left alone"; return $r }
  $until = (Get-Date).AddSeconds($waitSeconds)
  while ($true) {
    $mk = Read-StageTempMarker $dir
    if (-not $mk) { $r.why = 'its marker went: left alone'; return $r }
    $alive = Get-StageProcessesAlive $mk
    if (-not $alive) { break }
    if ((Get-Date) -ge $until) { $r.why = "still in use ($alive)"; return $r }
    Start-Sleep -Milliseconds 500
  }
  $recorded = ([int]$mk.launcherPid -gt 0 -or [int]$mk.agentPid -gt 0)
  if (-not $recorded -and $stageRunning) { $r.why = 'its stage is still running (no process recorded yet)'; return $r }
  if (-not $recorded -and $relayLive) { $r.why = 'a relay is running for the project and the folder records no process'; return $r }
  $wt = Remove-StageWorktrees $project $dir
  if ($wt.failed.Count) { $r.why = "a git worktree under it could not be removed ($($wt.failed -join '; '))"; return $r }
  $t = Remove-StageTempTree $dir
  $r.bytes = [int64]$t.bytes; $r.left = @($t.left)
  if (Test-Path -LiteralPath $dir) {
    $first = @($t.left | Select-Object -First 3) -join '; '
    $r.why = "$(@($t.left).Count) item(s) could not be removed and stay ($first); tried again at the next end or 'relay cleanup'"
    return $r
  }
  $r.removed = $true
  return $r
}

# ---------- every folder of a project ----------
# The folders under $root whose marker names $project (a lane's too: its marker names the main project). $prefix: only the
# ones of this run ('<runId>-').
function Get-StageTempFolders([string]$root, [string]$project, [string]$prefix = '') {
  $out = @()
  if (-not (Test-Path -LiteralPath $root -PathType Container)) { return $out }
  $want = Format-StageTempPath $project
  foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)) {
    if ($prefix -and -not $d.Name.StartsWith($prefix)) { continue }
    if (($d.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }   # a link of that name: not ours
    $mk = Read-StageTempMarker $d.FullName
    if ($mk -and (Format-StageTempPath ([string]$mk.project)) -eq $want) { $out += $d.FullName }
  }
  return $out
}
# Removes what can go. $runningNames: names ('<runId>-<n>') of stages that still run in this run. Returns
# @{ removed = @(@{ path; bytes }); kept = @(@{ path; why }); bytes }.
function Clear-StageTemps([string]$root, [string]$project, [bool]$relayLive = $false, [string[]]$runningNames = @(), [string]$prefix = '', [int]$waitSeconds = 0) {
  $res = @{ removed = @(); kept = @(); bytes = [int64]0 }
  $deadline = (Get-Date).AddSeconds($waitSeconds)   # one budget for the whole sweep: a kept tab's agent never goes
  foreach ($d in @(Get-StageTempFolders $root $project $prefix)) {
    $running = ((Split-Path $d -Leaf) -in @($runningNames))
    $left = [int][math]::Max(0, [math]::Ceiling(($deadline - (Get-Date)).TotalSeconds))
    $r = Remove-StageTemp $d $project $root $running $relayLive $left
    if ($r.removed) { if ($r.why -ne 'already gone') { $res.removed += @{ path = $d; bytes = $r.bytes }; $res.bytes += $r.bytes } }
    else { $res.kept += @{ path = $d; why = $r.why } }
  }
  return $res
}
function Format-StageBytes([int64]$b) {
  if ($b -ge 1GB) { return ('{0:0.0} GB' -f ($b / 1GB)) }
  if ($b -ge 1MB) { return ('{0:0} MB' -f ($b / 1MB)) }
  return ('{0:0} KB' -f [math]::Max(1, [math]::Ceiling($b / 1KB)))
}
# The words for a Clear-StageTemps result: nothing ('') when there was nothing to remove or keep.
function Format-StageTempResult($res, [string]$when) {
  $L = @()
  if (@($res.removed).Count) { $L += "removed $(@($res.removed).Count) stage temp folder(s) $when ($(Format-StageBytes $res.bytes))" }
  foreach ($k in @($res.kept)) { $L += "stage temp folder kept: $($k.path) ($($k.why))" }
  return $L
}

# ---------- how the relay uses it (ai-relay.ps1 calls these; they are here because the start of a run, which sweeps, comes
# before the rest of ai-relay.ps1's functions exist) ----------
# T-052 (D-099): setting stageTemp (default on): a Claude stage started through the launcher gets its own temp folder.
function Stage-TempOn { return ([string](Default-Of 'stageTemp' $true)).Trim().ToLower() -notin @('false', 'off', 'no', '0') }
# The project a stage temp folder is marked with: the run's main folder (a lane's own folder is its worktree).
function Get-StageProject { return [string]$(if ($LaneOf) { $LaneOf } else { $Folder }) }
# After one stage is over: remove its temp folder if nothing uses it. $waitSeconds: its processes take a moment to go after
# its tab was closed or its agent killed. Quiet unless $say (a folder that stays is named once, at the run's end).
function Remove-StageTempOf([int]$n, [int]$waitSeconds = 0, [bool]$say = $false) {
  if (-not $script:runId -or -not (Stage-TempOn)) { return }
  try {
    $root = Get-StageTempRoot
    $dir = Get-StageTempDir $root ([string]$script:runId) $n
    if (-not (Test-Path -LiteralPath $dir)) { return }
    $r = Remove-StageTemp $dir (Get-StageProject) $root $false $false $waitSeconds
    if (-not $r.removed -and $say) { Write-Host "  stage temp folder kept: $dir ($($r.why))" -ForegroundColor DarkGray }
  } catch { Write-Host "  (couldn't clean up the stage's temp folder: $($_.Exception.Message))" -ForegroundColor DarkGray }
}
# Every stage temp folder of this project that nothing uses any more (or only this run's, with $prefix): said in a line each.
# $relayLive: false = the caller knows no other relay of the project runs (a new start holds the run lock; cleanup refused
# while one lives). $running: names of this run's stages that still run. Returns Clear-StageTemps' result, or $null.
function Invoke-StageTempSweep([string]$when, [bool]$relayLive = $false, [string[]]$running = @(), [string]$prefix = '', [int]$waitSeconds = 0) {
  if (-not (Stage-TempOn)) { return $null }   # off: nothing is removed either (as before T-052)
  try {
    $res = Clear-StageTemps (Get-StageTempRoot) (Get-StageProject) $relayLive $running $prefix $waitSeconds
    foreach ($l in @(Format-StageTempResult $res $when)) { Write-Host "  $l" -ForegroundColor DarkGray }
    return $res
  } catch { Write-Host "  (couldn't clean up the stage temp folders: $($_.Exception.Message))" -ForegroundColor DarkGray; return $null }
}
