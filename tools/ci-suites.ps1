# ci-suites.ps1 - run the engine's test suites that need no live Herdr, claude, codex or agy, from the repo root:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ci-suites.ps1 [-Isolate] [-Only name,name] [-Discover]
# The list lives in tools\ci-suites.txt: "run <suite> [NAME=value ...]" runs a suite (with those environment
# variables), "skip <suite> <reason>" leaves one out and says why. Every file in
# mods\ai-relay-kit\payload\tests\*.tests.ps1 must be named there, so a new suite cannot be forgotten.
#   -Isolate   take every PATH folder that holds hc, herdr-app, claude, codex, agy or opencode away, the way a
#              clean CI runner looks (use it on your own PC before you push).
#   -Only      run only these suites (names without .tests.ps1), also ones marked skip.
#   -Discover  run every suite, ignore the list (to decide what goes where); prints pass or fail for each.
# Each suite runs in a child process of the same PowerShell (5.1 or 7) that runs this script. Exits 1 if one fails.
param([switch]$Isolate, [string[]]$Only = @(), [switch]$Discover, [int]$TimeoutMin = 25)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
# powershell -File passes -Only a,b as one string: split it.
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$payload = Join-Path $root 'mods\ai-relay-kit\payload'
$testDir = Join-Path $payload 'tests'
$listFile = Join-Path $PSScriptRoot 'ci-suites.txt'
$hostExe = (Get-Process -Id $PID).Path
$hostName = if ($PSVersionTable.PSEdition -eq 'Core') { "PowerShell $($PSVersionTable.PSVersion)" } else { "Windows PowerShell $($PSVersionTable.PSVersion)" }

# ---------- the list ----------
$entries = @{}; $order = @(); $problems = @()
foreach ($line in (Get-Content -LiteralPath $listFile)) {
  $t = $line.Trim()
  if (-not $t -or $t.StartsWith('#')) { continue }
  $parts = $t -split '\s+'
  if ($parts.Count -lt 2 -or $parts[0] -notin @('run', 'skip')) { $problems += "bad line in ci-suites.txt: $t"; continue }
  $name = $parts[1]
  if ($entries.ContainsKey($name)) { $problems += "listed twice: $name"; continue }
  $e = @{ Kind = $parts[0]; Env = @(); Reason = '' }
  if ($e.Kind -eq 'run') { $e.Env = @($parts[2..($parts.Count - 1)] | Where-Object { $_ -match '^[A-Za-z_][A-Za-z0-9_]*=' }) }
  else {
    if ($parts.Count -lt 3) { $problems += "skip $name has no reason" }
    else { $e.Reason = ($parts[2..($parts.Count - 1)] -join ' ') }
  }
  $entries[$name] = $e; $order += $name
}
$files = @(Get-ChildItem -LiteralPath $testDir -Filter '*.tests.ps1' -File | ForEach-Object { $_.Name -replace '\.tests\.ps1$', '' } | Sort-Object)
foreach ($f in $files) { if (-not $entries.ContainsKey($f)) { $problems += "suite not in ci-suites.txt: $f (add 'run' or 'skip <reason>')" } }
foreach ($n in $order) { if ($files -notcontains $n) { $problems += "ci-suites.txt names a suite that does not exist: $n" } }
if ($problems -and -not $Discover) { $problems | ForEach-Object { Write-Host "  FAIL $_" -ForegroundColor Red }; exit 1 }

# ---------- PATH ----------
if ($Isolate) {
  $names = @('hc', 'herdr-app', 'claude', 'codex', 'agy', 'opencode')
  $exts = @('', '.exe', '.cmd', '.bat', '.ps1')
  $keep = @(); $dropped = @()
  foreach ($d in ($env:PATH -split ';')) {
    if (-not $d) { continue }
    $has = $false
    foreach ($n in $names) { foreach ($x in $exts) { if (Test-Path -LiteralPath (Join-Path $d "$n$x") -PathType Leaf) { $has = $true } } }
    if ($has) { $dropped += $d } else { $keep += $d }
  }
  $env:PATH = $keep -join ';'
  Write-Host ("  isolated PATH: {0} folder(s) taken away" -f $dropped.Count)
}
foreach ($n in @('hc', 'herdr-app', 'claude', 'codex', 'agy', 'opencode')) {
  if (Get-Command $n -ErrorAction SilentlyContinue) { Write-Host "  note: '$n' is on PATH; a suite that needs it absent may fail (use -Isolate)" -ForegroundColor Yellow }
}

