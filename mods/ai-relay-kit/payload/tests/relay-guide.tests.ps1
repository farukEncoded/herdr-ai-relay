# Tests for 'relay guide' (T-010, D-063): relay-guide.ps1, the engine's -Guide dispatch and bin\relay.cmd. Run:
#   powershell -ExecutionPolicy Bypass -File tests\relay-guide.tests.ps1
# No Pester needed. Everything happens in a temp folder: a fake home with a COPY of the engine, stub programs on a
# PATH of their own, and throwaway projects. No relay is started and no real settings file is written.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-guide-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$fakeHome = Join-Path $tmp 'home'; $eng = Join-Path $fakeHome '.agents\protocol'; $local = Join-Path $fakeHome 'AppData\Local'
$userTeams = Join-Path $fakeHome '.agents\teams'; $stubs = Join-Path $tmp 'stubs'
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Put([string]$path, [string]$text) {
  $d = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  [IO.File]::WriteAllText($path, $text, $utf8)
}
foreach ($d in @((Join-Path $eng 'bin'), (Join-Path $eng 'teams'), (Join-Path $eng 'docs'), $local, $userTeams, $stubs)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$engine = @('ai-relay.ps1', 'relay-select.ps1', 'relay-teams.ps1', 'relay-queue.ps1', 'relay-report.ps1', 'relay-org.ps1', 'relay-config.ps1', 'relay-config-write.ps1', 'relay-runresume.ps1', 'relay-carryon.ps1', 'relay-stagetemp.ps1', 'relay-lanes.ps1', 'relay-machines.ps1', 'relay-remote.ps1', 'relay-guide.ps1', 'bin\config-args.ps1', 'bin\relay.cmd', 'docs\using-teams.md', 'subscriptions.example.json')
foreach ($f in $engine) { Copy-Item (Join-Path $root $f) (Join-Path $eng $f) }
foreach ($t in @('coding', '_template')) { Copy-Item (Join-Path $root "teams\$t") (Join-Path $eng "teams\$t") -Recurse }
Copy-Item (Join-Path $root 'teams\team.schema.json') (Join-Path $eng 'teams\team.schema.json')

# Marketing and video packs made from the coding one, with the words the real packs use (the kit ships neither).
function New-Pack([string]$name, [string]$description, [string[]]$useWhen) {
  $dir = Join-Path $eng "teams\$name"
  Copy-Item (Join-Path $eng 'teams\coding') $dir -Recurse
  $j = [IO.File]::ReadAllText((Join-Path $dir 'team.json')) | ConvertFrom-Json
  $j.name = $name; $j.description = $description
  $j | Add-Member -NotePropertyName useWhen -NotePropertyValue $useWhen -Force
  Put (Join-Path $dir 'team.json') (ConvertTo-Json -InputObject $j -Depth 12)
}
New-Pack 'marketing' 'Marketing assets and copy: the strategist plans, the creative makes them, the director approves.' @('ad creatives, social posts, banners, campaign copy and the plan behind them')
New-Pack 'video' 'Videos from footage, a voice recording, a script or only a topic.' @('raw phone footage of a person talking, to become a reel or a long video', 'a voice recording, to become a faceless video')

$allTools = @('herdr-app', 'hc', 'git', 'claude', 'codex', 'agy', 'opencode')
function Set-Stubs([string[]]$names) {
  Get-ChildItem -LiteralPath $stubs -File | Remove-Item -Force
  foreach ($n in $names) { Put (Join-Path $stubs "$n.cmd") "@echo off`r`n" }
}

# Throwaway projects.
function New-Project([string]$name, [string[]]$files, [switch]$Git, [switch]$Ai) {
  $p = Join-Path $tmp "projects\$name"
  New-Item -ItemType Directory -Path $p -Force | Out-Null
  if ($Git) { New-Item -ItemType Directory -Path (Join-Path $p '.git') -Force | Out-Null }
  if ($Ai) { New-Item -ItemType Directory -Path (Join-Path $p '.ai') -Force | Out-Null; Put (Join-Path $p 'AGENTS.md') '# x' }
  foreach ($f in $files) { Put (Join-Path $p $f) 'x' }
  return $p
}
$bare = New-Project 'bare thing' @()
$done = New-Project 'done app' @('package.json', 'src\app.js', 'src\ui.ts') -Git -Ai
$gitOnly = New-Project 'git only' @('main.py') -Git
$videoProj = New-Project 'clips' @('footage\take1.mp4', 'footage\take2.mov', 'voice.wav', 'tools\cut.py') -Git -Ai
$mktProj = New-Project 'promo' @('campaigns\spring\brief.md', 'campaigns\spring\banner.png', 'social\posts.md') -Git -Ai

$defaultsFile = Join-Path $eng 'relay-defaults.json'; $plansFile = Join-Path $eng 'subscriptions.json'
$relaysFile = Join-Path $eng 'usage\relays.json'
$plansText = '{ "claude": { "plan": "Pro", "confirmed": "2026-12-03" }, "codex": { "plan": "Plus" } }'
function Reset-Home {
  foreach ($f in @($defaultsFile, $plansFile, $relaysFile)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
}
function Set-AllUp {
  Put $defaultsFile '{ "team": "coding", "quality": { "default": "high" } }'
  Put $plansFile $plansText
  Put $relaysFile (ConvertTo-Json -InputObject @{ 'C:\some\project' = '2026-12-01T10:00:00.0000000+05:30' } -Compress)
  Set-Stubs $allTools
}

. (Join-Path $eng 'relay-select.ps1')
. (Join-Path $eng 'relay-teams.ps1')
. (Join-Path $eng 'relay-config.ps1')
. (Join-Path $eng 'relay-config-write.ps1')
. (Join-Path $eng 'relay-guide.ps1')
$script:teamDirsOverride = @{ user = $userTeams; 'built-in' = (Join-Path $eng 'teams') }

function Ctx([string]$folder) { return (New-GuideContext $eng $folder $fakeHome $local $stubs) }
function Steps([string]$folder) { return @(Get-GuideSteps (Ctx $folder)) }
function Step-Of($steps, [string]$id) { return @($steps | Where-Object { $_.id -eq $id })[0] }
function States($steps) { return (@($steps | ForEach-Object { "$($_.id)=$($_.state)" }) -join ' ') }
function Home-Hash {
  return (@(Get-ChildItem -LiteralPath $fakeHome, (Join-Path $tmp 'projects') -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\AppData\\' } | Sort-Object FullName |
            ForEach-Object { "$($_.FullName)=$((Get-FileHash -LiteralPath $_.FullName).Hash)" }) -join "`n")
}

# Run the walk with scripted answers. Every line it prints and every question go to one log, in order.
function Run-Walk([string]$folder, [object[]]$answers, [string]$apply = 'n') {
  $script:log = New-Object System.Collections.ArrayList
  $script:answers = New-Object System.Collections.Queue
  foreach ($a in $answers) { $script:answers.Enqueue($a) }
  $script:opened = @()
  $script:guideOpen = { param($what) $script:opened += $what }
  $script:guideAsk = {
    param($q)
    [void]$script:log.Add("ASK $q")
    if (-not $script:answers.Count) { return 'q' }
    return $script:answers.Dequeue()
  }
  $script:applyAnswer = $apply
  $script:configAsk = { param($q) [void]$script:log.Add("ASK $q"); return $script:applyAnswer }
  function script:Write-Host { param([Parameter(Position = 0)]$Object, $ForegroundColor) [void]$script:log.Add([string]$Object) }
  try { $start = Invoke-GuideWalk (Ctx $folder) }
  finally { Remove-Item function:Write-Host; $script:guideAsk = $null; $script:configAsk = $null; $script:guideOpen = $null }
  return @{ start = $start; log = @($script:log); text = (@($script:log) -join "`n"); opened = $script:opened }
}
function Headers($log) { return (@($log | Where-Object { $_ -match '\[(\d)/7\]' } | ForEach-Object { [regex]::Match($_, '\[(\d)/7\]').Groups[1].Value }) -join ',') }

$oldPath = $env:PATH; $oldProfile = $env:USERPROFILE; $oldLocal = $env:LOCALAPPDATA; $oldDrive = $env:HOMEDRIVE; $oldHomePath = $env:HOMEPATH
try {
  Write-Host "`nNothing set up (AC1)" -ForegroundColor Cyan
  Reset-Home; Set-Stubs @()
  $s = Steps $bare
  Check 'seven steps, in order' (@($s | ForEach-Object { $_.id }) -join ',') 'what,agents,plans,project,team,quality,sample'
  Check 'their states' (States $s) 'what=info agents=todo plans=todo project=todo team=info quality=info sample=todo'
  Check 'every step has a title and a detail' @($s | Where-Object { -not $_.title -or -not $_.detail }).Count 0
  Check 'every step has an action with label, command and kind' @($s | Where-Object { -not $_.action -or -not $_.action.label -or -not $_.action.command -or -not $_.action.kind }).Count 0
  Check 'action kinds' (@($s | ForEach-Object { $_.action.kind }) -join ',') 'open,link,config,copy,check,config,sample'
  Check 'agents: Herdr first' (Step-Of $s 'agents').action.url 'https://herdr.dev/download/'
  Check 'agents: says a relay needs an agent' ((Step-Of $s 'agents').detail -match 'at least one of Claude Code') True
  Check 'plans: set claude''s plan' (Step-Of $s 'plans').action.command 'relay config set plans.claude.plan <name>'
  Check 'project: git init' (Step-Of $s 'project').action.command "git -C `"$bare`" init"
  Check 'sample: in Projects\relay-sample' (Step-Of $s 'sample').action.folder (Join-Path $fakeHome 'Projects\relay-sample')
  Check 'sample: the relay command' (Step-Of $s 'sample').action.command "relay -Folder `"$fakeHome\Projects\relay-sample`" -Goal `"$($script:guideSampleGoal)`" -Team coding -Quality standard -MaxRounds 1"
  Check 'sample: the goal holds no double quote' $script:guideSampleGoal.Contains('"') False
  Check 'quality: choices' ((Step-Of $s 'quality').action.choices -join ',') 'standard,high,max'

  Write-Host "`nEverything set up (AC1)" -ForegroundColor Cyan
  Set-AllUp
  $s = Steps $done
  Check 'only ok and info' (States $s) 'what=info agents=ok plans=ok project=ok team=ok quality=ok sample=ok'
  Check 'plans: the plans by name' ((Step-Of $s 'plans').detail -match 'claude: Pro, checked 2026-12-03') True
  Check 'plans: an installed agent without a plan is said' ((Step-Of $s 'plans').detail -match 'No plan listed for antigravity') True
  Check 'sample: names the last relay' ((Step-Of $s 'sample').detail -match 'C:\\some\\project, 2026-12-01') True
  Check 'ok steps with nothing to do have no action' (@('agents', 'plans', 'project', 'sample' | ForEach-Object { [bool](Step-Of $s $_).action }) -join ',') 'False,False,False,False'

  Write-Host "`nAgents (AC2)" -ForegroundColor Cyan
  Set-Stubs @($allTools | Where-Object { $_ -ne 'codex' })
  $a = Step-Of (Steps $done) 'agents'
  Check 'codex missing (the coding team''s tester): todo' $a.state 'todo'
  Check 'codex missing: says who needs it' ($a.detail -match 'Missing: Codex CLI - the default team \(coding\) gives tester to codex') True
  Check 'codex missing: install link' $a.action.url 'https://github.com/openai/codex'
  Set-Stubs @($allTools | Where-Object { $_ -ne 'opencode' })
  $a = Step-Of (Steps $done) 'agents'
  Check 'an agent nothing names: ok, said as not needed' "$($a.state) $($a.detail -match 'Not installed \(you don.t need them\): OpenCode')" 'ok True'
  Set-Stubs @($allTools | Where-Object { $_ -ne 'agy' })
  Put $plansFile '{ "claude": { "plan": "Pro" } }'
  $a = Step-Of (Steps $done) 'agents'
  Check 'agy missing (the coding team''s executor): todo' "$($a.state) $($a.action.url)" 'todo https://antigravity.google/download'
  Set-Stubs @('herdr-app', 'hc', 'claude', 'codex', 'agy')
  $a = Step-Of (Steps $done) 'agents'
  Check 'git missing: todo' "$($a.state) $($a.action.url)" 'todo https://git-scm.com/install/'
  Set-Stubs @('git', 'claude', 'codex', 'agy')
  Put (Join-Path $local 'Programs\herdr-app\herdr-app.exe') 'x'
  Put (Join-Path $local 'Programs\herdr-core\hc.exe') 'x'
  Put (Join-Path $fakeHome '.local\bin\claude.exe') 'x'
  Check 'found in the installers'' folders too, as the engine looks' (Step-Of (Steps $done) 'agents').state 'ok'
  Remove-Item -LiteralPath (Join-Path $local 'Programs'), (Join-Path $fakeHome '.local') -Recurse -Force

  Write-Host "`nPlans (AC2)" -ForegroundColor Cyan
  Set-AllUp; Remove-Item -LiteralPath $plansFile
  $p = Step-Of (Steps $done) 'plans'
  Check 'no subscriptions.json: todo, set a plan' "$($p.state) $($p.action.kind) $($p.action.key)" 'todo config plans.claude.plan'
  Check 'no subscriptions.json: names the example to copy' ($p.detail -match 'subscriptions\.example\.json') True
  Put $plansFile '{ "claude": { "plan": "Pro", '
  $p = Step-Of (Steps $done) 'plans'
  Check 'broken JSON: todo, check it' "$($p.state) $($p.action.command)" 'todo relay config validate plans'
  Put $plansFile '{ "claude": { "plan": "Pro", "models": ["nosuchmodel"] } }'
  $p = Step-Of (Steps $done) 'plans'
  Check 'an unknown model: todo, naming it' "$($p.state) $($p.detail -match 'nosuchmodel')" 'todo True'
  Put $plansFile '{ }'
  Check 'no vendor in it: todo' (Step-Of (Steps $done) 'plans').state 'todo'

  Write-Host "`nProject (AC2)" -ForegroundColor Cyan
  Set-AllUp
  $p = Step-Of (Steps $bare) 'project'
  Check 'no git: todo' "$($p.state) $($p.detail -match 'a git repository') $($p.action.command -match ' init$')" 'todo True True'
  $p = Step-Of (Steps $gitOnly) 'project'
  Check 'no .ai/: todo, the first relay sets it up' "$($p.state) $($p.detail -match '\.ai') $($p.detail -match 'The first relay here sets them up')" 'todo True True'
  Check 'no .ai/: the command asks an agent' $p.action.command 'claude "set up the AI protocol"'
  $noAgents = New-Project 'no agents file' @('.ai\STATE.md') -Git
  $p = Step-Of (Steps $noAgents) 'project'
  Check '.ai/ but no AGENTS.md: todo, only that is missing' "$($p.state) $($p.detail -match 'is missing: AGENTS\.md\.')" 'todo True'
  Check 'the home folder is no project: skip' (Step-Of (Steps $fakeHome) 'project').state 'skip'
  Check 'no folder: skip' (Step-Of (Steps '') 'project').state 'skip'
  Check 'a drive root is no project: skip' (Step-Of (Steps 'C:\') 'project').state 'skip'
  Check 'the home folder: the team step only lists teams' (Step-Of (Steps $fakeHome) 'team').state 'info'

  Write-Host "`nTeam (AC2)" -ForegroundColor Cyan
  $t = Step-Of (Steps $videoProj) 'team'
  Check 'media files suggest video' "$($t.state) $($t.action.team)" 'info video'
  Check 'video: the start command' $t.action.command "relay -Folder `"$videoProj`" -Team video"
  $t = Step-Of (Steps $mktProj) 'team'
  Check 'campaign files suggest marketing' "$($t.state) $($t.action.team)" 'info marketing'
  Check 'code files fit the default team' (Step-Of (Steps $done) 'team').state 'ok'
  $adApp = New-Project 'ad platform' @('package.json', 'src\campaigns\list.ts', 'src\campaigns\edit.ts', 'src\campaigns\notes.md') -Git -Ai
  Check 'source code in a campaigns folder is still code' (Step-Of (Steps $adApp) 'team').state 'ok'
  $t = Step-Of (Steps $bare) 'team'
  Check 'an empty folder: nothing to go by' "$($t.state) $($t.detail -match 'Nothing in this folder')" 'info True'
  Put $defaultsFile '{ "team": "video" }'
  Check 'the default team is the suggested one: ok' (Step-Of (Steps $videoProj) 'team').state 'ok'
  Put $defaultsFile '{ "team": "nosuchteam" }'
  $t = Step-Of (Steps $done) 'team'
  Check 'a default team that is not there: todo' "$($t.state) $($t.action.key)" 'todo team'
  # The real marketing and video packs, where this repo has them.
  foreach ($real in @(@('video', $videoProj), @('marketing', $mktProj), @('coding', $done))) {
    if (-not (Test-Path (Join-Path $root "teams\$($real[0])\team.json"))) { continue }
    $script:teamDirsOverride = @{ user = $userTeams; 'built-in' = (Join-Path $root 'teams') }
    Check "the shipped packs: $($real[0])" (Get-GuideTeamSuggestion $real[1] @(Get-TeamCatalog $real[1] $null) 'coding').team $real[0]
    $script:teamDirsOverride = @{ user = $userTeams; 'built-in' = (Join-Path $eng 'teams') }
  }

  Write-Host "`nQuality and the sample step (AC2)" -ForegroundColor Cyan
  Set-AllUp; Put $defaultsFile '{ "quality": { "default": "turbo" } }'
  $q = Step-Of (Steps $done) 'quality'
  Check 'a level that is none: todo' "$($q.state) $($q.detail -match 'turbo')" 'todo True'
  Put $defaultsFile '{ }'
  $q = Step-Of (Steps $done) 'quality'
  Check 'not set: info, high built in' "$($q.state) $($q.detail -match 'high \(built in\)')" 'info True'
  Remove-Item -LiteralPath $relaysFile
  Check 'no relay run yet: todo' (Step-Of (Steps $done) 'sample').state 'todo'
  Put $relaysFile '{}'
  Check 'an empty registry: todo' (Step-Of (Steps $done) 'sample').state 'todo'
  Set-AllUp; Put $defaultsFile '{ "team": '
  $s = Steps $done
  Check 'a broken relay-defaults.json stops no step' "$($s.Count) $((Step-Of $s 'team').state) $((Step-Of $s 'quality').state) $((Step-Of $s 'plans').state)" '7 todo todo ok'
  Check 'and the team step says what is wrong' ((Step-Of $s 'team').detail -match 'relay-defaults\.json') True

  Write-Host "`nJSON (AC1)" -ForegroundColor Cyan
  Reset-Home; Set-Stubs @()
  $json = ConvertTo-GuideJson (Steps $bare)
  $back = $json | ConvertFrom-Json
  $back = @($back | ForEach-Object { $_ })
  Check 'parses in PowerShell: seven steps' $back.Count 7
  Check 'field names' (@($back[0].PSObject.Properties | ForEach-Object { $_.Name }) -join ',') 'id,title,state,detail,action'
  Check 'action field names' (@($back[6].action.PSObject.Properties | ForEach-Object { $_.Name }) -join ',') 'label,command,kind,folder,goal,team,quality'
  Check 'ASCII only' ($json -match '[^\x00-\x7F]') False
  if (Get-Command node -ErrorAction SilentlyContinue) {
    $jf = Join-Path $tmp 'steps.json'; Put $jf $json
    $n = & node -e "const j=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'));console.log(Array.isArray(j)+' '+j.length+' '+j.every(x=>['ok','todo','info','skip'].includes(x.state)))" $jf
    Check 'parses in node' $n 'true 7 true'
  } else { Write-Host '  SKIP node not found' -ForegroundColor Yellow }

  Write-Host "`nThe walk (AC3)" -ForegroundColor Cyan
  Reset-Home; Set-Stubs @()
  $before = Home-Hash
  $w = Run-Walk $bare @('', '', '', '', '', '', '')
  Check 'Enter goes through all seven' (Headers $w.log) '1,2,3,4,5,6,7'
  $order = @($w.log | Where-Object { $_ -match '\[\d/7\]|^ASK ' } | ForEach-Object { if ($_ -match '^ASK ') { 'q' } else { 's' } }) -join ''
  Check 'one step, then one question' $order ('sq' * 7)
  Check 'the end names what is left' ($w.text -match 'Still to do: Agents and tools, Your plans, This project, A first run') True
  Check 'walking changes nothing' (Home-Hash) $before
  $w = Run-Walk $bare @('s', 's', 'q')
  Check 's skips, q quits' "$(Headers $w.log) $($w.text -match 'Stopped')" '1,2,3 True'
  $w = Run-Walk $bare @('x', 'q')
  Check 'another answer is asked again' "$(Headers $w.log) $($w.text -match 'Please answer')" '1 True'
  $w = Run-Walk $bare @($null)
  Check 'nobody to ask: every step printed, nothing done' "$(Headers $w.log) $($w.text -match 'Nobody to ask')" '1,2,3,4,5,6,7 True'
  $w = Run-Walk $bare @('a', 'y', 'q')
  Check 'a on a doc opens it after y' (@($w.opened) -join '|') (Join-Path $eng 'docs\using-teams.md')
  $w = Run-Walk $bare @('a', 'n', 'q')
  Check 'a then n opens nothing' @($w.opened).Count 0
  $w = Run-Walk $bare @('', '', '', 'a', 'q')
  Check 'a command to copy is printed, not run; the step is not shown twice' "$(Headers $w.log) $($w.text -match 'Run this yourself') $(Test-Path (Join-Path $bare '.git'))" '1,2,3,4 True False'
  Set-AllUp
  $w = Run-Walk $done @('', '', '', '', 'a', 'q')
  Check 'a check action runs relay team show' ($w.text -match '(?i)tester') True
  Reset-Home; Set-Stubs @()
  $w = Run-Walk $bare @('', 'a', 'y', 'q')
  Check 'a on an install step opens its page after y' (@($w.opened) -join '|') 'https://herdr.dev/download/'
  $w = Run-Walk $done @('', '', '', 'a', 'q')
  Check 'a step with nothing to do says so' ($w.text -match 'Nothing to do on this step') True

  Write-Host "`nA settings change through relay config (AC3)" -ForegroundColor Cyan
  Set-AllUp; Put $defaultsFile "{`r`n  `"team`": `"coding`",`r`n  `"quality`": { `"default`": `"high`" }`r`n}`r`n"
  $hash = (Get-FileHash -LiteralPath $defaultsFile).Hash
  $toQuality = @('', '', '', '', '')
  $w = Run-Walk $done ($toQuality + @('a', 'max', 'q')) 'n'
  Check 'shows the diff' "$($w.text -match '(?m)^-.*high') $($w.text -match '(?m)^\+.*max')" 'True True'
  Check 'asks Apply' ($w.text -match 'ASK Apply\? y/n') True
  Check 'n changes nothing' (Get-FileHash -LiteralPath $defaultsFile).Hash $hash
  $w = Run-Walk $done ($toQuality + @('a', '', 'q')) 'y'
  Check 'no value: nothing asked, nothing changed' "$($w.text -match 'Apply') $((Get-FileHash -LiteralPath $defaultsFile).Hash -eq $hash)" 'False True'
  $w = Run-Walk $done ($toQuality + @('a', 'turbo', 'q')) 'y'
  Check 'a bad value is refused by relay config' (Get-FileHash -LiteralPath $defaultsFile).Hash $hash
  $w = Run-Walk $done ($toQuality + @('a', 'MAX', 'q')) 'y'
  Check 'y writes' (([IO.File]::ReadAllText($defaultsFile) | ConvertFrom-Json).quality.default) 'max'
  Check 'with a backup' (@(Get-ChildItem -LiteralPath (Join-Path $eng 'usage\config-backups') -File).Count -ge 1) True
  Check 'the step is checked and shown again' (Headers $w.log) '1,2,3,4,5,6,6'
  Set-AllUp; Remove-Item -LiteralPath $plansFile
  $w = Run-Walk $done @('', '', 'a', 'Max 5x', 'q') 'y'
  Check 'a plan set on a PC without subscriptions.json' (([IO.File]::ReadAllText($plansFile) | ConvertFrom-Json).claude.plan) 'Max 5x'

  Write-Host "`nThe sample project (AC4)" -ForegroundColor Cyan
  $sample = Join-Path $tmp 'projects\my sample'
  $m = New-GuideSample (Ctx $bare) $sample
  Check 'made with a goal file and a README' "$($m.created) $(@(Get-ChildItem -LiteralPath $sample | ForEach-Object { $_.Name } | Sort-Object) -join ',')" 'True GOAL.md,README.md'
  Check 'asking again reuses it' (New-GuideSample (Ctx $bare) $sample).created False
  $err = ''; try { New-GuideSample (Ctx $bare) $done | Out-Null } catch { $err = $_.Exception.Message }
  Check 'a folder with something else in it is refused' ($err -match 'is not empty') True
  Check 'and left alone' (Test-Path (Join-Path $done 'GOAL.md')) False
  Reset-Home; Set-Stubs $allTools
  $toSample = @('', '', '', '', '', '')
  $w1 = Join-Path $tmp 'projects\walk one'
  $w = Run-Walk $done ($toSample + @('a', $w1, 'n', 'q'))
  Check 'n: no folder, no start' "$(Test-Path $w1) $($null -eq $w.start)" 'False True'
  $w = Run-Walk $done ($toSample + @('a', $w1, 'y', 'n', 'q'))
  Check 'y then n: made, not started' "$(Test-Path (Join-Path $w1 'GOAL.md')) $($null -eq $w.start)" 'True True'
  Check 'prints the relay command' $w.text.Contains((Get-GuideStartCommand $w1)) True
  $w = Run-Walk $done ($toSample + @('a', $w1, 'y', '', 'q'))
  Check 'Enter at "Start it now?" does not start' ($null -eq $w.start) True
  $w = Run-Walk $done ($toSample + @('a', $w1, 'y', 'y'))
  Check 'a yes hands back the relay''s parameters' "$($w.start.Folder)|$($w.start.Team)|$($w.start.Quality)|$($w.start.MaxRounds)|$($w.start.Goal -eq $script:guideSampleGoal)" "$w1|coding|standard|1|True"
  $params = (Get-Command (Join-Path $eng 'ai-relay.ps1')).Parameters
  Check 'every one is a parameter of ai-relay.ps1' @($w.start.Keys | Where-Object { -not $params.ContainsKey($_) }).Count 0
  $w = Run-Walk $done ($toSample + @('a', 'trial', 'y', 'n', 'q'))
  Check 'a bare name goes under Projects' (Test-Path (Join-Path $fakeHome 'Projects\trial\GOAL.md')) True
  $noDrive = @('Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z' | Where-Object { -not (Test-Path "$($_):\") })[0]
  if ($noDrive) {
    $w = Run-Walk $done ($toSample + @('a', "$($noDrive):\nowhere", 'y', 'q'))
    Check 'a sample folder that cannot be made: not started, the walk goes on' "$($null -eq $w.start) $($w.text -match 'Start it now') $($w.text -match 'Stopped')" 'True False True'
  }

  Write-Host "`nbin\relay.cmd and the engine (AC4, AC5)" -ForegroundColor Cyan
  $script:teamDirsOverride = $null
  Set-AllUp
  $env:USERPROFILE = $fakeHome; $env:LOCALAPPDATA = $local
  $env:HOMEDRIVE = Split-Path $fakeHome -Qualifier; $env:HOMEPATH = Split-Path $fakeHome -NoQualifier
  $env:PATH = "$stubs;$env:SystemRoot\System32;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
  $cmd = Join-Path $eng 'bin\relay.cmd'
  function Run-Relay([string]$words) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "$env:SystemRoot\System32\cmd.exe"
    $psi.Arguments = "/s /c `"`"$cmd`" $words`""
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    $psi.WorkingDirectory = $done
    $p = [Diagnostics.Process]::Start($psi)
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(90000)) { $p.Kill(); return @{ code = -1; out = 'timed out'; err = '' } }
    return @{ code = $p.ExitCode; out = $out.Result.Trim(); err = $e.Result.Trim() }
  }
  $before = Home-Hash
  $r = Run-Relay "guide -Json -Folder `"$videoProj`""
  Check 'guide -Json: exit 0, one line of JSON' "$($r.code) $(@($r.out -split "`n").Count) $($r.out.StartsWith('['))" '0 1 True'
  $got = @($r.out | ConvertFrom-Json | ForEach-Object { $_ })
  Check 'seven steps, the folder''s team' "$($got.Count) $((Step-Of $got 'team').action.team) $((Step-Of $got 'agents').state)" '7 video ok'
  Check '-Json changes nothing' (Home-Hash) $before
  Reset-Home
  $before = Home-Hash
  $r = Run-Relay 'guide -Json'
  $got = @($r.out | ConvertFrom-Json | ForEach-Object { $_ })
  Check '-Json without -Folder takes the current folder' (Step-Of $got 'project').state 'ok'
  Check '-Json with a sample to do creates nothing' "$((Step-Of $got 'sample').state) $(Test-Path (Join-Path $fakeHome 'Projects\relay-sample')) $((Home-Hash) -eq $before)" 'todo False True'
  Put $defaultsFile '{ "team": '
  $r = Run-Relay 'guide -Json'
  Check 'a broken relay-defaults.json: still only JSON' "$($r.code) $($r.out.StartsWith('['))" '0 True'
  Set-AllUp
  $r = Run-Relay "guide -Folder `"$bare`""
  Check 'guide with nobody to ask prints the steps and ends' "$($r.code) $($r.out -match '\[7/7\]') $($r.out -match 'Nobody to ask')" '0 True True'
  foreach ($words in @('guide wrong', 'guide -Folder', 'guide -Folder -Json', 'guide -Json extra', 'guide -Goal x')) {
    $r = Run-Relay $words
    Check "'relay $words' prints the usage line" "$($r.code) $($r.out)" '1 Use: relay guide [-Folder X] [-Json]'
  }
  $r = Run-Relay "guide -Folder `"$tmp\no such folder`""
  Check 'a folder that is not there is said' "$($r.code) $($r.err -match 'Folder not found')" '1 True'
  $r = Run-Relay "guide -Folder `"$done\`" -Json"
  Check 'a folder ending in \ and -Json after it' "$($r.code) $($r.out.StartsWith('['))" '0 True'
  # Names cmd and PowerShell like to cut or glob, and one that is not ASCII.
  foreach ($name in @('a & b (1)', 'bang! ^ semi;comma,eq=', 'br [1]', ('caf' + [char]0x00E9 + ' ' + [char]0x09AC))) {
    $odd = Join-Path $tmp "projects\$name"
    foreach ($d in @('.git', '.ai')) { [void][IO.Directory]::CreateDirectory((Join-Path $odd $d)) }
    [IO.File]::WriteAllText((Join-Path $odd 'AGENTS.md'), '# x', $utf8)
    $r = Run-Relay "guide -Json -Folder `"$odd`""
    $p = $null
    try { $p = Step-Of @($r.out | ConvertFrom-Json | ForEach-Object { $_ }) 'project' } catch { }
    Check "folder '$($name -replace '[^\x20-\x7e]', '?')' arrives whole" "$($r.code) $($p.state) $(([string]$p.detail).StartsWith($odd))" '0 ok True'
  }
  $r = Run-Relay 'guide -Folder . -Json'
  $p = Step-Of @($r.out | ConvertFrom-Json | ForEach-Object { $_ }) 'project'
  Check 'a relative folder is made full' "$($p.state) $(([string]$p.detail).StartsWith($done))" 'ok True'
  Put (Join-Path $done '.ai\teams\broken\team.json') '{ nope'
  $r = Run-Relay 'guide -Json'
  Check 'a broken team pack in the project: still one line of JSON' "$($r.code) $(@($r.out -split "`n").Count) $($r.out.StartsWith('['))" '0 1 True'
  Remove-Item -LiteralPath (Join-Path $done '.ai\teams') -Recurse -Force
  # What the engine does with a start request: itself again, with those parameters. A stand-in guide asks for a
  # harmless one ('config get'), so no relay starts here.
  Put (Join-Path $eng 'relay-guide.ps1') 'function Invoke-GuideCommand($homeDir, $folder, [switch]$Json) { return @{ code = 0; start = @{ ConfigCmd = ''get''; ConfigArg = ''quality.default'' } } }'
  $r = Run-Relay 'guide'
  Check 'a start request runs ai-relay.ps1 with its parameters' "$($r.code) $($r.out -match '^quality\.default = high')" '0 True'
  Copy-Item (Join-Path $root 'relay-guide.ps1') (Join-Path $eng 'relay-guide.ps1') -Force
}
finally {
  $env:PATH = $oldPath; $env:USERPROFILE = $oldProfile; $env:LOCALAPPDATA = $oldLocal; $env:HOMEDRIVE = $oldDrive; $env:HOMEPATH = $oldHomePath
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
exit 0
