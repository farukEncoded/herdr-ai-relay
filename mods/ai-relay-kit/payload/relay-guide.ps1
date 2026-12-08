# relay-guide.ps1 - 'relay guide' (T-010, D-063): what a new user needs, as seven steps of data, and a walk through
# them. Dot-sourced by ai-relay.ps1 for -Guide only; also by tests/. Functions only: loading this file does nothing.
#
# A step is [ordered]@{ id; title; state = ok|todo|info|skip; detail; action = $null | @{ label; command; kind; ... } }.
# 'relay guide -Json' prints the list as it is; the panel's wizard reads it (docs/guide.md): keep the names stable.
# Building the steps only reads. The walk changes a setting only through relay config (diff, then y), and creates the
# sample project or starts it only after a yes.
# Needs relay-select.ps1, relay-teams.ps1, relay-config.ps1; the walk's changes also relay-config-write.ps1.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).

$script:guideStepIds = @('what', 'agents', 'plans', 'project', 'team', 'quality', 'sample')
$script:guideTitles = @{
  what = 'What the relay is'; agents = 'Agents and tools'; plans = 'Your plans'; project = 'This project'
  team = 'Which team'; quality = 'Quality'; sample = 'A first run'
}
# No double quotes: it travels as one -Goal argument.
$script:guideSampleGoal = 'Make the one-page to-do list that GOAL.md describes, and check it against its acceptance criteria.'
$script:guideSampleMark = '<!-- relay-sample -->'

# $homeDir = the protocol folder, $folder = the project asked about ('' = none). userHome, localAppData and path are
# this PC's unless a test says otherwise.
function New-GuideContext([string]$homeDir, [string]$folder, [string]$userHome = '', [string]$localAppData = '', $path = $null) {
  if (-not $userHome) { $userHome = $env:USERPROFILE }
  if (-not $localAppData) { $localAppData = $env:LOCALAPPDATA }
  if ($null -eq $path) { $path = $env:PATH }
  return @{ home = $homeDir; folder = $folder; userHome = $userHome; localAppData = $localAppData; path = [string]$path
            cfg = (New-ConfigContext $homeDir $folder) }
}

function New-GuideStep([string]$id, [string]$state, $detail, $action = $null) {
  return [ordered]@{ id = $id; title = $script:guideTitles[$id]; state = $state; detail = (@($detail) -join "`n"); action = $action }
}

function New-GuideAction([string]$kind, [string]$label, [string]$command, $more = $null) {
  $a = [ordered]@{ label = $label; command = $command; kind = $kind }
  if ($more) { foreach ($k in $more.Keys) { $a[$k] = $more[$k] } }
  return $a
}

# ---------- agents and tools ----------
# Where a program is, looked up as the engine does: PATH, then the folders its installer uses. '' = not found.
function Find-GuideExe($g, [string]$name, [string[]]$dirs = @()) {
  foreach ($d in @(@($g.path -split ';') + @($dirs))) {
    $d = [Environment]::ExpandEnvironmentVariables(([string]$d).Trim().Trim('"'))
    if (-not $d) { continue }
    foreach ($ext in @('.exe', '.cmd', '.bat', '.ps1')) {
      try {
        $p = [IO.Path]::Combine($d, "$name$ext")
        if ([IO.File]::Exists($p)) { return $p }
      } catch { }   # a PATH entry with characters a path can't hold
    }
  }
  return ''
}

function Get-GuideTools($g) {
  $t = @(
    @{ name = 'herdr-app'; label = 'Herdr app';        agent = '';            url = 'https://herdr.dev/download/';                dirs = @("$($g.localAppData)\Programs\herdr-app") }
    @{ name = 'hc';        label = 'herdr-core (hc)';  agent = '';            url = 'https://herdr.dev/download/';                dirs = @("$($g.localAppData)\Programs\herdr-core") }
    @{ name = 'git';       label = 'Git';              agent = '';            url = 'https://git-scm.com/install/';               dirs = @() }
    @{ name = 'claude';    label = 'Claude Code';      agent = 'claude';      url = 'https://code.claude.com/docs/en/setup';      dirs = @("$($g.userHome)\.local\bin") }
    @{ name = 'codex';     label = 'Codex CLI';        agent = 'codex';       url = 'https://github.com/openai/codex';            dirs = @() }
    @{ name = 'agy';       label = 'Antigravity CLI';  agent = 'antigravity'; url = 'https://antigravity.google/download';        dirs = @("$($g.userHome)\.gemini\bin") }
    @{ name = 'opencode';  label = 'OpenCode';         agent = 'opencode';    url = 'https://opencode.ai/';                       dirs = @() }
  )
  foreach ($x in $t) { $x.path = Find-GuideExe $g $x.name $x.dirs }
  return $t
}

