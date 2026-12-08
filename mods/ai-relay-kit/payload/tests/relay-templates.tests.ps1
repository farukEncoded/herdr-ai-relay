# Tests for our hc role templates (T-046, D-068, D-080): templates\*.md, relay-templates.ps1 and 'relay templates'.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-templates.tests.ps1
# No Pester needed. USERPROFILE points at a fake home and every install goes to a scratch folder, so the user's own
# ~\.config\herdr-core\templates is never written. No template is run and hc is not called (hc can't be pointed at a
# scratch folder: `hc templates` against the real folder is a by-hand step, see the task's Notes).
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}

. (Join-Path $root 'relay-templates.ps1')

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-tpl-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$fakeHome = Join-Path $tmp 'home'
foreach ($d in @((Join-Path $fakeHome '.agents\protocol'), (Join-Path $fakeHome 'AppData\Local'))) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$srcDir = Join-Path $root 'templates'
$oldHome = $env:USERPROFILE
$script = Join-Path $root 'relay-templates.ps1'
# The script as its own process with an empty stdin (so nobody can be asked), the way an agent would run it.
function Run-Script([string[]]$more) {
  $out = $null | & powershell -NoProfile -ExecutionPolicy Bypass -File $script @more 2>&1
  return [pscustomobject]@{ Code = $LASTEXITCODE; Text = (($out | ForEach-Object { "$_" }) -join "`n") }
}

