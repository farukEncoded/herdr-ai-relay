# relay-select.ps1 - the relay's model-selection layer (D-034). Dot-sourced by ai-relay.ps1; also by tests/.
#
# For every stage it decides agent, model and effort from five levels, most specific first:
#   stage   : a switch for the running relay (relay switch ... / .ai/relay/SWITCH.json)
#   task    : the task file's "Relay:" line, e.g. "Relay: profile=content, executor=claude:sonnet@high, tester=claude:haiku"
#   run     : -Profile, -Stages/-Loop agents, -Model, -Effort given when the relay started
#   project : .ai/relay-profile.json (its "default" profile)
#   global  : relay-defaults.json "selection" (profile, per-agent models) and the team's agents and efforts
# Fields merge one by one: the agent comes from the most specific level that names one; the model from the most
# specific level that names one valid for that agent; the effort likewise. A value may be a chain, best first
# ("claude:sonnet|codex:sol"): the relay takes the first candidate that fits right now (quota, budget, listing).
#
# Spec grammar:  agent[:model][@effort]  |  model[@effort]  |  @effort  |  auto
#   agent  : claude | codex | antigravity (agy) | opencode (oc)
#   model  : a short name (claude: fable opus sonnet haiku; codex: sol astra terra luna; antigravity: hydrogen flash
#            opus sonnet gpt-oss; opencode: glm deepseek kimi ...), a version (sonnet-5.5), or a full id
#            (claude-sonnet-5-5, z-ai/glm-5.3, nvidia/...:free)
#   effort : low | medium | high | xhigh | max | default
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

# Read-TaskInfo reads the header lines with relay-queue.ps1's parser (T-007): load it when this file is used alone.
if (-not (Get-Command Read-TaskHeader -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'relay-queue.ps1') }

$script:selAgents = @('claude', 'codex', 'antigravity', 'opencode')
$script:selLevels = @('low', 'medium', 'high', 'xhigh', 'max', 'default')
# Short names per agent when the relay's own table isn't loaded yet ('relay switch' checks names before it is).
$script:selDefaultNames = @{
  claude = @{ fable = 1; opus = 1; sonnet = 1; haiku = 1 }; codex = @{ sol = 1; astra = 1; terra = 1; luna = 1 }
  antigravity = @{ hydrogen = 1; flash = 1; opus = 1; sonnet = 1; 'gpt-oss' = 1 }
  opencode = @{ glm = 1; 'glm-flash' = 1; deepseek = 1; nemotron = 1; kimi = 1; mimo = 1 }
}

function Sel-AgentName([string]$a) {
  $a = ([string]$a).Trim().ToLower()
  switch ($a) { 'agy' { return 'antigravity' } 'oc' { return 'opencode' } 'gemini' { return 'antigravity' } default { return $a } }
}

# Which agent owns a bare model name (first match in claude, codex, antigravity, opencode), or ''.
function Sel-AgentOfModel([string]$m, $names) {
  $m = ([string]$m).ToLower()
  if ($m -match '^claude-' -or $m -match '^(opus|sonnet|haiku|fable)-\d') { return 'claude' }
  if ($m -match '^gpt-\d') { return 'codex' }
  if ($m -match '^gemini-') { return 'antigravity' }
  if ($m.Contains('/')) { return 'opencode' }
  if (-not $names) { $names = $script:selDefaultNames }
  foreach ($a in $script:selAgents) { if ($names -and $names[$a] -and $names[$a].Contains($m)) { return $a } }
  return ''
}

# ---------- role kinds (D-040, T-001) ----------
# A team role's behaviour is keyed on its kind (plan, build, check, judge) and capabilities, never on its name.
# These pure helpers are shared by ai-relay.ps1 and the tools. Keep this file ASCII, PowerShell 5.1 compatible.

# The kind a role has when its team entry names none: an explicit kind wins, then the judge flag, then the once flag,
# then the legacy coding names. '' when it can't be told (the caller then errors, or the last role becomes the judge).
function Infer-RoleKind([string]$role, $r) {
  $role = ([string]$role).Trim().ToLower()
  if ($r) {
    if ($r.PSObject.Properties['kind'] -and ([string]$r.kind).Trim()) { return ([string]$r.kind).Trim().ToLower() }
    if ([bool]$r.judge) { return 'judge' }
    if ([bool]$r.once) { return 'plan' }
  }
  switch ($role) {
    'planner'  { return 'plan' }
    'executor' { return 'build' }
    'tester'   { return 'check' }
    'reviewer' { return 'judge' }
  }
  return ''
}

# The legacy coding name that stands for a kind (used as the middle lookup key and in config section names).
function Legacy-KindKey([string]$kind) {
  switch (([string]$kind).Trim().ToLower()) {
    'plan'  { return 'planner' }
    'build' { return 'executor' }
    'check' { return 'tester' }
    'judge' { return 'reviewer' }
  }
  return ''
}

# The config keys a role is looked up by, most specific first: its own name, its kind's legacy key (when different),
# then '*'. The refiner has no kind alias: it looks only under 'refiner' and '*'.
function Role-Keys([string]$role, [string]$kind) {
  $role = ([string]$role).Trim().ToLower()
  if ($role -eq 'refiner') { return @('refiner', '*') }
  $keys = @($role)
  $lk = Legacy-KindKey $kind
  if ($lk -and $lk -ne $role) { $keys += $lk }
  $keys += '*'
  return $keys
}

# The value of the first key present in $obj (a PSCustomObject or a hashtable), else $default.
function Pick-ByRole($obj, [string]$role, [string]$kind, $default) {
  if (-not $obj) { return $default }
  foreach ($k in @(Role-Keys $role $kind)) {
    if ($obj -is [System.Collections.IDictionary]) { if ($obj.Contains($k)) { return $obj[$k] } }
    elseif ($obj.PSObject.Properties[$k]) { return $obj.PSObject.Properties[$k].Value }
  }
  return $default
}

# Is any of the role's lookup keys in $list? (Gates a cap by an existing config list.)
function Role-InList([string]$role, [string]$kind, $list) {
  foreach ($k in @(Role-Keys $role $kind)) { if (@($list) -contains $k) { return $true } }
  return $false
}

# The built-in capability table, merged per cell under relay-defaults.json "roleKinds". Kind -> caps.
function Get-RoleKindsDefault {
  return @{
    plan  = @{ legacyKey = 'planner';  planGuide = $true; queuePlanner = $true; freeModels = $true }
    build = @{ legacyKey = 'executor'; effortFloor = 'high'; skipWhenDone = $true; refinerBefore = $true
               commitNudge = $true; explore = $true; freeModels = $true }
    check = @{ legacyKey = 'tester';   lowerEffort = @{ floor = 'low' }; passFail = $true; escalateOnMiss = $true
               freeModels = $true; basicModels = $true; trials = $true; stepDown = $true; explore = $true }
    judge = @{ legacyKey = 'reviewer'; lowerEffort = @{ floor = 'medium'; fixRoundsOnly = $true }; stepDown = $true
               freeModels = $true }
  }
}

# Merge relay-defaults.json "roleKinds" ($over, a PSCustomObject) over the built-in table, cell by cell.
function Merge-RoleKinds($over) {
  $def = Get-RoleKindsDefault
  $m = [ordered]@{}
  foreach ($k in @('plan', 'build', 'check', 'judge')) { $h = @{}; foreach ($p in $def[$k].GetEnumerator()) { $h[$p.Key] = $p.Value }; $m[$k] = $h }
  if ($over) {
    foreach ($kp in $over.PSObject.Properties) {
      $kind = $kp.Name.ToLower()
      if ($kind.StartsWith('_')) { continue }
      if (-not $m.Contains($kind)) { $m[$kind] = @{} }
      foreach ($cp in @($kp.Value.PSObject.Properties)) {
        if ($cp.Name.StartsWith('_')) { continue }
        $m[$kind][$cp.Name] = $cp.Value
      }
    }
  }
  return $m
}

