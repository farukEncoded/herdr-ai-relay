# Tests for the team check (T-057, D-093, D-104): version ranges, relay --version, what 'relay team check' asks the
# computer for (and nothing else), that no env value is ever printed, and the check at a run's start.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-teamcheck.tests.ps1
# No Pester needed. Everything is written to a temp folder; no agent, no Herdr, no network. As in relay-blocked, every
# function of ai-relay.ps1 loads from the script; what would start an agent, ask quota or touch Herdr is a stub. The
# only programs really started are git, findstr and PowerShell.
$ErrorActionPreference = 'Stop'
$env:HC_TERMINAL_ID = ''
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

# ---------- load ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-org.ps1')
. (Join-Path $root 'relay-queue.ps1')
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent -isnot [Management.Automation.Language.FunctionMemberAst] }, $true)) {
  . ([scriptblock]::Create($f.Extent.Text))
}
foreach ($name_ in @('$script:builtinCoding', '$builtinStrengths')) {
  $a = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $name_ }, $true)
  . ([scriptblock]::Create($a.Extent.Text))
}

# ---------- fixed settings ----------
$script:modelNames = @{
  'claude'      = [ordered]@{ opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra' }
  'antigravity' = [ordered]@{ flash = 'gemini-3.8-flash' }
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3' }
}
$script:agentNames = @('claude', 'codex', 'antigravity', 'opencode')
$selJson = '{ "profile": "team", "agentModels": { "claude": { "executor": "sonnet", "reviewer": "opus", "*": "sonnet" } } }'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-teamcheck-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$userTeams = Join-Path $tmp 'user-teams'; $builtTeams = Join-Path $tmp 'built-teams'
New-Item -ItemType Directory -Path $userTeams, $builtTeams -Force | Out-Null
$script:teamDirsOverride = @{ user = $userTeams; 'built-in' = $builtTeams }
$script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory -Path $script:usageDir -Force | Out-Null
$script:gitExe = (Get-Command git -CommandType Application | Select-Object -First 1).Source
$script:relayHome = $root
$HereTerminal = ''; $HereAgent = ''; $goalText = 'test goal'; $Effort = 'recommended'; $RunProfile = ''; $Quality = ''
$NoRulesCheck = $false; $TimeoutMin = 60; $AskEachRound = $false; $Queue = $false; $name = 'proj'
$LaneOf = ''; $ResumeFrom = ''; $Overnight = $false; $Tasks = ''

# A pack: two roles, and what it requires.
function New-Pack([string]$where, [string]$pn, [string]$requires = '', [string]$more = '') {
  $dir = Join-Path $where $pn; New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $req = ''
  if ($requires) { $req = ', "requires": ' + $requires }
  $j = '{ "name": "' + $pn + '", "version": "0.1.0", "description": "test team"' + $more + ',' +
       ' "roles": [ { "role": "executor", "kind": "build", "agent": "claude", "job": "Do it." },' +
       ' { "role": "reviewer", "kind": "judge", "agent": "claude", "job": "Review it." } ]' + $req + ' }'
  [IO.File]::WriteAllText((Join-Path $dir 'team.json'), $j, $utf8)
  return $dir
}

# ---------- every outside call is recorded ----------
$script:realProbe = ${function:Invoke-TeamProbe}
$script:probes = @(); $script:fake = $null
function Invoke-TeamProbe([string]$kind, [string]$name = '', [string]$arg = '') {
  $script:probes += ,("$kind $name $arg".Trim())
  if ($script:fake) { return (& $script:fake $kind $name $arg) }
  return (& $script:realProbe $kind $name $arg)
}

# ---------- stubs for the queue: nothing here starts an agent, asks quota or waits for a person ----------
function Agent-Fits([string]$a, [string]$r) { return $true }
function Plan-5h([string]$a) { return $null }
function Agent-Installed([string]$a) { return $true }
function Quota-Out([string]$k) { return $null }
function Quota-Key([string]$a, [string]$s) { return "$a/$s" }
function Model-Short([string]$a, [string]$t) { return $t }
function OR-Key { return 'x' }
function Free-Allowed { return $true }
function OR-Budget { return @{ paidOk = $true; pace = 'weekly' } }
function Get-ORModels { return @{} }
function Get-ORKeyInfo { return @{ limit = $null } }
function Pick-OpenCodeModel([string]$r, [string[]]$s = @()) { return 'z-ai/glm-5.3' }
function Plan-UsedPercent([string]$a) { return 10.0 }
function Claude-Cap([string]$r) { return 75.0 }
function Stat-Rows { return @() }
function Refresh-PlanData { }
function Get-Porcelain { return @() }
function Plan-Stage($st, [string]$model, [string]$lvl) { return @{ agent = [string]$st.Agent; model = $model; effort = $lvl; notes = @(); info = @() } }
function New-AgentLaunch($agent, $role, $modelName, $lvl, $msg, $stage) { return @{ argv = @($agent); taskArgs = @(); session = ''; model = $modelName; effort = $lvl } }
function Get-PlanUsage { return @{} }
function Get-Outlook { return $null }
function Stage-Usage($h) { return $null }
function Mark-TabDone { }
function End-DoneAgent { return '' }
function Stop-StageLeftovers { return @() }
function Close-StageTab { }
function Close-RunTabs { }
function Complete-RunEnd { }
function Check-StageQuota { return $null }
function Watch-Stage { return 'ok' }
function Check-Controls { }
function Show-ChainPlanChecks { return 0 }
function Wait-QueueApproval($task) { return $true }
function Start-Sleep { param($Seconds, $Milliseconds) $script:sleeps++; if ($script:sleeps -gt 40) { throw 'the relay waits forever' } }
function Read-Choice([string]$prompt, [string]$nightAnswer, [string]$waitKey = '', [string]$waitTitle = '') {
  $script:asked += ,"$waitKey|$($prompt.Trim())"
  if ($script:answer) { $a = & $script:answer $waitKey; if ($null -ne $a) { return $a } }
  return $nightAnswer
}
function New-RelayStageTab($space, $tabName, $tabArgs) {
  $null = $tabName -match '^(\d+) (\S+) - '
  $n = $Matches[1]; $role = $Matches[2]
  $script:ran += ,"$($script:currentTask):$role"
  $second = $(if ($role -eq 'reviewer') { 'APPROVED' } else { '' })
  [IO.File]::WriteAllText((Join-Path $script:relayDir "stage-$n.done"), "claude-cli/test`n$second`n")
  return [pscustomobject]@{ terminal = "t$n" }
}

# ---------- helpers ----------
function New-Project([string]$p) {
  $d = Join-Path $tmp $p
  if (Test-Path $d) { Remove-Item -Recurse -Force $d }
  New-Item -ItemType Directory -Path (Join-Path $d '.ai\tasks'), (Join-Path $d '.ai\relay') -Force | Out-Null
  return $d
}
function Write-Task([string]$id, [string]$header = '', [string]$status = 'planned') {
  $t = "# $id Thing - status: $status`r`n`r`nLabels: size=S, risk=low`r`n$header`r`n`r`n## Goal`r`nx`r`n"
  [IO.File]::WriteAllText((Join-Path $script:Folder ".ai\tasks\$id-x.md"), $t, $utf8)
}
function Start-Run([string]$project, [string]$defaults = '') {
  $script:Folder = $project
  $script:relayDir = Join-Path $project '.ai\relay'
  $script:stopFile = Join-Path $script:relayDir 'STOP'; $script:pauseFile = Join-Path $script:relayDir 'PAUSE'
  $script:overnightFile = Join-Path $script:relayDir 'OVERNIGHT'; $script:switchFile = Join-Path $script:relayDir 'SWITCH.json'
  $script:defaults = $(if ($defaults) { $defaults | ConvertFrom-Json } else { $null })
  $script:sel = $selJson | ConvertFrom-Json
  $script:roleKinds = Merge-RoleKinds $null
  $script:teamShadow = @{}
  $script:Team = 'coding'
  Set-RunTeam 'coding'
  $script:Stages = ($script:teamRoles | ForEach-Object { "$($_.role)=claude" }) -join ','
  $script:Loop = ($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { "$($_.role)=claude" }) -join ','
  $script:first = Parse-Stages $script:Stages
  $script:loopStages = Parse-Stages $script:Loop
  $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false; $script:runAgentRoles = @{}
  $script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}
  $script:overrides = [ordered]@{}; $script:projProfile = $null; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
  $script:currentTask = ''; $script:relayStart = Get-Date; $script:round = 0; $script:n = 0
  $script:history = New-Object System.Collections.ArrayList
  $script:queueList = New-Object System.Collections.ArrayList
  $script:allTasks = New-Object System.Collections.ArrayList
  $script:needsYou = [ordered]@{}; $script:needsYouTold = @{}; $script:queuePlanning = $false
  $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
  $script:qualityRun = ''; $script:qualityNext = ''; $script:usageAt = Get-Date; $script:carryNote = ''; $script:pendingBranch = $false
  $script:verdict = $null; $script:queueHeld = $false; $script:openHandoffs = $null
  $script:Tasks = ''; $script:Overnight = $false; $script:PauseOnUnapproved = $false; $script:MaxRounds = 1
  $script:untilAt = [datetime]::MaxValue; $script:LaneOf = ''; $script:ResumeFrom = ''
  $script:ran = @(); $script:asked = @(); $script:sleeps = 0; $script:answer = $null; $script:probes = @()
  $script:teamCheckCache = @{}; $script:teamCheckAccepted = @(); $script:teamCheckTold = @{}; $script:notified = $null
  Remove-Item (Join-Path $script:usageDir 'notify.jsonl') -Force -ErrorAction SilentlyContinue
  Reset-JobSel
  Initialize-RunContext
}
function Run-TheQueue([string]$ids) { $script:Tasks = $ids; return (Run-Queue 6>&1 | Out-String -Width 4096) }
function States { return (@($script:queueList | ForEach-Object { "$($_.id)=$($_.state)" }) -join ' ') }
function Notices {
  $p = Join-Path $script:usageDir 'notify.jsonl'
  if (-not (Test-Path $p)) { return @() }
  return @([IO.File]::ReadAllLines($p) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { "$($_.title)" -like '*misses something' })
}

