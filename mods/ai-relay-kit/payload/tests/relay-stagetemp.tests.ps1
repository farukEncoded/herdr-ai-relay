# Tests for T-052 part C (D-099): a Claude stage's own temp folder (CLAUDE_CODE_TMPDIR) and its safe removal.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-stagetemp.tests.ps1
# C1 the launcher gives the agent the folder (also on a resume; stageTemp false / no env = nothing), C3 what may be removed
# and how (marker, project, root, processes, links, long paths, read-only files, git worktrees, a locked file),
# C4 the sweeps (relay cleanup, a new start, the run's end) and the lane's project, C5 the stage prompt's sentence.
# Real functions: relay-stagetemp.ps1, bin/agent-stage.ps1 and ai-relay.ps1 (taken by name). The agent is a tiny stand-in
# .exe that writes the environment variable it got. No Herdr, no hc, no real agent; everything stays in a temp folder
# (the stage root is replaced by one inside it: the real %TEMP%\ai-relay-stages and %TEMP%\claude are never touched).
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$wrapperPath = Join-Path $root 'bin\agent-stage.ps1'
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
. $wrapperPath -Config 'none' -NoStart
${function:Wrapper-QuoteArg} = ${function:Quote-Arg}
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-stagetemp.ps1')
$script:teamRoles = @([pscustomobject]@{ role = 'executor'; agent = 'claude'; effort = 'high'; once = $false; judge = $false })
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Quote-Arg', 'Default-Of', 'New-AgentLaunch', 'Role-Kind', 'Role-Has', 'Stage-ResumeOn', 'Resolve-AgentExe', 'New-StageLauncher',
          'Get-TaskHint', 'Test-StageRestart', 'Start-RestartWatch', 'Update-StageRestart', 'Reset-Watch', 'Count-Lines', 'Close-QuotaWait',
          'Select-OrphanLaunchers', 'Stage-Message')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) } }
function Model-Args($agent, $m) { if ($m -and $m -ne 'default') { return @($(if ($agent -eq 'codex') { '-m' } else { '--model' }), $m) }; return @() }   # stub
function Model-Short($agent, $m) { return $m }
# The stand-in agent .exe: Add-Type builds one only in Windows PowerShell 5.1. Under PowerShell 7 the 5.1 built into
# Windows builds it (T-056: the CI runs every suite under both).
function New-StubExe([string]$path, [string]$source) {
  if ($PSVersionTable.PSEdition -ne 'Core') { Add-Type -OutputType ConsoleApplication -OutputAssembly $path -TypeDefinition $source; return }
  $src = Join-Path ([IO.Path]::GetTempPath()) ("stub-src-" + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.cs')
  [IO.File]::WriteAllText($src, $source)
  try {
    $q = { param($s) "'" + $s.Replace("'", "''") + "'" }
    $cmd = "`$ErrorActionPreference = 'Stop'; `$ProgressPreference = 'SilentlyContinue'; Add-Type -OutputType ConsoleApplication -OutputAssembly $(& $q $path) -TypeDefinition ([IO.File]::ReadAllText($(& $q $src)))"
    & powershell.exe -NoProfile -NonInteractive -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))) | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $path)) { throw "Windows PowerShell could not build $path (exit $LASTEXITCODE)" }
  } finally { Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue }
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-stagetemp-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$stages = Join-Path $tmp 'ai-relay-stages'; New-Item -ItemType Directory $stages -Force | Out-Null
$proj = Join-Path $tmp 'proj'; New-Item -ItemType Directory (Join-Path $proj '.ai\relay') -Force | Out-Null
$script:relayDir = Join-Path $proj '.ai\relay'
$Folder = $proj; $LaneOf = ''
function Get-StageTempRoot { return $stages }   # the suite's own root (the real one is never used)
$savedEnv = @{}; foreach ($n in @('STUB_OUT', 'STUB_SLEEP', 'STUB_EXIT', 'CLAUDE_CODE_TMPDIR')) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }
# Remove-Item, not SetEnvironmentVariable($null): PowerShell 7 hands that an empty string and keeps CLAUDE_CODE_TMPDIR=""
# for every child process (T-056).
Remove-Item -LiteralPath 'Env:\CLAUDE_CODE_TMPDIR' -ErrorAction SilentlyContinue
$procs = New-Object System.Collections.ArrayList

function New-Marked([string]$run, [int]$n, [string]$project = $proj, [hashtable]$set = @{}) {
  $d = New-StageTempFolder $stages $run $n $project $project 'claude'
  if ($set.Count) {
    $p = Join-Path $d '.relay-stage.json'; $m = [IO.File]::ReadAllText($p) | ConvertFrom-Json
    foreach ($k in $set.Keys) { $m.$k = $set[$k] }
    [IO.File]::WriteAllText($p, ($m | ConvertTo-Json -Depth 3), $utf8)
  }
  return $d
}
function Start-Sleeper([int]$seconds) {
  $p = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-Command', "Start-Sleep $seconds") -WindowStyle Hidden -PassThru
  [void]$procs.Add($p); Start-Sleep -Milliseconds 300
  return $p
}

