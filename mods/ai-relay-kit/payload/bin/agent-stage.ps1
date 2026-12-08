# agent-stage.ps1 - runs the Claude or Codex of one relay stage (T-044, D-082). Started by ai-relay.ps1 in the stage's
# Herdr tab when the setting stageResume is on.
#
# Why: stage tabs are kept, but neither Claude nor Codex tells Herdr how to start them again, so after a reboot or a
# core restart a stage came back as a plain shell. This script tells herdr-core how (OSC 7577, the Program Resume
# Protocol): the resume command is this script again with -Resume, which starts the same agent on the same conversation
# with one "carry on" prompt - unless the stage's .done marker is already there.
#
# The report: ESC ] 7577 ; pid=<owner>:time=<unix s>:argv=<b64>,<b64>..:cwd=<b64>:mac=<hex> BEL
# mac = SHA-256 of '<everything before :mac=>:<OSC7577_TOKEN>'. Clear: pid=..:time=..:clear=1:mac=...
# OSC7577_TOKEN is a per-terminal secret: never printed, logged or stored, and removed from what the agent inherits.
#
# Config (JSON, written by the relay): { stage, agent, launch, exe, startArgs: [...], resumeArgs: [...], sessionId,
# done, task, continueText, resumes, log, sessionsDir, env: { NAME: value }, tempDir }. env (T-052, D-099) is added to the
# agent's environment (Claude: CLAUDE_CODE_TMPDIR = the stage's own temp folder, tempDir); the folder's marker learns this
# launcher's and the agent's process ids, so the relay removes the folder only once both are gone. Old configs have neither. The agent's task is its last startArgs element: no quoting by
# Herdr's shell hop. Never `& exe @args` (D-002): ProcessStartInfo + Quote-Arg.
param([Parameter(Mandatory = $true)][string]$Config, [switch]$Resume, [string]$Launch = '', [switch]$NoStart)

$ErrorActionPreference = 'Stop'

# Same rules as Quote-Arg in ai-relay.ps1 (CommandLineToArgvW / MSVC).
function Quote-Arg([string]$s) {
  if ($s.Length -gt 0 -and $s -notmatch '[\s"]') { return $s }
  $s = [regex]::Replace($s, '(\\*)"', { param($m) $m.Groups[1].Value + $m.Groups[1].Value + '\"' })
  $s = [regex]::Replace($s, '(\\+)$', { param($m) $m.Groups[1].Value + $m.Groups[1].Value })
  return '"' + $s + '"'
}
function Join-Args($list) { return ((@($list) | ForEach-Object { Quote-Arg ([string]$_) }) -join ' ') }

