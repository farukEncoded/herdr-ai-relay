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
#   -Quality high           standard | high | max for the whole run (T-017, D-055): each role's chain and effort by its
#           kind (plan, build, check, judge). high = no change. A task's "Quality:" line wins over it; so do relay
#           switch, Relay: lines, task labels, -Model, -Effort and -Profile.
#           While a relay runs (T-018): 'relay quality max [-SwitchScope run]' changes the next stage (or the rest of the
#           run); a failed check or CHANGES_REQUESTED raises the next fix round's build and judge one level; Max drops to
#           High for a stage whose first pick has no headroom (said in the tab, status.json qualityNote, the summary).
#           Second opinion (T-019): at Max, a task with Labels risk=high or its own "Quality: max" line also needs a
#           second judge on a different model after APPROVED: levels.max.judge "secondOpinionSpec" (claude:sonnet@high),
#           else the next different model of the judge's chain; none = skipped, with a qualityNote saying why.
#           Its verdict is a '### Second opinion ... | APPROVED' heading (T-021): Resume after -PauseOnUnapproved reads
#           the last verdict heading, and -Explain says who would give the second opinion.
#   -TeamCmd list|show|validate|new|install [-TeamArg <name>] [-From <pack>] [-Project] [-Json] [-Studio <folder>]
#           [-Force]: team packs (T-005, docs/teams.md): 'relay team ...' passes these. Runs no relay.
#   -OrgCmd show|init [-Project]   org.md, the company rules every stage gets in short (T-034, docs/teams.md):
#           'relay org ...' passes these. Runs no relay.
#   -ConfigCmd keys|get|validate|set|unset|diff|undo [-ConfigArg <filter|key|file>] [-ConfigValue <v> | -ConfigValueFile F]
#           [-Project] [-Folder X] [-Yes] [-Json]   every relay setting, where its value comes from, a check of the
#           settings files, and the one safe way to change them (T-038, T-039, docs/config.md): 'relay config ...' passes
#           these. Only set, unset and undo write, after showing the diff and asking; -Yes skips the question and is
#           only for after the user has seen that diff and said yes. Runs no relay.
#   -SkipPermissions        start agents without permission checks this run (D-036); per project: relay-defaults.json
#           permissions.skipProjects. -KeepPermissions always keeps them.
#   -Guide [-Folder X] [-Json]   'relay guide' (T-010, docs/guide.md): what a new user needs, step by step: agents,
#           plans, the project, team, Quality and a sample run. -Json prints the steps and changes nothing.
#
# MODEL SELECTION (D-034, relay-select.ps1, docs/model-selection.md): per stage, agent + model + effort come from
# five levels, most specific first: stage (relay switch) > task (its Relay: line) > run (-Profile/-Stages/-Model/
# -Effort) > project (.ai/relay-profile.json) > global (relay-defaults.json "selection" + the team). A task line:
#   Relay: profile=content, executor=claude:sonnet@high, tester=claude:haiku|codex:luna, reviewer=claude:opus
# Chains (a|b) are tried in order; the first that fits now (quota, budget, listing) runs. Testers and reviewers may
# step down a model on small re-checks; a tester that passed what the reviewer then failed is escalated.
#   relay switch executor=codex:sol [-SwitchScope run]   change the next stage (or the rest of the run) live
#   relay quality max [-SwitchScope run]                  change the Quality level the same way (T-018)
#   relay explain [T-037]                                show what each role would get and why; starts nothing
#   relay explain -Lanes N [T-042,T-043] [-Json]         also plan which tasks could share time, N at once (T-042); runs nothing
#   -Lanes N                in a queue run (T-047, D-086): up to N tasks at once, each in its own git worktree and branch with its
#           own relay (a child ai-relay.ps1 in a tab 'AI Relay lane <k>'); approved lanes merge back one at a time and the run
#           relay alone writes STATE/HANDOFF. N from relay-defaults.json "lanes" when not given; 1 = one task at a time, as always.
#
# CONTROL WHILE IT RUNS:
#   STOP  : create the file  <project>\.ai\relay\STOP   -> stops after the current stage finishes
#   PAUSE : create the file  <project>\.ai\relay\PAUSE  -> waits before the next stage until you delete it
#   Ctrl+C in the relay's tab -> stops the relay at once (agents already running keep running in their tabs)
#   Esc in an agent's tab     -> interrupts that agent's current turn (you can then talk to it yourself)
#
# AFTER A REBOOT or a Herdr core restart the relay's tab comes back and carries on (T-045; "runResume": false turns it
# off). -ResumeRun -RunId and -ResumeFrom are what it uses for that: internal, not for you to pass.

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
  [string]$Quality = '',        # standard | high | max: this run's Quality level (T-017); '' = team map, else global default
  [string]$Switch = '',         # don't run a relay: change agent/model/effort for the running relay's next stage(s)
  [string]$SwitchScope = 'next',  # with -Switch: next = the next stage of each named role; run = the rest of the run
  [string]$SwitchQuality = '',  # don't run a relay: 'relay quality <level>' for the running relay's next stage(s)
  [switch]$Explain,             # don't run a relay: print what each role would get (agent, model, effort) and why
  [int]$Lanes = 0,              # tasks at once in a queue run (T-047, D-086; 0 = relay-defaults.json "lanes", else 1); with -Explain: plan only (T-042)
  [switch]$Cleanup,             # don't run a relay: close this project's finished relay tabs and orphaned stage processes
  [switch]$CarryOn,             # don't run a relay yet: 'relay resume' (T-052): the tasks a run left, as a new queue run (-Yes starts it, -Json prints the plan)
  [string]$TeamCmd = '',        # don't run a relay: 'relay team ...' = list | show | validate | new | install (T-005)
  [string]$TeamArg = '',        # its team name (validate: also a pack folder)
  [string]$From = '',           # 'team new': copy from this pack
  [switch]$Json,                # 'team list': the JSON array only (the Start AI relay dialog reads it); 'config get'; -Guide
  [switch]$Guide,               # don't run a relay: 'relay guide' (T-010); only the walk's sample run starts one, after a yes
  [switch]$Project,             # 'team new': scaffold into this project's .ai/teams; 'org init': its .ai/org.md
  [string]$OrgCmd = '',         # don't run a relay: 'relay org ...' = show | init (T-034)
  [string]$ConfigCmd = '',      # don't run a relay: 'relay config ...' = keys | get | validate | set | unset | diff | undo
  [string]$ConfigArg = '',      # its filter, key or file
  [string]$ConfigValue = '',    # 'config set': the new value
  [string]$ConfigValueFile = '',  # 'config set': read the new value from this file instead
  [switch]$Yes,                 # 'config set/unset/undo': write without asking (only after the user saw the diff)
  [string]$Studio = '',         # 'team install' / 'team show': the team's working folder (its tools and skeleton, T-031)
  [switch]$Force,               # 'team install -Studio': overwrite studio files that differ (old copies are kept)
  [switch]$InHerdrTab,  # internal: set when the relay relaunched itself into its own Herdr tab
  [switch]$ResumeRun,   # internal (T-045): the relay tab's resume command: carry on the run in .ai/relay/run.json
  [string]$RunId = '',  # internal: which run -ResumeRun means
  [string]$ResumeFrom = '',  # internal: the checkpoint a resumed run restores itself from
  [string]$LaneOf = '',      # internal (T-047): this relay is one lane of the run in this folder; it works its one task in its own worktree
  [int]$Lane = 0,            # internal: which lane (1..N)
  [string]$LaneSpace = '',   # internal: the run's Herdr space, where the lane's stage tabs open
  [switch]$LaneFix,         # internal (T-048): this lane runs its one merge-conflict fix pass (the run branch is being merged in its worktree)
  [string]$LaneMachine = '', # internal (T-050): every stage of this lane runs on this machine (hc run --on), its work synced back by git bundle
  [switch]$ShowVersion       # don't run a relay: print the relay's version ('relay --version', T-057)
)
$ErrorActionPreference = 'Stop'
if ($ShowVersion) {
  . (Join-Path $PSScriptRoot 'relay-teams.ps1')
  $relayVer = Get-RelayVersion
  Write-Output $(if ($relayVer) { "AI relay $relayVer" } else { 'AI relay (version unknown: VERSION file missing)' })
  exit 0
}
# ---------- -ResumeRun: this tab came back after a reboot or core restart (T-045, D-085) ----------
# Before anything is read or asked: the checks, then this script again, in this process, with the run's saved options.
if ($ResumeRun) {
  . (Join-Path $PSScriptRoot 'relay-runresume.ps1')
  $script:rrWrapper = $true
  $resumeGo = Get-ResumeLaunch $Folder $RunId
  if (-not $resumeGo.splat) { exit 0 }
  $splat = $resumeGo.splat
  & $PSCommandPath @splat
  exit $LASTEXITCODE
}
if (($TeamCmd -or $Guide -or $CarryOn -or ($Explain -and $Lanes -gt 0)) -and $Json) { $WarningPreference = 'SilentlyContinue' }   # stdout must hold the JSON array and nothing else
# T-017: a bad -Quality stops here, before anything is read, written or started.
$givenQuality = $PSBoundParameters.ContainsKey('Quality')
$Quality = ([string]$Quality).Trim().ToLower()
if ($givenQuality -and $Quality -notin @('standard', 'high', 'max')) {
  Write-Host "Bad -Quality '$Quality': use standard, high or max." -ForegroundColor Red
  exit 1
}

