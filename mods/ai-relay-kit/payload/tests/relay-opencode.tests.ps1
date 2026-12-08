# Tests for D-041 (OpenCode bugs of 2026-12-01, a client project's relay): OpenCode stages report their state to Herdr and end
# once their stage is done (bin/opencode-stage.ps1), and the relay ends what is still running after a done stage.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-opencode.tests.ps1 [-NoLive]
# The real functions are loaded from ai-relay.ps1 and bin/opencode-stage.ps1. The live part starts throwaway Herdr
# terminals (hc): a stand-in "OpenCode" that never quits must be ended by the wrapper after the done marker, and
# End-DoneAgent must end a process left under a done stage's shell (the tab's shell stays). -NoLive skips it.
param([switch]$NoLive)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$wrapperPath = Join-Path $root 'bin\opencode-stage.ps1'
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
# The wrapper's functions (it returns before doing anything with -NoStart). Its Quote-Arg is renamed to compare it
# with the relay's.
. $wrapperPath -Config 'none' -NoStart
${function:Wrapper-QuoteArg} = ${function:Quote-Arg}
# New-AgentLaunch asks for the role's effort floor (D-040): role kinds come from relay-select.ps1 and this team.
. (Join-Path $root 'relay-select.ps1')
$script:teamRoles = @([pscustomobject]@{ role = 'tester'; agent = 'opencode'; effort = 'medium'; once = $false; judge = $false })
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Quote-Arg', 'Invoke-Native', 'Find-Exe', 'Default-Of', 'New-AgentLaunch', 'End-DoneAgent', 'Role-Kind', 'Role-Has', 'Get-TerminalRefusal', 'Project-Label', 'ConvertTo-LabelValue')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) } }
function Model-Args($agent, $m) { if ($m -and $m -ne 'default') { return @('--model', "openrouter/$m") }; return @() }   # stub
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-oc-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:relayDir = Join-Path $tmp '.ai\relay'; New-Item -ItemType Directory $script:relayDir -Force | Out-Null
$script:ocStage = $wrapperPath; $script:defaults = $null
$script:agents = @{ opencode = @('opencode', '--auto') }
$hcExe = Join-Path $env:LOCALAPPDATA 'Programs\herdr-core\hc.exe'
$made = @()

