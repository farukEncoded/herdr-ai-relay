# relay-config.ps1 - one way to read every relay setting, and to check the settings files (T-038, D-046, D-063).
# Dot-sourced by ai-relay.ps1 right after relay-teams.ps1; also by tests/. Functions only: loading this file does
# nothing by itself. Nothing in this file writes anything: 'set', 'unset', 'diff' and 'undo' are in
# relay-config-write.ps1 (T-039), which checks its changes with the validators here.
#
# Scopes: relay-defaults.json (this computer) | -Project: <project>\.ai\relay-profile.json |
#         team.<name>.*: that team's team.json (a pack) | plans.*: subscriptions.json
# A context says where they are: @{ home = <protocol folder>; folder = <project folder, or ''> }.
# Needs relay-select.ps1 (Merge-Quality, Merge-RoleKinds, Parse-Chain, ...) and relay-teams.ps1 (packs).
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

function New-ConfigContext([string]$homeDir, [string]$folder) {
  return @{ home = $(if ($homeDir) { $homeDir } else { $PSScriptRoot }); folder = $folder }
}

# ---------- the files ----------
function Get-ConfigPath($ctx, [string]$file) {
  # ctx.files: a copy to read in place of the real file (what a change would give, before it is written).
  if ($ctx.files -and $ctx.files.ContainsKey($file)) { return [string]$ctx.files[$file] }
  switch ($file) {
    'defaults' { return (Join-Path $ctx.home 'relay-defaults.json') }
    'plans'    { return (Join-Path $ctx.home 'subscriptions.json') }
    'project'  { if (-not $ctx.folder) { return '' }; return (Join-Path $ctx.folder '.ai\relay-profile.json') }
  }
  return ''
}

# @{ path; exists; json; error }. A missing file is not an error: the built-in defaults apply.
function Read-ConfigFile([string]$path) {
  $r = @{ path = $path; exists = $false; json = $null; error = '' }
  if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $r }
  $r.exists = $true
  try { $r.json = Read-JsonUtf8 $path } catch { $r.error = $_.Exception.Message }
  return $r
}

# ---------- the catalog ----------
# One entry per documented key. 'src' says what reads it (the engine function or call), so the list can be checked
# against the code; tests/relay-config.tests.ps1 fails when an accessor in the engine has no entry here.
# A <word> segment stands for any one name. Types: string, text, int, number, bool, enum, list, object, and the
# special ones Test-ConfigValue knows. 'object' = a map the file may fill freely.
function New-ConfigEntry([string]$file, [string]$key, [string]$type, $default, [string]$help, [string]$src, $values = $null) {
  return [pscustomobject]@{ file = $file; key = $key; type = $type; default = $default; help = $help; src = $src; values = $values; segs = @($key -split '\.') }
}

