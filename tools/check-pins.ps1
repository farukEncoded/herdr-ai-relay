# check-pins.ps1 - every third-party GitHub Action in .github is pinned by its full commit sha, so a moved tag cannot
# change what CI runs. A `uses:` line must be  owner/repo@<40 hex characters>  (a "# v4.2.2" comment after it is how
# a person reads the version). Local actions (./path) are fine; docker:// images need @sha256:<64 hex>.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\check-pins.ps1 [-Root <folder>]
# Exits 1 if a line is not pinned. (A workflow's `permissions:` is not checked here: a person reviews it, CODEOWNERS.)
param([string]$Root = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path -LiteralPath $Root).Path.TrimEnd('\', '/')
$gh = Join-Path $Root '.github'
$files = @()
if (Test-Path -LiteralPath $gh) {
  $files = @(Get-ChildItem -LiteralPath $gh -Recurse -File -Force | Where-Object { $_.Extension -in @('.yml', '.yaml') })
}
$bad = @(); $count = 0
foreach ($f in $files) {
  $rel = $f.FullName.Substring($Root.Length + 1).Replace('\', '/')
  $n = 0
  foreach ($line in [IO.File]::ReadAllLines($f.FullName)) {
    $n++
    $m = [regex]::Match($line, '^\s*(?:-\s*)?uses:\s*(\S+)')
    if (-not $m.Success) { continue }
    $count++
    $ref = $m.Groups[1].Value.Trim('"', "'")
    if ($ref.StartsWith('./')) { continue }
    if ($ref.StartsWith('docker://')) {
      if ($ref -cnotmatch '@sha256:[0-9a-f]{64}$') { $bad += "${rel}:${n}: $ref (a docker image needs @sha256:<64 hex>)" }
      continue
    }
    if ($ref -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}$') { $bad += "${rel}:${n}: $ref (pin it by the full 40-character commit sha, version in a comment)" }
  }
}
Write-Host "== action pins: $count 'uses:' line(s) in $($files.Count) workflow file(s)"
if ($bad.Count) {
  $bad | ForEach-Object { Write-Host "  FAIL $_" -ForegroundColor Red }
  exit 1
}
Write-Host '  OK   every action is pinned by commit sha' -ForegroundColor Green
exit 0