try {
  $env:USERPROFILE = $fakeHome

  Write-Host "`nOur template files" -ForegroundColor Cyan
  $files = @(Get-ChildItem -LiteralPath $srcDir -Filter '*.md' -File | Sort-Object Name | ForEach-Object { $_.Name })
  Check 'reviewer.md and tester.md exist' ($files -join ',') 'reviewer.md,tester.md'
  foreach ($f in $files) {
    $p = Join-Path $srcDir $f
    Check "$f follows hc's format (name, description, command, body) and is ASCII" (@(Test-TemplateFile $p) -join '; ') ''
    $fm = Read-TemplateFrontmatter (Read-TemplateText $p)
    Check "$f name = file name" $fm['name'] ([IO.Path]::GetFileNameWithoutExtension($f))
    Check "$f command starts an agent that hc knows" ($fm['command'] -match '^(claude|codex)(\s|$)') $true
  }
  $rev = Read-TemplateText (Join-Path $srcDir 'reviewer.md')
  $tes = Read-TemplateText (Join-Path $srcDir 'tester.md')
  Check 'reviewer: read-only, reports with hc send' (($rev -match 'read-only') -and ($rev -match 'hc send')) $true
  Check 'reviewer: does not commit or start agents' (($rev -match 'do not commit') -and ($rev -match 'start other agents')) $true
  Check 'tester: reports bugs instead of fixing production code' ($tes -match 'Report bugs instead of fixing production code') $true

  Write-Host "`nThe format check itself" -ForegroundColor Cyan
  $bad = Join-Path $tmp 'bad'; New-Item -ItemType Directory -Path $bad -Force | Out-Null
  function Put-Bad([string]$name, [string]$text) { $p = Join-Path $bad $name; [IO.File]::WriteAllText($p, $text, $utf8); return $p }
  Check 'no frontmatter' (@(Test-TemplateFile (Put-Bad 'a.md' "just text`n")) -join ';') 'no frontmatter block (--- ... ---)'
  Check 'missing description' (@(Test-TemplateFile (Put-Bad 'b.md' "---`nname: b`ncommand: claude`n---`nbody`n")) -join ';') 'description is missing'
  Check 'missing command' (@(Test-TemplateFile (Put-Bad 'c.md' "---`nname: c`ndescription: x`n---`nbody`n")) -join ';') 'command is missing'
  Check 'name differs from the file name' (@(Test-TemplateFile (Put-Bad 'd.md' "---`nname: zz`ndescription: x`ncommand: claude`n---`nbody`n")) -join ';') "name 'zz' differs from the file name 'd'"
  Check 'codex without --no-daemon' (@(Test-TemplateFile (Put-Bad 'e.md' "---`nname: e`ndescription: x`ncommand: codex -m gpt`n---`nbody`n")) -join ';') 'a codex command needs --no-daemon (hc --skill)'
  Check 'codex with --no-daemon is fine' (@(Test-TemplateFile (Put-Bad 'f.md' "---`nname: f`ndescription: x`ncommand: codex --no-daemon`n---`nbody`n")) -join ';') ''
  Check 'empty body' (@(Test-TemplateFile (Put-Bad 'g.md' "---`nname: g`ndescription: x`ncommand: claude`n---`n`n")) -join ';') 'the body is empty'
  Check 'non-ASCII' (@(Test-TemplateFile (Put-Bad 'h.md' "---`nname: h`ndescription: caf$([char]0xE9)`ncommand: claude`n---`nbody`n")) -join ';') 'not ASCII'

  Write-Host "`nThe default folder" -ForegroundColor Cyan
  Check 'default target is ~\.config\herdr-core\templates' (Get-TemplateTarget) (Join-Path $fakeHome '.config\herdr-core\templates')
  Check 'an override wins' (Get-TemplateTarget 'D:\x') 'D:\x'

  Write-Host "`nList and install (functions)" -ForegroundColor Cyan
  $t1 = Join-Path $tmp 'target1'
  Check 'both missing at first' ((Get-TemplateStatus $srcDir $t1 | ForEach-Object { $_.State }) -join ',') 'missing,missing'
  $list = (Show-Templates $srcDir $t1 6>&1 | ForEach-Object { "$_" }) -join "`n"
  Check 'list names both and says not installed' (($list -match 'reviewer\s+not installed') -and ($list -match 'tester\s+not installed')) $true
  Check 'list points at the install command' ($list -match 'relay templates install') $true
  Check 'a list writes nothing' (Test-Path $t1) $false

  $code = Install-Templates $srcDir $t1 $false { param($q) $null } 6>$null
  Check 'no one to ask: dry run, exit 2, nothing written' (("$code") + (Test-Path $t1)) '2False'
  $code = Install-Templates $srcDir $t1 $false { param($q) $false } 6>$null
  Check 'answer no: exit 2, nothing written' (("$code") + (Test-Path $t1)) '2False'
  $code = Install-Templates $srcDir $t1 $false { param($q) $true } 6>$null
  Check 'answer yes: exit 0' $code 0
  Check 'both files written' ((Get-ChildItem $t1 -Filter *.md | ForEach-Object Name) -join ',') 'reviewer.md,tester.md'
  Check 'written text = source text' ((Read-TemplateText (Join-Path $t1 'reviewer.md')) -ceq $rev) $true
  Check 'written with LF line ends' ([IO.File]::ReadAllText((Join-Path $t1 'tester.md')).Contains("`r")) $false
  Check 'both identical now' ((Get-TemplateStatus $srcDir $t1 | ForEach-Object { $_.State }) -join ',') 'identical,identical'
  $out = (Install-Templates $srcDir $t1 $false { param($q) throw 'must not ask when nothing changes' } 6>&1 | ForEach-Object { "$_" }) -join "`n"
  Check 'identical files: skipped, nothing to do, no question' (($out -match 'skip    reviewer') -and ($out -match 'skip    tester') -and ($out -match 'Nothing to do')) $true
  Check 'no backup made for identical files' (@(Get-ChildItem $t1 -Filter '*.bak-*').Count) 0

  # The same file with CRLF counts as identical (a checkout with CRLF must not look "differs").
  [IO.File]::WriteAllText((Join-Path $t1 'tester.md'), ($tes -replace "`n", "`r`n"), $utf8)
  Check 'CRLF copy counts as identical' ((Get-TemplateStatus $srcDir $t1 | Where-Object Name -eq 'tester').State) 'identical'

  Write-Host "`nA differing file" -ForegroundColor Cyan
  $mine = "---`nname: reviewer`ndescription: the user's own`ncommand: codex --no-daemon`n---`nMy own reviewer.`n"
  [IO.File]::WriteAllText((Join-Path $t1 'reviewer.md'), $mine, $utf8)
  Check 'state differs' ((Get-TemplateStatus $srcDir $t1 | Where-Object Name -eq 'reviewer').State) 'differs'
  $code = Install-Templates $srcDir $t1 $false { param($q) $null } 6>$null
  Check 'differing + nobody to ask: exit 2, file untouched, no backup' (("$code") + ((Get-Content (Join-Path $t1 'reviewer.md') -Raw) -ceq $mine) + @(Get-ChildItem $t1 -Filter '*.bak-*').Count) '2True0'
  $code = Install-Templates $srcDir $t1 $false { param($q) $false } 6>$null
  Check 'differing + answer no: untouched' ((Get-Content (Join-Path $t1 'reviewer.md') -Raw) -ceq $mine) $true
  $out = (Install-Templates $srcDir $t1 $true $null 6>&1 | ForEach-Object { "$_" }) -join "`n"
  $baks = @(Get-ChildItem $t1 -Filter 'reviewer.md.bak-*')
  Check 'yes: one backup next to it' $baks.Count 1
  Check 'backup name has the date' ($baks[0].Name -match '^reviewer\.md\.bak-\d{4}-\d{2}-\d{2}$') $true
  Check 'backup holds the old text' ((Get-Content $baks[0].FullName -Raw) -ceq $mine) $true
  Check 'file replaced by ours' ((Read-TemplateText (Join-Path $t1 'reviewer.md')) -ceq $rev) $true
  Check 'output says backed up' ($out -match 'backed up') $true
  Check 'the identical tester was not backed up' (@(Get-ChildItem $t1 -Filter 'tester.md.bak-*').Count) 0
  # Differing again the same day: a second backup, the first one stays.
  [IO.File]::WriteAllText((Join-Path $t1 'reviewer.md'), "---`nname: reviewer`ndescription: again`ncommand: claude`n---`nTwo.`n", $utf8)
  Install-Templates $srcDir $t1 $true $null 6>$null | Out-Null
  Check 'a second backup the same day: both kept' (@(Get-ChildItem $t1 -Filter 'reviewer.md.bak-*').Count) 2
  Check 'the first backup is unchanged' ((Get-Content $baks[0].FullName -Raw) -ceq $mine) $true
  Check 'backups are not .md files (hc would read them as templates)' (@(Get-ChildItem $t1 -Filter '*.md' | ForEach-Object Name) -join ',') 'reviewer.md,tester.md'

  Write-Host "`nA source that is not valid" -ForegroundColor Cyan
  $badSrc = Join-Path $tmp 'badsrc'; New-Item -ItemType Directory -Path $badSrc -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $badSrc 'x.md'), "no frontmatter`n", $utf8)
  $t2 = Join-Path $tmp 'target2'
  $code = Install-Templates $badSrc $t2 $true $null 6>$null
  Check 'not installed, exit 1, target not created' (("$code") + (Test-Path $t2)) '1False'
  $code = Install-Templates (Join-Path $tmp 'nothing') $t2 $true $null 6>$null
  Check 'no source folder: exit 1' $code 1

  Write-Host "`nThe script as its own process (stdin empty = nobody to ask)" -ForegroundColor Cyan
  $t3 = Join-Path $tmp 'target3'
  $res = Run-Script @('-Cmd', 'list', '-TargetDir', $t3)
  Check 'list: exit 0' $res.Code 0
  Check 'list shows both, not installed' (($res.Text -match 'reviewer\s+not installed') -and ($res.Text -match 'tester\s+not installed')) $true
  $res = Run-Script @('-Cmd', 'install', '-TargetDir', $t3)
  Check 'install without -Yes and no one to ask: dry run, exit 2' $res.Code 2
  Check 'dry run shows what it would write' (($res.Text -match 'write   .*reviewer\.md') -and ($res.Text -match 'Dry run')) $true
  Check 'dry run wrote nothing' (Test-Path $t3) $false
  $res = Run-Script @('-Cmd', 'install', '-Yes', '-TargetDir', $t3)
  Check 'install -Yes: exit 0' $res.Code 0
  Check 'install -Yes wrote both' ((Get-ChildItem $t3 -Filter *.md | ForEach-Object Name) -join ',') 'reviewer.md,tester.md'
  $res = Run-Script @('-Cmd', 'list', '-TargetDir', $t3)
  Check 'list now says installed' (($res.Text -match 'reviewer\s+installed ') -and ($res.Text -match 'tester\s+installed ')) $true
  $res = Run-Script @('-Cmd', 'install', '-Yes', '-TargetDir', $t3)
  Check 'second install: nothing to do, exit 0' (("$($res.Code)") + ($res.Text -match 'Nothing to do')) '0True'
  $res = Run-Script @('-Cmd', 'bogus')
  Check 'unknown verb: usage, exit 1' (("$($res.Code)") + ($res.Text -match 'Use: relay templates')) '1True'
  # Default folder = the fake home's own .config (never the user's).
  $res = Run-Script @('-Cmd', 'install', '-Yes')
  Check 'default folder is under the (fake) home' ((Test-Path (Join-Path $fakeHome '.config\herdr-core\templates\reviewer.md'))) $true
  Check 'nothing written to the real home by this test' ($res.Text -match [regex]::Escape($fakeHome)) $true

  Write-Host "`nbin\relay.cmd" -ForegroundColor Cyan
  $cmdText = [IO.File]::ReadAllText((Join-Path $root 'bin\relay.cmd'))
  Check 'relay.cmd routes templates' ($cmdText -match 'if /i "%~1"=="templates" goto :templates') $true
  Check 'relay.cmd stays CRLF' (($cmdText -replace "`r`n", '').Contains("`r")) $false
  Check 'relay.cmd has no line end that is only LF' (($cmdText -replace "`r`n", '').Contains("`n")) $false
  # The cmd file looks for the script in %USERPROFILE%\.agents\protocol: the fake home gets a copy of the script and
  # the templates, so the real engine is exercised without a real install.
  Copy-Item $script (Join-Path $fakeHome '.agents\protocol\relay-templates.ps1')
  Copy-Item $srcDir (Join-Path $fakeHome '.agents\protocol\templates') -Recurse
  $relay = Join-Path $root 'bin\relay.cmd'
  function Run-Cmd([string]$words) { $o = $null | cmd /c "`"$relay`" $words" 2>&1; return [pscustomobject]@{ Code = $LASTEXITCODE; Text = (($o | ForEach-Object { "$_" }) -join "`n") } }
  Remove-Item (Join-Path $fakeHome '.config') -Recurse -Force
  $r = Run-Cmd 'templates'
  Check 'relay templates: lists, exit 0' (("$($r.Code)") + (($r.Text -match 'reviewer\s+not installed') -and ($r.Text -match 'tester\s+not installed'))) '0True'
  $r = Run-Cmd 'templates list'
  Check 'relay templates list: exit 0' $r.Code 0
  $r = Run-Cmd 'templates install'
  Check 'relay templates install (nobody to ask): dry run, exit 2' (("$($r.Code)") + ($r.Text -match 'Dry run')) '2True'
  Check 'the dry run wrote nothing' (Test-Path (Join-Path $fakeHome '.config')) $false
  $r = Run-Cmd 'templates install -Yes'
  Check 'relay templates install -Yes: exit 0, files in the fake home' (("$($r.Code)") + (Test-Path (Join-Path $fakeHome '.config\herdr-core\templates\tester.md'))) '0True'
  foreach ($bad in @('templates bogus', 'templates -Yes', 'templates list -Yes', 'templates install -Foo', 'templates install -Yes extra', 'templates -TargetDir x')) {
    $r = Run-Cmd $bad
    Check "relay $bad : usage, exit 1" (("$($r.Code)") + ($r.Text -match 'Use: relay templates')) '1True'
  }

  Write-Host "`nProtocol and kit" -ForegroundColor Cyan
  # Only where this is the private repo (the kit's copy has no .git and no kit-sync).
  if (Test-Path (Join-Path $root '.git')) {
    $prot = (& git -C $root diff --stat -- AI-PROTOCOL.md 2>&1 | Out-String).Trim()
    Check 'AI-PROTOCOL.md is not edited by this task' $prot ''
  }
  $ra = [IO.File]::ReadAllText((Join-Path $root 'RELAY-AGENT.md'))
  Check 'RELAY-AGENT.md lists relay templates' ($ra -match 'relay templates install') $true
  if (Test-Path (Join-Path $root 'tools\kit-sync.ps1')) {
    $ks = [IO.File]::ReadAllText((Join-Path $root 'tools\kit-sync.ps1'))
    Check 'kit-sync ships the script, both templates and the tests' (($ks -match "'relay-templates.ps1'") -and ($ks -match "'templates\\reviewer.md'") -and ($ks -match "'templates\\tester.md'") -and ($ks -match "'tests\\relay-templates.tests.ps1'")) $true
  }
  $docs = [IO.File]::ReadAllText((Join-Path $root 'docs\teams.md'))
  Check 'docs\teams.md has the templates section' (($docs -match 'relay templates install') -and ($docs -match 'hc run')) $true
}
finally {
  $env:USERPROFILE = $oldHome
  if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ""
if ($script:fail -eq 0) { Write-Host "$script:pass passed, 0 failed" -ForegroundColor Green; exit 0 }
else { Write-Host "$script:pass passed, $script:fail failed" -ForegroundColor Red; exit 1 }
