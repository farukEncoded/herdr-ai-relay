# relay-templates.ps1 - our roles as herdr-core templates (T-046, D-068, D-080).
#   relay templates                  list our templates and whether each is installed in hc's folder
#   relay templates install [-Yes]   copy them there; without -Yes (and when nobody can be asked) only a dry run
#   (bin\relay.cmd calls this file)
# `hc run reviewer "review the diff against .ai/tasks/T-xxx.md"` then starts the role with its contract built in.
# hc reads ~/.config/herdr-core/templates/<name>.md (see `hc --skill`). Sources: templates\*.md next to the relay.
# Rules (the D-074 way): a missing file is written; an identical one is skipped; a different one is copied to
# <name>.md.bak-<date> next to it and then replaced. Writing needs a yes typed by the user, or -Yes (only after the
# user said yes to the dry run). Redirected input or no console = a dry run, even with a piped y. Nothing runs this on
# its own: not install.ps1, not a relay run. No template is ever started from here.
# Exit codes: 0 done or nothing to do, 1 usage or a source problem, 2 something to write but not confirmed.
# Dot-sourcing this file loads the functions only (the tests do that). Keep it ASCII (Windows PowerShell 5.1).
param(
  [string]$Cmd = 'list',      # list | install
  [switch]$Yes,               # install: write without asking (after the user saw the dry run and said yes)
  [string]$TargetDir = '',    # hc's templates folder (default ~\.config\herdr-core\templates); tests use a scratch one
  [string]$SourceDir = ''     # our templates (default templates\ next to this file)
)

$script:tplUtf8 = New-Object System.Text.UTF8Encoding($false)

function Get-TemplateTarget([string]$override = '') {
  if ($override) { return $override }
  $h = $env:USERPROFILE; if (-not $h) { $h = $HOME }
  return (Join-Path $h '.config\herdr-core\templates')
}

function Get-TemplateSource([string]$override = '') {
  if ($override) { return $override }
  return (Join-Path $PSScriptRoot 'templates')
}

# Text with LF line ends (a repo checkout may have CRLF; the installed copy is always LF, so "identical" is by content).
function Read-TemplateText([string]$path) {
  return ([IO.File]::ReadAllText($path, $script:tplUtf8) -replace "`r`n", "`n")
}

# The frontmatter fields of a template text as a hashtable, or $null when the text has no frontmatter block.
function Read-TemplateFrontmatter([string]$text) {
  $t = $text -replace "`r`n", "`n"
  if (-not $t.StartsWith("---`n")) { return $null }
  $end = $t.IndexOf("`n---", 3)
  if ($end -lt 0) { return $null }
  $fm = @{}
  foreach ($line in $t.Substring(4, $end - 3).Split("`n")) {
    $m = [regex]::Match($line, '^([A-Za-z_][A-Za-z0-9_-]*):\s*(.*)$')
    if ($m.Success) { $fm[$m.Groups[1].Value] = $m.Groups[2].Value.Trim() }
  }
  return $fm
}

# Problems with one of our template files against hc's documented format (frontmatter name, description, command; a body).
# Empty array = fine.
function Test-TemplateFile([string]$path) {
  $problems = @()
  $raw = [IO.File]::ReadAllBytes($path)
  foreach ($b in $raw) { if ($b -gt 127) { $problems += 'not ASCII'; break } }
  $text = Read-TemplateText $path
  $fm = Read-TemplateFrontmatter $text
  if ($null -eq $fm) { return @($problems + 'no frontmatter block (--- ... ---)') }
  $base = [IO.Path]::GetFileNameWithoutExtension($path)
  if (-not $fm.ContainsKey('name') -or -not $fm['name']) { $problems += 'name is missing' }
  elseif ($fm['name'] -cne $base) { $problems += "name '$($fm['name'])' differs from the file name '$base'" }
  if (-not $fm.ContainsKey('description') -or -not $fm['description']) { $problems += 'description is missing' }
  if (-not $fm.ContainsKey('command') -or -not $fm['command']) { $problems += 'command is missing' }
  elseif ($fm['command'] -match '^codex(\.exe)?(\s|$)' -and $fm['command'] -notmatch '--no-daemon') {
    $problems += 'a codex command needs --no-daemon (hc --skill)'
  }
  $end = $text.IndexOf("`n---", 3)
  if ($end -ge 0 -and $text.Substring($end + 4).Trim().Length -eq 0) { $problems += 'the body is empty' }
  return $problems
}

