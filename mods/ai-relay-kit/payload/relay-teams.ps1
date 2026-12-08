# relay-teams.ps1 - team packs (T-005, D-051): where teams live, and how one is read, checked, shown, scaffolded and
# installed. Dot-sourced by ai-relay.ps1 right after relay-select.ps1; also by tests/. Functions only: loading this
# file does nothing by itself.
#
# A pack is a folder <name>/ with team.json (roles, optional models), CHARTER.md (for agents), GUIDE.md (for people),
# and optionally skills/<skill>/, templates/ and tools/ (team.json "studio", T-031). Lookup, first hit wins:
#   relay-defaults.json "teams"  >  <project>/.ai/teams  >  ~/.agents/teams  >  <this folder>/teams  >  built-in code
# Needs relay-select.ps1 (Infer-RoleKind, Legacy-KindKey, Get-RoleKindsDefault, Parse-Chain, Convert-Profile).
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

# ---------- where packs live ----------
# Ordered list of @{ source; dir }. The project's own packs only when $folder is given. Tests replace the user and
# built-in folders with $script:teamDirsOverride = @{ user = <dir>; 'built-in' = <dir> }.
function Get-TeamDirs([string]$folder) {
  $list = @()
  if ($folder) {
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($folder)
    $list += @{ source = 'project'; dir = (Join-Path $full '.ai\teams') }
  }
  $user = Join-Path $HOME '.agents\teams'
  $built = Join-Path $PSScriptRoot 'teams'
  $ov = $script:teamDirsOverride
  if ($ov) {
    if ($ov.ContainsKey('user')) { $user = [string]$ov['user'] }
    if ($ov.ContainsKey('built-in')) { $built = [string]$ov['built-in'] }
  }
  if ($user) { $list += @{ source = 'user'; dir = $user } }
  if ($built) { $list += @{ source = 'built-in'; dir = $built } }
  return ,$list
}

# One JSON object from a UTF-8 file (with or without BOM; Windows PowerShell 5.1 would otherwise read a BOM-less file
# as ANSI). Anything else throws, for the relay and for validate alike. ConvertFrom-Json alone can't tell: an empty file
# or null gives nothing, and a returned [ {...} ] is unrolled into the object inside it.
function Read-JsonUtf8([string]$path) {
  $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
  try { $json = $text | ConvertFrom-Json } catch { throw "not valid JSON: $(Short-JsonError $_.Exception.Message)" }
  if ($null -eq $json) { throw 'must be one JSON object (the file is empty or null)' }
  if ($text -notmatch '^\s*\{') { throw 'must be one JSON object' }
  return $json
}

# A JSON error without the whole file that Windows PowerShell 5.1 appends to its message.
function Short-JsonError([string]$message) {
  $m = ([string]$message -split "`r?`n")[0]
  $m = [regex]::Replace($m, '\s*\(\d+\):\s*\{.*$', '')
  if ($m.Length -gt 160) { $m = $m.Substring(0, 160) + '...' }
  return $m
}

function New-PackHit([string]$name, [string]$source, [string]$dir) {
  $hit = @{ name = $name; source = $source; dir = $dir; json = $null; error = ''; shadowed = @() }
  try { $hit.json = Read-JsonUtf8 (Join-Path $dir 'team.json') }
  catch { $hit.error = "team.json: JSON: $($_.Exception.Message)" }
  return $hit
}

# The first pack of this name: @{ name; source; dir; json; error; shadowed = lower-precedence ones } or $null.
function Find-TeamPack([string]$name, [string]$folder) {
  $name = ([string]$name).Trim().ToLower()
  if ($name -notmatch '^[a-z][a-z0-9-]*$') { return $null }
  $hit = $null
  foreach ($d in (Get-TeamDirs $folder)) {
    $dir = Join-Path $d.dir $name
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'team.json') -PathType Leaf)) { continue }
    if ($hit) { $hit.shadowed += ,@{ source = $d.source; dir = $dir } }
    else { $hit = New-PackHit $name $d.source $dir }
  }
  return $hit
}