# One spec -> @{ agent; model; effort; raw }. Empty fields mean "no opinion". Throws on a bad spec.
function Parse-Spec([string]$text, $names = $script:modelNames) {
  $raw = ([string]$text).Trim()
  $t = $raw.ToLower()
  $s = @{ agent = ''; model = ''; effort = ''; raw = $raw }
  if (-not $t -or $t -eq 'auto') { return $s }
  if ($t -eq 'here') { $s.agent = 'here'; return $s }   # the agent session that started the relay
  $at = $t.LastIndexOf('@')
  if ($at -ge 0) {
    $e = $t.Substring($at + 1).Trim(); $t = $t.Substring(0, $at).Trim()
    if ($e -notin $script:selLevels) { throw "Bad effort '$e' in '$raw' (use $($script:selLevels -join ', '))." }
    $s.effort = $e
  }
  if (-not $t -or $t -eq 'auto') { return $s }
  $colon = $t.IndexOf(':')
  $head = if ($colon -ge 0) { $t.Substring(0, $colon) } else { $t }
  if ($colon -ge 0 -and -not $head.Contains('/') -and (Sel-AgentName $head) -in $script:selAgents) {
    $s.agent = Sel-AgentName $head
    $s.model = $t.Substring($colon + 1).Trim()
  } elseif ((Sel-AgentName $t) -in $script:selAgents) {
    $s.agent = Sel-AgentName $t
  } else {
    $owner = Sel-AgentOfModel $t $names
    if (-not $owner) { throw "Unknown agent or model '$raw'. Use agent[:model][@effort], e.g. claude:sonnet@high or codex:sol." }
    $s.agent = $owner; $s.model = $t
  }
  if ($s.model -and $s.model -notmatch '^[a-z0-9][a-z0-9.\-/:_]*$') { throw "Bad model name in '$raw'." }
  if ($s.model -eq 'auto') { $s.model = '' }
  return $s
}

# "a|b~c" -> array of specs (a chain, best first). "~" joins equally good candidates into one group (spec.group):
# within a group the relay starts the one whose plan has the most quota left (D-035).
# A trailing "!" makes the chain final (D-037): no fallback beyond what it lists (spec.final on every candidate).
function Parse-Chain([string]$text, $names = $script:modelNames) {
  $list = @(); $g = 0
  $t = ([string]$text).Trim()
  $final = $t.EndsWith('!')
  if ($final) { $t = $t.TrimEnd('!').Trim() }
  foreach ($p in ($t -split '\|')) {
    if (-not $p.Trim()) { continue }
    foreach ($q in ($p -split '~')) { if ($q.Trim()) { $s = Parse-Spec $q $names; $s.group = $g; $s.final = $final; $list += ,$s } }
    $g++
  }
  return ,$list
}

# A task's labels (D-035): "Labels: kind=ui, size=M, risk=low" (or separate "Kind:", "Size:", "Risk:" lines).
function Read-Labels([string]$text) {
  $l = @{ kind = ''; size = ''; risk = '' }
  $m = [regex]::Match($text, '(?im)^\W*Labels\W*:\s*([^\r\n]+)')
  if ($m.Success) {
    foreach ($kv in [regex]::Matches($m.Groups[1].Value, '(kind|size|risk)\s*=\s*([A-Za-z\-]+)')) { $l[$kv.Groups[1].Value.ToLower()] = $kv.Groups[2].Value.ToLower() }
  }
  foreach ($k in @('kind', 'size', 'risk')) {
    if (-not $l[$k]) { $x = [regex]::Match($text, "(?im)^\W*$k\W*:\s*([A-Za-z\-]+)"); if ($x.Success) { $l[$k] = $x.Groups[1].Value.ToLower() } }
  }
  if ($l.size) { $l.size = $l.size.ToUpper() }
  if ($l.risk -eq 'med') { $l.risk = 'medium' }
  return $l
}

# T-052 (D-099): planners write kinds the matrix doesn't list ('test', 'testing', 'fullstack': 11 lines for one task on 5-6 Dec).
# These are known aliases of a listed kind: the level it gets is that kind's, and it learns with it (the stage's taskKind
# is the resolved key). A kind the user's selection.kinds lists under the written name always wins over the alias.
$script:kindAliases = @{ test = 'tests'; testing = 'tests'; fullstack = 'backend' }
# The selection.kinds key a task's written kind stands for. @{ kind = the key ('' = unknown); written = the kind as written
# (lower case); known; alias = $true when the key is another name than the written one }. A name that starts with '_'
# (selection.kinds has a '_help' member) is never a kind; an alias counts only when its target is listed too.
function Resolve-TaskKind($kind, $sel) {
  $w = ([string]$kind).Trim().ToLower()
  $r = @{ kind = ''; written = $w; known = $false; alias = $false }
  if (-not $w -or $w.StartsWith('_') -or -not $sel -or -not $sel.PSObject.Properties['kinds'] -or -not $sel.kinds) { return $r }
  $listed = { param($n) [bool]($n -and -not $n.StartsWith('_') -and $sel.kinds.PSObject.Properties[$n]) }
  if (& $listed $w) { $r.kind = $w; $r.known = $true; return $r }
  if ($script:kindAliases.ContainsKey($w) -and (& $listed $script:kindAliases[$w])) { $r.kind = $script:kindAliases[$w]; $r.known = $true; $r.alias = $true }
  return $r
}

# The role set a task's labels give (D-035): the kind's chains (as the tuner reordered them), then the risk and size
# rules. $null when the task has no known kind (a known alias counts, T-052). Returns a pscustomobject like a profile (role -> chain text).
function Kind-Profile($labels, $sel, $tuning, [string[]]$buildKeys = @()) {
  if (-not $buildKeys -or -not $buildKeys.Count) { $buildKeys = @('executor') }
  if (-not $labels -or -not $labels.kind -or -not $sel -or -not $sel.kinds) { return $null }
  $rk = (Resolve-TaskKind $labels.kind $sel).kind
  if (-not $rk) { return $null }
  $m = [ordered]@{}
  foreach ($p in $sel.kinds.$rk.PSObject.Properties) { if ($p.Name -notin @('use', '_help')) { $m[$p.Name] = [string]$p.Value } }
  if ($tuning -and $tuning.kinds -and $tuning.kinds.PSObject.Properties[$rk]) {
    foreach ($p in $tuning.kinds.$rk.PSObject.Properties) { if ($p.Value) { $m[$p.Name] = [string]$p.Value } }
  }
  if ($labels.risk -and $sel.risk -and $sel.risk.PSObject.Properties[$labels.risk]) {
    foreach ($p in $sel.risk.($labels.risk).PSObject.Properties) { if (-not $p.Name.StartsWith('_')) { $m[$p.Name] = [string]$p.Value } }
  }
  if ($labels.size -and $sel.size -and $sel.size.PSObject.Properties[$labels.size]) {
    $sz = $sel.size.($labels.size)
    if ($sz.executorEffort) {
      foreach ($bk in $buildKeys) { if ($m.Contains($bk)) {
        $m[$bk] = (([string]$m[$bk]) -split '\|' | ForEach-Object { (($_ -split '~') | ForEach-Object { ($_ -replace '@[a-z]+$', '') + "@$($sz.executorEffort)" }) -join '~' }) -join '|'
      } }
    }
  }
  if ($sel.refiner -and $sel.refiner.use -and -not $m.Contains('refiner')) { $m['refiner'] = [string]$sel.refiner.use }
  return [pscustomobject]$m
}

# Does this task get a refiner stage? (Size or risk listed in selection.refiner.when.)
function Needs-Refiner($labels, $sel) {
  if (-not $labels -or -not $sel -or -not $sel.refiner -or -not $sel.refiner.when) { return $false }
  return (($labels.size -and $labels.size -in @($sel.refiner.when.sizes)) -or ($labels.risk -and $labels.risk -in @($sel.refiner.when.risks)))
}

