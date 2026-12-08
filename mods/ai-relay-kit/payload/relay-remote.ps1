# relay-remote.ps1 - stages on another machine (T-050, D-089; part 2 of D-077/D-088). Functions only: loading this file does
# nothing by itself (ai-relay.ps1 and tests\relay-remote.tests.ps1 dot-source it; a param block here would overwrite the
# engine's variables, D-088).
#
# The idea (D-089): the relay and a lane's child relay stay on this PC with their folder or worktree. Only a stage's AGENT
# runs on a machine. Before such a stage the local branch goes out as a git bundle into a worktree of the machine's own
# clone; after the stage's .done marker the machine's new commits come back as a bundle and fast-forward the local branch,
# so every verdict, fix round, lane merge and report reads local files as it always did.
#
# What this file sends to a machine, and how:
#   - commands: `hc exec --on <m> -- <argv>`, only the fixed shapes of Test-MachineWorkAllowed (git, dd, rm -f inside the
#     relay's own temp folder or of the stage's own .done marker). No shell on the machine, ever: a command outside the
#     list throws before hc is called.
#   - files: `hc file write --on` (raw stdin) out, `dd` on the machine and `hc exec` stdout back, in chunks of 4 MiB: the
#     probe on a stand-in (6 Dec) showed both are byte-exact, and both stop at 8 MiB (stdin "at most 8 MB piped in",
#     stdout cut with a note). Every transfer is checked with `git hash-object` on both ends.
#   - the agent: `hc run --bg --on <m> --cwd <worktree> --outlive-parent --no-notify -- <plain argv>`.
# Nothing here reads or sends a login, a key or a token. Only tracked files travel (a bundle holds commits; .gitignore is
# honoured by `add -A`); a file whose NAME looks like a secret stops the sync (the stage then runs on this PC). The relay's
# own files there (.ai/relay/) are kept out of git by .ai/relay/.gitignore = *, written there as on this PC (D-090).
# A machine's worktree and branch are named once per use (Get-RemoteStageSlug), so nothing of an earlier use is read again.
# Tests set $script:rmtHcStub = { param($hcArgs, [byte[]]$stdin) @{ code; out; err } } so no real hc is called.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

$script:rmtChunk = 4194304                  # bytes per piece, both ways (hc's limit is 8 MiB)
$script:rmtLog = New-Object System.Collections.ArrayList   # every hc call this process made (tests grep it)
$script:rmtHcStub = $null
$script:machineOk = @{}                     # name -> @{ ok; why }: the run-start check, once per run
$script:machineTold = @{}                   # name -> $true once its "not used" line was said
$script:rmtLane = ''                          # a lane child started with -LaneMachine: every stage of it runs there (NOT named laneMachine: that is ai-relay.ps1's parameter)
$script:rmtMarkerAt = [datetime]::MinValue
$script:rmtEnded = 0