function Get-ConfigCatalog {
  if ($script:configCatalog) { return $script:configCatalog }
  $c = New-Object System.Collections.ArrayList
  $d = { param($key, $type, $default, $help, $src, $values) [void]$c.Add((New-ConfigEntry 'defaults' $key $type $default $help $src $values)) }

  # ---- relay-defaults.json (sources: ai-relay.ps1 Default-Of and its section readers; the file's _help texts) ----
  & $d 'team' 'string' 'coding' 'The team that runs when you name none.' "Default-Of 'team'"
  & $d 'teams' 'teams' $null 'Your team overrides: <name> -> role list, or { roles?, quality? }. Wins over a pack of the same name.' "Default-Of 'teams'"
  & $d 'teams.<team>.roles' 'roles' $null 'The team''s roles in order (role, kind, agent, effort, once, judge, job).' 'Get-Team'
  & $d 'teams.<team>.quality' 'quality' $null 'This team''s own Quality map; laid over the pack''s and the global one.' 'Get-Team'
  & $d 'teams.<team>.quality.default' 'enum' $null 'This team''s Quality level when neither the task nor -Quality names one.' 'Resolve-QualityLevel' @('standard', 'high', 'max')
  & $d 'roles' 'agentMap' $null 'Old form: role -> agent for the coding team only (prefer teams.coding).' "Default-Of 'roles'"
  & $d 'strengths' 'object' $null 'agent -> what it is good at; the queue planner reads it.' "Default-Of 'strengths'"
  & $d 'maxRounds' 'int' 3 'Fix rounds at most when the judge asks for changes (0 = none).' "Default-Of 'maxRounds'"
  & $d 'timeoutMin' 'int' 60 'Minutes per stage before the relay asks you what to do.' "Default-Of 'timeoutMin'"
  & $d 'effort' 'effortSpec' 'recommended' '"recommended", "none" or "role=level,...".' "Default-Of 'effort'"
  & $d 'model' 'modelSpec' 'default' '"default" or "role=name,...".' "Default-Of 'model'"
  & $d 'askEachRound' 'bool' $true 'The interactive setup''s default for "ask before each fix round".' "Default-Of 'askEachRound'"
  & $d 'quality' 'quality' $null 'Quality levels (D-043): default level, the escalate switch, and the level table.' "Default-Of 'quality'"
  & $d 'quality.default' 'enum' 'high' 'Quality level when neither the task, -Quality nor the team names one.' 'Merge-Quality' @('standard', 'high', 'max')
  & $d 'quality.escalate' 'bool' $true 'A failed round raises the next fix round''s build and judge one level.' 'Get-QualityEscalate'
  & $d 'quality.levels' 'object' $null 'level -> kind (plan, build, check, judge) -> chain, effortShift, secondOpinion[Spec].' 'Merge-Quality'
  & $d 'roleKinds' 'object' $null 'kind -> capabilities, over the built-in table (docs/teams.md).' "Default-Of 'roleKinds'"
  & $d 'selectionLabels' 'boolOrMap' $null 'Does a team get the code task kinds? true/false, or team -> true/false (default: coding only).' "Default-Of 'selectionLabels'"
  & $d 'reports' 'onOff' $true 'Write run reports to a project''s .ai/reports/.' "Default-Of 'reports'"
  & $d 'notifications.digestMinutes' 'int' 30 'The panel shows updates that need nothing from you as one digest, at most this often (minutes).' 'ai-project lib.js noticeSettings'
  & $d 'notifications.quiet' 'bool' $false 'No digest toasts: only what needs you, and errors (the recent list still fills).' 'ai-project lib.js noticeSettings'
  & $d 'codexApproveForMe' 'bool' $true 'Start Codex with --approve-for-me.' "Default-Of 'codexApproveForMe'"
  & $d 'codexWindowsSandbox' 'string' 'mxc' 'Codex''s Windows sandbox; "none" leaves the flag out.' "Default-Of 'codexWindowsSandbox'"
  & $d 'closeDoneTabs' 'closeDone' $true 'When finished stage tabs close: true or "stage", "run", false or "off".' "Default-Of 'closeDoneTabs'"
  & $d 'closeDoneGraceSeconds' 'int' 20 'Seconds a done agent gets to settle before its tab closes.' "Default-Of 'closeDoneGraceSeconds'"
  & $d 'closeOldRelayTabs' 'bool' $true 'A new relay closes this project''s finished AI Relay tabs.' "Default-Of 'closeOldRelayTabs'"
  & $d 'closeRelayTab' 'enum' 'overnight' 'When a finished relay closes its own tab.' "Default-Of 'closeRelayTab'" @('overnight', 'always', 'never', 'off', 'false', 'no')
  & $d 'endAgentsAfterDone' 'list' @('opencode') 'Agents the relay ends itself once their stage is done.' "Default-Of 'endAgentsAfterDone'"
  & $d 'opencodeDoneGraceSeconds' 'int' 30 'Seconds OpenCode gets to quit after its stage is done.' "Default-Of 'opencodeDoneGraceSeconds'"
  & $d 'stageResume' 'bool' $true 'Claude and Codex stage terminals come back on their session after a reboot or core restart.' "Default-Of 'stageResume'"
  & $d 'stageTemp' 'bool' $true "A Claude stage started through bin/agent-stage.ps1 gets its own temp folder (CLAUDE_CODE_TMPDIR under %TEMP%\ai-relay-stages), removed when the stage is over, by 'relay cleanup' and at a new start. false: Claude's own temp folders, nothing removed (as before T-052)." "Default-Of 'stageTemp'"
  & $d 'memoryWarnGB' 'number' 6 'A relay start warns when free memory is below this many GB (the overnight pre-flight, a daytime start, an agent-started relay). 0 = no memory warning. T-051.' "Default-Of 'memoryWarnGB'"
  & $d 'memoryWarnOtherRelays' 'bool' $true 'A relay start warns when a relay of another project is running (two at once have run this PC out of memory). false = no such warning. T-051.' "Default-Of 'memoryWarnOtherRelays'"
  & $d 'runResume' 'bool' $true "The relay's own tab comes back after a reboot or core restart and carries the run on. false: the run ends with the restart." "Default-Of 'runResume'"
  # T-064 (D-106): a stage that stops on a temporary error is told to continue.
  & $d 'transientRetry.enabled' 'bool' $true 'A stage whose agent stops on a temporary error (overloaded, 5xx, network, timeout; 429 for Claude and Codex) is told to continue by the relay. false: only the stall watchdog acts.' 'Get-TransientRetry'
  & $d 'transientRetry.delaysMin' 'numberList' @(1, 2, 5, 10, 15) 'Minutes to wait before each retry; more tries than entries repeat the last one.' 'Get-TransientRetry'
  & $d 'transientRetry.maxTries' 'int' 5 'Retries in a row before the relay stops and tells you (needs you). 0 = only the notice.' 'Get-TransientRetry'
  & $d 'transientRetry.resetAfterMin' 'number' 10 'Minutes the agent must work without a new error before the retries count from 0 again.' 'Get-TransientRetry'
  & $d 'transientRetry.text' 'string' 'continue' 'What the relay types into the agent.' 'Get-TransientRetry'
  & $d 'lanes' 'int' 1 'Tasks that run at once in a queue run (1-8): each in its own git worktree and branch, with its own relay; approved ones merge back one at a time. 1 = one task at a time. -Lanes N on a run wins.' "Default-Of 'lanes'"
  & $d 'lanesSpread' 'bool' $true 'In a lane, a stage starts on the next chain member whose plan no other lane is using now (e.g. Codex while another lane runs on Claude). false: the chain order is kept.' "Default-Of 'lanesSpread'"
  & $d 'teamCheck' 'enum' 'block' "Before a run, check that this computer has what each team declares (team.json requires; relay team check). block: a plain run asks, a queued task of a failing team is blocked; warn: say so and run; off: no check." "Default-Of 'teamCheck'" @('block', 'warn', 'off')
  & $d 'lanesRamFloorGB' 'number' 3 'A new lane waits while less than this much RAM (GB) is free. RELAY_LANES_RAM_FLOOR_GB overrides it for one process.' "Default-Of 'lanesRamFloorGB'"
  & $d 'machines' 'machines' $null 'Other computers added to Herdr (hc machine add) that may take relay work: a list of { name (as in hc machine ls), may ("lanes" or "roles"), roles (with may "roles": e.g. ["tester"]), maxLanes (1-8), repoPath (its own clone of the project) }. A lane (may lanes) or a stage of a listed role (may roles) runs its agent there and its commits come back; relay machine check says whether one is ready. docs/machines.md.' 'relay-machines.ps1 Get-MachineSettings'

  & $d 'permissions.skipProjects' 'list' @() 'Projects whose daytime relays skip permission checks (names, paths, or "all"). D-036.' "Default-Of 'permissions'"

  & $d 'overnight.skipPermissions' 'bool' $true 'Overnight agents run without permission checks.' "Ovn-Of 'skipPermissions'"
  & $d 'overnight.until' 'until' '07:00' 'No new task after this time ("08:00"), or "done".' "Ovn-Of 'until'"
  & $d 'overnight.maxCycles' 'int' 3 'Plan-and-run cycles at most in queue mode (0 = no limit).' "Ovn-Of 'maxCycles'"
  & $d 'overnight.stallMinutes' 'int' 30 'No progress for this long: nudge, then skip.' "Ovn-Of 'stallMinutes'"
  & $d 'overnight.maxStageMinutes' 'int' 180 'A stage is interrupted after this long.' "Ovn-Of 'maxStageMinutes'"
  & $d 'overnight.reuseBranchHours' 'number' 12 'A night run started on a relay/overnight-* branch made less than this many hours ago stays on it (a restart the same night keeps one branch). 0 = always a new branch. T-051.' "Ovn-Of 'reuseBranchHours'"

  & $d 'fallback.enabled' 'bool' $true 'Switch model or agent when a plan quota runs out (false: only wait).' "Fb-Of 'enabled'"
  & $d 'fallback.waitMinutes' 'int' 20 'A limit that resets within this many minutes is waited out.' "Fb-Of 'waitMinutes'"
  & $d 'fallback.maxWaitMinutes' 'int' 30 'No stage waits longer for one quota reset, then it switches.' "Fb-Of 'maxWaitMinutes'"
  & $d 'fallback.quotaWaitMaxMinutes' 'int' 60 'A stage waits for quota at most this long in all.' "Fb-Of 'quotaWaitMaxMinutes'"
  & $d 'fallback.unknownResetRecheckMinutes' 'int' 10 'When a reset time is unknown: look again after this.' "Fb-Of 'unknownResetRecheckMinutes'"
  & $d 'fallback.models' 'object' $null 'agent -> its model chain, best first.' "Fb-Of 'models'"
  & $d 'fallback.models.<agent>' 'list' $null 'That agent''s model chain, best first (short names).' "Fb-Of 'models'"
  & $d 'fallback.basicModels' 'list' @('gpt-oss') 'Models that may only test.' "Fb-Of 'basicModels'"
  & $d 'fallback.agents' 'agentList' @('codex', 'claude', 'antigravity') 'Who takes over a stage, in order.' "Fb-Of 'agents'"
  & $d 'fallback.lowerEffortAtPercent' 'number' 85 'At this plan use, some roles start one effort step lower.' "Fb-Of 'lowerEffortAtPercent'"
  & $d 'fallback.lowerEffortRoles' 'list' @('tester', 'reviewer') 'The roles that may start lower.' "Fb-Of 'lowerEffortRoles'"
  & $d 'fallback.claudeReservePercent' 'number' 75 'Share of Claude''s 5-hour limit relay stages may use.' "Fb-Of 'claudeReservePercent'"
  & $d 'fallback.judgeClaudePercent' 'number' 90 'The same for the judge.' "Fb-Of 'judgeClaudePercent'"
  & $d 'fallback.predict' 'bool' $true 'Skip an agent whose plan probably cannot finish the stage.' "Fb-Of 'predict'"
  & $d 'fallback.allOut' 'enum' 'free-models' 'Every agent and the paid budget out: go on with free models, or wait.' "Fb-Of 'allOut'" @('free-models', 'wait')

  & $d 'opencode.models' 'object' $null 'role -> OpenRouter model ids, best first.' "Oc-Of 'models'"
  & $d 'opencode.models.<role>' 'list' $null 'That role''s OpenRouter model ids, best first.' "Oc-Of 'models'"
  & $d 'opencode.freeModelProjects' 'list' @('all') 'Projects that may use free models (their providers may keep prompts), or "all".' "Oc-Of 'freeModelProjects'"
  & $d 'opencode.budgetStopPercent' 'number' 90 'Paid models stop at this share of the OpenRouter key''s limit.' "Oc-Of 'budgetStopPercent'"
  & $d 'opencode.budgetPace' 'enum' 'weekly' 'How the monthly limit is paced.' "Oc-Of 'budgetPace'" @('weekly', 'daily', 'none')

  & $d 'scout.autoPromoteRoles' 'list' @('tester') 'Roles whose model list the scout may change itself.' 'tools/model-scout.mjs'
  & $d 'scout.minMargin' 'number' 5 'Points a challenger model must lead by.' 'tools/model-scout.mjs'
  & $d 'scout.goodEnough' 'number' $null 'A measured first choice at or above this gets no paid challengers.' 'tools/model-scout.mjs'
  & $d 'scout.trialEvery' 'int' 5 '1 in this many tester stages tries the scout''s trial model.' "Default-Of 'scout'"
  & $d 'scout.paidBenchCapUsd' 'number' 0.25 'Most a paid benchmark stage may cost.' 'tools/model-bench.ps1'
  & $d 'scout.maxPaidBenchPerWeek' 'int' 2 'Paid models measured a week.' 'tools/model-scout.mjs'
  & $d 'scout.sourceMaxAgeDays' 'int' 180 'Older sources are skipped.' 'tools/model-scout.mjs'
  & $d 'scout.maxOutPricePerM' 'number' 3 'Highest output price per 1M tokens of a candidate.' 'tools/model-scout.mjs'
  & $d 'scout.minContext' 'int' 128000 'Smallest context of a candidate.' 'tools/model-scout.mjs'

  & $d 'selection.profile' 'string' 'team' 'The global profile ("team" = the team''s agents).' "Sel-Of 'profile'"
  & $d 'selection.agentModels' 'object' $null 'agent -> role -> the model it gets when no level names one.' "Sel-Of 'agentModels'"
  & $d 'selection.catalog' 'object' $null 'agent -> short name -> { id, in, out, use }: the version behind each name.' "Sel-Of 'catalog'"
  & $d 'selection.dominated' 'list' @() 'Versions used only when named, with a warning.' "Sel-Of 'dominated'"
  & $d 'selection.valueNotes' 'string' $null 'Model value notes the planner reads.' "Sel-Of 'valueNotes'"
  & $d 'selection.profiles' 'profiles' $null 'Named role sets: role -> chain; "extends" builds on another.' "Sel-Of 'profiles'"
  & $d 'selection.projectTypes' 'object' $null 'Project types the planner may name: use, profile, typical, budget.' "Sel-Of 'projectTypes'"
  & $d 'selection.kinds' 'kinds' $null 'Task kind -> role chains.' "Sel-Of 'kinds'"
  & $d 'selection.risk' 'riskMap' $null 'Risk level -> role chains laid over the kind.' 'Kind-Profile'
  & $d 'selection.size' 'object' $null 'Task size -> { executorEffort }.' 'Kind-Profile'
  & $d 'selection.refiner' 'object' $null 'The task refiner: when (sizes, risks), use, job.' "Sel-Of 'refiner'"
  & $d 'selection.refiner.use' 'chain' $null 'Who refines.' "Sel-Of 'refiner'"
  & $d 'selection.planner' 'object' $null 'bigEffort: the planner''s effort on big or risky projects.' "Sel-Of 'planner'"
  & $d 'selection.explore' 'object' $null '1 in "every" low-risk tasks tries a cheaper model: every, roles, floor.' "Sel-Of 'explore'"
  & $d 'selection.tuner' 'object' $null 'The daily tuner: days, ignoreProjects, minSamples, demoteRate, margin.' 'tools/selection-tuner.ps1'
  & $d 'selection.stepDown' 'object' $null 'Small re-checks step one model down: roles, maxChangedLines, ladders, floor.' "Sel-Of 'stepDown'"
  & $d 'selection.escalate' 'object' $null 'role -> chain after it passed work the judge then failed.' "Sel-Of 'escalate'"
  & $d 'selection.budget.runCapUsd' 'number' 3.0 'OpenRouter money per run.' "Sel-Of 'budget'"
  & $d 'selection.budget.stageCapUsd' 'number' 1.5 'OpenRouter money per stage.' "Sel-Of 'budget'"
  & $d 'selection.typicalTokens' 'object' $null 'role -> tokens, for cost estimates before a model has history.' "Sel-Of 'typicalTokens'"
  & $d 'selection.watchdog.stallMinutes' 'object' $null '"default" and role -> minutes without change before a nudge.' "Sel-Of 'watchdog'"
  & $d 'selection.skipExecutorWhenDone' 'bool' $true 'Skip the executor when the task''s work is already committed.' "Sel-Of 'skipExecutorWhenDone'"
  & $d 'selection.commitNudgeRoles' 'list' @('executor') 'Roles reminded to commit.' "Sel-Of 'commitNudgeRoles'"
  & $d 'selection.keepAwake' 'bool' $true 'Keep the PC awake while a relay runs.' "Sel-Of 'keepAwake'"

  # ---- <project>\.ai\relay-profile.json (sources: Get-ProjectProfile's readers; D-035, D-037) ----
  $p = { param($key, $type, $default, $help, $src, $values) [void]$c.Add((New-ConfigEntry 'project' $key $type $default $help $src $values)) }
  & $p 'projectType' 'string' $null 'One of selection.projectTypes (the planner writes it).' 'Get-ProjectProfile'
  & $p 'complexity' 'enum' $null 'Project size; L makes the planner think harder.' 'Get-ProjectProfile' @('S', 'M', 'L')
  & $p 'risk' 'enum' $null 'Project risk; high makes the planner think harder.' 'Get-ProjectProfile' @('low', 'medium', 'high')
  & $p 'default' 'string' $null 'The profile for tasks that name nothing (else selection.profile).' 'Get-SelLayers'
  & $p 'profiles' 'profiles' $null 'This project''s own named role sets.' 'Find-Profile'
  & $p 'budget.runCapUsd' 'number' 3.0 'OpenRouter money per run, here.' 'Sel-Budget'
  & $p 'budget.stageCapUsd' 'number' 1.5 'OpenRouter money per stage, here.' 'Sel-Budget'
  & $p 'deny' 'deny' $null 'Agents never used here: ["codex"], or { "codex": true | "except assets" | { "except": [...] } }.' 'Agent-Denied'
  & $p 'fallback' 'specList' $null 'Who takes over a stage here, in order (replaces fallback.agents).' 'Pick-Agent'
  & $p 'why' 'string' $null 'Why the profile says what it says (a note).' '-'
  & $p 'denyWhy' 'string' $null 'Why agents are denied (a note).' '-'

  # ---- a team pack's team.json (sources: relay-teams.ps1, teams/team.schema.json) ----
  $t = { param($key, $type, $default, $help, $src, $values) [void]$c.Add((New-ConfigEntry 'team' $key $type $default $help $src $values)) }
  & $t 'name' 'string' $null 'The team''s name (its folder''s name).' 'team.schema.json'
  & $t 'version' 'string' $null 'major.minor.patch.' 'team.schema.json'
  & $t 'description' 'string' $null 'One line.' 'team.schema.json'
  & $t 'useWhen' 'list' @() 'Requests this team is for.' 'Get-TeamCatalog'
  & $t 'roles' 'roles' $null 'Roles in order (role, kind, agent, effort, once, judge, caps, job).' 'Get-Team'
  & $t 'models' 'object' $null 'role -> chain, used when nothing else names the role.' 'Get-PackProfile'
  & $t 'quality' 'quality' $null 'The team''s own Quality map.' 'Get-Team'
  & $t 'quality.default' 'enum' $null 'The team''s Quality level.' 'Resolve-QualityLevel' @('standard', 'high', 'max')
  & $t 'skills' 'list' @() 'Skill folders that relay team install copies.' 'Install-TeamSkills'
  & $t 'studio' 'object' $null 'The working folder the team needs: folders, files, tools.' 'Install-TeamStudio'
  & $t 'inputs' 'list' @() 'What the team takes.' 'Get-TeamCatalog'
  & $t 'outputs' 'list' @() 'What the team delivers.' 'Get-TeamCatalog'
  & $t 'humanGates' 'list' @() 'Points where a person must act.' 'team.schema.json'
  # Team protocol and packaging fields (T-057, D-093, D-094; docs/team-authoring.md).
  & $t 'protocol' 'string' 'rtp/1' 'The team contract the pack follows (docs/team-protocol.md).' 'Get-PackProtocolError'
  & $t 'license' 'string' $null 'SPDX name, such as MIT (LicenseRef-Private: not open).' 'Get-PackMetaProblems'
  & $t 'repository' 'string' $null 'Where the pack''s source is (https).' 'Get-PackMetaProblems'
  & $t 'homepage' 'string' $null 'A page about the team (https).' 'Get-PackMetaProblems'
  & $t 'authors' 'list' @() 'Who wrote it.' 'Get-PackMetaProblems'
  & $t 'keywords' 'list' @() 'Search words (at most 20).' 'Get-PackMetaProblems'
  & $t 'engines' 'object' $null 'What the pack runs on: { "relay": "<version range>" }.' 'Get-PackEngineError'
  & $t 'engines.relay' 'string' $null 'The relay versions the pack works with, such as >=0.6.0.' 'Get-PackEngineError'
  & $t 'provides' 'list' @() 'What it can do for other teams (capability names).' 'Get-TeamCatalog'
  & $t 'accepts' 'objects' $null 'The handoffs it takes: { kind, inputs }.' 'Get-PackMetaProblems'
  & $t 'needs' 'list' @() 'What it may ask other teams for (capability names).' 'Get-PackMetaProblems'
  & $t 'requires' 'object' $null 'What it needs on this computer: tools, env, agents, os (relay team check).' 'Get-TeamRequirements'
  & $t 'requires.tools' 'objects' $null 'Programs and packages: name, exe|npm|pip, versionArg, min, install, manual, optional.' 'Get-TeamRequirements'
  & $t 'requires.env' 'objects' $null 'Environment names: name, where (env, .env, any), optional, why.' 'Get-TeamRequirements'
  & $t 'requires.agents' 'agentList' $null 'Agents that must be installed.' 'Get-TeamRequirements'
  & $t 'requires.os' 'list' $null 'Systems it runs on: windows, linux, mac.' 'Get-TeamRequirements'

  # ---- subscriptions.json, keys under plans. (sources: Get-Subscriptions' readers; D-042) ----
  $s = { param($key, $type, $default, $help, $src, $values) [void]$c.Add((New-ConfigEntry 'plans' $key $type $default $help $src $values)) }
  & $s '<vendor>' 'object' $null 'One vendor''s plan: claude, codex or antigravity.' 'Plan-Of'
  & $s '<vendor>.plan' 'string' $null 'The plan''s name.' 'Plan-Name'
  & $s '<vendor>.models' 'planModels' $null 'The models the plan includes (left out = all of that agent''s).' 'Model-OnPlan'
  & $s '<vendor>.groups' 'planGroups' $null 'Group name -> models that share one quota.' 'Check-PlanChain'
  & $s '<vendor>.windows' 'list' $null 'Its usage windows (fiveHour, week).' 'subscriptions.json _doc'
  & $s '<vendor>.relayCapPercent' 'number' $null 'Claude: share of the 5-hour window relay stages may use (else fallback.claudeReservePercent).' 'Claude-Cap'
  & $s '<vendor>.confirmed' 'date' $null 'When you last checked (yyyy-MM-dd).' 'Model-OnPlan'

  $script:configCatalog = @($c.ToArray())
  return $script:configCatalog
}