try {
  Write-Host "`nBug 2: what Herdr is told (OSC 7501)" -ForegroundColor Cyan
  $e = [char]27; $b = [char]7
  Check 'working report' (Format-Report 'working') "$e]7501;app=opencode:state=working$b"
  Check 'blocked report names its kind' (Format-Report 'blocked' 'permission') "$e]7501;app=opencode:state=blocked:kind=permission$b"
  Check 'no session busy = idle' (Get-OcState '{}' '[]' '[]').state 'idle'
  Check 'empty lists are empty (5.1 ConvertFrom-Json quirk)' (Count-Json '[]') 0
  Check 'a busy session = working' (Get-OcState '{"ses_1":{"type":"busy"}}' '[]' '[]').state 'working'
  Check 'a retrying session = working' (Get-OcState '{"ses_1":{"type":"retry","attempt":2}}' '[]' '[]').state 'working'
  $s = Get-OcState '{"ses_1":{"type":"busy"}}' '[{"id":"per_1"}]' '[]'
  Check 'a pending permission = blocked (permission)' "$($s.state) $($s.kind)" 'blocked permission'
  $s = Get-OcState '{}' '[]' '[{"id":"que_1"}]'
  Check 'a pending question = blocked (question)' "$($s.state) $($s.kind)" 'blocked question'
  Check 'an unreadable answer = no change' ($null -eq (Get-OcState 'not json' '[]' '[]')) 'True'
  $cases = @('plain', 'two words', 'say "hi"', 'C:\path with space\', 'a\"b', '')
  $same = @($cases | Where-Object { (Quote-Arg $_) -cne (Wrapper-QuoteArg $_) })
  Check "wrapper quotes arguments exactly like the relay (D-002)" $same.Count 0

  Write-Host "`nThe relay launches OpenCode through the wrapper" -ForegroundColor Cyan
  $L = New-AgentLaunch 'opencode' 'tester' 'z-ai/glm-5' 'medium' 'Test it, then write "PASS".' 3
  $cfgPath = Join-Path $script:relayDir 'stage-3.opencode.json'
  Check 'argv runs the wrapper with its config' (($L.argv | Select-Object -Last 4) -join ' ') "-File $wrapperPath -Config $cfgPath"
  Check '... in Windows PowerShell' $L.argv[0] 'powershell.exe'
  $cfg = [IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json
  Check 'config: the OpenCode command' $cfg.exe 'opencode'
  Check 'config: its flags, model and prompt' (($cfg.args | Select-Object -First 4) -join ' ') '--auto --model openrouter/z-ai/glm-5 --prompt'
  Check 'config: the prompt keeps the signature hint, no double quotes' ([string]$cfg.args[4] -match '^Your protocol signature for this stage is exactly opencode-cli/z-ai/glm-5 .*write ''PASS''\.$') 'True'
  Check 'config: the stage''s done marker' $cfg.done (Join-Path $script:relayDir 'stage-3.done')
  Check 'config: grace default 30 s' $cfg.graceSeconds 30
  Check 'the stage records the exact model' $L.model 'z-ai/glm-5'
  $L0 = New-AgentLaunch 'opencode' 'tester' 'z-ai/glm-5' 'medium' 'x' 0
  Check 'without a stage number: OpenCode directly, as before' (($L0.argv | Select-Object -First 4) -join ' ') 'opencode --auto --model openrouter/z-ai/glm-5'

  Write-Host "`nResolving opencode.exe behind an npm/fnm shim" -ForegroundColor Cyan
  $shimDir = Join-Path $tmp 'shim'; $bin = Join-Path $shimDir 'node_modules\opencode-ai\bin'
  New-Item -ItemType Directory $bin -Force | Out-Null
  Set-Content (Join-Path $shimDir 'ocshimtest.cmd') '@echo off' -Encoding ASCII
  Copy-Item (Join-Path $env:SystemRoot 'System32\whoami.exe') (Join-Path $bin 'opencode.exe')
  $oldPath = $env:PATH; $env:PATH = "$shimDir;$env:PATH"
  try { Check 'a .cmd shim leads to node_modules\opencode-ai\bin\opencode.exe' (Resolve-OpenCode 'ocshimtest') (Join-Path $bin 'opencode.exe') }
  finally { $env:PATH = $oldPath }
  Check 'an unknown command = not found' ($null -eq (Resolve-OpenCode 'no-such-opencode-xyz')) 'True'

  if (-not $NoLive -and (Test-Path $hcExe)) {
    Write-Host "`nBug 1 (live): an OpenCode that never quits is ended once its stage is done" -ForegroundColor Cyan
    # Stand-in for OpenCode: a PowerShell that sleeps (the wrapper's '--port N' lands after '#', a comment).
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $done = Join-Path $script:relayDir 'stage-5.done'; $log = Join-Path $script:relayDir 'stage-5.opencode.log'
    $cfg5 = Join-Path $script:relayDir 'stage-5.opencode.json'
    [IO.File]::WriteAllText($cfg5, ([ordered]@{ exe = $ps; args = @('-NoProfile', '-Command', 'Start-Sleep 600;#'); done = $done; graceSeconds = 3; log = $log } | ConvertTo-Json))
    $name = 'relayoctest' + (Get-Random)
    $out = (& $hcExe run --bg --name $name --cwd $tmp powershell.exe -NoExit -NoProfile -ExecutionPolicy Bypass -File $wrapperPath -Config $cfg5 2>&1 | Out-String) | ConvertFrom-Json
    $term = [string]$out.address; $made += $term
    $t0 = Get-Date; while (-not ((Test-Path $log) -and ((Get-Content $log -Raw) -match 'started opencode pid (\d+)')) -and ((Get-Date) - $t0).TotalSeconds -lt 20) { Start-Sleep -Milliseconds 500 }
    $fake = [int]$Matches[1]
    Start-Sleep -Seconds 2
    $g = (& $hcExe get $term --json | ConvertFrom-Json)
    Check 'Herdr shows it as the opencode agent, working' "$($g.status.app) $($g.status.state)" 'opencode working'
    Check 'the stand-in runs' ([bool](Get-Process -Id $fake -ErrorAction SilentlyContinue)) 'True'
    Set-Content $done 'opencode-cli/test' -Encoding ASCII
    $t0 = Get-Date; while ((Get-Process -Id $fake -ErrorAction SilentlyContinue) -and ((Get-Date) - $t0).TotalSeconds -lt 40) { Start-Sleep -Milliseconds 500 }
    Start-Sleep -Seconds 1
    Check 'after the marker + grace it is ended' ([bool](Get-Process -Id $fake -ErrorAction SilentlyContinue)) 'False'
    Check '... and the log says how' ((Get-Content $log -Raw) -match 'stage done: ended OpenCode \(it did not quit') 'True'
    $g = (& $hcExe get $term --json | ConvertFrom-Json)
    Check 'the tab''s shell stays' ([bool](Get-Process -Id ([int]$g.pid) -ErrorAction SilentlyContinue)) 'True'

    Write-Host "`nBug 1 (live): the relay's safety net after a done stage" -ForegroundColor Cyan
    $name2 = 'relayoctest' + (Get-Random)
    # The tab's shell runs a child that never ends (ping -t), like an agent still open after its stage.
    $out2 = (& $hcExe run --bg --name $name2 --cwd $tmp powershell.exe -NoExit -NoProfile -Command 'ping.exe -t 127.0.0.1' 2>&1 | Out-String) | ConvertFrom-Json
    $term2 = [string]$out2.address; $made += $term2
    Start-Sleep -Seconds 3
    $shell2 = [int]((& $hcExe get $term2 --json | ConvertFrom-Json).pid)
    $kid = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$shell2" | Where-Object { $_.Name -notmatch '^(conhost|OpenConsole)\.exe$' } | ForEach-Object { [int]$_.ProcessId })
    Check 'set-up: something runs under the shell' ($kid.Count -gt 0) 'True'
    $note = End-DoneAgent $term2 3 6>$null
    Start-Sleep -Seconds 1
    Check 'what still ran under the done stage is ended' ([bool](@($kid | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count)) 'False'
    Check '... and noted for the stage record' ($note -match '^the agent was still running 3 s after the stage was done: ended ') 'True'
    Check 'the tab''s shell stays' ([bool](Get-Process -Id $shell2 -ErrorAction SilentlyContinue)) 'True'
    Check 'nothing left: no note' (End-DoneAgent $term 3 6>$null) ''
  } else { Write-Host "`n(live part skipped)" -ForegroundColor DarkGray }
} finally {
  foreach ($t in $made) { & $hcExe kill $t 2>&1 | Out-Null; Start-Sleep -Milliseconds 500; & $hcExe rm $t 2>&1 | Out-Null }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
Write-Host ("`n{0} passed, {1} failed" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 }