# ---------- paths and names ----------
# N1 (T-043): a path with a space is refused, so every path is one plain word on a command line.
function Test-RemotePath([string]$p) {
  return ($p -match '^(/|[A-Za-z]:/)[A-Za-z0-9_@%+=:,./-]*$' -and $p -notmatch '(^|/)\.\.(/|$)' -and $p -notmatch '//')
}
function Test-RemoteTempPath([string]$p) { return ((Test-RemotePath $p) -and $p -match '/\.git/relay-tmp/[A-Za-z0-9_.-]+$') }
# A stage's done marker in a worktree there (the one file outside the temp folder that `rm -f` may remove, D-090).
function Test-RemoteMarkerPath([string]$p) { return ((Test-RemotePath $p) -and $p -cmatch '/\.ai/relay/stage-\d{1,5}\.done$') }
function Test-RemoteRefName([string]$r) {
  return ($r -match '^[A-Za-z0-9][A-Za-z0-9._/-]*$' -and $r -notmatch '\.\.' -and $r -notmatch '//' -and -not $r.EndsWith('/') -and -not $r.EndsWith('.lock'))
}
function Test-RemoteSha([string]$s) { return ($s -match '^[0-9a-f]{40}$') }
function Get-RemoteSlug([string]$s) {
  $t = ([string]$s).ToLower() -replace '[^a-z0-9]+', '-'
  $t = $t.Trim('-')
  if ($t.Length -gt 40) { $t = $t.Substring(0, 40).Trim('-') }
  if (-not $t) { $t = 'run' }
  return $t
}
# The name of a lane's worktree and branch on a machine: its own branch here (relay/lane-<k>-<task>-<time>, unique among
# this repo's branches) without 'relay/'. A lane folder's name repeats for every task of that lane and in later runs; a
# branch does not. Too long = cut, with a hash of the whole name so it stays unique. relay-lanes.ps1 names the same
# worktree from the lane record when it removes it.
function Get-RemoteLaneSlug([string]$branch) {
  $b = (([string]$branch).Trim() -replace '^refs/heads/', '') -replace '^relay/', ''
  $t = ($b.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
  if (-not $t) { return 'lane' }
  if ($t.Length -le 40) { return $t }
  $sha = [Security.Cryptography.SHA1]::Create()
  try { $hx = -join @($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($b)) | Select-Object -First 4 | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
  return ($t.Substring(0, 31).Trim('-') + '-' + $hx)
}
# The slug of a stage's worktree on a machine, once per USE (T-050 R2/R3): a lane child = its branch (above), a run = its
# id. A stage of that use (fix rounds too) finds the worktree again; nothing of an earlier use (its stage markers, its relay
# refs, its branch there) is ever read as this one's.
function Get-RemoteStageSlug([string]$folder, [bool]$lane, [string]$runId) {
  if ($lane) {
    $b = Invoke-RemoteLocalGit $folder @('symbolic-ref', '--short', '-q', 'HEAD') 30
    if ($b.code -eq 0 -and $b.out.Trim()) { return (Get-RemoteLaneSlug $b.out.Trim()) }
    return (Get-RemoteSlug "$(Split-Path $folder -Leaf)-$runId")   # (a lane worktree is always on its branch)
  }
  return (Get-RemoteSlug "run-$runId")
}
# A path as git prints it on one line: one it put in quotes ("..." with \ escapes) loses them, so the name rule still sees
# how the name ends (.env, id_rsa, x.key).
function ConvertFrom-GitQuotedPath([string]$p) {
  $t = ([string]$p).Trim()
  if ($t.Length -ge 2 -and $t.StartsWith('"') -and $t.EndsWith('"')) { $t = $t.Substring(1, $t.Length - 2) }
  return $t
}
# What looks like a secret by NAME (the name rule of Find-Secrets in ai-relay.ps1; tests keep the two in step).
function Test-SecretName([string]$path) {
  return ([string]$path -match '(?i)(^|/)(\.env(\..*)?|.*\.pem|.*\.key|id_(rsa|ed25519|ecdsa)|credentials(\.json)?|.*\.pfx|.*\.p12)$')
}
function Get-RemoteWorktree($m, [string]$slug) { return ("$(([string]$m.repoPath).TrimEnd('/'))-relay/$slug") }
function Get-RemoteTemp($m) { return ("$(([string]$m.repoPath).TrimEnd('/'))/.git/relay-tmp") }

# ---------- the second allow list: what a machine may be asked to DO (the first, in relay-machines.ps1, only asks) ----------
# Fixed shapes, paths and refs checked, nothing else. `sh -c` and friends are not on it; tests grep this file for them.
function Test-MachineWorkAllowed([string[]]$argv) {
  $a = @($argv | ForEach-Object { [string]$_ })
  $n = $a.Count
  if ($n -lt 2) { return $false }
  if ($a[0] -eq 'rm') { return ($n -eq 3 -and $a[1] -eq '-f' -and ((Test-RemoteTempPath $a[2]) -or (Test-RemoteMarkerPath $a[2]))) }
  if ($a[0] -eq 'dd') {
    $r = @($a | Select-Object -Skip 1)
    if ($r.Count -eq 5 -and $r[0] -match '^if=(.+)$' -and (Test-RemoteTempPath $Matches[1]) -and $r[1] -match '^bs=\d{1,9}$' -and $r[2] -match '^skip=\d{1,9}$' -and $r[3] -eq 'count=1' -and $r[4] -eq 'status=none') { return $true }
    if ($r.Count -ge 3 -and $r[0] -match '^if=(.+)$' -and (Test-RemoteTempPath $Matches[1]) -and $r[1] -match '^of=(.+)$' -and (Test-RemoteTempPath $Matches[1])) {
      $tail = @($r | Select-Object -Skip 2) -join ' '
      return ($tail -in @('status=none', 'oflag=append conv=notrunc status=none'))
    }
    return $false
  }
  if ($a[0] -ne 'git') { return $false }
  if ($n -eq 3 -and $a[1] -eq 'hash-object') { return (Test-RemoteTempPath $a[2]) }
  if ($n -lt 4 -or $a[1] -ne '-C' -or -not (Test-RemotePath $a[2])) { return $false }
  $rest = @($a | Select-Object -Skip 3)
  $line = $rest -join ' '
  if ($line -cin @('rev-parse HEAD', 'status --porcelain', 'status --porcelain -uall', 'add -A')) { return $true }
  if ($rest.Count -eq 6 -and $rest[0] -eq 'worktree' -and $rest[1] -eq 'add' -and $rest[2] -eq '-B') { return ((Test-RemoteRefName $rest[3]) -and (Test-RemotePath $rest[4]) -and (Test-RemoteSha $rest[5])) }
  if ($rest.Count -eq 3 -and $rest[0] -eq 'worktree' -and $rest[1] -eq 'remove') { return (Test-RemotePath $rest[2]) }
  if ($rest.Count -eq 3 -and $rest[0] -eq 'merge' -and $rest[1] -eq '--ff-only') { return (Test-RemoteSha $rest[2]) }
  if ($rest.Count -eq 3 -and $rest[0] -eq 'cat-file' -and $rest[1] -eq '-e') { return ($rest[2] -match '^[0-9a-f]{40}\^\{commit\}$') }
  # (+ = forced: both refs are the relay's own; a branch that is not a descendant of the last use is not refused, D-090)
  if ($rest.Count -eq 3 -and $rest[0] -eq 'fetch' -and (Test-RemoteTempPath $rest[1]) -and $rest[2] -cmatch '^\+(refs/relay/out/[A-Za-z0-9._/-]+):(refs/relay/in/[A-Za-z0-9._/-]+)$') {
    return ((Test-RemoteRefName $Matches[1]) -and (Test-RemoteRefName $Matches[2]))
  }
  if (($rest.Count -eq 4 -or $rest.Count -eq 5) -and $rest[0] -eq 'bundle' -and $rest[1] -eq 'create' -and (Test-RemoteTempPath $rest[2]) -and (Test-RemoteRefName $rest[3])) {
    return ($rest.Count -eq 4 -or $rest[4] -match '^\^[0-9a-f]{40}$')
  }
  if ($rest.Count -eq 8 -and $rest[0] -eq '-c' -and $rest[1] -eq 'user.name=ai-relay' -and $rest[2] -eq '-c' -and $rest[3] -eq 'user.email=ai@localhost' -and $rest[4] -eq 'commit' -and $rest[5] -eq '-m') {
    return ($rest[6] -match '^\[relay\] stage \d{1,5} leftovers on [A-Za-z0-9._-]{1,40}$' -and $rest[7] -eq '-q')
  }
  return $false
}

# ---------- hc, as bytes ----------
function Format-RemoteBytesText([byte[]]$b) { if ($null -eq $b -or $b.Length -eq 0) { return '' }; return [Text.Encoding]::UTF8.GetString($b) }
# @{ code; bytes; out; err }. code -1: hc could not be started or did not answer in time.
function Invoke-RemoteProcess([string]$exe, [string[]]$argv, [byte[]]$stdin, [int]$timeoutSec) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $exe
  $psi.Arguments = (@($argv | ForEach-Object { Quote-MachineArg ([string]$_) }) -join ' ')
  $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
  $p = New-Object System.Diagnostics.Process
  $p.StartInfo = $psi
  try { [void]$p.Start() } catch { return @{ code = -1; bytes = [byte[]]@(); out = ''; err = "could not start ${exe}: $($_.Exception.Message)" } }
  try {
    # Bytes through .NET streams, never the PowerShell 5.1 pipeline (it re-encodes and adds a newline).
    $ms = New-Object IO.MemoryStream
    $outTask = $p.StandardOutput.BaseStream.CopyToAsync($ms)
    $errTask = $p.StandardError.ReadToEndAsync()
    if ($null -ne $stdin -and $stdin.Length -gt 0) {
      try { $p.StandardInput.BaseStream.Write($stdin, 0, $stdin.Length); $p.StandardInput.BaseStream.Flush() } catch { }   # hc ends the pipe on a refusal; its error text says why
    }
    try { $p.StandardInput.Close() } catch { }
    if (-not $p.WaitForExit($timeoutSec * 1000)) {
      try { $p.Kill() } catch { }
      return @{ code = -1; bytes = [byte[]]@(); out = ''; err = "no answer within $timeoutSec seconds" }
    }
    [void]$p.WaitForExit()
    [void]$outTask.Wait(10000)
    $b = $ms.ToArray()
    return @{ code = $p.ExitCode; bytes = $b; out = (Format-RemoteBytesText $b); err = [string]$errTask.Result }
  } finally { $p.Dispose() }
}
function ConvertTo-RemoteAnswer($r) {
  if ($null -eq $r) { return @{ code = -1; bytes = [byte[]]@(); out = ''; err = 'no answer' } }
  $b = [byte[]]@(); $o = ''
  if ($r.PSObject.Properties['bytes'] -or ($r -is [hashtable] -and $r.ContainsKey('bytes'))) { if ($r.bytes) { $b = [byte[]]$r.bytes; $o = Format-RemoteBytesText $b } }
  if (-not $b.Length -and $null -ne $r.out) {
    if ($r.out -is [byte[]]) { $b = $r.out; $o = Format-RemoteBytesText $b }
    else { $o = [string]$r.out; $b = [Text.Encoding]::UTF8.GetBytes($o) }
  }
  return @{ code = [int]$r.code; bytes = $b; out = $o; err = [string]$r.err }
}
function Invoke-RemoteHc([string[]]$hcArgs, [byte[]]$stdin = $null, [int]$timeoutSec = 60) {
  $shown = (@($hcArgs | ForEach-Object { [string]$_ }) -join ' '); if ($shown.Length -gt 400) { $shown = $shown.Substring(0, 400) + '...' }
  [void]$script:rmtLog.Add($shown)
  if ($script:rmtHcStub) { return (ConvertTo-RemoteAnswer (& $script:rmtHcStub $hcArgs $stdin)) }
  $cmd = Get-Command hc -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $cmd) { return @{ code = -1; bytes = [byte[]]@(); out = ''; err = 'hc (herdr-core) was not found on PATH' } }
  return (Invoke-RemoteProcess $cmd.Source $hcArgs $stdin $timeoutSec)
}
# The kind hc names in an error ({"error":{"kind":"..."}}), or ''.
function Get-HcErrorKind($r) {
  $m = [regex]::Match([string]($r.err + ' ' + $r.out), '"kind"\s*:\s*"([a-z_]+)"')
  if ($m.Success) { return $m.Groups[1].Value }
  return ''
}
# The machine cannot be reached right now (as opposed to: it answered, and the answer is no). Decided from hc's error kind
# or from no answer at all, never from screen text.
function Test-MachineUnreachable($r) {
  if ([int]$r.code -eq -1) { return $true }
  if ([int]$r.code -eq 0) { return $false }
  return ((Get-HcErrorKind $r) -in @('unreachable', 'needs_login', 'not_connected', 'disconnected', 'machine_down', 'machine_offline', 'machine_unknown', 'connection_lost', 'timeout'))
}

