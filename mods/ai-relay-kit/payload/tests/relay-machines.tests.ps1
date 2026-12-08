# Tests for remote machines, part 1 (T-043, D-077, D-080): the `machines` setting, `relay machine list | check`,
# relay-machines.ps1, bin\machine-args.ps1, bin\relay.cmd and the `machines` checks of relay-config.ps1. Run:
#   powershell -ExecutionPolicy Bypass -File tests\relay-machines.tests.ps1
# No Pester needed, no machine needed: hc and git are replaced by stubs ($script:mchHcStub / $script:mchLocalStub), so
# `hc machine ls` can be empty (as on this PC) or hold a fake "vps". Settings live in a fake engine folder; the user's own
# relay-defaults.json is never read or written (its hash is compared at the end).
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-machines-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$eng = Join-Path $tmp 'home\.agents\protocol'
New-Item -ItemType Directory -Path (Join-Path $eng 'bin') -Force | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Put([string]$path, [string]$text) {
  $d = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  [IO.File]::WriteAllText($path, $text, $utf8)
}
$realDefaults = Join-Path $root 'relay-defaults.json'
$realBefore = $(if (Test-Path $realDefaults) { (Get-FileHash -LiteralPath $realDefaults).Hash } else { '' })

. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-config.ps1')
. (Join-Path $root 'relay-machines.ps1')
$defaultsFile = Join-Path $eng 'relay-defaults.json'

# ---- the fake world: what hc and git answer ----
$script:world = $null
function New-World {
  $w = @{ hcFound = $true; lsCode = 0; lsOut = '{"machines":[{"name":"vps","status":"connected"}]}'; exec = @{}; hcCalls = New-Object System.Collections.ArrayList; here = 'https://github.com/me/app.git' }
  $w.exec['uname -sm'] = @{ code = 0; out = "Linux x86_64`n"; err = '' }
  $w.exec['git --version'] = @{ code = 0; out = "git version 2.43.0`n"; err = '' }
  $w.exec['claude --version'] = @{ code = 0; out = "2.1.0 (Claude Code)`n"; err = '' }
  $w.exec['codex --version'] = @{ code = 0; out = "codex-cli 0.9.0`n"; err = '' }
  $w.exec['node --version'] = @{ code = 0; out = "v22.1.0`n"; err = '' }
  $w.exec['pwsh --version'] = @{ code = 127; out = ''; err = 'pwsh: not found' }
  $w.exec['df -Pk /home/me/app'] = @{ code = 0; out = "Filesystem 1024-blocks Used Available Capacity Mounted on`n/dev/sda1 100000000 20000000 80000000 20% /`n"; err = '' }
  $w.exec['free -m'] = @{ code = 0; out = "              total        used        free      shared  buff/cache   available`nMem:           7900        1200        4000          50        2700        6500`nSwap:             0           0           0`n"; err = '' }
  $w.exec['git -C /home/me/app rev-parse --is-inside-work-tree'] = @{ code = 0; out = "true`n"; err = '' }
  $w.exec['git -C /home/me/app remote get-url origin'] = @{ code = 0; out = "git@github.com:me/app.git`n"; err = '' }
  return $w
}
$script:mchHcStub = {
  param($a)
  $line = @($a) -join ' '
  [void]$script:world.hcCalls.Add($line)
  if (-not $script:world.hcFound) { return @{ code = -1; out = ''; err = 'hc (herdr-core) was not found on PATH' } }
  if ($a[0] -eq 'machine' -and $a[1] -eq 'ls') { return @{ code = $script:world.lsCode; out = $(if ($script:world.lsCode) { '' } else { $script:world.lsOut }); err = $(if ($script:world.lsCode) { 'core not running' } else { '' }) } }
  if ($a[0] -eq 'exec') {
    $i = [array]::IndexOf(@($a), '--')
    $cmd = (@($a)[($i + 1)..(@($a).Count - 1)]) -join ' '
    if ($script:world.exec.ContainsKey($cmd)) { return $script:world.exec[$cmd] }
    return @{ code = 127; out = ''; err = "$cmd`: not found" }
  }
  return @{ code = 1; out = ''; err = 'unexpected hc call' }
}
$script:mchLocalStub = {
  param($a)
  if ($script:world.here) { return @{ code = 0; out = "$($script:world.here)`n"; err = '' } }
  return @{ code = 128; out = ''; err = 'fatal: No such remote' }
}
function Settings([string]$json) { Put $defaultsFile $json }
$goodSetting = '{ "machines": [ { "name": "vps", "may": "lanes", "maxLanes": 2, "repoPath": "/home/me/app" } ] }'
function Items-Of($r) { return (@($r.items | ForEach-Object { "$($_.id)=$($_.status)" }) -join ',') }
function Item([object]$r, [string]$id) { return (@($r.items | Where-Object { $_.id -eq $id } | Select-Object -First 1)[0]) }