try {
  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC3: what counts as a stage folder (the root, one level, the name)" -ForegroundColor Cyan
  Check 'a folder directly under the root' (Test-StageTempChild (Join-Path $stages 'abc-1') $stages) 'True'
  Check 'case and slashes do not matter' (Test-StageTempChild ($stages.ToUpper().Replace('\', '/') + '/ABC-1') $stages) 'True'
  Check 'the root itself is not one' (Test-StageTempChild $stages $stages) 'False'
  Check 'a folder inside a stage folder is not one' (Test-StageTempChild (Join-Path $stages 'abc-1\sub') $stages) 'False'
  Check 'a sibling that only starts with the root''s name is not one' (Test-StageTempChild ($stages + '-evil\abc-1') $stages) 'False'
  Check 'a path with .. out of the root is not one' (Test-StageTempChild (Join-Path $stages '..\proj') $stages) 'False'
  Check 'the project folder is not one' (Test-StageTempChild $proj $stages) 'False'
  Check 'the folder name is <runId>-<stage>' (Get-StageTempDir $stages 'abc123def456' 7) (Join-Path $stages 'abc123def456-7')
  $realRoot = Get-StageTempRoot; Remove-Item function:Get-StageTempRoot
  . (Join-Path $root 'relay-stagetemp.ps1')
  Check 'the real root is %TEMP%\ai-relay-stages (short names, nothing under %TEMP%\claude)' ((Get-StageTempRoot).ToLower().EndsWith('\ai-relay-stages') -and -not (Get-StageTempRoot).ToLower().Contains('\claude')) 'True'
  function Get-StageTempRoot { return $stages }

  Write-Host "`nC3: the marker" -ForegroundColor Cyan
  $d = New-StageTempFolder $stages 'm1m1m1m1m1m1' 2 $proj $proj 'claude'
  $mk = Read-StageTempMarker $d
  Check 'made under the root with a marker for the project' "$(Test-StageTempChild $d $stages)|$($mk.v)|$($mk.runId)|$($mk.stage)|$($mk.agent)" 'True|1|m1m1m1m1m1m1|2|claude'
  Check 'the project is stored in the comparison form' $mk.project (Format-StageTempPath $proj)
  Check 'no process is recorded yet' "$($mk.launcherPid)|$($mk.agentPid)" '0|0'
  [IO.File]::WriteAllText((Join-Path $d '.relay-stage.json'), '{ not json', $utf8)
  Check 'a marker that is not JSON reads as none' ($null -eq (Read-StageTempMarker $d)) 'True'
  [IO.File]::WriteAllText((Join-Path $d '.relay-stage.json'), '{"v":2,"project":"x"}', $utf8)
  Check 'a marker of another version reads as none' ($null -eq (Read-StageTempMarker $d)) 'True'
  Remove-Item -LiteralPath $d -Recurse -Force

  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC3: Remove-StageTemp refuses what is not the relay's" -ForegroundColor Cyan
  $outside = Join-Path $tmp 'outside'; New-Item -ItemType Directory $outside | Out-Null; Set-Content (Join-Path $outside 'keep.txt') 'k'
  $r = Remove-StageTemp $outside $proj $stages
  Check 'a folder outside the root stays' "$($r.removed)|$(Test-Path (Join-Path $outside 'keep.txt'))" 'False|True'
  $r = Remove-StageTemp (Join-Path $stages 'x-1\sub') $proj $stages
  Check 'a folder inside a stage folder is not touched' $r.removed 'False'
  $r = Remove-StageTemp $stages $proj $stages
  Check 'the root itself is not removed' "$($r.removed)|$(Test-Path $stages)" 'False|True'
  $r = Remove-StageTemp (Join-Path $stages 'gone-1') $proj $stages
  Check 'a folder that is already gone is reported removed' "$($r.removed)|$($r.why)" 'True|already gone'
  $nomark = Join-Path $stages 'nomark-1'; New-Item -ItemType Directory $nomark | Out-Null; Set-Content (Join-Path $nomark 'f.txt') 'x'
  $r = Remove-StageTemp $nomark $proj $stages
  Check 'a folder without a marker stays (not made by a relay)' "$($r.removed)|$(Test-Path (Join-Path $nomark 'f.txt'))|$($r.why)" 'False|True|has no relay marker: not made by a relay, left alone'
  $other = New-Marked 'other0000000' 1 (Join-Path $tmp 'another-project'); Set-Content (Join-Path $other 'f.txt') 'x'
  $r = Remove-StageTemp $other $proj $stages
  Check 'a folder marked for another project stays' "$($r.removed)|$(Test-Path (Join-Path $other 'f.txt'))|$($r.why -like 'belongs to another project*')" 'False|True|True'
  $sent = Join-Path $tmp 'sentinel-top'; New-Item -ItemType Directory $sent | Out-Null
  [IO.File]::Copy((Join-Path $other '.relay-stage.json'), (Join-Path $sent '.relay-stage.json'))
  $m2 = [IO.File]::ReadAllText((Join-Path $sent '.relay-stage.json')) | ConvertFrom-Json; $m2.project = Format-StageTempPath $proj
  [IO.File]::WriteAllText((Join-Path $sent '.relay-stage.json'), ($m2 | ConvertTo-Json), $utf8); Set-Content (Join-Path $sent 'precious.txt') 'p'
  $link = Join-Path $stages 'link0000000-1'
  cmd /c mklink /J "$link" "$sent" | Out-Null
  $r = Remove-StageTemp $link $proj $stages
  Check 'a stage folder that is itself a link is left alone, what it points at too' "$($r.removed)|$(Test-Path (Join-Path $sent 'precious.txt'))|$($r.why -like 'is a link*')" 'False|True|True'
  Check '... and the sweep does not even list it' (@(Get-StageTempFolders $stages $proj) -contains $link) 'False'
  cmd /c rmdir "$link" | Out-Null
  Check '... (the link was removed as a link, its target kept)' "$(Test-Path $link)|$(Test-Path (Join-Path $sent 'precious.txt'))" 'False|True'
  Remove-Item -LiteralPath $nomark -Recurse -Force; Remove-Item -LiteralPath $other -Recurse -Force

  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC3: processes that use the folder (id + start time, D-064)" -ForegroundColor Cyan
  $me = Get-Process -Id $PID; $myStart = $me.StartTime.ToString('o')
  $d = New-Marked 'proc00000001' 1 $proj @{ launcherPid = $PID; launcherStart = $myStart }
  $r = Remove-StageTemp $d $proj $stages
  Check 'a live launcher keeps the folder' "$($r.removed)|$($r.why)|$(Test-Path $d)" "False|still in use (launcher $PID)|True"
  Remove-Item -LiteralPath $d -Recurse -Force
  $d = New-Marked 'proc00000002' 1 $proj @{ launcherPid = $PID; launcherStart = $me.StartTime.AddHours(-3).ToString('o') }
  $r = Remove-StageTemp $d $proj $stages
  Check 'the same id with another start time is another process (ids are given out again): removed' "$($r.removed)|$(Test-Path $d)" 'True|False'
  $sl = Start-Sleeper 30
  $d = New-Marked 'proc00000003' 1 $proj @{ launcherPid = 0; agentPid = $sl.Id; agentStart = $sl.StartTime.ToString('o') }
  $r = Remove-StageTemp $d $proj $stages
  Check 'a live agent keeps the folder' "$($r.removed)|$($r.why)" "False|still in use (agent $($sl.Id))"
  $t0 = Get-Date; $r = Remove-StageTemp $d $proj $stages $false $false 1
  Check '... waiting for it takes the time given, then gives up' "$($r.removed)|$(((Get-Date) - $t0).TotalSeconds -ge 0.9)" 'False|True'
  $sl.Kill(); $sl.WaitForExit()
  $r = Remove-StageTemp $d $proj $stages
  Check 'once the agent is gone the folder goes' "$($r.removed)|$(Test-Path $d)" 'True|False'
  $sl = Start-Sleeper 3
  $d = New-Marked 'proc00000004' 1 $proj @{ launcherPid = 0; agentPid = $sl.Id; agentStart = $sl.StartTime.ToString('o') }
  $t0 = Get-Date; $r = Remove-StageTemp $d $proj $stages $false $false 25
  $el = ((Get-Date) - $t0).TotalSeconds
  Check 'waiting for a closing tab''s agent: removed as soon as it ends' "$($r.removed)|$(Test-Path $d)|$($el -lt 20)" 'True|False|True'
  $d = New-Marked 'proc00000005' 1
  $r = Remove-StageTemp $d $proj $stages $true $false
  Check 'no process recorded yet and the stage is still running: kept' "$($r.removed)|$($r.why)" 'False|its stage is still running (no process recorded yet)'
  $r = Remove-StageTemp $d $proj $stages $false $true
  Check 'no process recorded and another relay may be live: kept' "$($r.removed)|$($r.why -like 'a relay is running*')" 'False|True'
  $r = Remove-StageTemp $d $proj $stages $false $false
  Check 'no process recorded, nothing running: removed' "$($r.removed)|$(Test-Path $d)" 'True|False'
  $d = New-Marked 'proc00000006' 1 $proj @{ launcherPid = 999999; launcherStart = (Get-Date).AddDays(-1).ToString('o') }
  $r = Remove-StageTemp $d $proj $stages $true $true
  Check 'processes recorded and gone: removed even while a relay is live (it is not this stage''s)' "$($r.removed)|$(Test-Path $d)" 'True|False'

  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC3: deleting never follows a link, and copes with long paths and read-only files" -ForegroundColor Cyan
  $keep = Join-Path $tmp 'project-copy'; New-Item -ItemType Directory (Join-Path $keep 'node_modules\a\b') -Force | Out-Null
  foreach ($f in @('package.json', 'node_modules\a\x.js', 'node_modules\a\b\y.js')) { Set-Content (Join-Path $keep $f) 'precious' }
  $filesBefore = @(Get-ChildItem $keep -Recurse -File).Count
  $d = New-Marked 'del000000001' 1
  New-Item -ItemType Directory (Join-Path $d 'sub') | Out-Null; Set-Content (Join-Path $d 'sub\a.txt') 'abc'
  cmd /c mklink /J "$d\sub\nodelink" "$keep" | Out-Null
  cmd /c mklink /J "$d\toplink" "$keep\node_modules" | Out-Null
  $symOk = $false
  try { New-Item -ItemType SymbolicLink -Path (Join-Path $d 'filelink.txt') -Target (Join-Path $keep 'package.json') -ErrorAction Stop | Out-Null; $symOk = $true } catch {}
  $r = Remove-StageTemp $d $proj $stages
  Check 'junctions to a folder (deep and top level): the folder is removed' "$($r.removed)|$(Test-Path $d)" 'True|False'
  Check '... and what they pointed at is untouched (every file still there)' "$(@(Get-ChildItem $keep -Recurse -File).Count)|$(Get-Content (Join-Path $keep 'package.json'))" "$filesBefore|precious"
  if ($symOk) { Check '... a file symlink too' "$(Test-Path $d)|$(Test-Path (Join-Path $keep 'package.json'))" 'False|True' } else { Write-Host '  (file symlinks need a privilege: not checked here)' -ForegroundColor DarkGray }

  $d = New-Marked 'del000000002' 1
  $deep = $d
  $seg = 'n' * 60
  for ($k = 0; $k -lt 6; $k++) { $deep = $deep + '\' + $seg + $k }
  [void][IO.Directory]::CreateDirectory('\\?\' + $deep)
  [IO.File]::WriteAllText('\\?\' + $deep + '\deep.txt', 'deep content', $utf8)
  Check 'the deepest path is over 260 characters' ($deep.Length -gt 270) 'True'
  $r = Remove-StageTemp $d $proj $stages
  Check 'a path over 260 characters is removed' "$($r.removed)|$(Test-Path $d)|$($r.bytes -ge 12)" 'True|False|True'

  $d = New-Marked 'del000000003' 1
  New-Item -ItemType Directory (Join-Path $d 'ro\inner') -Force | Out-Null
  $f1 = Join-Path $d 'ro\inner\locked.txt'; Set-Content $f1 'r'; (Get-Item $f1).IsReadOnly = $true
  (Get-Item (Join-Path $d 'ro\inner')).Attributes = 'ReadOnly, Directory'
  $r = Remove-StageTemp $d $proj $stages
  Check 'read-only files and folders are removed' "$($r.removed)|$(Test-Path $d)" 'True|False'

  $d = New-Marked 'del000000004' 1; Set-Content (Join-Path $d 'big.bin') ('x' * 3000); Set-Content (Join-Path $d 'small.txt') 'y'
  $r = Remove-StageTemp $d $proj $stages
  Check 'the size removed is counted' "$($r.removed)|$($r.bytes -ge 3000)" 'True|True'

  Write-Host "`nC3: a file a process still holds keeps the folder, and it goes at the next try" -ForegroundColor Cyan
  $d = New-Marked 'lock00000001' 1
  Set-Content (Join-Path $d 'free.txt') 'f'; $held = Join-Path $d 'held.txt'; Set-Content $held 'h'
  $fs = [IO.File]::Open($held, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  try {
    $r = Remove-StageTemp $d $proj $stages
    Check 'the folder stays, saying what is left' "$($r.removed)|$(Test-Path $held)|$($r.why -like '*could not be removed and stay*held.txt*')" 'False|True|True'
    Check '... the files that could go did' (Test-Path (Join-Path $d 'free.txt')) 'False'
    Check '... the marker stays, so a later sweep finds it' ($null -ne (Read-StageTempMarker $d)) 'True'
    $res = Clear-StageTemps $stages $proj
    Check '... a sweep reports it as kept, not as removed' "$(@($res.removed).Count)|$(@($res.kept).Count)" '0|1'
  } finally { $fs.Dispose() }
  $res = Clear-StageTemps $stages $proj
  Check 'after the process lets go, the next sweep removes it' "$(@($res.removed).Count)|$(Test-Path $d)" '1|False'

  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC3: git worktrees under the folder are removed with git, never pruned" -ForegroundColor Cyan
  $git = Get-Command git -ErrorAction SilentlyContinue
  if (-not $git) { Write-Host '  (git not found: not checked)' -ForegroundColor DarkGray }
  else {
    $repo = Join-Path $tmp 'repo'; New-Item -ItemType Directory $repo | Out-Null
    & git -C $repo init -q 2>$null; & git -C $repo config user.email 't@localhost'; & git -C $repo config user.name 'test'
    Set-Content (Join-Path $repo 'a.txt') 'a'; & git -C $repo add a.txt 2>$null; & git -C $repo commit -q -m init 2>$null
    $laneWt = Join-Path $tmp 'lane-wt'
    & git -C $repo worktree add -q --detach $laneWt HEAD 2>$null
    $staleWt = Join-Path $tmp 'stale-wt'
    & git -C $repo worktree add -q --detach $staleWt HEAD 2>$null
    Remove-Item -LiteralPath $staleWt -Recurse -Force   # its folder is gone, git still lists it (prunable): not ours to prune
    $d = New-Marked 'git000000001' 1 $repo
    $wt = Join-Path $d 'copy'
    & git -C $repo worktree add -q --detach $wt HEAD 2>$null
    Set-Content (Join-Path $wt 'scratch.txt') 'dirty work in the worktree'
    Check 'the worktree is registered under the stage folder' ((& git -C $repo worktree list --porcelain) -join "`n" -like "*$($wt.Replace('\', '/'))*") 'True'
    $r = Remove-StageTemp $d $repo $stages
    $list = (& git -C $repo worktree list --porcelain) -join "`n"
    Check 'removed, even with changes in it' "$($r.removed)|$(Test-Path $d)" 'True|False'
    Check '... git no longer lists it' ($list -like "*$($wt.Replace('\', '/'))*") 'False'
    Check '... a lane''s worktree elsewhere is untouched' "$(Test-Path (Join-Path $laneWt 'a.txt'))|$($list -like "*$($laneWt.Replace('\', '/'))*")" 'True|True'
    Check '... an already vanished worktree is still listed (git worktree prune is never run)' ($list -like "*$($staleWt.Replace('\', '/'))*") 'True'
    # a worktree git refuses to remove (locked): the folder stays and says why
    $d = New-Marked 'git000000002' 1 $repo
    $wt2 = Join-Path $d 'locked-copy'
    & git -C $repo worktree add -q --detach $wt2 HEAD 2>$null
    & git -C $repo worktree lock $wt2 2>$null
    $r = Remove-StageTemp $d $repo $stages
    Check 'a worktree git will not remove keeps the folder, with the reason' "$($r.removed)|$(Test-Path (Join-Path $wt2 'a.txt'))|$($r.why -like 'a git worktree under it could not be removed*')" 'False|True|True'
    & git -C $repo worktree unlock $wt2 2>$null
    $r = Remove-StageTemp $d $repo $stages
    Check '... and once it is unlocked the next try removes it' "$($r.removed)|$(Test-Path $d)" 'True|False'
    $d = New-Marked 'git000000003' 1 (Join-Path $tmp 'not-a-repo'); Set-Content (Join-Path $d 'x.txt') 'x'
    $r = Remove-StageTemp $d (Join-Path $tmp 'not-a-repo') $stages
    Check 'a project that is no git repo: nothing to remove with git, the folder goes' "$($r.removed)|$(Test-Path $d)" 'True|False'
  }

  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC4: the sweeps (relay cleanup, a new start, the run's end) and a lane's project" -ForegroundColor Cyan
  $A = New-Marked 'swp000000001' 1; $B = New-Marked 'swp000000001' 2; $C = New-Marked 'swp000000002' 1
  $Q = New-Marked 'swp000000003' 1 (Join-Path $tmp 'project-q'); $N = Join-Path $stages 'swp000000004-1'; New-Item -ItemType Directory $N | Out-Null
  Set-Content (Join-Path $stages 'stray-file.txt') 'x'
  foreach ($x in @($A, $B, $C, $Q, $N)) { Set-Content (Join-Path $x 'f.txt') 'xxxx' }
  Check 'the project''s folders are listed: its own, none of project Q''s, none without a marker' ((@(Get-StageTempFolders $stages $proj) | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object) -join ',') 'swp000000001-1,swp000000001-2,swp000000002-1'
  Check '... a prefix limits it to one run' ((@(Get-StageTempFolders $stages $proj 'swp000000001-') | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object) -join ',') 'swp000000001-1,swp000000001-2'
  $res = Clear-StageTemps $stages $proj $false @('swp000000001-2') 'swp000000001-'
  Check 'the run''s end: its stage that still runs keeps its folder, the done one goes' "$(@($res.removed).Count)|$(@($res.kept).Count)|$(Test-Path $A)|$(Test-Path $B)|$(Test-Path $C)" '1|1|False|True|True'
  Check '... the kept one says why' (@($res.kept)[0].why) 'its stage is still running (no process recorded yet)'
  $lines = @(Format-StageTempResult $res 'of this run')
  Check '... and the words' ($lines -join ' / ') ("removed 1 stage temp folder(s) of this run ($(Format-StageBytes $res.bytes)) / stage temp folder kept: $B (its stage is still running (no process recorded yet))")
  $res = Clear-StageTemps $stages $proj $false @() '' 0
  Check 'relay cleanup / a new start: every folder of this project that nothing uses is removed' "$(@($res.removed).Count)|$(Test-Path $B)|$(Test-Path $C)" '2|False|False'
  Check '... project Q''s, the one without a marker and the stray file are left' "$(Test-Path $Q)|$(Test-Path $N)|$(Test-Path (Join-Path $stages 'stray-file.txt'))" 'True|True|True'
  $res = Clear-StageTemps $stages $proj
  Check 'nothing to do says nothing' (@(Format-StageTempResult $res 'x').Count) 0
  Check 'a missing root is fine' (@(Get-StageTempFolders (Join-Path $tmp 'no-such-root') $proj).Count) 0
  Check 'sizes in words' "$(Format-StageBytes 100)|$(Format-StageBytes (5MB))|$(Format-StageBytes (3GB))" '1 KB|5 MB|3.0 GB'
  # a live relay: a folder that records no process is kept (it may be a stage that has not started its launcher yet)
  $A2 = New-Marked 'swp000000005' 1
  $res = Clear-StageTemps $stages $proj $true
  Check 'while another relay of the project may be live, a folder with no process recorded stays' "$(@($res.removed).Count)|$(@($res.kept).Count)|$(Test-Path $A2)" '0|1|True'
  Remove-Item -LiteralPath $A2 -Recurse -Force; Remove-Item -LiteralPath $Q, $N -Recurse -Force; Remove-Item (Join-Path $stages 'stray-file.txt')

  # the lane: its marker names the MAIN project, so the run relay's sweep finds it
  $LaneOf = $proj; $Folder = Join-Path $proj '.ai\lanes\lane-1'
  Check 'in a lane the project is the run''s, not the lane''s worktree' (Get-StageProject) $proj
  $L = New-StageTempFolder $stages 'lane00000001' 1 (Get-StageProject) $Folder 'claude'
  $LaneOf = ''; $Folder = $proj
  Check 'outside a lane it is the folder' (Get-StageProject) $proj
  Check 'the run relay''s sweep finds the lane''s folder' (@(Get-StageTempFolders $stages (Get-StageProject)) -contains $L) 'True'
  $res = Invoke-StageTempSweep 'by test' $false @() '' 0 6>$null
  Check '... and removes it' "$(@($res.removed).Count)|$(Test-Path $L)" '1|False'

  Write-Host "`nC4: the setting stageTemp" -ForegroundColor Cyan
  $script:defaults = $null
  Check 'on by default (an old relay-defaults.json has no key)' (Stage-TempOn) 'True'
  foreach ($v in @($false, 'false', 'off', 'no', '0')) { $script:defaults = [pscustomobject]@{ stageTemp = $v }; Check "stageTemp '$v' is off" (Stage-TempOn) 'False' }
  $script:defaults = [pscustomobject]@{ stageTemp = $true }
  Check 'stageTemp true is on' (Stage-TempOn) 'True'
  $keepIt = New-Marked 'off000000001' 1; $script:defaults = [pscustomobject]@{ stageTemp = $false }
  $script:runId = 'off000000001'
  Remove-StageTempOf 1; $res = Invoke-StageTempSweep 'x' $false @() '' 0
  Check 'off: nothing is removed either (as before T-052)' "$(Test-Path $keepIt)|$($null -eq $res)" 'True|True'
  $script:defaults = $null
  Remove-StageTempOf 1
  Check 'Remove-StageTempOf removes one stage''s folder (this run, that stage)' (Test-Path $keepIt) 'False'
  $a = New-Marked 'off000000001' 1; $b = New-Marked 'off000000001' 2
  Remove-StageTempOf 2
  Check '... only that stage''s' "$(Test-Path $a)|$(Test-Path $b)" 'True|False'
  Remove-Item -LiteralPath $a -Recurse -Force; $script:runId = $null

  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC1: what the launcher does with the folder" -ForegroundColor Cyan
  $stub = Join-Path $tmp 'stub agent\stub.exe'; New-Item -ItemType Directory (Split-Path $stub) -Force | Out-Null
  New-StubExe $stub @'
using System; using System.IO; using System.Threading;
public static class Stub {
  public static int Main(string[] args) {
    var v = Environment.GetEnvironmentVariable("CLAUDE_CODE_TMPDIR");
    var other = Environment.GetEnvironmentVariable("STAGE_OTHER");
    var tempOk = (v != null && Directory.Exists(v)) ? "exists" : "missing";
    File.WriteAllText(Environment.GetEnvironmentVariable("STUB_OUT"), "tmp=" + (v == null ? "absent" : v) + "\n" + "dir=" + tempOk + "\n" + "other=" + (other == null ? "absent" : other) + "\n" + "args=" + string.Join("|", args) + "\n");
    int ms; if (Int32.TryParse(Environment.GetEnvironmentVariable("STUB_SLEEP"), out ms)) Thread.Sleep(ms);
    return 0;
  }
}
'@
  function Run-Launcher([string]$config, [string[]]$more = @(), [int]$sleepMs = 0, [int]$pollMarkerFor = 0) {
    $out = Join-Path $tmp 'stub.out'; Remove-Item $out -ErrorAction SilentlyContinue
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = ((@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wrapperPath, '-Config', $config) + $more) | ForEach-Object { Quote-Arg $_ }) -join ' '
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $proj
    $env:STUB_OUT = $out; $env:STUB_SLEEP = "$sleepMs"
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $er = $p.StandardError.ReadToEndAsync()
    $seen = $null
    if ($pollMarkerFor) {   # the marker while the agent runs
      $until = (Get-Date).AddSeconds(25)
      while ((Get-Date) -lt $until -and -not $p.HasExited) {
        $m = Read-StageTempMarker $pollMarkerFor_dir
        if ($m -and [int]$m.agentPid -gt 0) { $seen = $m; break }
        Start-Sleep -Milliseconds 150
      }
    }
    if (-not $p.WaitForExit(120000)) { $p.Kill(); throw 'the launcher did not end' }
    $p.WaitForExit()
    $lines = @(); if (Test-Path $out) { $lines = @([IO.File]::ReadAllLines($out)) }
    return @{ code = $p.ExitCode; text = $o.Result; err = $er.Result; ran = (Test-Path $out); lines = $lines; marker = $seen; launcherId = $p.Id }
  }
  function Make-Cfg([string]$name, $env, [string]$tempDir) {
    $cfg = [ordered]@{ stage = 8; agent = 'claude'; launch = 'launch000001'; exe = $stub; startArgs = @('--model', 'm1', 'the task'); resumeArgs = @('--model', 'm1', '--resume', 's1')
                       sessionId = 's1'; done = (Join-Path $script:relayDir "$name.done"); task = (Join-Path $script:relayDir "$name.task.txt")
                       continueText = 'continue'; resumes = (Join-Path $script:relayDir "$name.resumes.log"); log = (Join-Path $script:relayDir "$name.agent.log"); sessionsDir = '' }
    if ($env) { $cfg.env = $env }
    if ($tempDir) { $cfg.tempDir = $tempDir }
    $p = Join-Path $script:relayDir "$name.agent.json"
    [IO.File]::WriteAllText($p, ($cfg | ConvertTo-Json -Depth 4), $utf8)
    return $p
  }
  $tdir = Get-StageTempDir $stages 'launch000001' 8
  $pollMarkerFor_dir = $tdir
  New-StageTempFolder $stages 'launch000001' 8 $proj $proj 'claude' | Out-Null
  $cfgP = Make-Cfg 'stage-8' ([ordered]@{ CLAUDE_CODE_TMPDIR = $tdir; STAGE_OTHER = 'other value' }) $tdir
  $r = Run-Launcher $cfgP @() 4000 1
  Check 'the agent gets CLAUDE_CODE_TMPDIR (and any other env entry), the folder exists' ($r.lines -join ' | ') "tmp=$tdir | dir=exists | other=other value | args=--model|m1|the task"
  Check 'the marker learns the launcher and the agent, with start times, while the agent runs' "$([bool]$r.marker)|$([int]$r.marker.launcherPid -eq $r.launcherId)|$([int]$r.marker.agentPid -gt 0)|$([bool]$r.marker.launcherStart)|$([bool]$r.marker.agentStart)" 'True|True|True|True|True'
  Check '... the recorded launcher''s start time is its real one' ([math]::Abs(([datetime]::Parse($r.marker.launcherStart, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) - [diagnostics.process]::GetCurrentProcess().StartTime).TotalDays) -lt 1) 'True'
  Check '... the project and run are kept in it' "$($r.marker.project)|$($r.marker.runId)|$($r.marker.stage)" "$(Format-StageTempPath $proj)|launch000001|8"
  Check '... both processes have ended afterwards, so the relay may remove the folder' ((Get-StageProcessesAlive (Read-StageTempMarker $tdir)) -eq '') 'True'
  # resume: the same folder again
  $r = Run-Launcher $cfgP @('-Resume', '-Launch', 'launch000001')
  Check 'a resume gets the same folder (same config), and the folder is there' (($r.lines | Select-Object -First 2) -join ' | ') "tmp=$tdir | dir=exists"
  Check '... with the resume flags' ($r.lines[-1]) 'args=--model|m1|--resume|s1|continue'
  # the folder was removed meanwhile (clean-up after a restart): made again
  Remove-Item -LiteralPath $tdir -Recurse -Force
  $r = Run-Launcher $cfgP @('-Resume', '-Launch', 'launch000001')
  Check 'a resume after the folder went: the launcher makes it again before the agent starts' (($r.lines | Select-Object -First 2) -join ' | ') "tmp=$tdir | dir=exists"
  Check '... without a marker the sweeps leave it alone (not ours to say)' "$(Test-Path $tdir)|$(@(Get-StageTempFolders $stages $proj).Count)" 'True|0'
  Remove-Item -LiteralPath $tdir -Recurse -Force
  # an older config: no env, no tempDir
  $cfgOld = Make-Cfg 'stage-9' $null ''
  $r = Run-Launcher $cfgOld
  Check 'an old config (no env): the agent runs as before, no variable set' (($r.lines | Select-Object -First 2) -join ' | ') 'tmp=absent | dir=missing'
  Check '... and the launcher does not fail' "$($r.code)|$($r.err.Trim())" '0|'

  Write-Host "`nC1: what the relay writes into the launcher's settings" -ForegroundColor Cyan
  $script:agentStage = $wrapperPath; $script:claudeSettings = 'C:\u\claude-relay-settings.json'; $script:agyDefaultRaw = ''
  $script:modelNames = @{}; $script:signature = ''; $script:ocStage = ''
  $script:agents = @{ claude = @($stub); codex = @($stub, '--no-daemon'); antigravity = @('agy'); opencode = @('opencode') }
  $script:runId = 'cfg000000001'; $script:defaults = $null
  $msg = 'You are the executor. Say "hi".'
  $L = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $msg 4
  $cfg = [IO.File]::ReadAllText((Join-Path $script:relayDir 'stage-4.agent.json')) | ConvertFrom-Json
  $want4 = Get-StageTempDir $stages 'cfg000000001' 4
  Check 'a Claude stage: env CLAUDE_CODE_TMPDIR = <root>\<runId>-<stage>, and tempDir' "$($cfg.env.CLAUDE_CODE_TMPDIR)|$($cfg.tempDir)" "$want4|$want4"
  $mk = Read-StageTempMarker $want4
  Check '... the folder and its marker are made, for this project, agent claude' "$([bool]$mk)|$($mk.project)|$($mk.agent)|$($mk.runId)|$($mk.stage)" "True|$(Format-StageTempPath $proj)|claude|cfg000000001|4"
  Check '... the launcher''s argv is unchanged' ($L.argv -join '|') "powershell.exe|-NoProfile|-ExecutionPolicy|Bypass|-File|$wrapperPath|-Config|$(Join-Path $script:relayDir 'stage-4.agent.json')"
  Check '... the path is short (Claude warns about long socket paths)' ($want4.Length - $tmp.Length -lt 50) 'True'
  $LaneOf = 'C:\main\project'; $Folder = 'C:\main\project\.ai\lanes\lane-1'
  $null = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $msg 5
  $mk = Read-StageTempMarker (Get-StageTempDir $stages 'cfg000000001' 5)
  Check 'in a lane the marker names the run''s project and the lane''s own folder' "$($mk.project)|$($mk.folder)" "$(Format-StageTempPath 'C:\main\project')|C:\main\project\.ai\lanes\lane-1"
  $LaneOf = ''; $Folder = $proj
  $null = New-AgentLaunch 'codex' 'executor' 'm1' 'high' $msg 6
  $cc = [IO.File]::ReadAllText((Join-Path $script:relayDir 'stage-6.agent.json')) | ConvertFrom-Json
  Check 'a Codex stage: no env, no folder (its TEMP is not changed)' "$($cc.PSObject.Properties['env'] -eq $null)|$($cc.PSObject.Properties['tempDir'] -eq $null)|$(Test-Path (Get-StageTempDir $stages 'cfg000000001' 6))" 'True|True|False'
  $script:defaults = [pscustomobject]@{ stageTemp = $false }
  $null = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $msg 7
  $cs = [IO.File]::ReadAllText((Join-Path $script:relayDir 'stage-7.agent.json')) | ConvertFrom-Json
  Check 'stageTemp false: no env, no folder, the launcher as before' "$($cs.PSObject.Properties['env'] -eq $null)|$(Test-Path (Get-StageTempDir $stages 'cfg000000001' 7))" 'True|False'
  $script:defaults = $null; $script:runId = $null
  $null = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $msg 3
  $cn = [IO.File]::ReadAllText((Join-Path $script:relayDir 'stage-3.agent.json')) | ConvertFrom-Json
  Check 'no run id yet: no folder (a config as before)' ($cn.PSObject.Properties['env'] -eq $null) 'True'
  $script:defaults = [pscustomobject]@{ stageResume = $false }; $script:runId = 'cfg000000001'
  $L0 = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $msg 2
  Check 'stageResume false: the old argv, no launcher, so no folder either' "$($L0.argv[0] -eq $stub)|$(Test-Path (Get-StageTempDir $stages 'cfg000000001' 2))" 'True|False'
  $script:defaults = $null; $script:runId = $null

  # ------------------------------------------------------------------------------------------------------------------
  Write-Host "`nC5: the stage prompt, the setting and where the relay calls it" -ForegroundColor Cyan
  $script:jobOf = @{}; $NoRulesCheck = $true; $Team = 'coding'; $LaneOf = ''; $goalText = 'Goal'; $script:currentTask = 'T-001'
  function Get-CharterLine($t) { return '' }
  function Get-OrgLine($t, $f) { return '' }
  $st = [pscustomobject]@{ Role = 'executor' }
  $m = Stage-Message $st 3 'first pass' 'tester' '' '' ''
  $sentence = 'Never copy the project folder or its node_modules to check something: use `git worktree add --detach <temp folder>` and `git worktree remove --force` it before you finish.'
  Check 'every stage prompt tells the agent not to copy the project (worktree instead)' $m.Contains($sentence) 'True'
  Check '... before the project goal, after the end-of-session steps' "$($m.IndexOf('Follow the Shared Project Protocol') -lt $m.IndexOf($sentence))|$($m.IndexOf($sentence) -lt $m.IndexOf('Project goal:'))" 'True|True'
  $LaneOf = 'C:\x\proj'; $Lane = 1
  $m = Stage-Message $st 3 'first pass' 'tester' '' '' ''
  Check 'in a lane too' $m.Contains($sentence) 'True'
  $LaneOf = ''
  . (Join-Path $root 'relay-config.ps1')
  $c = @(Get-ConfigCatalog | Where-Object { $_.key -eq 'stageTemp' })
  Check 'stageTemp is a known bool setting, on by default' "$($c.Count)|$($c[0].type)|$($c[0].default)" '1|bool|True'
  $src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  function Body-Of([string]$name) { $f = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true); return $(if ($f) { $f.Extent.Text } else { '' }) }
  Check 'Run-Stage removes a done stage''s folder after closing its tab' ((Body-Of 'Run-Stage') -match '(?s)Close-StageTab \$entry.*Remove-StageTempOf \$i') 'True'
  Check 'Abandon-Stage removes the abandoned stage''s folder after ending it' ((Body-Of 'Abandon-Stage') -match '(?s)End-Stage \$terminal.*Remove-StageTempOf \$i') 'True'
  Check 'Complete-RunEnd sweeps this run''s folders (the stages that still run keep theirs)' ((Body-Of 'Complete-RunEnd') -match "(?s)Invoke-StageTempSweep 'of this run' \`$false \`$running") 'True'
  Check 'relay cleanup sweeps the project''s folders' ((Body-Of 'Invoke-RelayCleanup') -match "Invoke-StageTempSweep 'by cleanup'") 'True'
  $startIf = $ast.Find({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and $n.Extent.Text.StartsWith('if (-not $Explain -and -not $Cleanup -and -not $CarryOn)') -and $n.Extent.Text.Contains('Get-RunLock $relayDir') }, $true)
  Check 'a new start sweeps once the run lock is held: not in a lane, not in a resumed run' ($startIf.Extent.Text -match "(?s)if \(-not \`$ResumeFrom\) \{.*if \(-not \`$LaneOf\) \{[^}]*Invoke-StageTempSweep 'left by earlier runs'") 'True'
  Check 'git worktree prune is never run' ($src -notmatch 'worktree[''", ]+prune' -and (Get-Content (Join-Path $root 'relay-stagetemp.ps1') -Raw) -notmatch "'prune'") 'True'
  $codeOnly = (@(Get-Content (Join-Path $root 'relay-stagetemp.ps1')) | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
  Check '%TEMP%\claude is never named by the removal code (comments apart)' ($codeOnly -notmatch 'claude\\|\\claude') 'True'
  foreach ($f in @('relay-stagetemp.ps1', 'bin\agent-stage.ps1', 'tests\relay-stagetemp.tests.ps1')) {
    Check "$f is ASCII" (@([IO.File]::ReadAllBytes((Join-Path $root $f)) | Where-Object { $_ -gt 127 }).Count) 0
  }
}
finally {
  foreach ($p in $procs) { try { if (-not $p.HasExited) { $p.Kill() } } catch {} }
  foreach ($n in $savedEnv.Keys) { if ($null -eq $savedEnv[$n]) { Remove-Item -LiteralPath "Env:\$n" -ErrorAction SilentlyContinue } else { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) } }
  # links first (never delete through them), then the rest
  foreach ($l in @(Get-ChildItem -LiteralPath $tmp -Recurse -Force -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint })) { cmd /c rmdir "$($l.FullName)" 2>$null | Out-Null }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 } else { exit 0 }