# ---------- commands and files on a machine ----------
function Invoke-MachineWork([string]$name, [string[]]$argv, [int]$timeoutSec = 60) {
  if (-not (Test-MachineWorkAllowed $argv)) { throw "the relay may not run '$($argv -join ' ')' on a machine" }
  $r = Invoke-RemoteHc (@('exec', '--on', $name, '--timeout', [string]$timeoutSec, '--') + $argv) $null ($timeoutSec + 20)
  $r.cut = ([string]$r.err -match 'output cut')
  return $r
}
# Does the path allow a write by `hc file write`: the relay's own temp folder, or a git-ignored relay file of a worktree.
function Test-RemoteWritePath([string]$p) { return ((Test-RemoteTempPath $p) -or ((Test-RemotePath $p) -and $p -match '/\.ai/relay/[A-Za-z0-9_./-]+$')) }
function Get-LocalFileHash([string]$file) {
  $r = Invoke-MachineProcess 'git' @('hash-object', '--no-filters', $file) 120
  if ($r.code -ne 0) { return '' }
  return $r.out.Trim()
}
function Get-RemoteFileHash([string]$name, [string]$path) {
  $r = Invoke-MachineWork $name @('git', 'hash-object', $path) 120
  if ($r.code -ne 0) { return '' }
  return $r.out.Trim()
}
# A text (or small) file to a machine. @{ ok; unreachable; why }.
function Send-MachineBytes([string]$name, [string]$remote, [byte[]]$bytes) {
  if (-not (Test-RemoteWritePath $remote)) { throw "the relay may not write '$remote' on a machine" }
  if ($bytes.Length -gt 8000000) { return @{ ok = $false; unreachable = $false; why = 'a piece over 8 MB cannot be written in one go' } }
  $r = Invoke-RemoteHc @('file', 'write', '--on', $name, $remote) $bytes 120
  if ([int]$r.code -ne 0) { return @{ ok = $false; unreachable = (Test-MachineUnreachable $r); why = ("hc file write: " + (Get-MachineShort ($r.err + ' ' + $r.out))) } }
  return @{ ok = $true; unreachable = $false; why = '' }
}
function Send-MachineText([string]$name, [string]$remote, [string]$text) {
  return (Send-MachineBytes $name $remote ((New-Object System.Text.UTF8Encoding($false)).GetBytes($text)))
}
# A file of any size to the machine's relay temp folder, in pieces; verified by git hash-object on both ends.
function Send-MachineFile([string]$name, [string]$local, [string]$remote) {
  if (-not (Test-RemoteTempPath $remote)) { throw "the relay may not write '$remote' on a machine" }
  $want = Get-LocalFileHash $local
  if (-not $want) { return @{ ok = $false; unreachable = $false; why = "could not read $local" } }
  $chunk = [int]$script:rmtChunk
  $fs = [IO.File]::OpenRead($local)
  try {
    $buf = New-Object byte[] $chunk
    $k = 0; $parts = @()
    while ($true) {
      $got = 0
      while ($got -lt $chunk) { $n = $fs.Read($buf, $got, $chunk - $got); if ($n -le 0) { break }; $got += $n }
      if ($got -eq 0 -and $k -gt 0) { break }
      $piece = New-Object byte[] $got; [Array]::Copy($buf, $piece, $got)
      $dest = $(if ($got -lt $chunk -and $k -eq 0) { $remote } else { "$remote.p$k" })
      $w = Send-MachineBytes $name $dest $piece
      if (-not $w.ok) { return $w }
      if ($dest -ne $remote) { $parts += $dest }
      $k++
      if ($got -lt $chunk) { break }
    }
  } finally { $fs.Dispose() }
  if ($parts.Count) {
    # joined on the machine by dd (no shell): the first piece makes the file, the others are appended.
    $first = $true
    foreach ($p in $parts) {
      $dd = $(if ($first) { @('dd', "if=$p", "of=$remote", 'status=none') } else { @('dd', "if=$p", "of=$remote", 'oflag=append', 'conv=notrunc', 'status=none') })
      $r = Invoke-MachineWork $name $dd 120
      if ($r.code -ne 0) { return @{ ok = $false; unreachable = (Test-MachineUnreachable $r); why = "joining the pieces failed: $(Get-MachineShort ($r.err + ' ' + $r.out))" } }
      $first = $false
    }
    foreach ($p in $parts) { [void](Invoke-MachineWork $name @('rm', '-f', $p) 60) }
  }
  $have = Get-RemoteFileHash $name $remote
  if ($have -ne $want) { return @{ ok = $false; unreachable = $false; why = "the file arrived changed (git hash $have, expected $want): nothing is used" } }
  return @{ ok = $true; unreachable = $false; why = '' }
}
# A file from the machine's relay temp folder, in pieces of rmtChunk bytes (dd, no shell); verified.
function Receive-MachineFile([string]$name, [string]$remote, [string]$local) {
  if (-not (Test-RemoteTempPath $remote)) { throw "the relay may not read '$remote' on a machine" }
  $want = Get-RemoteFileHash $name $remote
  if (-not $want) { return @{ ok = $false; unreachable = $false; why = "could not read $remote on $name" } }
  $chunk = [int]$script:rmtChunk
  $ms = New-Object IO.MemoryStream
  $k = 0
  while ($true) {
    $r = Invoke-MachineWork $name @('dd', "if=$remote", "bs=$chunk", "skip=$k", 'count=1', 'status=none') 300
    if ($r.code -ne 0) { return @{ ok = $false; unreachable = (Test-MachineUnreachable $r); why = "reading $remote failed: $(Get-MachineShort ($r.err + ' ' + $r.out))" } }
    if ($r.cut) { return @{ ok = $false; unreachable = $false; why = 'hc cut a piece of the file (over 8 MB): nothing is used' } }
    $b = [byte[]]$r.bytes
    $ms.Write($b, 0, $b.Length)
    if ($b.Length -lt $chunk) { break }
    $k++
  }
  $dir = Split-Path $local -Parent
  if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [IO.File]::WriteAllBytes($local, $ms.ToArray())
  $have = Get-LocalFileHash $local
  if ($have -ne $want) { Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue; return @{ ok = $false; unreachable = $false; why = "the file arrived changed (git hash $have, expected $want): nothing is used" } }
  return @{ ok = $true; unreachable = $false; why = '' }
}
# A text file of a worktree (git-ignored relay files): @{ found; text; unreachable }.
function Read-MachineText([string]$name, [string]$remote) {
  $r = Invoke-RemoteHc @('file', 'read', '--on', $name, $remote) $null 60
  if ([int]$r.code -eq 0) { return @{ found = $true; text = [string]$r.out; unreachable = $false } }
  return @{ found = $false; text = ''; unreachable = (Test-MachineUnreachable $r) }
}