# Order candidates inside each "~" group by quota headroom (higher first), keeping the groups in order.
function Sort-ByHeadroom($cands, [scriptblock]$headroom) {
  # (Sort-Object has no -Stable in Windows PowerShell 5.1, so the position breaks ties.)
  $out = @(); $i = 0
  $rows = @(foreach ($c in $cands) { [pscustomobject]@{ c = $c; g = $(if ($null -ne $c.group) { [int]$c.group } else { 1000 + $i }); i = $i; h = 0.0 }; $i++ })
  foreach ($grp in @($rows | Group-Object g | Sort-Object { ($_.Group | Measure-Object i -Minimum).Minimum })) {
    if ($grp.Count -gt 1) { foreach ($r in $grp.Group) { $r.h = [double](& $headroom $r.c) } }
    $out += @($grp.Group | Sort-Object -Property @{ Expression = 'h'; Descending = $true }, @{ Expression = 'i'; Descending = $false } | ForEach-Object { $_.c })
  }
  return ,$out
}

# A task file's Relay: line (or any "role=spec, ..." text) -> @{ profile; roles = ordered role -> chain }.
# Old lines ("Relay: executor=codex, tester=claude") read the same way. Keys may be role or role.recheck.
function Parse-RelayLine([string]$line, $names = $script:modelNames) {
  $r = @{ profile = ''; roles = [ordered]@{} }
  $t = ([string]$line) -replace '^\W*Relay\W*:', ''
  foreach ($part in ($t -split '[,;]')) {
    $kv = $part.Trim() -split '=', 2
    if ($kv.Count -ne 2) { continue }
    # Markdown around the line (**Relay:** `...`) leaves * and ` on the edges.
    $k = ($kv[0] -replace '^[^A-Za-z]+', '').Trim().ToLower(); $v = $kv[1].Trim().Trim('`', '"', "'", '*', ' ')
    # ("!" ends a final chain; Trim above must not have eaten it: it isn't in the trim set.)
    if (-not $k -or -not $v) { continue }
    if ($k -eq 'profile') { $r.profile = $v.ToLower(); continue }
    if ($k -notmatch '^[a-z][a-z0-9-]*(\.recheck)?$') { continue }
    $r.roles[$k] = Parse-Chain $v $names
  }
  return $r
}

# A profile object (from JSON: role -> "spec|spec" or [spec, spec]) -> ordered role -> chain.
function Convert-Profile($p, $names = $script:modelNames) {
  $m = [ordered]@{}
  if (-not $p) { return $m }
  foreach ($prop in $p.PSObject.Properties) {
    $k = $prop.Name.ToLower()
    if ($k.StartsWith('_') -or $k -eq 'extends' -or $k -notmatch '^[a-z][a-z0-9-]*(\.recheck)?$') { continue }
    $v = $prop.Value
    $text = if ($v -is [array]) { ($v | ForEach-Object { [string]$_ }) -join '|' } else { [string]$v }
    if ($text.Trim()) { $m[$k] = Parse-Chain $text $names }
  }
  return $m
}

# A named profile: the project's own (.ai/relay-profile.json "profiles") wins over relay-defaults.json "selection.profiles".
# "extends": "content-site" starts from that profile (looked up the same way) and changes only the roles it names.
function Find-Profile([string]$name, $project, $global, [int]$depth = 0) {
  $name = ([string]$name).Trim().ToLower()
  if (-not $name -or $depth -gt 4) { return $null }
  $own = $null
  foreach ($src in @($project, $global)) {
    if ($src -and $src.PSObject.Properties['profiles'] -and $src.profiles.PSObject.Properties[$name]) { $own = $src.profiles.$name; break }
  }
  if (-not $own) { return $null }
  if (-not $own.PSObject.Properties['extends'] -or -not $own.extends) { return $own }
  $base = $null
  $bn = ([string]$own.extends).Trim().ToLower()
  # A project profile may extend the global profile of the same name ("content" extends "content").
  if ($bn -eq $name -and $global -and $global.PSObject.Properties['profiles'] -and $global.profiles.PSObject.Properties[$bn]) { $base = $global.profiles.$bn }
  else { $base = Find-Profile $bn $project $global ($depth + 1) }
  if (-not $base) { return $own }
  $m = [ordered]@{}
  foreach ($p in $base.PSObject.Properties) { $m[$p.Name] = $p.Value }
  foreach ($p in $own.PSObject.Properties) { if ($p.Name -ne 'extends') { $m[$p.Name] = $p.Value } }
  return [pscustomobject]$m
}

# Is this model name usable for this agent? (Model-Args throws if not.)
function Sel-ModelFits([string]$agent, [string]$model) {
  if (-not $model -or $model -eq 'default') { return $true }
  try { [void](Model-Args $agent $model); return $true } catch { return $false }
}

# The merge. $layers: ordered list of @{ source; roles = role -> chain } (most specific first).
# $base: @{ agent; effort } of the team role. $agentModels: relay-defaults selection.agentModels (agent -> role -> model).
# Returns @{ candidates = @(@{ agent; model; effort; agentFrom; modelFrom; effortFrom; explicitModel }); notes }.
function Resolve-Role([string]$role, $layers, $base, $agentModels, [string[]]$keys = @()) {
  if (-not $keys -or -not $keys.Count) { $keys = @($role) }
  $notes = @()
  $explicit = @('stage', 'task', 'run')
  # Within a layer the exact name beats the legacy kind key, which beats '*': take the first key present.
  $rolesOf = { param($h) foreach ($key in $keys) { if ($h.Contains($key)) { return $h[$key] } } return $null }
  $chain = $null; $agentFrom = 'team'; $ai = $layers.Count
  for ($k = 0; $k -lt $layers.Count; $k++) {
    $c = & $rolesOf $layers[$k].roles
    if ($c -and @($c | Where-Object { $_.agent }).Count) { $chain = @($c | Where-Object { $_.agent }); $agentFrom = $layers[$k].source; $ai = $k; break }
  }
  if (-not $chain) { $chain = @(@{ agent = [string]$base.agent; model = ''; effort = ''; raw = '' }) }
  # A model (or effort) named at a MORE specific level than the one that chose the agent wins over the chain's own:
  # run -Model tester=sonnet beats a project profile's "tester=claude:haiku", as long as it is a model of that agent.
  $find = {
    param([string]$field, [string]$agent, [int]$from, [int]$to)
    for ($k = $from; $k -lt $to; $k++) {
      foreach ($s in @(& $rolesOf $layers[$k].roles)) {
        if (-not $s -or -not $s.$field) { continue }
        if ($s.agent -and $s.agent -ne $agent) { continue }
        if ($field -eq 'model' -and -not (Sel-ModelFits $agent $s.model)) { continue }
        return @{ value = [string]$s.$field; source = $layers[$k].source }
      }
    }
    return $null
  }
  $cands = @()
  foreach ($c in $chain) {
    $x = @{ agent = $c.agent; model = $c.model; effort = $c.effort; agentFrom = $agentFrom; group = $c.group; final = [bool]$c.final
            modelFrom = $(if ($c.model) { $agentFrom } else { '' }); effortFrom = $(if ($c.effort) { $agentFrom } else { '' }) }
    if ($x.model -and -not (Sel-ModelFits $x.agent $x.model)) { $notes += "$($x.model) is not a $($x.agent) model: ignored"; $x.model = ''; $x.modelFrom = '' }
    $hit = & $find 'model' $x.agent 0 $ai
    if ($hit) { $x.model = $hit.value; $x.modelFrom = $hit.source }
    if (-not $x.model) {
      $hit = & $find 'model' $x.agent ($ai + 1) $layers.Count
      if ($hit) { $x.model = $hit.value; $x.modelFrom = $hit.source }
    }
    foreach ($L in $layers) {
      foreach ($s in @(& $rolesOf $L.roles)) {
        if ($s -and $s.model -and (-not $s.agent -or $s.agent -eq $x.agent) -and -not (Sel-ModelFits $x.agent $s.model)) { $notes += "$($L.source) model $($s.model) doesn't fit $($x.agent): skipped" }
      }
    }
    if (-not $x.model -and $agentModels -and $agentModels.PSObject.Properties[$x.agent]) {
      $am = $agentModels.($x.agent)
      $m = ''
      foreach ($key in $keys) { if ($am.PSObject.Properties[$key]) { $m = [string]$am.PSObject.Properties[$key].Value; break } }
      if (-not $m -and $am.PSObject.Properties['*']) { $m = [string]$am.'*' }
      if ($m -and (Sel-ModelFits $x.agent $m)) { $x.model = $m; $x.modelFrom = 'auto' }
    }
    $hit = & $find 'effort' $x.agent 0 $ai
    if ($hit) { $x.effort = $hit.value; $x.effortFrom = $hit.source }
    if (-not $x.effort) {
      $hit = & $find 'effort' $x.agent ($ai + 1) $layers.Count
      if ($hit) { $x.effort = $hit.value; $x.effortFrom = $hit.source }
    }
    if (-not $x.effort -and $base.effort) { $x.effort = [string]$base.effort; $x.effortFrom = 'team' }
    $x.explicitModel = ($x.modelFrom -in $explicit)
    $cands += ,$x
  }
  return @{ candidates = $cands; notes = $notes }
}