# The default team's name, and its roles as a relay loads them: @{ name; roles; error }.
function Get-GuideDefaultTeam($g, $defaults) {
  $name = 'coding'
  $n = Find-ConfigNode $defaults @('team')
  if ($n.found -and ([string]$n.value).Trim()) { $name = ([string]$n.value).Trim().ToLower() }
  $r = @{ name = $name; roles = @(); error = '' }
  try {
    $team = Get-ConfigTeam $g.cfg $defaults $name
    if ($team.usesPack -and $team.pack.error) { throw $team.pack.error }
    if ($team.usesPack) { $bad = Get-PackHardError $team.pack; if ($bad) { throw $bad } }
    $t = Get-ConfigTeamRoles $defaults $team (Get-ConfigPath $g.cfg 'defaults')
    if ($null -eq $t.list) { throw "there is no team '$name'" }
    $r.roles = ConvertTo-TeamRoles $name $t.list 3>$null   # no @(): it hands the list over whole
  } catch { $r.error = $_.Exception.Message }
  return $r
}

function Get-GuidePlanVendors($g) {
  $f = Read-ConfigFile (Get-ConfigPath $g.cfg 'plans')
  if (-not $f.json) { return @() }
  return @(Get-ObjPairs $f.json | Where-Object { $_.k -in @('claude', 'codex', 'antigravity') -and $null -ne $_.v } | ForEach-Object { $_.k.ToLower() })
}

function Get-GuideStepAgents($g) {
  $tools = Get-GuideTools $g
  $found = @($tools | Where-Object { $_.path })
  $have = @($found | Where-Object { $_.agent } | ForEach-Object { $_.agent })
  $defaults = $null
  try { $defaults = Get-ConfigDefaults $g.cfg } catch { }   # the team and quality steps report a broken file
  $team = Get-GuideDefaultTeam $g $defaults
  $planned = @(Get-GuidePlanVendors $g)

  $detail = @()
  if ($found.Count) { $detail += "Found: $(@($found | ForEach-Object { $_.label }) -join ', ')." }
  $todo = @()
  $optional = @()
  foreach ($t in $tools) {
    if ($t.path) { continue }
    $why = ''
    if (-not $t.agent) { $why = 'the relay needs it' }
    else {
      $roles = @($team.roles | Where-Object { $_.agent -eq $t.agent } | ForEach-Object { $_.role })
      if ($roles.Count) { $why = "the default team ($($team.name)) gives $($roles -join ', ') to $($t.agent)" }
      elseif ($t.agent -in $planned) { $why = 'subscriptions.json lists a plan for it' }
    }
    if ($why) { $todo += ,$t; $detail += "Missing: $($t.label) - $why. Install it from $($t.url), sign in, and open a new terminal." }
    else { $optional += $t.label }
  }
  if (-not @($have | Where-Object { $_ -in @('claude', 'codex', 'antigravity') }).Count) {
    $detail += 'No agent yet: a relay needs at least one of Claude Code, Codex CLI or Antigravity CLI.'
    if (-not @($todo | Where-Object { $_.agent }).Count) { $todo += ,@($tools | Where-Object { $_.name -eq 'claude' })[0] }
  }
  if ($optional.Count) { $detail += "Not installed (you don't need them): $($optional -join ', ')." }
  if (-not $todo.Count) { return (New-GuideStep 'agents' 'ok' $detail) }
  if (@($todo | Where-Object { $_.agent }).Count -and $have.Count) { $detail += 'Or give those roles to an agent you have: relay config keys teams.' }
  $first = $todo[0]
  return (New-GuideStep 'agents' 'todo' $detail (New-GuideAction 'link' "Install $($first.label)" "start $($first.url)" @{ url = $first.url }))
}

# ---------- plans ----------
function New-GuidePlanAction($g, [string]$vendor) {
  return (New-GuideAction 'config' "Set your $vendor plan" "relay config set plans.$vendor.plan <name>" @{ key = "plans.$vendor.plan" })
}