# ---------- placement: which machine takes this stage ----------
# A pack with team.json "studio" (the video team's) works on footage that never leaves this PC (D-053).
function Test-RemoteTeamAllowed([string]$team, [string]$teamDir = '') {
  if ($team -ieq 'video') { return $false }
  if ($teamDir) {
    $j = Join-Path $teamDir 'team.json'
    if (Test-Path -LiteralPath $j -PathType Leaf) {
      try { $o = [IO.File]::ReadAllText($j, [Text.Encoding]::UTF8) | ConvertFrom-Json; if ($o.PSObject.Properties['studio'] -and $null -ne $o.studio) { return $false } } catch { return $false }
    }
  }
  return $true
}
function Test-RoleListed([string]$role, [string]$kind, $list) {
  if (Get-Command Role-InList -ErrorAction SilentlyContinue) { return [bool](Role-InList $role $kind @($list)) }
  return (@($list) -contains $role -or ($kind -and @($list) -contains $kind))
}
# The machine (a Get-MachineSettings row) that takes a stage of this role, or $null = this PC. A machine counts only when
# its run-start check passed; a lane child (-LaneMachine) runs all its stages on its machine, otherwise `may: roles` and
# the role's name or kind in `roles`. $settings: tests pass the list; the run reads relay-defaults.json.
function Get-StageMachine([string]$role, [string]$kind = '', $settings = $null, [string]$team = '', [string]$teamDir = '') {
  if ($null -eq $settings) { $settings = @(Get-MachineSettings) }
  if (-not @($settings).Count) { return $null }
  if (-not (Test-RemoteTeamAllowed $team $teamDir)) { return $null }
  foreach ($m in @($settings)) {
    $ok = $script:machineOk[[string]$m.name]
    if (-not $ok -or -not $ok.ok) { continue }
    if ($script:rmtLane) { if ($m.name -ieq $script:rmtLane) { return $m }; continue }
    if ($m.may -eq 'roles' -and @($m.roles).Count -and (Test-RoleListed $role $kind $m.roles)) { return $m }
  }
  return $null
}
# Run start: every machine in the setting is checked once (read-only, relay-machines.ps1); one that is not ready is not
# used by this run, and one line says why. A lane child trusts its run relay's check. Returns the lines to say.
function Initialize-RemoteMachines([string]$folder = '', $settings = $null) {
  $said = @()
  if ($null -eq $settings) { $settings = @(Get-MachineSettings) }
  foreach ($m in @($settings)) {
    if ($script:rmtLane) { $script:machineOk[[string]$m.name] = @{ ok = ($m.name -ieq $script:rmtLane); why = 'checked by the run relay' }; continue }
    $r = $null
    try { $r = Invoke-MachineCheck ([string]$m.name) '' $folder } catch { $r = @{ exit = 3; headline = "the check failed: $($_.Exception.Message)"; steps = @() } }
    $ok = ([int]$r.exit -eq 0)
    $why = [string]$r.headline
    if (-not $ok -and @($r.steps).Count) { $why += ' First step: ' + @($r.steps)[0] }
    $script:machineOk[[string]$m.name] = @{ ok = $ok; why = $why }
    if (-not $ok) { $said += "machine $($m.name) is not used in this run: $why" } else { $said += "machine $($m.name) is ready ($($m.may))" }
  }
  return $said
}
# Lanes: the machine that takes the next lane, or $null. A `may: lanes` machine that passed its check and has a free slot
# (maxLanes, default 1; counting only its own lanes).
function Get-LaneMachineSlot($laneRecs, $settings = $null, [string]$team = '', [string]$teamDir = '') {
  if ($null -eq $settings) { $settings = @(Get-MachineSettings) }
  if (-not (Test-RemoteTeamAllowed $team $teamDir)) { return $null }
  foreach ($m in @($settings)) {
    $ok = $script:machineOk[[string]$m.name]
    if (-not $ok -or -not $ok.ok -or $m.may -ne 'lanes') { continue }
    $cap = $(if ($m.maxLanes -gt 0) { [int]$m.maxLanes } else { 1 })
    $used = @(@($laneRecs) | Where-Object { $_ -and [string]$_.machine -ieq [string]$m.name -and [string]$_.state -in @('running', 'merging') }).Count
    if ($used -lt $cap) { return $m }
  }
  return $null
}

# ---------- local git (always the real one) ----------
function Invoke-RemoteLocalGit([string]$dir, [string[]]$gitArgs, [int]$timeoutSec = 120) {
  return (Invoke-MachineProcess 'git' (@('-C', $dir) + $gitArgs) $timeoutSec)
}
function Get-RemoteLocalLines($r) { return @(([string]$r.out -split "`r?`n") | Where-Object { $_.Trim() }) }

