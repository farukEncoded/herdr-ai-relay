# relay-assistant.tests.ps1 - T-009: what RELAY-AGENT.md tells an agent to run must exist and work as written.
# Static checks on the guide, and its settings keys as dry runs (-Json) on a copy of the engine under a throwaway
# USERPROFILE. Starts no relay, opens no tab, writes no real settings file.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-assistant.tests.ps1
$ErrorActionPreference = 'Continue'
$repo = Split-Path -Parent $PSScriptRoot
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" }
  else { $script:fail++; Write-Host "  FAIL $name`n       got : $got`n       want: $want" -ForegroundColor Red }
}

$guide = [IO.File]::ReadAllText((Join-Path $repo 'RELAY-AGENT.md'), [Text.Encoding]::UTF8)
$scripts = [IO.File]::ReadAllText((Join-Path $repo 'docs\assistant-scripts.md'), [Text.Encoding]::UTF8)
$cmd = [IO.File]::ReadAllText((Join-Path $repo 'bin\relay.cmd'))
function Section([string]$from, [string]$to) {
  $i = $guide.IndexOf($from); $j = $guide.IndexOf($to)
  if ($i -lt 0 -or $j -le $i) { return '' }
  return $guide.Substring($i, $j - $i)
}

Write-Host 'The guide against the commands' -ForegroundColor Cyan
Check 'sections 0-7 are there, in order' (([regex]::Matches($guide, '(?m)^## (\d)\.') | ForEach-Object { $_.Groups[1].Value }) -join '') '01234567'
$verbs = @([regex]::Matches("$guide`n$scripts", '(?m)(?:^|`)relay ([a-z]+)\b') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
$unknown = @($verbs | Where-Object { $cmd -notmatch "(?m)^if /i `"%~1`"==`"$_`" " })
Check "every 'relay <word>' is one relay.cmd handles" ($unknown -join ',') ''
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'ai-relay.ps1'), [ref]$null, [ref]$null)
$params = @(foreach ($p in $ast.ParamBlock.Parameters) {
  $p.Name.VariablePath.UserPath
  foreach ($a in $p.Attributes) { if ($a.TypeName.Name -eq 'Alias') { $a.PositionalArguments | ForEach-Object { $_.Value } } }
})
$start = Section '## 2. Start a relay' '## 3. Status'
$used = @([regex]::Matches($start, '(?<=[\s`"])-([A-Z][A-Za-z]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
$missing = @($used | Where-Object { $_ -notin $params -and $_ -notin @('NoProfile', 'ExecutionPolicy', 'File') })
Check 'every parameter of the start flow exists in ai-relay.ps1' ($missing -join ',') ''
$docs = @([regex]::Matches($guide, 'docs/[a-z-]+\.md') | ForEach-Object { $_.Value } | Sort-Object -Unique)
Check 'every doc it points to exists' (@($docs | Where-Object { -not (Test-Path (Join-Path $repo $_)) }) -join ',') ''

$change = Section '## 4. Change things' '## 5. Teams'
Check 'settings: the dry run comes before -Yes' ([bool]($change.IndexOf('<value> -Json') -ge 0 -and $change.IndexOf('<value> -Json') -lt $change.IndexOf('<value> -Yes'))) True
# A set with only a warning (an unknown team name) has no errors: the agent must be told to show the warnings too.
Check "settings: the agent is told to show the dry run's warnings" ([bool]($change -match 'warnings')) True
# The table rows (T-009 review B1, B3), so the wording can't drift back.
function Row([string]$start) { $m = [regex]::Match($change, '(?m)^\| ' + [regex]::Escape($start) + ' \|.*$'); return $m.Value }
$projRow = Row 'A model for a role, one project'
Check 'project-model row: reads get default -Project first' ([bool]($projRow -match [regex]::Escape('relay config get default -Project'))) True
Check "project-model row: keyed on 'from: project profile'" ([bool]($projRow -match [regex]::Escape('`from: project profile`'))) True
Check 'project-model row: already mine = never set extends' ([bool]($projRow -match 'Already `mine`' -and $projRow -match 'never set `extends`')) True
Check 'project-model row: extends comes before default mine' ([bool]($projRow.IndexOf('profiles.mine.extends') -ge 0 -and $projRow.IndexOf('profiles.mine.extends') -lt $projRow.LastIndexOf('then the same two'))) True
$qRow = Row 'Quality from now on'
Check 'quality row: built-in teams use teams.<name>' ([bool]($qRow -match 'relay-defaults or built-in: `teams\.<name>\.quality\.default`')) True
Check 'quality row: user or project packs use team.<name>' ([bool]($qRow -match 'user or project pack: `team\.<name>\.quality\.default`')) True
$aRow = Row 'Another agent for a role of a team'
Check 'agent row: points to the steps below the table' ([bool]($aRow -match 'below the table')) True
# Fix round 2 (B4, B5): the steps under the table, in the order the review decided.
$aSteps = Section '**Another agent for a role of a team**' 'After a model or Quality change'
$p1 = $aSteps.IndexOf('profiles.mine.')
Check 'agent steps: this project first (profiles.mine.<role> -Project), before any copy' ([bool]($aSteps -match '(?m)^1\. Offer this first' -and $p1 -ge 0 -and $p1 -lt $aSteps.IndexOf('relay team new'))) True
Check 'agent steps: a relay-defaults team -> teams.<name>.roles[i].agent' ([bool]($aSteps -match 'relay-defaults: `teams\.<name>\.roles\[1\]\.agent')) True
$pm = $aSteps.IndexOf('relay config get team.<name>.models`')
Check "agent steps: a pack's whole 'models' is read first, then models.<role> (B4; '*' too)" ([bool]($pm -ge 0 -and $pm -lt $aSteps.IndexOf('team.<name>.models.cutter') -and $aSteps -match '`\*` too')) True
Check 'agent steps: built-in = copy, its CHARTER.md and GUIDE.md copied, validate (B5)' ([bool]($aSteps -match 'built-in' -and $aSteps -match 'relay team new <name> -From <name>' -and $aSteps -match 'CHARTER\.md and GUIDE\.md' -and $aSteps -match 'relay team validate <name>')) True
Check 'agent steps: no whole-list teams.<name>.roles -ValueFile route (B5)' ([bool]($aSteps -notmatch 'roles -ValueFile')) True
Check 'agent steps: end with relay explain -Team <name>' ([bool]($aSteps -match '(?m)^3\. Then `relay explain -Team <name>`')) True
$configDoc = [IO.File]::ReadAllText((Join-Path $repo 'docs\config.md'), [Text.Encoding]::UTF8)
Check 'docs/config.md: the whole list loses the pack models and charter' ([bool]($configDoc -match 'without the pack.s `models` and charter')) True
Check "start: tidying up is 'relay cleanup -Folder' (no long -Cleanup path)" ([bool]($start -match 'relay cleanup -Folder' -and $start -notmatch '-Cleanup')) True

Write-Host "`nThe table's keys, as dry runs" -ForegroundColor Cyan
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-assistant-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$home2 = Join-Path $tmp 'home'; $eng = Join-Path $home2 '.agents\protocol'; $proj = Join-Path $tmp 'proj'
$oldHome = $env:USERPROFILE
# (In the kit's payload there is no subscriptions.json: hash only what is there.)
$real = @('relay-defaults.json', 'subscriptions.json' | ForEach-Object { Join-Path $repo $_ } | Where-Object { Test-Path -LiteralPath $_ })
$before = @($real | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash }) -join ','
try {
  New-Item -ItemType Directory -Force $eng, (Join-Path $proj '.ai') | Out-Null
  Copy-Item (Join-Path $repo '*.ps1'), (Join-Path $repo '*.json') $eng
  foreach ($d in 'bin', 'teams', 'tools') { Copy-Item (Join-Path $repo $d) $eng -Recurse }
  $env:USERPROFILE = $home2
  # Under a made-up USERPROFILE a child PowerShell can write its module cache (Microsoft\...) into the current folder.
  Push-Location $tmp
  $relay = Join-Path $eng 'bin\relay.cmd'
  function Dry([string[]]$words) {
    $out = & $relay config set @words -Folder $proj -Json
    $code = $LASTEXITCODE
    try { $j = ($out -join "`n") | ConvertFrom-Json } catch { return "$code not JSON" }
    return "$code $(@($j.errors) -join '; ')".Trim()
  }
  $null = & $relay team new mine -From coding
  $null = & $relay config set team.mine.description 'A test team' -Yes   # section 5: the description TODO goes first
  foreach ($case in @(
      @('quality.default', 'max'), @('teams.coding.quality.default', 'max'), @('team.mine.quality.default', 'max'),
      @('quality.escalate', 'false'), @('team', 'mine'), @('selection.agentModels.claude.executor', 'opus'),
      @('profiles.mine.executor', 'claude:opus@high', '-Project'), @('deny.codex', 'true', '-Project'),
      @('teams.coding.roles[1].agent', 'codex'), @('team.mine.roles[1].agent', 'codex'),
      @('plans.claude.confirmed', '2020-01-01'), @('plans.claude.relayCapPercent', '11'),
      @('maxRounds', '9'), @('timeoutMin', '99'), @('overnight.until', '05:15'), @('overnight.maxCycles', '9'))) {
    Check "dry run: $($case[0])" (Dry $case) '2'
  }

  # B3: a built-in pack (here 'demo', a renamed copy of coding in the engine's teams folder, so the kit has one too).
  $demo = Join-Path $eng 'teams\demo'
  Copy-Item (Join-Path $eng 'teams\coding') $demo -Recurse
  $tj = Join-Path $demo 'team.json'
  [IO.File]::WriteAllText($tj, [IO.File]::ReadAllText($tj).Replace('"name": "coding"', '"name": "demo"'))
  Check "'relay team' lists the pack as built-in" ([bool](((& $relay team -Folder $proj) -join "`n") -match '(?m)^demo\s+built-in\s')) True
  Check 'built-in: teams.<name>.quality.default is accepted' (Dry @('teams.demo.quality.default', 'max')) '2'
  Check 'built-in: team.<name>.quality.default is refused (read only)' ([bool]((Dry @('team.demo.quality.default', 'max')) -match '^1 .*built-in pack')) True
  $null = & $relay team new demo -From demo
  Check "built-in: after 'team new <name> -From <name>' the copy is the user's" ([bool](((& $relay team -Folder $proj) -join "`n") -match '(?m)^demo\s+user\s')) True
  $null = & $relay config set team.demo.description 'A copy' -Yes
  Check "built-in: the copy's team.<name>.roles[1].agent is accepted" (Dry @('team.demo.roles[1].agent', 'codex')) '2'
  # B5 (b): the copy's CHARTER.md and GUIDE.md are TODO templates; the built-in's copied over them make it valid.
  $null = & $relay team validate demo -Folder $proj
  Check "built-in copy: 'team validate' fails on the TODO CHARTER.md / GUIDE.md" "$LASTEXITCODE" '1'
  Copy-Item (Join-Path $demo 'CHARTER.md'), (Join-Path $demo 'GUIDE.md') (Join-Path $home2 '.agents\teams\demo') -Force
  $null = & $relay team validate demo -Folder $proj
  Check "built-in copy: the built-in's CHARTER.md and GUIDE.md copied over them -> 'team validate' ok" "$LASTEXITCODE" '0'

  # Re-test B4: accepted is not enough. With a "models" entry for the role, only the models key changes who runs it.
  $agentOf = { ((@(& $relay explain -Team demo -Folder $proj) | Where-Object { "$_" -match '^\s*executor\s+->' }) -join '') -replace '^.*->\s*([a-z]+).*$', '$1' }
  $null = & $relay config set team.demo.models.executor 'claude:sonnet@high' -Yes
  $null = & $relay config set 'team.demo.roles[1].agent' codex -Yes
  Check "pack with models: roles[1].agent leaves the role's agent as the models say" (& $agentOf) 'claude'
  $null = & $relay config set team.demo.models.executor 'codex:sol@high' -Yes
  Check 'pack with models: team.<name>.models.<role> changes it' (& $agentOf) 'codex'
  # Fix round 2: models with only '*' -> 'get models.<role>' says not set, yet roles[i].agent still changes nothing.
  $null = & $relay team new star -From coding
  $null = & $relay config set team.star.description 'A star test' -Yes
  $null = & $relay config set 'team.star.models.*' 'claude:sonnet@high' -Yes
  Check "models '*' only: get team.<name>.models.<role> says (not set)" ([bool]((@(& $relay config get team.star.models.executor -Folder $proj) -join "`n") -match '\(not set\)')) True
  Check "models '*' only: get team.<name>.models says it is set" ([bool]((@(& $relay config get team.star.models -Folder $proj) -join "`n") -notmatch '\(not set\)')) True
  $starOf = { ((@(& $relay explain -Team star -Folder $proj) | Where-Object { "$_" -match '^\s*executor\s+->' }) -join '') -replace '^.*->\s*([a-z]+).*$', '$1' }
  $null = & $relay config set 'team.star.roles[1].agent' codex -Yes
  Check "models '*' only: roles[1].agent changes nothing" (& $starOf) 'claude'
  $null = & $relay config set team.star.models.executor codex -Yes
  Check "models '*' only: team.<name>.models.<role> changes it" (& $starOf) 'codex'

  # Re-test after fix round 2: the other two routes of agent step 2, by effect.
  $executorOf = { param($team) ((@(& $relay explain -Team $team -Folder $proj) | Where-Object { "$_" -match '^\s*executor\s+->' }) -join '') -replace '^.*->\s*([a-z]+).*$', '$1' }
  $null = & $relay config set 'team.mine.roles[1].agent' codex -Yes
  Check "pack without models: team.<name>.roles[1].agent changes the role's agent" (& $executorOf mine) 'codex'
  $vf = Join-Path $tmp 'roles.value'
  [IO.File]::WriteAllText($vf, '[{"role":"planner","kind":"plan","agent":"claude","effort":"high","once":true},{"role":"executor","kind":"build","agent":"claude","effort":"high"},{"role":"reviewer","kind":"judge","agent":"claude","effort":"high","judge":true}]')
  $null = & $relay config set teams.duo.roles -ValueFile $vf -Yes
  Check "'relay team' lists a relay-defaults team as relay-defaults" ([bool](((& $relay team -Folder $proj) -join "`n") -match '(?m)^duo\s+relay-defaults\s')) True
  $null = & $relay config set 'teams.duo.roles[1].agent' codex -Yes
  Check "relay-defaults team: teams.<name>.roles[1].agent changes the role's agent" (& $executorOf duo) 'codex'

  # B1: the 'from:' text the project-model row is keyed on.
  $fromOf = { (@(& $relay config get default -Project -Folder $proj) | Where-Object { $_ -match '^\s*from:' }) -join '' }
  Check "get default -Project, no project profile: not 'from: project profile'" ([bool]((& $fromOf) -notmatch 'project profile')) True
  [IO.File]::WriteAllText((Join-Path $proj '.ai\relay-profile.json'), '{ "default": "base", "profiles": { "base": { "planner": "claude:opus@xhigh" } } }')
  Check "get default -Project, a project profile: 'from: project profile'" ((& $fromOf).Trim()) 'from: project profile'
  Check 'project profile: profiles.mine.extends <its name> is accepted' (Dry @('profiles.mine.extends', 'base', '-Project')) '2'
  # Agent steps, step 1: the project-model row with the role's name beats the pack's models (demo: codex above).
  foreach ($w in @(@('profiles.mine.extends', 'base'), @('profiles.mine.executor', 'claude:sonnet@low'), @('default', 'mine'))) {
    $null = & $relay config set @w -Project -Folder $proj -Yes
  }
  Check "this project: profiles.mine.<role> -Project beats the pack's models" (& $agentOf) 'claude'
  Check 'this project: the base profile still applies (extends kept)' ([bool]((@(& $relay explain -Team demo -Folder $proj) -join "`n") -match '(?m)^\s*planner\s+->\s*claude:opus@xhigh')) True
}
finally {
  $env:USERPROFILE = $oldHome
  Pop-Location   # (before the temp folder goes; nothing to pop = nothing happens)
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Check 'the real settings files are as they were' (@($real | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash }) -join ',') $before

Write-Host ''
Write-Host "$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