# Step one model down the agent's ladder (best first), not below the floor. '' when no step is possible.
function Step-Down([string]$agent, [string]$model, $ladders, [string]$floor) {
  if (-not $ladders -or -not $ladders.PSObject.Properties[$agent]) { return '' }
  $lad = @($ladders.$agent | ForEach-Object { ([string]$_).ToLower() })
  $cur = ([string]$model).ToLower()
  foreach ($k in $lad) { if ($cur -and $cur.Contains($k)) { $cur = $k; break } }
  $ix = [array]::IndexOf($lad, $cur)
  if ($ix -lt 0 -or $ix -ge $lad.Count - 1) { return '' }
  $fx = if ($floor) { [array]::IndexOf($lad, $floor.ToLower()) } else { $lad.Count - 1 }
  if ($fx -lt 0) { $fx = $lad.Count - 1 }
  if ($ix + 1 -gt $fx) { return '' }
  return $lad[$ix + 1]
}

# Step one model up the agent's ladder (the same ladders as Step-Down). '' at the top or off the ladder.
function Step-Up([string]$agent, [string]$model, $ladders) {
  if (-not $ladders -or -not $ladders.PSObject.Properties[$agent]) { return '' }
  $lad = @($ladders.$agent | ForEach-Object { ([string]$_).ToLower() })
  $cur = ([string]$model).ToLower()
  foreach ($k in $lad) { if ($cur -and $cur.Contains($k)) { $cur = $k; break } }
  $ix = [array]::IndexOf($lad, $cur)
  if ($ix -le 0) { return '' }
  return $lad[$ix - 1]
}

# ---------- Quality levels (T-017, D-043, D-055) ----------
# One level (standard, high, max) turned into each role's chain and effort by the role's KIND. 'high' is all 'inherit'
# with shift 0: it changes nothing. Pure functions: the plan, deny and dominated checks come in as a script block.
$script:qualityLevels = @('standard', 'high', 'max')
$script:effortLadder = @('low', 'medium', 'high', 'xhigh', 'max')

# The built-in table. chain: inherit (what the layers below pick), up / down (one step on the agent's ladder) or a spec
# chain ("claude:opus|claude:sonnet"). refiner, stepDown, budgetShare and the judge's secondOpinion: T-018 / T-019.
# A judge cell may also name "secondOpinionSpec" (unset = the next different model of the judge's own chain).
function Get-QualityDefault {
  return @{
    default = 'high'
    escalate = $true   # T-030: a failed round raises the next fix round's build and judge one level
    levels  = @{
      standard = @{
        plan  = @{ chain = 'inherit'; effortShift = -1 }
        build = @{ chain = 'down';    effortShift = 0 }
        check = @{ chain = 'down';    effortShift = -1 }
        judge = @{ chain = 'inherit'; effortShift = -1; secondOpinion = $false }
        refiner = 'never'; stepDown = $true; budgetShare = 0.5
      }
      high = @{
        plan  = @{ chain = 'inherit'; effortShift = 0 }
        build = @{ chain = 'inherit'; effortShift = 0 }
        check = @{ chain = 'inherit'; effortShift = 0 }
        judge = @{ chain = 'inherit'; effortShift = 0; secondOpinion = $false }
        refiner = 'auto'; stepDown = $true; budgetShare = 1.0
      }
      max = @{
        plan  = @{ chain = 'up';      effortShift = 1 }
        build = @{ chain = 'up';      effortShift = 1 }
        check = @{ chain = 'inherit'; effortShift = 1 }
        judge = @{ chain = 'up';      effortShift = 1; secondOpinion = $true }
        refiner = 'always'; stepDown = $false; budgetShare = 1.5
      }
    }
  }
}

# The entries of a JSON object (PSCustomObject) or a hashtable as @{ k; v }, '_' keys left out.
function Get-ObjPairs($o) {
  if ($o -is [System.Collections.IDictionary]) {
    foreach ($k in @($o.Keys)) { if (-not ([string]$k).StartsWith('_')) { [pscustomobject]@{ k = [string]$k; v = $o[$k] } } }
  } elseif ($o -is [System.Management.Automation.PSCustomObject]) {
    foreach ($p in $o.PSObject.Properties) { if (-not $p.Name.StartsWith('_')) { [pscustomobject]@{ k = $p.Name; v = $p.Value } } }
  }
}

# The built-in table with each override ("quality" blocks, weakest first) laid over it cell by cell.
function Merge-Quality($overs) {
  $t = Get-QualityDefault
  foreach ($o in @($overs)) {
    foreach ($p in @(Get-ObjPairs $o)) {
      if ($p.k -eq 'default') {
        $d = ([string]$p.v).Trim().ToLower()
        if ($d -in $script:qualityLevels) { $t.default = $d }
      } elseif ($p.k -eq 'escalate') {
        if ($p.v -is [bool]) { $t.escalate = $p.v }
      } elseif ($p.k -eq 'levels') {
        foreach ($lv in @(Get-ObjPairs $p.v)) {
          $level = $lv.k.ToLower()
          if ($level -notin $script:qualityLevels) { continue }
          foreach ($c in @(Get-ObjPairs $lv.v)) {
            if ($c.k -in @('plan', 'build', 'check', 'judge')) {
              foreach ($cell in @(Get-ObjPairs $c.v)) { $t.levels[$level][$c.k.ToLower()][$cell.k] = $cell.v }
            } else { $t.levels[$level][$c.k] = $c.v }
          }
        }
      }
    }
  }
  return $t
}

# Which level, and who says so: the task's "Quality:" line > -Quality > the team's quality map > the global default
# (relay-defaults.json "quality", else built in). $teamOvers: the team's quality maps, weakest first.
function Resolve-QualityLevel([string]$taskLevel, [string]$runLevel, $teamOvers, $globalOver) {
  $notes = @()
  $t = ([string]$taskLevel).Trim().ToLower()
  if ($t) {
    if ($t -in $script:qualityLevels) { return @{ level = $t; source = 'task'; notes = $notes } }
    $notes += "unknown level in the task's Quality: line ('$t'; use $($script:qualityLevels -join ', ')): ignored"
  }
  $r = ([string]$runLevel).Trim().ToLower()
  if ($r -in $script:qualityLevels) { return @{ level = $r; source = 'run'; notes = $notes } }
  $team = ''
  foreach ($o in @($teamOvers)) {
    foreach ($p in @(Get-ObjPairs $o)) {
      if ($p.k -eq 'default' -and ([string]$p.v).Trim().ToLower() -in $script:qualityLevels) { $team = ([string]$p.v).Trim().ToLower() }
    }
  }
  if ($team) { return @{ level = $team; source = 'team'; notes = $notes } }
  return @{ level = (Merge-Quality @($globalOver)).default; source = 'global'; notes = $notes }
}