function Get-UnixSeconds { return [int64]([DateTime]::UtcNow - (New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc))).TotalSeconds }
# One OSC 7577 report: a resume command ($words), or its removal ($words empty). No token -> '' (nothing to print:
# this terminal takes no resume commands, e.g. a core older than 0.1.23 or a plain console).
function Format-Resume7577([string]$token, [int]$ownerPid, [int64]$time, [string[]]$words, [string]$cwd) {
  if (-not $token) { return '' }
  $utf = New-Object System.Text.UTF8Encoding($false)
  $b64 = { param($s) [Convert]::ToBase64String($utf.GetBytes([string]$s)) }
  $body = "pid=${ownerPid}:time=${time}"
  if (@($words).Count) {
    $body += ':argv=' + ((@($words) | ForEach-Object { & $b64 $_ }) -join ',')
    if ($cwd) { $body += ':cwd=' + (& $b64 $cwd) }
  } else { $body += ':clear=1' }
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $mac = -join ($sha.ComputeHash($utf.GetBytes("${body}:$token")) | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
  return "$([char]27)]7577;${body}:mac=$mac$([char]7)"
}

# The command the core runs after a loss: this script again, for this launch only (a later relay or takeover writes a
# new config under the same name, and an old terminal must not resume that one).
function Get-ResumeWords([string]$script, [string]$configPath, [string]$launchId) {
  $w = @('powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Config', $configPath, '-Resume')
  if ($launchId) { $w += @('-Launch', $launchId) }
  return $w
}

# What this start does: @{ run = $true; args = [...] } or @{ run = $false; why = '...' }.
function Get-StageRun($cfg, [bool]$resume, [string]$launchId) {
  if (-not $resume) { return @{ run = $true; args = @($cfg.startArgs) } }
  if ($launchId -and [string]$cfg.launch -ne $launchId) { return @{ run = $false; why = "stage $($cfg.stage) was started again since then; nothing is resumed in this terminal" } }
  if ($cfg.done -and (Test-Path -LiteralPath ([string]$cfg.done))) { return @{ run = $false; why = "stage $($cfg.stage) finished before the restart" } }
  if (-not @($cfg.resumeArgs).Count) { return @{ run = $false; why = "stage $($cfg.stage): its $($cfg.agent) session id was never found, so it can't be resumed" } }
  return @{ run = $true; args = @(@($cfg.resumeArgs) + @([string]$cfg.continueText)) }
}

# Codex picks its own session id: it is in the first line of ~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl
# ({"type":"session_meta","payload":{"id":..,"cwd":..}}). Ours: the earliest such file created after the launch whose
# cwd is the stage's folder (two Codex stages in one folder must not take each other's). Codex's own reviewer sessions
# (source.subagent) are skipped.
function Find-CodexSession([string]$sessionsDir, [string]$cwd, [datetime]$since) {
  if (-not $sessionsDir -or -not (Test-Path -LiteralPath $sessionsDir)) { return '' }
  $norm = { param($p) (([string]$p) -replace '^\\\\\?\\', '').Replace('/', '\').TrimEnd('\').ToLower() }
  $want = & $norm $cwd
  $files = @()
  # Only the day folders the launch can be in (the sessions folder holds months of files).
  foreach ($d in @($since.AddDays(-1), $since, $since.AddDays(1))) {
    $day = Join-Path $sessionsDir ('{0:0000}\{1:00}\{2:00}' -f $d.Year, $d.Month, $d.Day)
    if (Test-Path -LiteralPath $day) { $files += @(Get-ChildItem -LiteralPath $day -Filter 'rollout-*.jsonl' -File -ErrorAction SilentlyContinue) }
  }
  foreach ($f in @($files | Where-Object { $_.CreationTime -ge $since } | Sort-Object CreationTime, Name)) {
    $line = ''
    try {
      $fs = New-Object IO.FileStream($f.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
      $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
      try { $line = [string]$sr.ReadLine() } finally { $sr.Dispose() }
      $m = $line | ConvertFrom-Json
    } catch { continue }   # half-written: next time
    if ([string]$m.type -ne 'session_meta' -or -not $m.payload.id) { continue }
    if ($m.payload.source -and $m.payload.source.PSObject.Properties['subagent']) { continue }
    if ((& $norm $m.payload.cwd) -ne $want) { continue }
    return [string]$m.payload.id
  }
  return ''
}

# T-052 (D-099): the stage's temp folder marker (.relay-stage.json, made by the relay) records the processes that use the
# folder: this launcher and the agent, each with its start time (an id alone can be given out again). A resume overwrites them.
# Returns $true when the marker was updated; never throws.
function Update-StageMarker([string]$tempDir, [int]$launcherPid, [string]$launcherStart, [int]$agentPid, [string]$agentStart) {
  try {
    if (-not $tempDir) { return $false }
    $p = Join-Path $tempDir '.relay-stage.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    $m = [IO.File]::ReadAllText($p) | ConvertFrom-Json
    $m.launcherPid = $launcherPid; $m.launcherStart = $launcherStart; $m.agentPid = $agentPid; $m.agentStart = $agentStart
    [IO.File]::WriteAllText($p, ($m | ConvertTo-Json -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
    return $true
  } catch { return $false }
}
# A process's start time as the marker keeps it ('' when it can't be read, e.g. it has already ended).
function Get-StartText($proc) { try { return $proc.StartTime.ToString('o') } catch { return '' } }

if ($NoStart) { return }   # tests dot-source the functions above

# The token stays in this process only: the agent and everything it starts never see it.
$token = [string]$env:OSC7577_TOKEN
Remove-Item Env:OSC7577_TOKEN -ErrorAction SilentlyContinue

if (-not (Test-Path -LiteralPath $Config)) { Write-Host "agent-stage: this stage's settings are gone ($Config); nothing is started."; exit 0 }
$cfg = [IO.File]::ReadAllText($Config) | ConvertFrom-Json
function Write-Log([string]$t) { try { if ($cfg.log) { [IO.File]::AppendAllText([string]$cfg.log, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $t`r`n") } } catch {} }

$run = Get-StageRun $cfg ([bool]$Resume) $Launch
if (-not $run.run) { Write-Host $run.why -ForegroundColor Green; Write-Log $run.why; exit 0 }

$cwd = (Get-Location).ProviderPath
$self = $PSCommandPath
$script:registered = $false
function Send-Resume7577([string[]]$words) {
  $seq = Format-Resume7577 $token $PID (Get-UnixSeconds) $words $cwd
  if (-not $seq) { return }
  try { [Console]::Out.Write($seq); [Console]::Out.Flush(); $script:registered = [bool]@($words).Count } catch {}
}
function Register-Resume { Send-Resume7577 (Get-ResumeWords $self $Config ([string]$cfg.launch)) }

# While Windows shuts down the agent may end before this script does: then the resume command must stay.
$sys = $null
try { $sys = Add-Type -Namespace AiRelayStage -Name Sys -PassThru -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);' } catch {}

# Ctrl+C from an interrupt is for the agent, not for this script (it would leave the agent without its parent).
$ctrlC = $false; try { $ctrlC = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch {}

# The agent shares this console, so its screen, keys and OSC 7501 status reach Herdr as when it is started directly.
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = [string]$cfg.exe; $psi.Arguments = (Join-Args $run.args); $psi.UseShellExecute = $false
$psi.WorkingDirectory = $cwd
# T-052: the stage's own environment (CLAUDE_CODE_TMPDIR); its folder is made again if it went (a resume after a clean-up).
if ($cfg.PSObject.Properties['env'] -and $cfg.env) {
  if ($cfg.PSObject.Properties['tempDir'] -and [string]$cfg.tempDir) { try { New-Item -ItemType Directory -Path ([string]$cfg.tempDir) -Force | Out-Null } catch {} }
  foreach ($e in $cfg.env.PSObject.Properties) { $psi.EnvironmentVariables[[string]$e.Name] = [string]$e.Value }
}
$since = (Get-Date).AddSeconds(-2)
try { $proc = [System.Diagnostics.Process]::Start($psi) }
catch { Write-Host "agent-stage: couldn't start $($cfg.exe): $($_.Exception.Message)" -ForegroundColor Red; Write-Log "start failed: $($_.Exception.Message)"; exit 1 }
Write-Log "started $($cfg.agent) pid $($proc.Id)$(if ($Resume) { ' (resumed)' })"
if ($cfg.PSObject.Properties['tempDir'] -and [string]$cfg.tempDir) {
  if (-not (Update-StageMarker ([string]$cfg.tempDir) $PID (Get-StartText (Get-Process -Id $PID)) $proc.Id (Get-StartText $proc))) { Write-Log "temp folder marker not updated ($($cfg.tempDir))" }
}
if ($Resume) {
  # The relay tells a resumed stage from one that came back as a shell by this file growing.
  try { [IO.File]::AppendAllText([string]$cfg.resumes, "$(Get-Date -Format 'yyyy-MM-ddTHH:mm:ss') $($cfg.agent) $($cfg.sessionId)`r`n") } catch {}
}
$find = $false
if (@($cfg.resumeArgs).Count) { Register-Resume }
elseif ([string]$cfg.agent -eq 'codex' -and $token) { $find = $true }

while (-not $proc.WaitForExit(2000)) {
  if (-not $find) { continue }
  $id = ''
  try { $id = Find-CodexSession ([string]$cfg.sessionsDir) $cwd $since } catch { Write-Log "session search failed: $($_.Exception.Message)" }
  if ($id) {
    $find = $false
    try {
      # The same launch still? (A takeover writes a new config under this name.)
      if (([IO.File]::ReadAllText($Config) | ConvertFrom-Json).launch -eq $cfg.launch) {
        $cfg.sessionId = $id
        $cfg.resumeArgs = @(@($cfg.startArgs | Select-Object -First (@($cfg.startArgs).Count - 1)) + @('resume', $id))
        [IO.File]::WriteAllText($Config, ($cfg | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
        Register-Resume
        Write-Log "codex session $id found: resume registered"
      }
    } catch { Write-Log "couldn't register the resume: $($_.Exception.Message)" }
  } elseif (((Get-Date) - $since).TotalSeconds -ge 90) { $find = $false; Write-Log 'no codex session file after 90 s: this stage would come back as a shell' }
}
$code = $(try { $proc.ExitCode } catch { 0 })
try { [Console]::TreatControlCAsInput = $ctrlC } catch {}
$down = $false; try { $down = ($sys::GetSystemMetrics(0x2000) -ne 0) } catch {}   # SM_SHUTTINGDOWN
if ($down) { Write-Log 'Windows is shutting down: the resume command stays'; Start-Sleep -Seconds 120 }
elseif ($script:registered) { Send-Resume7577 @() }   # an ended stage never comes back
Write-Log "$($cfg.agent) exited (code $code)"
exit $code
