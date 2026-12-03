# opencode-stage.ps1 - runs the OpenCode of one relay stage (D-041). Started by ai-relay.ps1 in the stage's Herdr tab.
#
# Two things OpenCode doesn't do by itself:
# 1. Tell Herdr its state. Herdr shows a program as an agent only when it prints OSC 7501 itself
#    (ESC ] 7501 ; app=<name>:state=<idle|working|blocked|done> BEL); OpenCode prints none, so `hc ls` showed
#    'agent: powershell.exe' with no status. This script starts OpenCode with its built-in server on a free local port,
#    asks it every 2 s (GET /session/status, /permission, /question) and reports working / idle / blocked.
# 2. End when the stage is done. OpenCode stays open after --prompt; on 2026-12-01 (a client project) a done tester's
#    opencode.exe kept running next to a later stage in the same folder. Once the relay's .done marker is in and
#    OpenCode is idle (or graceSeconds passed), this script quits OpenCode (/exit, so it prints how to resume the
#    session), ends its process tree if it didn't quit, reports done and exits. The tab and its shell stay.
#
# Config (JSON, written by the relay): { exe, args: [...], done: <marker path>, graceSeconds, log }.
# Never `& exe @args` (D-002): the command line is built with the standard Windows quoting rules (Quote-Arg).
param([Parameter(Mandatory = $true)][string]$Config, [switch]$NoStart)

$ErrorActionPreference = 'Stop'
$esc = [char]27; $bel = [char]7

# Same rules as Quote-Arg in ai-relay.ps1 (CommandLineToArgvW / MSVC).
function Quote-Arg([string]$s) {
  if ($s.Length -gt 0 -and $s -notmatch '[\s"]') { return $s }
  $s = [regex]::Replace($s, '(\\*)"', { param($m) $m.Groups[1].Value + $m.Groups[1].Value + '\"' })
  $s = [regex]::Replace($s, '(\\+)$', { param($m) $m.Groups[1].Value + $m.Groups[1].Value })
  return '"' + $s + '"'
}
function Join-Args($list) { return ((@($list) | ForEach-Object { Quote-Arg ([string]$_) }) -join ' ') }

# The OSC 7501 report Herdr reads. Fields are colon-separated key=value; values must not hold ':' or ';'.
function Format-Report([string]$state, [string]$kind = '') {
  $f = "app=opencode:state=$state"
  if ($kind) { $f += ":kind=$kind" }
  return "$esc]7501;$f$bel"
}
function Send-Report([string]$state, [string]$kind = '') {
  try { [Console]::Out.Write((Format-Report $state $kind)); [Console]::Out.Flush() } catch {}
}

# State from OpenCode's server answers: a pending permission or question = blocked; a busy or retrying session = working.
# (Windows PowerShell 5.1 returns '[]' from ConvertFrom-Json as ONE item, an empty array: count by enumerating.)
function Count-Json([string]$json) { $a = ConvertFrom-Json $json; return @($a | ForEach-Object { $_ } | Where-Object { $null -ne $_ }).Count }
function Get-OcState([string]$statusJson, [string]$permJson, [string]$questionJson) {
  try { if ((Count-Json $permJson) -gt 0) { return @{ state = 'blocked'; kind = 'permission' } } } catch {}
  try { if ((Count-Json $questionJson) -gt 0) { return @{ state = 'blocked'; kind = 'question' } } } catch {}
  try {
    $s = $statusJson | ConvertFrom-Json
    foreach ($p in @($s.PSObject.Properties)) { if ([string]$p.Value.type -in @('busy', 'retry')) { return @{ state = 'working'; kind = '' } } }
    return @{ state = 'idle'; kind = '' }
  } catch { return $null }
}

# opencode.exe itself: fnm/npm put a .ps1/.cmd shim on PATH; the real binary sits in node_modules beside it.
function Resolve-OpenCode([string]$name) {
  if ($name -match '\.exe$' -and (Test-Path -LiteralPath $name)) { return $name }
  foreach ($c in @(Get-Command $name -All -ErrorAction SilentlyContinue)) {
    $src = [string]$c.Source
    if ($src -match '\.exe$') { return $src }
    $bin = Join-Path (Split-Path $src) 'node_modules\opencode-ai\bin\opencode.exe'
    if (Test-Path -LiteralPath $bin) { return $bin }
  }
  return $null
}

function Get-FreePort {
  $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  $l.Start(); $port = ([System.Net.IPEndPoint]$l.LocalEndpoint).Port; $l.Stop()
  return $port
}

if ($NoStart) { return }   # tests dot-source the functions above