# The vendor to ask about: an installed one without a plan listed, else claude.
function Get-GuidePlanVendor($g, [string[]]$listed) {
  foreach ($t in (Get-GuideTools $g)) {
    if ($t.agent -in @('claude', 'codex', 'antigravity') -and $t.path -and $t.agent -notin $listed) { return $t.agent }
  }
  return 'claude'
}

function Get-GuideStepPlans($g) {
  $path = Get-ConfigPath $g.cfg 'plans'
  $example = Join-Path $g.home 'subscriptions.example.json'
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
    return (New-GuideStep 'plans' 'todo' @(
        "subscriptions.json is not there, so the relay can't tell which models your plans include."
        "Set each plan you have (below), or copy $example to $path and edit it."
      ) (New-GuidePlanAction $g (Get-GuidePlanVendor $g @())))
  }
  $r = Test-ConfigFileOf $g.cfg 'plans'
  if (@($r.errors).Count) {
    return (New-GuideStep 'plans' 'todo' (@("subscriptions.json has errors ($path):") + @($r.errors | Select-Object -First 5)) (
        New-GuideAction 'check' 'Check subscriptions.json' 'relay config validate plans' @{ args = @('config', 'validate', 'plans') }))
  }
  $f = Read-ConfigFile $path
  $listed = @(Get-GuidePlanVendors $g)
  if (-not $listed.Count) {
    return (New-GuideStep 'plans' 'todo' "subscriptions.json names no plan yet (claude, codex or antigravity)." (New-GuidePlanAction $g (Get-GuidePlanVendor $g @())))
  }
  $detail = @()
  foreach ($v in $listed) {
    $p = (Find-ConfigNode $f.json @($v)).value
    $name = (Find-ConfigNode $p @('plan')).value
    $when = (Find-ConfigNode $p @('confirmed')).value
    $detail += "$($v): $(if ($name) { $name } else { '(plan not named)' })$(if ($when) { ", checked $when" })"
  }
  $other = @(Get-GuideTools $g | Where-Object { $_.agent -in @('claude', 'codex', 'antigravity') -and $_.path -and $_.agent -notin $listed } | ForEach-Object { $_.agent })
  if ($other.Count) { $detail += "No plan listed for $($other -join ', '): the relay then allows all its models." }
  if (@($r.warnings).Count) { $detail += "$(@($r.warnings).Count) warning(s): relay config validate plans" }
  return (New-GuideStep 'plans' 'ok' $detail)
}

# ---------- project ----------
# '' = a folder a project can live in, else why not (the protocol never runs git init in these).
function Test-GuideProjectFolder($g) {
  $folder = [string]$g.folder
  if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) { return 'no folder' }
  $full = [IO.Path]::GetFullPath($folder).TrimEnd('\')
  if ($full.Length -le 2) { return 'this is the root of a drive' }
  $mine = ([string]$g.userHome).TrimEnd('\')
  if ($full -ieq $mine) { return 'this is your home folder' }
  foreach ($d in @('Desktop', 'Documents', 'Downloads', 'OneDrive', 'Dropbox', 'OneDrive\Desktop', 'OneDrive\Documents', 'Projects')) {
    if ($full -ieq "$mine\$d") { return "this is your $d folder, not one project" }
  }
  return ''
}

# Is the folder, or one above it, a git repository?
function Test-GuideGit([string]$folder) {
  $d = [IO.Path]::GetFullPath($folder)
  while ($d) {
    if (Test-Path -LiteralPath (Join-Path $d '.git')) { return $true }
    $up = [IO.Path]::GetDirectoryName($d)
    if ($up -eq $d) { break }
    $d = $up
  }
  return $false
}

function Get-GuideStepProject($g) {
  $why = Test-GuideProjectFolder $g
  if ($why) {
    return (New-GuideStep 'project' 'skip' "No project here ($why). Run it for your project: relay guide -Folder <folder>")
  }
  $folder = [IO.Path]::GetFullPath($g.folder)
  $git = Test-GuideGit $folder
  $missing = @()
  if (-not $git) { $missing += 'a git repository' }
  if (-not (Test-Path -LiteralPath (Join-Path $folder '.ai') -PathType Container)) { $missing += '.ai\ (the shared memory)' }
  if (-not (Test-Path -LiteralPath (Join-Path $folder 'AGENTS.md') -PathType Leaf)) { $missing += 'AGENTS.md' }
  if (-not $missing.Count) { return (New-GuideStep 'project' 'ok' "$folder has git, .ai\ and AGENTS.md.") }
  $detail = @(
    "$folder is missing: $($missing -join ', ')."
    'The first relay here sets them up: its first agent follows the shared protocol (git init, .gitignore, AGENTS.md, .ai\) before it works. Nothing to do unless you want it done now.'
  )
  if (-not $git) {
    $action = New-GuideAction 'copy' 'Make it a git repository' "git -C `"$folder`" init"
  } else {
    $cmd = 'claude "set up the AI protocol"'
    $tools = Get-GuideTools $g
    foreach ($t in @('claude', 'codex', 'agy')) {
      if (@($tools | Where-Object { $_.name -eq $t -and $_.path }).Count) {
        $cmd = $(if ($t -eq 'agy') { 'agy -i "set up the AI protocol"' } else { "$t `"set up the AI protocol`"" })
        break
      }
    }
    $action = New-GuideAction 'copy' 'Set up the shared memory (in a terminal in this folder)' $cmd
  }
  return (New-GuideStep 'project' 'todo' $detail $action)
}