# ---------- out: the local branch to the machine ----------
# Returns @{ ok; reason; unreachable; machine; wt; sha; branch; slug; sent }. ok $false = nothing was left half-done that
# the next stage minds; the caller runs the stage on this PC and says why. $texts: relative path under .ai/relay/ -> text,
# written into the machine's worktree (the git-ignored files a stage needs).
function Sync-StageOut($m, [string]$localDir, [int]$stage, [string]$slug, $texts = @{}) {
  $name = [string]$m.name
  $res = @{ ok = $false; reason = ''; unreachable = $false; machine = $name; wt = (Get-RemoteWorktree $m $slug); sha = ''; branch = "relay/$slug"; slug = $slug; sent = $false }
  $repo = ([string]$m.repoPath).TrimEnd('/')
  if (-not (Test-RemotePath $repo)) { $res.reason = "repoPath '$repo' of machine $name is not a plain path"; return $res }
  $tmp = Get-RemoteTemp $m
  try {
    $h = Invoke-RemoteLocalGit $localDir @('rev-parse', 'HEAD')
    if ($h.code -ne 0) { $res.reason = 'this folder has no commit to send'; return $res }
    # a merge in progress (a lane's conflict fix pass, D-087) has no commit to bundle: its first stage runs on this PC
    $mh = Invoke-RemoteLocalGit $localDir @('rev-parse', '-q', '--verify', 'MERGE_HEAD')
    if ($mh.code -eq 0) { $res.reason = 'a merge is in progress in this folder (its fix pass starts on this PC)'; return $res }
    $head = $h.out.Trim(); $res.sha = $head
    # the machine's clone must be there
    $chk = Invoke-MachineWork $name @('git', '-C', $repo, 'rev-parse', 'HEAD') 60
    if ($chk.code -ne 0) {
      $res.unreachable = (Test-MachineUnreachable $chk)
      $res.reason = $(if ($res.unreachable) { "machine $name did not answer" } else { "its clone $repo is missing or empty: $(Get-MachineShort ($chk.err + ' ' + $chk.out))" })
      return $res
    }
    # the base: what the machine already has
    $base = ''
    $lastRef = "refs/relay/machines/$name/last"
    $l = Invoke-RemoteLocalGit $localDir @('rev-parse', '--verify', '-q', "$lastRef^{commit}")
    if ($l.code -eq 0) {
      $cand = $l.out.Trim()
      $anc = Invoke-RemoteLocalGit $localDir @('merge-base', '--is-ancestor', $cand, $head)
      if ($anc.code -eq 0) { $has = Invoke-MachineWork $name @('git', '-C', $repo, 'cat-file', '-e', "$cand^{commit}") 60; if ($has.code -eq 0) { $base = $cand } }
    }
    if (-not $base) {
      $d = Invoke-RemoteLocalGit $localDir @('symbolic-ref', '-q', 'refs/remotes/origin/HEAD')
      if ($d.code -eq 0) {
        $mb = Invoke-RemoteLocalGit $localDir @('merge-base', $head, $d.out.Trim())
        if ($mb.code -eq 0) { $cand = $mb.out.Trim(); $has = Invoke-MachineWork $name @('git', '-C', $repo, 'cat-file', '-e', "$cand^{commit}") 60; if ($has.code -eq 0) { $base = $cand } }
      }
    }
    # the secret guard: names of what would travel. The bundle holds every commit of the range, so every name any of them
    # touched counts (a .env added and removed again inside the range still travels: O1), plus the end state. Names as
    # written (core.quotePath=false), any quotes git still puts around one taken off.
    $q = @('-c', 'core.quotePath=false')
    $range = $(if ($base) { "$base..$head" } else { $head })
    $hist = Invoke-RemoteLocalGit $localDir ($q + @('log', '--format=', '--name-only', '--no-renames', '-m', $range)) 300
    if ($hist.code -ne 0) { $res.reason = "could not list the files of what would be sent: $(Get-MachineShort ($hist.err + ' ' + $hist.out))"; return $res }
    $names = @(Get-RemoteLocalLines $hist)
    if ($base) { $names += Get-RemoteLocalLines (Invoke-RemoteLocalGit $localDir ($q + @('diff', '--name-only', $base, $head))) }
    else { $names += Get-RemoteLocalLines (Invoke-RemoteLocalGit $localDir ($q + @('ls-tree', '-r', '--name-only', $head))) }
    $bad = @($names | ForEach-Object { ConvertFrom-GitQuotedPath $_ } | Where-Object { Test-SecretName $_ } | Select-Object -Unique)
    if ($bad.Count) { $res.reason = "a file that looks like a secret is in what would be sent ($(($bad | Select-Object -First 3) -join ', ')): nothing is sent"; $res.secret = $true; return $res }
    # the temp folder on the machine exists (a file write makes its folders)
    $k = Send-MachineText $name "$tmp/.keep" ''
    if (-not $k.ok) { $res.unreachable = $k.unreachable; $res.reason = $k.why; return $res }
    # the bundle (nothing new = nothing to send)
    if ($base -ne $head) {
      $out = "out-$slug.bundle"
      $localBundle = Join-Path ([IO.Path]::GetTempPath()) ("relay-$([guid]::NewGuid().ToString('N').Substring(0, 8))-$out")
      try {
        [void](Invoke-RemoteLocalGit $localDir @('update-ref', "refs/relay/out/$slug", $head))
        $bargs = @('bundle', 'create', $localBundle, "refs/relay/out/$slug"); if ($base) { $bargs += "^$base" }
        $b = Invoke-RemoteLocalGit $localDir $bargs 300
        if ($b.code -ne 0) { $res.reason = "could not make the bundle: $(Get-MachineShort ($b.err + ' ' + $b.out))"; return $res }
        $s = Send-MachineFile $name $localBundle "$tmp/$out"
        if (-not $s.ok) { $res.unreachable = $s.unreachable; $res.reason = $s.why; return $res }
        $f = Invoke-MachineWork $name @('git', '-C', $repo, 'fetch', "$tmp/$out", "+refs/relay/out/$slug`:refs/relay/in/$slug") 300
        [void](Invoke-MachineWork $name @('rm', '-f', "$tmp/$out") 60)
        if ($f.code -ne 0) { $res.unreachable = (Test-MachineUnreachable $f); $res.reason = "the machine could not take the bundle: $(Get-MachineShort ($f.err + ' ' + $f.out))"; return $res }
        $res.sent = $true
      } finally { Remove-Item -LiteralPath $localBundle -Force -ErrorAction SilentlyContinue }
    }
    # the worktree: made once, then fast-forwarded (a machine that has commits we do not = stop, never reset)
    $wt = $res.wt
    $cur = Invoke-MachineWork $name @('git', '-C', $wt, 'rev-parse', 'HEAD') 60
    if ($cur.code -eq 0) {
      if ($cur.out.Trim() -ne $head) {
        $mg = Invoke-MachineWork $name @('git', '-C', $wt, 'merge', '--ff-only', $head) 120
        if ($mg.code -ne 0) { $res.unreachable = (Test-MachineUnreachable $mg); $res.reason = "the machine's worktree $wt could not fast-forward to this PC's commit (it has work this PC does not: look at it by hand): $(Get-MachineShort ($mg.err + ' ' + $mg.out))"; return $res }
      }
    } else {
      if (Test-MachineUnreachable $cur) { $res.unreachable = $true; $res.reason = "machine $name did not answer"; return $res }
      $add = Invoke-MachineWork $name @('git', '-C', $repo, 'worktree', 'add', '-B', "relay/$slug", $wt, $head) 180
      if ($add.code -ne 0) { $res.unreachable = (Test-MachineUnreachable $add); $res.reason = "could not make the worktree $wt on $name`: $(Get-MachineShort ($add.err + ' ' + $add.out))"; return $res }
    }
    # The relay's own files there stay out of git, every time (F2): on this PC .ai/relay/.gitignore = * does it, and a
    # clone or worktree on the machine has no such file, so protocol.md, the markers and the notes would be committed by
    # the leftovers' add -A (or an agent's `git add .ai`) and come back into the project.
    $gi = Send-MachineText $name "$wt/.ai/relay/.gitignore" "*`n"
    if (-not $gi.ok) { $res.unreachable = $gi.unreachable; $res.reason = $gi.why; return $res }
    # A marker of an earlier stage with this number (a lane's fix pass counts from 1 again) is not this stage's (R2).
    $rmk = Invoke-MachineWork $name @('rm', '-f', "$wt/.ai/relay/stage-$stage.done") 60
    if ($rmk.code -ne 0) { $res.unreachable = (Test-MachineUnreachable $rmk); $res.reason = "could not clear an old stage marker in $wt on ${name}: $(Get-MachineShort ($rmk.err + ' ' + $rmk.out))"; return $res }
    # git-ignored files the stage needs
    foreach ($rel in @($texts.Keys)) {
      $w = Send-MachineText $name "$wt/.ai/relay/$rel" ([string]$texts[$rel])
      if (-not $w.ok) { $res.unreachable = $w.unreachable; $res.reason = $w.why; return $res }
    }
    [void](Invoke-RemoteLocalGit $localDir @('update-ref', $lastRef, $head))
    $res.ok = $true
    return $res
  } catch {
    $res.reason = "the sync out failed: $($_.Exception.Message)"
    return $res
  }
}

