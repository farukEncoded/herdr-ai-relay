# T-048 tester regression: the text line of `relay explain -Lanes N` (Format-LanePools in ai-relay.ps1) with lanes that
# share a pool (the Claude-only case). Loads the real functions out of ai-relay.ps1 (AST), no agent, no Herdr, no network.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-explain-pools.tests.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$fn = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in @('Format-LanePools', 'Format-LaneShared') }, $true))
Check 'Format-LanePools and Format-LaneShared found in ai-relay.ps1' $fn.Count 2
function Default-Of([string]$k, $d) { return $d }
foreach ($f in $fn) { . ([scriptblock]::Create($f.Extent.Text)) }

Write-Host "`n[1] two lanes on different pools"
$rows = @([pscustomobject]@{ lane = 1; task = 'T-a'; role = 'executor'; pick = 'claude:sonnet@high'; pool = 'claude'; shared = $false },
          [pscustomobject]@{ lane = 2; task = 'T-b'; role = 'executor'; pick = 'codex:sol@high'; pool = 'codex'; shared = $false })
$o = @(Format-LanePools $rows)
Check 'one line' $o.Count 1
Check 'both lanes and pools named' ($o[0] -match 'lane 1 T-a executor claude:sonnet@high \(claude\); lane 2 T-b executor codex:sol@high \(codex\)') $true

Write-Host "`n[2] two lanes that share a pool (Claude-only deny): must not throw"
$rows2 = @([pscustomobject]@{ lane = 1; task = 'T-a'; role = 'executor'; pick = 'claude:haiku@low'; pool = 'claude'; shared = $false },
           [pscustomobject]@{ lane = 2; task = 'T-b'; role = 'executor'; pick = 'claude:haiku@low'; pool = 'claude'; shared = $true })
$err = ''; $o2 = @()
try { $o2 = @(Format-LanePools $rows2) } catch { $err = $_.Exception.Message }
Check 'no error' $err ''
Check 'the shared lane says both count against Claude''s reserve' ($o2.Count -ge 1 -and $o2[0] -match 'lane 2 T-b executor claude:haiku@low \(claude: both count against Claude''s reserve\)') $true

# T-048 N1 (fix round 1): only Claude has a reserve; Codex is checked against its 5-hour limit; pools Agent-Fits doesn't
# count (antigravity/..., opencode/...) only name the earlier lane on the same plan.
Write-Host "`n[3] shared Codex, Antigravity and OpenCode pools: each says what it shares"
$rows3 = @([pscustomobject]@{ lane = 1; task = 'T-a'; role = 'executor'; pick = 'codex:sol@high'; pool = 'codex'; shared = $false },
           [pscustomobject]@{ lane = 2; task = 'T-b'; role = 'executor'; pick = 'antigravity:flash@high'; pool = 'antigravity/gemini'; shared = $false },
           [pscustomobject]@{ lane = 3; task = 'T-c'; role = 'executor'; pick = 'codex:sol@high'; pool = 'codex'; shared = $true },
           [pscustomobject]@{ lane = 4; task = 'T-d'; role = 'executor'; pick = 'antigravity:pro@high'; pool = 'antigravity/gemini'; shared = $true },
           [pscustomobject]@{ lane = 5; task = 'T-e'; role = 'executor'; pick = 'opencode:x'; pool = 'opencode/x'; shared = $true })
$err = ''; $o3 = @()
try { $o3 = @(Format-LanePools $rows3) } catch { $err = $_.Exception.Message }
Check 'no error' $err ''
Check 'codex: 5-hour limit, no reserve' ($o3.Count -ge 1 -and $o3[0] -match 'lane 3 T-c executor codex:sol@high \(codex: both count against Codex''s 5-hour limit\)') $true
Check 'antigravity: same plan as lane 2' ($o3.Count -ge 1 -and $o3[0] -match 'lane 4 T-d executor antigravity:pro@high \(antigravity/gemini: same plan as lane 2\)') $true
Check 'no earlier lane in the rows: said without a number' ($o3.Count -ge 1 -and $o3[0] -match '\(opencode/x: same plan as an earlier lane\)') $true
Check 'nobody says reserve except Claude' ($o3.Count -ge 1 -and $o3[0] -notmatch 'reserve') $true

Write-Host "`n[4] one row (not an array) and no rows"
$one = [pscustomobject]@{ lane = 1; task = 'T-a'; role = 'executor'; pick = 'claude:sonnet@high'; pool = 'claude'; shared = $false }
Check 'a single row still makes one line' (@(Format-LanePools $one)).Count 1
Check 'no rows: no line' (@(Format-LanePools @())).Count 0

Write-Host "`n$script:pass passed, $script:fail failed"
exit $(if ($script:fail) { 1 } else { 0 })
