# Tests for T-044 (D-082): Claude and Codex stage terminals come back on their session after a reboot or core restart
# (bin/agent-stage.ps1 + OSC 7577), the relay notices a restart, and the setting stageResume turns it all off.
# Run:  powershell -ExecutionPolicy Bypass -File tests\relay-resume.tests.ps1
# The real functions are loaded from ai-relay.ps1 and bin/agent-stage.ps1. The agent is a tiny stand-in .exe (compiled
# here) that writes the arguments it got to a file. No Herdr, no hc, no real agent: everything stays in a temp folder.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$wrapperPath = Join-Path $root 'bin\agent-stage.ps1'
$script:pass = 0; $script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { $script:pass++; Write-Host "  ok   $name" -ForegroundColor DarkGreen }
  else { $script:fail++; Write-Host "  FAIL $name`n       got:  $got`n       want: $want" -ForegroundColor Red }
}
. $wrapperPath -Config 'none' -NoStart
${function:Wrapper-QuoteArg} = ${function:Quote-Arg}
. (Join-Path $root 'relay-select.ps1')
$script:teamRoles = @([pscustomobject]@{ role = 'executor'; agent = 'claude'; effort = 'high'; once = $false; judge = $false })
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ai-relay.ps1'), [ref]$null, [ref]$null)
$want = @('Quote-Arg', 'Default-Of', 'New-AgentLaunch', 'Role-Kind', 'Role-Has', 'Stage-ResumeOn', 'Resolve-AgentExe', 'New-StageLauncher',
          'Get-TaskHint', 'Test-StageRestart', 'Start-RestartWatch', 'Update-StageRestart', 'Reset-Watch', 'Count-Lines', 'Close-QuotaWait',
          'Select-OrphanLaunchers')
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { if ($f.Name -in $want) { . ([scriptblock]::Create($f.Extent.Text)) } }
function Model-Args($agent, $m) { if ($m -and $m -ne 'default') { return @($(if ($agent -eq 'codex') { '-m' } else { '--model' }), $m) }; return @() }   # stub
function Model-Short($agent, $m) { return $m }
# The stand-in agent .exe: Add-Type builds one only in Windows PowerShell 5.1. Under PowerShell 7 the 5.1 built into
# Windows builds it (T-056: the CI runs every suite under both).
function New-StubExe([string]$path, [string]$source) {
  if ($PSVersionTable.PSEdition -ne 'Core') { Add-Type -OutputType ConsoleApplication -OutputAssembly $path -TypeDefinition $source; return }
  $src = Join-Path ([IO.Path]::GetTempPath()) ("stub-src-" + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.cs')
  [IO.File]::WriteAllText($src, $source)
  try {
    $q = { param($s) "'" + $s.Replace("'", "''") + "'" }
    $cmd = "`$ErrorActionPreference = 'Stop'; `$ProgressPreference = 'SilentlyContinue'; Add-Type -OutputType ConsoleApplication -OutputAssembly $(& $q $path) -TypeDefinition ([IO.File]::ReadAllText($(& $q $src)))"
    & powershell.exe -NoProfile -NonInteractive -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))) | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $path)) { throw "Windows PowerShell could not build $path (exit $LASTEXITCODE)" }
  } finally { Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue }
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("relay-resume-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:relayDir = Join-Path $tmp 'proj\.ai\relay'; New-Item -ItemType Directory $script:relayDir -Force | Out-Null
$Folder = Join-Path $tmp 'proj'
$savedEnv = @{}; foreach ($n in @('OSC7577_TOKEN', 'STUB_OUT', 'STUB_ROLLOUT', 'STUB_SLEEP', 'STUB_EXIT', 'CODEX_HOME')) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }

