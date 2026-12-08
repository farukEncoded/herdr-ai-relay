# relay-machines.ps1 - other computers Herdr can reach (T-043, D-077, D-080): the `machines` setting, `relay machine list`
# and the read-only `relay machine check <name>`. Functions only: loading this file does nothing by itself (ai-relay.ps1,
# bin\machine-args.ps1 and the tests dot-source it).
#
# Nothing runs on a machine from here except a fixed list of read-only questions (Get-MachineAllowedCommands): versions,
# disk and RAM, and "is this folder a git clone". `hc exec --on` is the only way in. Nothing is installed or written
# there, no auth file or token is read, and a git remote is shown without any user:password part. Stages that run on a
# machine are T-050 (relay-remote.ps1, its own second allow list); this file only says whether a machine could take them.
# Tests set $script:mchHcStub / $script:mchLocalStub (scriptblocks) so no real hc or git is called.
# Exit codes of `relay machine check`: 0 ready, 1 usage, 2 something required is missing, 3 the machine is not added /
# needs a login / does not answer (or hc is missing).
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

$script:mchMinDiskGB = 5
$script:mchLog = New-Object System.Collections.ArrayList   # every command sent to a machine this process (tests grep it)

# ---------- the setting ----------
# The machines of relay-defaults.json as plain objects: name, may (lanes | roles), roles, maxLanes (0 = not set),
# repoPath. A broken or missing file gives none: `relay config validate` is where mistakes are told.
function Get-MachineSettings([string]$homeDir = '') {
  if (-not $homeDir) { $homeDir = $PSScriptRoot }
  $path = Join-Path $homeDir 'relay-defaults.json'
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @() }
  try { $json = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return @() }
  if ($null -eq $json -or -not ($json.PSObject.Properties.Name -contains 'machines')) { return @() }
  $out = @()
  foreach ($m in @($json.machines)) {
    if ($null -eq $m -or -not ($m -is [System.Management.Automation.PSCustomObject])) { continue }
    $p = $m.PSObject.Properties
    $name = if ($p['name'] -and $m.name -is [string]) { $m.name.Trim() } else { '' }
    if (-not $name) { continue }
    $may = if ($p['may'] -and $m.may -is [string] -and $m.may.Trim()) { $m.may.Trim().ToLower() } else { 'lanes' }
    $roles = @(); if ($p['roles']) { $roles = @(@($m.roles) | Where-Object { $_ -is [string] -and $_.Trim() } | ForEach-Object { $_.Trim() }) }
    $max = 0; if ($p['maxLanes'] -and ($m.maxLanes -is [int] -or $m.maxLanes -is [long])) { $max = [int]$m.maxLanes }
    $repo = if ($p['repoPath'] -and $m.repoPath -is [string]) { $m.repoPath.Trim() } else { '' }
    $out += [pscustomobject]@{ name = $name; may = $may; roles = $roles; maxLanes = $max; repoPath = $repo }
  }
  return $out
}

# ---------- hc and git, the only two programs this file starts ----------
function Quote-MachineArg([string]$a) {
  if ($a -eq '') { return '""' }
  if ($a -notmatch '[\s"]') { return $a }
  $s = $a -replace '(\\*)"', '$1$1\"'
  $s = $s -replace '(\\+)$', '$1$1'
  return '"' + $s + '"'
}

# @{ code; out; err }. code -1: the program could not be started or did not finish in time.
function Invoke-MachineProcess([string]$exe, [string[]]$argv, [int]$timeoutSec = 60) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $exe
  $psi.Arguments = (@($argv | ForEach-Object { Quote-MachineArg ([string]$_) }) -join ' ')
  $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
  $psi.StandardOutputEncoding = [Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
  $p = New-Object System.Diagnostics.Process
  $p.StartInfo = $psi
  try { [void]$p.Start() } catch { return @{ code = -1; out = ''; err = "could not start ${exe}: $($_.Exception.Message)" } }
  try {
    $p.StandardInput.Close()
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($timeoutSec * 1000)) {
      try { $p.Kill() } catch { }
      return @{ code = -1; out = ''; err = "no answer within $timeoutSec seconds" }
    }
    [void]$p.WaitForExit()
    return @{ code = $p.ExitCode; out = [string]$o.Result; err = [string]$e.Result }
  } finally { $p.Dispose() }
}

