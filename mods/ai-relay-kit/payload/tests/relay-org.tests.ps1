# Tests for org.md (T-034, D-063): relay-org.ps1, the stage message and 'relay org'.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-org.tests.ps1
# No Pester needed. USERPROFILE points at a fake home for the whole suite, so the user's own ~\.agents\org.md is never
# read or written. The marketing and video checks run only where those packs exist (the kit ships only coding).
$ErrorActionPreference = 'Stop'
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
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($f.Name -in @('Default-Of', 'Get-Team', 'Set-RunTeam', 'Stage-Message')) { . ([scriptblock]::Create($f.Extent.Text)) }
}
$bc = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:builtinCoding' }, $true)
. ([scriptblock]::Create($bc.Extent.Text))

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-org-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$fakeHome = Join-Path $tmp 'home'; $Folder = Join-Path $tmp 'my proj'
# The fake home needs AppData\Local, or a child PowerShell caches into it somewhere else.
foreach ($d in @((Join-Path $fakeHome '.agents'), (Join-Path $fakeHome 'AppData\Local'), (Join-Path $Folder '.ai'))) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$script:defaults = $null
$machine = Join-Path $fakeHome '.agents\org.md'; $project = Join-Path $Folder '.ai\org.md'
function Put-Org([string]$path, [string[]]$lines) { [IO.File]::WriteAllText($path, ($lines -join "`r`n"), $utf8) }
function No-Org { Remove-Item $machine, $project -Force -ErrorAction SilentlyContinue }
$template = Join-Path $root 'teams\_template\org.md'
$oldHome = $env:USERPROFILE