try {
  # The stand-in agent: writes its arguments (one base64 line each) and whether it saw the token; can write a Codex
  # session file, wait, and exit with a code.
  $stub = Join-Path $tmp 'stub agent\stub.exe'; New-Item -ItemType Directory (Split-Path $stub) -Force | Out-Null
  New-StubExe $stub @'
using System; using System.IO; using System.Text; using System.Threading;
public static class Stub {
  public static int Main(string[] args) {
    var sb = new StringBuilder();
    foreach (var a in args) sb.Append(Convert.ToBase64String(Encoding.UTF8.GetBytes(a)) + "\n");
    sb.Append("token=" + (Environment.GetEnvironmentVariable("OSC7577_TOKEN") == null ? "absent" : "present") + "\n");
    File.WriteAllText(Environment.GetEnvironmentVariable("STUB_OUT"), sb.ToString());
    var rollout = Environment.GetEnvironmentVariable("STUB_ROLLOUT");
    if (!String.IsNullOrEmpty(rollout)) {
      Directory.CreateDirectory(Path.GetDirectoryName(rollout));
      var cwd = Directory.GetCurrentDirectory().Replace("\\", "\\\\");
      File.WriteAllText(rollout, "{\"type\":\"session_meta\",\"payload\":{\"id\":\"11111111-2222-3333-4444-555555555555\",\"cwd\":\"" + cwd + "\",\"source\":\"cli\"}}\n");
    }
    int ms; if (Int32.TryParse(Environment.GetEnvironmentVariable("STUB_SLEEP"), out ms)) Thread.Sleep(ms);
    int code; Int32.TryParse(Environment.GetEnvironmentVariable("STUB_EXIT"), out code);
    return code;
  }
}
'@
  function Got-Args([string]$file) {
    return @([IO.File]::ReadAllLines($file) | Where-Object { $_ -notlike 'token=*' } | ForEach-Object { $utf8.GetString([Convert]::FromBase64String($_)) })
  }
  # The task text of the round trip: quotes, backslashes, a newline, shell characters and non-ASCII.
  $task = "Fix ""the"" bug in C:\a b\c\ and `"d\`" now.`r`nSecond line: 100% & <x> | y ^ z; `$env:X ``tick`` " + [char]0x00E9 + [char]0x0995 + ' ' + [char]0x2192 + ' end\'

  Write-Host "`nThe OSC 7577 report" -ForegroundColor Cyan
  $e = [char]27; $b = [char]7
  Check 'clear form, with the mac of the specification''s test vector' (Format-Resume7577 'dummy-token-replace-me' 74877 1795543200 @() '') `
    "$e]7577;pid=74877:time=1795543200:clear=1:mac=c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93$b"
  $seq = Format-Resume7577 'tkn-tkn-tkn-tkn-tkn-tkn' 5 100 @('nvim', '-S') 'C:\x y'
  Check 'a command: base64 words and cwd, mac last' ($seq -match "^$e\]7577;pid=5:time=100:argv=bnZpbQ==,LVM=:cwd=QzpceCB5:mac=[0-9a-f]{64}$b$") 'True'
  Check '... the token itself is never in it' ($seq.Contains('tkn-tkn')) 'False'
  Check 'no token: nothing is printed' (Format-Resume7577 '' 5 100 @('x') 'C:\') ''
  Check 'the resume command runs the launcher again' ((Get-ResumeWords 'C:\p\bin\agent-stage.ps1' 'C:\q\stage-3.agent.json' 'abc') -join ' ') `
    'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\p\bin\agent-stage.ps1 -Config C:\q\stage-3.agent.json -Resume -Launch abc'
  $cases = @('plain', 'two words', 'say "hi"', 'C:\path with space\', 'a\"b', '')
  Check 'the launcher quotes exactly like the relay (D-002)' (@($cases | Where-Object { (Quote-Arg $_) -cne (Wrapper-QuoteArg $_) }).Count) 0

  Write-Host "`nstageResume false: argv and task exactly as before (golden)" -ForegroundColor Cyan
  $script:agentStage = $wrapperPath; $script:claudeSettings = 'C:\u\claude-relay-settings.json'; $script:agyDefaultRaw = ''
  $script:modelNames = @{}; $script:signature = ''; $script:ocStage = ''
  $script:agents = @{ claude = @($stub); codex = @($stub, '--no-daemon', '-c', 'windows.sandbox=mxc', '--approve-for-me'); antigravity = @('agy'); opencode = @('opencode') }
  $msg = 'You are the executor. Say "hi".'
  function Golden($L) { return "$($L.argv -join '|') ## $($L.taskArgs -join '|')" }
  function All-Four([int]$stage) { return @(foreach ($a in @('claude', 'codex', 'antigravity', 'opencode')) { New-AgentLaunch $a 'executor' 'm1' 'high' $msg $stage }) }
  $script:defaults = [pscustomobject]@{ stageResume = $false }
  $off = All-Four 4
  Check 'claude' (Golden $off[0]) "$stub|--model|m1|--effort|high|--session-id|$($off[0].session)|--settings|C:\u\claude-relay-settings.json ## --task|$msg"
  Check 'codex' (Golden $off[1]) "$stub|--no-daemon|-c|windows.sandbox=mxc|--approve-for-me|-m|m1|-c|model_reasoning_effort=high ## --task|$msg"
  Check 'antigravity' (Golden $off[2]) "agy|--model|m1|-i|You are the executor. Say 'hi'. ## "
  Check 'opencode' (($off[3].argv | Select-Object -First 3) -join '|') 'opencode|--model|m1'
  Check '... no launcher settings are written' (Test-Path (Join-Path $script:relayDir 'stage-4.agent.json')) 'False'
  foreach ($v in @('false', 'off')) {
    $script:defaults = [pscustomobject]@{ stageResume = $v }
    Check "stageResume '$v' is off" (Stage-ResumeOn) 'False'
  }
  $script:defaults = [pscustomobject]@{ stageResume = $true }
  $on = All-Four 4
  Check 'on: antigravity identical' (Golden $on[2]) (Golden $off[2])
  Check 'on: opencode identical' (Golden $on[3]) (Golden $off[3])
  Check 'on, stage 0: claude as before' ((New-AgentLaunch 'claude' 'executor' 'm1' 'high' $msg 0).taskArgs -join '|') "--task|$msg"
  $script:defaults = $null
  Check 'old relay-defaults (no key) = on' (Stage-ResumeOn) 'True'

  Write-Host "`nThe launcher the relay starts (claude, codex)" -ForegroundColor Cyan
  $L = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $task 3
  $cfgPath = Join-Path $script:relayDir 'stage-3.agent.json'
  Check 'argv runs the launcher with its settings' ($L.argv -join '|') "powershell.exe|-NoProfile|-ExecutionPolicy|Bypass|-File|$wrapperPath|-Config|$cfgPath"
  Check '... no --task for Herdr' (@($L.taskArgs).Count) 0
  Check '... model, effort and session recorded as before' "$($L.model)|$($L.effort)|$([bool]$L.session)" 'm1|high|True'
  $cfg = [IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json
  Check 'settings: stage, agent, program' "$($cfg.stage)|$($cfg.agent)|$($cfg.exe)" "3|claude|$stub"
  Check 'settings: the start flags, the task last' (($cfg.startArgs | Select-Object -First 8) -join '|') "--model|m1|--effort|high|--session-id|$($L.session)|--settings|C:\u\claude-relay-settings.json"
  Check '... the task unchanged' ($cfg.startArgs[-1] -ceq $task) 'True'
  Check 'settings: resume = same flags with --resume <same id>, no task' ($cfg.resumeArgs -join '|') "--model|m1|--effort|high|--resume|$($L.session)|--settings|C:\u\claude-relay-settings.json"
  Check 'settings: done, task file, restart log' "$($cfg.done)|$($cfg.task)|$($cfg.resumes)" `
    "$(Join-Path $script:relayDir 'stage-3.done')|$(Join-Path $script:relayDir 'stage-3.task.txt')|$(Join-Path $script:relayDir 'stage-3.resumes.log')"
  Check 'settings: the continue prompt names this stage''s files' ($cfg.continueText -match '^You were restarted .*stage-3\.task\.txt .*stage-3\.done as the task says\.$') 'True'
  $env:CODEX_HOME = Join-Path $tmp 'codexhome'
  $C = New-AgentLaunch 'codex' 'executor' 'm1' 'high' $task 5
  $ccfg = [IO.File]::ReadAllText((Join-Path $script:relayDir 'stage-5.agent.json')) | ConvertFrom-Json
  Check 'codex: flags then the task as the first prompt' (($ccfg.startArgs | Select-Object -First 8) -join '|') '--no-daemon|-c|windows.sandbox=mxc|--approve-for-me|-m|m1|-c|model_reasoning_effort=high'
  Check 'codex: no resume yet (its session id is not known)' (@($ccfg.resumeArgs).Count) 0
  Check 'codex: where its session files are' $ccfg.sessionsDir (Join-Path $env:CODEX_HOME 'sessions')
  $L2 = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $task 3
  Check 'each launch has its own id (takeover, later runs)' (([IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json).launch -ne $cfg.launch) 'True'
  $big = 'x' * 31000
  $B = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $big 6 6>$null
  Check 'a task too long for a command line: started as before, never cut' "$($B.taskArgs[0])|$($B.taskArgs[1].Length)" '--task|31000'
  $script:agents.codex = @('no-such-agent-xyz')
  $N = New-AgentLaunch 'codex' 'executor' 'm1' 'high' $msg 7 6>$null
  Check 'no .exe to start (a shim): as before' "$($N.argv[0])|$($N.taskArgs[0])" 'no-such-agent-xyz|--task'

  Write-Host "`nThe launcher itself, with the stand-in agent" -ForegroundColor Cyan
  $token = 'test-token-0123456789-abcdef'
  function Run-Launcher([string]$config, [string[]]$more = @(), [int]$sleepMs = 0, [string]$rollout = '', [string]$tok = $token) {
    $out = Join-Path $tmp 'stub.out'; Remove-Item $out -ErrorAction SilentlyContinue
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = ((@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wrapperPath, '-Config', $config) + $more) | ForEach-Object { Quote-Arg $_ }) -join ' '
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $Folder
    $env:OSC7577_TOKEN = $tok; $env:STUB_OUT = $out; $env:STUB_SLEEP = "$sleepMs"; $env:STUB_ROLLOUT = $rollout; $env:STUB_EXIT = '7'
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $er = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(120000)) { $p.Kill(); throw 'the launcher did not end' }
    $p.WaitForExit()
    return @{ code = $p.ExitCode; text = $o.Result; err = $er.Result; ran = (Test-Path $out)
              args = @(if (Test-Path $out) { Got-Args $out }); token = $(if (Test-Path $out) { [IO.File]::ReadAllLines($out)[-1] }) }
  }
  # The reports in what the launcher printed: 'argv:<words>' or 'clear', and whether each mac is right.
  function Reports([string]$text) {
    return @([regex]::Matches($text, "$([char]27)\]7577;([^$([char]7)]*)$([char]7)") | ForEach-Object {
      $body = $_.Groups[1].Value; $cut = $body.LastIndexOf(':mac=')
      $head = $body.Substring(0, $cut); $mac = $body.Substring($cut + 5)
      $sha = [Security.Cryptography.SHA256]::Create()
      $good = (-join ($sha.ComputeHash($utf8.GetBytes("${head}:$token")) | ForEach-Object { $_.ToString('x2') })) -ceq $mac
      $words = ''
      if ($head -match ':argv=([^:]+)') { $words = (@($Matches[1] -split ',' | ForEach-Object { $utf8.GetString([Convert]::FromBase64String($_)) }) -join '|') }
      [pscustomobject]@{ clear = [bool]($head -match ':clear=1'); words = $words; good = $good }
    })
  }
  $null = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $task 3
  $cfg = [IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json
  $r = Run-Launcher $cfgPath
  Check 'the agent got the start flags' (($r.args | Select-Object -First 8) -join '|') "--model|m1|--effort|high|--session-id|$($cfg.sessionId)|--settings|C:\u\claude-relay-settings.json"
  Check 'the task arrives unchanged (quotes, backslashes, newlines, non-ASCII)' ($r.args[-1] -ceq $task) 'True'
  Check '... as one argument' $r.args.Count 9
  Check 'the agent never sees the resume token' $r.token 'token=absent'
  Check 'its exit code is passed on' $r.code 7
  $rep = Reports $r.text
  Check 'claude: resume registered at the start, cleared when it ends' (@($rep | ForEach-Object { if ($_.clear) { 'clear' } else { 'argv' } }) -join ',') 'argv,clear'
  Check '... both with a right mac' (@($rep | Where-Object { $_.good }).Count) 2
  Check '... the command is this launcher with -Resume and the launch id' $rep[0].words `
    "powershell.exe|-NoProfile|-ExecutionPolicy|Bypass|-File|$wrapperPath|-Config|$cfgPath|-Resume|-Launch|$($cfg.launch)"
  Check '... a first start leaves no restart line' (Test-Path $cfg.resumes) 'False'
  Check '... the token is not in the log' ([IO.File]::ReadAllText($cfg.log).Contains($token)) 'False'
  $r = Run-Launcher $cfgPath @() 0 '' ''
  Check 'no token (an older core): the agent runs, nothing is reported' "$($r.ran)|$(@(Reports $r.text).Count)" 'True|0'
  $r = Run-Launcher $cfgPath @('-Resume', '-Launch', $cfg.launch)
  Check '-Resume: --resume <same id> and the continue prompt' ($r.args -join '|') "--model|m1|--effort|high|--resume|$($cfg.sessionId)|--settings|C:\u\claude-relay-settings.json|$($cfg.continueText)"
  Check '... one restart line with the agent and session' (@([IO.File]::ReadAllLines($cfg.resumes) | Where-Object { $_ -match " claude $($cfg.sessionId)$" }).Count) 1
  Check '... and registered again for the next restart' (@(Reports $r.text)[0].words -like '*|-Resume|-Launch|*') 'True'
  $r = Run-Launcher $cfgPath @('-Resume', '-Launch', 'an-older-launch')
  Check '-Resume of an earlier launch: nothing started' "$($r.ran)|$($r.code)|$($r.text -match 'started again since then')" 'False|0|True'
  [IO.File]::WriteAllText($cfg.done, 'claude-cli/test')
  $r = Run-Launcher $cfgPath @('-Resume', '-Launch', $cfg.launch)
  Check '-Resume with .done there: the agent is not started' "$($r.ran)|$($r.code)|$($r.text -match 'stage 3 finished before the restart')" 'False|0|True'
  Check '... one line, no report' "$(@($r.text.Trim() -split "`n").Count)|$(@(Reports $r.text).Count)" '1|0'
  Remove-Item $cfg.done
  $r = Run-Launcher (Join-Path $script:relayDir 'stage-99.agent.json') @('-Resume')
  Check 'settings gone (a later relay cleared them): nothing started' "$($r.ran)|$($r.code)" 'False|0'

  Write-Host "`nThrough Herdr's shell hop, from a project path with spaces, an apostrophe and &" -ForegroundColor Cyan
  # herdr-app starts a tab's argv as: powershell.exe -Command "& 'a' 'b'" (apostrophes doubled).
  function Run-Hop($argv, [string]$cwd) {
    $out = Join-Path $tmp 'stub.out'; Remove-Item $out -ErrorAction SilentlyContinue
    $line = '& ' + ((@($argv) | ForEach-Object { "'" + ([string]$_).Replace("'", "''") + "'" }) -join ' ')
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'; $psi.Arguments = ((@('-NoProfile', '-Command', $line) | ForEach-Object { Quote-Arg $_ }) -join ' ')
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $cwd
    $env:OSC7577_TOKEN = $token; $env:STUB_OUT = $out; $env:STUB_SLEEP = '0'; $env:STUB_ROLLOUT = ''; $env:STUB_EXIT = '0'
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $er = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(120000)) { $p.Kill(); throw 'the hop did not end' }
    $p.WaitForExit()
    return @{ args = @(if (Test-Path $out) { Got-Args $out }); text = $o.Result; err = $er.Result }
  }
  $oddProj = Join-Path $tmp "my projects\o'brien & co"
  $keptRelay = $script:relayDir
  $script:relayDir = Join-Path $oddProj '.ai\relay'; New-Item -ItemType Directory $script:relayDir -Force | Out-Null
  $hopStage = New-AgentLaunch 'claude' 'executor' 'm1' 'high' $task 2
  $h = Run-Hop $hopStage.argv $oddProj
  $hcfg = [IO.File]::ReadAllText((Join-Path $script:relayDir 'stage-2.agent.json')) | ConvertFrom-Json
  Check 'the task arrives unchanged' ($h.args.Count -eq 9 -and $h.args[-1] -ceq $task) 'True'
  Check '... the session id too' $h.args[5] $hopStage.session
  $rr = @(Reports $h.text)
  Check '... the registered command names the config under that path' $rr[0].words `
    "powershell.exe|-NoProfile|-ExecutionPolicy|Bypass|-File|$wrapperPath|-Config|$(Join-Path $script:relayDir 'stage-2.agent.json')|-Resume|-Launch|$($hcfg.launch)"
  # What herdr-core runs after a loss: exactly the registered words.
  $words = $rr[0].words -split '\|'
  $h = Run-Hop $words $oddProj
  Check '... and running those words resumes the same session' ($h.args -join '|') (($hcfg.resumeArgs + @($hcfg.continueText)) -join '|')
  $script:relayDir = $keptRelay

  Write-Host "`nOpenCode's wrapper is untouched by the setting" -ForegroundColor Cyan
  $script:ocStage = Join-Path $root 'bin\opencode-stage.ps1'
  $oc = @(foreach ($on in @($false, $true)) {
    $script:defaults = [pscustomobject]@{ stageResume = $on }
    $O = New-AgentLaunch 'opencode' 'executor' 'openrouter/x/y' 'high' $msg 12
    "$($O.argv -join '|') ## $($O.taskArgs -join '|') ## $([IO.File]::ReadAllText((Join-Path $script:relayDir 'stage-12.opencode.json')))"
  })
  Check 'argv, task and opencode settings identical on and off' ($oc[0] -ceq $oc[1]) 'True'
  Check '... and it still runs through opencode-stage.ps1' ($oc[1] -match 'bin\\opencode-stage\.ps1\|-Config') 'True'
  Check '... no resume settings written for it' (Test-Path (Join-Path $script:relayDir 'stage-12.agent.json')) 'False'
  $script:ocStage = ''
  foreach ($v in @($false, 'no', '0', 'OFF')) {
    $script:defaults = [pscustomobject]@{ stageResume = $v }
    Check "stageResume $v is off" (Stage-ResumeOn) 'False'
  }
  $script:defaults = $null

  Write-Host "`nCodex: its session id, then the resume" -ForegroundColor Cyan
  $script:agents.codex = @($stub, '--no-daemon')
  $null = New-AgentLaunch 'codex' 'executor' 'm1' 'high' $task 5
  $cpath = Join-Path $script:relayDir 'stage-5.agent.json'
  $ccfg = [IO.File]::ReadAllText($cpath) | ConvertFrom-Json
  $roll = Join-Path $ccfg.sessionsDir ((Get-Date -Format 'yyyy\\MM\\dd') + '\rollout-x-11111111-2222-3333-4444-555555555555.jsonl')
  $r = Run-Launcher $cpath @() 6000 $roll
  $rep = Reports $r.text
  $after = [IO.File]::ReadAllText($cpath) | ConvertFrom-Json
  Check 'the session id is found in the sessions folder' $after.sessionId '11111111-2222-3333-4444-555555555555'
  Check 'resume = codex <same flags> resume <id>' ($after.resumeArgs -join '|') '--no-daemon|-m|m1|-c|model_reasoning_effort=high|resume|11111111-2222-3333-4444-555555555555'
  Check '... the start flags and task are kept' ($after.startArgs[-1] -ceq $task) 'True'
  Check 'registered once it is known, cleared at the end' (@($rep | ForEach-Object { if ($_.clear) { 'clear' } else { 'argv' } }) -join ',') 'argv,clear'
  $r = Run-Launcher $cpath @('-Resume', '-Launch', $ccfg.launch)
  Check '-Resume runs codex .. resume <id> with the continue prompt' ($r.args -join '|') "--no-daemon|-m|m1|-c|model_reasoning_effort=high|resume|11111111-2222-3333-4444-555555555555|$($ccfg.continueText)"
  Remove-Item (Split-Path $ccfg.sessionsDir) -Recurse -Force
  $null = New-AgentLaunch 'codex' 'executor' 'm1' 'high' $task 5
  $r = Run-Launcher $cpath @() 3000
  Check 'before its session file exists: no resume is registered' (@(Reports $r.text).Count) 0
  $ccfg = [IO.File]::ReadAllText($cpath) | ConvertFrom-Json
  $r = Run-Launcher $cpath @('-Resume', '-Launch', $ccfg.launch)
  Check '-Resume without a known session: nothing started' "$($r.ran)|$($r.text -match 'never found')" 'False|True'

  Write-Host "`nWhich Codex session is the stage's" -ForegroundColor Cyan
  $sess = Join-Path $tmp 'sessions'
  $day = Join-Path $sess (Get-Date -Format 'yyyy\\MM\\dd'); New-Item -ItemType Directory $day -Force | Out-Null
  $since = (Get-Date).AddMinutes(-5)
  function Roll([string]$name, [string]$id, [string]$cwd, [int]$minAgo, $source = 'cli') {
    $p = Join-Path $day "rollout-$name.jsonl"
    $o = @{ type = 'session_meta'; payload = @{ id = $id; cwd = $cwd; source = $source } }
    [IO.File]::WriteAllText($p, (($o | ConvertTo-Json -Compress -Depth 5) + "`n{}`n"), $utf8)
    (Get-Item $p).CreationTime = (Get-Date).AddMinutes(-$minAgo)
  }
  Roll 'old' 'old' 'C:\p\one' 30
  Roll 'other' 'other-folder' 'C:\p\two' 4
  Roll 'guard' 'guardian' 'C:\p\one' 3.5 @{ subagent = @{ other = 'guardian' } }
  Roll 'mine' 'mine' 'c:\P\One\' 3
  Roll 'later' 'later-one' 'C:\p\one' 1
  [IO.File]::WriteAllText((Join-Path $day 'rollout-half.jsonl'), '{"type":"session_me')
  Check 'the earliest file made after the launch with this folder (not older, other folders, reviewers)' (Find-CodexSession $sess 'C:\p\one' $since) 'mine'
  Check 'a second folder gets its own' (Find-CodexSession $sess 'C:\p\two' $since) 'other-folder'
  Check 'none for a folder without one' (Find-CodexSession $sess 'C:\p\three' $since) ''
  Check 'no sessions folder: none' (Find-CodexSession (Join-Path $tmp 'nope') 'C:\p\one' $since) ''

  Write-Host "`nNoticing a restart (stubbed hc get)" -ForegroundColor Cyan
  function Hc-Json([int]$id, [string]$state = 'live') { return (@{ pid = $id; state = $state; status = @{ state = 'working' } } | ConvertTo-Json -Compress) }
  $t = Test-StageRestart 100 (Hc-Json 100) 0 0;  Check 'same first process: nothing' "$($t.restarted)|$($t.pid)" 'False|100'
  $t = Test-StageRestart 100 (Hc-Json 200) 0 1;  Check 'another one, log grew: restarted and resumed' "$($t.restarted)|$($t.resumed)|$($t.pid)" 'True|True|200'
  $t = Test-StageRestart 100 (Hc-Json 200) 1 1;  Check 'another one, log unchanged: restarted, a shell' "$($t.restarted)|$($t.resumed)" 'True|False'
  $t = Test-StageRestart 100 (Hc-Json 200 'finished') 0 0;  Check 'a finished terminal is no restart' "$($t.restarted)|$($t.pid)" 'False|100'
  $t = Test-StageRestart 0 (Hc-Json 200) 0 0;    Check 'nothing known before: no restart, remembered' "$($t.restarted)|$($t.pid)" 'False|200'
  $t = Test-StageRestart 100 'not json' 0 0;     Check 'an unreadable answer: nothing' "$($t.restarted)|$($t.pid)" 'False|100'
  # Seen live while herdr-core recovers a terminal: state 'live' with no pid yet.
  $t = Test-StageRestart 100 '{"state":"live","pid":null}' 0 0; Check 'mid-recovery (live, no pid yet): nothing, the old pid is kept' "$($t.restarted)|$($t.pid)" 'False|100'

  $script:told = @(); $script:typed = 0
  function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '', [string]$kind = 'info', [string]$key = '') { $script:told += "$kind|$level|$title" }
  function Send-Agent { $script:typed++ }
  function Send-Nudge { $script:typed++ }
  function Invoke-Native { $script:typed++; throw 'the restart check must not call hc' }
  $st = [pscustomobject]@{ Role = 'executor' }
  $entry = [ordered]@{ switches = @() }
  Reset-Watch
  $relayDir = $script:relayDir
  $log = Join-Path $relayDir 'stage-8.resumes.log'; Remove-Item $log -ErrorAction SilentlyContinue
  Start-RestartWatch 't8' 8 (Hc-Json 100)
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 100)
  Check 'same process: no record, no notice' "$(@($entry.switches).Count)|$($script:told.Count)" '0|0'
  $script:watch.nudges = 1; $script:watch.changed = (Get-Date).AddHours(-1); $script:watch.seen = @{ 'E1' = $true }
  Add-Content $log 'x claude s'
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 200) 6>$null
  Check 'resumed: one record' ($entry.switches -join ';' -replace '^\d\d:\d\d ', '') "the stage's terminal was restarted: resumed on its session"
  Check '... one info notice' ($script:told -join ';') "info|info|proj: stage 8 was restarted; resumed on its session"
  Check '... the stall and quota watch starts again' "$($script:watch.nudges)|$(((Get-Date) - $script:watch.changed).TotalMinutes -lt 1)" '0|True'
  Check '... handled quota messages stay handled' $script:watch.seen.ContainsKey('E1') 'True'
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 200)
  Check '... told once per restart' "$(@($entry.switches).Count)|$($script:told.Count)" '1|1'
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 300) 6>$null
  Check 'a shell: judged at the next look (the agent may not be back yet)' "$(@($entry.switches).Count)|$($script:told.Count)" '1|1'
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 300) 6>$null
  Check '... then recorded' ($entry.switches[-1] -replace '^\d\d:\d\d ', '') "the stage's terminal was restarted: came back as a shell; its agent did not resume"
  Check '... and told once' "$($script:told.Count)|$($script:told[-1])" '2|info|warning|proj: stage 8 was restarted; came back as a shell; its agent did not resume'
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 300)
  Check '... not again' $script:told.Count 2
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 400) 6>$null
  Add-Content $log 'y claude s'
  Update-StageRestart 't8' $entry $st 8 (Hc-Json 400) 6>$null
  Check 'the agent came back a moment later: resumed' "$($script:told.Count)|$($script:told[-1])" '3|info|info|proj: stage 8 was restarted; resumed on its session'
  Update-StageRestart 't9' $entry $st 8 (Hc-Json 500)
  Check 'another terminal (a takeover): remembered anew, no notice' "$($script:told.Count)|$($script:restartWatch.pid)" '3|500'
  Check 'nothing was typed into any terminal, no hc call' $script:typed 0

  Write-Host "`nThe task hint under a new stage tab (stubbed hc get)" -ForegroundColor Cyan
  $plain = 'task in .ai\relay\stage-2.task.txt (it is in the agent''s start command; if the agent did not start, give it that file by hand)'
  Check 'no first_message (today: the task is in the start command)' (Get-TaskHint 2 (Hc-Json 100)) $plain
  Check 'sent as a first message' (Get-TaskHint 2 '{"first_message":{"sent":true}}') $plain
  Check 'no answer from hc' (Get-TaskHint 2 '') $plain
  Check 'Herdr says it did not send it' (Get-TaskHint 2 '{"first_message":{"sent":false,"reason":"not ready"}}') `
    "Herdr has not sent the task (not ready): if it doesn't appear in the tab, answer what the agent asks there, then give it .ai\relay\stage-2.task.txt"

  Write-Host "`nCleanup and settings" -ForegroundColor Cyan
  function Proc([int]$id, [int]$parent, [string]$name, [string]$line) { return [pscustomobject]@{ ProcessId = $id; ParentProcessId = $parent; Name = $name; CommandLine = $line } }
  $line = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\k\bin\agent-stage.ps1 -Config $Folder\.ai\relay\stage-1.agent.json"
  $procs = @{ 10 = (Proc 10 1 'powershell.exe' 'powershell.exe -NoExit'); 11 = (Proc 11 10 'powershell.exe' $line); 12 = (Proc 12 99 'powershell.exe' $line)
              13 = (Proc 13 99 'powershell.exe' ($line -replace [regex]::Escape($Folder), 'C:\elsewhere')); 14 = (Proc 14 99 'powershell.exe' 'powershell.exe -File other.ps1') }
  Check 'only an orphaned launcher of this project is a leftover (never a live one)' (@(Select-OrphanLaunchers $procs $Folder | ForEach-Object { $_.ProcessId }) -join ',') '12'
  # The tab's shell hop names the launcher too; its parent is the terminal's holder, which is alive.
  $hop = "powershell.exe -NoExit -Command `"& 'powershell.exe' '-File' 'C:\k\bin\agent-stage.ps1' '-Config' '$Folder\.ai\relay\stage-1.agent.json'`""
  $live = @{ 20 = (Proc 20 1 'hc.exe' 'hc.exe hold'); 21 = (Proc 21 20 'powershell.exe' $hop); 22 = (Proc 22 21 'powershell.exe' $line) }
  Check '... a live stage (holder, shell hop, launcher) has none' (@(Select-OrphanLaunchers $live $Folder).Count) 0
  $src = [IO.File]::ReadAllText((Join-Path $root 'ai-relay.ps1'))
  $keep = [regex]::Match($src, "(?m)^\`$script:cleanupKeep = '(.*)'\s*$").Groups[1].Value
  Check 'a live launcher is kept by the stage cleanup' ($line -match $keep) 'True'
  Check 'relay cleanup ends the orphaned ones' ($src -match '\$orph \+= @\(Select-OrphanLaunchers ') 'True'
  Check 'a new run drops the earlier run''s resume settings and restart logs' ($src -match "foreach \(\`$f in @\('stage-\*\.agent\.json', 'stage-\*\.resumes\.log'\)\)") 'True'
  . (Join-Path $root 'relay-config.ps1')
  $c = @(Get-ConfigCatalog | Where-Object { $_.key -eq 'stageResume' })
  Check 'stageResume is a known bool setting, on by default' "$($c.Count)|$($c[0].type)|$($c[0].default)" '1|bool|True'
  foreach ($f in @('bin\agent-stage.ps1', 'tests\relay-resume.tests.ps1')) {
    Check "$f is ASCII" (@([IO.File]::ReadAllBytes((Join-Path $root $f)) | Where-Object { $_ -gt 127 }).Count) 0
  }
}
finally {
  foreach ($n in $savedEnv.Keys) { if ($null -eq $savedEnv[$n]) { Remove-Item -LiteralPath "Env:\$n" -ErrorAction SilentlyContinue } else { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) } }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "`n$($script:pass) passed, $($script:fail) failed" -ForegroundColor $(if ($script:fail) { 'Red' } else { 'Green' })
if ($script:fail) { exit 1 } else { exit 0 }