function Invoke-MachineHc([string[]]$hcArgs, [int]$timeoutSec = 60) {
  if ($script:mchHcStub) { return (& $script:mchHcStub $hcArgs) }
  $cmd = Get-Command hc -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $cmd) { return @{ code = -1; out = ''; err = 'hc (herdr-core) was not found on PATH' } }
  return (Invoke-MachineProcess $cmd.Source $hcArgs $timeoutSec)
}

function Invoke-MachineLocalGit([string[]]$gitArgs) {
  if ($script:mchLocalStub) { return (& $script:mchLocalStub $gitArgs) }
  return (Invoke-MachineProcess 'git' $gitArgs 20)
}

# ---------- the allow list ----------
# The only questions the check may put to a machine. A path must be plain (no option-looking start, no shell characters).
# T-050 (N1 of T-043): no space either, so a path is always one plain word (docs/machines.md says so).
function Test-MachinePath([string]$p) { return ($p -match '^[A-Za-z0-9_@%+=:,./-]+$' -and -not $p.StartsWith('-') -and $p -notmatch '(^|/)\.\.(/|$)') }

function Test-MachineCommandAllowed([string[]]$argv) {
  $a = @($argv)
  $line = $a -join ' '
  if ($line -in @('uname -sm', 'git --version', 'claude --version', 'codex --version', 'node --version', 'pwsh --version', 'free -m', 'df -Pk .')) { return $true }
  if ($a.Count -eq 3 -and $a[0] -eq 'df' -and $a[1] -eq '-Pk' -and (Test-MachinePath $a[2])) { return $true }
  if ($a.Count -ge 4 -and $a[0] -eq 'git' -and $a[1] -eq '-C' -and (Test-MachinePath $a[2])) {
    $rest = @($a[3..($a.Count - 1)]) -join ' '
    if ($rest -in @('rev-parse --is-inside-work-tree', 'remote get-url origin')) { return $true }
  }
  return $false
}

# Runs one allowed command on a machine. @{ code; out; err }. A command outside the list throws: that is a bug here.
function Invoke-MachineExec([string]$name, [string[]]$argv, [int]$timeoutSec = 30) {
  if (-not (Test-MachineCommandAllowed $argv)) { throw "relay machine check may not run '$($argv -join ' ')' on a machine" }
  [void]$script:mchLog.Add("$name`: $($argv -join ' ')")
  return (Invoke-MachineHc (@('exec', '--on', $name, '--timeout', [string]$timeoutSec, '--') + $argv) ($timeoutSec + 15))
}

# ---------- what Herdr knows ----------
# @{ ok; error; machines = @(@{ name; status; needsLogin; raw }) }. `hc machine ls` is empty on a PC with no machine.
function Get-MachineKnown {
  $r = Invoke-MachineHc @('machine', 'ls', '--json') 20
  if ($r.code -ne 0) { return @{ ok = $false; error = (Get-MachineShort ($r.err + ' ' + $r.out)); machines = @() } }
  $list = @()
  try {
    $j = $r.out | ConvertFrom-Json
    $arr = if ($j -is [System.Management.Automation.PSCustomObject] -and $j.PSObject.Properties['machines']) { @($j.machines) } else { @($j) }
    foreach ($m in $arr) {
      if ($null -eq $m) { continue }
      $nm = if ($m -is [string]) { $m } elseif ($m.PSObject.Properties['name']) { [string]$m.name } else { '' }
      if (-not $nm) { continue }
      $raw = if ($m -is [string]) { $m } else { ($m | ConvertTo-Json -Depth 4 -Compress) }
      $st = ''
      if ($m -isnot [string]) { foreach ($k in @('status', 'state')) { if ($m.PSObject.Properties[$k] -and $m.$k) { $st = [string]$m.$k; break } } }
      $list += @{ name = $nm; status = $st; needsLogin = ($raw -match 'needs_login'); raw = $raw }
    }
  } catch { return @{ ok = $false; error = 'hc machine ls gave an answer this relay cannot read'; machines = @() } }
  return @{ ok = $true; error = ''; machines = $list }
}

