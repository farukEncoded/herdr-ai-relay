# ai-relay.ps1 - run a project through several AI agents in Herdr, one after another,
# then repeat the fix loop (executor -> tester -> reviewer) until the reviewer approves.
# Roles come from a team (-Team; "coding" built in, more in relay-defaults.json); its judge decides.
#
# Each stage opens a new Herdr tab in the project's space, starts that stage's agent with its
# role and the goal as the first message, waits until the agent has finished its protocol
# end-of-session steps, then starts the next stage.
#
# EASIEST: in a Herdr PowerShell tab inside your project's space, type  relay  and answer the questions
# (or pick "AI Relay" from Herdr's + menu). With no -Folder/-Goal it asks you everything.
# Or with options:
#   powershell -ExecutionPolicy Bypass -File "$HOME\.agents\protocol\ai-relay.ps1" -Folder "C:\Projects\todo-app" -Goal "a small Python to-do CLI app"
# Options:
#   -Stages "planner=claude,executor=antigravity,tester=codex,reviewer=claude"   first pass (role=agent, in order)
#           -Stages ""  skips the first pass (e.g. to only run fix rounds on an existing project)
#   -Loop   "executor=antigravity,tester=codex,reviewer=claude"   repeated while the reviewer requests changes
#   -MaxRounds 3            fix rounds at most (0 = no loop)
#   -AskEachRound           ask you before starting each fix round
#   -TimeoutMin 60          minutes per stage before asking you what to do
#   -NoRulesCheck           skip the "which rules / which signature" check question
#   -Queue                  big plans: the team's planning role splits the goal into task files, each with a line
#           "Relay: executor=codex, tester=claude, reviewer=claude" (agents picked from "strengths" in
#           relay-defaults.json) and writes their order to .ai/relay/queue.txt. You approve the queue; then each task
#           gets its own mini-relay (the non-planning roles, with fix rounds) with its own agents, one task at a time.
#   -Tasks "T-010,T-011"    queue these existing task files instead of planning (their Relay: lines still apply).
#   -Team coding            which team: its roles, order, each role's job, agents, effort and its judge.
#           "coding" (planner, executor, tester, reviewer) is built in; add your own under "teams" in
#           relay-defaults.json. Stages/Loop then default to the team's roles (once-roles only in the first pass).
#   -Effort "recommended"   reasoning effort per role, for whichever agent has that role
#           (Claude/Antigravity: --effort, Codex: -c model_reasoning_effort=). Levels: low, medium,
#           high, xhigh, max, or default (the agent's own setting). "recommended" =
#           planner=high,executor=high,tester=medium,reviewer=high. "none" = every agent's own default.
#           Roles not listed use the agent's default. e.g. -Effort "planner=xhigh,tester=low"
#           Build roles always run at high or above (xhigh/max are kept), whatever is asked.
#   -Model "default"        model per role (default = each agent's own). Names per agent:
#           claude: fable, opus, sonnet, haiku   codex: sol, astra, terra, luna
#           antigravity: flash, sonnet, opus, gpt-oss   (or a full model id). e.g. -Model "planner=fable,tester=astra"
#           Antigravity's Claude/GPT models take no effort level (they think at a fixed level).
#   -Profile content        a named profile (relay-defaults.json selection.profiles or .ai/relay-profile.json).
#   -SkipPermissions        start agents without permission checks this run (D-036); per project: relay-defaults.json
#           permissions.skipProjects. -KeepPermissions always keeps them.
#
# MODEL SELECTION (D-034, relay-select.ps1, docs/model-selection.md): per stage, agent + model + effort come from
# five levels, most specific first: stage (relay switch) > task (its Relay: line) > run (-Profile/-Stages/-Model/
# -Effort) > project (.ai/relay-profile.json) > global (relay-defaults.json "selection" + the team). A task line:
#   Relay: profile=content, executor=claude:sonnet@high, tester=claude:haiku|codex:luna, reviewer=claude:opus
# Chains (a|b) are tried in order; the first that fits now (quota, budget, listing) runs. Testers and reviewers may
# step down a model on small re-checks; a tester that passed what the reviewer then failed is escalated.
#   relay switch executor=codex:sol [-SwitchScope run]   change the next stage (or the rest of the run) live
#   relay explain [T-037]                                show what each role would get and why; starts nothing
#
# CONTROL WHILE IT RUNS:
#   STOP  : create the file  <project>\.ai\relay\STOP   -> stops after the current stage finishes
#   PAUSE : create the file  <project>\.ai\relay\PAUSE  -> waits before the next stage until you delete it
#   Ctrl+C in the relay's tab -> stops the relay at once (agents already running keep running in their tabs)
#   Esc in an agent's tab     -> interrupts that agent's current turn (you can then talk to it yourself)

param(
  [string]$Folder = '',
  [string]$Goal = '',
  [string]$Stages = 'planner=claude,executor=antigravity,tester=codex,reviewer=claude',
  [string]$Loop = 'executor=antigravity,tester=codex,reviewer=claude',
  [int]$MaxRounds = 3,
  [switch]$AskEachRound,
  [int]$TimeoutMin = 60,
  [switch]$NoRulesCheck,
  [Alias('ClaudeEffort')][string]$Effort = 'recommended',
  [string]$Model = 'default',
  [string]$HereTerminal = '',   # an agent's own Herdr terminal (its HC_TERMINAL_ID) that takes the stages marked 'here'
  [string]$HereAgent = '',      # which agent that is: claude, codex or antigravity
  [string]$Team = '',           # which team's roles, order and jobs (relay-defaults.json "teams"); default "coding"
  [switch]$Queue,               # plan first, then one mini-relay per task, each with the agents its task file names
  [switch]$PauseOnUnapproved,   # hold the queue if a task still lacks approval after its fix rounds
  [switch]$KeepPermissions,     # keep normal agent permissions even in overnight mode (and in skip-listed projects)
  [switch]$SkipPermissions,     # daytime too: start agents without permission checks, as overnight does (D-036)
  [string]$Tasks = '',          # queue these task ids (e.g. "T-010,T-011") instead of planning them
  [switch]$Overnight,           # unattended: no questions, all permissions skipped, own git branch, watchdog, cycles
  [string]$Until = '',          # overnight: no new task after this time ("08:00"), or "done" = no time limit
  [int]$MaxCycles = -1,         # overnight: plan-and-run cycles at most (queue mode); 0 = no limit; -1 = defaults
  [switch]$MakeOvernight,       # don't run a relay: switch the relay running in this project (or -Folder) to overnight
  [Alias('Profile')][string]$RunProfile = '',   # a named model profile for this run (D-034)
  [string]$Switch = '',         # don't run a relay: change agent/model/effort for the running relay's next stage(s)
  [string]$SwitchScope = 'next',  # with -Switch: next = the next stage of each named role; run = the rest of the run
  [switch]$Explain,             # don't run a relay: print what each role would get (agent, model, effort) and why
  [switch]$Cleanup,             # don't run a relay: close this project's finished relay tabs and orphaned stage processes
  [switch]$InHerdrTab   # internal: set when the relay relaunched itself into its own Herdr tab
)
$ErrorActionPreference = 'Stop'

# ---------- 'relay switch': change the running relay's next stage(s), without stopping it (D-034) ----------
# Writes .ai/relay/SWITCH.json; the relay reads it before its next stage. "-Switch clear" removes earlier switches.
if ($Switch) {
  $dir = if ($Folder) { (Resolve-Path $Folder).Path } else { (Get-Location).Path }
  while ($dir -and -not (Test-Path (Join-Path $dir '.ai\relay\status.json'))) { $up = Split-Path $dir -Parent; if ($up -eq $dir) { $dir = $null } else { $dir = $up } }
  if (-not $dir) { Write-Host 'No relay found here (no .ai/relay/status.json in this folder or above).' -ForegroundColor Red; exit 1 }
  $s = (Get-Content (Join-Path $dir '.ai\relay\status.json') -Raw) | ConvertFrom-Json
  if ($s.state -notin @('running', 'waiting', 'paused')) { Write-Host "The relay in $dir isn't running (state: $($s.state))." -ForegroundColor Red; exit 1 }
  $req = [ordered]@{ at = (Get-Date).ToString('o'); scope = $(if ($SwitchScope -eq 'run') { 'run' } else { 'next' }) }
  if ($Switch.Trim().ToLower() -eq 'clear') { $req.clear = $true }
  else {
    . (Join-Path $PSScriptRoot 'relay-select.ps1')
    $roles = [ordered]@{}
    foreach ($part in ($Switch -split '[,;]')) {
      $kv = $part.Trim() -split '=', 2
      if ($kv.Count -ne 2 -or $kv[0].Trim() -notmatch '^[a-z][a-z0-9-]*$') { Write-Host "Use role=agent[:model][@effort], e.g. executor=claude:sonnet@high (got '$part')." -ForegroundColor Red; exit 1 }
      try { [void](Parse-Chain $kv[1] $null) } catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
      $roles[$kv[0].Trim().ToLower()] = $kv[1].Trim()
    }
    $req.roles = $roles
  }
  [IO.File]::WriteAllText((Join-Path $dir '.ai\relay\SWITCH.json'), ($req | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
  if ($req.Contains('clear')) { Write-Host "Done: the relay in $dir drops earlier switches before its next stage." }   # ($req.clear would be the dictionary's Clear method)
  else { Write-Host "Done: the relay in $dir uses $(($req.roles.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ') for $(if ($req.scope -eq 'run') { 'the rest of the run' } else { 'the next stage of each role' }). The stage running now finishes as it is." }
  exit 0
}

# ---------- 'relay overnight': switch the running relay of this project to overnight mode ----------
# Same as the AI Project panel's "Make overnight" button: drop .ai/relay/OVERNIGHT; the relay picks it up at its next
# check (within seconds, also while it waits for an answer).
if ($MakeOvernight) {
  $dir = if ($Folder) { (Resolve-Path $Folder).Path } else { (Get-Location).Path }
  while ($dir -and -not (Test-Path (Join-Path $dir '.ai\relay\status.json'))) { $up = Split-Path $dir -Parent; if ($up -eq $dir) { $dir = $null } else { $dir = $up } }
  if (-not $dir) { Write-Host 'No relay found here (no .ai/relay/status.json in this folder or above).' -ForegroundColor Red; exit 1 }
  $s = (Get-Content (Join-Path $dir '.ai\relay\status.json') -Raw) | ConvertFrom-Json
  if ($s.state -notin @('running', 'waiting', 'paused')) { Write-Host "The relay in $dir isn't running (state: $($s.state))." -ForegroundColor Red; exit 1 }
  $req = [ordered]@{ at = (Get-Date).ToString('o') }
  if ($Until) { $req.until = $Until }
  if ($PSBoundParameters.ContainsKey('MaxCycles')) { $req.maxCycles = $MaxCycles }
  Set-Content -Path (Join-Path $dir '.ai\relay\OVERNIGHT') -Value ($req | ConvertTo-Json -Compress) -Encoding ASCII
  $lim = @(); if ($Until) { $lim += $(if ($Until -eq 'done') { 'until all tasks are done' } else { "until $Until" }) }
  if ($PSBoundParameters.ContainsKey('MaxCycles')) { $lim += $(if ($MaxCycles -eq 0) { 'no cycle limit' } else { "at most $MaxCycles cycle(s)" }) }
  $limText = if ($lim) { $lim -join ', ' } else { 'with your overnight defaults' }
  if ($s.overnight) { Write-Host "Done: that relay is already overnight; it takes the new limits ($limText) at its next check."; exit 0 }
  Write-Host "Done: the relay in $dir switches to overnight mode at its next check ($limText): no more questions,"
  Write-Host 'permissions skipped for the next stages, a new git branch from the next stage on.'
  exit 0
}

# ---------- your defaults: relay-defaults.json next to this script ----------
# Values you don't pass come from there (then from the param defaults above). The Herdr launcher and
# the agents' 'relay' guide read the same file, so one edit changes the defaults everywhere.
$script:defaults = $null
$defaultsPath = Join-Path $PSScriptRoot 'relay-defaults.json'
try { if (Test-Path $defaultsPath) { $script:defaults = (Get-Content $defaultsPath -Raw) | ConvertFrom-Json } }
catch { Write-Warning "relay-defaults.json can't be read ($($_.Exception.Message)); using built-in defaults." }
function Default-Of([string]$key, $fallback) {
  if ($script:defaults -and $script:defaults.PSObject.Properties[$key] -and $null -ne $script:defaults.$key) { return $script:defaults.$key }
  return $fallback
}
# ---------- permissions in the daytime (D-036) ----------
# Opt-in per project: relay-defaults.json permissions.skipProjects (folder names or full paths; "all" = every project),
# or -SkipPermissions for one run. Then agents start as overnight starts them: Claude and Antigravity without permission
# checks, Codex without its sandbox, OpenCode with --auto. Deliberately NOT in .ai/relay-profile.json: that file is
# written by the planner agent, and an agent must never be able to switch its own permission checks off.
# -KeepPermissions always wins. Returns @{ skip; why }.
function Test-SkipPermissions([string]$folder, $list, [bool]$always, [bool]$keep) {
  if ($keep) { return @{ skip = $false; why = '-KeepPermissions' } }
  if ($always) { return @{ skip = $true; why = '-SkipPermissions' } }
  $full = $folder
  try { if ($folder -and (Test-Path $folder)) { $full = (Resolve-Path $folder).Path } } catch {}
  $full = ([string]$full).TrimEnd('\', '/')
  $leaf = Split-Path $full -Leaf
  foreach ($e in @($list)) {
    $x = ([string]$e).Trim().TrimEnd('\', '/')
    if (-not $x) { continue }
    if ($x -ieq 'all') { return @{ skip = $true; why = 'permissions.skipProjects: all' } }
    if ($x -ieq $leaf -or $x -ieq $full) { return @{ skip = $true; why = "permissions.skipProjects: $x" } }
  }
  return @{ skip = $false; why = '' }
}
# relay-select.ps1 defines the spec/chain parser and the role-kind helpers (Infer-RoleKind, Legacy-KindKey,
# Role-Keys, Merge-RoleKinds). Load it here, before the teams section calls Get-Team.
. (Join-Path $PSScriptRoot 'relay-select.ps1')
# ---------- teams: which roles, in what order, each one's job ----------
# A team is a list of roles. once = first pass only (like the planner). judge = says APPROVED or
# CHANGES_REQUESTED; while it asks for changes, the non-once roles run again (fix rounds).
# agent / effort = that role's defaults. "coding" is built in; relay-defaults.json "teams" adds or overrides.
$script:builtinCoding = @(
  [pscustomobject]@{ role = 'planner';  agent = 'claude';      effort = 'high';   once = $true;  judge = $false; kind = 'plan'
    job = 'Write or update the task file .ai/tasks/T-xxx.md (goal, approach, files, acceptance criteria). No production code.' }
  [pscustomobject]@{ role = 'executor'; agent = 'antigravity'; effort = 'high';   once = $false; judge = $false; kind = 'build'
    job = 'Implement the task file. Do not change its acceptance criteria; note any deviation in its Notes.' }
  [pscustomobject]@{ role = 'tester';   agent = 'codex';       effort = 'medium'; once = $false; judge = $false; kind = 'check'
    job = 'Test against the acceptance criteria in the task file, write tests, fill in its Test report. Report bugs instead of fixing production code.' }
  [pscustomobject]@{ role = 'reviewer'; agent = 'claude';      effort = 'high';   once = $false; judge = $true;  kind = 'judge'
    job = 'Review the changes against the task file and .ai/DECISIONS.md and write your findings in its Review.' }
)
function Get-Team([string]$name) {
  $raw = $null
  $teams = Default-Of 'teams' $null
  if ($teams -and $teams.PSObject.Properties[$name]) { $raw = @($teams.$name) }
  elseif ($name -eq 'coding') { $raw = $script:builtinCoding }
  else {
    $known = @('coding') + $(if ($teams) { @($teams.PSObject.Properties.Name) } else { @() }) | Select-Object -Unique
    throw "No team '$name'. Teams: $($known -join ', '). Add one under ""teams"" in relay-defaults.json."
  }
  $list = @(); $explicitKind = @{}
  foreach ($r in $raw) {
    $role = ([string]$r.role).Trim().ToLower()
    if ($role -notmatch '^[a-z][a-z0-9-]*$') { throw "Team '$name': bad role name '$($r.role)' (use letters, digits, -)." }
    $kind = Infer-RoleKind $role $r
    $explicit = ($r.PSObject.Properties['kind'] -and ([string]$r.kind).Trim())
    if ($explicit) { $explicitKind[$role] = $true }
    if ($explicit -and $kind -notin @('plan', 'build', 'check', 'judge')) { throw "Team '$name': role '$role' has an unknown kind '$kind' (use plan, build, check or judge)." }
    $judgeFlag = [bool]$r.judge
    if ($explicit -and $judgeFlag -and $kind -ne 'judge') { throw "Team '$name': role '$role' has kind '$kind' and judge:true; only a judge-kind role may be a judge." }
    if ($kind -eq 'judge') { $judgeFlag = $true }
    $onceVal = $(if ($r.PSObject.Properties['once']) { [bool]$r.once } elseif ($kind -eq 'plan') { $true } else { $false })
    $caps = @{}
    if ($r.PSObject.Properties['caps'] -and $r.caps) { foreach ($p in $r.caps.PSObject.Properties) { $caps[$p.Name] = $p.Value } }
    if ($caps.Count) {   # a misspelled cap silently does nothing: say so (V7)
      $knownCaps = @(); foreach ($kv in (Get-RoleKindsDefault).Values) { $knownCaps += @($kv.Keys) }
      foreach ($cn in @($caps.Keys)) { if ($cn -notin $knownCaps -or $cn -eq 'legacyKey') { Write-Warning "Team '$name': role '$role' has an unknown cap '$cn' (ignored). Caps: $((@($knownCaps | Where-Object { $_ -ne 'legacyKey' } | Sort-Object -Unique)) -join ', ')." } }
    }
    $list += [pscustomobject]@{
      role = $role; job = [string]$r.job; once = $onceVal; judge = $judgeFlag; kind = $kind; caps = $caps
      agent = $(if ($r.agent) { ([string]$r.agent).ToLower() } else { 'claude' })
      effort = $(if ($r.effort) { ([string]$r.effort).ToLower() } else { 'default' })
    }
  }
  if (-not $list) { throw "Team '$name' has no roles." }
  if (-not ($list | Where-Object judge)) {
    $last = $list[-1]
    if ($explicitKind[$last.role] -and $last.kind -ne 'judge') { throw "Team '$name' has no judge role (say ""judge"": true on one role, or give the last role kind judge)." }
    $last.judge = $true; $last.kind = 'judge'
  }
  if (@($list | Where-Object judge).Count -gt 1) { throw "Team '$name' has more than one judge role." }
  if (-not (@($list | Where-Object { $_.kind -eq 'build' }).Count)) { throw "Team '$name' has no build role (kind build)." }
  foreach ($e in $list) { if (-not $e.kind) { throw "Team '$name': role '$($e.role)' needs a kind (plan, build, check or judge)." } }
  return ,$list
}
if (-not $Team) { $Team = [string](Default-Of 'team' 'coding') }
$Team = $Team.Trim().ToLower()
$script:teamRoles = Get-Team $Team
$script:judgeRole = ($script:teamRoles | Where-Object judge | Select-Object -First 1).role
$script:jobOf = @{}; foreach ($r in $script:teamRoles) { if ($r.job) { $script:jobOf[$r.role] = $r.job } }
# Old relay-defaults.json "roles" map (coding team only): still overrides those roles' agents.
$defRoles = Default-Of 'roles' $null
if ($Team -eq 'coding' -and $defRoles) { foreach ($r in $script:teamRoles) { if ($defRoles.PSObject.Properties[$r.role]) { $r.agent = [string]$defRoles.($r.role) } } }
# Which run-level choices were really made for this run (D-034): only those count as the "run" level; the rest is
# the team's (global) default. The interactive setup below sets them too when you pick.
$script:runStagesBound = $PSBoundParameters.ContainsKey('Stages')   # -Stages names the first pass's agents
$script:runLoopBound = $PSBoundParameters.ContainsKey('Loop')       # -Loop names the fix rounds' agents
$script:runModelBound = $PSBoundParameters.ContainsKey('Model')
$script:runEffortBound = $PSBoundParameters.ContainsKey('Effort') -and $Effort.Trim() -notin @('recommended', '')
$script:runAgentRoles = @{}   # interactive setup: roles whose agent you changed from the team's
if (-not $PSBoundParameters.ContainsKey('Stages')) { $Stages =($script:teamRoles | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',' }
if (-not $PSBoundParameters.ContainsKey('Loop')) { $Loop = ($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',' }
if (-not $PSBoundParameters.ContainsKey('MaxRounds'))  { $MaxRounds  = [int](Default-Of 'maxRounds' $MaxRounds) }
if (-not $PSBoundParameters.ContainsKey('TimeoutMin')) { $TimeoutMin = [int](Default-Of 'timeoutMin' $TimeoutMin) }
if (-not $PSBoundParameters.ContainsKey('Effort'))     { $Effort     = [string](Default-Of 'effort' $Effort) }
if (-not $PSBoundParameters.ContainsKey('Model'))      { $Model      = [string](Default-Of 'model' $Model) }

# ---------- overnight mode settings (relay-defaults.json "overnight") ----------
$script:ovn = Default-Of 'overnight' $null
function Ovn-Of([string]$k, $fb) { if ($script:ovn -and $script:ovn.PSObject.Properties[$k] -and $null -ne $script:ovn.$k) { return $script:ovn.$k }; return $fb }
# When the night ends (whichever comes first): -Until "08:00" (no new task after that time) or "done" (no time
# limit), and -MaxCycles N (plan-and-run cycles; 0 = no limit; -1 = take relay-defaults.json). "done" with no cycle
# limit runs until the planner finds nothing worthwhile left.
function Set-NightLimits {
  $u = ([string]$script:Until).Trim().ToLower()
  if ($u -in @('done', 'none', 'all', 'finished', 'until done')) { $script:Until = 'done'; $script:untilAt = [datetime]::MaxValue; return }
  if ($u -match '^\d{1,2}$') { $u = "$($u):00" }   # "7" = 07:00
  $t = [datetime]::MinValue
  if ([datetime]::TryParse($u, [ref]$t)) {
    $at = (Get-Date).Date.Add($t.TimeOfDay); if ($at -le (Get-Date)) { $at = $at.AddDays(1) }; $script:untilAt = $at
  } else { throw "Overnight: can't read -Until '$($script:Until)' (use a time like 08:00, or 'done')." }
}
function Night-LimitText {
  $parts = @()
  if ($script:untilAt -ne [datetime]::MaxValue) { $parts += "until $($script:untilAt.ToString('ddd HH:mm'))" }
  if ($script:MaxCycles -gt 0) { $parts += "at most $($script:MaxCycles) cycle(s)" }
  if (-not $parts) { return 'until all tasks are done (no time or cycle limit)' }
  return ($parts -join ', ') + ', or earlier when nothing worthwhile is left'
}
function Apply-Overnight {
  if (-not $script:Until) { $script:Until = [string](Ovn-Of 'until' '07:00') }
  if ($script:MaxCycles -lt 0) { $script:MaxCycles = [int](Ovn-Of 'maxCycles' 3) }
  if (-not $script:boundTimeout) { $script:TimeoutMin = [int](Ovn-Of 'maxStageMinutes' 180) }
  $script:skipPerms = -not $KeepPermissions -and [bool](Ovn-Of 'skipPermissions' $true)
  $script:stallMin = [int](Ovn-Of 'stallMinutes' 30)
  $script:AskEachRound = $false
  Set-NightLimits
}
$script:boundTimeout = $PSBoundParameters.ContainsKey('TimeoutMin')
$script:skipPerms = $false; $script:stallMin = 30; $script:untilAt = [datetime]::MaxValue
if ($Overnight) { Apply-Overnight }

function Find-Exe([string]$name, [string[]]$dirs) {
  $c = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  foreach ($d in $dirs) { $p = Join-Path $d "$name.exe"; if (Test-Path $p) { return $p } }
  return $null
}

# Effort per role. "recommended" thinks hard where mistakes are expensive (plan, build, review)
# and saves time on the tester, which mostly runs commands against written acceptance criteria.
$script:effortLevels = @('low', 'medium', 'high', 'xhigh', 'max', 'default')
# "recommended" = each team role's own effort (coding: planner high, executor high, tester medium, reviewer high).
$script:effortRecommended = (($script:teamRoles | Where-Object { $_.effort -ne 'default' } | ForEach-Object { "$($_.role)=$($_.effort)" }) -join ',')
function Parse-Effort([string]$text) {
  $map = [ordered]@{}
  $t = $text.Trim()
  if ($t -eq 'recommended') { $t = $script:effortRecommended }
  if (-not $t -or $t -eq 'none') { return $map }
  foreach ($part in ($t -split ',')) {
    $kv = $part.Trim() -split '=', 2
    $role = $kv[0].Trim().ToLower(); $lvl = $(if ($kv.Count -gt 1) { $kv[1].Trim().ToLower() } else { '' })
    if ($role -notmatch '^[a-z][a-z0-9-]*$' -or $lvl -notin $script:effortLevels) {
      throw "Bad -Effort part '$part'. Use role=level, e.g. planner=high (levels: $($script:effortLevels -join ', '))."
    }
    $map[$role] = $lvl
  }
  return $map
}
# Model per role. Short names per agent (a full model id also works); 'default' = the agent's own setting
# (Claude and Codex: their configured model; Antigravity: the "model" in ~/.gemini/antigravity-cli/settings.json).
# Claude's short names point at exact versions (D-034): relay-defaults.json selection.catalog.claude can move them
# (e.g. when a new Sonnet comes out); older versions stay usable by name (sonnet-5, opus-4.6, claude-opus-4-6).
$script:modelNames = @{
  'claude'      = [ordered]@{ fable = 'claude-fable-5-2'; opus = 'claude-opus-5-5'; sonnet = 'claude-sonnet-5-5'; haiku = 'claude-haiku-5-5' }
  'codex'       = [ordered]@{ sol = 'gpt-6.2-sol'; astra = 'gpt-6.2-astra'; terra = 'gpt-6.1-terra'; luna = 'gpt-6-luna' }
  'antigravity' = [ordered]@{ hydrogen = 'gemini-4-hydrogen'; flash = 'gemini-3.8-flash'; opus = 'claude-opus-4-6-thinking'
                              sonnet = 'claude-sonnet-4-6'; 'gpt-oss' = 'gpt-oss-120b-medium' }
  # OpenRouter model ids (default = the relay's picker, relay-defaults.json "opencode").
  'opencode'    = [ordered]@{ glm = 'z-ai/glm-5.3'; 'glm-flash' = 'z-ai/glm-5.3-flash'; deepseek = 'deepseek/deepseek-v4.1-flash'
                              nemotron = 'nvidia/nemotron-3-ultra-550b-a55b:free'; kimi = 'moonshotai/kimi-k3.1-pro'; mimo = 'xiaomi/mimo-v2.6-flash' }
}
$script:sel = Default-Of 'selection' $null
function Sel-Of([string]$k, $d) { if ($script:sel -and $script:sel.PSObject.Properties[$k] -and $null -ne $script:sel.$k) { return $script:sel.$k }; return $d }
$cat = Sel-Of 'catalog' $null
if ($cat) {
  foreach ($ag in @('claude', 'codex', 'antigravity', 'opencode')) {
    if (-not $cat.PSObject.Properties[$ag]) { continue }
    foreach ($p in $cat.$ag.PSObject.Properties) { if (-not $p.Name.StartsWith('_') -and $p.Value.id) { $script:modelNames[$ag][$p.Name.ToLower()] = [string]$p.Value.id } }
  }
}
# Models that are worse value than a listed one (price or quality): used only when named explicitly, with a warning.
$script:dominated = @(Sel-Of 'dominated' @() | ForEach-Object { ([string]$_).ToLower() })
# ---------- role kinds and capabilities (D-040, T-001) ----------
# Every behaviour that used to key on a role name asks these instead. Built-in capabilities merge, per cell, under
# relay-defaults.json "roleKinds". The refiner is not a team role: no kind alias and no caps.
$script:roleKinds = Merge-RoleKinds (Default-Of 'roleKinds' $null)
function Role-Kind([string]$role) {
  $role = ([string]$role).Trim().ToLower()
  if ($role -eq 'refiner') { return '' }
  $r = @($script:teamRoles | Where-Object { $_.role -eq $role } | Select-Object -First 1)
  if ($r.Count) {
    if ($r[0].PSObject.Properties['kind'] -and $r[0].kind) { return [string]$r[0].kind }
    return (Infer-RoleKind $role $r[0])
  }
  return ''
}
function Role-Has([string]$role, [string]$cap) {
  $role = ([string]$role).Trim().ToLower()
  $kind = Role-Kind $role
  if (-not $kind) { return $false }
  $r = @($script:teamRoles | Where-Object { $_.role -eq $role } | Select-Object -First 1)
  if ($r.Count -and $r[0].PSObject.Properties['caps'] -and $r[0].caps -and $r[0].caps.Contains($cap)) { return $r[0].caps[$cap] }
  if (-not $script:roleKinds) { $script:roleKinds = Merge-RoleKinds $null }
  if ($script:roleKinds.Contains($kind) -and $script:roleKinds[$kind].Contains($cap)) { return $script:roleKinds[$kind][$cap] }
  return $false
}
# May this role take a free OpenRouter model (freeModels cap, V3)? A role without a kind (the refiner) keeps today's
# rule: yes. The judge-after-a-free-check rule ($script:selNoFree) still applies on top.
function Role-MayFree([string]$role) { if (-not (Role-Kind $role)) { return $true }; return [bool](Role-Has $role 'freeModels') }
# Ordered role -> kind map for the Herdr panel (status.json "kinds"); the panel reads it instead of guessing.
function Team-Kinds { $m = [ordered]@{}; foreach ($tr in $script:teamRoles) { $m[$tr.role] = (Role-Kind $tr.role) }; return $m }
# Does the Planner-Guide get the software parts (project types, kind labels for code)? Defaults to true for 'coding',
# false for other teams. relay-defaults.json top-level "selectionLabels" may be a bool (all teams) or a team -> bool map.
function Team-SelectionLabels {
  $v = Default-Of 'selectionLabels' $null
  if ($v -is [bool]) { return $v }
  if ($v -and $v.PSObject.Properties[$script:Team]) { return [bool]$v.$script:Team }
  return (-not $script:Team -or $script:Team -eq 'coding')
}
# F1 (T-001 re-review): selection.kinds are code kinds. A team without selectionLabels records no task kind, so its
# stages never count as evidence for the coding kind matrix (selection-tuner groups rows by kind|role|model).
function Team-Labels($lab) {
  if (-not $lab -or -not $lab.kind -or (Team-SelectionLabels)) { return $lab }
  return @{ kind = ''; size = [string]$lab.size; risk = [string]$lab.risk }
}
# The task refiner (D-035) is not a team role: its job text comes from selection.refiner.
$rfDef = Sel-Of 'refiner' $null
if ($rfDef -and $rfDef.job -and -not $script:jobOf['refiner']) { $script:jobOf['refiner'] = [string]$rfDef.job }
function Parse-Model([string]$text) {
  $map = [ordered]@{}
  $t = $text.Trim()
  if (-not $t -or $t -in @('none', 'default', 'recommended')) { return $map }
  foreach ($part in ($t -split ',')) {
    $kv = $part.Trim() -split '=', 2
    $role = $kv[0].Trim().ToLower(); $m = $(if ($kv.Count -gt 1) { $kv[1].Trim().ToLower() } else { '' })
    # '/' and ':' allow full OpenRouter ids for OpenCode (tester=nvidia/nemotron-3-ultra-550b-a55b:free).
    if ($role -notmatch '^[a-z][a-z0-9-]*$' -or $m -notmatch '^[a-z0-9][a-z0-9.\-/:]*$') {
      throw "Bad -Model part '$part'. Use role=model, e.g. planner=fable or tester=astra."
    }
    $map[$role] = $m
  }
  return $map
}
# Args for one agent's model, or @() for its default. Throws if the name isn't one of that agent's models.
function Model-Args([string]$agent, [string]$name) {
  if (-not $name -or $name -eq 'default') { return @() }
  $names = $script:modelNames[$agent]
  # Claude versions by name: sonnet-5.5 -> claude-sonnet-5-5, opus-4.6 -> claude-opus-4-6.
  if ($agent -eq 'claude' -and $name -match '^(opus|sonnet|haiku|fable)-(\d+)(?:[.\-](\d+))?$') {
    $name = "claude-$($Matches[1])-$($Matches[2])" + $(if ($Matches[3]) { "-$($Matches[3])" } else { '' })
  }
  if ($agent -eq 'claude' -and -not $names.Contains($name) -and $name -notmatch '^claude-') {
    throw "Model '$name' isn't a claude model. Use one of: default, $($names.Keys -join ', '), a version like sonnet-5.5, or a full id."
  }
  $id = if ($names.Contains($name)) { $names[$name] } elseif ($name -match '[.\-]') { $name } else {
    throw "Model '$name' isn't a $agent model. Use one of: default, $($names.Keys -join ', '), or a full model id."
  }
  if ($agent -eq 'codex') { return @('-m', $id) }
  if ($agent -eq 'opencode') { return @('--model', "openrouter/$id") }
  return @('--model', $id)
}
function Format-Effort($map) {
  if (-not $map -or $map.Count -eq 0) { return "each agent's own default" }
  return (($map.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ', ')
}
# ---------- calling native programs safely ----------
# PowerShell's own `& exe args` mangles arguments that contain both spaces and double quotes
# (Windows PowerShell 5.1 doesn't quote them, so they split at every space; PowerShell 7 differs
# again by version and $PSNativeCommandArgumentPassing). So we never use it for herdr-app:
# Quote-Arg builds the command line by the standard Windows (CommandLineToArgvW / MSVC) rules
# and Invoke-Native starts the process directly. Every argument arrives exactly as given,
# in every PowerShell version.
function Quote-Arg([string]$s) {
  if ($s.Length -gt 0 -and $s -notmatch '[\s"]') { return $s }
  # Double the backslashes before each quote and escape the quote; double trailing backslashes
  # so they don't escape the closing quote.
  $s = [regex]::Replace($s, '(\\*)"', { param($m) $m.Groups[1].Value + $m.Groups[1].Value + '\"' })
  $s = [regex]::Replace($s, '(\\+)$', { param($m) $m.Groups[1].Value + $m.Groups[1].Value })
  return '"' + $s + '"'
}
function Invoke-Native([string]$exe, [string[]]$argList, [int]$timeoutSec = 60) {
  $cmdLine = ($argList | ForEach-Object { Quote-Arg $_ }) -join ' '
  if ($cmdLine.Length -gt 30000) { throw "Command line too long ($($cmdLine.Length) chars) for $exe." }
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $exe
  $psi.Arguments = $cmdLine
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
  $p = [Diagnostics.Process]::Start($psi)
  # Read both streams at once, so a full stderr pipe can't block the program.
  $outTask = $p.StandardOutput.ReadToEndAsync()
  $errTask = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit($timeoutSec * 1000)) {
    try { $p.Kill() } catch {}
    throw "$([IO.Path]::GetFileName($exe)) $($argList[0..1] -join ' ') did not finish within $timeoutSec s."
  }
  $p.WaitForExit()   # flush the async readers
  return [pscustomobject]@{ Code = $p.ExitCode; Out = $outTask.Result; Err = $errTask.Result }
}
function Herdr([string[]]$cmdArgs) {
  # The Herdr window can be away for a while (it updates and restarts itself: 2026-11-23 a relay died asking for a
  # tab at 16:04 while Herdr restarted until 16:06). So when no window answers, wait up to 20 min and try again.
  $deadline = (Get-Date).AddMinutes(20); $told = $false
  while ($true) {
    $r = Invoke-Native $script:herdrApp $cmdArgs
    $all = ($r.Out + "`n" + $r.Err).Trim()
    if ($r.Code -eq 0 -or $all -notmatch '(?i)no Herdr window|actively refused|os error 10061|os error 2\b|connection reset') { break }
    if ((Get-Date) -gt $deadline) { throw "Herdr didn't come back within 20 minutes: $all" }
    if (-not $told) {
      Write-Host "  Herdr isn't answering (restarting or updating?). Waiting for it to come back..." -ForegroundColor Magenta; $told = $true
      if (Get-Command Write-Status -ErrorAction SilentlyContinue) {
        Write-Status 'waiting' $null '' '' "Herdr isn't answering (restarting or updating?). The relay carries on by itself when Herdr is back."
      }
    }
    Start-Sleep -Seconds 10
  }
  if ($told) { Write-Host '  Herdr is back.' -ForegroundColor Magenta }
  $json = [regex]::Match($r.Out, '\{[\s\S]*\}').Value
  if ($r.Code -ne 0 -or -not $json) { throw "herdr-app $($cmdArgs[0..1] -join ' ') failed: $all" }
  try { $o = $json | ConvertFrom-Json } catch { throw "Unexpected herdr-app output: $all" }
  if ($o.PSObject.Properties['error'] -and $o.error) { throw "herdr-app $($cmdArgs[0..1] -join ' ') failed: $($o.error)" }
  return $o
}
function New-RelayStageTab([string]$space, [string]$name, [string[]]$argsAfterName) {
  # A window timeout does not cancel tab.new. Identify the one request by its unique tab name.
  $uniqueName = "$name [$([guid]::NewGuid().ToString('N').Substring(0, 12))]"
  try {
    return Herdr (@('do', 'tab.new', '--space', $space, '--name', $uniqueName) + $argsAfterName)
  } catch {
    if ($_.Exception.Message -notmatch '(?i)the window did not answer') { throw }
  }
  Write-Host "  Herdr did not acknowledge '$uniqueName'. Looking for the existing tab..." -ForegroundColor Yellow
  $deadline = (Get-Date).AddMinutes(2)
  while ((Get-Date) -lt $deadline) {
    try {
      $result = Invoke-Native $script:herdrApp @('ls') 8
      if ($result.Code -eq 0) {
        $matchingSpace = ($result.Out | ConvertFrom-Json).spaces | Where-Object id -eq $space
        $tab = $matchingSpace.tabs | Where-Object name -ceq $uniqueName | Select-Object -First 1
        $terminal = $tab.terminals | Where-Object terminal | Select-Object -First 1 -ExpandProperty terminal
        if ($terminal) {
          Write-Host "  Recovered '$uniqueName' in terminal $terminal." -ForegroundColor Green
          return [pscustomobject]@{ terminal = [string]$terminal }
        }
      }
    } catch {
      # The window can still be busy or restarting. Retry only the read.
    }
    Start-Sleep -Seconds 2
  }
  throw "Herdr did not acknowledge '$uniqueName' and it could not be reconciled. Inspect that tab before relaunching."
}

function Space-Exists([string]$id) {
  if (-not $id) { return $false }
  try { $ls = Herdr @('ls') } catch { return $true }   # can't tell: assume it exists (don't create duplicates)
  return [bool](@($ls.spaces) | Where-Object { $_.id -eq $id })
}
function Count-Lines([string]$p) { if (Test-Path $p) { return @(Get-Content $p).Count } else { return 0 } }
# The agents a stage may name (the keys of $script:agents, which is built later, once the programs are found).
$script:agentNames = @('claude', 'codex', 'antigravity', 'opencode')
function Parse-Stages([string]$spec) {
  $list = @()
  if ($spec.Trim() -eq 'none') { return ,$list }   # same as "" (an empty argument can't survive Herdr's shell hop)
  foreach ($part in ($spec -split ',')) {
    if (-not $part.Trim()) { continue }
    $kv = $part.Trim() -split '=', 2
    $ag = if ($kv.Count -eq 2) { $kv[1].Trim().ToLower() } else { '' }
    if ($ag -eq 'here') {
      if (-not $HereTerminal -or $script:agentNames -notcontains $HereAgent -or $HereAgent -eq 'opencode') {
        throw "Stage '$part' says 'here', so pass -HereTerminal <the agent's HC_TERMINAL_ID> and -HereAgent claude|codex|antigravity (opencode can't be 'here')."
      }
    }
    elseif ($kv.Count -ne 2 -or $script:agentNames -notcontains $ag) {
      throw "Bad stage '$part'. Use role=agent with agent = claude, codex, antigravity, opencode or here."
    }
    $list += [pscustomobject]@{ Role = $kv[0].Trim().ToLower(); Agent = $kv[1].Trim().ToLower() }
  }
  return ,$list
}

# The run's stage, loop, effort and model options, parsed and checked. An agent-started relay runs this before it
# relaunches into its own Herdr tab too, so a bad value stops the start where it was typed: on 3 Dec PowerShell 5.1
# split a -Goal at its double quotes, the tail landed in -Stages, the agent was told "Started", and only the new tab
# showed the error. -Quiet leaves out the note about 'here' stages (the relaunched relay prints it).
function Read-RunOptions([switch]$Quiet) {
  $script:effortByRole = Parse-Effort $Effort
  $script:modelByRole = Parse-Model $Model
  $first = Parse-Stages $Stages
  $loopStages = Parse-Stages $Loop
  # Check every model name against its stage's agent now, not hours later when that stage starts. With -MaxRounds 0
  # the fix loop never runs, so its (default) agents are not checked: '-Stages tester=claude -Model tester=sonnet
  # -MaxRounds 0' failed on 3 Dec because the default loop's tester is opencode.
  foreach ($st in @($first) + $(if ($MaxRounds -gt 0) { @($loopStages) } else { @() })) {
    if (-not $st) { continue }
    if ($st.Agent -eq 'here') {
      if (-not $Quiet -and ($script:modelByRole[$st.Role] -or ($script:effortByRole[$st.Role] -and $script:effortByRole[$st.Role] -ne 'default'))) {
        Write-Host "  note: $($st.Role) runs in your own $HereAgent session ($HereTerminal), so its model/effort stay as that session has them." -ForegroundColor DarkGray
      }
      continue
    }
    [void](Model-Args $st.Agent $script:modelByRole[$st.Role])
  }
  if ($MaxRounds -gt 0 -and -not ($loopStages | Where-Object { $_.Role -eq $script:judgeRole })) {
    throw "-Loop must include the $($script:judgeRole) stage (team '$Team''s judge), so the relay knows when the work is approved."
  }
  return @{ first = $first; loop = $loopStages }
}

# ---------- never run as an AI agent's child process ----------
# The relay waits for hours. If an agent (Claude Code, Codex, Antigravity) starts it as one of its own
# commands, the agent's tool limits kill it (2026-11-21: Claude Code stopped it after 22 min for low
# memory) and nothing starts the next stage. So when an agent is among our parent processes, we
# relaunch the relay in its own Herdr tab (a child of herdr-core) and exit.
function Get-AgentAncestor {
  if ($env:CLAUDECODE -or $env:CLAUDE_CODE_ENTRYPOINT) { return 'Claude Code' }
  try {
    $procs = @{}
    Get-CimInstance Win32_Process -ErrorAction Stop | ForEach-Object { $procs[[int]$_.ProcessId] = $_ }
    $cur = $procs[[int]$PID]
    for ($i = 0; $i -lt 25 -and $cur; $i++) {
      $parent = $procs[[int]$cur.ParentProcessId]
      # A parent started after its child is a reused PID, not the real parent: stop there.
      if (-not $parent -or ($parent.CreationDate -and $cur.CreationDate -and $parent.CreationDate -gt $cur.CreationDate)) { break }
      $n = $parent.Name.ToLower()
      if ($n -match '^(herdr-core|herdr-app|hc|explorer|services|wininit)\.exe$') { break }   # a Herdr tab or the desktop: fine
      if ($n -match '^(claude|codex|agy|antigravity[^\\]*|gemini|cursor-agent|opencode|copilot)\.exe$') { return $parent.Name }
      $cur = $parent
    }
  } catch {}
  return $null
}
# The Herdr space a terminal lives in ('' if unknown).
function Get-TerminalSpace([string]$terminal) {
  if (-not $terminal) { return '' }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  if (-not $hcExe) { return '' }
  try { $r = Invoke-Native $hcExe @('get', $terminal, '--json') 30 } catch { return '' }
  $m = [regex]::Match($r.Out, 'herdr\.space"?\s*[:=]\s*"?([A-Za-z0-9_\-]+)')
  if ($m.Success) { return $m.Groups[1].Value } else { return '' }
}
# The project's Herdr space (D-025). A space's saved folder is NOT what the sidebar shows: an unnamed space is
# called after its first terminal's folder, and its saved folder can belong to another project (matching by saved
# folder once opened a relay's tabs in the space the sidebar showed as a different project).
# So judge a space by the terminals running in it: it is this project's when at least one of them works in the
# project folder and none in another project (a parent folder such as home counts as neutral). $prefer (the space
# you started from) wins when it qualifies. Mixed or foreign spaces are never used: then a new space is made.
function Get-ProjectSpace([string]$folder, [string]$name, [string]$prefer = '') {
  $norm = { param($p) ([string]$p).Replace('/', '\').TrimEnd('\').ToLower() }
  $proj = & $norm $folder
  $spaces = @((Herdr @('ls')).spaces)
  $cwd = @{}
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  if ($hcExe) {
    try {
      $r = Invoke-Native $hcExe @('ls') 30
      foreach ($t in @(($r.Out | ConvertFrom-Json).terminals)) { if ($t.cwd) { $cwd[[string]$t.address] = & $norm $t.cwd } }
    } catch {}
  }
  $rows = foreach ($s in $spaces) {
    $own = 0; $foreign = @()
    foreach ($tab in @($s.tabs)) {
      foreach ($t in @($tab.terminals)) {
        $c = $cwd[[string]$t.terminal]
        if (-not $c) { continue }
        if ($c -eq $proj -or $c.StartsWith($proj + '\')) { $own++ }
        elseif (-not $proj.StartsWith($c + '\')) { $foreign += $c }
      }
    }
    [pscustomobject]@{ Id = [string]$s.id; Own = $own; Foreign = @($foreign) }
  }
  $ok = @($rows | Where-Object { $_.Own -gt 0 -and $_.Foreign.Count -eq 0 })
  $hit = $ok | Where-Object { $_.Id -eq $prefer } | Select-Object -First 1
  if (-not $hit) { $hit = $ok | Sort-Object Own -Descending | Select-Object -First 1 }
  if ($hit) { return $hit.Id }
  $mixed = @($rows | Where-Object { $_.Own -gt 0 -and $_.Foreign.Count -gt 0 })
  if ($mixed.Count) {
    $others = ($mixed | ForEach-Object { $_.Foreign } | ForEach-Object { Split-Path $_ -Leaf } | Select-Object -Unique) -join ', '
    Write-Host "  Herdr: this project's terminals share a space with another project ($others), so the relay opens its own space '$name'." -ForegroundColor DarkYellow
  }
  # A name, so the sidebar shows the project even before the first terminal starts. space.new opens an empty shell
  # tab; remember it so the caller can close it once the relay's own tab is there.
  $new = Herdr @('do', 'space.new', '--name', $name, '--folder', $folder, '--focus', 'false')
  $script:freshSpaceTab = [string]$new.tab
  return [string]$new.space
}
# A relay already running for this project (fresh heartbeat in status.json)? Two relays on one project fight.
function Get-LiveRelay([string]$folder) {
  $p = Join-Path $folder '.ai\relay\status.json'
  if (-not (Test-Path $p)) { return $null }
  try { $s = Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
  if ($s.state -notin @('running', 'waiting', 'paused')) { return $null }
  try { $age = ((Get-Date) - [datetime]$s.updated).TotalSeconds } catch { return $null }
  if ($age -ge 90) { return $null }
  # D-042 (B4): a fresh heartbeat is not enough: the relay's own process must still run (2026-12-03: just after its
  # pid was killed, 'relay cleanup' refused because status.json was under 90 s old).
  if ($s.pid) { if (-not (Get-Process -Id ([int]$s.pid) -ErrorAction SilentlyContinue)) { return $null } }
  return $s
}
if ($Explain -or $Cleanup) { if (-not $Folder) { $Folder = (Get-Location).Path }; if (-not $Goal) { $Goal = 'explain' } }
if (-not $InHerdrTab -and -not $Explain -and -not $Cleanup) {
  $agent = Get-AgentAncestor
  # D-037: started in a Herdr terminal that sits in no visible tab (e.g. 'hc run --bg' from an agent): nobody sees it,
  # and it dies when its space is closed (2026-11-27 01:48). Relaunch into the project's visible 'AI Relay' tab too.
  if (-not $agent -and $env:HC_TERMINAL_ID -and -not (Get-TerminalSpace $env:HC_TERMINAL_ID)) { $agent = "a background Herdr terminal ($($env:HC_TERMINAL_ID), e.g. hc run --bg)" }
  if ($agent) {
    if (-not $Folder -or -not $Goal) {
      throw "The relay was started by $agent without -Folder and -Goal. Pass both (it can't ask questions from inside an agent)."
    }
    # A bad -Stages, -Loop, -Effort or -Model stops here, before the new tab is opened (Read-RunOptions).
    [void](Read-RunOptions -Quiet)
    $script:herdrApp = Find-Exe 'herdr-app' @("$env:LOCALAPPDATA\Programs\herdr-app")
    if (-not $script:herdrApp) { throw 'herdr-app.exe not found. Is the Herdr app installed?' }
    $Folder = (Resolve-Path $Folder).Path
    $leaf = Split-Path $Folder -Leaf
    $psExe = Join-Path $PSHOME 'powershell.exe'; if (-not (Test-Path $psExe)) { $psExe = (Get-Process -Id $PID).Path }
    # Herdr starts argv through the tab's shell, which drops double quotes inside arguments and empty ones.
    $q = { param($s) ([string]$s).Replace('"', "'") }
    # Only what was really chosen for this run is passed on, so the relaunched relay still tells run-level choices
    # from the team's defaults (D-034: a task's Relay: line and the project profile beat the defaults, not you).
    $relArgs = @($psExe, '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath,
                 '-Folder', $Folder, '-Goal', (& $q $Goal), '-MaxRounds', "$MaxRounds", '-TimeoutMin', "$TimeoutMin", '-Team', $Team, '-InHerdrTab')
    if ($script:runStagesBound) { $relArgs += @('-Stages', $(if ($Stages.Trim()) { & $q $Stages } else { 'none' })) }
    if ($script:runLoopBound) { $relArgs += @('-Loop', $(if ($Loop.Trim()) { & $q $Loop } else { 'none' })) }
    if ($script:runEffortBound) { $relArgs += @('-Effort', $(if ($Effort.Trim()) { & $q $Effort } else { 'none' })) }
    if ($script:runModelBound) { $relArgs += @('-Model', $(if ($Model.Trim()) { & $q $Model } else { 'default' })) }
    if ($RunProfile) { $relArgs += @('-Profile', $RunProfile) }
    if ($Queue) { $relArgs += '-Queue' }
    if ($PauseOnUnapproved) { $relArgs += '-PauseOnUnapproved' }
    if ($KeepPermissions) { $relArgs += '-KeepPermissions' }
    if ($SkipPermissions) { $relArgs += '-SkipPermissions' }
    if ($Overnight) { $relArgs += @('-Overnight', '-Until', $Until, '-MaxCycles', "$MaxCycles") }
    if ($Tasks.Trim()) { $relArgs += @('-Tasks', ($Tasks -replace '\s', '')) }
    if ($AskEachRound) { $relArgs += '-AskEachRound' }
    if ($NoRulesCheck) { $relArgs += '-NoRulesCheck' }
    if ($HereTerminal) { $relArgs += @('-HereTerminal', $HereTerminal, '-HereAgent', $HereAgent) }
    $argvJson = ConvertTo-Json -InputObject ([object[]]$relArgs) -Compress
    $live = Get-LiveRelay $Folder
    if ($live) {
      throw "A relay is already running for $leaf (stage $($live.stage), terminal $($live.relayTerminal)). Stop it first (AI Project panel: Stop), or switch it with -MakeOvernight."
    }
    $space = Get-ProjectSpace $Folder $leaf (Get-TerminalSpace $env:HC_TERMINAL_ID)
    # The relay asks its first question right away when it is overnight (pre-flight) or a queue: show its tab then.
    $focus = if ($Overnight -or $Queue -or $Tasks.Trim()) { 'true' } else { 'false' }
    $tab = Herdr @('do', 'tab.new', '--space', $space, '--name', 'AI Relay', '--folder', $Folder, '--argv', $argvJson, '--focus', $focus)
    if ($script:freshSpaceTab) { try { [void](Herdr @('do', 'tab.close', '--id', $script:freshSpaceTab, '--confirmed', 'true')) } catch {} }
    $same = ($space -eq (Get-TerminalSpace $env:HC_TERMINAL_ID))
    Write-Host "Started by $agent, so the relay now runs in its own Herdr tab 'AI Relay' (terminal $($tab.terminal))."
    Write-Host ("Where: space '$leaf'" + $(if ($same) { ' (this space)' } else { ' (its own space, not this one)' }) + ", tab 'AI Relay'.")
    $asks = @()
    if ($Overnight) { $asks += 'the overnight pre-flight (y)' }
    elseif ($Queue -or $Tasks.Trim()) { $asks += 'approving the task queue (y)' }
    if ($asks) { Write-Host "It needs ONE answer from the user in that tab before it starts: $($asks -join ', '). The tab is shown now." }
    Write-Host "It keeps running when this agent stops. Watch it in Herdr, or: hc read $($tab.terminal)"
    exit 0
  }
}

# ---------- interactive setup (when -Folder or -Goal is missing) ----------
function Ask([string]$q, [string]$def) {
  $prompt = if ($def) { "$q [$def]" } else { $q }
  $a = Read-Host $prompt
  if ([string]::IsNullOrWhiteSpace($a)) { return $def } else { return $a.Trim() }
}
function Ask-Agent([string]$role, [string]$def) {
  while ($true) {
    $a = (Ask ("  {0,-9} c=claude  x=codex  a=antigravity  o=opencode" -f $role) $def).ToLower()
    if ($a -match '^(c|claude)$') { return 'claude' }
    if ($a -match '^(x|codex)$') { return 'codex' }
    if ($a -match '^(a|antigravity|agy)$') { return 'antigravity' }
    if ($a -match '^(o|opencode)$') { return 'opencode' }
    Write-Host '    please type c, x, a or o' -ForegroundColor Red
  }
}
if (-not $Folder -or -not $Goal) {
  Write-Host "`n== AI relay setup ==   (press Enter to accept the [default])" -ForegroundColor Cyan
  $cwd = (Get-Location).Path
  $defFolder = if ($cwd -ne $HOME) { $cwd } else { '' }
  while (-not $Folder) { $Folder = Ask 'Project folder' $defFolder }
  $statePath = Join-Path $Folder '.ai\STATE.md'
  $existing = Test-Path $statePath
  if ($existing) {
    Write-Host "`nExisting project. Its 'Next' list:" -ForegroundColor DarkGray
    $inNext = $false
    foreach ($l in (Get-Content $statePath)) {
      if ($l -match '^## ') { $inNext = ($l -match '^## Next') ; continue }
      if ($inNext -and $l.Trim()) { Write-Host "  $l" -ForegroundColor DarkGray }
    }
  }
  $defGoal = if ($existing) { 'continue with the Next list in .ai/STATE.md' } else { '' }
  while (-not $Goal) { $Goal = Ask "`nGoal for this run" $defGoal }
  # Team: only asked when relay-defaults.json defines more than the built-in coding team.
  $teamsDef = Default-Of 'teams' $null
  $teamNames = @('coding') + $(if ($teamsDef) { @($teamsDef.PSObject.Properties.Name) } else { @() }) | Select-Object -Unique
  if ($teamNames.Count -gt 1) {
    Write-Host "`nTeam?"
    foreach ($tn in $teamNames) { Write-Host ("  {0,-10} {1}" -f $tn, ((Get-Team $tn | ForEach-Object { $_.role }) -join ' -> ')) }
    $pick = ''
    while ($pick -notin $teamNames) { $pick = (Ask 'Choose a team' $Team).ToLower() }
    if ($pick -ne $Team) {
      $Team = $pick; $script:teamRoles = Get-Team $Team
      $script:judgeRole = ($script:teamRoles | Where-Object judge | Select-Object -First 1).role
      $script:jobOf = @{}; foreach ($r in $script:teamRoles) { if ($r.job) { $script:jobOf[$r.role] = $r.job } }
      $script:effortRecommended = (($script:teamRoles | Where-Object { $_.effort -ne 'default' } | ForEach-Object { "$($_.role)=$($_.effort)" }) -join ',')
    }
  }
  $onceRoles = @($script:teamRoles | Where-Object once | ForEach-Object { $_.role })
  $all = @($script:teamRoles | ForEach-Object { $_.role })
  $build = @($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { $_.role })
  Write-Host "`nWhat kind of run?"
  Write-Host "  1  Full:   $($all -join ' -> '), then fix rounds"
  if ($onceRoles) { Write-Host "  2  Build:  $($build -join ' -> '), then fix rounds (no $($onceRoles -join '/'))" }
  Write-Host "  3  Review: $($script:judgeRole) only, once"
  if ($onceRoles) { Write-Host "  4  Queue:  $($onceRoles -join '/') splits a big goal into tasks; you approve; then $($build -join ' -> ') per task, each with its own agents" }
  $mode = ''
  $modeDef = if ($existing -and $onceRoles) { '2' } else { '1' }
  while ($mode -notmatch $(if ($onceRoles) { '^[1234]$' } else { '^[13]$' })) { $mode = Ask $(if ($onceRoles) { 'Choose 1, 2, 3 or 4' } else { 'Choose 1 or 3' }) $modeDef }
  if ($mode -eq '4') { $Queue = $true; $mode = '1' }   # a queue plans with the full team's once-roles first
  $use = switch ($mode) { '1' { $all } '2' { $build } default { @($script:judgeRole) } }
  Write-Host "`nWho does what?"
  $picked = [ordered]@{}
  foreach ($r in $script:teamRoles | Where-Object { $_.role -in $use }) {
    $def = switch ($r.agent) { 'codex' { 'x' } 'antigravity' { 'a' } 'opencode' { 'o' } default { 'c' } }
    $picked[$r.role] = Ask-Agent $r.role $def
    if ($picked[$r.role] -ne $r.agent) { $script:runAgentRoles[$r.role] = $true }
  }
  if ($mode -eq '3') {
    $Stages = "$($script:judgeRole)=$($picked[$script:judgeRole])"; $MaxRounds = 0
  } else {
    $Loop = (($build | ForEach-Object { "$_=$(if ($picked.Contains($_)) { $picked[$_] } else { ($script:teamRoles | Where-Object role -eq $_).agent })" }) -join ',')
    $Stages = (($use | ForEach-Object { "$_=$($picked[$_])" }) -join ',')
    $r = ''
    while ($r -notmatch '^\d+$') { $r = Ask "`nMax fix rounds if the $($script:judgeRole) asks for changes (0 = none)" "$MaxRounds" }
    $MaxRounds = [int]$r
    $askDef = if ([bool](Default-Of 'askEachRound' $true)) { 'y' } else { 'n' }
    if ($MaxRounds -gt 0) { $AskEachRound = ((Ask 'Ask me before each fix round? y/n' $askDef) -eq 'y') }
  }
  Write-Host "`nEffort (how hard each agent thinks)?"
  Write-Host "  r  Recommended: $(Format-Effort (Parse-Effort 'recommended'))"
  Write-Host "  d  Each agent's own default"
  Write-Host "  c  Choose per role"
  $mine = $Effort.Trim() -notin @('recommended', 'none', '')   # relay-defaults.json has its own per-role effort
  if ($mine) { Write-Host "  k  Keep your defaults: $(Format-Effort (Parse-Effort $Effort))" }
  $e = ''
  $eDef = if ($mine) { 'k' } elseif ($Effort.Trim() -eq 'none') { 'd' } else { 'r' }
  while ($e -notmatch $(if ($mine) { '^[rdck]$' } else { '^[rdc]$' })) { $e = (Ask $(if ($mine) { 'Choose r, d, c or k' } else { 'Choose r, d or c' }) $eDef).ToLower() }
  if ($e -eq 'k') { }
  elseif ($e -eq 'r') { $Effort = 'recommended' }
  elseif ($e -eq 'd') { $Effort = 'none'; $script:runEffortBound = $true }
  else {
    $script:runEffortBound = $true
    $rec = Parse-Effort 'recommended'
    $used = @(($Stages, $Loop) -join ',' -split ',' | ForEach-Object { ($_ -split '=')[0].Trim().ToLower() } |
              Where-Object { $_ } | Select-Object -Unique)
    $picked = @()
    foreach ($role in @($script:teamRoles | ForEach-Object { $_.role }) | Where-Object { $_ -in $used }) {
      $floor = Role-Has $role 'effortFloor'
      $ok = if ($floor) { $fi = [array]::IndexOf($script:effortLevels, $floor); if ($fi -ge 0) { @($script:effortLevels[$fi..($script:effortLevels.Count - 2)]) } else { $script:effortLevels } } else { $script:effortLevels }
      $lvl = ''
      while ($lvl -notin $ok) { $lvl = (Ask ("  {0,-9} {1}" -f $role, ($ok -join '/')) $rec[$role]).ToLower() }
      $picked += "$role=$lvl"
    }
    $Effort = $picked -join ','
  }
  Write-Host "`nModels?"
  $profNames = @(); $gp = Sel-Of 'profiles' $null; if ($gp) { $profNames = @($gp.PSObject.Properties.Name | Where-Object { -not $_.StartsWith('_') }) }
  Write-Host "  d  Smart selection: each task's Relay: line, .ai/relay-profile.json, then profile '$(Sel-Of 'profile' 'team')' (relay-defaults.json)"
  if ($profNames) { Write-Host "  p  A profile for this run: $($profNames -join ', ')" }
  Write-Host "  c  Choose per role"
  $mineM = $Model.Trim() -notin @('default', 'none', 'recommended', '')
  if ($mineM) { Write-Host "  k  Keep your defaults: $Model" }
  $mm = ''
  while ($mm -notmatch $(if ($mineM) { '^[dpck]$' } else { '^[dpc]$' }) -or ($mm -eq 'p' -and -not $profNames)) { $mm = (Ask $(if ($mineM) { 'Choose d, p, c or k' } else { 'Choose d, p or c' }) $(if ($mineM) { 'k' } elseif ($RunProfile) { 'p' } else { 'd' })).ToLower() }
  if ($mm -eq 'k') { }
  elseif ($mm -eq 'd') { $Model = 'default' }
  elseif ($mm -eq 'p') {
    $pp = ''; while ($pp -notin $profNames) { $pp = (Ask "  Profile ($($profNames -join '/'))" $(if ($RunProfile) { $RunProfile } else { $profNames[0] })).ToLower() }
    $RunProfile = $pp; $Model = 'default'
  }
  else {
    $script:runModelBound = $true
    $roleAgent = [ordered]@{}
    foreach ($pair in (($Stages, $Loop) -join ',' -split ',')) {
      $kv = $pair -split '=', 2
      if ($kv.Count -eq 2 -and -not $roleAgent.Contains($kv[0].Trim())) { $roleAgent[$kv[0].Trim()] = $kv[1].Trim() }
    }
    $picked = @()
    foreach ($role in @($roleAgent.Keys)) {
      $ag = $roleAgent[$role]
      while ($true) {
        $m = (Ask ("  {0,-9} ({1}) default/{2}" -f $role, $ag, ($script:modelNames[$ag].Keys -join '/')) 'default').ToLower()
        try { [void](Model-Args $ag $m); break } catch { Write-Host "    $($_.Exception.Message)" -ForegroundColor Red }
      }
      $picked += "$role=$m"
    }
    $Model = $picked -join ','
  }
  Write-Host "`nOvernight (unattended: no questions, all agent permissions skipped, its own git branch, keeps going on"
  Write-Host 'its own)? You can still watch and step in any time.'
  if ((Ask 'Overnight? y/n' $(if ($Overnight) { 'y' } else { 'n' })) -eq 'y') {
    $Overnight = $true
    if ($onceRoles -and -not $Queue -and $mode -ne '3') { $Queue = ((Ask 'Also split the goal into a queue of tasks and keep planning new ones (cycles)? y/n' 'y') -eq 'y') }
    # When the night ends: a time, a cycle count, or 'done' (until nothing worthwhile is left); whichever comes first.
    $defU = if ($Until) { $Until } else { [string](Ovn-Of 'until' '07:00') }
    while ($true) {
      $Until = Ask "  Run until? (a time like 08:00, or 'done' = until all tasks are finished)" $defU
      try { $script:Until = $Until; Set-NightLimits; break } catch { Write-Host "    $($_.Exception.Message)" -ForegroundColor Red }
    }
    if ($Queue) {
      $defC = if ($MaxCycles -ge 0) { "$MaxCycles" } else { "$([int](Ovn-Of 'maxCycles' 3))" }
      $c = ''; while ($c -notmatch '^\d+$') { $c = Ask '  Max cycles? (0 = no limit)' $defC }
      $MaxCycles = [int]$c
    }
    Apply-Overnight
  }
  Write-Host "`nReady:" -ForegroundColor Cyan
  if ($Overnight) { Write-Host "  night  : unattended $(Night-LimitText); all permissions skipped, new git branch" -ForegroundColor Yellow }
  Write-Host "  folder : $Folder"
  Write-Host "  goal   : $Goal"
  Write-Host "  team   : $Team   (the $($script:judgeRole) approves or asks for changes)"
  if ($Queue) { Write-Host "  queue  : yes - planning splits the goal into tasks; you approve the queue; agents per task from each task's Relay: line" }
  Write-Host "  stages : $($Stages -replace ',', ' -> ')"
  if ($MaxRounds -gt 0) { Write-Host "  fixes  : up to $MaxRounds round(s) of $($Loop -replace ',', ' -> ')$(if ($AskEachRound) { ', asking you each time' })" }
  Write-Host "  effort : $(Format-Effort (Parse-Effort $Effort))   (build roles always high or above)"
  $mp = Parse-Model $Model
  Write-Host "  models : $(if ($mp.Count) { ($mp.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ', ' } elseif ($RunProfile) { "profile $RunProfile (task Relay: lines still win)" } else { 'smart selection (task Relay: lines, project profile, defaults)' })"
  if ((Ask 'Start? y/n' 'y') -ne 'y') { Write-Host 'Cancelled.'; exit 0 }
}

# ---------- tools ----------
$script:herdrApp = Find-Exe 'herdr-app' @("$env:LOCALAPPDATA\Programs\herdr-app")
if (-not $script:herdrApp) { throw 'herdr-app.exe not found. Is the Herdr app installed?' }
$claude = Find-Exe 'claude' @("$HOME\.local\bin")
$agy    = Find-Exe 'agy'    @("$HOME\.gemini\bin")
$script:gitExe = (Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1).Source
$script:codexSandbox = ([string](Default-Of 'codexWindowsSandbox' 'mxc')).Trim()
$script:agents = @{
  'claude'      = @($(if ($claude) { $claude } else { 'claude' }))
  # --approve-for-me: Codex keeps its sandbox, but its own automatic reviewer answers approval requests (staging and
  # committing, which its sandbox always blocks on .git) instead of stopping for you every time. Risky requests are
  # still refused or escalated by that reviewer. relay-defaults.json "codexApproveForMe": false turns it off.
  # windows.sandbox: which Codex sandbox to run in on Windows (relay-defaults.json "codexWindowsSandbox", default
  # "mxc"; "none" leaves the flag out so Codex uses its own config).
  'codex'       = @('codex', '--no-daemon') + $(if ($script:codexSandbox -and $script:codexSandbox -ne 'none') { @('-c', "windows.sandbox=$($script:codexSandbox)") } else { @() }) +
                  $(if ([bool](Default-Of 'codexApproveForMe' $true)) { @('--approve-for-me') } else { @() })
  'antigravity' = @($(if ($agy) { $agy } else { 'agy' }))
  # OpenCode on OpenRouter models (D-028): the relay picks the model per stage (Pick-OpenCodeModel).
  'opencode'    = @('opencode')
}
# Overnight: nobody is there to answer, so every agent runs with its permission checks off (user's choice,
# relay-defaults.json overnight.skipPermissions). Codex then needs no sandbox flags at all.
if ($Overnight) { $AskEachRound = $false }
# Daytime runs of opted-in projects skip permission checks too (D-036).
$script:daySkip = $false; $script:daySkipWhy = ''
if (-not $Overnight) {
  $perm = Default-Of 'permissions' $null
  $sp = Test-SkipPermissions $Folder $(if ($perm) { @($perm.skipProjects) } else { @() }) ([bool]$SkipPermissions) ([bool]$KeepPermissions)
  if ($sp.skip) { $script:skipPerms = $true; $script:daySkip = $true; $script:daySkipWhy = $sp.why }
}
if (($Overnight -or $script:daySkip) -and $script:skipPerms) {
  $script:agents['claude']      = $script:agents['claude'] + @('--dangerously-skip-permissions')
  $script:agents['codex']       = @('codex', '--no-daemon', '--dangerously-bypass-approvals-and-sandbox')
  $script:agents['antigravity'] = $script:agents['antigravity'] + @('--dangerously-skip-permissions')
  $script:agents['opencode']    = $script:agents['opencode'] + @('--auto')
}
$ro = Read-RunOptions
$first = $ro.first
$loopStages = $ro.loop

# ---------- project folder + Herdr space ----------
if (-not (Test-Path $Folder)) { New-Item -ItemType Directory -Path $Folder -Force | Out-Null }
$Folder = (Resolve-Path $Folder).Path
$relayDir = Join-Path $Folder '.ai\relay'
$stopFile  = Join-Path $relayDir 'STOP'
$pauseFile = Join-Path $relayDir 'PAUSE'
$overnightFile = Join-Path $relayDir 'OVERNIGHT'   # "Make overnight" (panel button / 'relay overnight')
$switchFile = Join-Path $relayDir 'SWITCH.json'    # 'relay switch' (D-034)
if (-not $Explain -and -not $Cleanup) {   # -Explain/-Cleanup must not disturb a relay that is running here
  $liveRelay = Get-LiveRelay $Folder
  if ($liveRelay) {
    throw "A relay is already running for $(Split-Path $Folder -Leaf) (stage $($liveRelay.stage), terminal $($liveRelay.relayTerminal)). Stop it first (AI Project panel: Stop), switch it with -MakeOvernight, or change its next stage with 'relay switch'."
  }
  New-Item -ItemType Directory -Path $relayDir -Force | Out-Null
  Set-Content -Path (Join-Path $relayDir '.gitignore') -Value '*' -Encoding ASCII   # relay files never go into git
  Get-ChildItem $relayDir -Filter 'stage-*.done' -ErrorAction SilentlyContinue | Remove-Item -Force
  Get-ChildItem $relayDir -Filter 'stage-*.task.txt' -ErrorAction SilentlyContinue | Remove-Item -Force
  foreach ($f in @($stopFile, $pauseFile, $overnightFile, $switchFile)) { if (Test-Path $f) { Remove-Item $f -Force } }
}
$goalText = $Goal.Replace('"', "'").Replace("`r", ' ').Replace("`n", ' ')
$name = Split-Path $Folder -Leaf

function Show-Summary {
  $ErrorActionPreference = 'Continue'
  Push-Location $Folder
  try {
    Write-Host "`nGit history (author | message):"
    # D-048: --no-pager and a limit: without them git opened 'less' on the whole history and the finished relay
    # waited at its ':' prompt forever (4 such relays held ~240 MB each on 3 Dec).
    git --no-pager log -n 15 --format='  %an | %s' 2>$null
    Write-Host "`n.ai/LOG.md (last 12 lines):"
    Get-Content '.ai\LOG.md' -ErrorAction SilentlyContinue | Select-Object -Last 12 | ForEach-Object { "  $_" }
  } finally { Pop-Location }
}

# ---------- usage: plan limits and tokens, for the Herdr panel ----------
# Claude: relay-started Claude sessions run bin/claude-statusline.ps1, which saves Claude's own numbers
#   (5-hour / weekly plan use, tokens, cost) into usage/claude.json and usage/sessions/<session-id>.json.
# Codex: its session files (~/.codex/sessions/.../rollout-*.jsonl) carry token counts and plan limits.
# Antigravity: keeps no usage numbers on disk, so none are shown.
$script:usageDir = Join-Path $PSScriptRoot 'usage'
$script:ocStage = Join-Path $PSScriptRoot 'bin\opencode-stage.ps1'   # OpenCode stages run through it (D-041)
New-Item -ItemType Directory -Path (Join-Path $script:usageDir 'sessions') -Force | Out-Null
$script:claudeSettings = Join-Path $script:usageDir 'claude-relay-settings.json'
$slCmd = 'powershell -NoProfile -ExecutionPolicy Bypass -File ' + ((Join-Path $PSScriptRoot 'bin\claude-statusline.ps1') -replace '\\', '/')
[IO.File]::WriteAllText($script:claudeSettings, (@{ statusLine = @{ type = 'command'; command = $slCmd } } | ConvertTo-Json -Compress),
  (New-Object System.Text.UTF8Encoding($false)))
function Read-Json([string]$p) { try { if (Test-Path $p) { return (Get-Content $p -Raw) | ConvertFrom-Json } } catch {} return $null }
function Limit-Of($w) {
  if (-not $w) { return $null }
  $used = if ($null -ne $w.used_percentage) { $w.used_percentage } else { $w.used_percent }
  $reset = if ($w.resets_at) { [DateTimeOffset]::FromUnixTimeSeconds([int64]$w.resets_at).LocalDateTime.ToString('o') } else { '' }
  return [ordered]@{ used = [double]$used; resets = $reset }
}
# The newest Codex session files (today's and yesterday's folders only: they can be many).
function Codex-Rollouts {
  $root = Join-Path $HOME '.codex\sessions'
  $dirs = @((Get-Date), (Get-Date).AddDays(-1)) | ForEach-Object { Join-Path $root $_.ToString('yyyy\\MM\\dd') } | Where-Object { Test-Path $_ }
  if (-not $dirs) { return @() }
  return @(Get-ChildItem $dirs -Filter 'rollout-*.jsonl' -File | Sort-Object LastWriteTime -Descending)
}
# The end of a file that another program is still writing. (Get-Content -Tail is far too slow on Codex's
# long JSON lines in Windows PowerShell 5.1: ~50 s for a 1.6 MB file.)
function Read-TailText([string]$path, [int]$bytes = 524288) {
  $fs = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
  try {
    $n = [int][Math]::Min([int64]$bytes, $fs.Length)
    [void]$fs.Seek(-$n, [IO.SeekOrigin]::End)
    $buf = New-Object byte[] $n
    $read = 0; while ($read -lt $n) { $k = $fs.Read($buf, $read, $n - $read); if ($k -le 0) { break }; $read += $k }
    return [Text.Encoding]::UTF8.GetString($buf, 0, $read)
  } finally { $fs.Dispose() }
}
function Codex-LastCount([string]$file) {
  try {
    $line = (Read-TailText $file) -split "`n" | Where-Object { $_ -match '"type":"token_count"' } | Select-Object -Last 1
    if ($line) {
      $o = $line | ConvertFrom-Json
      $o.payload | Add-Member -NotePropertyName at -NotePropertyValue ([datetime]::Parse($o.timestamp).ToLocalTime().ToString('o')) -Force
      return $o.payload
    }
  } catch {}
  return $null
}
function Get-PlanUsage {
  $u = [ordered]@{}
  # D-042: a number from before its window last reset (or older than the window itself) is unknown, not current
  # (2026-12-03: Claude's numbers of 1 Dec, 5-hour reset long past, were shown as "5h 71%").
  $c = Read-Json (Join-Path $script:usageDir 'claude.json')
  if ($c -and $c.rate_limits) {
    $fh = Fresh-Window (Limit-Of $c.rate_limits.five_hour) $c.at 5
    $u.claude = [ordered]@{ fiveHour = $fh; week = Fresh-Window (Limit-Of $c.rate_limits.seven_day) $c.at 168; at = [string]$c.at
                            stale = (-not $fh); plan = (Plan-Name 'claude') }
  }
  foreach ($f in (Codex-Rollouts | Select-Object -First 3)) {
    $p = Codex-LastCount $f.FullName
    if ($p -and $p.rate_limits) {
      $fh = Fresh-Window (Limit-Of $p.rate_limits.primary) $p.at 5
      $sp = Plan-Of 'codex'
      $u.codex = [ordered]@{ fiveHour = $fh; week = Fresh-Window (Limit-Of $p.rate_limits.secondary) $p.at 168
                             plan = $(if ($sp -and $sp.plan) { [string]$sp.plan } else { [string]$p.rate_limits.plan_type })
                             detectedPlan = [string]$p.rate_limits.plan_type; at = [string]$p.at; stale = (-not $fh) }
      break
    }
  }
  # Antigravity (D-037): its own /usage per model group (Gemini; Claude and GPT), cached 5 min.
  $u.antigravity = $null
  try { $a = Get-AgyUsage; if ($a -and $a.groups) { $u.antigravity = [ordered]@{ at = [string]$a.at; gemini = $a.groups.gemini; other = $a.groups.other } } } catch {}
  return $u
}
# A window reading { used; resets } that still says something now, else $null: read within $maxHours, and its reset
# time (if known) not passed yet.
function Fresh-Window($w, $at, [double]$maxHours) {
  if (-not $w) { return $null }
  $t = $null; try { $t = [datetime]$at } catch {}
  if (-not $t -or ((Get-Date) - $t).TotalHours -ge $maxHours) { return $null }
  if ($w.resets) { try { if ([datetime]$w.resets -le (Get-Date)) { return $null } } catch {} }
  return $w
}
# Tokens (and cost for Claude) used by one stage so far, or $null if unknown.
function Stage-Usage($h) {
  try {
    if ($h.agent -eq 'opencode') { return OpenCode-Usage ([datetime]::Parse($h.started)) }
    if ($h.agent -eq 'claude' -and $h.session) {
      $s = Read-Json (Join-Path $script:usageDir "sessions\$($h.session).json")
      if ($s) { return [ordered]@{ tokens = [int64]$s.tokens; cost = [double]$s.cost; context = $s.context } }
    }
    if ($h.agent -eq 'codex') {
      if (-not $h.rollout) {
        $since = [datetime]::Parse($h.started).AddSeconds(-30)
        foreach ($f in (Codex-Rollouts | Where-Object { $_.CreationTime -ge $since })) {
          $meta = Get-Content $f.FullName -TotalCount 1 | ConvertFrom-Json
          if ($meta.payload.cwd -and ($meta.payload.cwd.TrimEnd('\') -eq $Folder.TrimEnd('\'))) { $h.rollout = $f.FullName; break }
        }
      }
      if ($h.rollout) {
        $p = Codex-LastCount $h.rollout
        if ($p -and $p.info) { return [ordered]@{ tokens = [int64]$p.info.total_token_usage.total_tokens } }
      }
    }
  } catch {}
  return $null
}

# ---------- model fallback: plan quota runs out (D-027, relay-defaults.json "fallback") ----------
# Before a stage: an agent (or Antigravity model) known to be out of quota is replaced by the next one in its chain,
# and near a plan limit some roles start one effort step lower. During a stage: when the agent's screen shows a
# quota message, a limit that resets soon is waited out; otherwise Antigravity switches model inside the running
# session (its /model picker), and Claude/Codex (whose limits cover every model) hand the stage to another agent.
# What ran out, and until when, is kept in usage/quota.json, so every relay on this PC knows it.
$script:fb = Default-Of 'fallback' $null
function Fb-Of([string]$k, $d) { if ($script:fb -and $script:fb.PSObject.Properties[$k] -and $null -ne $script:fb.$k) { return $script:fb.$k }; return $d }
$script:fbOn = [bool](Fb-Of 'enabled' $true)
$script:fbWait = [int](Fb-Of 'waitMinutes' 20)
$script:quotaFile = Join-Path $script:usageDir 'quota.json'
$script:agySettings = Join-Path $HOME '.gemini\antigravity-cli\settings.json'
$script:agySearch = @{ hydrogen = 'hydrogen'; flash = 'flash'; opus = 'opus'; sonnet = 'sonnet'; 'gpt-oss' = 'gpt' }
# Antigravity's own default model (its /model picker saves the choice there; the relay puts it back after a switch).
$script:agyDefaultRaw = ''
try { if (Test-Path $script:agySettings) { $script:agyDefaultRaw = [string]((Get-Content $script:agySettings -Raw -Encoding UTF8 | ConvertFrom-Json).model) } } catch {}
# Short model name (hydrogen, opus, sol, ...) from an id or a display name, or '' when unknown.
function Model-Short([string]$agent, [string]$text) {
  $t = ([string]$text).ToLower()
  if (-not $t) { return '' }
  if ($agent -eq 'antigravity') {
    foreach ($p in @(@('hydrogen', 'hydrogen'), @('flash', 'flash'), @('opus', 'opus'), @('sonnet', 'sonnet'), @('gpt', 'gpt-oss'))) {
      if ($t.Contains($p[0])) { return $p[1] }
    }
    return ''
  }
  foreach ($k in $script:modelNames[$agent].Keys) { if ($t.Contains($k)) { return $k } }
  return ''
}
# Antigravity's model groups share a quota each: 'gemini' (Hydrogen, Flash) and 'other' (its Claude and GPT models).
# They reset on different schedules (2026-11-27: Gemini 5 h + weekly; Claude/GPT weekly only).
function Agy-Group([string]$short) { if ($short -in @('hydrogen', 'flash', '')) { return 'gemini' } else { return 'other' } }
# The model an Antigravity session runs, from its status line ("auto - Gemini 4 Hydrogen - high - ...", dot-separated), or ''.
function Agy-ScreenModel([string]$screen) {
  $f = [regex]::Matches([string]$screen, '(?m)(?:auto|accept-edits|plan|default)\s+\S{1,2}\s+([^\r\n]+?)\s*(?:\S{1,2}\s+(?:low|medium|high|xhigh|max))?\s*$') | Select-Object -Last 1
  if (-not $f) { return '' }
  # Only the model part (before the next separator), so "1 task(s)" or "/tasks" can't be read as a model.
  return (Model-Short 'antigravity' (($f.Groups[1].Value -split '\s+[^\w\s.()-]\s+')[0]))
}
$script:stageWait = ''   # set while a stage waits for quota: the panel shows it (D-037)
$script:stageWaitMin = 0.0; $script:replWhy = @(); $script:menuNoted = @{}   # D-042: quota waits, why nobody took over, menus seen
# Which quota a model uses: Antigravity per group (above); Claude's and Codex's limits cover all their models.
function Quota-Key([string]$agent, [string]$short) {
  if ($agent -eq 'antigravity') { return "antigravity/$(Agy-Group $short)" }
  if ($agent -eq 'opencode') { return "opencode/$short" }   # OpenRouter: every model has its own limits
  return $agent
}
# usage/quota.json: key -> ISO time (reset known) or { until, unknown: true } (reset unknown: 'until' is only when to
# look again, not a guessed reset). Read-Quota gives key -> datetime; Read-QuotaInfo also the unknown flag.
function Read-QuotaInfo {
  $h = @{}
  $o = Read-Json $script:quotaFile
  if ($o) {
    foreach ($p in $o.PSObject.Properties) {
      try {
        if ($p.Value -is [string] -or $p.Value -is [datetime]) { $h[$p.Name] = @{ until = [datetime]$p.Value; unknown = $false } }
        else { $h[$p.Name] = @{ until = [datetime]$p.Value.until; unknown = [bool]$p.Value.unknown } }
      } catch {}
    }
  }
  return $h
}
function Read-Quota { $h = @{}; $q = Read-QuotaInfo; foreach ($k in $q.Keys) { $h[$k] = $q[$k].until }; return $h }
function Set-Quota([string]$key, [datetime]$until, [switch]$Unknown) {
  $q = Read-QuotaInfo; $q[$key] = @{ until = $until; unknown = [bool]$Unknown }
  Save-Quota $q
}
function Clear-Quota([string]$key) { $q = Read-QuotaInfo; if ($q.ContainsKey($key)) { $q.Remove($key); Save-Quota $q; return $true }; return $false }
function Save-Quota($q) {
  $o = [ordered]@{}
  foreach ($k in $q.Keys) {
    if ($q[$k].until -le (Get-Date)) { continue }
    $o[$k] = $(if ($q[$k].unknown) { [ordered]@{ until = $q[$k].until.ToString('o'); unknown = $true } } else { $q[$k].until.ToString('o') })
  }
  try { [IO.File]::WriteAllText($script:quotaFile, ($o | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false))) } catch {}
}
# Antigravity's real quota (D-037): 'agy -p /usage' (~9 s, no model call) prints per group the 5-hour and weekly share
# left with their reset times. Cached in usage/antigravity.json for 5 minutes, shared by every relay and the refresher.
# Returns { at; groups: { gemini|other: { fiveHour|week: { used; resets } | { disabled } } } } or $null.
function Get-AgyUsage([switch]$Fresh) {
  $p = Join-Path $script:usageDir 'antigravity.json'
  $c = Read-Json $p
  if (-not $Fresh -and $c -and $c.at -and ((Get-Date) - [datetime]$c.at).TotalMinutes -lt 5) { return $c }
  $exe = if ($agy) { $agy } else { (Get-Command agy -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
  if (-not $exe) { return $c }
  try {
    $r = Invoke-Native $exe @('-p', '/usage', '--print-timeout', '45s') 60
    $g = Parse-AgyUsage $r.Out
    if ($g.Count) {
      $c = [ordered]@{ at = (Get-Date).ToString('o'); groups = $g }
      [IO.File]::WriteAllText($p, ($c | ConvertTo-Json -Depth 5 -Compress), (New-Object System.Text.UTF8Encoding($false)))
      return (Read-Json $p)
    }
  } catch {}
  return $c
}
# "Gemini Models<TAB>Five Hour Limit Remaining<TAB>97%<TAB>2026-11-27T13:47:33Z" -> groups.gemini.fiveHour = { used 3; resets }
function Parse-AgyUsage([string]$text) {
  $g = [ordered]@{}
  foreach ($line in ([string]$text -split "`r?`n")) {
    $f = @($line -split "`t" | ForEach-Object { $_.Trim() })
    if ($f.Count -lt 3) { continue }
    $grp = if ($f[0] -match '(?i)gemini') { 'gemini' } elseif ($f[0] -match '(?i)claude|gpt') { 'other' } else { continue }
    $win = if ($f[1] -match '(?i)week') { 'week' } elseif ($f[1] -match '(?i)five|5') { 'fiveHour' } else { continue }
    if (-not $g.Contains($grp)) { $g[$grp] = [ordered]@{} }
    if ($f[2] -match '(\d+(?:\.\d+)?)\s*%') {
      $res = ''
      if ($f.Count -ge 4 -and $f[3]) { try { $res = ([DateTimeOffset]::Parse($f[3])).LocalDateTime.ToString('o') } catch {} }
      $g[$grp][$win] = [ordered]@{ used = [math]::Round(100 - [double]$Matches[1], 1); resets = $res }
    } else { $g[$grp][$win] = [ordered]@{ disabled = $true } }
  }
  return $g
}
# Is an Antigravity group out, by its real quota? @{ known; out; until } (known = $false when no usable reading).
function Agy-GroupState([string]$grp) {
  $u = Get-AgyUsage
  if (-not $u -or -not $u.groups -or -not $u.groups.PSObject.Properties[$grp] -or ((Get-Date) - [datetime]$u.at).TotalMinutes -gt 30) { return @{ known = $false; out = $false; until = $null } }
  $until = $null
  foreach ($w in $u.groups.$grp.PSObject.Properties) {
    $v = $w.Value
    if ($v.disabled -or $null -eq $v.used) { continue }
    if ([double]$v.used -ge 99.5) { $r = if ($v.resets) { [datetime]$v.resets } else { (Get-Date).AddMinutes(30) }; if (-not $until -or $r -gt $until) { $until = $r } }
  }
  return @{ known = $true; out = [bool]$until -and $until -gt (Get-Date); until = $until }
}
# When a quota is back, or $null if it isn't out. Antigravity groups: its real quota decides when there is a reading
# (a stale guessed mark is dropped then); without one, the mark in quota.json (an unknown reset is looked at again
# after fallback.unknownResetRecheckMinutes).
function Quota-Out([string]$key) {
  if ($key -like 'antigravity/*') {
    $s = Agy-GroupState ($key.Substring(12))
    if ($s.known) {
      if ($s.out) { return $s.until }
      [void](Clear-Quota $key)
      return $null
    }
  }
  $u = (Read-Quota)[$key]
  if ($u -and $u -gt (Get-Date)) { return $u }
  return $null
}
# Claude/Codex: out when the relay saw a quota message, or the plan use it reads is at 98 % or more.
function Agent-Out([string]$agent) {
  if ($agent -notin @('claude', 'codex')) { return $null }
  $q = Quota-Out $agent
  if ($q) { return $q }
  if (-not $script:usage -or ((Get-Date) - $script:usageAt).TotalMinutes -ge 5) { $script:usage = Get-PlanUsage; $script:usageAt = Get-Date }
  $v = $script:usage.$agent
  if (-not $v) { return $null }
  foreach ($w in @($v.fiveHour, $v.week)) {
    if ($w -and $w.used -ge 98 -and $w.resets) { $r = [datetime]$w.resets; if ($r -gt (Get-Date)) { return $r } }
  }
  return $null
}
function Plan-UsedPercent([string]$agent) {
  if (-not $script:usage -or ((Get-Date) - $script:usageAt).TotalMinutes -ge 5) { $script:usage = Get-PlanUsage; $script:usageAt = Get-Date }
  $v = $script:usage.$agent
  if (-not $v) { return -1 }
  return [double](@($v.fiveHour, $v.week) | Where-Object { $_ } | ForEach-Object { $_.used } | Measure-Object -Maximum).Maximum
}
# ---------- D-042: what each subscription includes (subscriptions.json), detected and checked ----------
# The user's plans: per vendor the plan name, the models it includes (left out = all of that agent's models), which
# models share one quota (groups), its windows and when it was last confirmed. Edited by the user; on top the relay
# detects: agy /usage lists only the quota groups the plan has (3 Dec 2026: Gemini only), Codex names its plan type.
# A model the plan doesn't include is never picked, and chains that name one are flagged (relay explain, queue start).
$script:subs = $null; $script:subsAt = [datetime]::MinValue; $script:subsFile = ''
function Get-Subscriptions {
  if (-not $script:subsFile) { $script:subsFile = Join-Path (Split-Path $script:usageDir -Parent) 'subscriptions.json' }
  if (-not (Test-Path -LiteralPath $script:subsFile)) { $script:subs = $null; return $null }
  $t = (Get-Item -LiteralPath $script:subsFile).LastWriteTime
  if ($script:subs -and $t -eq $script:subsAt) { return $script:subs }
  try { $script:subs = ([IO.File]::ReadAllText($script:subsFile)) | ConvertFrom-Json; $script:subsAt = $t }
  catch { Write-Host "  subscriptions.json can't be read ($($_.Exception.Message)); plans are not checked." -ForegroundColor DarkYellow; $script:subs = $null }
  return $script:subs
}
function Plan-Of([string]$agent) { $s = Get-Subscriptions; if ($s -and $s.PSObject.Properties[$agent] -and $s.$agent) { return $s.$agent }; return $null }
# The plan's name: subscriptions.json, else what was detected (Codex's plan type), else ''.
function Plan-Name([string]$agent) {
  $p = Plan-Of $agent
  if ($p -and $p.plan) { return [string]$p.plan }
  if ($agent -eq 'codex' -and $script:usage -and $script:usage.codex -and $script:usage.codex.detectedPlan) {
    $d = [string]$script:usage.codex.detectedPlan; return $d.Substring(0, 1).ToUpper() + $d.Substring(1)
  }
  return ''
}
function Agy-GroupName([string]$g) { if ($g -eq 'gemini') { return 'Gemini' } else { return 'Claude/GPT' } }
# Is this model on the user's plan? '' = yes (or not known), else why not. $short = the relay's short name (sol,
# hydrogen, ...). Antigravity also: a model whose quota group agy /usage no longer lists (its cached reading, under a day old).
function Model-OnPlan([string]$agent, [string]$short) {
  $short = ([string]$short).ToLower()
  if (-not $short -or $agent -notin @('claude', 'codex', 'antigravity')) { return '' }
  $p = Plan-Of $agent
  $pn = Plan-Name $agent
  if ($p -and $p.PSObject.Properties['models'] -and @($p.models).Count) {
    $ok = @($p.models | ForEach-Object { ([string]$_).ToLower() })
    if ($short -notin $ok) { return "$agent $short is not on your $(if ($pn) { "$pn " })plan (subscriptions.json$(if ($p.confirmed) { ", confirmed $($p.confirmed)" }): $($ok -join ', '))" }
  }
  if ($agent -eq 'antigravity') {
    try {
      $u = Read-Json (Join-Path $script:usageDir 'antigravity.json')
      if ($u -and $u.groups -and $u.at -and ((Get-Date) - [datetime]$u.at).TotalHours -lt 24) {
        $g = Agy-Group $short
        if (-not $u.groups.PSObject.Properties[$g] -or $null -eq $u.groups.$g) {
          return "Antigravity $short is not on your plan: agy /usage ($(([datetime]$u.at).ToString('dd MMM HH:mm'))) lists no $(Agy-GroupName $g) quota"
        }
      }
    } catch {}
  }
  return ''
}
# Fresh numbers when a stage starts (D-042): Antigravity's /usage again if over 10 minutes old; Claude and Codex are
# read again from their files on next use.
function Refresh-PlanData {
  try {
    $a = Read-Json (Join-Path $script:usageDir 'antigravity.json')
    if (-not $a -or -not $a.at -or ((Get-Date) - [datetime]$a.at).TotalMinutes -ge 10) { [void](Get-AgyUsage -Fresh) }
  } catch {}
  $script:usageAt = [datetime]::MinValue
}
function Age-Text($at) {
  $t = $null; try { $t = [datetime]$at } catch {}
  if (-not $t) { return 'age unknown' }
  $m = ((Get-Date) - $t).TotalMinutes
  if ($m -lt 2) { return 'now' }
  if ($m -lt 90) { return "$([int]$m) min old" }
  if ($m -lt 36 * 60) { return "$([int][math]::Round($m / 60)) h old" }
  return "from $($t.ToString('d MMM HH:mm'))"
}
function Win-Text($w) { if (-not $w) { return '?%' }; if ($w.disabled) { return 'n/a' }; return "$([int][math]::Round([double]$w.used))%" }
# One line per vendor (pre-flight, relay start, relay explain): its plan, each window's use, and how old the numbers are.
function Vendor-Text([string]$a, $u) {
  $pn = Plan-Name $a
  $name = (@{ claude = 'Claude'; codex = 'Codex'; antigravity = 'Antigravity' })[$a] + $(if ($pn) { " $pn" } else { '' })
  if ($a -eq 'antigravity') {
    $v = $u.antigravity
    if (-not $v) { return "$name`: no reading (agy /usage gave nothing)" }
    $parts = @(); $missing = @()
    foreach ($g in @('gemini', 'other')) {
      $x = $v.$g
      if ($x) { $parts += "$(Agy-GroupName $g) 5h $(Win-Text $x.fiveHour), week $(Win-Text $x.week)" } else { $missing += "$(Agy-GroupName $g) models: not on this plan" }
    }
    return "$name`: $($parts -join '; ') ($(Age-Text $v.at))$(if ($missing.Count) { '; ' + ($missing -join '; ') })"
  }
  $v = $u.$a
  if (-not $v) { return "$name`: no numbers yet (they come from its own sessions)" }
  $wk = if ($v.week) { ", week $(Win-Text $v.week)" } else { '' }
  if (-not $v.fiveHour) {
    $since = try { ([datetime]$v.at).ToString('d MMM HH:mm') } catch { '?' }
    return "$name`: 5h ?% (no data since $since)$wk"
  }
  $det = if ($a -eq 'codex' -and $v.detectedPlan -and $pn -and $v.detectedPlan -ne $pn.ToLower()) { "; Codex reports '$($v.detectedPlan)'" } else { '' }
  return "$name`: 5h $(Win-Text $v.fiveHour)$wk ($(Age-Text $v.at))$det"
}
function Plan-Lines { $u = Get-PlanUsage; return @(@('claude', 'codex', 'antigravity') | ForEach-Object { Vendor-Text $_ $u }) }
# A role's chain against the plans (D-042): errors (a model the plan doesn't include), warnings (every member draws on
# one quota, so a fallback inside it can't help), and for a final chain ("!") a fallback from another vendor that has
# quota now. $cands: Parse-Chain's candidates. Returns @{ errors; warnings; suggest }.
function Test-ChainPlan($cands, [bool]$final, [string]$role) {
  $err = @(); $warn = @(); $sugg = ''; $pools = @()
  foreach ($c in @($cands)) {
    $a = [string]$c.agent
    if (-not $a -or $a -eq 'here') { continue }
    $short = if ($a -eq 'antigravity') { Model-Short 'antigravity' $(if ($c.model) { [string]$c.model } else { $script:agyDefaultRaw }) }
             elseif ($a -eq 'opencode') { [string]$c.model } elseif ($c.model) { Model-Short $a ([string]$c.model) } else { '' }
    $why = Model-OnPlan $a $short
    if ($why) { $err += "$(Format-Cand $c): $why" }
    $pools += (Quota-Key $a $short)
  }
  $uniq = @($pools | Select-Object -Unique)
  if ($pools.Count -ge 2 -and $uniq.Count -eq 1) { $warn += "every member of this chain draws on one quota ($($uniq[0])): when it runs out, nothing in the chain can take over" }
  elseif ($final -and $pools.Count -eq 1) { $warn += "a final chain with one member ($($uniq[0])) has nothing to fall back on when its quota runs out" }
  if ($final -and ($warn.Count -or $err.Count)) {
    $u = $null; try { $u = Get-PlanUsage } catch {}
    foreach ($a in @('codex', 'claude', 'antigravity')) {
      $m = ''
      if ($a -eq 'antigravity') {
        $p = Plan-Of 'antigravity'
        $m = if ($p -and $p.PSObject.Properties['models'] -and @($p.models).Count) { ([string]@($p.models)[0]).ToLower() } else { 'hydrogen' }
      }
      if ((Quota-Key $a $m) -in $uniq) { continue }
      $cand = @{ agent = $a; model = $m; effort = '' }
      if (-not (Candidate-Fits $cand $role)) { $sugg = "add $(Format-Cand $cand) at the end of the chain ($(Vendor-Text $a $u))"; break }
    }
  }
  return @{ errors = $err; warnings = $warn; suggest = $sugg }
}
# Print the plan checks of every role's chain for one task (relay explain, queue start). Returns the error count.
function Show-ChainPlanChecks($roles, [string]$indent = '  ') {
  $n = 0
  foreach ($stg in $roles) {
    $s = Select-StageModel $stg
    $cands = @(); try { $cands = Parse-Chain ([string]$s.chain) } catch {}   # (a list as one object: not @())
    $chk = Test-ChainPlan $cands ([bool]$s.final) $stg.Role
    foreach ($e in $chk.errors) { Write-Host "$indent$($stg.Role): PLAN ERROR $e" -ForegroundColor Red; $n++ }
    foreach ($x in $chk.warnings) { Write-Host "$indent$($stg.Role): warning: $x" -ForegroundColor Yellow }
    if ($chk.suggest) { Write-Host "$indent$($stg.Role): suggestion: $($chk.suggest)" -ForegroundColor DarkCyan }
  }
  return $n
}
# ---------- quota planner (D-029) ----------
$script:fbMaxWait = [int](Fb-Of 'maxWaitMinutes' 30)
# D-042 (B2): a stage waits for quota at most this long in all; then the chain is tried once more, else it ends (WIP).
$script:quotaWaitMax = [int](Fb-Of 'quotaWaitMaxMinutes' 60)
# 5-hour window of Claude/Codex: @{ used; resets } or $null.
function Plan-5h([string]$agent) {
  if (-not $script:usage -or ((Get-Date) - $script:usageAt).TotalMinutes -ge 5) { $script:usage = Get-PlanUsage; $script:usageAt = Get-Date }
  $v = $script:usage.$agent
  if (-not $v -or -not $v.fiveHour) { return $null }
  return @{ used = [double]$v.fiveHour.used; resets = $(if ($v.fiveHour.resets) { [datetime]$v.fiveHour.resets } else { $null }) }
}
# The share of Claude's 5-hour window this role may use: the reserve keeps the rest for the user's own Claude chats.
function Claude-Cap([string]$role) {
  if ($role -eq $script:judgeRole) { return [double](Fb-Of 'judgeClaudePercent' 90) }
  # D-042: the plan may set its own share (subscriptions.json claude.relayCapPercent, e.g. more on a bigger plan).
  $p = Plan-Of 'claude'
  if ($p -and $p.PSObject.Properties['relayCapPercent'] -and $null -ne $p.relayCapPercent) { return [double]$p.relayCapPercent }
  return [double](Fb-Of 'claudeReservePercent' 75)
}
# Typical 5-hour plan use of one stage of this agent and role (median of its last 10 recorded stages, else 10 %).
$script:predCache = $null
function Predict-Use([string]$agent, [string]$role) {
  if (-not $script:predCache -or ((Get-Date) - $script:predCache.read).TotalMinutes -ge 10) {
    $rows = @()
    $p = Join-Path $script:usageDir 'model-stats.jsonl'
    if (Test-Path $p) {
      $rows = @([IO.File]::ReadAllLines($p) | Select-Object -Last 500 | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} } |
                Where-Object { $null -ne $_.planBefore -and $null -ne $_.planAfter -and [double]$_.planAfter -ge [double]$_.planBefore })
    }
    $script:predCache = @{ read = Get-Date; rows = $rows }
  }
  $d = @($script:predCache.rows | Where-Object { $_.agent -eq $agent -and $_.role -eq $role } | Select-Object -Last 10 |
         ForEach-Object { [double]$_.planAfter - [double]$_.planBefore } | Sort-Object)
  if ($d.Count -lt 3) { return 10.0 }
  return $d[[math]::Floor($d.Count / 2)]
}
# Can this Claude/Codex agent take a stage of this role now? No when its plan is out, when Claude is over the reserve,
# or (prediction) when the stage probably won't fit before the 5-hour window resets more than maxWaitMinutes away.
function Agent-Fits([string]$agent, [string]$role) {
  if ($agent -notin @('claude', 'codex')) { return $true }
  $out = Agent-Out $agent
  if ($out -and ($out - (Get-Date)).TotalMinutes -gt $script:fbWait) { return $false }
  $w = Plan-5h $agent
  if (-not $w) { return $true }   # no numbers yet (e.g. Claude before its first reply): don't guess
  $cap = if ($agent -eq 'claude') { Claude-Cap $role } else { 100.0 }
  $far = (-not $w.resets) -or (($w.resets - (Get-Date)).TotalMinutes -gt $script:fbMaxWait)
  if ($w.used -ge $cap -and $far) { return $false }
  if ([bool](Fb-Of 'predict' $true) -and $far -and ($w.used + (Predict-Use $agent $role)) -gt $cap) { return $false }
  return $true
}
# Last resort when every agent and the paid budget are out (allOut 'free-models'): a free OpenRouter model for any role.
function Pick-FreeModel([string]$role) {
  if (-not (Get-Command opencode -ErrorAction SilentlyContinue) -or -not (Free-Allowed) -or -not (OR-Key) -or $script:selNoFree -or -not (Role-MayFree $role)) { return '' }
  $live = Get-ORModels
  $chains = Oc-Of 'models' $null
  $ids = @()
  foreach ($r in (@(Role-Keys $role (Role-Kind $role)) + (Legacy-KindKey 'check'))) { if ($chains -and $chains.PSObject.Properties[$r]) { $ids += @($chains.$r) } }
  $ids += 'openrouter/free'   # OpenRouter's own router across free tool-calling models
  foreach ($id in $ids) {
    foreach ($c in @($(if ($id -like '*:free' -or $id -eq 'openrouter/free') { $id } else { "$id`:free" }))) {
      if ($live.Count -and -not $live.ContainsKey($c)) { continue }
      if ($live.Count -and -not $live[$c].tools) { continue }
      if (Quota-Out "opencode/$c") { continue }
      return $c
    }
  }
  return ''
}
# OpenRouter paid budget: what this period may spend by now (budgetPace weekly/daily/none) and what it has spent.
function OR-Budget {
  $k = Get-ORKeyInfo
  if (-not $k -or -not $k.limit) { return $null }
  $limit = [double]$k.limit
  $used = if ($null -ne $k.remaining) { $limit - [double]$k.remaining } else { [double]$k.usage }
  $now = [datetime]::UtcNow; $dim = [datetime]::DaysInMonth($now.Year, $now.Month)
  $pace = ([string](Oc-Of 'budgetPace' 'weekly')).ToLower()
  $share = switch ($pace) {
    'daily'  { [math]::Min(1.0, $now.Day / $dim) }
    'none'   { 1.0 }
    default  { [math]::Min(1.0, ([math]::Floor(($now.Day - 1) / 7) + 1) * 7 / $dim) }
  }
  $allowed = [math]::Min($limit * $share, $limit * [double](Oc-Of 'budgetStopPercent' 90) / 100)
  return [ordered]@{ limit = $limit; used = [math]::Round($used, 4); allowedNow = [math]::Round($allowed, 2); pace = $pace
                     paidOk = ($used -lt $allowed); reset = $k.reset }
}

# What the panel shows about quotas (status.json "outlook" and usage/outlook.json): per agent its state, and for Claude
# and Codex a "safe until" estimate from this relay's own burn rate (5-hour use per minute over the last hour).
# The burn samples live in usage/burn.json, shared by every relay and the 10-minute refresher (tools/usage-refresh.ps1).
function Get-Outlook {
  $o = [ordered]@{ at = (Get-Date).ToString('o') }
  $burnFile = Join-Path $script:usageDir 'burn.json'
  $burn = @{ claude = New-Object System.Collections.ArrayList; codex = New-Object System.Collections.ArrayList }
  $saved = Read-Json $burnFile
  foreach ($a in @('claude', 'codex')) {
    if ($saved -and $saved.$a) { foreach ($s in @($saved.$a)) { try { [void]$burn[$a].Add(@{ t = [datetime]$s.t; u = [double]$s.u }) } catch {} } }
  }
  foreach ($a in @('claude', 'codex')) {
    $w = Plan-5h $a
    if (-not $w) { $o[$a] = $null; continue }
    $list = $burn[$a]
    # A new sample only when the reading is newer than the last one (several relays may read the same numbers).
    if (-not $list.Count -or ((Get-Date) - $list[$list.Count - 1].t).TotalMinutes -ge 2) { [void]$list.Add(@{ t = Get-Date; u = $w.used }) }
    # A drop means the 5-hour window reset: start the rate again from there.
    if ($list.Count -gt 1 -and $w.used -lt $list[$list.Count - 2].u) { $last = $list[$list.Count - 1]; $list.Clear(); [void]$list.Add($last) }
    while ($list.Count -gt 1 -and ((Get-Date) - $list[0].t).TotalMinutes -gt 60) { $list.RemoveAt(0) }
    $cap = if ($a -eq 'claude') { Claude-Cap 'any' } else { 100.0 }
    $safe = 'ok'
    $first = $list[0]; $mins = ((Get-Date) - $first.t).TotalMinutes
    if ($w.used -ge $cap) { $safe = 'over' }
    elseif ($mins -ge 5 -and $w.used -gt $first.u) {
      $eta = (Get-Date).AddMinutes(($cap - $w.used) / (($w.used - $first.u) / $mins))
      if (-not $w.resets -or $eta -lt $w.resets) { $safe = $eta.ToString('o') }
    }
    $wk = $script:usage.$a.week
    $o[$a] = [ordered]@{ used = $w.used; cap = $cap; resets = $(if ($w.resets) { $w.resets.ToString('o') } else { '' })
                         week = $(if ($wk) { [double]$wk.used } else { $null }); safeUntil = $safe
                         out = $(if (Agent-Out $a) { (Agent-Out $a).ToString('o') } else { '' }) }
  }
  $q = Read-Quota
  # Antigravity per model group (D-037): out only by its real quota (agy /usage) or, without a reading, by a mark the
  # relay set; 'unknown' = the reset time isn't known and 'until' is only when it is looked at again.
  $qi = Read-QuotaInfo
  $o.antigravity = @(foreach ($grp in @('gemini', 'other')) {
    $u = Quota-Out "antigravity/$grp"
    if ($u) {
      $st = Agy-GroupState $grp
      [ordered]@{ model = $grp; until = $u.ToString('o'); unknown = (-not $st.known -and $qi.ContainsKey("antigravity/$grp") -and $qi["antigravity/$grp"].unknown) }
    }
  })
  $o.opencode = [ordered]@{ budget = $(try { OR-Budget } catch { $null })
                            out = @($q.Keys | Where-Object { $_ -like 'opencode/*' -and $q[$_] -gt (Get-Date) } | ForEach-Object { $_.Substring(9) }) }
  try {
    $keep = [ordered]@{}
    foreach ($a in @('claude', 'codex')) { $keep[$a] = @($burn[$a] | ForEach-Object { [ordered]@{ t = $_.t.ToString('o'); u = $_.u } }) }
    [IO.File]::WriteAllText($burnFile, ($keep | ConvertTo-Json -Compress -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
  } catch {}
  return $o
}

# Next Antigravity model with quota left that may do this role ('' = none). A final chain (D-037) limits it to the
# Antigravity models that chain names.
function Pick-AgyModel([string]$role) {
  $basic = @(Fb-Of 'basicModels' @('gpt-oss'))
  foreach ($m in @((Fb-Of 'models' $null).antigravity)) {
    $m = ([string]$m).ToLower()
    if (-not $script:modelNames['antigravity'].Contains($m)) { continue }
    if ($m -in $basic -and -not (Role-Has $role 'basicModels')) { continue }
    if (Model-OnPlan 'antigravity' $m) { continue }   # D-042: not on the user's plan
    if ($script:stageFinal -and $script:stageAgyAllowed.Count -and $m -notin $script:stageAgyAllowed) { continue }
    if (Quota-Out (Quota-Key 'antigravity' $m)) { continue }
    return $m
  }
  return ''
}
# Another agent that can take this role now: @{ agent; model; why } or $null. D-037: never an agent the project denies;
# a project fallback list (.ai/relay-profile.json "fallback") replaces the global one; a final chain ("!") allows none.
function Pick-Agent([string]$role, [string]$exclude) {
  if ($script:stageFinal) { return $null }
  $pp = Get-ProjectProfile
  if ($pp -and $pp.PSObject.Properties['fallback'] -and @($pp.fallback).Count) {
    foreach ($spec in @($pp.fallback)) {
      $c = $null; try { $c = Parse-Spec ([string]$spec) } catch { continue }
      if (-not $c.agent -or ($c.agent -eq $exclude -and $c.agent -ne 'opencode')) { continue }
      if (Agent-Denied $c.agent) { continue }
      $cand = @{ agent = $c.agent; model = $c.model; effort = $c.effort }
      if (-not (Candidate-Fits $cand $role)) { return @{ agent = $c.agent; model = $c.model; why = "project fallback ($spec)" } }
    }
    return $null
  }
  foreach ($a in @(Fb-Of 'agents' @('codex', 'claude', 'antigravity'))) {
    $a = ([string]$a).ToLower()
    if ($a -eq $exclude -or -not $script:agents.ContainsKey($a)) { continue }
    if (Agent-Denied $a) { continue }
    if ($a -eq 'opencode') {
      if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) { continue }
      $m = Pick-OpenCodeModel $role
      if ($m) { return @{ agent = $a; model = $m } }
      continue
    }
    if ($a -eq 'antigravity') {
      $def = Model-Short 'antigravity' $script:agyDefaultRaw
      if (-not (Model-OnPlan 'antigravity' $def) -and -not (Quota-Out (Quota-Key 'antigravity' $def))) { return @{ agent = $a; model = ''; why = 'global fallback (fallback.agents)' } }
      $m = Pick-AgyModel $role
      if ($m) { return @{ agent = $a; model = $m; why = 'global fallback (fallback.agents)' } }
      continue
    }
    if (Agent-Fits $a $role) { return @{ agent = $a; model = ''; why = 'global fallback (fallback.agents)' } }   # plan left, Claude reserve, prediction (D-029)
  }
  # Everyone is out (plans and the paid OpenRouter budget): free OpenRouter models for any role, flagged (D-029).
  if (([string](Fb-Of 'allOut' 'free-models')) -eq 'free-models' -and -not (Agent-Denied 'opencode')) {
    $m = Pick-FreeModel $role
    if ($m) { return @{ agent = 'opencode'; model = $m; lastResort = $true } }
  }
  return $null
}
# Before a stage: which agent, model and effort, given what is out of quota. Returns @{ agent; model; effort; notes }.
function Plan-Stage($st, [string]$model, [string]$lvl) {
  # notes = real fallbacks (shown with the panel's switch mark); info = plain remarks, printed only.
  $plan = @{ agent = $st.Agent; model = $model; effort = $lvl; notes = @(); info = @() }
  if (-not $script:fbOn) { return $plan }
  $role = $st.Role
  $p = $null   # set here: PowerShell's dynamic scoping would otherwise read a caller's $p below
  if ($plan.agent -eq 'opencode') {
    # The picker chooses the model (free first where allowed, budget, quota); a model you named is kept if usable.
    $want = if ($model -and $model -ne 'default') { $script:modelNames['opencode'][$model] } else { '' }
    if (-not $want -and $model -and $model -ne 'default') { $want = $model }
    $trial = if (-not $want) { Pick-TrialModel $role } else { '' }
    if ($want -and -not (Quota-Out "opencode/$want")) { $plan.model = $want }
    elseif ($trial) { $plan.model = $trial; $plan.trial = $true; $plan.info += "trial: $trial for this $role stage (1 in $((Default-Of 'scout' $null).trialEvery) check stages, picked by the model scout)" }
    else {
      $m = Pick-OpenCodeModel $role
      if ($m) { $plan.model = $m; $plan.info += "OpenCode picked $m for the $role" }
      else {
        $p = Pick-Agent $role 'opencode'
        if ($p) { $plan.agent = $p.agent; $plan.model = $p.model; $plan.notes += "no OpenRouter model fits now (budget, quota or listing): $($p.agent) takes the $role stage" }
        if ($p -and $p.lastResort) { $plan.notes += "every plan and the paid OpenRouter budget are out: running on the free model $($p.model) (last resort)" }
      }
    }
    return $plan
  }
  if ($plan.agent -eq 'antigravity') {
    $cur = if ($model -and $model -ne 'default') { Model-Short 'antigravity' $model } else { Model-Short 'antigravity' $script:agyDefaultRaw }
    $out = Quota-Out (Quota-Key 'antigravity' $cur)
    if ($out) {
      $alt = Pick-AgyModel $role
      if ($alt) { $plan.model = $alt; $plan.notes += "Antigravity's $(if ($cur) { $cur } else { 'default model' }) is out of quota until $($out.ToString('HH:mm')): using its $alt model" }
      else {
        $p = Pick-Agent $role 'antigravity'
        if ($p) { $plan.agent = $p.agent; $plan.model = $p.model; $plan.notes += "every Antigravity model for this role is out of quota: $($p.agent) takes the $role stage" }
      }
    }
  } elseif ($plan.agent -in @('claude', 'codex')) {
    if (-not (Agent-Fits $plan.agent $role)) {
      $w = Plan-5h $plan.agent
      $why = if ($plan.agent -eq 'claude' -and $w -and $w.used -ge (Claude-Cap $role)) { "Claude is at $([int]$w.used) % of its 5-hour limit (reserve: $([int](Claude-Cap $role)) % for this role, the rest stays for you)" }
             elseif ($w) { "$($plan.agent) is at $([int]$w.used) % of its 5-hour limit and a $role stage usually takes ~$([int](Predict-Use $plan.agent $role)) %" }
             else { "$($plan.agent) is out of plan quota" }
      $p = Pick-Agent $role $plan.agent
      if ($p) { $plan.notes += "${why}: $($p.agent) takes the $role stage"; $plan.agent = $p.agent; $plan.model = $p.model }
      else { $plan.info += "$why, but no other agent fits either: starting it anyway (the quota watcher waits at most $($script:fbMaxWait) min)" }
    }
  }
  if ($p -and $p.lastResort) { $plan.notes += "every plan and the paid OpenRouter budget are out: running on the free model $($p.model) (last resort)" }
  # Near a plan limit: one effort step lower, only where it costs little (D-027). Never the executor or a once-role
  # (planner); the judge only in fix rounds and not below medium; the tester not below low.
  $levels = @('low', 'medium', 'high', 'xhigh', 'max')
  $isOnce = [bool]($script:teamRoles | Where-Object { $_.role -eq $role -and $_.once })
  $isJudge = ($role -eq $script:judgeRole)
  $le = Role-Has $role 'lowerEffort'
  $leFix = [bool]($le -and $le.fixRoundsOnly)
  $leFloor = if ($le -and $le.floor) { [string]$le.floor } else { 'low' }
  $mayLower = [bool]$le -and (Role-InList $role (Role-Kind $role) @(Fb-Of 'lowerEffortRoles' @('tester', 'reviewer'))) -and -not $isOnce -and
              (-not $leFix -or $script:round -ge 1)
  if ($mayLower -and $plan.agent -in @('claude', 'codex') -and $plan.effort -in $levels) {
    $used = Plan-UsedPercent $plan.agent
    $floor = $leFloor
    $ix = [array]::IndexOf($levels, $plan.effort)
    if ($used -ge [double](Fb-Of 'lowerEffortAtPercent' 85) -and $ix -gt [array]::IndexOf($levels, $floor)) {
      $plan.notes += "$($plan.agent) plan use is at $([int]$used) %: $role effort $($plan.effort) -> $($levels[$ix - 1]) to stretch the quota"
      $plan.effort = $levels[$ix - 1]
    }
  }
  return $plan
}
# Antigravity: switch the running session's model with its /model picker (search, Enter), then put the saved
# default back (the picker saves its choice as the default for every new session). $true when the screen confirms.
function Switch-AgyModel([string]$terminal, [string]$short) {
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $search = $script:agySearch[$short]; if (-not $search) { return $false }
  [void](Invoke-Native $hcExe @('send', $terminal, '/model') 60)   # hc send submits it; no extra Enter (that would pick the current model)
  Start-Sleep -Seconds 3
  [void](Invoke-Native $hcExe (@('keys', $terminal) + @($search.ToCharArray() | ForEach-Object { [string]$_ })) 30)
  Start-Sleep -Seconds 2
  $scr = (Invoke-Native $hcExe @('read', $terminal, '--lines', '12') 30).Out
  if ($scr -notmatch "(?i)Search:\s*$([regex]::Escape($search))") { [void](Invoke-Native $hcExe @('keys', $terminal, 'escape') 30); return $false }
  [void](Invoke-Native $hcExe @('keys', $terminal, 'enter') 30)
  Start-Sleep -Seconds 2
  $scr = (Invoke-Native $hcExe @('read', $terminal, '--lines', '40') 30).Out
  $ok = ($scr -match '(?i)Model set to') -and ((Model-Short 'antigravity' ([regex]::Matches($scr, '(?i)Model set to ([^\r\n]+)') | Select-Object -Last 1).Groups[1].Value) -eq $short)
  if ($script:agyDefaultRaw -and (Test-Path $script:agySettings)) {
    try {
      $raw = Get-Content $script:agySettings -Raw -Encoding UTF8
      $fixed = [regex]::Replace($raw, '("model"\s*:\s*)"[^"]*"', { param($m) $m.Groups[1].Value + (ConvertTo-Json $script:agyDefaultRaw) }, 1)
      if ($fixed -ne $raw) { [IO.File]::WriteAllText($script:agySettings, $fixed, (New-Object System.Text.UTF8Encoding($false))) }
    } catch {}
  }
  return $ok
}
# Minutes until a quota is back, read from the agent's screen ("Resets in 2h20m59s", "try again in 45 min"), else from
# the plan use the relay reads; -1 when unknown.
function Reset-Minutes([string]$agent, [string]$screen) {
  # OpenRouter's daily cap on free models resets at midnight UTC.
  if ($screen -match '(?i)free-models-per-day') { return [int][math]::Ceiling(([datetime]::UtcNow.Date.AddDays(1) - [datetime]::UtcNow).TotalMinutes) }
  $m = [regex]::Matches($screen, '(?i)(?:resets?|try again) in\s*(?:(\d+)\s*h(?:ours?|rs?)?)?\s*(?:(\d+)\s*m(?:in(?:utes?|s)?)?)?\s*(?:(\d+)\s*s(?:ec(?:onds?|s)?)?)?') | Select-Object -Last 1
  if ($m -and ($m.Groups[1].Success -or $m.Groups[2].Success)) {
    return [int]$m.Groups[1].Value * 60 + [int]$m.Groups[2].Value + [int]([int]$m.Groups[3].Value -gt 0)
  }
  # D-042: a clock time ("try again at 9:05 PM", Claude's "resets 9pm"): the next time it is that time.
  $a = [regex]::Matches($screen, '(?i)(?:try again|resets?)\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*([ap])\.?m\b') | Select-Object -Last 1
  if ($a) {
    $h = [int]$a.Groups[1].Value % 12; if ($a.Groups[3].Value -match '(?i)p') { $h += 12 }
    $t = (Get-Date).Date.AddHours($h).AddMinutes([int]('0' + $a.Groups[2].Value))
    if ($t -le (Get-Date)) { $t = $t.AddDays(1) }
    return [int][math]::Ceiling(($t - (Get-Date)).TotalMinutes)
  }
  if ($agent -in @('claude', 'codex')) {
    $script:usage = Get-PlanUsage; $script:usageAt = Get-Date
    $v = $script:usage.$agent
    $r = @($v.fiveHour, $v.week) | Where-Object { $_ -and $_.resets -and $_.used -ge 95 } | ForEach-Object { [datetime]$_.resets } |
         Where-Object { $_ -gt (Get-Date) } | Sort-Object | Select-Object -First 1
    if ($r) { return [int][math]::Ceiling(($r - (Get-Date)).TotalMinutes) }
  }
  return -1
}

# ---------- OpenCode on OpenRouter: live model list, budget, picker (D-028, relay-defaults.json "opencode") ----------
# Before each OpenCode stage the relay picks the first model of the role's chain that OpenRouter lists right now with
# tool calling, that has quota left (usage/quota.json), that the budget allows (paid models stop at budgetStopPercent of
# the key's limit) and, for a project allowed to use free models, its ":free" variant when one is listed. The model
# list is cached for 6 hours (usage/openrouter-models.json); prices are kept once a day (usage/openrouter-prices.jsonl)
# for the model report. The key is read from OPENROUTER_API_KEY and only sent to openrouter.ai.
$script:oc = Default-Of 'opencode' $null
function Oc-Of([string]$k, $d) { if ($script:oc -and $script:oc.PSObject.Properties[$k] -and $null -ne $script:oc.$k) { return $script:oc.$k }; return $d }
function OR-Key { if ($env:OPENROUTER_API_KEY) { return $env:OPENROUTER_API_KEY }; return [Environment]::GetEnvironmentVariable('OPENROUTER_API_KEY', 'User') }
$script:orModels = $null
function Get-ORModels {
  if ($script:orModels -and ((Get-Date) - $script:orModels.read).TotalMinutes -lt 30) { return $script:orModels.list }
  $cache = Join-Path $script:usageDir 'openrouter-models.json'
  $c = Read-Json $cache
  $fresh = $c -and $c.at -and ((Get-Date) - [datetime]$c.at).TotalHours -lt 6
  if (-not $fresh) {
    try {
      $r = Invoke-RestMethod -Uri 'https://openrouter.ai/api/v1/models' -TimeoutSec 60
      $list = @($r.data | ForEach-Object {
        [ordered]@{ id = [string]$_.id; name = [string]$_.name; ctx = [int64]$_.context_length
                    tools = (@($_.supported_parameters) -contains 'tools')
                    inPrice = [math]::Round([double]$_.pricing.prompt * 1e6, 4); outPrice = [math]::Round([double]$_.pricing.completion * 1e6, 4)
                    cachePrice = [math]::Round([double]$_.pricing.input_cache_read * 1e6, 4) } })
      $c = [ordered]@{ at = (Get-Date).ToString('o'); models = $list }
      [IO.File]::WriteAllText($cache, ($c | ConvertTo-Json -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding($false)))
      Save-ORPrices $list
      $c = Read-Json $cache
    } catch { Write-Host "  OpenRouter model list not reachable ($($_.Exception.Message)); using the last one." -ForegroundColor DarkYellow }
  }
  $h = @{}
  if ($c) { foreach ($m in @($c.models)) { $h[[string]$m.id] = $m } }
  $script:orModels = @{ read = Get-Date; list = $h }
  return $h
}
# Once a day: today's prices of the models the relay may pick plus every free tool-calling model (for the report).
function Save-ORPrices($list) {
  $p = Join-Path $script:usageDir 'openrouter-prices.jsonl'
  $day = (Get-Date).ToString('yyyy-MM-dd')
  if ((Test-Path $p) -and ((Get-Item $p).LastWriteTime.ToString('yyyy-MM-dd') -eq $day)) { return }
  $want = @{}
  foreach ($r in @((Oc-Of 'models' $null).PSObject.Properties)) { foreach ($id in @($r.Value)) { $want[[string]$id] = $true; $want["$id`:free"] = $true } }
  $rows = foreach ($m in $list) {
    if ($want.ContainsKey($m.id) -or ($m.id -like '*:free' -and $m.tools)) {
      ([ordered]@{ day = $day; id = $m.id; inPrice = $m.inPrice; outPrice = $m.outPrice; ctx = $m.ctx; tools = $m.tools } | ConvertTo-Json -Compress)
    }
  }
  if ($rows) { [IO.File]::AppendAllText($p, (($rows -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false))) }
}
$script:orKey = $null
# The key's limit and use, or $null. Cached 5 minutes.
function Get-ORKeyInfo {
  if ($script:orKey -and ((Get-Date) - $script:orKey.read).TotalMinutes -lt 5) { return $script:orKey.info }
  $k = OR-Key
  $info = $null
  if ($k) {
    try {
      $d = (Invoke-RestMethod -Uri 'https://openrouter.ai/api/v1/key' -Headers @{ Authorization = "Bearer $k" } -TimeoutSec 30).data
      $info = [ordered]@{ limit = $d.limit; usage = [double]$d.usage; remaining = $d.limit_remaining; reset = [string]$d.limit_reset }
    } catch {}
  }
  $script:orKey = @{ read = Get-Date; info = $info }
  return $info
}
# May this project send its code to free models (whose providers may keep it)? relay-defaults opencode.freeModelProjects.
function Free-Allowed {
  $f = @(Oc-Of 'freeModelProjects' @('all'))
  if ($f -contains 'all') { return $true }
  return ($f | Where-Object { $_ -ieq (Split-Path $Folder -Leaf) }).Count -gt 0
}
# OpenRouter model id for an OpenCode stage of this role, or '' when nothing qualifies. $skip: ids not to use.
# Trials (D-032): 1 in scout.trialEvery tester stages tries the model scout's trial model (usage/model-scout.json),
# only on projects that may use free models and only when that model is free, listed with tool calling and not out.
function Pick-TrialModel([string]$role) {
  if (-not (Role-Has $role 'trials') -or -not (Free-Allowed) -or -not (OR-Key) -or $script:selNoFree -or -not (Role-MayFree $role)) { return '' }
  $every = 5; $sc = Default-Of 'scout' $null; if ($sc -and $sc.trialEvery) { $every = [int]$sc.trialEvery }
  if ($every -le 0) { return '' }
  $cf = Join-Path $script:usageDir 'trial-counter.json'
  $n = 0; try { $n = [int](Read-Json $cf).tester } catch {}
  $n++
  try { [IO.File]::WriteAllText($cf, ((@{ tester = $n }) | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false))) } catch {}
  if ($n % $every -ne 0) { return '' }
  $scout = Read-Json (Join-Path $script:usageDir 'model-scout.json')
  $t = if ($scout) { [string]$scout.roles.tester.trial } else { '' }
  if (-not $t -or $t -notlike '*:free') { return '' }
  $live = Get-ORModels
  if ($live.Count -and (-not $live.ContainsKey($t) -or -not $live[$t].tools)) { return '' }
  if (Quota-Out "opencode/$t") { return '' }
  return $t
}
function Pick-OpenCodeModel([string]$role, [string[]]$skip = @()) {
  if (-not (OR-Key)) { return '' }   # no OpenRouter key: OpenCode can't run any model, so it never gets a stage
  $chains = Oc-Of 'models' $null
  $chain = @(Pick-ByRole $chains $role (Role-Kind $role) $null | Where-Object { $_ })   # @($null) has Count 1 in PS 5.1 (V4)
  $ck = Legacy-KindKey 'check'   # no chain of its own: the check kind's chain (cheap, tool-calling models)
  if ($chain.Count -eq 0 -and $chains -and $chains.PSObject.Properties[$ck]) { $chain = @($chains.$ck) }
  $live = Get-ORModels
  # Paid models only while this period's spend is under the paced share (weekly by default) and under budgetStopPercent.
  $bud = OR-Budget
  $budgetLow = $bud -and -not $bud.paidOk
  $free = (Free-Allowed) -and (Role-MayFree $role)
  foreach ($id in $chain) {
    $id = [string]$id
    $cands = @()
    if ($free -and $id -notlike '*:free' -and $live.ContainsKey("$id`:free")) { $cands += "$id`:free" }
    $cands += $id
    foreach ($c in $cands) {
      if ($c -in $skip) { continue }
      if ($live.Count -and -not $live.ContainsKey($c)) { continue }        # not listed now
      if ($live.Count -and -not $live[$c].tools) { continue }              # a coding agent needs tool calling
      if (Quota-Out "opencode/$c") { continue }
      $isFree = ($c -like '*:free') -or ($live.Count -and $live[$c].outPrice -eq 0 -and $live[$c].inPrice -eq 0)
      if ($isFree -and (-not $free -or $script:selNoFree)) { continue }
      if (-not $isFree -and $budgetLow) { continue }
      # The run's own OpenRouter budget (D-034): a stage expected to cost more than what is left is not started.
      if (-not $isFree -and (OR-BudgetReason $c $role)) { continue }
      return $c
    }
  }
  return ''
}
# Tokens and exact cost of the OpenCode sessions started in this project since a stage began (from opencode export).
function OpenCode-Usage([datetime]$since) {
  $exe = Get-Command opencode -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $exe) { return $null }
  $bin = $exe.Source
  if ($bin -like '*.ps1' -or $bin -like '*.cmd') {
    $cand = Join-Path (Split-Path $bin) 'node_modules\opencode-ai\bin\opencode.exe'
    if (Test-Path $cand) { $bin = $cand } else { return $null }
  }
  $old = [Environment]::CurrentDirectory
  try {
    [Environment]::CurrentDirectory = $Folder
    $r = Invoke-Native $bin @('session', 'list', '--format', 'json', '-n', '20') 60
    # ForEach-Object unrolls the array (Windows PowerShell 5.1's ConvertFrom-Json passes a JSON array on as one object).
    $ses = @(($r.Out.Substring([Math]::Max(0, $r.Out.IndexOf('[')))) | ConvertFrom-Json | ForEach-Object { $_ })
    $tok = 0; $cost = 0.0; $models = @{}
    foreach ($s in $ses) {
      if ([string]$s.directory -ne $Folder) { continue }
      if ([DateTimeOffset]::FromUnixTimeMilliseconds([int64]$s.created).LocalDateTime -lt $since.AddSeconds(-30)) { continue }
      $e = Invoke-Native $bin @('export', [string]$s.id) 120
      $j = $e.Out.Substring([Math]::Max(0, $e.Out.IndexOf('{'))) | ConvertFrom-Json
      foreach ($m in @($j.messages)) {
        $i = $m.info
        if ($i.role -ne 'assistant') { continue }
        $cost += [double]$i.cost; $tok += [int64]$i.tokens.total
        if ($i.modelID) { $models[[string]$i.modelID] = $true }
      }
    }
    return [ordered]@{ tokens = $tok; cost = [math]::Round($cost, 5); models = @($models.Keys) }
  } catch { return $null } finally { [Environment]::CurrentDirectory = $old }
}

# ---------- model selection (D-034, relay-select.ps1) ----------
$script:overrides = [ordered]@{}   # 'relay switch': role -> @{ chain; scope }
$script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
$script:selNoFree = $false         # this stage may not use a free OpenRouter model (escalated tester, judge after a free tester)
function Reset-JobSel {
  $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''
                   explore = $null; refined = $false; startN = [int]$script:n; startHead = ''; fixBase = ''; buildSkip = $null; buildSkipTask = $null }
}
Reset-JobSel
$script:projProfile = $null; $script:projProfileAt = [datetime]::MinValue
# .ai/relay-profile.json, re-read when it changes (you may edit it while a relay runs).
function Get-ProjectProfile {
  $p = Join-Path $Folder '.ai\relay-profile.json'
  if (-not (Test-Path $p)) { $script:projProfile = $null; return $null }
  $t = (Get-Item $p).LastWriteTime
  if ($script:projProfile -and $t -eq $script:projProfileAt) { return $script:projProfile }
  try { $script:projProfile = ([IO.File]::ReadAllText($p)) | ConvertFrom-Json; $script:projProfileAt = $t }
  catch { Write-Host "  .ai/relay-profile.json can't be read ($($_.Exception.Message)); ignored." -ForegroundColor DarkYellow; return $null }
  return $script:projProfile
}
# Agents a project denies (D-037, .ai/relay-profile.json "deny"): { "codex": "except asset tasks" } | { "codex": true }
# | { "codex": { "except": ["assets"] } } | ["codex"]. A denied agent is never chosen, from any level, fallback,
# limit switch or takeover. Returns why ('' = allowed). The kind is the stage's task kind (its Labels line; an older
# task without labels counts as an asset task when its title is about images, icons, logos and the like).
$script:stageTask = $null; $script:stageFinal = $false; $script:stageAgyAllowed = @()
function Agent-Denied([string]$agent) {
  $pp = Get-ProjectProfile
  if (-not $agent -or -not $pp -or -not $pp.PSObject.Properties['deny'] -or $null -eq $pp.deny) { return '' }
  $d = $pp.deny; $rule = $null
  if ($d -is [array] -or $d -is [string]) { if (@($d) -contains $agent) { $rule = $true } }
  elseif ($d.PSObject.Properties[$agent]) { $rule = $d.$agent }
  if ($null -eq $rule -or $rule -eq $false) { return '' }
  $except = @()
  if ($rule -is [string]) {
    if ($rule -match '(?i)except\s+(.+)$') {
      $txt = $Matches[1].ToLower()
      $kinds = Sel-Of 'kinds' $null
      if ($kinds) { foreach ($k in @($kinds.PSObject.Properties.Name | Where-Object { -not $_.StartsWith('_') })) { if ($txt -match "\b$([regex]::Escape($k.TrimEnd('s')))s?\b") { $except += $k } } }
    }
  } elseif ($rule -isnot [bool] -and $rule.PSObject.Properties['except']) { $except = @($rule.except | ForEach-Object { ([string]$_).ToLower() }) }
  if ($except.Count) {
    $ti = $script:stageTask
    $kind = if ($ti -and $ti.labels -and $ti.labels.kind) { [string]$ti.labels.kind } else { '' }
    if (-not $kind -and $ti -and $ti.head -match '(?i)\b(asset|image|icon|logo|illustration|favicon|photo|graphic|banner|og image|mockup)s?\b') { $kind = 'assets' }
    if ($kind -and $kind -in $except) { return '' }
    return "$agent is denied by this project except for $($except -join '/') tasks (.ai/relay-profile.json)"
  }
  return "$agent is denied by this project (.ai/relay-profile.json)"
}
# A budget value: the project's (.ai/relay-profile.json "budget") before relay-defaults.json selection.budget.
function Sel-Budget([string]$k, $d) {
  $pp = Get-ProjectProfile
  if ($pp -and $pp.PSObject.Properties['budget'] -and $pp.budget.PSObject.Properties[$k]) { return $pp.budget.$k }
  $b = Sel-Of 'budget' $null
  if ($b -and $b.PSObject.Properties[$k]) { return $b.$k }
  return $d
}
# The task a stage works on: the queue's; else the one task the goal names; else the newest task file of this run.
# D-042 (B6): never a guess from file times while a queue runs, and with several tasks named, the first one that isn't
# done yet (a planner editing T-050 while T-049 runs must not make T-050 the "current" task).
function Find-RunTask {
  if ($script:currentTask) { return $script:currentTask }
  $run = @(@($script:queueList) | Where-Object { $_ -and $_.state -eq 'running' }) | Select-Object -First 1
  if ($run) { return [string]$run.id }
  $ids = @([regex]::Matches([string]$goalText, '\bT-\d{2,4}\b') | ForEach-Object { $_.Value } | Select-Object -Unique)
  if ($ids.Count -eq 1 -and (Read-TaskInfo $Folder $ids[0])) { return $ids[0] }
  if ($ids.Count -gt 1) {
    foreach ($id in $ids) { $ti = Read-TaskInfo $Folder $id; if ($ti -and [string]$ti.status -notmatch '(?i)^\s*done') { return $id } }
  }
  if (-not $script:relayStart) { return '' }
  $f = Get-ChildItem (Join-Path $Folder '.ai\tasks') -Filter 'T-*.md' -File -ErrorAction SilentlyContinue |
       Where-Object { $_.LastWriteTime -ge $script:relayStart } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($f -and $f.Name -match '^(T-\d+)') { return $Matches[1] }
  return ''
}
# The five levels for this stage, most specific first (stage, task, run, project, global).
function Get-SelLayers($taskInfo) {
  $layers = @()
  $sw = [ordered]@{}; foreach ($k in $script:overrides.Keys) { $sw[$k] = $script:overrides[$k].chain }
  $layers += @{ source = 'stage'; roles = $sw; profile = '' }
  $pp = Get-ProjectProfile; $gs = $script:sel
  if ($taskInfo -and $taskInfo.relayLine) {
    $tl = $null
    try { $tl = Parse-RelayLine $taskInfo.relayLine } catch { Write-Host "  $($taskInfo.id)'s Relay: line: $($_.Exception.Message) (ignored)" -ForegroundColor DarkYellow }
    if ($tl) {
      $layers += @{ source = 'task'; roles = $tl.roles; profile = '' }
      if ($tl.profile) {
        $prof = Find-Profile $tl.profile $pp $gs
        if ($prof) { $layers += @{ source = 'task'; roles = (Convert-Profile $prof); profile = $tl.profile } }
        else { Write-Host "  $($taskInfo.id) asks for profile '$($tl.profile)', which isn't defined (.ai/relay-profile.json or relay-defaults.json)." -ForegroundColor DarkYellow }
      }
    }
  }
  # The task's labels (D-035): kind x risk x size -> role chains across all agents (as the daily tuner ordered them).
  # Still the task's own level, but not "named": step-down and exploration may move these.
  # Only teams with selectionLabels (coding by default): the kinds are code kinds; another team's role keeps its own
  # agent even when its planner wrote a 'Kind:' line (L1, marketing live run 3 Dec).
  if ($taskInfo -and $taskInfo.labels -and $taskInfo.labels.kind -and (Team-SelectionLabels)) {
    $kp = Kind-Profile $taskInfo.labels $gs (Get-Tuning) (@('executor') + @($script:teamRoles | Where-Object { (Role-Kind $_.role) -eq 'build' } | ForEach-Object { $_.role }))
    if ($kp) { $layers += @{ source = 'kind'; roles = (Convert-Profile $kp); profile = "kind=$($taskInfo.labels.kind)" } }
    else { Write-Host "  $($taskInfo.id): unknown kind '$($taskInfo.labels.kind)' (selection.kinds); using the other levels." -ForegroundColor DarkYellow }
  }
  $run = [ordered]@{}
  $bound = @(); foreach ($x in @($first)) { if ($x) { $bound += ,@($x, $script:runStagesBound) } }
  foreach ($x in @($loopStages)) { if ($x) { $bound += ,@($x, $script:runLoopBound) } }
  # In a fix round the fix loop's agents count first; in the first pass the first pass's.
  if ($script:round -ge 1) { $bound = @($bound | Where-Object { $_[0] -in @($loopStages) }) + @($bound | Where-Object { $_[0] -notin @($loopStages) }) }
  foreach ($pair in $bound) {
    $stg = $pair[0]
    if ($run.Contains($stg.Role)) { continue }
    $r = $stg.Role
    # -Stages/-Loop (the Start dialog and agents always pass them) count as a choice only where they differ from the
    # team's agent: repeating the team's default must not override a task line or the project profile.
    $teamAgent = [string]($script:teamRoles | Where-Object { $_.role -eq $r } | Select-Object -First 1).agent
    $chosen = ($pair[1] -and [string]$stg.Agent -ne $teamAgent) -or $script:runAgentRoles[$r]
    $ag = if ($chosen -and $stg.Agent -and $stg.Agent -ne 'none') { [string]$stg.Agent } else { '' }
    $mo = if ($script:runModelBound) { [string]$script:modelByRole[$r] } else { '' }
    # -Effort none = every agent's own default effort, chosen for this run.
    $ef = if ($script:runEffortBound -and $Effort.Trim() -eq 'none') { 'default' } elseif ($script:runEffortBound) { [string]$script:effortByRole[$r] } else { '' }
    if ($ag -or $mo -or $ef) { $run[$r] = @(@{ agent = $ag; model = $mo; effort = $ef; raw = '' }) }
  }
  $layers += @{ source = 'run'; roles = $run; profile = '' }
  if ($RunProfile) {
    $prof = Find-Profile $RunProfile $pp $gs
    if ($prof) { $layers += @{ source = 'run'; roles = (Convert-Profile $prof); profile = $RunProfile } }
    else { Write-Host "  profile '$RunProfile' isn't defined; ignored." -ForegroundColor DarkYellow }
  }
  if ($pp -and $pp.PSObject.Properties['default'] -and $pp.default) {
    $prof = Find-Profile ([string]$pp.default) $pp $gs
    if ($prof) { $layers += @{ source = 'project'; roles = (Convert-Profile $prof); profile = [string]$pp.default } }
  }
  # Global: relay-defaults.json "model"/"effort" (when not chosen for this run), then selection.profile.
  $glob = [ordered]@{}
  foreach ($r in @(@($script:modelByRole.Keys) + @($script:effortByRole.Keys) | Select-Object -Unique)) {
    $mo = if (-not $script:runModelBound) { [string]$script:modelByRole[$r] } else { '' }
    $ef = if (-not $script:runEffortBound -and $Effort.Trim() -notin @('recommended', '')) { [string]$script:effortByRole[$r] } else { '' }
    if ($mo -or $ef) { $glob[$r] = @(@{ agent = ''; model = $mo; effort = $ef; raw = '' }) }
  }
  $rf = Sel-Of 'refiner' $null
  if ($rf -and $rf.use -and -not $glob.Contains('refiner')) { try { $glob['refiner'] = Parse-Chain ([string]$rf.use) } catch {} }
  $layers += @{ source = 'global'; roles = $glob; profile = '' }
  $gp = [string](Sel-Of 'profile' 'team')
  if ($gp -and $gp -ne 'team') {
    $prof = Find-Profile $gp $pp $gs
    if ($prof) { $layers += @{ source = 'global'; roles = (Convert-Profile $prof); profile = $gp } }
  }
  return ,$layers
}
# What the daily tuner learned (D-035): usage/selection-tuning.json, re-read when it changes.
$script:tuning = $null; $script:tuningAt = [datetime]::MinValue
function Get-Tuning {
  $p = Join-Path $script:usageDir 'selection-tuning.json'
  if (-not (Test-Path $p)) { return $null }
  $t = (Get-Item $p).LastWriteTime
  if ($t -ne $script:tuningAt) { try { $script:tuning = ([IO.File]::ReadAllText($p)) | ConvertFrom-Json; $script:tuningAt = $t } catch { $script:tuning = $null } }
  return $script:tuning
}
# How much quota a candidate's plan has left, 0-100 (D-035): equally good candidates ("a~b") start where there is most.
function Pool-Headroom($c) {
  switch ([string]$c.agent) {
    'claude' { $u = Plan-UsedPercent 'claude'; if ($u -lt 0) { return 50 }; return [math]::Max(0, [double](Claude-Cap 'any') - $u) }
    'codex' { $u = Plan-UsedPercent 'codex'; if ($u -lt 0) { return 50 }; return [math]::Max(0, 100 - $u) }
    'antigravity' { $short = Model-Short 'antigravity' $(if ($c.model) { $c.model } else { $script:agyDefaultRaw }); if (Quota-Out (Quota-Key 'antigravity' $short)) { return 0 }; return 50 }
    'opencode' { $b = OR-Budget; if ($b -and -not $b.paidOk) { return 5 }; return 30 }
  }
  return 25
}
$script:installed = $null
function Agent-Installed([string]$a) {
  if (-not $script:installed) {
    $script:installed = @{ claude = [bool]$claude; antigravity = [bool]$agy
                           codex = [bool](Get-Command codex -ErrorAction SilentlyContinue); opencode = [bool](Get-Command opencode -ErrorAction SilentlyContinue) }
  }
  return [bool]$script:installed[$a]
}
$script:statRows = $null
function Stat-Rows {
  if (-not $script:statRows -or ((Get-Date) - $script:statRows.read).TotalMinutes -ge 10) {
    $rows = @()
    $p = Join-Path $script:usageDir 'model-stats.jsonl'
    if (Test-Path $p) { $rows = @([IO.File]::ReadAllLines($p) | Select-Object -Last 800 | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} }) }
    $script:statRows = @{ read = Get-Date; rows = $rows }
  }
  return $script:statRows.rows
}
# Can an OpenCode stage on this paid model fit the run's OpenRouter budget? '' = yes, else why not.
function OR-BudgetReason([string]$id, [string]$role) {
  $cap = [double](Sel-Budget 'runCapUsd' 3.0); $scap = [double](Sel-Budget 'stageCapUsd' 1.5)
  $left = $cap - $script:spend.openrouter
  if ($left -le 0) { return "the run's OpenRouter budget (`$$cap) is spent" }
  $est = Estimate-ORCost $id $role (Stat-Rows) (Get-ORModels) (Sel-Of 'typicalTokens' $null) (Role-Kind $role)
  if ($est -ge 0 -and $est -gt [math]::Min($scap, $left)) { return ("a {0} stage on {1} usually costs ~`${2:N2}, over the {3}" -f $role, $id, $est, $(if ($scap -le $left) { "stage cap (`$$scap)" } else { "run budget left (`$$([math]::Round($left, 2)))" })) }
  return ''
}
# Does this candidate fit right now? '' = yes, else the reason.
function Candidate-Fits($c, [string]$role) {
  $a = [string]$c.agent
  $den = Agent-Denied $a
  if ($den) { return $den }
  if ($a -eq 'here') { if ($HereTerminal) { return '' } else { return 'no -HereTerminal for this relay' } }
  if (-not (Agent-Installed $a)) { return "$a is not installed" }
  if ($a -in @('claude', 'codex')) {
    $np = Model-OnPlan $a $(if ($c.model) { Model-Short $a ([string]$c.model) } else { '' })
    if ($np) { return $np }   # D-042
    if (Agent-Fits $a $role) { return '' }
    $w = Plan-5h $a
    return $(if ($w) { "$a is at $([int]$w.used) % of its 5-hour limit" } else { "$a is out of plan quota" })
  }
  if ($a -eq 'antigravity') {
    $short = Model-Short 'antigravity' $(if ($c.model) { $c.model } else { $script:agyDefaultRaw })
    $np = Model-OnPlan 'antigravity' $short
    if ($np) { return $np }   # D-042
    $out = Quota-Out (Quota-Key 'antigravity' $short)
    if ($out) { return "Antigravity $(if ($short) { $short } else { 'default model' }) is out until $($out.ToString('HH:mm'))" }
    return ''
  }
  if ($a -eq 'opencode') {
    if (-not (OR-Key)) { return 'no OpenRouter key' }
    if (-not $c.model -or $c.model -eq 'default') {
      if (Pick-OpenCodeModel $role) { return '' } else { return 'no OpenRouter model fits now (listing, quota, budget)' }
    }
    $id = if ($script:modelNames['opencode'].Contains($c.model)) { $script:modelNames['opencode'][$c.model] } else { $c.model }
    $live = Get-ORModels
    if ($live.Count -and -not $live.ContainsKey($id)) { return "$id is not listed on OpenRouter now" }
    if ($live.Count -and -not $live[$id].tools) { return "$id has no tool calling" }
    if (Quota-Out "opencode/$id") { return "$id is out of quota" }
    if (Sel-IsFree 'opencode' $id $live) {
      if ($script:selNoFree) { return 'a free model may not be the only check here' }
      if (-not (Role-MayFree $role)) { return "the $role role may not use free models (freeModels)" }
      if (-not (Free-Allowed)) { return 'this project may not use free models' }
      return ''
    }
    $bud = OR-Budget
    if ($bud -and -not $bud.paidOk) { return "the OpenRouter $($bud.pace) budget is used up" }
    return (OR-BudgetReason $id $role)
  }
  return "unknown agent $a"
}
# Models that missed or stalled too often in this project lately ("agent:model" keys): left out of automatic picks.
function Get-Demoted([string]$role) {
  $set = @{}
  $proj = Split-Path $Folder -Leaf; $since = (Get-Date).AddDays(-30)
  $miss = Join-Path $script:usageDir 'tester-misses.jsonl'
  if ((Role-Has $role 'passFail') -and (Test-Path $miss)) {
    $cm = ($role -eq (Legacy-KindKey 'check'))
    $g = @([IO.File]::ReadAllLines($miss) | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} } |
           Where-Object { $_.project -eq $proj -and [datetime]$_.at -ge $since -and (([string]$_.role -eq $role) -or (-not $_.role -and $cm)) } |
           Group-Object { "$($_.agent):$($_.model)" })
    foreach ($x in $g) { if ($x.Count -ge 2) { $set[$x.Name] = "missed a failing criterion $($x.Count) times in 30 days" } }
  }
  $st = @(Stat-Rows | Where-Object { $_.project -eq $proj -and $_.role -eq $role -and $_.at -and [datetime]$_.at -ge $since } | Group-Object { "$($_.agent):$($_.model)" })
  foreach ($x in $st) {
    $bad = @($x.Group | Where-Object { $_.state -eq 'skipped' -or $_.stalled }).Count
    if ($bad -ge 2) { $set[$x.Name] = "stalled or was skipped $bad times in 30 days" }
  }
  return $set
}
# Agent, model and effort for this stage, and why (D-034). Returns @{ agent; model; effort; source; info; recheck; task }.
function Select-StageModel($st) {
  $role = $st.Role
  $tid = Find-RunTask
  $ti = Read-TaskInfo $Folder $tid
  $script:stageTask = $ti   # for the project's deny rules (D-037)
  $layers = Get-SelLayers $ti
  $teamRole = $script:teamRoles | Where-Object { $_.role -eq $role } | Select-Object -First 1
  $baseEff = if ($teamRole -and $teamRole.effort -ne 'default') { [string]$teamRole.effort } else { '' }
  $res = Resolve-Role $role $layers @{ agent = [string]$st.Agent; effort = $baseEff } (Sel-Of 'agentModels' $null) (Role-Keys $role (Role-Kind $role))
  $cands = @($res.candidates); $info = @($res.notes)
  # D-039: an agent the project denies is never part of a chain (2026-11-28: T-042's refiner chain still showed
  # codex:sol from the kind matrix). Left out here, so it is neither shown nor used.
  $den = @($cands | Where-Object { Agent-Denied $_.agent })
  if ($den.Count) {
    foreach ($c in $den) { $info += "left out $(Format-Cand $c): $(Agent-Denied $c.agent)" }
    $cands = @($cands | Where-Object { -not (Agent-Denied $_.agent) })
  }
  $isJudge = ($role -eq $script:judgeRole)
  $isOnce = [bool]($teamRole -and $teamRole.once)
  $script:selNoFree = $false
  # A free tester never is the only check: the judge after it may not be free (and doesn't step down), and a tester
  # that passed what the judge then failed is escalated for the rest of this task.
  if ($isJudge -and $script:job.roundTesterFree) { $script:selNoFree = $true }
  if ((Role-Has $role 'escalateOnMiss') -and $script:job.testerEscalate) {
    $script:selNoFree = $true
    $keep = @($cands | Where-Object { -not (Sel-IsFree $_.agent $_.model (Get-ORModels)) -and ("$($_.agent):$($_.model)" -notin $script:job.missedModels) })
    if (-not $keep.Count) {
      $esc = Sel-Of 'escalate' $null
      $spec = [string](Pick-ByRole $esc $role (Role-Kind $role) 'claude:sonnet@high')
      # (Parse-Chain returns its list as one object: iterate it with foreach, not a pipeline.)
      $keep = @(); foreach ($x in (Parse-Chain $spec)) { $keep += ,@{ agent = $x.agent; model = $x.model; effort = $x.effort; agentFrom = 'escalate'; modelFrom = 'escalate'; effortFrom = 'escalate'; explicitModel = $true } }
    }
    $info += "escalated: this task's check role passed work the $($script:judgeRole) then failed, so a stronger check role checks now"
    $cands = $keep
  }
  # Simple re-check: a fix round whose code change is small. Testers (and the judge) may step one model down.
  $recheck = $false
  $sd = Sel-Of 'stepDown' $null
  if ($sd -and $script:round -ge 1 -and [bool](Role-Has $role 'stepDown') -and -not $isOnce -and (Role-InList $role (Role-Kind $role) @($sd.roles)) -and
      -not ((Role-Has $role 'escalateOnMiss') -and $script:job.testerEscalate) -and -not ($isJudge -and $script:job.roundTesterFree)) {
    $chg = Changed-Lines $Folder $script:job.roundBase $script:gitExe
    if ($chg -ge 0 -and $chg -le [int]$sd.maxChangedLines) {
      $rc = $null
      foreach ($L in $layers) {
        foreach ($k in @(Role-Keys $role (Role-Kind $role))) { if ($L.roles.Contains("$k.recheck")) { $rc = $L; break } }
        if ($rc) { break }
      }
      if ($rc) {
        $rkeys = @(Role-Keys $role (Role-Kind $role) | ForEach-Object { "$_.recheck" })
        $r2 = Resolve-Role "$role.recheck" $layers @{ agent = [string]$st.Agent; effort = $baseEff } (Sel-Of 'agentModels' $null) $rkeys
        $cands = @($r2.candidates); $recheck = $true
        $info += "re-check after a small fix ($chg changed lines): $(($cands | ForEach-Object { Format-Cand $_ }) -join ' | ') from the $($rc.source) level"
      } else {
        foreach ($c in $cands) {
          if ($c.explicitModel -or -not $c.model) { continue }
          $floor = ''; $fl = Pick-ByRole $sd.floor $role (Role-Kind $role) $null
          if ($fl -and $fl.PSObject.Properties[$c.agent]) { $floor = [string]$fl.($c.agent) }
          $dn = Step-Down $c.agent $c.model $sd.ladders $floor
          if ($dn) { $info += "re-check after a small fix ($chg changed lines): $($c.agent) $($c.model) -> $dn"; $c.model = $dn; $c.modelFrom = 'step-down'; $recheck = $true }
        }
      }
    }
  }
  # Exploration (D-035): 1 in N low-risk tasks tries one model cheaper for the executor and tester, on plan agents only,
  # so the tuner learns where a cheaper model is enough. Never models named at the stage/task/run level.
  $explored = $false
  $lab = if ($ti) { Team-Labels $ti.labels } else { $null }
  $ex = Sel-Of 'explore' $null
  if ($ex -and $script:round -eq 0 -and (Role-Has $role 'explore') -and (Role-InList $role (Role-Kind $role) @($ex.roles)) -and $role -ne $script:judgeRole -and -not $recheck -and $lab -and $lab.risk -eq 'low' -and $lab.size -ne 'L') {
    if ($null -eq $script:job.explore) {
      $script:job.explore = $false
      $every = [int]$ex.every
      if ($every -gt 0) {
        $cf = Join-Path $script:usageDir 'explore-counter.json'
        $n = 0; try { $n = [int](Read-Json $cf).lowRisk } catch {}
        $n++
        try { [IO.File]::WriteAllText($cf, ((@{ lowRisk = $n }) | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false))) } catch {}
        $script:job.explore = ($n % $every -eq 0)
        if ($script:job.explore) { $info += "exploring: this low-risk task (1 in $every) tries one model cheaper for $(@($script:teamRoles | Where-Object { (Role-Has $_.role 'explore') -and (Role-InList $_.role (Role-Kind $_.role) @($ex.roles)) } | ForEach-Object { $_.role }) -join ' and '), so the tuner can learn" }
      }
    }
    if ($script:job.explore) {
      foreach ($c in $cands) {
        if ($c.explicitModel -or -not $c.model -or $c.agent -notin @('claude', 'codex')) { continue }
        $floor = ''; $exf = Pick-ByRole $ex.floor $role (Role-Kind $role) $null; if ($exf -and $exf.PSObject.Properties[$c.agent]) { $floor = [string]$exf.($c.agent) }
        $dn = Step-Down $c.agent $c.model $sd.ladders $floor
        if ($dn) { $info += "exploring: $($c.agent) $($c.model) -> $dn"; $c.model = $dn; $c.modelFrom = 'explore'; $explored = $true }
      }
    }
  }
  # The project planner thinks harder on big or risky projects (D-035; .ai/relay-profile.json complexity/risk).
  if ($isOnce) {
    $pp = Get-ProjectProfile; $pl = Sel-Of 'planner' $null
    if ($pp -and $pl -and $pl.bigEffort -and ([string]$pp.complexity -eq 'L' -or [string]$pp.risk -eq 'high')) {
      foreach ($c in $cands) { if ($c.effortFrom -notin @('stage', 'task', 'run')) { $c.effort = [string]$pl.bigEffort; $c.effortFrom = 'project size' } }
    }
  }
  if ($script:selNoFree -or -not (Role-MayFree $role)) { $cands = @($cands | Where-Object { -not (Sel-IsFree $_.agent $_.model (Get-ORModels)) }) }
  if (-not $cands.Count) { $cands = @(@{ agent = [string]$st.Agent; model = ''; effort = $baseEff; agentFrom = 'team'; modelFrom = ''; effortFrom = 'team'; explicitModel = $false }) }
  # Equally good candidates (a~b) start where the plan has the most quota left (D-035).
  $cands = Sort-ByHeadroom $cands { param($c) Pool-Headroom $c }
  # Learned: leave out models that kept missing or stalling here (only automatic picks, and only if another remains).
  $dem = Get-Demoted $role
  if ($dem.Count) {
    $ok = @($cands | Where-Object { $_.explicitModel -or $_.agentFrom -in @('stage', 'task', 'run') -or -not $dem.ContainsKey("$($_.agent):$($_.model)") })
    if ($ok.Count -and $ok.Count -lt $cands.Count) {
      foreach ($c in $cands) { if ($c -notin $ok) { $info += "left out $(Format-Cand $c): $($dem["$($c.agent):$($c.model)"])" } }
      $cands = $ok
    }
  }
  # A final chain ("!") allows no fallback beyond itself (D-037); Antigravity's in-session switches stay within it too.
  $script:stageFinal = [bool]@($cands | Where-Object { $_.final }).Count
  $script:stageAgyAllowed = @($cands | Where-Object { $_.agent -eq 'antigravity' -and $_.model } | ForEach-Object { Model-Short 'antigravity' ([string]$_.model) } | Where-Object { $_ })
  $pick = $null; $why = @()
  foreach ($c in $cands) {
    $r = Candidate-Fits $c $role
    if (-not $r) { $pick = $c; break }
    $info += "skipped $(Format-Cand $c): $r"; $why += "$(Format-Cand $c): $r"
  }
  $fits = [bool]$pick
  if (-not $pick) { $pick = $cands[0] }
  try {
    $mid = @(Model-Args $pick.agent $pick.model)
    if ($mid.Count -and ([string]$mid[-1]).ToLower() -in $script:dominated) { $info += "$($mid[-1]) is outclassed on price or quality by a listed model (selection.dominated)" }
  } catch {}
  $profs = @($layers | Where-Object { $_.profile } | ForEach-Object { "$($_.source):$($_.profile)" })
  $src = "agent from $($pick.agentFrom), model from $(if ($pick.modelFrom) { $pick.modelFrom } else { 'the agent default' }), effort from $(if ($pick.effortFrom) { $pick.effortFrom } else { 'the agent default' })"
  return @{ agent = [string]$pick.agent; model = [string]$pick.model; effort = [string]$pick.effort; source = $src
            sourceShort = "$($pick.agentFrom)/$(if ($pick.modelFrom) { $pick.modelFrom } else { 'default' })"
            info = $info; recheck = $recheck; task = $tid; profiles = $profs; explore = $explored
            fits = $fits; whyNot = $why; final = $script:stageFinal
            chainAgents = @($cands | ForEach-Object { [string]$_.agent } | Select-Object -Unique)
            labels = $(if ($lab) { $lab } else { @{ kind = ''; size = ''; risk = '' } })
            chain = (($cands | ForEach-Object { Format-Cand $_ }) -join ' | ') }
}

# ---------- performance record: one line per finished stage, every agent (usage/model-stats.jsonl) ----------
# tools/model-report.ps1 turns it into the model report (pass rates, minutes, cost, quota trouble, prices).
function Write-StageStats($entry) {
  try {
    $row = [ordered]@{ at = (Get-Date).ToString('o'); project = (Split-Path $Folder -Leaf); relay = $script:relayStart.ToString('o')
      task = [string]$entry.task; round = [int]$entry.round; n = [int]$entry.n; role = $entry.role; roleKind = [string](Role-Kind $entry.role); agent = $entry.agent
      model = [string]$entry.model; effort = [string]$entry.effort; minutes = $entry.minutes; state = $entry.state
      verdict = [string]$entry.verdict; judge = ($entry.role -eq $script:judgeRole); switches = @($entry.switches).Count
      tokens = $(if ($entry.usage -and $entry.usage.tokens) { [int64]$entry.usage.tokens } else { $null })
      cost = $(if ($entry.usage -and $null -ne $entry.usage.cost) { [double]$entry.usage.cost } else { $null })
      planBefore = $entry.planBefore; planAfter = $entry.planAfter
      logLines = $entry.logLines; logFilled = [bool]$entry.logFilled; sigOk = [bool]$entry.sigOk; commits = $entry.commits
      compliant = ($entry.state -eq 'done' -and $entry.logLines -gt 0 -and [bool]$entry.sigOk -and $entry.commits -gt 0)
      trial = [bool]$entry.trial
      source = [string]$entry.source; recheck = [bool]$entry.recheck; testResult = [string]$entry.testResult
      stalled = [bool]$entry.stalled; free = [bool]$entry.free
      kind = [string]$entry.kind; size = [string]$entry.size; risk = [string]$entry.risk; projectType = [string]$entry.projectType
      reason = [string]$entry.reason; outsideChain = [bool]$entry.outsideChain
      explore = [bool]$entry.explore; pool =(Quota-Key ([string]$entry.agent) (Model-Short ([string]$entry.agent) ([string]$entry.model)))
      overnight = [bool]$Overnight }
    [IO.File]::AppendAllText((Join-Path $script:usageDir 'model-stats.jsonl'), (($row | ConvertTo-Json -Compress) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
  } catch {}
}

# Live status for Herdr panels: .ai/relay/status.json (never committed; .ai/relay is git-ignored)
$script:history = New-Object System.Collections.ArrayList
$script:queueList = New-Object System.Collections.ArrayList
$script:currentTask = ''
$script:usage = $null; $script:usageAt = [datetime]::MinValue
function Write-Status([string]$state, $st = $null, [string]$label = '', [string]$terminal = '', [string]$waiting = '') {
  try {
    if (((Get-Date) - $script:usageAt).TotalSeconds -ge 60) {
      $script:usage = Get-PlanUsage; $script:usageAt = Get-Date
      [IO.File]::WriteAllText((Join-Path $script:usageDir 'plan.json'), ($script:usage | ConvertTo-Json -Compress -Depth 5),
        (New-Object System.Text.UTF8Encoding($false)))
      foreach ($h in $script:history) { if ($h.state -eq 'running' -or -not $h.usage) { $h.usage = Stage-Usage $h } }
      try {
        $script:outlook = Get-Outlook
        [IO.File]::WriteAllText((Join-Path $script:usageDir 'outlook.json'), ($script:outlook | ConvertTo-Json -Compress -Depth 5),
          (New-Object System.Text.UTF8Encoding($false)))
      } catch {}
    }
    $o = [ordered]@{
      state    = $state                     # running | waiting | paused | finished | stopped
      waiting  = $waiting                   # the question the relay is asking you, if any
      error    = $(if ($script:fatal) { [string]$script:fatal } else { '' })   # why it stopped, if an error ended it
      stage    = $script:n
      role     = $(if ($st) { $st.Role } else { '' })
      # D-042 (B7): the agent really running the stage (a refiner is started as 'claude' but may run on any agent).
      agent    = $(if ($st) { $re = @($script:history | Where-Object { $_.state -eq 'running' -and $_.role -eq $st.Role }) | Select-Object -Last 1
                              if ($re -and $re.agent) { [string]$re.agent } else { [string]$st.Agent } } else { '' })
      label    = $label
      terminal = $terminal
      round    = $script:round
      maxRounds = $MaxRounds
      verdict  = $(if ($script:verdict) { $script:verdict } else { '' })
      goal     = $goalText
      started  = $(if ($script:stageStart) { $script:stageStart.ToString('o') } else { '' })
      updated  = (Get-Date).ToString('o')
      relayStarted = $script:relayStart.ToString('o')
      relayTerminal = [string]$env:HC_TERMINAL_ID   # this relay's own Herdr tab: where its questions are answered
      pid      = $PID                       # D-037: tools/usage-refresh.ps1 marks the relay 'lost' once this process is gone
      overnight = [bool]$script:Overnight
      permissionsSkipped = [bool]$script:skipPerms   # agents started without permission checks (overnight, or D-036)
      # Pause/Stop act between stages; until then the panel shows "pausing/stopping after this stage".
      pauseRequested = [bool](Test-Path $pauseFile); stopRequested = [bool](Test-Path $stopFile)
      until    = $(if (-not $script:Overnight) { '' } elseif ($script:untilAt -ne [datetime]::MaxValue) { $script:untilAt.ToString('o') } else { 'done' })
      maxCycles = [int]$script:MaxCycles    # overnight cycle limit; 0 = none
      queueMode = [bool]($script:Queue -or ([string]$script:Tasks).Trim())
      cycle    = [int]$script:cycle
      nightBranch = [string]$script:nightBranch
      firstPass = @($first).Count           # stages in the first pass
      loopSize  = @($loopStages).Count      # stages per fix round
      plannedMax = @($first).Count + @($loopStages).Count * $MaxRounds
      timeoutMin = $TimeoutMin
      # $script: on purpose: PowerShell scoping is dynamic, so a bare $Stages/$Loop here would read Run-Pass's
      # $stages / Run-Job's $loop (lists of stage objects) when Write-Status is called from inside them.
      config   = [ordered]@{ team = $script:Team; judge = $script:judgeRole; stages = [string]$script:Stages; loop = [string]$script:Loop
                             kinds = (Team-Kinds)
                             effort = [string]$script:Effort; model = [string]$script:Model; askEachRound = [bool]$script:AskEachRound
                             profile = [string]$script:RunProfile; globalProfile = [string](Sel-Of 'profile' 'team')
                             projectProfile = $(if ($script:projProfile -and $script:projProfile.PSObject.Properties['default']) { [string]$script:projProfile.default } else { '' })
                             here = $(if ($HereTerminal) { "$HereAgent ($HereTerminal)" } else { '' }) }
      stages   = @($script:history)
      queue    = @($script:queueList)       # queue mode: one entry per task (id, title, agents, state, verdict)
      currentTask = $script:currentTask
      usage    = $script:usage
      outlook  = $script:outlook            # quota planner (D-029): states, safe-until, Antigravity outages, OpenRouter budget
      # D-034: what this run spent so far (finished stages; Claude's figure is the API-equivalent from its status line,
      # OpenRouter's is real money) and the switches waiting for the next stage ('relay switch').
      spend    = [ordered]@{ usd = [math]::Round($script:spend.all, 4); openrouterUsd = [math]::Round($script:spend.openrouter, 4)
                             tokens = $script:spend.tokens; openrouterCapUsd = [double](Sel-Budget 'runCapUsd' 3.0) }
      switches = @($script:overrides.Keys | ForEach-Object { [ordered]@{ role = $_; use = (($script:overrides[$_].chain | ForEach-Object { Format-Cand $_ }) -join ' | '); scope = $script:overrides[$_].scope } })
    }
    $json = $o | ConvertTo-Json -Compress -Depth 6
    [IO.File]::WriteAllText((Join-Path $relayDir 'status.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
  } catch {}
}

# ---------- overnight helpers (start-up and "Make overnight" share them) ----------
function Set-NightAgents {
  if (-not $script:skipPerms) { return }
  if ($script:agents['claude'] -notcontains '--dangerously-skip-permissions') { $script:agents['claude'] = $script:agents['claude'] + @('--dangerously-skip-permissions') }
  $script:agents['codex'] = @('codex', '--no-daemon', '--dangerously-bypass-approvals-and-sandbox')
  if ($script:agents['antigravity'] -notcontains '--dangerously-skip-permissions') { $script:agents['antigravity'] = $script:agents['antigravity'] + @('--dangerously-skip-permissions') }
  if ($script:agents['opencode'] -notcontains '--auto') { $script:agents['opencode'] = $script:agents['opencode'] + @('--auto') }
}
function Keep-Awake {
  # ES_CONTINUOUS | ES_SYSTEM_REQUIRED: Windows doesn't sleep while this process runs; ends with the process.
  try {
    if (-not ('RelayNight.Power' -as [type])) {
      Add-Type -Namespace RelayNight -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);' -ErrorAction Stop
    }
    [void][RelayNight.Power]::SetThreadExecutionState([uint32]2147483649)
  } catch { Write-Host "  couldn't keep the PC awake: $($_.Exception.Message)" -ForegroundColor Yellow }
}
# "Make overnight" on a running relay: from the next step on, everything an overnight run does. The click was the
# user's yes, so no pre-flight question; the agent already running keeps its own permission mode.
function Convert-ToOvernight {
  if (-not (Test-Path $overnightFile)) { return }
  # The file may carry the limits chosen in the panel box / 'relay overnight -Until .. -MaxCycles ..' as JSON.
  $req = $null
  try { $req = (Get-Content $overnightFile -Raw) | ConvertFrom-Json } catch {}
  Remove-Item $overnightFile -Force -ErrorAction SilentlyContinue
  if ($req -and $req.PSObject.Properties['until'] -and "$($req.until)") { $script:Until = [string]$req.until }
  if ($req -and $req.PSObject.Properties['maxCycles'] -and $null -ne $req.maxCycles) { $script:MaxCycles = [int]$req.maxCycles }
  if ($Overnight) {
    # Already overnight: just new limits (e.g. extend 07:00 to 10:00, or 'done').
    Set-NightLimits
    Write-Host "`n== Overnight limits updated == now $(Night-LimitText)." -ForegroundColor Yellow
    Write-Status 'running'
    return
  }
  $script:Overnight = $true
  Apply-Overnight
  Set-NightAgents
  $script:nightStart = Get-Date
  $script:nightBase = (Git-Out @('rev-parse', '--short', 'HEAD')).Trim()
  $script:nightBranch = 'relay/overnight-' + (Get-Date).ToString('yyyyMMdd-HHmm')
  $script:pendingBranch = [bool]$script:nightBase          # switch at the next stage start, not under a working agent
  if (-not $script:nightBase) { $script:nightBranch = ''; Write-Host '  (not a git repository: no overnight branch)' -ForegroundColor Yellow }
  if (-not (Codex-Trusts $Folder)) {
    Add-Content -Path (Join-Path $HOME '.codex\config.toml') -Value "`n[projects.'$($Folder.TrimEnd('\'))']`ntrust_level = `"trusted`"" -Encoding UTF8
    Write-Host '  marked this folder trusted in Codex, so Codex stages don''t stop at its trust question.' -ForegroundColor DarkGray
  }
  Keep-Awake
  Write-Host ("`n== Switched to OVERNIGHT mode == no more questions; next stages skip all permissions; " +
    "$(if ($script:nightBranch) { "new branch $($script:nightBranch) from the next stage; " })keeps going $(Night-LimitText).") -ForegroundColor Yellow
  Write-Status 'running'
}

# A question the relay asks in its tab, that "Make overnight" can also answer: it reads keys itself (no blocking
# Read-Host) so it can notice the OVERNIGHT switch meanwhile and then take $nightAnswer.
function Read-Choice([string]$prompt, [string]$nightAnswer) {
  if ($Overnight) { Write-Host "$prompt (overnight: $nightAnswer)"; return $nightAnswer }
  try { [void][Console]::KeyAvailable } catch { return (Read-Host $prompt) }   # no console keys here: plain Read-Host
  Write-Host -NoNewline "${prompt}: "
  $buf = New-Object System.Text.StringBuilder
  while ($true) {
    if (Test-Path $overnightFile) { Write-Host ''; Convert-ToOvernight; Write-Host "  (answered '$nightAnswer' for you: overnight)"; return $nightAnswer }
    while ([Console]::KeyAvailable) {
      $k = [Console]::ReadKey($true)
      if ($k.Key -eq 'Enter') { Write-Host ''; return $buf.ToString() }
      if ($k.Key -eq 'Backspace') { if ($buf.Length) { [void]$buf.Remove($buf.Length - 1, 1); Write-Host -NoNewline "`b `b" }; continue }
      if ($k.KeyChar -and [int]$k.KeyChar -ge 32) { [void]$buf.Append($k.KeyChar); Write-Host -NoNewline $k.KeyChar }
    }
    Start-Sleep -Milliseconds 250
  }
}

# 'relay switch' (D-034): .ai/relay/SWITCH.json changes agent/model/effort for the next stage of a role (scope next)
# or for the rest of the run (scope run). Read before every stage; the running stage is never touched.
function Read-Switches {
  if (-not (Test-Path $switchFile)) { return }
  $sw = Read-SwitchFile $switchFile
  Remove-Item $switchFile -Force -ErrorAction SilentlyContinue
  if (-not $sw) { return }
  if ($sw.error) { Write-Host "  switch ignored: $($sw.error)" -ForegroundColor DarkYellow; return }
  if ($sw.clear) { $script:overrides.Clear(); Write-Host "`n== Switches cleared ==" -ForegroundColor Yellow; return }
  foreach ($k in $sw.roles.Keys) {
    $script:overrides[$k] = @{ chain = $sw.roles[$k]; scope = $sw.scope }
    Write-Host "`n== Switch == $k -> $(($sw.roles[$k] | ForEach-Object { Format-Cand $_ }) -join ' | ') ($(if ($sw.scope -eq 'run') { 'rest of the run' } else { 'next stage' }))" -ForegroundColor Yellow
  }
}
function Check-Controls {
  Convert-ToOvernight
  Read-Switches
  if (Test-Path $stopFile) {
    Write-Status 'stopped'; Write-Host "`nSTOP file found - relay stopped. Agents keep running in their tabs." -ForegroundColor Red
    Close-RunTabs
    if (Get-Command Write-NightReport -ErrorAction SilentlyContinue) { Write-NightReport 'stopped by you' }
    Show-Summary; exit 2
  }
  if (Test-Path $pauseFile) {
    Write-Status 'paused'
    Write-Host "  PAUSED - delete $pauseFile to continue (or create STOP to end)." -ForegroundColor Magenta
    # Keep the heartbeat while paused, or the panel shows a paused relay as "not responding" after a minute.
    while ((Test-Path $pauseFile) -and -not (Test-Path $stopFile)) { Start-Sleep -Seconds 5; Write-Status 'paused' }
    if (Test-Path $stopFile) { Check-Controls }
    Write-Host '  resumed.' -ForegroundColor Magenta
    Write-Status 'running'
  }
}

# ---------- cleanup: no stage may leave servers or test runs behind ----------
# 2026-11-22: a Codex tester left a test server holding port 8787; the next executor's e2e tests reused the dead
# server and hung for two hours. So after every finished stage the relay stops what that stage left running:
#  - under the stage's terminal (below the agent): anything holding a TCP port, or a runtime/shell running a
#    dev/test/server command;
#  - orphans (parent already exited) that hold a port, started during the stage and mention the project folder.
# Never touched: the agent itself, its MCP servers and helpers (command line names mcp / modelcontextprotocol,
# or the program lives in the agent's own install folder), and anything outside the stage's tree and project.
$script:cleanupRuntimes = '^(node|deno|bun|python|python3|py|pythonw|php|ruby|java|javaw|dotnet|go|cargo|workerd|esbuild|chrome|msedge|firefox|cmd|powershell|pwsh|bash|sh)\.exe$'
$script:cleanupWords = '(?i)\b(dev|serve|server|start|preview|watch|test|tests|e2e|playwright|vitest|jest|mocha|pytest|wrangler|vite|next|nuxt|astro|webpack|uvicorn|gunicorn|flask|manage\.py|http\.server|live-server|nodemon)\b'
$script:cleanupKeep = '(?i)mcp|modelcontextprotocol|\\\.local\\bin\\claude|\\OpenAI\\Codex\\|\\\.gemini\\|\\WindowsApps\\'
function Stop-StageLeftovers([string]$terminal, [datetime]$since) {
  $stopped = @()
  try {
    $procs = @{}; Get-CimInstance Win32_Process | ForEach-Object { $procs[[int]$_.ProcessId] = $_ }
    $ports = @{}
    Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | ForEach-Object {
      $o = [int]$_.OwningProcess; if ($o -gt 4) { if (-not $ports[$o]) { $ports[$o] = @() }; $ports[$o] += $_.LocalPort } }
    $kids = @{}; foreach ($p in $procs.Values) { $pp = [int]$p.ParentProcessId; if (-not $kids[$pp]) { $kids[$pp] = @() }; $kids[$pp] += [int]$p.ProcessId }
    $subtree = { param($id) $all = @(); $q = @($id); while ($q) { $x = $q[0]; $q = @($q | Select-Object -Skip 1); foreach ($c in @($kids[$x])) { if ($c) { $all += $c; $q += $c } } }; $all }
    $keep = { param($p) ("$($p.CommandLine) $($p.ExecutablePath)" -match $script:cleanupKeep) -or ($p.Name -match '^(claude|codex|agy|antigravity[^\\]*|herdr[^\\]*|hc)\.exe$') }
    $targets = @{}   # plain hashtable: an [ordered] one reads $targets[<int>] as a position, not a key
    # 1. Below the stage's agent, inside its terminal.
    $root = $null; $agentPid = $null
    if ($terminal) {
      $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
      $g = Invoke-Native $hcExe @('get', $terminal, '--json') 30
      if ($g.Code -eq 0) { try { $gj = $g.Out | ConvertFrom-Json; $root = [int]$gj.pid; $agentPid = [int]$gj.foreground.pid } catch {} }
    }
    if ($root -and $procs[$root]) {
      $top = if ($agentPid -and $procs[$agentPid]) { $agentPid } else { $root }
      foreach ($id in (& $subtree $top)) {
        $p = $procs[$id]; if (-not $p -or (& $keep $p)) { continue }
        if (@(& $subtree $id | ForEach-Object { $procs[$_] } | Where-Object { $_ -and (& $keep $_) }).Count) { continue }   # holds an MCP/helper
        $listens = [bool]$ports[$id] -or [bool](@(& $subtree $id | Where-Object { $ports[$_] }).Count)
        if ($listens -or (($p.Name -match $script:cleanupRuntimes) -and ("$($p.CommandLine)" -match $script:cleanupWords))) { $targets[$id] = $p }
      }
    }
    # 2. Orphaned servers from this stage in this project.
    $folderRx = [regex]::Escape($Folder.TrimEnd('\'))
    foreach ($id in $ports.Keys) {
      $p = $procs[$id]; if (-not $p -or $targets.Contains($id) -or (& $keep $p)) { continue }
      if ($procs[[int]$p.ParentProcessId]) { continue }                                     # parent alive: not an orphan
      if ($p.CreationDate -and $p.CreationDate -lt $since) { continue }                      # older than the stage
      if ("$($p.CommandLine) $($p.ExecutablePath)" -notmatch $folderRx) { continue }        # not this project's
      $targets[$id] = $p
    }
    # Stop only the top-most targets (taskkill /t takes their children with them).
    foreach ($id in @($targets.Keys)) {
      $up = $procs[[int]$targets[$id].ParentProcessId]; $covered = $false
      while ($up) { if ($targets.Contains([int]$up.ProcessId)) { $covered = $true; break }; $up = $procs[[int]$up.ParentProcessId] }
      if ($covered) { continue }
      $p = $targets[$id]
      $portList = @(& $subtree $id | ForEach-Object { $ports[$_] }) + @($ports[$id]) | Where-Object { $_ } | Select-Object -Unique
      $what = "$($p.Name) $id" + $(if ($portList) { " (port $($portList -join ','))" } else { '' })
      $r = Invoke-Native 'taskkill.exe' @('/pid', "$id", '/t', '/f') 30
      if ($r.Code -eq 0) { $stopped += $what } else { $stopped += "$what (could not stop: $($r.Err.Trim()))" }
    }
  } catch { $stopped += "cleanup error: $($_.Exception.Message)" }
  if ($stopped) { Write-Host "  cleaned up what the stage left running: $($stopped -join '; ')" -ForegroundColor DarkYellow }
  return ,$stopped
}

# ---------- overnight watchdog ----------
# Every minute it reads the stage agent's screen. Plan limit text ("usage limit", "rate limit", ...): wait (up to the
# reset time Claude/Codex reported, checking every 30 min) and then tell the agent to carry on. No change on screen for
# stallMinutes: interrupt the agent and tell it to finish; the second time, give up on the stage.
function Reset-Watch {
  $script:watch = @{ last = ''; changed = Get-Date; checked = [datetime]::MinValue; nudges = 0; limit = $false; limitNudge = [datetime]::MinValue
                     qchecked = [datetime]::MinValue; seen = @{}; handled = $false; qlast = ''; limitSince = $null; asked = $false
                     tick = Get-Date; limitUntil = $null; resetText = ''; handoverAfter = $null; lastWhy = '' }
}
function Send-Agent([string]$terminal, [string]$text) {
  $script:sentTo[$terminal] = $(if ($script:sentTo.ContainsKey($terminal)) { [int]$script:sentTo[$terminal] } else { 1 }) + 1
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  [void](Invoke-Native $hcExe @('send', $terminal, $text, '--force') 120)
  Start-Sleep -Milliseconds 1500
  [void](Invoke-Native $hcExe @('keys', $terminal, 'enter') 30)   # Codex takes a pasted Enter as a newline
}
# Stop the agent of a stage the relay gives up on or hands to someone else, and make sure it really stopped (D-038).
# One interrupt is not enough: Antigravity keeps its commands running as background tasks ("1 task(s)"), and on
# 2026-11-27 an "interrupted" executor went on building and editing for an hour while the next tester worked on the
# same task. So: interrupt, check; interrupt again, check; still working -> end the agent's process tree (the agent and
# whatever it started: builds, tests, servers). The tab stays open with its history. Never your own session ('here').
# Returns what was done, for the stage's record.
function Stop-StageAgent([string]$terminal, [bool]$here = $false) {
  if (-not $terminal) { return 'no terminal' }
  if ($here) { Stop-Agent $terminal; return 'interrupted (your own session is never ended)' }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $look = {
    $g = $null; $scr = ''
    try { $g = (Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out | ConvertFrom-Json } catch {}
    try { $scr = ((Invoke-Native $hcExe @('read', $terminal, '--lines', '30') 60).Out -replace '\s+', ' ').Trim() } catch {}
    @{ state = [string]$g.status.state; root = $(if ($g -and $g.pid) { [int]$g.pid } else { 0 })
       fg = $(if ($g -and $g.foreground) { [int]$g.foreground.pid } else { 0 }); screen = $scr }
  }
  for ($attempt = 1; $attempt -le 2; $attempt++) {
    Stop-Agent $terminal
    $prev = & $look; $quiet = 0
    for ($k = 0; $k -lt 5; $k++) {
      Start-Sleep -Seconds 3
      $now = & $look
      # Stopped: the agent no longer reports "working" and its screen stopped changing.
      if ($now.state -ne 'working' -and $now.screen -eq $prev.screen) { $quiet++ } else { $quiet = 0 }
      $prev = $now
      if ($quiet -ge 2) { return $(if ($attempt -eq 1) { 'interrupted' } else { 'interrupted (needed a second interrupt)' }) }
    }
  }
  # Still busy after two interrupts: end the agent and everything it started. The agent runs under the tab's shell
  # (powershell -NoExit -Command & agent ...): end every process tree below that shell, so the tab and its history
  # stay. (Herdr's "foreground" can be a grandchild such as a build, which would leave the agent itself running.)
  $now = & $look
  $targets = @()
  if ($now.root) { $targets = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($now.root)" -ErrorAction SilentlyContinue | ForEach-Object { [int]$_.ProcessId }) }
  if (-not $targets.Count -and $now.fg) { $targets = @($now.fg) }
  if (-not $targets.Count) { return 'interrupted, but it still looks busy and its process is unknown: check its tab' }
  $ended = @(); $failed = @()
  foreach ($id in $targets) {
    $r = Invoke-Native 'taskkill.exe' @('/pid', "$id", '/t', '/f') 30
    if ($r.Code -eq 0) { $ended += $id } else { $failed += "$id ($($r.Err.Trim()))" }
  }
  if (-not $failed.Count) { return "it kept working after two interrupts: ended the agent and what it started (pid $($ended -join ', '))" }
  return "it kept working after two interrupts; ended pid $($ended -join ', '), could not end $($failed -join ', '): check its tab"
}
# ---------- D-039: a stage the relay abandons is killed, its work kept, the next stage told ----------
# 2026-11-28 (a client project, run E): a timed-out Antigravity executor kept editing postbuild.mjs and layout.tsx for 9 hours
# next to later stages. Interrupting (even twice) is not enough for an abandoned stage: it is ended for good.
# The project's git state when a stage starts (porcelain lines), to tell the stage's own changes from older ones.
function Get-Porcelain {
  if (-not $script:gitExe) { return @() }
  $r = Invoke-Native $script:gitExe @('-C', $Folder, 'status', '--porcelain', '-uall') 120
  if ($r.Code -ne 0) { return @() }
  return @($r.Out -split "`r?`n" | Where-Object { $_.Trim() })
}
# Files a stage changed and left uncommitted: entries that are new since the stage started, or files written since then.
# Never .ai/relay/ (relay files) or anything git ignores.
# D-042 (B5): a path that was already uncommitted when the stage started is never the stage's to commit, even when it
# was written since: it may be another agent's or the user's (2026-12-02, a client project: WIP commit 7de628a took
# web/qa files that were dirty before the relay started). Such paths stay in the working tree, untouched.
function Porc-Path([string]$line) {
  $p = $line.Substring(3).Trim('"')
  if ($p -match ' -> ') { $p = ($p -split ' -> ')[-1].Trim('"') }
  return $p
}
function Get-StagePaths([datetime]$since, $porc0) {
  $was = @{}; foreach ($l in @($porc0)) { if ($l.Length -gt 3) { $was[(Porc-Path $l)] = $true } }
  $paths = @()
  foreach ($l in (Get-Porcelain)) {
    $p = Porc-Path $l
    if ($p -like '.ai/relay/*') { continue }
    if (-not $was.ContainsKey($p)) { $paths += $p }
  }
  return @($paths | Select-Object -Unique)
}
# Anything that looks like a secret in these files (their text, up to 2 MB each): the reasons, or none.
function Find-Secrets($paths) {
  $why = @()
  $nameRx = '(?i)(^|/)(\.env(\..*)?|.*\.pem|.*\.key|id_(rsa|ed25519|ecdsa)|credentials(\.json)?|.*\.pfx|.*\.p12)$'
  $textRx = @(
    @('a private key', '-----BEGIN [A-Z ]*PRIVATE KEY-----'), @('an AWS key', 'AKIA[0-9A-Z]{16}'),
    @('an OpenAI/OpenRouter-style key', '\bsk-(or-v1-)?[A-Za-z0-9_\-]{20,}'), @('a GitHub token', '\bgh[pousr]_[A-Za-z0-9]{30,}'),
    @('a Slack token', '\bxox[abposr]-[A-Za-z0-9\-]{10,}'), @('a Google API key', '\bAIza[0-9A-Za-z_\-]{35}'),
    @('a password or secret assignment', '(?i)\b(password|passwd|secret|api[_-]?key|access[_-]?token|auth[_-]?token)\s*[:=]\s*["''][^"''\s]{8,}["'']'))
  foreach ($p in @($paths)) {
    if ($p -match $nameRx) { $why += "$p (file name)"; continue }
    $full = Join-Path $Folder ($p -replace '/', '\')
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
    if ((Get-Item -LiteralPath $full).Length -gt 2MB) { continue }
    $text = ''; try { $text = [IO.File]::ReadAllText($full) } catch { continue }
    foreach ($t in $textRx) { if ($text -match $t[1]) { $why += "$p ($($t[0]))"; break } }
  }
  return ,$why
}
# Commit what an abandoned stage left uncommitted, as a WIP commit (secrets checked); if something looks like a secret,
# commit nothing and list the files. Returns @{ hash; note; paths }.
function Save-StageWork([int]$i, [string]$role, [string]$agent, [string]$why, [datetime]$since, $porc0) {
  $paths = @(Get-StagePaths $since $porc0)
  $pre = @(@($porc0) | Where-Object { $_.Length -gt 3 -and (Porc-Path $_) -notlike '.ai/relay/*' }).Count
  $preNote = if ($pre) { "; $pre file(s) that were already uncommitted before the stage started are left as they were (not committed)" } else { '' }
  if (-not $paths.Count) { return @{ hash = ''; note = "it left nothing uncommitted$preNote"; paths = @() } }
  $sec = Find-Secrets $paths
  if ($sec.Count) {
    return @{ hash = ''; paths = $paths
              note = "its $($paths.Count) uncommitted file(s) stay in the working tree, NOT committed: they may hold secrets ($(($sec | Select-Object -First 3) -join '; '))$preNote" }
  }
  $list = Join-Path $relayDir "stage-$i.paths.txt"
  [IO.File]::WriteAllText($list, (($paths -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
  $null = Invoke-Native $script:gitExe @('-C', $Folder, 'add', "--pathspec-from-file=$list", '--') 120
  $m = "WIP: stage $i ($role, $agent) $why [ai-relay]"
  $r = Invoke-Native $script:gitExe @('-C', $Folder, 'commit', '--author=ai-relay <ai@localhost>', '-m', $m, "--pathspec-from-file=$list", '--') 120
  if ($r.Code -ne 0) { return @{ hash = ''; paths = $paths; note = "committing its $($paths.Count) file(s) failed ($(($r.Err + $r.Out).Trim().Split("`n")[0])); they stay in the working tree$preNote" } }
  $h = (Invoke-Native $script:gitExe @('-C', $Folder, 'rev-parse', '--short', 'HEAD') 30).Out.Trim()
  return @{ hash = $h; paths = $paths; note = "its unfinished work ($($paths.Count) file(s)) is committed as $h '$m'$preNote" }
}
# End a stage's agent for good: one interrupt (a chance to stop cleanly), then its whole process tree and its terminal
# (hc kill), then check nothing of it is left, including node/workerd/chrome it started for this project. Never your
# own 'here' session (only interrupted). Returns @{ text; killed }.
function End-Stage([string]$terminal, [bool]$here, [datetime]$since) {
  if (-not $terminal) { return @{ text = 'no terminal'; killed = $false } }
  if ($here) { Stop-Agent $terminal; return @{ text = 'interrupted (your own session is never ended)'; killed = $false } }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  Stop-Agent $terminal; Start-Sleep -Seconds 4
  $root = 0; try { $root = [int](((Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out | ConvertFrom-Json).pid) } catch {}
  $all = @{}; Get-CimInstance Win32_Process | ForEach-Object { $all[[int]$_.ProcessId] = $_ }
  $tree = @(); if ($root) { $q = @($root); while ($q.Count) { $x = $q[0]; $q = @($q | Select-Object -Skip 1); foreach ($p in $all.Values) { if ([int]$p.ParentProcessId -eq $x -and [int]$p.ProcessId -notin $tree) { $tree += [int]$p.ProcessId; $q += [int]$p.ProcessId } } } }
  foreach ($id in $tree) { [void](Invoke-Native 'taskkill.exe' @('/pid', "$id", '/t', '/f') 30) }
  [void](Invoke-Native $hcExe @('kill', $terminal) 30)
  Start-Sleep -Seconds 2
  # Anything this stage started for the project that isn't under a terminal any more (servers, builds, browsers).
  $folderRx = [regex]::Escape($Folder.TrimEnd('\'))
  $orph = @(Get-CimInstance Win32_Process | Where-Object {
    $_.Name -match '^(node|workerd|chrome|msedge|esbuild|wrangler|python|python3|bun|deno|java)\.exe$' -and
    "$($_.CommandLine)" -match $folderRx -and $_.CreationDate -and $_.CreationDate -ge $since.AddSeconds(-30) -and -not $all.ContainsKey([int]$_.ParentProcessId) })
  foreach ($p in $orph) { [void](Invoke-Native 'taskkill.exe' @('/pid', "$($p.ProcessId)", '/t', '/f') 30) }
  Start-Sleep -Seconds 1
  $left = @(@($tree) + @($orph | ForEach-Object { [int]$_.ProcessId }) | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
  if ($root -and (Get-Process -Id $root -ErrorAction SilentlyContinue)) { $left += $root }
  $txt = "killed its agent and terminal ($(@($tree).Count) process(es)$(if ($orph.Count) { ", plus $($orph.Count) leftover node/workerd/chrome" }))"
  if ($left.Count) { $txt += "; STILL RUNNING: pid $($left -join ', ') (check the tab)" }
  return @{ text = $txt; killed = (-not $left.Count) }
}
# Abandon a stage (time limit, stuck, your "next stage", or handed over): end it, keep its work, tell the next stage.
function Abandon-Stage($entry, [string]$terminal, [bool]$here, [int]$i, $st, [string]$why) {
  $end = End-Stage $terminal $here $(if ($script:stagePorcAt) { $script:stagePorcAt } else { $script:stageStart })
  $since = if ($script:stagePorcAt) { $script:stagePorcAt } else { $script:stageStart }
  $save = if (-not $here) { Save-StageWork $i $st.Role ([string]$entry.agent) $why $since $script:stagePorc0 } else { @{ hash = ''; note = 'your own session: its work stays as it is'; paths = @() } }
  $entry.killed = [bool]$end.killed; $entry.wip = [string]$save.hash
  $entry.switches += "$(Get-Date -Format HH:mm) $why`: $($end.text); $($save.note)"
  $script:carryNote = "Note: stage $i ($($st.Role), $($entry.agent)) was stopped because $why; $($save.note). Build on it rather than redoing it. "
  return "$($end.text); $($save.note)"
}
$script:carryNote = ''; $script:stagePorc0 = @()
# ---------- D-039: stage tabs: marked done, closed when the run ends, and 'relay cleanup' ----------
# Messages the relay sent to each stage terminal (its task counts as 1): Herdr's "turn" counter above that means you
# typed into the tab, and such a tab is kept open.
$script:sentTo = @{}
# The Herdr tab holding a terminal: @{ id; name; space } or $null.
function Find-TabOf([string]$terminal) {
  if (-not $terminal) { return $null }
  try { $ls = Herdr @('ls') } catch { return $null }
  foreach ($s in @($ls.spaces)) { foreach ($t in @($s.tabs)) { foreach ($x in @($t.terminals)) { if ([string]$x.terminal -eq $terminal) { return @{ id = [string]$t.id; name = [string]$t.name; space = [string]$s.id; count = @($t.terminals).Count } } } } }
  return $null
}
# A stage whose .done marker is in: its tab says so, whatever the agent's own task list shows (Herdr may still show
# "working" for a background command; 2026-11-27 T-016 stage 1).
function Mark-TabDone([string]$terminal, [int]$i, [string]$role, [string]$agent) {
  $tab = Find-TabOf $terminal
  if (-not $tab) { return }
  try { [void](Herdr @('do', 'tab.rename', '--id', $tab.id, '--name', "$i $role - $agent (done)")) } catch {}
}
# D-041: a done stage whose agent doesn't end by itself (OpenCode stays open after --prompt; 2026-12-01, a client project: a done
# tester's opencode.exe ran on next to a later stage in the same folder). bin/opencode-stage.ps1 normally quits OpenCode
# a few seconds after the marker; this is the safety net: wait up to $waitSec for everything under the tab's shell to
# end, then end what is left (the tab and its shell stay). Returns a note, or '' when it ended by itself.
function End-DoneAgent([string]$terminal, [int]$waitSec) {
  if (-not $terminal) { return '' }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $root = 0; try { $root = [int](((Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out | ConvertFrom-Json).pid) } catch {}
  if (-not $root) { return '' }
  $kids = { @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$root" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^(conhost|OpenConsole)\.exe$' }) }
  $until = (Get-Date).AddSeconds($waitSec)
  $left = @(& $kids)   # @(): one CimInstance alone has no .Count in 5.1
  while ($left.Count -and (Get-Date) -lt $until) { Start-Sleep -Seconds 2; $left = @(& $kids) }
  if (-not $left.Count) { return '' }
  $ended = @(); $failed = @()
  foreach ($p in $left) {
    $r = Invoke-Native 'taskkill.exe' @('/pid', "$($p.ProcessId)", '/t', '/f') 30
    if ($r.Code -eq 0) { $ended += "$($p.Name) $($p.ProcessId)" } else { $failed += "$($p.Name) $($p.ProcessId)" }
  }
  $txt = "the agent was still running $waitSec s after the stage was done: ended $($ended -join ', ')"
  if ($failed.Count) { $txt += "; could NOT end $($failed -join ', ') (check the tab)" }
  Write-Host "  $txt." -ForegroundColor DarkYellow
  return $txt
}
# Which of a run's stage tabs may close: finished stages ('done'), not your own session, and not a tab you typed into.
# Returns @{ close = @(entries); keep = @("why") }. $turnOf: terminal -> Herdr turn count; $sent: terminal -> messages sent.
function Select-DoneTabs($history, $turnOf, $sent) {
  $close = @(); $keep = @()
  foreach ($h in @($history)) {
    if (-not $h.terminal -or $h.here) { continue }
    if ($h.state -ne 'done') { $keep += "stage $($h.n) ($($h.state))"; continue }
    $t = [string]$h.terminal
    $mine = if ($sent.ContainsKey($t)) { [int]$sent[$t] } else { 1 }
    if (-not $turnOf.ContainsKey($t)) { $keep += "stage $($h.n) (could not read its state)"; continue }   # D-048 review N1
    if ([int]$turnOf[$t] -gt $mine) { $keep += "stage $($h.n) (you typed into it)"; continue }
    $close += $h
  }
  return @{ close = $close; keep = $keep }
}
# D-048: when finished stage tabs close (relay-defaults.json "closeDoneTabs"): 'stage' = right after each stage (the
# default; also true or missing), 'run' = only when the run ends (D-039 as it was), 'off' = never (false).
function Close-TabsMode($v) {
  if ($null -eq $v) { return 'stage' }
  if ($v -is [bool]) { if ($v) { return 'stage' } else { return 'off' } }
  $s = ([string]$v).Trim().ToLower()
  if ($s -in @('run', 'end')) { return 'run' }
  if ($s -in @('off', 'false', 'no', 'never', '0', '')) { return 'off' }
  return 'stage'
}
# D-048 (2026-12-03): a done stage's agent stays alive in its tab (a finished Claude stage held ~590 MB, Codex ~220 MB),
# so in a fix loop or an overnight queue every finished stage piled up until the run ended. Once the relay has read the
# stage's result (marker, LOG, commits, verdict, usage, leftovers), its tab closes; same keep rules as Close-RunTabs.
# The agent writes the marker as its very last action; it gets $grace seconds to settle (Herdr status not 'working').
function Close-StageTab($entry, [string]$terminal) {
  if ((Close-TabsMode (Default-Of 'closeDoneTabs' $true)) -ne 'stage') { return }
  if (-not $terminal -or $entry.here -or $entry.state -ne 'done') { return }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $grace = [int](Default-Of 'closeDoneGraceSeconds' 20)
  $until = (Get-Date).AddSeconds($grace); $info = $null
  while ($true) {
    try { $info = (Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out | ConvertFrom-Json } catch { $info = $null }
    if (-not $info -or [string]$info.status.state -ne 'working' -or (Get-Date) -ge $until) { break }
    Start-Sleep -Seconds 2
  }
  $turnOf = @{}; if ($info -and $null -ne $info.turn) { $turnOf[$terminal] = [int]$info.turn }
  $probe = @{ n = $entry.n; terminal = $terminal; here = $false; state = 'done' }
  $pick = Select-DoneTabs @($probe) $turnOf $script:sentTo
  if (-not @($pick.close).Count) { Write-Host "  tab kept open: $($pick.keep -join ', ')." -ForegroundColor DarkGray; return }
  $tab = Find-TabOf $terminal
  if (-not $tab) { return }
  if ($tab.count -gt 1) { Write-Host "  tab kept open: you added a pane to it." -ForegroundColor DarkGray; return }   # review F2
  try { [void](Herdr @('do', 'tab.close', '--id', $tab.id, '--confirmed', 'true')); Write-Host "  closed its tab (frees the agent's memory)." -ForegroundColor DarkGray }
  catch { Write-Host "  could not close its tab ($($_.Exception.Message)); it closes when the run ends." -ForegroundColor DarkGray }
}
# When a run finishes or is stopped: close its finished stage tabs still open (closeDoneTabs 'run', or ones kept/missed).
function Close-RunTabs {
  if ((Close-TabsMode (Default-Of 'closeDoneTabs' $true)) -eq 'off') { return }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  # Only stages whose tab is still there (D-048 closes most right after their stage).
  $open = @(); $tabOf = @{}
  foreach ($h in @($script:history)) { if ($h.terminal) { $tb = Find-TabOf ([string]$h.terminal); if ($tb) { $open += $h; $tabOf[[string]$h.terminal] = $tb } } }
  $turnOf = @{}
  foreach ($h in $open) { try { $turnOf[[string]$h.terminal] = [int](((Invoke-Native $hcExe @('get', [string]$h.terminal, '--json') 30).Out | ConvertFrom-Json).turn) } catch {} }
  $pick = Select-DoneTabs $open $turnOf $script:sentTo
  $closed = 0; $keep = @($pick.keep)
  foreach ($h in $pick.close) {
    $tab = $tabOf[[string]$h.terminal]
    if ($tab.count -gt 1) { $keep += "stage $($h.n) (you added a pane)"; continue }   # D-048 review F2
    try { [void](Herdr @('do', 'tab.close', '--id', $tab.id, '--confirmed', 'true')); $closed++ } catch {}
  }
  if ($closed -or $keep.Count) { Write-Host "  closed $closed finished stage tab(s)$(if ($keep.Count) { "; kept $($keep -join ', ')" })." -ForegroundColor DarkGray }
}
# D-048: the relay's own 'AI Relay' tab. Its tab holds a shell (~60 MB) once the relay has ended; it is closed by the
# next relay for the same project, so a day of relays doesn't leave a row of them. Only tabs named 'AI Relay' (the
# relay and the launcher name their tabs so) whose terminals are all in exactly this folder (a nested project's relay
# is not ours) and run nothing: the terminal has ended, or it is a -NoExit shell (how an agent-started relay runs) back
# at its prompt (Herdr's foreground process is the shell itself). A running relay, a command you started in the old
# tab, or a launcher relay (the relay is the tab's own process) keeps its tab. Never this relay's own terminal, nor the
# one in status.json whose relay pid still runs.
# Re-review F1b: a command PowerShell runs in-process (a cmdlet, a .ps1 such as ai-relay.ps1 typed into the old tab)
# leaves the shell as the foreground process, so the shell must also be back at a bare prompt: the screen's last
# non-empty line ($screenOf) is 'PS <path>>' and nothing after it. Only Herdr's 'finished' counts as ended (re-review N1).
function Select-OldRelayTabs($ls, $infoOf, $screenOf, [string]$folder, [string]$me, [string]$keepTerm) {
  $norm = { param($p) ([string]$p).Replace('/', '\').TrimEnd('\').ToLower() }
  $proj = & $norm $folder
  $close = @()
  foreach ($s in @($ls.spaces)) {
    foreach ($t in @($s.tabs)) {
      if ([string]$t.name -ne 'AI Relay') { continue }
      $terms = @($t.terminals | ForEach-Object { [string]$_.terminal } | Where-Object { $_ })
      if (-not $terms.Count -or ($me -and $me -in $terms) -or ($keepTerm -and $keepTerm -in $terms)) { continue }
      $ok = $true
      foreach ($x in $terms) {
        $i = $infoOf[$x]
        if (-not $i) { $ok = $false; break }
        if ((& $norm $i.cwd) -ne $proj) { $ok = $false; break }
        if ($i.status -and [string]$i.status.app) { $ok = $false; break }   # an agent runs in it: not a relay shell
        $state = [string]$i.state
        if ($state -eq 'finished') { continue }   # it has ended: nothing runs in it
        if ($state -ne 'live') { $ok = $false; break }   # an unknown state: keep it
        # review F1: something may still run in it
        $idle = $i.foreground -and $i.pid -and [int]$i.foreground.pid -eq [int]$i.pid -and (@($i.argv) -contains '-NoExit') -and
                ([string]$screenOf[$x] -match '^PS .+>\s*$')
        if (-not $idle) { $ok = $false; break }
      }
      if ($ok) { $close += [string]$t.id }
    }
  }
  return $close
}
function Close-OldRelayTabs {
  if (-not [bool](Default-Of 'closeOldRelayTabs' $true)) { return }
  try { $ls = Herdr @('ls') } catch { return }
  $keepTerm = ''
  try {
    $st = Get-Content (Join-Path $Folder '.ai\relay\status.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($st.state -in @('running', 'waiting', 'paused') -and $st.pid -and [int]$st.pid -ne $PID -and (Get-Process -Id ([int]$st.pid) -ErrorAction SilentlyContinue)) { $keepTerm = [string]$st.relayTerminal }
  } catch {}
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $infoOf = @{}; $screenOf = @{}
  foreach ($s in @($ls.spaces)) { foreach ($t in @($s.tabs)) { if ([string]$t.name -eq 'AI Relay') { foreach ($x in @($t.terminals)) {
    $tid = [string]$x.terminal
    try { $infoOf[$tid] = (Invoke-Native $hcExe @('get', $tid, '--json') 30).Out | ConvertFrom-Json } catch {}
    # The screen's last non-empty line (re-review F1b: is the shell back at a bare prompt?).
    try { $screenOf[$tid] = [string](@(((Invoke-Native $hcExe @('read', $tid, '--lines', '5') 30).Out -split "`r?`n") | Where-Object { $_.Trim() }) | Select-Object -Last 1) } catch {} } } } }
  $n = 0
  foreach ($id in (Select-OldRelayTabs $ls $infoOf $screenOf $Folder ([string]$env:HC_TERMINAL_ID) $keepTerm)) { try { [void](Herdr @('do', 'tab.close', '--id', $id, '--confirmed', 'true')); $n++ } catch {} }
  if ($n) { Write-Host "  closed $n 'AI Relay' tab(s) of earlier relays for this project." -ForegroundColor DarkGray }
}
# D-048: an overnight or queue run closes its own 'AI Relay' tab once it has finished: the night report, LOG, panel and
# the notification hold the outcome, and nothing is left running in the morning. relay-defaults.json "closeRelayTab":
# 'overnight' (default: overnight and queue runs), 'always', 'never'. A tab holding more than this terminal stays.
function Close-OwnRelayTab([bool]$batch) {
  $mode = ([string](Default-Of 'closeRelayTab' 'overnight')).Trim().ToLower()
  if ($mode -in @('never', 'off', 'false', 'no')) { return }
  if ($mode -ne 'always' -and -not $batch) { return }
  $me = [string]$env:HC_TERMINAL_ID
  $tab = Find-TabOf $me
  if (-not $tab -or $tab.name -ne 'AI Relay' -or $tab.count -gt 1) { return }
  Write-Host "`nThis tab closes in 15 s (the outcome is in .ai/HANDOFF.md, .ai/LOG.md and the panel)." -ForegroundColor DarkGray
  Start-Sleep -Seconds 15
  try { [void](Herdr @('do', 'tab.close', '--id', $tab.id, '--confirmed', 'true')) } catch {}
}
# 'relay cleanup' / -Cleanup: close a project's finished relay tabs and end its orphaned stage processes, in one safe
# command (agents can't bulk-kill Herdr terminals themselves: Claude Code's safety check refuses it). Refuses while a
# relay runs for the project. Prints what it did.
function Invoke-RelayCleanup {
  $live = Get-LiveRelay $Folder
  if ($live) { Write-Host "A relay is running for $(Split-Path $Folder -Leaf) (stage $($live.stage)): stop it first (or wait for it to finish). Nothing closed." -ForegroundColor Yellow; return 1 }
  # D-042 (B4): a relay whose process is gone (killed, tab closed) but whose status.json still says running/waiting/
  # paused is marked stopped, so panels and scripts stop showing it as live.
  $sf = Join-Path $Folder '.ai\relay\status.json'
  try {
    if (Test-Path $sf) {
      $s = Get-Content $sf -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($s.state -in @('running', 'waiting', 'paused')) {
        $was = [string]$s.state
        $s.state = 'stopped'; $s.stopRequested = $false; $s.waiting = ''
        $s.error = "the relay's process$(if ($s.pid) { " ($($s.pid))" }) had ended; marked stopped by relay cleanup at $((Get-Date).ToString('dd MMM HH:mm'))"
        [IO.File]::WriteAllText($sf, ($s | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "  status.json said '$was' for a relay that is gone: marked stopped." -ForegroundColor DarkYellow
      }
    }
  } catch { Write-Host "  couldn't update status.json ($($_.Exception.Message))." -ForegroundColor DarkGray }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $norm = { param($p) ([string]$p).Replace('/', '\').TrimEnd('\').ToLower() }
  $proj = & $norm $Folder
  $ls = Herdr @('ls')
  $done = @(); $killed = @(); $kept = @()
  foreach ($s in @($ls.spaces)) {
    foreach ($t in @($s.tabs)) {
      $isRelay = ([string]$t.name -match '^\d+ [a-z][a-z0-9-]* - [a-z]+' -or [string]$t.name -eq 'AI Relay')
      if (-not $isRelay) { continue }
      $terms = @($t.terminals | ForEach-Object { [string]$_.terminal })
      $info = foreach ($x in $terms) { try { (Invoke-Native $hcExe @('get', $x, '--json') 30).Out | ConvertFrom-Json } catch {} }
      $mine = @($info | Where-Object { $_ -and ((& $norm $_.cwd) -eq $proj -or (& $norm $_.cwd).StartsWith($proj + '\')) })
      if (-not $mine.Count) { continue }
      # A stage still working with no relay running is orphaned (a zombie writer): end it before closing the tab.
      foreach ($x in $mine) {
        if ([string]$x.status.state -eq 'working') {
          $root = [int]$x.pid
          if ($root) { Get-CimInstance Win32_Process -Filter "ParentProcessId=$root" -ErrorAction SilentlyContinue | ForEach-Object { [void](Invoke-Native 'taskkill.exe' @('/pid', "$($_.ProcessId)", '/t', '/f') 30) } }
          $killed += "$($t.name) ($($x.address), was still working)"
        }
      }
      try { [void](Herdr @('do', 'tab.close', '--id', [string]$t.id, '--confirmed', 'true')); $done += [string]$t.name } catch { $kept += "$($t.name) (close failed)" }
    }
  }
  # Servers, builds and browsers started for this project that no terminal owns any more.
  $folderRx = [regex]::Escape($Folder.TrimEnd('\'))
  $all = @{}; Get-CimInstance Win32_Process | ForEach-Object { $all[[int]$_.ProcessId] = $_ }
  $orph = @($all.Values | Where-Object { $_.Name -match '^(node|workerd|chrome|msedge|esbuild|wrangler|python|python3|bun|deno|java)\.exe$' -and "$($_.CommandLine)" -match $folderRx -and -not $all.ContainsKey([int]$_.ParentProcessId) })
  foreach ($p in $orph) { [void](Invoke-Native 'taskkill.exe' @('/pid', "$($p.ProcessId)", '/t', '/f') 30); $killed += "$($p.Name) $($p.ProcessId) (orphan)" }
  Write-Host "Cleanup for $(Split-Path $Folder -Leaf):" -ForegroundColor Cyan
  Write-Host "  closed $($done.Count) relay tab(s)$(if ($done.Count) { ': ' + ($done -join '; ') })"
  if ($killed.Count) { Write-Host "  ended: $($killed -join '; ')" -ForegroundColor Yellow }
  if ($kept.Count) { Write-Host "  kept: $($kept -join '; ')" }
  if (-not $done.Count -and -not $killed.Count) { Write-Host '  nothing to clean.' }
  return 0
}
function Stop-Agent([string]$terminal) {
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  [void](Invoke-Native $hcExe @('interrupt', $terminal) 60)
}
function Limit-ResetText([string]$kind) {
  $u = $script:usage; if (-not $u) { return 'soon' }
  $v = $u.$kind; if (-not $v) { return 'soon' }
  $r = @($v.fiveHour, $v.week) | Where-Object { $_ -and $_.resets -and $_.used -ge 95 } | ForEach-Object { [datetime]$_.resets } | Sort-Object | Select-Object -First 1
  if ($r) { return $r.ToString('HH:mm') } else { return 'soon' }
}
# Minutes without any change on screen that count as a stall for this role (D-034: selection.watchdog.stallMinutes,
# e.g. testers lower; overnight.stallMinutes caps every role at night).
function Stall-Minutes([string]$role) {
  $m = 30
  $wd = Sel-Of 'watchdog' $null
  if ($wd -and $wd.stallMinutes) {
    if ($wd.stallMinutes.PSObject.Properties[$role]) { $m = [int]$wd.stallMinutes.$role }
    elseif ($wd.stallMinutes.PSObject.Properties['default']) { $m = [int]$wd.stallMinutes.default }
  }
  if ($Overnight) { $m = [math]::Min($m, [int]$script:stallMin) }
  return [math]::Max(3, $m)
}
# Every minute: 'ok', or 'stuck' when the stage made no progress for its stall minutes even after one nudge
# (the caller then hands it to another agent, or skips it at night). In the daytime a screen that waits for your
# answer (a permission question) is never a stall: the relay tells you once instead.
function Watch-Stage([string]$terminal, [string]$kind, [int]$i, $st, [string]$label) {
  $w = $script:watch
  if (((Get-Date) - $w.checked).TotalSeconds -lt 60 -or -not $terminal) { return 'ok' }
  $w.checked = Get-Date
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  try { $r = Invoke-Native $hcExe @('read', $terminal, '--lines', '40') 90 } catch { return 'ok' }   # skip this minute (see Check-StageQuota)
  $screen = ($r.Out -replace '\s+', ' ').Trim()
  $tail = if ($screen.Length -gt 1500) { $screen.Substring($screen.Length - 1500) } else { $screen }
  if ($screen -ne $w.last) { $w.last = $screen; $w.changed = Get-Date }
  if ($w.limit) { $w.changed = Get-Date; return 'ok' }   # waiting out a plan limit (Check-StageQuota): not a stall
  if (-not $Overnight -and $tail -match '(?i)do you want to|allow (once|always|this)|approve this|\(y/n\)|\[y/n\]|yes, and don.t ask|permission to') {
    $w.changed = Get-Date
    if (-not $w.asked) { $w.asked = $true; Notify-User "$(Split-Path $Folder -Leaf): stage $i waits for you" "The $($st.Role) ($kind) asks a question in its tab." 'info' $terminal }
    return 'ok'
  }
  $stall = Stall-Minutes $st.Role
  # No change on screen for the stall minutes: nudge once, then report it stuck.
  if (((Get-Date) - $w.changed).TotalMinutes -ge $stall) {
    if ($w.nudges -ge 1) {
      Write-Host "  stage $i is still stuck after a nudge." -ForegroundColor DarkYellow
      return 'stuck'
    }
    $w.nudges++; $w.changed = Get-Date
    Write-Host "  stage $i shows no progress for $stall min: interrupting and nudging the agent." -ForegroundColor DarkYellow
    Stop-Agent $terminal; Start-Sleep -Seconds 3
    [void](Send-Nudge $terminal ("You made no progress for $stall minutes (a command may be hanging, e.g. waiting on a server). " +
      "Stop anything hanging, then finish your $($st.Role) work, do the end-of-session steps (clean up, STATE, HANDOFF, LOG, commit) " +
      "and create .ai/relay/stage-$i.done as your last action.") $null $kind $i 'stall nudge')
  }
  return 'ok'
}

# A notification for the user (D-030): appended to usage/notify.jsonl; the Herdr panel shows each new line as a toast
# (click = the stage's tab), whichever project you are looking at.
function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '') {
  try {
    $n = [ordered]@{ id = [guid]::NewGuid().ToString('N').Substring(0, 12); at = (Get-Date).ToString('o'); project = (Split-Path $Folder -Leaf)
                     title = $title; body = $body; level = $level; terminal = $terminal }
    $p = Join-Path $script:usageDir 'notify.jsonl'
    [IO.File]::AppendAllText($p, (($n | ConvertTo-Json -Compress) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    # Keep the file small: the last 200 lines.
    $all = [IO.File]::ReadAllLines($p)
    if ($all.Count -gt 400) { [IO.File]::WriteAllLines($p, [string[]]($all | Select-Object -Last 200)) }
  } catch {}
}
# Everything needed to start one agent for one role: argv (+ Herdr --task args), and what to show as model/effort.
function New-AgentLaunch([string]$agent, [string]$role, [string]$modelName, [string]$lvl, [string]$msg, [int]$stage = 0) {
  $argv = [object[]]$script:agents[$agent]
  $modelArgs = @(Model-Args $agent $modelName)
  $argv = $argv + $modelArgs
  # A build role's mistakes cost whole fix rounds: it always thinks at its floor or above (user's rule, D-008).
  $floor = Role-Has $role 'effortFloor'
  if ($floor) {
    $lv = @('low', 'medium', 'high', 'xhigh', 'max')
    $fi = [array]::IndexOf($lv, ([string]$floor).ToLower()); $li = [array]::IndexOf($lv, ([string]$lvl).ToLower())
    if ($fi -ge 0 -and $li -lt $fi) { $lvl = [string]$floor }
  }
  # Antigravity's non-Gemini models reject --effort and silently fall back to Gemini, so none for them.
  if ($agent -eq 'antigravity') {
    $short = if ($modelArgs.Count) { Model-Short 'antigravity' ([string]$modelArgs[-1]) } else { Model-Short 'antigravity' $script:agyDefaultRaw }
    if ($short -and $short -notin @('hydrogen', 'flash')) { $lvl = '' }
  }
  if ($agent -eq 'opencode') {
    # OpenCode's interactive mode has no effort flag: the picker gives the executor a strong model instead (D-028).
    # Its first message goes in argv (--prompt); like agy's -i, it must not contain double quotes (Herdr's shell hop).
    # The relay knows the exact model (also after a switch or takeover), so it hands OpenCode its exact signature:
    # the LOG line, the commit and the done file then always name the model that did the work (D-032).
    if ($modelArgs.Count) {
      $sigText = 'opencode-cli/' + (([string]$modelArgs[-1]) -replace '^openrouter/', '')
      $msg = "Your protocol signature for this stage is exactly $sigText (it names the OpenRouter model you run on): use it in the LOG line, the commit message and the done file. " + $msg
    }
    $ocArgv = $argv + @('--prompt', $msg.Replace('"', "'"))
    $ocModel = $(if ($modelArgs.Count) { ([string]$modelArgs[-1]) -replace '^openrouter/', '' } else { 'default' })
    # D-041: through bin/opencode-stage.ps1, which reports OpenCode's state to Herdr (OSC 7501) and ends OpenCode once
    # the stage's .done marker is in. Its settings go in a JSON file next to the marker (no quoting trouble in argv).
    $wrapper = [string]$script:ocStage
    if ($stage -gt 0 -and $wrapper -and (Test-Path -LiteralPath $wrapper) -and $script:relayDir) {
      $cfgPath = Join-Path $script:relayDir "stage-$stage.opencode.json"
      $cfg = [ordered]@{ exe = [string]$ocArgv[0]; args = @($ocArgv | Select-Object -Skip 1)
                         done = (Join-Path $script:relayDir "stage-$stage.done"); graceSeconds = [int](Default-Of 'opencodeDoneGraceSeconds' 30)
                         log = (Join-Path $script:relayDir "stage-$stage.opencode.log") }
      [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
      $ocArgv = @('powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wrapper, '-Config', $cfgPath)
    }
    return @{ argv = $ocArgv; taskArgs = @(); session = ''; model = $ocModel; effort = 'default' }
  }
  if ($lvl -and $lvl -ne 'default') {
    if ($agent -eq 'codex') { $argv = $argv + @('-c', "model_reasoning_effort=$lvl") }
    else { $argv = $argv + @('--effort', $lvl) }   # claude and agy take the same flag
  }
  $session = ''
  if ($agent -eq 'claude') {
    # Our own session id + a status line that saves Claude's usage numbers for the panel.
    $session = [guid]::NewGuid().ToString()
    $argv = $argv + @('--session-id', $session, '--settings', $script:claudeSettings)
  }
  $taskArgs = @('--task', $msg)
  # Claude and Codex take Herdr's first message (--task). Antigravity CLI only accepts an interactive first prompt
  # through -i, so it goes in argv. Herdr starts argv through the tab's shell, and Windows PowerShell drops double
  # quotes inside arguments on that hop, so the -i message must not contain double quotes.
  if ($agent -eq 'antigravity') { $argv = $argv + @('-i', $msg.Replace('"', "'")); $taskArgs = @() }
  return @{ argv = $argv; taskArgs = $taskArgs; session = $session
            model = $(if ($modelArgs.Count) { [string]$modelArgs[-1] } else { 'default' })
            effort = $(if ($lvl -and $lvl -ne 'default') { $lvl } else { 'default' }) }
}
# Every minute while a stage runs: did its agent run out of plan quota? Waits, switches Antigravity's model in the
# session, or hands the stage to another agent (D-027). Returns the new terminal after a takeover, else $null.
# Counted as a quota only when the agent stopped working and its last screen says so (an agent writing about
# "rate limits" in its own code must not trigger it); Antigravity numbers each message (Error ID), so a message
# that was already handled and is still on screen doesn't count twice.
# Is the agent stopped at a quota or credit limit? (D-039: a pure decision, tested in tests/relay-stop.tests.ps1.)
# $tail = the end of its screen; $hcState/$hcMsg = Herdr's status for the terminal; $screenChanged = since a minute ago;
# $seen = Error IDs already handled; $limitActive = already waiting it out.
# 2026-11-28 (a client project): Antigravity printed "Your AI credits balance is too low to continue" and Herdr reported
# state "error" with that message, yet the relay did nothing for 25 minutes: the Error ID had been recorded as handled
# in the very minute the screen still changed (so it counted as "working"), and the next minute the same message was
# "old". Now: Herdr's own error state with such a message is a limit at once, and an Error ID only counts as handled
# after the relay acted on it (the caller marks it).
# D-042 (B1): $lines = the screen's lines. Limit lines are counted (lineCounts); with no new one since the relay last
# acted (the counts in $seen under 'L:<line>'), an old message still on screen is no new limit - Codex shows no Error ID.
function Test-QuotaSignal([string]$tail, [string]$hcState, [string]$hcMsg, [string]$kind, [bool]$screenChanged, $seen, [bool]$limitActive, [string[]]$lines = @()) {
  # Seen 2026-11-25: Antigravity "Individual quota reached ... Resets in 2h45m" and "Your AI credits balance is too low".
  $rx = '(?i)usage limit|limit reached|quota (reached|exceeded|exhausted)|out of (credits|usage|quota)|reached your .{0,30}limit|hit your .{0,30}limit|' +
        '(credits?|credit balance|balance) (is )?too low|not enough (credits|quota)|insufficient (credits|quota|balance)'
  # OpenRouter's errors as OpenCode shows them.
  if ($kind -eq 'opencode') { $rx += '|rate limit exceeded|free-models-per-day|requires more credits|insufficient credits|payment required|key limit exceeded' }
  $state = $hcState
  # Herdr reports no state for OpenCode: "stopped" = the screen didn't change since the last check. Antigravity (D-037):
  # Herdr may still say "working" while a quota error sits at its prompt, so an unchanged screen counts as stopped.
  if ($kind -eq 'opencode' -and $screenChanged) { $state = 'working' }
  if ($kind -eq 'antigravity') { if ($screenChanged) { $state = 'working' } elseif ($state -eq 'working') { $state = 'unchanged' } }
  $errorNow = ($hcState -eq 'error') -and ([string]$hcMsg -match $rx)
  $ids = @([regex]::Matches([string]$tail, 'Error ID:\s*([0-9A-Za-z\-]+)') | ForEach-Object { $_.Groups[1].Value })
  $fresh = @($ids | Where-Object { -not $seen.ContainsKey($_) })
  $isLimit = $errorNow -or (([string]$tail -match $rx) -and $state -ne 'working')
  $lc = @{}
  foreach ($l in @($lines)) { $t = ([string]$l -replace '\s+', ' ').Trim(); if ($t -and $t -match $rx) { $lc[$t] = 1 + [int]$lc[$t] } }
  $freshLines = @($lc.Keys | Where-Object { $lc[$_] -gt [int]$seen["L:$_"] })
  # A message the relay already acted on that is still on screen doesn't count twice (unless Herdr says error now).
  if ($isLimit -and -not $errorNow -and -not $limitActive) {
    if ($ids.Count -and -not $fresh.Count) { $isLimit = $false }
    elseif (-not $ids.Count -and $lc.Count -and -not $freshLines.Count) { $isLimit = $false }
  }
  $credits = (("$tail $hcMsg") -match '(?i)credits?( balance)? (is )?too low|not enough credits|insufficient credits|out of credits|requires more credits')
  return @{ isLimit = $isLimit; ids = $ids; state = $state; errorNow = $errorNow; credits = $credits; lineCounts = $lc }
}
function Check-StageQuota([string]$terminal, [string]$kind, $entry, $st, [int]$i, [string]$msg, [bool]$here) {
  $w = $script:watch
  if (((Get-Date) - $w.qchecked).TotalSeconds -lt 60 -or -not $terminal) { return $null }
  $w.qchecked = Get-Date
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  # A watcher must never stop the relay: a slow or failed screen read (2026-11-25: hc read of a busy OpenCode tab
  # took over 30 s) just skips this minute's check.
  try { $screen = (Invoke-Native $hcExe @('read', $terminal, '--lines', '40') 90).Out }
  catch { Write-Host "  (couldn't read the stage's screen this minute: $($_.Exception.Message))" -ForegroundColor DarkGray; return $null }
  $flat = ($screen -replace '\s+', ' ').Trim()
  $tail = if ($flat.Length -gt 700) { $flat.Substring($flat.Length - 700) } else { $flat }
  $hcState = ''; $hcMsg = ''
  try { $hs = ((Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out | ConvertFrom-Json).status; $hcState = [string]$hs.state; $hcMsg = [string]$hs.msg } catch {}
  $agyCur = if ($kind -eq 'antigravity') { Agy-ScreenModel $screen } else { '' }
  # D-042 (B1): the limit lines on screen are counted, so a message the relay already acted on that is still on screen
  # is not read as a new limit (Codex has no Error IDs); one that scrolled away is forgotten.
  $sig = Test-QuotaSignal $tail $hcState $hcMsg $kind ($flat -ne $w.qlast) $w.seen ([bool]$w.limit) @([string]$screen -split "`r?`n")
  $w.qlast = $flat
  foreach ($k in @($w.seen.Keys | Where-Object { "$_".StartsWith('L:') })) {
    $now = [int]$sig.lineCounts[$k.Substring(2)]
    if ($now -lt [int]$w.seen[$k]) { if ($now) { $w.seen[$k] = $now } else { $w.seen.Remove($k) } }
  }
  $state = $sig.state; $isLimit = $sig.isLimit
  if ($isLimit) {   # handled from here on (bug 2026-11-28: not before)
    foreach ($x in $sig.ids) { $w.seen[$x] = $true }
    foreach ($k in @($sig.lineCounts.Keys)) { $w.seen["L:$k"] = [int]$sig.lineCounts[$k] }
  }
  if ($kind -eq 'antigravity' -and $agyCur) {
    # The stage's label follows the session's real model (e.g. you switched it with /model).
    $was = Model-Short 'antigravity' $(if ($entry.model -and $entry.model -ne 'default') { [string]$entry.model } else { $script:agyDefaultRaw })
    if ($was -ne $agyCur) {
      $entry.model = $script:modelNames['antigravity'][$agyCur]
      $entry.switches += "$(Get-Date -Format HH:mm) the session now runs $agyCur (switched in the session, not by the relay)"
      Write-Host "  stage $i's Antigravity session now runs $agyCur." -ForegroundColor DarkCyan
    }
    # Working on a model again clears that group's out-mark (no stale "Out until" in the panel).
    if (-not $isLimit -and $state -eq 'working') {
      $key = Quota-Key 'antigravity' $agyCur
      if ((Read-QuotaInfo).ContainsKey($key) -and (Clear-Quota $key)) { Write-Host "  Antigravity $agyCur answers again: its quota mark is cleared." -ForegroundColor DarkCyan }
    }
  }
  if (-not $isLimit) {
    if ($w.limit) { Write-Host '  plan limit over; the agent is working again.' -ForegroundColor Magenta }
    Close-QuotaWait
    return $null
  }
  if ($w.limit) {
    # Already waiting. D-042 (B1): from here on fresh numbers decide, not the old limit text that stays on screen
    # (2026-12-02/03: two nights lost ~11 h "waiting" on a Codex message while its 5-hour window was at 3 %).
    # D-037: Antigravity's real quota per group (agy /usage) - the same group back = "continue", another group =
    # switch the session to it first.
    if ($kind -eq 'antigravity' -and -not $here) {
      $alt = Pick-AgyModel $st.Role
      if ($alt) {
        $curNow = if ($agyCur) { $agyCur } else { Model-Short 'antigravity' ([string]$entry.model) }
        $ok = ($alt -eq $curNow) -or ((Agy-Group $alt) -eq (Agy-Group $curNow)) -or (Switch-AgyModel $terminal $alt)
        if ($ok) {
          if ((Agy-Group $alt) -ne (Agy-Group $curNow)) { $entry.model = $script:modelNames['antigravity'][$alt]; $entry.switches += "$(Get-Date -Format HH:mm) quota back on ${alt}: switched the session to it" }
          if (Send-Nudge $terminal "Quota is available again (model: $alt). Carry on with your $($st.Role) work exactly where you stopped, then finish every end-of-session step and create .ai/relay/stage-$i.done." $entry $kind $i 'quota back') {
            Write-Host "  Antigravity has quota again ($alt): told the session to carry on." -ForegroundColor Magenta
            Close-QuotaWait; $w.changed = Get-Date
          }
          return $null
        }
      }
    }
    if ($kind -in @('claude', 'codex')) {
      $script:usage = Get-PlanUsage; $script:usageAt = Get-Date
      $ls = Limit-StateNow $kind $w.limitSince $w.limitUntil $script:usage
      if ($ls -eq 'over' -and ((Get-Date) - $w.limitNudge).TotalMinutes -ge 5) {
        $w.limitNudge = Get-Date
        if (Send-Nudge $terminal "Your usage limit has reset. Please carry on with your $($st.Role) work, then finish the end-of-session steps and create .ai/relay/stage-$i.done." $entry $kind $i 'limit over') {
          Write-Host "  $kind's plan numbers show quota again: told the agent to carry on." -ForegroundColor Magenta
          $w.changed = Get-Date
        }
        return $null
      }
    }
    # Another member of the stage's own chain (also of a final chain), else an allowed fallback, with quota takes the
    # stage now. A reset that was due soon is waited out first, up to maxWaitMinutes (D-029).
    if (-not $here -and $script:fbOn -and $w.handoverAfter -and (Get-Date) -ge $w.handoverAfter) {
      $p = Pick-Replacement $st $entry $false
      if ($p) { return (Start-Takeover $terminal $kind $entry $st $i $msg $p "its plan quota ran out ($($w.resetText)) and $($p.agent) has quota") }
      $w.handoverAfter = Get-Date   # from now on tried every minute
      $why = $script:replWhy -join '; '
      if ($why -ne $w.lastWhy) { $w.lastWhy = $why; Write-Host "  still waiting for quota: nobody can take the stage now ($why)." -ForegroundColor Magenta }
    }
    # A reminder every 30 min (the limit may have reset without the agent noticing), never typed into a menu.
    if (((Get-Date) - $w.limitNudge).TotalMinutes -ge 30) {
      $w.limitNudge = Get-Date
      if (Send-Nudge $terminal "Your usage limit should have reset by now. Please carry on with your $($st.Role) work, then finish the end-of-session steps and create .ai/relay/stage-$i.done." $entry $kind $i 'quota reminder') { $w.changed = Get-Date }
    }
    return $null
  }
  $mins = Reset-Minutes $kind $screen
  $cur = ''
  if ($kind -eq 'antigravity') {
    $cur = $agyCur
    if (-not $cur) { $cur = Model-Short 'antigravity' $(if ($entry.model -ne 'default') { $entry.model } else { $script:agyDefaultRaw }) }
    # D-037: Antigravity's real quota for this model's group gives the true reset time (no guessed window).
    [void](Get-AgyUsage -Fresh)
    $gs = Agy-GroupState (Agy-Group $cur)
    if ($gs.known -and $gs.out -and $gs.until) { $mins = [int][math]::Ceiling(($gs.until - (Get-Date)).TotalMinutes) }
  }
  if ($kind -eq 'opencode') { $cur = [string]$entry.model }
  $recheck = [int](Fb-Of 'unknownResetRecheckMinutes' 10)
  if ($mins -ge 0) {
    $until = (Get-Date).AddMinutes($mins)
    Set-Quota (Quota-Key $kind $cur) $until
    $resetText = "back at $($until.ToString('ddd HH:mm'))"
  } else {
    # Reset time unknown: no invented window. Marked "unknown" and looked at again after $recheck minutes (a real
    # quota reading, or the next stage that tries it, decides then).
    $until = (Get-Date).AddMinutes($recheck)
    Set-Quota (Quota-Key $kind $cur) $until -Unknown
    $resetText = "reset time unknown, looked at again at $($until.ToString('HH:mm'))"
  }
  $w.limitUntil = $(if ($mins -ge 0) { $until } else { $null }); $w.resetText = $resetText
  $script:stageWait = "Waiting for quota: stage $i ($($st.Role)) on $kind$(if ($cur) { " $cur" }), $resetText."
  Write-Host "  $kind ran out of plan quota$(if ($cur) { " on $cur" }) ($resetText)." -ForegroundColor Magenta
  $wait = (-not $script:fbOn) -or $here -or ($mins -ge 0 -and $mins -le $script:fbWait)
  # D-039: "credits balance too low" is not a limit that resets in minutes: hand over at once (another Antigravity
  # model group with quota, else the next allowed agent), never wait it out.
  if ($sig.credits -and -not $here) {
    $wait = $false
    $resetText = "AI credits too low$(if ($mins -ge 0) { "; quota back $($until.ToString('ddd HH:mm'))" })"
    $w.resetText = $resetText
    $script:stageWait = "Waiting for quota: stage $i ($($st.Role)) on $kind, $resetText."
  }
  if (-not $wait -and $kind -eq 'antigravity') {
    $alt = Pick-AgyModel $st.Role
    if ($alt -and $alt -ne $cur) {
      if (Switch-AgyModel $terminal $alt) {
        $note = "$(Get-Date -Format HH:mm) Antigravity $(if ($cur) { $cur } else { 'model' }) out of quota ($resetText): switched this session to $alt"
        $entry.model = $script:modelNames['antigravity'][$alt]
        if ($alt -notin @('hydrogen', 'flash')) { $entry.effort = 'default' }
        $entry.switches += $note
        Notify-User "$(Split-Path $Folder -Leaf): Antigravity switched model" "Stage $i ($($st.Role)): $(if ($cur) { $cur } else { 'model' }) out of quota ($resetText), now on $alt." 'info' $terminal
        Write-Host "  switched this Antigravity session to $alt; telling it to carry on." -ForegroundColor Magenta
        $script:stageWait = ''
        Start-Sleep -Seconds 2
        Send-Agent $terminal ("Your previous model ran out of quota, so this session now runs on $alt. Carry on with your $($st.Role) work " +
          "exactly where you stopped, then finish every end-of-session step and, as your very last action, create .ai/relay/stage-$i.done whose first line is your signature.")
        $w.changed = Get-Date
        return $null
      }
      Write-Host "  couldn't switch the model inside the Antigravity session." -ForegroundColor DarkYellow
    }
  }
  $p = $null
  if (-not $wait -and $kind -eq 'opencode') {
    # Next OpenRouter model for this role (OpenCode can't switch inside a session from here): a fresh OpenCode tab.
    $alt = Pick-OpenCodeModel $st.Role @($cur)
    if ($alt) { $p = @{ agent = 'opencode'; model = $alt } }
  }
  # D-042 (B1): the next member of the stage's own chain first - also in a final chain ("!"), whose members are its
  # fallbacks (2026-12-02: codex:sol|antigravity:hydrogen! waited for Codex while Antigravity had quota) - then an
  # allowed fallback for a chain that isn't final.
  $script:replWhy = @()
  if (-not $wait -and -not $p) { $p = Pick-Replacement $st $entry $false }
  if (-not $p) {
    $w.limit = $true; $w.limitNudge = Get-Date
    if (-not $w.limitSince) { $w.limitSince = Get-Date }   # waits count from the first minute (D-042: quotaWaitMaxMinutes)
    $w.handoverAfter = if ($here -or -not $script:fbOn) { $null } elseif ($wait) { $w.limitSince.AddMinutes($script:fbMaxWait) } else { (Get-Date).AddSeconds(50) }
    $why = if ($here) { 'your own session' } elseif (-not $script:fbOn) { 'fallback is off' } elseif ($wait) { "it resets within $($script:fbWait) min" } else { "nobody can take it now: $($script:replWhy -join '; ')" }
    $w.lastWhy = $script:replWhy -join '; '
    Write-Host "  waiting for the quota to come back ($why)." -ForegroundColor Magenta
    if (-not $wait) {
      Notify-User "$(Split-Path $Folder -Leaf): relay is waiting for quota" "Stage $i ($($st.Role)): $kind is out ($resetText) and nobody can take over now ($($script:replWhy -join '; ')). It ends after $($script:quotaWaitMax) min of waiting." 'error' $terminal
    }
    return $null
  }
  return (Start-Takeover $terminal $kind $entry $st $i $msg $p "its plan quota ran out ($resetText)")
}
# D-042 (B2): a stage's clock: minutes waited for quota (finished waits + the current one), minutes worked (since $start,
# without the waits after $waitAt0), and whether the waits passed $waitCap (quotaWaitMaxMinutes).
function Stage-Clock([datetime]$start, [double]$waitAt0, [double]$waitCap) {
  $w = $script:watch
  $waited = [double]$script:stageWaitMin + $(if ($w.limit -and $w.limitSince) { ((Get-Date) - [datetime]$w.limitSince).TotalMinutes } else { 0 })
  return @{ waited = $waited; worked = ((Get-Date) - $start).TotalMinutes - ($waited - $waitAt0); waitOver = ([bool]$w.limit -and $waited -ge $waitCap) }
}
# D-042 (B4): STOP while the stage waits for quota ends the stage now (it would never finish by itself).
function Stop-EndsWait { return ((Test-Path $stopFile) -and [bool]$script:watch.limit) }
# D-042: a quota wait ends (the agent works again, it was told to carry on, or another agent took over): its minutes are
# added to the stage's waiting time (B2), which doesn't count against the stage's time limit.
function Close-QuotaWait {
  $w = $script:watch
  if ($w.limitSince) { $script:stageWaitMin += ((Get-Date) - $w.limitSince).TotalMinutes }
  $w.limit = $false; $w.limitSince = $null; $w.handoverAfter = $null; $script:stageWait = ''
}
# D-042 (B1): is a Claude/Codex limit still on? From numbers read after the limit was seen, else the reset time the
# agent showed: 'over' | 'on' | 'unknown'. $u = Get-PlanUsage's result.
function Limit-StateNow([string]$kind, $since, $until, $u) {
  if ($kind -notin @('claude', 'codex')) { return 'unknown' }
  $v = if ($u) { $u.$kind } else { $null }
  if ($v -and $v.at -and $since) {
    $at = $null; try { $at = [datetime]$v.at } catch {}
    if ($at -and $at -gt [datetime]$since) {
      $wins = @(@($v.fiveHour, $v.week) | Where-Object { $_ -and $null -ne $_.used })
      if (@($wins | Where-Object { [double]$_.used -ge 98 }).Count) { return 'on' }
      if ($wins.Count) { return 'over' }
    }
  }
  if ($until -and [datetime]$until -le (Get-Date)) { return 'over' }
  return 'unknown'
}
# D-042 (B3): is a menu, picker or question open on the agent's screen (its last lines)? '' = no, else what was seen.
# Typing into one picks an option (2026-12-03: a "carry on" went into Codex's rate-limit menu and switched the
# session to GPT-6-Luna).
function Test-ScreenMenu([string]$screen) {
  $ls = @(([string]$screen -split "`r?`n") | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Trim() } | Select-Object -Last 14)
  $txt = $ls -join "`n"
  if ($txt -match '(?i)(press enter to (confirm|select|continue)|enter to (confirm|select)|esc to (cancel|go back|close|exit)|use (the )?arrow keys|\(y/n\)|\[y/n\]|allow (once|always)|yes, and don.t ask|do you want to (proceed|continue|allow|make|run|switch))') { return $Matches[1] }
  $mark = '[>' + [char]0x203A + [char]0x276F + [char]0x25B6 + [char]0x00BB + ']'
  $opts = @($ls | Where-Object { $_ -match "^\s*(?:$mark\s*)?\d{1,2}[\.\)]\s+\S" })
  $sel = @($ls | Where-Object { $_ -match "^\s*$mark\s*\d{1,2}[\.\)]\s+\S" })
  if ($opts.Count -ge 2 -and $sel.Count) { return 'a numbered choice list' }
  return ''
}
# The model an agent's screen shows in its status line (Codex: "gpt-6.2-sol ..."; Antigravity: its status line), or ''.
function Screen-Model([string]$kind, [string]$screen) {
  if ($kind -eq 'antigravity') { return Agy-ScreenModel $screen }
  if ($kind -eq 'codex') {
    $tail = @(([string]$screen -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 6) -join "`n"
    $m = [regex]::Matches($tail, '(?i)\bgpt-[0-9][\w.\-]*') | Select-Object -Last 1
    if ($m) { return Model-Short 'codex' $m.Value }
  }
  return ''
}
# D-042 (B3): every relay nudge goes through here. Nothing is typed while the agent's screen shows a menu or a question
# (noted in the stage's record and told to you, at most every 30 min); after a nudge the agent's model line is checked
# against the stage's model. Returns $true when the text was sent.
function Send-Nudge([string]$terminal, [string]$text, $entry, [string]$kind, [int]$i, [string]$what) {
  if (-not $terminal) { return $false }
  if (-not $entry) { $entry = @(@($script:history) | Where-Object { $_ -and $_.n -eq $i }) | Select-Object -Last 1 }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $scr = ''; try { $scr = (Invoke-Native $hcExe @('read', $terminal, '--lines', '25') 60).Out } catch {}
  $menu = Test-ScreenMenu $scr
  if ($menu) {
    if (-not $script:menuNoted) { $script:menuNoted = @{} }
    $last = $script:menuNoted[$terminal]
    if (-not $last -or ((Get-Date) - $last).TotalMinutes -ge 30) {
      $script:menuNoted[$terminal] = Get-Date
      if ($entry) { $entry.switches += "$(Get-Date -Format HH:mm) nudge withheld ($what): the agent's screen shows a menu or question ('$menu')" }
      Write-Host "  stage ${i}: not typing into the agent, its screen shows a menu or question ('$menu'). Answer it in its tab." -ForegroundColor Magenta
      Notify-User "$(Split-Path $Folder -Leaf): stage $i shows a menu" "The $(if ($entry) { $entry.role } else { 'stage' }) ($kind) has a menu or question open ('$menu'), so the relay typed nothing ($what). Answer it in its tab." 'warning' $terminal
    }
    return $false
  }
  Send-Agent $terminal $text
  if ($entry -and $kind -in @('codex', 'antigravity')) {
    Start-Sleep -Seconds 3
    try {
      $now = Screen-Model $kind ((Invoke-Native $hcExe @('read', $terminal, '--lines', '12') 60).Out)
      $mm = [string]$entry.model
      $want = if ($mm -and $mm -notin @('default', 'its own')) { Model-Short $kind $mm } elseif ($kind -eq 'antigravity') { Model-Short 'antigravity' $script:agyDefaultRaw } else { '' }
      if ($now -and $want -and $now -ne $want) {
        $entry.switches += "$(Get-Date -Format HH:mm) after a nudge the session shows model $now, not the stage's $want"
        Write-Host "  stage ${i}: after the nudge the $kind session shows model $now, not $want. Check its tab." -ForegroundColor Red
        Notify-User "$(Split-Path $Folder -Leaf): stage $i changed model" "The $($entry.role) ($kind) now shows $now instead of $want after a relay nudge. Check its tab." 'error' $terminal
      }
    } catch {}
  }
  return $true
}
# Hand a running stage to another agent (D-027; D-034 adds stalls and the OpenRouter budget as reasons): same stage,
# same done file; the new agent continues from the repo's state. Returns the new terminal.
function Start-Takeover([string]$terminal, [string]$kind, $entry, $st, [int]$i, [string]$msg, $p, [string]$why) {
  $w = $script:watch
  $stopped = Abandon-Stage $entry $terminal $false $i $st "it was handed over ($why)"   # D-039: killed and its work kept before the new agent starts
  $carry = $script:carryNote; $script:carryNote = ''   # told here, not again to the next stage
  $take = "The $kind agent stopped in the middle of this stage because $why. You take over its stage. $carry" +
          "First look at git status, git diff and the newest .ai/HANDOFF.md and task-file notes to see what it already did; keep its good work and finish the rest. "
  $lvl = if ($entry.effort -in @('low', 'medium', 'high', 'xhigh', 'max')) { $entry.effort } else { [string]$script:effortByRole[$st.Role] }
  $L = New-AgentLaunch $p.agent $st.Role $p.model $lvl ($take + $msg) $i
  $argvJson = ConvertTo-Json -InputObject ([object[]]$L.argv) -Compress
  $tab = New-RelayStageTab $script:spaceId "$i $($st.Role) - $($p.agent) (takeover)" (@('--folder', $Folder, '--argv', $argvJson) + $L.taskArgs)
  $note = "$(Get-Date -Format HH:mm) $kind stopped ($why): $($p.agent) took over" +
          $(if ($p.lastResort) { " on the free model $($p.model) (every plan and the paid budget were out)" } else { '' })
  # What the first agent used so far still counts (its cost is real); the stage's numbers now follow the new agent.
  if ($entry.usage -and $null -ne $entry.usage.cost) {
    $script:spend.all += [double]$entry.usage.cost
    if ($kind -eq 'opencode' -and -not $entry.free) { $script:spend.openrouter += [double]$entry.usage.cost }
  }
  $entry.agent = $p.agent; $entry.model = $L.model; $entry.effort = $L.effort; $entry.session = $L.session
  $entry.started = (Get-Date).ToString('o'); $entry.usage = $null
  $entry.free = Sel-IsFree $p.agent $L.model (Get-ORModels)
  $entry.terminal = [string]$tab.terminal; $entry.switches += $note
  $entry.reason = "$($entry.reason); takeover: $why$(if ($p.why) { " ($($p.why))" })"
  # (Abandon-Stage recorded what happened to the $kind agent and its work in the stage's switches.)
  Mark-OutsideChain $entry ([string]$p.agent) $i
  Write-Host "  $($p.agent) takes over stage $i in terminal $($tab.terminal) (tab '$i $($st.Role) - $($p.agent) (takeover)')." -ForegroundColor Magenta
  Notify-User "$(Split-Path $Folder -Leaf): $($p.agent) took over stage $i" "$kind stopped during the $($st.Role) stage: $why." `
    $(if ($p.lastResort) { 'error' } else { 'warning' }) ([string]$tab.terminal)
  Close-QuotaWait; $w.changed = Get-Date; $w.nudges = 0
  return [string]$tab.terminal
}

function Run-Stage($st, [string]$label, [string]$next, [string]$context) {
  Check-Controls
  if ($script:pendingBranch) {
    # Switched to overnight during the run: the night's work starts on its own branch from this stage on.
    $script:pendingBranch = $false
    $gs = Invoke-Native (Get-Command git | Select-Object -First 1).Source @('-C', $Folder, 'switch', '-c', $script:nightBranch) 60
    if ($gs.Code -eq 0) { Write-Host "  overnight: now on branch $($script:nightBranch)." -ForegroundColor Yellow }
    else { Write-Host "  overnight: couldn't create $($script:nightBranch) ($($gs.Err.Trim())); staying on the current branch." -ForegroundColor Yellow; $script:nightBranch = '' }
  }
  # Waste cut (D-034, Get-BuildSkip; seen 2026-11-26: a restarted queue paid an executor stage to find T-035 done).
  $ti = Get-BuildSkip $st.Role
  if ($ti) {
    $script:n++
    $skip = [ordered]@{ n = $script:n; role = $st.Role; agent = ''; here = $false; label = $label; round = 0; task = $ti.id
                        model = ''; effort = ''; state = 'not needed'; started = (Get-Date).ToString('o'); finished = (Get-Date).ToString('o')
                        minutes = 0; terminal = ''; by = 'relay'; verdict = ''; session = ''; usage = $null; cleaned = @()
                        switches = @("$(Get-Date -Format HH:mm) skipped: $($ti.id) is '$($ti.status)' with its work committed and no changes requested") }
    [void]$script:history.Add($skip)
    Write-Host "`n[$($script:n)] $($st.Role) not needed: $($ti.id) is '$($ti.status)', its work is committed and nothing was requested since." -ForegroundColor DarkCyan
    Write-Status 'running'
    return
  }
  $script:n++
  $i = $script:n
  $marker = Join-Path $relayDir ("stage-{0}.done" -f $i)
  $rules = if ($NoRulesCheck) { '' } else { 'Start your reply with one line naming the global rules you follow and your signature. ' }
  $verdictAsk = if ($st.Role -eq $script:judgeRole) { ' The second line of that file must be exactly APPROVED or CHANGES_REQUESTED.' } else { '' }
  # D-034: the tester says whether everything passed, so a tester that passes what the judge then fails is noticed.
  $testAsk = if ((Role-Has $st.Role 'passFail') -and $st.Role -ne $script:judgeRole) { ' The second line of that file must be exactly PASS (every acceptance criterion passes) or FAIL.' } else { '' }
  $job = if ($script:jobOf[$st.Role]) { "Your job as the $($st.Role): $($script:jobOf[$st.Role].TrimEnd('.')). " } else { '' }
  # A planning role (once) classifies the project and labels its tasks (D-035).
  if (Role-Has $st.Role 'planGuide') { $context = (Planner-Guide) + $context }
  # A stage that was stopped before this one left its work somewhere: say where (D-039).
  if ($script:carryNote) { $context = $script:carryNote + $context; $script:carryNote = '' }
  # Stable text first, the parts that change per stage last: providers cache a prompt's unchanged beginning (D-034).
  $msg = "${rules}You are the $($st.Role) in an automatic agent relay (team $Team). $job" +
         "Follow the Shared Project Protocol: read .ai/ first (bootstrap it if missing), " +
         "do only the $($st.Role) part, then finish every end-of-session step (stop every server, watcher and background run you started and free their ports, STATE, HANDOFF for the $next, one LOG line, commit). " +
         "Project goal: $goalText. This stage: $label. $context" +
         "As your very last action, after the commit, create the file .ai/relay/stage-$i.done whose first line is your signature.$verdictAsk$testAsk Then stop."

  # Which agent, model and effort (D-034): stage > task > run > project > global, then what fits right now.
  Refresh-PlanData   # D-042: fresh plan numbers when they are over 10 minutes old
  $sel = Select-StageModel $st
  # Nothing in the stage's chain fits now (D-037): a fallback the project allows (its own list, else the global one,
  # never a denied agent, none for a final chain), else wait and say why. Never a silent substitution.
  $sel.fallbackWhy = ''
  if (-not $sel.fits -and $sel.agent -ne 'here') {
    $fb = Pick-Agent $st.Role ''
    if ($fb) {
      $sel.info += "nothing in this stage's chain fits now ($($sel.whyNot -join '; ')): $($fb.agent) takes it, by the $($fb.why)"
      $sel.fallbackWhy = "$($fb.why): $($sel.whyNot -join '; ')"
      $sel.agent = [string]$fb.agent; $sel.model = [string]$fb.model; $sel.sourceShort = "fallback/$($fb.agent)"
    } else {
      $sel = Wait-ForStage $st $sel $label
    }
  }
  # Claude and Codex take Herdr's first message (--task). Antigravity CLI only accepts an
  # interactive first prompt through its -i / --prompt-interactive flag, so it goes in argv.
  $here = if ($sel) { $sel.agent -eq 'here' } else { $st.Agent -eq 'here' }
  $kind = if ($here) { $HereAgent } elseif ($sel) { $sel.agent } else { $st.Agent }   # claude | codex | antigravity | opencode
  $entry = [ordered]@{ n = $i; role = $st.Role; agent = $kind; here = $here; label = $label; round = $script:round; task = $(if ($sel -and $sel.task) { $sel.task } else { $script:currentTask })
                       model = ''; effort = ''; state = 'running'; started = (Get-Date).ToString('o'); finished = ''
                       minutes = 0; terminal = ''; by = ''; verdict = ''; session = ''; usage = $null; cleaned = @(); switches = @()
                       planBefore = $null; planAfter = $null; logLines = 0; sigOk = $false; commits = 0; trial = $false
                       source = $(if ($sel) { $sel.sourceShort } else { 'here' }); recheck = [bool]($sel -and $sel.recheck)
                       chain = $(if ($sel) { $sel.chain } else { '' }); testResult = ''; stalled = $false; free = $false
                       kind = [string]$sel.labels.kind; size = [string]$sel.labels.size; risk = [string]$sel.labels.risk
                       projectType = $(if ((Get-ProjectProfile)) { [string](Get-ProjectProfile).projectType } else { '' }); explore = [bool]$sel.explore
                       # D-037: why this agent, and whether it is outside the task's own chain (status.json, stats, night report).
                       reason = $(if ($sel.fallbackWhy) { "fallback - $($sel.fallbackWhy)" } else { [string]$sel.source }); chainAgents = @($sel.chainAgents)
                       outsideChain = $false }
  # A 'next' switch is used up by this stage; a 'run' switch stays.
  if ($script:overrides.Contains($st.Role) -and $script:overrides[$st.Role].scope -ne 'run') { $script:overrides.Remove($st.Role) }
  # Quality record (D-030): the commit before the stage, to count the agent's own commits after it.
  # The project's uncommitted files before the agent starts: what an abandoned stage changed is told apart from older
  # uncommitted work (D-039, Save-StageWork).
  $script:stagePorc0 = @(Get-Porcelain); $script:stagePorcAt = Get-Date
  $headBefore = ''
  try { $hb = Invoke-Native (Get-Command git | Select-Object -First 1).Source @('-C', $Folder, 'rev-parse', 'HEAD') 30; if ($hb.Code -eq 0) { $headBefore = $hb.Out.Trim() } } catch {}
  [void]$script:history.Add($entry)
  if ($here) {
    # This stage runs in the agent session that started the relay: send it the task, no new tab.
    $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
    Write-Host "`n[$i] $($st.Role) -> your $HereAgent session ($HereTerminal)   ($label)" -ForegroundColor Yellow
    # hc refuses to type while the session shows a dialog (a permission prompt, a notice): wait until it's answered.
    # Type only when Herdr sees the agent at its normal prompt (idle, done or working: a working agent queues it).
    # Any other screen (a trust dialog, Codex's task list, ...) would take the text as keystrokes, so wait.
    # (2026-11-22: Codex's trust screen showed no status; the typed task landed in its task list.)
    $askedAt = $null
    while ($true) {
      $g = Invoke-Native $hcExe @('get', $HereTerminal, '--json') 30
      if ($g.Code -ne 0) { throw "Your $HereAgent session $HereTerminal is gone ($($g.Out + $g.Err)). Start it again or stop the relay." }
      $stt = ''
      try { $stt = [string](($g.Out | ConvertFrom-Json).status.state) } catch {}
      if ($stt -in @('idle', 'done', 'working')) {
        $r = Invoke-Native $hcExe @('send', $HereTerminal, $msg) 600
        if ($r.Code -eq 0) { break }
        if (($r.Out + $r.Err) -notmatch '"kind"\s*:\s*"blocked"') {
          throw "Couldn't send the $($st.Role) task to $HereTerminal ($($r.Out + $r.Err)). Is that session still open?"
        }
      }
      if (-not $askedAt) {
        $askedAt = Get-Date
        Write-Host "  your $HereAgent session ($HereTerminal) has a question open; answer it there and the task follows." -ForegroundColor Magenta
      }
      Write-Status 'waiting' $st $label $HereTerminal "Your $HereAgent session ($HereTerminal) has a question open. Answer it there; then the relay hands it the $($st.Role) task."
      if (Test-Path $stopFile) { Check-Controls }
      Start-Sleep -Seconds 10
    }
    # Codex takes a fast paste's Enter as a newline, so the task sits in its input box unsent (seen 2026-11-22).
    # A separate Enter a moment later submits it; on an already-sent (empty) input it does nothing.
    Start-Sleep -Milliseconds 1500
    [void](Invoke-Native $hcExe @('keys', $HereTerminal, 'enter') 30)
    $tab = [pscustomobject]@{ terminal = $HereTerminal }
    $entry.terminal = $HereTerminal; $entry.model = 'its own'; $entry.effort = 'its own'
  } else {
  # The selection's choice (D-034), then the quota fallbacks on top (D-027, D-029): an agent that ran out since is
  # still replaced, and near a limit the tester/judge may start one effort step lower.
  $plan = Plan-Stage ([pscustomobject]@{ Role = $st.Role; Agent = $sel.agent }) $sel.model $sel.effort
  $plan.info = @("models: $($sel.chain)  ($($sel.source))") + @($sel.info) + @($plan.info)
  $kind = $plan.agent
  $entry.agent = $plan.agent
  # 5-hour plan use before the stage (Claude/Codex): with the value after it, the prediction learns (D-029).
  $pb = if ($kind -in @('claude', 'codex')) { Plan-5h $kind } else { $null }
  $entry.planBefore = $(if ($pb) { $pb.used } else { $null })
  $L = New-AgentLaunch $plan.agent $st.Role $plan.model $plan.effort $msg $i
  $argv = $L.argv; $taskArgs = $L.taskArgs
  $entry.session = $L.session; $entry.model = $L.model; $entry.effort = $L.effort
  foreach ($nt in $plan.notes) { $entry.switches += "$(Get-Date -Format HH:mm) $nt" }
  if ($plan.notes.Count) { $entry.reason = "$($entry.reason); $($plan.notes -join '; ')" }
  Mark-OutsideChain $entry $plan.agent $i
  $entry.trial = [bool]$plan.trial
  $entry.free = Sel-IsFree $plan.agent $L.model (Get-ORModels)
  $argvJson = ConvertTo-Json -InputObject ([object[]]$argv) -Compress
  $tabName = "$i $($st.Role) - $($plan.agent)"
  $effortNote = $(if ($L.model -ne 'default') { ", model $($L.model)" } else { '' }) +
                $(if ($L.effort -ne 'default') { ", effort $($L.effort)" } else { '' })
  Write-Host "`n[$i] $($st.Role) -> $($plan.agent)$effortNote   ($label, tab '$tabName')" -ForegroundColor Yellow
  foreach ($nt in $plan.info) { Write-Host "  $nt." -ForegroundColor DarkCyan }
  foreach ($nt in $plan.notes) { Write-Host "  fallback: $nt." -ForegroundColor Magenta }
  if ($plan.notes.Count) {
    Notify-User "$name`: stage $i ($($st.Role)) uses $($plan.agent)" ($plan.notes -join '; ') $(if (($plan.notes -join ' ') -match 'last resort') { 'error' } else { 'info' })
  }
  $tabArgs = @('--folder', $Folder, '--argv', $argvJson) + $taskArgs
  try { $tab = New-RelayStageTab $script:spaceId $tabName $tabArgs }
  catch {
    # An unacknowledged command may have created a tab. Never repeat it in a different space.
    if ($_.Exception.Message -match '(?i)did not acknowledge') { throw }
    # Only if the space is really gone (closed while the relay ran): open a fresh one and retry once.
    # Any other error is real, so stop with it instead of piling up duplicate spaces.
    if (Space-Exists $script:spaceId) { throw }
    Write-Host "  Herdr space $($script:spaceId) is gone - opening a new space for '$name'." -ForegroundColor DarkGray
    $space = Herdr @('do', 'space.new', '--name', $name, '--folder', $Folder)
    $script:spaceId = [string]$space.space
    $tab = New-RelayStageTab $script:spaceId $tabName $tabArgs
  }
  # The full task goes to a file instead of the screen (D-030: a readable relay tab).
  $taskFile = Join-Path $relayDir "stage-$i.task.txt"
  try { [IO.File]::WriteAllText($taskFile, $msg, (New-Object System.Text.UTF8Encoding($false))) } catch {}
  Write-Host "  terminal $($tab.terminal) - task in .ai\relay\stage-$i.task.txt (paste it into the tab if a first-run question swallowed it)" -ForegroundColor DarkGray
  $entry.terminal = [string]$tab.terminal
  }

  $start = Get-Date; $stopNoted = $false; $pauseNoted = $false; $nudged75 = $false
  $script:stageStart = $start
  Write-Status 'running' $st $label ([string]$tab.terminal)
  $logBefore = Count-Lines (Join-Path $Folder '.ai\LOG.md')
  Reset-Watch
  $script:stageWait = ''
  # D-042 (B2): minutes spent waiting for quota don't count against the stage's time limit; they have their own cap.
  $script:stageWaitMin = 0.0; $waitAt0 = 0.0; $waitCap = $script:quotaWaitMax; $stopInWait = $false
  while (-not (Test-Path $marker)) {
    Start-Sleep -Seconds 10
    # heartbeat: 'updated' older than ~1 min = relay not running. While a stage waits for quota, the panel says so (D-037).
    if ($script:stageWait) { Write-Status 'waiting' $st $label ([string]$tab.terminal) $script:stageWait }
    else { Write-Status 'running' $st $label ([string]$tab.terminal) }
    # Plan quota ran out? Wait, switch model, or hand the stage to another agent (every mode, not only overnight).
    $newTerm = $null
    try { $newTerm = Check-StageQuota ([string]$tab.terminal) $kind $entry $st $i $msg $here }
    catch { Write-Host "  quota check failed this minute ($($_.Exception.Message)); the stage goes on." -ForegroundColor DarkGray }
    if ($newTerm) { $tab = [pscustomobject]@{ terminal = $newTerm }; $kind = $entry.agent; Write-Status 'running' $st $label $newTerm }
    # D-042 (B4): a stage that waits for quota never finishes by itself, so STOP ends it now (its work kept, WIP).
    if (Stop-EndsWait) {
      $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st 'you asked to stop while it waited for quota'
      Write-Host "  STOP while stage $i waited for quota: stage ended ($how)." -ForegroundColor Red
      $stopInWait = $true; break
    }
    if ((Test-Path $stopFile) -and -not $stopNoted) { Write-Host '  STOP requested - will stop when this stage finishes.' -ForegroundColor Red; $stopNoted = $true }
    if ((Test-Path $pauseFile) -and -not $pauseNoted) { Write-Host '  PAUSE requested - will pause when this stage finishes (delete the PAUSE file or press Resume to cancel).' -ForegroundColor Magenta; $pauseNoted = $true }
    if (-not (Test-Path $pauseFile)) { $pauseNoted = $false }
    if (Test-Path $overnightFile) { $was = [bool]$Overnight; Convert-ToOvernight; if (-not $was) { Reset-Watch; $start = Get-Date } }
    # The PC slept (lid closed): time away is neither a stall nor a timeout (2026-11-25: a tester "stalled" 6 hours).
    $gap = ((Get-Date) - $script:watch.tick).TotalMinutes
    if ($gap -gt 5) {
      Write-Host "  the PC was asleep or busy for ~$([int]$gap) min; this stage's timers start again." -ForegroundColor DarkGray
      $script:watch.changed = Get-Date; $start = $start.AddMinutes($gap)
      if ($script:watch.limitSince) { $script:watch.limitSince = $script:watch.limitSince.AddMinutes($gap) }   # nor a quota wait (D-042)
    }
    $script:watch.tick = Get-Date
    # D-042 (B2): working time = time since the start minus quota waits (2026-12-02/03: the 120-min limit never fired
    # for a stage that "waited" 8 hours, and fired after 346 min for another).
    $clk = Stage-Clock $start $waitAt0 $waitCap
    $waited = $clk.waited; $worked = $clk.worked
    $entry.waitedMin = [math]::Round($waited, 1)
    if ($clk.waitOver) {
      $wq = "it waited $([int]$waited) min for quota (quotaWaitMaxMinutes $($script:quotaWaitMax)) and nobody could take it over$(if ($script:watch.lastWhy) { " ($($script:watch.lastWhy))" })"
      if ($Overnight) {
        $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st $wq
        Write-Host "  stage ${i}: $wq; moving on ($how)." -ForegroundColor DarkYellow
        Notify-User "$(Split-Path $Folder -Leaf): stage $i ended after waiting for quota" "$($st.Role): $wq. Its work is kept ($how)." 'warning' ([string]$tab.terminal)
        break
      }
      $qText = "Stage $i has waited $([int]$waited) min for quota and nobody can take it over. [w]ait $($script:quotaWaitMax) min more / [n]ext stage (stops this agent, keeps its work) / [q]uit"
      Notify-User "$(Split-Path $Folder -Leaf): stage $i waits for quota" $qText 'warning' ([string]$env:HC_TERMINAL_ID)
      Write-Status 'waiting' $st $label ([string]$tab.terminal) $qText
      $ans = Read-Choice "  $qText" 'n'
      if ($ans -eq 'q') { Write-Status 'stopped'; Write-Host 'Stopped. Agents keep running in their tabs.'; Show-Summary; exit 1 }
      if ($ans -ne 'w') {
        $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st "you chose the next stage after it waited $([int]$waited) min for quota"
        Write-Host "  moving on to the next stage ($how)." -ForegroundColor DarkYellow; break
      }
      $waitCap = $waited + $script:quotaWaitMax
    }
    # D-039: executors that hit the time limit used to leave everything uncommitted (2026-11-27: two 120-min stages,
    # nothing committed, each round ~3 hours). At 75 % of the limit: commit now.
    $nudgeRoles = @(Sel-Of 'commitNudgeRoles' @('executor'))
    if (-not $nudged75 -and -not $here -and -not $script:watch.limit -and [bool](Role-Has $st.Role 'commitNudge') -and (Role-InList $st.Role (Role-Kind $st.Role) @($nudgeRoles)) -and $TimeoutMin -gt 0 -and $worked -ge 0.75 * $TimeoutMin) {
      $left = [int]($TimeoutMin - $worked)
      # D-042 (B3): not typed while a menu is open; tried again next time round.
      if (Send-Nudge ([string]$tab.terminal) ("Time is nearly up: about $left of $TimeoutMin minutes left for this stage. Commit what you have now (work in progress is fine). " +
          "If you can't finish in the time left, write the stage marker .ai/relay/stage-$i.done now and list what is unfinished in HANDOFF.md and the task's Notes.") $entry $kind $i '75 % commit nudge') {
        $nudged75 = $true
        $entry.switches += "$(Get-Date -Format HH:mm) 75 % of the stage time: asked to commit now"
        Write-Host "  stage $i is at 75 % of its $TimeoutMin min: asked the agent to commit now." -ForegroundColor DarkYellow
      }
    }
    # The run's OpenRouter budget (D-034): a paid OpenCode stage over the stage cap, or over what the run may still
    # spend, is handed to a plan agent (seen 2026-11-25: GLM-5.3 as executor spent ~$1.80 in an hour).
    if ($kind -eq 'opencode' -and -not $here -and -not $entry.free -and -not $entry.budgetStop -and $entry.usage -and $null -ne $entry.usage.cost) {
      $c = [double]$entry.usage.cost; $cap = [double](Sel-Budget 'runCapUsd' 3.0); $scap = [double](Sel-Budget 'stageCapUsd' 1.5)
      if ($c -ge $scap -or ($script:spend.openrouter + $c) -ge $cap) {
        $entry.budgetStop = $true
        $why = if ($c -ge $scap) { "this stage reached the OpenRouter stage cap ($('{0:N2}' -f $c) of `$$scap)" } else { "the run's OpenRouter budget (`$$cap) is reached" }
        Write-Host "  $why." -ForegroundColor Magenta
        $p = Pick-Replacement $st $entry $true
        if ($p) {
          $newTerm = Start-Takeover ([string]$tab.terminal) $kind $entry $st $i $msg $p $why
          $tab = [pscustomobject]@{ terminal = $newTerm }; $kind = $entry.agent; Write-Status 'running' $st $label $newTerm
        } else { Write-Host '  no plan agent can take over now: the stage goes on.' -ForegroundColor DarkYellow }
      }
    }
    # Stall watchdog (overnight always; daytime too since D-034, never on your own session): nudge once, then hand the
    # stage to the next candidate; at night with nobody left to take it, give up on it.
    if ($Overnight -or -not $here) {
      if ((Watch-Stage ([string]$tab.terminal) $kind $i $st $label) -eq 'stuck') {
        $entry.stalled = $true
        $p = if (-not $here) { Pick-Replacement $st $entry $false } else { $null }
        if ($p) {
          $newTerm = Start-Takeover ([string]$tab.terminal) $kind $entry $st $i $msg $p "it made no progress for $(Stall-Minutes $st.Role) minutes, even after a nudge"
          $tab = [pscustomobject]@{ terminal = $newTerm }; $kind = $entry.agent; Write-Status 'running' $st $label $newTerm
          continue
        }
        if ($Overnight) {
          $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st 'it was stuck and nobody could take it over'
          Write-Host "  nobody can take stage $i over: moving on ($how)." -ForegroundColor DarkYellow; break
        }
        if (-not $entry.stuckNoted) {
          $entry.stuckNoted = $true
          Write-Host "  stage $i is stuck and no other agent can take it: look at its tab (the timeout question follows)." -ForegroundColor Magenta
          Notify-User "$(Split-Path $Folder -Leaf): stage $i is stuck" "The $($st.Role) ($kind) made no progress, even after a nudge." 'error' ([string]$tab.terminal)
        }
      }
    }
    if ($Overnight) {
      # Nobody to ask: the watchdog above nudges a stuck agent and hands it on; plan limits are waited out (up to
      # quotaWaitMaxMinutes, above), and the stage limit counts working time only (D-042).
      if ($worked -ge $TimeoutMin) {
        $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st "it ran $TimeoutMin min (the stage limit)"
        Write-Host "  stage $i ran $TimeoutMin min: moving on (overnight; $how)." -ForegroundColor DarkYellow; break
      }
      continue
    }
    if ($worked -ge $TimeoutMin) {
      $qText = "Stage $i has run $TimeoutMin min without finishing. [w]ait more / [n]ext stage (stops this agent) / [q]uit"
      Write-Status 'waiting' $st $label ([string]$tab.terminal) $qText   # the panel shows the question, not 'Not responding'
      $ans = Read-Choice "  $qText" 'w'   # switched to overnight while asking: keep waiting, the watchdog takes over
      if ($ans -eq 'q') { Write-Status 'stopped'; Write-Host 'Stopped. Agents keep running in their tabs.'; Show-Summary; exit 1 }
      if ($ans -eq 'n') {
        $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st 'you chose the next stage'
        Write-Host "  moving on to the next stage ($how)." -ForegroundColor DarkYellow; break
      }
      $start = Get-Date; $waitAt0 = $waited; $script:watch.tick = Get-Date; $script:watch.changed = Get-Date
    }
  }
  # @() outside the if: an if-expression unrolls a one-line file to a plain string, and [0] was then its first letter
  # ("done by c" instead of the signature).
  $lines = @(if (Test-Path $marker) { Get-Content $marker } else { '(skipped)' })
  $who = ([string]$lines[0]).Trim()
  $extra = ''
  if ($testAsk -and $lines.Count -ge 2) {
    $tr = ($lines | Select-Object -Skip 1) -join ' '
    $entry.testResult = if ($tr -match '\bFAIL\b') { 'FAIL' } elseif ($tr -match '\bPASS\b') { 'PASS' } else { '' }
    if ($entry.testResult) { $extra = "  |  tests: $($entry.testResult)" }
  }
  if ($testAsk -and (Test-Path $marker)) {
    $script:job.roundTesters += ,@{ agent = $entry.agent; model = [string]$entry.model; free = [bool]$entry.free; result = $entry.testResult; n = $i; role = [string]$st.Role; roleKind = [string](Role-Kind $st.Role) }
    if ($entry.free) { $script:job.roundTesterFree = $true }
  }
  if ($st.Role -eq $script:judgeRole) {
    $all = $lines -join ' '
    $script:verdict = if (($all -match 'APPROVED') -and ($all -notmatch 'CHANGES_REQUESTED')) { 'APPROVED' } else { 'CHANGES_REQUESTED' }
    $extra = "  |  verdict: $($script:verdict)"
    # A tester that said PASS in a round the judge failed missed something (D-034): noted for the model report and
    # the selection (2 misses in 30 days = left out of automatic picks here); this task's next testers are escalated.
    if ($script:verdict -eq 'CHANGES_REQUESTED') {
      foreach ($t in @($script:job.roundTesters | Where-Object { $_.result -eq 'PASS' })) {
        $script:job.testerEscalate = $true
        $script:job.missedModels += "$($t.agent):$($t.model)"
        try {
          $row = [ordered]@{ at = (Get-Date).ToString('o'); project = (Split-Path $Folder -Leaf); relay = $script:relayStart.ToString('o'); task = [string]$entry.task; stage = $t.n
                             agent = $t.agent; model = $t.model; free = $t.free; judgeStage = $i; role = [string]$t.role; roleKind = [string]$t.roleKind }
          [IO.File]::AppendAllText((Join-Path $script:usageDir 'tester-misses.jsonl'), (($row | ConvertTo-Json -Compress) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
        } catch {}
        Write-Host "  the check role in stage $($t.n) ($($t.agent) $($t.model)) said PASS, but the $($script:judgeRole) asked for changes: the next check role is escalated." -ForegroundColor Magenta
      }
    }
  }
  $added = (Count-Lines (Join-Path $Folder '.ai\LOG.md')) - $logBefore
  # Did the agent follow the protocol? A LOG line, a signature like "codex-cli/gpt-6", its own commit(s).
  $entry.logLines = [int][math]::Max(0, $added)
  $entry.sigOk = ($who -match '^[a-z]+(-[a-z]+)?/[\w.:\-]+')
  if ($headBefore) {
    try {
      $rc = Invoke-Native (Get-Command git | Select-Object -First 1).Source @('-C', $Folder, 'rev-list', '--count', "$headBefore..HEAD") 30
      if ($rc.Code -eq 0) { $entry.commits = [int]$rc.Out.Trim() }
    } catch {}
  }
  $entry.state = $(if (Test-Path $marker) { 'done' } else { 'skipped' })
  # An Antigravity stage that finished on a model: that model's group clearly has quota (D-037).
  if ($entry.state -eq 'done' -and -not $here) { Mark-TabDone ([string]$tab.terminal) $i $st.Role ([string]$entry.agent) }   # D-039 (bug 4)
  # D-041: agents that stay open after their stage (OpenCode) are ended once it is done, before the next stage starts.
  if ($entry.state -eq 'done' -and -not $here -and ([string]$entry.agent) -in @(Default-Of 'endAgentsAfterDone' @('opencode'))) {
    $wait = if ($entry.agent -eq 'opencode') { [int](Default-Of 'opencodeDoneGraceSeconds' 30) + 20 } else { 5 }
    $endNote = End-DoneAgent ([string]$tab.terminal) $wait
    if ($endNote) { $entry.switches += "$(Get-Date -Format HH:mm) $endNote" }
  }
  if ($entry.state -eq 'done' -and $kind -eq 'antigravity') {
    $ms = Model-Short 'antigravity' $(if ($entry.model -and $entry.model -ne 'default') { [string]$entry.model } else { $script:agyDefaultRaw })
    [void](Clear-Quota (Quota-Key 'antigravity' $ms))
  }
  # A finished stage without a LOG line (OpenCode models skip it most): the relay writes one for it and commits only
  # LOG.md, so the shared record stays complete. Stats keep logLines = 0 (logFilled marks it): compliance stays honest.
  if ($entry.state -eq 'done' -and $entry.logLines -le 0) {
    try {
      $logPath = Join-Path $Folder '.ai\LOG.md'
      $sig = $(if ($entry.sigOk) { ($who -split '\s')[0] } else { "$kind" })
      $tid = $(if ($entry.task) { [string]$entry.task } else { '-' })
      $line = "{0} | {1} | {2} | {3} | stage {4} done; LOG line added by relay (agent skipped it)" -f (Get-Date).ToString('yyyy-MM-dd HH:mm'), $sig, $st.Role, $tid, $i
      $txt = ''; if (Test-Path $logPath) { $txt = [IO.File]::ReadAllText($logPath) }
      if ($txt -and -not $txt.EndsWith("`n")) { $line = "`n" + $line }
      [IO.File]::AppendAllText($logPath, $line + "`n", (New-Object System.Text.UTF8Encoding($false)))
      $entry.logFilled = $true
      $gitExe = (Get-Command git | Select-Object -First 1).Source
      $null = Invoke-Native $gitExe @('-C', $Folder, 'add', '--', '.ai/LOG.md') 30
      $null = Invoke-Native $gitExe @('-C', $Folder, 'commit', '--author=ai-relay <ai@localhost>', '-m', "[ai-relay] ${tid}: LOG line for stage $i ($sig)", '--', '.ai/LOG.md') 30
      Write-Host "  no LOG line from the agent: the relay added one." -ForegroundColor DarkYellow
    } catch { Write-Host "  could not add the missing LOG line ($($_.Exception.Message))." -ForegroundColor DarkGray }
  }
  # A finished stage must not leave servers or test runs behind for the next one (a skipped stage may still be working).
  # ForEach-Object unrolls the list the function returns (else 'cleaned' becomes [[...]] and looks non-empty).
  # D-038: also after a stage the relay gave up on (its agent is stopped by now), not only after a finished one.
  if (-not $here) { $entry.cleaned = @(Stop-StageLeftovers ([string]$tab.terminal) $script:stageStart | ForEach-Object { $_ }) }
  $entry.finished = (Get-Date).ToString('o')
  $entry.minutes = [math]::Round(((Get-Date) - $script:stageStart).TotalMinutes, 1)
  $entry.by = $who
  if ($st.Role -eq $script:judgeRole) { $entry.verdict = $script:verdict }
  $entry.usage = Stage-Usage $entry
  if ($null -ne $entry.planBefore -and $entry.agent -in @('claude', 'codex')) {
    $script:usage = Get-PlanUsage; $script:usageAt = Get-Date
    $pa = Plan-5h $entry.agent
    # A window that reset during the stage gives a lower value: no usable measure then.
    $entry.planAfter = $(if ($pa -and $pa.used -ge $entry.planBefore) { $pa.used } else { $null })
  }
  Write-StageStats $entry   # the model report's raw data (D-028)
  # What the run spent (D-034): every recorded cost, and the OpenRouter share that is real money.
  if ($entry.usage) {
    if ($null -ne $entry.usage.cost) {
      $script:spend.all += [double]$entry.usage.cost
      if ($entry.agent -eq 'opencode' -and -not $entry.free) { $script:spend.openrouter += [double]$entry.usage.cost }
    }
    if ($entry.usage.tokens) { $script:spend.tokens += [int64]$entry.usage.tokens }
  }
  $script:usageAt = [datetime]::MinValue   # refresh plan usage now
  Write-Status 'running' $st $label ([string]$tab.terminal)
  $costNote = if ($entry.usage -and $null -ne $entry.usage.cost) { "  |  `${0:N2}" -f [double]$entry.usage.cost } else { '' }
  Write-Host ("  done by {0}  |  {1} new LOG line(s)  |  {2:N0} min{3}{4}" -f $who, $added, ((Get-Date) - $start).TotalMinutes, $costNote, $extra) -ForegroundColor Green
  Close-StageTab $entry ([string]$tab.terminal)   # D-048: its agent's memory is freed now, not when the run ends
  if ($stopInWait) { Check-Controls }   # D-042 (B4): STOP ended a quota wait: the relay stops now, status 'stopped'
}
# D-037: a stage running on an agent its task's chain doesn't name is flagged (status.json, stats, night report) and
# you are told, so a substitution never shows up only in git history.
function Mark-OutsideChain($entry, [string]$agent, [int]$i) {
  $chain = @($entry.chainAgents | Where-Object { $_ })
  if (-not $chain.Count -or $agent -in $chain -or $entry.outsideChain) { return }
  $entry.outsideChain = $true
  $msg = "stage $i ($($entry.role)) runs on $agent, outside its task's chain ($($chain -join ', ')): $($entry.reason)"
  Write-Host "  NOTE: $msg" -ForegroundColor Magenta
  Notify-User "$(Split-Path $Folder -Leaf): $($entry.role) on $agent" $msg 'warning' ([string]$entry.terminal)
}
# D-037: no allowed agent can take the stage now (all out, the rest denied or the chain is final): wait visibly and
# continue by itself as soon as one fits (quota back, a 'relay switch', or you edit the task line or profile).
function Wait-ForStage($st, $sel, [string]$label) {
  $told = $false; $since = Get-Date
  while ($true) {
    $denied = @(@(Fb-Of 'agents' @()) | ForEach-Object { [string]$_ } | Where-Object { Agent-Denied $_ } | ForEach-Object { "$_ denied by the project" })
    $reasons = @($sel.whyNot) + $denied + $(if ($script:stageFinal) { @('final chain: no fallback') } else { @() })
    $txt = "Waiting: $($st.Role)$(if ($sel.task) { " of $($sel.task)" }) has no allowed agent free ($($reasons -join '; ')). It starts by itself when one is; or use relay switch, Pause or Stop."
    Write-Status 'waiting' $st $label '' $txt
    if (-not $told) {
      $told = $true
      Write-Host "`n  $txt" -ForegroundColor Magenta
      Notify-User "$(Split-Path $Folder -Leaf): $($st.Role) is waiting" ($reasons -join '; ') 'warning' ([string]$env:HC_TERMINAL_ID)
    }
    for ($k = 0; $k -lt 6; $k++) { Start-Sleep -Seconds 10; if ((Test-Path $stopFile) -or (Test-Path $switchFile) -or (Test-Path $overnightFile)) { break } }
    Check-Controls
    $script:usageAt = [datetime]::MinValue
    $s2 = Select-StageModel $st
    if ($s2.fits) {
      Write-Host "  $(Format-Cand $s2) is free again after $([int]((Get-Date) - $since).TotalMinutes) min." -ForegroundColor DarkCyan
      $s2.fallbackWhy = ''; return $s2
    }
    $fb = Pick-Agent $st.Role ''
    if ($fb) {
      $s2.info += "$($fb.agent) takes it, by the $($fb.why)"; $s2.fallbackWhy = "$($fb.why): $($s2.whyNot -join '; ')"
      $s2.agent = [string]$fb.agent; $s2.model = [string]$fb.model; $s2.sourceShort = "fallback/$($fb.agent)"
      return $s2
    }
    $sel = $s2
  }
}
# Who takes over a running stage (stall, budget): the next candidate in its chain that fits, else the quota planner's
# choice. $noPaidOR: not a paid OpenRouter model (the budget was the reason). @{ agent; model } or $null.
# D-042: why nobody was found is kept in $script:replWhy (shown while a stage waits for quota).
function Pick-Replacement($st, $entry, [bool]$noPaidOR) {
  $script:replWhy = @()
  $chain = @(); try { $chain = Parse-Chain ([string]$entry.chain) } catch {}
  foreach ($c in $chain) {
    if ($c.agent -eq $entry.agent -and ($c.agent -ne 'opencode' -or -not $c.model -or [string]$entry.model -like "*$($c.model)*")) { continue }
    if ($c.agent -eq 'here') { continue }
    if ($noPaidOR -and $c.agent -eq 'opencode' -and -not (Sel-IsFree 'opencode' $c.model (Get-ORModels))) { continue }
    $r = Candidate-Fits $c $st.Role
    if (-not $r) { return @{ agent = $c.agent; model = $c.model; why = "next in the stage's chain: $(Format-Cand $c)" } }
    $script:replWhy += "$(Format-Cand $c): $r"
  }
  $p = Pick-Agent $st.Role $entry.agent
  if ($p -and $noPaidOR -and $p.agent -eq 'opencode' -and -not (Sel-IsFree 'opencode' $p.model (Get-ORModels))) { $p = $null }
  if (-not $p) { $script:replWhy += $(if ($script:stageFinal) { 'final chain (!): no fallback outside it' } else { 'no allowed fallback agent has quota' }) }
  return $p
}

# Waste cut (D-034): skip a build stage when the task's build is already committed and nothing was asked for since.
# Returns that task's info (skip) or $null (run). Decided once per pass, at its first build role (V5): a later build
# role (a video team's editor after its cutter) follows that decision, so the cutter's own commit never skips the editor.
function Get-BuildSkip([string]$role) {
  if ($script:round -ne 0) { return $null }
  $exempt = -not (Role-Has $role 'skipWhenDone') -or -not [bool](Sel-Of 'skipExecutorWhenDone' $true) -or $script:overrides.Contains($role)
  # A build role that runs anyway (switched, or its cap off) settles the pass: the later build roles run too (W1).
  if ($exempt) { if ((Role-Kind $role) -eq 'build' -and $null -eq $script:job.buildSkip) { $script:job.buildSkip = $false }; return $null }
  if ($null -eq $script:job.buildSkip) {
    $ti = Read-TaskInfo $Folder (Find-RunTask)
    $script:job.buildSkip = [bool]($ti -and (Test-ExecutorDone $Folder $ti $script:gitExe)); $script:job.buildSkipTask = $ti
  }
  if ($script:job.buildSkip) { return $script:job.buildSkipTask }
  return $null
}
function Run-Pass($stages, [string]$label, [string]$context) {
  $script:job.buildSkip = $null; $script:job.buildSkipTask = $null   # skip-when-done is decided once per pass (V5)
  for ($k = 0; $k -lt $stages.Count; $k++) {
    $next = if ($k + 1 -lt $stages.Count) { $stages[$k + 1].Role } else { 'next agent or the user' }
    # D-035: a Size L or high-risk task gets a refiner stage before its first build (not when the work is done already).
    if ((Role-Has $stages[$k].Role 'refinerBefore') -and $script:round -eq 0 -and -not $script:job.refined) {
      $ti = Read-TaskInfo $Folder (Find-RunTask)
      if ($ti -and (Needs-Refiner $ti.labels $script:sel) -and -not (Test-ExecutorDone $Folder $ti $script:gitExe)) {
        $script:job.refined = $true
        Write-Host "  $($ti.id) is $(@($ti.labels.size, $ti.labels.risk | Where-Object { $_ }) -join ', '): a refiner sharpens its task file first." -ForegroundColor DarkCyan
        Run-Stage ([pscustomobject]@{ Role = 'refiner'; Agent = 'claude' }) $label $stages[$k].Role $context
      }
    }
    Run-Stage $stages[$k] $label $next $context
  }
}
# One line per finished task (D-035): usage/task-outcomes.jsonl, what the daily tuner and the report learn from.
function Write-TaskOutcome([string]$id) {
  if (-not $id) { return }
  try {
    $mine = @($script:history | Where-Object { [int]$_.n -gt [int]$script:job.startN -and $_.task -eq $id })
    if (-not $mine.Count) { return }
    $ti = Read-TaskInfo $Folder $id
    $lab = if ($ti) { Team-Labels $ti.labels } else { @{ kind = ''; size = ''; risk = '' } }
    $cost = @($mine | Where-Object { $_.usage -and $null -ne $_.usage.cost } | ForEach-Object { [double]$_.usage.cost })
    $tok = @($mine | Where-Object { $_.usage -and $_.usage.tokens } | ForEach-Object { [double]$_.usage.tokens })
    $models = [ordered]@{}
    foreach ($h in $mine) { if ($h.agent -and -not $models.Contains($h.role) -and $h.state -ne 'not needed') { $models[$h.role] = "$($h.agent):$(Model-Short ([string]$h.agent) ([string]$h.model))" } }
    $rkinds = [ordered]@{}
    foreach ($h in $mine) { if ($h.role -and -not $rkinds.Contains($h.role)) { $rkinds[$h.role] = (Role-Kind $h.role) } }
    $row = [ordered]@{ at = (Get-Date).ToString('o'); project = (Split-Path $Folder -Leaf); relay = $script:relayStart.ToString('o'); task = $id
      kind = $lab.kind; size = $lab.size; risk = $lab.risk; projectType = $(if ((Get-ProjectProfile)) { [string](Get-ProjectProfile).projectType } else { '' })
      verdict = [string]$script:verdict; rounds = [int]$script:jobRounds
      approvedFirst = ($script:verdict -eq 'APPROVED' -and [int]$script:jobRounds -eq 0)
      fixLines = $(if ($script:job.fixBase) { Changed-Lines $Folder $script:job.fixBase $script:gitExe } else { 0 })
      misses = @($script:job.missedModels).Count; stalls = @($mine | Where-Object { $_.stalled }).Count
      takeovers = @($mine | ForEach-Object { @($_.switches) } | Where-Object { $_ -match 'took over' }).Count
      stages = $mine.Count; minutes = [math]::Round((@($mine | ForEach-Object { [double]$_.minutes }) | Measure-Object -Sum).Sum, 1)
      cost = [math]::Round(($cost | Measure-Object -Sum).Sum, 4); tokens = [int64](($tok | Measure-Object -Sum).Sum)
      explore = [bool]$script:job.explore; refined = [bool]$script:job.refined; models = $models; roleKinds = $rkinds }
    [IO.File]::AppendAllText((Join-Path $script:usageDir 'task-outcomes.jsonl'), (($row | ConvertTo-Json -Compress -Depth 4) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
  } catch { Write-Host "  couldn't record the task outcome ($($_.Exception.Message))." -ForegroundColor DarkGray }
}

# ---------- run ----------
# Any error that ends the relay is shown as "Stopped: <why>" in the panel, never left looking like a running relay
# that went quiet ("Not responding"). (A trap covers the whole script scope.)
trap {
  $script:fatal = $_.Exception.Message
  Write-Host "`nRelay stopped by an error: $($script:fatal)" -ForegroundColor Red
  if (Get-Command Write-Status -ErrorAction SilentlyContinue) { Write-Status 'stopped' }
  if (Get-Command Write-NightReport -ErrorAction SilentlyContinue) { Write-NightReport 'stopped by an error' }
  break
}
# ---------- 'relay explain': what each role would get, and why; starts nothing (D-034) ----------
if ($Cleanup) { exit (Invoke-RelayCleanup) }
if ($Explain) {
  $ids = if ($Tasks.Trim()) { @($Tasks -split '[,\s]+' | Where-Object { $_ }) } else { @(Find-RunTask) }
  $roles = @(); foreach ($stg in @($first) + @($loopStages)) { if ($stg -and $stg.Role -notin @($roles | ForEach-Object { $_.Role })) { $roles += $stg } }
  Write-Host "`nModel selection for '$name' (profile: run '$RunProfile', project '$(if ((Get-ProjectProfile)) { (Get-ProjectProfile).default })', global '$(Sel-Of 'profile' 'team')')" -ForegroundColor Cyan
  # D-042: your plans now (subscriptions.json + live numbers, each with its age); chains are checked against them below.
  Refresh-PlanData
  Write-Host "plans$(if (-not (Get-Subscriptions)) { ' (no subscriptions.json: only what is detected)' }):" -ForegroundColor DarkCyan
  foreach ($pl in (Plan-Lines)) { Write-Host "  $pl" -ForegroundColor DarkCyan }
  $planErrors = 0
  foreach ($id in $ids) {
    $script:currentTask = $id
    $ti = Read-TaskInfo $Folder $id
    Write-Host "`n== $(if ($id) { $id } else { 'no task (the run''s own settings)' }) ==" -ForegroundColor Cyan
    if ($ti) {
      Write-Host "  status $(if ($ti.status) { $ti.status } else { '?' }); $(if ($ti.relayLine) { $ti.relayLine.Trim() } else { 'no Relay: line' })" -ForegroundColor DarkGray
      $skr = @($roles | Where-Object { Role-Has $_.Role 'skipWhenDone' } | ForEach-Object { $_.Role })
      if ($skr.Count -and (Test-ExecutorDone $Folder $ti $script:gitExe)) { Write-Host "  $($skr -join ', '): not needed (work committed, nothing requested)" -ForegroundColor DarkCyan }
    }
    foreach ($stg in $roles) {
      $s = Select-StageModel $stg
      Write-Host ("  {0,-9} -> {1}" -f $stg.Role, (Format-Cand $s)) -ForegroundColor Yellow
      Write-Host "              chain $($s.chain); $($s.source)" -ForegroundColor DarkGray
      foreach ($nt in $s.info) { Write-Host "              $nt" -ForegroundColor DarkGray }
      if (-not $s.fits) {
        $fb = Pick-Agent $stg.Role ''
        if ($fb) { Write-Host "              nothing in the chain fits now: $($fb.agent)$(if ($fb.model) { ":$($fb.model)" }) would take it ($($fb.why)), flagged as outside the chain" -ForegroundColor Yellow }
        else { Write-Host "              nothing in the chain fits now and no allowed fallback: this stage would WAIT (and say why)" -ForegroundColor Yellow }
      }
      # D-042: the chain against your plans.
      $cands = @(); try { $cands = Parse-Chain ([string]$s.chain) } catch {}   # (a list as one object: not @())
      $chk = Test-ChainPlan $cands ([bool]$s.final) $stg.Role
      foreach ($e in $chk.errors) { Write-Host "              PLAN ERROR: $e" -ForegroundColor Red; $planErrors++ }
      foreach ($x in $chk.warnings) { Write-Host "              warning: $x" -ForegroundColor Yellow }
      if ($chk.suggest) { Write-Host "              suggestion: $($chk.suggest)" -ForegroundColor DarkCyan }
    }
  }
  if ($planErrors) { Write-Host "`n$planErrors chain member(s) name a model your plan doesn't include: the relay skips them; fix the Relay: lines or subscriptions.json." -ForegroundColor Red }
  $chkR = @($script:teamRoles | Where-Object { Role-Has $_.role 'stepDown' } | ForEach-Object { $_.role }) -join ', '
  $escR = @($script:teamRoles | Where-Object { Role-Has $_.role 'escalateOnMiss' } | ForEach-Object { $_.role }) -join ', '
  Write-Host "`nFirst round shown.$(if ($chkR) { " In fix rounds $chkR may step a model down after a small fix." })" -ForegroundColor DarkGray
  Write-Host "$(if ($escR) { "A $escR stage that passed what the $($script:judgeRole) then failed is escalated. " })Quota and budget are checked again when each stage starts." -ForegroundColor DarkGray
  exit 0
}
# A run of a few hours must not stall because the PC went to sleep (D-034; overnight runs always did this).
if ([bool](Sel-Of 'keepAwake' $true) -and -not $Overnight) { Keep-Awake }
# D-037: remember this project in usage/relays.json, so the 10-minute refresher can mark the relay 'lost' in its
# status.json if its process dies (a closed tab or space, a restart): scripts then see it too, not only the panel.
try {
  $regPath = Join-Path $script:usageDir 'relays.json'
  $reg = [ordered]@{}
  $old = Read-Json $regPath
  if ($old) { foreach ($p in $old.PSObject.Properties) { if ([datetime]$p.Value -gt (Get-Date).AddDays(-14)) { $reg[$p.Name] = [string]$p.Value } } }
  $reg[$Folder] = (Get-Date).ToString('o')
  [IO.File]::WriteAllText($regPath, ($reg | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
} catch {}
Write-Host "`nRelay for '$name'" -ForegroundColor Cyan
try { Close-OldRelayTabs } catch {}   # D-048: earlier finished relays' tabs for this project
# D-042: one line per plan (subscriptions.json + live numbers, with their age), at the start of every relay.
try { Refresh-PlanData; foreach ($pl in (Plan-Lines)) { Write-Host "  plan: $pl" -ForegroundColor DarkCyan } } catch {}
if ($script:daySkip) {
  Write-Host "  permissions: ALL agent permission checks skipped for this project ($($script:daySkipWhy)); -KeepPermissions keeps them." -ForegroundColor Yellow
}
# The weekly model report's suggestions (tools/model-report.ps1, D-028): one line, so they don't go unseen.
try {
  $mr = Read-Json (Join-Path $script:usageDir 'model-report.json')
  $real = @($mr.suggestions | Where-Object { $_ -notlike 'No relay stages recorded*' })
  if ($real.Count) { Write-Host "  model report ($(([datetime]$mr.at).ToString('dd MMM'))): $($real.Count) suggestion(s) in $(Join-Path $script:usageDir 'model-report.html')" -ForegroundColor DarkCyan }
} catch {}
if ($first.Count -gt 0) { Write-Host ("  first pass : " + (($first | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ' -> ')) }
Write-Host ("  fix loop   : " + (($loopStages | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ' -> ') + "   (max $MaxRounds rounds)")
Write-Host "  stop  : create $stopFile" -ForegroundColor DarkGray
Write-Host "  pause : create $pauseFile (delete it to continue)" -ForegroundColor DarkGray
# The project's Herdr space: the one you started the relay from if it holds only this project, else another space
# of this project's, else a new one (D-025). Stage tabs open there, never in another project's space.
$hereSpace = Get-TerminalSpace $env:HC_TERMINAL_ID
$script:spaceId = Get-ProjectSpace $Folder $name $hereSpace
if ($hereSpace -and $hereSpace -ne $script:spaceId) {
  Write-Host "  note: this tab isn't in $name's space; the stage tabs open in $name's own space." -ForegroundColor DarkYellow
}
$script:n = 0
$script:relayStart = Get-Date
$script:verdict = $null
$script:round = 0
$script:stageStart = $null

# One job: a first pass, then fix rounds while the judge asks for changes. Rounds used -> $script:jobRounds.
function Run-Job($firstStages, $loop, [string]$prefix, [string]$context) {
  $script:jobRounds = 0
  $script:verdict = $null
  # Round 0 before the first pass: in a queue, the previous task's last round must not leak into this task's first
  # pass (it would wrongly allow re-check step-downs and block the round-0 executor skip and refiner).
  $script:round = 0
  Reset-JobSel   # escalation, re-check, exploration and refiner state are per task (D-034, D-035)
  if (@($firstStages).Count -gt 0) { Run-Pass $firstStages "${prefix}first pass" $context }
  $round = 0; $script:round = 0
  while ($MaxRounds -gt 0 -and $script:verdict -ne 'APPROVED' -and $round -lt $MaxRounds) {
    $round++; $script:round = $round; $script:jobRounds = $round
    if ($AskEachRound) {
      Write-Status 'waiting' $null '' '' "${prefix}Start fix round $round of $($MaxRounds)? Answer y or n in the AI Relay tab."
      $ans = Read-Choice "`n${prefix}Start fix round $round of $($MaxRounds)? [y]es / [n]o" 'y'   # $($...): '$MaxRounds?' would read a variable named 'MaxRounds?'
      if ($ans -ne 'y') { break }
    }
    Write-Host "`n=== ${prefix}Fix round $round of $MaxRounds ===" -ForegroundColor Cyan
    # Where this round starts: its tester/judge may step down when the round's code change stays small (D-034).
    $script:job.roundBase = (Git-Out @('rev-parse', 'HEAD')).Trim(); $script:job.roundTesters = @(); $script:job.roundTesterFree = $false
    if (-not $script:job.fixBase) { $script:job.fixBase = $script:job.roundBase }
    Run-Pass $loop "${prefix}fix round $round of $MaxRounds" ($context + "Work from the latest HANDOFF and the $($script:judgeRole)'s findings (in the task file, if there is one). ")
  }
  Write-TaskOutcome (Find-RunTask)
}

# ---------- queue mode: plan into tasks, then one mini-relay per task with its own agents ----------
$builtinStrengths = [ordered]@{
  claude      = 'planning, architecture, code review, tricky logic, writing'
  codex       = 'static assets (images, icons, illustrations via image generation), scripts, tests'
  antigravity = 'app code, UI and full features, refactors'
}
function Strengths-Text {
  $s = Default-Of 'strengths' $null
  $map = [ordered]@{}
  foreach ($k in $builtinStrengths.Keys) { $map[$k] = $builtinStrengths[$k] }
  if ($s) { foreach ($p in $s.PSObject.Properties) { $map[$p.Name.ToLower()] = [string]$p.Value } }
  return (($map.GetEnumerator() | ForEach-Object { "$($_.Key) = $($_.Value)" }) -join '; ')
}
# For the planner (D-034): the profiles it may name, and the model value notes from relay-defaults.json.
function Profile-List {
  $names = @()
  $pp = Get-ProjectProfile
  foreach ($src in @($pp, $script:sel)) { if ($src -and $src.PSObject.Properties['profiles']) { $names += @($src.profiles.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') } | ForEach-Object { $n = $_.Name; $d = if ($_.Value.PSObject.Properties['_use']) { " = $($_.Value._use)" } else { '' }; "$n$d" }) } }
  if (-not $names) { return 'none defined' }
  return 'profiles: ' + (($names | Select-Object -Unique) -join '; ')
}
# What a planning stage is told about project types, task labels and what worked (D-035): the planner does the heavy
# lifting (classify the project once, split it into one-kind tasks, label each); the relay turns labels into models.
function Planner-Guide {
  $parts = @()
  $labels = Team-SelectionLabels
  $pp = Get-ProjectProfile
  $types = Sel-Of 'projectTypes' $null
  $classified = $pp -and $pp.PSObject.Properties['projectType'] -and $pp.projectType
  if ($labels) {
    if (-not $classified -and $types) {
      $list = @($types.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') } | ForEach-Object { "$($_.Name) ($($_.Value.use); usual kinds: $($_.Value.typical))" })
      $keep = if ($pp) { "(it exists with your user's rules such as deny and fallback: keep them and add the fields below) " } else { '' }
      $parts += "FIRST, as this project's .ai/relay-profile.json has no projectType yet $($keep): decide what kind of project it is and write that file (JSON) " +
                "with projectType (one of: $($list -join '; ')), complexity (S, M or L), risk (low, medium or high: high = payments, " +
                "accounts, personal data, legal claims or a live site at stake), default (the profile listed for that type: " +
                "$((@($types.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') } | ForEach-Object { "$($_.Name)=$($_.Value.profile)" })) -join ', ')), " +
                "budget {runCapUsd: $((@($types.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') } | ForEach-Object { "$($_.Name) $($_.Value.budget)" })) -join ', ')} " +
                "and why (one line). Commit it with your other files."
    } elseif ($classified) {
      $parts += "This project is a $($pp.projectType) (complexity $($pp.complexity), risk $($pp.risk)) per .ai/relay-profile.json; keep that file unless the project clearly changed."
    }
    $kinds = Sel-Of 'kinds' $null
    if ($kinds) {
      $kl = @($kinds.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') } | ForEach-Object { "$($_.Name) = $($_.Value.use)" })
      $parts += "Split the work into small tasks that each have ONE kind of work, and put assets (images, icons) in tasks of their own. " +
                "In every task file write a line 'Labels: kind=<kind>, size=<S|M|L>, risk=<low|medium|high>'. Kinds: $($kl -join '; '). " +
                "Size: S = a small change in a few files; M = one feature or page set; L = many files or a new subsystem (better split it). " +
                "Risk as above, per task. The relay picks agents and models from these labels (Codex for assets, Antigravity for UI, Claude " +
                "for copy, logic and review, cheaper models for simple checks), refines L and high-risk tasks first, and learns from results. " +
                "Write a 'Relay:' line only to override that for a real reason, and give the reason in the task's Notes. " +
                "Write acceptance criteria that can be checked one by one."
    }
  } else {
    # V11: no kind label here (selection.kinds is about code; an invented kind only gives "unknown kind" lines).
    $parts += "Split the work into small tasks that each do one thing. In every task file write a line " +
              "'Labels: size=<S|M|L>, risk=<low|medium|high>' (S = a small piece, M = one deliverable, L = many deliverables: better split it; " +
              "high risk = money, legal claims, personal data or anything published under a real name) and acceptance criteria that a " +
              "check role can verify one by one (a list a reader can tick off). The relay picks agents and models from each role's kind " +
              "and from these labels, refines L and high-risk tasks first, and learns from results. " +
              "Write a 'Relay:' line only to override that for a real reason, and give the reason in the task's Notes."
  }
  $t = Get-Tuning
  if ($t -and $t.whatWorked) {
    $ww = @($t.whatWorked | Select-Object -First 8)
    if ($ww.Count) { $parts += "What worked in past relays: $($ww -join '; ')." }
  }
  return (($parts -join ' ') + ' ')
}
function Model-ValueText {
  $v = Sel-Of 'valueNotes' $null
  if ($v) { return ([string]$v).TrimEnd('.') + '.' }
  return 'Claude Opus = best planner and reviewer; Sonnet = everyday coder and tester; Haiku = cheap checks; Fable = hardest problems only.'
}
# A task file's title and its "Relay: role=agent, ..." line (agents for this task; missing roles keep the team's).
function Read-QueueTask([string]$id) {
  $dir = Join-Path $Folder '.ai\tasks'
  $file = Get-ChildItem $dir -Filter "$id*.md" -File -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1
  if (-not $file) { throw "Queue: no task file for '$id' in .ai/tasks." }
  $lines = @(Get-Content $file.FullName -Encoding UTF8)   # 5.1 would read BOM-less UTF-8 as ANSI (garbled dashes)
  $title = ($lines | Where-Object { $_ -match '^\s*#' } | Select-Object -First 1) -replace '^\s*#+\s*', ''
  # "T-010 Static assets - status: planned" -> "Static assets"
  $title = (($title -replace '\s*[^\w\s]+\s*status\s*:.*$', '') -replace "^$([regex]::Escape($id))\b\W*", '').Trim()
  # The Relay: line (D-034: role=agent[:model][@effort], chains a|b, profile=name). Checked now, read again when the
  # task starts and before each of its stages, so edits made while the queue runs still count.
  $rl = $lines | Where-Object { $_ -match '^\W*Relay\W*:' } | Select-Object -First 1
  $parsed = @{ profile = ''; roles = [ordered]@{} }
  if ($rl) {
    try { $parsed = Parse-RelayLine $rl } catch { throw "Task ${id}'s Relay: line: $($_.Exception.Message)" }
    foreach ($k in $parsed.roles.Keys) {
      foreach ($s in @($parsed.roles[$k])) {
        if ($s.agent -eq 'here' -and -not $HereTerminal) { throw "Task $id gives $k to 'here', but no -HereTerminal was passed." }
        if ($s.agent -and $s.agent -ne 'here' -and $s.model -and -not (Sel-ModelFits $s.agent $s.model)) { throw "Task ${id}: '$($s.model)' isn't a $($s.agent) model ($k)." }
      }
    }
    if ($parsed.profile -and -not (Find-Profile $parsed.profile (Get-ProjectProfile) $script:sel)) { Write-Host "  note: $id asks for profile '$($parsed.profile)', which isn't defined." -ForegroundColor DarkYellow }
  }
  $stages = @()
  foreach ($ls in $loopStages) {
    $first1 = $null
    if ($parsed.roles.Contains($ls.Role)) { foreach ($s in @($parsed.roles[$ls.Role])) { if ($s.agent) { $first1 = $s; break } } }
    $stages += [pscustomobject]@{ Role = $ls.Role; Agent = $(if ($first1) { $first1.agent } else { $ls.Agent }) }
  }
  # What each role would get (before quota and budget are checked), for the queue list and the panel.
  # The full task info (with its Labels), so the list shows what the kind matrix will pick (D-035).
  $ti = Read-TaskInfo $Folder $id
  if (-not $ti) { $ti = @{ relayLine = [string]$rl; id = $id } }
  $script:stageTask = $ti   # deny rules depend on the task's kind (D-037)
  $layers = Get-SelLayers $ti
  $shown = foreach ($st in $stages) {
    $tr = $script:teamRoles | Where-Object { $_.role -eq $st.Role } | Select-Object -First 1
    $res = Resolve-Role $st.Role $layers @{ agent = [string]$st.Agent; effort = $(if ($tr -and $tr.effort -ne 'default') { [string]$tr.effort } else { '' }) } (Sel-Of 'agentModels' $null) (Role-Keys $st.Role (Role-Kind $st.Role))
    "$($st.Role)=$((@($res.candidates | Where-Object { -not (Agent-Denied $_.agent) }) | ForEach-Object { Format-Cand $_ }) -join '|')"
  }
  return [ordered]@{ id = $id; title = $(if ($title) { $title } else { $id }); file = $file.Name
                     agents = ($shown -join ', '); stages = $stages
                     # What the task file itself says (a live switch changes 'agents' but is not an edit of the file).
                     src = "$rl|$(if ($ti.labels) { "$($ti.labels.kind)/$($ti.labels.size)/$($ti.labels.risk)" })"
                     state = 'pending'; verdict = ''; rounds = 0 }
}
function Load-Queue([string[]]$ids) {
  $script:queueList.Clear()
  foreach ($id in $ids) { $t = Read-QueueTask $id; [void]$script:queueList.Add($t) }
}
function Show-Queue {
  Write-Host "`nQueue ($($script:queueList.Count) tasks, one at a time):" -ForegroundColor Cyan
  $k = 0
  foreach ($t in $script:queueList) { $k++; Write-Host ("  {0}. {1}  {2}`n       {3}" -f $k, $t.id, $t.title, $t.agents) }
}
function Test-QueueApproval($task) {
  $taskPath = Join-Path (Join-Path $Folder '.ai\tasks') $task.file
  $record = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
  if ($record -notmatch '(?im)^#\s+[^\r\n]*\bstatus:\s*done\s*$') { return $false }
  $reviews = [regex]::Matches($record, '(?im)^#{3,6}\s+Review[^\r\n]*\|\s*(APPROVED|CHANGES_REQUESTED)\s*\r?$')
  return $reviews.Count -gt 0 -and $reviews[$reviews.Count - 1].Groups[1].Value -eq 'APPROVED'
}

function Wait-QueueApproval($task) {
  # Keep the heartbeat alive and leave later tasks pending until there is a recorded approval.
  $why = "$($task.id) needs $($script:judgeRole) approval. Record approval in its task file, then Resume. Stop ends this run."
  New-Item -ItemType File -Path $pauseFile -Force | Out-Null
  Write-Host "  PAUSED: $why" -ForegroundColor Magenta
  Write-Status 'paused' $null '' '' $why
  Write-NightReport "paused awaiting $($task.id) approval" -IncludeCurrentQueue
  while ($true) {
    if (Test-Path -LiteralPath $stopFile) { Check-Controls }
    if ($Overnight -and (Get-Date) -ge $script:untilAt) { return $false }
    if (-not (Test-Path -LiteralPath $pauseFile)) {
      if (Test-QueueApproval $task) {
        $script:verdict = 'APPROVED'
        $task.verdict = 'APPROVED'
        $task.state = 'done'
        return $true
      }
      Write-Host "  Still paused: $why" -ForegroundColor Yellow
      New-Item -ItemType File -Path $pauseFile -Force | Out-Null
    }
    Write-Status 'paused' $null '' '' $why
    Start-Sleep -Seconds 10
  }
}

function Run-Queue {
  $qFile = Join-Path $relayDir 'queue.txt'
  if ($Tasks.Trim()) {
    $ids = @($Tasks -split '[,\s]+' | Where-Object { $_ })
  } else {
    $planners = @($first | Where-Object { Role-Has $_.Role 'queuePlanner' })
    if (-not $planners) { throw "Queue mode needs a planning role (a 'once' role) in team '$Team', or -Tasks T-xxx,T-yyy." }
    if (Test-Path $qFile) { Remove-Item $qFile -Force }
    $loopRoles = ($loopStages | ForEach-Object { $_.Role }) -join ', '
    $ctx = "QUEUE MODE: this goal is big, so split it into small tasks that one relay each can finish (one deliverable per task, " +
           "e.g. static assets in one task, app code in another). Write each as .ai/tasks/T-xxx.md per the protocol, with its " +
           "Labels line (see above): the relay picks each role's agent and model ($loopRoles) from it. Only to override that, add " +
           "a line 'Relay: role=agent:model@effort, ...' (agents claude, codex, antigravity, opencode; or 'Relay: profile=<name>', " +
           "$(Profile-List)), with the reason in Notes. Agents' strengths: $(Strengths-Text). Model value: $(Model-ValueText) " +
           "Then write the task ids in the order to run them (dependencies first), one per line, to .ai/relay/queue.txt " +
           "(that folder is not committed). "
    Run-Pass $planners 'planning the queue' $ctx
    if (-not (Test-Path $qFile)) { throw "The planner didn't write .ai/relay/queue.txt, so there is no queue to run." }
    $ids = @(Get-Content $qFile | ForEach-Object { ($_ -replace '^[\s\-\*\d\.\)]+', '').Trim() } | Where-Object { $_ -match '^[A-Za-z]+-\d+' } |
             ForEach-Object { ($_ -split '\s')[0] })
  }
  if (-not $ids) { throw 'The queue is empty.' }
  # You approve the queue (and may edit the Relay: lines in the task files) before any task starts.
  # Overnight: nobody is there; the queue starts as planned (you approved overnight mode itself).
  while ($true) {
    Load-Queue $ids
    Show-Queue
    # D-042: every task's chains against your plans, before the queue starts.
    $savedJob = $script:job; $savedTask = $script:currentTask; $errs = 0
    try {
      foreach ($t in $script:queueList) {
        $script:currentTask = $t.id; Reset-JobSel; $script:job.explore = $false
        $roles = @(); foreach ($stg in @($t.stages)) { if ($stg -and $stg.Role -notin @($roles | ForEach-Object { $_.Role })) { $roles += $stg } }
        $errs += Show-ChainPlanChecks $roles "  $($t.id) "
      }
    } catch { Write-Host "  (plan check skipped: $($_.Exception.Message))" -ForegroundColor DarkGray }
    $script:job = $savedJob; $script:currentTask = $savedTask
    if ($errs) { Write-Host "  $errs chain member(s) name a model your plan doesn't include: the relay skips them (fix the Relay: lines or subscriptions.json)." -ForegroundColor Red }
    if ($Overnight) { Write-Host '  overnight: starting the queue as planned.' -ForegroundColor DarkGray; break }
    Write-Status 'waiting' $null '' '' "Queue ready: $($script:queueList.Count) tasks. Check it in the AI Relay tab: y = start, r = re-read after editing the task files' Relay: lines, q = quit."
    $a = (Read-Choice "`nStart this queue? [y]es / [r]e-read task files / [q]uit" 'y').Trim().ToLower()
    if ($a -eq 'y') { break }
    if ($a -eq 'q') { Write-Status 'stopped'; Write-Host 'Queue not started.'; Show-Summary; exit 0 }
  }
  $k = 0
  foreach ($t in $script:queueList) {
    $k++
    if ($Overnight -and (Get-Date) -ge $script:untilAt) {
      Write-Host "  overnight: it's past $($script:untilAt.ToString('HH:mm')); not starting $($t.id) or later tasks." -ForegroundColor DarkYellow
      foreach ($r in $script:queueList) { if ($r.state -eq 'pending') { $r.state = 'not started (time)' } }; break
    }
    $script:currentTask = $t.id
    # Read the task file again now (D-034): its Relay: line may have changed since the queue was approved.
    try {
      $fresh = Read-QueueTask $t.id
      if ($fresh.src -ne $t.src) { Write-Host "  $($t.id)'s Relay:/Labels: lines changed since the queue was read: now $($fresh.agents)" -ForegroundColor DarkCyan }
      $t.stages = $fresh.stages; $t.agents = $fresh.agents; $t.title = $fresh.title; $t.src = $fresh.src
    } catch { Write-Host "  couldn't read $($t.id) again ($($_.Exception.Message)); using what was read before." -ForegroundColor DarkYellow }
    $t.state = 'running'
    Write-Host "`n##### Task $k of $($script:queueList.Count): $($t.id) $($t.title)   ($($t.agents))" -ForegroundColor Cyan
    $ctx = "This relay works through a queue of tasks. Your task now is $($t.id) (.ai/tasks/$($t.file)): work only on that task. "
    $null = Run-Job $t.stages $t.stages "$($t.id): " $ctx
    $t.rounds = $script:jobRounds
    $t.verdict = $(if ($script:verdict) { $script:verdict } else { '' })
    $t.state = $(if ($script:verdict -eq 'APPROVED') { 'done' } else { 'not approved' })
    if ($t.state -ne 'done' -and $PauseOnUnapproved) {
      if (-not (Wait-QueueApproval $t)) {
        $script:queueHeld = $true
        return
      }
    }
    elseif ($t.state -ne 'done' -and $k -lt $script:queueList.Count -and $Overnight) {
      Write-Host "  overnight: $($t.id) was not approved; going on with the next task (it's listed in the morning report)." -ForegroundColor DarkYellow
    }
    elseif ($t.state -ne 'done' -and $k -lt $script:queueList.Count) {
      Write-Status 'waiting' $null '' '' "$($t.id) was not approved after $($t.rounds) fix round(s). n = go on with the next task, q = stop the queue."
      $a = (Read-Choice "`n$($t.id) was not approved. [n]ext task anyway / [q]uit" 'n').Trim().ToLower()
      if ($a -ne 'n') { foreach ($r in $script:queueList) { if ($r.state -eq 'pending') { $r.state = 'skipped' } }; break }
    }
  }
  $script:currentTask = ''
}

# ---------- overnight: pre-flight (while you're still there), own branch, keep the PC awake ----------
function Codex-Trusts([string]$dir) {
  $cfg = Join-Path $HOME '.codex\config.toml'
  if (-not (Test-Path $cfg)) { return $false }
  $want = $dir.TrimEnd('\').ToLower()
  foreach ($m in [regex]::Matches((Get-Content $cfg -Raw), "(?m)^\[projects\.'([^']+)'\]\s*\r?\ntrust_level\s*=\s*`"trusted`"")) {
    if ($m.Groups[1].Value.TrimEnd('\').ToLower() -eq $want) { return $true }
  }
  return $false
}
# git's stdout (stderr ignored), run safely in the project folder.
function Git-Out([string[]]$gitArgs) {
  $gitExe = (Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1).Source
  if (-not $gitExe) { return '' }
  $r = Invoke-Native $gitExe (@('-C', $Folder) + $gitArgs) 60
  return [string]$r.Out
}
function Start-Overnight {
  Write-Host "`n== Overnight pre-flight ==" -ForegroundColor Cyan
  $script:nightStart = Get-Date
  $problems = @()
  $isGit = $false
  $isGit = ((Git-Out @('rev-parse', '--is-inside-work-tree')).Trim() -eq 'true')
  if (-not $isGit) { throw "Overnight needs a git repository (the night's work goes on its own branch). Run 'git init' in $Folder first." }
  $dirty = @((Git-Out @('status', '--porcelain')) -split "`r?`n" | Where-Object { $_ -and $_ -notmatch '\.ai/relay/' })
  $script:nightBranch = 'relay/overnight-' + (Get-Date).ToString('yyyyMMdd-HHmm')
  $script:nightBase = (Git-Out @('rev-parse', '--short', 'HEAD')).Trim()
  Write-Host "  branch    : new branch $($script:nightBranch) from $($script:nightBase) (never pushed; review it in the morning)"
  if ($dirty) { Write-Host "  note      : $($dirty.Count) uncommitted change(s) come along onto that branch: $((($dirty | Select-Object -First 5) -join '; '))" -ForegroundColor Yellow }
  Write-Host "  runs      : $(Night-LimitText)"
  Write-Host "  stages    : interrupted after $TimeoutMin min; nudged after $($script:stallMin) min without progress, skipped if still stuck"
  Write-Host "  agents    : $(if ($script:skipPerms) { 'ALL PERMISSION CHECKS SKIPPED (claude, codex: no sandbox, antigravity)' } else { 'their normal permission modes' })"
  foreach ($k in @('claude', 'codex', 'agy')) { if (-not (Get-Command $k -ErrorAction SilentlyContinue)) { $problems += "$k is not installed or not on PATH" } }
  if (-not (Codex-Trusts $Folder)) {
    Write-Host "  codex     : this folder isn't trusted in Codex yet, so Codex would stop at 'Trust this folder?' tonight." -ForegroundColor Yellow
    if ((Read-Host '  Mark it trusted in ~/.codex/config.toml now? y/n [y]') -ne 'n') {
      Add-Content -Path (Join-Path $HOME '.codex\config.toml') -Value "`n[projects.'$($Folder.TrimEnd('\'))']`ntrust_level = `"trusted`"" -Encoding UTF8
      Write-Host '  codex     : trusted.' -ForegroundColor Green
    } else { $problems += "Codex isn't trusted here: a Codex stage would wait at its trust question" }
  } else { Write-Host '  codex     : folder trusted' }
  # D-042: one line per plan, fresh numbers with their age (stale ones show as ?%, not as current).
  Refresh-PlanData
  $pls = @(Plan-Lines)
  Write-Host "  usage now : $($pls[0])"
  foreach ($pl in @($pls | Select-Object -Skip 1)) { Write-Host "              $pl" }
  Write-Host "              Limits hit at night: the stage's chain takes over, else it waits up to $($script:quotaWaitMax) min, then ends (WIP) and the next goes on."
  Write-Host '  windows   : the relay keeps the PC awake while it runs. Keep it on power; set Windows Update active hours to cover the night.' -ForegroundColor DarkGray
  Write-Host '  you       : watch or step in any time (type in any stage tab; Pause/Stop in the AI Project panel).' -ForegroundColor DarkGray
  foreach ($p in $problems) { Write-Host "  PROBLEM   : $p" -ForegroundColor Red }
  Write-Status 'waiting' $null '' '' 'Overnight pre-flight: check it in the AI Relay tab and answer y to start the night.'
  if ((Read-Host "`nStart the overnight run? y/n [y]") -eq 'n') { Write-Status 'stopped'; Write-Host 'Not started.'; exit 0 }
  # Invoke-Native, not '& git': git prints normal progress on stderr, which Windows PowerShell 5.1 with
  # ErrorActionPreference Stop turns into a fatal error ("Switched to a new branch ..." stopped the first test run).
  $gs = Invoke-Native (Get-Command git | Select-Object -First 1).Source @('-C', $Folder, 'switch', '-c', $script:nightBranch) 60
  if ($gs.Code -ne 0) { throw "Couldn't create branch $($script:nightBranch): $($gs.Err.Trim())" }
  Write-Host "  $($gs.Err.Trim())"
  # Keep Windows from sleeping while this process runs (ES_CONTINUOUS | ES_SYSTEM_REQUIRED); ends with the process.
  try {
    Add-Type -Namespace RelayNight -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);' -ErrorAction Stop
    [void][RelayNight.Power]::SetThreadExecutionState([uint32]2147483649)
  } catch { Write-Host "  couldn't keep the PC awake: $($_.Exception.Message)" -ForegroundColor Yellow }
  $script:nightStart = Get-Date
  Write-Host "  overnight run started on branch $($script:nightBranch)." -ForegroundColor Green
}
# The morning report: .ai/relay/overnight-report.md (not committed).
function Write-NightReport([string]$how, [switch]$IncludeCurrentQueue) {
  if (-not $Overnight -or -not $script:nightBranch) { return }
  try {
    $L = @("# Overnight relay report: $name", '',
      "- Branch: ``$($script:nightBranch)`` from ``$($script:nightBase)`` (not pushed). Review: ``git log $($script:nightBase)..$($script:nightBranch)``",
      "- Ran: $($script:nightStart.ToString('ddd dd MMM HH:mm')) to $((Get-Date).ToString('ddd dd MMM HH:mm')), cycles: $($script:cycle), ended: $how",
      "- Goal: $($script:firstGoal)", '')
    $reportTasks = @($script:allTasks)
    if ($IncludeCurrentQueue) { $reportTasks += @($script:queueList) }
    if ($reportTasks.Count) {
      $L += '## Tasks', '', '| Task | State | Verdict | Fix rounds | Agents |', '|---|---|---|---|---|'
      foreach ($t in $reportTasks) { $L += "| $($t.id) $($t.title) | $($t.state) | $($t.verdict) | $($t.rounds) | $($t.agents) |" }
      $L += ''
    }
    $L += '## Stages', '', '| # | Task | Role | Agent | Model | State | Min | Why this agent | Switches | Cleaned up |', '|---|---|---|---|---|---|---|---|---|---|'
    foreach ($h in $script:history) {
      $agentCell = "$($h.agent)$(if ($h.outsideChain) { ' **(outside the task''s chain)**' })"
      $L += "| $($h.n) | $($h.task) | $($h.role) | $agentCell | $($h.model) | $($h.state) | $($h.minutes) | $(([string]$h.reason) -replace '\|', '/') | $((@($h.switches | ForEach-Object { $_ }) -join '; ') -replace '\|', '/') | $((@($h.cleaned | ForEach-Object { $_ }) -join '; ')) |"
    }
    $outside = @($script:history | Where-Object { $_.outsideChain })
    if ($outside.Count) { $L += '', "**$($outside.Count) stage(s) ran on an agent outside their task's chain:** $(($outside | ForEach-Object { "stage $($_.n) $($_.role) on $($_.agent)" }) -join ', ')." }
    $L += '', '## Commits on the branch', ''
    $L += @((Git-Out @('log', '--oneline', "$($script:nightBase)..HEAD")) -split "`r?`n" | Where-Object { $_ } | ForEach-Object { "- $_" })
    if ($script:fatal) { $L += '', "## Stopped by an error", '', $script:fatal }
    $p = Join-Path $relayDir 'overnight-report.md'
    [IO.File]::WriteAllText($p, ($L -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "  morning report: $p" -ForegroundColor Cyan
  } catch { Write-Host "  couldn't write the morning report: $($_.Exception.Message)" -ForegroundColor Yellow }
}
$script:queueHeld = $false
$script:allTasks = New-Object System.Collections.ArrayList
$script:cycle = 1
$script:firstGoal = $goalText
if ($Overnight) { Start-Overnight }
# D-036: Codex would still stop at its "trust this folder?" question; as overnight runs do, the folder is marked trusted.
if ($script:daySkip -and -not (Codex-Trusts $Folder)) {
  Add-Content -Path (Join-Path $HOME '.codex\config.toml') -Value "`n[projects.'$($Folder.TrimEnd('\'))']`ntrust_level = `"trusted`"" -Encoding UTF8
  Write-Host '  marked this folder trusted in Codex, so Codex stages do not stop at its trust question.' -ForegroundColor DarkGray
}

if ($Queue -or $Tasks.Trim()) {
  # Overnight: after a queue, plan the next one from STATE's Next list, until the time or cycle limit.
  $cycle = 0
  while ($true) {
    $cycle++; $script:cycle = $cycle
    if ($cycle -gt 1) {
      $Tasks = ''
      $goalText = "continue with the Next list in .ai/STATE.md (overnight cycle $cycle; the night started with: $($script:firstGoal)). " +
                  "Only plan work that is worth doing for the project's goal; never invent busywork. If nothing worthwhile is left " +
                  "(or the rest needs the user), write an empty .ai/relay/queue.txt and say why in HANDOFF.md"
      Write-Host "`n########## Overnight cycle $cycle ##########" -ForegroundColor Cyan
    }
    try { Run-Queue }
    catch {
      if ($Overnight -and $cycle -gt 1) { Write-Host "  no further tasks to run: $($_.Exception.Message)" -ForegroundColor DarkYellow; break }
      throw
    }
    foreach ($t in $script:queueList) { [void]$script:allTasks.Add($t) }
    if ($script:queueHeld) {
      $why = "Stopped at the overnight cutoff while $($script:currentTask) still awaited approval."
      Write-Status 'stopped' $null '' '' $why
      Write-NightReport $why
      Write-Host $why -ForegroundColor Yellow
      Show-Summary
      exit 0
    }
    if (-not $Overnight -or ($MaxCycles -gt 0 -and $cycle -ge $MaxCycles) -or (Get-Date) -ge $script:untilAt) { break }
    if (-not @($first | Where-Object { Role-Has $_.Role 'queuePlanner' })) { break }   # no planner to plan more
  }
  Write-Host "`n== Queue finished ==" -ForegroundColor Cyan
  Write-Status 'finished'
  Close-RunTabs   # D-039: finished stage tabs don't pile up
  $doneN = @($script:allTasks | Where-Object { $_.state -eq 'done' }).Count
  Notify-User "$name`: queue finished" "$doneN of $(@($script:allTasks).Count) task(s) done." $(if ($doneN -eq @($script:allTasks).Count) { 'success' } else { 'warning' }) ([string]$env:HC_TERMINAL_ID)
  foreach ($t in $script:allTasks) { Write-Host ("  {0,-8} {1,-13} {2}" -f $t.id, $t.state, $t.title) -ForegroundColor $(if ($t.state -eq 'done') { 'Green' } else { 'Yellow' }) }
  Write-NightReport 'finished'
  Show-Summary
  Close-OwnRelayTab $true   # D-048: an overnight or queue run leaves nothing running
  exit 0
}

$null = Run-Job $first $loopStages '' ''
$round = $script:jobRounds
Write-NightReport 'finished'

Write-Host "`n== Relay finished ==" -ForegroundColor Cyan
Write-Status 'finished'
Close-RunTabs   # D-039: finished stage tabs don't pile up
Notify-User "$name`: relay finished" $(if ($script:verdict -eq 'APPROVED') { "$($script:judgeRole) approved after $round fix round(s)." }
  elseif ($script:verdict) { "Still CHANGES_REQUESTED after $round fix round(s): see .ai/HANDOFF.md." } else { 'All stages done.' }) `
  $(if ($script:verdict -and $script:verdict -ne 'APPROVED') { 'warning' } else { 'success' }) ([string]$env:HC_TERMINAL_ID)
if ($script:verdict -eq 'APPROVED') { Write-Host "Verdict ($($script:judgeRole)): APPROVED" -ForegroundColor Green }
elseif ($script:verdict) { Write-Host "Verdict ($($script:judgeRole)): CHANGES_REQUESTED after $round fix round(s). See .ai/HANDOFF.md to decide what's next." -ForegroundColor Yellow }
Show-Summary
Close-OwnRelayTab ([bool]$Overnight)   # D-048: an overnight run (also one made overnight) leaves nothing running