# ---------- back: the machine's work to this PC ----------
# After the stage's marker (or when the stage is given up). Leftovers on the machine are committed there first unless a
# file NAME looks like a secret. Returns @{ ok; reason; unreachable; changed; sha; notes = @() }. A merge that cannot
# fast-forward is an error with the by-hand way; nothing is reset.
function Sync-StageBack($m, [string]$localDir, $out, [int]$stage) {
  $name = [string]$m.name
  $res = @{ ok = $false; reason = ''; unreachable = $false; changed = $false; sha = ''; notes = @() }
  $wt = [string]$out.wt; $slug = [string]$out.slug; $sent = [string]$out.sha
  $repo = ([string]$m.repoPath).TrimEnd('/'); $tmp = Get-RemoteTemp $m
  $handBy = "by hand: git bundle on $name in $wt (branch relay/$slug), or look at the worktree there"
  try {
    # The agent may have removed it: the relay's own files must not be in the leftovers commit (F2).
    $gi = Send-MachineText $name "$wt/.ai/relay/.gitignore" "*`n"
    if (-not $gi.ok -and $gi.unreachable) { $res.unreachable = $true; $res.reason = "machine $name did not answer ($($gi.why)); $handBy"; return $res }
    # -uall: every untracked file by its own name. Without it a new folder is one line ("?? secrets/") and the name rule
    # never sees secrets/.env inside it (F1).
    $st = Invoke-MachineWork $name @('git', '-C', $wt, 'status', '--porcelain', '-uall') 120
    if ($st.code -ne 0) { $res.unreachable = (Test-MachineUnreachable $st); $res.reason = "could not look at $wt on ${name}: $(Get-MachineShort ($st.err + ' ' + $st.out)); $handBy"; return $res }
    if ($st.cut) {
      $res.notes += "The list of uncommitted files on $name was too long to read whole. Leftovers were NOT committed and stay in $wt."
    } elseif (([string]$st.out).Trim()) {
      $lines = @(([string]$st.out -split "`r?`n") | Where-Object { $_.Trim() })
      $unreadable = $false
      $paths = @(foreach ($line in $lines) {
        $pathText = $line.Substring([math]::Min(3, $line.Length))
        if ($line -match '^([RC].|.[RC]) ') {
          # Git quotes each side independently. Only an arrow outside the first path separates the two names.
          if ($pathText -cmatch '^("(?:[^"\\]|\\.)*"|[^"]+?) -> (.+)$') {
            ConvertFrom-GitQuotedPath $Matches[1]
            ConvertFrom-GitQuotedPath $Matches[2]
          } else { $unreadable = $true }
        } else { ConvertFrom-GitQuotedPath $pathText }
      })
      $bad = @($paths | Where-Object { Test-SecretName $_ })
      $own = @($paths | Where-Object { $_ -like '.ai/relay/*' })
      if ($unreadable) { $res.notes += "$($lines.Count) uncommitted file(s) stay on $name in $wt, NOT committed: a rename or copy could not be read" }
      elseif ($bad.Count) { $res.notes += "$($lines.Count) uncommitted file(s) stay on $name in $wt, NOT committed: a name looks like a secret ($(($bad | Select-Object -First 3) -join ', '))" }
      elseif ($own.Count) { $res.notes += "$($lines.Count) uncommitted file(s) stay on $name in $wt, NOT committed: the relay's own files there are not ignored ($(($own | Select-Object -First 2) -join ', ')$(if (-not $gi.ok) { "; $($gi.why)" }))" }
      else {
        $ad = Invoke-MachineWork $name @('git', '-C', $wt, 'add', '-A') 120
        $cm = Invoke-MachineWork $name @('git', '-C', $wt, '-c', 'user.name=ai-relay', '-c', 'user.email=ai@localhost', 'commit', '-m', "[relay] stage $stage leftovers on $name", '-q') 120
        if ($ad.code -eq 0 -and $cm.code -eq 0) { $res.notes += "$($lines.Count) leftover file(s) were committed on $name as '[relay] stage $stage leftovers on $name'" }
        else { $res.notes += "$($lines.Count) uncommitted file(s) stay on $name in ${wt}: committing them failed ($(Get-MachineShort ($cm.err + ' ' + $cm.out)))" }
      }
    }
    $h = Invoke-MachineWork $name @('git', '-C', $wt, 'rev-parse', 'HEAD') 60
    if ($h.code -ne 0) { $res.unreachable = (Test-MachineUnreachable $h); $res.reason = "could not read the head of $wt on $name; $handBy"; return $res }
    $remoteHead = $h.out.Trim()
    if ($remoteHead -eq $sent) { $res.ok = $true; $res.sha = $sent; return $res }
    $back = "back-$slug.bundle"
    $localBundle = Join-Path ([IO.Path]::GetTempPath()) ("relay-$([guid]::NewGuid().ToString('N').Substring(0, 8))-$back")
    try {
      $b = Invoke-MachineWork $name @('git', '-C', $wt, 'bundle', 'create', "$tmp/$back", "relay/$slug", "^$sent") 300
      if ($b.code -ne 0) { $res.unreachable = (Test-MachineUnreachable $b); $res.reason = "could not bundle the stage's commits on ${name}: $(Get-MachineShort ($b.err + ' ' + $b.out)); $handBy"; return $res }
      $r = Receive-MachineFile $name "$tmp/$back" $localBundle
      [void](Invoke-MachineWork $name @('rm', '-f', "$tmp/$back") 60)
      if (-not $r.ok) { $res.unreachable = $r.unreachable; $res.reason = "$($r.why); $handBy"; return $res }
      $dst = "refs/relay/in/$name/$slug"
      $f = Invoke-RemoteLocalGit $localDir @('fetch', $localBundle, "+refs/heads/relay/$slug`:$dst") 300   # (+: the relay's own ref, D-090)
      if ($f.code -ne 0) { $res.reason = "this PC could not take the bundle: $(Get-MachineShort ($f.err + ' ' + $f.out)); $handBy"; return $res }
    } finally { Remove-Item -LiteralPath $localBundle -Force -ErrorAction SilentlyContinue }
    $n = Invoke-RemoteLocalGit $localDir @('rev-parse', $dst)
    $new = $n.out.Trim()
    $mg = Invoke-RemoteLocalGit $localDir @('merge', '--ff-only', $new) 180
    if ($mg.code -ne 0) {
      $res.reason = "the machine's commits could not fast-forward this folder ($(Get-MachineShort ($mg.err + ' ' + $mg.out))); they are kept as $dst here: git -C <folder> merge $dst, or $handBy"
      return $res
    }
    [void](Invoke-RemoteLocalGit $localDir @('update-ref', "refs/relay/machines/$name/last", $new))
    $res.ok = $true; $res.changed = $true; $res.sha = $new
    return $res
  } catch {
    $res.reason = "the sync back failed: $($_.Exception.Message); $handBy"
    return $res
  }
}
# The remote worktree goes with its lane or run (never --force: a dirty one is kept and said). @{ removed; why }.
function Remove-RemoteWorktree($m, [string]$slug) {
  $name = [string]$m.name; $repo = ([string]$m.repoPath).TrimEnd('/'); $wt = Get-RemoteWorktree $m $slug
  $st = Invoke-MachineWork $name @('git', '-C', $wt, 'status', '--porcelain') 60
  if ($st.code -ne 0) { return @{ removed = (-not (Test-MachineUnreachable $st)); why = $(if (Test-MachineUnreachable $st) { "machine $name did not answer" } else { '' }) } }
  if ([string]$st.out.Trim()) { return @{ removed = $false; why = "$wt on $name has uncommitted work: kept" } }
  $r = Invoke-MachineWork $name @('git', '-C', $repo, 'worktree', 'remove', $wt) 120
  if ($r.code -ne 0) { return @{ removed = $false; why = "could not remove $wt on ${name}: $(Get-MachineShort ($r.err + ' ' + $r.out))" } }
  return @{ removed = $true; why = '' }
}

