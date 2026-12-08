# config-args.ps1 - the words of 'relay config set | unset | diff | undo ...' as typed, handed to ai-relay.ps1 (T-039).
# bin\relay.cmd calls this with %*: cmd's own word splitting would cut a value at "=", "," and ";". No param block, so
# every word (also the ones that start with "-") arrives in $args. Keep this file ASCII.
$usage = @('Use: relay config set <key> <value | -ValueFile F> | unset <key>   [-Project] [-Folder X] [-Yes] [-Json]',
           '     relay config diff [file] | undo [file] [-Yes]                [-Project] [-Folder X] [-Json]',
           '     Quote a value with spaces or commas. From PowerShell, put JSON in a file and use -ValueFile.')
function Stop-Usage([string]$why) {
  if ($why) { Write-Host $why -ForegroundColor Red }
  foreach ($l in $usage) { Write-Host $l }
  exit 1
}
$words = @($args | ForEach-Object { [string]$_ })
if ($words.Count -lt 2 -or $words[0] -ine 'config') { Stop-Usage '' }
$verb = $words[1].ToLower()
if ($verb -notin @('set', 'unset', 'diff', 'undo')) { Stop-Usage '' }

$call = @{ ConfigCmd = $verb }
$names = @()
for ($i = 2; $i -lt $words.Count; $i++) {
  $w = $words[$i]
  if ($w -ieq '-Project') { $call.Project = $true }
  elseif ($w -ieq '-Yes') { $call.Yes = $true }
  elseif ($w -ieq '-Json') { $call.Json = $true }
  elseif ($w -ieq '-Folder' -or $w -ieq '-ValueFile') {
    if ($i + 1 -ge $words.Count -or -not $words[$i + 1]) { Stop-Usage "$w needs a value." }
    $i++
    # "C:\folder\" ends in an escaped quote on a Windows command line, which would swallow the words after it.
    if ($words[$i].Contains('"')) { Stop-Usage "Write the folder without the last \ : $($words[$i])" }
    if ($w -ieq '-Folder') { $call.Folder = $words[$i] } else { $call.ConfigValueFile = $words[$i] }
  }
  # The word after set's key is the value, whatever it looks like (-1).
  elseif ($verb -eq 'set' -and $names.Count -eq 1 -and -not $call.ContainsKey('ConfigValue')) { $call.ConfigValue = $w }
  elseif ($w.StartsWith('-')) { Stop-Usage "Unknown option $w." }
  else { $names += $w }
}
if ($names.Count -gt 1) { Stop-Usage "Too many words ($($names -join ' ')): quote a value with spaces or commas." }
if ($names.Count) { $call.ConfigArg = $names[0] }
if ($verb -in @('set', 'unset') -and -not $names.Count) { Stop-Usage 'Name the setting.' }

& (Join-Path (Split-Path $PSScriptRoot -Parent) 'ai-relay.ps1') @call
exit $LASTEXITCODE