try {
  # ============================================================
  Write-Host "`nNo machines setting: everything as before (AC1)" -ForegroundColor Cyan
  $script:world = New-World
  Check 'no relay-defaults.json: no machines' (@(Get-MachineSettings $eng).Count) '0'
  Settings '{ "team": "coding", "maxRounds": 3 }'
  Check 'a file without machines: no machines' (@(Get-MachineSettings $eng).Count) '0'
  Settings '{ broken'
  Check 'a broken file: no machines, no throw' (@(Get-MachineSettings $eng).Count) '0'
  $ctx = New-ConfigContext $eng ''
  Settings '{ "team": "coding", "maxRounds": 3, "lanes": 2 }'
  $v = Test-ConfigFileOf $ctx 'defaults'
  Check 'validate: an old config passes (no errors)' (@($v.errors) -join '|') ''
  Check 'validate: no hc call when no machine is listed' $script:world.hcCalls.Count 0
  $real = if (Test-Path $realDefaults) { Test-ConfigFileOf (New-ConfigContext $root '') 'defaults' } else { $null }
  if ($real) { Check "validate: the user's own relay-defaults.json has no new errors" (@($real.errors | Where-Object { $_ -match 'machines' }) -join '|') '' }

  # ============================================================
  Write-Host "`nThe setting (AC1, Approach 1)" -ForegroundColor Cyan
  Settings '{ "machines": [ { "name": "vps", "may": "roles", "roles": ["tester", "reviewer"], "maxLanes": 3, "repoPath": "/srv/app" }, { "name": "box" } ] }'
  $ms = @(Get-MachineSettings $eng)
  Check 'two machines read' $ms.Count 2
  Check 'fields read' "$($ms[0].name)/$($ms[0].may)/$(@($ms[0].roles) -join '+')/$($ms[0].maxLanes)/$($ms[0].repoPath)" 'vps/roles/tester+reviewer/3//srv/app'
  Check 'defaults: may lanes, maxLanes 0, no repoPath' "$($ms[1].may)/$($ms[1].maxLanes)/[$($ms[1].repoPath)]" 'lanes/0/[]'
  $e = Find-ConfigEntry 'defaults' @('machines')
  Check 'catalog has the machines key (type machines, help, src)' "$($e.type)/$([bool]$e.help)/$([bool]$e.src)" 'machines/True/True'
  Check 'relay config keys lists it' ([bool](((Format-ConfigKeys 'machines') -join "`n") -match 'machines')) 'True'

  function Validate-Machines([string]$json) {
    $script:world.hcCalls.Clear()
    Settings $json
    $r = Test-ConfigFileOf $ctx 'defaults'
    return @{ errors = (@($r.errors) -join "`n"); warnings = (@($r.warnings) -join "`n") }
  }
  $r = Validate-Machines $goodSetting
  Check 'a good machine: no errors, no warnings (vps is known to Herdr)' "$($r.errors)|$($r.warnings)" '|'
  $r = Validate-Machines '{ "machines": [ { "name": "newbox", "repoPath": "/srv/app" } ] }'
  Check 'a name Herdr does not know: a warning, not an error' "$($r.errors)|" "|"
  Check 'the warning says to add it' ($r.warnings -match "machines\[0\]\.name: no machine 'newbox' is added to Herdr") 'True'
  $script:world.lsOut = '{"machines":[]}'
  $r = Validate-Machines $goodSetting
  Check 'hc machine ls empty: still only a warning' "$($r.errors)|$([bool]$r.warnings)" '|True'
  $script:world.lsCode = 1
  $r = Validate-Machines $goodSetting
  Check 'hc not answering: no warning, no error (cannot tell)' "$($r.errors)|$($r.warnings)" '|'
  $script:world = New-World
  $r = Validate-Machines '{ "machines": "vps" }'
  Check 'machines as text: error' ($r.errors -match 'use a list of machines') 'True'
  $r = Validate-Machines '{ "machines": [ "vps" ] }'
  Check 'an entry as text: error' ($r.errors -match 'machines\[0\]: must be an object') 'True'
  $r = Validate-Machines '{ "machines": [ { "may": "lanes" } ] }'
  Check 'no name: error' ($r.errors -match 'machines\[0\]\.name: name is needed') 'True'
  $r = Validate-Machines '{ "machines": [ { "name": "a b" } ] }'
  Check 'a name with a space: error' ($r.errors -match 'letters, digits') 'True'
  $r = Validate-Machines '{ "machines": [ { "name": "vps" }, { "name": "VPS" } ] }'
  Check 'the same name twice: error' ($r.errors -match 'listed twice') 'True'
  $r = Validate-Machines '{ "machines": [ { "name": "vps", "may": "everything" } ] }'
  Check 'may: unknown word is an error' ($r.errors -match 'use lanes or roles') 'True'
  $r = Validate-Machines '{ "machines": [ { "name": "vps", "may": "roles" } ] }'
  Check 'may roles with no roles: a warning' "$($r.errors)|$($r.warnings -match 'takes no role')" '|True'
  $r = Validate-Machines '{ "machines": [ { "name": "vps", "may": "lanes", "roles": ["tester"] } ] }'
  Check 'roles beside may lanes: a warning' "$($r.errors)|$($r.warnings -match 'ignored while may is')" '|True'
  $r = Validate-Machines '{ "machines": [ { "name": "vps", "may": "roles", "roles": "tester" } ] }'
  Check 'roles as text: error' ($r.errors -match 'list of role names') 'True'
  foreach ($bad in @('0', '9', '"2"', '1.5')) {
    $r = Validate-Machines "{ `"machines`": [ { `"name`": `"vps`", `"maxLanes`": $bad } ] }"
    Check "maxLanes $bad is an error" ($r.errors -match 'whole number from 1 to 8') 'True'
  }
  $r = Validate-Machines '{ "machines": [ { "name": "vps", "maxLanes": 8, "repoPath": "C:\\Users\\me\\app" } ] }'
  Check 'a Windows repoPath: a warning' "$($r.errors)|$($r.warnings -match 'Windows path')" '|True'
  $r = Validate-Machines '{ "machines": [ { "name": "vps", "repoPath": "~/app" } ] }'
  Check '~ in repoPath: a warning' "$($r.errors)|$($r.warnings -match 'does not expand')" '|True'
  $r = Validate-Machines '{ "machines": [ { "name": "vps", "color": "red" } ] }'
  Check 'an unknown field: a warning only' "$($r.errors)|$($r.warnings -match 'color')" '|True'

  Write-Host "`nrelay config set / get / unset machines (the one write path)" -ForegroundColor Cyan
  # A fake engine the real ai-relay.ps1 runs from, so config set is the shipped path and not a re-implementation.
  $cfgEng = Join-Path $tmp 'cfg\.agents\protocol'
  New-Item -ItemType Directory -Path (Join-Path $cfgEng 'bin') -Force | Out-Null
  foreach ($f in @('ai-relay.ps1', 'relay-select.ps1', 'relay-teams.ps1', 'relay-queue.ps1', 'relay-report.ps1', 'relay-org.ps1', 'relay-config.ps1', 'relay-config-write.ps1', 'relay-runresume.ps1', 'relay-carryon.ps1', 'relay-stagetemp.ps1', 'relay-lanes.ps1', 'relay-machines.ps1', 'relay-remote.ps1')) { Copy-Item (Join-Path $root $f) (Join-Path $cfgEng $f) }
  Copy-Item (Join-Path $root 'teams') (Join-Path $cfgEng 'teams') -Recurse
  Put (Join-Path $cfgEng 'relay-defaults.json') '{ "team": "coding" }'
  $valFile = Join-Path $tmp 'machines.json'
  Put $valFile '[ { "name": "vps", "may": "lanes", "maxLanes": 2, "repoPath": "/home/me/app" } ]'
  $oldHome = $env:USERPROFILE
  try {
    $env:USERPROFILE = Join-Path $tmp 'cfg'
    $o = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $cfgEng 'ai-relay.ps1') -ConfigCmd set -ConfigArg machines -ConfigValueFile $valFile -Yes 2>&1 | ForEach-Object { "$_" }) -join "`n"
    $saved = [IO.File]::ReadAllText((Join-Path $cfgEng 'relay-defaults.json'))
    Check 'set machines -ValueFile writes the list' ($saved -match '"name":\s*"vps"' -and $saved -match '"repoPath":\s*"/home/me/app"') 'True'
    Check 'the rest of the file is kept' ($saved -match '"team":\s*"coding"') 'True'
    $o = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $cfgEng 'ai-relay.ps1') -ConfigCmd set -ConfigArg machines -ConfigValue 'vps' -Yes 2>&1 | ForEach-Object { "$_" }) -join ' '
    Check 'set machines text value: refused, says a list is needed' ([bool]($o -match 'list')) 'True'
    Check '... and the file is unchanged' ([bool]([IO.File]::ReadAllText((Join-Path $cfgEng 'relay-defaults.json')) -match 'vps')) 'True'
    $g = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $cfgEng 'ai-relay.ps1') -ConfigCmd get -ConfigArg machines -Json 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Check 'get machines shows the list' ($g -match 'vps' -and $g -match 'maxLanes') 'True'
    $o = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $cfgEng 'ai-relay.ps1') -ConfigCmd unset -ConfigArg machines -Yes 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Check 'unset machines removes it' ([IO.File]::ReadAllText((Join-Path $cfgEng 'relay-defaults.json')) -notmatch 'machines') 'True'
  } finally { $env:USERPROFILE = $oldHome }

  # ============================================================
  Write-Host "`nThe allow list (AC3)" -ForegroundColor Cyan
  foreach ($ok in @('uname -sm', 'git --version', 'claude --version', 'codex --version', 'node --version', 'pwsh --version', 'free -m', 'df -Pk .', 'df -Pk /home/me/app', 'git -C /home/me/app rev-parse --is-inside-work-tree', 'git -C /home/me/app remote get-url origin')) {
    Check "allowed: $ok" (Test-MachineCommandAllowed ($ok -split ' ')) 'True'
  }
  # T-050 (N1 of T-043): a path is one plain word; a space is refused (the doc says so)
  Check 'a path with a space is refused (N1)' (Test-MachineCommandAllowed @('git', '-C', '/home/me/my app', 'remote', 'get-url', 'origin')) 'False'
  foreach ($bad in @(
      @('rm', '-rf', '/'), @('sudo', 'apt', 'install', 'git'), @('apt', 'install', 'git'), @('sh', '-c', 'git --version'), @('bash', '-c', 'x'),
      @('cat', '/home/me/.claude/.credentials.json'), @('cat', '.env'), @('git', 'clone', 'x'), @('git', 'pull'), @('git', 'config', '--get', 'credential.helper'),
      @('git', '-C', '/home/me/app', 'remote', 'set-url', 'origin', 'x'), @('git', '-C', '/home/me/app', 'checkout', 'main'),
      @('git', '-C', '--exec-path', 'rev-parse', '--is-inside-work-tree'), @('git', '-C', '/a;rm -rf /', 'rev-parse', '--is-inside-work-tree'),
      @('git', '-C', '/a/../etc', 'rev-parse', '--is-inside-work-tree'), @('df', '-Pk', '-x'), @('df', '-Pk', '$(id)'), @('claude', 'login'), @('claude', '--version', '&&', 'id'),
      @('node', '-e', 'process.exit()'), @('tee', 'x'), @('ssh-keygen'), @('free', '-m', '-s', '1'))) {
    Check "refused: $($bad -join ' ')" (Test-MachineCommandAllowed $bad) 'False'
  }
  Check 'Invoke-MachineExec throws for a command outside the list' (& { try { Invoke-MachineExec 'vps' @('rm', '-rf', '/') | Out-Null; 'no' } catch { 'threw' } }) 'threw'
  Check '... and sends nothing' (@($script:mchLog | Where-Object { $_ -match 'rm' }).Count) '0'

  # ============================================================
  Write-Host "`nrelay machine check, stubbed hc exec (AC2)" -ForegroundColor Cyan
  Settings $goodSetting
  $script:world = New-World; $script:mchLog.Clear()
  $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
  Check 'all ok: ready, exit 0' "$($r.ready)/$($r.exit)/$($r.answering)" 'True/0/True'
  Check 'items: every check reported' (Items-Of $r) 'answers=ok,configured=ok,git=ok,claude=ok,codex=ok,node=ok,pwsh=optional,disk=ok,ram=ok,repo=ok'
  Check 'no steps when ready' @($r.steps).Count 0
  Check 'versions shown' ((Item $r 'git').detail + '|' + (Item $r 'claude').detail) 'git version 2.43.0|2.1.0 (Claude Code)'
  Check 'disk in GB' (Item $r 'disk').detail '76.3 GB free'
  Check 'RAM against 2 lanes: 3 GB wanted' (Item $r 'ram').detail '6.3 GB available (wanted 3 GB for 2 lane(s))'
  Check 'same origin seen (ssh vs https forms)' (Item $r 'repo').detail '/home/me/app, same origin (github.com/me/app)'
  $txt = Format-MachineCheck $r
  Check 'text: headline says ready' ($txt -match "^Machine 'vps' is ready") 'True'
  Check 'text: the optional pwsh is listed as optional' ($txt -match 'optional pwsh') 'True'
  Check 'every command sent is on the allow list' (@($script:mchLog | Where-Object { -not (Test-MachineCommandAllowed (($_ -replace '^[^:]*: ', '') -split ' ')) }).Count) '0'

  # Each missing piece alone: one step, not ready, exit 2.
  function Missing-Case([string]$title, [scriptblock]$break, [string]$id, [string]$stepPattern) {
    $script:world = New-World; & $break
    $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
    Check "$title`: not ready, exit 2" "$($r.ready)/$($r.exit)/$((Item $r $id).status)" 'False/2/missing'
    Check "$title`: one step, as text" "$(@($r.steps).Count)/$([bool](@($r.steps) -match $stepPattern))" '1/True'
    Check "$title`: the text lists the step" ((Format-MachineCheck $r) -match "(?s)To do:.*1\. .*$stepPattern") 'True'
    return $r
  }
  [void](Missing-Case 'git missing' { $script:world.exec['git --version'] = @{ code = 127; out = ''; err = 'not found' } } 'git' 'apt install git')
  [void](Missing-Case 'claude missing' { $script:world.exec['claude --version'] = @{ code = 127; out = ''; err = 'not found' } } 'claude' 'log in there yourself')
  [void](Missing-Case 'node missing' { $script:world.exec['node --version'] = @{ code = 127; out = ''; err = 'not found' } } 'node' 'Install node')
  [void](Missing-Case 'disk low' { $script:world.exec['df -Pk /home/me/app'].out = "Filesystem 1024-blocks Used Available Capacity Mounted on`n/dev/sda1 10000000 7000000 3000000 70% /`n" } 'disk' 'at least 5 GB \(it has 2\.9 GB\)')
  [void](Missing-Case 'disk unreadable' { $script:world.exec['df -Pk /home/me/app'] = @{ code = 1; out = ''; err = 'x' } } 'disk' 'Check free space')
  # T-050 (R1): a clone that is not made yet has no folder to measure: the home folder's disk is read instead
  $script:world = New-World; $script:world.exec['df -Pk /home/me/app'] = @{ code = 1; out = ''; err = 'df: /home/me/app: No such file or directory' }
  $script:world.exec['df -Pk .'] = @{ code = 0; out = "Filesystem 1024-blocks Used Available Capacity Mounted on`n/dev/sda1 100000000 20000000 80000000 20% /`n"; err = '' }
  $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
  Check 'R1: no clone folder yet: the disk is read at the home folder, ok' ((Item $r 'disk').status) 'ok'
  # T-050 (R2): a tool that is not found says why it may be installed but not on the PATH hc uses
  $script:world = New-World; $script:world.exec['node --version'] = @{ code = 127; out = ''; err = 'not found' }
  $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
  Check 'R2: the node step names ~/.profile' ([bool](@($r.steps) -match '~/\.profile')) 'True'
  [void](Missing-Case 'RAM low' { $script:world.exec['free -m'].out = "              total        used        free      shared  buff/cache   available`nMem:           2000        1500         200          50         300         900`n" } 'ram' 'lower maxLanes')
  [void](Missing-Case 'clone missing' { $script:world.exec['git -C /home/me/app rev-parse --is-inside-work-tree'] = @{ code = 128; out = ''; err = 'fatal: not a git repository' } } 'repo' 'git clone <the project')
  [void](Missing-Case 'origin differs' { $script:world.exec['git -C /home/me/app remote get-url origin'].out = "https://github.com/other/thing.git`n" } 'repo' 'remote set-url')
  [void](Missing-Case 'no origin there' { $script:world.exec['git -C /home/me/app remote get-url origin'] = @{ code = 2; out = ''; err = 'error: No such remote' } } 'repo' 'remote add origin')
  $script:world = New-World; $script:world.exec['git --version'] = @{ code = 127; out = ''; err = 'x' }; $script:world.exec['node --version'] = @{ code = 127; out = ''; err = 'x' }
  $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
  Check 'two missing: two steps in item order' (@($r.steps).Count.ToString() + '/' + (@($r.steps)[0] -match 'git') + '/' + (@($r.steps)[1] -match 'node')) '2/True/True'
  Check 'codex and pwsh missing do not make it not-ready' ((& { $script:world = New-World; $script:world.exec['codex --version'] = @{ code = 127; out = ''; err = 'x' }; (Invoke-MachineCheck 'vps' $eng 'C:\proj').ready })) 'True'

  # repoPath and origin edge cases
  Settings '{ "machines": [ { "name": "vps", "may": "lanes" } ] }'
  $script:world = New-World; $script:world.exec['df -Pk .'] = $script:world.exec['df -Pk /home/me/app']
  $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
  Check 'no repoPath: missing, with one step' "$((Item $r 'repo').status)/$(@($r.steps).Count)" 'missing/1'
  Check 'no repoPath: disk is read where the machine starts (df -Pk .)' ((Item $r 'disk').status) 'ok'
  Settings $goodSetting
  $script:world = New-World; $script:world.here = ''
  $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
  Check 'this project has no origin: ok, said, not compared' "$((Item $r 'repo').status)|$(((Item $r 'repo').detail) -match 'no origin')" 'ok|True'
  $script:world = New-World
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'no -Folder: ok, said, not compared' "$((Item $r 'repo').status)|$(((Item $r 'repo').detail) -match 'not compared')" 'ok|True'
  $script:world = New-World; $script:world.here = 'https://me:FAKE-NOT-A-TOKEN-123@github.com/me/app.git'
  $script:world.exec['git -C /home/me/app remote get-url origin'].out = "https://deploy:hunter2@github.com/me/app`n"
  $r = Invoke-MachineCheck 'vps' $eng 'C:\proj'
  $all = (Format-MachineCheck $r) + ($r | ConvertTo-Json -Depth 6)
  Check 'a token or password in a remote is never shown (text and JSON)' ($all -match 'NOT-A-TOKEN|hunter2|deploy:') 'False'
  Check '... and the remotes still compare equal' (Item $r 'repo').status 'ok'
  Check 'repo id forms' ((@('git@github.com:Me/App.git', 'ssh://git@github.com/Me/App', 'https://u:p@github.com/Me/App.git/', 'HTTPS://GitHub.com/me/app') | ForEach-Object { ConvertTo-MachineRepoId $_ }) -join ',') 'github.com/me/app,github.com/me/app,github.com/me/app,github.com/me/app'
  Settings '{ "machines": [ { "name": "vps", "repoPath": "~/app" } ] }'
  $script:world = New-World
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check '~ in repoPath is refused before it reaches the machine' "$((Item $r 'repo').status)|$(@($script:mchLog | Where-Object { $_ -match '~' }).Count)" 'missing|0'
  Settings $goodSetting

  Write-Host "`nA machine that cannot be checked: one clear line, exit 3 (AC2)" -ForegroundColor Cyan
  $script:world = New-World; $script:world.lsOut = '{"machines":[]}'; $script:world.hcCalls.Clear()
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'not added to Herdr: exit 3, one line, the add command' "$($r.exit)|$($r.headline)|$(@($r.steps) -join ';')" "3|Machine 'vps' is not added to Herdr here (hc machine ls does not list it).|Add it: hc machine add <ssh target> --name vps   (docs/machines.md, step 3)"
  Check '... and no exec was sent' (@($script:world.hcCalls | Where-Object { $_ -like 'exec*' }).Count) '0'
  $script:world = New-World; $script:world.lsOut = '{"machines":[{"name":"vps","status":"needs_login"}]}'
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'needs_login: exit 3, hc machine login' "$($r.exit)|$($r.headline)|$(@($r.steps) -join ';')" "3|Machine 'vps' needs a login again.|Log in: hc machine login vps   (type the password or code yourself)"
  $script:world = New-World; $script:world.exec['uname -sm'] = @{ code = 255; out = ''; err = "ssh: connect to host 1.2.3.4 port 22: Connection timed out`nmore" }; $script:mchLog.Clear()
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'not answering: exit 3, the reason in one line' "$($r.exit)|$($r.answering)|$($r.headline)" "3|False|Machine 'vps' did not answer: ssh: connect to host 1.2.3.4 port 22: Connection timed out."
  Check '... and nothing else was asked of it' $script:mchLog.Count 1
  $script:world = New-World; $script:world.hcFound = $false
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'hc missing: exit 3, one line' "$($r.exit)|$($r.headline)" '3|Cannot ask Herdr about machines: hc (herdr-core) was not found on PATH.'
  $script:world = New-World; $script:world.lsCode = 1
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'hc machine ls fails (core not running): exit 3' "$($r.exit)|$($r.headline)" "3|Cannot ask Herdr about machines: core not running."
  $script:world = New-World; $script:world.lsOut = 'not json at all'
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'hc machine ls answers something unreadable: exit 3' $r.exit 3
  $script:world = New-World; $script:world.lsOut = '{"machines":[{"name":"unlisted"}]}'; $script:world.exec['df -Pk .'] = $script:world.exec['df -Pk /home/me/app']
  $r = Invoke-MachineCheck 'unlisted' $eng ''
  Check 'a machine hc has but the setting lacks: checked, ok, "not listed yet" noted' "$($r.answering)|$((Item $r 'configured').status)|$((Item $r 'repo').status)" 'True|info|info'
  $script:world = New-World; $script:world.exec['uname -sm'].out = "Darwin arm64`n"
  $r = Invoke-MachineCheck 'vps' $eng ''
  Check 'not Linux: a note, the check goes on' "$((Item $r 'os').status)|$((Item $r 'git').status)" 'info|ok'

  # ============================================================
  Write-Host "`nrelay machine list (AC4)" -ForegroundColor Cyan
  $script:world = New-World; $script:world.lsOut = '{"machines":[]}'
  Settings '{ "team": "coding" }'
  $l = Get-MachineListReport $eng
  Check 'hc empty, nothing configured' "$($l.hcOk)|$($l.herdrCount)|$(@($l.configured).Count)" 'True|0|0'
  $t = Format-MachineList $l
  Check 'text: says hc machine ls is empty and how to add' ($t -match 'No machine is added to Herdr yet' -and $t -match 'hc machine add') 'True'
  Check 'text: says the setting is empty' ($t -match 'machines setting is empty') 'True'
  Settings '{ "machines": [ { "name": "vps", "may": "roles", "roles": ["tester"], "repoPath": "/srv/app" }, { "name": "box", "maxLanes": 2 } ] }'
  $l = Get-MachineListReport $eng
  Check 'configured but not added: status "not added"' (@($l.configured | ForEach-Object { "$($_.name)=$($_.status)/$($_.knownToHerdr)" }) -join ',') 'vps=not added/False,box=not added/False'
  $script:world.lsOut = '{"machines":[{"name":"vps","status":"connected"},{"name":"other"}]}'
  $l = Get-MachineListReport $eng
  Check 'known: its Herdr status; an extra Herdr machine is listed apart' "$(@($l.configured | ForEach-Object { "$($_.name)=$($_.status)" }) -join ',')|$(@($l.unlisted) -join ',')" 'vps=connected,box=not added|other'
  $t = Format-MachineList $l
  Check 'text shows roles and the clone' ($t -match 'roles: tester' -and $t -match 'clone /srv/app' -and $t -match 'up to 2') 'True'
  Check 'text shows the extra machine' ($t -match 'Added to Herdr but not in the setting: other') 'True'
  $script:world.lsOut = '{"machines":[{"name":"vps","status":"needs_login"}]}'
  Check 'needs_login shows in the list' ((Get-MachineListReport $eng).configured[0].status) 'needs_login'
  $script:world.lsCode = 1
  $l = Get-MachineListReport $eng
  Check 'hc not answering: said, the configured machines still listed' "$($l.hcOk)|$(@($l.configured).Count)|$((Format-MachineList $l) -match 'Herdr cannot be asked')" 'False|2|True'

  Write-Host "`nThe command words, -Json and exit codes (AC2, AC4)" -ForegroundColor Cyan
  Settings $goodSetting
  $script:world = New-World
  function Run-Cmd([string[]]$w) { $o = Invoke-MachineCommand $w $eng 6>&1; $code = $o | Where-Object { $_ -is [int] } | Select-Object -Last 1; return @{ code = $code; text = (@($o | Where-Object { $_ -isnot [int] } | ForEach-Object { "$_" }) -join "`n") } }
  $c = Run-Cmd @('check', 'vps', '-Folder', 'C:\proj')
  Check 'check vps: exit 0 and the headline' "$($c.code)|$($c.text -match 'is ready')" '0|True'
  $c = Run-Cmd @('check')
  Check 'check with one configured machine: it is used' "$($c.code)|$($c.text -match "Machine 'vps'")" '0|True'
  $c = Run-Cmd @('check', 'vps', '-Json', '-Folder', 'C:\proj')
  $j = $c.text | ConvertFrom-Json
  Check 'check -Json: valid JSON with name, ready, exit, items, steps' "$($j.name)/$($j.ready)/$($j.exit)/$(@($j.items).Count)/$($j.items[0].id)" 'vps/True/0/10/answers'
  Settings '{ "machines": [ { "name": "vps" }, { "name": "box" } ] }'
  $c = Run-Cmd @('check')
  Check 'check with two machines and no name: usage, exit 1, names listed' "$($c.code)|$($c.text -match 'vps, box')" '1|True'
  Settings $goodSetting
  Check 'check with two names: usage, exit 1' (Run-Cmd @('check', 'a', 'b')).code 1
  Check 'unknown option: exit 1' (Run-Cmd @('check', 'vps', '-Nope')).code 1
  Check '-Folder without a value: exit 1' (Run-Cmd @('check', 'vps', '-Folder')).code 1
  Check 'no verb: exit 1' (Run-Cmd @()).code 1
  Check 'unknown verb: exit 1' (Run-Cmd @('install', 'vps')).code 1
  Check 'list takes no name: exit 1' (Run-Cmd @('list', 'vps')).code 1
  $script:world.lsOut = '{"machines":[]}'
  Check 'check, machine not added: exit 3' (Run-Cmd @('check', 'vps')).code 3
  $c = Run-Cmd @('list', '-Json')
  $j = $c.text | ConvertFrom-Json
  Check 'list -Json: valid, hc empty handled' "$($c.code)|$($j.hcOk)|$($j.herdrCount)|$($j.configured[0].name)|$($j.configured[0].status)" '0|True|0|vps|not added'
  Check 'list text, hc empty: exit 0' (Run-Cmd @('list')).code 0
  $script:world.exec['uname -sm'] = @{ code = 255; out = ''; err = 'timed out' }; $script:world.lsOut = '{"machines":[{"name":"vps"}]}'
  Check 'check, not answering: exit 3' (Run-Cmd @('check', 'vps')).code 3
  $script:world = New-World; $script:world.exec['node --version'] = @{ code = 127; out = ''; err = '' }
  Check 'check, something missing: exit 2' (Run-Cmd @('check', 'vps')).code 2

  Write-Host "`nrelay.cmd and bin\machine-args.ps1 (the real wiring)" -ForegroundColor Cyan
  $cmdText = [IO.File]::ReadAllText((Join-Path $root 'bin\relay.cmd'))
  Check 'relay.cmd dispatches machine' ($cmdText -match 'if /i "%~1"=="machine" goto :machine') 'True'
  Check 'relay.cmd :machine hands every word to machine-args.ps1' ($cmdText -match '(?s):machine\r?\n.*machine-args\.ps1"? %\*') 'True'
  Check 'relay.cmd keeps CRLF line ends' ([regex]::Matches($cmdText, "(?<!`r)`n").Count) '0'
  Copy-Item (Join-Path $root 'relay-machines.ps1') (Join-Path $eng 'relay-machines.ps1')
  Copy-Item (Join-Path $root 'relay-remote.ps1') (Join-Path $eng 'relay-remote.ps1')   # (T-050: ai-relay.ps1 dot-sources it)
  Copy-Item (Join-Path $root 'bin\machine-args.ps1') (Join-Path $eng 'bin\machine-args.ps1')
  Settings '{ "team": "coding" }'
  $oldPath = $env:PATH
  try {
    # No hc on PATH (an empty folder first, and hc.exe's folder removed): the real process says so in one line, exit 3.
    $noHc = ($env:PATH -split ';' | Where-Object { $_ -and -not (Test-Path (Join-Path $_ 'hc.exe')) -and -not (Test-Path (Join-Path $_ 'hc.cmd')) }) -join ';'
    $env:PATH = $noHc
    $o = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $eng 'bin\machine-args.ps1') machine check vps 2>&1 | ForEach-Object { "$_" }) -join "`n"
    $code = $LASTEXITCODE
    Check 'real process, no hc on PATH: exit 3, one line' "$code|$($o -match 'hc \(herdr-core\) was not found on PATH')" '3|True'
    $o = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $eng 'bin\machine-args.ps1') machine list -Json 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Check 'real process, list -Json without hc: exit 0, JSON' "$LASTEXITCODE|$(($o | ConvertFrom-Json).hcOk)" '0|False'
    $o = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $eng 'bin\machine-args.ps1') machine 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Check 'real process, no verb: usage, exit 1' "$LASTEXITCODE|$($o -match 'Use: relay machine')" '1|True'
  } finally { $env:PATH = $oldPath }

  # ============================================================
  Write-Host "`nSource checks (AC3, AC6)" -ForegroundColor Cyan
  $src = [IO.File]::ReadAllText((Join-Path $root 'relay-machines.ps1'))
  Check 'relay-machines.ps1 starts no other program' ([bool]($src -match 'Start-Process|Invoke-Expression|\biex\b')) 'False'
  Check 'relay-machines.ps1 never writes a file' ([bool]($src -match 'WriteAll|Set-Content|Out-File|Add-Content|New-Item|Copy-Item|Move-Item|Remove-Item')) 'False'
  # Ordinal sort: Sort-Object follows the culture, and 5.1 and 7 order '$' and a quote differently (T-056).
  $started = [string[]]@([regex]::Matches($src, "Invoke-MachineProcess\s+(\S+)") | ForEach-Object { $_.Groups[1].Value })
  [Array]::Sort($started, [StringComparer]::Ordinal)
  Check 'relay-machines.ps1 starts only hc and git' (@($started | Select-Object -Unique) -join ',') '$cmd.Source,''git'''
  $execs = @([regex]::Matches($src, 'Invoke-MachineExec\s+\$name\s+(@\([^)]*\))') | ForEach-Object { $_.Groups[1].Value })
  $forbidden = 'rm\b|apt|sudo|tee\b|mkdir|chmod|chown|curl|wget|\bcat\b|\bsh\b|bash|\.env|id_rsa|credential|token|secret|\.ssh|\.claude|\.codex|auth|login|clone|pull|push|checkout|install|-c\s'
  Check 'no Invoke-MachineExec call in the source names a writing, installing or secret-reading command' (@($execs | Where-Object { $_ -match $forbidden }).Count) '0'
  foreach ($f in @('relay-machines.ps1', 'bin\machine-args.ps1', 'tests\relay-machines.tests.ps1')) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $root $f))
    Check "$f is ASCII" @($bytes | Where-Object { $_ -gt 127 }).Count 0
    $errs = $null; [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $root $f), [ref]$null, [ref]$errs)
    Check "$f parses" @($errs).Count 0
  }
  $docs = Join-Path $root 'docs\machines.md'
  if (Test-Path $docs) {
    $d = [IO.File]::ReadAllText($docs)
    foreach ($w in @('hc machine add', 'git bundle', 'lingering|enable-linger', 'relay machine check', '.env', 'D-053', 'ffmpeg', 'quota', 'Exit codes|exit code')) { Check "docs/machines.md mentions $w" ($d -match $w) 'True' }
  } else { Check 'docs/machines.md exists' 'missing' 'present' }
  $ra = [IO.File]::ReadAllText((Join-Path $root 'RELAY-AGENT.md'))
  Check 'RELAY-AGENT.md lists relay machine check and list' (($ra -match 'relay machine check') -and ($ra -match 'relay machine list')) 'True'
  $cfgDoc = [IO.File]::ReadAllText((Join-Path $root 'docs\config.md'))
  Check 'docs/config.md describes machines' ($cfgDoc -match 'machines') 'True'
} finally {
  if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
$realAfter = $(if (Test-Path $realDefaults) { (Get-FileHash -LiteralPath $realDefaults).Hash } else { '' })
Check "the user's relay-defaults.json is untouched" $realAfter $realBefore
Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
exit $(if ($script:fail) { 1 } else { 0 })