# What is wrong with a "quality" map, as @{ field; what } rows (team.json validation). Nothing = fine.
function Test-QualityMap($map) {
  $bad = { param($f, $w) [pscustomobject]@{ field = $f; what = $w } }
  if (-not ($map -is [System.Management.Automation.PSCustomObject])) { return (& $bad 'quality' 'must be an object ({ "default": ..., "levels": ... })') }
  $levels = $script:qualityLevels -join ', '
  foreach ($p in @(Get-ObjPairs $map)) {
    if ($p.k -ceq 'default') {
      if (([string]$p.v) -cnotin $script:qualityLevels) { & $bad 'quality.default' "unknown level '$($p.v)' (use $levels)" }
    } elseif ($p.k -ceq 'levels') {
      if (-not ($p.v -is [System.Management.Automation.PSCustomObject])) { & $bad 'quality.levels' 'must be an object (level -> kind -> settings)'; continue }
      foreach ($lv in @(Get-ObjPairs $p.v)) {
        $at = "quality.levels.$($lv.k)"
        if ($lv.k -cnotin $script:qualityLevels) { & $bad $at "unknown level '$($lv.k)' (use $levels)"; continue }
        if (-not ($lv.v -is [System.Management.Automation.PSCustomObject])) { & $bad $at 'must be an object'; continue }
        foreach ($c in @(Get-ObjPairs $lv.v)) {
          if ($c.k -ceq 'refiner') { if (([string]$c.v) -cnotin @('never', 'auto', 'always')) { & $bad "$at.refiner" 'use never, auto or always' } }
          elseif ($c.k -ceq 'stepDown') { if (-not ($c.v -is [bool])) { & $bad "$at.stepDown" 'use true or false' } }
          elseif ($c.k -ceq 'budgetShare') { if (-not ($c.v -is [int] -or $c.v -is [long] -or $c.v -is [double] -or $c.v -is [decimal]) -or [double]$c.v -le 0) { & $bad "$at.budgetShare" 'use a number above 0' } }
          elseif ($c.k -cin @('plan', 'build', 'check', 'judge')) {
            if (-not ($c.v -is [System.Management.Automation.PSCustomObject])) { & $bad "$at.$($c.k)" 'must be an object'; continue }
            foreach ($cell in @(Get-ObjPairs $c.v)) {
              $f = "$at.$($c.k).$($cell.k)"
              if ($cell.k -ceq 'chain') {
                $text = [string]$cell.v
                if ($text -cnotin @('inherit', 'up', 'down')) {
                  try { $chain = Parse-Chain $text; if (-not @($chain | Where-Object { $_.agent }).Count) { & $bad $f 'use inherit, up, down or a chain that names agents' } }
                  catch { & $bad $f $_.Exception.Message }
                }
              } elseif ($cell.k -ceq 'effortShift') {
                if (-not ($cell.v -is [int] -or $cell.v -is [long]) -or [long]$cell.v -notin @(-1, 0, 1)) { & $bad $f 'use -1, 0 or 1' }
              } elseif ($cell.k -ceq 'secondOpinion' -and $c.k -ceq 'judge') {
                if (-not ($cell.v -is [bool])) { & $bad $f 'use true or false' }
              } elseif ($cell.k -ceq 'secondOpinionSpec' -and $c.k -ceq 'judge') {
                try { $chain = Parse-Chain ([string]$cell.v); if (-not @($chain | Where-Object { $_.agent -and $_.agent -ne 'here' }).Count) { & $bad $f 'use a spec that names an agent, such as claude:sonnet@high' } }
                catch { & $bad $f $_.Exception.Message }
              } else { & $bad $f 'unknown setting (use chain, effortShift; judge also secondOpinion, secondOpinionSpec)' }
            }
          } else { & $bad "$at.$($c.k)" 'unknown key (use plan, build, check, judge, refiner, stepDown, budgetShare)' }
        }
      }
    } elseif ($p.k -ne 'escalate') { & $bad "quality.$($p.k)" 'unknown key (use default, levels)' }   # escalate: a warning (T-030)
  }
}

# An effort moved $shift steps on low < medium < high < xhigh < max, clamped at the ends; lowering stops at $floor (an
# effort already under it stays). '' when the effort isn't on the ladder ('' or 'default').
function Shift-Effort([string]$effort, [int]$shift, [string]$floor) {
  $lad = $script:effortLadder
  $i = [array]::IndexOf($lad, ([string]$effort).ToLower())
  if ($i -lt 0) { return '' }
  $n = [math]::Max(0, [math]::Min($lad.Count - 1, $i + $shift))
  if ($floor -and $shift -lt 0) {
    $f = [array]::IndexOf($lad, $floor.ToLower())
    if ($f -ge 0) { $n = [math]::Max($n, [math]::Min($f, $i)) }
  }
  return $lad[$n]
}

# Which picks a level may change, by where they came from (D-055): everything BELOW the level in the layer order.
# A task's own Quality: line sits above the task's labels and the run options; -Quality below those; a team or global
# level also below the project profile. A live 'relay quality' level ('switch', T-018) reaches the task's labels and
# lower, not the run options. A level raised after a failed round ('escalation') reaches what its $base level did, plus
# the project profile and the task's labels; never relay switch, Relay: lines or the escalate.tester rule.
function Get-QualityReach([string]$source, [string]$base = '') {
  $low = @('', 'auto', 'team', 'pack', 'global', 'step-down', 'explore')
  switch ($source) {
    'task'       { return @($low + @('project', 'project size', 'run', 'kind')) }
    'switch'     { return @($low + @('project', 'project size', 'kind')) }
    'run'        { return @($low + @('project', 'project size')) }
    'escalation' { return @(@(Get-QualityReach $base) + @('project', 'project size', 'kind') | Select-Object -Unique) }
    default      { return $low }
  }
}
function Get-LayerLabel([string]$from) {
  switch ($from) {
    'stage' { return 'relay switch' } 'task' { return "the task's Relay: line" } 'kind' { return "the task's labels" }
    'run' { return 'a run option' } 'project' { return 'the project profile' } 'project size' { return "the project's size" }
    'escalate' { return 'the escalation rule' } 'quality' { return "the level's own chain" } default { return $from }
  }
}