# ---------- team ----------
# What the project's files look like: @{ code; video; marketing } counts. A bounded look: 3 folders deep, 3000 files.
function Get-GuideSignals([string]$folder) {
  $c = @{ code = 0; video = 0; marketing = 0 }
  $skip = @('.git', '.ai', 'node_modules', '.venv', 'venv', '__pycache__', 'dist', 'build', 'target', '.next', 'usage', 'backups')
  $video = @('.mp4', '.mov', '.mkv', '.avi', '.webm', '.wav', '.mp3', '.m4a')
  $code = @('.js', '.jsx', '.ts', '.tsx', '.py', '.cs', '.go', '.rs', '.java', '.kt', '.swift', '.php', '.rb', '.c', '.cpp', '.h', '.ps1', '.html', '.css', '.vue', '.svelte', '.dart', '.sql')
  $manifest = @('package.json', 'pyproject.toml', 'requirements.txt', 'go.mod', 'cargo.toml', 'pom.xml', 'composer.json', 'gemfile', 'pubspec.yaml')
  $queue = New-Object System.Collections.Queue
  $queue.Enqueue(@{ dir = [IO.Path]::GetFullPath($folder); depth = 0; marketing = $false })
  $seen = 0; $folders = 0
  while ($queue.Count -and $seen -lt 3000 -and $folders -lt 600) {
    $at = $queue.Dequeue()
    $folders++
    foreach ($item in @(Get-ChildItem -LiteralPath $at.dir -ErrorAction SilentlyContinue)) {
      $name = $item.Name.ToLower()
      if ($item.PSIsContainer) {
        if ($at.depth -ge 3 -or $name -in $skip -or $name.StartsWith('.')) { continue }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint -and $item.LinkType) { continue }
        $queue.Enqueue(@{ dir = $item.FullName; depth = $at.depth + 1; marketing = ($at.marketing -or $name -match '^(marketing|campaigns?|ads|ad-creatives|creatives|social)$') })
        continue
      }
      $seen++
      if ($seen -gt 3000) { break }
      $ext = $item.Extension.ToLower()
      # Source code is code wherever it lies (an app's src\campaigns\ is not a marketing project).
      if ($video -contains $ext) { $c.video++ }
      elseif ($manifest -contains $name -or $ext -in @('.csproj', '.sln')) { $c.code += 5 }
      elseif ($code -contains $ext) { $c.code++ }
      elseif ($at.marketing -or $name -match 'campaign|ad[-_ ]copy|creative[-_ ]brief|content[-_ ]calendar') { $c.marketing++ }
    }
  }
  return $c
}