# The entry for these segments of a file: an exact name beats a <placeholder>. $null = not in the catalog.
function Find-ConfigEntry([string]$file, [string[]]$segs) {
  $best = $null; $bestLit = -1
  foreach ($e in (Get-ConfigCatalog)) {
    if ($e.file -ne $file -or $e.segs.Count -ne $segs.Count) { continue }
    $lit = 0; $ok = $true
    for ($i = 0; $i -lt $segs.Count; $i++) {
      if ($e.segs[$i].StartsWith('<')) { continue }
      if ($e.segs[$i] -ieq $segs[$i]) { $lit++ } else { $ok = $false; break }
    }
    if ($ok -and $lit -gt $bestLit) { $best = $e; $bestLit = $lit }
  }
  return $best
}

# The catalog entries below these segments (a section such as "overnight" or "selection.budget").
function Get-ConfigChildren([string]$file, [string[]]$segs) {
  $out = @()
  foreach ($e in (Get-ConfigCatalog)) {
    if ($e.file -ne $file -or $e.segs.Count -le $segs.Count) { continue }
    $ok = $true
    for ($i = 0; $i -lt $segs.Count; $i++) {
      if (-not $e.segs[$i].StartsWith('<') -and $e.segs[$i] -ine $segs[$i]) { $ok = $false; break }
    }
    if ($ok) { $out += $e }
  }
  return $out
}

# ---------- keys and values ----------
# "a.b[0].c" -> a, b, [0], c.
function Split-ConfigKey([string]$key) {
  $out = @()
  foreach ($part in (([string]$key).Trim() -split '\.')) {
    $m = [regex]::Match($part, '^([^\[\]]*)((?:\[\d+\])*)$')
    if (-not $m.Success) { throw "Bad key '$key': use dotted names, with [0] for a list entry (teams.coding.roles[0].agent)." }
    if ($m.Groups[1].Value) { $out += $m.Groups[1].Value }
    elseif (-not $m.Groups[2].Value) { throw "Bad key '$key': it has an empty part." }
    foreach ($ix in [regex]::Matches($m.Groups[2].Value, '\[\d+\]')) { $out += $ix.Value }
  }
  return ,$out
}

# Walk a JSON object (or a hashtable) along the segments: @{ found; value }. A property whose own name holds dots
# ("tester.recheck") is found too: the longest name that exists wins.
function Find-ConfigNode($obj, [string[]]$segs) {
  $node = $obj; $i = 0
  while ($i -lt $segs.Count) {
    $s = $segs[$i]
    if ($s -match '^\[(\d+)\]$') {
      $n = [int]$Matches[1]
      if (-not ($node -is [array]) -or $n -ge $node.Count) { return @{ found = $false; value = $null } }
      $node = $node[$n]; $i++; continue
    }
    $hit = $false
    for ($j = $segs.Count - 1; $j -ge $i; $j--) {
      $name = @($segs[$i..$j]) -join '.'
      if ($node -is [System.Collections.IDictionary]) {
        if ($node.Contains($name)) { $node = $node[$name]; $hit = $true }
      } elseif ($node -is [System.Management.Automation.PSCustomObject]) {
        $p = $node.PSObject.Properties[$name]
        if ($p) { $node = $p.Value; $hit = $true }
      }
      if ($hit) { $i = $j + 1; break }
    }
    if (-not $hit) { return @{ found = $false; value = $null } }
  }
  return @{ found = $true; value = $node }
}

function Test-ConfigObject($v) { return ($v -is [System.Management.Automation.PSCustomObject]) -or ($v -is [System.Collections.IDictionary]) }

function ConvertTo-ConfigJson($v) {
  if ($null -eq $v) { return 'null' }
  return (ConvertTo-Json -InputObject $v -Depth 12 -Compress)
}