# ---------- Quality while a relay runs (T-018) ----------
# The level $steps above (never above max) / one below ('' under standard).
function Get-LevelAbove([string]$level, [int]$steps = 1) {
  $i = [array]::IndexOf($script:qualityLevels, $level)
  if ($i -lt 0) { return $level }
  return $script:qualityLevels[[math]::Min($script:qualityLevels.Count - 1, $i + [math]::Max(0, $steps))]
}
function Get-LevelBelow([string]$level) {
  $i = [array]::IndexOf($script:qualityLevels, $level)
  if ($i -le 0) { return '' }
  return $script:qualityLevels[$i - 1]
}
# A level's share of the OpenRouter caps (1 when unset or not a number above 0).
function Get-BudgetShare($table, [string]$level) {
  $s = 1.0
  try { $v = [double]$table.levels[$level].budgetShare; if ($v -gt 0) { $s = $v } } catch {}
  return $s
}
# An OpenRouter cap times the stage's share, never above the key's own limit. Share 1 (high) or none: the cap as it is.
function Scale-Budget([double]$cap, $share, $keyLimit) {
  if (-not $share -or [double]$share -eq 1) { return $cap }
  $v = [math]::Round($cap * [double]$share, 4)
  if ($keyLimit -and [double]$keyLimit -gt 0) { $v = [math]::Min($v, [double]$keyLimit) }
  return $v
}
# A failed round (check FAIL or the judge's CHANGES_REQUESTED, noted in $job.roundFailed) raises the next fix round's
# build and judge roles one step; $job.raise only grows within a task. $true when it did now.
# $escalate $false (relay-defaults.json quality.escalate, T-030): the failure is noted, nothing is raised.
function Step-QualityRaise($job, [bool]$escalate = $true) {
  if (-not $job.roundFailed) { return $false }
  $job.roundFailed = $false
  if (-not $escalate) { return $false }
  $job.raise = [int]$job.raise + 1
  return $true
}
# ---------- the switch for that raise: quality.escalate (T-030, D-062) ----------
# Only relay-defaults.json's top-level "quality" is read ($globalOver). Not set, or not true/false = on.
function Get-QualityEscalate($globalOver) { return [bool](Merge-Quality @($globalOver)).escalate }
# For 'relay explain': on or off, and where that comes from.
function Format-QualityEscalate($globalOver) {
  $set = @(Get-ObjPairs $globalOver | Where-Object { $_.k -eq 'escalate' })
  $from = 'relay-defaults.json quality.escalate'
  if (-not $set.Count) { $from += ': not set, so on' } elseif (-not ($set[0].v -is [bool])) { $from += ': not true or false, so on' }
  return "raise after a failed round: $(if (Get-QualityEscalate $globalOver) { 'on' } else { 'off' }) ($from)"
}
# The key in a team's or project's "quality" map does nothing: say so, once per place, so nobody thinks it works.
$script:escalateWarned = @{}
function Warn-EscalateElsewhere($map, [string]$where) {
  if (-not @(Get-ObjPairs $map | Where-Object { $_.k -eq 'escalate' }).Count -or $script:escalateWarned[$where]) { return }
  $script:escalateWarned[$where] = $true
  Write-Warning "$where.escalate is ignored: only relay-defaults.json's top-level quality.escalate turns the raise after a failed round off or on."
}

# ---------- the judge's second opinion at Max (T-019) ----------
# A risky task: Labels risk=high, or the task's own "Quality: max" line.
function Test-RiskyTask($labels, [string]$taskQuality) {
  return [bool](($labels -and ([string]$labels.risk) -eq 'high') -or ([string]$taskQuality).Trim().ToLower() -eq 'max')
}
# Does an approval need a second judge? Only a stage that ran at max, whose judge cell says secondOpinion, on a risky
# task, and only after APPROVED.
function Test-SecondOpinion([string]$level, $judgeCell, $labels, [string]$taskQuality, [string]$verdict) {
  if ($level -ne 'max' -or $verdict -cne 'APPROVED') { return $false }
  if (-not $judgeCell -or -not [bool]$judgeCell.secondOpinion) { return $false }
  return Test-RiskyTask $labels $taskQuality
}
# The stage rows (model-stats.jsonl) of attempts that ended blocked, waiting for the user (T-027): no verdict comes for
# them, so they say nothing about a model. Same relay, task and round, up to the blocked stage's number (a later re-run
# of the task counts). Returns a table of "relay|task|n".
function Get-BlockedStages($rows) {
  $last = @{}
  foreach ($r in @($rows)) {
    if (-not $r.blocked) { continue }
    $k = "$($r.relay)|$($r.task)|$($r.round)"
    if (-not $last.ContainsKey($k) -or [int]$r.n -gt $last[$k]) { $last[$k] = [int]$r.n }
  }
  $skip = @{}
  foreach ($r in @($rows)) {
    $k = "$($r.relay)|$($r.task)|$($r.round)"
    if ($last.ContainsKey($k) -and [int]$r.n -le $last[$k]) { $skip["$($r.relay)|$($r.task)|$($r.n)"] = $true }
  }
  return $skip
}
# A task file's verdict headings in file order, of either kind (T-021, D-060): '### Review ... | X' and
# '### Second opinion ... | X', X = APPROVED or CHANGES_REQUESTED. Returns @{ last = X or ''; count }.
function Get-VerdictHeadings([string]$text) {
  $m = [regex]::Matches($text, '(?im)^#{3,6}\s+(?:Review|Second opinion)[^\r\n]*\|\s*(APPROVED|CHANGES_REQUESTED)\s*\r?$')
  return @{ last = $(if ($m.Count) { $m[$m.Count - 1].Groups[1].Value.ToUpper() } else { '' }); count = $m.Count }
}
# The second judge: the first candidate whose model differs from the first judge's and that fits now. $first:
# @{ agent; id } (id = full model name, '' = the agent's own default, unknown). $modelId: agent, model -> that id.
# $fits: candidate -> '' or why not. An unknown model on the same agent could be the same one, so it doesn't count.
# Returns @{ pick = candidate or $null; why = reasons for those left out }.
function Pick-SecondJudge($candidates, $first, [scriptblock]$modelId, [scriptblock]$fits) {
  $why = @()
  foreach ($c in $candidates) {
    if (-not $c -or -not $c.agent) { continue }
    $id = [string](& $modelId ([string]$c.agent) ([string]$c.model))
    $same = if ($id -and $first.id) { $id -eq $first.id } else { [string]$c.agent -eq [string]$first.agent }
    if ($same) { $why += "$(Format-Cand $c): the first judge's model, or it may be"; continue }
    $r = [string](& $fits $c)
    if ($r) { $why += "$(Format-Cand $c): $r"; continue }
    return @{ pick = $c; why = $why }
  }
  return @{ pick = $null; why = $why }
}

# Levels a "quality" block of relay-defaults.json names that the merge ignores, as messages (T-017 review F1).
function Get-BadQualityLevels($map, [string]$where, [bool]$global = $true) {
  if ($null -eq $map) { return }
  $levels = $script:qualityLevels -join ', '
  if (-not ($map -is [System.Collections.IDictionary] -or $map -is [System.Management.Automation.PSCustomObject])) {
    return "$where must be an object ({ ""default"": ..., ""levels"": ... }): ignored"
  }
  foreach ($p in @(Get-ObjPairs $map)) {
    if ($p.k -eq 'default' -and ([string]$p.v).Trim().ToLower() -notin $script:qualityLevels) { "$where.default: unknown level '$($p.v)' (use $levels): ignored" }
    # T-030. Only the global block's counts; a team's is named by Warn-EscalateElsewhere instead.
    elseif ($p.k -eq 'escalate' -and $global -and -not ($p.v -is [bool])) { "$where.escalate: use true or false: ignored, so a failed round still raises the level" }
    elseif ($p.k -eq 'levels') {
      foreach ($lv in @(Get-ObjPairs $p.v)) { if ($lv.k.ToLower() -notin $script:qualityLevels) { "$where.levels.$($lv.k): unknown level (use $levels): ignored" } }
    }
  }
}