# ---------- run ----------
$todo = @()
foreach ($f in $files) {
  $e = $entries[$f]
  if ($Only.Count) { if ($Only -contains $f) { $todo += $f }; continue }
  if ($Discover -or ($e -and $e.Kind -eq 'run')) { $todo += $f }
}
Write-Host "== ci-suites under $hostName ($($todo.Count) suite(s))"
$failed = @(); $sw0 = [Diagnostics.Stopwatch]::StartNew()
# Some suites write the engine's usage\ state next to the engine (git-ignored, holds this PC's paths). If it was not there
# before, take it away again afterwards so it can never be mirrored or published by accident.
$usageDir = Join-Path $payload 'usage'; $hadUsage = Test-Path -LiteralPath $usageDir
foreach ($f in $todo) {
  $e = $entries[$f]; $envs = @(); if ($e -and $e.Kind -eq 'run') { $envs = @($e.Env) }
  $log = Join-Path ([IO.Path]::GetTempPath()) ("ci-suite-$f-" + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.log')
  $saved = @{}
  foreach ($kv in $envs) { $k, $v = $kv -split '=', 2; $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $v) }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process -FilePath $hostExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $testDir "$f.tests.ps1")) `
        -WorkingDirectory $payload -RedirectStandardOutput $log -RedirectStandardError ($log + '.err') -NoNewWindow -PassThru
  $null = $p.Handle
  $done = $p.WaitForExit($TimeoutMin * 60 * 1000)
  if (-not $done) { try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch { } }
  # A variable that was not set is removed again (PowerShell 7 would keep it as an empty string).
  foreach ($k in $saved.Keys) { if ($null -eq $saved[$k]) { Remove-Item -LiteralPath "Env:\$k" -ErrorAction SilentlyContinue } else { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
  $out = if (Test-Path -LiteralPath $log) { @(Get-Content -LiteralPath $log) } else { @() }
  $sum = @($out | Where-Object { $_ -match '\d+ passed' } | Select-Object -Last 1)
  $sumText = if ($sum.Count) { ([string]$sum[0]).Trim() } else { '(no summary line)' }
  $ok = $done -and $p.ExitCode -eq 0
  $secs = [int]$sw.Elapsed.TotalSeconds
  if ($ok) { Write-Host ("  PASS {0,-24} {1}  ({2} s)" -f $f, $sumText, $secs) -ForegroundColor Green }
  else {
    $why = if (-not $done) { "timed out after $TimeoutMin min" } else { "exit code $($p.ExitCode)" }
    Write-Host ("  FAIL {0,-24} {1}; {2}  ({3} s)" -f $f, $sumText, $why, $secs) -ForegroundColor Red
    $out | Where-Object { $_ -match 'FAIL' } | Select-Object -First 12 | ForEach-Object { Write-Host "       $_" }
    $failed += $f
  }
  Remove-Item -LiteralPath $log, ($log + '.err') -Force -ErrorAction SilentlyContinue
}
if (-not $hadUsage -and (Test-Path -LiteralPath $usageDir)) { Remove-Item -LiteralPath $usageDir -Recurse -Force -ErrorAction SilentlyContinue; Write-Host '  (removed the usage\ folder the suites left in the payload)' }
Write-Host ("== {0} suite(s) in {1} s: {2} failed" -f $todo.Count, [int]$sw0.Elapsed.TotalSeconds, $failed.Count)
if ($Discover) { Write-Host '  (discover mode: the list was ignored)'; exit 0 }
if ($failed.Count) { Write-Host ("failed: " + ($failed -join ', ')) -ForegroundColor Red; exit 1 }
exit 0