# ---------- 'relay switch': change the running relay's next stage(s), without stopping it (D-034) ----------
# Writes .ai/relay/SWITCH.json; the relay reads it before its next stage. "-Switch clear" removes earlier switches.
# 'relay quality <level>' (-SwitchQuality, T-018) writes a Quality level into the same file.
$givenSwitchQuality = $PSBoundParameters.ContainsKey('SwitchQuality')
if ($Switch -or $givenSwitchQuality) {
  $level = ([string]$SwitchQuality).Trim().ToLower()
  if ($givenSwitchQuality -and $level -notin @('standard', 'high', 'max')) {
    Write-Host "Bad Quality '$level': use standard, high or max." -ForegroundColor Red; exit 1
  }
  $dir = if ($Folder) { (Resolve-Path $Folder).Path } else { (Get-Location).Path }
  while ($dir -and -not (Test-Path (Join-Path $dir '.ai\relay\status.json'))) { $up = Split-Path $dir -Parent; if ($up -eq $dir) { $dir = $null } else { $dir = $up } }
  if (-not $dir) { Write-Host 'No relay found here (no .ai/relay/status.json in this folder or above).' -ForegroundColor Red; exit 1 }
  $s = (Get-Content (Join-Path $dir '.ai\relay\status.json') -Raw) | ConvertFrom-Json
  if ($s.state -notin @('running', 'waiting', 'paused')) { Write-Host "The relay in $dir isn't running (state: $($s.state))." -ForegroundColor Red; exit 1 }
  . (Join-Path $PSScriptRoot 'relay-select.ps1')
  $switchPath = Join-Path $dir '.ai\relay\SWITCH.json'
  $scope = $(if ($SwitchScope -eq 'run') { 'run' } else { 'next' })
  $req = [ordered]@{ at = (Get-Date).ToString('o'); scope = $scope }
  if ($givenSwitchQuality) { $req.quality = $level; $req.qualityScope = $scope }
  elseif ($Switch.Trim().ToLower() -eq 'clear') { $req.clear = $true }
  else {
    $roles = [ordered]@{}
    # Typed without quotes, executor=claude:sonnet@high reaches bin\relay.cmd cut in two at the '=' (T-026). It hands
    # the words on as 'executor;claude:sonnet@high', so a part without '=' is a role and the next part is its spec.
    $parts = @($Switch -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if (-not $parts.Count) { $parts = @($Switch) }
    for ($i = 0; $i -lt $parts.Count; $i++) {
      $kv = @($parts[$i] -split '=', 2)
      if ($kv.Count -eq 1 -and $i + 1 -lt $parts.Count -and $parts[$i + 1] -notmatch '=') { $i++; $kv = @($kv[0], $parts[$i]) }
      if ($kv.Count -ne 2 -or $kv[0].Trim() -notmatch '^[a-z][a-z0-9-]*$') { Write-Host "Use role=agent[:model][@effort], e.g. executor=claude:sonnet@high (got '$($parts[$i])')." -ForegroundColor Red; exit 1 }
      try { [void](Parse-Chain $kv[1] $null) } catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
      $roles[$kv[0].Trim().ToLower()] = $kv[1].Trim()
    }
    $req.roles = $roles
  }
  $isClear = $req.Contains('clear')   # before the merge, which may carry an earlier, unread 'clear' along
  $out = Add-PendingSwitch $switchPath $req
  [IO.File]::WriteAllText($switchPath, ($out | ConvertTo-Json -Compress -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
  if ($givenSwitchQuality) { Write-Host "Done: the relay in $dir runs $(if ($scope -eq 'run') { 'the rest of the run' } else { 'its next stage' }) at Quality $level. The stage running now finishes as it is." }
  elseif ($isClear) { Write-Host "Done: the relay in $dir drops earlier switches before its next stage." }   # ($req.clear would be the dictionary's Clear method)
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
catch { if (-not $ConfigCmd -and -not $Guide) { Write-Warning "relay-defaults.json can't be read ($($_.Exception.Message)); using built-in defaults." } }   # 'relay config' and the guide say so themselves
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
# Team packs (T-005, D-051): where teams live and how they are read, checked, shown and installed (functions only).
. (Join-Path $PSScriptRoot 'relay-teams.ps1')
# The multi-team queue (T-007, D-054): header lines, run order, handoff files, the planner's team list (functions only).
. (Join-Path $PSScriptRoot 'relay-queue.ps1')
# Run reports (T-035, D-063): .ai/reports/ blocks and runs.jsonl lines (functions only; Complete-RunReport calls them).
. (Join-Path $PSScriptRoot 'relay-report.ps1')
# Company rules for every team (T-034, D-063): org.md and its short form (functions only).
. (Join-Path $PSScriptRoot 'relay-org.ps1')
# Every setting, where it comes from, and the checks of the settings files (T-038, D-046): functions only.
. (Join-Path $PSScriptRoot 'relay-config.ps1')
# Other computers Herdr can reach: the machines setting, relay machine list/check (T-043): functions only; config validate
# asks it which names Herdr knows.
. (Join-Path $PSScriptRoot 'relay-machines.ps1')
# Stages on a machine (T-050, D-089): placement, the second allow list, the git-bundle sync, the remote start: functions only.
. (Join-Path $PSScriptRoot 'relay-remote.ps1')
# The one write path for settings: set, unset, diff, undo, backups (T-039): functions only.
. (Join-Path $PSScriptRoot 'relay-config-write.ps1')
# The run's checkpoint, its lock and its way back after a reboot or core restart (T-045, D-085): functions only.
. (Join-Path $PSScriptRoot 'relay-runresume.ps1')
# Parallel lanes, part 2 (T-047, D-086): worktrees, the lane relays, merging and the one-writer fold (functions only).
. (Join-Path $PSScriptRoot 'relay-lanes.ps1')
# 'relay resume' (T-052, D-099): carry on the tasks a run left, from its run.json; the -Until reader (functions only).
. (Join-Path $PSScriptRoot 'relay-carryon.ps1')
# A Claude stage's own temp folder and its safe removal (T-052, D-099): functions only.
. (Join-Path $PSScriptRoot 'relay-stagetemp.ps1')
# A run that came back: its checkpoint now, before anything writes over what says when it was last alive.
$script:resuming = $null
if ($ResumeFrom) { Read-ResumeState $ResumeFrom }
# ---------- 'relay config ...': read, check and change settings. Runs no relay (T-038, T-039). ----------
# Ends here, before anything below reads the settings: 'validate' must work on files the relay itself could not use.
if ($ConfigCmd) {
  $configFolder = if ($Folder) { $Folder } else { (Get-Location).Path }
  if (-not (Test-Path -LiteralPath $configFolder -PathType Container)) { Write-Host "Folder not found: $configFolder" -ForegroundColor Red; exit 1 }
  if ($Json) { $WarningPreference = 'SilentlyContinue' }
  exit (Invoke-ConfigCommand -Cmd $ConfigCmd -Arg $ConfigArg -Project:$Project -Json:$Json -Folder (Resolve-Path -LiteralPath $configFolder).Path -HomeDir $PSScriptRoot `
        -Value $ConfigValue -HasValue:($PSBoundParameters.ContainsKey('ConfigValue')) -ValueFile $ConfigValueFile -Yes:$Yes)
}
$script:relayHome = $PSScriptRoot   # where docs/ is, for the paths named to agents
if (-not $Guide) { foreach ($w in @(Get-BadQualityLevels (Default-Of 'quality' $null) 'relay-defaults.json quality')) { if ($w) { Write-Warning $w } } }
# ---------- teams: which roles, in what order, each one's job ----------
# A team is a list of roles. once = first pass only (like the planner). judge = says APPROVED or
# CHANGES_REQUESTED; while it asks for changes, the non-once roles run again (fix rounds).
# agent / effort = that role's defaults. Teams are packs (T-005, D-051: teams/<name>/, ~/.agents/teams/<name>/,
# <project>/.ai/teams/<name>/); relay-defaults.json "teams" adds or overrides; "coding" is also built in below.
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
# ---------- 'relay guide': what a new user needs, step by step (T-010, D-063). ----------
# Ends here, before anything below loads the run's team: a broken setup is what the guide is for. -Json only reads.
# The sample run starts (this script again, with its own parameters) only after a yes in the walk.
if ($Guide) {
  $guideFolder = if ($Folder) { $Folder } else { (Get-Location).Path }
  if (-not (Test-Path -LiteralPath $guideFolder -PathType Container)) { [Console]::Error.WriteLine("Folder not found: $guideFolder"); exit 1 }
  . (Join-Path $PSScriptRoot 'relay-guide.ps1')
  $guided = Invoke-GuideCommand $PSScriptRoot (Resolve-Path -LiteralPath $guideFolder).ProviderPath -Json:$Json
  if ($guided.start) {
    $startArgs = $guided.start
    & $PSCommandPath @startArgs
    exit $LASTEXITCODE
  }
  exit $guided.code
}
# Lookup, first hit wins (D-051): relay-defaults.json "teams", the project's pack ($Folder\.ai\teams), your pack
# (~\.agents\teams), the built-in pack (teams\), then the coding team above. Sets $script:teamSource and
# $script:teamDir (the pack's folder, when the team came from one).
function Get-Team([string]$name) {
  $name = ([string]$name).Trim().ToLower()
  $teams = Default-Of 'teams' $null
  $pack = Find-TeamPack $name $Folder
  $script:teamSource = ''; $script:teamDir = ''; $script:teamModels = $null
  $script:teamQuality = @()   # the team's "quality" maps, weakest first (T-017)
  # relay-defaults.json teams.<name>: the role list, or { roles?, quality? } (without roles the pack's roles stay).
  $own = $null
  if ($teams -and $teams.PSObject.Properties[$name]) { $own = Get-DefaultsTeamEntry $teams.$name }
  if (-not $script:teamShadow) { $script:teamShadow = @{} }
  $script:teamShadow.Remove($name)
  $raw = $null
  if ($own -and $null -ne $own.roles) {
    $raw = @($own.roles); $script:teamSource = 'relay-defaults'
    if ($pack) { $script:teamShadow[$name] = "$($pack.source) pack $($pack.dir)" }   # said by explain and 'relay team'
  } elseif ($pack) {
    $bad = Get-PackHardError $pack
    if ($bad) { throw "Team '$name': $bad. The pack: $($pack.dir) (check it: relay team validate $name)" }
    $raw = @($pack.json.roles); $script:teamSource = $pack.source; $script:teamDir = $pack.dir
    if ($pack.json.PSObject.Properties['quality'] -and $pack.json.quality) {
      $script:teamQuality += ,$pack.json.quality
      Warn-EscalateElsewhere $pack.json.quality "$($pack.dir)\team.json quality"
    }
  } elseif ($name -eq 'coding') {
    $raw = $script:builtinCoding; $script:teamSource = 'code'
  } else {
    $known = @(Get-TeamCatalog $Folder $teams | ForEach-Object { $_.name })
    throw "No team '$name'. Teams: $($known -join ', '). Add a pack (relay team new $name) or a 'teams' entry in relay-defaults.json."
  }
  # The D-040 role rules live in relay-teams.ps1, shared with 'relay team validate' (D-051).
  $list = ConvertTo-TeamRoles $name $raw
  if ($own -and $null -ne $own.quality) {
    foreach ($w in @(Get-BadQualityLevels $own.quality "relay-defaults.json teams.$name.quality" $false)) { if ($w) { Write-Warning $w } }
    Warn-EscalateElsewhere $own.quality "relay-defaults.json teams.$name.quality"
  }
  if ($own -and $own.quality) { $script:teamQuality += ,$own.quality }   # your own map wins over the pack's
  # The pack's own "models" (R3); a relay-defaults.json team has none, even when a pack of its name exists.
  if ($script:teamDir) { $script:teamModels = Get-PackProfile $pack.json $list }
  return ,$list
}
# Everything a run takes from its team. Used at start, and again when the interactive setup knows the folder.
function Set-RunTeam([string]$name) {
  $script:teamRoles = Get-Team $name
  $script:Team = $name
  $script:judgeRole = ($script:teamRoles | Where-Object judge | Select-Object -First 1).role
  $script:jobOf = @{}; foreach ($r in $script:teamRoles) { if ($r.job) { $script:jobOf[$r.role] = $r.job } }
  # Old relay-defaults.json "roles" map (coding team only): still overrides those roles' agents.
  $defRoles = Default-Of 'roles' $null
  if ($name -eq 'coding' -and $defRoles) { foreach ($r in $script:teamRoles) { if ($defRoles.PSObject.Properties[$r.role]) { $r.agent = [string]$defRoles.($r.role) } } }
}
# ---------- team contexts: one run, several teams (T-007 R3, D-054) ----------
# A queued task may name its own team. Everything a run takes from its team lives in these globals; a context is all of
# them, captured, and Use-TeamContext puts them back. Always: try { Use-TeamContext $x; ... }
# finally { Use-TeamContext $script:runCtx }. ($script: on purpose: a plain '$first =' would only make a local.)
$script:teamContexts = @{}; $script:runCtx = $null
function Save-TeamContext {
  return @{ name = [string]$script:Team; error = ''
            roles = $script:teamRoles; judge = $script:judgeRole; jobOf = $script:jobOf
            source = $script:teamSource; dir = $script:teamDir; models = $script:teamModels; quality = $script:teamQuality
            first = $script:first; loopStages = $script:loopStages; stagesSpec = $script:Stages; loopSpec = $script:Loop
            runStagesBound = $script:runStagesBound; runLoopBound = $script:runLoopBound; runAgentRoles = $script:runAgentRoles
            # Get-TaskStageLists: every role of the team in order, and its fix-round roles, each with its agent.
            all = @(); loop = @() }
}
function Use-TeamContext($ctx) {
  $script:Team = $ctx.name
  $script:teamRoles = $ctx.roles; $script:judgeRole = $ctx.judge; $script:jobOf = $ctx.jobOf
  $script:teamSource = $ctx.source; $script:teamDir = $ctx.dir; $script:teamModels = $ctx.models; $script:teamQuality = $ctx.quality
  $script:first = $ctx.first; $script:loopStages = $ctx.loopStages; $script:Stages = $ctx.stagesSpec; $script:Loop = $ctx.loopSpec
  $script:runStagesBound = $ctx.runStagesBound; $script:runLoopBound = $ctx.runLoopBound; $script:runAgentRoles = $ctx.runAgentRoles
}
# The run's own team, captured once its stage lists are final: it keeps -Stages/-Loop and the setup's choices.
function Initialize-RunContext {
  $script:teamContexts = @{}
  $ctx = Save-TeamContext
  $chosen = @{}
  foreach ($s in @($script:first) + @($script:loopStages)) { if ($s -and -not $chosen[$s.Role]) { $chosen[$s.Role] = [string]$s.Agent } }
  $ctx.all = @($script:teamRoles | ForEach-Object { [pscustomobject]@{ Role = [string]$_.role; Agent = $(if ($chosen[$_.role]) { $chosen[$_.role] } else { [string]$_.agent }) } })
  $ctx.loop = @($script:loopStages | Where-Object { $_ })
  $ctx.kinds = Team-Kinds
  $script:runCtx = $ctx
  $script:teamContexts[$ctx.name] = $ctx
}
# The task refiner (D-035) is not a team role: its job text comes from selection.refiner.
function Add-RefinerJob {
  $rf = Sel-Of 'refiner' $null
  if ($rf -and $rf.job -and -not $script:jobOf['refiner']) { $script:jobOf['refiner'] = [string]$rf.job }
}
# Another team's context, built once per run through the same Set-RunTeam as the run's. The run's -Stages/-Loop name the
# run team's roles, so they don't apply: all its roles in order, its own agents. A team that can't load gives
# @{ name; error }, never a throw: only its tasks are blocked.
function Get-TeamContext([string]$name) {
  $name = ([string]$name).Trim().ToLower()
  if ($script:runCtx -and $name -eq $script:runCtx.name) { return $script:runCtx }
  if ($script:teamContexts.ContainsKey($name)) { return $script:teamContexts[$name] }
  $back = Save-TeamContext
  try {
    Set-RunTeam $name
    Add-RefinerJob
    $all = @($script:teamRoles | ForEach-Object { [pscustomobject]@{ Role = [string]$_.role; Agent = [string]$_.agent } })
    $fix = @($script:teamRoles | Where-Object { -not $_.once -or $_.role -eq $script:judgeRole } | ForEach-Object { [pscustomobject]@{ Role = [string]$_.role; Agent = [string]$_.agent } })
    $script:first = Copy-StageList $all; $script:loopStages = Copy-StageList $fix
    $script:Stages = (($all | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ',')
    $script:Loop = (($fix | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ',')
    $script:runStagesBound = $false; $script:runLoopBound = $false; $script:runAgentRoles = @{}
    $ctx = Save-TeamContext
    $ctx.all = $all; $ctx.loop = $fix
  } catch {
    $ctx = @{ name = $name; error = $_.Exception.Message }
  } finally { Use-TeamContext $back }
  $script:teamContexts[$name] = $ctx
  return $ctx
}
# The user may have installed or fixed a pack meanwhile (queue preview, r): try the teams that didn't load again.
function Clear-FailedTeamContexts {
  foreach ($k in @($script:teamContexts.Keys)) { if ($script:teamContexts[$k].error) { $script:teamContexts.Remove($k) } }
}
# ---------- does this computer have what a team needs? (T-057, D-104) ----------
# relay-defaults.json "teamCheck": block (default) | warn | off. One result per team per run; a lane never checks (the
# run relay did). The relay never writes a task file for this: the queue's state and the run report carry it.
$script:teamCheckCache = @{}; $script:teamCheckAccepted = @(); $script:teamCheckTold = @{}
function Get-TeamCheckMode {
  $v = ([string](Default-Of 'teamCheck' 'block')).Trim().ToLower()
  if ($v -eq 'warn' -or $v -eq 'off') { return $v }
  return 'block'
}
# @{ team; ok; missing; error }. ok also when nothing is checked. 'error' = a team that can't be loaded or used: the
# loading path stops it and says why, so it is not this check's block.
function Get-RunTeamCheck([string]$name) {
  $key = ([string]$name).Trim().ToLower()
  $c = @{ team = $key; ok = $true; missing = @(); error = '' }
  if ($LaneOf -or -not $key -or (Get-TeamCheckMode) -eq 'off') { return $c }
  if (-not $script:teamCheckCache) { $script:teamCheckCache = @{} }
  if ($script:teamCheckCache.ContainsKey($key)) { return $script:teamCheckCache[$key] }
  try {
    $r = Get-TeamCheckResult $key $Folder (Default-Of 'teams' $null)
    $c.error = [string]$r.error
    if (-not $c.error) { $c.missing = @(Get-TeamCheckMissing $r); $c.ok = (-not $c.missing.Count) }
  } catch { Write-Host "  team check of $key skipped: $($_.Exception.Message)" -ForegroundColor DarkYellow }
  $script:teamCheckCache[$key] = $c
  return $c
}
function Format-TeamCheckBrief($c) {
  if ($c.error) { return "can't be used ($($c.error))" }
  if ($c.ok) { return 'ready' }
  return "$(@($c.missing).Count) required missing (relay team check $($c.team))"
}
# Once per team per run: a notice that its work is not started ('needs-you'), or that it runs anyway ('info', warn).
function Send-TeamCheckNotice($c, [string]$kind) {
  if (-not $script:teamCheckTold) { $script:teamCheckTold = @{} }
  if ($script:teamCheckTold.ContainsKey($c.team)) { return }
  $script:teamCheckTold[$c.team] = $true
  $title = "$(Split-Path $Folder -Leaf): team $($c.team) misses something"
  $list = @($c.missing) -join ', '
  if ($kind -eq 'needs-you') {
    Notify-User $title "$list. Its work is not started on this computer: relay team check $($c.team)" 'warning' ([string]$env:HC_TERMINAL_ID) -Kind 'needs-you' -Key "teamcheck|$($c.team)"
  } else {
    Write-Host "  team check: $($c.team) misses $list; running anyway (teamCheck is warn). See: relay team check $($c.team)" -ForegroundColor Yellow
    Notify-User $title "$list. The run goes on (teamCheck is warn): relay team check $($c.team)" 'warning' ([string]$env:HC_TERMINAL_ID) -Kind 'info'
  }
}
# '' = a task of this team may start; else why it is blocked.
function Get-TeamBlock([string]$name) {
  $c = Get-RunTeamCheck $name
  if ($c.ok -or @($script:teamCheckAccepted) -contains $c.team) { return '' }
  if ((Get-TeamCheckMode) -eq 'warn') { Send-TeamCheckNotice $c 'info'; return '' }
  Send-TeamCheckNotice $c 'needs-you'
  return "team '$($c.team)' misses: $(@($c.missing) -join ', ') (relay team check $($c.team))"
}
# The teams of these task ids: each file's Team: line, else the run team.
function Get-TaskTeamNames([string[]]$ids) {
  $dir = Join-Path $Folder '.ai\tasks'
  $names = @()
  foreach ($id in @($ids | Where-Object { $_ })) {
    $file = Find-TaskFileIn $dir $id
    if (-not $file) { continue }
    $tn = [string](Read-TaskHeader ([IO.File]::ReadAllText($file.FullName)) $id).team
    if (-not $tn) { $tn = ([string]$script:Team).ToLower() }
    if ($names -notcontains $tn) { $names += $tn }
  }
  return $names
}
# $after follows '[n]o' in the question (may be ''); $no = what n does, for the waiting text (default $after).
function Request-TeamAnyway($c, [string]$question, [string]$after, [string]$no = '') {
  $list = @($c.missing) -join ', '
  $noText = $(if ($no) { $no } else { $after })
  Write-Status 'waiting' $null '' '' "Team $($c.team) misses: $list. Answer in the AI Relay tab: y = $($question.TrimEnd('?').ToLower()), n = $noText."
  $a = (Read-Choice "`nTeam $($c.team) misses: $list. $question [y]es / [n]o$(if ($after) { " ($after)" })" 'n' 'teamcheck' "team $($c.team) misses something")
  if (([string]$a).Trim().ToLower() -ne 'y') { return $false }
  $script:teamCheckAccepted = @($script:teamCheckAccepted | Where-Object { $_ }) + $c.team
  return $true
}
# A queue, by day: one question per failing team of its tasks, before the queue is shown. Overnight and a resumed run
# ask nothing (the tasks are blocked, or warned about, as the setting says).
function Request-QueueTeamChecks([string[]]$ids) {
  if ($Overnight -or $LaneOf -or $ResumeFrom -or (Get-TeamCheckMode) -ne 'block') { return }
  foreach ($name in @(Get-TaskTeamNames $ids)) {
    $c = Get-RunTeamCheck $name
    if ($c.ok -or @($script:teamCheckAccepted) -contains $c.team) { continue }
    $null = Request-TeamAnyway $c 'Run its tasks anyway?' 'they stay blocked'
  }
}
# A plain run (one job, no queue): the run team. '' = go on; else why it is not started (you, or the night, said no).
function Confirm-PlainRunTeam {
  if ($LaneOf -or (Get-TeamCheckMode) -eq 'off') { return '' }
  $c = Get-RunTeamCheck $script:Team
  if ($c.ok -or @($script:teamCheckAccepted) -contains $c.team) { return '' }
  if ((Get-TeamCheckMode) -eq 'warn') { Send-TeamCheckNotice $c 'info'; return '' }
  if (Request-TeamAnyway $c 'Start anyway?' '' "don't start") { return '' }
  Send-TeamCheckNotice $c 'needs-you'
  return "not started: team $($c.team) misses $(@($c.missing) -join ', ') (relay team check $($c.team))"
}
# The overnight pre-flight's line, while you are still there; returns the PROBLEM texts.
function Write-TeamPreflight {
  if ((Get-TeamCheckMode) -eq 'off') { return }
  $names = @(([string]$script:Team).ToLower())
  if ($Tasks.Trim()) { foreach ($tn in @(Get-TaskTeamNames @($Tasks -split '[,\s]+'))) { if ($names -notcontains $tn) { $names += $tn } } }
  $bits = @(); $problems = @()
  foreach ($name in $names) {
    $c = Get-RunTeamCheck $name
    if ($c.error) { $bits += "$name`: can't be used"; continue }
    if ($c.ok) { $bits += "$name ready"; continue }
    $bits += "$name`: misses $(@($c.missing) -join ', ')"
    # A plain run (no queue, no -Tasks) checks only the run team, and does not start at all when it fails (review R4).
    $what = $(if ($Queue -or $Tasks.Trim()) { 'its tasks will be blocked tonight' } else { 'the run will not start' })
    if ((Get-TeamCheckMode) -eq 'block') { $problems += "team $name misses something: $what (relay team check $name)" }
  }
  Write-Host "  teams     : $($bits -join '; ')"
  return $problems
}
if (-not $Team) { $Team = [string](Default-Of 'team' 'coding') }
$Team = $Team.Trim().ToLower()
# -Explain/-Cleanup work on the current folder when none is given: its project packs count too.
if (($Explain -or $Cleanup -or $CarryOn) -and -not $Folder) { $Folder = (Get-Location).Path }
$script:teamShadow = @{}; $script:teamPending = ''
if (-not $TeamCmd -and -not $OrgCmd) {   # 'relay team|org ...' need no team of their own (handled below)
  try { Set-RunTeam $Team }
  catch {
    # A resumed run whose team is gone still has to say so and end (T-045).
    if ($ResumeFrom) { if (-not $script:resumeFail) { $script:resumeFail = "team '$Team' can't be loaded any more: $($_.Exception.Message)" }; $Team = 'coding' }
    # The interactive setup asks for the folder later; only then can a project's own pack (.ai/teams) be found.
    elseif ($Folder) { throw }
    else { $script:teamPending = $Team }
    Set-RunTeam 'coding'
  }
}
# Which run-level choices were really made for this run (D-034): only those count as the "run" level; the rest is
# the team's (global) default. The interactive setup below sets them too when you pick.
$script:runStagesBound = $PSBoundParameters.ContainsKey('Stages')   # -Stages names the first pass's agents
$script:runLoopBound = $PSBoundParameters.ContainsKey('Loop')       # -Loop names the fix rounds' agents
$script:runModelBound = $PSBoundParameters.ContainsKey('Model')
$script:runEffortBound = $PSBoundParameters.ContainsKey('Effort') -and $Effort.Trim() -notin @('recommended', '')
$script:runAgentRoles = @{}   # interactive setup: roles whose agent you changed from the team's
if ($ResumeFrom) { Restore-RunBinding }   # T-045: a resumed run is passed everything; this is what was really chosen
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
  # (the reader is shared with 'relay resume', whose plan names the end time: relay-carryon.ps1)
  $r = Resolve-NightUntil ([string]$script:Until) (Get-Date)
  if (-not $r) { throw "Overnight: can't read -Until '$($script:Until)' (use a time like 08:00, or 'done')." }
  if ($r.until -eq 'done') { $script:Until = 'done' }
  $script:untilAt = $r.at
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
if ($ResumeFrom -and $script:resumeCp) { $script:boundTimeout = [bool]$script:resumeCp.bound.timeout }   # T-045: for a later Make overnight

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
function Invoke-Native([string]$exe, [string[]]$argList, [int]$timeoutSec = 60, [switch]$CloseStdin, [string]$WorkDir = '') {
  # -CloseStdin (a team check's probes): the program gets an empty input, so one that would read it can't sit there.
  # -WorkDir (the same probes, T-057 R1): the folder the program starts in; without it, this process's current folder.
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
  if ($CloseStdin) { $psi.RedirectStandardInput = $true }
  if ($WorkDir) { $psi.WorkingDirectory = $WorkDir }
  $p = [Diagnostics.Process]::Start($psi)
  if ($CloseStdin) { try { $p.StandardInput.Close() } catch {} }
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
# Anything that looks like a secret in these files (their text, up to 2 MB each): the reasons, or none.
# (Up here since T-057: 'relay team validate' reads a pack's files with it. -nameOk: paths whose name alone is fine.)
function Find-Secrets($paths, [string[]]$nameOk = @(), [string[]]$texts = @()) {
  $why = @()
  $nameRx = '(?i)(^|/)(\.env(\..*)?|.*\.pem|.*\.key|id_(rsa|ed25519|ecdsa)|credentials(\.json)?|.*\.pfx|.*\.p12)$'
  $textRx = @(
    @('a private key', '-----BEGIN [A-Z ]*PRIVATE KEY-----'), @('an AWS key', 'AKIA[0-9A-Z]{16}'),
    @('an OpenAI/OpenRouter-style key', '\bsk-(or-v1-)?[A-Za-z0-9_\-]{20,}'), @('a GitHub token', '\bgh[pousr]_[A-Za-z0-9]{30,}'),
    @('a Slack token', '\bxox[abposr]-[A-Za-z0-9\-]{10,}'), @('a Google API key', '\bAIza[0-9A-Za-z_\-]{35}'),
    @('a password or secret assignment', '(?i)\b(password|passwd|secret|api[_-]?key|access[_-]?token|auth[_-]?token)\s*[:=]\s*["''][^"''\s]{8,}["'']'))
  if ($texts.Count) {
    foreach ($t in $textRx) { if ($texts -match $t[1]) { $why += "run report ($($t[0]))"; break } }
  }
  foreach ($p in @($paths)) {
    if ($p -match $nameRx -and $nameOk -notcontains $p) { $why += "$p (file name)"; continue }
    $full = Join-Path $Folder ($p -replace '/', '\')
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
    if ((Get-Item -LiteralPath $full).Length -gt 2MB) { continue }
    $text = ''; try { $text = [IO.File]::ReadAllText($full) } catch { continue }
    foreach ($t in $textRx) { if ($text -match $t[1]) { $why += "$p ($($t[0]))"; break } }
  }
  return ,$why
}
# ---------- 'relay team ...': list, show, validate, check, new, install team packs (T-005, T-057) ----------
# Runs no relay and touches none: it ends here, before the Herdr relaunch and any status or heartbeat code.
if ($TeamCmd) {
  $teamFolder = if ($Folder) { $Folder } else { (Get-Location).Path }
  if (-not (Test-Path -LiteralPath $teamFolder -PathType Container)) { Write-Host "Folder not found: $teamFolder" -ForegroundColor Red; exit 1 }
  exit (Invoke-TeamCommand -Cmd $TeamCmd -Arg $TeamArg -From $From -Json:$Json -Project:$Project -Folder (Resolve-Path -LiteralPath $teamFolder).Path -DefaultsTeams (Default-Of 'teams' $null) -Studio $Studio -Force:$Force -RunTeam $Team)
}
# ---------- 'relay org ...': show or create org.md (T-034). Runs no relay, like 'relay team'. ----------
if ($OrgCmd) {
  $orgFolder = if ($Folder) { $Folder } else { (Get-Location).Path }
  if (-not (Test-Path -LiteralPath $orgFolder -PathType Container)) { Write-Host "Folder not found: $orgFolder" -ForegroundColor Red; exit 1 }
  $orgFolder = (Resolve-Path -LiteralPath $orgFolder).Path
  $orgTeams = @(Get-TeamCatalog $orgFolder (Default-Of 'teams' $null) | ForEach-Object { $_.name })
  exit (Invoke-OrgCommand -Cmd $OrgCmd -Project:$Project -Folder $orgFolder -Teams $orgTeams)
}
if ($Studio -or $Force) { Write-Host "-Studio and -Force belong to 'relay team install <name> -Studio <folder>'." -ForegroundColor Red; exit 1 }
# R3 (D-051): each pack's "models" become the profile team:<name> (and <name>, unless one exists).
$script:sel = Add-PackProfiles $script:sel $Folder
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
function Team-SelectionLabels([string]$name = $script:Team) {
  $v = Default-Of 'selectionLabels' $null
  if ($v -is [bool]) { return $v }
  if ($v -and $v.PSObject.Properties[$name]) { return [bool]$v.$name }
  return (-not $name -or $name -eq 'coding')
}
# F1 (T-001 re-review): selection.kinds are code kinds. A team without selectionLabels records no task kind, so its
# stages never count as evidence for the coding kind matrix (selection-tuner groups rows by kind|role|model).
function Team-Labels($lab) {
  if (-not $lab -or -not $lab.kind) { return $lab }
  if (-not (Team-SelectionLabels)) { return @{ kind = ''; size = [string]$lab.size; risk = [string]$lab.risk } }
  # T-052 (D-099): a known alias (test, testing, fullstack) is recorded as the kind it stands for, so the stage's taskKind,
  # the stats rows and the tuner count it with that kind. An unknown kind stays as written.
  $rk = Resolve-TaskKind $lab.kind $script:sel
  if (-not $rk.known -or [string]$lab.kind -ceq $rk.kind) { return $lab }
  $out = @{}; foreach ($k in @($lab.Keys)) { $out[$k] = $lab[$k] }
  $out.kind = $rk.kind
  return $out
}
Add-RefinerJob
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
  if ($s.pid) {
    $p = Get-Process -Id ([int]$s.pid) -ErrorAction SilentlyContinue
    if (-not $p) { return $null }
    # T-045 (D-064): and be the same process: Windows gives ids out again (after a reboot, for one).
    if ($s.pidStarted) { try { if ([math]::Abs(($p.StartTime - [datetime]$s.pidStarted).TotalSeconds) -gt 2) { return $null } } catch {} }
  }
  return $s
}
# ---------- T-051 (D-097): a warning at the start when memory is short or another relay is running ----------
# 5-6 Dec: two relays ran stages at once and this PC ran short of memory. Said once at a start (the overnight pre-flight,
# a daytime start, and the output of an agent-started relay); it never stops the start. Settings: memoryWarnGB (default 6,
# 0 = no memory warning) and memoryWarnOtherRelays (default true).
function Get-RamGB {   # @{ free; total } in GB, or $null
  try {
    $o = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
    return @{ free = ([double]$o.FreePhysicalMemory / 1MB); total = ([double]$o.TotalVisibleMemorySize / 1MB) }
  } catch { return $null }
}
# The other projects whose relay is running now: the folders in usage/relays.json (a lane is never registered there, so
# this run's own lanes never count) that Get-LiveRelay answers for. @(@{ project; stage }).
function Get-OtherLiveRelays([string]$folder) {
  $out = @()
  try {
    $usage = $(if ($script:usageDir) { $script:usageDir } else { Join-Path $PSScriptRoot 'usage' })
    $path = Join-Path $usage 'relays.json'
    if (-not (Test-Path -LiteralPath $path)) { return $out }
    $reg = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    $norm = { param($p) ([string]$p).Replace('/', '\').TrimEnd('\').ToLower() }
    $me = & $norm $folder
    foreach ($p in $reg.PSObject.Properties) {
      $f = [string]$p.Name
      if (-not $f -or (& $norm $f) -eq $me) { continue }
      $live = Get-LiveRelay $f
      if ($live) { $out += @{ project = (Split-Path $f -Leaf); stage = $live.stage } }
    }
  } catch {}
  return $out
}
function Get-StartMemoryWarning([string]$folder) {
  $warnGB = 6.0
  try { $warnGB = [double](Default-Of 'memoryWarnGB' 6) } catch {}
  $warnOthers = ([string](Default-Of 'memoryWarnOtherRelays' $true)).Trim().ToLower() -notin @('false', 'off', 'no', '0')
  $ram = Get-RamGB   # (the numbers are said with an other-relay warning too, so it is read even when memoryWarnGB is 0)
  $others = @(); if ($warnOthers) { $others = @(Get-OtherLiveRelays $folder) }
  $inv = [Globalization.CultureInfo]::InvariantCulture
  $gb = { param($x) ([math]::Round([double]$x, 1)).ToString('0.0', $inv) }
  $low = [bool]($ram -and $warnGB -gt 0 -and $ram.free -lt $warnGB)
  $freeText = $(if ($ram) { "$(& $gb $ram.free) GB of $(& $gb $ram.total) GB" } else { '' })
  if ($others.Count) {
    $who = ($others | ForEach-Object { "$($_.project)$(if ($_.stage) { ", stage $($_.stage)" })" }) -join '; '
    $lead = $(if ($others.Count -eq 1) { "Another relay is running ($who)" } else { "$($others.Count) other relays are running ($who)" })
    if ($low) { return "$lead and only $freeText is free: stages may fail for lack of memory. Run one relay at a time, or close other apps." }
    if ($freeText) { return "$lead; $freeText is free now. Two relays at once have run this PC out of memory: run one at a time if you can." }
    return "$lead. Two relays at once have run this PC out of memory: run one at a time if you can."
  }
  if ($low) { return "Only $freeText is free: stages may fail for lack of memory. Close other apps before a long run." }
  return ''
}
if ($Explain -or $Cleanup -or $CarryOn) { if (-not $Folder) { $Folder = (Get-Location).Path }; if (-not $Goal) { $Goal = 'explain' } }
if (-not $InHerdrTab -and -not $Explain -and -not $Cleanup -and -not $CarryOn) {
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
    # T-051 (D-097): a task id with no task file stops here, before the tab opens (the agent is told), not after the
    # pre-flight question in the tab. -Tasks T-1,T-2 typed unquoted arrives as one string "T-1 T-2": Format-TaskIds.
    if ($Tasks.Trim()) {
      $badIds = Test-QueuedTaskIds $Folder (Format-TaskIds $Tasks)
      if ($badIds) { throw $badIds }
    }
    $psExe = Join-Path $PSHOME 'powershell.exe'; if (-not (Test-Path $psExe)) { $psExe = (Get-Process -Id $PID).Path }
    # Only what was really chosen for this run is passed on, so the relaunched relay still tells run-level choices
    # from the team's defaults (D-034: a task's Relay: line and the project profile beat the defaults, not you).
    # (Get-RelaunchArgv / Get-RunArgs, relay-runresume.ps1: the same options the run's checkpoint keeps.)
    $relArgs = Get-RelaunchArgv $psExe $PSCommandPath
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
    try { $mw = Get-StartMemoryWarning $Folder; if ($mw) { Write-Host "Memory: $mw (tell the user)" -ForegroundColor Yellow } } catch {}   # T-051
    exit 0
  }
}
# T-045: this tab's token for its resume command (a secret). Kept here only: git, hc and herdr-app never inherit it.
$script:resumeToken = [string]$env:OSC7577_TOKEN
Remove-Item Env:OSC7577_TOKEN -ErrorAction SilentlyContinue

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
  # Team: every team the relay can load here (relay-defaults.json, the project's, your and the built-in packs);
  # asked when there is more than the coding team.
  $catalog = @(Get-TeamCatalog $Folder (Default-Of 'teams' $null) | Where-Object { -not $_.error })
  $teamNames = @($catalog | ForEach-Object { $_.name })
  $wanted = if ($script:teamPending) { $script:teamPending } else { $Team }
  if ($wanted -notin $teamNames) { Set-RunTeam $wanted }   # throws, naming what is wrong with it
  $pick = $wanted
  if ($teamNames.Count -gt 1) {
    Write-Host "`nTeam?"
    foreach ($c in $catalog) { Write-Host ("  {0,-10} {1}" -f $c.name, (Role-ChainText $c.roles)) }
    $pick = ''
    while ($pick -notin $teamNames) { $pick = (Ask 'Choose a team' $wanted).ToLower() }
  }
  # Always read it again: with the folder known, a project pack of the same name wins.
  Set-RunTeam $pick
  $script:sel = Add-PackProfiles $script:sel $Folder
  if (-not $PSBoundParameters.ContainsKey('Stages')) { $Stages = ($script:teamRoles | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',' }
  if (-not $PSBoundParameters.ContainsKey('Loop')) { $Loop = ($script:teamRoles | Where-Object { -not $_.once } | ForEach-Object { "$($_.role)=$($_.agent)" }) -join ',' }
  $script:effortRecommended = (($script:teamRoles | Where-Object { $_.effort -ne 'default' } | ForEach-Object { "$($_.role)=$($_.effort)" }) -join ',')
  Add-RefinerJob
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
  if ($Quality) { Write-Host "  quality: $Quality" }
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
# T-045: a test may stand in for herdr-app (it only talks to your own window); only a file under this relay's tests\.
if ($env:AI_RELAY_HERDR_APP) {
  try {
    $standIn = [IO.Path]::GetFullPath($env:AI_RELAY_HERDR_APP)
    if ($standIn.StartsWith((Join-Path $PSScriptRoot 'tests') + '\', [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $standIn -PathType Leaf)) { $script:herdrApp = $standIn }
  } catch {}
}
# -Explain and -CarryOn only read and print (relay resume starts its run as a new ai-relay.ps1, which checks for itself):
# they work without the Herdr app (the kit's CI machines have none).
if (-not $script:herdrApp -and -not $Explain -and -not $CarryOn) { throw 'herdr-app.exe not found. Is the Herdr app installed?' }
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
  $sp = Test-SkipPermissions $(if ($LaneOf) { $LaneOf } else { $Folder }) $(if ($perm) { @($perm.skipProjects) } else { @() }) ([bool]$SkipPermissions) ([bool]$KeepPermissions)
  if ($sp.skip) { $script:skipPerms = $true; $script:daySkip = $true; $script:daySkipWhy = $sp.why }
}
if ($ResumeFrom) { Limit-ResumePermissions }   # T-045: never more than the run had
if (($Overnight -or $script:daySkip) -and $script:skipPerms) {
  $script:agents['claude']      = $script:agents['claude'] + @('--dangerously-skip-permissions')
  $script:agents['codex']       = @('codex', '--no-daemon', '--dangerously-bypass-approvals-and-sandbox')
  $script:agents['antigravity'] = $script:agents['antigravity'] + @('--dangerously-skip-permissions')
  $script:agents['opencode']    = $script:agents['opencode'] + @('--auto')
}
if ($ResumeFrom) { Test-ResumeOptions }   # T-045: saved options that no longer pass end the run with why, not here
$ro = Read-RunOptions
$first = $ro.first
$loopStages = $ro.loop
Initialize-RunContext   # queued tasks of other teams switch to theirs and back (T-007)

# ---------- project folder + Herdr space ----------
if (-not (Test-Path $Folder)) { New-Item -ItemType Directory -Path $Folder -Force | Out-Null }
$Folder = (Resolve-Path $Folder).Path
$relayDir = Join-Path $Folder '.ai\relay'
$stopFile  = Join-Path $relayDir 'STOP'
$pauseFile = Join-Path $relayDir 'PAUSE'
$overnightFile = Join-Path $relayDir 'OVERNIGHT'   # "Make overnight" (panel button / 'relay overnight')
$switchFile = Join-Path $relayDir 'SWITCH.json'    # 'relay switch' (D-034)
# What a new run clears in its .ai/relay: an earlier run's stage files, control files and checkpoint (a resumed run keeps
# them all: see below). T-047 F3: a lane ($lane) keeps STOP and PAUSE. Its worktree was just made, so they can only be the
# run relay's, forwarded before this relay got here; its first stage's Check-Controls then ends or pauses it before any
# agent starts.
function Clear-RelayStartFiles([string]$dir, [bool]$lane = $false) {
  Get-ChildItem -LiteralPath $dir -Filter 'stage-*.done' -ErrorAction SilentlyContinue | Remove-Item -Force
  Get-ChildItem -LiteralPath $dir -Filter 'stage-*.task.txt' -ErrorAction SilentlyContinue | Remove-Item -Force
  # T-044: an earlier run's resume settings and restart log must not apply to this run's stages of the same number
  # (a terminal of an earlier run that is brought back then starts nothing).
  foreach ($f in @('stage-*.agent.json', 'stage-*.resumes.log')) { Get-ChildItem -LiteralPath $dir -Filter $f -ErrorAction SilentlyContinue | Remove-Item -Force }
  $names = @(if (-not $lane) { 'STOP', 'PAUSE' }) + @('OVERNIGHT', 'SWITCH.json', 'run.json', 'run.json.tmp')
  foreach ($n in $names) {
    $f = Join-Path $dir $n
    if (-not (Test-Path -LiteralPath $f)) { continue }
    # T-051 (D-097): a STOP or PAUSE found here is reported to the caller (it has always been removed, silently).
    if ($n -in @('STOP', 'PAUSE')) { $at = $null; try { $at = (Get-Item -LiteralPath $f).LastWriteTime } catch {}; [pscustomobject]@{ name = $n; at = $at } }
    Remove-Item -LiteralPath $f -Force
  }
}
if (-not $Explain -and -not $Cleanup -and -not $CarryOn) {   # -Explain/-Cleanup/-CarryOn must not disturb a relay that is running here (the block below removes run.json)
  $liveRelay = $(if ($ResumeFrom) { $null } else { Get-LiveRelay $Folder })   # a resumed run checked before it came here
  if ($liveRelay) {
    throw "A relay is already running for $(Split-Path $Folder -Leaf) (stage $($liveRelay.stage), terminal $($liveRelay.relayTerminal)). Stop it first (AI Project panel: Stop), switch it with -MakeOvernight, or change its next stage with 'relay switch'."
  }
  New-Item -ItemType Directory -Path $relayDir -Force | Out-Null
  # T-045: held for the relay's whole life, so there are never two relays here (D-025).
  if (-not (Get-RunLock $relayDir)) { throw "A relay is already running for $(Split-Path $Folder -Leaf) (it holds .ai\relay\run.lock). Stop it first." }
  Set-Content -Path (Join-Path $relayDir '.gitignore') -Value '*' -Encoding ASCII   # relay files never go into git
  # A resumed run keeps them: its stage files are its state (D-083), and the control files are your requests.
  if (-not $ResumeFrom) {
    # T-051: a STOP or PAUSE left by an earlier run is removed, as it always was, but now it is said.
    foreach ($gone in @(Clear-RelayStartFiles $relayDir ([bool]$LaneOf))) {
      Write-Host "  removed a $($gone.name) left by an earlier run$(if ($gone.at) { " (made $($gone.at.ToString('ddd dd MMM HH:mm')))" }); this run starts normally." -ForegroundColor Yellow
    }
    # T-052 (D-099): the run lock is ours, so no other relay of this project runs: stage temp folders earlier runs left behind
    # (their processes gone) are removed, once, here. Not in a lane's relay (its run relay did it) and not in a resumed run
    # (its stages may come back on their folders).
    if (-not $LaneOf) { try { [void](Invoke-StageTempSweep 'left by earlier runs' $false @() '' 0) } catch {} }
  }
}
$goalText = $Goal.Replace('"', "'").Replace("`r", ' ').Replace("`n", ' ')
$name = Split-Path $Folder -Leaf

function Show-Summary {
  $ErrorActionPreference = 'Continue'
  try { if (Get-Command Remove-RunMachineWorktrees -ErrorAction SilentlyContinue) { Remove-RunMachineWorktrees } } catch {}   # T-050
  try { Remove-RelayPause } catch {}   # T-051: a PAUSE the relay made itself does not outlive the run
  try { Complete-RunEnd } catch {}   # T-051: once (a no-op when the path above already ran it)
  Push-Location $Folder
  try {
    if ($script:needsYou -and $script:needsYou.Count) {   # T-027: first, so it isn't lost under the history
      Write-Host "`nNeeds you (BLOCKED):" -ForegroundColor Magenta
      foreach ($w in @($script:needsYou.Values)) { Write-Host "  $($w.task): $($w.why)" }
    }
    Write-Host "`nGit history (author | message):"
    # D-048: --no-pager and a limit: without them git opened 'less' on the whole history and the finished relay
    # waited at its ':' prompt forever (4 such relays held ~240 MB each on 3 Dec).
    git --no-pager log -n 15 --format='  %an | %s' 2>$null
    $seconds = @($script:history | Where-Object { $_ -and $_.secondOpinion })   # T-019
    if ($seconds.Count) {
      Write-Host "`nSecond opinions:"
      foreach ($h in $seconds) { Write-Host "  stage $($h.n) $($h.role)$(if ($h.task) { " ($($h.task))" }): $($h.agent) $($h.model) -> $(if ($h.state -eq 'done') { $h.verdict } else { 'not finished' })" }
    }
    $changed = @($script:history | Where-Object { $_ -and $_.qualityNote })   # T-018: never a silent level change
    if ($changed.Count) {
      Write-Host "`nQuality changes:"
      foreach ($h in $changed) { Write-Host "  stage $($h.n) $($h.role): $($h.qualityNote)" }
    }
    Write-Host "`n.ai/LOG.md (last 12 lines):"
    Get-Content '.ai\LOG.md' -ErrorAction SilentlyContinue | Select-Object -Last 12 | ForEach-Object { "  $_" }
    # T-052 (D-099): the tasks this run left, and the exact command that carries on with them (the same words as the report's
    # "Carry on" section, with this folder in the command).
    $co = $script:carryOnRun
    if ($co -and @($co.remaining).Count) {
      Write-Host "`nCarry on:" -ForegroundColor Cyan
      foreach ($l in @(Format-CarryOn $co.remaining $co.waiting "relay resume -Folder `"$Folder`"")) { Write-Host "  $l" }
    }
  } finally { Pop-Location }
}

# ---------- usage: plan limits and tokens, for the Herdr panel ----------
# Claude: relay-started Claude sessions run bin/claude-statusline.ps1, which saves Claude's own numbers
#   (5-hour / weekly plan use, tokens, cost) into usage/claude.json and usage/sessions/<session-id>.json.
# Codex: its session files (~/.codex/sessions/.../rollout-*.jsonl) carry token counts and plan limits.
# Antigravity: keeps no usage numbers on disk, so none are shown.
$script:usageDir = Join-Path $PSScriptRoot 'usage'
$script:ocStage = Join-Path $PSScriptRoot 'bin\opencode-stage.ps1'   # OpenCode stages run through it (D-041)
$script:agentStage = Join-Path $PSScriptRoot 'bin\agent-stage.ps1'    # Claude and Codex stages that can resume (D-082)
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
# T-048 C: the pools the other lanes use now: 'relay explain -Lanes' simulates them ($script:busySim), a lane child reads
# the status files (cached 5 s unless $fresh).
$script:busySim = $null; $script:busyCache = $null
function Get-BusyPools([bool]$fresh) {
  if ($null -ne $script:busySim) { return @($script:busySim) }
  if (-not (Get-Command Get-LaneBusyPools -ErrorAction SilentlyContinue)) { return @() }
  if ($fresh -or -not $script:busyCache -or ((Get-Date) - $script:busyCache.at).TotalSeconds -ge 5) { $script:busyCache = @{ at = Get-Date; v = @(Get-LaneBusyPools) } }
  return @($script:busyCache.v)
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
  # T-048 C: in a lane, the other lanes' stages on this agent's plan count against the same reserve (their typical use each).
  if ($LaneOf -or $null -ne $script:busySim) {
    $extra = 0.0
    foreach ($b in @((Get-BusyPools $false) | Where-Object { [string]$_.pool -eq $agent })) { $extra += [double](Predict-Use $agent ([string]$b.role)) }
    if ($extra -gt 0) { $w = @{ used = ([double]$w.used + $extra); resets = $w.resets } }
  }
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
# 'relay quality' (T-018): the level for the rest of the run, and the one for the next stage only ('' = none).
$script:qualityRun = ''; $script:qualityNext = ''
$script:stageShare = 1.0; $script:stageKeyLimit = $null   # the stage's share of the OpenRouter caps (its Quality level)
$script:spend = @{ all = 0.0; openrouter = 0.0; tokens = [int64]0 }
$script:selNoFree = $false         # this stage may not use a free OpenRouter model (escalated tester, judge after a free tester)
function Reset-JobSel {
  $script:job = @{ testerEscalate = $false; missedModels = @(); roundTesters = @(); roundTesterFree = $false; roundBase = ''
                   explore = $null; refined = $false; startN = [int]$script:n; startHead = ''; fixBase = ''; buildSkip = $null; buildSkipTask = $null
                   roundFailed = $false; raise = 0     # T-018: escalation after a failed round
                   noRaiseSaid = $false                       # T-030: 'no raise' is said once per task
                   secondRound = -1; secondAsked = $false     # T-019: one second opinion per approving round
                   secondOpen = $false                        # T-021: the last second opinion run did not approve
                   blocked = $null }                          # T-027: @{ task; role; why } once a stage left it waiting for you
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
    # T-052: the kind and the rule's kinds count by what they stand for (a project that allows 'tests' allows 'test' tasks).
    $kindR = if ($kind) { [string](Resolve-TaskKind $kind $script:sel).kind } else { '' }
    $exceptR = @($except | ForEach-Object { [string](Resolve-TaskKind $_ $script:sel).kind } | Where-Object { $_ })
    if ($kind -and ($kind -in $except -or ($kindR -and ($kindR -in $except -or $kindR -in $exceptR)))) { return '' }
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
    $rk = Resolve-TaskKind $taskInfo.labels.kind $gs
    if ($kp) { $layers += @{ source = 'kind'; roles = (Convert-Profile $kp); profile = "kind=$($rk.kind)$(if ($rk.alias) { " (written $($rk.written))" })" } }
    else {
      # T-052 (D-099): said once per task and kind per run, however many stages pick (it was 6 lines for one task on 5-6 Dec).
      if (-not $script:kindWarned) { $script:kindWarned = @{} }
      $wk = "$($taskInfo.id)|$($rk.written)"
      if (-not $script:kindWarned.ContainsKey($wk)) {
        $script:kindWarned[$wk] = $true
        Write-Host "  $($taskInfo.id): unknown kind '$($taskInfo.labels.kind)' (selection.kinds); using the other levels." -ForegroundColor DarkYellow
      }
    }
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
  # The team pack's own models (R3), last: only for what nothing above names. Like global, not a "named" choice.
  if ($script:teamModels) { $layers += @{ source = 'pack'; roles = (Convert-Profile $script:teamModels); profile = "team:$Team" } }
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
  # The stage's Quality level scales both caps (T-018), never above the key's own limit.
  $cap = Scale-Budget ([double](Sel-Budget 'runCapUsd' 3.0)) $script:stageShare $script:stageKeyLimit
  $scap = Scale-Budget ([double](Sel-Budget 'stageCapUsd' 1.5)) $script:stageShare $script:stageKeyLimit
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
# ---------- Quality levels (T-017, D-043, D-055; the table and the rules are in relay-select.ps1) ----------
# The level for a stage of this task: 'relay quality' (T-018) > the task's Quality: line > -Quality > the team's map >
# the global default. For a build or judge $role after a failed round that level is raised ($script:job.raise), unless
# 'relay quality' set it: source 'escalation', base = the unraised source, raisedFrom = the unraised level.
function Get-RunQuality($taskInfo, [string]$role = '') {
  $line = if ($taskInfo) { [string]$taskInfo.quality } else { '' }
  $q = Resolve-QualityLevel $line $Quality $script:teamQuality (Default-Of 'quality' $null)
  $live = if ($script:qualityNext) { $script:qualityNext } else { $script:qualityRun }
  if ($live) { $q.level = $live; $q.source = 'switch' }
  elseif ($role -and $script:job -and [int]$script:job.raise -gt 0 -and (Role-Kind $role) -in @('build', 'judge')) {
    $q.base = $q.source; $q.raisedFrom = $q.level
    $q.level = Get-LevelAbove $q.level ([int]$script:job.raise); $q.source = 'escalation'
    # -Model/-Effort/-Profile win over a raise, even where the task's Quality: line had beaten them before it.
    if ($q.base -eq 'task' -and $q.level -ne $q.raisedFrom) { $q.base = 'run' }
  }
  return $q
}
# The table for the team in use: built in <- relay-defaults.json "quality" <- the team's maps.
function Get-QualityTable { return (Merge-Quality (@(Default-Of 'quality' $null) + @($script:teamQuality))) }
# May a level pick this model? '' = yes. Never a denied agent (D-037), one the plan lacks (D-042) or a dominated one.
function Quality-Refusal([string]$agent, [string]$model) {
  $den = Agent-Denied $agent
  if ($den) { return $den }
  if (-not $model -or $model -eq 'default') { return '' }
  $short = Model-Short $agent $model
  if (-not $short) { $short = $model }
  $np = Model-OnPlan $agent $short
  if ($np) { return $np }
  try {
    $mid = @(Model-Args $agent $model)
    if ($mid.Count -and ([string]$mid[-1]).ToLower() -in $script:dominated) { return "$($mid[-1]) is outclassed by a listed model (selection.dominated)" }
  } catch { return $_.Exception.Message }
  return ''
}
# One role's candidates after the level $rq (@{ level; source }). Returns @{ candidates; notes }.
function Set-StageQuality($cands, [string]$role, $rq) {
  $kind = Role-Kind $role
  $cell = $null
  if ($kind) { $cell = (Get-QualityTable).levels[$rq.level][$kind] }
  if (-not $cell) { return @{ candidates = @($cands); notes = @() } }
  $sd = Sel-Of 'stepDown' $null; $ex = Sel-Of 'explore' $null
  $floors = @{}
  foreach ($a in @('claude', 'codex', 'antigravity', 'opencode')) {
    foreach ($src in @($sd, $ex)) {   # the re-check floors, else (build roles) the exploration floors
      if ($floors[$a] -or -not $src) { continue }
      $f = Pick-ByRole $src.floor $role $kind $null
      if ($f -and $f.PSObject.Properties[$a]) { $floors[$a] = [string]$f.$a }
    }
  }
  $effortFloor = ''
  if ($kind -eq 'build') {   # never under high, whatever a team's caps say
    $cap = [string](Role-Has $role 'effortFloor')
    $effortFloor = if ($cap -in @('xhigh', 'max')) { $cap } else { 'high' }
  }
  $le = Role-Has $role 'lowerEffort'
  $opts = @{ ladders = $(if ($sd) { $sd.ladders } else { $null }); modelFloor = $floors; effortFloor = $effortFloor
             lowFloor = $(if ($le -and $le.floor) { [string]$le.floor } else { '' })
             refuse = { param($a, $m) Quality-Refusal $a $m } }
  return (Apply-Quality $cands $rq $cell $kind $opts)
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
  $rq = Get-RunQuality $ti $role
  foreach ($n in $rq.notes) { $info += "$($tid): $n" }
  # Every change the level makes while the relay runs is said (T-018): the tab's log, status.json qualityNote, the summary.
  $qualityNote = ''
  if ($rq.source -eq 'escalation') {
    $qualityNote = if ($rq.level -ne $rq.raisedFrom) { "Quality raised from $($rq.raisedFrom) to $($rq.level) for this stage after a failed round" }
                   else { "Quality stays $($rq.level) (never above max) after a failed round; the task's labels and the project profile no longer hold this role back" }
  }
  # The share of the OpenRouter caps (the key's limit is only looked up when it matters).
  $setShare = {
    param($level)
    $script:stageShare = Get-BudgetShare (Get-QualityTable) $level
    $script:stageKeyLimit = $null
    if ($script:stageShare -ne 1) { try { $script:stageKeyLimit = (Get-ORKeyInfo).limit } catch {} }
  }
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
  # The project planner thinks harder on big or risky projects (D-035; .ai/relay-profile.json complexity/risk).
  if ($isOnce) {
    $pp = Get-ProjectProfile; $pl = Sel-Of 'planner' $null
    if ($pp -and $pl -and $pl.bigEffort -and ([string]$pp.complexity -eq 'L' -or [string]$pp.risk -eq 'high')) {
      foreach ($c in $cands) { if ($c.effortFrom -notin @('stage', 'task', 'run')) { $c.effort = [string]$pl.bigEffort; $c.effortFrom = 'project size' } }
    }
  }
  # The Quality level (T-017): changes what the layers below it picked. The re-check and exploration rules below
  # then work on its result, as they do on any other pick.
  $beforeQuality = $info.Count
  $unraised = @($cands)
  & $setShare $rq.level
  $qr = Set-StageQuality $cands $role $rq
  # Plan-aware (T-018, D-043): Max's first pick has no headroom but High's would: this stage only runs at High. Never
  # from High: High is today's behaviour, where the chain's next member takes over.
  if ($rq.level -eq 'max' -and @($qr.candidates).Count) {
    $top = (Sort-ByHeadroom @($qr.candidates) { param($c) Pool-Headroom $c })[0]
    $noRoom = Candidate-Fits $top $role
    if ($noRoom) {
      $low = $rq.Clone(); $low.level = Get-LevelBelow $rq.level
      & $setShare $low.level
      $lowQr = Set-StageQuality $unraised $role $low
      $lowTop = if (@($lowQr.candidates).Count) { (Sort-ByHeadroom @($lowQr.candidates) { param($c) Pool-Headroom $c })[0] }
      if ($lowTop -and -not (Candidate-Fits $lowTop $role)) {
        $down = "Quality $($rq.level) -> $($low.level) for this stage only: $(Format-Cand $top) has no headroom ($noRoom); $(Format-Cand $lowTop) fits"
        $qualityNote = if ($qualityNote) { "$qualityNote; $down" } else { $down }
        $rq = $low; $qr = $lowQr
      } else { & $setShare $rq.level }
    }
  }
  $cands = @($qr.candidates); $info += @($qr.notes)
  $levelDef = (Get-QualityTable).levels[$rq.level]
  # F2 (T-017 review): where the level's 'down' already moved a pick, that is this stage's one step down.
  $roleKind = Role-Kind $role
  $levelDown = [bool]($roleKind -and [string]$levelDef[$roleKind].chain -eq 'down')
  # No automatic step-down at a level that says so (max), nor for a role raised after a failed round. A '.recheck'
  # chain the level could not change (relay switch, a task's Relay: line, ...) is your choice and still applies.
  $noStepDown = ($rq.source -eq 'escalation' -or ($null -ne $levelDef.stepDown -and -not [bool]$levelDef.stepDown))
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
      if ($noStepDown -and (-not $rc -or $rc.source -in @(Get-QualityReach ([string]$rq.source) ([string]$rq.base)))) {
        $info += "no step-down after a small fix ($chg changed lines): $(if ($rq.source -eq 'escalation') { 'this role was raised after a failed round' } else { "Quality $($rq.level)" })"
      } elseif ($rc) {
        $rkeys = @(Role-Keys $role (Role-Kind $role) | ForEach-Object { "$_.recheck" })
        $r2 = Resolve-Role "$role.recheck" $layers @{ agent = [string]$st.Agent; effort = $baseEff } (Sel-Of 'agentModels' $null) $rkeys
        $qr = Set-StageQuality @($r2.candidates) $role $rq
        $info = @($info | Select-Object -First $beforeQuality) + @($qr.notes)   # the notes on the replaced picks no longer apply
        $cands = @($qr.candidates); $recheck = $true
        $info += "re-check after a small fix ($chg changed lines): $(($cands | ForEach-Object { Format-Cand $_ }) -join ' | ') from the $($rc.source) level"
      } else {
        foreach ($c in $cands) {
          if ($c.explicitModel -or -not $c.model -or ($levelDown -and $c.modelFrom -eq 'quality')) { continue }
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
        if ($c.explicitModel -or -not $c.model -or $c.agent -notin @('claude', 'codex') -or ($levelDown -and $c.modelFrom -eq 'quality')) { continue }
        $floor = ''; $exf = Pick-ByRole $ex.floor $role (Role-Kind $role) $null; if ($exf -and $exf.PSObject.Properties[$c.agent]) { $floor = [string]$exf.($c.agent) }
        $dn = Step-Down $c.agent $c.model $sd.ladders $floor
        if ($dn) { $info += "exploring: $($c.agent) $($c.model) -> $dn"; $c.model = $dn; $c.modelFrom = 'explore'; $explored = $true }
      }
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
  # T-048 C (D-087): in a lane, a chain member on a plan no other lane is using now takes the stage (lanesSpread).
  if (($LaneOf -or $null -ne $script:busySim) -and -not $isOnce -and [bool](Default-Of 'lanesSpread' $true)) {
    $sp = Select-SpreadCandidate $cands @(Get-BusyPools $true) { param($c) Candidate-Fits $c $role } { param($c) Quota-Key ([string]$c.agent) (Model-Short ([string]$c.agent) ([string]$c.model)) }
    if ($sp.note) { $cands = @($sp.cands); $info += $sp.note }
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
            quality = [string]$rq.level; qualitySource = [string]$rq.source; qualityNote = $qualityNote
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
      kind = [string]$entry.taskKind; size = [string]$entry.size; risk = [string]$entry.risk; projectType = [string]$entry.projectType
      reason = [string]$entry.reason; outsideChain = [bool]$entry.outsideChain
      explore = [bool]$entry.explore; pool =(Quota-Key ([string]$entry.agent) (Model-Short ([string]$entry.agent) ([string]$entry.model)))
      overnight = [bool]$Overnight }
    if ($entry.blocked) { $row.blocked = $true }   # T-027: no verdict will come for this attempt (Get-BlockedStages)
    if ([string]$entry.machine) { $row.machine = [string]$entry.machine }   # T-050: the stage's agent ran on this machine
    [IO.File]::AppendAllText((Join-Path $script:usageDir 'model-stats.jsonl'), (($row | ConvertTo-Json -Compress) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
  } catch {}
}

# The role -> kind map the panel gets (config.kinds): the run team's, plus every queued team's roles (the run team wins
# a name clash; a stage entry's own 'kind' is the exact one, T-007).
function Get-QueueTeamKinds {
  $m = [ordered]@{}
  $base = if ($script:runCtx -and $script:runCtx.kinds) { $script:runCtx.kinds } else { Team-Kinds }
  foreach ($k in $base.Keys) { $m[$k] = $base[$k] }
  foreach ($t in @($script:queueList)) {
    if ($t -and $t.kinds) { foreach ($k in $t.kinds.Keys) { if (-not $m.Contains($k)) { $m[$k] = $t.kinds[$k] } } }
  }
  return $m
}
# Live status for Herdr panels: .ai/relay/status.json (never committed; .ai/relay is git-ignored)
$script:history = New-Object System.Collections.ArrayList
$script:queueList = New-Object System.Collections.ArrayList
$script:currentTask = ''
# T-027 (D-062): tasks of this run that wait for you (task -> @{ task; why; role }), those you were already told about,
# and whether the queue's planning stage is running (it works on no task file yet).
$script:needsYou = [ordered]@{}; $script:needsYouTold = @{}; $script:queuePlanning = $false
$script:usage = $null; $script:usageAt = [datetime]::MinValue
function Write-Status([string]$state, $st = $null, [string]$label = '', [string]$terminal = '', [string]$waiting = '') {
  try { Sync-RelayState $state } catch {}   # T-040: what Herdr shows for this tab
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
    # T-007: config describes the run's own team and stage lists; 'team' is the one whose stage runs now.
    $rc = $script:runCtx
    $runFirst = @(if ($rc) { $rc.first } else { $first }); $runFix = @(if ($rc) { $rc.loopStages } else { $loopStages })
    $o = [ordered]@{
      state    = $state                     # running | waiting | paused | finished | stopped
      team     = [string]$script:Team
      # The run's level (T-018): 'relay quality -SwitchScope run' > -Quality > the team's map > the global default.
      # A task's Quality: line and a raised fix round show on the stage entries.
      quality  = [string](Resolve-QualityLevel '' $(if ($script:qualityRun) { $script:qualityRun } else { $script:Quality }) $(if ($rc) { $rc.quality } else { $script:teamQuality }) (Default-Of 'quality' $null)).level
      waiting  = $waiting                   # the question the relay is asking you, if any
      error    = $(if ($script:fatal) { [string]$script:fatal } else { '' })   # why it stopped, if an error ended it
      stage    = $script:n
      role     = $(if ($st) { $st.Role } else { '' })
      # D-042 (B7): the agent really running the stage (a refiner is started as 'claude' but may run on any agent).
      agent    = $(if ($st) { $re = @($script:history | Where-Object { $_.state -eq 'running' -and $_.role -eq $st.Role }) | Select-Object -Last 1
                              if ($re -and $re.agent) { [string]$re.agent } else { [string]$st.Agent } } else { '' })
      pool     = $(if ($st) { try { $rp = @($script:history | Where-Object { $_.state -eq 'running' -and $_.role -eq $st.Role }) | Select-Object -Last 1
                                     if ($rp -and $rp.agent) { [string](Quota-Key ([string]$rp.agent) (Model-Short ([string]$rp.agent) ([string]$rp.model))) } else { '' } } catch { '' } } else { '' })   # T-048 C: the quota pool this stage draws on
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
      pidStarted = $(if (-not $script:pidStarted) { try { $script:pidStarted = (Get-Process -Id $PID).StartTime.ToString('o') } catch {}; $script:pidStarted } else { $script:pidStarted })   # T-045
      overnight = [bool]$script:Overnight
      permissionsSkipped = [bool]$script:skipPerms   # agents started without permission checks (overnight, or D-036)
      # Pause/Stop act between stages; until then the panel shows "pausing/stopping after this stage".
      pauseRequested = [bool](Test-Path $pauseFile); stopRequested = [bool](Test-Path $stopFile)
      until    = $(if (-not $script:Overnight) { '' } elseif ($script:untilAt -ne [datetime]::MaxValue) { $script:untilAt.ToString('o') } else { 'done' })
      maxCycles = [int]$script:MaxCycles    # overnight cycle limit; 0 = none
      queueMode = [bool]($script:Queue -or ([string]$script:Tasks).Trim())
      cycle    = [int]$script:cycle
      nightBranch = [string]$script:nightBranch
      nightBranchPending = [bool]$script:pendingBranch   # T-051: planned, not made yet (made when the first stage, lane or task starts)
      firstPass = $runFirst.Count           # stages in the first pass
      loopSize  = $runFix.Count             # stages per fix round
      plannedMax = $runFirst.Count + $runFix.Count * $MaxRounds + @($script:history | Where-Object { $_.secondOpinion }).Count   # T-019: extra stages
      timeoutMin = $TimeoutMin
      # $script: on purpose: PowerShell scoping is dynamic, so a bare $Stages/$Loop here would read Run-Pass's
      # $stages / Run-Job's $loop (lists of stage objects) when Write-Status is called from inside them.
      config   = [ordered]@{ team = $(if ($rc) { $rc.name } else { $script:Team }); judge = $(if ($rc) { $rc.judge } else { $script:judgeRole })
                             stages = [string]$(if ($rc) { $rc.stagesSpec } else { $script:Stages }); loop = [string]$(if ($rc) { $rc.loopSpec } else { $script:Loop })
                             kinds = (Get-QueueTeamKinds)
                             effort = [string]$script:Effort; model = [string]$script:Model; askEachRound = [bool]$script:AskEachRound
                             profile = [string]$script:RunProfile; globalProfile = [string](Sel-Of 'profile' 'team')
                             projectProfile = $(if ($script:projProfile -and $script:projProfile.PSObject.Properties['default']) { [string]$script:projProfile.default } else { '' })
                             here = $(if ($HereTerminal) { "$HereAgent ($HereTerminal)" } else { '' }) }
      stages   = @($script:history)
      queue    = @($script:queueList)       # queue mode: one entry per task (id, title, agents, state, verdict, team, depends, handoff, why, needsYou, blockedBy)
      queueOutcomes = $(if (Get-Command Get-QueueOutcomes -ErrorAction SilentlyContinue) { Get-QueueOutcomes $state } else { [ordered]@{} })   # T-052
      needsYou = @(if ($script:needsYou) { $script:needsYou.Values })   # T-027: tasks waiting for you (task, why, role)
      currentTask = $script:currentTask
      usage    = $script:usage
      outlook  = $script:outlook            # quota planner (D-029): states, safe-until, Antigravity outages, OpenRouter budget
      # D-034: what this run spent so far (finished stages; Claude's figure is the API-equivalent from its status line,
      # OpenRouter's is real money) and the switches waiting for the next stage ('relay switch').
      spend    = [ordered]@{ usd = [math]::Round($script:spend.all, 4); openrouterUsd = [math]::Round($script:spend.openrouter, 4)
                             tokens = $script:spend.tokens; openrouterCapUsd = (Scale-Budget ([double](Sel-Budget 'runCapUsd' 3.0)) $script:stageShare $script:stageKeyLimit) }
      switches = @($script:overrides.Keys | ForEach-Object { [ordered]@{ role = $_; use = (($script:overrides[$_].chain | ForEach-Object { Format-Cand $_ }) -join ' | '); scope = $script:overrides[$_].scope } })
    }
    # T-047: a run with lanes lists them (lane, task, worktree, branch, state, the lane's stage); a run without has no such key.
    if (($script:laneRecs -and $script:laneRecs.Count -or $script:laneHeldTask) -and (Get-Command Get-LaneStatusRows -ErrorAction SilentlyContinue)) { $o['lanes'] = @(Get-LaneStatusRows) }
    $json = $o | ConvertTo-Json -Compress -Depth 6
    [IO.File]::WriteAllText((Join-Path $relayDir 'status.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
    if ($script:checkpointOn) { Save-RunCheckpoint $state }   # T-045: run.json, what a resumed relay starts from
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
# T-051 (D-097): which branch tonight's work goes on. A restart the same night stays on that night's branch (a failed
# start, a stop and a restart used to chain one empty branch after another: 1928 -> 0121 -> 0123); an older night branch
# is left behind and a new one starts from it, as before. Pure: no git, so a test can fix the clock. $hours =
# overnight.reuseBranchHours (default 12; 0 = always a new branch). The name's time is local time (yyyyMMdd-HHmm).
function Get-NightBranchPlan([string]$current, [datetime]$now, [double]$hours, [string]$base = '') {
  $plan = @{ reuse = $false; name = ('relay/overnight-' + $now.ToString('yyyyMMdd-HHmm')); from = $base; older = ''; made = $null; line = '' }
  $made = $null
  if ($current -match '^relay/overnight-(\d{8})-(\d{4})$') {
    try { $made = [datetime]::ParseExact($Matches[1] + $Matches[2], 'yyyyMMddHHmm', [Globalization.CultureInfo]::InvariantCulture) } catch { $made = $null }
  }
  $madeText = ''
  if ($made) {
    $plan.made = $made
    $madeText = $(if ($made.Date -eq $now.Date) { $made.ToString('HH:mm') } else { $made.ToString('ddd dd MMM HH:mm') })
    $age = ($now - $made).TotalHours
    if ($hours -gt 0 -and $age -ge 0 -and $age -lt $hours) { $plan.reuse = $true; $plan.name = $current }
    else { $plan.older = $current }
  }
  $plan.line = $(
    if ($plan.reuse) { "stays on $current (this night's branch, made $madeText; a restart the same night keeps one branch)" }
    elseif ($plan.older) { "new branch $($plan.name) from $base, which is on the older night branch $current (made $madeText), made when the first stage starts (never pushed; review it in the morning)" }
    else { "new branch $($plan.name) from $base, made when the first stage starts (never pushed; review it in the morning)" })
  return $plan
}
# The night branch is made only when work starts (T-051, D-097): before the first stage, lane or queued task, never at the
# pre-flight, so a start that fails its checks leaves no empty branch behind. $script:pendingBranch says it is still to do.
# A pre-flight night is strict (the work must never land on the branch the folder was on); Make overnight is not.
function Complete-PendingBranch {
  if (-not $script:pendingBranch) { return }
  $script:pendingBranch = $false
  $git = $(if ($script:gitExe) { $script:gitExe } else { (Get-Command git | Select-Object -First 1).Source })
  # Invoke-Native, not '& git': git prints normal progress on stderr, which 5.1 with ErrorActionPreference Stop treats as fatal.
  $gs = Invoke-Native $git @('-C', $Folder, 'switch', '-c', $script:nightBranch) 60
  if ($gs.Code -eq 0) { Write-Host "  overnight: now on branch $($script:nightBranch)." -ForegroundColor Yellow; return }
  if ($script:pendingBranchStrict) { throw "Couldn't create branch $($script:nightBranch): $($gs.Err.Trim())" }
  Write-Host "  overnight: couldn't create $($script:nightBranch) ($($gs.Err.Trim())); staying on the current branch." -ForegroundColor Yellow
  $script:nightBranch = ''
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
  # T-051: the same-night rule as the pre-flight's (Get-NightBranchPlan); the switch itself waits for the next stage start,
  # not under a working agent (Complete-PendingBranch), and is not strict: no branch = it stays where it is, as before.
  $script:nightBranch = ''; $script:pendingBranch = $false; $script:pendingBranchStrict = $false; $script:nightBranchReused = $false
  if (-not $script:nightBase) { Write-Host '  (not a git repository: no overnight branch)' -ForegroundColor Yellow }
  else {
    $onNow = (Git-Out @('rev-parse', '--abbrev-ref', 'HEAD')).Trim()
    $plan = Get-NightBranchPlan $onNow (Get-Date) ([double](Ovn-Of 'reuseBranchHours' 12)) $script:nightBase
    $script:nightBranch = $plan.name; $script:pendingBranch = (-not $plan.reuse); $script:nightBranchReused = [bool]$plan.reuse
    if ($plan.reuse) { Write-Host "  branch: $($plan.line)." -ForegroundColor Yellow }
  }
  if (-not $LaneOf -and -not (Codex-Trusts $Folder)) {   # (a lane: the run relay owns trust, T-048)
    Add-Content -Path (Join-Path $HOME '.codex\config.toml') -Value "`n[projects.'$($Folder.TrimEnd('\'))']`ntrust_level = `"trusted`"" -Encoding UTF8
    Write-Host '  marked this folder trusted in Codex, so Codex stages don''t stop at its trust question.' -ForegroundColor DarkGray
  }
  Keep-Awake
  Write-Host ("`n== Switched to OVERNIGHT mode == no more questions; next stages skip all permissions; " +
    "$(if ($script:nightBranch -and $script:pendingBranch) { "new branch $($script:nightBranch) from the next stage; " })keeps going $(Night-LimitText).") -ForegroundColor Yellow
  Write-Status 'running'
}

# A question the relay asks in its tab, that "Make overnight" can also answer: it reads keys itself (no blocking
# Read-Host) so it can notice the OVERNIGHT switch meanwhile and then take $nightAnswer.
# T-040: every call says what the wait is ($waitKey, $waitTitle), so the tab shows 'blocked' and you are told once.
function Read-Choice([string]$prompt, [string]$nightAnswer, [string]$waitKey, [string]$waitTitle) {
  if ($Overnight) { Write-Host "$prompt (overnight: $nightAnswer)"; return $nightAnswer }
  if ($LaneOf) { Write-Host "$prompt (lane $Lane asks nothing: $nightAnswer)"; return $nightAnswer }   # T-047: the run relay asks
  Enter-UserWait $waitKey $waitTitle $prompt.Trim()
  try {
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
  } finally { Exit-UserWait }
}

# 'relay switch' (D-034): .ai/relay/SWITCH.json changes agent/model/effort for the next stage of a role (scope next)
# or for the rest of the run (scope run). Read before every stage; the running stage is never touched.
function Read-Switches {
  if (-not (Test-Path $switchFile)) { return }
  $sw = Read-SwitchFile $switchFile
  Remove-Item $switchFile -Force -ErrorAction SilentlyContinue
  if (-not $sw) { return }
  if ($sw.error) { Write-Host "  switch ignored: $($sw.error)" -ForegroundColor DarkYellow; return }
  if ($sw.clear) { $script:overrides.Clear(); $script:qualityRun = ''; $script:qualityNext = ''; Write-Host "`n== Switches cleared ==" -ForegroundColor Yellow }
  if ($sw.quality) {   # 'relay quality' (T-018)
    if ($sw.qualityScope -eq 'run') { $script:qualityRun = $sw.quality; $script:qualityNext = '' } else { $script:qualityNext = $sw.quality }
    Write-Host "`n== Quality == $($sw.quality) ($(if ($sw.qualityScope -eq 'run') { 'rest of the run' } else { 'next stage' }))" -ForegroundColor Yellow
  }
  foreach ($k in $sw.roles.Keys) {
    $script:overrides[$k] = @{ chain = $sw.roles[$k]; scope = $sw.scope }
    Write-Host "`n== Switch == $k -> $(($sw.roles[$k] | ForEach-Object { Format-Cand $_ }) -join ' | ') ($(if ($sw.scope -eq 'run') { 'rest of the run' } else { 'next stage' }))" -ForegroundColor Yellow
  }
}
# T-051 (D-097): a PAUSE the relay makes itself (it waits for your approval or for a task that needs you) says so in the
# file, so it can be taken away again when the run ends any other way (overnight cutoff, 'q', an error): a PAUSE made by
# you or the panel is empty and is never touched.
function New-RelayPause { New-Item -ItemType File -Path $pauseFile -Value 'made by the relay: it waits for you' -Force | Out-Null }
function Remove-RelayPause {
  try {
    if ((Test-Path -LiteralPath $pauseFile) -and ([IO.File]::ReadAllText($pauseFile)).StartsWith('made by the relay:')) { Remove-Item -LiteralPath $pauseFile -Force -ErrorAction SilentlyContinue }
  } catch {}
}
function Check-Controls {
  Convert-ToOvernight
  Read-Switches
  if (Test-Path $stopFile) {
    # T-051 (D-097): the relay that acts on STOP takes the file away, before anything else is written (status.json then says
    # stopRequested false), so the next start begins clean. A PAUSE next to it goes too. A lane relay keeps its own: the run
    # relay forwards and re-sends them (T-047 F3) and keeps or removes the lane's worktree.
    if (-not $LaneOf) {
      $hadPause = Test-Path $pauseFile
      Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue
      Remove-Item -LiteralPath $pauseFile -Force -ErrorAction SilentlyContinue
      Write-Host "STOP handled: removed .ai/relay/STOP$(if ($hadPause) { ' and PAUSE' }) so the next start begins clean." -ForegroundColor DarkGray
    }
    Write-Status 'stopped'; Write-Host "`nSTOP file found - relay stopped." -ForegroundColor Red
    Complete-RunEnd
    if (Get-Command Write-NightReport -ErrorAction SilentlyContinue) { Write-NightReport 'stopped by you' }
    if (Get-Command Complete-RunReport -ErrorAction SilentlyContinue) { Complete-RunReport 'STOP asked by you' }
    if ($LaneOf) { Write-LaneResult 'stopped' 'STOP file' }   # T-047: tells the run relay (nothing is merged)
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
$script:cleanupKeep = '(?i)mcp|modelcontextprotocol|\\\.local\\bin\\claude|\\OpenAI\\Codex\\|\\\.gemini\\|\\WindowsApps\\|\\bin\\agent-stage\.ps1'
# T-044: a stage launcher (bin/agent-stage.ps1) of this project whose parent is gone: nothing owns it any more.
function Select-OrphanLaunchers($procs, [string]$folder) {
  $folderRx = [regex]::Escape($folder.TrimEnd('\'))
  return @($procs.Values | Where-Object {
    $_.Name -match '^(powershell|pwsh)\.exe$' -and "$($_.CommandLine)" -match '\\bin\\agent-stage\.ps1' -and
    "$($_.CommandLine)" -match "$folderRx\\\.ai\\relay\\" -and -not $procs.ContainsKey([int]$_.ParentProcessId) })
}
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
      # (Not another terminal's tree: T-041. Orphans below are still looked for.)
      if ($g.Code -eq 0 -and -not (Get-TerminalRefusal $terminal $g.Out)) { try { $gj = $g.Out | ConvertFrom-Json; $root = [int]$gj.pid; $agentPid = [int]$gj.foreground.pid } catch {} }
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
                     tick = Get-Date; limitUntil = $null; resetText = ''; handoverAfter = $null; lastWhy = ''; got = ''
                     tPending = $false; tErrAt = $null; tRetryAt = $null; tWorked = $false; tWorkSince = $null; tFailSince = $null; tLast = @{}; tRetryWin = '' }   # T-064
}
# What 'hc send --wait' answered (T-041): @{ ok; blocked; why; started = $true | $false | $null; turn }. ok $false =
# nothing was typed ('blocked': the agent asks something; 'finished': the terminal ended). started $null = the program
# reports no state, so hc can't say.
function Read-SendAnswer($r) {
  if ([int]$r.Code -ne 0) {
    $all = "$($r.Out)`n$($r.Err)".Trim()
    $m = [regex]::Match($all, '"kind"\s*:\s*"([a-z_]+)"')
    $why = $(if ($m.Success) { "hc: $($m.Groups[1].Value)" } else { "hc send failed: $($all -replace '\s+', ' ')" })
    return @{ ok = $false; blocked = ([int]$r.Code -eq 9 -or $m.Groups[1].Value -eq 'blocked'); why = $why; started = $null; turn = 0 }
  }
  $o = $null; try { $o = ([string]$r.Out).Trim() | ConvertFrom-Json } catch {}
  $started = $null; if ($o -and $null -ne $o.started) { $started = [bool]$o.started }
  return @{ ok = $true; blocked = $false; why = ''; started = $started; turn = $(if ($o) { [int]$o.turn } else { 0 }) }
}
# Types $text into a stage's agent; hc's answer says whether it was taken. Never forced: hc refuses to type into an
# agent that asks something. Returns @{ taken = $true | $false | $null (can't say, counted as sent); blocked; why;
# typed = the text went in before the agent asked }.
function Send-Agent([string]$terminal, [string]$text) {
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $a = Read-SendAnswer (Invoke-Native $hcExe @('send', $terminal, $text, '--wait', '--timeout', '5') 150)
  if (-not $a.ok) { return @{ taken = $false; blocked = $a.blocked; why = $a.why } }
  # What went in as a message counts as the relay's own, so its turn doesn't read as you typing into the tab.
  $count = { $script:sentTo[$terminal] = $(if ($script:sentTo.ContainsKey($terminal)) { [int]$script:sentTo[$terminal] } else { 1 }) + 1 }
  $taken = $a.started
  $why = ''
  if ($taken -ne $true) {
    # Codex takes a pasted Enter as a newline, so the text can sit in its input box: one Enter, but never into a menu
    # or a question (one can open because of the message: an Enter would answer it).
    $look = { $g = $null; try { $g = (Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out | ConvertFrom-Json } catch {}; $g }
    $scr = ''; try { $scr = (Invoke-Native $hcExe @('read', $terminal, '--lines', '25') 60).Out } catch {}
    $g = & $look
    $menu = $(if ([string]$g.status.state -eq 'blocked') { 'Herdr says it waits for your answer' } else { Test-ScreenMenu $scr })
    if ($menu) { . $count; return @{ taken = $false; blocked = $true; why = $menu; typed = $true } }
    $began = { param($g) [string]$g.status.state -eq 'working' -or [int]$g.turn -gt $a.turn }
    if ($null -ne $taken -and (& $began $g)) { $taken = $true }   # it started just after hc looked
    else {
      [void](Invoke-Native $hcExe @('keys', $terminal, 'enter') 30)
      if ($null -ne $taken) {
        Start-Sleep -Seconds 3
        $g = & $look
        $taken = [bool](& $began $g)
        $state = [string]$g.status.state
        if (-not $taken) { $why = "it did not start on it$(if ($state) { " (it reports '$state')" })" }
      }
    }
  }
  if ($taken -ne $false) { . $count }
  return @{ taken = $taken; blocked = $false; why = $why; typed = $true }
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
  # T-041: an id that is another terminal's by now is not interrupted, killed or walked.
  $raw = ''; try { $raw = [string](Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out } catch {}
  $why = Get-TerminalRefusal $terminal $raw
  if ($why) { return @{ text = "left alone: terminal $terminal $why"; killed = $false } }
  Stop-Agent $terminal; Start-Sleep -Seconds 4
  $root = 0; try { $root = [int](((Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out | ConvertFrom-Json).pid) } catch {}
  $all = @{}; Get-CimInstance Win32_Process | ForEach-Object { $all[[int]$_.ProcessId] = $_ }
  # Windows keeps a dead parent's id in ParentProcessId and gives ids out again, so a process older than its "parent"
  # is not its child: without that test the tree could take in, and kill, a stranger (T-026).
  $tree = @(); if ($root) { $q = @($root); while ($q.Count) { $x = $q[0]; $q = @($q | Select-Object -Skip 1); foreach ($p in $all.Values) { if ([int]$p.ParentProcessId -eq $x -and [int]$p.ProcessId -notin $tree -and (-not $all[$x] -or $p.CreationDate -ge $all[$x].CreationDate)) { $tree += [int]$p.ProcessId; $q += [int]$p.ProcessId } } } }
  foreach ($id in $tree) { [void](Invoke-Native 'taskkill.exe' @('/pid', "$id", '/t', '/f') 30) }
  [void](Invoke-Native $hcExe @('kill', $terminal) 30)
  Start-Sleep -Seconds 2
  # Anything this stage started for the project that isn't under a terminal any more (servers, builds, browsers).
  $folderRx = [regex]::Escape($Folder.TrimEnd('\'))
  $orph = @(Get-CimInstance Win32_Process | Where-Object {
    $_.Name -match '^(node|workerd|chrome|msedge|esbuild|wrangler|python|python3|bun|deno|java)\.exe$' -and
    "$($_.CommandLine)" -match $folderRx -and $_.CreationDate -and $_.CreationDate -ge $since.AddSeconds(-30) -and -not $all.ContainsKey([int]$_.ParentProcessId) })
  foreach ($p in $orph) { [void](Invoke-Native 'taskkill.exe' @('/pid', "$($p.ProcessId)", '/t', '/f') 30) }
  # What is still there? A killed process can take a moment to go, and its id can already be another's by now: look
  # for up to 10 s, and count only the very processes that were there before (same id and creation time).
  $born = @{}
  foreach ($id in @($tree) + @($root | Where-Object { $_ })) { if ($all[$id]) { $born[$id] = $all[$id].CreationDate } }   # 0 = no root
  foreach ($p in $orph) { $born[[int]$p.ProcessId] = $p.CreationDate }
  for ($k = 0; $k -le 10; $k++) {
    Start-Sleep -Seconds 1
    $now = @{}; Get-CimInstance Win32_Process | ForEach-Object { $now[[int]$_.ProcessId] = $_.CreationDate }
    $left = @($born.Keys | Where-Object { $now.ContainsKey($_) -and $now[$_] -eq $born[$_] })
    if (-not $left.Count) { break }
  }
  $txt = "killed its agent and terminal ($(@($tree).Count) process(es)$(if ($orph.Count) { ", plus $($orph.Count) leftover node/workerd/chrome" }))"
  if ($left.Count) { $txt += "; STILL RUNNING: pid $($left -join ', ') (check the tab)" }
  return @{ text = $txt; killed = (-not $left.Count) }
}
# Abandon a stage (time limit, stuck, your "next stage", or handed over): end it, keep its work, tell the next stage.
function Abandon-Stage($entry, [string]$terminal, [bool]$here, [int]$i, $st, [string]$why) {
  if ($script:stageRemote) { return (Abandon-RemoteStage $entry $i $st $why) }   # T-050
  $end = End-Stage $terminal $here $(if ($script:stagePorcAt) { $script:stagePorcAt } else { $script:stageStart })
  if (-not $here) { try { Remove-StageTempOf $i 10 } catch {} }   # T-052: its agent is ended; its temp folder goes (a takeover makes its own)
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
  $raw = ''; try { $raw = [string](Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out } catch {}
  if (Get-TerminalRefusal $terminal $raw) { return '' }   # T-041
  $root = 0; try { $root = [int](($raw | ConvertFrom-Json).pid) } catch {}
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
# ---------- T-051 (D-098): "you typed into it" for a Claude stage, counted in its transcript ----------
# Herdr's `turn` counts turns the relay never caused (a background task that finishes while the agent waits idle, an
# interrupt, a resume), so on 5 Dec a finished executor's tab was kept as "typed into". A Claude stage has a transcript,
# ~/.claude/projects/<project>/<session>.jsonl (a lane's project is its worktree: found by a wildcard), one line per
# message. Prompts appear as user lines or queued attachments. The relay gave: its argv prompt, the messages it sent
# (Send-Agent: nudges) and one continue prompt per T-044 resume. More real prompts than that = somebody typed.
# $projectsDir is for tests; empty = the real one (CLAUDE_CONFIG_DIR, else ~/.claude).
function Get-ClaudeTranscript([string]$session, [string]$projectsDir = '') {
  if ($session -notmatch '^[0-9a-fA-F-]{8,64}$') { return '' }
  if (-not $projectsDir) {
    $cfgHome = $(if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' })
    $projectsDir = Join-Path $cfgHome 'projects'
  }
  if (-not (Test-Path -LiteralPath $projectsDir)) { return '' }
  $best = $null
  foreach ($d in @([IO.Directory]::GetDirectories($projectsDir))) {
    $f = Join-Path $d "$session.jsonl"
    if (Test-Path -LiteralPath $f) { $fi = Get-Item -LiteralPath $f; if (-not $best -or $fi.LastWriteTime -gt $best.LastWriteTime) { $best = $fi } }
  }
  if ($best) { return $best.FullName }
  return ''
}
# Count user messages and queued prompts, including older attachments with no origin. Skip tool results, meta lines,
# compaction summaries, sidechains, queued reports from peers or task notifications, and Claude's interrupt marker.
# A line that looks like a prompt but can't be parsed counts (the tab stays).
function Test-RealPromptLine([string]$line) {
  $queued = $line.IndexOf('"queued_command"') -ge 0 -and
    $line -match '"type"\s*:\s*"attachment"' -and $line -match '"type"\s*:\s*"queued_command"' -and
    $line -match '"commandMode"\s*:\s*"prompt"'
  if (-not $queued) {
    if ($line.IndexOf('"user"') -lt 0) { return $false }
    if ($line -notmatch '"type"\s*:\s*"user"') { return $false }
    if ($line -notmatch '"role"\s*:\s*"user"\s*,\s*"content"\s*:\s*(?:"|\[\s*\{\s*"type"\s*:\s*"(?!tool_result"))') { return $false }
  }
  if ($line.Length -gt 200000) { return $true }   # looks like a prompt and is too big to parse in 5.1: counts (the tab stays)
  $o = $null
  try { $o = $line | ConvertFrom-Json } catch { return $true }
  if ([string]$o.type -eq 'attachment') {
    $attachment = $o.attachment
    if ($o.isMeta -or $o.isSidechain -or $attachment.isMeta) { return $false }
    if ([string]$attachment.origin.kind -in @('peer', 'task-notification')) { return $false }
    return ([string]$attachment.type -eq 'queued_command' -and [string]$attachment.commandMode -eq 'prompt')
  }
  if ([string]$o.type -ne 'user') { return $false }
  if ($o.isMeta -or $o.isCompactSummary -or $o.isSidechain) { return $false }
  $c = $o.message.content
  $text = ''
  if ($c -is [string]) { $text = $c }
  else {
    foreach ($b in @($c)) {
      if ([string]$b.type -eq 'tool_result') { return $false }
      if ([string]$b.type -eq 'text') { $text += [string]$b.text + "`n" }
    }
  }
  $t = $text.TrimStart()
  if ($t.StartsWith('<task-notification>') -or $t.StartsWith('[Request interrupted by user')) { return $false }
  return $true
}
# The real prompts in a transcript file, or -1 when it can't be read. (The agent may still be writing: shared read.)
function Count-RealPrompts([string]$path) {
  $n = 0; $fs = $null; $sr = $null
  try {
    $fs = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
    while ($null -ne ($line = $sr.ReadLine())) { if (Test-RealPromptLine $line) { $n++ } }
  } catch { return -1 } finally { if ($sr) { $sr.Dispose() } elseif ($fs) { $fs.Dispose() } }
  return $n
}
# @{ real; given } for a Claude stage whose transcript can be read, else $null (the old turn rule then decides: other
# agents, a stage on another machine, no transcript, or one that holds no prompt at all = a format not understood:
# the argv prompt is always one).
function Get-TypedInfo($entry, [string]$terminal) {
  try {
    if ([string]$entry.agent -ne 'claude' -or -not [string]$entry.session -or [string]$entry.machine) { return $null }
    $path = Get-ClaudeTranscript ([string]$entry.session)
    if (-not $path) { return $null }
    $real = Count-RealPrompts $path
    if ($real -lt 1) { return $null }
    $sent = $(if ($script:sentTo.ContainsKey($terminal)) { [int]$script:sentTo[$terminal] } else { 1 })   # the argv prompt + Send-Agent messages
    $resumes = 0
    if ($script:relayDir -and $entry.n) { $resumes = Count-Lines (Join-Path $script:relayDir "stage-$($entry.n).resumes.log") }   # T-044: a continue prompt each
    return @{ real = $real; given = ($sent + $resumes) }
  } catch { return $null }
}
# Which of a run's stage tabs may close: finished stages ('done'), not your own session, and not a tab you typed into.
# Returns @{ close = @(entries); keep = @("why") }. $turnOf: terminal -> Herdr turn count; $sent: terminal -> messages sent;
# $typed (T-051, optional): terminal -> @{ real; given } from a Claude stage's transcript, which then replaces the turn rule.
function Select-DoneTabs($history, $turnOf, $sent, $typed = $null) {
  $close = @(); $keep = @()
  foreach ($h in @($history)) {
    if (-not $h.terminal -or $h.here) { continue }
    if ($h.state -ne 'done') { $keep += "stage $($h.n) ($($h.state))"; continue }
    $t = [string]$h.terminal
    $mine = if ($sent.ContainsKey($t)) { [int]$sent[$t] } else { 1 }
    if (-not $turnOf.ContainsKey($t)) { $keep += "stage $($h.n) (could not read its state)"; continue }   # D-048 review N1
    # T-051: a Claude stage's transcript says what was typed (its Herdr turn also counts turns nobody typed); no transcript = the turn rule.
    if ($typed -and $typed.ContainsKey($t) -and $typed[$t]) {
      $ty = $typed[$t]
      if ([int]$ty.real -gt [int]$ty.given) { $keep += "stage $($h.n) (you typed into it: $($ty.real) prompts in its transcript, the relay gave $($ty.given))"; continue }
      $close += $h; continue
    }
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
  $until = (Get-Date).AddSeconds($grace); $info = $null; $raw = ''
  while ($true) {
    try { $raw = [string](Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out; $info = $raw | ConvertFrom-Json } catch { $info = $null }
    if (-not $info -or [string]$info.status.state -ne 'working' -or (Get-Date) -ge $until) { break }
    # T-041: hc says when it stops working. Should it come back at once (an error, a message to this tab), don't spin.
    $left = [int][math]::Max(1, [math]::Ceiling(($until - (Get-Date)).TotalSeconds))
    $asked = Get-Date
    try { [void](Invoke-Native $hcExe @('wait', $terminal, '--timeout', "$left") ($left + 30)) } catch {}
    if (((Get-Date) - $asked).TotalSeconds -lt 1) { Start-Sleep -Seconds 2 }
  }
  $why = Get-TerminalRefusal $terminal $raw
  if ($why) { Write-Host "  tab kept open: terminal $terminal $why." -ForegroundColor DarkGray; return }
  $turnOf = @{}; if ($info -and $null -ne $info.turn) { $turnOf[$terminal] = [int]$info.turn }
  $probe = @{ n = $entry.n; terminal = $terminal; here = $false; state = 'done' }
  $typed = @{}; $ti = Get-TypedInfo $entry $terminal; if ($ti) { $typed[$terminal] = $ti }   # T-051
  $pick = Select-DoneTabs @($probe) $turnOf $script:sentTo $typed
  if (-not @($pick.close).Count) { Write-Host "  tab kept open: $($pick.keep -join ', '); 'relay cleanup' closes it once the run is over." -ForegroundColor DarkGray; return }
  $tab = Find-TabOf $terminal
  if (-not $tab) { return }
  if ($tab.count -gt 1) { Write-Host "  tab kept open: you added a pane to it." -ForegroundColor DarkGray; return }   # review F2
  try { [void](Herdr @('do', 'tab.close', '--id', $tab.id, '--confirmed', 'true')); Write-Host "  closed its tab (frees the agent's memory)." -ForegroundColor DarkGray; return $true }
  catch { Write-Host "  could not close its tab ($($_.Exception.Message)); it closes when the run ends." -ForegroundColor DarkGray }
}
# When a run finishes or is stopped: close its finished stage tabs still open (closeDoneTabs 'run', or ones kept/missed).
function Close-RunTabs {
  if ((Close-TabsMode (Default-Of 'closeDoneTabs' $true)) -eq 'off') { return }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  # Only stages whose tab is still there (D-048 closes most right after their stage).
  $open = @(); $tabOf = @{}
  foreach ($h in @($script:history)) { if ($h.terminal) { $tb = Find-TabOf ([string]$h.terminal); if ($tb) { $open += $h; $tabOf[[string]$h.terminal] = $tb } } }
  $turnOf = @{}; $mine = @(); $others = @(); $typed = @{}
  foreach ($h in $open) {
    $raw = ''; try { $raw = [string](Invoke-Native $hcExe @('get', [string]$h.terminal, '--json') 30).Out } catch {}
    $why = Get-TerminalRefusal ([string]$h.terminal) $raw   # T-041: only the stage's own terminal's tab closes
    if ($why) { $others += "stage $($h.n) (its terminal $why)"; continue }
    $mine += $h
    try { $turnOf[[string]$h.terminal] = [int](($raw | ConvertFrom-Json).turn) } catch {}
    $ti = Get-TypedInfo $h ([string]$h.terminal); if ($ti) { $typed[[string]$h.terminal] = $ti }   # T-051
  }
  $pick = Select-DoneTabs $mine $turnOf $script:sentTo $typed
  $closed = 0; $keep = @($pick.keep) + $others
  foreach ($h in $pick.close) {
    $tab = $tabOf[[string]$h.terminal]
    if ($tab.count -gt 1) { $keep += "stage $($h.n) (you added a pane)"; continue }   # D-048 review F2
    try { [void](Herdr @('do', 'tab.close', '--id', $tab.id, '--confirmed', 'true')); $closed++ } catch {}
  }
  if ($closed -or $keep.Count) { Write-Host "  closed $closed finished stage tab(s)$(if ($keep.Count) { "; kept $($keep -join ', '); 'relay cleanup' closes them once the run is over" })." -ForegroundColor DarkGray }
}
# T-051 (D-098): a stage the run leaves behind still running (the relay ends by an error, Ctrl+C or 'q': D-039 never kills
# an agent at those points). One line each; 'relay cleanup' ends them. Never kills, never closes.
function Get-StillWorking {
  $out = @()
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  if (-not $hcExe) { return $out }
  foreach ($h in @($script:history)) {
    if (-not $h -or $h.here -or -not $h.terminal -or [string]$h.state -ne 'running') { continue }
    $raw = ''; try { $raw = [string](Invoke-Native $hcExe @('get', [string]$h.terminal, '--json') 15).Out } catch {}
    if (-not $raw) { continue }
    if (Get-TerminalRefusal ([string]$h.terminal) $raw) { continue }   # another terminal now: not ours to name
    $g = $null; try { $g = $raw | ConvertFrom-Json } catch {}
    if ($g -and [string]$g.state -eq 'live') { $out += "stage $($h.n) ($($h.role)) still runs in terminal $($h.terminal); 'relay cleanup' ends it." }
  }
  return $out
}
# ---------- T-051 (D-098): a stage that ran out of memory says so ----------
# On 5-6 Dec stages failed or lost their test runs for lack of memory and nothing said so. Signals, per stage:
#  (a) the launcher log (bin/agent-stage.ps1) says the agent exited with an out-of-memory code (not done stages);
#  (b) a Windows System event 2004 (Resource-Exhaustion-Detector) between the stage's start and end;
#  (c) the stage's screen shows an out-of-memory error (not done stages only: a done stage's screen may just talk about it);
#  (d) the Claude transcript records Claude Code's own guard stopping a background command for low memory.
# A stage that ended without its marker and shows any of them: cause 'memory'. A DONE stage keeps its verdict and only
# gets a note (memoryLow, from (b) and (d)): a suite in it may have failed for that.
$script:memoryExitCodes = @(-1073741801, 3221225495, -1073741523, 3221225773)   # 0xC0000017 and 0xC000012D, signed and unsigned
function Get-LauncherExitCode([string]$logPath) {
  try {
    if (-not (Test-Path -LiteralPath $logPath)) { return $null }
    $last = $null
    foreach ($l in [IO.File]::ReadAllLines($logPath)) { $m = [regex]::Match($l, ' exited \(code (-?\d+)\)\s*$'); if ($m.Success) { $last = [int64]$m.Groups[1].Value } }
    return $last
  } catch { return $null }
}
function Get-ScreenMemoryText([string]$screen) {
  $m = [regex]::Match([string]$screen, '(?i)(JavaScript heap out of memory|OutOfMemoryException|out of memory|not enough memory|insufficient system resources|paging file is too small|low memory)')
  if ($m.Success) { return $m.Groups[1].Value }
  return ''
}
# Claude Code's memory guard in a transcript: a queue-operation line (operation enqueue) whose content is a
# <task-notification> with <status>killed</status> and a <summary> that says the command was stopped for low memory.
# By STRUCTURE only: the parsed JSON decides, never the words in a raw line (a task file, a log or an agent's own text
# holds the same words; they are only a cheap filter before parsing). Lines over 200 KB are skipped (5.1 parses them
# slowly; this one is short). Returns one name per stopped command (unique by task-id); no file or an error = none.
function Get-TranscriptMemoryKills([string]$path) {
  $kills = [ordered]@{}; $fs = $null; $sr = $null
  try {
    $fs = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
    while ($null -ne ($line = $sr.ReadLine())) {
      if ($line.Length -gt 200000 -or $line.IndexOf('queue-operation') -lt 0 -or $line.IndexOf('low on memory') -lt 0) { continue }
      $o = $null; try { $o = $line | ConvertFrom-Json } catch { continue }
      if ([string]$o.type -ne 'queue-operation' -or [string]$o.operation -ne 'enqueue') { continue }
      $c = [string]$o.content
      if (-not $c.StartsWith('<task-notification>') -or $c.IndexOf('<status>killed</status>') -lt 0) { continue }
      $sum = [regex]::Match($c, '(?s)<summary>(.*?)</summary>').Groups[1].Value
      if ($sum.IndexOf('low on memory') -lt 0) { continue }
      $id = [regex]::Match($c, '<task-id>(.*?)</task-id>').Groups[1].Value
      if (-not $id) { $id = "n$($kills.Count)" }
      $cmd = [regex]::Match($sum, '^\s*Background command "(.*?)" was stopped').Groups[1].Value
      if (-not $cmd) { $cmd = $sum.Trim() }   # the report's secret check needs the whole summary
      if (-not $kills.Contains($id)) { $kills[$id] = $cmd }
    }
  } catch { return @() } finally { if ($sr) { $sr.Dispose() } elseif ($fs) { $fs.Dispose() } }
  return @($kills.Values)
}
function Get-StageMemorySignals($entry, [string]$terminal, [datetime]$from, [datetime]$to, [bool]$done) {
  $sig = @()
  if (-not $done) {
    $code = Get-LauncherExitCode (Join-Path $script:relayDir "stage-$($entry.n).agent.log")
    if ($null -ne $code -and $code -in $script:memoryExitCodes) { $sig += [pscustomobject]@{ id = 'a'; text = "the agent exited with the out-of-memory code $code" } }
  }
  try {
    $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 2004; StartTime = $from; EndTime = $to } -MaxEvents 1 -ErrorAction SilentlyContinue)
    if ($ev.Count) { $sig += [pscustomobject]@{ id = 'b'; text = "Windows event 2004 at $($ev[0].TimeCreated.ToString('HH:mm'))" } }
  } catch {}
  if (-not $done -and $terminal) {
    try {
      $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
      $hit = Get-ScreenMemoryText ([string](Invoke-Native $hcExe @('read', $terminal, '--lines', '60') 30).Out)
      if ($hit) { $sig += [pscustomobject]@{ id = 'c'; text = "its screen says: $hit" } }
    } catch {}
  }
  if ([string]$entry.agent -eq 'claude' -and [string]$entry.session -and -not [string]$entry.machine) {
    try {
      $tp = Get-ClaudeTranscript ([string]$entry.session)
      if ($tp) {
        $k = @(Get-TranscriptMemoryKills $tp)
        if ($k.Count) {
          $what = $(if ($k.Count -eq 1) { "`"$($k[0])`"" } else { "first: `"$($k[0])`"" })
          $sig += [pscustomobject]@{ id = 'd'; text = "Claude Code stopped $($k.Count) background command$(if ($k.Count -ne 1) { 's' }) for low memory ($what)" }
        }
      }
    } catch {}
  }
  return $sig
}
# Sets cause/causeText (a stage without its marker) or memoryLow (a done stage) on the history entry. Best effort.
function Set-StageMemoryCause($entry, [string]$terminal, [datetime]$from) {
  $done = ([string]$entry.state -eq 'done')
  $sig = @(Get-StageMemorySignals $entry $terminal $from (Get-Date) $done)
  if (-not $sig.Count) { return }
  if ($done) {
    $parts = @($sig | Where-Object { $_.id -in @('b', 'd') } | ForEach-Object { $(if ($_.id -eq 'b') { "Windows reported low memory ($($_.text))" } else { [string]$_.text }) })
    if ($parts.Count) { $entry.memoryLow = $parts -join '; ' }
  } else {
    $entry.cause = 'memory'
    $entry.causeText = "not enough memory ($((@($sig | ForEach-Object { [string]$_.text })) -join '; '))"
  }
}
# T-051 (D-098): the one end step of every run end (STOP, the finish, 'q', the error trap, the final cleanup, the
# overnight cutoff, a lane's end). It runs once: finished stage tabs close (what was closed and kept is printed, a kept
# tab with its reason), and a stage still running is listed, for the screen and the run report. Best effort and quick:
# it never changes how the run ends. A run that will be resumed (Ctrl+C, a closing console: keepResume) is not ended.
$script:runTabsClosed = $false
$script:stillWorking = @()
function Complete-RunEnd {
  if ($script:runTabsClosed) { return }
  $script:runTabsClosed = $true
  try { Close-RunTabs } catch { Write-Host "  (couldn't close the finished stage tabs: $($_.Exception.Message))" -ForegroundColor DarkGray }
  try {
    $script:stillWorking = @(Get-StillWorking)
    foreach ($w in @($script:stillWorking)) { Write-Host "  $w" -ForegroundColor Yellow }
  } catch {}
  # T-052 (D-099): this run's stage temp folders (a stage still running keeps its own; a folder that can't go is named once).
  try {
    if ($script:runId) {
      $running = @(@($script:history) | Where-Object { $_ -and [string]$_.state -eq 'running' } | ForEach-Object { "$($script:runId)-$($_.n)" })
      [void](Invoke-StageTempSweep 'of this run' $false $running "$($script:runId)-" 15)
    }
  } catch {}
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
        # An agent runs in it: not a relay shell. ('ai-relay' is what the old relay itself reported, T-040.)
        if ($i.status -and [string]$i.status.app -and [string]$i.status.app -ne 'ai-relay') { $ok = $false; break }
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
  if ($LaneOf) { return }   # T-047: a lane never closes the tabs of the run it belongs to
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
  # T-041: stage terminals are found by their label, whatever their tab is called now; tabs of older runs (no labels)
  # by their name, as before. A terminal labelled for another project is left alone.
  $labelled = Get-ProjectTerminals
  $label = Project-Label
  foreach ($s in @($ls.spaces)) {
    foreach ($t in @($s.tabs)) {
      $terms = @($t.terminals | ForEach-Object { [string]$_.terminal } | Where-Object { $_ })
      # A tab not named like a relay's counts only when every terminal in it is a labelled stage terminal.
      $isRelay = ([string]$t.name -match '^\d+ [a-z][a-z0-9-]* - [a-z]+' -or [string]$t.name -eq 'AI Relay' -or
                  ($terms.Count -and -not @($terms | Where-Object { -not $labelled[$_] }).Count))
      if (-not $isRelay) { continue }
      $info = foreach ($x in $terms) { try { (Invoke-Native $hcExe @('get', $x, '--json') 30).Out | ConvertFrom-Json } catch {} }
      $mine = @($info | Where-Object { $_ -and ((& $norm $_.cwd) -eq $proj -or (& $norm $_.cwd).StartsWith($proj + '\')) -and
                                      (-not $_.labels.'relay.project' -or [string]$_.labels.'relay.project' -eq $label) })
      if (-not $mine.Count) { continue }
      # A stage still working with no relay running is orphaned (a zombie writer): end it before closing the tab.
      foreach ($x in $mine) {
        if ([string]$x.status.state -eq 'working') {
          $root = [int]$x.pid
          # D-064: a process older than the terminal is not its child, whatever parent id it names.
          $born = $null
          if ($x.created_ms) { $born = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$x.created_ms).LocalDateTime.AddSeconds(-5) }
          if ($root) { Get-CimInstance Win32_Process -Filter "ParentProcessId=$root" -ErrorAction SilentlyContinue | Where-Object { -not $born -or -not $_.CreationDate -or $_.CreationDate -ge $born } | ForEach-Object { [void](Invoke-Native 'taskkill.exe' @('/pid', "$($_.ProcessId)", '/t', '/f') 30) } }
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
  $orph += @(Select-OrphanLaunchers $all $Folder)
  foreach ($p in $orph) { [void](Invoke-Native 'taskkill.exe' @('/pid', "$($p.ProcessId)", '/t', '/f') 30); $killed += "$($p.Name) $($p.ProcessId) (orphan)" }
  Write-Host "Cleanup for $(Split-Path $Folder -Leaf):" -ForegroundColor Cyan
  Write-Host "  closed $($done.Count) relay tab(s)$(if ($done.Count) { ': ' + ($done -join '; ') })"
  if ($killed.Count) { Write-Host "  ended: $($killed -join '; ')" -ForegroundColor Yellow }
  if ($kept.Count) { Write-Host "  kept: $($kept -join '; ')" }
  # T-052 (D-099): this project's stage temp folders whose processes are gone (no relay is live here: checked at the top).
  $tmpRes = $null
  try { $tmpRes = Invoke-StageTempSweep 'by cleanup' $false @() '' 10 } catch {}
  $tmpAny = [bool]($tmpRes -and (@($tmpRes.removed).Count -or @($tmpRes.kept).Count))
  if (-not $done.Count -and -not $killed.Count -and -not $tmpAny) { Write-Host '  nothing to clean.' }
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
  if ($w.tPending) { $w.changed = Get-Date; return 'ok' }   # T-064: a temporary-error retry is under way: not a stall
  if (-not $Overnight -and $tail -match '(?i)do you want to|allow (once|always|this)|approve this|\(y/n\)|\[y/n\]|yes, and don.t ask|permission to') {
    $w.changed = Get-Date
    if (-not $w.asked) { $w.asked = $true; Notify-User "$(Split-Path $Folder -Leaf): stage $i waits for you" "The $($st.Role) ($kind) asks a question in its tab." 'info' $terminal -Kind 'needs-you' -Key "stage-$i|question" }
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

# A notification for the user (D-030): appended to usage/notify.jsonl; the Herdr panel shows it (click = the stage's
# tab), whichever project you are looking at. T-012: $kind 'needs-you' (you must act: a toast each) or 'info' (the panel
# collects these into a digest; level 'error' toasts at once whatever the kind). $key says what a needs-you is about
# ('stage-3|menu'); the line gets '<project>|<key>', and the same key with the same body is written once per run.
function Notify-User([string]$title, [string]$body, [string]$level = 'warning', [string]$terminal = '', [string]$kind = 'info', [string]$key = '') {
  try {
    if ($kind -ne 'needs-you') { $kind = 'info' }
    $project = Split-Path $Folder -Leaf
    $full = ''; $once = ''
    if ($kind -eq 'needs-you') {
      $full = "$project|$(if ($key) { $key } else { $title })"
      $once = "$full`n$body"
      if ($null -eq $script:notified) { $script:notified = New-Object 'System.Collections.Generic.HashSet[string]' }
      if ($script:notified.Contains($once)) { return }
    }
    $n = [ordered]@{ id = [guid]::NewGuid().ToString('N').Substring(0, 12); at = (Get-Date).ToString('o'); project = $project
                     title = $title; body = $body; level = $level; terminal = $terminal; kind = $kind }
    if ($full) { $n.key = $full }
    $p = Join-Path $script:usageDir 'notify.jsonl'
    [IO.File]::AppendAllText($p, (($n | ConvertTo-Json -Compress) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    if ($once) { [void]$script:notified.Add($once) }   # only once it is written
    # Keep the file small: the last 200 lines.
    $all = [IO.File]::ReadAllLines($p)
    if ($all.Count -gt 400) { [IO.File]::WriteAllLines($p, [string[]]($all | Select-Object -Last 200)) }
  } catch {}
}
# ---------- the AI Relay tab's state in Herdr, and every wait for you (T-040, D-068) ----------
# Herdr (and its phone app) shows a state only for a program that reports it itself: ESC ] 7501 ; app=<name>:state=<s>
# BEL. Fields are colon-separated key=value; values must not hold ':' or ';' (as in bin/opencode-stage.ps1).
function Format-RelayReport([string]$state) {
  return "$([char]27)]7501;app=ai-relay:state=$($state -replace '[:;\x00-\x1f]', '')$([char]7)"
}
# Printed only inside a Herdr terminal, and only when the state changes.
function Send-RelayState([string]$state) {
  if (-not $env:HC_TERMINAL_ID -or $state -eq $script:relayState) { return }
  try { [Console]::Out.Write((Format-RelayReport $state)); [Console]::Out.Flush(); $script:relayState = $state } catch {}
}
# Around every question or hold that only you can end: the tab shows 'blocked' and you get one needs-you notice (the
# same key and body is written once per run, D-079). $title gets the project's name in front; $terminal is where you
# answer (default: this tab). -Told: you were already told what this wait is about, so only the state changes.
function Enter-UserWait([string]$key, [string]$title, [string]$body, [string]$terminal = '', [switch]$Told) {
  $script:userWait = $true
  Send-RelayState 'blocked'
  if ($Told) { return }
  if (-not $terminal) { $terminal = [string]$env:HC_TERMINAL_ID }
  Notify-User "$(Split-Path $Folder -Leaf): $title" $body 'warning' $terminal -Kind 'needs-you' -Key $key
}
function Exit-UserWait {
  if (-not $script:userWait) { return }
  $script:userWait = $false
  Send-RelayState 'working'
}
# From Write-Status: stages run = working, the run ended = done. A wait for you stays 'blocked' until Exit-UserWait;
# quota waits and your own Pause keep the last state.
function Sync-RelayState([string]$state) {
  if ($Explain -or $Cleanup -or $CarryOn) { return }
  if ($state -in @('finished', 'stopped')) { $script:userWait = $false; Send-RelayState 'done' }
  elseif ($state -eq 'running' -and -not $script:userWait) { Send-RelayState 'working' }
}
# From the trap (D-016): one notice that names why the relay stopped, as the panel's "Stopped by an error" does.
function Send-FatalNotice([string]$reason) {
  if ($Explain -or $Cleanup -or $CarryOn -or -not $relayDir) { return }
  $script:userWait = $false
  Send-RelayState 'done'
  $r = ([string]$reason -replace '\s+', ' ').Trim()
  if ($r.Length -gt 300) { $r = $r.Substring(0, 300) + '...' }
  Notify-User "$(Split-Path $Folder -Leaf): relay stopped by an error" $r 'error' ([string]$env:HC_TERMINAL_ID) -Kind 'needs-you' -Key "relay|error"
}
# ---------- a task that waits for you (T-027, D-062: its title says 'status: blocked') ----------
# Records it for status.json, the summary and the morning report, and tells you once per task and run. Returns why.
# $role: the stage that set it; '' = it already said so when its turn came.
function Set-NeedsYou([string]$id, [string]$text, [string]$role) {
  $why = $text
  if (-not $why) { $why = "blocked $(if ($role) { "by $role" } else { 'before it started' }); no Blocked: line" }
  if (-not $script:needsYou) { $script:needsYou = [ordered]@{} }
  $script:needsYou[$id] = [ordered]@{ task = $id; why = $why; role = $role }
  Write-Host "`n  $id needs you: $why" -ForegroundColor Magenta
  if (-not $script:needsYouTold) { $script:needsYouTold = @{} }
  if (-not $script:needsYouTold[$id]) {
    $script:needsYouTold[$id] = $true
    Notify-User "$(Split-Path $Folder -Leaf): $id needs you" $why 'warning' ([string]$env:HC_TERMINAL_ID) -Kind 'needs-you' -Key "$id|blocked"
  }
  return $why
}
# ---------- T-044: stage terminals come back after a reboot or core restart ----------
function Stage-ResumeOn { return ([string](Default-Of 'stageResume' $true)).Trim().ToLower() -notin @('false', 'off', 'no', '0') }
# The agent's real .exe, or '' (an npm .cmd shim would run through cmd.exe, which mangles the task's characters).
function Resolve-AgentExe([string]$name) {
  if ($name -match '\.exe$' -and (Test-Path -LiteralPath $name)) { return $name }
  foreach ($c in @(Get-Command $name -All -CommandType Application -ErrorAction SilentlyContinue)) {
    if ([string]$c.Source -match '\.exe$') { return [string]$c.Source }
  }
  return ''
}
# Writes .ai/relay/stage-N.agent.json and returns the tab's argv (bin/agent-stage.ps1), or $null = start the agent
# directly, as before. $argv = the agent and its flags; the task goes into the JSON as the last start argument.
function New-StageLauncher([string]$agent, $argv, [string]$session, [string]$msg, [int]$stage) {
  $wrapper = [string]$script:agentStage
  if ($stage -le 0 -or -not $wrapper -or -not $script:relayDir -or -not (Test-Path -LiteralPath $wrapper) -or -not (Stage-ResumeOn)) { return $null }
  $exe = Resolve-AgentExe ([string]$argv[0])
  if (-not $exe) { Write-Host "  (no $agent .exe found: this stage starts directly and would not come back after a restart.)" -ForegroundColor DarkGray; return $null }
  $flags = @($argv | Select-Object -Skip 1)
  $startArgs = @($flags) + @($msg)
  # Windows' command line limit: never cut a task, start that stage the old way instead.
  if ((($startArgs | ForEach-Object { Quote-Arg ([string]$_) }) -join ' ').Length + $exe.Length -gt 30000) {
    Write-Host '  (the task is too long for a command line: this stage starts directly and would not come back after a restart.)' -ForegroundColor DarkGray
    return $null
  }
  $resumeArgs = @()
  if ($agent -eq 'claude') { $resumeArgs = @($flags | ForEach-Object { if ($_ -ceq '--session-id') { '--resume' } else { $_ } }) }
  $codexHome = $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' })
  $cfgPath = Join-Path $script:relayDir "stage-$stage.agent.json"
  # T-052 (D-099): a Claude stage gets its own temp folder: its scratchpad and test output go there, and the relay removes it
  # when the stage is over. A resume reads this same config, so it comes back on the same folder. Codex is left alone.
  $tempDir = ''
  if ($agent -eq 'claude' -and $script:runId -and (Get-Command New-StageTempFolder -ErrorAction SilentlyContinue) -and (Stage-TempOn)) {
    try { $tempDir = New-StageTempFolder (Get-StageTempRoot) ([string]$script:runId) $stage (Get-StageProject) ([string]$Folder) $agent }
    catch { $tempDir = ''; Write-Host "  (no temp folder of its own for this stage: $($_.Exception.Message))" -ForegroundColor DarkGray }
  }
  $cfg = [ordered]@{
    stage = $stage; agent = $agent; launch = [guid]::NewGuid().ToString('N').Substring(0, 12); exe = $exe
    startArgs = $startArgs; resumeArgs = $resumeArgs; sessionId = $session
    done = (Join-Path $script:relayDir "stage-$stage.done"); task = (Join-Path $script:relayDir "stage-$stage.task.txt")
    continueText = ("You were restarted (reboot or Herdr core restart). Continue your task in .ai/relay/stage-$stage.task.txt from where you were: " +
                    "check git status and your notes first; finish with .ai/relay/stage-$stage.done as the task says.")
    resumes = (Join-Path $script:relayDir "stage-$stage.resumes.log"); log = (Join-Path $script:relayDir "stage-$stage.agent.log")
    sessionsDir = $(if ($agent -eq 'codex') { Join-Path $codexHome 'sessions' } else { '' })
  }
  if ($tempDir) { $cfg.env = [ordered]@{ CLAUDE_CODE_TMPDIR = $tempDir }; $cfg.tempDir = $tempDir }
  [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
  return @('powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wrapper, '-Config', $cfgPath)
}
# What the relay says under a new stage tab about its task. Herdr puts a task into the agent's start command (checked
# for Claude and Codex, herdr-app 0.1.20: 'hc get' has no first_message), so a first-run question doesn't swallow it.
# Should Herdr send it as a first message after all and report that it did not, that is said ($getJson: 'hc get --json').
function Get-TaskHint([int]$i, [string]$getJson) {
  $file = ".ai\relay\stage-$i.task.txt"
  $fm = $null; try { $fm = ($getJson | ConvertFrom-Json).first_message } catch {}
  if ($fm -and $fm.sent -eq $false) {
    return "Herdr has not sent the task$(if ($fm.reason) { " ($($fm.reason))" }): if it doesn't appear in the tab, answer what the agent asks there, then give it $file"
  }
  return "task in $file (it is in the agent's start command; if the agent did not start, give it that file by hand)"
}
# Was the stage's terminal restarted (herdr-core brought it back after a loss)? Pure, so T-045 can use it too: $oldPid =
# the terminal's first process when it was last seen, $getJson = 'hc get --json' now, and the lines of the stage's
# resumes.log then and now. A different first process of a live terminal = restarted; the log grew = its agent resumed.
function Test-StageRestart([int]$oldPid, [string]$getJson, [int]$resumesBefore, [int]$resumesNow) {
  $g = $null; try { $g = $getJson | ConvertFrom-Json } catch {}
  $now = $(if ($g -and $g.pid) { [int]$g.pid } else { 0 })
  $live = [bool]($g -and [string]$g.state -eq 'live' -and $now -gt 0)
  $restarted = $live -and $oldPid -gt 0 -and $now -ne $oldPid
  return @{ restarted = $restarted; pid = $(if ($live) { $now } else { $oldPid }); resumed = ($restarted -and $resumesNow -gt $resumesBefore) }
}
function Get-TerminalJson([string]$terminal) {
  try { return [string](Invoke-Native (Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")) @('get', $terminal, '--json') 30).Out } catch { return '' }
}
# Remember what a stage's terminal runs, to notice a restart. $getJson '' = ask now.
function Start-RestartWatch([string]$terminal, [int]$i, [string]$getJson = '') {
  if (-not $getJson) { $getJson = Get-TerminalJson $terminal }
  $t = Test-StageRestart 0 $getJson 0 0
  $script:restartWatch = @{ terminal = $terminal; pid = [int]$t.pid; resumes = (Count-Lines (Join-Path $relayDir "stage-$i.resumes.log")); pending = $false }
}
# Once a minute, with the 'hc get' the quota check just made. Records and tells each restart once, and starts the
# stall/quota watch again so a restart is read as neither. Types nothing into the terminal. A restart seen before the
# agent is back is judged at the next look.
function Update-StageRestart([string]$terminal, $entry, $st, [int]$i, [string]$getJson) {
  if (-not $getJson -or -not $terminal) { return }
  $w = $script:restartWatch
  if (-not $w -or $w.terminal -ne $terminal -or -not $w.pid) { Start-RestartWatch $terminal $i $getJson; return }
  $count = Count-Lines (Join-Path $relayDir "stage-$i.resumes.log")
  $t = Test-StageRestart $w.pid $getJson $w.resumes $count
  if ($t.restarted) {
    $w.pid = $t.pid
    if ($script:watch.limit) { Close-QuotaWait }
    $seen = $script:watch.seen; Reset-Watch; if ($seen) { $script:watch.seen = $seen }; $script:watch.qchecked = Get-Date
    if (-not $t.resumed) { $w.pending = $true; return }
  } elseif (-not $w.pending) { return }
  $w.pending = $false
  $resumed = $count -gt $w.resumes
  $w.resumes = $count
  $what = $(if ($resumed) { 'resumed on its session' } else { 'came back as a shell; its agent did not resume' })
  $entry.switches += "$(Get-Date -Format HH:mm) the stage's terminal was restarted: $what"
  Write-Host "  stage $i was restarted (reboot or Herdr core restart): $what." -ForegroundColor Magenta
  $body = "The $($st.Role) stage's terminal was restarted (reboot or Herdr core restart): $what.$(if (-not $resumed) { ' Look at its tab.' })"
  Notify-User "$(Split-Path $Folder -Leaf): stage $i was restarted; $what" $body $(if ($resumed) { 'info' } else { 'warning' }) $terminal -Kind 'info'
}

# ---------- T-041 (D-068, D-084): stage terminals carry labels, and hc says what changes ----------
# A label value: no spaces or other odd characters ('-' when nothing is left).
function ConvertTo-LabelValue([string]$v) {
  $s = ($v -replace '[^\p{L}\p{M}\p{N}._\-]+', '-').Trim('-')
  if ($s.Length -gt 60) { $s = $s.Substring(0, 60) }
  if ($s) { return $s }
  return '-'
}
# (A lane's terminals carry the RUN's project label, plus relay.lane=<k>: its worktree's own name is never used, T-047.)
function Project-Label { return (ConvertTo-LabelValue (Split-Path $(if ($LaneOf) { $LaneOf } else { $Folder }) -Leaf)) }
# Remembers a new stage terminal (when it was created) and labels it. Only a terminal 'hc get' shows running in this
# project is labelled; without labels everything works the old way. $getJson '' = ask now.
function Register-StageTerminal([string]$terminal, [int]$i, [string]$role, [string]$task, [string]$getJson = '') {
  if (-not $terminal) { return }
  if (-not $script:stageTerms) { $script:stageTerms = @{} }
  $script:stageTerms.Remove($terminal)
  try {
    if (-not $getJson) { $getJson = Get-TerminalJson $terminal }
    $g = $null; try { $g = $getJson | ConvertFrom-Json } catch {}
    if (-not $g -or -not $g.cwd) { return }
    $norm = { param($p) ([string]$p).Replace('/', '\').TrimEnd('\').ToLower() }
    if ((& $norm $g.cwd) -ne (& $norm $Folder)) { return }
    $known = @{ stage = $i; born = $(if ($g.created_ms) { [int64]$g.created_ms } else { [int64]0 }); labelled = $false }
    $script:stageTerms[$terminal] = $known
    $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
    $labels = @("relay.project=$(Project-Label)", "relay.stage=$i", "relay.role=$(ConvertTo-LabelValue $role)", "relay.task=$(ConvertTo-LabelValue $task)")
    if ($LaneOf) { $labels += "relay.lane=$Lane" }   # T-047: the run relay finds and closes a lane's tabs by it
    $r = Invoke-Native $hcExe (@('label', $terminal) + $labels) 30
    if ($r.Code -eq 0) { $known.labelled = $true }
    else { Write-Host "  (couldn't label terminal ${terminal}: $("$($r.Err)$($r.Out)".Trim()))" -ForegroundColor DarkGray }
  } catch { Write-Host "  (couldn't label terminal ${terminal}: $($_.Exception.Message))" -ForegroundColor DarkGray }
}
# Before the relay interrupts, kills or closes a stage's terminal: is it still that terminal (D-064: same id and same
# creation time), with no other project's or stage's labels? '' = yes, or nothing says otherwise (no answer from hc, an
# unlabelled terminal of an older run); else why not. $getJson = 'hc get --json' now.
function Get-TerminalRefusal([string]$terminal, [string]$getJson) {
  $g = $null; try { $g = $getJson | ConvertFrom-Json } catch {}
  if (-not $g) { return '' }
  $known = $(if ($script:stageTerms) { $script:stageTerms[$terminal] })
  if ($known -and $known.born -and $g.created_ms -and [int64]$g.created_ms -ne $known.born) { return "is another terminal now (not the one created for the stage)" }
  $l = $g.labels
  if (-not $l) { return '' }
  if ($l.'relay.project' -and [string]$l.'relay.project' -ne (Project-Label)) { return "is labelled for project $($l.'relay.project')" }
  if ($known -and $l.'relay.stage' -and [string]$l.'relay.stage' -ne [string]$known.stage) { return "is labelled for stage $($l.'relay.stage'), not $($known.stage)" }
  return ''
}
# The terminals labelled for this project, as a set of ids. Empty when hc can't say: then the old way finds them.
function Get-ProjectTerminals {
  $set = @{}
  try {
    $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
    $r = Invoke-Native $hcExe @('ls', '--all', '--label', "relay.project=$(Project-Label)", '--json') 30
    if ($r.Code -eq 0) { foreach ($t in @(($r.Out | ConvertFrom-Json).terminals)) { if ($t.address) { $set[[string]$t.address] = $true } } }
  } catch {}
  return $set
}
# 'hc events' as a running process whose lines are read without blocking. @{ proc; reader } or $null.
function Open-EventReader([string]$label) {
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  if (-not $hcExe) { return $null }
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $hcExe
  $psi.Arguments = (@('events', '--label', $label) | ForEach-Object { Quote-Arg $_ }) -join ' '
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
  $p = [Diagnostics.Process]::Start($psi)
  [void]$p.StandardError.ReadToEndAsync()
  return @{ proc = $p; reader = $p.StandardOutput }
}
# The stage's stream: the one running, else a new one (after a failure or an ended stream, not within 30 s).
function Start-StageEvents {
  if ($script:stageEvents) { return $script:stageEvents }
  if ($script:eventsRetryAt -and (Get-Date) -lt $script:eventsRetryAt) { return $null }
  $o = $null
  try { $o = Open-EventReader "relay.project=$(Project-Label)" } catch {}
  if (-not $o) { $script:eventsRetryAt = (Get-Date).AddSeconds(30); return $null }
  $script:eventsRetryAt = $null
  $script:stageEvents = @{ proc = $o.proc; reader = $o.reader; pending = $null; state = @{}; woke = [datetime]::MinValue }
  return $script:stageEvents
}
function Stop-StageEvents {
  $s = $script:stageEvents; $script:stageEvents = $null
  if (-not $s) { return }
  try { if ($s.proc -and -not $s.proc.HasExited) { $s.proc.Kill(); [void]$s.proc.WaitForExit(2000) } } catch {}
  try { $s.reader.Dispose() } catch {}
}
# Does this line of 'hc events' say something happened to $terminal? A finished turn, an exit, a loss or restart, or a
# new status. Heartbeats, the first snapshot, labels and repeats of the same status don't. $state: id -> last status.
function Test-StageEvent([string]$line, [string]$terminal, $state) {
  $o = $null; try { $o = $line | ConvertFrom-Json } catch {}
  if (-not $o) { return $false }
  if ($o.PSObject.Properties['terminals']) {
    foreach ($t in @($o.terminals)) { if ($t -and [string]$t.address -eq $terminal) { $state[$terminal] = [string]$t.status.state } }
    return $false
  }
  if ([string]$o.method -ne 'event' -or [string]$o.params.terminal -ne $terminal) { return $false }
  $type = [string]$o.params.type
  if ($type -in @('turn', 'finished', 'removed', 'lost', 'restarted')) { return $true }
  if ($type -ne 'status') { return $false }
  $now = [string]$o.params.data.status.state
  if ($state.ContainsKey($terminal) -and $state[$terminal] -eq $now) { return $false }
  $state[$terminal] = $now
  return $true
}
# The stage loop's pause: up to $seconds, shorter when hc reports a change to the stage's terminal ('event'). A terminal
# without labels, no stream, or a stream that ends (core restart) = a plain sleep ('poll'), as before; the stream is
# opened again later. The .done marker still says when a stage is finished, and every other check stays in the loop.
function Wait-StageEvent([string]$terminal, [int]$seconds) {
  $known = $(if ($script:stageTerms) { $script:stageTerms[$terminal] })
  $s = $null
  if ($known -and $known.labelled) { $s = Start-StageEvents }
  if (-not $s) { Start-Sleep -Seconds $seconds; return 'poll' }
  # A terminal that reports without end must not spin the loop.
  if (((Get-Date) - $s.woke).TotalMilliseconds -lt 1000) { Start-Sleep -Milliseconds 1000 }
  $deadline = (Get-Date).AddSeconds($seconds)
  $hit = $false
  while ($true) {
    $left = [int][math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds)
    if (-not $hit -and $left -le 0) { return 'timeout' }
    $line = $null
    try {
      if (-not $s.pending) { $s.pending = $s.reader.ReadLineAsync() }
      # After a hit only what is already there is taken too (up to 50 ms a line), so one change wakes the loop once.
      if (-not $s.pending.Wait($(if ($hit) { 50 } else { [math]::Min($left, 500) }))) {
        if ($hit) { break }
        continue
      }
      $line = $s.pending.Result
    } catch { $line = $null }
    $s.pending = $null
    if ($null -eq $line) {
      Stop-StageEvents
      $script:eventsRetryAt = (Get-Date).AddSeconds(30)
      if ($hit) { return 'event' }
      $rest = [int][math]::Ceiling([math]::Max(0, ($deadline - (Get-Date)).TotalSeconds))
      if ($rest -gt 0) { Start-Sleep -Seconds $rest }
      return 'poll'
    }
    if (Test-StageEvent $line $terminal $s.state) { $hit = $true }
    if ($hit -and (Get-Date) -ge $deadline) { break }
  }
  $s.woke = Get-Date
  return 'event'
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
  # T-044 (D-082): Claude and Codex stages start through bin/agent-stage.ps1, so their terminal comes back on the same
  # conversation after a reboot or a core restart. Off (stageResume: false), or when it can't be used, exactly as before.
  if ($script:agentStage -and $agent -in @('claude', 'codex')) {
    $wl = New-StageLauncher $agent $argv $session $msg $stage
    if ($wl) {
      return @{ argv = $wl; taskArgs = @(); session = $session; launcher = $true
                model = $(if ($modelArgs.Count) { [string]$modelArgs[-1] } else { 'default' })
                effort = $(if ($lvl -and $lvl -ne 'default') { $lvl } else { 'default' }) }
    }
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
# ---------- T-064 (D-106): an agent stopped on a temporary error is told to continue ----------
# Is the agent stopped on an error that a 'continue' can fix (server overloaded, 5xx, network, timeout, a broken
# stream; 429 for Claude and Codex)? A pure decision with Test-QuotaSignal's inputs; $seen holds the error lines the
# relay acted on under 'T:<line>'. Never while it works or still retries by itself, asks something, or its program
# ended; a usage-limit or credit message is a limit, not this. Only the last 25 non-empty lines count, and an error line
# must start the way that agent prints one (code or test output that talks about errors doesn't).
function Test-TransientSignal([string]$tail, [string]$hcState, [string]$hcMsg, [string]$kind, [bool]$screenChanged, $seen, [string[]]$lines = @()) {
  $state = $hcState   # derived as in Test-QuotaSignal
  if ($kind -eq 'opencode' -and $screenChanged) { $state = 'working' }
  if ($kind -eq 'antigravity') { if ($screenChanged) { $state = 'working' } elseif ($state -eq 'working') { $state = 'unchanged' } }
  # 520-524: Cloudflare in front of an API. Claude Code also says "Unable to connect to API (ConnectionRefused)" and
  # "The socket connection was closed unexpectedly" (fix round 1, R2).
  $gen = '\b(500|502|503|504|52[0-4]|529)\b|overloaded|internal server error|bad gateway|service unavailable|gateway time-?out|timed? ?out|' +
         'connection (was )?(error|reset|closed|refused|lost|failed)|unable to connect|socket (connection )?(was )?closed|FailedToOpenSocket|ConnectionRefused|' +
         'network error|ECONNRESET|ECONNREFUSED|ETIMEDOUT|ENOTFOUND|EAI_AGAIN|fetch failed|socket hang up|' +
         'stream (error|disconnected|interrupted|closed)|mid-(response|stream)|response stalled|can.t reach the API|error sending request|' +
         'experiencing high (demand|traffic)|provider returned error|upstream (error|provider)'
  if ($kind -in @('claude', 'codex')) { $gen += '|\b429\b|too many requests|rate_limit_error|rate limited' }
  $lead = '^[^A-Za-z0-9"''`]*'   # bullets, box borders and marks before the text
  $err = switch ($kind) {
    'codex'       { "$lead(stream (disconnected|error|closed)\b|exceeded retry limit, last status:\s*(429|5\d\d)|unexpected status (429|5\d\d)|we.re currently experiencing high demand)|^\W*\u25A0.*($gen)" }
    'opencode'    { "$lead((AI_)?(API|APICall)?Error\b.*($gen)|provider returned error|upstream error|(internal server error|bad gateway|service unavailable|gateway time-?out)\b)" }
    'antigravity' { "$lead(Error\b.*($gen)|.{0,40}(experiencing high traffic|model is (currently )?overloaded))" }
    default       { "${lead}API Error\b.*($gen|terminated)" }
  }
  # Errors that a 'continue' can't fix, the agent's own retries, and a running turn.
  $never = '(?i)prompt is too long|please run /login|OAuth (access )?token (has )?expired|authentication_error|invalid_request_error|' +
           '(API Error|status)\W{0,6}(400|401|403|404|413)\b|\b(401 Unauthorized|403 Forbidden|400 Bad Request)\b'
  $retry = '(?i)retrying in \d|retrying\W{0,4}\d+\s*/\s*\d+|attempt \d+\s*/\s*\d+|reconnecting\W{0,6}\d+\s*/\s*\d+'
  $ls = @(@($lines) | ForEach-Object { ([string]$_ -replace '\s+', ' ').Trim() } | Where-Object { $_ })
  if (-not $ls.Count -and $tail) { $ls = @($tail) }
  if ($ls.Count -gt 25) { $ls = @($ls[($ls.Count - 25)..($ls.Count - 1)]) }
  $lc = @{}; $errAt = -1; $neverAt = -1; $retryAt = -1; $runAt = -1; $text = ''
  for ($k = 0; $k -lt $ls.Count; $k++) {
    $l = $ls[$k]
    if ($l -match $retry) { $retryAt = $k; continue }
    if ($l -match '(?i)esc to interrupt') { $runAt = $k; continue }
    if ($l -match $never) { $neverAt = $k; continue }
    if ($l -match "(?i)$err" -and -not (Test-QuotaSignal $l 'idle' '' $kind $false @{} $false).isLimit) { $lc[$l] = 1 + [int]$lc[$l]; $errAt = $k; $text = $l }
  }
  # Only the bottom of the screen says what happens now; a retry note further up is history.
  $bottom = $ls.Count - 12
  $selfRetry = $retryAt -ge 0 -and $retryAt -gt $errAt -and $retryAt -ge $bottom
  $running = $runAt -ge 0 -and $runAt -gt $errAt -and $runAt -ge $bottom
  # Fix round 1 (R1, R3): is the newest error the agent's LATEST output (atBottom)? Below it may stand only the error's
  # own wrapped lines (8 at most), prompt lines (the input box; your or the relay's message), turn summaries ("Worked
  # for 1s"), lines without a letter or digit (borders) and the status lines under the input box. A line that starts
  # with an agent's output mark (Claude U+25CF U+23FA U+23BF, Codex U+2022 U+2514 U+251C), an error a continue can't
  # fix or the agent's own retry note means it got past the error: an error it got past is never answered.
  $atBottom = $false
  if ($errAt -ge 0) {
    $prompt = '^[>\u203A\u276F](\s|$)'
    $outMark = '^[\u25CF\u23FA\u23BF\u2022\u2514\u251C]'
    $summary = '(?i)^\W*\p{L}+ for \d+(\.\d+)?\s*[hms]\b[\dhms .]*\W*$'
    $promptAt = -1   # the input box: within the last 5 lines
    for ($k = $ls.Count - 1; $k -gt $errAt -and $k -ge $ls.Count - 5; $k--) { if ($ls[$k] -match $prompt) { $promptAt = $k; break } }
    $atBottom = $true; $more = 0
    for ($k = $errAt + 1; $k -lt $ls.Count; $k++) {
      $l = $ls[$k]
      if ($l -match $outMark -or $l -match $retry -or $l -match '(?i)esc to interrupt' -or $l -match $never) { $atBottom = $false; break }
      if (($promptAt -ge 0 -and $k -gt $promptAt) -or $l -match '^[^\p{L}\p{N}]*$' -or $l -match $prompt -or $l -match $summary) { continue }
      if (++$more -gt 8) { $atBottom = $false; break }
    }
  }
  $working = $state -eq 'working' -or $selfRetry -or $running -or ($state -eq '' -and $screenChanged)
  $asks = $state -eq 'blocked' -or [bool](Test-ScreenMenu ($ls -join "`n"))
  $ended = $ls.Count -gt 0 -and $ls[-1] -match '^PS [A-Za-z]:\\.*>$'   # back at the shell: stage resume's business (D-082)
  $msgHit = $hcState -eq 'error' -and $hcMsg -match "(?i)$gen" -and $hcMsg -notmatch $never -and $hcMsg -notmatch $retry -and
            -not (Test-QuotaSignal '' 'error' $hcMsg $kind $false @{} $false).errorNow
  $is = -not $working -and -not $asks -and -not $ended -and (($errAt -ge 0 -and $errAt -gt $neverAt -and $atBottom) -or $msgHit)
  # A line is fresh only while it is the latest output (R3) and seen more often than when the relay last acted on it.
  $fresh = $is -and $atBottom -and @($lc.Keys | Where-Object { $lc[$_] -gt [int]$seen["T:$_"] }).Count -gt 0
  if (-not $text) { $text = $hcMsg }
  $reason = $(if (-not $is) { '' }
              elseif ($text -match '\b(429|500|502|503|504|52[0-4]|529)\b') { "API $($Matches[1])$(if ($text -match '(?i)overloaded') { ' overloaded' })" }
              elseif ($text -match '(?i)overloaded|experiencing high') { 'API overloaded' }
              elseif ($text -match '(?i)timed? ?out|ETIMEDOUT') { 'request timed out' }
              elseif ($text -match '(?i)stream|mid-response|response stalled') { 'response stream interrupted' }
              elseif ($text -match '(?i)connection|network|ECONN|ENOTFOUND|EAI_AGAIN|fetch failed|socket|reach the API|sending request') { 'connection error' }
              else { 'temporary API error' })
  return @{ isTransient = $is; fresh = $fresh; lineCounts = $lc; state = $state; errorNow = [bool]($is -and $msgHit); working = $working
            selfRetry = $selfRetry; reason = $reason; atBottom = [bool]($is -and $atBottom)
            # The lines read, down to the newest error: what the agent printed, not the status line or the input box.
            window = $(if ($errAt -ge 0) { @($ls[0..$errAt]) -join "`n" } else { '' }) }
}
# relay-defaults.json "transientRetry": { enabled, delaysMin, maxTries, resetAfterMin, text }. A bad value = the default.
function Get-TransientRetry {
  $c = @{ enabled = $true; delaysMin = @(1.0, 2.0, 5.0, 10.0, 15.0); maxTries = 5; resetAfterMin = 10.0; text = 'continue' }
  $o = Default-Of 'transientRetry' $null
  if ($o -is [bool]) { $c.enabled = $o; return $c }
  if (-not $o) { return $c }
  if ($null -ne $o.enabled) { $c.enabled = ([string]$o.enabled).Trim().ToLower() -notin @('false', 'off', 'no', '0') }
  $d = @(@($o.delaysMin) | Where-Object { "$_" -match '^\s*\d+(\.\d+)?\s*$' } | ForEach-Object { [double]$_ } | Where-Object { $_ -gt 0 })
  if ($d.Count) { $c.delaysMin = $d }
  if ("$($o.maxTries)" -match '^\s*\d+\s*$') { $c.maxTries = [int]"$($o.maxTries)" }
  if ("$($o.resetAfterMin)" -match '^\s*\d+(\.\d+)?\s*$' -and [double]"$($o.resetAfterMin)" -gt 0) { $c.resetAfterMin = [double]"$($o.resetAfterMin)" }
  if (([string]$o.text).Trim()) { $c.text = ([string]$o.text).Trim() }
  return $c
}
# What to do this minute: 'none' | 'retry' | 'giveup' | 'reset' (the count starts over). $sig = Test-TransientSignal's
# answer, $tries/$gaveUp = the stage's record, $statusMs = when Herdr's status was last set (0 = unknown). $w = the
# stage's watch; its t* fields are kept here. tPending = a retry is due or unanswered: no stall then.
function Step-Transient($w, [int]$tries, [bool]$gaveUp, $sig, $cfg, [datetime]$now, [int64]$statusMs) {
  # A line that scrolled away is forgotten (as for limit lines, D-042 B1).
  foreach ($k in @($w.seen.Keys | Where-Object { "$_".StartsWith('T:') })) {
    $n = [int]$sig.lineCounts[$k.Substring(2)]
    if ($n -lt [int]$w.seen[$k]) { if ($n) { $w.seen[$k] = $n } else { $w.seen.Remove($k) } }
  }
  $newLine = @($sig.lineCounts.Keys | Where-Object { $sig.lineCounts[$_] -gt [int]$w.tLast[$_] }).Count -gt 0
  $w.tLast = $sig.lineCounts
  if ($sig.working) {
    $w.tPending = $false; $w.tErrAt = $null; $w.tFailSince = $null
    if ($sig.selfRetry) { $w.tWorkSince = $null; return 'none' }   # its own retries are not work
    $w.tWorked = $true
    if (-not $w.tWorkSince -or $newLine) { $w.tWorkSince = $now }
    if (($tries -gt 0 -or $gaveUp) -and ($now - $w.tWorkSince).TotalMinutes -ge $cfg.resetAfterMin) { $w.tRetryAt = $null; return 'reset' }
    return 'none'
  }
  $w.tWorkSince = $null
  if (-not $sig.isTransient) { $w.tPending = $false; $w.tErrAt = $null; $w.tFailSince = $null; return 'none' }
  # Herdr's state was set after the last retry: a turn began (and ended) after it, maybe between two looks.
  $since = $w.tRetryAt -and $statusMs -gt 0 -and $statusMs -gt ([DateTimeOffset]$w.tRetryAt).ToUnixTimeMilliseconds()
  if (-not $w.tErrAt) {
    # New: a line not acted on yet, an error status set after the last retry, a retry that brought no work, or (fix
    # round 1, R1) a retry whose answer ended on an error again: the error is still the latest output and Herdr's state
    # or the screen moved since the retry. In a lasting outage the same lines fill the screen, so their count stops
    # growing; this still sees each failed turn. A short turn that did some work leaves output below the error, so the
    # screen is no temporary error at all (Test-TransientSignal: atBottom). An old message that is still on screen
    # with nothing new (or a status that was never cleared) is none of these.
    $newState = $sig.errorNow -and (-not $w.tRetryAt -or $since)
    $unanswered = $w.tRetryAt -and -not $w.tWorked
    $again = $w.tRetryAt -and $sig.atBottom -and ($since -or [string]$sig.window -ne [string]$w.tRetryWin)
    if (-not ($sig.fresh -or $newState -or $unanswered -or $again)) { $w.tPending = $false; return 'none' }
    $w.tErrAt = $now
  }
  if ($gaveUp) { $w.tPending = $false; return 'none' }
  if ($tries -ge $cfg.maxTries) { $w.tPending = $false; return 'giveup' }
  $w.tPending = $true
  $delays = @($cfg.delaysMin)
  if (($now - $w.tErrAt).TotalMinutes -ge $delays[[math]::Min($tries, $delays.Count - 1)]) { return 'retry' }
  return 'none'
}
# The minute check's part for temporary errors (called when the screen shows no plan limit): types the setting's text
# through Send-Nudge with growing gaps, then one needs-you. Your own session is only told, never typed into.
function Invoke-TransientRetry([string]$terminal, [string]$kind, $entry, $st, [int]$i, [bool]$here, [string]$screen, [string]$hcState, [string]$hcMsg, [bool]$changed, [string]$getJson, [datetime]$now = (Get-Date)) {
  $cfg = Get-TransientRetry
  if (-not $cfg.enabled -or -not $entry) { return }
  $w = $script:watch
  $g = $null; try { $g = $getJson | ConvertFrom-Json } catch {}
  if ($g -and $g.state -and [string]$g.state -ne 'live') { $w.tPending = $false; return }   # its program ended (D-082)
  $statusMs = [int64]0; if ($g -and $g.status_ms) { $statusMs = [int64]$g.status_ms }
  $flat = ($screen -replace '\s+', ' ').Trim()
  $sig = Test-TransientSignal $flat $hcState $hcMsg $kind $changed $w.seen @($screen -split "`r?`n")
  $rec = $entry.transient
  $tries = 0; $total = 0; $gaveUp = $false; $last = ''
  if ($rec) { $tries = [int]$rec.tries; $total = [int]$rec.total; $gaveUp = [bool]$rec.gaveUp; $last = [string]$rec.last }
  $act = Step-Transient $w $tries $gaveUp $sig $cfg $now $statusMs
  if ($act -eq 'none') { return }
  $at = $now.ToString('HH:mm')
  if ($act -eq 'reset') {
    $entry.transient = [ordered]@{ tries = 0; last = $last; gaveUp = $false; total = $total }
    $entry.switches += "$at working again for $($cfg.resetAfterMin) min: the temporary-error retries count from 0"
    return
  }
  $mark = { foreach ($k in @($sig.lineCounts.Keys)) { $w.seen["T:$k"] = [int]$sig.lineCounts[$k] }; $w.tErrAt = $null; $w.tFailSince = $null; $w.tRetryWin = [string]$sig.window }
  $project = Split-Path $Folder -Leaf
  if ($here) {   # D-012: never typed into your own session
    . $mark; $w.tRetryAt = $now; $w.tWorked = $true; $w.tPending = $false
    $entry.switches += "$at $($sig.reason): your own session, so nothing was typed"
    Write-Host "  stage ${i}: your session stopped on a temporary error ($($sig.reason)). Type '$($cfg.text)' there." -ForegroundColor Magenta
    Notify-User "${project}: stage $i stopped on a temporary error" "Your own session stopped on $($sig.reason) at $at. Type '$($cfg.text)' there; the relay does not type into it." 'warning' $terminal -Kind 'needs-you' -Key "stage-$i|transient"
    return
  }
  $why = ''
  if ($act -eq 'retry') {
    $script:nudgeTyped = $false
    $ok = Send-Nudge $terminal $cfg.text $entry $kind $i 'transient retry'
    if ($ok -or $script:nudgeTyped) {
      . $mark; $w.tRetryAt = $now; $w.tWorked = $false; $w.changed = $now
      $entry.transient = [ordered]@{ tries = $tries + 1; last = $now.ToString('o'); gaveUp = $false; total = $total + 1 }
      $entry.switches += "$at $($sig.reason): sent $($cfg.text) ($($tries + 1)/$($cfg.maxTries))"
      Write-Host "  stage ${i}: $($sig.reason): sent '$($cfg.text)' ($($tries + 1)/$($cfg.maxTries))." -ForegroundColor Magenta
      return
    }
    # Nothing could be typed (Send-Nudge says why): tried again next minute, for half an hour at most.
    if (-not $w.tFailSince) { $w.tFailSince = $now }
    if (($now - $w.tFailSince).TotalMinutes -lt 30) { return }
    $why = " The relay could not type into it."
  }
  . $mark; $w.tPending = $false
  $entry.transient = [ordered]@{ tries = $tries; last = $now.ToString('o'); gaveUp = $true; total = $total }
  $entry.switches += "$at $($sig.reason): gave up after $tries retr$(if ($tries -eq 1) { 'y' } else { 'ies' })$why"
  Write-Host "  stage ${i}: still $($sig.reason) after $tries '$($cfg.text)': no more automatic retries.$why" -ForegroundColor Red
  Notify-User "${project}: stage $i keeps failing" "The $($st.Role) ($kind) still stops on $($sig.reason) at $at, after $tries '$($cfg.text)'.$why Type it in its tab once the service is back." 'warning' $terminal -Kind 'needs-you' -Key "stage-$i|transient"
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
  $hcState = ''; $hcMsg = ''; $gj = ''
  try {
    $gj = [string](Invoke-Native $hcExe @('get', $terminal, '--json') 30).Out
    $w.got = $gj   # the restart check reads the same answer (T-044)
    $hs = ($gj | ConvertFrom-Json).status; $hcState = [string]$hs.state; $hcMsg = [string]$hs.msg
  } catch {}
  $agyCur = if ($kind -eq 'antigravity') { Agy-ScreenModel $screen } else { '' }
  # D-042 (B1): the limit lines on screen are counted, so a message the relay already acted on that is still on screen
  # is not read as a new limit (Codex has no Error IDs); one that scrolled away is forgotten.
  $changed = $flat -ne $w.qlast
  $sig = Test-QuotaSignal $tail $hcState $hcMsg $kind $changed $w.seen ([bool]$w.limit) @([string]$screen -split "`r?`n")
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
    # T-064: no limit; stopped on a temporary error instead?
    try { Invoke-TransientRetry $terminal $kind $entry $st $i $here ([string]$screen) $hcState $hcMsg $changed $gj }
    catch { Write-Host "  temporary-error check failed this minute ($($_.Exception.Message)); the stage goes on." -ForegroundColor DarkGray }
    return $null
  }
  $w.tPending = $false; $w.tErrAt = $null   # a limit is never a temporary error (D-106)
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
        Notify-User "$(Split-Path $Folder -Leaf): Antigravity switched model" "Stage $i ($($st.Role)): $(if ($cur) { $cur } else { 'model' }) out of quota ($resetText), now on $alt." 'info' $terminal -Kind 'info'
        Write-Host "  switched this Antigravity session to $alt; telling it to carry on." -ForegroundColor Magenta
        $script:stageWait = ''
        Start-Sleep -Seconds 2
        $sa = Send-Agent $terminal ("Your previous model ran out of quota, so this session now runs on $alt. Carry on with your $($st.Role) work " +
          "exactly where you stopped, then finish every end-of-session step and, as your very last action, create .ai/relay/stage-$i.done whose first line is your signature.")
        if ($sa -and $sa.taken -eq $false) {   # T-041: say so; the stall watch nudges it later
          $entry.switches += "$(Get-Date -Format HH:mm) after the model switch the session did not take 'carry on': $($sa.why)"
          Write-Host "  stage ${i}: the session did not take 'carry on' ($($sa.why))." -ForegroundColor DarkYellow
        }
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
      Notify-User "$(Split-Path $Folder -Leaf): relay is waiting for quota" "Stage $i ($($st.Role)): $kind is out ($resetText) and nobody can take over now ($($script:replWhy -join '; ')). It ends after $($script:quotaWaitMax) min of waiting." 'error' $terminal -Kind 'needs-you' -Key "stage-$i|quota"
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
# D-042 (B3): every relay nudge goes through here. Nothing is typed while the agent's screen shows a menu or a question,
# or hc says it asks something (noted in the stage's record and told to you, at most every 30 min); after a nudge the
# agent's model line is checked against the stage's model. T-041: returns $true only when hc did not say the nudge was
# not taken; a nudge not taken is not typed again for 2 min (30 min after three misses).
function Send-Nudge([string]$terminal, [string]$text, $entry, [string]$kind, [int]$i, [string]$what) {
  if (-not $terminal) { return $false }
  if (-not $entry) { $entry = @(@($script:history) | Where-Object { $_ -and $_.n -eq $i }) | Select-Object -Last 1 }
  if (-not $script:nudgeMiss) { $script:nudgeMiss = @{} }
  $miss = $script:nudgeMiss["$terminal|$what"]
  if ($miss -and (Get-Date) -lt $miss.until) { return $false }
  $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
  $scr = ''; try { $scr = (Invoke-Native $hcExe @('read', $terminal, '--lines', '25') 60).Out } catch {}
  $menu = Test-ScreenMenu $scr
  $sent = $null
  if (-not $menu) {
    $sent = Send-Agent $terminal $text
    # T-064: the text went in, whether or not the agent was seen to start on it.
    # (Send-Agent always answers a map; a missing answer is not counted here: Send-Nudge's $true says it went in.)
    $script:nudgeTyped = [bool]($sent -and ($sent.typed -or $sent.taken -ne $false))
    if ($sent -and $sent.blocked) { $menu = $(if ($sent.why -match '^hc: ') { 'Herdr says it waits for your answer' } else { $sent.why }) }
  }
  if ($menu) {
    # T-041: a question that opened because of the message: the text is in, nothing more is pressed.
    $did = $(if ($sent -and $sent.typed) { 'pressed nothing after its message' } else { 'typed nothing' })
    if (-not $script:menuNoted) { $script:menuNoted = @{} }
    $last = $script:menuNoted[$terminal]
    if (-not $last -or ((Get-Date) - $last).TotalMinutes -ge 30) {
      $script:menuNoted[$terminal] = Get-Date
      if ($entry) { $entry.switches += "$(Get-Date -Format HH:mm) nudge withheld ($what): the agent's screen shows a menu or question ('$menu')" }
      Write-Host "  stage ${i}: the agent's screen shows a menu or question ('$menu'), so the relay $did. Answer it in its tab." -ForegroundColor Magenta
      Notify-User "$(Split-Path $Folder -Leaf): stage $i shows a menu" "The $(if ($entry) { $entry.role } else { 'stage' }) ($kind) has a menu or question open ('$menu'), so the relay $did ($what). Answer it in its tab." 'warning' $terminal -Kind 'needs-you' -Key "stage-$i|menu"
    }
    return $false
  }
  if ($sent -and $sent.taken -eq $false) {
    $n = 1 + $(if ($miss) { [int]$miss.count } else { 0 })
    $script:nudgeMiss["$terminal|$what"] = @{ count = $n; until = (Get-Date).AddMinutes($(if ($n -lt 3) { 2 } else { 30 })) }
    if ($n -eq 1) {
      if ($entry) { $entry.switches += "$(Get-Date -Format HH:mm) nudge not taken ($what): $($sent.why)" }
      Write-Host "  stage ${i}: the agent did not take the relay's message ($what): $($sent.why). Look at its tab." -ForegroundColor Magenta
      Notify-User "$(Split-Path $Folder -Leaf): stage $i did not take a message" "The $(if ($entry) { $entry.role } else { 'stage' }) ($kind) did not take the relay's message ($what): $($sent.why). Look at its tab." 'warning' $terminal -Kind 'needs-you' -Key "stage-$i|nudge"
    }
    return $false
  }
  $script:nudgeMiss.Remove("$terminal|$what")
  if ($entry -and $kind -in @('codex', 'antigravity')) {
    Start-Sleep -Seconds 3
    try {
      $now = Screen-Model $kind ((Invoke-Native $hcExe @('read', $terminal, '--lines', '12') 60).Out)
      $mm = [string]$entry.model
      $want = if ($mm -and $mm -notin @('default', 'its own')) { Model-Short $kind $mm } elseif ($kind -eq 'antigravity') { Model-Short 'antigravity' $script:agyDefaultRaw } else { '' }
      if ($now -and $want -and $now -ne $want) {
        $entry.switches += "$(Get-Date -Format HH:mm) after a nudge the session shows model $now, not the stage's $want"
        Write-Host "  stage ${i}: after the nudge the $kind session shows model $now, not $want. Check its tab." -ForegroundColor Red
        Notify-User "$(Split-Path $Folder -Leaf): stage $i changed model" "The $($entry.role) ($kind) now shows $now instead of $want after a relay nudge. Check its tab." 'error' $terminal -Kind 'info'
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
  Register-StageTerminal ([string]$tab.terminal) $i $st.Role ([string]$entry.task)   # T-041
  # T-045: a resumed run waits for the new agent's terminal, not the one that stopped.
  if ($script:stageCtx) {
    $script:stageCtx.terminal = [string]$tab.terminal; $script:stageCtx.agent = [string]$p.agent
    $script:stageCtx.born = $(if ($script:stageTerms -and $script:stageTerms[[string]$tab.terminal]) { $script:stageTerms[[string]$tab.terminal].born } else { 0 })
    $script:stageCtx.resumesAt = Count-Lines (Join-Path $relayDir "stage-$i.resumes.log")
  }
  $entry.reason = "$($entry.reason); takeover: $why$(if ($p.why) { " ($($p.why))" })"
  # (Abandon-Stage recorded what happened to the $kind agent and its work in the stage's switches.)
  Mark-OutsideChain $entry ([string]$p.agent) $i
  Write-Host "  $($p.agent) takes over stage $i in terminal $($tab.terminal) (tab '$i $($st.Role) - $($p.agent) (takeover)')." -ForegroundColor Magenta
  Notify-User "$(Split-Path $Folder -Leaf): $($p.agent) took over stage $i" "$kind stopped during the $($st.Role) stage: $why." `
    $(if ($p.lastResort) { 'error' } else { 'warning' }) ([string]$tab.terminal) -Kind 'info'
  Close-QuotaWait; $w.changed = Get-Date; $w.nudges = 0
  # T-064: the new agent starts with its own temporary-error retries (the stage's total stays).
  $w.tPending = $false; $w.tErrAt = $null; $w.tRetryAt = $null; $w.tWorkSince = $null; $w.tFailSince = $null; $w.tRetryWin = ''
  if ($entry.transient) { $entry.transient = [ordered]@{ tries = 0; last = [string]$entry.transient.last; gaveUp = $false; total = [int]$entry.transient.total } }
  return [string]$tab.terminal
}

# ---------- T-050 (D-089): a stage whose agent runs on a machine ----------
# The relay stays here with its folder; before such a stage the branch goes out as a git bundle, after its marker the machine's
# commits come back (relay-remote.ps1). Everything below is the glue to Run-Stage; none of it runs without a machine.
$script:stageRemote = $null
# The name the machine's worktree gets, once per use (D-090): a lane's own branch (relay-lanes.ps1 removes it by the same
# name), else this run's id.
function Get-StageSlug { return (Get-RemoteStageSlug $Folder ([bool]$LaneOf) ([string]$script:runId)) }
function Get-WaitWhat { if ($script:stageRemote -and $script:stageRemote.lost) { return "machine $($script:stageRemote.m.name)" }; return 'quota' }
# Gets the stage's agent started on $mach. Returns the remote record (@{ m; out; terminal; msg; lost; failed }) or $null: then
# the stage runs here, and one line says why (the local copy is current after every stage, so falling back is free).
function Start-RemoteStageHook($mach, $entry, $st, $plan, $L, [string]$msg, [int]$i, [string]$label) {
  $slug = Get-StageSlug
  $labels = @("relay.project=$(Project-Label)", "relay.stage=$i", "relay.role=$(ConvertTo-LabelValue ([string]$st.Role))", "relay.task=$(ConvertTo-LabelValue ([string]$entry.task))")
  if ($LaneOf) { $labels += "relay.lane=$Lane" }
  $charter = ''
  if ([string]$script:Team -ne 'coding' -and $script:teamDir -and (Get-CharterLine $script:Team)) { $charter = Join-Path $script:teamDir 'CHARTER.md' }
  $org = @(); try { $rules = Get-OrgRules $Folder; if ($rules) { $org = @($rules.files) } } catch {}
  $c = @{ folder = $Folder; stage = $i; role = [string]$st.Role; agent = [string]$plan.agent; argv = @($L.argv); msg = $msg; slug = $slug
          termName = ('rl-' + $slug.Substring(0, [Math]::Min(20, $slug.Length)) + "-$i"); labels = $labels
          protocolPath = (Join-Path $PSScriptRoot 'AI-PROTOCOL.md'); charterPath = $charter; orgPaths = $org
          task = [string]$entry.task; lane = [bool]$LaneOf; relayDir = $relayDir }
  $r = $null
  try { $r = Start-StageOnMachine $mach $c } catch { $r = @{ ok = $false; reason = "it failed: $($_.Exception.Message)" } }
  if (-not $r.ok) {
    Write-Host "  stage $i runs on this PC: machine $($mach.name) can't take it ($($r.reason))." -ForegroundColor Yellow
    $entry.switches += "$(Get-Date -Format HH:mm) ran here, not on machine $($mach.name): $($r.reason)"
    Notify-User "$(Split-Path $Folder -Leaf): stage $i runs on this PC" "Machine $($mach.name) could not take the $($st.Role) stage: $($r.reason). It runs here." 'warning' '' -Kind 'info'
    return $null
  }
  $entry.machine = [string]$mach.name; $entry.session = [string]$L.session
  if (-not $script:remoteUsed) { $script:remoteUsed = @{} }
  $script:remoteUsed[$slug] = $mach   # Remove-RunMachineWorktrees, at the run's end
  $entry.switches += "$(Get-Date -Format HH:mm) runs on machine $($mach.name), worktree $($r.out.wt)"
  Write-Host "  runs on machine $($mach.name): terminal $($r.terminal), worktree $($r.out.wt)." -ForegroundColor Cyan
  try { [IO.File]::WriteAllText((Join-Path $relayDir "stage-$i.task.txt"), [string]$r.msg, (New-Object System.Text.UTF8Encoding($false))) } catch {}
  return @{ m = $mach; out = $r.out; terminal = [string]$r.terminal; msg = [string]$r.msg; lost = $false; failed = $false; told = $false }
}
# The stage loop's "is it finished?": a local stage = its marker file. A stage on a machine = its marker THERE, read through hc
# at most every 30 s; once it is in, the machine's commits come back and the marker is written here, so everything after
# reads local files as ever. A machine that cannot be reached is a quota-style wait (counted against quotaWaitMaxMinutes,
# not the stage's time limit, with one needs-you notice); a machine that stays away ends the stage 'abandoned' (Abandon-Stage).
function Test-StageDone([string]$marker, [int]$i, $entry, $st) {
  $r = $script:stageRemote
  if (-not $r) { return (Test-Path $marker) }
  if (Test-Path $marker -PathType Leaf) { return $true }
  if ($r.failed) { return $true }
  $mk = Test-RemoteMarker $r.m $r.out $i ([string]$r.terminal)
  if (-not $mk.asked) { return $false }
  if ($mk.unreachable) { Enter-MachineLoss $r $entry $i; return $false }
  if ($r.lost) { Exit-MachineLoss $r $i }
  if (-not ($mk.found -or $mk.ended)) { return $false }
  $b = Sync-StageBack $r.m $Folder $r.out $i
  if (-not $b.ok -and $b.unreachable) { Enter-MachineLoss $r $entry $i; $script:rmtMarkerAt = (Get-Date).AddSeconds(-20); return $false }
  if (-not $b.ok) {
    $r.failed = $true
    $note = "$($b.reason) -- $(Get-RemoteByHandNote $r.out)"
    $entry.switches += "$(Get-Date -Format HH:mm) its work could not be brought back from machine $($r.m.name): $note"
    $script:carryNote = "Note: stage $i ($($st.Role)) ran on machine $($r.m.name), but its commits could not be brought back ($($b.reason)). Its work is on the machine. "
    Write-Host "  stage ${i}: its work could not be brought back from machine $($r.m.name): $note" -ForegroundColor Red
    Notify-User "$(Split-Path $Folder -Leaf): stage $i's work stays on machine $($r.m.name)" $note 'error' '' -Kind 'needs-you' -Key "stage-$i|machine-sync"
    return $true
  }
  foreach ($n in @($b.notes)) { $entry.switches += "$(Get-Date -Format HH:mm) $n"; Write-Host "  $n." -ForegroundColor DarkYellow }
  if ($mk.found) {
    [IO.File]::WriteAllText($marker, [string]$mk.text, (New-Object System.Text.UTF8Encoding($false)))
    # the lane's handoff note is git-ignored, so it did not come back with the commits
    if ($LaneOf -and $entry.task) {
      $t = Read-MachineText ([string]$r.m.name) "$($r.out.wt)/.ai/relay/lanes/$($entry.task).md"
      if ($t.found) { $np = Join-Path $relayDir "lanes\$($entry.task).md"; New-Item -ItemType Directory -Path (Split-Path $np -Parent) -Force | Out-Null; [IO.File]::WriteAllText($np, [string]$t.text, (New-Object System.Text.UTF8Encoding($false))) }
    }
  } else {
    $entry.switches += "$(Get-Date -Format HH:mm) its terminal on machine $($r.m.name) ended without the stage marker"
    Write-Host "  stage ${i}: its terminal on machine $($r.m.name) ended without the stage marker." -ForegroundColor DarkYellow
  }
  return $true
}
# At the run's end: the run's worktree on each machine goes (never forced: uncommitted work there is kept and said, and
# so is a worktree of a stage whose work could not be brought back). A lane's own worktree goes with its lane (relay-lanes.ps1).
function Remove-RunMachineWorktrees {
  if ($LaneOf -or -not $script:remoteUsed) { return }
  foreach ($slug in @($script:remoteUsed.Keys)) {
    $m = $script:remoteUsed[$slug]
    try {
      $r = Remove-RemoteWorktree $m $slug
      if ($r.removed) { Write-Host "  machine $($m.name): the run's worktree $(Get-RemoteWorktree $m $slug) was removed." -ForegroundColor DarkGray }
      elseif ($r.why) { Write-Host "  machine $($m.name): $($r.why)." -ForegroundColor DarkYellow }
    } catch { Write-Host "  machine $($m.name): its worktree was not removed ($($_.Exception.Message))." -ForegroundColor DarkYellow }
  }
  $script:remoteUsed = @{}
}
function Enter-MachineLoss($r, $entry, [int]$i) {
  if ($r.lost) { return }
  $r.lost = $true
  $script:watch.limit = $true; $script:watch.limitSince = Get-Date
  $at = Get-Date -Format HH:mm
  $script:stageWait = "machine $($r.m.name) unreachable since ${at}: the stage waits for it (up to quotaWaitMaxMinutes), or Stop. The agent keeps running there."
  $entry.switches += "$at machine $($r.m.name) unreachable: waiting"
  Write-Host "  machine $($r.m.name) is unreachable since ${at}: waiting (the agent keeps running there)." -ForegroundColor Magenta
  if (-not $r.told) {
    $r.told = $true
    Notify-User "$(Split-Path $Folder -Leaf): machine $($r.m.name) is unreachable" "Stage $i runs there. The relay waits and carries on when it answers again. Check Herdr (hc machine ls) or the machine's connection." 'warning' '' -Kind 'needs-you' -Key "machine|$($r.m.name)"
  }
}
function Exit-MachineLoss($r, [int]$i) {
  Close-QuotaWait
  $r.lost = $false
  Write-Host "  machine $($r.m.name) answers again: stage $i goes on." -ForegroundColor DarkGreen
}
# A stage on a machine that the relay gives up on (time limit, STOP, a machine that stayed away): its agent is ended there,
# what it left is committed there (name rule) and brought back when the machine answers; else the by-hand note.
function Abandon-RemoteStage($entry, [int]$i, $st, [string]$why) {
  $r = $script:stageRemote
  $endTxt = Stop-RemoteTerminal ([string]$r.terminal)
  $b = $null
  try { $b = Sync-StageBack $r.m $Folder $r.out $i } catch { $b = @{ ok = $false; reason = $_.Exception.Message; notes = @(); sha = '' } }
  $note = $(if ($b.ok) { "its work came back$(if (@($b.notes).Count) { " ($(@($b.notes) -join '; '))" })" } else { "its work stays on machine $($r.m.name): $($b.reason) -- $(Get-RemoteByHandNote $r.out)" })
  $entry.killed = $true; $entry.wip = [string]$b.sha
  $entry.switches += "$(Get-Date -Format HH:mm) $why`: $endTxt; $note"
  $script:carryNote = "Note: stage $i ($($st.Role), $($entry.agent), on machine $($r.m.name)) was stopped because $why; $note. Build on it rather than redoing it. "
  if (-not $b.ok) { Notify-User "$(Split-Path $Folder -Leaf): stage $i's work stays on machine $($r.m.name)" $note 'warning' '' -Kind 'info' }
  return "$endTxt; $note"
}

# The stage's first message to its agent. Stable text first, the parts that change per stage last: providers cache a
# prompt's unchanged beginning (D-034).
function Stage-Message($st, [int]$i, [string]$label, [string]$next, [string]$context, [string]$verdictAsk, [string]$testAsk) {
  $rules = if ($NoRulesCheck) { '' } else { 'Start your reply with one line naming the global rules you follow and your signature. ' }
  $job = if ($script:jobOf[$st.Role]) { "Your job as the $($st.Role): $($script:jobOf[$st.Role].TrimEnd('.')). " } else { '' }
  # A pack team's CHARTER.md is named here, never pasted (D-044, D-051); coding gets no such line.
  $charter = Get-CharterLine $Team
  # org.md's short form and paths, for every team, coding included (T-034, D-063); '' without an org.md.
  $org = Get-OrgLine $Team $Folder
  # T-047: in a lane, STATE and HANDOFF belong to the run relay (it is their only writer, D-086); the handoff goes to a note.
  $ending = "STATE, HANDOFF for the $next, one LOG line, commit"
  $laneNote = ''
  if ($LaneOf) {
    $ending = "your handoff for the $next, one LOG line, commit"
    $laneNote = "You work in lane $Lane, a git worktree of its own: do not edit .ai/STATE.md or .ai/HANDOFF.md (the relay is their only writer and merges your lane once it is approved); " +
                "write your handoff for the $next (did / next / watch out) to .ai/relay/lanes/$($script:currentTask).md instead, and read the previous stage's handoff there too (not in .ai/HANDOFF.md, which is the run's); append your one LOG line and any DECISIONS entries as usual, the relay carries them over. "
  }
  return "${rules}You are the $($st.Role) in an automatic agent relay (team $Team). $job$charter$org" +
         "Follow the Shared Project Protocol: read .ai/ first (bootstrap it if missing), " +
         "do only the $($st.Role) part, then finish every end-of-session step (stop every server, watcher and background run you started and free their ports, $ending). " +
         $laneNote +
         'Never copy the project folder or its node_modules to check something: use `git worktree add --detach <temp folder>` and `git worktree remove --force` it before you finish. ' +
         "Project goal: $goalText. This stage: $label. $context" +
         "As your very last action, after the commit, create the file .ai/relay/stage-$i.done whose first line is your signature.$verdictAsk$testAsk Then stop."
}
# $adopt (T-045): the stage that was running when the relay stopped (run.json 'stage'): it is waited for, or replaced
# once when its terminal is gone, under the same number; nothing is chosen again.
function Run-Stage($st, [string]$label, [string]$next, [string]$context, $adopt = $null) {
  if (-not $adopt) {
  Check-Controls
  # The night's work starts on its own branch from this stage on (T-051: a pre-flight night makes it here too, not at the
  # pre-flight; a Run-Queue run made it before its first lane or task already, so this is a no-op then).
  Complete-PendingBranch
  # Waste cut (D-034, Get-BuildSkip; seen 2026-11-26: a restarted queue paid an executor stage to find T-035 done).
  $ti = Get-BuildSkip $st.Role
  if ($ti) {
    $script:n++
    $skip = [ordered]@{ n = $script:n; role = $st.Role; agent = ''; here = $false; label = $label; round = 0; task = $ti.id
                        team = [string]$script:Team; kind = [string](Role-Kind $st.Role)
                        model = ''; effort = ''; state = 'not needed'; started = (Get-Date).ToString('o'); finished = (Get-Date).ToString('o')
                        minutes = 0; terminal = ''; by = 'relay'; verdict = ''; session = ''; usage = $null; cleaned = @()
                        switches = @("$(Get-Date -Format HH:mm) skipped: $($ti.id) is '$($ti.status)' with its work committed and no changes requested") }
    [void]$script:history.Add($skip)
    Write-Host "`n[$($script:n)] $($st.Role) not needed: $($ti.id) is '$($ti.status)', its work is committed and nothing was requested since." -ForegroundColor DarkCyan
    if ($script:cursor) { $script:cursor.done = $true }
    Write-Status 'running'
    return
  }
  $script:n++
  }
  $i = $(if ($adopt) { [int]$adopt.n } else { $script:n })
  if (-not $adopt) { $script:stageRemote = $null }   # T-050: set below when this stage's agent runs on a machine
  $marker = Join-Path $relayDir ("stage-{0}.done" -f $i)
  $verdictAsk = if ($st.Role -eq $script:judgeRole) { ' The second line of that file must be exactly APPROVED or CHANGES_REQUESTED.' } else { '' }
  # D-034: the tester says whether everything passed, so a tester that passes what the judge then fails is noticed.
  $testAsk = if ((Role-Has $st.Role 'passFail') -and $st.Role -ne $script:judgeRole) { ' The second line of that file must be exactly PASS (every acceptance criterion passes) or FAIL.' } else { '' }
  if (-not $adopt) {
  # A planning role (once) classifies the project and labels its tasks (D-035).
  if (Role-Has $st.Role 'planGuide') { $context = (Planner-Guide) + $context }
  # A stage that was stopped before this one left its work somewhere: say where (D-039).
  if ($script:carryNote) { $context = $script:carryNote + $context; $script:carryNote = '' }
  # T-027 (D-062): a stage that works on a task file is told how to say it can't go on without you.
  $taskId = if ($script:queuePlanning) { '' } else { [string](Find-RunTask) }
  if ($taskId) { $context += "If you can't go on without the user (a missing input, a choice only they can make), set this task's status to blocked, add a header line 'Blocked: <what the user must do>', say why in Notes, and end your stage. " }
  $msg = Stage-Message $st $i $label $next $context $verdictAsk $testAsk

  # Which agent, model and effort (D-034): stage > task > run > project > global, then what fits right now.
  Refresh-PlanData   # D-042: fresh plan numbers when they are over 10 minutes old
  # T-019: a second opinion arrives with its pick already made (Invoke-SecondOpinion); its chain is final, so neither
  # a fallback nor a takeover can hand it to the first judge's model.
  $second = $st.Second
  if ($second) {
    $sel = $second
    $script:stageFinal = $true
    $script:stageAgyAllowed = @(if ($sel.agent -eq 'antigravity' -and $sel.model) { Model-Short 'antigravity' ([string]$sel.model) })
  } else { $sel = Select-StageModel $st }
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
                       # T-007: the stage's team and its role's kind (the panel colours by it); the task's label kind is taskKind.
                       team = [string]$script:Team; kind = [string](Role-Kind $st.Role)
                       taskKind = [string]$sel.labels.kind; size = [string]$sel.labels.size; risk = [string]$sel.labels.risk
                       projectType = $(if ((Get-ProjectProfile)) { [string](Get-ProjectProfile).projectType } else { '' }); explore = [bool]$sel.explore
                       # D-037: why this agent, and whether it is outside the task's own chain (status.json, stats, night report).
                       reason = $(if ($sel.fallbackWhy) { "fallback - $($sel.fallbackWhy)" } else { [string]$sel.source }); chainAgents = @($sel.chainAgents)
                       outsideChain = $false
                       quality = [string]$sel.quality; qualitySource = [string]$sel.qualitySource
                       machine = '' }   # T-050: the machine its agent ran on ('' = this PC)
  if ($sel.qualityNote) { $entry.qualityNote = [string]$sel.qualityNote }   # T-018: only when there is something to say
  if ($second) { $entry.secondOpinion = $true }   # T-019
  # A 'next' switch is used up by this stage; a 'run' switch stays.
  # A 'relay quality' for the next stage too; a role without a kind (the refiner) has no level to change and leaves it.
  # (A second opinion's pick was not made from them, so it leaves both for the next ordinary stage.)
  if (-not $second) {
    if ($script:qualityNext -and (Role-Kind $st.Role)) { $script:qualityNext = '' }
    if ($script:overrides.Contains($st.Role) -and $script:overrides[$st.Role].scope -ne 'run') { $script:overrides.Remove($st.Role) }
  }
  # Quality record (D-030): the commit before the stage, to count the agent's own commits after it.
  # The project's uncommitted files before the agent starts: what an abandoned stage changed is told apart from older
  # uncommitted work (D-039, Save-StageWork).
  $script:stagePorc0 = @(Get-Porcelain); $script:stagePorcAt = Get-Date
  $headBefore = ''
  try { $hb = Invoke-Native (Get-Command git | Select-Object -First 1).Source @('-C', $Folder, 'rev-parse', 'HEAD') 30; if ($hb.Code -eq 0) { $headBefore = $hb.Out.Trim() } } catch {}
  [void]$script:history.Add($entry)
  } else {   # T-045: the stage as it was ($script:adopted); relaunch = its terminal is gone, so it starts again below
    Resume-Stage $st $adopt $i $label
    $back = $script:adopted
    $msg = $back.msg; $sel = $back.sel; $second = $back.second; $here = $back.here; $kind = $back.kind; $entry = $back.entry
    $headBefore = $back.headBefore; $tab = $back.tab; $got = $back.got
    $script:stageRemote = $back.remote   # T-050: a stage that ran on a machine is waited for there
  }
  if (-not $adopt -or $back.relaunch) {
  if ($here) {
    # This stage runs in the agent session that started the relay: send it the task, no new tab.
    $hcExe = Find-Exe 'hc' @("$env:LOCALAPPDATA\Programs\herdr-core")
    Write-Host "`n[$i] $($st.Role) -> your $HereAgent session ($HereTerminal)   ($label)" -ForegroundColor Yellow
    if ($entry.qualityNote) { Write-Host "  quality: $($entry.qualityNote)." -ForegroundColor Magenta }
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
        Enter-UserWait "stage-$i|own-session" "your $HereAgent session has a question" "Answer it there; then the relay hands it the $($st.Role) task." $HereTerminal
      }
      Write-Status 'waiting' $st $label $HereTerminal "Your $HereAgent session ($HereTerminal) has a question open. Answer it there; then the relay hands it the $($st.Role) task."
      if (Test-Path $stopFile) { Check-Controls }
      Start-Sleep -Seconds 10
    }
    Exit-UserWait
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
  # T-050 (D-089): the agent runs on a machine when the placement says so (Claude and Codex only); its argv is then the plain
  # one, without the PC's launcher wrapper ($Lr). A stage that cannot go (see Start-RemoteStageHook) runs here with its usual launch ($L).
  $mach = $(if (-not $adopt -and $script:machineRun -and $plan.agent -in @('claude', 'codex')) { Get-StageMachine ([string]$st.Role) ([string](Role-Kind $st.Role)) $script:machineRun ([string]$script:Team) ([string]$script:teamDir) } else { $null })
  $L = New-AgentLaunch $plan.agent $st.Role $plan.model $plan.effort $msg $i
  $Lr = $null
  if ($mach) {   # the plain variant, for the machine; $L stays what a stage here would start with
    $keepAgentStage = $script:agentStage; $script:agentStage = $null
    try { $Lr = New-AgentLaunch $plan.agent $st.Role $plan.model $plan.effort $msg $i } finally { $script:agentStage = $keepAgentStage }
  }
  $argv = $L.argv; $taskArgs = $L.taskArgs
  $entry.session = $L.session; $entry.model = $L.model; $entry.effort = $L.effort
  foreach ($nt in $plan.notes) { $entry.switches += "$(Get-Date -Format HH:mm) $nt" }
  if ($plan.notes.Count) { $entry.reason = "$($entry.reason); $($plan.notes -join '; ')" }
  Mark-OutsideChain $entry $plan.agent $i
  $entry.trial = [bool]$plan.trial
  $entry.free = Sel-IsFree $plan.agent $L.model (Get-ORModels)
  $argvJson = ConvertTo-Json -InputObject ([object[]]$argv) -Compress
  $tabName = "$i $($st.Role) - $($plan.agent)$(if ($second) { ' (second opinion)' })"
  $effortNote = $(if ($L.model -ne 'default') { ", model $($L.model)" } else { '' }) +
                $(if ($L.effort -ne 'default') { ", effort $($L.effort)" } else { '' })
  Write-Host "`n[$i] $($st.Role) -> $($plan.agent)$effortNote   ($label, tab '$tabName')" -ForegroundColor Yellow
  if ($entry.qualityNote) { Write-Host "  quality: $($entry.qualityNote)." -ForegroundColor Magenta }
  foreach ($nt in $plan.info) { Write-Host "  $nt." -ForegroundColor DarkCyan }
  foreach ($nt in $plan.notes) { Write-Host "  fallback: $nt." -ForegroundColor Magenta }
  if ($plan.notes.Count) {
    Notify-User "$name`: stage $i ($($st.Role)) uses $($plan.agent)" ($plan.notes -join '; ') $(if (($plan.notes -join ' ') -match 'last resort') { 'error' } else { 'info' }) -Kind 'info'
  }
  if ($mach) { $script:stageRemote = Start-RemoteStageHook $mach $entry $st $plan $Lr $msg $i $label }
  if ($script:stageRemote) {
    $tab = [pscustomobject]@{ terminal = [string]$script:stageRemote.terminal }; $got = ''; $entry.terminal = [string]$script:stageRemote.terminal
  } else {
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
  # T-044: one look at the new terminal: what it runs now (to notice a restart later) and whether its task got there.
  $got = Get-TerminalJson ([string]$tab.terminal)
  Write-Host "  terminal $($tab.terminal) - $(Get-TaskHint $i $got)" -ForegroundColor DarkGray
  $entry.terminal = [string]$tab.terminal
  Register-StageTerminal ([string]$tab.terminal) $i $st.Role ([string]$entry.task) $got   # T-041
  }
  }
  }
  # Never your own session.
  $script:restartWatch = $null
  if (-not $here -and -not $script:stageRemote) { Start-RestartWatch ([string]$tab.terminal) $i $got }

  $start = Get-Date; $stopNoted = $false; $pauseNoted = $false; $nudged75 = $false
  if ($adopt) { $start = $back.start; $nudged75 = $back.nudged75 }
  $script:stageStart = $start
  $logBefore = $(if ($adopt) { $back.logBefore } else { Count-Lines (Join-Path $Folder '.ai\LOG.md') })
  $waitCap = $script:quotaWaitMax
  if ($adopt -and $back.waitCap -gt 0) { $waitCap = $back.waitCap }
  # T-045: what a resumed relay needs to take this stage over again (run.json 'stage'; cleared once its result is in).
  $script:stageCtx = @{ n = $i; role = [string]$st.Role; label = $label; next = $next; terminal = [string]$tab.terminal; agent = $kind; here = $here
    born = $(if ($script:stageTerms -and $script:stageTerms[[string]$tab.terminal]) { $script:stageTerms[[string]$tab.terminal].born } else { 0 })
    headBefore = $headBefore; logBefore = $logBefore; start = $start; porc0 = @($script:stagePorc0); porcAt = $script:stagePorcAt; nudged75 = $nudged75
    sel = $sel; second = [bool]$second; waitAt0 = $(if ($adopt) { $back.waitAt0 } else { 0.0 }); waitCap = $waitCap
    resumesAt = (Count-Lines (Join-Path $relayDir "stage-$i.resumes.log"))
    final = [bool]$script:stageFinal; agyAllowed = @($script:stageAgyAllowed); share = $script:stageShare; keyLimit = $script:stageKeyLimit; selNoFree = [bool]$script:selNoFree
    # T-050: a stage on a machine: which, its worktree there and the commit sent (a resumed run waits for its marker there)
    remote = $(if ($script:stageRemote) { @{ machine = [string]$script:stageRemote.m.name; wt = [string]$script:stageRemote.out.wt; sha = [string]$script:stageRemote.out.sha; slug = [string]$script:stageRemote.out.slug; terminal = [string]$tab.terminal } } else { $null }) }
  Write-Status 'running' $st $label ([string]$tab.terminal)
  Reset-Watch
  $script:stageWait = ''
  # D-042 (B2): minutes spent waiting for quota don't count against the stage's time limit; they have their own cap.
  $script:stageWaitMin = 0.0; $waitAt0 = 0.0; $stopInWait = $false
  if ($adopt) { $script:stageWaitMin = $back.waited; $waitAt0 = $back.waitAt0 }
  while (-not (Test-StageDone $marker $i $entry $st)) {
    # T-041: up to 10 s, shorter when hc reports that the stage's agent changed.
    [void](Wait-StageEvent ([string]$tab.terminal) 10)
    $script:stageCtx.start = $start; $script:stageCtx.nudged75 = $nudged75; $script:stageCtx.waitAt0 = $waitAt0; $script:stageCtx.waitCap = $waitCap
    # heartbeat: 'updated' older than ~1 min = relay not running. While a stage waits for quota, the panel says so (D-037).
    if ($script:stageWait) { Write-Status 'waiting' $st $label ([string]$tab.terminal) $script:stageWait }
    else { Write-Status 'running' $st $label ([string]$tab.terminal) }
    # Plan quota ran out? Wait, switch model, or hand the stage to another agent (every mode, not only overnight).
    $newTerm = $null
    try { if (-not $script:stageRemote) { $newTerm = Check-StageQuota ([string]$tab.terminal) $kind $entry $st $i $msg $here } }   # (T-050: a stage on a machine waits out a quota limit; takeovers are T-053)
    catch { Write-Host "  quota check failed this minute ($($_.Exception.Message)); the stage goes on." -ForegroundColor DarkGray }
    if ($newTerm) { $tab = [pscustomobject]@{ terminal = $newTerm }; $kind = $entry.agent; Write-Status 'running' $st $label $newTerm }
    # T-044: restarted since a minute ago? (After a takeover the answer read above is the old terminal's.)
    $got = [string]$script:watch.got; $script:watch.got = ''
    if ($got -and -not $newTerm -and -not $here) {
      try { Update-StageRestart ([string]$tab.terminal) $entry $st $i $got }
      catch { Write-Host "  restart check failed this minute ($($_.Exception.Message)); the stage goes on." -ForegroundColor DarkGray }
    }
    # D-042 (B4): a stage that waits for quota never finishes by itself, so STOP ends it now (its work kept, WIP).
    if (Stop-EndsWait) {
      $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st "you asked to stop while it waited for $(Get-WaitWhat)"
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
      if ($script:watch.tWorkSince) { $script:watch.tWorkSince = $script:watch.tWorkSince.AddMinutes($gap) }   # nor work (T-064)
    }
    $script:watch.tick = Get-Date
    # D-042 (B2): working time = time since the start minus quota waits (2026-12-02/03: the 120-min limit never fired
    # for a stage that "waited" 8 hours, and fired after 346 min for another).
    $clk = Stage-Clock $start $waitAt0 $waitCap
    $waited = $clk.waited; $worked = $clk.worked
    $entry.waitedMin = [math]::Round($waited, 1)
    if ($clk.waitOver) {
      $wq = "it waited $([int]$waited) min for $(Get-WaitWhat) (quotaWaitMaxMinutes $($script:quotaWaitMax)) and nobody could take it over$(if ($script:watch.lastWhy) { " ($($script:watch.lastWhy))" })"
      if ($Overnight) {
        $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st $wq
        Write-Host "  stage ${i}: $wq; moving on ($how)." -ForegroundColor DarkYellow
        Notify-User "$(Split-Path $Folder -Leaf): stage $i ended after waiting for quota" "$($st.Role): $wq. Its work is kept ($how)." 'warning' ([string]$tab.terminal) -Kind 'info'
        break
      }
      $qText = "Stage $i has waited $([int]$waited) min for $(Get-WaitWhat) and nobody can take it over. [w]ait $($script:quotaWaitMax) min more / [n]ext stage (stops this agent, keeps its work) / [q]uit"
      Write-Status 'waiting' $st $label ([string]$tab.terminal) $qText
      $ans = Read-Choice "  $qText" 'n' "stage-$i|quota-question" "stage $i waits for quota"
      if ($ans -eq 'q') { Stop-StageEvents; Write-Status 'stopped'; Write-Host 'Stopped.'; Complete-RunEnd; Complete-RunReport "you quit while stage $i waited for quota"; Show-Summary; exit 1 }
      if ($ans -ne 'w') {
        $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st "you chose the next stage after it waited $([int]$waited) min for $(Get-WaitWhat)"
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
      $c = [double]$entry.usage.cost
      $cap = Scale-Budget ([double](Sel-Budget 'runCapUsd' 3.0)) $script:stageShare $script:stageKeyLimit
      $scap = Scale-Budget ([double](Sel-Budget 'stageCapUsd' 1.5)) $script:stageShare $script:stageKeyLimit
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
        $p = if (-not $here -and -not $script:stageRemote) { Pick-Replacement $st $entry $false } else { $null }   # (T-050: no takeover of a stage on a machine, T-053)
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
          Notify-User "$(Split-Path $Folder -Leaf): stage $i is stuck" "The $($st.Role) ($kind) made no progress, even after a nudge." 'error' ([string]$tab.terminal) -Kind 'needs-you' -Key "stage-$i|stuck"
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
      # (Switched to overnight while asking: 'w', keep waiting, the watchdog takes over.)
      $ans = Read-Choice "  $qText" 'w' "stage-$i|time-limit" "stage $i hit its time limit"
      if ($ans -eq 'q') { Stop-StageEvents; Write-Status 'stopped'; Write-Host 'Stopped.'; Complete-RunEnd; Complete-RunReport "you quit at stage $i's time limit"; Show-Summary; exit 1 }
      if ($ans -eq 'n') {
        $how = Abandon-Stage $entry ([string]$tab.terminal) $here $i $st 'you chose the next stage'
        Write-Host "  moving on to the next stage ($how)." -ForegroundColor DarkYellow; break
      }
      $start = Get-Date; $waitAt0 = $waited; $script:watch.tick = Get-Date; $script:watch.changed = Get-Date
    }
  }
  Stop-StageEvents   # T-041: no 'hc events' process outlives the stage
  # @() outside the if: an if-expression unrolls a one-line file to a plain string, and [0] was then its first letter
  # ("done by c" instead of the signature).
  $lines = @(if (Test-Path $marker) { Get-Content $marker } else { '(skipped)' })
  $who = ([string]$lines[0]).Trim()
  $extra = ''
  # T-027: did the stage leave its task waiting for you? Then its verdict and test result count for nothing: no fix
  # round, raise, second opinion or tester miss comes of it.
  $blocked = $null
  if (-not $script:queuePlanning) {
    $bid = if ($entry.task) { [string]$entry.task } else { [string](Find-RunTask) }
    $blocked = Get-TaskBlock $Folder $bid
    if ($blocked) {
      $entry.task = $bid; $entry.blocked = $true; $script:verdict = $null
      $script:job.blocked = @{ task = $bid; role = [string]$st.Role; why = (Set-NeedsYou $bid $blocked.text ([string]$st.Role)) }
    }
  }
  if ($testAsk -and $lines.Count -ge 2) {
    $tr = ($lines | Select-Object -Skip 1) -join ' '
    $entry.testResult = if ($tr -match '\bFAIL\b') { 'FAIL' } elseif ($tr -match '\bPASS\b') { 'PASS' } else { '' }
    if ($entry.testResult) { $extra = "  |  tests: $($entry.testResult)" }
  }
  if ($testAsk -and -not $blocked -and (Test-Path $marker)) {
    $script:job.roundTesters += ,@{ agent = $entry.agent; model = [string]$entry.model; free = [bool]$entry.free; result = $entry.testResult; n = $i; role = [string]$st.Role; roleKind = [string](Role-Kind $st.Role) }
    if ($entry.free) { $script:job.roundTesterFree = $true }
    if ($entry.testResult -eq 'FAIL') { $script:job.roundFailed = $true }   # T-018: the next fix round runs one level higher
  }
  if ($st.Role -eq $script:judgeRole -and -not $blocked) {
    $all = $lines -join ' '
    $script:verdict = if (($all -match 'APPROVED') -and ($all -notmatch 'CHANGES_REQUESTED')) { 'APPROVED' } else { 'CHANGES_REQUESTED' }
    $extra = "  |  verdict: $($script:verdict)"
    # Only a judge that finished and asked for changes counts (a skipped judge also reads CHANGES_REQUESTED).
    if ((Test-Path $marker) -and $all -match 'CHANGES_REQUESTED') { $script:job.roundFailed = $true }
    # A tester that said PASS in a round the judge failed missed something (D-034): noted for the model report and
    # the selection (2 misses in 30 days = left out of automatic picks here); this task's next testers are escalated.
    # (A second opinion that never finished judged nothing: no tester missed anything by it.)
    if ($script:verdict -eq 'CHANGES_REQUESTED' -and (-not $second -or (Test-Path $marker))) {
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
  if ($entry.state -eq 'done' -and -not $here -and -not $script:stageRemote) { Mark-TabDone ([string]$tab.terminal) $i $st.Role ([string]$entry.agent) }   # D-039 (bug 4)
  # D-041: agents that stay open after their stage (OpenCode) are ended once it is done, before the next stage starts.
  if ($entry.state -eq 'done' -and -not $here -and -not $script:stageRemote -and ([string]$entry.agent) -in @(Default-Of 'endAgentsAfterDone' @('opencode'))) {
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
  if (-not $here -and -not $script:stageRemote) { $entry.cleaned = @(Stop-StageLeftovers ([string]$tab.terminal) $script:stageStart | ForEach-Object { $_ }) }
  $entry.finished = (Get-Date).ToString('o')
  $entry.minutes = [math]::Round(((Get-Date) - $script:stageStart).TotalMinutes, 1)
  $entry.by = $who
  if (-not $here -and -not $script:stageRemote) { try { Set-StageMemoryCause $entry ([string]$tab.terminal) $script:stageStart } catch {} }   # T-051: not enough memory?
  if ($st.Role -eq $script:judgeRole -and -not $blocked) { $entry.verdict = $script:verdict }
  # T-019: what Run-Pass needs to ask for a second opinion; a second opinion's own verdict stands as the judge's.
  if ($blocked) {
  } elseif ($second) {
    $script:job.secondOpen = ($entry.state -ne 'done' -or $script:verdict -ne 'APPROVED')   # T-021: see Wait-QueueApproval
    if ($entry.state -ne 'done') {
      $note = 'the second opinion did not finish: the task is not approved'
      $entry.qualityNote = $note; Write-Host "  quality: $note." -ForegroundColor Magenta
    } elseif ($script:verdict -eq 'CHANGES_REQUESTED') { $script:job.secondAsked = $true }
  } elseif ($st.Role -eq $script:judgeRole) { $script:judgeDone = @{ entry = $entry; sel = $sel } }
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
  # T-045: the slot is finished: a resumed run goes on after it (with its second opinion still to ask, if any).
  if ($script:cursor) {
    $script:cursor.done = $true
    if ($script:judgeDone) { $script:cursor.judge = @{ n = $script:judgeDone.entry.n; sel = $script:judgeDone.sel } }
  }
  $script:stageCtx = $null
  Write-Status 'running' $st $label ([string]$tab.terminal)
  $costNote = if ($entry.usage -and $null -ne $entry.usage.cost) { "  |  `${0:N2}" -f [double]$entry.usage.cost } else { '' }
  Write-Host ("  done by {0}  |  {1} new LOG line(s)  |  {2:N0} min{3}{4}" -f $who, $added, ((Get-Date) - $start).TotalMinutes, $costNote, $extra) -ForegroundColor Green
  if ($entry.cause -eq 'memory') { Write-Host "  stage $i ($($st.Role)) failed: $($entry.causeText)" -ForegroundColor Red }   # T-051
  elseif ($entry.memoryLow) { Write-Host "  stage $i ($($st.Role)): $($entry.memoryLow)" -ForegroundColor Yellow }
  if ($script:stageRemote) { $entry.switches += "$(Get-Date -Format HH:mm) $(Stop-RemoteTerminal ([string]$tab.terminal))"; $script:stageRemote = $null }   # T-050: no tab here; its agent is ended on the machine
  else {
    $closedTab = Close-StageTab $entry ([string]$tab.terminal)   # D-048: its agent's memory is freed now, not when the run ends
    try { Remove-StageTempOf $i $(if ($closedTab -eq $true) { 20 } else { 0 }) } catch {}   # T-052: its temp folder goes with it (a kept tab's agent still uses it); never breaks the relay
  }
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
  Notify-User "$(Split-Path $Folder -Leaf): $($entry.role) on $agent" $msg 'warning' ([string]$entry.terminal) -Kind 'info'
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
      Notify-User "$(Split-Path $Folder -Leaf): $($st.Role) is waiting" ($reasons -join '; ') 'warning' ([string]$env:HC_TERMINAL_ID) -Kind 'needs-you' -Key "$($sel.task)|$($st.Role)|$label|no-agent"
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
  # T-045: a resumed run goes on in the pass where it was (with that pass's build-skip decision, not a new one).
  $from = 0
  if ($script:resuming) { $from = Get-ResumeIndex $stages }
  else { $script:job.buildSkip = $null; $script:job.buildSkipTask = $null }   # skip-when-done is decided once per pass (V5)
  for ($k = $from; $k -lt $stages.Count; $k++) {
    $next = if ($k + 1 -lt $stages.Count) { $stages[$k + 1].Role } else { 'next agent or the user' }
    $step = 'run'
    if ($script:resuming) {   # the slot that was running ($script:resumeStep: what is left of this stage)
      Resume-Slot $stages $k $label $next $context
      if ($script:job.blocked) { return }
      $step = $script:resumeStep
      if ($step -eq 'next') { continue }
    }
    # D-035: a Size L or high-risk task gets a refiner stage before its first build (not when the work is done already).
    if ($step -eq 'run' -and (Role-Has $stages[$k].Role 'refinerBefore') -and $script:round -eq 0 -and -not $script:job.refined) {
      # A 'relay quality' sent during the last stage counts here already (T-018).
      if (Get-Command Read-Switches -ErrorAction SilentlyContinue) { Read-Switches }
      $ti = Read-TaskInfo $Folder (Find-RunTask)
      # The task's level (T-018): never, auto (Size L or high risk, D-035) or always.
      $mode = ''
      if ($ti) { $mode = [string](Get-QualityTable).levels[(Get-RunQuality $ti).level].refiner }
      if ($ti -and $mode -ne 'never' -and ($mode -eq 'always' -or (Needs-Refiner $ti.labels $script:sel)) -and -not (Test-ExecutorDone $Folder $ti $script:gitExe)) {
        $script:job.refined = $true
        $about = if ($mode -eq 'always') { "$($ti.id): this Quality level always refines" } else { "$($ti.id) is $(@($ti.labels.size, $ti.labels.risk | Where-Object { $_ }) -join ', ')" }
        Write-Host "  ${about}: a refiner sharpens its task file first." -ForegroundColor DarkCyan
        $script:cursor = @{ phase = $script:cursorPhase; task = $script:currentTask; round = $script:round; k = $k; role = [string]$stages[$k].Role
                            slot = 'refiner'; done = $false; nBefore = $script:n; judge = $null }   # T-045
        Run-Stage ([pscustomobject]@{ Role = 'refiner'; Agent = 'claude' }) $label $stages[$k].Role $context
        if ($script:job.blocked) { return }
      }
    }
    $script:judgeDone = $null
    # T-045: where a resumed run goes on.
    $script:cursor = @{ phase = $script:cursorPhase; task = $script:currentTask; round = $script:round; k = $k; role = [string]$stages[$k].Role
                        slot = 'main'; done = $false; nBefore = $script:n; judge = $null }
    Run-Stage $stages[$k] $label $next $context
    if ($script:judgeDone) { Invoke-SecondOpinion $stages[$k] $label $next $context }
    if ($script:job.blocked) { return }   # T-027: no more stages of a task that waits for you
  }
}
# ---------- the judge's second opinion at Max (T-019; the rules are in relay-select.ps1) ----------
# A model's full name, to tell two judges apart; '' when it is the agent's own default and so unknown.
function Judge-ModelId([string]$agent, [string]$model) {
  if ($agent -eq 'antigravity' -and (-not $model -or $model -eq 'default')) { $model = Model-Short 'antigravity' $script:agyDefaultRaw }
  if (-not $model -or $model -eq 'default') { return '' }
  $id = $model
  try { $a = @(Model-Args $agent $model); if ($a.Count) { $id = [string]$a[-1] } } catch {}
  return ($id.ToLower() -replace '^openrouter/', '')
}
# Who would give the second opinion after this judge: levels.max.judge.secondOpinionSpec, else the judge's chain; the
# first different model that fits now. $judge: @{ agent; model; chain; here }. Returns @{ pick = candidate or $null;
# none = why not; spec = the secondOpinionSpec in use or '' }. (relay explain asks the same, T-021.)
function Find-SecondJudge($st, $judge) {
  $spec = ([string](Get-QualityTable).levels['max'].judge.secondOpinionSpec).Trim()
  if ($judge.here) { return @{ pick = $null; spec = $spec; none = "the $($st.Role) ran in your own terminal" } }
  $cands = @()
  # (Parse-Chain returns its list as one object: not @())
  try { $cands = Parse-Chain $(if ($spec) { $spec } else { [string]$judge.chain }) }
  catch { return @{ pick = $null; spec = $spec; none = "secondOpinionSpec '$spec' can't be read ($($_.Exception.Message))" } }
  $found = Pick-SecondJudge $cands @{ agent = [string]$judge.agent; id = (Judge-ModelId ([string]$judge.agent) ([string]$judge.model)) } `
    { param($a, $m) Judge-ModelId $a $m } `
    { param($x) if ($x.agent -eq 'here') { 'never in your own terminal' } else { Candidate-Fits $x $st.Role } }
  if ($found.pick) { return @{ pick = $found.pick; spec = $spec; none = '' } }
  return @{ pick = $null; spec = $spec; none = "no different model fits ($(if (@($found.why).Count) { $found.why -join '; ' } else { 'its chain names none' }))" }
}
# The line 'relay explain' prints for a judge at max (T-021), or '' when its approval asks for no second opinion.
# $s: the judge's pick (Select-StageModel); $fallback: who takes the stage when nothing in its chain fits now.
function Get-SecondOpinionLine($st, $s, $fallback, $ti) {
  if ($ti -and -not (Test-RiskyTask $ti.labels ([string]$ti.quality))) { return '' }
  $when = if ($ti) { '' } else { ' (risky tasks only: Labels risk=high or Quality: max)' }
  if (-not (Get-QualityTable).levels['max'].judge.secondOpinion) { return "second opinion: none (quality.levels.max.judge.secondOpinion is off)$when" }
  $first = if ($fallback) { $fallback } else { $s }
  if ([string]$first.agent -eq 'here') { return "second opinion: none (the $($st.Role) runs in your own terminal)$when" }
  $found = Find-SecondJudge $st @{ agent = [string]$first.agent; model = [string]$first.model; chain = [string]$s.chain; here = $false }
  if (-not $found.pick) { return "second opinion: none ($($found.none); set quality.levels.max.judge.secondOpinionSpec)$when" }
  $effort = if ($found.pick.effort) { [string]$found.pick.effort } else { [string]$s.effort }
  return "second opinion: $(Format-Cand @{ agent = $found.pick.agent; model = $found.pick.model; effort = $effort })$when"
}
# After the judge's stage: on a risky task at max, one more stage of the same role on a different model, whose verdict
# then counts. Nobody suitable: the approval stands, and the first judge's stage says why (status.json qualityNote).
function Invoke-SecondOpinion($st, [string]$label, [string]$next, [string]$context) {
  $first = $script:judgeDone; $script:judgeDone = $null
  $e = $first.entry
  if ($script:job.secondRound -eq $script:round) { return }
  $ti = Read-TaskInfo $Folder ([string]$e.task)
  if (-not $ti) { return }
  $cell = (Get-QualityTable).levels['max'].judge
  if (-not (Test-SecondOpinion ([string]$e.quality) $cell $ti.labels ([string]$ti.quality) ([string]$script:verdict))) { return }
  $script:job.secondRound = $script:round
  if (-not $e.here) { Refresh-PlanData }   # D-042: decide from fresh numbers
  $found = Find-SecondJudge $st @{ agent = [string]$e.agent; model = [string]$e.model; chain = [string]$e.chain; here = [bool]$e.here }
  $pick = $found.pick
  if (-not $pick) {
    $note = "no second opinion: $($found.none)"
    $e.qualityNote = if ($e.qualityNote) { "$($e.qualityNote); $note" } else { $note }
    Write-Host "  quality: $note." -ForegroundColor Magenta
    Write-Status 'running'
    return
  }
  $effort = if ($pick.effort) { [string]$pick.effort } else { [string]$first.sel.effort }
  $sel = $first.sel.Clone()
  $sel.agent = [string]$pick.agent; $sel.model = [string]$pick.model; $sel.effort = $effort
  $sel.chain = Format-Cand @{ agent = $sel.agent; model = $sel.model; effort = $effort }
  $sel.chainAgents = @($sel.agent); $sel.sourceShort = 'second-opinion'
  $sel.source = "second opinion at Quality max, from $(if ($found.spec) { 'secondOpinionSpec' } else { "the $($st.Role)'s chain" })"
  $sel.info = @(); $sel.qualityNote = ''; $sel.fits = $true; $sel.whyNot = @(); $sel.fallbackWhy = ''
  $sel.recheck = $false; $sel.explore = $false; $sel.final = $true
  Write-Host "`n  $($ti.id) is risky and runs at Quality max: a second $($st.Role) ($($sel.chain)) reviews it too; both must approve." -ForegroundColor Magenta
  # The heading carries the verdict (T-021, D-060): Get-VerdictHeadings reads it on Resume. The closing word stays:
  # Read-TaskInfo (the build skip) takes the last verdict word, which findings that mention the other one would flip.
  $ask = "Second opinion: review the same diff independently; write your findings under '### Second opinion' in the task's Review. " +
         "That heading line must read '### Second opinion <date time> - <signature> | APPROVED' or '### Second opinion <date time> - <signature> | CHANGES_REQUESTED' " +
         "(your verdict), with the findings below it, ending with APPROVED or CHANGES_REQUESTED again (if you ask for changes, set the task's status back to in-progress). "
  # T-045: where a resumed run goes on; the first judge's pick is kept, to ask again should this one never start.
  $script:cursor = @{ phase = $script:cursorPhase; task = $script:currentTask; round = $script:round; k = $(if ($script:cursor) { $script:cursor.k } else { 0 })
                      role = [string]$st.Role; slot = 'second'; done = $false; nBefore = $script:n; judge = @{ n = $e.n; sel = $first.sel } }
  Run-Stage ([pscustomobject]@{ Role = $st.Role; Agent = $sel.agent; Second = $sel }) $label $next ($context + $ask)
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
    $isBlocked = [bool]($script:job.blocked -and $script:job.blocked.task -eq $id)   # T-027: not a failure
    $row = [ordered]@{ at = (Get-Date).ToString('o'); project = (Split-Path $Folder -Leaf); relay = $script:relayStart.ToString('o'); task = $id
      team = [string]$script:Team; kind = $lab.kind; size = $lab.size; risk = $lab.risk; projectType = $(if ((Get-ProjectProfile)) { [string](Get-ProjectProfile).projectType } else { '' })
      verdict = $(if ($isBlocked) { 'BLOCKED' } else { [string]$script:verdict }); rounds = [int]$script:jobRounds
      approvedFirst = ($script:verdict -eq 'APPROVED' -and [int]$script:jobRounds -eq 0)
      fixLines = $(if ($script:job.fixBase) { Changed-Lines $Folder $script:job.fixBase $script:gitExe } else { 0 })
      misses = @($script:job.missedModels).Count; stalls = @($mine | Where-Object { $_.stalled }).Count
      takeovers = @($mine | ForEach-Object { @($_.switches) } | Where-Object { $_ -match 'took over' }).Count
      stages = $mine.Count; minutes = [math]::Round((@($mine | ForEach-Object { [double]$_.minutes }) | Measure-Object -Sum).Sum, 1)
      cost = [math]::Round(($cost | Measure-Object -Sum).Sum, 4); tokens = [int64](($tok | Measure-Object -Sum).Sum)
      explore = [bool]$script:job.explore; refined = [bool]$script:job.refined; models = $models; roleKinds = $rkinds }
    if ($isBlocked) { $row.blocked = $true }
    [IO.File]::AppendAllText((Join-Path $script:usageDir 'task-outcomes.jsonl'), (($row | ConvertTo-Json -Compress -Depth 4) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
  } catch { Write-Host "  couldn't record the task outcome ($($_.Exception.Message))." -ForegroundColor DarkGray }
}

# The header's stage lines. A plain run: its first pass and fix loop. A queue runs neither that way (T-025): only the
# planning role comes from the first pass, a task of the run's team runs the loop roles in both passes
# (Read-QueueTask), and a task's "Team:" line picks another team.
function Get-HeaderStageLines($firstList, $loopList) {
  $show = { param($list) ($list | ForEach-Object { "$($_.Role)=$($_.Agent)" }) -join ' -> ' }
  if (-not ($Queue -or $Tasks.Trim())) {
    if ($firstList.Count -gt 0) { "  first pass : $(& $show $firstList)" }
    "  fix loop   : $(& $show $loopList)   (max $MaxRounds rounds)"
    return
  }
  # With -Tasks the queue is given: the planning role runs only if a later overnight cycle plans the next one.
  $planners = @($firstList | Where-Object { $_ -and (Role-Has $_.Role 'queuePlanner') })
  $given = [bool]$Tasks.Trim()
  if ($planners.Count -and (-not $given -or ($Overnight -and $MaxCycles -ne 1))) {
    "  planning   : $(& $show $planners)$(if ($given) { '   (from cycle 2)' })"
  }
  "  task loop  : $(& $show $loopList)   (max $MaxRounds fix rounds)"
  "               for tasks of team $Team; a task's Team: line picks its own team"
}

# ---------- run ----------
# Any error that ends the relay is shown as "Stopped: <why>" in the panel, never left looking like a running relay
# that went quiet ("Not responding"). (A trap covers the whole script scope.)
trap {
  if ($script:rrWrapper) { exit 1 }   # T-045: the resumed run inside has said why already
  if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) { $script:keepResume = $true }   # not the run's end
  $script:fatal = $_.Exception.Message
  Write-Host "`nRelay stopped by an error: $($script:fatal)" -ForegroundColor Red
  if (Get-Command Write-Status -ErrorAction SilentlyContinue) { Write-Status 'stopped' }
  # T-045: a resumed run that fails before it is saved again is over too: no resume command stays behind.
  if ($ResumeFrom -and -not $script:keepResume -and -not $script:checkpointOn) { try { Set-CheckpointEnded $ResumeFrom; Clear-RelayResume -Force } catch {} }
  if ($LaneOf -and (Get-Command Write-LaneResult -ErrorAction SilentlyContinue)) { Write-LaneResult 'error' $script:fatal }   # T-047: the run relay tells you
  if (Get-Command Send-FatalNotice -ErrorAction SilentlyContinue) { Send-FatalNotice $script:fatal }   # T-040
  if (Get-Command Write-NightReport -ErrorAction SilentlyContinue) { Write-NightReport 'stopped by an error' }
  if (-not $script:keepResume -and (Get-Command Complete-RunEnd -ErrorAction SilentlyContinue)) { try { Complete-RunEnd } catch {} }   # T-051
  if (Get-Command Complete-RunReport -ErrorAction SilentlyContinue) { Complete-RunReport -errorText $script:fatal }   # T-035
  if (Get-Command Remove-RelayPause -ErrorAction SilentlyContinue) { Remove-RelayPause }   # T-051
  break
}
# ---------- 'relay explain': what each role would get, and why; starts nothing (D-034) ----------
if ($Cleanup) { exit (Invoke-RelayCleanup) }
# T-052 (D-099): 'relay resume': reads .ai/relay/run.json (nothing above removed it: -CarryOn skips the start block), prints the
# plan, asks (or -Yes), and re-enters this script with the saved options for the tasks the run left.
if ($CarryOn) { exit (Invoke-CarryOn $Folder $PSCommandPath ([bool]$Json) ([bool]$Yes) ([string]$Until)) }
Warn-EscalateElsewhere (Get-ProjectProfile).quality '.ai/relay-profile.json quality'   # T-030: not read there
# T-048 C: 'relay explain -Lanes N': what each lane of the plan's first round would pick for its build-kind stage, with the
# earlier lanes' pools counted busy. Rows: lane, task, role, pick, pool, shared (an earlier lane has the same pool).
function Get-LanePools($plan) {
  $rows = @()
  if (-not $plan -or -not @($plan.rounds).Count) { return $rows }
  $stg = @(@($first) + @($loopStages) | Where-Object { $_ -and (Role-Kind $_.Role) -eq 'build' }) | Select-Object -First 1
  if (-not $stg) { return $rows }
  try { Refresh-PlanData } catch {}
  $busy = @(); $k = 0; $saveTask = $script:currentTask
  try {
    foreach ($tid in @($plan.rounds[0].tasks)) {
      $k++
      $script:currentTask = $tid; $script:busySim = @($busy)
      $s = Select-StageModel $stg
      $pool = [string](Quota-Key ([string]$s.agent) (Model-Short ([string]$s.agent) ([string]$s.model)))
      $shared = @($busy | Where-Object { [string]$_.pool -eq $pool }).Count -gt 0
      $rows += [pscustomobject]@{ lane = $k; task = [string]$tid; role = [string]$stg.Role; pick = (Format-Cand $s); pool = $pool; shared = $shared }
      $busy += [pscustomobject]@{ lane = $k; pool = $pool; role = [string]$stg.Role }
    }
  } finally { $script:busySim = $null; $script:currentTask = $saveTask }
  return $rows
}
# A shared pool says what it shares: Claude's reserve, Codex's 5-hour limit (Agent-Fits counts both), or, for pools
# Agent-Fits doesn't count (antigravity/..., opencode/...), only which earlier lane is on the same plan (T-048 F1, N1).
function Format-LaneShared($row, $rows) {
  $pool = [string]$row.pool
  if ($pool -eq 'claude') { return "both count against Claude's reserve" }
  if ($pool -eq 'codex') { return "both count against Codex's 5-hour limit" }
  $prev = @($rows | Where-Object { [string]$_.pool -eq $pool -and [int]$_.lane -lt [int]$row.lane }) | Select-Object -First 1
  if ($prev) { return "same plan as lane $($prev.lane)" }
  return 'same plan as an earlier lane'
}
function Format-LanePools($rows) {
  $rows = @($rows)
  $bits = @($rows | ForEach-Object { "lane $($_.lane) $($_.task) $($_.role) $($_.pick) ($($_.pool)$(if ($_.shared) { ": $(Format-LaneShared $_ $rows)" }))" })
  if (-not $bits.Count) { return @() }
  return @("Lane plans (first round, spread across plans$(if (-not [bool](Default-Of 'lanesSpread' $true)) { ' OFF: lanesSpread is false' })): $($bits -join '; ')")
}
if ($Explain) {
  # T-042: `relay explain -Lanes N -Json` = the lane plan as data and nothing else (no plan numbers, no colours).
  if ($Lanes -gt 0 -and $Json) {
    $lids = if ($Tasks.Trim()) { @($Tasks -split '[,\s]+' | Where-Object { $_ }) } else { @(Get-LaneQueueIds $Folder) }
    $lp = Get-LanePlan (Get-LaneTasks $Folder $lids) $Lanes
    $lp | Add-Member -NotePropertyName pools -NotePropertyValue @(Get-LanePools $lp) -Force
    $lp | ConvertTo-Json -Depth 6
    exit 0
  }
  $ids = if ($Tasks.Trim()) { @($Tasks -split '[,\s]+' | Where-Object { $_ }) } else { @(Find-RunTask) }
  $roles = @(); foreach ($stg in @($first) + @($loopStages)) { if ($stg -and $stg.Role -notin @($roles | ForEach-Object { $_.Role })) { $roles += $stg } }
  Write-Host "`nModel selection for '$name' (profile: run '$RunProfile', project '$(if ((Get-ProjectProfile)) { (Get-ProjectProfile).default })', global '$(Sel-Of 'profile' 'team')')" -ForegroundColor Cyan
  Write-Host "team $Team ($($script:teamSource)$(if ($script:teamDir) { ": $($script:teamDir)" })): $(($script:teamRoles | ForEach-Object { $_.role }) -join ' -> ')" -ForegroundColor DarkCyan
  if ($script:teamShadow[$Team]) { Write-Host "warning: team '$Team' comes from relay-defaults.json; it hides the $($script:teamShadow[$Team])." -ForegroundColor Yellow }
  # T-057: one line per team shown here: has this computer what it needs?
  $checked = @{}
  $sayCheck = {
    param($n)
    if ((Get-TeamCheckMode) -eq 'off' -or $checked[$n]) { return }
    $checked[$n] = $true
    $c = Get-RunTeamCheck $n
    Write-Host "team check: $($c.team): $(Format-TeamCheckBrief $c)" -ForegroundColor $(if ($c.ok -and -not $c.error) { 'DarkCyan' } else { 'Yellow' })
  }
  & $sayCheck $Team
  # D-042: your plans now (subscriptions.json + live numbers, each with its age); chains are checked against them below.
  Refresh-PlanData
  Write-Host "plans$(if (-not (Get-Subscriptions)) { ' (no subscriptions.json: only what is detected)' }):" -ForegroundColor DarkCyan
  foreach ($pl in (Plan-Lines)) { Write-Host "  $pl" -ForegroundColor DarkCyan }
  $planErrors = 0
  foreach ($id in $ids) {
    $script:currentTask = $id
    $ti = Read-TaskInfo $Folder $id
    Write-Host "`n== $(if ($id) { $id } else { 'no task (the run''s own settings)' }) ==" -ForegroundColor Cyan
    # T-007: the task's team (its roles are shown), what it waits for and the handoff it serves.
    $other = $null; $shown = $roles
    if ($ti) {
      Write-Host "  status $(if ($ti.status) { $ti.status } else { '?' }); $(if ($ti.relayLine) { $ti.relayLine.Trim() } else { 'no Relay: line' })" -ForegroundColor DarkGray
      $teamName = if ($ti.team) { [string]$ti.team } else { [string]$script:runCtx.name }
      $tc = Get-TeamContext $teamName
      if ($tc.error) { Write-Host "  team $teamName can't be loaded: $($tc.error)" -ForegroundColor Red }
      else { Write-Host "  team $teamName ($($tc.source)$(if ($tc.dir) { ": $($tc.dir)" }))" -ForegroundColor DarkCyan; & $sayCheck $teamName }
      if (@($ti.depends).Count) {
        $deps = @($ti.depends | ForEach-Object { $st = Get-TaskFileStatus $Folder $_; "$_ ($(if ($null -eq $st) { 'no task file' } elseif ($st) { $st } else { 'no status' }))" })
        Write-Host "  depends $($deps -join ', ')" -ForegroundColor DarkGray
      }
      if ($ti.handoff) { Write-Host "  handoff $($ti.handoff)" -ForegroundColor DarkGray }
      if ($tc.error) { continue }
      if ($teamName -ne $script:runCtx.name) { $other = $tc }
    }
    try {
      if ($other) { Use-TeamContext $other }
      $rq = Get-RunQuality $ti
      Write-Host "  Quality: $($rq.level) (from $($rq.source))" -ForegroundColor DarkCyan
      Write-Host "  $(Format-QualityEscalate (Default-Of 'quality' $null))" -ForegroundColor DarkCyan
      foreach ($n in $rq.notes) { Write-Host "  $n" -ForegroundColor DarkYellow }
      if ($ti -and ($other -or $ti.handoff)) {
        $lists = Get-TaskStageLists $tc (-not $other) ([bool]$ti.handoff)
        $shown = @($lists.first); foreach ($x in @($lists.loop)) { if (@($shown | Where-Object { $_.Role -eq $x.Role }).Count -eq 0) { $shown += $x } }
      }
      if ($ti) {
        $skr = @($shown | Where-Object { Role-Has $_.Role 'skipWhenDone' } | ForEach-Object { $_.Role })
        if ($skr.Count -and (Test-ExecutorDone $Folder $ti $script:gitExe)) { Write-Host "  $($skr -join ', '): not needed (work committed, nothing requested)" -ForegroundColor DarkCyan }
      }
      foreach ($stg in $shown) {
        $s = Select-StageModel $stg
        Write-Host ("  {0,-9} -> {1}" -f $stg.Role, (Format-Cand $s)) -ForegroundColor Yellow
        Write-Host "              chain $($s.chain); $($s.source)" -ForegroundColor DarkGray
        if ($s.qualityNote) { Write-Host "              $($s.qualityNote)" -ForegroundColor Magenta }
        foreach ($nt in $s.info) { Write-Host "              $nt" -ForegroundColor DarkGray }
        $fb = $null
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
        # T-021: only the team's judge is asked for a second opinion, and only where its stage runs at max.
        if ($stg.Role -eq $script:judgeRole -and $s.quality -eq 'max') {
          $line = Get-SecondOpinionLine $stg $s $fb $ti
          if ($line) { Write-Host "              $line" -ForegroundColor Magenta }
        }
      }
    } finally { if ($other) { Use-TeamContext $script:runCtx } }
  }
  if ($planErrors) { Write-Host "`n$planErrors chain member(s) name a model your plan doesn't include: the relay skips them; fix the Relay: lines or subscriptions.json." -ForegroundColor Red }
  $chkR = @($script:teamRoles | Where-Object { Role-Has $_.role 'stepDown' } | ForEach-Object { $_.role }) -join ', '
  $escR = @($script:teamRoles | Where-Object { Role-Has $_.role 'escalateOnMiss' } | ForEach-Object { $_.role }) -join ', '
  Write-Host "`nFirst round shown.$(if ($chkR) { " In fix rounds $chkR may step a model down after a small fix." })" -ForegroundColor DarkGray
  Write-Host "$(if ($escR) { "A $escR stage that passed what the $($script:judgeRole) then failed is escalated. " })Quota and budget are checked again when each stage starts." -ForegroundColor DarkGray
  # T-042 (D-077): with -Lanes N, which of the tasks could share time. Planning only: no lane is started.
  if ($Lanes -gt 0) {
    $lids = if ($Tasks.Trim()) { @($Tasks -split '[,\s]+' | Where-Object { $_ }) } else { @(Get-LaneQueueIds $Folder) }
    Write-Host ""
    $lp = Get-LanePlan (Get-LaneTasks $Folder $lids) $Lanes
    foreach ($ln in (Format-LanePlan $lp)) { Write-Host $ln -ForegroundColor DarkCyan }
    foreach ($ln in (Format-LanePools @(Get-LanePools $lp))) { Write-Host $ln -ForegroundColor DarkCyan }
  }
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
  if (-not $LaneOf) {   # a lane is the run's own business (its worktree goes away)
    $reg[$Folder] = (Get-Date).ToString('o')
    [IO.File]::WriteAllText($regPath, ($reg | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
  }
} catch {}
Write-Host "`nRelay for '$name'" -ForegroundColor Cyan
if (-not $ResumeFrom) { try { Close-OldRelayTabs } catch {} }   # D-048: earlier finished relays' tabs for this project (a resumed run: T-045)
if ($Quality) { Write-Host "  quality: $Quality (-Quality; a task's Quality: line wins)" -ForegroundColor DarkCyan }
# D-042: one line per plan (subscriptions.json + live numbers, with their age), at the start of every relay.
try { Refresh-PlanData; foreach ($pl in (Plan-Lines)) { Write-Host "  plan: $pl" -ForegroundColor DarkCyan } } catch {}
if (-not $Overnight -and -not $ResumeFrom -and -not $LaneOf) {   # T-051: said once (the overnight pre-flight has its own line)
  try { $mw = Get-StartMemoryWarning $Folder; if ($mw) { Write-Host "  memory: $mw" -ForegroundColor Yellow } } catch {}
}
if ($script:daySkip) {
  Write-Host "  permissions: ALL agent permission checks skipped for this project ($($script:daySkipWhy)); -KeepPermissions keeps them." -ForegroundColor Yellow
}
# The weekly model report's suggestions (tools/model-report.ps1, D-028): one line, so they don't go unseen.
try {
  $mr = Read-Json (Join-Path $script:usageDir 'model-report.json')
  $real = @($mr.suggestions | Where-Object { $_ -notlike 'No relay stages recorded*' })
  if ($real.Count) { Write-Host "  model report ($(([datetime]$mr.at).ToString('dd MMM'))): $($real.Count) suggestion(s) in $(Join-Path $script:usageDir 'model-report.html')" -ForegroundColor DarkCyan }
} catch {}
Get-HeaderStageLines $first $loopStages | ForEach-Object { Write-Host $_ }
Write-Host "  stop  : create $stopFile" -ForegroundColor DarkGray
Write-Host "  pause : create $pauseFile (delete it to continue)" -ForegroundColor DarkGray
# The project's Herdr space: the one you started the relay from if it holds only this project, else another space
# of this project's, else a new one (D-025). Stage tabs open there, never in another project's space.
$hereSpace = Get-TerminalSpace $env:HC_TERMINAL_ID
$savedSpace = $(if ($ResumeFrom -and $script:resumeCp) { [string]$script:resumeCp.spaceId } else { '' })   # T-045
$script:spaceId = $(if ($savedSpace -and (Space-Exists $savedSpace)) { $savedSpace }
                    elseif ($LaneOf -and $LaneSpace -and (Space-Exists $LaneSpace)) { $LaneSpace }   # T-047: the run's space
                    elseif ($LaneOf) { Get-ProjectSpace $LaneOf (Split-Path $LaneOf -Leaf) $hereSpace }
                    else { Get-ProjectSpace $Folder $name $hereSpace })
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
  $back = $script:resuming   # T-045: $null unless this job is the one a resumed run was in
  $script:jobRounds = 0
  $script:verdict = $null
  # Round 0 before the first pass: in a queue, the previous task's last round must not leak into this task's first
  # pass (it would wrongly allow re-check step-downs and block the round-0 executor skip and refiner).
  $script:round = 0
  Reset-JobSel   # escalation, re-check, exploration and refiner state are per task (D-034, D-035)
  $round = 0
  if ($back) {
    if ($back.jobDone) { Restore-JobResult; return }   # it had finished: only its results are needed
    Restore-JobState $back.round
    $round = [int]$back.round
  }
  $script:jobDone = $false
  if ($round -gt 0) {   # T-045: the fix round that was running is finished first: no second question, no second raise
    Run-Pass $loop "${prefix}fix round $round of $MaxRounds" ($context + "Work from the latest HANDOFF and the $($script:judgeRole)'s findings (in the task file, if there is one). " + [string]$script:job.roundAsk)
  } else {
    if (@($firstStages).Count -gt 0) { Run-Pass $firstStages "${prefix}first pass" $context }
    $script:round = 0
  }
  while ($MaxRounds -gt 0 -and $script:verdict -ne 'APPROVED' -and -not $script:job.blocked -and $round -lt $MaxRounds) {
    $round++; $script:round = $round; $script:jobRounds = $round
    if ($AskEachRound) {
      Write-Status 'waiting' $null '' '' "${prefix}Start fix round $round of $($MaxRounds)? Answer y or n in the AI Relay tab."
      # $($...): '$MaxRounds?' would read a variable named 'MaxRounds?'
      $ans = Read-Choice "`n${prefix}Start fix round $round of $($MaxRounds)? [y]es / [n]o" 'y' "$($script:currentTask)|fix-round-$round" "${prefix}start a fix round?"
      if ($ans -ne 'y') { break }
    }
    Write-Host "`n=== ${prefix}Fix round $round of $MaxRounds ===" -ForegroundColor Cyan
    # T-018: a check FAIL or CHANGES_REQUESTED since the last raise lifts this round's build and judge one level.
    # T-030: quality.escalate false keeps the level; said once per task.
    $escalate = Get-QualityEscalate (Default-Of 'quality' $null)
    $failed = [bool]$script:job.roundFailed
    if (Step-QualityRaise $script:job $escalate) {
      Write-Host "  quality: the last round failed, so build and judge roles run one level higher (never above max; relay switch, Relay: lines, -Model and -Effort still win)." -ForegroundColor Magenta
    } elseif ($failed -and -not $escalate -and -not $script:job.noRaiseSaid) {
      $script:job.noRaiseSaid = $true
      Write-Host "  quality: the last round failed; no raise: quality.escalate is off." -ForegroundColor Magenta
    }
    # Where this round starts: its tester/judge may step down when the round's code change stays small (D-034).
    $script:job.roundBase = (Git-Out @('rev-parse', 'HEAD')).Trim(); $script:job.roundTesters = @(); $script:job.roundTesterFree = $false
    if (-not $script:job.fixBase) { $script:job.fixBase = $script:job.roundBase }
    # T-019: where the round was the second judge's doing, say where its findings are.
    $asked = if ($script:job.secondAsked) { "The second opinion asked for changes: fix what it lists under '### Second opinion' in the task's Review. " } else { '' }
    $script:job.secondAsked = $false
    $script:job.roundAsk = $asked   # T-045: a resumed run's stages are told the same
    Run-Pass $loop "${prefix}fix round $round of $MaxRounds" ($context + "Work from the latest HANDOFF and the $($script:judgeRole)'s findings (in the task file, if there is one). " + $asked)
  }
  if ($script:job.blocked) { $script:verdict = $null }   # T-027: blocked, neither approved nor 'not approved'
  Write-TaskOutcome $(if ($script:job.blocked) { [string]$script:job.blocked.task } else { Find-RunTask })
  $script:jobDone = $true   # T-045: not written a second time after a restart
  if ($script:checkpointOn) { Save-RunCheckpoint }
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
  foreach ($src in @($pp, $script:sel)) { if ($src -and $src.PSObject.Properties['profiles']) { $names += @($src.profiles.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') -and -not $_.Name.StartsWith('team:') } | ForEach-Object { $n = $_.Name; $d = if ($_.Value.PSObject.Properties['_use']) { " = $($_.Value._use)" } else { '' }; "$n$d" }) } }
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
  # T-020: when the planner writes "Quality: max" (D-043, D-058). The level itself stays the user's choice.
  $parts += "Write a line 'Quality: max' next to the Labels line (above the first '## ' heading, or it is ignored) in a task file only for a risky task (accounts, payments, personal data, a core engine change, or Labels risk=high): the run then uses the strongest models, and a second opinion after approval. Leave that line out of every other task."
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
function Read-QueueTask([string]$id, [switch]$NoTeamCheck) {
  $dir = Join-Path $Folder '.ai\tasks'
  $file = Find-TaskFileIn $dir $id   # T-051: the strict id rule of Test-QueuedTaskIds (T-1 never reads T-10's file)
  if (-not $file) { throw "Queue: no task file for '$id' in .ai/tasks." }
  $lines = @(Get-Content $file.FullName -Encoding UTF8)   # 5.1 would read BOM-less UTF-8 as ANSI (garbled dashes)
  $title = ($lines | Where-Object { $_ -match '^\s*#' } | Select-Object -First 1) -replace '^\s*#+\s*', ''
  # "T-010 Static assets - status: planned" -> "Static assets"
  $title = (($title -replace '\s*[^\w\s]+\s*status\s*:.*$', '') -replace "^$([regex]::Escape($id))\b\W*", '').Trim()
  # T-007: the task's team (the run's when it names none), what it waits for and the handoff it serves, from its header.
  # (No local named $team, $first or $loop in here: PowerShell would hand it to the functions that read those.)
  $hdr = Read-TaskHeader ($lines -join "`n") $id
  if ($hdr.self) { Write-Host "  note: $id lists itself in Depends:; ignored." -ForegroundColor DarkYellow }
  $runName = if ($script:runCtx) { [string]$script:runCtx.name } else { [string]$script:Team }
  $teamName = if ($hdr.team) { [string]$hdr.team } else { $runName }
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
  # The full task info (with its Labels), so the list shows what the kind matrix will pick (D-035).
  $ti = Read-TaskInfo $Folder $id
  if (-not $ti) { $ti = @{ relayLine = [string]$rl; id = $id } }
  $src = "$rl|$(if ($ti.labels) { "$($ti.labels.kind)/$($ti.labels.size)/$($ti.labels.risk)" })"
  if ($hdr.quality) { $src += "|q=$($hdr.quality)" }
  if ($hdr.team -or $hdr.handoff -or @($hdr.depends).Count) { $src += "|$($hdr.team)/$(@($hdr.depends) -join '+')/$($hdr.handoff)" }
  # stages = the fix-round stages (a task of the run's own team: the first pass too), first = the first pass's.
  $entry = [ordered]@{ id = $id; title = $(if ($title) { $title } else { $id }); file = $file.Name
                       agents = ''; stages = @()
                       # What the task file itself says (a live switch changes 'agents' but is not an edit of the file).
                       src = $src
                       state = 'pending'; verdict = ''; rounds = 0
                       needsYou = $false; blockedBy = ''   # T-027: 'blocked' because it waits for you, and who said so
                       team = $teamName; depends = $hdr.depends; handoff = $hdr.handoff; why = ''; first = @(); kinds = [ordered]@{} }
  $ctx = $null
  if ($teamName -ne [string]$script:Team -or $hdr.handoff) { $ctx = Get-TeamContext $teamName }
  if ($ctx -and $ctx.error) {
    $entry.state = 'blocked'; $entry.why = "team '$teamName' can't be loaded: $($ctx.error)"
    return $entry
  }
  # T-057 (D-104): a team this computer lacks something for is not started, like one that can't be loaded.
  if (-not $NoTeamCheck -and (Get-Command Get-TeamBlock -ErrorAction SilentlyContinue)) {   # (a suite that loads this alone has no check)
    $lacks = Get-TeamBlock $teamName
    if ($lacks) { $entry.state = 'blocked'; $entry.why = $lacks; return $entry }
  }
  $switched = [bool]($ctx -and $ctx.name -ne [string]$script:Team)
  if ($switched) { Use-TeamContext $ctx }
  try {
    # The run's own team without a handoff: its loop roles in both passes, exactly as before T-007.
    $isRunTeam = $teamName -eq $runName
    $lists = if ($isRunTeam -and -not $hdr.handoff) { Get-TaskStageLists @{ loop = $loopStages } $true $false }
             else { Get-TaskStageLists $ctx $isRunTeam ([bool]$hdr.handoff) }
    foreach ($s in @($lists.first) + @($lists.loop)) {   # the Relay: line names this team's roles
      if ($s -and $parsed.roles.Contains($s.Role)) { foreach ($c in @($parsed.roles[$s.Role])) { if ($c.agent) { $s.Agent = [string]$c.agent; break } } }
    }
    $entry.stages = @($lists.loop); $entry.first = @($lists.first)
    # What each role would get (before quota and budget are checked), for the queue list and the panel.
    $every = @($lists.first)
    foreach ($s in @($lists.loop)) { if (@($every | Where-Object { $_.Role -eq $s.Role }).Count -eq 0) { $every += $s } }
    $script:stageTask = $ti   # deny rules depend on the task's kind (D-037)
    $layers = Get-SelLayers $ti
    $rq = Get-RunQuality $ti
    foreach ($n in $rq.notes) { Write-Host "  note: $($id): $n" -ForegroundColor DarkYellow }
    $shown = foreach ($st in $every) {
      $tr = $script:teamRoles | Where-Object { $_.role -eq $st.Role } | Select-Object -First 1
      $res = Resolve-Role $st.Role $layers @{ agent = [string]$st.Agent; effort = $(if ($tr -and $tr.effort -ne 'default') { [string]$tr.effort } else { '' }) } (Sel-Of 'agentModels' $null) (Role-Keys $st.Role (Role-Kind $st.Role))
      $qr = Set-StageQuality @($res.candidates | Where-Object { -not (Agent-Denied $_.agent) }) $st.Role $rq
      "$($st.Role)=$((@($qr.candidates) | ForEach-Object { Format-Cand $_ }) -join '|')"
    }
    $entry.agents = ($shown -join ', ')
    $entry.kinds = Team-Kinds
  } finally { if ($switched) { Use-TeamContext $script:runCtx } }
  return $entry
}
function Load-Queue([string[]]$ids) {
  $script:queueList.Clear()
  foreach ($id in $ids) { $t = Read-QueueTask $id; [void]$script:queueList.Add($t) }
}
function Show-Queue {
  $how = $(if ([int]$script:lanesN -gt 1) { "up to $($script:lanesN) at once, in lanes" } else { 'one at a time' })   # T-047 N1
  Write-Host "`nQueue ($($script:queueList.Count) tasks, $how):" -ForegroundColor Cyan
  $runName = if ($script:runCtx) { [string]$script:runCtx.name } else { [string]$script:Team }
  $k = 0
  foreach ($t in $script:queueList) {
    $k++
    $tags = @()   # T-007: another team, what it waits for, the handoff it serves
    if ($t.team -and $t.team -ne $runName) { $tags += "team $($t.team)" }
    if (@($t.depends | Where-Object { $_ }).Count) { $tags += "after $(@($t.depends) -join ', ')" }
    if ($t.handoff) { $tags += "from $($t.handoff)" }
    Write-Host ("  {0}. {1}  {2}{3}`n       {4}" -f $k, $t.id, $t.title, $(if ($tags) { "   [$($tags -join '; ')]" } else { '' }), $t.agents)
    if ($t.state -eq 'blocked') { Write-Host "       BLOCKED: $($t.why)" -ForegroundColor Red }
  }
  if ($script:openHandoffs) { foreach ($id in @($script:openHandoffs.Keys)) { Write-Host "  handoff $id stays open: $($script:openHandoffs[$id])" -ForegroundColor DarkYellow } }
}
# ---------- handoffs between teams (T-007 R5, D-054): .ai/handoffs/H-xxx.md ----------
# Relay-written files, committed on their own paths only (never git add -A), with the secret check a stage's WIP gets.
# Returns '' or why they were not committed (they stay in the working tree).
function Save-HandoffFiles([string[]]$paths, [string]$message) {
  if (-not $script:gitExe) { return 'git was not found' }
  $sec = Find-Secrets $paths
  if ($sec.Count) { return "they may hold secrets ($(($sec | Select-Object -First 3) -join '; '))" }
  $null = Invoke-Native $script:gitExe (@('-C', $Folder, 'add', '--') + $paths) 60
  $r = Invoke-Native $script:gitExe (@('-C', $Folder, 'commit', '--author=ai-relay <ai@localhost>', '-m', $message, '--') + $paths) 60
  if ($r.Code -ne 0) { return "git commit failed ($(([string]($r.Err + $r.Out)).Trim().Split("`n")[0]))" }
  return ''
}
# Tracked by git with nothing uncommitted? The relay only acts on a handoff its writer has committed.
function Test-Committed([string]$rel) {
  if (-not $script:gitExe) { return $false }
  if ((Invoke-Native $script:gitExe @('-C', $Folder, 'ls-files', '--error-unmatch', '--', $rel) 60).Code -ne 0) { return $false }
  $r = Invoke-Native $script:gitExe @('-C', $Folder, 'status', '--porcelain', '--', $rel) 60
  return ($r.Code -eq 0 -and -not ([string]$r.Out).Trim())
}
# One line per handoff and reason, not one after every task.
function Write-HandoffNote([string]$id, [string]$why) {
  if (-not $script:openHandoffs) { $script:openHandoffs = [ordered]@{} }
  if ([string]$script:openHandoffs[$id] -ne $why) { Write-Host "  handoff $id stays open: $why." -ForegroundColor DarkYellow }
  $script:openHandoffs[$id] = $why
}
# Every committed, open handoff whose receiving team loads becomes a task: .ai/tasks/T-next, and the handoff says
# 'queued (T-xxx)'. Writes the new task ids; the others stay open with the reason in $script:openHandoffs.
function Add-HandoffTasks {
  foreach ($h in @(Get-HandoffList $Folder)) {
    if ($h.status -ne 'open') {
      if (-not $h.status) { Write-HandoffNote $h.id "its title has no 'status:'" }
      continue
    }
    $why = ''
    if (-not (Test-Committed $h.rel)) { $why = "$($h.rel) isn't committed yet (whoever wrote it commits it)" }
    elseif (-not $h.to) { $why = 'it has no To: line' }
    elseif (-not $h.what) { $why = "it has no '## What' section" }
    elseif ((Find-Secrets @($h.rel)).Count) { $why = 'it may hold secrets' }
    else {
      $to = Get-TeamContext $h.to
      if ($to.error) { $why = "needs team '$($h.to)', which $(if ($to.error -like 'No team *') { "isn't installed" } else { "can't be loaded: $($to.error)" })" }
    }
    if ($why) { Write-HandoffNote $h.id $why; continue }
    if ($script:openHandoffs) { $script:openHandoffs.Remove($h.id) }
    $taskId = Get-NextTaskId $Folder
    $task = ConvertTo-HandoffTask $h $taskId
    $taskRel = ".ai/tasks/$($task.file)"
    New-Item -ItemType Directory -Path (Join-Path $Folder '.ai\tasks') -Force | Out-Null
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $Folder ($taskRel -replace '/', '\')), $task.text, $utf8NoBom)
    [IO.File]::WriteAllText($h.path, (Set-HandoffStatus $h.text "queued ($taskId)"), $utf8NoBom)
    $err = Save-HandoffFiles @($taskRel, $h.rel) "[ai-relay] $($h.id) -> $($taskId): handoff queued"
    Write-Host "  handoff $($h.id) -> $taskId for team $($h.to): $($h.title)$(if ($err) { "  (not committed: $err)" })" -ForegroundColor Cyan
    $taskId
  }
}
# A handoff's task ended done: the handoff says so. A 'rejected' one (a person's or the receiving plan role's word)
# stays, and so does one with uncommitted changes: that text isn't the relay's to commit.
function Close-Handoff([string]$id, [string]$taskId) {
  $h = @(Get-HandoffList $Folder | Where-Object { $_.id -eq $id }) | Select-Object -First 1
  if (-not $h -or $h.status -in @('done', 'rejected')) { return }
  if (-not (Test-Committed $h.rel)) { Write-Host "  handoff $id not marked done: $($h.rel) has uncommitted changes." -ForegroundColor DarkYellow; return }
  [IO.File]::WriteAllText($h.path, (Set-HandoffStatus $h.text "done ($taskId, $((Get-Date).ToString('yyyy-MM-dd')))"), (New-Object System.Text.UTF8Encoding($false)))
  $err = Save-HandoffFiles @($h.rel) "[ai-relay] $id -> $($taskId): handoff done"
  Write-Host "  handoff $id done ($taskId)$(if ($err) { "  (not committed: $err)" })" -ForegroundColor Cyan
}
# The queue planner's list of teams (T-007 R6): '' unless two or more teams load, so a single-team user's prompt is
# unchanged.
function Get-TeamsGuideText {
  $catalog = @(Get-TeamCatalog $Folder (Default-Of 'teams' $null))
  $labelled = @($catalog | Where-Object { -not $_.error } | ForEach-Object { [string]$_.name } | Where-Object { Team-SelectionLabels $_ })
  return (Format-TeamsGuide $catalog ([string]$script:Team) $labelled)
}
# A recorded approval (D-026, D-060): the task says done and its last verdict heading, Review or Second opinion, says
# APPROVED. $after: the headings that don't count any more; one must have been added since.
function Test-QueueApproval($task, [int]$after = 0) {
  $taskPath = Join-Path (Join-Path $Folder '.ai\tasks') $task.file
  $record = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
  if ($record -notmatch '(?im)^#\s+[^\r\n]*\bstatus:\s*done\s*$') { return $false }
  $v = Get-VerdictHeadings $record
  return $v.count -gt $after -and $v.last -eq 'APPROVED'
}

function Wait-QueueApproval($task) {
  # Keep the heartbeat alive and leave later tasks pending until there is a recorded approval.
  # T-021 (D-060): when this run's second opinion did not approve the task, what its file already says can't approve
  # it (the second judge may have written nothing, or left 'status: done'): a verdict heading must be added after the
  # pause began. The relay itself never edits task files.
  $after = 0
  $how = 'Record approval in its task file'
  if ($script:job -and $script:job.secondOpen) {
    $taskPath = Join-Path (Join-Path $Folder '.ai\tasks') $task.file
    $after = (Get-VerdictHeadings (Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue)).count
    $how = "Its second opinion did not approve: add a new heading '### Review <date time> - <you> | APPROVED' to its task file (status: done)"
  }
  $why = "$($task.id) needs $($script:judgeRole) approval. $how, then Resume. Stop ends this run."
  $script:awaitingApproval = [string]$task.id   # T-035: a run that ends now says it waits for you
  New-RelayPause
  Write-Host "  PAUSED: $why" -ForegroundColor Magenta
  Write-Status 'paused' $null '' '' $why
  Write-NightReport "paused awaiting $($task.id) approval" -IncludeCurrentQueue
  Enter-UserWait "$($task.id)|approval" "$($task.id) waits for approval" $why
  try {
    while ($true) {
      if (Test-Path -LiteralPath $stopFile) { Check-Controls }
      if ($Overnight -and (Get-Date) -ge $script:untilAt) { return $false }
      if (-not (Test-Path -LiteralPath $pauseFile)) {
        if (Test-QueueApproval $task $after) {
          $script:verdict = 'APPROVED'
          $task.verdict = 'APPROVED'
          $task.state = 'done'
          $script:awaitingApproval = ''
          return $true
        }
        Write-Host "  Still paused: $why" -ForegroundColor Yellow
        New-RelayPause
      }
      Write-Status 'paused' $null '' '' $why
      Start-Sleep -Seconds 10
    }
  } finally { Exit-UserWait }
}

# T-027: tasks that waited for you and don't say 'blocked' any more run again. $true when there is one.
function Update-NeedsYou([scriptblock]$statusOf) {
  $freed = @(Reset-UnblockedEntries $script:queueList $statusOf)
  foreach ($id in $freed) {
    if ($script:needsYou) { $script:needsYou.Remove($id) }
    Write-Host "  $id no longer says blocked: it runs again." -ForegroundColor Cyan
  }
  return [bool]$freed.Count
}
# A queue (not overnight) with nothing left to run but tasks waiting for you pauses, as for a missing approval (D-026).
# Resume re-reads their files; $true when one can run again. Overnight never waits.
function Wait-QueueNeedsYou([scriptblock]$statusOf) {
  $said = @($script:queueList | Where-Object { $_.needsYou } | ForEach-Object { "$($_.id) needs you: $(([string]$_.why).TrimEnd('.', ' '))." }) -join ' '
  $why = "$said Do it, set its status back (e.g. planned), then Resume. Stop ends this run."
  New-RelayPause
  Write-Host "  PAUSED: $why" -ForegroundColor Magenta
  Write-Status 'paused' $null '' '' $why
  # Set-NeedsYou told you when the task said blocked (once per task and run, T-027): this pause adds no second notice.
  $mine = @($script:queueList | Where-Object { $_.needsYou })[0]
  Enter-UserWait "$($mine.id)|blocked" "$($mine.id) needs you" ([string]$mine.why) -Told:([bool]($script:needsYouTold -and $script:needsYouTold[$mine.id]))
  try {
    while ($true) {
      if (Test-Path -LiteralPath $stopFile) { Check-Controls }
      if (Test-Path -LiteralPath $overnightFile) { Convert-ToOvernight }
      if ($Overnight) {   # switched to overnight while paused
        Remove-Item -LiteralPath $pauseFile -Force -ErrorAction SilentlyContinue
        return (Update-NeedsYou $statusOf)
      }
      if (-not (Test-Path -LiteralPath $pauseFile)) {
        if (Update-NeedsYou $statusOf) { Exit-UserWait; Write-Status 'running'; return $true }
        Write-Host "  Still paused: $why" -ForegroundColor Yellow
        New-RelayPause
      }
      Write-Status 'paused' $null '' '' $why
      Start-Sleep -Seconds 10
    }
  } finally { Exit-UserWait }
}

function Run-Queue {
  $qFile = Join-Path $relayDir 'queue.txt'
  # T-045: a resumed run goes on where it was: 'task' = the queue was approved and running; 'approval' = it waited for
  # your yes (asked again); 'planning' = the planner's pass ($script:resuming stays for Run-Pass).
  $back = $script:resuming
  $going = [bool]($back -and $back.phase -eq 'task')
  $asking = [bool]($back -and $back.phase -eq 'approval')
  if ($asking) { $script:resuming = $null }
  $runName = if ($script:runCtx) { [string]$script:runCtx.name } else { [string]$script:Team }
  $statusOf = { param($d) Get-TaskFileStatus $Folder $d }
  # T-047 F2: the run relay started this lane's task only once all it depends on was done there (merged in the run, or its
  # task file said done). Those tasks are not in the lane's one-task queue and their files in the worktree may say anything
  # (testing, approved): the lane takes the run relay's word for them. Its own task's file is still read (T-027 blocked).
  if ($LaneOf) { $statusOf = { param($d) if (@($script:queueList | Where-Object { ([string]$_.id) -ieq ([string]$d) }).Count) { Get-TaskFileStatus $Folder $d } else { 'done' } } }
  $started = @{}
  # T-047 (D-086): lanes. -Lanes N (or relay-defaults.json "lanes"): up to N tasks at once, each in its own worktree with
  # its own relay; the loop below then asks Step-LaneQueue for the next task. 1 (or unset): the loop below as it always was.
  $script:lanesN = 1
  if (-not $LaneOf -and (Get-Command Get-EffectiveLanes -ErrorAction SilentlyContinue) -and (Get-EffectiveLanes) -gt 1) {   # (a suite that loads Run-Queue alone has no lanes)
    if (Get-LaneRepoOk) { $script:lanesN = Get-EffectiveLanes }
    else { Write-Host "  lanes: $Folder is not a git repository, so the tasks run one at a time." -ForegroundColor Yellow }
  }
  if ($going) {
    Restore-ResumeQueue $back.task
    foreach ($id in @($script:queueStarted)) { $started[$id] = $true }
  } else {
  if ($asking) {
    $ids = @($script:queueList | ForEach-Object { [string]$_.id })
  } elseif ($Tasks.Trim()) {
    $ids = @($Tasks -split '[,\s]+' | Where-Object { $_ })
  } else {
    $planners = @($first | Where-Object { Role-Has $_.Role 'queuePlanner' })
    if (-not $planners) { throw "Queue mode needs a planning role (a 'once' role) in team '$Team', or -Tasks T-xxx,T-yyy." }
    if (-not $back -and (Test-Path $qFile)) { Remove-Item $qFile -Force }
    $script:cursorPhase = 'planning'
    $loopRoles = ($loopStages | ForEach-Object { $_.Role }) -join ', '
    $ctx = "QUEUE MODE: this goal is big, so split it into small tasks that one relay each can finish (one deliverable per task, " +
           "e.g. static assets in one task, app code in another). Write each as .ai/tasks/T-xxx.md per the protocol, with its " +
           "Labels line (see above): the relay picks each role's agent and model ($loopRoles) from it. Only to override that, add " +
           "a line 'Relay: role=agent:model@effort, ...' (agents claude, codex, antigravity, opencode; or 'Relay: profile=<name>', " +
           "$(Profile-List)), with the reason in Notes. Agents' strengths: $(Strengths-Text). Model value: $(Model-ValueText) " +
           "Then write the task ids in the order to run them (dependencies first), one per line, to .ai/relay/queue.txt " +
           "(that folder is not committed). "
    $ctx += Get-TeamsGuideText   # several teams installed: who does what, and how to split work among them (T-007)
    if ($script:job) { $script:job.blocked = $null }
    $script:queuePlanning = $true
    try { Run-Pass $planners 'planning the queue' $ctx } finally { $script:queuePlanning = $false }
    if (-not (Test-Path $qFile)) { throw "The planner didn't write .ai/relay/queue.txt, so there is no queue to run." }
    $ids = @(Get-Content $qFile | ForEach-Object { ($_ -replace '^[\s\-\*\d\.\)]+', '').Trim() } | Where-Object { $_ -match '^[A-Za-z]+-\d+' } |
             ForEach-Object { ($_ -split '\s')[0] })
  }
  # T-007: open handoffs become tasks of this queue (before you approve it, and after each task).
  $script:openHandoffs = [ordered]@{}
  $ids = @($ids | Where-Object { $_ }) + @(if (-not $LaneOf) { Add-HandoffTasks })   # (a lane's task is its own; handoffs are the run relay's)
  if (-not $ids) { throw 'The queue is empty.' }
  $script:cursorPhase = 'approval'
  $script:cursor = @{ phase = 'approval'; task = ''; round = 0; k = 0; role = ''; slot = 'main'; done = $true; nBefore = $script:n; judge = $null }
  # T-057: a team this computer lacks something for: you are asked once, before the queue is shown.
  if (Get-Command Request-QueueTeamChecks -ErrorAction SilentlyContinue) { Request-QueueTeamChecks $ids }
  # You approve the queue (and may edit the Relay: lines in the task files) before any task starts.
  # Overnight: nobody is there; the queue starts as planned (you approved overnight mode itself).
  while ($true) {
    Load-Queue $ids
    # T-007: say now what can never run (a cycle, a dependency that can't be done), before you approve.
    $null = Get-QueuePlan $script:queueList $statusOf
    Show-Queue
    if ($script:lanesN -gt 1) { Show-LaneInfo }   # T-047: up to N at once, which tasks may share time
    # D-042: every task's chains against your plans, before the queue starts.
    $savedJob = $script:job; $savedTask = $script:currentTask; $errs = 0
    try {
      foreach ($t in $script:queueList) {
        if ($t.state -eq 'blocked') { continue }
        $script:currentTask = $t.id; Reset-JobSel; $script:job.explore = $false
        $roles = @(); foreach ($stg in @($t.first) + @($t.stages)) { if ($stg -and $stg.Role -notin @($roles | ForEach-Object { $_.Role })) { $roles += $stg } }
        $other = if ($t.team -and $t.team -ne $runName) { Get-TeamContext $t.team } else { $null }
        try { if ($other) { Use-TeamContext $other }; $errs += Show-ChainPlanChecks $roles "  $($t.id) " }
        finally { if ($other) { Use-TeamContext $script:runCtx } }
      }
    } catch { Write-Host "  (plan check skipped: $($_.Exception.Message))" -ForegroundColor DarkGray }
    $script:job = $savedJob; $script:currentTask = $savedTask
    if ($errs) { Write-Host "  $errs chain member(s) name a model your plan doesn't include: the relay skips them (fix the Relay: lines or subscriptions.json)." -ForegroundColor Red }
    if ($LaneOf) { break }   # T-047: the run relay approved the queue; a lane asks nothing
    if ($Overnight) { Write-Host '  overnight: starting the queue as planned.' -ForegroundColor DarkGray; break }
    Write-Status 'waiting' $null '' '' "Queue ready: $($script:queueList.Count) tasks. Check it in the AI Relay tab: y = start, r = re-read after editing the task files' Relay: lines, q = quit."
    $a = (Read-Choice "`nStart this queue? [y]es / [r]e-read task files / [q]uit" 'y' 'queue|approve' 'approve the task queue').Trim().ToLower()
    if ($a -eq 'y') { break }
    if ($a -eq 'q') { Write-Status 'stopped'; Write-Host 'Queue not started.'; Complete-RunReport 'queue not started'; Show-Summary; exit 0 }
    $script:teamCheckCache = @{}   # T-057: what you installed meanwhile counts
    Clear-FailedTeamContexts   # before the handoffs: one may wait for a team that is there now
    $ids = @($ids) + @(Add-HandoffTasks)
  }
  }
  # T-007: queue.txt order, but a task waits until what it depends on is done; one that can't be is 'blocked' (R4).
  # Two or more teams: agents are told to hand another team's work over instead of doing it (R5).
  $multiTeam = @(Get-TeamCatalog $Folder (Default-Of 'teams' $null) | Where-Object { -not $_.error }).Count -ge 2
  # T-051 (D-097): the night branch is made here, once the queue is read (and by day approved), before the first lane or
  # task starts: lane worktrees and their merges follow the run's HEAD (relay-lanes.ps1). A STOP before it makes none.
  if ($script:pendingBranch) { Check-Controls; Complete-PendingBranch }
  $laneFirst = $true
  while ($true) {
    # T-045: the task a resumed run was in goes first, once: still running, or waiting for your word after it
    # (not approved: the pause or the question comes again, its stages don't).
    $again = $null; $after = $false
    if ($going) {
      $going = $false
      $word = @($script:awaitingApproval, $script:askNotApproved) | Where-Object { $_ } | Select-Object -First 1
      $again = @($script:queueList | Where-Object { $_.id -eq $script:resuming.task -and $_.state -eq 'running' }) | Select-Object -First 1
      if (-not $again -and $word) { $again = @($script:queueList | Where-Object { $_.id -eq $word -and $_.state -eq 'not approved' }) | Select-Object -First 1; $after = [bool]$again }
      # F1: the task of a stage that was running (or about to start) is never set aside while the queue goes on.
      if (-not $again -and $script:resuming.task -and -not $script:resuming.done) { Exit-Unrestorable "the task that was running ($($script:resuming.task)) can't be found again" }
      if (-not $again -or $after) { $script:resuming = $null }
    }
    # T-027: before each next task, a task that waited for you and doesn't say blocked any more is pending again.
    if (-not $again -and @($script:queueList | Where-Object { $_.needsYou }).Count) { $null = Update-NeedsYou $statusOf }
    if ($script:lanesN -gt 1 -and -not $again) {
      # T-047: lanes. The step starts lanes, merges the ones that ended and sleeps; what it hands back runs in place.
      if ($laneFirst) { $laneFirst = $false; if ($back) { Repair-LaneRecords } }
      $ls = Step-LaneQueue $statusOf
      if ($ls.action -eq 'wait') { continue }
      $t = $ls.task
      foreach ($qid in @($script:queueStarted)) { $started[$qid] = $true }   # what ran in a lane has started
    } else { $t = $(if ($again) { $again } else { Get-QueuePlan $script:queueList $statusOf }) }
    if (-not $t) {
      if (-not $Overnight -and -not $LaneOf -and @($script:queueList | Where-Object { $_.needsYou }).Count -and (Wait-QueueNeedsYou $statusOf)) { continue }
      break
    }
    if (-not $again -and $Overnight -and (Get-Date) -ge $script:untilAt) {
      Write-Host "  overnight: it's past $($script:untilAt.ToString('HH:mm')); not starting $($t.id) or later tasks." -ForegroundColor DarkYellow
      foreach ($r in $script:queueList) { if ($r.state -eq 'pending') { $r.state = 'not started (time)' } }; break
    }
    $script:currentTask = $t.id
    # Read the task file again now (D-034): its Relay: line may have changed since the queue was approved.
    if (-not $again) { try {
      $fresh = Read-QueueTask $t.id
      if ($fresh.src -ne $t.src) { Write-Host "  $($t.id)'s task-file lines (Relay:, Labels:, Team:, Depends:) changed since the queue was read: now $($fresh.agents)" -ForegroundColor DarkCyan }
      $before = @($t.depends) -join ','
      foreach ($key in @('stages', 'first', 'agents', 'title', 'src', 'team', 'depends', 'handoff', 'kinds')) { $t[$key] = $fresh[$key] }
      if ($fresh.state -eq 'blocked') { $t.state = 'blocked'; $t.why = $fresh.why; Write-Host "  $($t.id) is blocked: $($t.why)" -ForegroundColor Red; continue }
      # A changed Depends: line may mean another task goes first.
      if ((@($t.depends) -join ',') -ne $before -and (Get-QueuePlan $script:queueList $statusOf) -ne $t) { continue }
    } catch { Write-Host "  couldn't read $($t.id) again ($($_.Exception.Message)); using what was read before." -ForegroundColor DarkYellow }
    # T-027: a task that already waits for you is not started.
    $block = Get-TaskBlock $Folder $t.id
    if ($block) {
      $t.why = Set-NeedsYou $t.id $block.text ''
      $t.state = 'blocked'; $t.needsYou = $true; $t.blockedBy = ''
      continue
    }
    if ($script:needsYou) { $script:needsYou.Remove($t.id) }   # an earlier overnight cycle's, run again
    }
    $started[$t.id] = $true; $k = $started.Count
    $script:queueStarted = @($started.Keys); $script:cursorPhase = 'task'
    if (-not $after) { $t.state = 'running' }
    $other = if ($t.team -and $t.team -ne $runName) { Get-TeamContext $t.team } else { $null }
    Write-Host "`n##### Task $k of $($script:queueList.Count): $($t.id) $($t.title)$(if ($other) { "   [team $($t.team)]" })   ($($t.agents))" -ForegroundColor Cyan
    $ctx = "This relay works through a queue of tasks. Your task now is $($t.id) (.ai/tasks/$($t.file)): work only on that task. "
    if ($other) { $ctx += "This task belongs to team $($t.team); its roles are $((@($t.first) | ForEach-Object { $_.Role }) -join ', '). " }
    if ($t.handoff) {
      $ho = @(Get-HandoffList $Folder | Where-Object { $_.id -eq $t.handoff }) | Select-Object -First 1
      $hoRel = if ($ho) { $ho.rel } else { ".ai/handoffs/$($t.handoff).md" }
      $sender = if ($ho -and $ho.from) { "team $($ho.from)" } else { 'the sending team' }
      $ctx += "It comes from handoff $hoRel (from $sender): read it first, check its inputs exist before you work, never edit $sender's deliverables; if inputs are missing write that in the task's Notes and stop. "
    }
    if ($multiTeam) { $ctx += "If this task needs another team's work, write .ai/handoffs/H-<next>.md (format in $(Join-Path $script:relayHome 'docs\teams.md')) instead of doing that work. " }
    try {
      if ($other) { Use-TeamContext $other }   # its roles, judge, jobs, charter and models, for every stage of the task
      if ($after) { Reset-JobSel; Restore-JobResult }   # T-045: its stages are done; only your word was missing
      else {
        if ($LaneOf -and $LaneFix) {
          # T-048: the first pass is done (its task was approved); the one pass is the loop roles finishing the merge, no second round
          $script:MaxRounds = 1
          $null = Run-Job @() $t.stages "$($t.id): merge-conflict " ($ctx + (Get-LaneFixContext (Read-LaneFixInfo $Folder)))
        } else {
          $null = Run-Job $t.first $t.stages "$($t.id): " $ctx
        }
        $t.rounds = $script:jobRounds
        $t.verdict = $(if ($script:verdict) { $script:verdict } else { '' })
        if ($script:job -and $script:job.blocked) {   # T-027: it waits for you: neither done nor 'not approved'
          $t.state = 'blocked'; $t.why = [string]$script:job.blocked.why; $t.needsYou = $true; $t.blockedBy = [string]$script:job.blocked.role
        } else {
          $t.state = $(if ($script:verdict -eq 'APPROVED') { 'done' } else { 'not approved' })
          if ($t.state -eq 'not approved') {   # T-051: say when a stage of it ran out of memory
            $mem = @($script:history | Where-Object { $_.task -eq $t.id -and $_.cause -eq 'memory' }) | Select-Object -Last 1
            if ($mem) { $t.why = "stage $($mem.n) failed: $($mem.causeText)" }
          }
        }
      }
      if ($t.state -eq 'not approved' -and $PauseOnUnapproved) {
        if (-not (Wait-QueueApproval $t)) {
          $script:queueHeld = $true
          return
        }
      }
    } finally { if ($other) { Use-TeamContext $script:runCtx } }
    if ($t.state -eq 'done' -and $t.handoff) { Close-Handoff $t.handoff $t.id }
    foreach ($newId in @(if (-not $LaneOf) { Add-HandoffTasks })) {   # handoffs this task's agents wrote (a lane leaves them to the run relay)
      try { [void]$script:queueList.Add((Read-QueueTask $newId)) } catch { Write-Host "  couldn't queue $($newId): $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    # What depends on a task that wasn't approved can't run: ask only when something else could.
    $waiting = @(Get-Dependants $script:queueList $t.id)
    $left = @($script:queueList | Where-Object { $_.state -eq 'pending' -and $waiting -notcontains $_.id }).Count
    if ($t.state -eq 'not approved' -and $left) {
      $note = if ($waiting.Count) { " $($waiting -join ', ') depend$(if ($waiting.Count -eq 1) { 's' }) on it and can't run." } else { '' }
      $oc = Get-TaskOutcome $t   # T-052: "unfinished (built, not tested; ...)" unless the judge asked for changes
      if ($Overnight) {
        Write-Host "  overnight: $($oc.said);$note going on with the next task (it's listed in the morning report)." -ForegroundColor DarkYellow
      } else {
        $script:askNotApproved = [string]$t.id   # T-045: asked again after a restart
        Write-Status 'waiting' $null '' '' "$($oc.said)$(if ($oc.state -ne 'unfinished') { " after $($t.rounds) fix round(s)" }).$note n = go on with the next task, q = stop the queue."
        $a = (Read-Choice "`n$($oc.said).$note [n]ext task anyway / [q]uit" 'n' "$($t.id)|not-approved" $oc.said).Trim().ToLower()
        $script:askNotApproved = ''
        if ($a -ne 'n') { $script:queueStopped = "you stopped the queue after $($t.id) $(if ($oc.state -eq 'unfinished') { 'was left unfinished' } else { 'was not approved' })"; foreach ($r in $script:queueList) { if ($r.state -eq 'pending') { $r.state = 'skipped' } }; break }
      }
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
  $script:nightBase = (Git-Out @('rev-parse', '--short', 'HEAD')).Trim()
  # T-051 (D-097): the branch is only planned here (what is printed is what gets made, when the first stage, lane or queued
  # task starts: Complete-PendingBranch), so a start that stops before work leaves no empty branch; a restart the same night
  # stays on that night's branch. Strict: night work never lands on the branch the folder was on.
  $onNow = (Git-Out @('rev-parse', '--abbrev-ref', 'HEAD')).Trim()
  $plan = Get-NightBranchPlan $onNow (Get-Date) ([double](Ovn-Of 'reuseBranchHours' 12)) $script:nightBase
  $script:nightBranch = $plan.name; $script:nightBranchReused = [bool]$plan.reuse
  $script:pendingBranch = (-not $plan.reuse); $script:pendingBranchStrict = $true
  Write-Host "  branch    : $($plan.line)"
  if ($dirty) { Write-Host "  note      : $($dirty.Count) uncommitted change(s) come along onto that branch: $((($dirty | Select-Object -First 5) -join '; '))" -ForegroundColor Yellow }
  Write-Host "  runs      : $(Night-LimitText)"
  Write-Host "  stages    : interrupted after $TimeoutMin min; nudged after $($script:stallMin) min without progress, skipped if still stuck"
  Write-Host "  agents    : $(if ($script:skipPerms) { 'ALL PERMISSION CHECKS SKIPPED (claude, codex: no sandbox, antigravity)' } else { 'their normal permission modes' })"
  try { $mw = Get-StartMemoryWarning $Folder; if ($mw) { Write-Host "  memory    : $mw" -ForegroundColor Yellow } } catch {}   # T-051: a warning, not a PROBLEM
  foreach ($k in @('claude', 'codex', 'agy')) { if (-not (Get-Command $k -ErrorAction SilentlyContinue)) { $problems += "$k is not installed or not on PATH" } }
  if (Get-Command Write-TeamPreflight -ErrorAction SilentlyContinue) { $problems += @(Write-TeamPreflight) }   # T-057
  # T-040: one wait for the whole pre-flight, until you answer the start question.
  Enter-UserWait 'preflight' 'overnight pre-flight waits for you' 'Check it in the AI Relay tab and answer y to start the night.'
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
  $go = Read-Host "`nStart the overnight run? y/n [y]"
  Exit-UserWait
  if ($go -eq 'n') { Write-Status 'stopped'; Write-Host 'Not started.'; exit 0 }
  # (T-051: the branch itself is made by Complete-PendingBranch when the first stage, lane or task starts.)
  # Keep Windows from sleeping while this process runs (ES_CONTINUOUS | ES_SYSTEM_REQUIRED); ends with the process.
  try {
    Add-Type -Namespace RelayNight -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);' -ErrorAction Stop
    [void][RelayNight.Power]::SetThreadExecutionState([uint32]2147483649)
  } catch { Write-Host "  couldn't keep the PC awake: $($_.Exception.Message)" -ForegroundColor Yellow }
  $script:nightStart = Get-Date
  Write-Host "  overnight run started$(if ($script:pendingBranch) { "; its branch $($script:nightBranch) is made with the first stage" } else { " on branch $($script:nightBranch)" })." -ForegroundColor Green
}
# '## Handoffs' for the morning report (T-007): every handoff still open or queued (and why), and those this night's
# tasks closed. Nothing when the project has no handoff files.
function Get-HandoffReport($tasks) {
  $ran = @{}; foreach ($t in @($tasks)) { if ($t) { $ran[[string]$t.id] = $t } }
  $L = @()
  foreach ($h in @(Get-HandoffList $Folder)) {
    if ($h.status -eq 'done' -and -not $ran[$h.statusTask]) { continue }
    $what = if ($h.status) { $h.status } else { 'no status' }
    if ($h.statusTask) { $what += " ($($h.statusTask))" }
    if ($script:openHandoffs -and $script:openHandoffs[$h.id]) { $what += ": $($script:openHandoffs[$h.id])" }
    elseif ($h.status -eq 'queued' -and $ran[$h.statusTask]) { $what += ", its task ended '$($ran[$h.statusTask].state)'" }
    $L += "- $($h.id) $($h.title) ($($h.from) -> $($h.to)): $($what -replace '\|', '/')"
  }
  if (-not $L.Count) { return @() }
  return @('## Handoffs', '') + $L + @('')
}
# The morning report: .ai/relay/overnight-report.md (not committed).
function Write-NightReport([string]$how, [switch]$IncludeCurrentQueue) {
  if (-not $Overnight -or -not $script:nightBranch) { return }
  try {
    $L = @("# Overnight relay report: $name", '',
      $(if ($script:pendingBranch) { "- Branch: none was made: ``$($script:nightBranch)`` was planned from ``$($script:nightBase)``, but no stage, lane or task started, so the folder stays on its own branch." }
        elseif ($script:nightBranchReused) { "- Branch: ``$($script:nightBranch)`` (reused: this night's branch, made earlier; this run started from ``$($script:nightBase)``; not pushed). Review: ``git log $($script:nightBase)..$($script:nightBranch)`` (this run's commits)" }
        else { "- Branch: ``$($script:nightBranch)`` from ``$($script:nightBase)`` (not pushed). Review: ``git log $($script:nightBase)..$($script:nightBranch)``" }),
      "- Ran: $($script:nightStart.ToString('ddd dd MMM HH:mm')) to $((Get-Date).ToString('ddd dd MMM HH:mm')), cycles: $($script:cycle), ended: $how",
      "- Goal: $($script:firstGoal)", '')
    if ($script:resumes -and $script:resumes.Count) {   # T-045: the relay came back after a reboot or core restart
      $L += @($script:resumes | ForEach-Object { "- $(Format-ResumeLine $_)" }) + ''
    }
    if ($script:needsYou -and $script:needsYou.Count) {   # T-027: what waits for you comes first
      $L += '## Needs you', ''
      $L += @($script:needsYou.Values | ForEach-Object { "- $($_.task): $($_.why)" })
      $L += ''
    }
    $reportTasks = @($script:allTasks)
    if ($IncludeCurrentQueue) { $reportTasks += @($script:queueList) }
    if ($reportTasks.Count) {
      $L += '## Tasks', '', '| Task | Team | State | Verdict | Fix rounds | Agents |', '|---|---|---|---|---|---|'
      foreach ($t in $reportTasks) {
        $from = if ($t.handoff) { " (from $($t.handoff))" } else { '' }
        $state = "$($t.state)$(if ($t.why) { ": $(([string]$t.why) -replace '\|', '/')" })"
        if ([string]$t.state -eq 'not approved' -or [string]$t.state -eq 'running') {   # T-052: unfinished apart from not approved
          $oc = Get-TaskOutcome $t
          if ($oc.state -eq 'unfinished' -or $oc.state -eq 'notApproved') { $state = ($oc.text -replace '\|', '/') }
        }
        $L += "| $($t.id) $($t.title)$from | $($t.team) | $state | $($t.verdict) | $($t.rounds) | $($t.agents) |"
      }
      $L += ''
    }
    $L += Get-HandoffReport $reportTasks
    $L += '## Stages', '', '| # | Task | Role | Agent | Model | State | Min | Why this agent | Switches | Cleaned up |', '|---|---|---|---|---|---|---|---|---|---|'
    foreach ($h in $script:history) {
      $agentCell = "$($h.agent)$(if ($h.outsideChain) { ' **(outside the task''s chain)**' })"
      $L += "| $($h.n) | $($h.task) | $($h.role)$(if ($h.secondOpinion) { ' (second opinion)' }) | $agentCell | $($h.model) | $($h.state) | $($h.minutes) | $(([string]$h.reason) -replace '\|', '/') | $((@($h.switches | ForEach-Object { $_ }) -join '; ') -replace '\|', '/') | $((@($h.cleaned | ForEach-Object { $_ }) -join '; ')) |"
    }
    $changed = @($script:history | Where-Object { $_.qualityNote })   # T-018
    if ($changed.Count) { $L += '', '## Quality changes', ''; $L += @($changed | ForEach-Object { "- stage $($_.n) $($_.role): $($_.qualityNote)" }) }
    $mem = @($script:history | Where-Object { $_.cause -eq 'memory' -or $_.memoryLow })   # T-051
    if ($mem.Count) { $L += '', '## Memory', ''; $L += @($mem | ForEach-Object { "- stage $($_.n) $($_.role): $(if ($_.cause -eq 'memory') { "failed: $($_.causeText)" } else { $_.memoryLow })" }) }
    $outside = @($script:history | Where-Object { $_.outsideChain })
    if ($outside.Count) { $L += '', "**$($outside.Count) stage(s) ran on an agent outside their task's chain:** $(($outside | ForEach-Object { "stage $($_.n) $($_.role) on $($_.agent)" }) -join ', ')." }
    if (-not $script:pendingBranch) {   # (a branch never made has no commits to list)
      $L += '', '## Commits on the branch', ''
      $L += @((Git-Out @('log', '--oneline', "$($script:nightBase)..HEAD")) -split "`r?`n" | Where-Object { $_ } | ForEach-Object { "- $_" })
    }
    if ($script:fatal) { $L += '', "## Stopped by an error", '', $script:fatal }
    $p = Join-Path $relayDir 'overnight-report.md'
    [IO.File]::WriteAllText($p, ($L -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "  morning report: $p" -ForegroundColor Cyan
  } catch { Write-Host "  couldn't write the morning report: $($_.Exception.Message)" -ForegroundColor Yellow }
}
# ---------- run reports (T-035, D-063): what the people who work with the agents read; relay-report.ps1 builds them ----------
# relay-defaults.json "reports": false turns them off (default on; the relay only reads that file).
function Test-RunReports { return ([string](Default-Of 'reports' $true)).Trim() -notin @('false', 'off', 'no', '0') }
# What a report compares with at the end: plan use, HEAD and what was already uncommitted.
function Initialize-RunReport {
  $script:reportDone = $false; $script:awaitingApproval = ''; $script:queueStopped = ''; $script:runErrored = $false
  $script:reportStart = @{ queue = [bool]($Queue -or ([string]$Tasks).Trim()); plan = $null; head = ''; porc = @() }
  if (-not (Test-RunReports)) { return }
  try { $script:reportStart.plan = Get-PlanUsage } catch {}
  try { $script:reportStart.head = (Git-Out @('rev-parse', '--short', 'HEAD')).Trim(); $script:reportStart.porc = @(Get-Porcelain) } catch {}
}
function Get-ReportTaskFile([string]$id) {
  $f = if ($id) { Get-TaskFile $Folder $id } else { $null }
  if (-not $f) { return '' }
  return ".ai/$(if ($f.Directory.Parent.Name -eq 'archive') { 'archive/' })tasks/$($f.Name)"
}
# The run's tasks as the report builder takes them: a queue's entries (all cycles; the later one of an id counts), else
# the one task this run worked on.
function Get-ReportTasks([bool]$ended) {
  if ($script:reportStart.queue) {
    $byId = [ordered]@{}
    foreach ($q in (@($script:allTasks) + @($script:queueList))) { if ($q) { $byId[[string]$q.id] = $q } }
    foreach ($q in @($byId.Values)) {
      $running = ($q.state -eq 'running')
      @{ id = [string]$q.id; title = [string]$q.title; team = [string]$q.team; file = (Get-ReportTaskFile $q.id); state = [string]$q.state
         needsYou = [bool]$q.needsYou; why = [string]$q.why; unfinished = $running
         progress = [string]$q.progress; lane = [bool]$q.lane; noCheck = (Test-TaskNoCheck $q)   # T-052
         verdict = $(if ($running) { [string]$script:verdict } else { [string]$q.verdict })
         rounds = $(if ($running) { [int]$script:jobRounds } else { [int]$q.rounds })
         awaiting = [bool]($script:awaitingApproval -and $script:awaitingApproval -eq $q.id) }
    }
    return
  }
  $blocked = if ($script:job) { $script:job.blocked } else { $null }
  $id = if ($blocked) { [string]$blocked.task } else { [string](@($script:history | Where-Object { $_.task }) | Select-Object -Last 1).task }
  if (-not $id) { $id = [string](Find-RunTask) }
  $title = ''
  $file = Get-ReportTaskFile $id
  if ($file) { $title = Get-ReportTitle ([IO.File]::ReadAllText((Join-Path $Folder ($file -replace '/', '\')), [Text.Encoding]::UTF8)) $id }
  if (-not $title) { $title = [string]$script:firstGoal }
  @{ id = $id; title = $title; team = $(if ($script:runCtx) { [string]$script:runCtx.name } else { [string]$script:Team }); file = $file
     state = 'single'; needsYou = [bool]$blocked; why = $(if ($blocked) { [string]$blocked.why } else { '' }); unfinished = $ended
     verdict = [string]$script:verdict; rounds = [int]$script:jobRounds; awaiting = $false; noCheck = (Test-TaskNoCheck $null) }
}
# T-052 (D-099): does the task's team have no check role? (a finished build then reads "built, not reviewed", not "not tested")
function Test-TaskNoCheck($q) {
  try {
    $k = $null
    if ($q -and $q.kinds -and @($q.kinds.Keys).Count) { $k = $q.kinds }
    elseif ($script:runCtx -and $script:runCtx.kinds) { $k = $script:runCtx.kinds }
    else { $k = Team-Kinds }
    return (@($k.Values) -notcontains 'check')
  } catch { return $false }
}
# T-052 (D-099): what a queue task that ended without approval is, in the report's words (relay-report.ps1 Get-ReportTaskState):
# state unfinished | notApproved | done | ..., why, text ("unfinished (built, not tested; ...)", "not approved (CHANGES_REQUESTED
# after 2 fix round(s))") and said ("T-026 is unfinished (...)", "T-026 was not approved"). $ended: the run is over (a task
# still 'running' then was cut short; while the run goes it is just running).
function Get-TaskOutcome($q, [bool]$ended = $true) {
  $own = @($script:history | Where-Object { $_ -and [string]$_.task -eq [string]$q.id })
  $running = ($ended -and [string]$q.state -eq 'running')
  $s = Get-ReportTaskState @{ state = [string]$q.state; needsYou = [bool]$q.needsYou; why = [string]$q.why; verdict = [string]$q.verdict; rounds = [int]$q.rounds
                              awaiting = $false; unfinished = $running; stages = @($own | Where-Object { $_.state -ne 'not needed' }); progressStages = $own
                              progress = [string]$q.progress; lane = [bool]$q.lane; noCheck = (Test-TaskNoCheck $q) }
  $text = $(switch ($s.state) {
    'unfinished' { "unfinished ($($s.why))" }
    'notApproved' { "not approved ($($s.why))" }
    default { "$($s.state)$(if ($s.why) { " ($($s.why))" })" } })
  $said = $(if ($s.state -eq 'unfinished') { "$($q.id) is unfinished ($($s.why))" } else { "$($q.id) was not approved" })
  return @{ state = $s.state; why = $s.why; text = $text; said = $said }
}
# T-052: status.json `queueOutcomes` = { "<id>": { state, text } } for the queue entries that ended without approval ('not
# approved' ones, and at the run's end the ones still 'running'): the panel shows unfinished apart from not approved.
function Get-QueueOutcomes([string]$state) {
  $m = [ordered]@{}
  try {
    $ended = ($state -eq 'finished' -or $state -eq 'stopped')
    foreach ($q in @($script:queueList)) {
      if (-not $q) { continue }
      if ([string]$q.state -eq 'not approved' -or ($ended -and [string]$q.state -eq 'running')) {
        $o = Get-TaskOutcome $q $ended
        $m[[string]$q.id] = [ordered]@{ state = [string]$o.state; text = [string]$o.text }
      }
    }
  } catch {}
  return $m
}
# T-052 (D-099): which tasks of this run are left, in queue order (relay-report.ps1 Get-CarryOn), for the console summary and
# 'relay resume'; $null when it can't be worked out. $ended: the run was stopped or failed (a single run's task then counts
# as unfinished when it has no verdict).
function Get-RunCarryOn([bool]$ended) {
  try {
    $stages = @($script:history | Where-Object { $_ })
    $single = -not $script:reportStart.queue
    $rows = @()
    foreach ($t in @(Get-ReportTasks $ended)) {
      $s = Get-ReportTaskStateFor $t $stages $single
      $rows += @{ id = [string]$t.id; state = [string]$s.state }
    }
    return (Get-CarryOn $rows)
  } catch { return $null }
}
# T-036 (D-063): the day's roll-up across every project (tools/daily-rollup.ps1), right after a run's report. A separate
# process, so nothing in it can change how the run ended: a failure prints one line.
function Invoke-RunRollup {
  try {
    $tool = Join-Path $script:relayHome 'tools\daily-rollup.ps1'
    if (-not (Test-Path -LiteralPath $tool)) { return }
    $r = Invoke-Native 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $tool, '-Quiet', '-UsageDir', $script:usageDir) 120
    if ($r.Code -ne 0) {
      $msg = @((([string]$r.Err) + "`n" + ([string]$r.Out)) -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -First 1
      Write-Host "  couldn't write the day's roll-up: $msg" -ForegroundColor Yellow
    }
  } catch { Write-Host "  couldn't write the day's roll-up: $($_.Exception.Message)" -ForegroundColor Yellow }
}
# Called on every path that ends a run (finished, stopped, error, interrupted); writes once, and only when a stage ran.
# It never changes how the run ends: any problem is printed and nothing else. Nothing goes to the pipeline.
function Complete-RunReport([string]$stopped = '', [string]$errorText = '') {
  if ($script:reportDone -or $Explain -or $Cleanup -or $CarryOn -or -not $script:reportStart) { return }
  if (Get-Command Get-RunCarryOn -ErrorAction SilentlyContinue) { $script:carryOnRun = Get-RunCarryOn ([bool]($stopped -or $errorText)) }   # T-052: what the console summary says about carrying on
  try {
    $stages = @($script:history | Where-Object { $_ -and $_.state -ne 'not needed' })
    if (-not $stages.Count) { return }
    $script:reportDone = $true
    if (-not (Test-RunReports)) { return }
    $isGit = ((Git-Out @('rev-parse', '--is-inside-work-tree')).Trim() -eq 'true')
    $branch = ''; $head = ''; $commits = ''; $new = @(); $older = 0; $planEnd = $null
    try { $planEnd = Get-PlanUsage } catch {}
    if ($isGit) {
      $head = (Git-Out @('rev-parse', '--short', 'HEAD')).Trim()
      if ($head) { $branch = (Git-Out @('rev-parse', '--abbrev-ref', 'HEAD')).Trim() }
      if ($script:reportStart.head -and $head -ne $script:reportStart.head) {
        $count = (Git-Out @('rev-list', '--count', "$($script:reportStart.head)..HEAD")).Trim()
        if ($count) { $commits = "$count commit(s)" }
      }
      $mine = { param($p) $p -notlike '.ai/relay/*' -and $p -notlike '.ai/reports/*' }
      $new = @(Get-StagePaths (Get-Date) $script:reportStart.porc | Where-Object { & $mine $_ })
      $older = @(@($script:reportStart.porc) | Where-Object { $_.Length -gt 3 -and (& $mine (Porc-Path $_)) }).Count
    }
    $night = ''
    if ($Overnight -and $script:nightBranch -and (Test-Path -LiteralPath (Join-Path $relayDir 'overnight-report.md'))) { $night = '.ai/relay/overnight-report.md' }
    # (Not $name: this runs from deep inside a stage too, where a caller's local would be read.)
    $run = @{ project = (Split-Path $Folder -Leaf); goal = [string]$script:firstGoal; start = $script:relayStart; end = (Get-Date); hide = $false
              runTeam = $(if ($script:runCtx) { [string]$script:runCtx.name } else { [string]$script:Team })
              stopped = $stopped; error = $errorText; single = (-not $script:reportStart.queue)
              tasks = @(Get-ReportTasks ([bool]($stopped -or $errorText))); stages = $stages
              planStart = $script:reportStart.plan; planEnd = $planEnd; uncommitted = $new; uncommittedBefore = $older
              branch = $branch; base = [string]$script:reportStart.head; head = $head; commits = $commits; nightReport = $night
              stillWorking = @($script:stillWorking) }   # T-051
    if ($script:resumes) {   # T-045
      $run.resumes = @($script:resumes | Where-Object { $_ } | ForEach-Object {
        [ordered]@{ at = [string]$_.at; downMin = [int]$_.downMin; stage = [int]$_.stage; how = [string]$_.how; text = (Format-ResumeLine $_) } })
    }
    if ($script:laneRecs -and $script:laneRecs.Count -and (Get-Command Format-LaneReport -ErrorAction SilentlyContinue)) { $run.lanes = @(Format-LaneReport @($script:laneRecs)) }   # T-047
    # Check the uncut report in memory: the display cuts can hide part of a match, and the file check skips large files.
    # Scan the JSON-only restart fields before serialization can escape their quotes.
    $check = {
      param($rows)
      $texts = @($rows | ForEach-Object { $_.header; $_.block; $_.json.resumes | ForEach-Object { $_.at; $_.how } })
      return (Find-Secrets @() -texts $texts)
    }
    $run.hide = [bool](& $check @(New-RunReports $run -NoCut))
    $reports = @(New-RunReports $run)
    if ($run.hide) {
      $metadataMatch = & $check $reports
      if ($metadataMatch) {
        Write-Host "  run report: no report was written. Metadata matched a secret rule ($($metadataMatch -join ', '))." -ForegroundColor Yellow
        return
      }
      Write-Host '  run report: a text of this run looks like a secret, so the report quotes none of them.' -ForegroundColor Yellow
    }
    $written = @(Save-RunReports $Folder $reports)
    foreach ($r in $reports) { Write-Host "  run report: $($r.file)" -ForegroundColor Cyan }
    if ($night) {   # the detailed overnight report names the new one(s)
      try {
        $links = (@('', '', '## Run reports', '') + @($reports | ForEach-Object { "- $($_.file)" })) -join "`r`n"
        [IO.File]::AppendAllText((Join-Path $relayDir 'overnight-report.md'), $links, (New-Object System.Text.UTF8Encoding($false)))
      } catch {}
    }
    $why = if (-not $isGit) { 'not a git repository' }
           else { Save-HandoffFiles $written "[ai-relay] report $($run.end.ToString('yyyy-MM-dd')) $((@($reports | ForEach-Object { $_.team })) -join ', ')" }
    if ($why) { Write-Host "  run report not committed ($why); the files stay in .ai/reports/." -ForegroundColor DarkYellow }
    if ($written.Count) { Invoke-RunRollup }   # T-036: the day's roll-up (usage/daily); never changes the run's result
  } catch { Write-Host "  couldn't write the run report: $($_.Exception.Message)" -ForegroundColor Yellow }
}
$script:queueHeld = $false
$script:allTasks = New-Object System.Collections.ArrayList
$script:cycle = 1
$script:firstGoal = $goalText
# T-045 (D-085): a resumed run is restored from run.json; what can't be restored ends the run the D-039 way.
$script:checkpointOn = $false; $script:runEnded = $false; $script:stageCtx = $null; $script:cursor = $null; $script:cursorPhase = 'single'
if ($ResumeFrom) {
  try { Restore-RunState } catch { $script:resumeFail = "its saved state can't be used: $($_.Exception.Message)" }
  if ($script:resumeFail) { Exit-Unrestorable $script:resumeFail }
} elseif ($LaneOf) {
  # T-047: a lane does none of the run's own steps (no report, no pre-flight, no night branch): the run relay did them.
  $script:nightStart = Get-Date; $script:nightBranch = ''; $script:nightBase = ''
} else {
  # T-051 (D-097): a task id with no task file stops the run here, before the overnight pre-flight question, before a
  # queue's approval and before the run report starts (an agent-started run was already checked before its tab opened).
  if ($Tasks.Trim()) { $badIds = Test-QueuedTaskIds $Folder (Format-TaskIds $Tasks); if ($badIds) { throw $badIds } }
  Initialize-RunReport
  if ($Overnight) { Start-Overnight }
  $lacks = $(if ($Queue -or $Tasks.Trim()) { '' } else { Confirm-PlainRunTeam })   # T-057: a queue checks each task's team
  if ($lacks) {
    Write-Status 'stopped' $null '' '' $lacks
    Write-Host $lacks -ForegroundColor Yellow
    if ($Overnight) { Write-NightReport $lacks }
    Complete-RunReport $lacks
    Show-Summary
    exit 0
  }
}
# D-036: Codex would still stop at its "trust this folder?" question; as overnight runs do, the folder is marked trusted.
if ($script:daySkip -and -not $LaneOf -and -not (Codex-Trusts $Folder)) {   # (a lane: the run relay owns trust, T-048)
  Add-Content -Path (Join-Path $HOME '.codex\config.toml') -Value "`n[projects.'$($Folder.TrimEnd('\'))']`ntrust_level = `"trusted`"" -Encoding UTF8
  Write-Host '  marked this folder trusted in Codex, so Codex stages do not stop at its trust question.' -ForegroundColor DarkGray
}

# T-050 (D-089): stages on a machine. Nothing happens unless the machines setting lists one: each is checked once (read-only),
# a machine that is not ready is not used by this run (one line says why). A lane child (-LaneMachine) trusts its run relay.
$script:rmtLane = [string]$LaneMachine   # (not $script:laneMachine: that is the parameter itself, names are case-insensitive)
$script:machineRun = @(Get-MachineSettings)
$script:machineOk = @{}
if ($script:machineRun.Count) {
  foreach ($mline in @(Initialize-RemoteMachines $Folder $script:machineRun)) {
    Write-Host "  $mline." -ForegroundColor DarkCyan
    if ($mline -match 'is not used in this run') { Notify-User "$(Split-Path $Folder -Leaf): a machine is not used" $mline 'info' '' -Kind 'info' }
  }
}
# T-045: from here on the run is saved (.ai/relay/run.json, written by Write-Status) and its tab can bring it back.
$script:runId = $(if ($ResumeFrom -and $script:resumeCp) { [string]$script:resumeCp.runId } else { [guid]::NewGuid().ToString('N').Substring(0, 12) })
$script:runArgs = Get-RunArgs -Effective
$script:checkpointOn = $true
[void](Test-ShuttingDown)   # R1: its check is compiled now (Add-Type), not first at the run's end, maybe while Windows shuts down
Save-RunCheckpoint
Set-RelayResume $PSCommandPath
if ($ResumeFrom) { Confirm-ResumeRecorded }

# Every way a run ends writes its report once (T-035): the calls below, Check-Controls (STOP), the stage and queue
# questions' 'q', the trap (an error) and the 'finally' here (Ctrl+C).
try {
if ($Queue -or $Tasks.Trim()) {
  # Overnight: after a queue, plan the next one from STATE's Next list, until the time or cycle limit.
  $cycle = 0
  if ($script:resuming -and $script:resumeCycle -gt 1) { $cycle = $script:resumeCycle - 1 }   # T-045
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
      if ($Overnight -and $cycle -gt 1) {
        $why = $_.Exception.Message
        Write-Host "  no further tasks to run: $why" -ForegroundColor DarkYellow
        # T-035: an error in the middle of a task belongs in the run report.
        if (@($script:queueList | Where-Object { $_.state -eq 'running' }).Count) { $script:queueStopped = "overnight cycle $cycle ended: $why" }
        break
      }
      throw
    }
    foreach ($t in $script:queueList) { [void]$script:allTasks.Add($t) }
    if ($script:queueHeld) {
      $why = "Stopped at the overnight cutoff while $($script:currentTask) still awaited approval."
      Write-Status 'stopped' $null '' '' $why
      Write-NightReport $why
      Write-Host $why -ForegroundColor Yellow
      Complete-RunEnd
      Complete-RunReport "the overnight cutoff came while $($script:currentTask) awaited approval"
      Show-Summary
      exit 0
    }
    if ($LaneOf -or -not $Overnight -or ($MaxCycles -gt 0 -and $cycle -ge $MaxCycles) -or (Get-Date) -ge $script:untilAt) { break }   # (a lane works its one task: no next cycle, T-047)
    if (-not @($first | Where-Object { Role-Has $_.Role 'queuePlanner' })) { break }   # no planner to plan more
  }
  if ($LaneOf) {
    # T-047: a lane tells the run relay how its task ended (a file in its worktree) and leaves: no notice, no report, no
    # summary of its own (the run relay merges it, or keeps it, and reports).
    Write-Host "`n== Lane $Lane finished ==" -ForegroundColor Cyan
    Write-Status 'finished'
    Complete-RunEnd
    Write-LaneResult
    Close-OwnRelayTab $true
    exit 0
  }
  Write-Host "`n== Queue finished ==" -ForegroundColor Cyan
  Write-Status 'finished'
  Complete-RunEnd   # D-039: finished stage tabs don't pile up (T-051: one end step)
  $doneN = @($script:allTasks | Where-Object { $_.state -eq 'done' }).Count
  Notify-User "$name`: queue finished" "$doneN of $(@($script:allTasks).Count) task(s) done." $(if ($doneN -eq @($script:allTasks).Count) { 'success' } else { 'warning' }) ([string]$env:HC_TERMINAL_ID) -Kind 'info'
  foreach ($t in $script:allTasks) {
    $tag = if ($t.team -and $script:runCtx -and $t.team -ne $script:runCtx.name) { "   [team $($t.team)]" } else { '' }
    Write-Host ("  {0,-8} {1,-13} {2}{3}" -f $t.id, $t.state, $t.title, $tag) -ForegroundColor $(if ($t.state -eq 'done') { 'Green' } else { 'Yellow' })
    if ($t.state -eq 'blocked') { Write-Host "           $($t.why)" -ForegroundColor Red }
  }
  if ($script:openHandoffs) { foreach ($id in @($script:openHandoffs.Keys)) { Write-Host "  handoff $id still open: $($script:openHandoffs[$id])" -ForegroundColor Yellow } }
  Write-NightReport 'finished'
  Complete-RunReport $script:queueStopped
  Show-Summary
  Close-OwnRelayTab $true   # D-048: an overnight or queue run leaves nothing running
  exit 0
}

$script:cursorPhase = 'single'
if (Get-Command Show-LanesQueueOnly -ErrorAction SilentlyContinue) { Show-LanesQueueOnly }   # T-047 N4: lanes > 1 need a queue: said once (a suite that runs this block alone has no lanes)
$null = Run-Job $first $loopStages '' ''
$round = $script:jobRounds
Write-NightReport 'finished'

Write-Host "`n== Relay finished$(if ($script:job.blocked) { ': BLOCKED' }) ==" -ForegroundColor Cyan
Write-Status 'finished'
Complete-RunEnd   # D-039: finished stage tabs don't pile up (T-051: one end step)
if ($script:job.blocked) {   # T-027: you were told when it happened; no second notification
  Write-Host "BLOCKED: $($script:job.blocked.task) needs you: $($script:job.blocked.why). Do it, set its status back, then start the relay again." -ForegroundColor Magenta
} else {
  Notify-User "$name`: relay finished" $(if ($script:verdict -eq 'APPROVED') { "$($script:judgeRole) approved after $round fix round(s)." }
    elseif ($script:verdict) { "Still CHANGES_REQUESTED after $round fix round(s): see .ai/HANDOFF.md." } else { 'All stages done.' }) `
    $(if ($script:verdict -and $script:verdict -ne 'APPROVED') { 'warning' } else { 'success' }) ([string]$env:HC_TERMINAL_ID) -Kind 'info'
}
if ($script:verdict -eq 'APPROVED') { Write-Host "Verdict ($($script:judgeRole)): APPROVED" -ForegroundColor Green }
elseif ($script:verdict) { Write-Host "Verdict ($($script:judgeRole)): CHANGES_REQUESTED after $round fix round(s). See .ai/HANDOFF.md to decide what's next." -ForegroundColor Yellow }
Complete-RunReport
Show-Summary
} catch { $script:runErrored = $true; throw }
finally { try { Sync-RelayState 'stopped' } catch {}
  if (-not $script:keepResume) { try { Complete-RunEnd } catch {} }   # T-051 (a no-op when a path above ran it)
  if (-not $script:runErrored) { Complete-RunReport 'the relay was interrupted' }
  try { Remove-RelayPause } catch {}   # T-051
  # T-045: the lock only. The resume command is never cleared here (a console close must not): the core drops it by
  # itself once this process has ended (Ctrl+C).
  try { Close-RunLock } catch {} }
Close-OwnRelayTab ([bool]$Overnight)   # D-048: an overnight run (also one made overnight) leaves nothing running
