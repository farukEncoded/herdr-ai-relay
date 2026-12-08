# Tests for team packs (T-005, D-051): relay-teams.ps1 and the pack parts of ai-relay.ps1.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-packs.tests.ps1
# No Pester needed. Everything that writes goes to a temp folder; the user's own packs, skills and projects are never
# touched. The kit ships only the coding pack, so the marketing and video checks run only where those packs exist.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
function Throws-Re([string]$name, [string]$pat, [scriptblock]$sb) {
  try { & $sb; $script:fail++; Write-Host "  FAIL $name (no error)" -ForegroundColor Red }
  catch { if ($_.Exception.Message -match $pat) { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
          else { $script:fail++; Write-Host "  FAIL $name`n       msg: $($_.Exception.Message)" -ForegroundColor Red } }
}

# ---------- load ----------
. (Join-Path $root 'relay-select.ps1')
. (Join-Path $root 'relay-teams.ps1')
. (Join-Path $root 'relay-org.ps1')   # Stage-Message asks Get-OrgLine (T-034)
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Default-Of', 'Get-Team', 'Set-RunTeam')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) }
}
# $script:builtinCoding, straight from ai-relay.ps1.
$bc = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:builtinCoding' }, $true)
. ([scriptblock]::Create($bc.Extent.Text))

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-packs-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$userDir = Join-Path $tmp 'user-teams'; $builtDir = Join-Path $tmp 'builtin-teams'; $Folder = Join-Path $tmp 'proj'
foreach ($d in @($userDir, $builtDir, $Folder)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$script:defaults = $null

# ---------- helpers: a small valid pack, and one-fault copies of it ----------
$charterText = "# demo charter`n`n" + ((Get-CharterHeadings | ForEach-Object { "## $_`n`nSomething about it.`n" }) -join "`n")
$guideText = "# demo guide`n`n" + ((Get-GuideHeadings | ForEach-Object { "## $_`n`nSomething about it.`n" }) -join "`n")
function Demo-Team([string]$name) {
  return [ordered]@{ name = $name; version = '0.1.0'; description = "the $name team"; roles = @(
      [ordered]@{ role = 'maker'; kind = 'build'; agent = 'claude'; effort = 'high'; job = 'Make it.' },
      [ordered]@{ role = 'boss'; kind = 'judge'; agent = 'claude'; effort = 'high'; job = 'Judge it.' }) }
}
function Write-Pack([string]$rootDir, [string]$name, $team = $null) {
  $d = Join-Path $rootDir $name
  if (Test-Path $d) { Remove-Item -Recurse -Force $d }
  New-Item -ItemType Directory -Path $d -Force | Out-Null
  if (-not $team) { $team = Demo-Team $name }
  [IO.File]::WriteAllText((Join-Path $d 'team.json'), (ConvertTo-Json -InputObject $team -Depth 8), $utf8)
  [IO.File]::WriteAllText((Join-Path $d 'CHARTER.md'), $charterText, $utf8)
  [IO.File]::WriteAllText((Join-Path $d 'GUIDE.md'), $guideText, $utf8)
  return $d
}
# A one-fault copy: $change gets the team object; the pack must then report exactly one error matching $pattern.
function Fault([string]$name, [string]$pattern, [scriptblock]$change, [scriptblock]$files = $null) {
  $team = Demo-Team 'demo'
  if ($change) { & $change $team }
  $d = Write-Pack (Join-Path $tmp 'faults') 'demo' $team
  if ($files) { & $files $d }
  $r = Test-TeamPack $d
  $hit = @($r.errors | Where-Object { $_ -match $pattern })
  Check $name ("$($hit.Count)/$($r.errors.Count)" + $(if ($r.errors.Count -ne 1 -or -not $hit.Count) { ": $($r.errors -join ' || ')" })) '1/1'
}

try {
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = $builtDir }

  Write-Host "`nValidate: a good pack, and one fault each (every error names file and field)" -ForegroundColor Cyan
  $good = Write-Pack (Join-Path $tmp 'faults') 'demo'
  $r = Test-TeamPack $good
  Check 'a good pack has no errors' ($r.errors -join ' || ') ''
  Check 'and no warnings' ($r.warnings -join ' || ') ''
  Fault 'bad JSON' '^demo/team\.json: JSON: not valid JSON' $null { param($d) [IO.File]::WriteAllText((Join-Path $d 'team.json'), '{ "name": "demo", ', $utf8) }
  Fault 'name differs from the folder' "^demo/team\.json: name: 'other' does not match the folder name 'demo'" { param($t) $t.name = 'other' }
  Fault 'bad version' "^demo/team\.json: version: 'v1'" { param($t) $t.version = 'v1' }
  Fault 'two judges' '^demo/team\.json: roles: more than one judge role' { param($t) $t.roles += [ordered]@{ role = 'boss2'; kind = 'judge'; agent = 'claude'; job = 'x' } }
  Fault 'no build role' '^demo/team\.json: roles: no build role' { param($t) $t.roles[0].kind = 'check' }
  Fault 'unknown kind' "^demo/team\.json: roles\[0\]\.kind: unknown kind 'chekc' \(use plan, build, check or judge\)" { param($t) $t.roles[0].kind = 'chekc' }
  Fault 'unknown cap' '^demo/team\.json: roles\[0\]\.caps\.freeModel: unknown cap' { param($t) $t.roles[0].caps = @{ freeModel = $false } }
  Fault 'unknown agent' "^demo/team\.json: roles\[1\]\.agent: unknown agent 'gpt'" { param($t) $t.roles[1].agent = 'gpt' }
  Fault 'unknown effort' "^demo/team\.json: roles\[1\]\.effort: unknown effort 'huge'" { param($t) $t.roles[1].effort = 'huge' }
  Fault 'empty job' '^demo/team\.json: roles\[0\]\.job:' { param($t) $t.roles[0].job = '  ' }
  Fault 'bad role name' "^demo/team\.json: roles\[0\]\.role: bad role name" { param($t) $t.roles[0].role = 'Ma ker' }
  Fault 'role named twice' "^demo/team\.json: roles\[1\]\.role: 'maker' is used twice" { param($t) $t.roles[1].role = 'maker' }
  Fault 'models key is not a role' "^demo/team\.json: models\.xyz: 'xyz' is not a role of this team" { param($t) $t.models = @{ xyz = 'claude:sonnet' } }
  Fault 'unparsable chain' '^demo/team\.json: models\.maker: ' { param($t) $t.models = @{ maker = 'claude:sonnet@huge' } }
  Fault 'models can''t extend' '^demo/team\.json: models\.extends:' { param($t) $t.models = @{ extends = 'content-site' } }
  Fault 'listed skill missing' "^demo/team\.json: skills\[0\]: 'cutit' has no skills/cutit/SKILL\.md" { param($t) $t.skills = @('cutit') }
  Fault 'skill name that leaves the folder' "^demo/team\.json: skills\[0\]: '\.\./x' is not a folder name" { param($t) $t.skills = @('../x') }
  Fault 'inputs not a list' '^demo/team\.json: inputs: use a list' { param($t) $t.inputs = 'a brief' }
  Fault 'description too long' '^demo/team\.json: description:' { param($t) $t.description = 'x' * 161 }
  Fault 'GUIDE heading missing' "^demo/GUIDE\.md: headings: missing '## Your part'" $null { param($d) [IO.File]::WriteAllText((Join-Path $d 'GUIDE.md'), $guideText.Replace('## Your part', '### Your part'), $utf8) }
  Fault 'GUIDE headings out of order' "^demo/GUIDE\.md: headings: out of order" $null { param($d)
    $t = $guideText.Replace('## Your part', '## TMPX').Replace("## The team's part", '## Your part').Replace('## TMPX', "## The team's part")
    [IO.File]::WriteAllText((Join-Path $d 'GUIDE.md'), $t, $utf8) }
  Fault 'GUIDE has an extra ## heading' "^demo/GUIDE\.md: headings: unexpected '## More'" $null { param($d) [IO.File]::AppendAllText((Join-Path $d 'GUIDE.md'), "`n## More`n`nx`n", $utf8) }
  Fault 'CHARTER missing' '^demo/CHARTER\.md: file: missing' $null { param($d) Remove-Item (Join-Path $d 'CHARTER.md') }
  Fault 'CHARTER heading missing' "^demo/CHARTER\.md: headings: missing '## Sign-off gates'" $null { param($d) [IO.File]::WriteAllText((Join-Path $d 'CHARTER.md'), $charterText.Replace('## Sign-off gates', '## Gates'), $utf8) }
  Fault 'TODO left' '^demo/CHARTER\.md: text: 1 TODO left' $null { param($d) [IO.File]::AppendAllText((Join-Path $d 'CHARTER.md'), "TODO`n", $utf8) }

  # A team.json that parses to nothing must not pass: the relay refuses such a pack, so validate must too (tester B1).
  foreach ($c in @(@('empty', ''), @('only blank lines', "  `n"), @('null', 'null'), @('an empty list', '[]'))) {
    $d = Write-Pack (Join-Path $tmp 'faults') 'demo'
    [IO.File]::WriteAllText((Join-Path $d 'team.json'), $c[1], $utf8)
    $r = Test-TeamPack $d
    Check "team.json that is $($c[0]) fails, naming team.json" ([bool]@($r.errors | Where-Object { $_ -match '^demo/team\.json: JSON: must be one JSON object' }).Count) 'True'
  }
  # PowerShell unrolls a one-element list into the object inside it: that must not pass either (review F2).
  $d = Write-Pack (Join-Path $tmp 'faults') 'demo'
  [IO.File]::WriteAllText((Join-Path $d 'team.json'), "`r`n [ " + [IO.File]::ReadAllText((Join-Path $d 'team.json')) + ' ]', (New-Object System.Text.UTF8Encoding($true)))
  Check 'a list around the object fails, even with a BOM and blank lines' ((Test-TeamPack $d).errors -join ' || ') 'demo/team.json: JSON: must be one JSON object'
  # A relay accepts the folder 'Demo' for the team 'demo', so validate does too (review F3).
  $d = Write-Pack (Join-Path $tmp 'case') 'Demo' (Demo-Team 'demo')
  Check 'a folder name in capitals is fine, as in a relay' ((Test-TeamPack $d).errors -join ' || ') ''

  $d = Write-Pack (Join-Path $tmp 'faults') 'demo'
  [IO.File]::WriteAllText((Join-Path $d 'GUIDE.md'), $guideText.Replace('## Before you start', '## Before you start (one-time setup)').Replace("## The team's part", "## The team$([char]0x2019)s part"), $utf8)
  [IO.File]::AppendAllText((Join-Path $d 'GUIDE.md'), "``````powershell`n## not a heading`n```````n", $utf8)
  Check 'longer headings, curly apostrophe and code blocks are fine' ((Test-TeamPack $d).errors -join ' || ') ''
  $t = Demo-Team 'demo'; $t.extra = 1; $t.roles[0].Remove('agent')
  $d = Write-Pack (Join-Path $tmp 'faults') 'demo' $t
  New-Item -ItemType Directory (Join-Path $d 'skills\stray') -Force | Out-Null
  $r = Test-TeamPack $d
  Check 'unknown key, no agent and a stray skill folder are warnings' "$($r.errors.Count)/$($r.warnings.Count)" '0/3'
  Check 'a BOM is allowed' $(
    $d = Write-Pack (Join-Path $tmp 'faults') 'demo'
    [IO.File]::WriteAllText((Join-Path $d 'team.json'), [IO.File]::ReadAllText((Join-Path $d 'team.json')), (New-Object System.Text.UTF8Encoding($true)))
    (Test-TeamPack $d).errors.Count) 0

  Write-Host "`nCatalog and precedence (temp project, user and built-in folders)" -ForegroundColor Cyan
  $projDir = Join-Path $Folder '.ai\teams'
  foreach ($x in @(@($projDir, 'from project'), @($userDir, 'from user'), @($builtDir, 'from built-in'))) {
    $t = Demo-Team 'demo'; $t.description = $x[1]; [void](Write-Pack $x[0] 'demo' $t)
  }
  [void](Write-Pack $builtDir '_template')
  [void](Write-Pack $builtDir '.hidden')
  $t = Demo-Team 'broken'; $t.roles[0].kind = 'chekc'; [void](Write-Pack $userDir 'broken' $t)
  $cat = @(Get-TeamCatalog $Folder $null)
  Check 'names: coding fallback, packs; _template and .hidden skipped' (($cat | ForEach-Object { $_.name }) -join ',') 'coding,broken,demo'
  Check 'coding comes from the code when there is no pack' ($cat[0].source) 'code'
  $e = $cat | Where-Object { $_.name -eq 'demo' }
  Check 'project wins' "$($e.source)/$($e.description)" 'project/from project'
  Check 'and shadows the other two' (@($e.shadows) -join ',') 'user,built-in'
  $b = $cat | Where-Object { $_.name -eq 'broken' }
  Check 'a broken pack is listed with its error' ([bool]($b.error -match "roles\[0\]\.kind: unknown kind 'chekc'")) 'True'
  Remove-Item -Recurse -Force (Join-Path $projDir 'demo')
  Check 'project removed: user wins' (Find-TeamPack 'demo' $Folder).source 'user'
  Remove-Item -Recurse -Force (Join-Path $userDir 'demo')
  Check 'user removed: built-in wins' (Find-TeamPack 'demo' $Folder).source 'built-in'
  Check 'no folder: project packs are not looked at' ([string](Find-TeamPack 'demo' '').source) 'built-in'
  Check '_template is never a team' ([bool](Find-TeamPack '_template' $Folder)) 'False'
  $cat = @(Get-TeamCatalog $Folder (('{"demo":[{"role":"b","kind":"build"},{"role":"j","kind":"judge"}]}' | ConvertFrom-Json)))
  $e = $cat | Where-Object { $_.name -eq 'demo' }
  Check 'a relay-defaults team wins over a pack of its name' "$($e.source) hides $(@($e.shadows) -join ',')" 'relay-defaults hides built-in'
  Check 'with a one-line warning' (Get-ShadowWarning $e) "team 'demo' comes from relay-defaults.json; it hides the built-in pack of the same name."

  Write-Host "`nGet-Team lookup (R2)" -ForegroundColor Cyan
  foreach ($x in @(@($projDir, 'p'), @($userDir, 'u'), @($builtDir, 'b'))) {
    $t = Demo-Team 'look'; $t.roles[0].job = $x[1]; [void](Write-Pack $x[0] 'look' $t)
  }
  $tm = Get-Team 'look'
  Check 'project pack first' "$($tm[0].job)/$($script:teamSource)/$([bool]($script:teamDir -like "$projDir*"))" 'p/project/True'
  Remove-Item -Recurse -Force (Join-Path $projDir 'look')
  $tm = Get-Team 'look'
  Check 'then your pack' "$($tm[0].job)/$($script:teamSource)" 'u/user'
  Remove-Item -Recurse -Force (Join-Path $userDir 'look')
  $tm = Get-Team ' Look '
  Check 'then the built-in pack (any case)' "$($tm[0].job)/$($script:teamSource)" 'b/built-in'
  $script:defaults = '{"teams":{"look":[{"role":"mine","kind":"build"},{"role":"j","kind":"judge"}]}}' | ConvertFrom-Json
  $tm = Get-Team 'look'
  Check 'relay-defaults.json wins over every pack' "$($tm[0].role)/$($script:teamSource)/$($script:teamDir)" 'mine/relay-defaults/'
  Check 'and the shadow is recorded' ([bool]($script:teamShadow['look'] -match '^built-in pack ')) 'True'
  $script:defaults = $null
  $t = Demo-Team 'only'; [void](Write-Pack $projDir 'only' $t)
  Check 'a project pack is found with the folder' (Get-Team 'only').Count 2
  $keep = $Folder; $Folder = ''
  Throws-Re 'and not without it; the message lists the teams there are' "^No team 'only'\. Teams: coding, .*Add a pack \(relay team new only\)" { Get-Team 'only' }
  $Folder = $keep
  $t = Demo-Team 'bad'; $t.roles[0].kind = 'chekc'; [void](Write-Pack $projDir 'bad' $t)
  Throws-Re 'a broken pack stops with the field and its path' ("Team 'bad': team\.json: roles\[0\]\.kind: unknown kind 'chekc'.*" + [regex]::Escape((Join-Path $projDir 'bad'))) { Get-Team 'bad' }
  $d = Write-Pack $projDir 'wrapped'
  [IO.File]::WriteAllText((Join-Path $d 'team.json'), '[ ' + [IO.File]::ReadAllText((Join-Path $d 'team.json')) + ' ]', $utf8)
  Throws-Re 'a team.json that is a list stops a relay with the same words' "^Team 'wrapped': team\.json: JSON: must be one JSON object\." { Get-Team 'wrapped' }
  $d = Write-Pack $projDir 'nodocs'; Remove-Item (Join-Path $d 'CHARTER.md'), (Join-Path $d 'GUIDE.md')
  Check 'missing documents never stop a relay' (Get-Team 'nodocs').Count 2
  Check 'a pack without a charter adds no charter line' (Get-CharterLine 'nodocs') ''
  Remove-Item -Recurse -Force $projDir

  Write-Host "`nThe built-in packs" -ForegroundColor Cyan
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = (Join-Path $root 'teams') }
  $names = @(Get-TeamCatalog $Folder $null | ForEach-Object { $_.name })
  Check 'coding is a built-in pack; _template is skipped' "$($names -contains 'coding')/$($names -contains '_template')" 'True/False'
  function Dump($roles) {
    return (@(foreach ($r in $roles) {
          $caps = (@($r.caps.Keys | Sort-Object) | ForEach-Object { "$_=$($r.caps[$_])" }) -join ';'
          "$($r.role)|$($r.agent)|$($r.effort)|$($r.kind)|$($r.once)|$($r.judge)|$caps|$($r.job)"
        }) -join "`n")
  }
  $script:defaults = $null
  $tm = Get-Team 'coding'
  Check 'coding comes from the pack' $script:teamSource 'built-in'
  Check 'and equals the coding team built into the relay' (Dump $tm) (Dump (ConvertTo-TeamRoles 'coding' $script:builtinCoding))
  $script:defaults = '{"roles":{"tester":"opencode"}}' | ConvertFrom-Json
  Set-RunTeam 'coding'
  Check 'the old "roles" map still changes a coding agent' ($script:teamRoles | Where-Object role -eq 'tester').agent 'opencode'
  Check 'and the run takes the judge from the team' $script:judgeRole 'reviewer'
  $script:defaults = $null
  foreach ($n in @('marketing', 'video')) {
    if (-not (Test-Path (Join-Path $root "teams\$n\team.json"))) { continue }   # the kit ships the coding pack only
    $fx = Read-JsonUtf8 (Join-Path $PSScriptRoot 'fixtures\teams-before-T005.json')
    $tm = Get-Team $n
    Check "$n comes from its pack" $script:teamSource 'built-in'
    Check "$n pack roles equal the roles it had in relay-defaults.json" (Dump $tm) (Dump (ConvertTo-TeamRoles $n $fx.teams.$n))
  }
  $schema = Read-JsonUtf8 (Join-Path $root 'teams\team.schema.json')
  Check 'the schema lists exactly the known caps' ((@($schema.definitions.role.properties.caps.propertyNames.enum) | Sort-Object) -join ',') ((@(Get-KnownCaps) | Sort-Object) -join ',')
  if (Test-Path (Join-Path $root 'teams\video')) {
    $v = Find-TeamPack 'video' ''
    Check 'video lists its three skills' (@($v.json.skills) -join ',') 'talking-head-sop,raw-cut,cartesia-bangla-voice'
    Check 'video has its brief template' (Test-Path (Join-Path $v.dir 'templates\brief.md')) 'True'
  }

  Write-Host "`nPack models (R3): the team:<name> profile and the last selection level" -ForegroundColor Cyan
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = (Join-Path $root 'teams') }
  # The real selection functions; install, quota and OpenRouter look-ups are stubs, so nothing starts or goes online.
  $want = @('Quote-Arg', 'Invoke-Native', 'Model-Args', 'Sel-Of', 'Get-ProjectProfile', 'Sel-Budget', 'Find-RunTask', 'Get-SelLayers', 'Get-RunQuality', 'Get-QualityTable', 'Quality-Refusal', 'Set-StageQuality',
            'Candidate-Fits', 'Get-Demoted', 'Select-StageModel', 'OR-BudgetReason', 'Read-QueueTask', 'Read-SwitchFile',
            'Pick-Replacement', 'Get-Tuning', 'Pool-Headroom', 'Read-Json', 'Test-SkipPermissions', 'Agent-Denied', 'Role-Kind',
            'Role-Has', 'Role-MayFree', 'Team-SelectionLabels', 'Team-Labels', 'Model-OnPlan', 'Plan-Of', 'Plan-Name',
            'Get-Subscriptions', 'Agy-Group', 'Agy-GroupName', 'Profile-List')
  foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) }
  }
  $mn = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:modelNames' }, $true)
  . ([scriptblock]::Create($mn.Extent.Text))
  function Agent-Fits([string]$a, [string]$r) { return $true }
  function Agent-Installed([string]$a) { return $true }
  function Plan-5h([string]$a) { return @{ used = 99; resets = (Get-Date).AddHours(2) } }
  function Plan-UsedPercent([string]$a) { return 10.0 }
  function Claude-Cap([string]$r) { return 75.0 }
  function Quota-Out([string]$k) { return $null }
  function Quota-Key([string]$a, [string]$s) { return "$a/$s" }
  function Model-Short([string]$a, [string]$t) { return '' }
  function OR-Key { return '' }
  function Free-Allowed { return $false }
  function OR-Budget { return @{ paidOk = $false; pace = 'weekly' } }
  function Get-ORModels { return @{} }
  function Pick-OpenCodeModel([string]$r, [string[]]$s = @()) { return '' }
  function Pick-Agent([string]$r, [string]$x) { return @{ agent = 'codex'; model = '' } }
  function Stat-Rows { return @() }
  $script:roleKinds = Merge-RoleKinds $null
  $script:usageDir = Join-Path $tmp 'usage'; New-Item -ItemType Directory $script:usageDir -Force | Out-Null
  $first = @(); $loopStages = @(); $script:modelByRole = [ordered]@{}; $script:effortByRole = [ordered]@{}
  $Effort = 'recommended'; $RunProfile = ''; $HereTerminal = ''; $goalText = 'test goal'
  $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runModelBound = $false; $script:runEffortBound = $false
  $script:runAgentRoles = @{}; $script:overrides = [ordered]@{}; $script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
  $script:currentTask = ''; $script:relayStart = $null; $script:round = 0; $script:selNoFree = $false; $script:dominated = @()
  $script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue; $script:tuning = $null; $script:tuningAt = [datetime]::MinValue
  $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = '' }
  $script:stageTask = $null; $script:stageFinal = $false; $script:stageAgyAllowed = @(); $script:unfit = @{}
  $Folder = Join-Path $tmp 'sel-project'; New-Item -ItemType Directory (Join-Path $Folder '.ai\tasks') -Force | Out-Null
  $realSel = (Get-Content (Join-Path $root 'relay-defaults.json') -Raw | ConvertFrom-Json).selection
  function Use-RunTeam([string]$name, [string]$defaultsJson = '') {
    $script:defaults = if ($defaultsJson) { $defaultsJson | ConvertFrom-Json } else { $null }
    $script:sel = $realSel.PSObject.Copy(); $script:packProfileKeys = @()
    $script:sel.profiles = $realSel.profiles.PSObject.Copy()
    if ($script:defaults -and $script:defaults.PSObject.Properties['selection']) {
      foreach ($p in $script:defaults.selection.profiles.PSObject.Properties) { $script:sel.profiles | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force }
    }
    Set-RunTeam $name
    $script:sel = Add-PackProfiles $script:sel $Folder
  }
  function Pick-Role([string]$role) {
    $agent = [string]($script:teamRoles | Where-Object { $_.role -eq $role }).agent
    return (Select-StageModel ([pscustomobject]@{ Role = $role; Agent = $agent }))
  }
  $PickAll = { (@($script:teamRoles | ForEach-Object { "$($_.role)=$(Format-Cand (Pick-Role $_.role))" }) -join ' ') }

  Check 'relay-defaults.json has no video profile of its own' ([bool]$realSel.profiles.PSObject.Properties['video']) 'False'
  if (Test-Path (Join-Path $root 'teams\video\team.json')) {
    foreach ($n in @('marketing', 'video')) {
      $rd = Get-Content (Join-Path $root 'relay-defaults.json') -Raw | ConvertFrom-Json
      Check "$n is no longer in relay-defaults.json (one source)" ([bool]($rd.teams -and $rd.teams.PSObject.Properties[$n])) 'False'
    }
    $fx = Read-JsonUtf8 (Join-Path $PSScriptRoot 'fixtures\teams-before-T005.json')
    $expect = (@($fx.teams.video | ForEach-Object { "$($_.role)=$(([string]$fx.videoProfile.($_.role)).Split('|')[0])" }) -join ' ')
    Use-RunTeam 'video'
    Check 'video, no project profile: each role gets the first model of its old profile' (& $PickAll) $expect
    $x = Pick-Role 'editor'
    Check 'and says it came from the pack' ([bool]($x.source -match 'agent from pack, model from pack, effort from pack')) 'True'
    $layers = Get-SelLayers $null
    Check 'the pack is the last level, named team:video' "$($layers[-1].source)/$($layers[-1].profile)" 'pack/team:video'
    foreach ($key in @('team:video', 'video')) {
      Check "Find-Profile '$key' resolves to the pack models" ([string](Find-Profile $key $null $script:sel).cutter) ([string]$fx.videoProfile.cutter)
    }
    Check 'the planner guide lists the alias, not team:video' "$([bool]((Profile-List) -match '\bvideo = |; video\b'))/$([bool]((Profile-List) -match 'team:video'))" 'True/False'
    # video-studio's own setting: a project profile that only says "default": "video"
    [IO.File]::WriteAllText((Join-Path $Folder '.ai\relay-profile.json'), '{"default":"video"}'); $script:projProfile = $null
    Use-RunTeam 'video'
    Check 'a project saying "default": "video" still works' (& $PickAll) $expect
    Check 'from the project level' ([bool]((Pick-Role 'editor').source -match 'agent from project')) 'True'
    [IO.File]::WriteAllText((Join-Path $Folder '.ai\relay-profile.json'), '{"default":"mine","profiles":{"mine":{"editor":"codex:sol@medium"}}}'); $script:projProfile = $null
    (Get-Item (Join-Path $Folder '.ai\relay-profile.json')).LastWriteTime = (Get-Date).AddSeconds(5)
    Use-RunTeam 'video'
    Check 'a project profile beats the pack for the roles it names' (Format-Cand (Pick-Role 'editor')) 'codex:sol@medium'
    Check 'the others still come from the pack' (Format-Cand (Pick-Role 'cutter')) 'antigravity:hydrogen@high'
    Remove-Item (Join-Path $Folder '.ai\relay-profile.json'); $script:projProfile = $null
    Use-RunTeam 'video' '{"selection":{"profiles":{"video":{"editor":"codex:astra@low"}}}}'
    Check 'a relay-defaults profile named video beats the alias' ([string](Find-Profile 'video' $null $script:sel).editor) 'codex:astra@low'
    Check 'while team:video stays the pack''s' ([string](Find-Profile 'team:video' $null $script:sel).editor) ([string]$fx.videoProfile.editor)
    Use-RunTeam 'video' (ConvertTo-Json -InputObject @{ teams = @{ video = @($fx.teams.video) } } -Depth 6)
    Check 'a relay-defaults team of the same name uses no pack models' "$($null -eq $script:teamModels)/$(@(Get-SelLayers $null | Where-Object { $_.source -eq 'pack' }).Count)" 'True/0'
  }
  Use-RunTeam 'coding'
  Check 'coding (no models) gets no pack level' "$($null -eq $script:teamModels)/$(@(Get-SelLayers $null | Where-Object { $_.source -eq 'pack' }).Count)" 'True/0'
  $t = Demo-Team 'starred'; $t.models = [ordered]@{ '*' = 'codex:sol@low'; judge = 'claude:opus'; executor = 'claude:haiku@low' }
  $t.models.Remove('judge'); $t.models['reviewer'] = 'claude:opus@medium'
  [void](Write-Pack $userDir 'starred' $t)
  Use-RunTeam 'starred'
  Check "'*' covers roles with no entry of their own or of their kind" "$(Format-Cand (Pick-Role 'maker'))/$(Format-Cand (Pick-Role 'boss'))" 'claude:haiku@low/claude:opus@medium'
  $t.models = [ordered]@{ '*' = 'codex:sol@low' }; [void](Write-Pack $userDir 'starred' $t)
  Use-RunTeam 'starred'
  Check "'*' alone covers every role" "$(Format-Cand (Pick-Role 'maker'))/$(Format-Cand (Pick-Role 'boss'))" 'codex:sol@low/codex:sol@low'
  $script:defaults = $null

  Write-Host "`nThe stage message (R6): a pack team's charter is named, coding's message is unchanged" -ForegroundColor Cyan
  foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($f.Name -eq 'Stage-Message') { . ([scriptblock]::Create($f.Extent.Text)) }
  }
  function Message([string]$name, [string]$role) {
    $script:Team = $name
    Set-RunTeam $name
    return (Stage-Message ([pscustomobject]@{ Role = $role }) 3 'first pass' 'reviewer' 'CTX. ' '' '')
  }
  $NoRulesCheck = $false
  $script:defaults = $null
  # A fake home from here to the end of these checks: your own ~\.agents\org.md must not reach the golden message (T-034).
  $homeBefore = $env:USERPROFILE; $env:USERPROFILE = Join-Path $tmp 'no-org-home'
  # Word for word what Run-Stage built before T-005.
  $golden = "Start your reply with one line naming the global rules you follow and your signature. " +
            "You are the tester in an automatic agent relay (team coding). Your job as the tester: Test against the acceptance criteria in the task file, write tests, fill in its Test report. Report bugs instead of fixing production code. " +
            "Follow the Shared Project Protocol: read .ai/ first (bootstrap it if missing), " +
            "do only the tester part, then finish every end-of-session step (stop every server, watcher and background run you started and free their ports, STATE, HANDOFF for the reviewer, one LOG line, commit). " +
            # T-052 (D-099): one sentence added to every stage prompt, right before the project goal (never copy the project).
            'Never copy the project folder or its node_modules to check something: use `git worktree add --detach <temp folder>` and `git worktree remove --force` it before you finish. ' +
            "Project goal: test goal. This stage: first pass. CTX. " +
            "As your very last action, after the commit, create the file .ai/relay/stage-3.done whose first line is your signature. Then stop."
  Check 'coding from its pack: the message is byte for byte as before (no charter line)' (Message 'coding' 'tester') $golden
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = (Join-Path $tmp 'nowhere') }
  Check 'coding from the code fallback: the same' (Message 'coding' 'tester') $golden
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = (Join-Path $root 'teams') }
  [void](Write-Pack $userDir 'prompted')
  $want = "Team charter: $(Join-Path $userDir 'prompted\CHARTER.md') (read it first). "
  $m = Message 'prompted' 'maker'
  Check 'a pack team: the charter is named right after the job' ([bool]$m.Contains("Your job as the maker: Make it. ${want}Follow the Shared Project Protocol:")) 'True'
  Check 'and its text is not pasted in' ([bool]$m.Contains('Something about it')) 'False'
  Remove-Item (Join-Path $userDir 'prompted\CHARTER.md')
  Check 'no CHARTER.md: no line' ([bool](Message 'prompted' 'maker').Contains('Team charter:')) 'False'
  if (Test-Path (Join-Path $root 'teams\video\team.json')) {
    Check 'video names its charter' ([bool](Message 'video' 'editor').Contains("Team charter: $(Join-Path $root 'teams\video\CHARTER.md') (read it first). ")) 'True'
    $fx = Read-JsonUtf8 (Join-Path $PSScriptRoot 'fixtures\teams-before-T005.json')
    $script:defaults = ConvertTo-Json -InputObject @{ teams = @{ video = @($fx.teams.video) } } -Depth 6 | ConvertFrom-Json
    $script:Team = 'video'; Set-RunTeam 'video'
    Check 'a relay-defaults team of the same name gets no charter line' (Get-CharterLine 'video') ''
    $script:defaults = $null
  }
  $env:USERPROFILE = $homeBefore

  Write-Host "`nThe built-in packs are complete" -ForegroundColor Cyan
  foreach ($d in @(Get-ChildItem (Join-Path $root 'teams') -Directory | Where-Object { $_.Name -notmatch '^[_.]' })) {
    $r = Test-TeamPack $d.FullName
    # (A __pycache__ left by running a pack's tools here is only said, not a fault of the pack.)
    Check "$($d.Name): validates (CHARTER, GUIDE, no TODO)" ((@($r.errors) + @($r.warnings | Where-Object { $_ -notmatch ': skipped: ' })) -join ' || ') ''
  }

  Write-Host "`nrelay team new" -ForegroundColor Cyan
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = (Join-Path $root 'teams') }
  function Only-Todos($dir) {
    $r = Test-TeamPack $dir
    $other = @($r.errors | Where-Object { $_ -notmatch ': text: \d+ TODOs? left$' })
    return "todo=$([bool]$r.errors.Count) other=$($other -join ' || ')"
  }
  function Fill-Todos($dir) {   # what the person (or an agent) does: every TODO replaced by real text
    foreach ($f in @('team.json', 'CHARTER.md', 'GUIDE.md')) {
      $p = Join-Path $dir $f
      [IO.File]::WriteAllText($p, [regex]::Replace([IO.File]::ReadAllText($p), '\bTODO\b:?', 'Filled:'), $utf8)
    }
  }
  $made = New-TeamPack 'demo' '' $userDir ''
  Check 'new makes the pack in the folder asked for' $made (Join-Path $userDir 'demo')
  Check 'it fails validate on TODOs only' (Only-Todos $made) 'todo=True other='
  Check 'it already loads as a team' (Get-Team 'demo').Count 4
  Fill-Todos $made
  Check 'filled in, it validates' ((Test-TeamPack $made).errors -join ' || ') ''
  Throws-Re 'an existing pack is never overwritten' 'already exists' { New-TeamPack 'demo' '' $userDir '' }
  Throws-Re 'a bad name is refused' 'Bad team name' { New-TeamPack 'My Team' '' $userDir '' }
  Throws-Re 'an unknown source pack is refused' "No pack 'nope'" { New-TeamPack 'x1' 'nope' $userDir '' }
  $made = New-TeamPack 'copy-demo' 'demo' $userDir ''
  $j = Read-JsonUtf8 (Join-Path $made 'team.json')
  Check '-From: name and version are reset' "$($j.name)/$($j.version)" 'copy-demo/0.1.0'
  Check '-From: roles are copied' (@($j.roles | ForEach-Object { $_.role }) -join ',') 'planner,maker,checker,reviewer'
  Check '-From: it fails validate on TODOs only' (Only-Todos $made) 'todo=True other='
  Fill-Todos $made
  Check '-From: filled in, it validates' ((Test-TeamPack $made).errors -join ' || ') ''
  foreach ($src in @('coding', 'marketing', 'video')) {
    if (-not (Test-Path (Join-Path $root "teams\$src\team.json"))) { continue }
    $made = New-TeamPack "my-$src" $src $userDir ''
    Check "-From $src fails validate on TODOs only" (Only-Todos $made) 'todo=True other='
    Fill-Todos $made
    Check "-From $src validates once filled" ((Test-TeamPack $made).errors -join ' || ') ''
  }

  Write-Host "`nrelay team install (temp skill folders)" -ForegroundColor Cyan
  $skA = Join-Path $tmp 'skills-agents'; $skC = Join-Path $tmp 'skills-claude'; $bk = Join-Path $tmp 'backups'
  $script:skillDirsOverride = @{ targets = @($skA, $skC); backups = $bk }
  $d = Write-Pack $userDir 'skilled' $(
    $t = Demo-Team 'skilled'; $t.skills = @('one', 'two'); $t)
  foreach ($s in @('one', 'two')) {
    New-Item -ItemType Directory (Join-Path $d "skills\$s\scripts") -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $d "skills\$s\SKILL.md"), "$s`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $d "skills\$s\scripts\run.py"), "print('$s')`n", $utf8)
    New-Item -ItemType Directory (Join-Path $d "skills\$s\scripts\__pycache__") -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $d "skills\$s\scripts\__pycache__\run.pyc"), 'x', $utf8)
  }
  function Results($rows) { return (@($rows | ForEach-Object { $_.result }) -join ',') }
  $rows = @(Install-TeamSkills (Find-TeamPack 'skilled' ''))
  Check 'first install: every skill is new in both folders' (Results $rows) 'new,new,new,new'
  Check 'the files arrived' (Test-Path (Join-Path $skC 'two\scripts\run.py')) 'True'
  Check 'caches are not copied' (Test-Path (Join-Path $skA 'one\scripts\__pycache__')) 'False'
  Check 'again: same' (Results @(Install-TeamSkills (Find-TeamPack 'skilled' ''))) 'same,same,same,same'
  [IO.File]::WriteAllText((Join-Path $skC 'one\.env'), 'KEY=mine', $utf8)
  Check 'your own file in an installed skill is no difference' (Results @(Install-TeamSkills (Find-TeamPack 'skilled' ''))) 'same,same,same,same'
  [IO.File]::WriteAllText((Join-Path $skC 'one\SKILL.md'), "edited by hand`n", $utf8)
  $rows = @(Install-TeamSkills (Find-TeamPack 'skilled' ''))
  Check 'an edited copy is updated, the others are the same' (Results $rows) 'same,updated,same,same'
  $b = [string]($rows | Where-Object result -eq 'updated').backup
  Check 'the old copy is kept under the backups folder' "$($b.StartsWith($bk))/$([IO.File]::ReadAllText((Join-Path $b 'SKILL.md')).Trim())" 'True/edited by hand'
  Check 'no backup inside a skills folder (it would load as a skill)' ((@(Get-ChildItem $skA, $skC -Directory | ForEach-Object { $_.Name }) | Sort-Object -Unique) -join ',') 'one,two'
  Check 'the pack''s version is installed again' ([IO.File]::ReadAllText((Join-Path $skC 'one\SKILL.md')).Trim()) 'one'
  Check 'and your own file stays' (Test-Path (Join-Path $skC 'one\.env')) 'True'
  [IO.File]::WriteAllText((Join-Path $skA 'one\SKILL.md'), "x`n", $utf8); [IO.File]::WriteAllText((Join-Path $skC 'one\SKILL.md'), "y`n", $utf8)
  $rows = @(Install-TeamSkills (Find-TeamPack 'skilled' ''))
  Check 'two updates in one second keep two backups' (@($rows | Where-Object backup | ForEach-Object { $_.backup } | Sort-Object -Unique)).Count 2
  if (Test-Path (Join-Path $root 'teams\video\team.json')) {
    Remove-Item -Recurse -Force $skA, $skC
    $rows = @(Install-TeamSkills (Find-TeamPack 'video' ''))
    Check 'video: three skills x two folders, all new' (Results $rows) 'new,new,new,new,new,new'
    Check 'video: raw-cut script and third-party SOURCE.md installed' "$(Test-Path (Join-Path $skA 'raw-cut\scripts\rawcut.py'))/$(Test-Path (Join-Path $skC 'cartesia-bangla-voice\SOURCE.md'))" 'True/True'
    Check 'video again: all same' (Results @(Install-TeamSkills (Find-TeamPack 'video' ''))) 'same,same,same,same,same,same'
  }
  Write-Host "`nA pack's studio (T-031): validate" -ForegroundColor Cyan
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = (Join-Path $root 'teams') }
  function Add-ToolFiles($d) {
    foreach ($f in @('tools\run.ps1', 'tools\tests\t.py', 'templates\notes.md')) {
      New-Item -ItemType Directory -Path (Split-Path (Join-Path $d $f) -Parent) -Force | Out-Null
      [IO.File]::WriteAllText((Join-Path $d $f), "line one of $f`nline two`n", $utf8)
    }
  }
  function Demo-Studio { return [ordered]@{ folders = @('inputs', 'brand/fonts', 'tools'); files = [ordered]@{ 'AGENTS.md' = 'templates/notes.md'; '.env.example' = 'templates/notes.md' }; tools = @('tools/run.ps1', 'tools/tests/t.py') } }
  $t = Demo-Team 'demo'; $t.studio = Demo-Studio
  $d = Write-Pack (Join-Path $tmp 'faults') 'demo' $t; Add-ToolFiles $d
  $r = Test-TeamPack $d
  Check 'a pack with a studio validates, no warnings' ((@($r.errors) + @($r.warnings)) -join ' || ') ''
  $addFiles = { param($d) Add-ToolFiles $d }
  Fault 'a tool that is not in the pack' "^demo/team\.json: studio\.tools\[2\]: 'tools/gone\.py' is missing in the pack" { param($t) $t.studio = Demo-Studio; $t.studio.tools += 'tools/gone.py' } $addFiles
  Fault 'a template that is not in the pack' "^demo/team\.json: studio\.files\.x\.md: 'templates/gone\.md' is missing in the pack" { param($t) $t.studio = Demo-Studio; $t.studio.files['x.md'] = 'templates/gone.md' } $addFiles
  foreach ($bad in @('../out.md', 'a/../../b', 'C:\x.md', '\x.md', '.git/hooks/pre-commit', 'a/.GIT./config', 'git~1/config', 'a//b', ' x.md')) {
    Fault "a destination outside the studio: '$bad'" '^demo/team\.json: studio\.files\..*use a relative path' { param($t) $t.studio = Demo-Studio; $t.studio.files[$bad] = 'templates/notes.md' }.GetNewClosure() $addFiles
  }
  Fault 'a pack never writes .env' '^demo/team\.json: studio\.files\..*never writes a \.env file' { param($t) $t.studio = Demo-Studio; $t.studio.files['.env'] = 'templates/notes.md' } $addFiles
  Fault 'one destination twice' "^demo/team\.json: studio\.tools\[0\]: 'tools/run\.ps1' is listed twice" { param($t) $t.studio = Demo-Studio; $t.studio.files['Tools\Run.ps1'] = 'templates/notes.md' } $addFiles
  Fault 'a source that leaves the pack' '^demo/team\.json: studio\.tools\[0\]: .*use a relative path' { param($t) $t.studio = @{ tools = @('../demo/team.json') } }
  Fault 'tools not a list' '^demo/team\.json: studio\.tools: use a list' { param($t) $t.studio = @{ tools = 'tools/run.ps1' } }
  Fault 'studio not an object' '^demo/team\.json: studio: must be an object' { param($t) $t.studio = @('tools/run.ps1') }
  $t = Demo-Team 'demo'; $t.studio = @{ tool = @() }
  Check 'an unknown studio key is a warning' ((Test-TeamPack (Write-Pack (Join-Path $tmp 'faults') 'demo' $t)).warnings -join ' || ') 'demo/team.json: studio.tool: unknown key (ignored)'

  Write-Host "`nrelay team install -Studio (temp studio folders)" -ForegroundColor Cyan
  function Studio-Results($rows) { return (@($rows | ForEach-Object { "$($_.to)=$($_.result)" }) -join ';') }
  $t = Demo-Team 'studied'; $t.studio = Demo-Studio
  $d = Write-Pack $userDir 'studied' $t; Add-ToolFiles $d
  $pk = Find-TeamPack 'studied' ''
  $st = Join-Path $tmp 'my studio'
  $rows = @(Install-TeamStudio $pk $st)
  Check 'an empty folder: folders, files and tools are new' (Studio-Results $rows) 'inputs/=new;brand/fonts/=new;tools/=new;AGENTS.md=new;.env.example=new;tools/run.ps1=new;tools/tests/t.py=new'
  Check 'the files arrived' "$(Test-Path (Join-Path $st 'tools\tests\t.py'))/$(Test-Path (Join-Path $st 'brand\fonts'))/$(Test-Path (Join-Path $st '.env'))" 'True/True/False'
  $same = 'AGENTS.md=up to date;.env.example=up to date;tools/run.ps1=up to date;tools/tests/t.py=up to date'
  Check 'again: every file up to date' (Studio-Results @(Install-TeamStudio $pk $st)) $same
  $tool = Join-Path $st 'tools\run.ps1'
  [IO.File]::WriteAllText($tool, [IO.File]::ReadAllText($tool).Replace("`n", "`r`n"), $utf8)
  Check 'line endings alone are no difference' (Studio-Results @(Install-TeamStudio $pk $st)) $same
  [IO.File]::WriteAllText($tool, "changed by hand`n", $utf8)
  $kept = 'AGENTS.md=up to date;.env.example=up to date;tools/run.ps1=differs, kept;tools/tests/t.py=up to date'
  Check 'a changed file is kept' (Studio-Results @(Install-TeamStudio $pk $st)) $kept
  $script:asked = @()
  Check 'and kept when the answer is no' (Studio-Results @(Install-TeamStudio $pk $st -Ask { param($f) $script:asked += $f; $false })) $kept
  Check 'it asked about that file only' ($script:asked -join ',') 'tools/run.ps1'
  Check 'the hand edit is still there' ([IO.File]::ReadAllText($tool)) "changed by hand`n"
  $rows = @(Install-TeamStudio $pk $st -Ask { param($f) $true })
  $row = @($rows | Where-Object { $_.to -eq 'tools/run.ps1' })[0]
  Check 'yes: overwritten' "$($row.result)/$([IO.File]::ReadAllText($tool).StartsWith('line one'))" 'overwritten/True'
  Check 'the old copy is kept under the backups folder' "$($row.backup.StartsWith((Join-Path $tmp 'studio')))/$([IO.File]::ReadAllText($row.backup).Trim())" 'True/changed by hand'
  [IO.File]::WriteAllText($tool, "changed again`n", $utf8)
  $rows = @(Install-TeamStudio $pk $st -Force -Ask { param($f) throw 'asked with -Force' })
  Check '-Force overwrites without asking' (@($rows | Where-Object { $_.result -eq 'overwritten' } | ForEach-Object { $_.to }) -join ',') 'tools/run.ps1'
  $shown = (Format-StudioShow $pk '') -join "`n"
  Check 'show lists the tools' "$($shown -match 'tools/run\.ps1')/$($shown -match 'tools/tests/t\.py')/$($shown -match 'installed')" 'True/True/False'
  [IO.File]::WriteAllText($tool, "changed`n", $utf8); Remove-Item (Join-Path $st 'AGENTS.md')
  $shown = (Format-StudioShow $pk $st) -join "`n"
  Check 'show -Studio says each file''s state' "$($shown -match 'tools/run\.ps1 : differs')/$($shown -match 'tools/tests/t\.py : installed')/$($shown -match 'AGENTS\.md : not installed')" 'True/True/True'
  Throws-Re 'a file where a folder must be: nothing is written' 'is a file, not a folder. Nothing was written to the studio' {
    $x = Join-Path $tmp 'blocked-studio'; New-Item -ItemType Directory $x -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $x 'tools'), 'x', $utf8); Install-TeamStudio $pk $x }
  Check 'indeed nothing' (@(Get-ChildItem (Join-Path $tmp 'blocked-studio') -Force).Count) 1
  Throws-Re 'a folder where a file must be' 'is a folder, not a file' {
    $x = Join-Path $tmp 'blocked-2'; New-Item -ItemType Directory (Join-Path $x 'AGENTS.md') -Force | Out-Null; Install-TeamStudio $pk $x }
  Throws-Re 'the studio can''t be the pack folder' 'inside the pack itself' { Install-TeamStudio $pk (Join-Path $d 'studio') }
  Throws-Re 'a pack without a studio says so' "Team 'skilled' has no studio files" { Install-TeamStudio (Find-TeamPack 'skilled' '') $st }
  $t = Demo-Team 'brokenstudio'; $t.studio = @{ tools = @('tools/gone.ps1') }
  [void](Write-Pack $userDir 'brokenstudio' $t)
  $x = Join-Path $tmp 'never-made'
  Throws-Re 'a broken tools entry stops the install with a clear message' "studio\.tools\[0\]: 'tools/gone\.ps1' is missing in the pack; nothing was installed" { Install-TeamStudio (Find-TeamPack 'brokenstudio' '') $x }
  Check 'and makes no folder' (Test-Path $x) 'False'
  Check 'the pack still loads as a team (studio problems never stop a relay)' (Get-PackHardError (Find-TeamPack 'brokenstudio' '')) ''

  if (Test-Path (Join-Path $root 'teams\video\tools')) {
    $v = Find-TeamPack 'video' ''
    $vs = Join-Path $tmp 'video-studio-new'
    $rows = @(Install-TeamStudio $v $vs)
    Check 'video: a new studio gets every file as new' (@($rows | Where-Object { $_.result -ne 'new' }).Count) 0
    $need = @('AGENTS.md', 'CLAUDE.md', '.gitignore', '.env.example', 'brand\voice.md', 'inputs\_template\brief.md', 'tools\render-final.ps1', 'tools\words-to-phrases.py', 'tools\cartesia-tts.py', 'tools\tests\test_cartesia_tts.py', 'work', 'exports', 'references')
    Check 'video: with all the SOP expects' (@($need | Where-Object { -not (Test-Path (Join-Path $vs $_)) }) -join ',') ''
    Check 'video again: all up to date' (@(Install-TeamStudio $v $vs | Where-Object { $_.result -ne 'up to date' }).Count) 0
    # The SOP's own commands, run from the new studio (no keys: --help and --dry-run send nothing).
    $py = [bool](Get-Command python -ErrorAction SilentlyContinue)
    if ($py) { $py = ("$(cmd /c 'python -c "print(1)" 2>nul')" -eq '1') }   # not the Store's placeholder
    if ($py) {
      [IO.File]::WriteAllText((Join-Path $vs 'work\s.md'), "# s`n`n``````voice`nHello there.`n```````n", $utf8)
      $oldPyc = $env:PYTHONDONTWRITEBYTECODE; $env:PYTHONDONTWRITEBYTECODE = '1'
      Push-Location $vs
      try {
        foreach ($c in @('tools/words-to-phrases.py --help', 'tools/cartesia-tts.py --help', 'tools/cartesia-tts.py work/s.md --dry-run', '-m unittest discover -s tools/tests')) {
          cmd /c "python $c >nul 2>&1"
          Check "video: 'python $c' works in the new studio" $LASTEXITCODE 0
        }
      } finally { Pop-Location; $env:PYTHONDONTWRITEBYTECODE = $oldPyc }
    } else { Write-Host '  skip the studio python commands (no python here)' -ForegroundColor Yellow }
    Check 'video: a pack copy still validates its studio' (@((Get-StudioPlan (Read-JsonUtf8 (Join-Path (New-TeamPack 'video-copy' 'video' $userDir '') 'team.json')) (Join-Path $userDir 'video-copy')).errors).Count) 0
  }
  $script:skillDirsOverride = $null

  Write-Host "`nT-057 golden: the built-in packs validate as they did before rtp/1 (A1)" -ForegroundColor Cyan
  $golden = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\packs-validate-golden.json')) | ConvertFrom-Json
  $v2 = @('protocol', 'license', 'repository', 'homepage', 'authors', 'keywords', 'engines', 'provides', 'accepts', 'needs', 'requires')
  function Show-Result($r) { return "E: $(@($r.errors) -join ' || ') | W: $(@($r.warnings | Where-Object { $_ -notmatch ': skipped: ' }) -join ' || ')" }
  foreach ($pn in @('coding', 'video', 'marketing', '_template')) {
    $src = Join-Path $root "teams\$pn"
    if (-not (Test-Path -LiteralPath $src)) { continue }   # the kit ships coding and the template
    $want = Show-Result $golden.$pn
    Check "$($pn): with the new fields" (Show-Result (Test-TeamPack $src)) $want
    $old = Join-Path $tmp "v1\$pn"; if (Test-Path $old) { Remove-Item -Recurse -Force $old }
    Copy-PackTree $src $old
    $j = [IO.File]::ReadAllText((Join-Path $old 'team.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($k in @($j.PSObject.Properties.Name)) { if ($v2 -ccontains $k -or ($k -like '_use_*' -and $v2 -ccontains $k.Substring(5))) { $j.PSObject.Properties.Remove($k) } }
    [IO.File]::WriteAllText((Join-Path $old 'team.json'), (ConvertTo-Json -InputObject $j -Depth 20), $utf8)
    Check "$($pn): without them (a version 1 pack)" (Show-Result (Test-TeamPack $old)) $want
  }
  foreach ($pn in @('coding', 'video', 'marketing')) {
    if (-not (Test-Path -LiteralPath (Join-Path $root "teams\$pn"))) { continue }
    $j = Read-JsonUtf8 (Join-Path $root "teams\$pn\team.json")
    Check "$($pn): speaks rtp/1, needs relay >=0.6.0, says what it provides" "$($j.protocol)|$($j.engines.relay)|$([bool]@($j.provides).Count)|$([bool]$j.license)" 'rtp/1|>=0.6.0|True|True'
  }

  Write-Host "`nT-057 one fault each: protocol, metadata, engines, requires (A2)" -ForegroundColor Cyan
  function Tool-Fault([string]$name, [string]$pattern, $tool) {
    Fault $name $pattern { param($t) $t.requires = [ordered]@{ tools = @($tool) } }.GetNewClosure()
  }
  Fault 'rtp/2' "^demo/team\.json: protocol: 'rtp/2' needs a newer relay \(this one speaks rtp/1\)" { param($t) $t.protocol = 'rtp/2' }
  Fault 'protocol foo' "^demo/team\.json: protocol: 'foo': use rtp/1" { param($t) $t.protocol = 'foo' }
  Fault 'range >=1.2' "^demo/team\.json: engines\.relay: '>=1\.2'" { param($t) $t.engines = @{ relay = '>=1.2' } }
  Fault 'range with a pre-release' "^demo/team\.json: engines\.relay: '\^1\.2\.3-beta'" { param($t) $t.engines = @{ relay = '^1.2.3-beta' } }
  Fault 'relay outside the range' '^demo/team\.json: engines\.relay: needs relay >=99\.0\.0; this relay is \d' { param($t) $t.engines = @{ relay = '>=99.0.0' } }
  Fault 'capability name' "^demo/team\.json: provides\[0\]: 'Bad_Name'" { param($t) $t.provides = @('Bad_Name') }
  Fault 'capability twice' "^demo/team\.json: provides\[1\]: 'ad-copy' is listed twice" { param($t) $t.provides = @('ad-copy', 'ad-copy') }
  Fault 'accepts without a kind' '^demo/team\.json: accepts\[0\]\.kind: ' { param($t) $t.accepts = @(@{ inputs = @('a brief') }) }
  Fault 'accepts with an unknown key' '^demo/team\.json: accepts\[0\]\.when: unknown key' { param($t) $t.accepts = @([ordered]@{ kind = 'ad-copy'; when = 'now' }) }
  Tool-Fault 'a tool with no source' 'requires\.tools\[0\]: give exactly one of exe, npm or pip' @{ name = 'x' }
  Tool-Fault 'a tool with two' 'requires\.tools\[0\]: give exactly one of exe, npm or pip' @{ name = 'x'; exe = 'x'; npm = 'x' }
  Tool-Fault 'exe with a command in it' "requires\.tools\[0\]\.exe: 'x & del \*'" @{ name = 'x'; exe = 'x & del *'; manual = 'm' }
  Tool-Fault 'exe with ..' 'requires\.tools\[0\]\.exe: ' @{ name = 'x'; exe = '..\x'; manual = 'm' }
  Tool-Fault 'exe with a drive' 'requires\.tools\[0\]\.exe: ' @{ name = 'x'; exe = 'C:\x.exe'; manual = 'm' }
  Tool-Fault 'versionArg -c' 'requires\.tools\[0\]\.versionArg: use one of' @{ name = 'x'; exe = 'x'; versionArg = '-c "x"'; manual = 'm' }
  Tool-Fault 'versionArg with ;' 'requires\.tools\[0\]\.versionArg: use one of' @{ name = 'x'; exe = 'x'; versionArg = '--version; rm'; manual = 'm' }
  Tool-Fault 'install manager curl' 'requires\.tools\[0\]\.install\.windows: use "<manager>:<id>"' @{ name = 'x'; exe = 'x'; install = @{ windows = 'curl:evil' } }
  Tool-Fault 'install id a;b' "requires\.tools\[0\]\.install\.windows: 'a;b': a package id only" @{ name = 'x'; exe = 'x'; install = @{ windows = 'winget:a;b' } }
  Tool-Fault 'install key win' 'requires\.tools\[0\]\.install\.win: unknown key' @{ name = 'x'; exe = 'x'; install = @{ win = 'winget:a' } }
  Tool-Fault 'unknown key in a tool: an error' 'requires\.tools\[0\]\.script: unknown key' @{ name = 'x'; exe = 'x'; manual = 'm'; script = 'boom.ps1' }
  Fault 'unknown key in requires: an error' '^demo/team\.json: requires\.script: unknown key' { param($t) $t.requires = @{ script = 'boom.ps1' } }
  Fault 'env name in lower case' '^demo/team\.json: requires\.env\[0\]\.name: ' { param($t) $t.requires = @{ env = @(@{ name = 'lower' }) } }
  Fault 'unknown agent' "^demo/team\.json: requires\.agents\[0\]: unknown agent 'bard'" { param($t) $t.requires = @{ agents = @('bard') } }
  Fault 'unknown system' "^demo/team\.json: requires\.os\[0\]: unknown system 'dos'" { param($t) $t.requires = @{ os = @('dos') } }
  $script:relayVersionOverride = ''
  $d = Write-Pack (Join-Path $tmp 'faults') 'demo' (& { $t = Demo-Team 'demo'; $t.engines = @{ relay = '>=99.0.0' }; $t })
  $r = Test-TeamPack $d
  Check 'no VERSION file: a warning, not an error, and the pack loads' "$(@($r.errors).Count)|$([bool](@($r.warnings) -match 'engines\.relay: this relay''s version is unknown'))|[$(Get-PackEngineError (Read-JsonUtf8 (Join-Path $d 'team.json')))]" '0|True|[]'
  Remove-Variable -Name relayVersionOverride -Scope Script
  $script:teamDirsOverride = @{ user = $userDir; 'built-in' = $builtDir }
  $null = Write-Pack $builtDir 'future' (& { $t = Demo-Team 'future'; $t.protocol = 'rtp/2'; $t })
  $entry = @(Get-TeamCatalog $Folder $null | Where-Object { $_.name -eq 'future' })[0]
  Check 'a newer protocol: listed as broken' ([bool]($entry.error -match 'needs a newer relay')) 'True'
  Throws-Re '... and a run of it does not start' 'needs a newer relay' { Set-RunTeam 'future' }
  Remove-Item -Recurse -Force (Join-Path $builtDir 'future')

  Write-Host "`nT-057 audit: what a pack folder may hold (A9)" -ForegroundColor Cyan
  function File-Fault([string]$name, [string]$pattern, [string]$rel, $content = 'x') {
    Fault $name $pattern $null { param($d)
      $p = Join-Path $d $rel; New-Item -ItemType Directory -Path (Split-Path $p -Parent) -Force | Out-Null
      if ($content -is [byte[]]) { [IO.File]::WriteAllBytes($p, $content) } else { [IO.File]::WriteAllText($p, [string]$content, $utf8) } }.GetNewClosure()
  }
  File-Fault 'a program' '^demo/tools/run\.exe: executable: ' 'tools/run.exe'
  File-Fault 'a .env' '^demo/\.env: secret: ' '.env' 'A=1'
  File-Fault 'a .env.local' '^demo/\.env\.local: secret: ' '.env.local' 'A=1'
  File-Fault 'a .pem' '^demo/tools/secrets\.pem: secret: ' 'tools/secrets.pem'
  File-Fault 'a file over 1 MB' '^demo/assets/big\.bin: size: over 1 MB' 'assets/big.bin' (New-Object byte[] (1572864))
  File-Fault 'a .ps1 that is not ASCII: the line' '^demo/tools/a\.ps1: text: line 2 is not ASCII' 'tools/a.ps1' ("# ok`n# caf" + [char]0x00E9 + "`n")
  Fault 'a pack over 5 MB' '^demo/team\.json: size: the pack is over 5 MB' $null { param($d)
    foreach ($i in 1..6) { [IO.File]::WriteAllBytes((Join-Path $d "part$i.bin"), (New-Object byte[] (900KB))) } }
  $outside = Join-Path $tmp 'outside'; New-Item -ItemType Directory $outside -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $outside 'real.exe'), 'x', $utf8)
  Fault 'a junction: said, never followed' '^demo/linked: link: ' $null { param($d) New-Item -ItemType Junction -Path (Join-Path $d 'linked') -Target $outside | Out-Null }
  (Get-Item -LiteralPath (Join-Path $tmp 'faults\demo\linked') -Force).Delete()   # the link only, never its target
  $d = Write-Pack (Join-Path $tmp 'faults') 'demo'
  foreach ($sub in @('tools\__pycache__', 'tools\lib\__pycache__', 'node_modules')) { New-Item -ItemType Directory (Join-Path $d $sub) -Force | Out-Null; [IO.File]::WriteAllText((Join-Path $d "$sub\x.exe"), 'x', $utf8) }
  [IO.File]::WriteAllText((Join-Path $d '.env.example'), "API_KEY=`r`n", $utf8)
  $r = Test-TeamPack $d
  Check 'caches: one warning each, no error; .env.example is fine' "$(@($r.errors).Count)|$((@($r.warnings | ForEach-Object { ($_ -split ':')[0] }) | Sort-Object) -join ',')" '0|demo/node_modules,demo/tools/__pycache__'

  # The relay's own secret rules (file text) apply too: what 'relay team validate' runs with.
  foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Find-Secrets' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
  $fake = 'AKIA' + 'ABCDEFGHIJKLMNOP'   # (built here, so this file holds no key-shaped text)
  $folderBefore = $Folder
  File-Fault 'a key in a text file' '^demo/tools/notes\.txt: secret: looks like it holds an AWS key' 'tools/notes.txt' "key = $fake"
  File-Fault 'a key in .env.example' '^demo/\.env\.example: secret: looks like it holds an AWS key' '.env.example' "K=$fake"
  File-Fault 'credentials.json (the relay''s names)' '^demo/credentials\.json: secret: ' 'credentials.json' '{}'
  Check 'the folder the relay was in is left as it was' $Folder $folderBefore
  Remove-Item function:Find-Secrets

  Write-Host "`nThe relay team command (a real child process)" -ForegroundColor Cyan
  $script:teamDirsOverride = $null
  $cli = Join-Path $tmp 'cli-project'; New-Item -ItemType Directory $cli -Force | Out-Null
  function Invoke-TeamCli([string[]]$a) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'ai-relay.ps1') @a
    return @{ code = $LASTEXITCODE; out = (@($out) -join "`n") }
  }
  $r = Invoke-TeamCli @('-TeamCmd', 'list', '-Json', '-Folder', $cli)
  Check 'list -Json exits 0' $r.code 0
  Check 'stdout is one JSON array and nothing else' "$($r.out.Trim().StartsWith('['))/$($r.out.Trim().EndsWith(']'))/$(@($r.out.Trim() -split "`n").Count)" 'True/True/1'
  $list = @($r.out | ConvertFrom-Json); $list = @($list | ForEach-Object { $_ })
  Check 'it lists coding' ([bool](@($list | Where-Object { $_.name -eq 'coding' }).Count)) 'True'
  foreach ($n in @('marketing', 'video')) {
    if (Test-Path (Join-Path $root "teams\$n\team.json")) { Check "it lists $n" ([bool](@($list | Where-Object { $_.name -eq $n }).Count)) 'True' }
  }
  $c = @($list | Where-Object { $_.name -eq 'coding' })[0]
  Check 'roles carry agent, effort, kind, once and judge' (@($c.roles[0].PSObject.Properties.Name) -join ',') 'role,agent,effort,kind,once,judge'
  $r = Invoke-TeamCli @('-TeamCmd', 'new', '-TeamArg', 'one-role', '-Project', '-Folder', $cli)
  Check 'new -Project scaffolds into the project' "$($r.code)/$(Test-Path (Join-Path $cli '.ai\teams\one-role\GUIDE.md'))" '0/True'
  $r = Invoke-TeamCli @('-TeamCmd', 'list', '-Json', '-Folder', $cli)
  $list = @($r.out | ConvertFrom-Json); $list = @($list | ForEach-Object { $_ })
  Check 'and list shows it as a project team' (@($list | Where-Object { $_.name -eq 'one-role' })[0].source) 'project'
  $d = Write-Pack (Join-Path $cli '.ai\teams') 'solo' $(
    $t = Demo-Team 'solo'; $t.description = "caf$([char]0xE9) team"; $t)
  $r = Invoke-TeamCli @('-TeamCmd', 'list', '-Json', '-Folder', $cli)
  $list = @($r.out | ConvertFrom-Json); $list = @($list | ForEach-Object { $_ })
  $s = @($list | Where-Object { $_.name -eq 'solo' })[0]
  Check 'roles are an array; non-ASCII survives as \u escapes' "$($r.out -match '"roles":\[\{"role":"maker"')/$($s.description -eq "caf$([char]0xE9) team")/$(-not ($r.out -match '[^\x00-\x7F]'))" 'True/True/True'
  $j = ConvertTo-TeamListJson @(@{ name = 'x'; source = 'user'; path = 'p'; description = ''; roles = @(); shadows = @(); error = 'boom' })
  Check 'one broken team is still an array, with empty roles' "$($j.StartsWith('[{'))/$($j.EndsWith('}]'))/$($j.Contains('"roles":[]'))" 'True/True/True'
  $r = Invoke-TeamCli @('-TeamCmd', 'validate', '-TeamArg', (Join-Path $cli '.ai\teams\one-role'))
  Check 'validate exits 1 on errors and says which' "$($r.code)/$($r.out -match 'one-role/team\.json: text: \d+ TODOs left')" '1/True'
  $r = Invoke-TeamCli @('-TeamCmd', 'validate', '-TeamArg', 'solo', '-Folder', $cli)
  Check 'validate by name finds a project pack; exit 0 when fine' $r.code 0
  $r = Invoke-TeamCli @('-TeamCmd', 'show', '-TeamArg', 'solo', '-Folder', $cli)
  Check 'show names the source, the roles and the guide' "$($r.code)/$($r.out -match 'source  : project')/$($r.out -match '\n\s+maker\s+build')/$($r.out -match 'GUIDE\.md')" '0/True/True/True'
  $r = Invoke-TeamCli @('-TeamCmd', 'show', '-TeamArg', 'nobody', '-Folder', $cli)
  Check 'show of an unknown team exits 1' $r.code 1
  $r = Invoke-TeamCli @('-TeamCmd', 'frobnicate')
  Check 'an unknown team command exits 1 with the usage' "$($r.code)/$($r.out -match 'relay team list')" '1/True'
  Check 'no relay files were made in the project' (Test-Path (Join-Path $cli '.ai\relay')) 'False'

  # -Studio through the real command. These packs have no skills, so the child never writes the user's skill folders,
  # and nothing differs-and-is-overwritten (no backups); -NonInteractive means nobody is asked.
  $d = Write-Pack (Join-Path $cli '.ai\teams') 'studied' $(
    $t = Demo-Team 'studied'; $t.studio = [ordered]@{ tools = @('tools/run.ps1') }; $t)
  New-Item -ItemType Directory (Join-Path $d 'tools') -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'tools\run.ps1'), "'run'`n", $utf8)
  function Invoke-StudioCli([string[]]$a) {
    $out = & powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $root 'ai-relay.ps1') @a
    return @{ code = $LASTEXITCODE; out = (@($out) -join "`n") }
  }
  Push-Location $cli
  try {
    $r = Invoke-StudioCli @('-TeamCmd', 'install', '-TeamArg', 'studied', '-Folder', $cli)
    Check 'install without -Studio puts no studio files anywhere' "$($r.code)/$(Test-Path (Join-Path $cli 'tools'))/$($r.out -match 'tools/run\.ps1')" '0/False/False'
    $r = Invoke-StudioCli @('-TeamCmd', 'show', '-TeamArg', 'studied', '-Folder', $cli)
    Check 'show (no folder) lists the tools' "$($r.code)/$($r.out -match 'tools/run\.ps1')" '0/True'
    $r = Invoke-StudioCli @('-TeamCmd', 'install', '-TeamArg', 'studied', '-Studio', 'my studio', '-Folder', $cli)
    Check 'install -Studio (a relative path with a space) exits 0' "$($r.code)/$($r.out -match 'new\s+tools/run\.ps1')/$(Test-Path (Join-Path $cli 'my studio\tools\run.ps1'))" '0/True/True'
    [IO.File]::WriteAllText((Join-Path $cli 'my studio\tools\run.ps1'), "'mine'`n", $utf8)
    $r = Invoke-StudioCli @('-TeamCmd', 'install', '-TeamArg', 'studied', '-Studio', 'my studio', '-Folder', $cli)
    Check 'non-interactive: differs, kept, exit 0' "$($r.code)/$($r.out -match 'differs, kept\s+tools/run\.ps1')/$([IO.File]::ReadAllText((Join-Path $cli 'my studio\tools\run.ps1')).Trim())" "0/True/'mine'"
    $r = Invoke-StudioCli @('-TeamCmd', 'show', '-TeamArg', 'studied', '-Studio', 'my studio', '-Folder', $cli)
    Check 'show -Studio says it differs' "$($r.code)/$($r.out -match 'tools/run\.ps1 : differs')" '0/True'
    $r = Invoke-StudioCli @('-TeamCmd', 'install', '-TeamArg', 'solo', '-Studio', 'other', '-Folder', $cli)
    Check 'a team without a studio: exit 1, nothing made' "$($r.code)/$($r.out -match 'has no studio files')/$(Test-Path (Join-Path $cli 'other'))" '1/True/False'
    $r = Invoke-StudioCli @('-TeamCmd', 'install', '-TeamArg', 'solo', '-Folder', $cli)
    Check 'without -Studio: as before' "$($r.code)/$($r.out.Trim())" "0/Team 'solo' has no skills to install."
    $r = Invoke-StudioCli @('-TeamCmd', 'list', '-Studio', 'x', '-Folder', $cli)
    Check '-Studio with another command is refused' "$($r.code)/$($r.out -match 'show'' and ''install'' only')" '1/True'
    $r = Invoke-StudioCli @('-Studio', 'x', '-Folder', $cli, '-Goal', 'g')
    Check '-Studio without a team command starts no relay' "$($r.code)/$(Test-Path (Join-Path $cli '.ai\relay'))" '1/False'
  } finally { Pop-Location }
} finally {
  $script:teamDirsOverride = $null; $script:skillDirsOverride = $null
  Set-Location $root
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host ("`n{0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