# One role's candidates after its Quality level. $q: @{ level; source }; $cell: the table's @{ chain; effortShift } for
# the role's kind. $opts: ladders; modelFloor (agent -> lowest model for 'down'); effortFloor (build roles: never
# under it); lowFloor (check, judge: lowering stops there); refuse (agent, model -> why it may not be picked, or '').
# Returns @{ candidates; notes }. A cell of inherit + 0 returns the candidates as they are.
function Apply-Quality($candidates, $q, $cell, [string]$kind, $opts) {
  $in = @($candidates)
  if (-not $cell) { return @{ candidates = $in; notes = @() } }
  $chainRule = ([string]$cell.chain).Trim(); if (-not $chainRule) { $chainRule = 'inherit' }
  $shift = 0; try { $shift = [int]$cell.effortShift } catch {}
  if ($chainRule -eq 'inherit' -and $shift -eq 0) { return @{ candidates = $in; notes = @() } }
  $reach = @(Get-QualityReach ([string]$q.source) ([string]$q.base))
  $notes = New-Object System.Collections.ArrayList
  $say = { param($text) $line = "Quality $($q.level): $text"; if (-not $notes.Contains($line)) { [void]$notes.Add($line) } }
  $out = @(foreach ($c in $in) { $c.Clone() })
  $changed = $false

  if ($chainRule -eq 'up' -or $chainRule -eq 'down') {
    foreach ($c in $out) {
      $who = "$($c.agent)$(if ($c.model) { " $($c.model)" })"
      if ([string]$c.modelFrom -notin $reach) { & $say "$who kept (model named by $(Get-LayerLabel $c.modelFrom))"; continue }
      if (-not $c.model -or $c.model -eq 'default') { & $say "$($c.agent) uses its own default model: no ladder step, unchanged"; continue }
      if ($chainRule -eq 'up') { $new = Step-Up $c.agent $c.model $opts.ladders }
      else { $new = Step-Down $c.agent $c.model $opts.ladders ([string]$opts.modelFloor[[string]$c.agent]) }
      if (-not $new) { & $say "${who}: no step $chainRule from here (end of the ladder$(if ($chainRule -eq 'down') { ' or its floor' }), or not on one): unchanged"; continue }
      $why = [string](& $opts.refuse $c.agent $new)
      if ($why) { & $say "$who stays: $new may not be picked ($why)"; continue }
      & $say "$($c.agent) $($c.model) -> $new"
      $c.model = $new; $c.modelFrom = 'quality'; $c.explicitModel = $false; $changed = $true
    }
  } elseif ($chainRule -ne 'inherit') {
    $spec = @()
    try { $parsed = Parse-Chain $chainRule; foreach ($s in $parsed) { if ($s.agent -and $s.agent -ne 'here') { $spec += ,$s } } }
    catch { & $say "its chain '$chainRule' can't be read ($($_.Exception.Message)): unchanged" }
    $ok = @()
    foreach ($s in $spec) {
      $why = [string](& $opts.refuse $s.agent $s.model)
      if ($why) { & $say "left out $(Format-Cand $s) of its chain: $why" } else { $ok += ,$s }
    }
    if ($ok.Count) {
      # The level's chain replaces the agents only when no higher layer named an agent or a model.
      $pinned = @($out | Where-Object { [string]$_.agentFrom -notin $reach -or ($_.model -and [string]$_.modelFrom -notin $reach) })
      if (-not $pinned.Count) {
        $base = $out[0]
        $out = @(foreach ($s in $ok) {
          $own = [bool]($s.effort -and [string]$base.effortFrom -in $reach)
          @{ agent = $s.agent; model = $s.model; effort = $(if ($own) { $s.effort } else { $base.effort }); group = $s.group; final = [bool]$s.final
             agentFrom = 'quality'; modelFrom = $(if ($s.model) { 'quality' } else { '' }); effortFrom = $(if ($own) { 'quality' } else { $base.effortFrom }); explicitModel = $false }
        })
        & $say "chain $(($in | ForEach-Object { Format-Cand $_ }) -join ' | ') -> $(($ok | ForEach-Object { Format-Cand $_ }) -join ' | ')"
        $changed = $true
      } else {
        foreach ($c in $out) {
          if ([string]$c.modelFrom -notin $reach) { & $say "$($c.agent)$(if ($c.model) { " $($c.model)" }) kept (model named by $(Get-LayerLabel $c.modelFrom))"; continue }
          $hit = @($ok | Where-Object { $_.agent -eq $c.agent -and $_.model }) | Select-Object -First 1
          if ($hit -and $hit.model -ne $c.model) { & $say "$($c.agent) $($c.model) -> $($hit.model)"; $c.model = $hit.model; $c.modelFrom = 'quality'; $c.explicitModel = $false; $changed = $true }
          elseif (-not $hit) { & $say "$($c.agent) is named by $(Get-LayerLabel $c.agentFrom) and the level's chain has no model for it: unchanged" }
        }
      }
    }
  }

  foreach ($c in $out) {
    $was = [string]$c.effort
    $new = $was
    if ($shift -ne 0) {
      if ([string]$c.effortFrom -eq 'quality') { }   # the level's own chain named it
      elseif ([string]$c.effortFrom -notin $reach) { & $say "effort $(if ($was) { $was } else { 'default' }) kept (named by $(Get-LayerLabel $c.effortFrom))" }
      else {
        $s = Shift-Effort $was $shift ([string]$opts.lowFloor)
        if ($s) { $new = $s } elseif (-not $opts.effortFloor) { & $say "$($c.agent) has no named effort to shift (its own default): unchanged" }
      }
    }
    # A build role never resolves under its floor, whoever named the effort (D-008).
    if ($opts.effortFloor) {
      $lad = $script:effortLadder
      if ([array]::IndexOf($lad, $new.ToLower()) -lt [array]::IndexOf($lad, ([string]$opts.effortFloor).ToLower())) { $new = [string]$opts.effortFloor }
    }
    if ($new -cne $was) {
      & $say "effort $(if ($was) { $was } else { 'default' }) -> $new"
      $c.effort = $new; $c.effortFrom = 'quality'; $changed = $true
    }
  }

  if ($changed) {   # two candidates may have become the same one
    $seen = @{}
    $out = @(foreach ($c in $out) { $k = "$($c.agent)|$($c.model)|$($c.effort)"; if (-not $seen.ContainsKey($k)) { $seen[$k] = $true; $c } })
  }
  return @{ candidates = $out; notes = @($notes) }
}

# A model the relay should treat as free (OpenRouter ':free', its free router, or zero price in the live list).
function Sel-IsFree([string]$agent, [string]$model, $live) {
  if ($agent -ne 'opencode' -or -not $model) { return $false }
  if ($script:modelNames -and $script:modelNames['opencode'] -and $script:modelNames['opencode'].Contains($model)) { $model = $script:modelNames['opencode'][$model] }
  if ($model -like '*:free' -or $model -eq 'openrouter/free') { return $true }
  if ($live -and $live.ContainsKey($model)) { return ([double]$live[$model].inPrice -eq 0 -and [double]$live[$model].outPrice -eq 0) }
  return $false
}

# Read the task file's header, status, latest review verdict and Relay: line. $null when there is no such file.
function Read-TaskInfo([string]$folder, [string]$id) {
  if (-not $id) { return $null }
  $dir = Join-Path $folder '.ai\tasks'
  $file = Get-ChildItem $dir -Filter "$id*.md" -File -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1
  if (-not $file) { return $null }
  $text = [IO.File]::ReadAllText($file.FullName)
  $lines = $text -split "`r?`n"
  $head = ($lines | Where-Object { $_ -match '^\s*#' } | Select-Object -First 1)
  $status = ''
  if ($head -match '(?i)status\s*:\s*([a-z\-]+)') { $status = $Matches[1].ToLower() }
  $rl = $lines | Where-Object { $_ -match '^\W*Relay\W*:' } | Select-Object -First 1
  # The latest verdict: only text under the last "Review" heading counts (a criterion may mention the words).
  $rv = [regex]::Matches($text, '(?im)^#{2,6}[^\r\n]*\bReview\b[^\r\n]*\r?$')
  $last = ''
  if ($rv.Count) {
    $tail = $text.Substring($rv[$rv.Count - 1].Index)
    $v = [regex]::Matches($tail, '\b(APPROVED|CHANGES_REQUESTED)\b')
    if ($v.Count) { $last = $v[$v.Count - 1].Groups[1].Value.ToUpper() }
  }
  $hdr = Read-TaskHeader $text $id   # Team:, Depends:, Handoff:, Quality: (the header block only, T-007, T-017)
  return @{ id = $id; file = $file.Name; path = $file.FullName; head = [string]$head; status = $status
            relayLine = [string]$rl; lastVerdict = $last; written = $file.LastWriteTime; labels = (Read-Labels $text)
            team = $hdr.team; depends = $hdr.depends; handoff = $hdr.handoff; quality = $hdr.quality }
}

