# Tests for 'relay config keys | get | validate' (T-038) and 'set | unset | diff | undo' (T-039), D-046, D-063:
# relay-config.ps1, relay-config-write.ps1, the engine's dispatch, bin\relay.cmd and bin\config-args.ps1. Run:  powershell -ExecutionPolicy Bypass -File tests\relay-config.tests.ps1
# No Pester needed. USERPROFILE points at a fake home that holds a COPY of the engine and of the settings files, so
# the user's own files are never written (their hashes are compared at the end).
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-config-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$fakeHome = Join-Path $tmp 'home'; $eng = Join-Path $fakeHome '.agents\protocol'; $proj = Join-Path $tmp 'my proj'
$userTeams = Join-Path $fakeHome '.agents\teams'
foreach ($d in @($eng, (Join-Path $eng 'bin'), (Join-Path $fakeHome 'AppData\Local'), (Join-Path $proj '.ai'), $userTeams)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Put([string]$path, [string]$text) {
  $d = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  [IO.File]::WriteAllText($path, $text, $utf8)
}

# The settings files that are really here (the user's own, or the kit's): never written, and the source of the copies.
$realDefaults = Join-Path $root 'relay-defaults.json'
$realPlans = Join-Path $root 'subscriptions.json'
if (-not (Test-Path $realPlans)) { $realPlans = Join-Path $root 'subscriptions.example.json' }
$realProfile = Join-Path $root '.ai\relay-profile.json'
$real = @(@($realDefaults, $realPlans, $realProfile) | Where-Object { Test-Path $_ })
$realBefore = @($real | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash }) -join ','

foreach ($f in @('ai-relay.ps1', 'relay-select.ps1', 'relay-teams.ps1', 'relay-queue.ps1', 'relay-report.ps1', 'relay-org.ps1', 'relay-config.ps1', 'relay-config-write.ps1', 'relay-runresume.ps1', 'relay-carryon.ps1', 'relay-stagetemp.ps1', 'relay-lanes.ps1', 'relay-machines.ps1', 'relay-remote.ps1', 'bin\config-args.ps1')) { Copy-Item (Join-Path $root $f) (Join-Path $eng $f) }
Copy-Item (Join-Path $root 'teams') (Join-Path $eng 'teams') -Recurse
$defaultsFile = Join-Path $eng 'relay-defaults.json'; $plansFile = Join-Path $eng 'subscriptions.json'
$profileFile = Join-Path $proj '.ai\relay-profile.json'
Copy-Item $realDefaults $defaultsFile; Copy-Item $realPlans $plansFile
$profileText = '{ "projectType": "api-backend", "complexity": "L", "risk": "medium", "default": "full-app", "budget": { "runCapUsd": 2.0 }, "why": "test", "deny": { "codex": true, "antigravity": "except assets" }, "fallback": ["claude:sonnet", "claude:opus"] }'
if (Test-Path $realProfile) { Copy-Item $realProfile (Join-Path $tmp 'real-profile.json') }
Put $profileFile $profileText
# A user pack: a copy of coding under another name, with its own Quality level.
$mine = Join-Path $userTeams 'mine'
Copy-Item (Join-Path $eng 'teams\coding') $mine -Recurse
$mineJson = Join-Path $mine 'team.json'
$mineText = [IO.File]::ReadAllText($mineJson) -replace '"name"\s*:\s*"coding"', '"name": "mine", "quality": { "default": "standard" }, "models": { "executor": "claude:sonnet@high" }'
Put $mineJson $mineText

. (Join-Path $eng 'relay-select.ps1')
. (Join-Path $eng 'relay-teams.ps1')
. (Join-Path $eng 'relay-config.ps1')
. (Join-Path $eng 'relay-config-write.ps1')
$script:teamDirsOverride = @{ user = $userTeams; 'built-in' = (Join-Path $eng 'teams') }
$ctx = New-ConfigContext $eng $proj
$oldHome = $env:USERPROFILE
# The engine's own team loading (ai-relay.ps1 Get-Team, then Set-RunTeam), to compare get with (fix round 1).
$engAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($fn in $engAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($fn.Name -in @('Default-Of', 'Get-Team', 'Set-RunTeam')) { . ([scriptblock]::Create($fn.Extent.Text)) }
}
# What a relay loads for a team from the fake home's relay-defaults.json and packs: its roles and its Quality level.
function Engine-Team([string]$name) {
  $script:defaults = [IO.File]::ReadAllText($defaultsFile) | ConvertFrom-Json
  $Folder = $proj   # Get-Team reads $Folder
  Set-RunTeam $name 3>$null
  return @{ roles = $script:teamRoles; level = (Resolve-QualityLevel '' '' $script:teamQuality (Default-Of 'quality' $null)).level }
}

function Settings-Hash {
  $files = @($defaultsFile, $plansFile, $profileFile) + @(Get-ChildItem -LiteralPath (Join-Path $eng 'teams'), $userTeams -Recurse -File | ForEach-Object { $_.FullName } | Sort-Object)
  return (@($files | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { "$_=$((Get-FileHash -LiteralPath $_).Hash)" }) -join "`n")
}
function Get-It([string]$key, [switch]$Project) { return (Get-ConfigValue $ctx $key -Project:$Project) }
function Shown($r) { return "$(Format-ConfigValue $r.value) | $($r.source)" }
# The profile's "runCapUsd": 2.0 as this PowerShell shows it: 5.1 reads a decimal ("2.0"), 7 a double ("2") (T-056).
$twoText = "$(('{ "v": 2.0 }' | ConvertFrom-Json).v)"
# Names in ordinal order: Sort-Object follows the culture, and 5.1 and 7 put "relay-config-write.ps1" on different sides.
function Sort-Ordinal([string[]]$names) { $a = [string[]]@($names); [Array]::Sort($a, [StringComparer]::Ordinal); return , $a }
function Error-Of([scriptblock]$do) { try { & $do | Out-Null; return '' } catch { return $_.Exception.Message } }
# Validate one file's text in place of the real copy; returns @{ errors; warnings }.
function Check-Text([string]$kind, [string]$text) {
  $p = Join-Path $tmp "fixture\$(@{ defaults = 'relay-defaults.json'; plans = 'subscriptions.json'; project = 'relay-profile.json' }[$kind])"
  Put $p $text
  return (Test-ConfigFileOf $ctx $kind $p)
}
function Errors-Of($r) { return (@($r.errors) -join "`n") }