# One entry per template of ours: name, source path, target path, state: missing | identical | differs.
function Get-TemplateStatus([string]$sourceDir, [string]$targetDir) {
  $out = @()
  if (-not (Test-Path -LiteralPath $sourceDir)) { return $out }
  foreach ($f in @(Get-ChildItem -LiteralPath $sourceDir -Filter '*.md' -File | Sort-Object Name)) {
    $dest = Join-Path $targetDir $f.Name
    $state = 'missing'
    if (Test-Path -LiteralPath $dest) {
      $state = if ((Read-TemplateText $f.FullName) -ceq (Read-TemplateText $dest)) { 'identical' } else { 'differs' }
    }
    $fm = Read-TemplateFrontmatter (Read-TemplateText $f.FullName)
    $out += [pscustomobject]@{
      Name = [IO.Path]::GetFileNameWithoutExtension($f.Name); Source = $f.FullName; Target = $dest; State = $state
      Command = $(if ($fm -and $fm['command']) { $fm['command'] } else { '' })
    }
  }
  return $out
}

function Show-Templates([string]$sourceDir, [string]$targetDir) {
  $st = @(Get-TemplateStatus $sourceDir $targetDir)
  Write-Host "Our role templates for herdr-core (hc run <name> `"<task>`"); hc reads: $targetDir"
  if ($st.Count -eq 0) { Write-Host "  none found in $sourceDir"; return }
  foreach ($t in $st) {
    $label = switch ($t.State) { 'missing' { 'not installed' } 'identical' { 'installed' } default { 'installed, but differs from ours' } }
    Write-Host ("  {0,-10} {1,-32} {2}" -f $t.Name, $label, $t.Command)
  }
  if (@($st | Where-Object { $_.State -ne 'identical' }).Count -gt 0) { Write-Host "Install them with: relay templates install" }
}

# A yes from a person at a console, or $null when nobody can be asked.
function Read-TemplateYes([string]$question) {
  if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected) { return $null }
  $a = Read-Host "$question [y/N]"
  return ($a -match '^\s*[yY]')
}

function Get-BackupName([string]$path) {
  $b = "$path.bak-" + (Get-Date -Format 'yyyy-MM-dd')
  if (-not (Test-Path -LiteralPath $b)) { return $b }
  return ($b + '-' + (Get-Date -Format 'HHmmss'))
}

# Returns the exit code (0, 1, 2). $ask is a scriptblock returning $true/$false/$null (tests pass their own).
function Install-Templates([string]$sourceDir, [string]$targetDir, [bool]$yes, [scriptblock]$ask = $null) {
  $st = @(Get-TemplateStatus $sourceDir $targetDir)
  if ($st.Count -eq 0) { Write-Host "No templates found in $sourceDir"; return 1 }
  foreach ($t in $st) {
    $bad = @(Test-TemplateFile $t.Source)
    if ($bad.Count -gt 0) { Write-Host "Not installing: $($t.Source) is not a valid hc template: $($bad -join '; ')"; return 1 }
  }
  $todo = @($st | Where-Object { $_.State -ne 'identical' })
  foreach ($t in $st) {
    switch ($t.State) {
      'identical' { Write-Host "  skip    $($t.Name): already installed, identical" }
      'missing'   { Write-Host "  write   $($t.Target)" }
      default     { Write-Host "  replace $($t.Target) (the old file is first copied to $(Split-Path (Get-BackupName $t.Target) -Leaf))" }
    }
  }
  if ($todo.Count -eq 0) { Write-Host "Nothing to do."; return 0 }
  if (-not $yes) {
    $q = "Write $($todo.Count) template file(s) into $targetDir ?"
    $ans = if ($ask) { & $ask $q } else { Read-TemplateYes $q }
    if ($null -eq $ans) { Write-Host "Dry run: nothing was written (nobody to ask). Run again with -Yes to write."; return 2 }
    if (-not $ans) { Write-Host "Not written."; return 2 }
  }
  New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
  foreach ($t in $todo) {
    if ($t.State -eq 'differs') {
      $bak = Get-BackupName $t.Target
      Copy-Item -LiteralPath $t.Target -Destination $bak -Force
      Write-Host "  backed up $($t.Target) -> $bak"
    }
    [IO.File]::WriteAllText($t.Target, (Read-TemplateText $t.Source), $script:tplUtf8)
    Write-Host "  wrote   $($t.Target)"
  }
  Write-Host "Done. Check with: hc templates"
  return 0
}

if ($MyInvocation.InvocationName -ne '.') {
  $src = Get-TemplateSource $SourceDir
  $dst = Get-TemplateTarget $TargetDir
  switch ($Cmd.ToLowerInvariant()) {
    'list'    { Show-Templates $src $dst; exit 0 }
    'install' { exit (Install-Templates $src $dst ([bool]$Yes)) }
    default   { Write-Host "Use: relay templates [list]   or   relay templates install [-Yes]"; exit 1 }
  }
}