# Skip the executor? Only when the task says its build is finished (status testing or done), the latest verdict in the
# file isn't CHANGES_REQUESTED, and git has a commit naming the task that changed files outside .ai/.
function Test-ExecutorDone([string]$folder, $info, [string]$gitExe) {
  if (-not $info -or $info.status -notin @('testing', 'done')) { return $false }
  if ($info.lastVerdict -eq 'CHANGES_REQUESTED') { return $false }
  if (-not $gitExe) { return $false }
  $r = Invoke-Native $gitExe @('-C', $folder, 'log', '--format=%H', "--grep=$($info.id)", '-n', '20') 30
  if ($r.Code -ne 0) { return $false }
  foreach ($h in @($r.Out -split "`r?`n" | Where-Object { $_ -match '^[0-9a-f]{7,}$' })) {
    $f = Invoke-Native $gitExe @('-C', $folder, 'show', '--name-only', '--format=', $h) 30
    if (@($f.Out -split "`r?`n" | Where-Object { $_ -and $_ -notmatch '^\.ai/' }).Count) { return $true }
  }
  return $false
}

# Lines changed outside .ai/ between two commits (-1 when unknown).
function Changed-Lines([string]$folder, [string]$from, [string]$gitExe) {
  if (-not $from -or -not $gitExe) { return -1 }
  $r = Invoke-Native $gitExe @('-C', $folder, 'diff', '--numstat', $from, 'HEAD', '--', '.', ':(exclude).ai') 30
  if ($r.Code -ne 0) { return -1 }
  $n = 0
  foreach ($l in @($r.Out -split "`r?`n")) { if ($l -match '^(\d+)\s+(\d+)\s') { $n += [int]$Matches[1] + [int]$Matches[2] } }
  return $n
}

# Median of numbers (0 when none).
function Sel-Median($xs) {
  $a = @($xs | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ } | Sort-Object)
  if (-not $a.Count) { return 0.0 }
  return $a[[math]::Floor($a.Count / 2)]
}

# Expected cost in USD of one OpenCode stage on this OpenRouter model: this model's own median for the role if we have
# 2+ recorded stages, else typical tokens for the role (recorded medians, else defaults) times its input price
# (cache-read price when OpenRouter lists one: coding agents resend their context every step, so most input is cached).
function Estimate-ORCost([string]$model, [string]$role, $rows, $live, $defaultsTokens, [string]$kind = '') {
  $own = @($rows | Where-Object { $_.agent -eq 'opencode' -and $_.model -eq $model -and $_.role -eq $role -and $null -ne $_.cost })
  if ($own.Count -ge 2) { return [math]::Round((Sel-Median ($own | ForEach-Object { $_.cost })), 4) }
  $tok = Sel-Median (@($rows | Where-Object { $_.role -eq $role -and $_.tokens } | Select-Object -Last 20 | ForEach-Object { $_.tokens }))
  if ($tok -le 0) { $d = Pick-ByRole $defaultsTokens $role $kind $null; $tok = if ($null -ne $d) { [double]$d } else { 2000000 } }   # role, then its kind's coding key (V6)
  if (-not $live -or -not $live.ContainsKey($model)) { return -1 }
  $m = $live[$model]
  $inP = [double]$m.inPrice
  $cache = if ($m.PSObject.Properties['cachePrice'] -and [double]$m.cachePrice -gt 0) { [double]$m.cachePrice } else { 0 }
  $per = if ($cache -gt 0) { 0.8 * $cache + 0.2 * $inP } else { $inP }
  return [math]::Round($tok * $per / 1e6 + ($tok * 0.02) * [double]$m.outPrice / 1e6, 4)
}

# Runtime switch file (.ai/relay/SWITCH.json, written by 'relay switch' and 'relay quality'): { at, scope: next|run,
# roles: { role: chain }, quality: level, qualityScope: next|run } or { clear: true }.
# Returns @{ clear; scope; roles = role -> chain; quality; qualityScope } or $null.
function Read-SwitchFile([string]$path, $names = $script:modelNames) {
  if (-not (Test-Path $path)) { return $null }
  $o = $null
  try { $o = ([IO.File]::ReadAllText($path)) | ConvertFrom-Json } catch { return @{ error = "can't read $path" } }
  $r = @{ clear = [bool]$o.clear; scope = $(if ([string]$o.scope -eq 'run') { 'run' } else { 'next' }); roles = [ordered]@{} }
  if ($o.roles) { foreach ($p in $o.roles.PSObject.Properties) { $r.roles[$p.Name.ToLower()] = Parse-Chain ([string]$p.Value) $names } }
  $lv = ([string]$o.quality).Trim().ToLower()
  $r.quality = $(if ($lv -in $script:qualityLevels) { $lv } else { '' })
  $r.qualityScope = $(if ([string]$o.qualityScope -eq 'run') { 'run' } else { 'next' })
  return $r
}

# A request the relay has not read yet is not lost: role switches and a quality level travel in one file, so the part
# the new request doesn't set is carried over (and so is a pending 'clear'). A new 'clear' drops everything.
function Add-PendingSwitch([string]$path, $req) {
  if ($req.Contains('clear') -or -not (Test-Path $path)) { return $req }
  $o = $null
  try { $o = ([IO.File]::ReadAllText($path)) | ConvertFrom-Json } catch { return $req }
  if (-not $o) { return $req }
  if ($o.clear) { $req['clear'] = $true }
  if ($req.Contains('quality')) { if ($o.roles) { $req['roles'] = $o.roles; $req['scope'] = [string]$o.scope } }
  elseif ($o.quality) { $req['quality'] = [string]$o.quality; $req['qualityScope'] = [string]$o.qualityScope }
  return $req
}

# Short text for one candidate: claude:sonnet@high.
function Format-Cand($c) {
  $t = [string]$c.agent
  if ($c.model) { $t += ":$($c.model)" }
  if ($c.effort -and $c.effort -ne 'default') { $t += "@$($c.effort)" }
  return $t
}

# ---------- plan spreading across lanes (T-048 part C, D-087) ----------
# Pure. $cands: the ordered chain (already denied/demoted); $busyPools: @{ lane; pool; role } for the OTHER lanes' stages in
# progress; $fits: { param($c) } -> '' when the candidate fits now, else the reason; $poolOf: { param($c) } -> its quota pool key.
# When the first candidate that fits draws on a busy pool and a LATER chain member on a free pool fits too, that member moves
# to the front. Returns @{ cands; note } (note '' = nothing changed). A pick named at the stage or run level is never moved.
function Select-SpreadCandidate($cands, $busyPools, [scriptblock]$fits, [scriptblock]$poolOf) {
  $list = @($cands | Where-Object { $_ })
  $busy = @($busyPools | Where-Object { $_ -and $_.pool })
  if ($list.Count -lt 2 -or -not $busy.Count) { return @{ cands = $list; note = '' } }
  $first = -1
  for ($i = 0; $i -lt $list.Count; $i++) { if (-not (& $fits $list[$i])) { $first = $i; break } }
  if ($first -lt 0) { return @{ cands = $list; note = '' } }
  $c0 = $list[$first]
  if ([string]$c0.agentFrom -in @('stage', 'run')) { return @{ cands = $list; note = '' } }
  $p0 = [string](& $poolOf $c0)
  $hit = @($busy | Where-Object { [string]$_.pool -eq $p0 })
  if (-not $hit.Count) { return @{ cands = $list; note = '' } }
  $busyNames = @($busy | ForEach-Object { [string]$_.pool })
  for ($j = $first + 1; $j -lt $list.Count; $j++) {
    $cj = $list[$j]
    if ([string](& $poolOf $cj) -in $busyNames) { continue }
    if (& $fits $cj) { continue }
    $out = @($cj) + @($list | Where-Object { -not [object]::ReferenceEquals($_, $cj) })
    $lanes = (@($hit | ForEach-Object { [string]$_.lane } | Select-Object -Unique) -join ', ')
    return @{ cands = $out; note = "spread: $p0 is busy in lane $lanes, so $(Format-Cand $cj) (next in the chain) takes this stage" }
  }
  return @{ cands = $list; note = '' }
}
