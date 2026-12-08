# machine-args.ps1 - 'relay machine list | check' (T-043): the words as typed, handed to relay-machines.ps1.
# bin\relay.cmd calls this with %*: cmd's own word splitting would cut at "=", "," and ";". No param block, so every
# word (also the ones that start with "-") arrives in $args. Keep this file ASCII.
$words = @($args | ForEach-Object { [string]$_ })
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'relay-machines.ps1')
# words[0] is 'machine' (relay.cmd passes %*); the rest is the command.
if (-not $words.Count -or $words[0] -ine 'machine') { Write-Host 'Use: relay machine list [-Json]   or   relay machine check [NAME] [-Folder X] [-Json]'; exit 1 }
$rest = @(); if ($words.Count -gt 1) { $rest = @($words[1..($words.Count - 1)]) }
exit (Invoke-MachineCommand $rest (Split-Path $PSScriptRoot -Parent))