# ---------- the agent on the machine ----------
# The plain argv of an agent for a machine: the program by its bare name (the machine's own PATH), nothing that names a
# file of this PC (claude's --settings status line), then the first message. Claude and Codex only.
function Get-RemoteAgentArgv([string]$agent, $argv, [string]$msg) {
  $a = @($argv | ForEach-Object { [string]$_ })
  if (-not $a.Count) { return @() }
  $out = @($(if ($agent -eq 'codex') { 'codex' } else { 'claude' }))
  for ($i = 1; $i -lt $a.Count; $i++) {
    if ($a[$i] -eq '--settings') { $i++; continue }
    $out += $a[$i]
  }
  return @($out + @($msg))
}
# True when the text names a path of this PC (a drive letter): such a message must not go to a machine.
function Test-LocalPathInText([string]$text) { return ([string]$text -match '(?i)(^|[\s"''(])[A-Z]:\\') }
# $text with every path in $map (local path -> text there) replaced.
function Convert-MessageForMachine([string]$text, $map) {
  $t = [string]$text
  foreach ($k in @($map.Keys | Sort-Object { $_.Length } -Descending)) { if ($k) { $t = $t.Replace([string]$k, [string]$map[$k]) } }
  return $t
}
# The terminal address ("vps/t3") in what `hc run --bg --on --json` printed, or ''.
function Get-RemoteAddress([string]$text) {
  try { $o = $text | ConvertFrom-Json; foreach ($p in @('address', 'terminal', 'id')) { if ($o.PSObject.Properties[$p] -and [string]$o.$p -match '/t\d+$') { return [string]$o.$p } } } catch { }
  $m = [regex]::Match([string]$text, '[A-Za-z0-9._-]+/t\d+')
  if ($m.Success) { return $m.Value }
  return ''
}
# Starts the agent. @{ ok; terminal; unreachable; why }.
function Start-RemoteStage($m, [string]$wt, [string[]]$argv, [string]$termName, [string[]]$labels) {
  $name = [string]$m.name
  if (-not (Test-RemotePath $wt)) { return @{ ok = $false; terminal = ''; unreachable = $false; why = "worktree '$wt' is not a plain path" } }
  $a = @('run', '--bg', '--json', '--on', $name, '--cwd', $wt, '--name', $termName)
  foreach ($l in @($labels)) { if ($l) { $a += @('--label', $l) } }
  $a += @('--outlive-parent', '--no-notify', '--') + @($argv)
  $r = Invoke-RemoteHc $a $null 180
  if ([int]$r.code -ne 0) { return @{ ok = $false; terminal = ''; unreachable = (Test-MachineUnreachable $r); why = "hc run --on $name failed: $(Get-MachineShort ($r.err + ' ' + $r.out))" } }
  $addr = Get-RemoteAddress $r.out
  if (-not $addr) { return @{ ok = $false; terminal = ''; unreachable = $false; why = "hc run --on $name gave no terminal address ($(Get-MachineShort $r.out))" } }
  return @{ ok = $true; terminal = $addr; unreachable = $false; why = '' }
}
# Ends the stage's terminal on the machine (kill, then remove). Only an address of the form machine/tN.
function Stop-RemoteTerminal([string]$terminal) {
  if ($terminal -notmatch '^[A-Za-z0-9._-]+/t\d+$') { return 'not a remote terminal: left alone' }
  $k = Invoke-RemoteHc @('kill', $terminal) $null 60
  $r = Invoke-RemoteHc @('rm', $terminal) $null 60
  if ([int]$k.code -ne 0 -and [int]$r.code -ne 0) { return "could not end $terminal ($(Get-MachineShort ($k.err + ' ' + $k.out)))" }
  return "ended $terminal on its machine"
}