try {
  $env:USERPROFILE = $fakeHome
  $script:teamDirsOverride = @{ user = (Join-Path $tmp 'no-user-packs'); 'built-in' = (Join-Path $root 'teams') }

  Write-Host "`nThe template" -ForegroundColor Cyan
  $tt = [IO.File]::ReadAllText($template)
  Check 'the six headings, in order' ((@(Get-MarkdownSections ([regex]::Replace($tt, '(?s)<!--.*?-->', ''))) | ForEach-Object { $_.heading }) -join ' / ') 'Company / People / Brand and tone / Compliance / Reporting / Never without a human'
  $o = ConvertFrom-OrgText $tt
  Check 'its <...> parts count as not filled in' "$($o.approvers.Count) [$($o.tone)]" '0 []'
  Check 'its never list is usable as it is' "$(@($o.never).Count) $($o.never[0])" '4 Publish or post anything outside this computer'
  Check 'ASCII, and no e-mail address or user path' "$([bool]($tt -match '[^\x00-\x7F]'))|$([bool]($tt -match '\S@\S+\.\w|[A-Za-z]:\\Users\\'))" 'False|False'

  Write-Host "`nReading" -ForegroundColor Cyan
  $o = ConvertFrom-OrgText (@('# org', '<!-- ## Never without a human', '- from a comment -->', '## Company', '- not a rule', '## People',
    '- coding: owner Sam, approves Alex', '- **Marketing**: approves Jo, the brand lead; owner Max', '- video: owner Kim', '- research: Approve: Ren.', '- docs: owner <name>, approves <name>',
    '## Brand and tone', '', '### voice', '- Plain and   friendly.', 'Second line.',
    '## Never without a human', 'Posting on social media', '', '- Spend money', '  over the budget', '- delete data', 'that cannot be restored',
    '1. Sign a contract', '- <your own rule>', '```', '```', '### More', '* Share keys') -join "`n")
  Check 'never: bullets, numbers, plain lines and wrapped items; comments, headings, placeholders out' (@($o.never) -join ' / ') 'Posting on social media / Spend money over the budget / delete data that cannot be restored / Sign a contract / Share keys'
  Check 'approvers per team; none where there is no approver' ((@($o.approvers.Keys | Sort-Object) | ForEach-Object { "$_=$($o.approvers[$_])" }) -join ' / ') 'coding=Alex / marketing=Jo, the brand lead / research=Ren'
  Check 'tone: the first line of the section' $o.tone 'Plain and friendly.'
  Check 'an empty file has nothing' "$(@((ConvertFrom-OrgText '').never).Count) $((ConvertFrom-OrgText '').approvers.Count)" '0 0'

  Write-Host "`nFiles and merging" -ForegroundColor Cyan
  Check 'the two paths, under USERPROFILE and the project' "$((Get-OrgPaths $Folder).machine)|$((Get-OrgPaths $Folder).project)" "$machine|$project"
  No-Org
  Check 'no org.md: no rules, no line, no short form' "$($null -eq (Get-OrgRules $Folder))|$(Get-OrgLine 'coding' $Folder)|$(@(Format-OrgShort $null 'coding').Count)" 'True||0'
  Put-Org $machine @('## People', '- coding: approves Alex', '- video: approves Vic', '## Brand and tone', 'Machine tone', '## Never without a human', '- Publish', '- Spend money')
  $s = @(Format-OrgShort (Get-OrgRules $Folder) 'coding')
  Check 'machine only' ($s -join "`n") (@('Company rules (org.md; the team charter, the project and the task win where they differ, except this never-without-a-human list):',
    '- Publish;', '- Spend money.', 'Approver for team coding: Alex.', 'Brand and tone: Machine tone.', "Full rules: $machine") -join "`n")
  Check 'a team with no People line gets no approver line' (@(Format-OrgShort (Get-OrgRules $Folder) 'research') -match '^Approver').Count '0'
  Remove-Item $machine
  Put-Org $project @('## Never without a human', '- Deploy')
  $s = @(Format-OrgShort (Get-OrgRules $Folder) 'coding')
  Check 'project only' ($s -join '|') "Company rules (org.md; the team charter, the project and the task win where they differ, except this never-without-a-human list):|- Deploy.|Full rules: $project"
  Put-Org $machine @('## People', '- coding: approves Alex', '- video: approves Vic', '## Brand and tone', 'Machine tone', '## Never without a human', '- Publish', '- Spend money')
  Put-Org $project @('## People', '- coding: approves Pat', '- video: owner Lee', '## Brand and tone', 'Project tone.', '## Never without a human', '- spend money.', '- Deploy')
  $r = Get-OrgRules $Folder
  Check 'both: the never lists add up, without doubles' (@($r.never) -join ' / ') 'Publish / Spend money / Deploy'
  Check 'both: the project''s approver wins; one it does not name stays' "$($r.approvers['coding'])/$($r.approvers['video'])" 'Pat/Vic'
  Check 'both: one tone line, the project''s' (@(Format-OrgShort $r 'coding') -match '^Brand and tone' -join '|') 'Brand and tone: Project tone.'
  Check 'both: both paths' (@(Format-OrgShort $r 'coding'))[-1] "Full rules: $machine, $project"
  No-Org
  Put-Org $project @('## Company', 'We make things.')
  Check 'a file without any of the short parts still names itself' (@(Format-OrgShort (Get-OrgRules $Folder) 'coding') -join '|') "Company rules (org.md; the team charter, the project and the task win where they differ).|Full rules: $project"

  Write-Host "`nThe 12-line limit" -ForegroundColor Cyan
  function Rules-With([int]$n) { return @{ files = @('M', 'P'); never = @(1..$n | ForEach-Object { "rule $_" }); approvers = @{ coding = 'Alex' }; tone = 'Plain'; problems = @() } }
  $bad = @()
  foreach ($n in @(1..45)) {
    $s = @(Format-OrgShort (Rules-With $n) 'coding')
    $all = $s -join ' '
    $whole = @(1..$n | Where-Object { $all -notmatch "- rule $_[;.]" }).Count
    if ($s.Count -gt 12 -or $whole) { $bad += "$n items: $($s.Count) lines, $whole missing" }
  }
  Check '1 to 45 never items: at most 12 lines, none cut' ($bad -join '; ') ''
  $s = @(Format-OrgShort (Rules-With 8) 'coding')
  Check '8 items: everything fits' "$($s.Count) $($s[-1])" '12 Full rules: M, P'
  $s = @(Format-OrgShort (Rules-With 9) 'coding')
  Check '9 items: the tone goes first, and it says there is more' "$($s.Count) $($s[-2]) $($s[-1])" '12 Approver for team coding: Alex. (more in M, P)'
  $s = @(Format-OrgShort (Rules-With 10) 'coding')
  Check '10 items: the list alone, whole' "$($s.Count) $($s[-2]) $($s[-1])" '12 - rule 10. (more in M, P)'
  $s = @(Format-OrgShort (Rules-With 23) 'coding')
  Check '23 items: they share lines' "$($s.Count -le 12) $($s[1])" 'True - rule 1; - rule 2; - rule 3;'
  $line = ((@(Format-OrgShort (Rules-With 3) 'coding') -join ' ') + '. ')
  Check 'in the stage message it is one line' "$([bool]($line -match "[`r`n]")) $($line.EndsWith('Full rules: M, P. '))" 'False True'

  Write-Host "`nA file that cannot be read" -ForegroundColor Cyan
  No-Org
  Put-Org $machine @('## Never without a human', '- Publish')
  $lock = [IO.File]::Open($machine, 'Open', 'Read', 'None')
  try {
    $r = Get-OrgRules $Folder
    Check 'no error: its path is named and the problem is kept' "$(@($r.problems).Count) $((@(Format-OrgShort $r 'coding'))[-1])" "1 Full rules: $machine"
  } finally { $lock.Close() }

  Write-Host "`nEncodings (tester)" -ForegroundColor Cyan
  No-Org
  # Windows PowerShell's '>' writes UTF-16; Notepad may add a UTF-8 BOM. A first-line heading must still be found.
  $word = "Caf$([char]0x00E9)"
  foreach ($enc in @([Text.Encoding]::Unicode, (New-Object System.Text.UTF8Encoding($true)))) {
    [IO.File]::WriteAllText($machine, "## Never without a human`r`n- $word`r`n", $enc)
    Check "a $($enc.WebName) file with a byte order mark is read" (@((Get-OrgRules $Folder).never) -join '|') $word
  }

  Write-Host "`nThe stage message (AC1, AC3)" -ForegroundColor Cyan
  $goalText = 'test goal'; $NoRulesCheck = $false
  $teams = @('coding') + @(@('marketing', 'video') | Where-Object { Test-Path (Join-Path $root "teams\$_\team.json") })
  # What Run-Stage built before T-034, written out: the golden form of every prompt without an org.md.
  function Before-T034([string]$team, [string]$role) {
    $job = if ($script:jobOf[$role]) { "Your job as the ${role}: $($script:jobOf[$role].TrimEnd('.')). " } else { '' }
    $charter = if ($team -eq 'coding') { '' } else { "Team charter: $(Join-Path $root "teams\$team\CHARTER.md") (read it first). " }
    return "Start your reply with one line naming the global rules you follow and your signature. " +
           "You are the $role in an automatic agent relay (team $team). $job$charter" +
           "Follow the Shared Project Protocol: read .ai/ first (bootstrap it if missing), " +
           "do only the $role part, then finish every end-of-session step (stop every server, watcher and background run you started and free their ports, STATE, HANDOFF for the next, one LOG line, commit). " +
           # T-052 (D-099): one sentence added to every stage prompt, right before the project goal (never copy the project).
           'Never copy the project folder or its node_modules to check something: use `git worktree add --detach <temp folder>` and `git worktree remove --force` it before you finish. ' +
           "Project goal: test goal. This stage: first pass. CTX. " +
           "As your very last action, after the commit, create the file .ai/relay/stage-3.done whose first line is your signature. Then stop."
  }
  function All-Prompts {
    $out = @()
    foreach ($t in $teams) {
      $script:Team = $t; Set-RunTeam $t
      $roles = @($script:teamRoles | ForEach-Object { [string]$_.role }) + 'refiner'
      foreach ($role in $roles) {
        $m = Stage-Message ([pscustomobject]@{ Role = $role }) 3 'first pass' 'next' 'CTX. ' '' ''
        $out += ,@{ team = $t; role = $role; msg = $m; want = (Before-T034 $t $role) }
      }
    }
    return $out
  }
  No-Org
  $p = @(All-Prompts)
  Check "no org.md: every prompt of $($teams -join ', ') is byte for byte as before" (@($p | Where-Object { $_.msg -cne $_.want } | ForEach-Object { "$($_.team)/$($_.role)" }) -join ' ') ''
  Check "... checked $($p.Count) prompts" ($p.Count -ge 5) 'True'
  Put-Org $machine @('## People', '- coding: approves Cody', '- marketing: approves Mara', '- video: approves Vic', '## Brand and tone', 'Plain', '## Never without a human', '- Publish', '- Spend money')
  Put-Org $project @('## Never without a human', '- Deploy')
  $who = @{ coding = 'Cody'; marketing = 'Mara'; video = 'Vic' }
  $p = @(All-Prompts)
  $bad = @()
  foreach ($x in $p) {
    $script:Team = $x.team; Set-RunTeam $x.team
    $org = Get-OrgLine $x.team $Folder
    # The old message with the org sentences put right before "Follow the Shared Project Protocol".
    $want = $x.want.Replace('Follow the Shared Project Protocol:', "${org}Follow the Shared Project Protocol:")
    if ($x.msg -cne $want -or $org -notmatch "Approver for team $($x.team): $($who[$x.team])\." -or
        $org -notmatch '- Publish; - Spend money; - Deploy\.' -or $org -match "[`r`n]" -or -not $org.Contains("Full rules: $machine, $project. ")) { $bad += "$($x.team)/$($x.role)" }
  }
  Check 'with org.md: every role of every team (coding and the refiner too) carries it, with its approver' ($bad -join ' ') ''
  $src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  Check 'one builder: only Run-Stage calls Stage-Message, so refiner and second opinion go through it' ([regex]::Matches($src, '(?m)(?<!function )\bStage-Message \$').Count) '1'
  Check 'the engine loads relay-org.ps1' ([bool]($src -match "\. \(Join-Path \`$PSScriptRoot 'relay-org\.ps1'\)")) 'True'

  Write-Host "`nrelay team new does not copy the org.md template" -ForegroundColor Cyan
  $made = New-TeamPack 'fresh' '' (Join-Path $tmp 'packs') ''
  Check 'the new pack has its team.json but no org.md' "$(Test-Path (Join-Path $made 'team.json')) $(Test-Path (Join-Path $made 'org.md'))" 'True False'

  Write-Host "`nrelay org (relay.cmd and the engine, under the fake home)" -ForegroundColor Cyan
  No-Org
  $cw = Join-Path $tmp 'cwd'
  New-Item -ItemType Directory -Path (Join-Path $fakeHome '.agents\protocol'), $cw -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $fakeHome '.agents\protocol\ai-relay.ps1'), "& '$((Join-Path $root 'ai-relay.ps1').Replace("'", "''"))' @args`r`nexit `$LASTEXITCODE`r`n")
  function Relay-Org([string[]]$words) {
    Push-Location $cw
    try { $out = (& (Join-Path $root 'bin\relay.cmd') @words) -join "`n"; $code = $LASTEXITCODE }
    finally { Pop-Location }
    return @{ code = $code; out = $out.Trim() }
  }
  $usage = 'Use: relay org show [-Folder X]   or   relay org init [-Project] [-Folder X]'
  foreach ($w in @(@('org'), @('org', 'shwo'), @('org', 'show', 'x'), @('org', 'init', 'project'), @('org', 'show', '-Project'), @('org', 'init', '-Bogus'), @('org', 'show', '-Folder'), @('org', '-Folder', $Folder))) {
    $r = Relay-Org $w
    Check "relay $($w -join ' '): the usage line, exit 1" "$($r.code) $($r.out)" "1 $usage"
  }
  $r = Relay-Org @('org', 'show', '-Folder', $Folder)
  Check 'show without any org.md says so and where they would be' "$($r.code) $([bool]($r.out -match 'No org\.md')) $($r.out.Contains($machine)) $($r.out.Contains($project))" '0 True True True'
  Check '... and creates nothing' "$(Test-Path $machine) $(Test-Path $project)" 'False False'
  $r = Relay-Org @('org', 'init')
  Check 'init creates the machine file from the template' "$($r.code) $($r.out.Contains("Created $machine")) $((Get-FileHash $machine).Hash -eq (Get-FileHash $template).Hash) $(Test-Path $project)" '0 True True False'
  [IO.File]::WriteAllText($machine, "## Never without a human`r`n- Mine`r`n", $utf8)
  $r = Relay-Org @('org', 'init')
  Check 'init again: refused, exit 1, the file as it was' "$($r.code) $($r.out.Contains('already there; nothing was changed')) $([IO.File]::ReadAllText($machine).Contains('- Mine'))" '1 True True'
  $r = Relay-Org @('org', 'init', '-Project', '-Folder', "$Folder\")
  Check 'init -Project -Folder (a space, a trailing backslash) writes .ai\org.md' "$($r.code) $(Test-Path $project)" '0 True'
  $r = Relay-Org @('org', 'init', '-Project', '-Folder', $Folder)
  Check '... and never overwrites it' "$($r.code) $($r.out.Contains('already there'))" '1 True'
  $p2 = Join-Path $tmp 'bare'; New-Item -ItemType Directory $p2 -Force | Out-Null
  $r = Relay-Org @('org', 'init', '-Folder', $p2, '-Project')
  Check 'a project without .ai gets one' "$($r.code) $(Test-Path (Join-Path $p2 '.ai\org.md'))" '0 True'
  [IO.File]::WriteAllText($project, "## People`r`n- coding: approves Pat`r`n## Never without a human`r`n- Deploy`r`n", $utf8)
  $r = Relay-Org @('org', 'show', '-Folder', $Folder)
  Check 'show: both files, then each team''s short form' "$($r.code) $($r.out.Contains("machine : $machine")) $($r.out.Contains("project : $project")) $([bool]($r.out -match 'team coding, every stage gets:')) $($r.out.Contains('Approver for team coding: Pat.')) $($r.out.Contains('- Mine;')) $($r.out.Contains('- Deploy.'))" '0 True True True True True True'
  if ($teams -contains 'video') { Check '... every team has its own block' ([bool]($r.out -match 'team video, every stage gets:')) 'True' }
  Push-Location $Folder
  try { $here = (& (Join-Path $root 'bin\relay.cmd') 'org' 'show') -join "`n" } finally { Pop-Location }
  Check 'without -Folder: the current folder' ([bool]$here.Contains("project : $project")) 'True'
  $r = Relay-Org @('org', 'show', '-Folder', (Join-Path $tmp 'nowhere'))
  Check 'a folder that is not there: exit 1' "$($r.code) $([bool]($r.out -match 'Folder not found'))" '1 True'
  # tester: a team that only this project has gets its own block, with the approver its People line names.
  $own = Join-Path $p2 '.ai\teams\research'
  New-Item -ItemType Directory -Path (Split-Path $own -Parent) -Force | Out-Null
  Copy-Item (Join-Path $root 'teams\coding') $own -Recurse
  $tj = Join-Path $own 'team.json'
  [IO.File]::WriteAllText($tj, ([IO.File]::ReadAllText($tj) -replace '"name"\s*:\s*"coding"', '"name": "research"'), $utf8)
  [IO.File]::WriteAllText((Join-Path $p2 '.ai\org.md'), "## People`r`n- research: approves Rae`r`n", $utf8)
  $r = Relay-Org @('org', 'show', '-Folder', $p2)
  Check 'show: a project''s own team has its block and approver' "$($r.code) $([bool]($r.out -match 'team research, every stage gets:')) $($r.out.Contains('Approver for team research: Rae.'))" '0 True True'
  Check 'the user''s own org.md was never the target' ([bool]($machine.StartsWith($tmp))) 'True'
}
finally {
  $env:USERPROFILE = $oldHome
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