# The team whose useWhen fits what the files look like: @{ kind ('' = nothing to go by); team ('' = none here); why }.
function Get-GuideTeamSuggestion([string]$folder, $catalog, [string]$default) {
  $s = Get-GuideSignals $folder
  # A few media files say more than a few scripts beside them.
  $weight = @(@{ kind = 'video'; n = 3 * $s.video }, @{ kind = 'marketing'; n = 2 * $s.marketing }, @{ kind = 'code'; n = $s.code })
  $top = $weight[0]
  foreach ($w in $weight) { if ($w.n -gt $top.n) { $top = $w } }
  if (-not $top.n) { return @{ kind = ''; team = ''; why = '' } }
  $words = @{
    code      = @('code', 'app', 'website', 'api', 'bug fix')
    video     = @('video', 'footage', 'reel', 'voice recording')
    marketing = @('marketing', 'campaign', 'ad creatives', 'social posts', 'banners')
  }
  $why = @{ code = 'source code files'; video = "$($s.video) video or audio file(s)"; marketing = "$($s.marketing) campaign or marketing file(s)" }[$top.kind]
  $best = ''; $score = 0
  foreach ($t in @($catalog)) {
    $text = (@($t.description) + @($t.useWhen) -join ' ').ToLower()
    $n = @($words[$top.kind] | Where-Object { $text -match "\b$([regex]::Escape($_))s?\b" }).Count
    # The built-in coding team has no useWhen when it comes from relay-defaults.json or the code.
    if (-not $n -and $top.kind -eq 'code' -and $t.name -eq 'coding') { $n = 1 }
    if ($t.name -eq 'coding' -and $top.kind -eq 'code') { $n += 100 }
    if ($t.name -eq $top.kind) { $n += 50 }
    if ($n -gt $score -or ($n -and $n -eq $score -and $t.name -eq $default)) { $best = $t.name; $score = $n }
  }
  return @{ kind = $top.kind; team = $best; why = $why }
}

# The catalog, with a relay-defaults.json team taking its description and useWhen from the pack it hides.
function Get-GuideCatalog($g, $defaults) {
  $own = (Find-ConfigNode $defaults @('teams')).value
  $catalog = @(Get-TeamCatalog $g.folder $own)
  foreach ($t in $catalog) {
    if (@($t.useWhen).Count -and $t.description) { continue }
    $pack = Find-TeamPack $t.name $g.folder
    if (-not $pack -or -not $pack.json) { continue }
    if (-not $t.description) { $t.description = [string]$pack.json.description }
    if (-not @($t.useWhen).Count -and $pack.json.PSObject.Properties['useWhen']) { $t.useWhen = @($pack.json.useWhen) }
  }
  return $catalog
}