# What -Json prints: every non-ASCII character as \uXXXX, so the console code page can't turn Bengali text or a long
# dash into '?' for the program (or agent) reading it (T-009, from the T-038 review). The same JSON to a parser.
function ConvertTo-ConfigAsciiJson([string]$json) {
  return [regex]::Replace($json, '[^\x00-\x7F]', [Text.RegularExpressions.MatchEvaluator] { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

# Plain text for a person: scalars as they are, lists and maps as compact JSON.
function Format-ConfigValue($v) {
  if ($null -eq $v) { return '(not set)' }
  if ($v -is [bool]) { if ($v) { return 'true' } else { return 'false' } }
  if ($v -is [string] -or $v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) { return [string]$v }
  return (ConvertTo-ConfigJson $v)
}

$script:configSources = @{ defaults = 'relay-defaults.json'; project = 'project profile'; team = 'team pack'; plans = 'subscriptions.json' }

function New-ConfigResult([string]$key, $value, [string]$source, [string]$file) {
  return @{ key = $key; value = $value; source = $source; file = $file; raw = $null; hasRaw = $false; notes = @(); readOnly = $false }
}
function Set-ConfigRaw($r, $raw) {
  if ((ConvertTo-ConfigJson $raw) -cne (ConvertTo-ConfigJson $r.value)) { $r.raw = $raw; $r.hasRaw = $true }
}

# What relay-defaults.json holds, or $null when it is missing; a broken file stops the read with its error.
function Get-ConfigDefaults($ctx) {
  $f = Read-ConfigFile (Get-ConfigPath $ctx 'defaults')
  if ($f.error) { throw "relay-defaults.json: $($f.error). Check it: relay config validate defaults" }
  return $f.json
}

# Model short names for Parse-Chain: the built-in ones plus any that selection.catalog adds.
function Get-ConfigModelNames($defaults) {
  $names = @{}
  foreach ($a in $script:selDefaultNames.Keys) { $names[$a] = @{}; foreach ($k in $script:selDefaultNames[$a].Keys) { $names[$a][$k] = 1 } }
  $cat = Find-ConfigNode $defaults @('selection', 'catalog')
  if ($cat.found) {
    foreach ($a in @($names.Keys)) {
      $n = Find-ConfigNode $cat.value @($a)
      if ($n.found) { foreach ($p in @(Get-ObjPairs $n.value)) { $names[$a][$p.k.ToLower()] = 1 } }
    }
  }
  return $names
}

# ---------- get ----------
# The effective value of a key and where it comes from. Throws with a message for a key that does not exist.
function Get-ConfigValue($ctx, [string]$key, [switch]$Project) {
  [string[]]$segs = Split-ConfigKey $key   # no @(): the function hands the list over whole
  if (-not $segs.Count) { throw 'Name a key (relay config keys lists them).' }
  $head = $segs[0].ToLower()
  if ($head -eq 'plans') {
    if ($Project) { throw 'plans.* are for this computer (subscriptions.json): leave -Project out.' }
    return (Get-ConfigPlanValue $ctx $key $segs)
  }
  if ($head -eq 'team' -and $segs.Count -gt 1) { return (Get-ConfigTeamValue $ctx $key $segs) }
  if ($Project) { return (Get-ConfigProjectValue $ctx $key $segs) }
  if ($head -eq 'quality' -or $head -eq 'rolekinds') { return (Get-ConfigMergedValue $ctx $key $segs) }
  if ($head -eq 'teams' -and $segs.Count -gt 1) { return (Get-ConfigTeamsValue $ctx $key $segs) }
  $json = Get-ConfigDefaults $ctx
  $r = Get-ConfigPlainValue 'defaults' $key $segs $json $segs (Get-ConfigPath $ctx 'defaults')
  if ($null -eq $r) {
    if ((Find-ConfigEntry 'project' $segs) -or (Get-ConfigChildren 'project' $segs).Count) { throw "'$key' is a project setting: add -Project (it lives in .ai/relay-profile.json)." }
    throw "No setting '$key'. See: relay config keys $($segs[0])"
  }
  return $r
}

# The common case. $catSegs: the segments as the catalog of $file knows them; $segs: the path inside $json.
# $null = neither in the catalog nor in the file.
function Get-ConfigPlainValue([string]$file, [string]$key, [string[]]$catSegs, $json, [string[]]$segs, [string]$path) {
  $entry = Find-ConfigEntry $file $catSegs
  $node = Find-ConfigNode $json $segs
  $kids = @(Get-ConfigChildren $file $catSegs)
  $source = $script:configSources[$file]
  # A section (overnight, selection.budget): the documented defaults with the file's values over them.
  if (-not $entry -and $kids.Count -and -not @($kids | Where-Object { $_.segs[$catSegs.Count].StartsWith('<') }).Count) {
    if ($node.found -and -not (Test-ConfigObject $node.value)) {
      $r = New-ConfigResult $key $node.value $source $path
      $r.notes += 'this should be a group of settings, not a single value'
      return $r
    }
    $m = [ordered]@{}
    foreach ($k in $kids) {
      if ($null -eq $k.default) { continue }
      $at = $m
      $rest = @($k.segs[$catSegs.Count..($k.segs.Count - 1)])
      if (@($rest | Where-Object { $_.StartsWith('<') }).Count) { continue }
      for ($i = 0; $i -lt $rest.Count - 1; $i++) { if (-not $at.Contains($rest[$i])) { $at[$rest[$i]] = [ordered]@{} }; $at = $at[$rest[$i]] }
      $at[$rest[-1]] = $k.default
    }
    if ($node.found) { Merge-ConfigOver $m $node.value }
    return (New-ConfigResult $key $m $(if ($node.found) { $source } else { 'built-in default' }) $path)
  }
  if ($node.found -and $null -ne $node.value) {
    $r = New-ConfigResult $key $node.value $source $path
    if (-not $entry) {
      if (-not (Test-ConfigOpen $file $catSegs)) { $r.notes += 'not in the catalog' }
    } else {
      foreach ($m in @(Test-ConfigValue $entry $node.value $null)) { $r.notes += "$($m.level): $($m.what)" }
    }
    return $r
  }
  if ($entry) { return (New-ConfigResult $key $entry.default 'built-in default' $path) }
  # A list entry past the end is a mistake, not an unset setting.
  for ($i = 0; $i -lt $segs.Count; $i++) { if ($segs[$i].StartsWith('[') -and -not (Find-ConfigNode $json @($segs[0..$i])).found) { return $null } }
  if (Test-ConfigOpen $file $catSegs) { return (New-ConfigResult $key $null 'built-in default' $path) }
  return $null
}

# Is this key inside a map the file may fill freely (an 'object' entry or one of the special maps above it)?
function Test-ConfigOpen([string]$file, [string[]]$segs) {
  for ($n = $segs.Count - 1; $n -ge 1; $n--) {
    $e = Find-ConfigEntry $file @($segs[0..($n - 1)])
    if ($e -and $e.type -notin @('string', 'text', 'int', 'number', 'bool', 'enum', 'list', 'numberList', 'date')) { return $true }
  }
  return $false
}

function Merge-ConfigOver($base, $over) {
  foreach ($p in @(Get-ObjPairs $over)) {
    if ($base.Contains($p.k) -and $base[$p.k] -is [System.Collections.IDictionary] -and (Test-ConfigObject $p.v)) { Merge-ConfigOver $base[$p.k] $p.v }
    else { $base[$p.k] = $p.v }
  }
}

# quality.* and roleKinds.*: the engine lays the file over a built-in table, so that merged table is what counts.
function Get-ConfigMergedValue($ctx, [string]$key, [string[]]$segs) {
  $json = Get-ConfigDefaults $ctx
  $path = Get-ConfigPath $ctx 'defaults'
  $head = $segs[0].ToLower()
  if ($head -eq 'quality') { $top = 'quality'; $merged = Merge-Quality @((Find-ConfigNode $json @('quality')).value) }
  else { $top = 'roleKinds'; $merged = Merge-RoleKinds (Find-ConfigNode $json @('roleKinds')).value }
  $rest = @($segs | Select-Object -Skip 1)
  $node = if ($rest.Count) { Find-ConfigNode $merged $rest } else { @{ found = $true; value = $merged } }
  $raw = Find-ConfigNode $json (@($top) + $rest)
  if (-not $node.found -and -not $raw.found) {
    # A cell that is simply unset (judge.secondOpinionSpec) is a setting; a misspelled name is not.
    $unset = ($top -eq 'quality' -and $rest.Count -eq 4 -and $rest[0] -eq 'levels' -and $rest[1] -in $script:qualityLevels -and
              $rest[2] -in @('plan', 'build', 'check', 'judge') -and $rest[3] -in @('chain', 'effortShift', 'secondOpinion', 'secondOpinionSpec'))
    if (-not $unset) { throw "No setting '$key'. See: relay config keys $top" }
    return (New-ConfigResult $key $null 'built-in default' $path)
  }
  if (-not $node.found) {
    $r = New-ConfigResult $key $raw.value 'relay-defaults.json' $path
    $r.notes += 'not in the catalog'
    return $r
  }
  $r = New-ConfigResult $key $node.value 'built-in default' $path
  if ($raw.found) {
    Set-ConfigRaw $r $raw.value
    # A map is only partly the file's; a single value is the file's when the engine kept it.
    if (-not $r.hasRaw -or (Test-ConfigObject $node.value)) { $r.source = 'relay-defaults.json' }
    else { $r.notes += 'the value in the file is ignored' }
  }
  return $r
}

# The packs and the relay-defaults entry of one team, as Get-Team sees them. usesPack: the relay takes the pack's roles,
# and only then its quality (B1); shadowed: relay-defaults.json teams.<name> has roles of its own, so the relay neither
# uses nor checks the pack (R1).
function Get-ConfigTeam($ctx, $defaults, [string]$name) {
  $name = $name.ToLower()
  $pack = Find-TeamPack $name $ctx.folder
  $own = $null
  $t = Find-ConfigNode $defaults @('teams', $name)
  if ($t.found -and $null -ne $t.value) { $own = Get-DefaultsTeamEntry $t.value }
  $ownRoles = [bool]($own -and $null -ne $own.roles)
  return @{ name = $name; pack = $pack; own = $own; usesPack = [bool]($pack -and -not $ownRoles); shadowed = [bool]($pack -and $ownRoles) }
}

# The pack's quality map, when the relay uses it.
function Get-ConfigPackQuality($team) {
  if (-not $team.usesPack -or -not $team.pack.json) { return $null }
  return (Find-ConfigNode $team.pack.json @('quality')).value
}

# The team's own Quality maps as one (relay-defaults.json's over the pack's), or $null.
function Get-ConfigTeamQualityMap($team) {
  $maps = @(@((Get-ConfigPackQuality $team), $(if ($team.own) { $team.own.quality })) | Where-Object { Test-ConfigObject $_ })
  if ($maps.Count -le 1) { return ($maps | Select-Object -First 1) }
  $q = [ordered]@{}
  foreach ($x in $maps) { Merge-ConfigOver $q (ConvertTo-ConfigDict $x) }
  return $q
}

# A JSON object as nested ordered maps, so Merge-ConfigOver lays one over another cell by cell.
function ConvertTo-ConfigDict($v) {
  if (-not (Test-ConfigObject $v)) { return $v }
  $m = [ordered]@{}
  foreach ($p in @(Get-ObjPairs $v)) { $m[$p.k] = ConvertTo-ConfigDict $p.v }
  return $m
}

# B1: a shadowed pack's quality is not used. Say so; the pack's value becomes the raw one when the answer has none.
function Add-ConfigShadowedQuality($r, $team, [string[]]$qsegs, [switch]$NoteOnly) {
  if (-not $team.shadowed -or -not $team.pack.json) { return }
  $n = Find-ConfigNode $team.pack.json $qsegs
  if (-not $n.found) { return }
  $why = "relay-defaults.json teams.$($team.name) has this team's roles, and a pack's quality counts only with its roles"
  $had = $r.hasRaw
  if (-not $NoteOnly -and -not $had) { Set-ConfigRaw $r $n.value }
  if ($r.hasRaw -and -not $had) { $r.notes += "in the file: the $($team.pack.source) pack's value ($(Join-Path $team.pack.dir 'team.json')), not used: $why" }
  else { $r.notes += "the $($team.pack.source) pack's $($qsegs -join '.') is not used: $why" }
}

# Notes every teams.<name>.* answer gets: a pack the relay would refuse, or a broken one it does not use.
function Get-ConfigTeamNotes($team) {
  $notes = @()
  if ($team.shadowed -and $team.pack.error) {
    $notes += "the $($team.pack.source) pack $($team.pack.dir) can't be read ($($team.pack.error)); not used: relay-defaults.json teams.$($team.name) has the roles"
  } elseif ($team.usesPack) {
    $bad = Get-PackHardError $team.pack
    if ($bad) { $notes += "a relay refuses this team: $bad. Check it: relay team validate $($team.name)" }
  }
  return ,$notes
}

# The old top-level "roles" map (role -> agent): Set-RunTeam lays it over the coding team's agents, wherever that team's
# roles come from (B2). $null when there is none, or for another team.
function Get-ConfigRolesMap($defaults, [string]$team) {
  if ($team -ne 'coding') { return $null }
  $n = Find-ConfigNode $defaults @('roles')
  if (-not $n.found -or -not ($n.value -is [System.Management.Automation.PSCustomObject])) { return $null }
  return $n.value
}

# The map's agent for one role entry; $null = the map does not name the role (role names read as ConvertTo-TeamRoles does).
function Get-ConfigMappedAgent($map, $entry) {
  if (-not $map -or -not ($entry -is [System.Management.Automation.PSCustomObject])) { return $null }
  $role = ([string]$entry.role).Trim().ToLower()
  if (-not $role) { return $null }
  $p = $map.PSObject.Properties[$role]
  if (-not $p) { return $null }
  return [string]$p.Value
}

# The roles a relay loads for a team: relay-defaults.json teams.<name>, else the pack's (when the relay uses it), else
# the built-in coding team. As the file has them (not normalised), with the old roles map's agents laid over a copy.
# @{ list ($null = none); orig; source; file; map }
function Get-ConfigTeamRoles($defaults, $team, [string]$path) {
  $t = @{ list = $null; orig = $null; source = ''; file = $path; map = $null }
  if ($team.own -and $null -ne $team.own.roles) { $t.orig = @($team.own.roles); $t.source = 'relay-defaults.json' }
  elseif ($team.usesPack) { $t.orig = @($team.pack.json.roles); $t.source = 'team pack'; $t.file = Join-Path $team.pack.dir 'team.json' }
  elseif ($team.name -eq 'coding' -and $script:builtinCoding) { $t.orig = @($script:builtinCoding); $t.source = 'built-in default' }
  if ($null -eq $t.orig) { return $t }
  $t.map = Get-ConfigRolesMap $defaults $team.name
  $copy = @()
  foreach ($e in $t.orig) {
    $a = Get-ConfigMappedAgent $t.map $e
    if ($null -eq $a) { $copy += ,$e; continue }
    $o = [ordered]@{}
    foreach ($p in $e.PSObject.Properties) { $o[$p.Name] = $p.Value }
    $o['agent'] = $a
    $copy += ,([pscustomobject]$o)
  }
  $t.list = $copy
  return $t
}

# What the old roles map decides in an answer under a team's roles ($deeper: below "roles"): [i].agent comes from the
# map; [i] and the whole list say which agents it sets. -FileView: the answer shows a file's list, not the relay's.
function Add-ConfigRolesMapNotes($r, $t, [string[]]$deeper, [string]$path, [switch]$FileView) {
  if (-not $t.map -or $null -eq $t.orig) { return }
  $items = @($t.orig); $agentKey = $false
  if ($deeper.Count) {
    $m = [regex]::Match([string]$deeper[0], '^\[(\d+)\]$')
    if (-not $m.Success -or $deeper.Count -gt 2 -or ($deeper.Count -eq 2 -and $deeper[1] -ine 'agent')) { return }
    $ix = [int]$m.Groups[1].Value
    if ($ix -ge $items.Count) { return }
    $items = @($items[$ix]); $agentKey = ($deeper.Count -eq 2)
  }
  foreach ($e in $items) {
    $a = Get-ConfigMappedAgent $t.map $e
    if ($null -eq $a) { continue }
    $role = ([string]$e.role).Trim().ToLower()
    $was = [string]$e.agent
    if ($FileView) { $r.notes += "a relay runs $role with $($a): the old roles map in relay-defaults.json (roles.$role) wins over this file"; continue }
    if ($agentKey) { $r.source = 'relay-defaults.json'; $r.file = $path }
    $r.notes += "old roles map (relay-defaults.json roles.$role): the relay runs $role with $a$(if ($was -and $was -ne $a) { ", not $was ($($t.source))" })"
  }
}

# The Quality level a team's stages get when neither the task nor the run names one, with who says so. The team's maps
# as Get-Team collects them: the pack's (only when the relay takes the pack's roles), then relay-defaults.json's.
function Get-ConfigTeamLevel($defaults, $team, [string]$key) {
  $packQ = Get-ConfigPackQuality $team
  $ownQ = $null; if ($team.own) { $ownQ = $team.own.quality }
  $global = (Find-ConfigNode $defaults @('quality')).value
  $level = (Resolve-QualityLevel '' '' @(@($packQ, $ownQ) | Where-Object { $_ }) $global).level
  $says = { param($map) $n = Find-ConfigNode $map @('default'); return ($n.found -and ([string]$n.value).Trim().ToLower() -in $script:qualityLevels) }
  $source = 'built-in default'; $file = ''
  if (& $says $ownQ) { $source = 'relay-defaults.json' }
  elseif (& $says $packQ) { $source = 'team pack'; $file = Join-Path $team.pack.dir 'team.json' }
  elseif (& $says $global) { $source = 'relay-defaults.json' }
  return @{ level = $level; source = $source; file = $file }
}

# The words validate uses for a team's own "escalate".
$script:configEscalateIgnored = "ignored: only relay-defaults.json's top-level quality.escalate is read"

# N4 (T-038 review): a team's Quality map can't turn the raise after a failed round off or on (Get-QualityEscalate
# reads the global map only). teams.<n>.quality[.escalate] shows the value in use; the team's value stays as 'raw'.
# $deeper: below "quality".
function Set-ConfigTeamEscalate($r, $defaults, $team, [string[]]$deeper, [string]$path) {
  if ($deeper.Count -and $deeper[0] -ine 'escalate') { return }
  $maps = Get-ConfigTeamQualityMap $team
  $own = $(if ($maps) { Find-ConfigNode $maps @('escalate') } else { @{ found = $false } })
  if (-not $deeper.Count -and -not $own.found) { return }
  $global = (Find-ConfigNode $defaults @('quality')).value
  $on = Get-QualityEscalate $global
  if ($deeper.Count) {
    $set = Find-ConfigNode $global @('escalate')
    $r.value = $on
    $r.source = $(if ($set.found -and $set.value -is [bool]) { 'relay-defaults.json' } else { 'built-in default' })
    $r.file = $path
    $r.raw = $null; $r.hasRaw = $false
    if ($own.found) { Set-ConfigRaw $r $own.value } elseif ($set.found) { Set-ConfigRaw $r $set.value }
  } else {
    $r.value['escalate'] = $on
  }
  if ($own.found) { $r.notes += "the team's quality.escalate is $($script:configEscalateIgnored)" }
}

# R2 (T-038 review): a field a role entry leaves out. The relay still runs the role, with what ConvertTo-TeamRoles
# gives it; say that instead of "no such setting". $deeper: [i], field.
function Get-ConfigRoleDefault([string]$key, $team, $t, [string[]]$deeper) {
  $count = @($t.list).Count
  $m = [regex]::Match([string]$(if ($deeper.Count) { $deeper[0] }), '^\[(\d+)\]$')
  if (-not $m.Success -or [int]$m.Groups[1].Value -ge $count) { throw "No setting '$key' (the team has $count roles: [0] to [$($count - 1)])." }
  $ix = [int]$m.Groups[1].Value
  $field = (@($deeper | Select-Object -Skip 1) -join '.')
  $missing = "role [$ix] has no '$field' in $(if ($t.source -eq 'team pack') { 'the pack' } else { 'the file' })"
  $roles = $null
  try { $roles = ConvertTo-TeamRoles $team.name $t.list 3>$null } catch { }
  $p = $null
  if ($roles -and $deeper.Count -eq 2) { $p = @($roles)[$ix].PSObject.Properties[$field] }
  if (-not $p) { throw "No setting '$key': $missing (a role has role, kind, agent, effort, once, judge, caps, job)." }
  $r = New-ConfigResult $key $p.Value 'built-in default' $t.file
  $r.notes += "$($missing): this is what a relay uses"
  return $r
}

# teams.<name>.*: what a relay loads for the team (Get-Team, then Set-RunTeam): relay-defaults.json "teams" over the
# team's pack (and the built-in coding team), and the old roles map over the coding team's agents.
function Get-ConfigTeamsValue($ctx, [string]$key, [string[]]$segs) {
  $json = Get-ConfigDefaults $ctx
  $path = Get-ConfigPath $ctx 'defaults'
  $team = Get-ConfigTeam $ctx $json $segs[1]
  if (-not $team.pack -and -not $team.own -and $team.name -ne 'coding') { throw "No team '$($team.name)'. See: relay team list" }
  # Only a pack the relay uses can stop the answer (R1); a shadowed one gets a note (Get-ConfigTeamNotes).
  if ($team.usesPack -and $team.pack.error) { throw "$($team.pack.dir): $($team.pack.error)" }
  $rest = @($segs | Select-Object -Skip 2)
  $raw = Find-ConfigNode $json (@('teams', $team.name) + $rest)
  $r = $null
  if (-not $rest.Count) {
    $t = Get-ConfigTeamRoles $json $team $path
    if ($null -eq $t.list) { throw "Team '$($team.name)' has no roles to show." }
    $m = [ordered]@{ roles = $t.list }
    $q = Get-ConfigTeamQualityMap $team
    if ($q) { $m.quality = $q }
    $r = New-ConfigResult $key $m $t.source $t.file
    if ($raw.found) { Set-ConfigRaw $r $raw.value }
    Add-ConfigRolesMapNotes $r $t @() $path
    if ($q -and (Find-ConfigNode $q @('escalate')).found) { $r.notes += "quality.escalate here is $($script:configEscalateIgnored)" }
    Add-ConfigShadowedQuality $r $team @('quality') -NoteOnly
  } elseif ($rest[0] -ieq 'roles') {
    $deeper = @($rest | Select-Object -Skip 1)
    $t = Get-ConfigTeamRoles $json $team $path
    if ($null -eq $t.list) { throw "Team '$($team.name)' has no roles to show." }
    $node = if ($deeper.Count) { Find-ConfigNode $t.list $deeper } else { @{ found = $true; value = $t.list } }
    if ($node.found) {
      $r = New-ConfigResult $key $node.value $t.source $t.file
      Add-ConfigRolesMapNotes $r $t $deeper $path
    } else {
      $r = Get-ConfigRoleDefault $key $team $t $deeper
    }
  } elseif ($rest[0] -ieq 'quality') {
    if ($rest.Count -eq 2 -and $rest[1] -ieq 'default') {
      $lv = Get-ConfigTeamLevel $json $team $key
      $r = New-ConfigResult $key $lv.level $lv.source $(if ($lv.file) { $lv.file } else { $path })
      if ($raw.found) { Set-ConfigRaw $r $raw.value }
    } else {
      $global = (Find-ConfigNode $json @('quality')).value
      $packQ = Get-ConfigPackQuality $team
      $ownQ = if ($team.own) { $team.own.quality } else { $null }
      $merged = Merge-Quality @(@($global, $packQ, $ownQ) | Where-Object { $_ })
      $deeper = @($rest | Select-Object -Skip 1)
      $node = if ($deeper.Count) { Find-ConfigNode $merged $deeper } else { @{ found = $true; value = $merged } }
      if (-not $node.found) { throw "No setting '$key'. See: relay config keys quality" }
      $source = 'built-in default'; $file = $path
      if ((Find-ConfigNode $global $deeper).found -and $global) { $source = 'relay-defaults.json' }
      if ($packQ -and (Find-ConfigNode $packQ $deeper).found) { $source = 'team pack'; $file = Join-Path $team.pack.dir 'team.json' }
      if ($ownQ -and (Find-ConfigNode $ownQ $deeper).found) { $source = 'relay-defaults.json'; $file = $path }
      $r = New-ConfigResult $key $node.value $source $file
      if ($raw.found) { Set-ConfigRaw $r $raw.value }
    }
    Set-ConfigTeamEscalate $r $json $team @($rest | Select-Object -Skip 1) $path
    Add-ConfigShadowedQuality $r $team $rest
  } elseif ($raw.found) {
    $r = New-ConfigResult $key $raw.value 'relay-defaults.json' $path
    $r.notes += 'not in the catalog'
  } else {
    throw "No setting '$key'. A team here has roles and quality."
  }
  $r.notes += Get-ConfigTeamNotes $team
  return $r
}

# team.<name>.*: the team's pack file (project, user or built-in).
function Get-ConfigTeamValue($ctx, [string]$key, [string[]]$segs) {
  $json = Get-ConfigDefaults $ctx
  $team = Get-ConfigTeam $ctx $json $segs[1]
  if (-not $team.pack) {
    if ($team.own -and $null -ne $team.own.roles) { throw "Team '$($team.name)' is not a pack: it lives in relay-defaults.json (use teams.$($team.name).*)." }
    throw "No team pack '$($team.name)'. See: relay team list"
  }
  if ($team.pack.error) { throw "$($team.pack.dir): $($team.pack.error)" }
  $file = Join-Path $team.pack.dir 'team.json'
  $rest = @($segs | Select-Object -Skip 2)
  $r = $null
  if (-not $rest.Count) { $r = New-ConfigResult $key $team.pack.json 'team pack' $file }
  elseif ($rest.Count -eq 2 -and $rest[0] -ieq 'quality' -and $rest[1] -ieq 'default') {
    # Your relay-defaults.json teams.<name>.quality wins over the pack's own level; a shadowed pack's level counts not at all.
    $lv = Get-ConfigTeamLevel $json $team $key
    $r = New-ConfigResult $key $lv.level $lv.source $(if ($lv.source -eq 'team pack') { $file } else { Get-ConfigPath $ctx 'defaults' })
    $raw = Find-ConfigNode $team.pack.json $rest
    if ($raw.found) { Set-ConfigRaw $r $raw.value }
  } elseif ($rest[0] -ieq 'roles' -and $team.shadowed) {
    $deeper = @($rest | Select-Object -Skip 1)
    $node = if ($deeper.Count) { Find-ConfigNode @($team.own.roles) $deeper } else { @{ found = $true; value = @($team.own.roles) } }
    if (-not $node.found) { throw "No setting '$key' (relay-defaults.json teams.$($team.name) has $(@($team.own.roles).Count) roles)." }
    $r = New-ConfigResult $key $node.value 'relay-defaults.json' (Get-ConfigPath $ctx 'defaults')
    $raw = Find-ConfigNode $team.pack.json $rest
    if ($raw.found) { Set-ConfigRaw $r $raw.value }
  } else {
    $r = Get-ConfigPlainValue 'team' $key $rest $team.pack.json $rest $file
    if ($null -eq $r) { throw "No setting '$key'. See: relay config keys team." }
  }
  if ($rest.Count -and $rest[0] -ieq 'quality' -and ($rest.Count -eq 1 -or $rest[1] -ieq 'escalate') -and (Find-ConfigNode $team.pack.json @('quality', 'escalate')).found) {
    $r.notes += "quality.escalate here is $($script:configEscalateIgnored)"
  }
  $r.readOnly = ($team.pack.source -eq 'built-in')
  $r.notes += "$($team.pack.source) pack$(if ($r.readOnly) { ': read only (copy it with relay team new <name> -From ' + $team.name + ')' })"
  if ($team.shadowed) { $r.notes += "a relay takes this team's roles from relay-defaults.json (teams.$($team.name))$(if ($rest.Count -and $rest[0] -ieq 'quality') { ', so it does not use this pack''s quality either' })" }
  if (-not $rest.Count -or $rest[0] -ieq 'roles') {
    # B2: the old roles map, over the coding team's agents (the value stays the file's).
    $t = Get-ConfigTeamRoles $json $team (Get-ConfigPath $ctx 'defaults')
    Add-ConfigRolesMapNotes $r $t @($rest | Select-Object -Skip 1) '' -FileView
  }
  return $r
}

# -Project: .ai\relay-profile.json, with the machine-wide setting behind it where there is one.
function Get-ConfigProjectValue($ctx, [string]$key, [string[]]$segs) {
  $path = Get-ConfigPath $ctx 'project'
  $f = Read-ConfigFile $path
  if ($f.error) { throw ".ai/relay-profile.json: $($f.error). Check it: relay config validate profile" }
  $r = Get-ConfigPlainValue 'project' $key $segs $f.json $segs $path
  if ($null -eq $r) {
    if ($segs[0] -ieq 'quality') { throw 'A project profile has no Quality setting: use quality.default (this computer), teams.<name>.quality.default, or a task''s Quality: line.' }
    throw "No project setting '$key'. See: relay config keys project"
  }
  $name = @($segs) -join '.'
  $node = Find-ConfigNode $f.json $segs
  if ($name -ieq 'budget') {
    # Each cap on its own: the project's, else the machine's (Sel-Budget).
    $m = [ordered]@{}
    if ($node.found -and (Test-ConfigObject $node.value)) { Merge-ConfigOver $m $node.value }
    foreach ($cap in @('runCapUsd', 'stageCapUsd')) { if (-not $m.Contains($cap)) { $m[$cap] = (Get-ConfigProjectValue $ctx "budget.$cap" @('budget', $cap)).value } }
    $r.value = $m
    if (-not ($node.found -and (Test-ConfigObject $node.value))) {
      # No budget group here (N2): both caps are the machine's.
      $b = Get-ConfigValue $ctx 'selection.budget'
      $r.source = $b.source; $r.file = $b.file
      $r.notes = @($(if ($node.found) { "budget is $(ConvertTo-ConfigJson $node.value) here, not a group, which the relay can't read (relay config validate profile): this is selection.budget" }
                     else { 'not set in the project: this is selection.budget' }))
    }
    return $r
  }
  # N2: what the engine skips counts as unset: an empty "default" (Get-SelLayers) and an empty "fallback" list (Pick-Agent).
  $empty = $false
  if ($node.found) {
    if ($name -ieq 'default' -and -not $node.value) { $empty = $true }
    elseif ($name -ieq 'fallback' -and -not @($node.value).Count) { $empty = $true }
    elseif ($name -ieq 'fallback' -and -not @(@($node.value) | Where-Object { $_ }).Count) {
      # null or "": Pick-Agent takes it as the project's list, with no agent in it.
      $r = New-ConfigResult $key $node.value 'project profile' $path
      $r.notes += "a relay reads $(ConvertTo-ConfigJson $node.value) as a project list with no agent: no stage is taken over here (remove it to use fallback.agents)"
      return $r
    }
    if (-not $empty) { return $r }
  }
  $behind = $null
  if ($name -ieq 'default') { $behind = 'selection.profile' }
  elseif ($name -ieq 'fallback') { $behind = 'fallback.agents' }
  elseif ($name -match '^budget\.(runCapUsd|stageCapUsd)$') { $behind = "selection.$name" }
  if ($behind) {
    $b = Get-ConfigValue $ctx $behind
    $r = New-ConfigResult $key $b.value $b.source $b.file
    if ($empty) { $r.notes += "empty in the project ($(ConvertTo-ConfigJson $node.value)), which the relay skips: this is $behind" }
    else { $r.notes += "not set in the project: this is $behind" }
  }
  return $r
}

# plans.*: subscriptions.json.
function Get-ConfigPlanValue($ctx, [string]$key, [string[]]$segs) {
  $path = Get-ConfigPath $ctx 'plans'
  $f = Read-ConfigFile $path
  if ($f.error) { throw "subscriptions.json: $($f.error). Check it: relay config validate plans" }
  $rest = @($segs | Select-Object -Skip 1)
  if (-not $rest.Count) {
    $m = [ordered]@{}
    foreach ($p in @(Get-ObjPairs $f.json)) { $m[$p.k] = $p.v }
    return (New-ConfigResult $key $m $(if ($f.exists) { 'subscriptions.json' } else { 'built-in default' }) $path)
  }
  if ($rest[0] -notin @('claude', 'codex', 'antigravity') -and -not (Find-ConfigNode $f.json @($rest[0])).found) {
    throw "No vendor '$($rest[0])' (claude, codex or antigravity)."
  }
  $r = Get-ConfigPlainValue 'plans' $key $rest $f.json $rest $path
  if ($null -eq $r) { throw "No setting '$key'. See: relay config keys plans" }
  if ($rest.Count -eq 2 -and $rest[0] -eq 'claude' -and $rest[1] -ieq 'relayCapPercent' -and -not (Find-ConfigNode $f.json $rest).found) {
    $b = Get-ConfigValue $ctx 'fallback.claudeReservePercent'
    $r = New-ConfigResult $key $b.value $b.source $b.file
    $r.notes += 'not set in your plans: this is fallback.claudeReservePercent'
  }
  return $r
}

function Format-ConfigResult($r) {
  $out = @("$($r.key) = $(Format-ConfigValue $r.value)", "  from: $($r.source)")
  if ($r.file) {
    $state = if (Test-Path -LiteralPath $r.file) { '' } else { '  (no such file yet)' }
    $out += "  file: $($r.file)$state"
  }
  if ($r.hasRaw) { $out += "  in the file: $(Format-ConfigValue $r.raw)" }
  foreach ($n in $r.notes) { $out += "  note: $n" }
  return $out
}

function ConvertTo-ConfigResultJson($r) {
  $o = [ordered]@{ key = $r.key; value = $r.value; source = $r.source; file = $r.file }
  if ($r.hasRaw) { $o.raw = $r.raw }
  if ($r.notes.Count) { $o.notes = @($r.notes) }
  if ($r.readOnly) { $o.readOnly = $true }
  return (ConvertTo-ConfigAsciiJson (ConvertTo-ConfigJson $o))
}

# ---------- keys ----------
function Format-ConfigKeys([string]$filter = '') {
  $groups = @(
    @{ file = 'defaults'; title = 'relay-defaults.json  (this computer)'; prefix = '' }
    @{ file = 'project';  title = '.ai/relay-profile.json  (one project: add -Project)'; prefix = '' }
    @{ file = 'team';     title = 'team.json  (one team pack; built-in packs are read only)'; prefix = 'team.<team>.' }
    @{ file = 'plans';    title = 'subscriptions.json  (your plans)'; prefix = 'plans.' }
  )
  $f = ([string]$filter).Trim().ToLower()
  $out = @()
  foreach ($g in $groups) {
    $rows = @(Get-ConfigCatalog | Where-Object { $_.file -eq $g.file } | Where-Object {
      -not $f -or ($g.prefix + $_.key).ToLower().Contains($f) -or $_.help.ToLower().Contains($f) -or $g.title.ToLower().Contains($f) })
    if (-not $rows.Count) { continue }
    $out += ''; $out += $g.title
    foreach ($e in $rows) {
      $type = $e.type
      if ($e.values) { $type = $e.values -join ' | ' }
      $def = if ($null -eq $e.default) { '' } else { "   default: $(Format-ConfigValue $e.default)" }
      $out += "  $($g.prefix)$($e.key)   [$type]$def"
      $out += "      $($e.help)"
    }
  }
  if (-not $out.Count) { return @("No setting matches '$filter'.") }
  return $out
}

# ---------- validate ----------
# Problems of one value against its entry: @{ level = 'error'|'warning'; what; sub = '.deeper.key' } rows.
function Test-ConfigValue($entry, $v, $names) {
  $bad = { param($what, $sub) @{ level = 'error'; what = $what; sub = $sub } }
  $warn = { param($what, $sub) @{ level = 'warning'; what = $what; sub = $sub } }
  if ($null -eq $v) { return }
  $isNum = ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal])
  if (-not $names) { $names = $script:selDefaultNames }
  $chainText = { param($x) if ($x -is [array]) { ($x | ForEach-Object { [string]$_ }) -join '|' } else { [string]$x } }
  $chain = {
    param($x, $sub)
    if (-not ($x -is [string] -or $x -is [array])) { return (& $bad 'use a chain text, such as "claude:sonnet@high|codex:sol"' $sub) }
    try { $c = Parse-Chain (& $chainText $x) $names; if (-not @($c).Count) { return (& $bad 'the chain is empty' $sub) } }
    catch { return (& $bad $_.Exception.Message $sub) }
  }
  switch ($entry.type) {
    'string' { if (-not ($v -is [string])) { & $bad 'use a text' '' } }
    'date'   { if (-not ($v -is [string]) -or $v -notmatch '^\d{4}-\d{2}-\d{2}$') { & $warn 'use a date, yyyy-MM-dd' '' } }
    'bool'   { if (-not ($v -is [bool])) { & $bad 'use true or false' '' } }
    # The relay casts numbers, so "3" works there: say so, don't fail an old file.
    'int'    {
      if ($v -is [string] -and $v -match '^\s*\d+\s*$') { & $warn 'a number written as text' '' }
      elseif (-not ($v -is [int] -or $v -is [long]) -or [long]$v -lt 0) { & $bad 'use a whole number, 0 or more' '' }
    }
    'number' {
      if ($v -is [string] -and $v -match '^\s*\d+(\.\d+)?\s*$') { & $warn 'a number written as text' '' }
      elseif (-not $isNum -or [double]$v -lt 0) { & $bad 'use a number, 0 or more' '' }
    }
    'enum'   {
      if ($v -is [bool] -and ([string]$v).ToLower() -in $entry.values) { return }
      if (-not ($v -is [string]) -or $v.Trim() -notin $entry.values) { & $bad "'$v': use $($entry.values -join ', ')" '' }
    }
    'onOff'  { if (-not ($v -is [bool]) -and ([string]$v).Trim().ToLower() -notin @('true', 'false', 'on', 'off', 'yes', 'no', '0', '1')) { & $warn "'$v': use true or false (read as on)" '' } }
    'list'   { if (@(@($v) | Where-Object { -not ($_ -is [string]) }).Count -or (Test-ConfigObject $v)) { & $bad 'use a list of texts' '' } }
    'numberList' {
      $all = @($v)
      if (-not ($v -is [array]) -or -not $all.Count -or @($all | Where-Object { -not ($_ -is [int] -or $_ -is [long] -or $_ -is [double] -or $_ -is [decimal]) -or [double]$_ -le 0 }).Count) { & $bad 'use a list of numbers above 0, such as [1,2,5]' '' }
    }
    'objects' { if ((Test-ConfigObject $v) -or @(@($v) | Where-Object { -not (Test-ConfigObject $_) }).Count) { & $bad 'use a list of objects' '' } }
    'object' { if (-not (Test-ConfigObject $v)) { & $bad 'must be an object' '' } }
    'until'  {
      $u = ([string]$v).Trim().ToLower()
      if ($u -in @('done', 'none', 'all', 'finished', 'until done')) { return }
      if ($u -match '^\d{1,2}$') { $u = "$($u):00" }
      $t = [datetime]::MinValue
      if (-not [datetime]::TryParse($u, [ref]$t)) { & $bad "'$v': use a time such as 08:00, or done" '' }
    }
    'closeDone' {
      if ($v -is [bool]) { return }
      if (([string]$v).Trim().ToLower() -notin @('stage', 'run', 'end', 'off', 'false', 'no', 'never', '0', '')) { & $warn "'$v': use true, false, stage, run or off (read as stage)" '' }
    }
    'boolOrMap' {
      if ($v -is [bool]) { return }
      if (-not (Test-ConfigObject $v)) { return (& $bad 'use true, false, or team -> true/false' '') }
      foreach ($p in @(Get-ObjPairs $v)) { if (-not ($p.v -is [bool])) { & $bad 'use true or false' ".$($p.k)" } }
    }
    { $_ -in @('effortSpec', 'modelSpec') } {
      if (-not ($v -is [string])) { return (& $bad 'use a text' '') }
      $t = $v.Trim().ToLower()
      $words = if ($entry.type -eq 'effortSpec') { @('recommended', 'none', '') } else { @('default', 'none', 'recommended', '') }
      if ($t -in $words) { return }
      foreach ($part in ($t -split ',')) {
        $kv = $part.Trim() -split '=', 2
        $right = $(if ($kv.Count -gt 1) { $kv[1].Trim() } else { '' })
        $okRight = if ($entry.type -eq 'effortSpec') { $right -in $script:selLevels } else { $right -match '^[a-z0-9][a-z0-9.\-/:]*$' }
        if ($kv[0].Trim() -notmatch '^[a-z][a-z0-9-]*$' -or -not $okRight) { & $bad "bad part '$($part.Trim())' (use $($words[0]), or role=value,...)" '' }
      }
    }
    'agentMap' {
      if (-not (Test-ConfigObject $v)) { return (& $bad 'must be an object (role -> agent)' '') }
      foreach ($p in @(Get-ObjPairs $v)) { if (([string]$p.v).ToLower() -notin $script:selAgents) { & $bad "unknown agent '$($p.v)' (use $($script:selAgents -join ', '))" ".$($p.k)" } }
    }
    'agentList' {
      foreach ($a in @($v)) { if (([string]$a).ToLower() -notin $script:selAgents) { & $bad "unknown agent '$a' (use $($script:selAgents -join ', '))" '' } }
    }
    'chain' { & $chain $v '' }
    'specList' {
      $i = -1
      foreach ($s in @($v)) {
        $i++
        try { $c = Parse-Spec ([string]$s) $names; if (-not $c.agent) { & $bad "'$s' names no agent" "[$i]" } }
        catch { & $bad $_.Exception.Message "[$i]" }
      }
    }
    'profiles' {
      if (-not (Test-ConfigObject $v)) { return (& $bad 'must be an object (name -> role -> chain)' '') }
      foreach ($p in @(Get-ObjPairs $v)) {
        if (-not (Test-ConfigObject $p.v)) { & $bad 'must be an object (role -> chain)' ".$($p.k)"; continue }
        foreach ($role in @(Get-ObjPairs $p.v)) { if ($role.k -ne 'extends') { & $chain $role.v ".$($p.k).$($role.k)" } }
      }
    }
    { $_ -in @('kinds', 'riskMap') } {
      if (-not (Test-ConfigObject $v)) { return (& $bad 'must be an object' '') }
      foreach ($p in @(Get-ObjPairs $v)) {
        if (-not (Test-ConfigObject $p.v)) { & $bad 'must be an object (role -> chain)' ".$($p.k)"; continue }
        foreach ($role in @(Get-ObjPairs $p.v)) { if ($role.k -ne 'use') { & $chain $role.v ".$($p.k).$($role.k)" } }
      }
    }
    'quality' {
      if (-not (Test-ConfigObject $v)) { return (& $bad 'must be an object ({ "default": ..., "levels": ... })' '') }
      # The team packs' check. Unknown keys are only warnings in your files (the relay ignores them), and so is a level
      # written in capitals (the relay reads it).
      foreach ($b in @(Test-QualityMap $v)) {
        $sub = $b.field -replace '^quality', ''
        $caps = [regex]::Match($b.what, "^unknown level '([^']*)'")
        if ($b.what -match '^unknown (key|setting)' -or ($caps.Success -and $sub -match '\.default$' -and $caps.Groups[1].Value.Trim().ToLower() -in $script:qualityLevels)) { & $warn $b.what $sub }
        else { & $bad $b.what $sub }
      }
      $esc = Find-ConfigNode $v @('escalate')
      if ($esc.found) {
        if ($entry.key -ne 'quality') { & $warn "ignored: only relay-defaults.json's top-level quality.escalate is read" '.escalate' }
        elseif (-not ($esc.value -is [bool])) { & $bad 'use true or false' '.escalate' }
      }
    }
    'roles' {
      $list = @($v)
      $i = -1
      foreach ($role in $list) {
        $i++
        if (-not ($role -is [System.Management.Automation.PSCustomObject])) { & $bad 'must be an object' "[$i]"; return }
        if ($role.agent -and ([string]$role.agent).ToLower() -notin $script:selAgents) { & $bad "unknown agent '$($role.agent)' (use $($script:selAgents -join ', '))" "[$i].agent" }
        if ($role.effort -and ([string]$role.effort).ToLower() -notin $script:selLevels) { & $bad "unknown effort '$($role.effort)' (use $($script:selLevels -join ', '))" "[$i].effort" }
      }
      try { [void](ConvertTo-TeamRoles 'team' $list 3>$null) }
      catch {
        if ($script:teamErrorAt) { & $bad $script:teamErrorAt.what (([string]$script:teamErrorAt.at) -replace '^roles', '') }
        else { & $bad $_.Exception.Message '' }
      }
    }
    'teams' {
      if (-not (Test-ConfigObject $v)) { return (& $bad 'must be an object (team -> roles)' '') }
      foreach ($p in @(Get-ObjPairs $v)) {
        $own = Get-DefaultsTeamEntry $p.v
        if ($null -ne $own.roles) {
          foreach ($m in @(Test-ConfigValue (Find-ConfigEntry 'defaults' @('teams', $p.k, 'roles')) @($own.roles) $names)) { $m.sub = ".$($p.k).roles$($m.sub)"; $m }
        }
        if ($null -ne $own.quality) {
          foreach ($m in @(Test-ConfigValue (Find-ConfigEntry 'defaults' @('teams', $p.k, 'quality')) $own.quality $names)) { $m.sub = ".$($p.k).quality$($m.sub)"; $m }
        }
        if (Test-ConfigObject $p.v) {
          foreach ($q in @(Get-ObjPairs $p.v)) { if ($q.k -notin @('roles', 'quality', 'role')) { & $warn 'not in the catalog' ".$($p.k).$($q.k)" } }
        }
      }
    }
    'machines' {
      if (-not ($v -is [array])) { return (& $bad 'use a list of machines: [ { "name": "vps", "may": "lanes", "repoPath": "/home/me/app" } ]' '') }
      $seen = @{}
      $i = -1
      foreach ($m in $v) {
        $i++
        if (-not ($m -is [System.Management.Automation.PSCustomObject])) { & $bad 'must be an object ({ "name": ..., "may": ... })' "[$i]"; continue }
        $has = @($m.PSObject.Properties.Name)
        foreach ($k in $has) { if ($k -notin @('name', 'may', 'roles', 'maxLanes', 'repoPath') -and -not $k.StartsWith('_')) { & $warn 'not in the catalog (the relay ignores it)' "[$i].$k" } }
        if ('name' -notin $has -or -not ($m.name -is [string]) -or -not $m.name.Trim()) { & $bad 'name is needed: the machine''s name in hc machine ls' "[$i].name" }
        else {
          if ($m.name.Trim() -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { & $bad "'$($m.name)': a machine name has letters, digits, . _ - only" "[$i].name" }
          if ($seen.ContainsKey($m.name.Trim().ToLower())) { & $bad "'$($m.name)' is listed twice" "[$i].name" }
          $seen[$m.name.Trim().ToLower()] = $true
        }
        $may = 'lanes'
        if ('may' -in $has) {
          if (-not ($m.may -is [string]) -or ([string]$m.may).Trim().ToLower() -notin @('lanes', 'roles')) { & $bad "'$($m.may)': use lanes or roles" "[$i].may" }
          else { $may = $m.may.Trim().ToLower() }
        }
        $roleCount = 0
        if ('roles' -in $has) {
          if (-not ($m.roles -is [array]) -or @(@($m.roles) | Where-Object { -not ($_ -is [string]) -or -not $_.Trim() }).Count) { & $bad 'use a list of role names, such as ["tester"]' "[$i].roles" }
          else { $roleCount = @($m.roles).Count }
        }
        if ($may -eq 'roles' -and 'roles' -in $has -and $roleCount -eq 0) { & $warn 'may is "roles" but the list is empty: the machine takes no role' "[$i].roles" }
        elseif ($may -eq 'roles' -and 'roles' -notin $has) { & $warn 'may is "roles" but no roles are listed: the machine takes no role' "[$i].roles" }
        if ($may -eq 'lanes' -and $roleCount -gt 0) { & $warn 'roles are ignored while may is "lanes"' "[$i].roles" }
        if ('maxLanes' -in $has) {
          $ml = $m.maxLanes
          if (-not ($ml -is [int] -or $ml -is [long]) -or [long]$ml -lt 1 -or [long]$ml -gt 8) { & $bad 'use a whole number from 1 to 8' "[$i].maxLanes" }
        }
        if ('repoPath' -in $has) {
          if (-not ($m.repoPath -is [string]) -or -not $m.repoPath.Trim()) { & $bad 'use a text: the clone''s path on the machine' "[$i].repoPath" }
          elseif ($m.repoPath -match '^[A-Za-z]:[\\/]' -or $m.repoPath.Contains('\')) { & $warn 'looks like a Windows path: use the machine''s own path (/home/me/app)' "[$i].repoPath" }
          elseif ($m.repoPath.Trim().StartsWith('~')) { & $warn 'write the full path: the check does not expand ~' "[$i].repoPath" }
        }
      }
    }
    'deny' {
      $agents = $script:selAgents
      if ($v -is [string] -or $v -is [array]) {
        foreach ($a in @($v)) { if ([string]$a -notin $agents) { & $bad "unknown agent '$a' (use $($agents -join ', '))" '' } }
        return
      }
      if (-not (Test-ConfigObject $v)) { return (& $bad 'use a list of agents, or agent -> true / "except <kinds>" / { "except": [...] }' '') }
      foreach ($p in @(Get-ObjPairs $v)) {
        if ($p.k -notin $agents) { & $bad "unknown agent '$($p.k)' (use $($agents -join ', '))" ".$($p.k)"; continue }
        if ($null -eq $p.v -or $p.v -is [bool] -or $p.v -is [string]) { continue }
        if (-not (Test-ConfigObject $p.v) -or -not (Find-ConfigNode $p.v @('except')).found) { & $bad 'use true, false, "except <kinds>" or { "except": [...] }' ".$($p.k)" }
      }
    }
    'planModels' { }   # checked per vendor by Test-ConfigPlans, which knows the agent
    'planGroups' { }
  }
}

# Walk one settings file against the catalog. Unknown keys are warnings: old and newer configs keep working.
function Test-ConfigTree([string]$file, $obj, [string[]]$at, $names, $out, [string]$label) {
  foreach ($p in @(Get-ObjPairs $obj)) {
    if ($p.k.StartsWith('$')) { continue }
    $segs = @(@($at) + $p.k)
    $key = $segs -join '.'
    $entry = Find-ConfigEntry $file $segs
    if ($entry) {
      foreach ($m in @(Test-ConfigValue $entry $p.v $names)) { Add-ConfigProblem $out $m.level $label "$key$($m.sub)" $m.what }
      # Keys with an entry of their own inside a free map (selection.refiner.use) are checked too.
      if ($entry.type -eq 'object' -and (Test-ConfigObject $p.v)) {
        foreach ($q in @(Get-ObjPairs $p.v)) {
          $sub = Find-ConfigEntry $file @($segs + $q.k)
          if ($sub) { foreach ($m in @(Test-ConfigValue $sub $q.v $names)) { Add-ConfigProblem $out $m.level $label "$key.$($q.k)$($m.sub)" $m.what } }
        }
      }
    } elseif (@(Get-ConfigChildren $file $segs).Count) {
      if (Test-ConfigObject $p.v) { Test-ConfigTree $file $p.v $segs $names $out $label }
      else { Add-ConfigProblem $out 'error' $label $key 'must be an object (a group of settings)' }
    } else {
      Add-ConfigProblem $out 'warning' $label $key 'not in the catalog'
    }
  }
}

function Add-ConfigProblem($out, [string]$level, [string]$label, [string]$key, [string]$what) {
  $line = "${label}:${key}: $what"
  if ($level -eq 'error') { [void]$out.errors.Add($line) } else { [void]$out.warnings.Add($line) }
}

# D-042: what each vendor says about its plan.
function Test-ConfigPlans($json, $names, $out, [string]$label) {
  foreach ($v in @(Get-ObjPairs $json)) {
    if ($v.k -notin @('claude', 'codex', 'antigravity')) { Add-ConfigProblem $out 'warning' $label "plans.$($v.k)" 'unknown vendor (the relay reads claude, codex, antigravity)'; continue }
    if ($null -eq $v.v) { continue }
    if (-not (Test-ConfigObject $v.v)) { Add-ConfigProblem $out 'error' $label "plans.$($v.k)" 'must be an object (plan, models, ...)'; continue }
    $known = @($names[$v.k].Keys | Sort-Object)
    foreach ($p in @(Get-ObjPairs $v.v)) {
      $key = "plans.$($v.k).$($p.k)"
      $entry = Find-ConfigEntry 'plans' @($v.k, $p.k)
      if (-not $entry) { Add-ConfigProblem $out 'warning' $label $key 'not in the catalog'; continue }
      foreach ($m in @(Test-ConfigValue $entry $p.v $names)) { Add-ConfigProblem $out $m.level $label "$key$($m.sub)" $m.what }
      if ($p.k -eq 'models') {
        if (Test-ConfigObject $p.v) { Add-ConfigProblem $out 'error' $label $key 'use a list of model names' }
        else { foreach ($model in @($p.v)) { if (([string]$model).ToLower() -notin $known) { Add-ConfigProblem $out 'error' $label $key "unknown model '$model' ($($v.k): $($known -join ', '))" } } }
      } elseif ($p.k -eq 'groups') {
        if (-not (Test-ConfigObject $p.v)) { Add-ConfigProblem $out 'error' $label $key 'must be an object (group -> models)'; continue }
        foreach ($g in @(Get-ObjPairs $p.v)) {
          foreach ($model in @($g.v)) { if (([string]$model).ToLower() -notin $known) { Add-ConfigProblem $out 'warning' $label "$key.$($g.k)" "unknown model '$model' ($($v.k): $($known -join ', '))" } }
        }
      } elseif ($p.k -eq 'windows') {
        foreach ($w in @($p.v)) { if ([string]$w -notin @('fiveHour', 'week')) { Add-ConfigProblem $out 'warning' $label $key "unknown window '$w' (fiveHour, week)" } }
      } elseif ($p.k -eq 'relayCapPercent') {
        if (($p.v -is [int] -or $p.v -is [long] -or $p.v -is [double] -or $p.v -is [decimal]) -and [double]$p.v -gt 100) { Add-ConfigProblem $out 'error' $label $key 'use 0 to 100' }
      }
    }
  }
}

function New-ConfigReport { return @{ errors = (New-Object System.Collections.ArrayList); warnings = (New-Object System.Collections.ArrayList) } }

# One settings file ('defaults' | 'project' | 'plans'). $path may name a copy elsewhere.
# @{ errors; warnings; path; exists }
function Test-ConfigFileOf($ctx, [string]$file, [string]$path = '') {
  if (-not $path) { $path = Get-ConfigPath $ctx $file }
  $out = New-ConfigReport; $out.path = $path
  $label = @{ defaults = 'relay-defaults.json'; project = 'relay-profile.json'; plans = 'subscriptions.json' }[$file]
  $f = Read-ConfigFile $path
  $out.exists = $f.exists
  if (-not $f.exists) { return $out }
  if ($f.error) { Add-ConfigProblem $out 'error' $label '(file)' $f.error; return $out }
  $defaults = if ($file -eq 'defaults') { $f.json } else { (Read-ConfigFile (Get-ConfigPath $ctx 'defaults')).json }
  $names = Get-ConfigModelNames $defaults
  try {
    if ($file -eq 'plans') { Test-ConfigPlans $f.json $names $out $label }
    else { Test-ConfigTree $file $f.json @() $names $out $label }
    if ($file -eq 'defaults') {
      # The engine's own check of what it ignores in a quality block (T-017).
      foreach ($w in @(Get-BadQualityLevels (Find-ConfigNode $f.json @('quality')).value 'quality')) {
        if (-not $w) { continue }
        $key = ($w -split ':')[0]
        if (-not @($out.errors | Where-Object { $_.StartsWith("${label}:${key}:") }).Count) { Add-ConfigProblem $out 'error' $label $key (($w -replace '^[^:]*:\s*', '') -replace ':\s*ignored$', '') }
      }
      $team = Find-ConfigNode $f.json @('team')
      if ($team.found -and $team.value -is [string]) {
        $n = $team.value.Trim().ToLower()
        if ($n -ne 'coding' -and -not (Find-ConfigNode $f.json @('teams', $n)).found -and -not (Find-TeamPack $n $ctx.folder)) { Add-ConfigProblem $out 'warning' $label 'team' "no team '$($team.value)' here (relay team list)" }
      }
      # T-043: a machine not added to Herdr yet is a warning (it may be added later). Only asks hc when a machine is listed.
      $mach = Find-ConfigNode $f.json @('machines')
      if ($mach.found -and $mach.value -is [array] -and (Get-Command Get-MachineKnown -ErrorAction SilentlyContinue)) {
        $known = Get-MachineKnown
        if ($known.ok) {
          $i = -1
          foreach ($m in @($mach.value)) {
            $i++
            if ($m -is [System.Management.Automation.PSCustomObject] -and $m.PSObject.Properties['name'] -and $m.name -is [string] -and $m.name.Trim()) {
              $nm = $m.name.Trim()
              if (-not @($known.machines | Where-Object { $_.name -ieq $nm }).Count) { Add-ConfigProblem $out 'warning' $label "machines[$i].name" "no machine '$nm' is added to Herdr here yet (hc machine add; docs/machines.md)" }
            }
          }
        }
      }
      $strong = Find-ConfigNode $f.json @('strengths')
      if ($strong.found) { foreach ($p in @(Get-ObjPairs $strong.value)) { if ($p.k -notin $script:selAgents) { Add-ConfigProblem $out 'warning' $label "strengths.$($p.k)" 'unknown agent' } } }
    }
    if ($file -eq 'project') {
      $def = Find-ConfigNode $f.json @('default')
      if ($def.found -and $def.value -is [string] -and $def.value) {
        # A copy, with the packs' profiles added as the engine adds them: also when there is no selection block (N1).
        $sel = (Find-ConfigNode $defaults @('selection')).value
        $sel = if (Test-ConfigObject $sel) { $sel | ConvertTo-Json -Depth 12 | ConvertFrom-Json } else { $null }
        $sel = Add-PackProfiles $sel $ctx.folder 3>$null
        if (-not (Find-Profile $def.value $f.json $sel) -and $def.value -ne 'team') { Add-ConfigProblem $out 'warning' $label 'default' "no profile '$($def.value)' (selection.profiles, this file's profiles, or a team's)" }
      }
    }
  } catch { Add-ConfigProblem $out 'error' $label '(file)' "could not be checked: $($_.Exception.Message)" }
  return $out
}

# One team pack, by relay-teams.ps1's validator, in the same file:key: message form.
function Test-ConfigPack([string]$dir) {
  $out = New-ConfigReport; $out.path = Join-Path $dir 'team.json'; $out.exists = $true
  $r = Test-TeamPack $dir
  $shape = { param($m) $m -replace '^([^:]+): ([^:]+): ', '$1:$2: ' }
  foreach ($m in $r.errors) { [void]$out.errors.Add((& $shape $m)) }
  foreach ($m in $r.warnings) { [void]$out.warnings.Add((& $shape $m)) }
  return $out
}

# What 'validate <what>' means: a list of @{ kind = 'defaults'|'project'|'plans'|'pack'; path }.
function Get-ConfigTargets($ctx, [string]$what, [switch]$Project) {
  $w = ([string]$what).Trim()
  $alias = @{ 'defaults' = 'defaults'; 'relay-defaults' = 'defaults'; 'relay-defaults.json' = 'defaults'
              'profile' = 'project'; 'project' = 'project'; 'relay-profile' = 'project'; 'relay-profile.json' = 'project'
              'plans' = 'plans'; 'subscriptions' = 'plans'; 'subscriptions.json' = 'plans' }
  if (-not $w -or $w -ieq 'all') {
    if ($Project) { return @(@{ kind = 'project'; path = (Get-ConfigPath $ctx 'project') }) }
    $t = @(@{ kind = 'defaults'; path = (Get-ConfigPath $ctx 'defaults') }, @{ kind = 'plans'; path = (Get-ConfigPath $ctx 'plans') })
    if ($ctx.folder) { $t += @{ kind = 'project'; path = (Get-ConfigPath $ctx 'project') } }
    foreach ($p in @((Get-TeamPacks $ctx.folder).Values)) { $t += @{ kind = 'pack'; path = $p.dir } }
    return $t
  }
  if ($w -notmatch '[\\/]' -and $alias.ContainsKey($w.ToLower())) {
    $k = $alias[$w.ToLower()]
    return @(@{ kind = $k; path = (Get-ConfigPath $ctx $k); named = $true })
  }
  $name = $w -replace '^team[:.]', ''
  if ($name -notmatch '[\\/]') {
    $pack = Find-TeamPack $name $ctx.folder
    if ($pack) { return @(@{ kind = 'pack'; path = $pack.dir }) }
  }
  $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($w)
  if (Test-Path -LiteralPath $full -PathType Container) {
    if (Test-Path -LiteralPath (Join-Path $full 'team.json')) { return @(@{ kind = 'pack'; path = $full }) }
  } elseif (Test-Path -LiteralPath $full -PathType Leaf) {
    $leaf = (Split-Path $full -Leaf).ToLower()
    if ($leaf -eq 'team.json') { return @(@{ kind = 'pack'; path = (Split-Path $full -Parent) }) }
    if ($alias.ContainsKey($leaf)) { return @(@{ kind = $alias[$leaf]; path = $full; named = $true }) }
  }
  throw "Nothing to check called '$w'. Use: all, defaults, plans, profile, a team's name, or the path of one of those files."
}

# Runs the checks and returns @{ lines = @(@{ level; text }); errors = <count> }.
function Invoke-ConfigValidate($ctx, [string]$what, [switch]$Project) {
  $lines = New-Object System.Collections.ArrayList
  $errors = 0
  foreach ($t in @(Get-ConfigTargets $ctx $what -Project:$Project)) {
    $r = if ($t.kind -eq 'pack') { Test-ConfigPack $t.path } else { Test-ConfigFileOf $ctx $t.kind $t.path }
    if (-not $r.exists) {
      if ($t.named -or $Project) { [void]$lines.Add(@{ level = 'info'; text = "$($r.path): not there (the built-in defaults apply)" }) }
      continue
    }
    foreach ($m in $r.errors) { [void]$lines.Add(@{ level = 'error'; text = "ERROR $m" }) }
    foreach ($m in $r.warnings) { [void]$lines.Add(@{ level = 'warning'; text = "warn  $m" }) }
    $errors += $r.errors.Count
    if ($r.errors.Count) { [void]$lines.Add(@{ level = 'error'; text = "$($r.path): $($r.errors.Count) error(s)" }) }
    else { [void]$lines.Add(@{ level = 'ok'; text = "$($r.path): ok$(if ($r.warnings.Count) { " ($($r.warnings.Count) warning(s))" })" }) }
  }
  return @{ lines = @($lines.ToArray()); errors = $errors }
}

# 'relay config keys | get | validate | set | unset | diff | undo' (docs/config.md). Returns the exit code.
# $Value/$HasValue/$ValueFile and -Yes belong to the commands that write (relay-config-write.ps1).
function Invoke-ConfigCommand {
  param([string]$Cmd, [string]$Arg, [switch]$Project, [switch]$Json, [string]$Folder, [string]$HomeDir,
        [string]$Value = '', [switch]$HasValue, [string]$ValueFile = '', [switch]$Yes)
  $usage = @('Use: relay config keys [filter] | get <key> [-Project] [-Folder X] [-Json] | validate [file|all] [-Project] [-Folder X]',
             '     relay config set <key> <value | -ValueFile F> | unset <key>      [-Project] [-Folder X] [-Yes] [-Json]',
             '     relay config diff [file] | undo [file] [-Yes]                    [-Project] [-Folder X] [-Json]',
             '     -Yes writes without asking: only after the user has seen the diff and said yes.')
  $verb = ([string]$Cmd).Trim().ToLower()
  $writes = $verb -in @('set', 'unset', 'diff', 'undo')
  try {
    $ctx = New-ConfigContext $HomeDir $Folder
    $bad = ($Json -and -not $writes -and $verb -ne 'get') -or ($Yes -and $verb -notin @('set', 'unset', 'undo')) -or
           (($HasValue -or $ValueFile) -and $verb -ne 'set')
    if ($verb -in @('set', 'unset') -and -not $Arg) { $bad = $true }
    if ($verb -eq 'set' -and ([bool]$HasValue -eq [bool]$ValueFile)) { $bad = $true }   # one of the two
    if ($bad) { foreach ($l in $usage) { Write-Host $l }; return 1 }
    if ($writes) {
      $new = $null
      if ($verb -eq 'set') {
        $new = $Value
        if ($ValueFile) {
          $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ValueFile)
          if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "No file $full" }
          $new = [IO.File]::ReadAllText($full, [Text.Encoding]::UTF8).TrimEnd("`r", "`n")
        }
      }
      return (Invoke-ConfigWriteCommand $ctx $verb $Arg $new -Project:$Project -Yes:$Yes -Json:$Json)
    }
    switch ($verb) {
      'keys' {
        if ($Project) { foreach ($l in $usage) { Write-Host $l }; return 1 }
        foreach ($l in (Format-ConfigKeys $Arg)) { Write-Host $l }
        return 0
      }
      'get' {
        if (-not $Arg) { foreach ($l in $usage) { Write-Host $l }; return 1 }
        $r = Get-ConfigValue $ctx $Arg -Project:$Project
        if ($Json) { [Console]::Out.WriteLine((ConvertTo-ConfigResultJson $r)); return 0 }
        foreach ($l in (Format-ConfigResult $r)) { Write-Host $l }
        return 0
      }
      'validate' {
        $v = Invoke-ConfigValidate $ctx $Arg -Project:$Project
        $colour = @{ error = 'Red'; warning = 'Yellow'; ok = 'Green'; info = 'Gray' }
        foreach ($l in $v.lines) { Write-Host $l.text -ForegroundColor $colour[$l.level] }
        if ($v.errors) { return 1 }
        return 0
      }
      default { foreach ($l in $usage) { Write-Host $l }; return 1 }
    }
  } catch {
    if ($Json -and $writes) { [Console]::Out.WriteLine((ConvertTo-ConfigRefusalJson $verb $Arg $_.Exception.Message)) }
    elseif ($Json) { [Console]::Error.WriteLine($_.Exception.Message) } else { Write-Host $_.Exception.Message -ForegroundColor Red }
    return 1
  }
}
