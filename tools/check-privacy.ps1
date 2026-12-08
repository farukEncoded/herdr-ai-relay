# check-privacy.ps1 - nothing private goes into the repo: secrets, .env files, home paths with a real user name, e-mail
# addresses. Run it from the repo root (CI runs it on every pull request; check-all.ps1 runs it too):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\check-privacy.ps1 [-Root <folder>]
# Generic on purpose: it knows patterns, never a person's name. A finding prints file:line, the kind and the first
# characters only (never the whole secret). Exits 1 if anything is found.
# Allowed placeholders: home paths with you / me / name / user ..., e-mail at example.com, noreply, git@host.
param([string]$Root = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path -LiteralPath $Root).Path.TrimEnd('\', '/')

$binaryExt = @('.png', '.jpg', '.jpeg', '.gif', '.ico', '.webp', '.zip', '.gz', '.7z', '.pdf', '.woff', '.woff2', '.ttf', '.mp4', '.mp3', '.wav')
# Folder names that stand for "you" in the docs and tests; Windows' own shared profile folders.
$placeholderNames = @('you', 'me', 'x', 'name', 'user', 'username', 'yourname', 'your-name', 'your_name', 'example', 'someone',
                      'alice', 'bob', 'dev', 'runner', 'runneradmin', 'public', 'default', 'all users', 'default user', 'test', 'user1')
$fileLikeTld = @('png', 'jpg', 'jpeg', 'gif', 'svg', 'webp', 'ico', 'js', 'mjs', 'cjs', 'json', 'ps1', 'psm1', 'md', 'txt', 'css', 'html', 'yml', 'yaml', 'cmd', 'sh', 'exe', 'zip')
$okMailLocal = @('noreply', 'no-reply', 'git')
$okMailDomain = '(^|\.)(example\.(com|org|net)|users\.noreply\.github\.com|noreply\.github\.com|localhost|invalid)$'

# Each rule: a name and a regex. Secret patterns first.
$secretRules = @(
  @{ Kind = 'Anthropic API key';  Re = 'sk-ant-[A-Za-z0-9_-]{10,}' },
  @{ Kind = 'API key (sk-)';      Re = 'sk-[A-Za-z0-9_-]{20,}' },
  @{ Kind = 'GitHub token';       Re = 'gh[pousr]_[A-Za-z0-9]{30,}' },
  @{ Kind = 'GitHub token';       Re = 'github_pat_[A-Za-z0-9_]{30,}' },
  @{ Kind = 'AWS access key';     Re = 'AKIA[0-9A-Z]{16}' },
  @{ Kind = 'Slack token';        Re = 'xox[bp]-[A-Za-z0-9-]{20,}' },
  @{ Kind = 'Google API key';     Re = 'AIza[0-9A-Za-z_-]{35}' },
  @{ Kind = 'private key block';  Re = '-----BEGIN [A-Z ]*PRIVATE KEY' }
)
$nameChars = '[^\\/\s<>%$*"''`:|?()\[\]{}=,;]+'
$pathRules = @(
  @{ Re = "(?i)(?<![A-Za-z0-9_])[A-Z]:[\\/]Users[\\/]($nameChars)[\\/]" },
  @{ Re = "(?<![A-Za-z0-9_.-])/home/($nameChars)/" },
  @{ Re = "(?<![A-Za-z0-9_.-])/Users/($nameChars)/" }
)
$mailRe = '(?<![\w.%+-])([A-Za-z0-9._%+-]+)@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.([A-Za-z]{2,}))(?![\w-])'

function Show-Start([string]$s) { if ($s.Length -le 6) { return $s.Substring(0, [Math]::Min(2, $s.Length)) + '...' } return $s.Substring(0, 6) + '...' }

$findings = New-Object System.Collections.ArrayList
$scanned = 0
$files = Get-ChildItem -LiteralPath $Root -Recurse -File -Force | Where-Object {
  $rel = $_.FullName.Substring($Root.Length + 1)
  $parts = $rel -split '[\\/]'
  -not ($parts -contains '.git') -and -not ($parts -contains 'node_modules')
}
foreach ($f in $files) {
  $rel = $f.FullName.Substring($Root.Length + 1).Replace('\', '/')
  # A .env file is state, not source (.env.example is the placeholder file).
  if ($f.Name -match '^\.env($|\.)' -and $f.Name -ne '.env.example') { [void]$findings.Add("$rel`: .env file (only .env.example belongs in the repo)") }
  if ($binaryExt -contains $f.Extension.ToLower() -or $f.Length -gt 5MB) { continue }
  $scanned++
  $lineNo = 0
  foreach ($line in [IO.File]::ReadAllLines($f.FullName)) {
    $lineNo++
    if ($line.Length -lt 6) { continue }
    foreach ($r in $secretRules) {
      $m = [regex]::Match($line, $r.Re)
      if ($m.Success) { [void]$findings.Add("${rel}:${lineNo}: $($r.Kind) ($(Show-Start $m.Value))") }
    }
    foreach ($r in $pathRules) {
      foreach ($m in [regex]::Matches($line, $r.Re)) {
        $who = $m.Groups[1].Value
        if ($placeholderNames -notcontains $who.ToLower()) { [void]$findings.Add("${rel}:${lineNo}: home path with a real-looking user name ($(Show-Start $m.Value))") }
      }
    }
    if ($line.Contains('@')) {
      foreach ($m in [regex]::Matches($line, $mailRe)) {
        $local = $m.Groups[1].Value.ToLower(); $domain = $m.Groups[2].Value.ToLower(); $tld = $m.Groups[3].Value.ToLower()
        if ($fileLikeTld -contains $tld) { continue }
        # user:password@host inside a URL is not an address (the secret patterns above cover real tokens).
        $before = $line.Substring(0, $m.Index); $word = ($before -split '[\s"''`(<>]')[-1]
        if ($word -match '^[A-Za-z][A-Za-z0-9+.-]*://') { continue }
        if ($okMailLocal -contains $local -or $local -like '*noreply*') { continue }
        if ($domain -match $okMailDomain) { continue }
        [void]$findings.Add("${rel}:${lineNo}: e-mail address ($(Show-Start $m.Value))")
      }
    }
  }
}
Write-Host "== privacy check: $scanned file(s) scanned under $Root"
if ($findings.Count) {
  $findings | ForEach-Object { Write-Host "  FAIL $_" -ForegroundColor Red }
  Write-Host "$($findings.Count) finding(s). Remove them, or use a placeholder (C:\Users\you\, you@example.com)." -ForegroundColor Red
  exit 1
}
Write-Host '  OK   no secrets, .env files, personal home paths or e-mail addresses' -ForegroundColor Green
exit 0