# What a stage needs on the machine, then its start. $c: folder, stage, role, agent, argv (the plain agent argv), msg, slug,
# termName, labels, protocolPath, charterPath, orgPaths, task, lane. The stage message has every path of this PC replaced by
# a copy under .ai/relay/ there (this machine has no global protocol, charter or org.md), and a message that still names a
# drive letter does not go. Returns @{ ok; reason; terminal; out; msg }.
function Start-StageOnMachine($m, $c) {
  $texts = @{}; $map = @{}
  $read = { param($p) try { if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) } } catch { }; return $null }
  $pt = & $read $c.protocolPath
  if ($null -eq $pt) { return @{ ok = $false; reason = 'the shared protocol file (AI-PROTOCOL.md) was not found to copy' } }
  $texts['protocol.md'] = $pt
  if ($c.charterPath) { $ct = & $read $c.charterPath; if ($null -ne $ct) { $texts['charter.md'] = $ct; $map[[string]$c.charterPath] = '.ai/relay/charter.md' } }
  $orgText = ''
  foreach ($op in @($c.orgPaths | Where-Object { $_ })) { $ot = & $read $op; if ($null -ne $ot) { $orgText += "# $(Split-Path $op -Leaf)`n$ot`n"; $map[[string]$op] = '.ai/relay/org.md' } }
  if ($orgText) { $texts['org.md'] = $orgText }
  # a multi-team queue's stage message names the handoff format in the relay's own docs\teams.md: the machine gets a copy
  $kit = $(if ($script:relayHome) { [string]$script:relayHome } else { [string]$PSScriptRoot })
  $teamsDoc = Join-Path $kit 'docs\teams.md'
  if (([string]$c.msg).Contains($teamsDoc)) { $tt = & $read $teamsDoc; if ($null -ne $tt) { $texts['teams.md'] = $tt; $map[$teamsDoc] = '.ai/relay/teams.md' } }
  if ($c.lane -and $c.task) {
    $np = Join-Path ([string]$c.folder) ".ai\relay\lanes\$($c.task).md"
    $nt = & $read $np
    if ($null -ne $nt) { $texts["lanes/$($c.task).md"] = $nt }
  }
  $msg = Convert-MessageForMachine ([string]$c.msg) $map
  $msg = "This machine has no global protocol file: the shared project protocol is in .ai/relay/protocol.md (read it first, as your global rules). " + $msg
  $argv = Get-RemoteAgentArgv ([string]$c.agent) @($c.argv) $msg
  if (Test-LocalPathInText ($argv -join ' ')) {
    $hit = [regex]::Match(($argv -join ' '), '(?i)[A-Z]:\\[^\s"'']{0,60}').Value
    return @{ ok = $false; reason = "its message or arguments name a path of this PC ($hit) that a machine cannot read" }
  }
  $out = Sync-StageOut $m ([string]$c.folder) ([int]$c.stage) ([string]$c.slug) $texts
  if (-not $out.ok) { return @{ ok = $false; reason = [string]$out.reason; out = $out } }
  $s = Start-RemoteStage $m ([string]$out.wt) $argv ([string]$c.termName) @($c.labels)
  if (-not $s.ok) { return @{ ok = $false; reason = [string]$s.why; out = $out } }
  return @{ ok = $true; reason = ''; terminal = [string]$s.terminal; out = $out; msg = $msg }
}

# ---------- watching it ----------
# @{ found; text; unreachable; ended } : the stage's marker on the machine; 'ended' = its terminal finished twice in a row
# without one (the agent quit). Asks at most every 30 seconds unless $force.
function Test-RemoteMarker($m, $out, [int]$i, [string]$terminal, [switch]$Force) {
  if (-not $Force -and ((Get-Date) - $script:rmtMarkerAt).TotalSeconds -lt 30) { return @{ found = $false; text = ''; unreachable = $false; ended = $false; asked = $false } }
  $script:rmtMarkerAt = Get-Date
  $r = Read-MachineText ([string]$m.name) "$($out.wt)/.ai/relay/stage-$i.done"
  if ($r.found) { return @{ found = $true; text = $r.text; unreachable = $false; ended = $false; asked = $true } }
  if ($r.unreachable) { return @{ found = $false; text = ''; unreachable = $true; ended = $false; asked = $true } }
  $ended = $false
  if ($terminal -match '/t\d+$') {
    $g = Invoke-RemoteHc @('get', $terminal, '--json') $null 30
    if (Test-MachineUnreachable $g) { return @{ found = $false; text = ''; unreachable = $true; ended = $false; asked = $true } }
    $state = ''; try { $state = [string](($g.out | ConvertFrom-Json).state) } catch { }
    if ($state -eq 'finished' -or [int]$g.code -eq 3) { $script:rmtEnded++ } else { $script:rmtEnded = 0 }
    $ended = ($script:rmtEnded -ge 2)
  }
  return @{ found = $false; text = ''; unreachable = $false; ended = $ended; asked = $true }
}
# What a resumed run does with a stage that ran on a machine (T-045): 'done' (its marker is there), 'live' (its terminal
# runs, or the machine cannot be asked right now: wait) or 'gone'.
function Get-RemoteAdoptState($m, $out, [int]$i, [string]$terminal) {
  $mk = Test-RemoteMarker $m $out $i $terminal -Force
  if ($mk.found) { return @{ state = 'done'; text = $mk.text } }
  if ($mk.unreachable) { return @{ state = 'live'; text = '' } }
  $g = Invoke-RemoteHc @('get', $terminal, '--json') $null 30
  if ([int]$g.code -eq 0) { $s = ''; try { $s = [string](($g.out | ConvertFrom-Json).state) } catch { }; if ($s -eq 'live') { return @{ state = 'live'; text = '' } } }
  if (Test-MachineUnreachable $g) { return @{ state = 'live'; text = '' } }
  return @{ state = 'gone'; text = '' }
}
# The text of the line that says what to do by hand when a stage on a machine cannot be brought back.
function Get-RemoteByHandNote($out) {
  return "stage on machine $($out.machine): worktree $($out.wt), branch relay/$($out.slug), sent commit $($out.sha). By hand: ask the machine for its commits (git -C $($out.wt) log $($out.sha)..HEAD), or run: hc exec --on $($out.machine) -- git -C $($out.wt) bundle create <file> relay/$($out.slug) ^$($out.sha)   (docs/machines.md)"
}
