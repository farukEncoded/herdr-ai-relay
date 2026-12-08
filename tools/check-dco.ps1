# check-dco.ps1 - the Developer Certificate of Origin: every commit of a pull request carries a "Signed-off-by:" line
# with its author's name and e-mail (see CONTRIBUTING.md). Merge commits are skipped.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\check-dco.ps1 -Base <ref or sha> [-Head HEAD] [-Repo <folder>]
# Checks the commits in Base..Head (the ones the pull request adds). Exits 1 if one is not signed off.
param(
  [Parameter(Mandatory = $true)][string]$Base,
  [string]$Head = 'HEAD',
  [string]$Repo = (Split-Path -Parent $PSScriptRoot)
)
$ErrorActionPreference = 'Stop'

function Invoke-Git([string[]]$gitArgs) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = 'git'
  $psi.Arguments = (($gitArgs | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
  $psi.WorkingDirectory = $Repo
  $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
  $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
  $p = [Diagnostics.Process]::Start($psi)
  $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
  $p.WaitForExit()
  return [pscustomobject]@{ Code = $p.ExitCode; Out = $out.Result; Err = $err.Result }
}

# One record per commit: 0x1f between the fields, 0x1e after the commit; %B (the whole message) is the last field.
$r = Invoke-Git @('log', '--no-merges', '--format=%H%x1f%an%x1f%ae%x1f%B%x1e', "$Base..$Head")
if ($r.Code -ne 0) { Write-Host "  FAIL git log $Base..$Head failed: $($r.Err.Trim())" -ForegroundColor Red; exit 1 }
$commits = @($r.Out -split [string][char]0x1e | Where-Object { $_.Trim() })
Write-Host "== DCO sign-off: $($commits.Count) commit(s) in $Base..$Head"
$bad = @()
foreach ($c in $commits) {
  $f = $c.Trim("`r", "`n") -split [string][char]0x1f, 4
  if ($f.Count -lt 4) { continue }
  $sha = $f[0].Substring(0, [Math]::Min(10, $f[0].Length)); $name = $f[1]; $mail = $f[2]; $msg = $f[3]
  $subject = (($msg -split "`n")[0]).Trim()
  # Automation accounts (dependabot and the like) do not sign off; a person's commit does.
  if ($name -match '\[bot\]$') { continue }
  $ok = $false
  foreach ($line in ($msg -split "`r?`n")) {
    $m = [regex]::Match($line, '^\s*Signed-off-by:\s*(.+?)\s*<([^<>\s]+)>\s*$', 'IgnoreCase')
    if ($m.Success -and $m.Groups[2].Value -ieq $mail -and $m.Groups[1].Value -ieq $name) { $ok = $true; break }
  }
  if (-not $ok) { $bad += "$sha  $subject  (author: $name <$mail>)" }
}
if ($bad.Count) {
  Write-Host "  FAIL $($bad.Count) commit(s) without a 'Signed-off-by:' line that matches the author:" -ForegroundColor Red
  $bad | ForEach-Object { Write-Host "       $_" -ForegroundColor Red }
  Write-Host '  Fix the last commit:   git commit --amend -s --no-edit' -ForegroundColor Yellow
  Write-Host '  Fix every commit of your branch:   git rebase --signoff origin/main' -ForegroundColor Yellow
  Write-Host '  (then push your own branch again with --force-with-lease). The line must use the same name and e-mail as the' -ForegroundColor Yellow
  Write-Host '  commit author (git config user.name / user.email). Details: CONTRIBUTING.md, "Sign your commits".' -ForegroundColor Yellow
  exit 1
}
Write-Host '  OK   every commit is signed off' -ForegroundColor Green
exit 0