# Every pack folder (a folder with team.json; names starting with _ or . are skipped), first hit per name wins:
# ordered name -> hit.
function Get-TeamPacks([string]$folder) {
  $all = [ordered]@{}
  foreach ($d in (Get-TeamDirs $folder)) {
    if (-not (Test-Path -LiteralPath $d.dir -PathType Container)) { continue }
    foreach ($sub in @(Get-ChildItem -LiteralPath $d.dir -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
      if ($sub.Name -match '^[_.]') { continue }
      if (-not (Test-Path -LiteralPath (Join-Path $sub.FullName 'team.json') -PathType Leaf)) { continue }
      $key = $sub.Name.ToLower()
      if ($all.Contains($key)) { $all[$key].shadowed += ,@{ source = $d.source; dir = $sub.FullName } }
      else { $all[$key] = New-PackHit $key $d.source $sub.FullName }
    }
  }
  return $all
}

# ---------- roles: the D-040 rules, one copy for the relay and for 'relay team validate' ----------
# $script:teamErrorAt says where the last error was (@{ at = 'roles[2].kind'; what = '...' }), for validate's messages.
function Stop-TeamRoles([string]$name, [string]$at, [string]$what, [string]$message) {
  $script:teamErrorAt = @{ at = $at; what = $what }
  throw $message
}

# relay-defaults.json "teams".<name> is a role list, or an object { "roles": [...], "quality": {...} } (T-017). An object
# without "roles" only adds the quality map: the team's roles stay the pack's. Returns @{ roles ($null = none); quality }.
function Get-DefaultsTeamEntry($value) {
  if ($value -is [System.Management.Automation.PSCustomObject] -and -not $value.PSObject.Properties['role'] -and
      ($value.PSObject.Properties['roles'] -or $value.PSObject.Properties['quality'])) {
    $roles = $null; if ($value.PSObject.Properties['roles']) { $roles = @($value.roles) }
    $quality = $null; if ($value.PSObject.Properties['quality']) { $quality = $value.quality }
    return @{ roles = $roles; quality = $quality }
  }
  return @{ roles = @($value); quality = $null }
}

# A team's raw role list -> the relay's role objects (what Get-Team returns). Throws on a rule it breaks.
function ConvertTo-TeamRoles([string]$name, $raw) {
  $script:teamErrorAt = $null
  $list = @(); $explicitKind = @{}; $i = -1
  foreach ($r in $raw) {
    $i++
    $role = ([string]$r.role).Trim().ToLower()
    if ($role -notmatch '^[a-z][a-z0-9-]*$') {
      Stop-TeamRoles $name "roles[$i].role" "bad role name '$($r.role)' (use letters, digits, -)" "Team '$name': bad role name '$($r.role)' (use letters, digits, -)."
    }
    $kind = Infer-RoleKind $role $r
    $explicit = ($r.PSObject.Properties['kind'] -and ([string]$r.kind).Trim())
    if ($explicit) { $explicitKind[$role] = $true }
    if ($explicit -and $kind -notin @('plan', 'build', 'check', 'judge')) {
      Stop-TeamRoles $name "roles[$i].kind" "unknown kind '$kind' (use plan, build, check or judge)" "Team '$name': role '$role' has an unknown kind '$kind' (use plan, build, check or judge)."
    }
    $judgeFlag = [bool]$r.judge
    if ($explicit -and $judgeFlag -and $kind -ne 'judge') {
      Stop-TeamRoles $name "roles[$i].judge" "kind '$kind' and judge:true; only a judge-kind role may be a judge" "Team '$name': role '$role' has kind '$kind' and judge:true; only a judge-kind role may be a judge."
    }
    if ($kind -eq 'judge') { $judgeFlag = $true }
    $onceVal = $(if ($r.PSObject.Properties['once']) { [bool]$r.once } elseif ($kind -eq 'plan') { $true } else { $false })
    $caps = @{}
    if ($r.PSObject.Properties['caps'] -and $r.caps) { foreach ($p in $r.caps.PSObject.Properties) { $caps[$p.Name] = $p.Value } }
    if ($caps.Count) {   # a misspelled cap silently does nothing: say so (V7)
      $knownCaps = @(Get-KnownCaps)
      foreach ($cn in @($caps.Keys)) { if ($cn -notin $knownCaps) { Write-Warning "Team '$name': role '$role' has an unknown cap '$cn' (ignored). Caps: $($knownCaps -join ', ')." } }
    }
    $list += [pscustomobject]@{
      role = $role; job = [string]$r.job; once = $onceVal; judge = $judgeFlag; kind = $kind; caps = $caps
      agent = $(if ($r.agent) { ([string]$r.agent).ToLower() } else { 'claude' })
      effort = $(if ($r.effort) { ([string]$r.effort).ToLower() } else { 'default' })
    }
  }
  if (-not $list) { Stop-TeamRoles $name 'roles' 'the team has no roles' "Team '$name' has no roles." }
  if (-not ($list | Where-Object judge)) {
    $last = $list[-1]
    if ($explicitKind[$last.role] -and $last.kind -ne 'judge') {
      Stop-TeamRoles $name 'roles' 'no judge role (say "judge": true on one role, or give the last role kind judge)' "Team '$name' has no judge role (say ""judge"": true on one role, or give the last role kind judge)."
    }
    $last.judge = $true; $last.kind = 'judge'
  }
  if (@($list | Where-Object judge).Count -gt 1) { Stop-TeamRoles $name 'roles' 'more than one judge role' "Team '$name' has more than one judge role." }
  if (-not (@($list | Where-Object { $_.kind -eq 'build' }).Count)) { Stop-TeamRoles $name 'roles' 'no build role (kind build)' "Team '$name' has no build role (kind build)." }
  foreach ($e in $list) {
    if (-not $e.kind) { Stop-TeamRoles $name 'roles' "role '$($e.role)' needs a kind (plan, build, check or judge)" "Team '$name': role '$($e.role)' needs a kind (plan, build, check or judge)." }
  }
  return ,$list
}

# Every capability a role may override with "caps".
function Get-KnownCaps {
  $all = @()
  foreach ($kv in (Get-RoleKindsDefault).Values) { $all += @($kv.Keys) }
  return @($all | Where-Object { $_ -ne 'legacyKey' } | Sort-Object -Unique)
}

# The relay's hard checks on one pack (JSON, name, roles): '' = usable, else why not. Documentation problems are
# 'relay team validate' business and never stop a relay.
function Get-PackHardError($pack) {
  if ($pack.error) { return $pack.error }
  $j = $pack.json
  if (-not $j.PSObject.Properties['name'] -or [string]$j.name -cne $pack.name) { return "team.json: name: '$($j.name)' does not match the folder name '$($pack.name)'" }
  # A pack made for a newer relay is refused before its roles are judged by this relay's rules (T-057, D-104).
  $why = Get-PackProtocolError $j
  if ($why) { return $why }
  $why = Get-PackEngineError $j
  if ($why) { return $why }
  if (-not $j.PSObject.Properties['roles'] -or -not ($j.roles -is [array]) -or -not @($j.roles).Count) { return 'team.json: roles: a non-empty array is required' }
  $i = -1
  foreach ($r in $j.roles) {
    $i++
    if (-not ($r -is [System.Management.Automation.PSCustomObject])) { return "team.json: roles[$i]: must be an object" }
    if ($r.agent -and ([string]$r.agent).ToLower() -notin $script:selAgents) { return "team.json: roles[$i].agent: unknown agent '$($r.agent)' (use $($script:selAgents -join ', '))" }
    if ($r.effort -and ([string]$r.effort).ToLower() -notin $script:selLevels) { return "team.json: roles[$i].effort: unknown effort '$($r.effort)' (use $($script:selLevels -join ', '))" }
  }
  try { $null = ConvertTo-TeamRoles $pack.name $j.roles 3>$null }
  catch {
    if ($script:teamErrorAt) { return "team.json: $($script:teamErrorAt.at): $($script:teamErrorAt.what)" }
    return "team.json: $($_.Exception.Message)"
  }
  return ''
}

# ---------- a pack's models (R3, D-051) ----------
# The "models" object as a profile (role -> chain text). '*' is spelled out for the roles that have no entry of their
# own and none under their kind's coding name (profiles can't hold '*').
function Get-PackProfile($json, $roles) {
  if (-not $json -or -not $json.PSObject.Properties['models'] -or -not $json.models) { return $null }
  $m = [ordered]@{}
  foreach ($p in $json.models.PSObject.Properties) { if ($p.Name -ne '*') { $m[$p.Name] = $p.Value } }
  $star = $json.models.PSObject.Properties['*']
  if ($star) {
    foreach ($r in $roles) {
      $lk = Legacy-KindKey $r.kind
      if (-not $m.Contains($r.role) -and -not ($lk -and $m.Contains($lk))) { $m[$r.role] = $star.Value }
    }
  }
  if (-not $m.Count) { return $null }
  return [pscustomobject]$m
}

# Register every pack's models as the profile team:<name>, and also as <name> when no profile of that name exists
# (so a project profile saying "default": "video" keeps working). In memory only; relay-defaults.json is never
# written. Safe to call again (with the project folder, once it is known). Returns the selection object.
function Add-PackProfiles($sel, [string]$folder) {
  if ($sel -and $sel.PSObject.Properties['profiles'] -and $sel.profiles) {
    foreach ($k in @($script:packProfileKeys)) { if ($k) { $sel.profiles.PSObject.Properties.Remove($k) } }
  }
  $script:packProfileKeys = @()
  foreach ($pack in @((Get-TeamPacks $folder).Values)) {
    if (Get-PackHardError $pack) { continue }
    try {
      $prof = Get-PackProfile $pack.json (ConvertTo-TeamRoles $pack.name $pack.json.roles 3>$null)
      if (-not $prof) { continue }
      [void](Convert-Profile $prof)   # a chain that can't be read: say so once, here
    } catch {
      Write-Warning "Team pack '$($pack.name)' ($($pack.dir)): its models can't be read ($($_.Exception.Message)); ignored."
      continue
    }
    if (-not $sel) { $sel = [pscustomobject]@{ profiles = [pscustomobject]@{} } }
    elseif (-not $sel.PSObject.Properties['profiles'] -or -not $sel.profiles) { $sel | Add-Member -NotePropertyName profiles -NotePropertyValue ([pscustomobject]@{}) -Force }
    foreach ($key in @("team:$($pack.name)", $pack.name)) {
      if ($sel.profiles.PSObject.Properties[$key]) { continue }
      $sel.profiles | Add-Member -NotePropertyName $key -NotePropertyValue $prof
      $script:packProfileKeys += $key
    }
  }
  return $sel
}

# R6: the one sentence a stage message gets for a team that came from a pack with a charter. Coding gets none (its
# charter restates the protocol), so its prompt stays exactly as before.
function Get-CharterLine([string]$team) {
  if ($team -eq 'coding' -or $script:teamSource -notin @('project', 'user', 'built-in') -or -not $script:teamDir) { return '' }
  $p = Join-Path $script:teamDir 'CHARTER.md'
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
  return "Team charter: $p (read it first). "
}

# ---------- the catalog: every team the relay can load ----------
# One entry per name: @{ name; source (relay-defaults|project|user|built-in|code); path; description; roles (raw);
# shadows (the pack sources it hides); error }. A broken team is listed with its error, never thrown.
function Get-TeamCatalog([string]$folder, $defaultsTeams) {
  $packs = Get-TeamPacks $folder
  $fromDefaults = @()
  if ($defaultsTeams) { $fromDefaults = @($defaultsTeams.PSObject.Properties | Where-Object { -not $_.Name.StartsWith('_') -and $null -ne (Get-DefaultsTeamEntry $_.Value).roles } | ForEach-Object { $_.Name.ToLower() }) }
  $names = @(@('coding') + $fromDefaults + @($packs.Keys | Sort-Object) | Select-Object -Unique)
  $out = @()
  foreach ($n in $names) {
    $pack = $null; if ($packs.Contains($n)) { $pack = $packs[$n] }
    # useWhen, inputs and outputs: the queue planner's team list (T-007). provides: what it can do for others (T-057).
    $e = @{ name = $n; source = ''; path = ''; description = ''; roles = @(); shadows = @(); error = ''; useWhen = @(); inputs = @(); outputs = @(); provides = @() }
    if ($fromDefaults -contains $n) {
      $e.source = 'relay-defaults'; $e.path = Join-Path $PSScriptRoot 'relay-defaults.json'
      $e.roles = @((Get-DefaultsTeamEntry $defaultsTeams.$n).roles)
      if ($pack) { $e.shadows = @($pack.source) + @($pack.shadowed | ForEach-Object { $_.source }) }
      try { [void](ConvertTo-TeamRoles $n $e.roles 3>$null) } catch { $e.error = $_.Exception.Message }
    } elseif ($pack) {
      $e.source = $pack.source; $e.path = $pack.dir
      $e.shadows = @($pack.shadowed | ForEach-Object { $_.source })
      $e.error = Get-PackHardError $pack
      if ($pack.json) {
        $e.description = [string]$pack.json.description
        if ($pack.json.PSObject.Properties['roles']) { $e.roles = @($pack.json.roles) }
        foreach ($k in @('useWhen', 'inputs', 'outputs')) { if ($pack.json.PSObject.Properties[$k]) { $e[$k] = @($pack.json.$k) } }
        if ($pack.json.PSObject.Properties['provides']) { $e.provides = @($pack.json.provides | Where-Object { $_ -is [string] }) }
      }
    } else {
      $e.source = 'code'; $e.roles = @($script:builtinCoding)
    }
    $out += ,$e
  }
  return $out
}

# One line saying a relay-defaults.json team hides a pack of the same name.
function Get-ShadowWarning($entry) {
  if ($entry.source -ne 'relay-defaults' -or -not @($entry.shadows).Count) { return '' }
  return "team '$($entry.name)' comes from relay-defaults.json; it hides the $(@($entry.shadows) -join ' and ') pack of the same name."
}

function Role-ChainText($rawRoles) {
  return ((@($rawRoles) | Where-Object { $_ } | ForEach-Object { ([string]$_.role).ToLower() }) -join ' -> ')
}

function Format-TeamList($catalog) {
  $lines = @(); $warn = @()
  $nw = 4; $sw = 6; $rw = 5
  foreach ($e in $catalog) {
    $nw = [math]::Max($nw, $e.name.Length); $sw = [math]::Max($sw, $e.source.Length)
    $rw = [math]::Max($rw, (Role-ChainText $e.roles).Length)
  }
  $fmt = "{0,-$nw}  {1,-$sw}  {2,-$rw}  {3}"
  $lines += ($fmt -f 'name', 'source', 'roles', 'description').TrimEnd()
  foreach ($e in $catalog) {
    $d = if ($e.error) { "(broken: $($e.error))" } else { $e.description }
    $lines += ($fmt -f $e.name, $e.source, (Role-ChainText $e.roles), $d).TrimEnd()
    $w = Get-ShadowWarning $e
    if ($w) { $warn += "warning: $w" }
  }
  return @($lines + $warn)
}

# The list for programs (the Start AI relay dialog): one JSON array and nothing else; non-ASCII is \u-escaped so the
# console code page can't damage it.
function ConvertTo-TeamListJson($catalog) {
  $rows = @()
  foreach ($e in $catalog) {
    $roles = @()
    if (-not $e.error) {
      foreach ($r in (ConvertTo-TeamRoles $e.name $e.roles 3>$null)) {
        $roles += ,([ordered]@{ role = $r.role; agent = $r.agent; effort = $r.effort; kind = $r.kind; once = [bool]$r.once; judge = [bool]$r.judge })
      }
    }
    $rows += ,([ordered]@{ name = $e.name; source = $e.source; path = $e.path; description = $e.description; roles = @($roles); error = $e.error; provides = @($e.provides | Where-Object { $_ }) })
  }
  $json = ConvertTo-Json -InputObject @($rows) -Depth 6 -Compress
  return [regex]::Replace($json, '[^\x00-\x7F]', [Text.RegularExpressions.MatchEvaluator] { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

# ---------- the relay's version, the team protocol and the pack's engines (T-057, D-094, D-104) ----------
# The version is one line x.y.z in the VERSION file next to this script. '' = unknown (no file, unreadable or not
# x.y.z): then no version is refused, so an old or hand-copied folder never breaks every pack. Read once; tests set
# $script:relayVersionOverride.
function Get-RelayVersion {
  if ($null -ne $script:relayVersionOverride) { return [string]$script:relayVersionOverride }
  if ($null -eq $script:relayVersion) {
    $v = ''
    try {
      $t = ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'VERSION'))).Trim()
      if ($t -match '^\d+\.\d+\.\d+\z') { $v = $t }
    } catch { }
    $script:relayVersion = $v
  }
  return $script:relayVersion
}

# One comparator of a version range as a half-open interval @{ lo; hi } ($null = no bound), or $null when it can't be
# read. npm's rules: 1.x and 1.2.* are spans, ^ keeps the first part that is not 0, ~ keeps major.minor. A full x.y.z or
# a wildcard: "1.2" alone is not a version, and pre-release tags are not read.
function ConvertTo-VersionSpan([string]$text) {
  $found = [regex]::Match($text, '^(>=|<=|>|<|=|\^|~)?(?:([xX*])|(\d{1,6})\.(?:([xX*])(?:\.[xX*])?|(\d{1,6})\.(?:([xX*])|(\d{1,6}))))\z')
  if (-not $found.Success) { return $null }
  $op = $found.Groups[1].Value
  if ($found.Groups[2].Success) {
    if ($op -in @('<', '>')) { return @{ lo = [version]'0.0.0'; hi = [version]'0.0.0' } }   # nothing is above or below "any"
    return @{ lo = $null; hi = $null }
  }
  $major = [int]$found.Groups[3].Value
  $anyMinor = $found.Groups[4].Success; $anyPatch = $found.Groups[6].Success
  $minor = 0; if (-not $anyMinor) { $minor = [int]$found.Groups[5].Value }
  $patch = 0; if (-not $anyMinor -and -not $anyPatch) { $patch = [int]$found.Groups[7].Value }
  $lo = New-Object System.Version($major, $minor, $patch)
  $hi = if ($anyMinor) { New-Object System.Version(($major + 1), 0, 0) }
        elseif ($anyPatch) { New-Object System.Version($major, ($minor + 1), 0) }
        else { New-Object System.Version($major, $minor, ($patch + 1)) }
  switch ($op) {
    '>=' { return @{ lo = $lo; hi = $null } }
    '>'  { return @{ lo = $hi; hi = $null } }
    '<'  { return @{ lo = $null; hi = $lo } }
    '<=' { return @{ lo = $null; hi = $hi } }
    '~'  {
      $top = if ($anyMinor) { New-Object System.Version(($major + 1), 0, 0) } else { New-Object System.Version($major, ($minor + 1), 0) }
      return @{ lo = $lo; hi = $top }
    }
    '^'  {
      $top = if ($major -gt 0 -or $anyMinor) { New-Object System.Version(($major + 1), 0, 0) }
             elseif ($minor -gt 0 -or $anyPatch) { New-Object System.Version(0, ($minor + 1), 0) }
             else { New-Object System.Version(0, 0, ($patch + 1)) }
      return @{ lo = $lo; hi = $top }
    }
    default { return @{ lo = $lo; hi = $hi } }
  }
}

# A range: alternatives split by "||", each a list of comparators split by spaces that must all hold.
function Get-RangeAlternatives([string]$range) {
  $out = @()
  foreach ($alt in ($range -split '\|\|')) { $out += ,@($alt.Trim() -split '\s+' | Where-Object { $_ }) }
  return ,$out
}

function Test-SemverRange([string]$range) {
  if (-not ([string]$range).Trim()) { return $false }
  foreach ($parts in (Get-RangeAlternatives $range)) {
    if (-not $parts.Count) { return $false }
    foreach ($p in $parts) { if ($null -eq (ConvertTo-VersionSpan $p)) { return $false } }
  }
  return $true
}

function Test-VersionInRange([string]$version, [string]$range) {
  if ($version -notmatch '^\d+\.\d+\.\d+\z' -or -not (Test-SemverRange $range)) { return $false }
  $v = [version]$version
  foreach ($parts in (Get-RangeAlternatives $range)) {
    $ok = $true
    foreach ($p in $parts) {
      $s = ConvertTo-VersionSpan $p
      if (($null -ne $s.lo -and $v -lt $s.lo) -or ($null -ne $s.hi -and $v -ge $s.hi)) { $ok = $false; break }
    }
    if ($ok) { return $true }
  }
  return $false
}

# The team contract this relay speaks (docs/team-protocol.md). A pack without "protocol" means rtp/1; a newer minor is
# additive; a newer major is refused. '' = fine, or not readable at all (then validate says so, a run goes on).
function Get-PackProtocolError($json) {
  if (-not $json.PSObject.Properties['protocol']) { return '' }
  $m = [regex]::Match([string]$json.protocol, '^rtp/(\d{1,6})(\.\d{1,6})?\z')
  if ($m.Success -and [int]$m.Groups[1].Value -gt 1) { return "team.json: protocol: '$($json.protocol)' needs a newer relay (this one speaks rtp/1)" }
  return ''
}

# engines.relay: this relay's version must be in the pack's range. Unknown version or unreadable range: not checked.
function Get-PackEngineError($json) {
  if (-not $json.PSObject.Properties['engines']) { return '' }
  $e = $json.engines
  if (-not ($e -is [System.Management.Automation.PSCustomObject]) -or -not $e.PSObject.Properties['relay']) { return '' }
  $range = [string]$e.relay
  if (-not (Test-SemverRange $range)) { return '' }
  $ver = Get-RelayVersion
  if (-not $ver -or (Test-VersionInRange $ver $range)) { return '' }
  return "team.json: engines.relay: needs relay $range; this relay is $ver"
}

function Test-TextList($v) {
  return ($v -is [array] -and -not @($v | Where-Object { -not ($_ -is [string]) -or -not $_.Trim() }).Count)
}

# What validate says about the metadata and capability fields: @{ errors; warnings } of @{ field; what }.
function Get-PackMetaProblems($json) {
  $errs = New-Object System.Collections.ArrayList
  $warns = New-Object System.Collections.ArrayList
  $err = { param($f, $w) [void]$errs.Add(@{ field = $f; what = $w }) }
  $warn = { param($f, $w) [void]$warns.Add(@{ field = $f; what = $w }) }
  $done = { @{ errors = @($errs.ToArray()); warnings = @($warns.ToArray()) } }

  if ($json.PSObject.Properties['protocol']) {
    $why = Get-PackProtocolError $json
    if ($why) { & $err 'protocol' ($why -replace '^team\.json: protocol: ', '') }
    elseif (-not ($json.protocol -is [string]) -or $json.protocol -cnotmatch '^rtp/1(\.\d{1,6})?\z') { & $err 'protocol' "'$($json.protocol)': use rtp/1 (or rtp/1.<minor>)" }
  }
  if ($json.PSObject.Properties['license'] -and (-not ($json.license -is [string]) -or $json.license -cnotmatch '^[A-Za-z0-9.+-]+( (AND|OR|WITH) [A-Za-z0-9.+-]+)*\z')) {
    & $err 'license' 'use an SPDX name such as MIT (LicenseRef-Private: not open)'
  }
  foreach ($k in @('repository', 'homepage')) {
    if ($json.PSObject.Properties[$k] -and (-not ($json.$k -is [string]) -or $json.$k -notmatch '^https://\S+\z')) { & $err $k 'use an https:// address' }
  }
  foreach ($k in @('authors', 'keywords', 'provides', 'needs')) {
    if (-not $json.PSObject.Properties[$k]) { continue }
    $v = $json.$k
    if (-not (Test-TextList $v)) { & $err $k 'use a list of non-empty texts'; continue }
    if ($k -eq 'authors') { continue }
    $re = if ($k -eq 'keywords') { '^[a-z0-9][a-z0-9-]*\z' } else { '^[a-z][a-z0-9-]*\z' }
    $seen = @{}; $i = -1
    foreach ($x in $v) {
      $i++
      if ($x -cnotmatch $re) { & $err "$k[$i]" "'$x': use lowercase letters, digits and -" }
      elseif ($k -ne 'keywords' -and $seen.ContainsKey($x)) { & $err "$k[$i]" "'$x' is listed twice" }
      $seen[$x] = $true
    }
    if ($k -eq 'keywords' -and @($v).Count -gt 20) { & $err $k 'at most 20 keywords' }
  }
  if ($json.PSObject.Properties['accepts']) {
    if (-not ($json.accepts -is [array])) { & $err 'accepts' 'use a list of { "kind": <capability>, "inputs": [texts] }' }
    else {
      $i = -1
      foreach ($a in $json.accepts) {
        $i++
        if (-not ($a -is [System.Management.Automation.PSCustomObject])) { & $err "accepts[$i]" 'must be an object (kind, inputs)'; continue }
        foreach ($p in $a.PSObject.Properties) { if (@('kind', 'inputs') -cnotcontains $p.Name -and -not $p.Name.StartsWith('_')) { & $err "accepts[$i].$($p.Name)" 'unknown key (use kind, inputs)' } }
        if (-not $a.PSObject.Properties['kind'] -or -not ($a.kind -is [string]) -or $a.kind -cnotmatch '^[a-z][a-z0-9-]*\z') { & $err "accepts[$i].kind" 'name what it takes (lowercase letters, digits and -)' }
        if ($a.PSObject.Properties['inputs'] -and -not (Test-TextList $a.inputs)) { & $err "accepts[$i].inputs" 'use a list of non-empty texts' }
      }
    }
  }
  if ($json.PSObject.Properties['engines']) {
    $e = $json.engines
    if (-not ($e -is [System.Management.Automation.PSCustomObject])) { & $err 'engines' 'must be an object ({ "relay": "<range>" })' }
    else {
      foreach ($p in $e.PSObject.Properties) { if ($p.Name -cne 'relay' -and -not $p.Name.StartsWith('_')) { & $warn "engines.$($p.Name)" 'unknown key (ignored)' } }
      if ($e.PSObject.Properties['relay']) {
        if (-not ($e.relay -is [string]) -or -not (Test-SemverRange $e.relay)) { & $err 'engines.relay' "'$($e.relay)': use a version range such as >=0.6.0, ^1.2.0 or 1.x" }
        elseif (-not (Get-RelayVersion)) { & $warn 'engines.relay' "this relay's version is unknown (no VERSION file); not checked" }
        else { $why = Get-PackEngineError $json; if ($why) { & $err 'engines.relay' ($why -replace '^team\.json: engines\.relay: ', '') } }
      }
    }
  }
  return (& $done)
}

# ---------- what a team needs on a computer: team.json "requires" (T-057, D-093) ----------
# Nothing in it is ever run as written: tools are named by an executable name plus a flag from a fixed list, or by a
# package id; the relay composes every check and install command itself.
$script:reqManagers = @('winget', 'scoop', 'choco', 'npm', 'pipx', 'pip', 'apt', 'brew')
$script:reqVersionArgs = @('--version', '-version', 'version', '-v', '-V', '--help')

# An executable name: no path, no drive, no "..", nothing a shell would read; no extension but .exe.
function Test-ExeName($x) {
  if (-not ($x -is [string]) -or $x -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*\z' -or $x.Contains('..') -or $x.EndsWith('.')) { return $false }
  return ([IO.Path]::GetExtension($x).ToLower() -in @('', '.exe'))
}

# A package id for a manager. npm: name or @scope/name (a bare a/b would be a GitHub repository to npm); pip and pipx: a
# name only (a/b would be a folder).
function Test-PackageId([string]$manager, $id) {
  if (-not ($id -is [string]) -or $id -cnotmatch '^[A-Za-z0-9@][A-Za-z0-9._@/+-]*\z' -or $id.Contains('..') -or $id.EndsWith('/')) { return $false }
  if ($manager -eq 'npm') { return ($id -cmatch '^(@[A-Za-z0-9][A-Za-z0-9._+-]*/)?[A-Za-z0-9][A-Za-z0-9._+-]*\z') }
  if ($manager -in @('pip', 'pipx')) { return ($id -cmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*\z') }
  return $true
}

# A name for the screen: one line, whatever the pack wrote.
function Get-ReqText($x) { return (([string]$x) -replace '[\x00-\x1f\x7f]+', ' ').Trim() }

# The "requires" of a team.json as checkable items: @{ items; errors; warnings }. An item that breaks a rule is kept
# with valid = $false (the check shows it as INVALID and never probes it). Every unknown key inside "requires", at any
# depth, is an error, unlike the top level: a misspelled "exe" must not silently turn a requirement off.
function Get-TeamRequirements($json) {
  $items = New-Object System.Collections.ArrayList
  $errs = New-Object System.Collections.ArrayList
  $warns = New-Object System.Collections.ArrayList
  $err = { param($f, $w) [void]$errs.Add(@{ field = $f; what = $w }) }
  $done = { @{ items = @($items.ToArray()); errors = @($errs.ToArray()); warnings = @($warns.ToArray()) } }
  # A mistake that hides a whole part of the block: it is an item too, so the check can't call the team ready.
  $broken = { param($kind, $name, $f, $w) & $err $f $w; [void]$items.Add(@{ kind = $kind; name = (Get-ReqText $name); required = $true; valid = $false; why = "${f}: $w" }) }
  if (-not $json -or -not $json.PSObject.Properties['requires'] -or $null -eq $json.requires) { return (& $done) }
  $req = $json.requires
  if (-not ($req -is [System.Management.Automation.PSCustomObject])) { & $broken 'requires' 'requires' 'requires' 'must be an object (tools, env, agents, os)'; return (& $done) }
  foreach ($p in $req.PSObject.Properties) {
    if (@('tools', 'env', 'agents', 'os') -cnotcontains $p.Name -and -not $p.Name.StartsWith('_')) { & $broken 'requires' $p.Name "requires.$($p.Name)" 'unknown key (use tools, env, agents, os)' }
  }

  if ($req.PSObject.Properties['tools']) {
    if (-not ($req.tools -is [array])) { & $broken 'tool' 'tools' 'requires.tools' 'use a list of tools' }
    else {
      $names = @{}; $i = -1
      foreach ($t in $req.tools) {
        $i++; $at = "requires.tools[$i]"
        if (-not ($t -is [System.Management.Automation.PSCustomObject])) { & $broken 'tool' "tools[$i]" $at 'must be an object'; continue }
        $bad = New-Object System.Collections.ArrayList
        $fault = { param($f, $w) [void]$bad.Add(@{ field = $f; what = $w }) }
        foreach ($p in $t.PSObject.Properties) {
          if (@('name', 'exe', 'npm', 'pip', 'versionArg', 'min', 'install', 'manual', 'optional') -cnotcontains $p.Name -and -not $p.Name.StartsWith('_')) { & $fault "$at.$($p.Name)" 'unknown key' }
        }
        $nameOk = ($t.PSObject.Properties['name'] -and $t.name -is [string] -and $t.name -cmatch '^[a-z][a-z0-9-]*\z')
        if (-not $nameOk) { & $fault "$at.name" 'name the tool (lowercase letters, digits and -)' }
        elseif ($names.ContainsKey($t.name)) { & $fault "$at.name" "'$($t.name)' is listed twice" }
        else { $names[$t.name] = $true }
        $sources = @(@('exe', 'npm', 'pip') | Where-Object { $t.PSObject.Properties[$_] })
        $source = ''; $id = ''
        if ($sources.Count -ne 1) { & $fault $at 'give exactly one of exe, npm or pip' }
        else {
          $source = $sources[0]; $id = $t.$source
          if ($source -eq 'exe') { if (-not (Test-ExeName $id)) { & $fault "$at.exe" "'$(Get-ReqText $id)': an executable name only (no path, no extension but .exe)" } }
          elseif (-not (Test-PackageId $source $id)) { & $fault "$at.$source" "'$(Get-ReqText $id)': a package name only" }
        }
        $versionArg = '--version'
        if ($t.PSObject.Properties['versionArg']) {
          if ($source -and $source -ne 'exe') { & $fault "$at.versionArg" 'only with exe' }
          elseif (-not ($t.versionArg -is [string]) -or $script:reqVersionArgs -cnotcontains $t.versionArg) { & $fault "$at.versionArg" "use one of $($script:reqVersionArgs -join ', ')" }
          else { $versionArg = $t.versionArg }
        }
        $min = ''
        if ($t.PSObject.Properties['min']) {
          if (-not ($t.min -is [string]) -or $t.min -cnotmatch '^\d{1,6}\.\d{1,6}(\.\d{1,6})?\z') { & $fault "$at.min" 'use "x.y" or "x.y.z" (a text)' }
          else { $min = $t.min }
        }
        $optional = $false
        if ($t.PSObject.Properties['optional']) { if ($t.optional -is [bool]) { $optional = $t.optional } else { & $fault "$at.optional" 'use true or false' } }
        $manual = ''
        if ($t.PSObject.Properties['manual']) {
          if (-not ($t.manual -is [string]) -or -not $t.manual.Trim() -or $t.manual.Length -gt 300 -or $t.manual -match '[\x00-\x1f]') { & $fault "$at.manual" 'one line of at most 300 characters' }
          else { $manual = $t.manual.Trim() }
        }
        $install = @{}
        if ($t.PSObject.Properties['install']) {
          if (-not ($t.install -is [System.Management.Automation.PSCustomObject])) { & $fault "$at.install" 'must be an object (windows, linux, mac, any)' }
          else {
            foreach ($p in $t.install.PSObject.Properties) {
              if ($p.Name.StartsWith('_')) { continue }
              if (@('windows', 'linux', 'mac', 'any') -cnotcontains $p.Name) { & $fault "$at.install.$($p.Name)" 'unknown key (use windows, linux, mac, any)'; continue }
              $spec = [regex]::Match([string]$p.Value, '^([a-z]+):(.+)\z')
              if (-not ($p.Value -is [string]) -or -not $spec.Success -or $script:reqManagers -cnotcontains $spec.Groups[1].Value) {
                & $fault "$at.install.$($p.Name)" "use ""<manager>:<id>"" with $($script:reqManagers -join ', ')"
              } elseif (-not (Test-PackageId $spec.Groups[1].Value $spec.Groups[2].Value)) { & $fault "$at.install.$($p.Name)" "'$(Get-ReqText $spec.Groups[2].Value)': a package id only" }
              else { $install[$p.Name] = @{ manager = $spec.Groups[1].Value; id = $spec.Groups[2].Value } }
            }
          }
        }
        if (-not $t.PSObject.Properties['install'] -and -not $t.PSObject.Properties['manual']) { [void]$warns.Add(@{ field = $at; what = 'no "install" or "manual": the check can only say it is missing' }) }
        foreach ($b in $bad) { & $err $b.field $b.what }
        $shown = if ($t.PSObject.Properties['name'] -and (Get-ReqText $t.name)) { Get-ReqText $t.name } else { "tools[$i]" }
        [void]$items.Add(@{ kind = $(if ($source -in @('npm', 'pip')) { $source } else { 'tool' }); name = $shown; required = (-not $optional); valid = (-not $bad.Count)
                            why = $(if ($bad.Count) { "$($bad[0].field): $($bad[0].what)" } else { '' }); id = $id; versionArg = $versionArg; min = $min; install = $install; manual = $manual })
      }
    }
  }

  if ($req.PSObject.Properties['env']) {
    if (-not ($req.env -is [array])) { & $broken 'env' 'env' 'requires.env' 'use a list of environment names' }
    else {
      $i = -1
      foreach ($v in $req.env) {
        $i++; $at = "requires.env[$i]"
        if (-not ($v -is [System.Management.Automation.PSCustomObject])) { & $broken 'env' "env[$i]" $at 'must be an object'; continue }
        $bad = New-Object System.Collections.ArrayList
        $fault = { param($f, $w) [void]$bad.Add(@{ field = $f; what = $w }) }
        foreach ($p in $v.PSObject.Properties) { if (@('name', 'where', 'optional', 'why') -cnotcontains $p.Name -and -not $p.Name.StartsWith('_')) { & $fault "$at.$($p.Name)" 'unknown key (use name, where, optional, why)' } }
        if (-not ($v.name -is [string]) -or $v.name -cnotmatch '^[A-Z_][A-Z0-9_]*\z') { & $fault "$at.name" 'an environment variable name in capitals' }
        $where = 'any'
        if ($v.PSObject.Properties['where']) { if (-not ($v.where -is [string]) -or @('env', '.env', 'any') -cnotcontains $v.where) { & $fault "$at.where" 'use "env", ".env" or "any"' } else { $where = $v.where } }
        $optional = $false
        if ($v.PSObject.Properties['optional']) { if ($v.optional -is [bool]) { $optional = $v.optional } else { & $fault "$at.optional" 'use true or false' } }
        $why = ''
        if ($v.PSObject.Properties['why']) { if (-not ($v.why -is [string]) -or $v.why.Length -gt 300 -or $v.why -match '[\x00-\x1f]') { & $fault "$at.why" 'one line of at most 300 characters' } else { $why = $v.why } }
        foreach ($b in $bad) { & $err $b.field $b.what }
        $shown = if (Get-ReqText $v.name) { Get-ReqText $v.name } else { "env[$i]" }
        [void]$items.Add(@{ kind = 'env'; name = $shown; required = (-not $optional); valid = (-not $bad.Count)
                            why = $(if ($bad.Count) { "$($bad[0].field): $($bad[0].what)" } else { '' }); where = $where; note = $why })
      }
    }
  }

  if ($req.PSObject.Properties['agents']) {
    if (-not ($req.agents -is [array])) { & $broken 'agent' 'agents' 'requires.agents' 'use a list of agents' }
    else {
      $i = -1; $seen = @{}
      foreach ($a in $req.agents) {
        $i++
        if (-not ($a -is [string]) -or @('claude', 'codex', 'antigravity', 'opencode') -cnotcontains $a) { & $broken 'agent' $a "requires.agents[$i]" "unknown agent '$(Get-ReqText $a)' (use claude, codex, antigravity, opencode)"; continue }
        if ($seen.ContainsKey($a)) { continue }
        $seen[$a] = $true
        [void]$items.Add(@{ kind = 'agent'; name = $a; required = $true; valid = $true; why = '' })
      }
    }
  }

  if ($req.PSObject.Properties['os']) {
    if (-not ($req.os -is [array])) { & $broken 'os' 'os' 'requires.os' 'use a list (windows, linux, mac)' }
    else {
      $list = @(); $i = -1
      foreach ($o in $req.os) {
        $i++
        if (-not ($o -is [string]) -or @('windows', 'linux', 'mac') -cnotcontains $o) { & $broken 'os' $o "requires.os[$i]" "unknown system '$(Get-ReqText $o)' (use windows, linux, mac)"; continue }
        $list += $o
      }
      if ($list.Count) { [void]$items.Add(@{ kind = 'os'; name = ($list -join ', '); required = $true; valid = $true; why = ''; list = $list }) }
    }
  }
  return (& $done)
}

# ---------- what a pack's folder may hold (T-057, D-093) ----------
$script:packLimits = @{ total = 5MB; file = 1MB }   # (T-061 may make them settings)
$script:packExecutables = @('.exe', '.dll', '.bat', '.cmd', '.com', '.msi', '.scr', '.so', '.dylib', '.jar', '.vbs')
$script:packSecretNames = '(?i)^(\.env(\..*)?|.*\.pem|.*\.key|id_rsa.*|.*\.pfx|.*\.p12)$'
$script:packSkipped = @('.git', '__pycache__', 'node_modules')   # never installed (Copy-PackTree)

# A symbolic link or junction. A cloud-synced (OneDrive) file or folder is a reparse point too, but not a link.
function Test-PackLink($item) {
  if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
  return [bool]($item.LinkType -or @($item.Target | Where-Object { $_ }).Count)
}

# Every file of a pack folder, without following a link: @{ errors; warnings } of @{ file; field; what }. Names, sizes
# and bytes only; nothing in a pack is run. The relay's secret rules (Find-Secrets) apply too where they are loaded.
function Get-PackAuditErrors([string]$dir) {
  $errors = New-Object System.Collections.ArrayList
  $warnings = New-Object System.Collections.ArrayList
  $err = { param($file, $field, $what) [void]$errors.Add(@{ file = $file; field = $field; what = $what }) }
  $top = (Get-Item -LiteralPath $dir -Force).FullName.TrimEnd('\')
  $scan = @(); $total = [long]0; $skipSeen = @{}
  $todo = New-Object System.Collections.Queue; $todo.Enqueue($top)
  while ($todo.Count) {
    foreach ($c in @(Get-ChildItem -LiteralPath $todo.Dequeue() -Force -ErrorAction SilentlyContinue | Sort-Object Name)) {
      $rel = $c.FullName.Substring($top.Length + 1) -replace '\\', '/'
      if (Test-PackLink $c) { & $err $rel 'link' 'a symbolic link or junction; a pack holds only its own files'; continue }
      if ($c.PSIsContainer) {
        if ($script:packSkipped -contains $c.Name) {
          if (-not $skipSeen[$c.Name]) { $skipSeen[$c.Name] = $true; [void]$warnings.Add(@{ file = $rel; field = 'skipped'; what = 'not part of a pack (install leaves it out)' }) }
          continue
        }
        $todo.Enqueue($c.FullName); continue
      }
      $total += $c.Length
      if ($c.Length -gt $script:packLimits.file) { & $err $rel 'size' "over $([int]($script:packLimits.file / 1MB)) MB" }
      if ($script:packExecutables -contains $c.Extension.ToLower()) { & $err $rel 'executable' 'a pack holds no programs; name them under requires' }
      if ($c.Name -ne '.env.example' -and $c.Name -match $script:packSecretNames) { & $err $rel 'secret' 'a file for keys or passwords'; continue }
      if ($c.Length -gt $script:packLimits.file) { continue }
      $scan += $rel
      if ($c.Extension -eq '.ps1') {
        $line = 1
        foreach ($b in [IO.File]::ReadAllBytes($c.FullName)) {
          if ($b -gt 127) { & $err $rel 'text' "line $line is not ASCII (Windows PowerShell 5.1 misreads it)"; break }
          if ($b -eq 10) { $line++ }
        }
      }
    }
  }
  if ($total -gt $script:packLimits.total) { & $err 'team.json' 'size' "the pack is over $([int]($script:packLimits.total / 1MB)) MB" }
  if ($scan.Count -and (Get-Command Find-Secrets -CommandType Function -ErrorAction SilentlyContinue)) {
    $Folder = $top   # Find-Secrets reads its paths under $Folder
    $examples = @($scan | Where-Object { ($_ -split '/')[-1] -eq '.env.example' })   # its name is fine; its text is read
    foreach ($hit in (Find-Secrets $scan $examples)) {
      if ($hit -match '^(.*) \(([^()]*)\)$') { & $err $Matches[1] 'secret' "looks like it holds $($Matches[2])" }
    }
  }
  return @{ errors = @($errors.ToArray()); warnings = @($warnings.ToArray()) }
}

# ---------- validate ----------
function Get-CharterHeadings { return @('Purpose', 'Deliverables', 'Definition of done', 'Inputs', 'Outputs', 'Sign-off gates', 'Never without a human', 'Handoffs to other teams') }
function Get-GuideHeadings { return @('When to use this team', 'Before you start', 'Starting a relay', 'Your part', "The team's part", 'What happens, step by step', 'Where you are needed', 'When to step in', 'In the morning', 'Troubleshooting') }

# The "## " headings of a Markdown file (code blocks left out), curly apostrophes made straight.
function Get-MarkdownSections([string]$text) {
  $out = @(); $inCode = $false; $cur = $null
  foreach ($line in ($text -split "`r?`n")) {
    if ($line -match '^\s*(```|~~~)') { $inCode = -not $inCode }
    if (-not $inCode -and $line -match '^##\s+(.+?)\s*$') {
      if ($cur) { $out += ,$cur }
      $cur = @{ heading = $Matches[1].Replace([string][char]0x2019, "'"); body = '' }
      continue
    }
    if ($cur) { $cur.body += "$line`n" }
  }
  if ($cur) { $out += ,$cur }
  return $out
}
# Does the heading start with these words ("Before you start (one-time setup)" starts with "Before you start")?
function Test-HeadingStarts([string]$heading, [string]$want) {
  if (-not $heading.StartsWith($want, [StringComparison]::OrdinalIgnoreCase)) { return $false }
  return ($heading.Length -eq $want.Length -or $heading.Substring($want.Length, 1) -notmatch '[A-Za-z0-9]')
}

function Test-SkillName([string]$s) { return ($s -match '^[a-z0-9][a-z0-9._-]*$' -and -not $s.Contains('..')) }

# Check one pack folder against the schema and the D-040 rules: @{ errors; warnings }, each line
# "<pack>/<file>: <field>: <problem>".
function Test-TeamPack([string]$dir) {
  $errors = New-Object System.Collections.ArrayList
  $warnings = New-Object System.Collections.ArrayList
  $item = Get-Item -LiteralPath $dir -ErrorAction SilentlyContinue
  $leaf = if ($item) { $item.Name } else { Split-Path $dir -Leaf }
  $err = { param($file, $field, $what) [void]$errors.Add("$leaf/${file}: ${field}: $what") }
  $warn = { param($file, $field, $what) [void]$warnings.Add("$leaf/${file}: ${field}: $what") }
  $result = { @{ errors = @($errors.ToArray()); warnings = @($warnings.ToArray()) } }
  if (-not $item -or -not $item.PSIsContainer) { & $err 'team.json' 'folder' "no such folder: $dir"; return (& $result) }

  $j = $null
  $jf = Join-Path $dir 'team.json'
  if (-not (Test-Path -LiteralPath $jf -PathType Leaf)) { & $err 'team.json' 'file' 'missing' }
  else { try { $j = Read-JsonUtf8 $jf } catch { & $err 'team.json' 'JSON' $_.Exception.Message } }

  $teamRoles = $null; $skills = @()
  if ($j) {
    $known = @('name', 'version', 'description', 'useWhen', 'roles', 'models', 'quality', 'skills', 'studio', 'inputs', 'outputs', 'humanGates',
               'protocol', 'license', 'repository', 'homepage', 'authors', 'keywords', 'engines', 'provides', 'accepts', 'needs', 'requires')
    foreach ($p in $j.PSObject.Properties) {
      if ($known -cnotcontains $p.Name -and -not $p.Name.StartsWith('_') -and -not $p.Name.StartsWith('$')) { & $warn 'team.json' $p.Name 'unknown key (ignored)' }
    }
    $name = [string]$j.name
    if (-not $name) { & $err 'team.json' 'name' 'missing' }
    elseif ($name -cnotmatch '^[a-z][a-z0-9-]*$') { & $err 'team.json' 'name' "'$name': use lowercase letters, digits and -, starting with a letter" }
    elseif ($name -cne $leaf.ToLower()) { & $err 'team.json' 'name' "'$name' does not match the folder name '$leaf'" }   # lookup ignores the folder's case
    if ([string]$j.version -notmatch '^\d+\.\d+\.\d+$') { & $err 'team.json' 'version' "'$($j.version)': use major.minor.patch, e.g. 0.1.0" }
    $desc = $j.description
    if (-not ($desc -is [string]) -or -not $desc.Trim() -or $desc.Length -gt 160 -or $desc -match "[`r`n]") { & $err 'team.json' 'description' 'one line of 1 to 160 characters is required' }
    foreach ($key in @('useWhen', 'skills', 'inputs', 'outputs', 'humanGates')) {
      if (-not $j.PSObject.Properties[$key]) { continue }
      $v = $j.$key
      if (-not ($v -is [array]) -or @($v | Where-Object { -not ($_ -is [string]) -or -not $_.Trim() }).Count) { & $err 'team.json' $key 'use a list of non-empty texts' }
    }

    # roles
    if (-not $j.PSObject.Properties['roles'] -or -not ($j.roles -is [array]) -or -not @($j.roles).Count) { & $err 'team.json' 'roles' 'a non-empty array is required' }
    else {
      $knownCaps = @(Get-KnownCaps); $roleKeys = @('role', 'kind', 'agent', 'effort', 'once', 'judge', 'caps', 'job')
      $i = -1; $allObjects = $true; $seen = @{}
      foreach ($r in $j.roles) {
        $i++
        if (-not ($r -is [System.Management.Automation.PSCustomObject])) { & $err 'team.json' "roles[$i]" 'must be an object'; $allObjects = $false; continue }
        foreach ($p in $r.PSObject.Properties) { if ($roleKeys -cnotcontains $p.Name -and -not $p.Name.StartsWith('_')) { & $warn 'team.json' "roles[$i].$($p.Name)" 'unknown key (ignored)' } }
        $rn = ([string]$r.role).Trim().ToLower()
        if ($rn -and $seen.ContainsKey($rn)) { & $err 'team.json' "roles[$i].role" "'$rn' is used twice" } else { $seen[$rn] = $true }
        if (-not $r.PSObject.Properties['agent']) { & $warn 'team.json' "roles[$i].agent" 'not given: the relay uses claude' }
        elseif (([string]$r.agent).ToLower() -notin $script:selAgents) { & $err 'team.json' "roles[$i].agent" "unknown agent '$($r.agent)' (use claude, codex, antigravity or opencode)" }
        if ($r.PSObject.Properties['effort'] -and ([string]$r.effort).ToLower() -notin $script:selLevels) { & $err 'team.json' "roles[$i].effort" "unknown effort '$($r.effort)' (use $($script:selLevels -join ', '))" }
        if (-not ($r.job -is [string]) -or -not $r.job.Trim()) { & $err 'team.json' "roles[$i].job" 'say what this role does (non-empty text)' }
        foreach ($flag in @('once', 'judge')) { if ($r.PSObject.Properties[$flag] -and -not ($r.$flag -is [bool])) { & $err 'team.json' "roles[$i].$flag" 'use true or false' } }
        if ($r.PSObject.Properties['caps'] -and $null -ne $r.caps) {
          if (-not ($r.caps -is [System.Management.Automation.PSCustomObject])) { & $err 'team.json' "roles[$i].caps" 'must be an object' }
          else { foreach ($c in $r.caps.PSObject.Properties) { if ($knownCaps -cnotcontains $c.Name) { & $err 'team.json' "roles[$i].caps.$($c.Name)" "unknown cap (use $($knownCaps -join ', '))" } } }
        }
      }
      if ($allObjects) {
        try { $teamRoles = ConvertTo-TeamRoles $leaf $j.roles 3>$null }
        catch {
          if ($script:teamErrorAt) { & $err 'team.json' $script:teamErrorAt.at $script:teamErrorAt.what }
          else { & $err 'team.json' 'roles' $_.Exception.Message }
        }
      }
    }

    # models: role, the role's coding-kind name, '*', or <one of these>.recheck -> a chain
    if ($j.PSObject.Properties['models'] -and $null -ne $j.models) {
      if (-not ($j.models -is [System.Management.Automation.PSCustomObject])) { & $err 'team.json' 'models' 'must be an object (role -> chain)' }
      else {
        $keys = @('*')
        if ($teamRoles) { foreach ($r in $teamRoles) { $keys += $r.role; $lk = Legacy-KindKey $r.kind; if ($lk) { $keys += $lk } } }
        foreach ($p in $j.models.PSObject.Properties) {
          if ($p.Name.StartsWith('_')) { continue }
          $base = $p.Name -replace '\.recheck$', ''
          if ($p.Name -eq 'extends') { & $err 'team.json' 'models.extends' "a pack's models can't extend a profile"; continue }
          if ($teamRoles -and $keys -cnotcontains $base) { & $err 'team.json' "models.$($p.Name)" "'$base' is not a role of this team"; continue }
          $v = $p.Value
          $text = if ($v -is [array]) { ($v | ForEach-Object { [string]$_ }) -join '|' } else { [string]$v }
          if (-not ($v -is [array]) -and -not ($v -is [string])) { & $err 'team.json' "models.$($p.Name)" 'use a chain text, e.g. "claude:sonnet@high|codex:sol"'; continue }
          try { $chain = Parse-Chain $text; if (-not $chain.Count) { & $err 'team.json' "models.$($p.Name)" 'the chain is empty' } }
          catch { & $err 'team.json' "models.$($p.Name)" $_.Exception.Message }
        }
      }
    }

    # quality: the team's own Quality map (T-017)
    if ($j.PSObject.Properties['quality'] -and $null -ne $j.quality) {
      foreach ($b in @(Test-QualityMap $j.quality)) { & $err 'team.json' $b.field $b.what }
      if ($j.quality.PSObject.Properties['escalate']) { & $warn 'team.json' 'quality.escalate' "ignored: only relay-defaults.json's quality.escalate is read" }
    }

    # skills
    if ($j.PSObject.Properties['skills'] -and ($j.skills -is [array])) {
      $i = -1
      foreach ($s in $j.skills) {
        $i++
        if (-not ($s -is [string]) -or -not $s.Trim()) { continue }
        if (-not (Test-SkillName $s)) { & $err 'team.json' "skills[$i]" "'$s' is not a folder name"; continue }
        $skills += $s
        if (-not (Test-Path -LiteralPath (Join-Path $dir "skills\$s\SKILL.md") -PathType Leaf)) { & $err 'team.json' "skills[$i]" "'$s' has no skills/$s/SKILL.md in the pack" }
      }
    }
    $sk = Join-Path $dir 'skills'
    if (Test-Path -LiteralPath $sk -PathType Container) {
      foreach ($d in @(Get-ChildItem -LiteralPath $sk -Directory)) { if ($skills -notcontains $d.Name) { & $warn 'team.json' 'skills' "the folder skills/$($d.Name) is not listed" } }
    }

    # studio (T-031): safe paths, and every file it names is in the pack
    $plan = Get-StudioPlan $j $item.FullName
    if ($plan) {
      foreach ($e in $plan.errors) { & $err 'team.json' $e.field $e.what }
      foreach ($w in $plan.warnings) { & $warn 'team.json' $w.field $w.what }
    }

    # protocol, metadata, engines, capabilities and requires (T-057)
    foreach ($part in @((Get-PackMetaProblems $j), (Get-TeamRequirements $j))) {
      foreach ($x in $part.errors) { & $err 'team.json' $x.field $x.what }
      foreach ($x in $part.warnings) { & $warn 'team.json' $x.field $x.what }
    }
  }

  # the two documents
  foreach ($doc in @('CHARTER.md', 'GUIDE.md')) {
    $p = Join-Path $dir $doc
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { & $err $doc 'file' 'missing'; continue }
    $sections = @(Get-MarkdownSections ([IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)))
    if ($doc -eq 'CHARTER.md') {
      foreach ($h in (Get-CharterHeadings)) {
        if (-not @($sections | Where-Object { Test-HeadingStarts $_.heading $h }).Count) { & $err $doc 'headings' "missing '## $h'" }
      }
    } else {
      # Exactly these, in this order.
      $want = @(Get-GuideHeadings); $missing = @()
      foreach ($h in $want) { if (-not @($sections | Where-Object { Test-HeadingStarts $_.heading $h }).Count) { $missing += $h; & $err $doc 'headings' "missing '## $h'" } }
      $extra = 0
      foreach ($s in $sections) {
        if (-not @($want | Where-Object { Test-HeadingStarts $s.heading $_ }).Count) { $extra++; & $err $doc 'headings' "unexpected '## $($s.heading)' (use ### inside a section)" }
      }
      if (-not $missing.Count -and -not $extra -and $sections.Count -eq $want.Count) {
        for ($i = 0; $i -lt $want.Count; $i++) {
          if (-not (Test-HeadingStarts $sections[$i].heading $want[$i])) { & $err $doc 'headings' "out of order: '## $($want[$i])' must be number $($i + 1)"; break }
        }
      } elseif (-not $missing.Count -and -not $extra -and $sections.Count -gt $want.Count) { & $err $doc 'headings' 'a heading is repeated' }
    }
    foreach ($s in $sections) { if (-not $s.body.Trim()) { & $warn $doc 'headings' "'## $($s.heading)' has no text under it" } }
  }

  foreach ($f in @('team.json', 'CHARTER.md', 'GUIDE.md')) {
    $p = Join-Path $dir $f
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
    $n = [regex]::Matches([IO.File]::ReadAllText($p, [Text.Encoding]::UTF8), '\bTODO\b').Count
    if ($n) { & $err $f 'text' "$n TODO$(if ($n -gt 1) { 's' }) left" }
  }

  # every file in the folder (T-057)
  $audit = Get-PackAuditErrors $item.FullName
  foreach ($x in $audit.errors) { & $err $x.file $x.field $x.what }
  foreach ($x in $audit.warnings) { & $warn $x.file $x.field $x.what }
  return (& $result)
}

# ---------- new ----------
# Copy a pack folder, leaving out what must never travel with it (keys, caches, a git folder).
function Copy-PackTree([string]$from, [string]$to) {
  New-Item -ItemType Directory -Path $to -Force | Out-Null
  foreach ($c in @(Get-ChildItem -LiteralPath $from -Force)) {
    if ($c.Name -in @('__pycache__', 'node_modules', '.git') -or $c.Name -like '*.pyc' -or $c.Name -eq '.env' -or ($c.Name -like '.env.*' -and $c.Name -ne '.env.example')) { continue }
    $dst = Join-Path $to $c.Name
    if ($c.PSIsContainer) { Copy-PackTree $c.FullName $dst }
    else { Copy-Item -LiteralPath $c.FullName -Destination $dst -Force }
  }
}

function Set-JsonString([string]$text, [string]$key, [string]$value) {
  $re = New-Object System.Text.RegularExpressions.Regex ('"' + [regex]::Escape($key) + '"\s*:\s*"(?:[^"\\]|\\.)*"')
  $new = '"' + $key + '": "' + $value.Replace('\', '\\').Replace('"', '\"') + '"'
  return $re.Replace($text, [Text.RegularExpressions.MatchEvaluator] { param($m) $new }, 1)
}

# Keep a document's title and "## " headings; every section body becomes a TODO.
function ConvertTo-TodoDocument([string]$text, [string]$name, [string]$from, [string]$file) {
  $title = if ($file -eq 'GUIDE.md') { "# $name team: guide" } else { "# $name team: charter" }
  $lines = @($title, '')
  foreach ($s in @(Get-MarkdownSections $text)) { $lines += @("## $($s.heading)", '', "TODO: write this section for the $name team (the $from pack's $file shows how it was said there).", '') }
  return ($lines -join "`n")
}

# Scaffold <targetRoot>/<name> from the template, or from another pack. Returns the new folder.
function New-TeamPack([string]$name, [string]$from, [string]$targetRoot, [string]$folder) {
  $name = ([string]$name).Trim()
  if ($name -cnotmatch '^[a-z][a-z0-9-]*$') { throw "Bad team name '$name': use lowercase letters, digits and -, starting with a letter." }
  $target = Join-Path $targetRoot $name
  if (Test-Path -LiteralPath $target) { throw "$target already exists; nothing was changed." }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  if ($from) {
    $src = Find-TeamPack $from $folder
    if (-not $src) { throw "No pack '$from' to copy from (a team that only lives in relay-defaults.json is not a pack)." }
    $bad = Get-PackHardError $src
    if ($bad) { throw "Pack '$from' can't be copied: $bad" }
    $srcDir = $src.dir
  }
  $template = ''
  foreach ($d in (Get-TeamDirs '')) { if ($d.source -eq 'built-in' -and (Test-Path -LiteralPath (Join-Path $d.dir '_template\team.json'))) { $template = Join-Path $d.dir '_template' } }
  if (-not $template) { $template = Join-Path $PSScriptRoot 'teams\_template' }
  if (-not $from) {
    if (-not (Test-Path -LiteralPath (Join-Path $template 'team.json'))) { throw "The pack template is missing: $template" }
    $srcDir = $template
  }
  Copy-PackTree $srcDir $target
  # The template folder also holds org.md's template ('relay org init', T-034): that is not part of a pack.
  if (-not $from) { Remove-Item -LiteralPath (Join-Path $target 'org.md') -Force -ErrorAction SilentlyContinue }
  $jf = Join-Path $target 'team.json'
  $text = [IO.File]::ReadAllText($jf, [Text.Encoding]::UTF8)
  $text = Set-JsonString $text 'name' $name
  if ($from) {
    $text = Set-JsonString $text 'version' '0.1.0'
    $text = Set-JsonString $text 'description' "TODO: one line saying what the $name team makes"
  }
  [IO.File]::WriteAllText($jf, $text, $utf8)
  foreach ($doc in @('CHARTER.md', 'GUIDE.md')) {
    $p = Join-Path $target $doc
    $copied = $from -and (Test-Path -LiteralPath $p)
    # No document of its own (or a new pack): the template's.
    $read = if (Test-Path -LiteralPath $p) { $p } else { Join-Path $template $doc }
    if (-not (Test-Path -LiteralPath $read)) { continue }
    $d = [IO.File]::ReadAllText($read, [Text.Encoding]::UTF8)
    $d = if ($copied) { ConvertTo-TodoDocument $d $name $from $doc } else { $d.Replace('<name>', $name) }
    [IO.File]::WriteAllText($p, $d, $utf8)
  }
  return $target
}

# ---------- install a pack's skills ----------
# Where skills go and where replaced ones are kept. Tests set $script:skillDirsOverride = @{ targets; backups }.
function Get-SkillDirs {
  if ($script:skillDirsOverride) { return $script:skillDirsOverride }
  return @{ targets = @((Join-Path $HOME '.agents\skills'), (Join-Path $HOME '.claude\skills')); backups = (Join-Path $HOME '.agents\backups\skills') }
}

# Is every file of $source present and identical in $target? (Extra files there, such as a .env or a cache the skill
# made, don't count.)
function Test-SkillSame([string]$source, [string]$target) {
  $root = (Get-Item -LiteralPath $source).FullName.TrimEnd('\')
  foreach ($f in @(Get-ChildItem -LiteralPath $root -Recurse -File -Force)) {
    $rel = $f.FullName.Substring($root.Length + 1)
    if ($rel -match '(^|\\)(__pycache__|node_modules|\.git)(\\|$)' -or $rel -like '*.pyc' -or $f.Name -eq '.env' -or ($f.Name -like '.env.*' -and $f.Name -ne '.env.example')) { continue }
    $t = Join-Path $target $rel
    if (-not (Test-Path -LiteralPath $t -PathType Leaf)) { return $false }
    if ((Get-FileHash -LiteralPath $f.FullName).Hash -ne (Get-FileHash -LiteralPath $t).Hash) { return $false }
  }
  return $true
}

# Copy a pack's skills into both skill folders. A skill that differs is first copied to the backups folder (never
# next to the skill: an agent would load that as a skill too). Returns one row per skill and target.
function Install-TeamSkills($pack) {
  $bad = Get-PackHardError $pack
  if ($bad) { throw "Pack '$($pack.name)': $bad" }
  $skills = @(); if ($pack.json.PSObject.Properties['skills']) { $skills = @($pack.json.skills) }
  foreach ($s in $skills) {
    if (-not (Test-SkillName ([string]$s)) -or -not (Test-Path -LiteralPath (Join-Path $pack.dir "skills\$s\SKILL.md") -PathType Leaf)) {
      throw "Pack '$($pack.name)': skill '$s' has no skills/$s/SKILL.md; nothing was installed."
    }
  }
  $dirs = Get-SkillDirs
  $rows = @()
  foreach ($s in $skills) {
    $src = Join-Path $pack.dir "skills\$s"
    foreach ($t in $dirs.targets) {
      $dst = Join-Path $t $s
      $backup = ''
      if (-not (Test-Path -LiteralPath $dst)) { $result = 'new' }
      elseif (Test-SkillSame $src $dst) { $result = 'same' }
      else {
        $result = 'updated'
        $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
        $backup = Join-Path $dirs.backups "$s-$stamp"; $n = 1
        while (Test-Path -LiteralPath $backup) { $n++; $backup = Join-Path $dirs.backups "$s-$stamp-$n" }
        New-Item -ItemType Directory -Path $backup -Force | Out-Null
        foreach ($c in @(Get-ChildItem -LiteralPath $dst -Force)) { Copy-Item -LiteralPath $c.FullName -Destination $backup -Recurse -Force }
      }
      if ($result -ne 'same') { Copy-PackTree $src $dst }
      $rows += ,@{ skill = [string]$s; target = $dst; result = $result; backup = $backup }
    }
  }
  return $rows
}

# ---------- a pack's studio: the working folder its team needs (T-031) ----------
# A relative path inside the pack or the studio: no drive, no leading slash, no '..', nothing under .git. A pack (also
# one that came with a cloned project) must never write outside the studio or into git's hooks.
function Test-StudioPath($p) {
  if (-not ($p -is [string]) -or -not $p.Trim() -or $p -cne $p.Trim()) { return $false }
  if ($p -match '[:*?"<>|\x00-\x1f]' -or $p -match '^[\\/]') { return $false }
  foreach ($seg in ($p -split '[\\/]')) {
    # Windows drops a trailing dot or space ('.git.' is '.git'), and git~1 is .git's short name.
    if (-not $seg -or $seg -match '[. ]$' -or $seg -eq '.git' -or $seg -match '^git~\d') { return $false }
  }
  return $true
}

# What a pack puts in a studio: @{ folders; items = @(@{ to; from; kind = 'file'|'tool' }); errors; warnings }
# (errors and warnings are @{ field; what }), or $null when team.json has no "studio".
function Get-StudioPlan($json, [string]$packDir) {
  if (-not $json -or -not $json.PSObject.Properties['studio'] -or $null -eq $json.studio) { return $null }
  $st = $json.studio
  $plan = @{ folders = @(); items = @(); errors = @(); warnings = @() }
  if (-not ($st -is [System.Management.Automation.PSCustomObject])) {
    $plan.errors += ,@{ field = 'studio'; what = 'must be an object (folders, files, tools)' }
    return $plan
  }
  foreach ($p in $st.PSObject.Properties) {
    if (@('folders', 'files', 'tools') -cnotcontains $p.Name -and -not $p.Name.StartsWith('_')) { $plan.warnings += ,@{ field = "studio.$($p.Name)"; what = 'unknown key (ignored)' } }
  }
  $badPath = 'use a relative path: no drive, no .., nothing under .git'
  foreach ($key in @('folders', 'tools')) {
    if ($st.PSObject.Properties[$key] -and -not ($st.$key -is [array])) { $plan.errors += ,@{ field = "studio.$key"; what = 'use a list of relative paths' } }
  }
  if ($st.PSObject.Properties['folders'] -and ($st.folders -is [array])) {
    $i = -1
    foreach ($f in $st.folders) {
      $i++
      if (-not (Test-StudioPath $f)) { $plan.errors += ,@{ field = "studio.folders[$i]"; what = "'$f': $badPath" }; continue }
      $plan.folders += $f.Replace('\', '/')
    }
  }
  $wanted = @()
  if ($st.PSObject.Properties['files'] -and $null -ne $st.files) {
    if (-not ($st.files -is [System.Management.Automation.PSCustomObject])) { $plan.errors += ,@{ field = 'studio.files'; what = 'must be an object (destination -> file in the pack)' } }
    else { foreach ($p in $st.files.PSObject.Properties) { if (-not $p.Name.StartsWith('_')) { $wanted += ,@{ field = "studio.files.$($p.Name)"; to = $p.Name; from = $p.Value; kind = 'file' } } } }
  }
  if ($st.PSObject.Properties['tools'] -and ($st.tools -is [array])) {
    $i = -1
    foreach ($t in $st.tools) { $i++; $wanted += ,@{ field = "studio.tools[$i]"; to = $t; from = $t; kind = 'tool' } }
  }
  $seen = @{}
  foreach ($w in $wanted) {
    if (-not (Test-StudioPath $w.from)) { $plan.errors += ,@{ field = $w.field; what = "'$($w.from)': $badPath" }; continue }
    if (-not (Test-StudioPath $w.to)) { $plan.errors += ,@{ field = $w.field; what = "'$($w.to)': $badPath" }; continue }
    $to = ([string]$w.to).Replace('\', '/')
    # .env holds the person's keys: a pack may bring the example only.
    $leaf = @($to -split '/')[-1]
    if ($leaf -eq '.env' -or ($leaf -like '.env.*' -and $leaf -ne '.env.example')) { $plan.errors += ,@{ field = $w.field; what = "'$to': a pack never writes a .env file" }; continue }
    if ($seen.ContainsKey($to.ToLower())) { $plan.errors += ,@{ field = $w.field; what = "'$to' is listed twice" }; continue }
    $seen[$to.ToLower()] = $true
    if (-not (Test-Path -LiteralPath (Join-Path $packDir $w.from) -PathType Leaf)) { $plan.errors += ,@{ field = $w.field; what = "'$($w.from)' is missing in the pack" }; continue }
    $plan.items += ,@{ to = $to; from = (Join-Path $packDir $w.from); kind = $w.kind }
  }
  return $plan
}

# The same file? Line endings don't count: git may give the pack's checkout CRLF where the studio's copy has LF.
function Test-SameText([string]$a, [string]$b) {
  $bytes = [Text.Encoding]::GetEncoding(28591)   # one character per byte, so nothing is decoded away
  $x = $bytes.GetString([IO.File]::ReadAllBytes($a)).Replace("`r`n", "`n")
  $y = $bytes.GetString([IO.File]::ReadAllBytes($b)).Replace("`r`n", "`n")
  return [string]::Equals($x, $y, [StringComparison]::Ordinal)
}

function Get-StudioState([string]$source, [string]$target) {
  if (-not (Test-Path -LiteralPath $target)) { return 'not installed' }
  if ((Test-Path -LiteralPath $target -PathType Leaf) -and (Test-SameText $source $target)) { return 'installed' }
  return 'differs'
}

function Resolve-StudioFolder([string]$studio) {
  return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($studio.Trim())
}

# Make the studio's folders and copy its files and tools. A file that differs is overwritten only with $Force or when
# $Ask (called with its path) says yes; the old copy then goes to the backups folder. Everything is checked before the
# first write. Returns one row per folder made and per file: @{ to; result; backup }.
function Install-TeamStudio($pack, [string]$studio, [switch]$Force, [scriptblock]$Ask) {
  $plan = Get-StudioPlan $pack.json $pack.dir
  if (-not $plan) { throw "Team '$($pack.name)' has no studio files (team.json has no ""studio""); nothing was installed." }
  if ($plan.errors.Count) { throw "Pack '$($pack.name)': $($plan.errors[0].field): $($plan.errors[0].what); nothing was installed." }
  $root = Resolve-StudioFolder $studio
  $packRoot = (Get-Item -LiteralPath $pack.dir).FullName.TrimEnd('\')
  if (($root.TrimEnd('\') + '\').StartsWith($packRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "$root is inside the pack itself; give your project folder. Nothing was written to the studio." }
  # No file where a folder must be, and no folder where a file must be.
  $needFolders = @('') + @($plan.folders) + @(@($plan.folders) + @($plan.items | ForEach-Object { $_.to }) | ForEach-Object {
      $parts = @($_ -split '/')
      for ($n = 1; $n -lt $parts.Count; $n++) { ($parts[0..($n - 1)]) -join '/' } })
  foreach ($f in $needFolders) {
    $p = if ($f) { Join-Path $root $f } else { $root }
    if (Test-Path -LiteralPath $p -PathType Leaf) { throw "$p is a file, not a folder. Nothing was written to the studio." }
  }
  foreach ($it in $plan.items) {
    $p = Join-Path $root $it.to
    if (Test-Path -LiteralPath $p -PathType Container) { throw "$p is a folder, not a file. Nothing was written to the studio." }
  }
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
  $backupBase = Join-Path (Split-Path (Get-SkillDirs).backups -Parent) 'studio'
  $backupRoot = Join-Path $backupBase "$(Split-Path $root -Leaf)-$stamp"; $n = 1
  while (Test-Path -LiteralPath $backupRoot) { $n++; $backupRoot = Join-Path $backupBase "$(Split-Path $root -Leaf)-$stamp-$n" }

  $rows = @()
  New-Item -ItemType Directory -Path $root -Force | Out-Null
  foreach ($f in $plan.folders) {
    $p = Join-Path $root $f
    if (Test-Path -LiteralPath $p -PathType Container) { continue }
    New-Item -ItemType Directory -Path $p -Force | Out-Null
    $rows += ,@{ to = "$f/"; result = 'new'; backup = '' }
  }
  foreach ($it in $plan.items) {
    $dst = Join-Path $root $it.to
    $backup = ''
    $state = Get-StudioState $it.from $dst
    if ($state -eq 'installed') { $rows += ,@{ to = $it.to; result = 'up to date'; backup = '' }; continue }
    if ($state -eq 'differs') {
      if (-not ($Force -or ($Ask -and (& $Ask $it.to)))) { $rows += ,@{ to = $it.to; result = 'differs, kept'; backup = '' }; continue }
      $backup = Join-Path $backupRoot $it.to
      New-Item -ItemType Directory -Path (Split-Path $backup -Parent) -Force | Out-Null
      Copy-Item -LiteralPath $dst -Destination $backup -Force
    }
    New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $it.from -Destination $dst -Force
    $rows += ,@{ to = $it.to; result = $(if ($state -eq 'differs') { 'overwritten' } else { 'new' }); backup = $backup }
  }
  return $rows
}

# The "studio" part of 'relay team show': the tools, and with a folder whether each file there is the pack's.
function Format-StudioShow($pack, [string]$studio) {
  $plan = Get-StudioPlan $pack.json $pack.dir
  if (-not $plan) { if ($studio) { return @("studio: team '$($pack.name)' has no studio files.") }; return @() }
  $L = @("studio (install: relay team install $($pack.name) -Studio <folder>):")
  foreach ($e in $plan.errors) { $L += "  broken: $($e.field): $($e.what)" }
  $root = if ($studio) { Resolve-StudioFolder $studio } else { '' }
  if ($plan.folders.Count) { $L += "  folders: $($plan.folders -join ', ')" }
  foreach ($kind in @('file', 'tool')) {
    $items = @($plan.items | Where-Object { $_.kind -eq $kind })
    if (-not $items.Count) { continue }
    if (-not $root) {
      if ($kind -eq 'file') { $L += "  files  : $(($items | ForEach-Object { $_.to }) -join ', ')" }
      else { $L += '  tools  :'; foreach ($it in $items) { $L += "    $($it.to)" } }
      continue
    }
    $L += $(if ($kind -eq 'file') { "  files in $root :" } else { "  tools in $root :" })
    foreach ($it in $items) { $L += "    $($it.to) : $(Get-StudioState $it.from (Join-Path $root $it.to))" }
  }
  return $L
}

# ---------- show ----------
# The new fields (T-057) as 'relay team show' prints them: nothing at all for a pack without them.
function Format-TeamPackFields([string]$name, $j) {
  $L = @()
  if ($j.PSObject.Properties['accepts'] -and @($j.accepts).Count) {
    $L += 'accepts:'
    foreach ($a in $j.accepts) { $L += "  - $($a.kind)$(if ($a.PSObject.Properties['inputs'] -and @($a.inputs).Count) { ': ' + (@($a.inputs) -join '; ') })" }
  }
  $reqItems = @((Get-TeamRequirements $j).items)
  if ($reqItems.Count) {
    $L += "requires (this computer: relay team check $name):"
    foreach ($kind in @('tool', 'npm', 'pip', 'env', 'agent', 'os', 'requires')) {
      $names = @($reqItems | Where-Object { $_.kind -eq $kind } | ForEach-Object { "$($_.name)$(if (-not $_.required) { ' (optional)' })" })
      if ($names.Count) { $L += ("  {0,-6} {1}" -f $kind, ($names -join ', ')) }
    }
  }
  return $L
}

function Format-TeamShow([string]$name, [string]$folder, $defaultsTeams, [string]$studio = '') {
  $name = ([string]$name).Trim().ToLower()
  $e = @(Get-TeamCatalog $folder $defaultsTeams | Where-Object { $_.name -eq $name }) | Select-Object -First 1
  if (-not $e) { throw "No team '$name'. Teams: $((@(Get-TeamCatalog $folder $defaultsTeams) | ForEach-Object { $_.name }) -join ', '). Add a pack (relay team new $name) or a 'teams' entry in relay-defaults.json." }
  $pack = Find-TeamPack $name $folder
  $fromPack = ($e.source -in @('project', 'user', 'built-in'))
  $L = @("team $name", "  source  : $($e.source)$(if ($e.path) { "  ($($e.path))" })")
  if ($e.description) { $L += "  about   : $($e.description)" }
  # Version and metadata lines, only where the pack has them (T-057): a v1 pack shows as before.
  $pj = if ($fromPack -and $pack) { $pack.json } else { $null }
  if ($pj) {
    if ($pj.PSObject.Properties['protocol']) { $L += "  protocol: $($pj.protocol)  (pack $($pj.version))" }
    if ($pj.PSObject.Properties['engines']) { $L += "  relay   : $(if (Get-RelayVersion) { Get-RelayVersion } else { 'unknown' })  (this pack needs $($pj.engines.relay))" }
    foreach ($k in @('license', 'repository', 'homepage')) { if ($pj.PSObject.Properties[$k]) { $L += ("  {0,-8}: {1}" -f $k, $pj.$k) } }
    foreach ($k in @('authors', 'keywords')) { if ($pj.PSObject.Properties[$k] -and @($pj.$k).Count) { $L += ("  {0,-8}: {1}" -f $k, (@($pj.$k) -join ', ')) } }
  }
  $w = Get-ShadowWarning $e
  if ($w) { $L += "  warning : $w" }
  $hidden = @()
  if ($pack -and -not $fromPack) { $hidden += ,@{ source = $pack.source; dir = $pack.dir } }
  if ($pack) { $hidden += @($pack.shadowed) }
  foreach ($h in $hidden) { $L += "  hides   : $($h.source) pack $($h.dir)" }
  if ($e.error) { $L += "  broken  : $($e.error)"; return $L }
  $roles = ConvertTo-TeamRoles $name $e.roles 3>$null
  $L += 'roles:'
  foreach ($r in $roles) {
    $flags = @(); if ($r.once) { $flags += 'once' }; if ($r.judge) { $flags += 'judge' }
    if ($r.caps.Count) { $flags += 'caps ' + (($r.caps.Keys | Sort-Object | ForEach-Object { "$_=$($r.caps[$_])" }) -join ' ') }
    $L += ("  {0,-12} {1,-6} {2,-12} {3,-8} {4}" -f $r.role, $r.kind, $r.agent, $r.effort, ($flags -join ', ')).TrimEnd()
  }
  $j = if ($fromPack -and $pack) { $pack.json } else { $null }
  if ($j -and $j.PSObject.Properties['models'] -and $j.models) {
    $L += 'models (the profile team:' + $name + '; a project profile or a Relay: line wins):'
    foreach ($p in $j.models.PSObject.Properties) { if (-not $p.Name.StartsWith('_')) { $L += ("  {0,-12} {1}" -f $p.Name, ($(if ($p.Value -is [array]) { $p.Value -join '|' } else { [string]$p.Value }))) } }
  }
  if ($j -and $j.PSObject.Properties['skills'] -and @($j.skills).Count) {
    $dirs = Get-SkillDirs
    $L += 'skills (install: relay team install ' + $name + '):'
    foreach ($s in $j.skills) {
      $where = @(foreach ($t in $dirs.targets) {
        $dst = Join-Path $t $s
        $st = if (-not (Test-Path -LiteralPath (Join-Path $dst 'SKILL.md'))) { 'not installed' }
              elseif (Test-SkillSame (Join-Path $pack.dir "skills\$s") $dst) { 'installed' } else { 'differs' }
        "$st in $t"
      })
      $L += "  $s : $($where -join '; ')"
    }
  }
  if ($j) { $L += @(Format-StudioShow $pack $studio) }
  elseif ($studio) { $L += "studio: team '$name' is not a pack here, so it has no studio files." }
  if ($j) {
    foreach ($key in @('useWhen', 'inputs', 'outputs', 'humanGates', 'provides', 'needs')) {
      if (-not $j.PSObject.Properties[$key] -or -not @($j.$key).Count) { continue }
      $L += "${key}:"
      foreach ($x in $j.$key) { $L += "  - $x" }
    }
    $L += @(Format-TeamPackFields $name $j)
  }
  $docDir = if ($pack) { $pack.dir } else { '' }
  if ($docDir) {
    $L += $(if ($fromPack) { 'documents:' } else { "documents (of the $($pack.source) pack it hides):" })
    foreach ($doc in @('GUIDE.md', 'CHARTER.md')) { $p = Join-Path $docDir $doc; if (Test-Path -LiteralPath $p) { $L += "  $p" } }
  }
  return $L
}

# ---------- 'relay team check': what a team needs, on this computer (T-057, D-093) ----------
# Read-only: it looks, and installs nothing. Every outside call goes through Invoke-TeamProbe (tests replace it); the
# only things ever started are an executable found on PATH with one flag of the fixed list, 'npm ls' and
# 'python -m pip show <validated name>', each in an empty folder of its own (Get-ProbeWorkDir). Needs ai-relay.ps1's
# Invoke-Native.
#   find <name>           the program on absolute PATH outside the current folder ('' = none); applications only
#   version <path> <arg>  @{ code; text; timedOut }
#   npm                   the global npm packages as @{ name = version }, or $null without npm
#   pip <name>            @{ state = 'ok'|'missing'|'nopython'; version; note }
#   agent <name>          that agent's program ('' = none)
# Every program started gets the probe folder as its working folder (review R1): started in a project folder, a program
# can run that folder's files ('python -m pip' imports a pip.py there before the real pip; npm.cmd runs a node.cmd
# there; a program may load a DLL or read a config from there), so the check would run a project's code and could be
# told a wrong answer. Not 'python -I': it hides 'pip --user' installs.
$script:probeWorkDir = ''
# A new, empty folder, made on first use; Invoke-TeamCheck removes it when it is done.
function Get-ProbeWorkDir {
  $d = [string]$script:probeWorkDir
  if ($d -and [IO.Directory]::Exists($d)) { return $d }
  $script:probeWorkDir = ''
  try {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('ai-relay-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
    [void][IO.Directory]::CreateDirectory($d)
    $script:probeWorkDir = $d
    return $d
  } catch { }
  $sys = [Environment]::SystemDirectory   # no temp folder: a system folder, never a project's ('' off Windows)
  if (-not $sys) { $sys = '/' }
  return $sys
}
function Remove-ProbeWorkDir {
  $d = [string]$script:probeWorkDir
  $script:probeWorkDir = ''
  if (-not $d -or -not [IO.Directory]::Exists($d)) { return }
  try {
    # Ours holds nothing; were it a link by now, only the link goes (Directory.Delete never follows one).
    $link = [bool]([IO.File]::GetAttributes($d) -band [IO.FileAttributes]::ReparsePoint)
    [IO.Directory]::Delete($d, (-not $link))
  } catch { }
}

function Find-TeamProbeApplication([string]$name) {
  # PowerShell can resolve relative PATH entries against its location. Accept only hits from absolute entries.
  $dirs = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $windows = [IO.Path]::DirectorySeparatorChar -eq '\'
  foreach ($entry in ($env:PATH -split [IO.Path]::PathSeparator)) {
    $dir = $entry.Trim().Trim('"')
    try {
      if (-not [IO.Path]::IsPathRooted($dir)) { continue }
      # On Windows, IsPathRooted also accepts drive-relative and root-relative paths.
      if ($windows -and $dir -notmatch '^(?:[A-Za-z]:[\\/]|[\\/]{2})') { continue }
      [void]$dirs.Add([IO.Path]::GetFullPath($dir).TrimEnd('\', '/'))
    } catch { }
  }
  foreach ($dir in @((Get-Location -PSProvider FileSystem).ProviderPath, [Environment]::CurrentDirectory)) {
    if ($dir) { [void]$dirs.Remove([IO.Path]::GetFullPath($dir).TrimEnd('\', '/')) }
  }
  if (-not $dirs.Count) { return '' }
  foreach ($app in @(Get-Command -Name $name -CommandType Application -All -ErrorAction SilentlyContinue)) {
    $dir = [IO.Path]::GetDirectoryName($app.Source)
    if (-not [IO.Path]::IsPathRooted($dir)) { continue }
    if ($dirs.Contains([IO.Path]::GetFullPath($dir).TrimEnd('\', '/'))) { return [string]$app.Source }
  }
  return ''
}

function Invoke-TeamProbe([string]$kind, [string]$name = '', [string]$arg = '') {
  switch ($kind) {
    'find' { return (Find-TeamProbeApplication $name) }
    'version' {
      if (-not (Get-Command Invoke-Native -CommandType Function -ErrorAction SilentlyContinue)) { return @{ code = -1; text = ''; timedOut = $false } }
      try { $r = Invoke-Native $name @($arg) 20 -CloseStdin -WorkDir (Get-ProbeWorkDir) } catch { return @{ code = -1; text = ''; timedOut = [bool]($_.Exception.Message -match 'did not finish') } }
      return @{ code = $r.Code; text = "$($r.Out)`n$($r.Err)"; timedOut = $false }
    }
    'npm' {
      $npm = Invoke-TeamProbe 'find' 'npm'
      if (-not $npm -or -not (Get-Command Invoke-Native -CommandType Function -ErrorAction SilentlyContinue)) { return $null }
      try { $r = Invoke-Native $npm @('ls', '-g', '--depth=0', '--json') 30 -CloseStdin -WorkDir (Get-ProbeWorkDir); $j = $r.Out | ConvertFrom-Json } catch { return $null }
      $map = @{}
      if ($j -and $j.PSObject.Properties['dependencies'] -and $j.dependencies) {
        foreach ($p in $j.dependencies.PSObject.Properties) { $map[$p.Name] = [string]$p.Value.version }
      }
      return $map
    }
    'pip' {
      $py = Invoke-TeamProbe 'find' 'python'
      if (-not $py -or -not (Get-Command Invoke-Native -CommandType Function -ErrorAction SilentlyContinue)) { return @{ state = 'nopython'; version = ''; note = 'no python on PATH' } }
      try { $r = Invoke-Native $py @('-m', 'pip', 'show', $name) 20 -CloseStdin -WorkDir (Get-ProbeWorkDir) } catch { return @{ state = 'nopython'; version = ''; note = 'python did not answer' } }
      if ($py -match '\\WindowsApps\\' -and ($r.Code -eq 9009 -or "$($r.Out)$($r.Err)" -match 'Python was not found')) { return @{ state = 'nopython'; version = ''; note = 'python is the Windows Store stub, not a real install' } }
      $m = [regex]::Match([string]$r.Out, '(?m)^Version:\s*(\S+)')
      if ($r.Code -eq 0 -and $m.Success) { return @{ state = 'ok'; version = $m.Groups[1].Value; note = '' } }
      if ("$($r.Err)" -match '(?i)no module named pip') { return @{ state = 'nopython'; version = ''; note = 'this python has no pip' } }
      return @{ state = 'missing'; version = ''; note = '' }
    }
    'agent' {
      $exe = @{ claude = 'claude'; codex = 'codex'; antigravity = 'agy'; opencode = 'opencode' }[$name]
      if (-not $exe) { return '' }
      return (Invoke-TeamProbe 'find' $exe)
    }
  }
}

function Get-CurrentOs {
  if (Get-Variable -Name IsLinux -ValueOnly -ErrorAction SilentlyContinue) { return 'linux' }
  if (Get-Variable -Name IsMacOS -ValueOnly -ErrorAction SilentlyContinue) { return 'mac' }
  return 'windows'
}

function Get-VersionFromText([string]$text) {
  $m = [regex]::Match($text, '\d+(\.\d+)+')
  if ($m.Success) { return $m.Value }
  return ''
}

# "2.49.0" against "2.30", on the first three parts: -1, 0 or 1; $null when a part can't be read.
function Compare-VersionText([string]$a, [string]$b) {
  $pa = @($a -split '\.') + @('0', '0', '0'); $pb = @($b -split '\.') + @('0', '0', '0')
  for ($i = 0; $i -lt 3; $i++) {
    $x = [long]0; $y = [long]0
    if (-not [long]::TryParse($pa[$i], [ref]$x) -or -not [long]::TryParse($pb[$i], [ref]$y)) { return $null }
    if ($x -lt $y) { return -1 }
    if ($x -gt $y) { return 1 }
  }
  return 0
}

# The install command the relay would show (and one day run, T-063), composed from "<manager>:<id>" alone.
function Get-InstallLine([string]$manager, [string]$id) {
  switch ($manager) {
    'winget' { return "winget install --id $id -e" }
    'scoop'  { return "scoop install $id" }
    'choco'  { return "choco install $id -y" }
    'npm'    { return "npm install -g $id" }
    'pipx'   { return "pipx install $id" }
    'pip'    { return "python -m pip install --user $id" }
    'apt'    { return "sudo apt-get install -y $id" }
    'brew'   { return "brew install $id" }
  }
  return ''
}

function Get-ToolFix($item, [string]$os) {
  $spec = $null
  if ($item.install.ContainsKey($os)) { $spec = $item.install[$os] } elseif ($item.install.ContainsKey('any')) { $spec = $item.install['any'] }
  if ($spec) {
    $line = Get-InstallLine $spec.manager $spec.id
    $exe = @{ winget = 'winget'; scoop = 'scoop'; choco = 'choco'; npm = 'npm'; pipx = 'pipx'; pip = 'python'; apt = 'apt-get'; brew = 'brew' }[$spec.manager]
    if (-not (Invoke-TeamProbe 'find' $exe)) { $line += " (needs $($spec.manager))" }
    return $line
  }
  if ($item.manual) { return $item.manual }
  return 'no install hint in the pack'
}

# Is NAME set (to something) in this process, or in the project's .env? Only the name is looked for: a value is never
# kept, returned or printed.
function Test-EnvPresent([string]$name, [string]$where, [string]$folder) {
  if ($where -ne '.env' -and -not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable($name))) { return $true }
  if ($where -eq 'env' -or -not $folder) { return $false }
  $file = Join-Path $folder '.env'
  if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
  $re = '^\s*(?:export\s+)?' + [regex]::Escape($name) + '\s*=\s*(?!#|""|' + "''" + ')\S'
  try { foreach ($line in [IO.File]::ReadLines($file)) { if ([regex]::IsMatch($line, $re)) { return $true } } } catch { }
  return $false
}

# One pack on this computer: @{ team; packVersion; protocol; ok; error; items = @{ kind; name; required;
# status = ok|missing|too-old|unknown|invalid; have; min; fix; note } }. ok = $false when a required item fails or the
# relay can't use the pack at all.
function Invoke-TeamCheck($pack, [string]$folder) {
  $result = @{ team = $pack.name; packVersion = ''; protocol = 'rtp/1'; ok = $true; error = ''; items = @() }
  $hard = Get-PackHardError $pack
  if ($hard) { $result.error = $hard; $result.ok = $false }
  $j = $pack.json
  if (-not $j) { return $result }
  if ($j.PSObject.Properties['version']) { $result.packVersion = [string]$j.version }
  if ($j.PSObject.Properties['protocol']) { $result.protocol = [string]$j.protocol }
  $os = Get-CurrentOs
  $npm = $null; $npmAsked = $false
  try {
    foreach ($it in (Get-TeamRequirements $j).items) {
      $row = @{ kind = $it.kind; name = $it.name; required = [bool]$it.required; status = 'ok'; have = ''; min = [string]$it.min; fix = ''; note = '' }
      $have = ''
      if (-not $it.valid) { $row.status = 'invalid'; $row.note = $it.why; $row.fix = "fix the pack (relay team validate $($pack.name))" }
      else {
        switch ($it.kind) {
          'tool' {
            $path = [string](Invoke-TeamProbe 'find' $it.id)
            if (-not $path) { $row.status = 'missing' }
            else {
              $v = Invoke-TeamProbe 'version' $path $it.versionArg
              if ($path -match '\\WindowsApps\\' -and ($v.timedOut -or $v.code -ne 0)) { $row.status = 'missing'; $row.note = 'the Windows Store stub, not a real install' }
              else {
                $have = Get-VersionFromText ([string]$v.text)
                if (-not $have) { $row.status = 'unknown'; $row.note = $(if ($v.timedOut) { 'did not answer within 20 s' } else { 'version not readable' }) }
              }
            }
          }
          'npm' {
            if (-not $npmAsked) { $npm = Invoke-TeamProbe 'npm'; $npmAsked = $true }
            if ($null -eq $npm) { $row.status = 'missing'; $row.note = 'npm not found, or it did not answer' }
            elseif ($npm.ContainsKey($it.id)) { $have = [string]$npm[$it.id] }
            else { $row.status = 'missing' }
          }
          'pip' {
            $p = Invoke-TeamProbe 'pip' $it.id
            if ($p.state -eq 'ok') { $have = [string]$p.version }
            else { $row.status = 'missing'; $row.note = [string]$p.note }
          }
          'env' {
            if (-not (Test-EnvPresent $it.name $it.where $folder)) {
              $row.status = 'missing'
              $file = if ($folder) { Join-Path $folder '.env' } else { 'the project''s .env' }
              $row.fix = switch ($it.where) { 'env' { "set $($it.name) in the environment" } '.env' { "add $($it.name)= to $file" } default { "set $($it.name) in the environment or in $file" } }
            }
            $row.note = [string]$it.note
          }
          'agent' { if (-not (Invoke-TeamProbe 'agent' $it.name)) { $row.status = 'missing'; $row.fix = "install $($it.name) and sign in (relay guide)" } }
          'os' { $row.have = $os; if ($it.list -notcontains $os) { $row.status = 'missing'; $row.fix = "this team runs on $($it.name) only" } }
        }
        if ($have) {
          $row.have = $have
          if ($row.min) {
            $cmp = Compare-VersionText $have $row.min
            if ($null -eq $cmp) { $row.status = 'unknown'; $row.note = 'version not readable' }
            elseif ($cmp -lt 0) { $row.status = 'too-old' }
          }
        }
        if ($it.kind -in @('tool', 'npm', 'pip') -and $row.status -in @('missing', 'too-old')) { $row.fix = Get-ToolFix $it $os }
      }
      if ($row.required -and $row.status -in @('missing', 'too-old', 'invalid')) { $result.ok = $false }
      $result.items += ,$row
    }
  } finally { Remove-ProbeWorkDir }   # review R1: the probes' empty folder goes with the check
  return $result
}

# By the same lookup a run uses: a relay-defaults.json role list and the built-in coding team declare nothing.
function Get-TeamCheckResult([string]$name, [string]$folder, $defaultsTeams) {
  $name = ([string]$name).Trim().ToLower()
  $nothing = @{ team = $name; packVersion = ''; protocol = 'rtp/1'; ok = $true; error = ''; items = @() }
  $pack = Find-TeamPack $name $folder
  if ($defaultsTeams -and $defaultsTeams.PSObject.Properties[$name] -and $null -ne (Get-DefaultsTeamEntry $defaultsTeams.$name).roles) {
    if ($pack) {
      $nothing.shadowWarning = Get-ShadowWarning @{ name = $name; source = 'relay-defaults'; shadows = @($pack.source) + @($pack.shadowed | ForEach-Object { $_.source }) }
    }
    return $nothing
  }
  if ($pack) { return (Invoke-TeamCheck $pack $folder) }
  if ($name -eq 'coding') { return $nothing }
  $nothing.ok = $false; $nothing.error = "no team '$name' (relay team list)"
  return $nothing
}

# The run team, then every Team: of this project's task files that are not done, each once.
function Get-ProjectTeamNames([string]$folder, [string]$runTeam) {
  $names = @()
  $run = ([string]$runTeam).Trim().ToLower()
  if ($run) { $names += $run }
  $dir = if ($folder) { Join-Path $folder '.ai\tasks' } else { '' }
  if ($dir -and (Test-Path -LiteralPath $dir -PathType Container)) {
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter 'T-*.md' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
      $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
      $title = @($text -split "`r?`n" | Where-Object { $_ -match '^\s*#' }) | Select-Object -First 1
      if ($title -match '(?i)status\s*:\s*done\b') { continue }
      $team = (Read-TaskHeader $text).team
      if ($team -and $names -notcontains $team) { $names += $team }
    }
  }
  return $names
}

# The required items that stop this team here, as short words: for the pre-flight, explain, the queue and notices.
function Get-TeamCheckMissing($r) {
  return @($r.items | Where-Object { $_.required -and $_.status -in @('missing', 'too-old', 'invalid') } | ForEach-Object {
      if ($_.status -eq 'too-old') { "$($_.name) (too old)" } elseif ($_.status -eq 'invalid') { "$($_.name) (broken requirement)" } else { $_.name } })
}

function Format-TeamCheck($r) {
  if ($r.shadowWarning) { return "$($r.shadowWarning.TrimEnd('.')): its requires are not checked." }
  $L = @()
  if ($r.error) { $L += "team $($r.team): $($r.error)" }
  if (-not @($r.items).Count) { $L += "$($r.team): $(if ($r.error) { 'not usable by this relay' } else { 'nothing declared' })"; return $L }
  $L += "team $($r.team) (pack $($r.packVersion), $($r.protocol))"
  $label = @{ ok = 'ok'; missing = 'MISSING'; 'too-old' = 'TOO OLD'; unknown = 'unknown'; invalid = 'INVALID' }
  $nw = 4
  foreach ($i in $r.items) { $nw = [math]::Max($nw, "$($i.name)$(if (-not $i.required) { ' (optional)' })".Length) }
  foreach ($i in $r.items) {
    $have = $i.have
    if ($i.min) { $have = "$(if ($have) { $have } else { '-' }) (min $($i.min))" }
    $say = @($i.fix, $(if ($i.note) { "[$($i.note)]" })) | Where-Object { $_ }
    $L += ("  {0,-8} {1,-5} {2,-$nw}  {3,-18} {4}" -f $label[$i.status], $i.kind, "$($i.name)$(if (-not $i.required) { ' (optional)' })", $have, ($say -join '  ')).TrimEnd()
  }
  $n = @(Get-TeamCheckMissing $r).Count
  $L += $(if ($r.error) { "$($r.team): not usable by this relay" } elseif ($n) { "$($r.team): $n required item(s) missing" } else { "$($r.team): ready" })
  return $L
}

# For programs: one object, or an array of them for several teams. ASCII only, like the team list.
function ConvertTo-TeamCheckJson($results) {
  $objs = @(foreach ($r in $results) {
      $o = [ordered]@{ team = $r.team; packVersion = $r.packVersion; protocol = $r.protocol; ok = [bool]$r.ok
        items = @(foreach ($i in $r.items) { [ordered]@{ kind = $i.kind; name = $i.name; required = [bool]$i.required; status = $i.status; have = $i.have; min = $i.min; fix = $i.fix; note = $i.note } }) }
      if ($r.error) { $o.error = $r.error }
      if ($r.shadowWarning) { $o.hiddenBy = 'relay-defaults.json' }
      $o
    })
  $json = if ($objs.Count -eq 1) { ConvertTo-Json -InputObject $objs[0] -Depth 6 -Compress } else { ConvertTo-Json -InputObject @($objs) -Depth 6 -Compress }
  return [regex]::Replace($json, '[^\x00-\x7F]', [Text.RegularExpressions.MatchEvaluator] { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

# ---------- 'relay team <list|show|validate|check|new|install>' ----------
# Asks before a studio file is overwritten; $null when nobody can answer (input redirected: an agent or a script).
function Get-StudioAsk {
  if ([Console]::IsInputRedirected) { return $null }
  return {
    param($file)
    try { return ((Read-Host "  $file differs from the pack's. Overwrite yours? (y/N)") -match '^\s*(y|yes)\s*$') }
    catch { return $false }   # powershell -NonInteractive
  }
}

# Returns the exit code. Everything it prints goes to the host (list -Json: the array alone, on stdout).
function Invoke-TeamCommand {
  param([string]$Cmd, [string]$Arg, [string]$From, [switch]$Json, [switch]$Project, [string]$Folder, $DefaultsTeams,
        [string]$Studio = '', [switch]$Force, [string]$RunTeam = 'coding')
  $usage = 'Use: relay team list | show <name> [-Studio <folder>] | validate [<name>|<folder>] | check [<name>] [-Json] | new <name> [-From <pack>] [-Project] | install <name> [-Studio <folder> [-Force]]'
  try {
    $verb = ([string]$Cmd).Trim().ToLower()
    if ($Studio -and $verb -notin @('show', 'install')) { throw "-Studio works with 'show' and 'install' only. $usage" }
    if ($Force -and -not ($Studio -and $verb -eq 'install')) { throw "-Force works with 'install <name> -Studio <folder>' only. $usage" }
    switch ($verb) {
      'list' {
        $cat = @(Get-TeamCatalog $Folder $DefaultsTeams)
        if ($Json) { [Console]::Out.WriteLine((ConvertTo-TeamListJson $cat)); return 0 }
        foreach ($l in (Format-TeamList $cat)) { Write-Host $l -ForegroundColor $(if ($l -like 'warning:*') { 'Yellow' } else { 'Gray' }) }
        return 0
      }
      'show' {
        if (-not $Arg) { throw $usage }
        foreach ($l in (Format-TeamShow $Arg $Folder $DefaultsTeams $Studio)) { Write-Host $l }
        return 0
      }
      'validate' {
        $targets = @()
        if ($Arg) {
          $asPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Arg)
          if ($Arg -match '[\\/]' -or $Arg -eq '.') {
            if ((Test-Path -LiteralPath $asPath -PathType Leaf) -and (Split-Path $asPath -Leaf) -eq 'team.json') { $asPath = Split-Path $asPath -Parent }
            if (-not (Test-Path -LiteralPath $asPath -PathType Container)) { throw "No such folder: $Arg" }
            $targets += ,@{ name = (Split-Path $asPath -Leaf); dir = $asPath; source = 'path' }
          } else {
            $p = Find-TeamPack $Arg $Folder
            if (-not $p) {
              if ($DefaultsTeams -and $DefaultsTeams.PSObject.Properties[$Arg]) {
                [void](ConvertTo-TeamRoles $Arg.ToLower() @($DefaultsTeams.$Arg))
                Write-Host "$Arg (relay-defaults.json): the roles are fine. It is not a pack, so there is nothing else to check." -ForegroundColor Green
                return 0
              }
              throw "No pack '$Arg'. See: relay team list"
            }
            $targets += ,@{ name = $p.name; dir = $p.dir; source = $p.source }
          }
        } else {
          foreach ($p in @((Get-TeamPacks $Folder).Values)) { $targets += ,@{ name = $p.name; dir = $p.dir; source = $p.source } }
          if (-not $targets.Count) { throw 'No team packs found.' }
        }
        $bad = 0
        foreach ($t in $targets) {
          $r = Test-TeamPack $t.dir
          foreach ($m in $r.errors) { Write-Host "ERROR $m" -ForegroundColor Red }
          foreach ($m in $r.warnings) { Write-Host "warn  $m" -ForegroundColor Yellow }
          if ($r.errors.Count) { $bad++; Write-Host "$($t.name): $($r.errors.Count) error(s)  ($($t.dir))" -ForegroundColor Red }
          else { Write-Host "$($t.name): ok  ($($t.source): $($t.dir))" -ForegroundColor Green }
          if ($t.source -ne 'path' -and $DefaultsTeams -and $DefaultsTeams.PSObject.Properties[$t.name]) {
            Write-Host "warn  team '$($t.name)' comes from relay-defaults.json; a relay uses that, not this $($t.source) pack." -ForegroundColor Yellow
          }
        }
        return $(if ($bad) { 1 } else { 0 })
      }
      'check' {
        $names = if ($Arg) { @(([string]$Arg).Trim().ToLower()) } else { @(Get-ProjectTeamNames $Folder $RunTeam) }
        $results = @(foreach ($n in $names) { Get-TeamCheckResult $n $Folder $DefaultsTeams })
        if ($Json) { [Console]::Out.WriteLine((ConvertTo-TeamCheckJson $results)) }
        else {
          foreach ($r in $results) {
            foreach ($l in (Format-TeamCheck $r)) {
              $color = if ($l -match '^\s+(MISSING|TOO OLD|INVALID)\s' -or $l -match 'missing$|not usable') { 'Yellow' } else { 'Gray' }
              Write-Host $l -ForegroundColor $color
            }
          }
        }
        return $(if (@($results | Where-Object { -not $_.ok }).Count) { 1 } else { 0 })
      }
      'new' {
        if (-not $Arg) { throw $usage }
        $root = if ($Project) { Join-Path $Folder '.ai\teams' } else { @(foreach ($d in (Get-TeamDirs '')) { if ($d.source -eq 'user') { $d.dir } })[0] }
        $made = New-TeamPack $Arg $From $root $Folder
        Write-Host "Created $made"
        Write-Host "Now fill the TODOs (team.json, CHARTER.md, GUIDE.md), then: relay team validate $Arg"
        if ($DefaultsTeams -and $DefaultsTeams.PSObject.Properties[$Arg]) { Write-Host "warning: relay-defaults.json also has a team '$Arg', which wins over this pack." -ForegroundColor Yellow }
        return 0
      }
      'install' {
        if (-not $Arg) { throw $usage }
        $p = Find-TeamPack $Arg $Folder
        if (-not $p) { throw "No pack '$Arg'. See: relay team list" }
        if ($Studio -and -not (Get-PackHardError $p)) {   # a studio that can't be installed: say so before anything is
          $plan = Get-StudioPlan $p.json $p.dir
          if (-not $plan) { throw "Team '$($p.name)' has no studio files (team.json has no ""studio""); nothing was installed." }
          if ($plan.errors.Count) { throw "Pack '$($p.name)': $($plan.errors[0].field): $($plan.errors[0].what); nothing was installed." }
        }
        $rows = @(Install-TeamSkills $p)
        if (-not $rows.Count) { Write-Host "Team '$($p.name)' has no skills to install." }
        else {
          Write-Host "Skills of team '$($p.name)' ($($p.source) pack $($p.dir)):"
          foreach ($r in $rows) { Write-Host ("  {0,-8} {1,-24} {2}{3}" -f $r.result, $r.skill, $r.target, $(if ($r.backup) { "  (old copy: $($r.backup))" })) }
        }
        if (-not $Studio) { return 0 }
        $ask = if ($Force) { $null } else { Get-StudioAsk }
        $files = @(Install-TeamStudio $p $Studio -Force:$Force -Ask $ask)
        Write-Host "Studio $(Resolve-StudioFolder $Studio):"
        foreach ($r in $files) { Write-Host ("  {0,-13} {1}{2}" -f $r.result, $r.to, $(if ($r.backup) { "  (old copy: $($r.backup))" })) }
        $kept = @($files | Where-Object { $_.result -eq 'differs, kept' }).Count
        if ($kept) { Write-Host "$kept file(s) differ from the pack's and were kept. -Force overwrites every one of them, your own notes too (old copies are saved)." -ForegroundColor Yellow }
        return 0
      }
      default { Write-Host $usage; return 1 }
    }
  } catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    return 1
  }
}