$cfg = [IO.File]::ReadAllText($Config) | ConvertFrom-Json
$logFile = if ($cfg.log) { [string]$cfg.log } else { [IO.Path]::ChangeExtension($Config, '.log') }
function Write-Log([string]$t) { try { [IO.File]::AppendAllText($logFile, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $t`r`n") } catch {} }
$grace = if ($cfg.graceSeconds) { [int]$cfg.graceSeconds } else { 30 }

$exe = Resolve-OpenCode ([string]$cfg.exe)
if (-not $exe) { Write-Host "opencode-stage: can't find opencode.exe ($($cfg.exe))." -ForegroundColor Red; Write-Log 'opencode.exe not found'; exit 1 }
$port = Get-FreePort
$base = "http://127.0.0.1:$port"
$argLine = Join-Args (@($cfg.args) + @('--port', "$port"))

# Ctrl+C from an interrupt is for OpenCode, not for this script (it would leave OpenCode without its watcher).
$ctrlC = $false; try { $ctrlC = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch {}

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $exe; $psi.Arguments = $argLine; $psi.UseShellExecute = $false
$psi.WorkingDirectory = (Get-Location).ProviderPath
$proc = [System.Diagnostics.Process]::Start($psi)
Write-Log "started opencode pid $($proc.Id) port $port"
Send-Report 'working'

function Invoke-Oc([string]$method, [string]$path, [string]$body = '') {
  $req = [System.Net.HttpWebRequest]::Create("$base$path")
  $req.Method = $method; $req.Timeout = 3000; $req.ReadWriteTimeout = 3000; $req.Proxy = $null
  if ($body) {
    $req.ContentType = 'application/json'
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    $req.ContentLength = $bytes.Length
    $st = $req.GetRequestStream(); $st.Write($bytes, 0, $bytes.Length); $st.Close()
  } elseif ($method -eq 'POST') { $req.ContentLength = 0 }
  $resp = $req.GetResponse()
  try { return (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } finally { $resp.Close() }
}

$last = 'working'; $lastKind = ''; $seenBusy = $false; $started = Get-Date; $doneAt = $null; $how = ''
while (-not $proc.HasExited) {
  Start-Sleep -Seconds 2
  if ($proc.HasExited) { break }
  $now = $null
  try { $now = Get-OcState (Invoke-Oc 'GET' '/session/status') (Invoke-Oc 'GET' '/permission') (Invoke-Oc 'GET' '/question') } catch {}
  if ($now) {
    if ($now.state -eq 'working') { $seenBusy = $true }
    # Right after the start the prompt may not be submitted yet: not 'idle' until it has worked once (or 60 s).
    if ($now.state -eq 'idle' -and -not $seenBusy -and ((Get-Date) - $started).TotalSeconds -lt 60) { $now = @{ state = 'working'; kind = '' } }
    if ($now.state -ne $last -or $now.kind -ne $lastKind) { Send-Report $now.state $now.kind; Write-Log "state $($now.state) $($now.kind)"; $last = $now.state; $lastKind = $now.kind }
  }
  if (-not $doneAt -and $cfg.done -and (Test-Path -LiteralPath ([string]$cfg.done))) { $doneAt = Get-Date; Write-Log 'done marker seen' }
  if ($doneAt -and (($last -eq 'idle') -or ((Get-Date) - $doneAt).TotalSeconds -ge $grace)) {
    # Quit the way a user does (/exit + Enter): OpenCode restores the terminal and prints how to resume the session.
    try {
      [void](Invoke-Oc 'POST' '/tui/clear-prompt'); [void](Invoke-Oc 'POST' '/tui/append-prompt' '{"text":"/exit"}')
      $hc = Join-Path $env:LOCALAPPDATA 'Programs\herdr-core\hc.exe'
      if ($env:HC_TERMINAL_ID -and (Test-Path -LiteralPath $hc)) {
        $kp = New-Object System.Diagnostics.ProcessStartInfo
        $kp.FileName = $hc; $kp.Arguments = (Join-Args @('keys', $env:HC_TERMINAL_ID, 'enter')); $kp.UseShellExecute = $false; $kp.CreateNoWindow = $true
        $kp.RedirectStandardOutput = $true; $kp.RedirectStandardError = $true
        $k = [System.Diagnostics.Process]::Start($kp); [void]$k.WaitForExit(15000)
      } else { [void](Invoke-Oc 'POST' '/tui/submit-prompt') }
    } catch {}
    if ($proc.WaitForExit(10000)) { $how = 'quit OpenCode (/exit)' }
    else {
      $tk = New-Object System.Diagnostics.ProcessStartInfo
      $tk.FileName = 'taskkill.exe'; $tk.Arguments = "/pid $($proc.Id) /t /f"; $tk.UseShellExecute = $false; $tk.CreateNoWindow = $true
      $tk.RedirectStandardOutput = $true; $tk.RedirectStandardError = $true
      $t = [System.Diagnostics.Process]::Start($tk); [void]$t.WaitForExit(30000)
      [void]$proc.WaitForExit(5000)
      # The killed TUI can't restore the terminal: leave its screen, show the cursor, stop mouse and key modes.
      try { [Console]::Out.Write("$esc[?1049l$esc[?25h$esc[?1000l$esc[?1002l$esc[?1003l$esc[?1006l$esc[?2004l$esc[<u") } catch {}
      $how = 'ended OpenCode (it did not quit: process tree ended)'
    }
    break
  }
}
try { [Console]::TreatControlCAsInput = $ctrlC } catch {}
if ($doneAt) {
  Send-Report 'done'
  Write-Log "stage done: $how"
  Write-Host ''
  Write-Host "Stage done: the relay $how." -ForegroundColor Green
  exit 0
}
$code = $(try { $proc.ExitCode } catch { 0 })
Send-Report 'idle'
Write-Log "opencode exited by itself (code $code) before the stage was done"
exit $code