# One line of text, at most 160 characters.
function Get-MachineShort([string]$s) {
  $t = (([string]$s) -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
  if ($null -eq $t) { return '' }
  $t = $t.Trim()
  if ($t.Length -gt 160) { $t = $t.Substring(0, 160) + '...' }
  return $t
}

# A git remote reduced to host/path: no scheme, no user or password (a remote can carry a token), no .git. Also the form
# in which two remotes are compared.
function ConvertTo-MachineRepoId([string]$url) {
  $u = ([string]$url).Trim().Replace('\', '/')
  if (-not $u) { return '' }
  if ($u -match '^[A-Za-z][A-Za-z0-9+.-]*://') { $u = $u -replace '^[A-Za-z][A-Za-z0-9+.-]*://([^/@]*@)?', '' }
  else { $u = $u -replace '^[^@/:]+@', ''; $u = $u -replace '^([^/:]+):(?!/)', '$1/' }
  $u = $u.TrimEnd('/') -replace '\.git$', ''
  return $u.ToLower()
}

# ---------- the check ----------
function New-MachineItem([string]$id, [string]$label, [string]$status, [string]$detail, [string[]]$steps = @()) {
  return [pscustomobject]@{ id = $id; label = $label; status = $status; detail = $detail; steps = @($steps) }
}

# The first line of a version output ("git version 2.43.0"), or ''.
function Get-MachineVersion($r) { if ($r.code -eq 0) { return (Get-MachineShort $r.out) } return '' }

# @{ name; configured; answering; ready; exit; headline; items; steps; settings }
# $folder: this PC's project folder; its origin is compared with the clone on the machine ('' = not compared).
function Invoke-MachineCheck([string]$name, [string]$homeDir = '', [string]$folder = '') {
  $settings = @(Get-MachineSettings $homeDir | Where-Object { $_.name -ieq $name } | Select-Object -First 1)
  $cfg = if ($settings.Count) { $settings[0] } else { $null }
  $res = [ordered]@{ name = $name; configured = [bool]$cfg; answering = $false; ready = $false; exit = 3; headline = ''; items = @(); steps = @(); settings = $cfg }
  $stop = { param($line, $steps) $res.headline = $line; $res.steps = @($steps); return $res }

  $known = Get-MachineKnown
  if (-not $known.ok) {
    return (& $stop "Cannot ask Herdr about machines: $($known.error)." @('Install or start herdr-core, then run: hc machine ls'))
  }
  $hit = @($known.machines | Where-Object { $_.name -ieq $name } | Select-Object -First 1)
  if (-not $hit.Count) {
    return (& $stop "Machine '$name' is not added to Herdr here (hc machine ls does not list it)." @("Add it: hc machine add <ssh target> --name $name   (docs/machines.md, step 3)"))
  }
  if ($hit[0].needsLogin) {
    return (& $stop "Machine '$name' needs a login again." @("Log in: hc machine login $name   (type the password or code yourself)"))
  }
  $probe = Invoke-MachineExec $name @('uname', '-sm') 20
  if ($probe.code -ne 0) {
    $why = Get-MachineShort ($probe.err + ' ' + $probe.out)
    return (& $stop "Machine '$name' did not answer$(if ($why) { ": $why" })." @("Look at it: hc machine ls", "Log in again if it says needs_login: hc machine login $name", 'Try the same ssh target by hand from a terminal on this PC'))
  }
  $res.answering = $true
  $res.exit = 0
  $items = New-Object System.Collections.ArrayList
  $os = Get-MachineShort $probe.out
  [void]$items.Add((New-MachineItem 'answers' 'answers' 'ok' $os))
  if ($os -notmatch '^Linux') { [void]$items.Add((New-MachineItem 'os' 'system' 'info' "found '$os'; docs/machines.md is written for Ubuntu/Linux")) }
  if ($cfg) { [void]$items.Add((New-MachineItem 'configured' 'in machines setting' 'ok' "may $($cfg.may)$(if ($cfg.maxLanes) { ", maxLanes $($cfg.maxLanes)" })")) }
  else { [void]$items.Add((New-MachineItem 'configured' 'in machines setting' 'info' 'not listed yet: relay config set machines -ValueFile <file> (docs/machines.md, step 6)')) }

  $tool = {
    param($id, $cmd, [bool]$required, $stepIfMissing)
    $r = Invoke-MachineExec $name @($cmd, '--version')
    $v = Get-MachineVersion $r
    if ($v) { [void]$items.Add((New-MachineItem $id $id 'ok' $v)) }
    elseif ($required) { [void]$items.Add((New-MachineItem $id $id 'missing' 'not found' @($stepIfMissing))) }
    else { [void]$items.Add((New-MachineItem $id $id 'optional' 'not found (not needed unless said below)' @())) }
  }
  # T-050 (R2 of T-043): a tool that is installed but not found is usually not on the PATH hc gives its commands: on Linux hc
  # takes it from the non-interactive login shell (~/.profile; ~/.bashrc is not read), so an nvm-only setup is missed.
  $pathNote = ' If it is installed already, it is not on the PATH hc uses (the login shell''s ~/.profile, not ~/.bashrc): add its folder in ~/.profile (for nvm, its two lines), then run the check again.'
  & $tool 'git' 'git' $true ('Install git on the machine: sudo apt install git.' + $pathNote)
  & $tool 'claude' 'claude' $true ('Install Claude Code on the machine and log in there yourself (run claude once in a terminal on it). The relay never reads its login.' + $pathNote)
  & $tool 'codex' 'codex' $false ''
  & $tool 'node' 'node' $true ('Install node on the machine (version 20 or newer): see docs/machines.md, step 5.' + $pathNote)
  & $tool 'pwsh' 'pwsh' $false ''

  # Disk: free space where the clone lives (or in the home folder).
  $at = if ($cfg -and $cfg.repoPath -and (Test-MachinePath $cfg.repoPath)) { $cfg.repoPath } else { '.' }
  $df = if ($at -eq '.') { Invoke-MachineExec $name @('df', '-Pk', '.') } else { Invoke-MachineExec $name @('df', '-Pk', $at) }
  # T-050 (R1 of T-043): a clone that is not made yet has no folder to measure: the home folder's disk is the disk it will use.
  if ($df.code -ne 0 -and $at -ne '.') { $df = Invoke-MachineExec $name @('df', '-Pk', '.') }
  $freeGB = $null
  if ($df.code -eq 0) {
    $row = @(($df.out -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
    $cols = @(([string]$row[0]).Trim() -split '\s+')
    if ($cols.Count -ge 4 -and $cols[3] -match '^\d+$') { $freeGB = [math]::Round(([double]$cols[3]) / 1048576, 1) }
  }
  if ($null -eq $freeGB) { [void]$items.Add((New-MachineItem 'disk' 'free disk' 'missing' 'could not read it' @("Check free space by hand on the machine (df -h); the relay wants at least $($script:mchMinDiskGB) GB"))) }
  elseif ($freeGB -lt $script:mchMinDiskGB) { [void]$items.Add((New-MachineItem 'disk' 'free disk' 'missing' "$freeGB GB free" @("Free disk space on the machine: at least $($script:mchMinDiskGB) GB (it has $freeGB GB)"))) }
  else { [void]$items.Add((New-MachineItem 'disk' 'free disk' 'ok' "$freeGB GB free")) }

  # RAM: 1 GB for the machine itself and 1 GB for each lane it may run.
  $lanes = if ($cfg -and $cfg.maxLanes -gt 0) { $cfg.maxLanes } else { 1 }
  $needMB = 1024 + 1024 * $lanes
  $fr = Invoke-MachineExec $name @('free', '-m')
  $availMB = $null
  if ($fr.code -eq 0) {
    $mem = @(($fr.out -split "`r?`n") | Where-Object { $_ -match '^\s*Mem:' } | Select-Object -First 1)
    if ($mem.Count) { $c = @(([string]$mem[0]).Trim() -split '\s+'); if ($c.Count -ge 7 -and $c[6] -match '^\d+$') { $availMB = [int]$c[6] } elseif ($c.Count -ge 4 -and $c[3] -match '^\d+$') { $availMB = [int]$c[3] } }
  }
  $gb = { param($mb) [math]::Round($mb / 1024.0, 1) }
  if ($null -eq $availMB) { [void]$items.Add((New-MachineItem 'ram' 'free RAM' 'missing' 'could not read it' @('Check memory by hand on the machine (free -m)'))) }
  elseif ($availMB -lt $needMB) { [void]$items.Add((New-MachineItem 'ram' 'free RAM' 'missing' "$(& $gb $availMB) GB available, $(& $gb $needMB) GB wanted for $lanes lane(s)" @("Free memory on the machine or lower maxLanes: it has $(& $gb $availMB) GB available, $lanes lane(s) want $(& $gb $needMB) GB"))) }
  else { [void]$items.Add((New-MachineItem 'ram' 'free RAM' 'ok' "$(& $gb $availMB) GB available (wanted $(& $gb $needMB) GB for $lanes lane(s))")) }

  # The clone: it exists, is a git work tree, and has the same origin as this project.
  if (-not $cfg) {
    [void]$items.Add((New-MachineItem 'repo' 'project clone' 'info' 'not checked: the machine has no repoPath in the machines setting yet'))
  } elseif (-not $cfg.repoPath) {
    [void]$items.Add((New-MachineItem 'repo' 'project clone' 'missing' 'no repoPath set' @("Say where the clone is: set repoPath for '$name' in the machines setting (docs/machines.md, step 6)")))
  } elseif (-not (Test-MachinePath $cfg.repoPath)) {
    [void]$items.Add((New-MachineItem 'repo' 'project clone' 'missing' "repoPath '$($cfg.repoPath)' has characters the check does not accept" @('Use a plain path, such as /home/you/projects/app')))
  } else {
    $wt = Invoke-MachineExec $name @('git', '-C', $cfg.repoPath, 'rev-parse', '--is-inside-work-tree')
    if ($wt.code -ne 0 -or (Get-MachineShort $wt.out) -ne 'true') {
      [void]$items.Add((New-MachineItem 'repo' 'project clone' 'missing' "$($cfg.repoPath) is not a git clone" @("On the machine: git clone <the project's remote> $($cfg.repoPath)   (use a remote the machine can read: its own ssh key or an https URL; the relay never copies keys)")))
    } else {
      $there = Invoke-MachineExec $name @('git', '-C', $cfg.repoPath, 'remote', 'get-url', 'origin')
      $thereId = if ($there.code -eq 0) { ConvertTo-MachineRepoId (Get-MachineShort $there.out) } else { '' }
      $hereId = ''
      if ($folder) { $h = Invoke-MachineLocalGit @('-C', $folder, 'remote', 'get-url', 'origin'); if ($h.code -eq 0) { $hereId = ConvertTo-MachineRepoId (Get-MachineShort $h.out) } }
      if (-not $thereId) { [void]$items.Add((New-MachineItem 'repo' 'project clone' 'missing' "$($cfg.repoPath) is a git folder with no origin" @("On the machine: git -C $($cfg.repoPath) remote add origin <the project's remote>"))) }
      elseif (-not $folder) { [void]$items.Add((New-MachineItem 'repo' 'project clone' 'ok' "$($cfg.repoPath), origin $thereId (not compared: no project folder given, use -Folder)")) }
      elseif (-not $hereId) { [void]$items.Add((New-MachineItem 'repo' 'project clone' 'ok' "$($cfg.repoPath), origin $thereId (not compared: this project has no origin)")) }
      elseif ($hereId -ne $thereId) { [void]$items.Add((New-MachineItem 'repo' 'project clone' 'missing' "origin there is $thereId, here $hereId" @("Point the clone at the same remote: git -C $($cfg.repoPath) remote set-url origin <this project's remote>"))) }
      else { [void]$items.Add((New-MachineItem 'repo' 'project clone' 'ok' "$($cfg.repoPath), same origin ($thereId)")) }
    }
  }

  $res.items = @($items.ToArray())
  $res.steps = @($res.items | Where-Object { $_.status -eq 'missing' } | ForEach-Object { $_.steps })
  $res.ready = (-not @($res.items | Where-Object { $_.status -eq 'missing' }).Count)
  $res.exit = $(if ($res.ready) { 0 } else { 2 })
  $res.headline = $(if ($res.ready) { "Machine '$name' is ready to take relay work." } else { "Machine '$name' answers, but is not ready: $(@($res.items | Where-Object { $_.status -eq 'missing' }).Count) thing(s) missing." })
  return $res
}

function Format-MachineCheck($r) {
  $lines = @($r.headline)
  foreach ($i in @($r.items)) {
    $tag = switch ($i.status) { 'ok' { 'ok      ' } 'missing' { 'MISSING ' } 'optional' { 'optional' } default { 'note    ' } }
    $lines += ("  {0} {1,-20} {2}" -f $tag, $i.label, $i.detail)
  }
  if (@($r.steps).Count) {
    $lines += ''
    $lines += 'To do:'
    $n = 0; foreach ($s in @($r.steps)) { $n++; $lines += "  $n. $s" }
  }
  return ($lines -join "`n")
}

# ---------- list ----------
# @{ hcOk; hcError; configured = @(...); unlisted = @(names Herdr has that the setting lacks) }
function Get-MachineListReport([string]$homeDir = '') {
  $known = Get-MachineKnown
  $cfg = @(Get-MachineSettings $homeDir)
  $rows = @()
  foreach ($c in $cfg) {
    $k = @($known.machines | Where-Object { $_.name -ieq $c.name } | Select-Object -First 1)
    $rows += [pscustomobject]@{
      name = $c.name; may = $c.may; roles = @($c.roles); maxLanes = $c.maxLanes; repoPath = $c.repoPath
      knownToHerdr = [bool]$k.Count; status = $(if ($k.Count) { $(if ($k[0].needsLogin) { 'needs_login' } elseif ($k[0].status) { $k[0].status } else { 'added' }) } else { 'not added' })
    }
  }
  $unlisted = @($known.machines | Where-Object { $n = $_.name; -not @($cfg | Where-Object { $_.name -ieq $n }).Count } | ForEach-Object { $_.name })
  return [pscustomobject]@{ hcOk = $known.ok; hcError = $known.error; configured = $rows; unlisted = $unlisted; herdrCount = @($known.machines).Count }
}

function Format-MachineList($r) {
  $lines = @()
  if (-not $r.hcOk) { $lines += "Herdr cannot be asked: $($r.hcError)." }
  elseif ($r.herdrCount -eq 0) { $lines += 'No machine is added to Herdr yet (hc machine ls is empty). To add one: hc machine add <ssh target> --name <name>; see docs/machines.md.' }
  if (@($r.configured).Count) {
    $lines += 'In the machines setting:'
    foreach ($m in @($r.configured)) {
      $what = if ($m.may -eq 'roles') { "roles: $(if (@($m.roles).Count) { @($m.roles) -join ', ' } else { 'none listed' })" } else { 'lanes' + $(if ($m.maxLanes) { " (up to $($m.maxLanes))" }) }
      $lines += ("  {0,-16} {1,-12} {2}{3}" -f $m.name, $m.status, $what, $(if ($m.repoPath) { ", clone $($m.repoPath)" } else { '' }))
    }
  } else { $lines += 'The machines setting is empty: relay stages run on this PC only (docs/machines.md, step 6).' }
  if (@($r.unlisted).Count) { $lines += "Added to Herdr but not in the setting: $(@($r.unlisted) -join ', ')" }
  return ($lines -join "`n")
}

# ---------- the command (bin\machine-args.ps1 calls it) ----------
# $words: what follows `relay machine`. Returns the exit code.
function Invoke-MachineCommand([string[]]$words, [string]$homeDir = '') {
  $usage = "Use: relay machine list [-Json]   or   relay machine check [NAME] [-Folder X] [-Json]"
  $w = @($words | ForEach-Object { [string]$_ })
  if (-not $w.Count) { Write-Host $usage; return 1 }
  $verb = $w[0].ToLower()
  $json = $false; $folder = ''; $names = @()
  for ($i = 1; $i -lt $w.Count; $i++) {
    if ($w[$i] -ieq '-Json') { $json = $true }
    elseif ($w[$i] -ieq '-Folder') {
      if ($i + 1 -ge $w.Count -or -not $w[$i + 1]) { Write-Host '-Folder needs a folder.'; Write-Host $usage; return 1 }
      $i++; $folder = $w[$i]
    }
    elseif ($w[$i].StartsWith('-')) { Write-Host "Unknown option $($w[$i])."; Write-Host $usage; return 1 }
    else { $names += $w[$i] }
  }
  if ($verb -eq 'list') {
    if ($names.Count -or $folder) { Write-Host $usage; return 1 }
    $r = Get-MachineListReport $homeDir
    if ($json) { Write-Host ($r | ConvertTo-Json -Depth 5) } else { Write-Host (Format-MachineList $r) }
    return 0
  }
  if ($verb -eq 'check') {
    if ($names.Count -gt 1) { Write-Host $usage; return 1 }
    $name = ''
    if ($names.Count) { $name = $names[0] }
    else {
      $cfg = @(Get-MachineSettings $homeDir)
      if ($cfg.Count -eq 1) { $name = $cfg[0].name }
      else { Write-Host "Name the machine.$(if ($cfg.Count) { ' In the machines setting: ' + (($cfg | ForEach-Object { $_.name }) -join ', ') + '.' } else { ' The machines setting is empty: relay machine list.' })"; Write-Host $usage; return 1 }
    }
    if (-not $folder) { $here = (Get-Location).Path; if (Test-Path -LiteralPath (Join-Path $here '.git')) { $folder = $here } }
    $r = Invoke-MachineCheck $name $homeDir $folder
    if ($json) { Write-Host (([pscustomobject]$r) | ConvertTo-Json -Depth 6) } else { Write-Host (Format-MachineCheck $r) }
    return [int]$r.exit
  }
  Write-Host $usage
  return 1
}
