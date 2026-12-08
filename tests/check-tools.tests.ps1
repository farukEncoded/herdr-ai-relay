# check-tools.tests.ps1 - tests of the checks CI runs: tools\check-privacy.ps1, check-pins.ps1, check-dco.ps1,
# ci-suites.ps1 (and the list it reads), and the shape of the workflow and contributor files. Fixtures only: every
# secret below is assembled at run time from pieces (so this file never holds one) and every name is made up.
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\check-tools.tests.ps1
# Uses git (a throwaway repo in the temp folder). No network, no Herdr, no agent. Exits 1 if a check fails.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tools = Join-Path $root 'tools'
$hostExe = (Get-Process -Id $PID).Path
$script:pass = 0; $script:fail = 0
function Check([string]$what, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $what" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $what`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("check-tools-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null

function Quote-Arg([string]$s) { if ($s -eq '') { return '""' }; if ($s -notmatch '[\s"]') { return $s }; return '"' + ($s -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' }
# Run a program, capture output and exit code. $env: extra environment variables for the child.
function Run([string]$exe, [string[]]$argList, [string]$cwd = '', [hashtable]$env = @{}) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $exe
  $psi.Arguments = (($argList | ForEach-Object { Quote-Arg $_ }) -join ' ')
  $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
  if ($cwd) { $psi.WorkingDirectory = $cwd }
  foreach ($k in $env.Keys) { $psi.EnvironmentVariables[$k] = [string]$env[$k] }
  $p = [Diagnostics.Process]::Start($psi)
  $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
  $p.WaitForExit()
  return [pscustomobject]@{ Code = $p.ExitCode; Out = ($o.Result + $e.Result) }
}
function Run-Tool([string]$name, [string[]]$argList) { return Run $hostExe (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $tools $name)) + $argList) }
function New-Dir([string]$name) { $d = Join-Path $tmp $name; New-Item -ItemType Directory -Path $d -Force | Out-Null; return $d }
function Put([string]$dir, [string]$rel, [string]$text) {
  $p = Join-Path $dir $rel
  $d = Split-Path -Parent $p
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
  [IO.File]::WriteAllText($p, $text, $utf8)
}

