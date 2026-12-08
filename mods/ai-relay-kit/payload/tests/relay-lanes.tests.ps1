# Tests for parallel lanes, part 1 (T-042, D-077, D-080): the lane plan in relay-queue.ps1 and `relay explain -Lanes N`.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-lanes.tests.ps1
# No Pester, no agent, no Herdr, no network. Task files are written to a temp folder; the fixtures in
# tests\fixtures\lanes are the headers and "## Files" sections of this repo's real tasks T-040..T-050 (frozen copies).
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
. (Join-Path $root 'relay-queue.ps1')

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("lanes-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path (Join-Path $tmp '.ai\tasks') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $tmp 'docs') -Force | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Put-Task([string]$id, [string]$files, [string]$extraHeader = '', [string]$title = 'x', [string]$status = 'planned') {
  $t = "# $id $title - status: $status`n$extraHeader`n`n## Goal`nx`n`n"
  if ($files -ne $null -and $files -ne '<none>') { $t += "## Files`n$files`n`n" }
  $t += "## Notes`nLane: solo`nDepends: T-999`n"   # in Notes: must not count
  [IO.File]::WriteAllText((Join-Path $tmp ".ai\tasks\$id-x.md"), $t, $utf8)
}
function Task-Of([string]$id, [string]$files, [string]$hdr = '') {
  $t = "# $id x - status: planned`n$hdr`n`n## Files`n$files`n"
  return Read-LaneTask $t $id $tmp
}
function Reason([string]$a, [string]$b, $plan) { $p = @($plan.pairs | Where-Object { $_.a -eq $a -and $_.b -eq $b }) | Select-Object -First 1; if ($p) { $p.reason } else { '' } }