function Get-GuideStepTeam($g) {
  $defaults = Get-ConfigDefaults $g.cfg
  $team = Get-GuideDefaultTeam $g $defaults
  $good = @(Get-GuideCatalog $g $defaults | Where-Object { -not $_.error })
  $names = @($good | ForEach-Object { $_.name })
  $detail = @("Teams here: $($names -join ', '). Your default: $($team.name).")
  if ($team.error) {
    $detail += "The default team can't be loaded: $($team.error)"
    return (New-GuideStep 'team' 'todo' $detail (New-GuideAction 'config' 'Choose another default team' 'relay config set team <name>' @{ key = 'team'; choices = $names }))
  }
  $show = New-GuideAction 'check' "Show the $($team.name) team" "relay team show $($team.name)" @{ args = @('team', 'show', $team.name) }
  if (Test-GuideProjectFolder $g) { return (New-GuideStep 'team' 'info' $detail $show) }
  $folder = [IO.Path]::GetFullPath($g.folder)
  $s = Get-GuideTeamSuggestion $folder $good $team.name
  if (-not $s.kind) {
    $detail += 'Nothing in this folder says which team fits yet. relay team show <name> says what each is for.'
    return (New-GuideStep 'team' 'info' $detail $show)
  }
  if (-not $s.team) {
    $detail += "These files look like $($s.kind) work ($($s.why)), but no team here is for that (docs\using-teams.md)."
    return (New-GuideStep 'team' 'info' $detail $show)
  }
  if ($s.team -eq $team.name) {
    $detail += "These files fit the default team ($($s.why))."
    return (New-GuideStep 'team' 'ok' $detail $show)
  }
  $detail += "These files suggest the $($s.team) team ($($s.why)). Name it when you start (-Team $($s.team)), or make it your default: relay config set team $($s.team)"
  return (New-GuideStep 'team' 'info' $detail (New-GuideAction 'copy' "Start a relay with the $($s.team) team" "relay -Folder `"$folder`" -Team $($s.team)" ([ordered]@{ team = $s.team; folder = $folder })))
}

# ---------- quality ----------
function Get-GuideStepQuality($g) {
  $defaults = Get-ConfigDefaults $g.cfg
  $set = Find-ConfigNode $defaults @('quality', 'default')
  $level = (Merge-Quality @((Find-ConfigNode $defaults @('quality')).value)).default
  $valid = $set.found -and ([string]$set.value).Trim().ToLower() -in $script:qualityLevels
  $detail = @(
    "Your default level: $level ($(if ($valid) { 'relay-defaults.json' } else { 'built in' }))."
    'standard: cheaper - the builder takes the next cheaper model and others think less (the builder never below high effort).'
    'high: the usual picks, nothing added.'
    'max: one model step up (on Claude, Opus to Fable, which may use extra credits), more effort, a second opinion on risky tasks.'
    'One run: relay -Quality <level>. One task: a "Quality:" line in its file.'
  )
  $action = New-GuideAction 'config' 'Change the default level' 'relay config set quality.default <level>' @{ key = 'quality.default'; choices = @($script:qualityLevels) }
  if ($set.found -and -not $valid) {
    $detail += "relay-defaults.json says '$($set.value)', which is no level: it is ignored."
    return (New-GuideStep 'quality' 'todo' $detail $action)
  }
  return (New-GuideStep 'quality' $(if ($valid) { 'ok' } else { 'info' }) $detail $action)
}

# ---------- the first run ----------
function Get-GuideSampleFolder($g) { return (Join-Path $g.userHome 'Projects\relay-sample') }

function Get-GuideStartCommand([string]$folder) {
  return "relay -Folder `"$folder`" -Goal `"$($script:guideSampleGoal)`" -Team coding -Quality standard -MaxRounds 1"
}

# The newest entry of usage\relays.json (every relay start writes it), or $null.
function Get-GuideLastRelay($g) {
  $f = Read-ConfigFile (Join-Path $g.home 'usage\relays.json')
  if (-not $f.json) { return $null }
  $all = @($f.json.PSObject.Properties | Sort-Object { try { [datetime]$_.Value } catch { [datetime]::MinValue } })
  if (-not $all.Count) { return $null }
  $when = [string]$all[-1].Value
  try { $when = ([datetime]$all[-1].Value).ToString('yyyy-MM-dd') } catch { }
  return @{ folder = $all[-1].Name; when = $when }
}

function Get-GuideStepSample($g) {
  $last = Get-GuideLastRelay $g
  if ($last) { return (New-GuideStep 'sample' 'ok' "A relay has run on this PC (last: $($last.folder), $($last.when)).") }
  $folder = Get-GuideSampleFolder $g
  return (New-GuideStep 'sample' 'todo' @(
      'No relay has run on this PC yet. Try a 10-minute one on a throwaway project: a goal file and a README, nothing of yours.'
      'The relay opens one Herdr tab per agent and builds a one-page to-do list. It starts only when you say yes.'
    ) (New-GuideAction 'sample' 'Make the sample project' (Get-GuideStartCommand $folder) ([ordered]@{ folder = $folder; goal = $script:guideSampleGoal; team = 'coding'; quality = 'standard' })))
}

# Create the sample project: @{ folder; created }. Never overwrites a file; refuses a folder that holds anything else.
function New-GuideSample($g, [string]$folder) {
  $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($folder).TrimEnd('\')
  if ($full.Contains('"')) { throw "A folder name can't hold a quote: $folder" }
  if (Test-Path -LiteralPath $full -PathType Leaf) { throw "$full is a file." }
  $goalFile = Join-Path $full 'GOAL.md'
  $mine = (Test-Path -LiteralPath $goalFile -PathType Leaf) -and ([IO.File]::ReadAllText($goalFile)).Contains($script:guideSampleMark)
  if ($mine) { return @{ folder = $full; created = $false } }
  if ((Test-Path -LiteralPath $full) -and @(Get-ChildItem -LiteralPath $full -Force).Count) { throw "$full is not empty: name a new folder." }
  New-Item -ItemType Directory -Path $full -Force | Out-Null
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $goal = @(
    $script:guideSampleMark
    '# Goal: a one-page to-do list'
    ''
    'One file, `index.html`, with its CSS and JavaScript inside. No libraries, no server, no build step.'
    ''
    '## Acceptance criteria'
    '- [ ] Opening `index.html` in a browser shows a box to type a task and an Add button.'
    '- [ ] Add (or Enter) puts the task in the list; an empty box adds nothing.'
    '- [ ] A task can be ticked as done and deleted.'
    '- [ ] The list is still there after reloading the page.'
  )
  $readme = @(
    '# relay-sample'
    ''
    'A throwaway project made by `relay guide`, to try one AI relay. `GOAL.md` says what the agents build.'
    'Delete this folder whenever you like.'
  )
  [IO.File]::WriteAllText($goalFile, ($goal -join "`r`n") + "`r`n", $utf8)
  [IO.File]::WriteAllText((Join-Path $full 'README.md'), ($readme -join "`r`n") + "`r`n", $utf8)
  return @{ folder = $full; created = $true }
}

# ---------- the steps ----------
function Get-GuideStepWhat($g) {
  $doc = Join-Path $g.home 'docs\using-teams.md'
  $action = $null
  if (Test-Path -LiteralPath $doc -PathType Leaf) { $action = New-GuideAction 'open' 'Read about teams' "notepad `"$doc`"" @{ path = $doc } }
  return (New-GuideStep 'what' 'info' @(
      'The relay runs your project through several AI agents, one after another, each in its own Herdr tab: a team (such as planner, builder, tester, reviewer) works until its judge approves.'
      'Quality (standard, high, max) says how much model and effort each role gets.'
    ) $action)
}

# All seven, in order. A step that can't be checked says so; it never stops the others.
function Get-GuideSteps($g) {
  $out = @()
  foreach ($id in $script:guideStepIds) {
    try { $out += ,(& "Get-GuideStep$id" $g) }
    catch {
      $out += ,(New-GuideStep $id 'todo' "Couldn't check this: $($_.Exception.Message)" (
          New-GuideAction 'check' 'Check the settings files' 'relay config validate' @{ args = @('config', 'validate') }))
    }
  }
  return $out
}

function ConvertTo-GuideJson($steps) {
  return (ConvertTo-ConfigAsciiJson (ConvertTo-Json -InputObject @($steps) -Depth 5 -Compress))
}

# ---------- the walk ----------
# $null = nobody can be asked (input is redirected, or no prompt). Tests set $script:guideAsk.
function Read-GuideAnswer([string]$question) {
  if ($script:guideAsk) { return (& $script:guideAsk $question) }
  try {
    if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected) { return $null }
    return (Read-Host $question)
  } catch { return $null }
}

function Test-GuideYes([string]$question) { return (([string](Read-GuideAnswer "$question y/n")).Trim() -in @('y', 'yes')) }

# Open a file or a web page (tests set $script:guideOpen).
function Open-GuideThing([string]$what, [switch]$File) {
  if ($script:guideOpen) { $null = & $script:guideOpen $what; return }
  if ($File) { Start-Process notepad.exe -ArgumentList "`"$what`"" } else { Start-Process $what }
}

function Write-GuideStep($step, [int]$n, [int]$of) {
  $words = @{ ok = 'ok'; todo = 'to do'; info = 'info'; skip = 'skipped' }
  $colour = @{ ok = 'Green'; todo = 'Yellow'; info = 'Cyan'; skip = 'Gray' }
  Write-Host ''
  Write-Host "[$n/$of] $($step.title)  - $($words[$step.state])" -ForegroundColor $colour[$step.state]
  foreach ($line in ($step.detail -split "`n")) { Write-Host "  $line" }
  if ($step.action) {
    Write-Host "  Do: $($step.action.label)" -ForegroundColor White
    Write-Host "      $($step.action.command)" -ForegroundColor Gray
  }
}

# 'a' on a step. Returns a start request for the relay (the sample, after a yes), else $null.
function Invoke-GuideAction($g, $action) {
  switch ($action.kind) {
    'link' {
      if (Test-GuideYes "Open $($action.url) in your browser?") { Open-GuideThing $action.url } else { Write-Host "  Open it yourself: $($action.url)" }
    }
    'open' {
      if (Test-GuideYes "Open $($action.path) in Notepad?") { Open-GuideThing $action.path -File } else { Write-Host "  The file: $($action.path)" }
    }
    'copy' { Write-Host "  Run this yourself, in a terminal:`n  $($action.command)" }
    'check' {
      $a = @($action.args)
      if ($a[0] -eq 'config') {
        $null = Invoke-ConfigCommand -Cmd $a[1] -Arg ([string]$a[2]) -Folder $g.folder -HomeDir $g.home
      } else {
        $d = $null
        try { $d = Get-ConfigDefaults $g.cfg } catch { }
        $null = Invoke-TeamCommand -Cmd $a[1] -Arg $a[2] -Folder $g.folder -DefaultsTeams (Find-ConfigNode $d @('teams')).value
      }
    }
    'config' {
      $hint = $(if ($action.choices) { " ($(@($action.choices) -join ', '))" } else { '' })
      $value = ([string](Read-GuideAnswer "New value for $($action.key)$hint, or Enter to leave it")).Trim()
      if (-not $value) { Write-Host '  Nothing changed.'; return $null }
      if ($action.choices) { $value = $value.ToLower() }
      # The one write path: it shows the diff and asks; anything but y writes nothing.
      $null = Invoke-ConfigCommand -Cmd 'set' -Arg $action.key -Value $value -HasValue -Folder $g.folder -HomeDir $g.home
    }
    'sample' { return (Invoke-GuideSample $g $action) }
  }
  return $null
}

function Invoke-GuideSample($g, $action) {
  $answer = ([string](Read-GuideAnswer "Folder for the sample project, or Enter for $($action.folder)")).Trim().Trim('"')
  $folder = $action.folder
  if ($answer) {
    # A bare name goes where the default one would.
    $folder = $(if ($answer -notmatch '[\\/:]') { Join-Path (Split-Path $action.folder -Parent) $answer } else { $answer })
  }
  if (-not (Test-GuideYes "Make the sample project in $($folder)?")) { Write-Host '  Nothing made.'; return $null }
  try { $made = New-GuideSample $g $folder }
  catch { Write-Host "  $($_.Exception.Message)" -ForegroundColor Red; return $null }
  Write-Host "  $(if ($made.created) { 'Made' } else { 'Already there' }): $($made.folder) (GOAL.md, README.md)" -ForegroundColor Green
  Write-Host "  Start it any time with:`n  $(Get-GuideStartCommand $made.folder)"
  if (-not (Test-GuideYes 'Start it now? It opens agent tabs in Herdr and uses your plans.')) { Write-Host '  Not started.'; return $null }
  return @{ Folder = $made.folder; Goal = $script:guideSampleGoal; Team = 'coding'; Quality = 'standard'; MaxRounds = 1 }
}

# One step at a time. Returns a start request or $null. With nobody to ask, every step is printed and nothing is done.
function Invoke-GuideWalk($g) {
  $steps = @(Get-GuideSteps $g)
  $count = $steps.Count
  $i = 0; $skipped = @()
  $shown = $false
  while ($i -lt $count) {
    $step = $steps[$i]
    if (-not $shown) { Write-GuideStep $step ($i + 1) $count; $shown = $true }
    $options = 'Enter = next, s = skip, q = quit'
    if ($step.action) { $options += ', a = do it' }
    $answer = Read-GuideAnswer $options
    if ($null -eq $answer) {
      for ($j = $i + 1; $j -lt $count; $j++) { Write-GuideStep $steps[$j] ($j + 1) $count }
      Write-Host "`nNobody to ask here, so nothing was done. In a terminal, 'relay guide' goes step by step." -ForegroundColor Yellow
      return $null
    }
    switch (([string]$answer).Trim().ToLower()) {
      '' { $i++; $shown = $false }
      's' { $skipped += $step.id; $i++; $shown = $false }
      'q' { Write-Host "`nStopped. Run 'relay guide' again any time."; return $null }
      'a' {
        if (-not $step.action) { Write-Host '  Nothing to do on this step.'; break }
        $start = Invoke-GuideAction $g $step.action
        if ($start) { return $start }
        # A changed setting or a new sample may change this and later steps: check again and show this one. The other
        # actions only show something, so ask again under it.
        if ($step.action.kind -in @('config', 'sample')) {
          $steps = @(Get-GuideSteps $g)
          $shown = $false
        }
      }
      default { Write-Host "  Please answer: $options" }
    }
  }
  $open = @($steps | Where-Object { $_.state -eq 'todo' -and $skipped -notcontains $_.id } | ForEach-Object { $_.title })
  Write-Host ''
  if ($open.Count) { Write-Host "Still to do: $($open -join ', ')." -ForegroundColor Yellow }
  else { Write-Host 'Nothing left to do. Start a relay in your project with: relay' -ForegroundColor Green }
  if ($skipped.Count) { Write-Host "Skipped: $($skipped -join ', ')." }
  return $null
}

# 'relay guide [-Folder X] [-Json]'. @{ code = exit code; start = $null or the relay's parameters }.
function Invoke-GuideCommand([string]$homeDir, [string]$folder, [switch]$Json) {
  $g = New-GuideContext $homeDir $folder
  if ($Json) {
    [Console]::Out.WriteLine((ConvertTo-GuideJson (Get-GuideSteps $g)))
    return @{ code = 0; start = $null }
  }
  Write-Host "`n== relay guide ==  $folder" -ForegroundColor Cyan
  return @{ code = 0; start = (Invoke-GuideWalk $g) }
}