try {
  # ---------- check-privacy ----------
  Write-Host 'check-privacy' -ForegroundColor Cyan
  $good = New-Dir 'priv-good'
  Put $good 'doc.md' ("Paths: C:\Users\you\proj, /home/me/app, /Users/you/x, C:/Users/Public/Documents.`n" +
    "Mail: you@example.com, noreply@example.org, git@github.com:me/app.git, 12345+x@users.noreply.github.com.`n" +
    "URL with a password in a fixture: https://me:pw1@github.com/me/app.git`n" +
    "Not mail: icon@2x.png, actions/checkout@v7, user@localhost, @types/node.`n")
  Put $good '.env.example' "KEY=`n"
  $r = Run-Tool 'check-privacy.ps1' @('-Root', $good)
  Check 'placeholders, noreply, git@, URL passwords and .env.example pass' $r.Code 0

  $secrets = [ordered]@{
    'Anthropic key'  = ('sk-' + 'ant-' + ('a' * 24))
    'sk- key'        = ('sk-' + ('b' * 30))
    'GitHub token'   = ('gh' + 'p_' + ('c' * 36))
    'GitHub PAT'     = ('github' + '_pat_' + ('d' * 40))
    'AWS key'        = ('AK' + 'IA' + ('E' * 16))
    'Slack token'    = ('xo' + 'xb-' + ('f' * 24))
    'Google key'     = ('AI' + 'za' + ('g' * 35))
    'private key'    = ('-----BEG' + 'IN RSA PRIVATE KEY-----')
  }
  foreach ($k in $secrets.Keys) {
    $d = New-Dir ('priv-' + ($k -replace '\W', ''))
    Put $d 'notes.txt' ("line one`nvalue = $($secrets[$k]) # oops`n")
    $r = Run-Tool 'check-privacy.ps1' @('-Root', $d)
    Check "finds a $k (file:line, exit 1)" ("$($r.Code)|$($r.Out -match 'notes\.txt:2:')") '1|True'
    $tail = $secrets[$k].Substring([Math]::Min(10, $secrets[$k].Length - 1))
    Check "... and never prints the whole $k" $r.Out.Contains($tail) 'False'
  }
  $d = New-Dir 'priv-env'; Put $d '.env' "A=1`n"
  $r = Run-Tool 'check-privacy.ps1' @('-Root', $d)
  Check 'a .env file fails' "$($r.Code)|$($r.Out -match '\.env file')" '1|True'
  $d = New-Dir 'priv-env2'; Put $d 'sub\.env.local' "A=1`n"
  $r = Run-Tool 'check-privacy.ps1' @('-Root', $d)
  Check 'a .env.local in a folder fails' $r.Code 1
  foreach ($pair in @(@('Windows path', ('C:\Users\' + 'jdoe' + '\proj')), @('Windows path, slashes', ('C:/Users/' + 'jdoe' + '/proj')),
                      @('Linux home', ('/home/' + 'jdoe' + '/app')), @('Mac home', ('/Users/' + 'jdoe' + '/app')))) {
    $d = New-Dir ('priv-path-' + ($pair[0] -replace '\W', '')); Put $d 'a.md' ("see $($pair[1]) for details`n")
    $r = Run-Tool 'check-privacy.ps1' @('-Root', $d)
    Check "a personal path fails: $($pair[0])" "$($r.Code)|$($r.Out -match 'home path')" '1|True'
  }
  $d = New-Dir 'priv-mail'; Put $d 'a.md' ('write to ' + 'jdoe' + '@' + 'corp.io' + " please`n")
  $r = Run-Tool 'check-privacy.ps1' @('-Root', $d)
  Check 'a real-looking e-mail address fails' "$($r.Code)|$($r.Out -match 'e-mail')" '1|True'
  $d = New-Dir 'priv-git'; Put $d '.git\config' ('x = ' + 'jdoe' + '@' + 'corp.io' + "`n"); Put $d 'ok.md' "fine`n"
  $r = Run-Tool 'check-privacy.ps1' @('-Root', $d)
  Check 'the .git folder is not scanned' $r.Code 0
  $r = Run-Tool 'check-privacy.ps1' @()
  Check 'the kit as it is passes' $r.Code 0
  # No personal word in the tool: it knows patterns, not people. The words are assembled so this file holds none.
  $words = @(('gma' + 'il'), ('mun' + 'shi'), ('in' + 'for'), ('chin' + 'mayi'), ('farukEnc' + 'oded'))
  $src = [IO.File]::ReadAllText((Join-Path $tools 'check-privacy.ps1'))
  Check 'check-privacy.ps1 holds no personal word' (@($words | Where-Object { $src -match [regex]::Escape($_) }).Count) 0

  # ---------- check-pins ----------
  Write-Host 'check-pins' -ForegroundColor Cyan
  $sha = ('0123456789abcdef' * 3).Substring(0, 40)
  $d = New-Dir 'pins-good'
  Put $d '.github\workflows\a.yml' ("jobs:`n  x:`n    steps:`n      - uses: actions/checkout@$sha # v7.0.1`n      - uses: ./.github/actions/local`n      - run: echo uses: nothing`n")
  $r = Run-Tool 'check-pins.ps1' @('-Root', $d)
  Check 'a sha-pinned action and a local action pass' $r.Code 0
  foreach ($bad in @('actions/checkout@v4', 'actions/checkout@main', 'actions/checkout@0123456', "actions/checkout@$($sha.ToUpper())", 'docker://alpine:3.20', 'actions/checkout')) {
    $d = New-Dir ('pins-bad-' + ($bad -replace '\W', '_'))
    Put $d '.github\workflows\a.yml' "jobs:`n  x:`n    steps:`n      - uses: $bad`n"
    $r = Run-Tool 'check-pins.ps1' @('-Root', $d)
    Check "an unpinned action fails: $bad" "$($r.Code)|$($r.Out -match 'a\.yml:4')" '1|True'
  }
  $d = New-Dir 'pins-none'
  $r = Run-Tool 'check-pins.ps1' @('-Root', $d)
  Check 'no .github folder is fine' $r.Code 0
  $r = Run-Tool 'check-pins.ps1' @()
  Check 'the kit''s workflow is pinned' $r.Code 0

  # ---------- check-dco ----------
  Write-Host 'check-dco' -ForegroundColor Cyan
  $repo = New-Dir 'dco-repo'
  function Git([string[]]$gitArgs, [string]$name = 'Ann Author', [string]$mail = 'ann@example.com') {
    return Run 'git' (@('-c', 'commit.gpgsign=false', '-c', 'core.autocrlf=false') + $gitArgs) $repo @{
      GIT_AUTHOR_NAME = $name; GIT_AUTHOR_EMAIL = $mail; GIT_COMMITTER_NAME = $name; GIT_COMMITTER_EMAIL = $mail
      GIT_CONFIG_GLOBAL = 'NUL'; GIT_CONFIG_NOSYSTEM = '1' }
  }
  function Head { return (Git @('rev-parse', 'HEAD')).Out.Trim() }
  [void](Git @('init', '-q'))
  [void](Git @('checkout', '-q', '-b', 'main'))
  [void](Git @('commit', '-q', '--allow-empty', '-m', 'base: not signed, outside the range'))
  $base = Head
  [void](Git @('commit', '-q', '--allow-empty', '-s', '-m', 'signed one'))
  $r = Run-Tool 'check-dco.ps1' @('-Base', $base, '-Repo', $repo)
  Check 'a signed-off commit passes' "$($r.Code)|$($r.Out -match '1 commit')" '0|True'
  [void](Git @('commit', '-q', '--allow-empty', '-m', 'forgot to sign this'))
  $r = Run-Tool 'check-dco.ps1' @('-Base', $base, '-Repo', $repo)
  Check 'an unsigned commit fails, named' "$($r.Code)|$($r.Out -match 'forgot to sign this')|$($r.Out -match 'signed one')" '1|True|False'
  Check '... and the message says how to fix it' ($r.Out -match 'git commit --amend -s' -and $r.Out -match 'rebase --signoff') 'True'
  [void](Git @('reset', '-q', '--soft', 'HEAD~1'))
  [void](Git @('commit', '-q', '--allow-empty', '-m', "someone else's line`n`nSigned-off-by: Olive Other <other@example.com>"))
  $r = Run-Tool 'check-dco.ps1' @('-Base', $base, '-Repo', $repo)
  Check 'a Signed-off-by of another person fails' $r.Code 1
  [void](Git @('reset', '-q', '--soft', 'HEAD~1'))
  [void](Git @('commit', '-q', '--allow-empty', '-m', "right name, other address`n`nSigned-off-by: Ann Author <ann.other@example.com>"))
  $r = Run-Tool 'check-dco.ps1' @('-Base', $base, '-Repo', $repo)
  Check 'the e-mail must match the author too' $r.Code 1
  [void](Git @('reset', '-q', '--soft', 'HEAD~1'))
  [void](Git @('commit', '-q', '--allow-empty', '-m', "case differs`n`nsigned-off-by: ANN AUTHOR <Ann@Example.com>"))
  $r = Run-Tool 'check-dco.ps1' @('-Base', $base, '-Repo', $repo)
  Check 'name and e-mail compare without case' $r.Code 0
  # A merge commit is skipped; its side commits are checked.
  [void](Git @('checkout', '-q', '-b', 'side', $base))
  [void](Git @('commit', '-q', '--allow-empty', '-s', '-m', 'side work, signed'))
  [void](Git @('checkout', '-q', 'main'))
  [void](Git @('merge', '-q', '--no-ff', '-m', 'Merge side (no sign-off on a merge)', 'side'))
  $r = Run-Tool 'check-dco.ps1' @('-Base', $base, '-Repo', $repo)
  Check 'a merge commit is skipped' $r.Code 0
  [void](Git @('commit', '-q', '--allow-empty', '-m', 'automation commit', '--author', 'dependabot[bot] <bot@example.com>') 'dependabot[bot]' 'bot@example.com')
  $r = Run-Tool 'check-dco.ps1' @('-Base', $base, '-Repo', $repo)
  Check 'a bot account is not asked to sign off' $r.Code 0
  $r = Run-Tool 'check-dco.ps1' @('-Base', 'no-such-ref', '-Repo', $repo)
  Check 'an unknown base fails with a message' "$($r.Code)|$($r.Out -match 'git log')" '1|True'
  $r = Run-Tool 'check-dco.ps1' @('-Base', (Head), '-Repo', $repo)
  Check 'an empty range passes' $r.Code 0

  # ---------- ci-suites.ps1 in a throwaway kit ----------
  Write-Host 'ci-suites' -ForegroundColor Cyan
  $k = New-Dir 'kit'
  Copy-Item -LiteralPath (Join-Path $tools 'ci-suites.ps1') -Destination (New-Item -ItemType Directory -Path (Join-Path $k 'tools') -Force).FullName
  $td = 'mods\ai-relay-kit\payload\tests'
  Put $k "$td\a.tests.ps1" "Write-Host '3 passed, 0 failed'; exit 0`n"
  Put $k "$td\b.tests.ps1" "Write-Host 'x'; exit 1`n"
  Put $k "$td\c.tests.ps1" "if (`$env:CI_SUITE_FLAG -eq '1') { Write-Host '1 passed, 0 failed'; exit 0 } else { Write-Host '0 passed, 1 failed'; exit 1 }`n"
  function Run-Suites([string]$list, [string[]]$more = @()) {
    Put $k 'tools\ci-suites.txt' $list
    return Run $hostExe (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $k 'tools\ci-suites.ps1')) + $more)
  }
  $r = Run-Suites "run a`nskip b needs a live Herdr`nrun c CI_SUITE_FLAG=1`n"
  Check 'listed run suites pass, a skipped failing suite is not run, env reaches the suite' "$($r.Code)|$($r.Out -match 'PASS a')|$($r.Out -match 'PASS c')|$($r.Out -match 'b ')" '0|True|True|False'
  $r = Run-Suites "run a`nskip b because`n"
  Check 'a suite file missing from the list fails the run' "$($r.Code)|$($r.Out -match 'not in ci-suites.txt: c')" '1|True'
  $r = Run-Suites "run a`nskip b because`nrun c`n"
  Check 'a failing listed suite fails the run and is named' "$($r.Code)|$($r.Out -match 'FAIL c')|$($r.Out -match 'failed: c')" '1|True|True'
  $r = Run-Suites "run a`nskip b`nrun c CI_SUITE_FLAG=1`n"
  Check 'a skip without a reason fails' "$($r.Code)|$($r.Out -match 'no reason')" '1|True'
  $r = Run-Suites "run a`nskip b because`nrun c CI_SUITE_FLAG=1`nrun gone`n"
  Check 'a listed suite that does not exist fails' "$($r.Code)|$($r.Out -match 'does not exist: gone')" '1|True'
  $r = Run-Suites "run a`nrun a`nskip b because`nrun c CI_SUITE_FLAG=1`n"
  Check 'a suite listed twice fails' "$($r.Code)|$($r.Out -match 'listed twice: a')" '1|True'
  $r = Run-Suites "run a`nskip b because`nrun c`n" @('-Only', 'a')
  Check '-Only runs just those' "$($r.Code)|$($r.Out -match 'PASS a')|$($r.Out -match 'FAIL c')" '0|True|False'

  # ---------- the real list and the workflow ----------
  Write-Host 'the kit''s own list, workflow and files' -ForegroundColor Cyan
  $listLines = @(Get-Content -LiteralPath (Join-Path $tools 'ci-suites.txt') | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') })
  $named = @($listLines | ForEach-Object { ($_.Trim() -split '\s+')[1] })
  $suites = @(Get-ChildItem -LiteralPath (Join-Path $root 'mods\ai-relay-kit\payload\tests') -Filter '*.tests.ps1' | ForEach-Object { $_.Name -replace '\.tests\.ps1$', '' })
  Check 'every suite is in ci-suites.txt, none twice' ((@($suites | Where-Object { $named -notcontains $_ }).Count).ToString() + '|' + (@($named | Group-Object | Where-Object Count -gt 1).Count)) '0|0'
  Check 'every skip has a reason of three words or more' (@($listLines | Where-Object { $_ -match '^\s*skip\s' -and (($_.Trim() -split '\s+').Count -lt 5) }).Count) 0
  Check 'ci-suites.txt lists suites to run' (@($listLines | Where-Object { $_ -match '^\s*run\s' }).Count -ge 10) 'True'
  $ci = [IO.File]::ReadAllText((Join-Path $root '.github\workflows\ci.yml'))
  Check 'ci.yml: pull_request and push to main' ($ci -match '(?m)^  pull_request:' -and $ci -match '(?m)^  push:') 'True'
  Check 'ci.yml: read-only token, no secrets' ($ci -match '(?m)^permissions:\s*\n\s+contents: read' -and $ci -notmatch 'secrets\.') 'True'
  Check 'ci.yml: jobs ps51, ps7, checks on windows-latest' ((@('ps51', 'ps7', 'checks') | Where-Object { $ci -match "(?m)^  ${_}:" }).Count.ToString() + '|' + ([regex]::Matches($ci, 'runs-on: windows-latest').Count)) '3|3'
  Check 'ci.yml: 5.1 job uses powershell, 7 job uses pwsh' ($ci -match 'powershell -NoProfile -ExecutionPolicy Bypass -File tools\\check-all\.ps1' -and $ci -match 'pwsh -NoProfile -ExecutionPolicy Bypass -File tools\\check-all\.ps1') 'True'
  Check 'ci.yml: runs the suites, privacy, pins and DCO' ($ci -match 'ci-suites\.ps1' -and $ci -match 'check-privacy\.ps1' -and $ci -match 'check-pins\.ps1' -and $ci -match 'check-dco\.ps1') 'True'
  Check 'ci.yml: the DCO step is for pull requests and takes shas from env' ($ci -match "if: github\.event_name == 'pull_request'" -and $ci -match 'BASE_SHA: \$\{\{ github\.event\.pull_request\.base\.sha \}\}') 'True'
  Check 'ci.yml: no event value is pasted into a run line' ($ci -notmatch '(?m)^\s+run:.*\$\{\{') 'True'
  foreach ($f in @('.github\pull_request_template.md', '.github\CODEOWNERS', '.github\ISSUE_TEMPLATE\config.yml', '.github\ISSUE_TEMPLATE\team.md',
                   'SECURITY.md', 'CODE_OF_CONDUCT.md', 'AGENTS.md', 'CLAUDE.md', 'rfcs\README.md', 'rfcs\0000-template.md')) {
    Check "exists: $f" (Test-Path -LiteralPath (Join-Path $root $f)) 'True'
  }
  $agents = @(Get-Content -LiteralPath (Join-Path $root 'AGENTS.md'))
  Check 'AGENTS.md is under 80 lines' ($agents.Count -lt 80) 'True'
  Check 'CLAUDE.md imports AGENTS.md' ([IO.File]::ReadAllText((Join-Path $root 'CLAUDE.md')).Trim()) '@AGENTS.md'
  Check 'AGENTS.md says it is for the public repo and not the maintainers'' own project' (($agents -join "`n") -match 'public repository' -and ($agents -join "`n") -match 'maintainers'' own project') 'True'
  $pr = [IO.File]::ReadAllText((Join-Path $root '.github\pull_request_template.md'))
  Check 'PR template: check-all, suites, docs, CHANGELOG, old configs, 5.1, live Herdr, AI-assisted, DCO' ((@('check-all', 'ci-suites', 'Docs updated', 'CHANGELOG', 'Old configs', '5.1', 'Live Herdr', 'AI-assisted', 'Developer Certificate') | Where-Object { $pr -notmatch [regex]::Escape($_) }).Count) 0
  $co = [IO.File]::ReadAllText((Join-Path $root 'CONTRIBUTING.md'))
  $iQuick = $co.IndexOf('## Quick start'); $iLayout = $co.IndexOf('## Layout')
  Check 'CONTRIBUTING opens with the quick start, before the layout' ($iQuick -gt 0 -and $iQuick -lt $iLayout) 'True'
  Check 'CONTRIBUTING keeps Rules and all 17 design decisions' (($co -match '(?m)^## Rules' -and $co -match '(?m)^## Design decisions' -and $co -match '(?m)^17\. \*\*Packaged') -as [string]) 'True'
  Check 'CONTRIBUTING covers DCO, versioning, RFCs, AI-assisted, teams' ((@('## Sign your commits', '## Versioning', '## RFCs', '## AI-assisted', '## Teams') | Where-Object { $co -notmatch [regex]::Escape($_) }).Count) 0
  $codeowners = [IO.File]::ReadAllText((Join-Path $root '.github\CODEOWNERS'))
  Check 'CODEOWNERS: everything, the protocol and the team schema folder have an owner' ($codeowners -match '(?m)^\*\s+@\S+' -and $codeowners -match 'AI-PROTOCOL\.md\s+@\S+' -and $codeowners -match 'payload/teams/\s+@\S+') 'True'
  Check 'check-all runs privacy and the pin check' (([IO.File]::ReadAllText((Join-Path $tools 'check-all.ps1'))) -match 'check-privacy\.ps1' -and ([IO.File]::ReadAllText((Join-Path $tools 'check-all.ps1'))) -match 'check-pins\.ps1') 'True'
}
finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
exit 0