try {
  # ---------- 1. Files parsing (real task files) ----------
  Write-Host "`n[1] Files parsing"
  function Real([string]$prefix, [string]$folder = '') {
    $f = Get-ChildItem (Join-Path $PSScriptRoot 'fixtures\lanes') -Filter "$prefix*.md" | Select-Object -First 1
    return Read-LaneFiles ([IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)) $folder
  }
  $f40 = Real 'T-040'
  Check 'T-040 has a list' $f40.hasList $true
  Check 'T-040: paths in the order written (kit and kit-sync words dropped)' ($f40.paths -join ' | ') 'ai-relay.ps1 | docs/notifications.md | RELAY-AGENT.md | tests/relay-notify.tests.ps1 | tests/relay-herdr.tests.ps1 | mod/ai-relay-kit | tools/kit-sync.ps1'
  Check 'T-040: "Do not touch" files are not files' (@($f40.paths | Where-Object { $_ -match 'AI-PROTOCOL|subscriptions|\.html|\.bak' }).Count) 0
  $f43 = Real 'T-043'
  Check 'T-043: (new) notes and backticks stripped' ($f43.paths -join ' | ') 'relay-machines.ps1 | bin/relay.cmd | relay-config.ps1 | docs/machines.md | docs/config.md | RELAY-AGENT.md | tests/relay-machines.tests.ps1 | mod/ai-relay-kit'
  $f44 = Real 'T-044'
  Check 'T-044: text in (parentheses) and prose are not files; "bin file" is not a folder' ($f44.paths -join ' | ') 'ai-relay.ps1 | bin/agent-stage.ps1 | relay-config.ps1 | docs/teams.md | docs/config.md | tests/relay-resume.tests.ps1 | tools/kit-sync.ps1 | kit-sync-patches.json'
  $f45 = Real 'T-045'
  Check 'T-045: parenthesis spanning lines' ($f45.paths -join ' | ') 'ai-relay.ps1 | relay-config.ps1 | relay-report.ps1 | tests/relay-runresume.tests.ps1 | tests/relay-notify.tests.ps1 | docs/teams.md | docs/config.md | docs/notifications.md | AGENTS.md | relay-queue.ps1 | mod/ai-relay-kit'
  Check 'T-046: a word alone in the list is a folder only when the project has it (no folder given: left out)' (@((Real 'T-046').paths) -contains 'docs') $false
  Check 'T-046: ... and kept when the project has a docs folder' (@((Real 'T-046' $root).paths) -contains 'docs') $true
  Check 'T-046: "or" splits two files' ((Real 'T-046').paths -join ' | ') 'templates/reviewer.md | templates/tester.md | bin/relay.cmd | ai-relay.ps1 | relay-templates.ps1 | tests/relay-templates.tests.ps1 | RELAY-AGENT.md | tools/kit-sync.ps1'
  Check 'T-049: ~ path kept' (@((Real 'T-049').paths) -contains '~/.config/herdr-app/mods/ai-project/lib.js') $true
  # synthetic shapes
  Check 'backticks, bullets, commas, backslashes, ./' ((Read-LaneFiles "## Files`n- ``src\a.ps1``, ./src/b.ps1`n* **docs/x.md**`n").paths -join ' | ') 'src/a.ps1 | src/b.ps1 | docs/x.md'
  Check 'a file listed twice (other case) counts once' ((Read-LaneFiles "## Files`nSrc/A.ps1, src/a.ps1`n").paths.Count) 1
  Check 'wildcard in a file name: its folder' ((Read-LaneFiles "## Files`nsrc/*.ps1, tests/fixtures/lanes/*`n").paths -join ' | ') 'src | tests/fixtures/lanes'
  Check 'wildcard at the top: any file' ((Read-LaneFiles "## Files`n*.ps1`n").paths -join ' | ') '.'
  Check 'dotfiles are files' ((Read-LaneFiles "## Files`n.gitignore, .ai/STATE.md`n").paths -join ' | ') '.gitignore | .ai/STATE.md'
  Check 'versions, e.g. and URLs are not files' ((Read-LaneFiles "## Files`nPowerShell 5.1 e.g. https://x.y/z a.ps1`n").paths -join ' | ') 'a.ps1'
  Check 'a folder named in a list, with the folder present' ((Read-LaneFiles "## Files`nfoo.ps1, docs`n" $tmp).paths -join ' | ') 'foo.ps1 | docs'
  Check 'no Files heading: no list' (Read-LaneFiles "# T-1`n`n## Goal`na.ps1`n").hasList $false
  Check 'empty Files section: no list' (Read-LaneFiles "# T-1`n## Files`n`n## Notes`na.ps1`n").hasList $false
  Check 'files after the next heading are not read' ((Read-LaneFiles "## Files`na.ps1`n## Notes`nb.ps1`n").paths -join ' | ') 'a.ps1'
  Check 'text after Do not touch is not read (same line)' ((Read-LaneFiles "## Files`na.ps1. Do not touch: b.ps1`nc.ps1`n").paths -join ' | ') 'a.ps1'

  # ---------- 1b. plan fixes of T-042's Review (T-047 step 0) ----------
  Write-Host "`n[1b] path fixes F1, R1, R2, R3, O1"
  # F1: '.' segments
  Check 'F1: src/./c.ps1 is src/c.ps1' (ConvertTo-LanePath 'src/./c.ps1') 'src/c.ps1'
  Check 'F1: ./a/./b/. is a/b' (ConvertTo-LanePath './a/./b/.') 'a/b'
  Check 'F1: a mid-path ./ makes two tasks overlap' ((Get-LaneConflict (Task-Of 'T-001' 'src/./c.ps1') (Task-Of 'T-002' 'src/c.ps1')).text) 'overlap: src/c.ps1'
  Check 'F1: backslash form too' (ConvertTo-LanePath 'src\.\c.ps1') 'src/c.ps1'
  Check 'F1: a lone dot is nothing' (ConvertTo-LanePath '.') ''
  # R1: '..' segments
  Check 'R1: src/../a.ps1 is a.ps1' (ConvertTo-LanePath 'src/../a.ps1') 'a.ps1'
  Check 'R1: a/b/../../c is c' (ConvertTo-LanePath 'a/b/../../c') 'c'
  Check 'R1: src/../../outside.txt keeps the climb' (ConvertTo-LanePath 'src/../../outside.txt') '../outside.txt'
  Check 'R1: src/../../outside.txt is outside the repo' (Get-LaneSharedWhy (ConvertTo-LanePath 'src/../../outside.txt')) 'outside the repo'
  Check 'R1: a task listing it is shared' ((Get-LaneConflict (Task-Of 'T-001' 'a.ps1, src/../../outside.txt') (Task-Of 'T-002' 'b.ps1')).text) 'shared: ../outside.txt'
  Check 'R1: src/../a.ps1 and a.ps1 overlap' ((Get-LaneConflict (Task-Of 'T-001' 'src/../a.ps1') (Task-Of 'T-002' 'a.ps1')).text) 'overlap: a.ps1'
  Check 'R1: src/.. is the top (any file)' (ConvertTo-LanePath 'src/..') '.'
  Check 'R1: an absolute path keeps its root' (ConvertTo-LanePath '/etc/./hosts') '/etc/hosts'
  Check 'R1: a drive path is left alone' (ConvertTo-LanePath 'C:\Users\x\..\f.txt') 'C:/Users/x/../f.txt'
  Check 'R1: ~/../x.txt is never read as a repo file' (Get-LaneSharedWhy (ConvertTo-LanePath '~/../x.txt')) 'outside the repo'
  # R2: a folder that holds a shared file
  Check 'R2: .ai is shared' (Get-LaneSharedWhy (ConvertTo-LanePath '.ai')) 'shared .ai file'
  Check 'R2: .ai/ is shared' (Get-LaneSharedWhy (ConvertTo-LanePath '.ai/')) 'shared .ai file'
  Check 'R2: .AI/ (any case) is shared' (Get-LaneSharedWhy (ConvertTo-LanePath '.AI/')) 'shared .ai file'
  Check 'R2: .ai/tasks holds none of them' (Get-LaneSharedWhy (ConvertTo-LanePath '.ai/tasks')) ''
  Check 'R2: a task listing .ai/ gets the shared reason' ((Get-LaneConflict (Task-Of 'T-001' 'a.ps1, .ai/') (Task-Of 'T-002' 'b.ps1')).text) 'shared: .ai'
  Check 'R2: the top wildcard stays an overlap, not a shared path' ((Get-LaneConflict (Task-Of 'T-001' '*.ps1') (Task-Of 'T-002' 'b.ps1')).text) 'overlap: any file'
  # R3: a bare word that is a file of the project
  [IO.File]::WriteAllText((Join-Path $tmp 'Makefile'), "all:`n", $utf8)
  Check 'R3: Makefile (exists) is a path' ((Read-LaneFiles "## Files`nMakefile, src/a.c`n" $tmp).paths -join ' | ') 'Makefile | src/a.c'
  Check 'R3: two tasks listing Makefile overlap' ((Get-LaneConflict (Task-Of 'T-001' 'Makefile, src/a.c') (Task-Of 'T-002' 'Makefile, lib/b.c')).text) 'overlap: Makefile'
  Check 'R3: a bare word that is no file here stays out' ((Read-LaneFiles "## Files`nDockerfile, src/a.c`n" $tmp).paths -join ' | ') 'src/a.c'
  Check 'R3: no folder given: stays out' ((Read-LaneFiles "## Files`nMakefile, src/a.c`n").paths -join ' | ') 'src/a.c'
  Check 'R3: a bare word that is a folder of the project is still only read alone' ((Read-LaneFiles "## Files`nupdate the docs here, a.ps1`n" $tmp).paths -join ' | ') 'a.ps1'
  Check 'R3: only a list with such words is a list (not "no Files list")' (Read-LaneFiles "## Files`nMakefile`n" $tmp).hasList $true
  # O1: the kit sync
  Check 'O1: kit via kit-sync = the kit folder' ((Read-LaneFiles "## Files`na.ps1, kit via kit-sync (CHANGELOG line).`n").paths -join ' | ') 'a.ps1 | mod/ai-relay-kit'
  Check 'O1: kit (via tools/kit-sync.ps1), over two lines (the path in parentheses is no file)' ((Read-LaneFiles "## Files`na.ps1, kit (via`ntools/kit-sync.ps1).`n").paths -join ' | ') 'a.ps1 | mod/ai-relay-kit'
  Check 'O1: a bare kit-sync word' ((Read-LaneFiles "## Files`na.ps1, kit-sync`n").paths -join ' | ') 'a.ps1 | mod/ai-relay-kit'
  Check 'O1: editing the sync tool is not a kit sync' ((Read-LaneFiles "## Files`na.ps1, tools/kit-sync.ps1 or kit-sync-patches.json only if needed`n").paths -join ' | ') 'a.ps1 | tools/kit-sync.ps1 | kit-sync-patches.json'
  Check 'O1: after "Do not touch" it does not count' ((Read-LaneFiles "## Files`na.ps1. Do not touch: kit via kit-sync`n").paths -join ' | ') 'a.ps1'
  Check 'O1: already listed: once' ((Read-LaneFiles "## Files`nmod/ai-relay-kit via tools/kit-sync.ps1`n").paths -join ' | ') 'mod/ai-relay-kit | tools/kit-sync.ps1'
  Check 'O1: two kit-synced tasks never share time' ((Get-LaneConflict (Task-Of 'T-001' 'a.ps1, kit via kit-sync') (Task-Of 'T-002' 'b.ps1, kit via kit-sync')).text) 'overlap: mod/ai-relay-kit'
  Check 'O1: one kit-synced task and one that is not may' ((Get-LaneConflict (Task-Of 'T-001' 'a.ps1, kit via kit-sync') (Task-Of 'T-002' 'b.ps1')) -eq $null) $true
  Check 'O1: a kit sync alone is no list' (Read-LaneFiles "## Files`nkit via kit-sync`n").hasList $false

  # ---------- 2. the header line ----------
  Write-Host "`n[2] Lane: header line"
  Check 'Lane: solo' (Read-TaskHeader "# T-1 x`nLane: solo`n`n## Notes`n").lane 'solo'
  Check 'markdown around it' (Read-TaskHeader "# T-1 x`n- **Lane:** Solo`n").lane 'solo'
  Check 'none: empty' (Read-TaskHeader "# T-1 x`nLabels: a`n").lane ''
  Check 'in Notes: ignored' (Read-TaskHeader "# T-1 x`n`n## Notes`nLane: solo`n").lane ''
  Check 'other header lines still read' ((Read-TaskHeader "# T-1 x`nLane: solo`nDepends: T-2, T-3`nTeam: video`n").depends -join ',') 'T-2,T-3'

  # ---------- 3. each rule keeps a pair apart, with its reason ----------
  Write-Host "`n[3] reasons"
  function Pair([string]$fa, [string]$fb, [string]$ha = '', [string]$hb = '') {
    $a = Task-Of 'T-001' $fa $ha; $b = Task-Of 'T-002' $fb $hb
    $p = Get-LanePlan @($a, $b) 2
    return @{ plan = $p; reason = (Reason 'T-001' 'T-002' $p); rounds = @($p.rounds).Count }
  }
  $r = Pair 'a.ps1' 'b.ps1';                   Check 'disjoint files: no reason, one round' "$($r.reason)|$($r.rounds)" '|1'
  $r = Pair 'src/a.ps1' 'src/a.ps1';           Check 'same path' $r.reason 'overlap: src/a.ps1'
  $r = Pair 'Src\A.ps1' './src/a.ps1';         Check 'same path: case, backslash and ./ normalised' $r.reason 'overlap: Src/A.ps1'
  $r = Pair 'src/' 'src/deep/a.ps1';           Check 'folder holds the other path' $r.reason 'overlap: src'
  $r = Pair 'src/deep/a.ps1' 'SRC/';           Check 'folder listed second (any case)' $r.reason 'overlap: SRC'
  $r = Pair 'srcx/a.ps1' 'src/b.ps1';          Check 'a folder name that is only a prefix of another is no overlap' $r.reason ''
  $r = Pair '*.ps1' 'src/a.ps1';               Check 'wildcard at the top overlaps everything' $r.reason 'overlap: any file'
  $r = Pair 'a.ps1, .ai/STATE.md' 'b.ps1';     Check 'shared .ai file (STATE)' $r.reason 'shared: .ai/STATE.md'
  $r = Pair 'a.ps1' 'b.ps1, .ai/handoff.md';   Check 'shared .ai file (HANDOFF, second task, any case)' $r.reason 'shared: .ai/handoff.md'
  foreach ($sf in @('.ai/LOG.md', '.ai/DECISIONS.md')) { $r = Pair $sf 'b.ps1'; Check "shared $sf" $r.reason "shared: $sf" }
  foreach ($lk in @('package-lock.json', 'web/pnpm-lock.yaml', 'yarn.lock', 'Cargo.lock', 'sub/poetry.lock')) {
    $r = Pair "a.ps1, $lk" 'b.ps1'; Check "lock file $lk" $r.reason "shared: $lk"
  }
  foreach ($out in @('C:\Users\x\f.txt', '/etc/hosts', '~/.config/herdr-app/mods/ai-project/lib.js', '$HOME/x.json', '../other/a.ps1', 'usage/plan.json', 'usage/')) {
    $r = Pair "a.ps1, $out" 'b.ps1'
    Check "outside the repo: $out" ($r.reason -like 'shared: *') $true
  }
  $r = Pair '<none>' 'b.ps1'
  $a = Read-LaneTask "# T-001 x`n`n## Goal`nx`n" 'T-001' $tmp; $b = Task-Of 'T-002' 'b.ps1'
  $p = Get-LanePlan @($a, $b) 2
  Check 'no Files list' (Reason 'T-001' 'T-002' $p) 'no Files list'
  Check 'no Files list: who' (@($p.pairs)[0].who) 'T-001'
  $r = Pair 'a.ps1' 'b.ps1' '' 'Lane: solo';   Check 'Lane: solo' $r.reason 'solo'
  Check 'Lane: solo: who' (@($r.plan.pairs)[0].who) 'T-002'
  $r = Pair 'a.ps1' 'b.ps1' 'Lane: solo' 'Lane: solo'; Check 'both solo' $r.reason 'solo'
  Check 'solo task runs in its own round' $r.rounds 2
  # depends: direct, transitive (through a task that is not in the plan), and the strongest reason wins
  $a = Task-Of 'T-001' 'a.ps1'; $b = Task-Of 'T-002' 'b.ps1'; $b.depends = [string[]]@('T-001')
  Check 'depends (direct)' (Reason 'T-001' 'T-002' (Get-LanePlan @($a, $b) 2)) 'depends'
  Put-Task 'T-101' 'a.ps1' 'Depends: -'
  Put-Task 'T-102' 'b.ps1' 'Depends: T-101'
  Put-Task 'T-103' 'c.ps1' 'Depends: T-102'
  Put-Task 'T-104' 'd.ps1' 'Depends: -'
  $ts = Get-LaneTasks $tmp @('T-101', 'T-103', 'T-104')
  Check 'Depends: closure is transitive, also through a task outside the plan' ((@($ts | Where-Object { $_.id -eq 'T-103' })[0].depends) -join ',') 'T-101,T-102'
  Check 'Notes: Depends: T-999 and Lane: solo ignored' ((@($ts | Where-Object { $_.id -eq 'T-101' })[0].solo)) $false
  $p = Get-LanePlan $ts 3
  Check 'transitive depends keeps the pair apart' (Reason 'T-101' 'T-103' $p) 'depends'
  Check 'the independent one shares the first round' ((@($p.rounds)[0].tasks) -join ',') 'T-101,T-104'
  $a = Task-Of 'T-001' 'a.ps1, .ai/STATE.md' 'Lane: solo'; $b = Task-Of 'T-002' 'a.ps1'; $b.depends = [string[]]@('T-001')
  Check 'depends wins over solo, shared and overlap' (Reason 'T-001' 'T-002' (Get-LanePlan @($a, $b) 2)) 'depends'
  $a = Task-Of 'T-001' 'a.ps1' 'Lane: solo'; $b = Task-Of 'T-002' 'a.ps1, .ai/STATE.md'
  Check 'solo wins over shared and overlap' (Reason 'T-001' 'T-002' (Get-LanePlan @($a, $b) 2)) 'solo'
  $a = Task-Of 'T-001' 'a.ps1'; $b = Task-Of 'T-002' 'a.ps1, .ai/STATE.md'
  Check 'shared wins over overlap' (Reason 'T-001' 'T-002' (Get-LanePlan @($a, $b) 2)) 'shared: .ai/STATE.md'

  # ---------- 4. the plan ----------
  Write-Host "`n[4] the plan"
  $five = 1..5 | ForEach-Object { Task-Of ("T-00$_") "f$_.ps1" }
  foreach ($n in 1, 2, 3, 5, 9) {
    $p = Get-LanePlan $five $n
    $max = ($p.rounds | ForEach-Object { @($_.tasks).Count } | Measure-Object -Maximum).Maximum
    Check "N=${n}: never more than N at once" ($max -le [Math]::Min($n, 5)) $true
    Check "N=${n}: every task planned once" (@($p.tasks).Count) 5
    Check "N=${n}: rounds" (@($p.rounds).Count) ([Math]::Ceiling(5 / [Math]::Min($n, 5)))
  }
  Check 'N=0 or less is N=1' (@((Get-LanePlan $five 0).rounds).Count) 5
  $p = Get-LanePlan $five 2
  Check 'three disjoint tasks at N=2: the third is held back by N, not by a pair' "$(@($p.pairs).Count)|$((@($p.tasks)[2]).capped)|$((@($p.tasks)[0]).capped)" '0|True|False'
  Check 'lane numbers inside a round' ((@($p.tasks) | ForEach-Object { "$($_.round).$($_.lane)" }) -join ' ') '1.1 1.2 2.1 2.2 3.1'
  # queue order: a later task joins the earliest round that has room after what it conflicts with
  $q = @((Task-Of 'T-001' 'a.ps1'), (Task-Of 'T-002' 'a.ps1'), (Task-Of 'T-003' 'c.ps1'), (Task-Of 'T-004' 'a.ps1, d.ps1'))
  $p = Get-LanePlan $q 2
  Check 'conflicting tasks keep their queue order; a disjoint one joins round 1' ((@($p.rounds) | ForEach-Object { $_.tasks -join '+' }) -join ' / ') 'T-001+T-003 / T-002 / T-004'
  # dependencies first, whatever the order given
  $a = Task-Of 'T-001' 'a.ps1'; $b = Task-Of 'T-002' 'b.ps1'; $b.depends = [string[]]@('T-001'); $c = Task-Of 'T-003' 'c.ps1'
  $p = Get-LanePlan @($b, $c, $a) 3
  Check 'a dependency listed after its task goes first' ((@($p.rounds) | ForEach-Object { $_.tasks -join '+' }) -join ' / ') 'T-001+T-003 / T-002'
  # deterministic
  $j1 = Get-LanePlan $q 2 | ConvertTo-Json -Depth 6; $j2 = Get-LanePlan $q 2 | ConvertTo-Json -Depth 6
  Check 'same input, same plan' ($j1 -ceq $j2) $true
  Check 'a plan of no tasks' (@((Get-LanePlan @() 2).rounds).Count) 0
  Check 'a plan of no tasks, in words' ((Format-LanePlan (Get-LanePlan @() 2)) -join '|') 'Lane plan: no tasks to plan.'
  $a = Task-Of 'T-001' 'a.ps1'; $a.depends = [string[]]@('T-002'); $b = Task-Of 'T-002' 'b.ps1'; $b.depends = [string[]]@('T-001')
  Check 'a Depends: cycle does not hang' (@((Get-LanePlan @($a, $b) 2).tasks).Count) 2

  # ---------- 5. this repo's own tasks (real task files) ----------
  Write-Host "`n[5] T-040..T-050 (real task files)"
  $proj = Join-Path $tmp 'real'
  New-Item -ItemType Directory -Path (Join-Path $proj '.ai\tasks') -Force | Out-Null
  Copy-Item (Join-Path $PSScriptRoot 'fixtures\lanes\*.md') (Join-Path $proj '.ai\tasks')
  $ids = 40..50 | ForEach-Object { "T-0$_" }
  $ts = Get-LaneTasks $proj $ids
  $p = Get-LanePlan $ts 2
  $alone = @($p.rounds | Where-Object { @($_.tasks).Count -eq 1 }).Count
  Check 'most tasks run alone (D-077: they share ai-relay.ps1)' ($alone -ge 8) $true
  Check 'T-042 and T-040 overlap on ai-relay.ps1' (Reason 'T-040' 'T-042' $p) 'overlap: ai-relay.ps1'
  Check 'T-047 depends on T-042' (Reason 'T-042' 'T-047' $p) 'depends'
  Check 'T-049 (a mod outside the repo) is kept apart from every task it does not depend on' (@($p.pairs | Where-Object { ($_.a -eq 'T-049' -or $_.b -eq 'T-049') -and $_.kind -notin @('depends', 'shared') }).Count) 0
  # T-047 O1: every kit sync edits the kit's CHANGELOG, so T-041 and T-043 (both "kit via kit-sync") no longer share time
  Check 'T-041 and T-043 no longer share time (both sync the kit, O1)' ((@($p.rounds) | Where-Object { $_.tasks -contains 'T-041' } | ForEach-Object { $_.tasks -join '+' }) -join '') 'T-041'
  Check 'T-041 and T-043: the reason is the kit folder' (Reason 'T-041' 'T-043' $p) 'overlap: mod/ai-relay-kit'
  Check 'T-048 waits for T-047 (transitive: through T-042 too)' (@($p.tasks | Where-Object { $_.id -eq 'T-048' })[0].round -gt @($p.tasks | Where-Object { $_.id -eq 'T-047' })[0].round) $true
  $txt = (Format-LanePlan $p) -join "`n"
  Check 'words: first line' (($txt -split "`n")[0]) 'Lane plan for 11 tasks, up to 2 at once: 11 rounds (one after the other would be 11).'
  Check 'words: says why' ($txt -match 'T-042 - T-040: overlap: ai-relay\.ps1') $true
  Check 'words: nothing runs yet' ($txt -match 'nothing runs in parallel yet') $true
  Check 'words: capped note' ((Format-LanePlan (Get-LanePlan $five 2)) -join "`n" -match 'T-003 - only 2 at once') $true
  # the queue ids: queue.txt, done and blocked left out
  Put-Task 'T-201' 'a.ps1' '' 'x' 'done'; Put-Task 'T-202' 'b.ps1' '' 'x' 'blocked'; Put-Task 'T-203' 'c.ps1'; Put-Task 'T-204' 'd.ps1' '' 'x' 'in-progress'
  $qdir = Join-Path $tmp '.ai\relay'; New-Item -ItemType Directory -Path $qdir -Force | Out-Null
  Check 'no queue.txt: every open task file' ((Get-LaneQueueIds $tmp | Where-Object { $_ -match '^T-20' }) -join ',') 'T-203,T-204'
  [IO.File]::WriteAllText((Join-Path $qdir 'queue.txt'), "T-204`nT-201`nT-203`nT-202`n", $utf8)
  Check 'queue.txt order, done and blocked left out' ((Get-LaneQueueIds $tmp) -join ',') 'T-204,T-203'

  # ---------- 6. relay explain -Lanes ----------
  Write-Host "`n[6] relay explain -Lanes"
  $relay = Join-Path $root 'ai-relay.ps1'
  function Explain([string[]]$more) {
    $ErrorActionPreference = 'Continue'
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $relay -Explain -Folder $proj @more 2>&1 | Out-String
    return $out
  }
  $plain = Explain @('-Tasks', 'T-042,T-047')
  $zero = Explain @('-Tasks', 'T-042,T-047', '-Lanes', '0')
  Check 'no -Lanes: no lane plan' ($plain -match 'Lane plan') $false
  # (explain prints how old each quota reading is, "(5 min old)" / "(now)": the usage refresh may rewrite it between the two runs)
  $noAge = { param($s) [regex]::Replace([string]$s, '\((?:now|\d+\s*\w+ old)\)', '(age)') }
  Check '-Lanes 0 is the same as no -Lanes' ((& $noAge $zero) -ceq (& $noAge $plain)) $true
  Check 'the explain output has its usual end' ($plain -match 'Quota and budget are checked again when each stage starts') $true
  $lanes = Explain @('-Tasks', 'T-042,T-043,T-047', '-Lanes', '2')
  $plain3 = Explain @('-Tasks', 'T-042,T-043,T-047')
  Check '-Lanes 2: today''s explain output comes first, unchanged' ((& $noAge $lanes).StartsWith((& $noAge $plain3).TrimEnd())) $true
  Check '-Lanes 2: the plan follows' ($lanes -match 'Lane plan for 3 tasks, up to 2 at once: 3 rounds') $true
  Check '-Lanes 2: names the reason' ($lanes -match 'T-047 - .*T-042: depends') $true
  $json = Explain @('-Tasks', 'T-042,T-043,T-047', '-Lanes', '2', '-Json')
  $obj = $null; try { $obj = $json | ConvertFrom-Json } catch {}
  Check '-Json: valid JSON and nothing else' ($null -ne $obj) $true
  Check '-Json: lanes' $obj.lanes 2
  Check '-Json: rounds' (@($obj.rounds).Count) 3
  Check '-Json: a pair with its reason' ((@($obj.pairs | Where-Object { $_.a -eq 'T-042' -and $_.b -eq 'T-047' })[0]).reason) 'depends'
  Check '-Json: no explain text in it' ($json -match 'Model selection') $false
  Check '-Json: the additive pools field: one row for round 1 (lane, task, role, pick, pool, shared)' ((@($obj.pools) | ForEach-Object { "$($_.lane):$($_.task):$($_.role):$([bool]$_.pick):$([bool]$_.pool):$($_.shared)" }) -join ',') '1:T-042:executor:True:True:False'
  Check '-Lanes 2: the lane picks follow the plan' ($lanes -match 'Lane plans \(first round, spread across plans\): lane 1 T-042 executor \S+ \(\w+') $true
  Check '-Lanes 2: still no Lane plans line without -Lanes' ($plain3 -match 'Lane plans') $false
  [IO.File]::WriteAllText((Join-Path $proj '.ai\relay-queue-none'), '', $utf8)
  $jq = Explain @('-Lanes', '2', '-Json')
  $oq = $null; try { $oq = $jq | ConvertFrom-Json } catch {}
  Check '-Json without -Tasks: the open tasks of the project (done ones left out)' ((@($oq.tasks) | ForEach-Object { $_.id }) -join ',') 'T-042,T-043,T-047,T-048,T-049,T-050'

  # ---------- 7. hygiene ----------
  Write-Host "`n[7] files"
  foreach ($f in @('relay-queue.ps1', 'tests\relay-lanes.tests.ps1')) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $root $f))
    Check "$f is ASCII" (@($bytes | Where-Object { $_ -gt 127 }).Count) 0
    $perr = $null; [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $root $f), [ref]$null, [ref]$perr)
    Check "$f parses" @($perr).Count 0
  }
  $fx = Get-ChildItem (Join-Path $PSScriptRoot 'fixtures\lanes') -Filter *.md
  Check 'fixtures are ASCII' (@($fx | Where-Object { @([IO.File]::ReadAllBytes($_.FullName) | Where-Object { $_ -gt 127 }).Count }).Count) 0
}
finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
exit $(if ($script:fail) { 1 } else { 0 })