try {
  $env:USERPROFILE = $fakeHome
  $before = Settings-Hash
  $d = [IO.File]::ReadAllText($defaultsFile) | ConvertFrom-Json

  Write-Host "`nThe catalog (AC1)" -ForegroundColor Cyan
  $cat = @(Get-ConfigCatalog)
  Check 'every entry has a file, key, type, help and source' @($cat | Where-Object { -not $_.file -or -not $_.key -or -not $_.type -or -not $_.help -or -not $_.src }).Count 0
  $dup = @($cat | Group-Object { "$($_.file)|$($_.key)" } | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
  Check 'no key twice' ($dup -join ' ') ''
  $named = @('team', 'teams', 'maxRounds', 'timeoutMin', 'effort', 'model', 'quality', 'quality.default', 'quality.escalate',
             'overnight.skipPermissions', 'overnight.until', 'overnight.maxCycles', 'overnight.stallMinutes', 'overnight.maxStageMinutes')
  Check 'the keys the task names have entries' (@($named | Where-Object { -not (Find-ConfigEntry 'defaults' ($_ -split '\.')) }) -join ' ') ''
  # Drift: every setting the engine and the tools ask for has an entry (or is a group of entries).
  $engine = @('ai-relay.ps1') + @(Get-ChildItem -LiteralPath $root -Filter 'relay-*.ps1' | Where-Object { $_.Name -ne 'relay-config.ps1' } | ForEach-Object { $_.Name })
  $files = @($engine | ForEach-Object { Join-Path $root $_ }) + @(Get-ChildItem -LiteralPath (Join-Path $root 'tools') -Filter '*.ps1' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'kit-sync.ps1' } | ForEach-Object { $_.FullName })
  $prefix = @{ 'Default-Of' = ''; 'Sel-Of' = 'selection.'; 'Ovn-Of' = 'overnight.'; 'Fb-Of' = 'fallback.'; 'Oc-Of' = 'opencode.'; 'Sel-Budget' = 'selection.budget.' }
  $asked = @{}
  foreach ($f in $files) {
    foreach ($m in [regex]::Matches([IO.File]::ReadAllText($f), "\b(Default-Of|Sel-Of|Ovn-Of|Fb-Of|Oc-Of|Sel-Budget)\s+'([A-Za-z][\w.]*)'")) { $asked[$prefix[$m.Groups[1].Value] + $m.Groups[2].Value] = $true }
  }
  $missing = @($asked.Keys | Sort-Object | Where-Object { $s = @($_ -split '\.'); -not (Find-ConfigEntry 'defaults' $s) -and -not @(Get-ConfigChildren 'defaults' $s).Count })
  Check 'every Default-Of / Sel-Of / Ovn-Of / Fb-Of / Oc-Of / Sel-Budget key is in the catalog' ($missing -join ' ') ''
  Check "... and the scan found the calls ($($asked.Count) keys)" ($asked.Count -ge 60) 'True'
  $pp = @{}
  foreach ($f in $engine) { foreach ($m in [regex]::Matches([IO.File]::ReadAllText((Join-Path $root $f)), '\$pp\.([a-z][A-Za-z]+)\b')) { $pp[$m.Groups[1].Value] = $true } }
  $missing = @($pp.Keys | Sort-Object | Where-Object { $_ -ne 'quality' -and -not (Find-ConfigEntry 'project' @($_)) -and -not @(Get-ConfigChildren 'project' @($_)).Count })
  Check "every project profile key the engine reads (`$pp.x: $($pp.Count)) is in the catalog" ($missing -join ' ') ''
  $top = @($d.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') } | ForEach-Object { $_.Name })
  Check 'every top-level key of relay-defaults.json is known' (@($top | Where-Object { -not (Find-ConfigEntry 'defaults' @($_)) -and -not @(Get-ConfigChildren 'defaults' @($_)).Count }) -join ' ') ''

  # Tester (T-038): the documented default is the one the engine falls back to, wherever the call spells it out.
  $wrongDef = @(); $compared = 0
  foreach ($f in $engine) {
    $code = [IO.File]::ReadAllText((Join-Path $root $f))
    foreach ($m in [regex]::Matches($code, "(?<![\w-])(Default-Of|Sel-Of|Ovn-Of|Fb-Of|Oc-Of|Sel-Budget) '([A-Za-z.]+)' (\`$true|\`$false|\d+(?:\.\d+)?|'[^'\r\n]*'|@\('[^)\r\n]*\))\)")) {
      $key = $prefix[$m.Groups[1].Value] + $m.Groups[2].Value
      $e = Find-ConfigEntry 'defaults' ($key -split '\.')
      $lit = $m.Groups[3].Value
      $code1 = if ($lit -eq '$true') { 'true' } elseif ($lit -eq '$false') { 'false' } elseif ($lit.StartsWith('@(')) { '[' + (($lit.Substring(2, $lit.Length - 3) -replace "'", '"') -replace '\s', '') + ']' } else { $lit.Trim("'") }
      $mine1 = Format-ConfigValue $e.default
      if ($lit -match '^\d') { $same = ([double]$code1 -eq [double]$e.default) } else { $same = ($mine1 -ceq $code1) }
      $compared++
      if (-not $same) { $wrongDef += "${key}: engine $code1, catalog $mine1" }
    }
  }
  Check 'the catalog''s defaults are the engine''s fallbacks' ($wrongDef -join '; ') ''
  Check "... and the comparison found the calls ($compared)" ($compared -ge 30) 'True'

  Write-Host "`nrelay config keys" -ForegroundColor Cyan
  $all = (Format-ConfigKeys '') -join "`n"
  Check 'grouped by the four files, in order' ([bool]($all -match '(?s)relay-defaults\.json  \(this computer\).*relay-profile\.json.*team\.json.*subscriptions\.json')) 'True'
  Check 'a line has the key, type and default' ([bool]($all -match '(?m)^  maxRounds   \[int\]   default: 3\r?$')) 'True'
  Check 'an enum shows its choices' ([bool]($all -match '(?m)^  quality\.default   \[standard \| high \| max\]   default: high\r?$')) 'True'
  Check 'team and plans keys carry their prefix' "$([bool]($all -match '(?m)^  team\.<team>\.version ')) $([bool]($all -match '(?m)^  plans\.<vendor>\.plan '))" 'True True'
  $some = (Format-ConfigKeys 'overnight.') -join "`n"
  Check 'a filter narrows the list' "$([bool]($some -match 'overnight\.until')) $([bool]($some -match 'maxRounds'))" 'True False'
  Check 'a filter with no hit says so' ((Format-ConfigKeys 'zzqq') -join '|') "No setting matches 'zzqq'."

  Write-Host "`nrelay config get: this computer (AC2)" -ForegroundColor Cyan
  $r = Get-It 'overnight.until'
  Check 'a key set in relay-defaults.json' (Shown $r) "$($d.overnight.until) | relay-defaults.json"
  Check '... names the file' $r.file $defaultsFile
  # The built-in defaults, on a file that sets none of these (the user's or the kit's may set any of them).
  $keep = [IO.File]::ReadAllText($defaultsFile)
  Put $defaultsFile '{ "team": "coding" }'
  Check 'an unset key: the built-in default' (Shown (Get-It 'closeDoneGraceSeconds')) '20 | built-in default'
  Check 'an unset list default' (Shown (Get-It 'endAgentsAfterDone')) '["opencode"] | built-in default'
  Check 'an unset Quality level comes from the built-in table' (Shown (Get-It 'quality.default')) 'high | built-in default'
  Check 'a Quality cell from the table' (Shown (Get-It 'quality.levels.max.build.chain')) 'up | built-in default'
  Check 'a cell that is simply unset' (Shown (Get-It 'quality.levels.max.judge.secondOpinionSpec')) '(not set) | built-in default'
  Check 'a capability from the table' (Shown (Get-It 'roleKinds.build.effortFloor')) 'high | built-in default'
  Put $defaultsFile $keep
  Check 'a list index' (Shown (Get-It 'teams.coding.roles[0].role')) 'planner | relay-defaults.json'
  Check 'a key whose own name holds a dot' (Shown (Get-It 'selection.profiles.content-site.tester.recheck')) "$($d.selection.profiles.'content-site'.'tester.recheck') | relay-defaults.json"
  $r = Get-It 'overnight'
  Check 'a group: every setting in it' "$($r.value.until)|$($r.value.maxCycles)|$($r.source)" "$($d.overnight.until)|$($d.overnight.maxCycles)|relay-defaults.json"
  Check 'a group the file does not have' (Shown (Get-It 'permissions')).Contains('skipProjects') 'True'
  Check 'a free map''s unset member is not an error' (Shown (Get-It 'selection.watchdog.stallMinutes.planner')) '(not set) | built-in default'
  Check 'a typo is an error' (Error-Of { Get-It 'overnight.untill' }) "No setting 'overnight.untill'. See: relay config keys overnight"
  Check 'a project key without -Project says what to add' ([bool]((Error-Of { Get-It 'deny' }) -match 'add -Project')) 'True'
  Check 'a bad key shape' ([bool]((Error-Of { Get-It 'a..b' }) -match 'Bad key')) 'True'

  Write-Host "`nget: a value the engine ignores or does not know" -ForegroundColor Cyan
  $keep = [IO.File]::ReadAllText($defaultsFile)
  Put $defaultsFile '{ "quality": { "default": "ultra", "levels": { "max": { "build": { "effortShift": 0 } } } }, "maxRounds": "three", "mystery": 1, "teams": { "coding": { "quality": { "default": "max" } }, "mine": { "quality": { "default": "max" } } } }'
  $r = Get-It 'quality.default'
  Check 'an ignored level: the default is effective, the file''s value is shown' "$(Shown $r) | $($r.hasRaw) $($r.raw)" 'high | built-in default | True ultra'
  $r = Get-It 'quality.levels.max.build'
  Check 'a partly overridden cell: merged, with the file''s part' "$($r.value.effortShift)|$($r.value.chain)|$($r.source)|$($r.raw.effortShift)" '0|up|relay-defaults.json|0'
  $r = Get-It 'maxRounds'
  Check 'a wrong type is noted on get' "$($r.value) $([bool]($r.notes -match 'whole number'))" 'three True'
  $r = Get-It 'mystery'
  Check 'a key only the file knows: shown, noted' "$($r.value) $($r.notes -join '|')" '1 not in the catalog'
  $r = Get-It 'team.mine.quality.default'
  Check 'a team quality map in relay-defaults wins over the pack''s; the pack''s is the raw value' "$(Shown $r) | $($r.raw)" 'max | relay-defaults.json | standard'
  Check 'teams.<name>.quality.default says the same' (Shown (Get-It 'teams.mine.quality.default')) 'max | relay-defaults.json'
  Check 'a quality-only teams entry keeps the pack''s roles' "$((Get-It 'teams.mine.roles').source) $((Get-It 'teams.coding.roles[0].role').source)" 'team pack team pack'
  Put $defaultsFile '{ broken'
  Check 'a broken relay-defaults.json: get says how to check it' ([bool]((Error-Of { Get-It 'team' }) -match 'relay config validate defaults')) 'True'
  Remove-Item $defaultsFile
  Check 'no relay-defaults.json at all: built-in defaults' (Shown (Get-It 'team')) 'coding | built-in default'
  Put $defaultsFile $keep

  Write-Host "`nget: -Project (AC2)" -ForegroundColor Cyan
  $r = Get-It 'default' -Project
  Check 'a project key' "$(Shown $r) | $($r.file)" "full-app | project profile | $profileFile"
  Check 'deny' (Shown (Get-It 'deny' -Project)) '{"codex":true,"antigravity":"except assets"} | project profile'
  Check 'one deny entry' (Shown (Get-It 'deny.antigravity' -Project)) 'except assets | project profile'
  Check 'a set budget cap' (Shown (Get-It 'budget.runCapUsd' -Project)) "$twoText | project profile"
  $r = Get-It 'budget.stageCapUsd' -Project
  Check 'an unset one falls back to selection.budget' "$($r.value) | $($r.source) | $($r.notes -join '')" "$($d.selection.budget.stageCapUsd) | relay-defaults.json | not set in the project: this is selection.budget.stageCapUsd"
  $r = Get-It 'budget' -Project
  Check 'the budget group has both caps' "$($r.value.runCapUsd)|$($r.value.stageCapUsd)|$($r.source)" "$twoText|$($d.selection.budget.stageCapUsd)|project profile"
  Check 'an unset key with nothing behind it' (Shown (Get-It 'deny.opencode' -Project)) '(not set) | built-in default'
  Check 'Quality is not a project setting' ([bool]((Error-Of { Get-It 'quality.default' -Project }) -match 'no Quality setting')) 'True'
  Check 'a machine key with -Project is an error' ([bool]((Error-Of { Get-It 'maxRounds' -Project }) -match "No project setting 'maxRounds'")) 'True'
  Remove-Item $profileFile
  $r = Get-It 'fallback' -Project
  Check 'no profile: fallback is fallback.agents' "$(Format-ConfigValue $r.value) | $($r.source)" "$(ConvertTo-Json -InputObject @($d.fallback.agents) -Compress) | relay-defaults.json"
  Put $profileFile $profileText

  Write-Host "`nget: team packs (AC2)" -ForegroundColor Cyan
  $r = Get-It 'team.mine.version'
  Check 'a user pack key' "$($r.source) | $($r.file) | $($r.readOnly)" "team pack | $mineJson | False"
  Check 'the pack''s own level' (Shown (Get-It 'team.mine.quality.default')) 'standard | team pack'
  Check 'a role in a pack' (Shown (Get-It 'team.mine.roles[1].role')) 'executor | team pack'
  $r = Get-It 'team.coding.version'
  Check 'a built-in pack is read only and says so' "$($r.readOnly) $([bool]($r.notes -match 'built-in pack: read only'))" 'True True'
  $r = Get-It 'team.coding.roles'
  Check 'relay-defaults roles win over the pack''s, and it says so' "$($r.source) $($r.hasRaw) $([bool]($r.notes -match 'teams\.coding'))" 'relay-defaults.json True True'
  Check 'an unknown team' ([bool]((Error-Of { Get-It 'team.nobody.version' }) -match "No team pack 'nobody'")) 'True'
  Check 'a past the end role index' ([bool]((Error-Of { Get-It 'team.mine.roles[9]' }) -match 'No setting')) 'True'
  $projPack = Join-Path $proj '.ai\teams\mine'
  New-Item -ItemType Directory -Path (Split-Path $projPack -Parent) -Force | Out-Null
  Copy-Item $mine $projPack -Recurse
  Check 'a project''s pack comes before yours' (Get-It 'team.mine.version').file (Join-Path $projPack 'team.json')
  Remove-Item (Join-Path $proj '.ai\teams') -Recurse -Force

  Write-Host "`nget: what a relay loads, compared with the engine's own Get-Team / Set-RunTeam (fix round 1)" -ForegroundColor Cyan
  $keep = [IO.File]::ReadAllText($defaultsFile)
  $twoRoles = '[ { "role": "executor", "agent": "codex" }, { "role": "reviewer", "agent": "claude", "judge": true } ]'
  # B1: a pack's quality counts only when the relay takes the pack's roles.
  Put $defaultsFile "{ `"teams`": { `"mine`": $twoRoles } }"
  $e = Engine-Team 'mine'
  $r = Get-It 'teams.mine.quality.default'
  Check "B1: relay-defaults has the roles: the pack's level does not count (engine: $($e.level))" (Shown $r) "$($e.level) | built-in default"
  Check "B1: ... the pack's value is the raw one, with a note" "$($r.raw) $([bool]($r.notes -match 'not used'))" 'standard True'
  $r = Get-It 'team.mine.quality.default'
  Check 'B1: team.mine.quality.default says the same' "$(Shown $r) | $($r.raw) $([bool]($r.notes -match 'quality either'))" "$($e.level) | built-in default | standard True"
  $r = Get-It 'teams.mine'
  Check 'B1: the whole team: the engine''s roles, no pack quality, a note' "$(@($r.value.roles | ForEach-Object { $_.role }) -join ',') $($r.value.Contains('quality')) $([bool]($r.notes -match 'not used'))" "$(@($e.roles | ForEach-Object { $_.role }) -join ',') False True"
  Check 'B1: the team''s quality table has the engine''s level' (Get-It 'teams.mine.quality').value.default $e.level
  Put $defaultsFile '{ "team": "coding" }'
  $e = Engine-Team 'mine'
  Check "B1: a used pack's level still counts (engine: $($e.level))" (Shown (Get-It 'teams.mine.quality.default')) "$($e.level) | team pack"
  Check '... and is in the whole team' (Get-It 'teams.mine').value.quality.default $e.level
  # B1, the object form: own roles with an own level, and an own level alone (the pack stays used).
  Put $defaultsFile "{ `"teams`": { `"mine`": { `"roles`": $twoRoles, `"quality`": { `"default`": `"max`" } } } }"
  $e = Engine-Team 'mine'
  $r = Get-It 'teams.mine.quality.default'
  Check "B1: own roles and own level: yours, the pack's stays raw (engine: $($e.level))" "$(Shown $r) | $($r.raw)" "$($e.level) | relay-defaults.json | standard"
  Check 'B1: ... the pack''s level is named as not used' ([bool]($r.notes -match 'not used')) 'True'
  Put $defaultsFile '{ "teams": { "mine": { "quality": { "default": "max" } } } }'
  $e = Engine-Team 'mine'
  Check "B1: an own level alone wins over the used pack's (engine: $($e.level))" (Shown (Get-It 'teams.mine.quality.default')) "$($e.level) | relay-defaults.json"
  # R1: the relay neither uses nor checks a pack that relay-defaults.json shadows.
  Put $defaultsFile "{ `"teams`": { `"mine`": $twoRoles } }"
  Put $mineJson '{ nope'
  $e = Engine-Team 'mine'
  $r = Get-It 'teams.mine.roles[0].agent'
  Check 'R1: a broken pack the relay does not use: get answers as the engine, with a note' "$(Shown $r) $([bool]($r.notes -match "can't be read"))" "$($e.roles[0].agent) | relay-defaults.json True"
  Check 'R1: ... its level too' (Shown (Get-It 'teams.mine.quality.default')) "$($e.level) | built-in default"
  Put $defaultsFile '{ "team": "coding" }'
  Check 'R1: a broken pack the relay uses: the engine and get both stop' "$([bool](Error-Of { Engine-Team 'mine' })) $([bool](Error-Of { Get-It 'teams.mine.roles' }))" 'True True'
  Put $mineJson ($mineText -replace '"agent"\s*:\s*"claude"', '"agent": "gemini"')
  Check 'R1: a pack the relay would refuse: get answers, and says so' "$([bool](Error-Of { Engine-Team 'mine' })) $([bool]((Get-It 'teams.mine.roles').notes -match 'a relay refuses this team'))" 'True True'
  Put $mineJson $mineText
  # B2: the old top-level roles map sets the coding team's agents (Set-RunTeam), wherever its roles come from.
  $codingPack = [IO.File]::ReadAllText((Join-Path $eng 'teams\coding\team.json')) | ConvertFrom-Json
  $ix = [array]::IndexOf(@($codingPack.roles | ForEach-Object { ([string]$_.role).ToLower() }), 'executor')
  $packAgent = [string]$codingPack.roles[$ix].agent
  $other = @('codex', 'claude', 'antigravity') | Where-Object { $_ -ne $packAgent } | Select-Object -First 1
  Put $defaultsFile "{ `"roles`": { `"Executor`": `"$other`" } }"
  $e = Engine-Team 'coding'
  $agents = { param($list) @($list | ForEach-Object { "$(([string]$_.role).ToLower())=$($_.agent)" }) -join ',' }
  $r = Get-It "teams.coding.roles[$ix].agent"
  Check "B2: the map sets the executor's agent, as in the engine ($($e.roles[$ix].agent), not $packAgent)" (Shown $r) "$($e.roles[$ix].agent) | relay-defaults.json"
  Check 'B2: ... and says so' ([bool]($r.notes -match "old roles map .*roles\.executor.*not $packAgent")) 'True'
  Check 'B2: every role''s agent is the engine''s' (& $agents (Get-It 'teams.coding.roles').value) (& $agents $e.roles)
  Check 'B2: the whole team too' (& $agents (Get-It 'teams.coding').value.roles) (& $agents $e.roles)
  Check 'B2: a role the map does not name keeps the pack as its source' (Get-It 'teams.coding.roles[0].agent').source 'team pack'
  $r = Get-It "team.coding.roles[$ix].agent"
  Check 'B2: the pack file keeps its value, with a note' "$($r.value) $([bool]($r.notes -match "a relay runs executor with $other"))" "$packAgent True"
  Put $defaultsFile "{ `"roles`": { `"executor`": `"antigravity`" }, `"teams`": { `"coding`": $twoRoles, `"mine`": $twoRoles } }"   # the list says codex
  $e = Engine-Team 'coding'
  Check 'B2: the map also overlays relay-defaults.json''s own coding roles' (& $agents (Get-It 'teams.coding.roles').value) (& $agents $e.roles)
  $e = Engine-Team 'mine'
  Check 'B2: another team is not touched' "$(& $agents (Get-It 'teams.mine.roles').value) $(@((Get-It 'teams.mine.roles').notes | Where-Object { $_ -match 'roles map' }).Count)" "$(& $agents $e.roles) 0"
  # N1: the engine adds the packs' profiles even without a selection block.
  Put $defaultsFile '{ "team": "coding" }'
  $engineProfiles = Add-PackProfiles $null $proj 3>$null
  Check "N1: no selection block: a pack's profile is known, as in the engine" "$(@((Check-Text 'project' '{ "default": "mine" }').warnings).Count) $([bool]$engineProfiles.profiles.mine)" '0 True'
  Put $defaultsFile $keep

  Write-Host "`nget -Project: what the engine skips counts as unset (N2)" -ForegroundColor Cyan
  $engText = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  Check 'the engine still skips an empty default and an empty fallback list (Get-SelLayers, Pick-Agent)' "$($engText.Contains("`$pp.PSObject.Properties['default'] -and `$pp.default")) $($engText.Contains("`$pp.PSObject.Properties['fallback'] -and @(`$pp.fallback).Count"))" 'True True'
  Put $profileFile '{ "default": "", "fallback": [], "budget": null }'
  $r = Get-It 'default' -Project
  Check 'N2: an empty default is selection.profile' "$(Shown $r) $([bool]($r.notes -match 'empty in the project'))" "$(Shown (Get-It 'selection.profile')) True"
  $r = Get-It 'fallback' -Project
  Check 'N2: an empty fallback list is fallback.agents' "$(Shown $r) $([bool]($r.notes -match 'this is fallback\.agents'))" "$(Shown (Get-It 'fallback.agents')) True"
  $r = Get-It 'budget' -Project
  $mb = Get-It 'selection.budget'
  Check 'N2: a null budget: the machine''s caps, its source, and why' "$($r.value.runCapUsd)|$($r.value.stageCapUsd)|$($r.source)|$([bool]($r.notes -match 'not a group'))" "$($mb.value.runCapUsd)|$($mb.value.stageCapUsd)|$($mb.source)|True"
  Put $profileFile '{ "fallback": null, "default": "nowhere" }'
  $r = Get-It 'fallback' -Project
  Check 'N2: a null fallback is a project list with no agent: said' "$(Shown $r) $([bool]($r.notes -match 'no stage is taken over'))" '(not set) | project profile True'
  Check 'N2: a non-empty default stays the project''s' (Shown (Get-It 'default' -Project)) 'nowhere | project profile'
  Put $profileFile '{ "fallback": "" }'
  $r = Get-It 'fallback' -Project
  Check 'N2: an empty-string fallback is a project list too (Pick-Agent counts it): said' "$($r.source) $([bool]($r.notes -match 'no stage is taken over'))" 'project profile True'
  Put $profileFile $profileText

  Write-Host "`nget: plans (AC2)" -ForegroundColor Cyan
  $sub = [IO.File]::ReadAllText($plansFile) | ConvertFrom-Json
  $r = Get-It 'plans.claude.plan'
  Check 'a plans key' "$(Shown $r) | $($r.file)" "$($sub.claude.plan) | subscriptions.json | $plansFile"
  Check 'models left out' (Shown (Get-It 'plans.codex.models')) '(not set) | built-in default'
  Check 'a list of models' (Shown (Get-It 'plans.antigravity.models')) "$(ConvertTo-Json -InputObject @($sub.antigravity.models) -Compress) | subscriptions.json"
  Check 'a whole vendor' (Get-It 'plans.codex').value.plan $sub.codex.plan
  Check 'every plan' (Get-It 'plans').source 'subscriptions.json'
  Check 'an unknown vendor' ([bool]((Error-Of { Get-It 'plans.gemini.plan' }) -match "No vendor 'gemini'")) 'True'
  Check 'plans with -Project is an error' ([bool]((Error-Of { Get-It 'plans.claude' -Project }) -match 'leave -Project out')) 'True'
  $keep = [IO.File]::ReadAllText($plansFile)
  Put $plansFile '{ "claude": { "plan": "Pro" } }'
  $r = Get-It 'plans.claude.relayCapPercent'
  Check 'Claude''s unset share is the relay''s reserve' "$($r.value) | $($r.source)" "$($d.fallback.claudeReservePercent) | relay-defaults.json"
  Remove-Item $plansFile
  Check 'no subscriptions.json' (Shown (Get-It 'plans.claude.plan')) '(not set) | built-in default'
  Put $plansFile $keep

  Write-Host "`n-Json (AC2)" -ForegroundColor Cyan
  $j = (ConvertTo-ConfigResultJson (Get-It 'overnight.until')) | ConvertFrom-Json
  Check 'key, value, source, file' (@($j.PSObject.Properties | ForEach-Object { $_.Name }) -join ',') 'key,value,source,file'
  $j = (ConvertTo-ConfigResultJson (Get-It 'endAgentsAfterDone'))
  Check 'a one-item list stays a list' ([bool]($j -match '"value":\["opencode"\]')) 'True'
  $keep = [IO.File]::ReadAllText($defaultsFile)
  Put $defaultsFile '{ "teams": { "coding": { "quality": { "default": "max" } } } }'
  $j = (ConvertTo-ConfigResultJson (Get-It 'team.coding.quality.default')) | ConvertFrom-Json
  Check 'notes and readOnly appear when there is something to say; raw only when it differs' "$($j.value) $(@($j.notes).Count -ge 1) $($j.readOnly) $([bool]$j.PSObject.Properties['raw'])" 'max True True False'
  $j = (ConvertTo-ConfigResultJson (Get-It 'team.mine.quality.default')) | ConvertFrom-Json
  Check 'a user pack''s own value: no notes about read only, no raw' "$($j.value) $([bool]$j.PSObject.Properties['readOnly']) $([bool]$j.PSObject.Properties['raw'])" 'standard False False'
  Put $defaultsFile $keep

  Write-Host "`nvalidate: the real files pass (AC3)" -ForegroundColor Cyan
  $r = Test-ConfigFileOf $ctx 'defaults'
  Check 'relay-defaults.json: no errors, no unknown keys' "$(Errors-Of $r)|$(@($r.warnings) -join ';')" '|'
  $r = Test-ConfigFileOf $ctx 'plans'
  Check 'subscriptions.json: no errors' (Errors-Of $r) ''
  if (Test-Path (Join-Path $tmp 'real-profile.json')) {
    $r = Test-ConfigFileOf $ctx 'project' (Join-Path $tmp 'real-profile.json')
    Check 'this repo''s relay-profile.json: no errors' (Errors-Of $r) ''
  }
  $r = Test-ConfigFileOf $ctx 'project'
  Check 'the fixture profile: no errors, no warnings' "$(Errors-Of $r)|$(@($r.warnings) -join ';')" '|'
  $v = Invoke-ConfigValidate $ctx 'all'
  Check 'validate all: no errors' "$($v.errors) $(@($v.lines | Where-Object { $_.level -eq 'error' } | ForEach-Object { $_.text }) -join ';')" '0 '
  Check '... it checked the three files and the packs' (@($v.lines | Where-Object { $_.text -match '(relay-defaults|subscriptions|relay-profile|mine\\team)\.json: ok' }).Count) 4
  Check 'old forms stay valid' (Errors-Of (Check-Text 'defaults' '{ "roles": { "executor": "codex" }, "teams": { "coding": { "quality": { "default": "max" } } }, "selectionLabels": { "coding": true }, "closeDoneTabs": "run", "overnight": { "until": "done" }, "reports": false, "effort": "none", "model": "tester=astra" }')) ''
  $r = Check-Text 'defaults' '{ "maxRounds": "3", "reports": "off", "closeRelayTab": false, "closeDoneTabs": false, "quality": { "default": "High", "colour": 1 }, "selection": { "budget": { "runCapUsd": "2.5" } }, "permissions": { "skipProjects": "all" } }'
  Check 'what the relay reads anyway is no error' (Errors-Of $r) ''
  Check '... it is a warning where it looks odd' ((@($r.warnings | ForEach-Object { ($_ -split ':')[1] }) | Sort-Object) -join ',') 'maxRounds,quality.colour,quality.default,selection.budget.runCapUsd'

  Write-Host "`nvalidate: broken files (AC3)" -ForegroundColor Cyan
  $r = Check-Text 'defaults' '{ "team": "coding", '
  Check 'bad JSON' ([bool]((Errors-Of $r) -match '^relay-defaults\.json:\(file\): not valid JSON')) 'True'
  Check 'an empty file' ([bool]((Errors-Of (Check-Text 'defaults' '')) -match '^relay-defaults\.json:\(file\): ')) 'True'
  $bad = @{
    'maxRounds'                          = '{ "maxRounds": "three" }'
    'overnight'                          = '{ "overnight": 5 }'
    'overnight.until'                    = '{ "overnight": { "until": "soon" } }'
    'overnight.skipPermissions'          = '{ "overnight": { "skipPermissions": "yes" } }'
    'fallback.allOut'                    = '{ "fallback": { "allOut": "panic" } }'
    'fallback.agents'                    = '{ "fallback": { "agents": ["gemini"] } }'
    'effort'                             = '{ "effort": "planner=huge" }'
    'quality.default'                    = '{ "quality": { "default": "ultra" } }'
    'quality.levels.ultra'               = '{ "quality": { "levels": { "ultra": {} } } }'
    'quality.escalate'                   = '{ "quality": { "escalate": "no" } }'
    'teams.coding.quality.default'       = '{ "teams": { "coding": { "quality": { "default": "best" } } } }'
    'teams.coding.roles[0].agent'        = '{ "teams": { "coding": [ { "role": "executor", "agent": "gpt" }, { "role": "reviewer", "judge": true } ] } }'
    'teams.coding.roles'                 = '{ "teams": { "coding": [ { "role": "reviewer", "judge": true } ] } }'
    'roles.executor'                     = '{ "roles": { "executor": "gpt" } }'
    'selection.profiles.x.executor'      = '{ "selection": { "profiles": { "x": { "executor": "nobody@high" } } } }'
    'selection.kinds.ui.tester'          = '{ "selection": { "kinds": { "ui": { "use": "any words here", "tester": "claude:sonnet@huge" } } } }'
    'selection.budget.runCapUsd'         = '{ "selection": { "budget": { "runCapUsd": -1 } } }'
    'selection.refiner.use'              = '{ "selection": { "refiner": { "use": "nobody" } } }'
  }
  foreach ($k in @($bad.Keys | Sort-Object)) {
    $r = Check-Text 'defaults' $bad[$k]
    Check "error at ${k}" ([bool](@($r.errors | Where-Object { $_.StartsWith("relay-defaults.json:${k}:") }).Count)) 'True'
  }
  $r = Check-Text 'defaults' '{ "quality": { "default": "ultra" } }'
  Check 'one problem is reported once' @($r.errors).Count 1
  $r = Check-Text 'defaults' '{ "mystery": 1, "overnight": { "untill": "07:00" }, "_help": "x", "teams": { "coding": { "quality": {}, "colour": 1 } } }'
  Check 'unknown keys are warnings, not errors' "$(@($r.errors).Count)|$((@($r.warnings) | Sort-Object) -join ';')" '0|relay-defaults.json:mystery: not in the catalog;relay-defaults.json:overnight.untill: not in the catalog;relay-defaults.json:teams.coding.colour: not in the catalog'
  Check 'a team that is not there is a warning' (@((Check-Text 'defaults' '{ "team": "nobody" }').warnings) -join ';') "relay-defaults.json:team: no team 'nobody' here (relay team list)"

  $r = Check-Text 'plans' '{ "claude": { "plan": "Pro", "models": ["sonet"], "relayCapPercent": "lots" }, "codex": [1], "antigravity": { "groups": ["a"], "relayCapPercent": 140, "windows": ["month"] }, "gemini": {} }'
  $e = Errors-Of $r
  Check 'plans: an unknown model' ([bool]($e -match "(?m)^subscriptions\.json:plans\.claude\.models: unknown model 'sonet'")) 'True'
  Check 'plans: a wrong type' ([bool]($e -match '(?m)^subscriptions\.json:plans\.claude\.relayCapPercent: use a number')) 'True'
  Check 'plans: a vendor that is not an object' ([bool]($e -match '(?m)^subscriptions\.json:plans\.codex: must be an object')) 'True'
  Check 'plans: groups and the percent range' "$([bool]($e -match 'plans\.antigravity\.groups: must be an object')) $([bool]($e -match 'plans\.antigravity\.relayCapPercent: use 0 to 100'))" 'True True'
  Check 'plans: unknown vendor and window are warnings' "$([bool](@($r.warnings) -match 'plans\.gemini: unknown vendor')) $([bool](@($r.warnings) -match "unknown window 'month'"))" 'True True'
  Check 'plans: bad JSON' ([bool]((Errors-Of (Check-Text 'plans' 'nope')) -match '^subscriptions\.json:\(file\):')) 'True'

  $r = Check-Text 'project' '{ "complexity": "XL", "risk": "big", "deny": { "gemini": true, "codex": 5 }, "fallback": ["nobody"], "budget": { "runCapUsd": "two" }, "profiles": { "p": { "executor": "claude@huge" } }, "default": "nowhere", "quality": { "default": "max" } }'
  $e = Errors-Of $r
  foreach ($k in @('complexity', 'risk', 'deny.gemini', 'deny.codex', 'fallback[0]', 'budget.runCapUsd', 'profiles.p.executor')) {
    Check "project: error at $k" ([bool]($e.Contains("relay-profile.json:${k}:"))) 'True'
  }
  Check 'project: an unknown profile and a quality block are warnings' "$([bool](@($r.warnings) -match "default: no profile 'nowhere'")) $([bool](@($r.warnings) -match 'relay-profile\.json:quality: not in the catalog'))" 'True True'
  Check 'project: the list forms of deny are fine' "$(Errors-Of (Check-Text 'project' '{ "deny": ["codex"] }'))$(Errors-Of (Check-Text 'project' '{ "deny": "codex" }'))$(Errors-Of (Check-Text 'project' '{ "deny": { "codex": { "except": ["assets"] } } }'))" ''
  Check 'project: a pack''s profile counts as known' (@((Check-Text 'project' '{ "default": "team:mine" }').warnings).Count) 0

  # Tester (T-038): a group or a section of the wrong shape is reported, never a crash ("could not be checked").
  $odd = @('{ "teams": [] }', '{ "teams": "coding" }', '{ "teams": { "coding": null } }', '{ "teams": { "coding": [ 5 ] } }', '{ "overnight": null }',
           '{ "fallback": "x" }', '{ "selection": "x" }', '{ "selection": { "profiles": [] } }', '{ "selection": { "catalog": "x" } }', '{ "quality": "max" }',
           '{ "roleKinds": "x" }', '{ "team": 5 }', '{ "maxRounds": 2.5 }', '{ "strengths": "x" }', '[1]')
  $quiet = @($odd | Where-Object { $e = Errors-Of (Check-Text 'defaults' $_); -not $e -or $e -match 'could not be checked' })
  Check 'odd shapes: each is a file:key error' ($quiet -join '  ') ''

  Write-Host "`nvalidate: packs and targets" -ForegroundColor Cyan
  Put $mineJson ($mineText -replace '"effort"\s*:\s*"high"', '"effort": "huge"')
  $v = Invoke-ConfigValidate $ctx 'mine'
  Check 'a bad pack: errors in file:key: message form' ([bool](@($v.lines | Where-Object { $_.text -match '^ERROR mine/team\.json:roles\[0\]\.effort: ' }).Count)) 'True'
  Check '... and validate all fails too' ((Invoke-ConfigValidate $ctx 'all').errors -gt 0) 'True'
  Put $mineJson '{ nope'
  Check 'a pack with bad JSON' ([bool](@((Invoke-ConfigValidate $ctx 'team:mine').lines | Where-Object { $_.text -match '^ERROR mine/team\.json:JSON: ' }).Count)) 'True'
  Put $mineJson $mineText
  Check 'targets: aliases, a path, a pack folder' (@('defaults', 'subscriptions.json', 'profile', $mine, $mineJson, $profileFile | ForEach-Object { @(Get-ConfigTargets $ctx $_)[0].kind }) -join ',') 'defaults,plans,project,pack,pack,project'
  Check 'targets: -Project alone is the project profile' (@(Get-ConfigTargets $ctx '' -Project | ForEach-Object { $_.kind }) -join ',') 'project'
  Check 'an unknown target' ([bool]((Error-Of { Get-ConfigTargets $ctx 'whatever' }) -match 'Nothing to check')) 'True'
  Remove-Item $profileFile
  $v = Invoke-ConfigValidate $ctx 'profile'
  Check 'a named file that is not there is not an error' "$($v.errors) $([bool]($v.lines[0].text -match 'not there'))" '0 True'
  Put $profileFile $profileText

  Write-Host "`nbin\relay.cmd reaches the engine with the right words (AC5)" -ForegroundColor Cyan
  $stub = Join-Path $fakeHome '.agents\protocol\ai-relay.ps1'
  $engineText = [IO.File]::ReadAllBytes($stub)
  $argsFile = Join-Path $tmp 'argv.txt'
  Put $stub "[IO.File]::WriteAllText('$($argsFile.Replace("'", "''"))', (@(`$args) -join '|'))`r`nexit 0`r`n"
  $cmd = Join-Path $root 'bin\relay.cmd'
  function Relay-Cmd([string[]]$words) {
    Remove-Item $argsFile -ErrorAction SilentlyContinue
    $out = (& $cmd @words) -join "`n"; $code = $LASTEXITCODE
    $argv = if (Test-Path $argsFile) { [IO.File]::ReadAllText($argsFile) } else { '' }
    return @{ code = $code; out = $out.Trim(); argv = $argv }
  }
  $forms = @(
    @(@('config', 'keys'), '-ConfigCmd|keys'),
    @(@('config', 'keys', 'overnight'), '-ConfigCmd|keys|-ConfigArg|overnight'),
    @(@('config', 'get', 'teams.coding.roles[0].agent'), '-ConfigCmd|get|-ConfigArg|teams.coding.roles[0].agent'),
    @(@('config', 'get', 'deny', '-Project', '-Json'), '-ConfigCmd|get|-ConfigArg|deny|-Project|-Json'),
    @(@('config', 'get', 'default', '-Project', '-Folder', $proj), "-ConfigCmd|get|-ConfigArg|default|-Project|-Folder|$proj"),
    @(@('config', 'validate'), '-ConfigCmd|validate'),
    @(@('config', 'validate', 'all', '-Project'), '-ConfigCmd|validate|-ConfigArg|all|-Project'),
    @(@('config', 'validate', '-Folder', "$proj\"), "-ConfigCmd|validate|-Folder|$proj\."),
    @(@('config', 'validate', 'C:\a folder\subscriptions.json'), '-ConfigCmd|validate|-ConfigArg|C:\a folder\subscriptions.json')
  )
  foreach ($f in $forms) {
    $r = Relay-Cmd $f[0]
    Check "relay $($f[0] -join ' ')" "$($r.code) $($r.argv)" "0 $($f[1])"
  }
  $usage = "Use: relay config keys [filter]   or   get KEY [-Project] [-Folder X] [-Json]   or   validate [file|all] [-Project] [-Folder X]`n     or   set KEY VALUE   or   unset KEY   or   diff [file]   or   undo [file]   (docs\config.md)"
  $wrong = @(
    @('config'), @('config', 'shwo'), @('config', 'get'),
    @('config', 'get', '-Project'), @('config', 'get', 'a', 'b'), @('config', 'get', 'a', '-Goal', 'x'),
    @('config', 'keys', '-Project'), @('config', 'keys', '-Json'), @('config', 'validate', '-Json'),
    @('config', 'validate', '-Folder'), @('config', '-Folder', $proj)
  )
  foreach ($w in $wrong) {
    $r = Relay-Cmd $w
    Check "relay $($w -join ' '): the usage line, exit 1, the engine not started" "$($r.code) $($r.out -eq $usage) [$($r.argv)]" '1 True []'
  }

  Write-Host "`nEnd to end: relay.cmd and the engine under the fake home" -ForegroundColor Cyan
  [IO.File]::WriteAllBytes($stub, $engineText)
  function Relay-Run([string[]]$words) {
    Push-Location $proj
    try { $out = (& $cmd @words 2>$null) -join "`n"; $code = $LASTEXITCODE } finally { Pop-Location }
    return @{ code = $code; out = $out.Trim() }
  }
  $r = Relay-Run @('config', 'get', 'overnight.until', '-Json')
  $j = $r.out | ConvertFrom-Json
  Check 'get -Json prints the object and nothing else' "$($r.code) $($j.key) $($j.value) $($j.source) $($j.file)" "0 overnight.until $($d.overnight.until) relay-defaults.json $defaultsFile"
  $r = Relay-Run @('config', 'get', 'default', '-Project')
  Check 'get -Project reads the current folder''s profile' "$($r.code) $([bool]($r.out -match '(?m)^default = full-app\r?$')) $($r.out.Contains('from: project profile'))" '0 True True'
  $r = Relay-Run @('config', 'get', 'team.mine.quality.default')
  Check 'get a user pack (~\.agents\teams)' "$($r.code) $([bool]($r.out -match '(?m)^team\.mine\.quality\.default = standard\r?$'))" '0 True'
  $r = Relay-Run @('config', 'get', 'nothing.here')
  Check 'an unknown key: exit 1' "$($r.code) $([bool]($r.out -match "No setting 'nothing\.here'"))" '1 True'
  $r = Relay-Run @('config', 'keys', 'maxRounds')
  Check 'keys' "$($r.code) $($r.out.Contains('maxRounds   [int]'))" '0 True'
  $r = Relay-Run @('config', 'validate')
  Check 'validate: exit 0 on good files' "$($r.code) $([bool]($r.out -match 'ERROR'))" '0 False'
  $keep = [IO.File]::ReadAllText($defaultsFile)
  # Values the relay itself could not even start with: validate still reports them.
  Put $defaultsFile '{ "maxRounds": "three", "teams": { "coding": [ { "role": "x y" } ] } }'
  $r = Relay-Run @('config', 'validate', 'defaults')
  Check 'validate: exit 1, naming file and key' "$($r.code) $($r.out.Contains('ERROR relay-defaults.json:maxRounds: ')) $($r.out.Contains('ERROR relay-defaults.json:teams.coding.roles[0].role: '))" '1 True True'
  Put $defaultsFile '{ nope'
  $r = Relay-Run @('config', 'validate')
  Check 'validate: broken JSON is one clear error, no stack trace' "$($r.code) $($r.out.Contains('ERROR relay-defaults.json:(file): not valid JSON')) $([bool]($r.out -match 'At .*ps1:\d'))" '1 True False'
  Put $defaultsFile $keep

  Write-Host "`nNothing was written (AC4)" -ForegroundColor Cyan
  Check 'every settings file in the fake home is as it was' (Settings-Hash) $before
  Check 'no backup folder or other new file beside them' ((Sort-Ordinal @(Get-ChildItem -LiteralPath $eng -Force | ForEach-Object { $_.Name })) -join ',') 'ai-relay.ps1,bin,relay-carryon.ps1,relay-config-write.ps1,relay-config.ps1,relay-defaults.json,relay-lanes.ps1,relay-machines.ps1,relay-org.ps1,relay-queue.ps1,relay-remote.ps1,relay-report.ps1,relay-runresume.ps1,relay-select.ps1,relay-stagetemp.ps1,relay-teams.ps1,subscriptions.json,teams'
  Check 'the project folder holds only its profile' (@(Get-ChildItem -LiteralPath $proj -Recurse -Force -File | ForEach-Object { $_.Name }) -join ',') 'relay-profile.json'
  Check 'the real settings files were never written' (@($real | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash }) -join ',') $realBefore
  $src = [IO.File]::ReadAllText((Join-Path $root 'relay-config.ps1'))
  Check 'relay-config.ps1 has no call that writes a file' ([bool]($src -match 'WriteAll|Set-Content|Out-File|Add-Content|New-Item|Copy-Item|Move-Item|Remove-Item')) 'False'
  Check 'the engine loads it and dispatches before it reads the settings' ([bool]([IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1')) -match "(?s)relay-config\.ps1'\).*?if \(\`$ConfigCmd\).*?Get-BadQualityLevels")) 'True'

  # ================= T-039: set, unset, diff, undo =================
  # Everything below writes, and only inside the fake home and the temp project.
  $backupDir = Join-Path $eng 'usage\config-backups'; $logFile = Join-Path $eng 'usage\config-log.jsonl'
  function Real-Usage {
    $log = Join-Path $root 'usage\config-log.jsonl'
    return "$(@(Get-ChildItem -LiteralPath (Join-Path $root 'usage\config-backups') -ErrorAction SilentlyContinue).Count),$(if (Test-Path $log) { (Get-Item $log).Length } else { -1 })"
  }
  $realUsageBefore = Real-Usage
  Copy-Item $realDefaults $defaultsFile -Force; Copy-Item $realPlans $plansFile -Force; Put $profileFile $profileText
  Put $mineJson $mineText

  # One command, in process. $script:answer is what the person says ($null = nobody can be asked).
  $script:answer = $null; $script:asked = 0; $script:whileAsked = $null
  $script:configAsk = {
    param($q)
    $script:asked++
    Write-Host "<<asked: $q>>"
    if ($script:whileAsked) { & $script:whileAsked }
    return $script:answer
  }
  function Config([string]$verb, [string]$arg = '', $value = $null, [switch]$Project, [switch]$Yes) {
    $p = @{ Cmd = $verb; Arg = $arg; Folder = $proj; HomeDir = $eng; Project = $Project; Yes = $Yes }
    if ($null -ne $value) { $p.Value = [string]$value; $p.HasValue = $true }
    $script:asked = 0
    $all = @(Invoke-ConfigCommand @p 6>&1)
    return @{ code = @($all | Where-Object { $_ -is [int] })[-1]; text = (@($all | Where-Object { $_ -isnot [int] } | ForEach-Object { "$_" }) -join "`n") }
  }
  function Bytes([string]$p) { return [Convert]::ToBase64String([IO.File]::ReadAllBytes($p)) }
  function Text([string]$p) { return [IO.File]::ReadAllText($p) }
  function Json([string]$p) { return ([IO.File]::ReadAllText($p) | ConvertFrom-Json) }
  function Backups([string]$tag) { return @(Get-ConfigBackups $ctx $tag) }
  function Log-Lines { if (Test-Path $logFile) { return @([IO.File]::ReadAllLines($logFile)) }; return @() }
  function Has-Bom([string]$p) { $b = [IO.File]::ReadAllBytes($p); return ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) }
  function Bare-LF([string]$t) { return [regex]::Matches($t, "(?<!`r)`n").Count }
  function Reset-State { Remove-Item (Join-Path $eng 'usage') -Recurse -Force -ErrorAction SilentlyContinue }
  # The text with one regex replacement made once: what a set must give, worked out without the code under test.
  function Once([string]$text, [string]$pattern, [string]$with) {
    $re = [regex]$pattern
    if (-not $re.IsMatch($text)) { throw "fixture: no match for $pattern" }
    return $re.Replace($text, $with, 1)
  }
  $original = Text $defaultsFile
  $originalBytes = Bytes $defaultsFile
  $o = Json $defaultsFile

  Write-Host "`nset: only the target's text changes (AC1)" -ForegroundColor Cyan
  Reset-State
  $r = Config set maxRounds 7 -Yes
  Check 'set a number: exit 0' $r.code 0
  Check '... the whole file is the old one with just that number changed' ((Text $defaultsFile) -ceq (Once $original '("maxRounds": )\d+' '${1}7')) 'True'
  Check '... no BOM, no bare LF added' "$(Has-Bom $defaultsFile) $((Bare-LF (Text $defaultsFile)) -eq (Bare-LF $original))" 'False True'
  Check '... and validate passes' (Errors-Of (Test-ConfigFileOf $ctx 'defaults')) ''
  $keep = Text $defaultsFile
  $r = Config set overnight.until '08:30' -Yes
  Check 'a nested text: only it changes' ((Text $defaultsFile) -ceq (Once $keep '("until": )"[^"]*"' '${1}"08:30"')) 'True'
  $keep = Text $defaultsFile
  $wasAgent = [string]$o.teams.coding[1].agent
  $newAgent = @('codex', 'claude', 'antigravity') | Where-Object { $_ -ne $wasAgent } | Select-Object -First 1
  $r = Config set 'teams.coding.roles[1].agent' $newAgent -Yes
  Check 'a role in the old list form of teams.coding: only its agent changes' "$($r.code) $((Text $defaultsFile) -ceq (Once $keep '("role": "executor", "agent": )"[^"]*"' ('${1}"' + $newAgent + '"')))" '0 True'
  $e = Engine-Team 'coding'
  Check '... and the engine runs the executor with it' $e.roles[1].agent $newAgent
  $keep = Text $defaultsFile
  $r = Config set 'fallback.agents' '["claude", "codex"]' -Yes
  Check 'a list from JSON: only its line changes' ((Text $defaultsFile) -ceq (Once $keep '("agents": )\["codex"[^\]]*\]' '${1}["claude", "codex"]')) 'True'
  $keep = Text $defaultsFile
  $r = Config set 'selection.profiles.content-site.tester.recheck' 'claude:haiku@medium' -Yes
  Check 'a key whose own name holds a dot is replaced, not nested' ((Text $defaultsFile) -ceq (Once $keep '("tester\.recheck": )"[^"]*"' '${1}"claude:haiku@medium"')) 'True'
  $keep = Text $defaultsFile
  $r = Config set 'selection.profiles.simple-site.tester.recheck' 'claude:haiku@low' -Yes
  $p2 = (Json $defaultsFile).selection.profiles.'simple-site'
  Check '... and a new one is added as one name' "$($p2.'tester.recheck') $($p2.tester -is [string])" 'claude:haiku@low True'
  $r = Config unset 'selection.profiles.simple-site.tester.recheck' -Yes
  Check '... unset takes that name only' ((Text $defaultsFile) -ceq $keep) 'True'
  $r = Config set 'fallback.basicModels[0]' haiku -Yes
  Check 'one entry of a list, by index' "$($r.code) $(@((Json $defaultsFile).fallback.basicModels)[0])" '0 haiku'
  $keep = Text $defaultsFile
  $r = Config set overnight '{ "skipPermissions": false, "until": "done" }' -Yes
  $new = Text $defaultsFile
  $now = (Json $defaultsFile).overnight
  Check 'a whole group replaced: its _help stays' "$($now._help -ceq $o.overnight._help) $($now.until) $($now.skipPermissions)" 'True done False'
  Check '... everything before and after the group is byte for byte' "$($new.Substring(0, $new.IndexOf('"overnight"')) -ceq $keep.Substring(0, $keep.IndexOf('"overnight"'))) $($new.Substring($new.IndexOf('"fallback": {')) -ceq $keep.Substring($keep.IndexOf('"fallback": {')))" 'True True'
  # Characters 5.1's ConvertTo-Json would escape, non-ASCII ones and odd spacing stay as they are.
  $odd = "{`r`n  `"_help`": `"a < b > c & d's $([char]0x09AC)$([char]0x00E9)`",`r`n`t`"maxRounds`":   2,`r`n  `"timeoutMin`": 60`r`n}`r`n"
  Put $defaultsFile $odd
  $r = Config set timeoutMin 90 -Yes
  Check 'odd spacing, tabs, <>&'' and non-ASCII are untouched' "$($r.code) $((Text $defaultsFile) -ceq $odd.Replace('"timeoutMin": 60', '"timeoutMin": 90'))" '0 True'
  Put $defaultsFile "{`n  `"maxRounds`": 2`n}`n"
  $r = Config set quality.default max -Yes
  Check 'an LF file stays LF' ((Text $defaultsFile) -ceq "{`n  `"maxRounds`": 2,`n  `"quality`": { `"default`": `"max`" }`n}`n") 'True'
  [IO.File]::WriteAllText($defaultsFile, '{ "maxRounds": 2 }', (New-Object System.Text.UTF8Encoding($true)))
  $withBom = Bytes $defaultsFile
  $r = Config set maxRounds 4 -Yes
  Check 'a BOM is not written back' "$(Has-Bom $defaultsFile) $(Text $defaultsFile)" 'False { "maxRounds": 4 }'
  $r = Config undo -Yes
  Check '... and undo restores the file as it was, BOM and all' ((Bytes $defaultsFile) -ceq $withBom) 'True'

  Write-Host "`nunset" -ForegroundColor Cyan
  # Its own small file: the real relay-defaults.json may already hold a quality member (the kit's does), and then
  # 'unset quality' would take that one away too.
  $unsetBase = "{`n  `"maxRounds`": 2,`n  `"codexApproveForMe`": true,`n  `"timeoutMin`": 120`n}`n"
  Put $defaultsFile $unsetBase; $unsetBytes = Bytes $defaultsFile
  $r = Config set quality.escalate false -Yes
  $r = Config unset quality -Yes
  Check 'unset takes the last member and its comma away: the file as before' "$($r.code) $((Bytes $defaultsFile) -ceq $unsetBytes)" '0 True'
  $r = Config unset codexApproveForMe -Yes
  Check 'unset in the middle: only that line goes' ((Text $defaultsFile) -ceq (Once $unsetBase '"codexApproveForMe": (true|false),\r?\n  ' '')) 'True'
  $r = Config unset codexApproveForMe -Yes
  Check 'unset of what is not set: nothing to remove, exit 0' "$($r.code) $([bool]($r.text -match 'nothing to remove'))" '0 True'
  Put $defaultsFile '{ "overnight": { "until": "done" } }'
  $r = Config unset overnight.until -Yes
  Check 'unset the only member leaves an empty group' (Text $defaultsFile) '{ "overnight": {} }'
  $r = Config set overnight.maxCycles 2 -Yes
  Check '... which set fills again' (Text $defaultsFile) '{ "overnight": { "maxCycles": 2 } }'

  Write-Host "`nset: what breaks validation writes nothing (AC2)" -ForegroundColor Cyan
  Put $defaultsFile $original; Put $plansFile (Text $realPlans); Reset-State
  $plansBytes = Bytes $plansFile
  $cases = @(
    @('maxRounds', 'three', 'whole number'), @('maxRounds', '-1', '0 or more'), @('overnight.until', 'soon', 'use a time'),
    @('quality.default', 'ultra', "'ultra'"), @('quality.escalate', 'maybe', 'true or false'),
    @('teams.coding.roles[1].agent', 'gemini', "unknown agent 'gemini'"), @('teams.coding.roles', '[{"role":"reviewer","judge":true}]', 'no build role'),
    @('teams.coding.roles[1].colour', 'red', 'no field'), @('teams.coding.quality.escalate', 'false', 'would be ignored'),
    @('quality.levels.max.build.chian', 'up', 'unknown setting'), @('quality.levels.ultra', '{}', 'ultra'),
    @('selection.profiles.x', '{"executor":"nobody@high"}', 'nobody'), @('fallback.agents', 'claude', 'takes JSON'),
    @('fallback.agents', '["gemini"]', "unknown agent 'gemini'"), @('overnight', '5', 'takes JSON'),
    @('overnight.untill', '08:00', 'No setting'), @('mystery', '1', 'No setting'), @('overnight._help', 'x', 'help texts'),
    @('deny', '["codex"]', 'add -Project'), @('teams.mine.roles[0].agent', 'codex', 'no roles of its own'),
    @('teams.coding.roles[9].agent', 'codex', 'no list entry'), @('overnight.until.hour', '8', 'No setting'),
    @('plans.gemini.plan', 'x', 'No vendor'), @('plans.claude.models', '["sonet"]', "unknown model 'sonet'"),
    @('plans.claude.relayCapPercent', '140', '0 to 100'), @('effort.executor', 'high', 'No setting'),
    @('plans.claude.colour', 'red', 'not in the catalog'), @('teams.coding.colour', 'red', 'roles and quality')
  )
  $bad = @()
  foreach ($c in $cases) {
    $r = Config set $c[0] $c[1] -Yes
    if ($r.code -ne 1 -or -not ($r.text -match [regex]::Escape($c[2])) -or $script:asked) { $bad += "$($c[0]) -> $($r.code): $($r.text)" }
  }
  Check "$($cases.Count) bad sets: exit 1, each says why, nobody is asked" ($bad -join ' ## ') ''
  Check '... the files are byte for byte as before' "$((Bytes $defaultsFile) -ceq $originalBytes) $((Bytes $plansFile) -ceq $plansBytes)" 'True True'
  Check '... no backup, no log line' "$(@(Get-ChildItem $backupDir -ErrorAction SilentlyContinue).Count) $(@(Log-Lines).Count)" '0 0'
  Put $defaultsFile '{ broken'
  $r = Config set maxRounds 2 -Yes
  Check 'a file that is not JSON is not touched' "$($r.code) $(Text $defaultsFile) $([bool]($r.text -match "can't be changed"))" '1 { broken True'
  Put $defaultsFile '{ "maxRounds": "x", "timeoutMin": 60 }'
  $r = Config set timeoutMin 90 -Yes
  Check 'an error already in the file is said to be one' "$($r.code) $([bool]($r.text -match 'in the file before this change'))" '1 True'
  $r = Config set maxRounds 2 -Yes
  Check '... and the broken value itself can be set right' "$($r.code) $(Text $defaultsFile)" '0 { "maxRounds": 2, "timeoutMin": 60 }'

  Write-Host "`nThe question (AC3)" -ForegroundColor Cyan
  Put $defaultsFile $original; Reset-State
  $script:answer = 'n'
  $r = Config set maxRounds 9
  Check 'n: nothing written, exit 2' "$($r.code) $($script:asked) $((Bytes $defaultsFile) -ceq $originalBytes) $(@(Log-Lines).Count)" '2 1 True 0'
  Check '... the diff is printed before the question' ([bool]($r.text -match '(?s)\n-  "maxRounds": \d+,?\n\+  "maxRounds": 9,?\n.*<<asked: Apply\? y/n>>')) 'True'
  $script:answer = ''
  Check 'just Enter is a no' "$((Config set maxRounds 9).code) $((Bytes $defaultsFile) -ceq $originalBytes)" '2 True'
  $script:answer = $null
  $r = Config set maxRounds 9
  Check 'nobody to ask: a dry run, exit 2, diff shown' "$($r.code) $((Bytes $defaultsFile) -ceq $originalBytes) $([bool]($r.text -match 'dry run')) $([bool]($r.text -match '\+  "maxRounds": 9'))" '2 True True True'
  Check '... and no backup folder' (Test-Path $backupDir) 'False'
  $script:answer = 'y'
  $r = Config set maxRounds 9
  Check 'y: written' "$($r.code) $((Json $defaultsFile).maxRounds)" '0 9'
  $script:answer = 'n'
  $r = Config set maxRounds 8 -Yes
  Check '-Yes does not ask' "$($r.code) $($script:asked) $((Json $defaultsFile).maxRounds)" '0 0 8'

  Write-Host "`nThe permission warning (D-036)" -ForegroundColor Cyan
  Put $defaultsFile '{ "permissions": { "skipProjects": [] }, "overnight": { "skipPermissions": false, "until": "done" }, "maxRounds": 2 }'
  $script:answer = 'n'
  $warned = { param($r) [bool]($r.text -match '(?s)WITHOUT permission checks.*<<asked') }
  Check 'permissions.skipProjects, overnight.skipPermissions: warned before the question' "$(& $warned (Config set permissions.skipProjects '["all"]')) $(& $warned (Config set overnight.skipPermissions true))" 'True True'
  Check '... unsetting them, or the whole overnight group, too' "$(& $warned (Config unset overnight.skipPermissions)) $(& $warned (Config unset overnight))" 'True True'
  Check '... other settings are not warned' "$(& $warned (Config set overnight.until 08:00)) $(& $warned (Config set maxRounds 3))" 'False False'

  Write-Host "`nThe file changes between the diff and the write" -ForegroundColor Cyan
  Put $defaultsFile $original; Reset-State
  $script:otherEdit = Once $original '("timeoutMin": )\d+' '${1}33'
  $script:answer = 'y'; $script:whileAsked = { Put $defaultsFile $script:otherEdit }
  $r = Config set maxRounds 9
  $script:whileAsked = $null
  Check 'refused with a message, the other edit kept, no backup' "$($r.code) $([bool]($r.text -match 'changed while you were looking')) $((Text $defaultsFile) -ceq $script:otherEdit) $(@(Backups 'relay-defaults').Count)" '1 True True 0'

  Write-Host "`nBackups and the log (AC4)" -ForegroundColor Cyan
  Put $defaultsFile $original; Reset-State
  $r = Config set maxRounds 5 -Yes
  $b = @(Backups 'relay-defaults')
  Check 'one write, one backup holding the old bytes' "$($b.Count) $((Bytes $b[0].path) -ceq $originalBytes) $((Split-Path $b[0].path -Leaf) -match '^relay-defaults-\d{8}-\d{6}\.json$')" '1 True True'
  $lines = @(Log-Lines)
  $j = $lines[0] | ConvertFrom-Json
  Check 'one log line: time, file, key, old, new, backup' "$($lines.Count) $([bool]([datetime]$j.time)) $($j.file -eq $defaultsFile) $($j.key) $($j.old) $($j.new) $($j.backup -eq $b[0].path)" "1 True True maxRounds $($o.maxRounds) 5 True"
  Check '... and the output names the backup and the way back' ([bool]($r.text.Contains($b[0].path) -and $r.text -match 'relay config undo')) 'True'
  # 60 older ones, and another file's backup beside them.
  $older = @(1..60 | ForEach-Object { $n = 'relay-defaults-20200101-{0:d6}.json' -f $_; Put (Join-Path $backupDir $n) "$_"; $n })
  Put (Join-Path $backupDir 'subscriptions-20190101-000000.json') 'keep'
  $r = Config set maxRounds 6 -Yes
  $names = @(Backups 'relay-defaults' | ForEach-Object { Split-Path $_.path -Leaf })
  Check 'pruned to 50 per file' $names.Count 50
  Check '... oldest first: the 12 oldest of the 62 are gone' "$($names[0]) $($names -contains $older[11])" "$($older[12]) False"
  Check '... another file''s backups are left alone' (Test-Path (Join-Path $backupDir 'subscriptions-20190101-000000.json')) 'True'
  $r = Config set maxRounds 7 -Yes; $r = Config set maxRounds 8 -Yes
  $b = @(Backups 'relay-defaults')
  Check 'quick writes keep their order: the newest backup is the one before last' (Json $b[-1].path).maxRounds 7

  Write-Host "`ndiff and undo (AC5)" -ForegroundColor Cyan
  Put $defaultsFile $original; Reset-State
  $r = Config diff
  Check 'no backup yet: said, exit 0' "$($r.code) $([bool]($r.text -match 'No backup of relay-defaults.json yet'))" '0 True'
  $r = Config undo -Yes
  Check '... and nothing to undo' "$($r.code) $((Bytes $defaultsFile) -ceq $originalBytes)" '0 True'
  $r = Config set maxRounds 5 -Yes
  $after = Bytes $defaultsFile
  $r = Config diff
  Check 'diff shows the last change, old then new' "$($r.code) $([bool]($r.text -match '(?m)^-  "maxRounds": \d+,?\n\+  "maxRounds": 5')) $($script:asked)" '0 True 0'
  Check '... and writes nothing' "$((Bytes $defaultsFile) -ceq $after) $(@(Backups 'relay-defaults').Count)" 'True 1'
  $script:answer = 'n'
  $r = Config undo
  Check 'undo asks: n writes nothing' "$($r.code) $($script:asked) $((Bytes $defaultsFile) -ceq $after)" '2 1 True'
  $r = Config undo -Yes
  Check 'undo: byte for byte as before the set' "$($r.code) $((Bytes $defaultsFile) -ceq $originalBytes)" '0 True'
  $r = Config undo -Yes
  Check 'undo again: re-applied' "$($r.code) $((Bytes $defaultsFile) -ceq $after)" '0 True'
  Check '... each write backed up and logged' "$(@(Backups 'relay-defaults').Count) $(@(Log-Lines).Count) $((@(Log-Lines)[-1] | ConvertFrom-Json).action)" '3 3 undo'
  $r = Config diff defaults
  Put $defaultsFile '{ broken'
  $r = Config undo -Yes
  Check 'undo puts back a file that was broken by hand' "$($r.code) $(Errors-Of (Test-ConfigFileOf $ctx 'defaults'))" '0 '
  $r = Config undo -Yes
  Check '... and undo again gives the hand-broken text back, with a warning' "$($r.code) $(Text $defaultsFile) $([bool]($r.text -match 'warn  the restored file has an error'))" '0 { broken True'
  $r = Config undo -Yes
  Put $defaultsFile $original; Reset-State
  $r = Config set maxRounds 5 -Yes; $r = Config undo -Yes; $r = Config undo -Yes
  Check 'diff by name' "$($r.code) $([bool]($r.text -match '\+  "maxRounds": 5'))" '0 True'
  Check 'an unknown name or a path is refused' "$((Config diff nothing).code) $((Config undo 'C:\x\relay-defaults.json' -Yes).code)" '1 1'
  Remove-Item $profileFile; Reset-State
  $r = Config set default 'full-app' -Project -Yes
  Check 'a profile that was not there is made' "$($r.code) $((Json $profileFile).default)" '0 full-app'
  $r = Config undo -Project -Yes
  Check '... undo removes it again' "$($r.code) $(Test-Path $profileFile)" '0 False'
  $r = Config undo profile -Yes
  Check '... and undo once more brings it back' "$($r.code) $((Json $profileFile).default)" '0 full-app'

  Write-Host "`nProject, packs, plans (AC6)" -ForegroundColor Cyan
  Put $profileFile $profileText; Put $defaultsFile $original; Reset-State
  $r = Config set budget.runCapUsd 1.25 -Project -Yes
  Check '-Project writes the project''s profile' "$($r.code) $((Text $profileFile) -ceq $profileText.Replace('"runCapUsd": 2.0', '"runCapUsd": 1.25'))" '0 True'
  Check '... and not relay-defaults.json' ((Text $defaultsFile) -ceq $original) 'True'
  $r = Config set deny.opencode true -Project -Yes
  Check 'a new member of an inline group' "$((Json $profileFile).deny.opencode) $([bool]((Text $profileFile) -match '"except assets", "opencode": true \}'))" 'True True'
  $r = Config set deny.gemini true -Project -Yes
  Check 'the profile is validated' "$($r.code) $([bool]($r.text -match "unknown agent 'gemini'"))" '1 True'
  Put $profileFile '{ "budget": null }'
  $r = Config set budget.stageCapUsd 1 -Project -Yes
  Check 'a null group becomes a group' "$($r.code) $(Text $profileFile)" '0 { "budget": { "stageCapUsd": 1 } }'
  $r = Config set profiles.small.tester.recheck 'claude:haiku@low' -Project -Yes
  Check 'a project profile''s dotted role name' (Json $profileFile).profiles.small.'tester.recheck' 'claude:haiku@low'
  Put $profileFile $profileText
  $codingJson = Join-Path $eng 'teams\coding\team.json'
  $codingBytes = Bytes $codingJson
  $r = Config set team.coding.version 9.9.9 -Yes
  Check 'a built-in pack is refused, with the copy hint' "$($r.code) $($r.text.Contains('relay team new coding -From coding')) $((Bytes $codingJson) -ceq $codingBytes)" '1 True True'
  Check '... undo of it too' (Config undo coding -Yes).code 1
  Reset-State
  $r = Config set team.mine.version 0.2.0 -Yes
  Check 'your own pack is written, only that text' "$($r.code) $((Text $mineJson) -ceq (Once $mineText '("version"\s*:\s*)"[^"]*"' '${1}"0.2.0"'))" '0 True'
  $r = Config set 'team.mine.roles[0].agent' gemini -Yes
  Check 'a pack change is validated as a pack' "$($r.code) $([bool]($r.text -match 'mine/team\.json:roles\[0\]\.agent'))" '1 True'
  $r = Config set team.mine.name other -Yes
  Check '... a name that does not match the folder' "$($r.code) $((Json $mineJson).name)" '1 mine'
  $r = Config undo mine -Yes
  Check 'undo of a pack' "$($r.code) $((Text $mineJson) -ceq $mineText)" '0 True'
  $r = Config set team.mine.version 0.3.0 -Yes
  Put $mineJson '{ nope'
  $r = Config set team.mine.version 0.4.0 -Yes
  Check 'set refuses a broken pack' "$($r.code) $(Text $mineJson)" '1 { nope'
  $r = Config undo mine -Yes
  Check '... and undo can still put it back' "$($r.code) $((Text $mineJson) -ceq $mineText)" '0 True'
  Put $mineJson $mineText
  $r = Config set team.nobody.version 1.0.0 -Yes
  Check 'a team that is no pack' "$($r.code) $([bool]($r.text -match "No team pack 'nobody'"))" '1 True'
  Put $plansFile (Text $realPlans); $plansText = Text $plansFile
  $r = Config set plans.codex.models '["sol", "astra"]' -Yes
  Check 'a plans key writes the (fake) subscriptions.json' "$($r.code) $(@((Json $plansFile).codex.models) -join ',')" '0 sol,astra'
  Check '... it checks out, and relay-defaults.json is untouched' "$(Errors-Of (Test-ConfigFileOf $ctx 'plans'))|$((Text $defaultsFile) -ceq $original)" '|True'
  $r = Config unset plans.codex.models -Yes
  Check '... unset gives the file back byte for byte' "$($r.code) $((Text $plansFile) -ceq $plansText)" '0 True'
  $r = Config undo plans -Yes
  Check 'undo plans' "$($r.code) $(@((Json $plansFile).codex.models) -join ',')" '0 sol,astra'
  Check 'plans with -Project' (Config set plans.codex.plan x -Project -Yes).code 1
  Check '-Project in a folder without .ai' ([bool]((Error-Of { Get-ConfigSetPlan (New-ConfigContext $eng $tmp) 'default' 'x' -Project }) -match 'not a project')) 'True'

  Write-Host "`nT-030's example, read by the engine (AC7)" -ForegroundColor Cyan
  $noQuality = $original
  if ($o.PSObject.Properties['quality']) { $noQuality = '{ "team": "coding" }' }
  Put $defaultsFile $noQuality; Reset-State
  $r = Config set quality.escalate false -Yes
  Check 'a defaults file with no quality block gets one' ([bool]((Text $defaultsFile) -match '"quality": \{ "escalate": false \}')) 'True'
  $script:defaults = Json $defaultsFile
  Check '... and the engine reads it' "$($r.code) $(Get-QualityEscalate (Default-Of 'quality' $null))" '0 False'

  Write-Host "`nTeams in relay-defaults.json, compared with the engine" -ForegroundColor Cyan
  $shape = { param($roles) @($roles | ForEach-Object { "$($_.role)=$($_.agent)@$($_.effort)" }) -join ',' }
  Put $defaultsFile $original
  $before1 = Engine-Team 'coding'
  $r = Config set teams.coding.quality.default max -Yes
  $e = Engine-Team 'coding'
  Check 'a quality map for a team in the list form: the engine reads the level' "$($r.code) $($e.level)" '0 max'
  Check '... the roles are the same' (& $shape $e.roles) (& $shape $before1.roles)
  $roleText = [regex]::Match($original, '(?s)\{ "role": "planner".*?"job": "Review[^\r\n]*\}').Value
  Check '... and their lines are byte for byte' "$($roleText.Length -gt 100) $((Text $defaultsFile).Contains($roleText))" 'True True'
  $r = Config set 'teams.coding.roles[1].once' true -Yes
  Check 'a role field that would leave no build role is refused (once makes it a plan role)' "$($r.code) $([bool]($r.text -match 'no build role'))" '1 True'
  $r = Config set 'teams.coding.roles[1].kind' build -Yes
  Check 'a role field the file left out is added, in the object form too' "$($r.code) $((Json $defaultsFile).teams.coding.roles[1].kind) $((Engine-Team 'coding').roles[1].kind)" '0 build build'
  Put $defaultsFile '{ "team": "coding" }'
  $packRoles = (Engine-Team 'mine').roles
  $r = Config set teams.mine.quality.default max -Yes
  $e = Engine-Team 'mine'
  Check 'a quality-only entry keeps the pack''s roles' "$($r.code) $($e.level) $(& $shape $e.roles)" "0 max $(& $shape $packRoles)"
  Put $defaultsFile '{ "roles": { "executor": "claude" }, "teams": { "coding": [ { "role": "executor", "agent": "codex" }, { "role": "reviewer", "judge": true } ] } }'
  $r = Config set 'teams.coding.roles[0].agent' antigravity -Yes
  Check 'a value the old roles map overrides is written, and said not to be in use' "$($r.code) $([bool]($r.text -match 'in use after this: claude')) $((Engine-Team 'coding').roles[0].agent)" '0 True claude'

  Write-Host "`nget: carried from T-038 (N4, R2)" -ForegroundColor Cyan
  # N4: only the global quality.escalate turns the raise off or on.
  foreach ($case in @(
    @('{ "quality": { "escalate": false }, "teams": { "mine": { "quality": { "escalate": true } } } }', 'false | relay-defaults.json | True'),
    @('{ "teams": { "mine": { "quality": { "escalate": false } } } }', 'true | built-in default | False'))) {
    Put $defaultsFile $case[0]
    $g = Get-It 'teams.mine.quality.escalate'
    $engineSays = Get-QualityEscalate ($case[0] | ConvertFrom-Json).quality
    Check "N4: teams.<n>.quality.escalate is the engine's ($engineSays), the team's value raw" "$(Shown $g) | $($g.raw)" $case[1]
    Check 'N4: ... says it is ignored; the whole map agrees' "$([bool]($g.notes -match 'ignored')) $((Get-It 'teams.mine.quality').value.escalate)" "True $engineSays"
  }
  Put $defaultsFile '{ "team": "coding" }'
  Put $mineJson ($mineText.Replace('"quality": { "default": "standard" }', '"quality": { "default": "standard", "escalate": false }'))
  $g = Get-It 'teams.mine.quality.escalate'
  Check 'N4: a pack''s escalate is not in use' "$(Shown $g) | $($g.raw)" 'true | built-in default | False'
  $g = Get-It 'team.mine.quality.escalate'
  Check 'N4: team.<n>.quality.escalate keeps the file''s value, with the note' "$($g.value) $([bool]($g.notes -match 'ignored'))" 'False True'
  Put $mineJson $mineText
  # R2: a field a role leaves out.
  Put $defaultsFile '{ "teams": { "coding": [ { "role": "planner", "once": true }, { "role": "executor", "agent": "codex" }, { "role": "reviewer" } ] } }'
  $e = Engine-Team 'coding'
  foreach ($f in @('once', 'kind', 'effort')) {
    $g = Get-It "teams.coding.roles[1].$f"
    Check "R2: roles[1].$f is the engine's value" "$(Format-ConfigValue $g.value) | $($g.source)" "$(Format-ConfigValue $e.roles[1].$f) | built-in default"
  }
  $g = Get-It 'teams.coding.roles[2].agent'
  Check 'R2: an entry without agent, with a note' "$($g.value) $([bool]($g.notes -match "role \[2\] has no 'agent'"))" "$($e.roles[2].agent) True"
  Check 'R2: an unknown field names what is missing' ([bool]((Error-Of { Get-It 'teams.coding.roles[1].colour' }) -match "role \[1\] has no 'colour'")) 'True'
  Check 'R2: past the end still says how many there are' ([bool]((Error-Of { Get-It 'teams.coding.roles[3].once' }) -match 'the team has 3 roles')) 'True'
  $script:configAsk = $null

  Write-Host "`nrelay config set / diff / undo through relay.cmd" -ForegroundColor Cyan
  Put $defaultsFile $original; Put $profileFile $profileText; Reset-State
  # 'y' on a redirected input is no answer: a program gets a dry run unless it says -Yes.
  Push-Location $proj
  try { $out = ('y' | & $cmd config set maxRounds 5 2>$null) -join "`n"; $code = $LASTEXITCODE } finally { Pop-Location }
  Check 'not interactive and no -Yes: nothing written, exit 2' "$code $((Bytes $defaultsFile) -ceq $originalBytes) $([bool]($out -match 'dry run')) $([bool]($out -match '\+  "maxRounds": 5'))" '2 True True True'
  $r = Relay-Run @('config', 'set', 'effort', 'planner=high,executor=max', '-Yes')
  Check 'a value with = and , arrives as typed' "$($r.code) $((Json $defaultsFile).effort)" '0 planner=high,executor=max'
  $vf = Join-Path $tmp 'a value.json'; Put $vf "[`"claude`", `"codex`"]`r`n"
  $r = Relay-Run @('config', 'set', 'fallback.agents', '-ValueFile', $vf, '-Yes')
  Check '-ValueFile' "$($r.code) $(@((Json $defaultsFile).fallback.agents) -join ',')" '0 claude,codex'
  $r = Relay-Run @('config', 'set', 'deny.opencode', 'true', '-Project', '-Folder', $proj, '-Json')
  $j = $r.out | ConvertFrom-Json
  Check '-Json without -Yes: one object, a dry run' "$($r.code) $($j.action) $($j.key) $($j.applied) $($j.new) $(@($j.diff).Count -gt 2) $((Text $profileFile) -ceq $profileText)" '2 set deny.opencode False True True True'
  $r = Relay-Run @('config', 'set', 'deny.opencode', 'true', '-Project', '-Yes', '-Json')
  $j = $r.out | ConvertFrom-Json
  Check '-Json with -Yes: applied, the backup named' "$($r.code) $($j.applied) $(Test-Path -LiteralPath $j.backup)" '0 True True'
  $r = Relay-Run @('config', 'diff', '-Project')
  Check 'diff -Project' "$($r.code) $([bool]($r.out -match 'opencode'))" '0 True'
  $r = Relay-Run @('config', 'undo', '-Project', '-Yes')
  Check 'undo -Project' "$($r.code) $((Text $profileFile) -ceq $profileText)" '0 True'
  $r = Relay-Run @('config', 'unset', 'effort', '-Yes')
  Check 'unset' "$($r.code) $([bool](Json $defaultsFile).PSObject.Properties['effort'])" '0 False'
  $r = Relay-Run @('config', 'set', 'maxRounds', 'two', 'words')
  Check 'a value in two words is refused, never half used' "$($r.code) $([bool]($r.out -match 'Too many words'))" '1 True'
  $r = Relay-Run @('config', 'set', 'maxRounds')
  Check 'set without a value: the usage line' "$($r.code) $([bool]($r.out -match 'relay config set <key>'))" '1 True'
  # T-009 (T-038 N3): -Json output is ASCII and still says the same text (Bengali ka and a long dash).
  $odd = "$([char]0x0995) $([char]0x2014) x"
  $odf = Join-Path $tmp 'odd value.txt'; Put $odf $odd
  $r = Relay-Run @('config', 'set', 'overnight.until', '-ValueFile', $odf, '-Json')
  $j = $r.out | ConvertFrom-Json
  Check '-Json escapes non-ASCII: ASCII text, same value' "$([bool]($r.out -match '[^\x00-\x7F]')) $($j.new -ceq $odd)" 'False True'
  # T-009 (T-039 N1): a refusal before the diff still prints one object on stdout (agents read it).
  foreach ($case in @(
      @{ name = 'an unknown key'; words = @('config', 'set', 'nothing.here', '1', '-Json'); action = 'set'; why = "No setting 'nothing\.here'" },
      @{ name = 'a bad value'; words = @('config', 'set', 'maxRounds', 'many', '-Json'); action = 'set'; why = 'takes a whole number' },
      @{ name = 'a built-in pack'; words = @('config', 'set', 'team.coding.version', '9.9.9', '-Json'); action = 'set'; why = 'built-in pack' },
      @{ name = 'undo of no such file'; words = @('config', 'undo', 'nothing', '-Json'); action = 'undo'; why = 'No settings file' })) {
    $r = Relay-Run $case.words
    $j = $r.out | ConvertFrom-Json
    Check "-Json refusal, $($case.name): one object with the reason" "$($r.code) $($j.action) $($j.changed) $($j.applied) $([bool](@($j.errors) -match $case.why))" "1 $($case.action) False False True"
  }
  $r = Relay-Run @('config', 'set', 'maxRounds', '-1', '-Yes')
  Check 'a value that starts with - is the value' "$($r.code) $([bool]($r.out -match '0 or more'))" '1 True'

  Write-Host "`nNothing real was written (AC8)" -ForegroundColor Cyan
  Check 'the real settings files are as they were' (@($real | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash }) -join ',') $realBefore
  Check '... and the real usage folder has no new backup or log line' (Real-Usage) $realUsageBefore
}
finally {
  $env:USERPROFILE = $oldHome
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