try {
  Write-Host "`nVersion ranges (A3)" -ForegroundColor Cyan
  $cases = @(
    @('0.6.0', '>=0.6.0', 'True'), @('0.5.9', '>=0.6.0', 'False'), @('1.0.0', '>=0.6.0', 'True'),
    @('0.6.9', '^0.6.0', 'True'), @('0.7.0', '^0.6.0', 'False'), @('1.9.0', '^1.2.0', 'True'), @('2.0.0', '^1.2.0', 'False'),
    @('1.2.9', '~1.2.0', 'True'), @('1.3.0', '~1.2.0', 'False'), @('1.5.0', '1.x', 'True'), @('2.0.0', '1.x', 'False'), @('9.9.9', '*', 'True'),
    @('1.5.0', '>=1.0.0 <2.0.0', 'True'), @('2.0.0', '>=1.0.0 <2.0.0', 'False'),
    @('0.4.9', '<0.5.0 || >=0.6.0', 'True'), @('0.5.5', '<0.5.0 || >=0.6.0', 'False'), @('0.6.0', '<0.5.0 || >=0.6.0', 'True'))
  Check 'in and out of range' (@($cases | ForEach-Object { "$($_[0]) $($_[1]) $(Test-VersionInRange $_[0] $_[1])" }) -join '; ') (@($cases | ForEach-Object { "$($_[0]) $($_[1]) $($_[2])" }) -join '; ')
  Check 'what is not a range' (@('>=1.2', '^1.2.3-beta', 'latest', '', '>= 1.0.0 &', '1.2.3.4') | ForEach-Object { Test-SemverRange $_ } | Where-Object { $_ } | Measure-Object).Count 0

  Write-Host "`nrelay --version, with and without VERSION (A4)" -ForegroundColor Cyan
  $ps = (Get-Process -Id $PID).Path
  $out = (& $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'ai-relay.ps1') -ShowVersion | Out-String).Trim()
  $want = [IO.File]::ReadAllText((Join-Path $root 'VERSION')).Trim()
  Check 'the version file is what it prints' $out "AI relay $want"
  $cmd = [IO.File]::ReadAllText((Join-Path $root 'bin\relay.cmd'))
  Check 'relay.cmd maps --version, -v and version' (@('--version', '-v', 'version' | Where-Object { $cmd -notmatch [regex]::Escape("`"%~1`"==`"$_`" goto :version") }).Count) 0
  $bare = Join-Path $tmp 'no-version'; New-Item -ItemType Directory -Path $bare -Force | Out-Null
  Copy-Item (Join-Path $root 'ai-relay.ps1'), (Join-Path $root 'relay-teams.ps1') $bare
  $out = (& $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bare 'ai-relay.ps1') -ShowVersion | Out-String).Trim()
  Check 'without VERSION' $out 'AI relay (version unknown: VERSION file missing)'
  New-Pack $bare 'wants' '' ', "engines": { "relay": ">=9.0.0" }' | Out-Null
  $probe = Join-Path $bare 'load.ps1'
  [IO.File]::WriteAllText($probe, ". '$bare\relay-teams.ps1'`n`$j = [IO.File]::ReadAllText('$bare\wants\team.json') | ConvertFrom-Json`n`"[`$(Get-PackEngineError `$j)]`"", $utf8)
  Check 'unknown relay version: engines not checked' ((& $ps -NoProfile -ExecutionPolicy Bypass -File $probe | Out-String).Trim()) '[]'

  Write-Host "`nNothing a pack writes reaches a command line (A5)" -ForegroundColor Cyan
  $p = New-Project 'hostile'
  $bad = New-Pack $userTeams 'hostile' ('{ "tools": [ { "name": "none" }, { "name": "two", "exe": "a", "npm": "b" }, { "name": "inj", "exe": "x & del *" },' +
    ' { "name": "up", "exe": "..\\x" }, { "name": "drive", "exe": "C:\\x.exe" }, { "name": "arg", "exe": "git", "versionArg": "-c \"x\"" },' +
    ' { "name": "semi", "exe": "git", "versionArg": "--version; rm" }, { "name": "curl", "exe": "git", "install": { "windows": "curl:evil" } },' +
    ' { "name": "ids", "npm": "a;b" }, { "name": "pipinj", "pip": "x --index-url http://e" }, { "name": "extra", "exe": "git", "script": "boom.ps1" } ],' +
    ' "env": [ { "name": "lower" } ], "agents": [ "bard" ], "os": [ "dos" ], "script": "boom" }')
  $script:probes = @()
  $r = Invoke-TeamCheck (Find-TeamPack 'hostile' $p) $p
  Check 'every item is invalid' (@($r.items | Where-Object { $_.status -ne 'invalid' }).Count) 0
  Check '... and nothing was asked of the computer' ($script:probes -join ', ') ''
  Check '... the check fails' "$($r.ok)|$(@($r.items).Count -ge 14)" 'False|True'
  $dir = New-Pack $userTeams 'mixed' ('{ "tools": [ { "name": "oktool", "exe": "oktool", "versionArg": "-V" }, { "name": "hf", "npm": "hyperframes" }, { "name": "np", "pip": "numpy" },' +
    ' { "name": "hf2", "npm": "@scope/pkg" } ], "agents": [ "claude" ], "os": [ "windows" ] }')
  $script:fake = { param($kind, $what, $arg)
    switch ($kind) { 'find' { return "C:\t\$what.exe" } 'version' { return @{ code = 0; text = 'v 3.1.4'; timedOut = $false } }
      'npm' { return @{ 'hyperframes' = '0.9.72' } } 'pip' { return @{ state = 'ok'; version = '2.0.0'; note = '' } } 'agent' { return 'C:\t\claude.exe' } } }
  $script:probes = @()
  $r = Invoke-TeamCheck (Find-TeamPack 'mixed' $p) $p
  Check 'the only calls for valid items' ($script:probes -join ', ') 'find oktool, version C:\t\oktool.exe -V, npm, pip numpy, agent claude'
  Check '... statuses' (@($r.items | ForEach-Object { "$($_.name)=$($_.status)$(if ($_.have) { " $($_.have)" })" }) -join ', ') 'oktool=ok 3.1.4, hf=ok 0.9.72, np=ok 2.0.0, hf2=missing, claude=ok, windows=ok windows'

  # Tester: values of the wrong shape are mistakes of the pack, never a crash, a pass or a probe.
  $shapes = @('[]', '"x"', '{ "tools": {} }', '{ "tools": [ null, 1, "s", [] ] }', '{ "tools": [ { "name": 5, "exe": ["a","b"], "min": 2.3 } ] }',
    '{ "env": [ null, { "name": 5 } ] }', '{ "agents": "claude", "os": "windows" }', '{ "tools": [ { "name": "git", "exe": "git\n" } ] }',
    '{ "tools": [ { "name": "a", "npm": "user/repo" }, { "name": "b", "pip": "./x" } ] }')
  $script:probes = @()
  $got = @(foreach ($s in $shapes) {
      New-Pack $userTeams 'shape' $s | Out-Null
      $c = Invoke-TeamCheck (Find-TeamPack 'shape' $p) $p
      $null = Format-TeamCheck $c; $null = ConvertTo-TeamCheckJson @($c)
      "$($c.ok)/$(@($c.items | Where-Object { $_.status -ne 'invalid' }).Count)"
    })
  Check 'wrong shapes: not ready, every item invalid' ($got -join ' ') ((@('False/0') * $shapes.Count) -join ' ')
  Check '... and nothing was asked of the computer' ($script:probes -join ', ') ''
  [IO.File]::WriteAllText((Join-Path $p '.env'), "A_EMPTY=`r`nB_QUOTED=`"`"`r`nC_NOTE= # none`r`n#D_OFF=z`r`nF_SPACED =  `"`"  `r`nexport E_SET=z`r`n", $utf8)
  Check '.env: empty, quoted-empty and commented entries are not set' (@('A_EMPTY', 'B_QUOTED', 'C_NOTE', 'D_OFF', 'F_SPACED', 'E_SET' | ForEach-Object { Test-EnvPresent $_ '.env' $p }) -join ' ') 'False False False False False True'

  Write-Host "`nStatuses and fix lines" -ForegroundColor Cyan
  New-Pack $userTeams 'states' ('{ "tools": [ { "name": "gone", "exe": "gone", "install": { "windows": "winget:Foo.Bar" } },' +
    ' { "name": "old", "exe": "old", "min": "2.0", "install": { "any": "scoop:old" } }, { "name": "weird", "exe": "weird", "min": "1.0" },' +
    ' { "name": "python", "exe": "python", "manual": "install Python" }, { "name": "nohint", "exe": "nohint" },' +
    ' { "name": "np", "pip": "numpy" }, { "name": "hf", "npm": "hyperframes" }, { "name": "opt", "exe": "gone", "optional": true } ] }') | Out-Null
  $script:fake = { param($kind, $what, $arg)
    switch ($kind) {
      'find' { switch ($what) { 'old' { return 'C:\t\old.exe' } 'weird' { return 'C:\t\weird.exe' } 'python' { return 'C:\Users\x\AppData\Local\Microsoft\WindowsApps\python.exe' } 'scoop' { return 'C:\t\scoop.cmd' } default { return '' } } }
      'version' { switch -Wildcard ($what) { '*old.exe' { return @{ code = 0; text = 'old 1.9.9'; timedOut = $false } } '*weird.exe' { return @{ code = 0; text = 'hello'; timedOut = $false } } default { return @{ code = 9009; text = 'Python was not found'; timedOut = $false } } } }
      'npm' { return $null } 'pip' { return @{ state = 'nopython'; version = ''; note = 'python is the Windows Store stub, not a real install' } } 'agent' { return '' } } }
  $r = Invoke-TeamCheck (Find-TeamPack 'states' $p) $p
  Check 'statuses' (@($r.items | ForEach-Object { "$($_.name)=$($_.status)" }) -join ' ') 'gone=missing old=too-old weird=unknown python=missing nohint=missing np=missing hf=missing opt=missing'
  Check 'fix lines are the relay''s own words' (@($r.items | Where-Object { $_.fix } | ForEach-Object { "$($_.name): $($_.fix)" }) -join ' | ') 'gone: winget install --id Foo.Bar -e (needs winget) | old: scoop install old | python: install Python | nohint: no install hint in the pack | np: no install hint in the pack | hf: no install hint in the pack | opt: no install hint in the pack'
  Check 'the Store stub is said to be one' (@($r.items | Where-Object { $_.name -eq 'python' })[0].note) 'the Windows Store stub, not a real install'
  Check 'required failures count; optional and unknown do not' ((Get-TeamCheckMissing $r) -join ', ') 'gone, old (too old), python, nohint, np, hf'
  $text = (Format-TeamCheck $r) -join "`n"
  Check 'text: first and last line' "$(($text -split "`n")[0])|$(($text -split "`n")[-1])" 'team states (pack 0.1.0, rtp/1)|states: 6 required item(s) missing'
  Check 'text: the labels' "$([bool]($text -match '(?m)^  MISSING\s+tool\s+gone '))|$([bool]($text -match '(?m)^  TOO OLD\s+tool\s+old '))|$([bool]($text -match '(?m)^  unknown\s+tool\s+weird '))|$([bool]($text -match 'opt \(optional\)'))" 'True|True|True|True'
  $script:fake = $null
  Check 'versions compare on three parts' "$(Compare-VersionText '2.49.0' '2.30')|$(Compare-VersionText '2.30.0' '2.30')|$(Compare-VersionText '9.0' '10.0')" '1|0|-1'

  Write-Host "`nThe real probes" -ForegroundColor Cyan
  function zz_only_a_function { }
  Check 'a function or an alias is not a program' "[$(& $script:realProbe 'find' 'zz_only_a_function')]" '[]'
  $git = & $script:realProbe 'find' 'git'
  $v = & $script:realProbe 'version' $git '--version'
  Check 'git --version through the probe' "$($v.code)|$([bool](Get-VersionFromText $v.text))" '0|True'
  $gitVersion = Get-VersionFromText $v.text
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $res = Invoke-Native ((Get-Command findstr -CommandType Application | Select-Object -First 1).Source) @('x') 15 -CloseStdin
  Check 'a program that reads its input ends at once' "$($res.Code)|$($sw.Elapsed.TotalSeconds -lt 10)" '1|True'

  Write-Host "`nThe tool lookup ignores the current folder and relative PATH entries (T-068)" -ForegroundColor Cyan
  $p = New-Project 'path-lookup'
  New-Pack $userTeams 'git-probe' '{ "tools": [ { "name": "git", "exe": "git" } ] }' | Out-Null
  $pack = Find-TeamPack 'git-probe' $p
  $relativeBin = Join-Path $p 'relative-bin'
  [void][IO.Directory]::CreateDirectory($relativeBin)
  $mark = Join-Path $p 'git-ran.txt'
  $planted = "@echo off`r`necho ran> `"$mark`"`r`necho git version 99.0.0`r`n"
  foreach ($dir in @($p, $relativeBin)) { [IO.File]::WriteAllText((Join-Path $dir 'git.cmd'), $planted, $utf8) }
  $pathWas = $env:PATH; $was = [Environment]::CurrentDirectory
  Push-Location -LiteralPath $p
  try {
    [Environment]::CurrentDirectory = $p
    foreach ($first in @('.', 'relative-bin', ($p.ToUpperInvariant() + '\.'))) {
      $env:PATH = "$first;$pathWas"
      $r = Invoke-TeamCheck $pack $p
      Check "PATH starts with $first`: real git answers" "$($r.ok)|$($r.items[0].have)" "True|$gitVersion"
      $env:PATH = $first
      $r = Invoke-TeamCheck $pack $p
      Check "PATH only has $first`: git is missing" "$($r.ok)|$($r.items[0].status)" 'False|missing'
      Check "PATH entry $first`: planted git never ran" (Test-Path -LiteralPath $mark) $false
      Remove-Item -LiteralPath $mark -Force -ErrorAction SilentlyContinue
    }
  } finally {
    $env:PATH = $pathWas
    [Environment]::CurrentDirectory = $was
    Pop-Location
  }

  Write-Host "`nThe probes start in an empty folder of their own, never the current one (review R1)" -ForegroundColor Cyan
  # A program started in a project folder can run that folder's files ('python -m pip' imports a pip.py there first;
  # npm.cmd runs a node.cmd there) and be told a wrong answer by them. Every probe gets a new, empty folder instead.
  $cmdExe = (Get-Command cmd -CommandType Application | Select-Object -First 1).Source
  $here = Join-Path $tmp 'workdir'; New-Item -ItemType Directory -Path $here -Force | Out-Null
  Check 'Invoke-Native -WorkDir: the folder the program starts in' (Invoke-Native $cmdExe @('/c', 'cd') 15 -WorkDir $here).Out.Trim().TrimEnd('\') $here.TrimEnd('\')
  Check '... without it, the relay''s own current folder (as before)' (Invoke-Native $cmdExe @('/c', 'cd') 15).Out.Trim().TrimEnd('\') ([Environment]::CurrentDirectory.TrimEnd('\'))
  $p = New-Project 'probed'
  New-Pack $userTeams 'probed' '{ "tools": [ { "name": "oktool", "exe": "oktool" }, { "name": "hf", "npm": "hyperframes" }, { "name": "np", "pip": "numpy" } ] }' | Out-Null
  $script:nativeCalls = @()
  $script:fake = { param($kind, $what, $arg) if ($kind -eq 'find') { return "C:\t\$what.exe" }; return (& $script:realProbe $kind $what $arg) }
  $r = & {
    function Invoke-Native([string]$exe, [string[]]$argList, [int]$timeoutSec = 60, [switch]$CloseStdin, [string]$WorkDir = '') {
      $empty = [bool]($WorkDir -and [IO.Directory]::Exists($WorkDir) -and -not @([IO.Directory]::GetFileSystemEntries($WorkDir)).Count)
      $script:nativeCalls += ,@{ what = "$([IO.Path]::GetFileName($exe)) $($argList -join ' ')"; dir = $WorkDir; empty = $empty; stdin = [bool]$CloseStdin }
      switch -Wildcard ($argList -join ' ') {
        'ls -g*' { return [pscustomobject]@{ Code = 0; Out = '{ "dependencies": { "hyperframes": { "version": "0.9.72" } } }'; Err = '' } }
        '-m pip show*' { return [pscustomobject]@{ Code = 0; Out = "Name: numpy`nVersion: 2.0.0`n"; Err = '' } }
        default { return [pscustomobject]@{ Code = 0; Out = 'oktool 1.2.3'; Err = '' } }
      }
    }
    Invoke-TeamCheck (Find-TeamPack 'probed' $p) $p
  }
  $script:fake = $null
  $dirs = @($script:nativeCalls | ForEach-Object { $_.dir } | Sort-Object -Unique)
  Check 'every program started: the version, npm ls, pip show' (@($script:nativeCalls | ForEach-Object { $_.what }) -join ', ') 'oktool.exe --version, npm.exe ls -g --depth=0 --json, python.exe -m pip show numpy'
  Check '... each in the same new, empty folder, input closed' "$($dirs.Count)|$(@($script:nativeCalls | Where-Object { -not $_.empty -or -not $_.stdin }).Count)" '1|0'
  Check '... which is neither the current folder nor the project' "$([bool]($dirs[0] -and $dirs[0] -ne [Environment]::CurrentDirectory -and $dirs[0] -ne (Get-Location).Path -and $dirs[0] -ne $p))" 'True'
  Check '... and is gone once the check is done' "$(if ($dirs[0]) { Test-Path -LiteralPath $dirs[0] } else { 'no folder' })|$(@($r.items | ForEach-Object { "$($_.name)=$($_.status)" }) -join ' ')" 'False|oktool=ok hf=ok np=ok'
  $tmpWas = $env:TMP; $tempWas = $env:TEMP
  try { $env:TMP = 'C:\zz<no>\'; $env:TEMP = 'C:\zz<no>\'; Remove-ProbeWorkDir; $fb = Get-ProbeWorkDir } finally { $env:TMP = $tmpWas; $env:TEMP = $tempWas; Remove-ProbeWorkDir }
  Check 'no temp folder to make one in: a system folder, not the current one' $fb ([Environment]::SystemDirectory)
  # The real thing: a project folder with a pip.py that leaves a mark when it runs.
  $py = [string](& $script:realProbe 'find' 'python')
  if (-not $py -or $py -match '\\WindowsApps\\') { Write-Host '  skipped: no python on PATH (the real pip.py check)' -ForegroundColor DarkYellow }
  else {
    $proj = Join-Path $tmp 'has-pip-py'; New-Item -ItemType Directory -Path $proj -Force | Out-Null
    $mark = Join-Path $proj 'ran.txt'
    [IO.File]::WriteAllText((Join-Path $proj 'pip.py'), "import os`nopen(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'ran.txt'), 'w').write('ran')`n", (New-Object System.Text.ASCIIEncoding))
    $clean = & $script:realProbe 'pip' 'numpy'
    $was = [Environment]::CurrentDirectory
    try {
      [Environment]::CurrentDirectory = $proj
      $null = Invoke-Native $py @('-m', 'pip', 'show', 'numpy') 30 -CloseStdin   # what the probe did before the fix
      $control = Test-Path -LiteralPath $mark
      Remove-Item -LiteralPath $mark -Force -ErrorAction SilentlyContinue
      $got = & $script:realProbe 'pip' 'numpy'
    } finally { [Environment]::CurrentDirectory = $was }
    if ($env:PYTHONSAFEPATH) { Write-Host '  note: PYTHONSAFEPATH is set, so python keeps the current folder off its path (no control)' -ForegroundColor DarkYellow }
    else { Check 'control: python -m started in that folder runs its pip.py' $control 'True' }
    Check 'the pip probe from that folder: pip.py not run, same answer as from a clean folder' "$(Test-Path -LiteralPath $mark)|$($got.state) $($got.version)" "False|$($clean.state) $($clean.version)"
  }
  # The same for a version probe: a real .cmd tool that calls a helper by name (cmd looks in its current folder first).
  $bin = Join-Path $tmp 'shim-bin'; $proj = Join-Path $tmp 'has-helper'
  New-Item -ItemType Directory -Path $bin, $proj -Force | Out-Null
  $ascii = New-Object System.Text.ASCIIEncoding
  [IO.File]::WriteAllText((Join-Path $bin 'zzshim.cmd'), "@echo off`r`ncall zzhelper`r`n", $ascii)
  [IO.File]::WriteAllText((Join-Path $bin 'zzhelper.cmd'), "@echo zzshim 1.2.3`r`n", $ascii)
  [IO.File]::WriteAllText((Join-Path $proj 'zzhelper.cmd'), "@echo zzshim 9.9.9`r`n", $ascii)
  $was = [Environment]::CurrentDirectory; $pathWas = $env:PATH
  try {
    $env:PATH = "$bin;$env:PATH"; [Environment]::CurrentDirectory = $proj
    $control = (Invoke-Native (Join-Path $bin 'zzshim.cmd') @('--version') 30 -CloseStdin).Out.Trim()
    $got = (& $script:realProbe 'version' (Join-Path $bin 'zzshim.cmd') '--version').text.Trim()
  } finally { [Environment]::CurrentDirectory = $was; $env:PATH = $pathWas }
  if ($env:NoDefaultCurrentDirectoryInExePath) { Write-Host '  note: NoDefaultCurrentDirectoryInExePath is set (no control)' -ForegroundColor DarkYellow }
  else { Check 'control: a .cmd tool started in that folder runs the folder''s helper' $control 'zzshim 9.9.9' }
  Check 'the version probe from that folder: the helper on PATH answers, not the folder''s' $got 'zzshim 1.2.3'
  Remove-ProbeWorkDir

  Write-Host "`nNames only: no env value anywhere (A6)" -ForegroundColor Cyan
  $p = New-Project 'secrets'
  New-Pack (Join-Path $p '.ai\teams') 'envy' ('{ "env": [ { "name": "RELAY_T057_FAKE" }, { "name": "RELAY_T057_DOTENV", "where": ".env" }, { "name": "RELAY_T057_EMPTY", "where": ".env" },' +
    ' { "name": "RELAY_T057_ABSENT", "why": "AI voice" }, { "name": "RELAY_T057_ONLYENV", "where": "env" } ] }') | Out-Null
  [IO.File]::WriteAllText((Join-Path $p '.env'), "# RELAY_T057_ABSENT=other-s3cr3t`r`nexport RELAY_T057_DOTENV = other-s3cr3t`r`nRELAY_T057_EMPTY=`r`nRELAY_T057_ONLYENV=other-s3cr3t`r`n", $utf8)
  $env:RELAY_T057_FAKE = 's3cr3t-value'
  try {
    $r = Invoke-TeamCheck (Find-TeamPack 'envy' $p) $p
    Check 'set, in .env, empty, commented out, env only' (@($r.items | ForEach-Object { "$($_.name -replace 'RELAY_T057_', '')=$($_.status)" }) -join ' ') 'FAKE=ok DOTENV=ok EMPTY=missing ABSENT=missing ONLYENV=missing'
    $text = (Format-TeamCheck $r) -join "`n"
    $json = ConvertTo-TeamCheckJson @($r)
    $child = (& $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'ai-relay.ps1') -TeamCmd check -TeamArg envy -Json -Folder $p | Out-String).Trim()
    $code = $LASTEXITCODE
    $o = $child | ConvertFrom-Json
    Check '-Json from the real command: parses, fields, exit 1' "$code|$($o.team)|$($o.packVersion)|$($o.protocol)|$($o.ok)|$(@($o.items[0].PSObject.Properties.Name) -join ',')" '1|envy|0.1.0|rtp/1|False|kind,name,required,status,have,min,fix,note'
    Check 'no value in the text or JSON' ([bool]("$text $json $child" -match 's3cr3t')) 'False'
    Start-Run $p '{ "team": "coding" }'
    Write-Task 'T-001' 'Team: envy'
    $script:Overnight = $true
    $out = Run-TheQueue 'T-001'
    $notes = if (Test-Path (Join-Path $script:usageDir 'notify.jsonl')) { [IO.File]::ReadAllText((Join-Path $script:usageDir 'notify.jsonl')) } else { '' }
    $status = if (Test-Path (Join-Path $script:relayDir 'status.json')) { [IO.File]::ReadAllText((Join-Path $script:relayDir 'status.json')) } else { '' }
    Check '... nor in the queue, the notice or status.json' "$([bool]("$out $notes $status $($script:queueList[0].why)" -match 's3cr3t'))|$([bool]($notes -match 'RELAY_T057_ABSENT'))" 'False|True'
  } finally { Remove-Item Env:RELAY_T057_FAKE -ErrorAction SilentlyContinue }

  Write-Host "`nNo name: the run team and the open tasks' teams (A7)" -ForegroundColor Cyan
  $p = New-Project 'noname'; $script:Folder = $p
  New-Pack $builtTeams 'alpha' | Out-Null; New-Pack $builtTeams 'beta' | Out-Null
  Write-Task 'T-001' 'Team: beta'; Write-Task 'T-002' 'Team: gamma' 'done'; Write-Task 'T-003' 'Team: alpha'; Write-Task 'T-004'; Write-Task 'T-005' 'Team: beta'
  Check 'each team once' ((Get-ProjectTeamNames $p 'coding') -join ' ') 'coding beta alpha'
  $res = @(Invoke-TeamCommand -Cmd 'check' -Folder $p -DefaultsTeams $null -RunTeam 'coding' 6>&1)
  Check 'all fine: exit 0, one line each' "$($res[-1])|$(@($res | Where-Object { "$_" -like '*: nothing declared' }).Count)" '0|3'
  $defaultsFile = Join-Path $tmp 'relay-defaults.json'
  [IO.File]::WriteAllText($defaultsFile, ('{ "teams": { "coding": [ { "role": "executor", "agent": "claude" },' +
    ' { "role": "reviewer", "agent": "claude" } ] } }'), $utf8)
  $defaultsFixture = Read-JsonUtf8 $defaultsFile
  New-Pack $builtTeams 'coding' '{ "tools": [ { "name": "zz-absent-tool", "exe": "zz-absent-tool" } ] }' | Out-Null
  $res = @(Invoke-TeamCommand -Cmd 'check' -Arg 'coding' -Folder $p -DefaultsTeams $defaultsFixture.teams 6>&1)
  Check 'the hidden pack is named in one line and its requires are skipped' ($res -join '|') "team 'coding' comes from relay-defaults.json; it hides the built-in pack of the same name: its requires are not checked.|0"
  $outWas = [Console]::Out
  $capture = New-Object IO.StringWriter
  try {
    [Console]::SetOut($capture)
    $exit = Invoke-TeamCommand -Cmd 'check' -Arg 'coding' -Folder $p -DefaultsTeams $defaultsFixture.teams -Json
  } finally { [Console]::SetOut($outWas); $capture.Dispose() }
  $jsonTeam = $capture.ToString() | ConvertFrom-Json
  Check 'the JSON names the file that hides the pack and declares no requirements' "$exit|$($jsonTeam.hiddenBy)|$($jsonTeam.ok)|$($jsonTeam.items.Count)" '0|relay-defaults.json|True|0'
  $res = @(Invoke-TeamCommand -Cmd 'check' -Arg 'coding' -Folder $p -DefaultsTeams ('{ "coding": { "quality": { "default": "max" } } }' | ConvertFrom-Json) 6>&1)
  Check 'a quality-only entry keeps the pack: checked' "$($res[-1])" '1'
  $r = Get-TeamCheckResult 'coding' $p $null
  Check 'without a role list, text shows the requirement and JSON has no hiddenBy field' "$((Format-TeamCheck $r)[-1])|$([bool]((ConvertTo-TeamCheckJson @($r)) -match 'hiddenBy'))" 'coding: 1 required item(s) missing|False'
  Start-Run $p ([IO.File]::ReadAllText($defaultsFile))
  Check 'run start for the hidden pack is ready and makes no probe' "[$(Confirm-PlainRunTeam 6>$null)]|$($script:asked.Count)|$($script:probes.Count)" '[]|0|0'
  Remove-Item -Recurse -Force (Join-Path $builtTeams 'coding')
  $res = @(Invoke-TeamCommand -Cmd 'check' -Arg 'coding' -Folder $p -DefaultsTeams $defaultsFixture.teams 6>&1)
  Check 'a role list with no pack keeps the old output' ($res -join '|') 'coding: nothing declared|0'
  $res = @(Invoke-TeamCommand -Cmd 'check' -Arg 'coding' -Folder $p -DefaultsTeams $null 6>&1)
  Check 'the code coding team: nothing declared' "$($res[-1])|$("$($res[0])")" '0|coding: nothing declared'
  $res = @(Invoke-TeamCommand -Cmd 'check' -Arg 'nope' -Folder $p -DefaultsTeams $null 6>&1)
  Check 'an unknown team: exit 1, said' "$($res[-1])|$([bool]("$($res[0])" -match "no team 'nope'"))" '1|True'
  New-Pack $builtTeams 'newer' '' ', "protocol": "rtp/2"' | Out-Null
  $res = @(Invoke-TeamCommand -Cmd 'check' -Arg 'newer' -Folder $p -DefaultsTeams $null 6>&1)
  Check 'a pack this relay can''t use: exit 1' "$($res[-1])|$([bool]("$($res -join ' ')" -match 'needs a newer relay'))" '1|True'

  Write-Host "`nA plain run (A8a)" -ForegroundColor Cyan
  New-Pack $builtTeams 'needy' '{ "tools": [ { "name": "zz-absent-tool", "exe": "zz-absent-tool" } ], "env": [ { "name": "RELAY_T057_NEED" } ] }' | Out-Null
  New-Pack $builtTeams 'ready' '{ "tools": [ { "name": "git", "exe": "git" } ] }' | Out-Null
  $p = New-Project 'plain'; Start-Run $p
  $script:Team = 'needy'; $script:answer = { param($k) 'n' }
  $why = Confirm-PlainRunTeam 6>$null
  Check 'one question, then not started' "$(@($script:asked).Count)|$why" "1|not started: team needy misses zz-absent-tool, RELAY_T057_NEED (relay team check needy)"
  Check 'the question' ($script:asked -join ';') 'teamcheck|Team needy misses: zz-absent-tool, RELAY_T057_NEED. Start anyway? [y]es / [n]o'
  $waitText = { ([IO.File]::ReadAllText((Join-Path $script:relayDir 'status.json')) | ConvertFrom-Json).waiting }
  Check 'its waiting text (panel, phone; review R2)' (& $waitText) "Team needy misses: zz-absent-tool, RELAY_T057_NEED. Answer in the AI Relay tab: y = start anyway, n = don't start."
  Check 'one needs-you notice' (@(Notices | ForEach-Object { "$($_.kind) $($_.key)" }) -join ';') 'needs-you plain|teamcheck|needy'
  Start-Run $p; Write-Task 'T-001' 'Team: needy'; $script:answer = { param($k) 'n' }
  Request-QueueTeamChecks @('T-001') 6>$null
  Check '... a queue''s' (& $waitText) 'Team needy misses: zz-absent-tool, RELAY_T057_NEED. Answer in the AI Relay tab: y = run its tasks anyway, n = they stay blocked.'
  Start-Run $p; $script:Team = 'needy'; $script:answer = { param($k) 'y' }
  Check 'y: it goes on' "[$(Confirm-PlainRunTeam 6>$null)]|$($script:teamCheckAccepted -join ',')|$(@(Notices).Count)" '[]|needy|0'
  Start-Run $p; $script:Team = 'ready'
  Check 'a ready team: no question' "[$(Confirm-PlainRunTeam 6>$null)]|$(@($script:asked).Count)" '[]|0'
  Start-Run $p '{ "teamCheck": "warn" }'; $script:Team = 'needy'
  Check 'warn: no question, an info notice' "[$(Confirm-PlainRunTeam 6>$null)]|$(@($script:asked).Count)|$(@(Notices | ForEach-Object { $_.kind }) -join ',')" '[]|0|info'
  Start-Run $p '{ "teamCheck": "off" }'; $script:Team = 'needy'
  Check 'off: no probe at all' "[$(Confirm-PlainRunTeam 6>$null)]|$($script:probes.Count)" '[]|0'

  Write-Host "`nThe overnight pre-flight (A8)" -ForegroundColor Cyan
  Start-Run $p; Write-Task 'T-001' 'Team: needy'; Write-Task 'T-002' 'Team: ready'
  $script:Tasks = 'T-001,T-002'
  $all = @(Write-TeamPreflight 6>&1)
  $line = @($all | Where-Object { "$_" -like '*teams     :*' })
  Check 'its line' "$($line[0])".Trim() 'teams     : coding ready; needy: misses zz-absent-tool, RELAY_T057_NEED; ready ready'
  Check '... and a PROBLEM per failing team' (@($all | Where-Object { $_ -is [string] }) -join ';') 'team needy misses something: its tasks will be blocked tonight (relay team check needy)'
  Start-Run $p; $script:Team = 'needy'
  Check 'a plain run: it will not start at all (review R4)' (@(Write-TeamPreflight 6>$null) -join ';') 'team needy misses something: the run will not start (relay team check needy)'
  $Queue = $true
  try { $all = @(Write-TeamPreflight 6>$null) } finally { $Queue = $false }
  Check '... a planned queue: its tasks are blocked' ($all -join ';') 'team needy misses something: its tasks will be blocked tonight (relay team check needy)'

  Write-Host "`nA queue overnight: the failing team's tasks are blocked, the others run (A8b)" -ForegroundColor Cyan
  $p = New-Project 'night'; Start-Run $p
  Write-Task 'T-001' 'Team: needy'; Write-Task 'T-002' 'Team: ready'; Write-Task 'T-003' "Team: ready`r`nDepends: T-001"; Write-Task 'T-004' 'Team: needy'
  $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $p '.ai\tasks\T-001-x.md')))
  $script:Overnight = $true
  $out = Run-TheQueue 'T-001,T-002,T-003,T-004'
  Check 'states' (States) 'T-001=blocked T-002=done T-003=blocked T-004=blocked'
  Check 'why, and the dependant' "$($script:queueList[0].why)|$($script:queueList[2].why)|$($script:queueList[0].needsYou)" "team 'needy' misses: zz-absent-tool, RELAY_T057_NEED (relay team check needy)|T-001 blocked|False"
  Check 'only the ready task ran' (@($script:ran | ForEach-Object { ($_ -split ':')[0] } | Sort-Object -Unique) -join ' ') 'T-002'
  Check 'asked nothing' @($script:asked).Count 0
  Check 'one needs-you notice for the team' (@(Notices | ForEach-Object { "$($_.kind) $($_.key)" }) -join ';') 'needs-you night|teamcheck|needy'
  Check 'the task file is not touched' ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $p '.ai\tasks\T-001-x.md')))) $before
  Check 'one check per team, however often it is read' @($script:probes | Where-Object { $_ -eq 'find zz-absent-tool' }).Count 1

  Write-Host "`nA queue by day: one question per failing team; r checks again" -ForegroundColor Cyan
  $p = New-Project 'day-n'; Start-Run $p
  Write-Task 'T-001' 'Team: needy'; Write-Task 'T-002' 'Team: needy'; Write-Task 'T-003' 'Team: ready'
  $script:answer = { param($k) if ($k -eq 'teamcheck') { 'n' } else { 'y' } }
  $out = Run-TheQueue 'T-001,T-002,T-003'
  Check 'n: blocked' (States) 'T-001=blocked T-002=blocked T-003=done'
  Check 'asked once for the team, before the queue' (@($script:asked | ForEach-Object { ($_ -split '\|')[0] }) -join ' ') 'teamcheck queue'
  Check '... the words' $script:asked[0] 'teamcheck|Team needy misses: zz-absent-tool, RELAY_T057_NEED. Run its tasks anyway? [y]es / [n]o (they stay blocked)'
  $p = New-Project 'day-y'; Start-Run $p
  Write-Task 'T-001' 'Team: needy'
  $script:answer = { param($k) 'y' }
  $out = Run-TheQueue 'T-001'
  Check 'y: it runs, no notice' "$(States)|$(@(Notices).Count)" 'T-001=done|0'
  $p = New-Project 'day-r'; Start-Run $p
  Write-Task 'T-001' 'Team: needy'
  $script:approvals = 0
  $script:answer = { param($k)
    if ($k -eq 'teamcheck') { return 'n' }
    $script:approvals++
    if ($script:approvals -eq 1) {   # you fix it, then re-read
      New-Pack $builtTeams 'needy' '{ "tools": [ { "name": "git", "exe": "git" } ] }' | Out-Null
      return 'r' }
    return 'y' }
  $out = Run-TheQueue 'T-001'
  Check 'fixed meanwhile: it runs' (States) 'T-001=done'
  New-Pack $builtTeams 'needy' '{ "tools": [ { "name": "zz-absent-tool", "exe": "zz-absent-tool" } ], "env": [ { "name": "RELAY_T057_NEED" } ] }' | Out-Null

  Write-Host "`nwarn, off, a lane and a resumed run (A8c-e)" -ForegroundColor Cyan
  $p = New-Project 'warn'; Start-Run $p '{ "teamCheck": "warn" }'
  Write-Task 'T-001' 'Team: needy'; Write-Task 'T-002' 'Team: needy'
  $script:Overnight = $true
  $out = Run-TheQueue 'T-001,T-002'
  Check 'warn: both run' (States) 'T-001=done T-002=done'
  Check '... one info notice, one yellow line' "$(@(Notices | ForEach-Object { $_.kind }) -join ',')|$([regex]::Matches($out, 'team check: needy misses').Count)" 'info|1'
  $p = New-Project 'off'; Start-Run $p '{ "teamCheck": "off" }'
  Write-Task 'T-001' 'Team: needy'
  $out = Run-TheQueue 'T-001'
  Check 'off: runs, and no probe at all' "$(States)|$($script:probes.Count)|$(@(Notices).Count)" 'T-001=done|0|0'
  $p = New-Project 'lane'; Start-Run $p
  Write-Task 'T-001' 'Team: needy'
  $script:LaneOf = $p
  $e = Read-QueueTask 'T-001' 6>$null
  Check 'a lane child makes no probe' "$($e.state)|$($script:probes.Count)|[$(Confirm-PlainRunTeam 6>$null)]" 'pending|0|[]'
  $p = New-Project 'resumed'; Start-Run $p
  Write-Task 'T-001' 'Team: needy'; Write-Task 'T-002' 'Team: ready'
  $script:ResumeFrom = 'x'; $script:teamCheckAccepted = @('needy')
  Request-QueueTeamChecks @('T-001', 'T-002') 6>$null
  $e = Read-QueueTask 'T-001' 6>$null
  Check 'resumed: asks nothing, the accepted team stays' "$(@($script:asked).Count)|$($e.state)" '0|pending'
  $script:teamCheckAccepted = @()
  $e = Read-QueueTask 'T-001' 6>$null
  Check 'resumed, not accepted: blocked, silently' "$(@($script:asked).Count)|$($e.state)" '0|blocked'
  $e = Read-QueueTask 'T-001' -NoTeamCheck 6>$null
  Check 'what was already running is not checked' $e.state 'pending'

  Write-Host "`nA newer protocol blocks its task, as a team that can't be loaded (A2)" -ForegroundColor Cyan
  New-Pack $builtTeams 'future' '' ', "protocol": "rtp/2"' | Out-Null
  $p = New-Project 'future'; Start-Run $p
  Write-Task 'T-001' 'Team: future'
  $e = Read-QueueTask 'T-001' 6>$null
  Check 'blocked, and why' "$($e.state)|$([bool]($e.why -match "^team 'future' can't be loaded: .*needs a newer relay"))|$($script:probes.Count)" 'blocked|True|0'

  Write-Host "`nThe wiring in ai-relay.ps1" -ForegroundColor Cyan
  $src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  Check 'the plain-run check follows the pre-flight' ([bool]($src -match 'Start-Overnight \}\r?\n\s*\$lacks = [^\r\n]*Confirm-PlainRunTeam')) 'True'
  Check 'the setting is in the catalog' ([bool]([IO.File]::ReadAllText((Join-Path $root 'relay-config.ps1')) -match "'teamCheck' 'enum' 'block'")) 'True'
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed"
if ($script:fail) { exit 1 }
