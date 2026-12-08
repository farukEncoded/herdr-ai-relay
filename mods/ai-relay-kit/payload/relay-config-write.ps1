# relay-config-write.ps1 - 'relay config set | unset | diff | undo' (T-039, D-046, D-063): the one write path for relay
# settings. A change is made in the file's own text (untouched parts stay byte for byte), checked as a whole file with
# relay-config.ps1's validators, shown as a diff, confirmed, backed up, then written. Dot-sourced after
# relay-config.ps1 by ai-relay.ps1 and by tests/. Functions only: loading this file does nothing by itself.
# Keep this file ASCII (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#
# Backups: <protocol folder>\usage\config-backups\<tag>-<yyyyMMdd-HHmmss>[-n].json (the newest 50 per file; an empty one
# means "the file did not exist"). Log: usage\config-log.jsonl, one line per write.

$script:configKeepBackups = 50
# The fields of a role entry and how their text is read.
$script:configRoleFields = @{ role = 'string'; kind = 'string'; agent = 'string'; effort = 'string'; once = 'bool'; judge = 'bool'; job = 'text'; caps = 'object' }
# New warnings that mean "the relay would not read what you just set": the change is refused.
$script:configIgnoredWarning = '(: not in the catalog$|: unknown (key|setting)\b|: ignored\b)'

# ---------- JSON with positions ----------
# A node: @{ type = object|array|string|number|bool|null; start; end (exclusive); raw (scalars); value (strings) }.
# object: props = list of @{ name; start (of the key); end; node }. array: items = list of nodes.
# One regex cuts the whole text into tokens and one loop builds the tree: a function call per value is far too slow in
# Windows PowerShell 5.1 for relay-defaults.json. Groups: 1 space, 2 text, 3 number, 4 true/false/null, 5 punctuation.
$script:cfgToken = [regex]'\G(?:([ \t\r\n]+)|("(?:[^"\\]|\\.)*")|(-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)|(true|false|null)|([{}\[\]:,]))'
$script:cfgNum = [regex]'\G-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?'

function Stop-ConfigParse([string]$text, [int]$at, [string]$what) {
  $line = @($text.Substring(0, [Math]::Min($at, $text.Length)) -split "`n").Count
  throw "not valid JSON: $what (line $line)"
}
function ConvertFrom-ConfigString([string]$raw) {
  $body = $raw.Substring(1, $raw.Length - 2)
  if (-not $body.Contains('\')) { return $body }
  return [regex]::Replace($body, '\\(u[0-9a-fA-F]{4}|.)', [Text.RegularExpressions.MatchEvaluator] {
    param($m)
    $c = $m.Groups[1].Value
    if ($c.Length -eq 5) { return [string][char][Convert]::ToInt32($c.Substring(1), 16) }
    switch -CaseSensitive ($c) { 'n' { return "`n" } 'r' { return "`r" } 't' { return "`t" } 'b' { return [string][char]8 } 'f' { return [string][char]12 } default { return $c } }
  })
}

# The whole text as one node. Throws when it is not exactly one JSON value.
function Read-ConfigJsonTree([string]$text) {
  $open = New-Object System.Collections.Stack   # @{ node; name; at } of every object or list not closed yet
  $top = $null; $root = $null; $done = $null
  $want = 'value'   # value | item (a value or "]") | key (a name or "}") | name | colon | next (a comma or the end)
  $pos = 0
  foreach ($m in $script:cfgToken.Matches($text)) {
    $at = $m.Index; $pos = $at + $m.Length
    if ($m.Groups[1].Success) { continue }
    if ($root) { Stop-ConfigParse $text $at 'text after the end' }
    $t = $m.Value
    $c = $(if ($m.Groups[5].Success) { $t } else { '' })
    $done = $null
    if (($c -eq '}' -and ($want -eq 'key' -or ($want -eq 'next' -and $top.node.type -eq 'object'))) -or
        ($c -eq ']' -and ($want -eq 'item' -or ($want -eq 'next' -and $top.node.type -eq 'array')))) {
      $done = $top.node; $done.end = $pos
      [void]$open.Pop()
      $top = $(if ($open.Count) { $open.Peek() } else { $null })
    } elseif ($want -eq 'key' -or $want -eq 'name') {
      if (-not $m.Groups[2].Success) { Stop-ConfigParse $text $at 'a name in "quotes" was expected' }
      $top.name = ConvertFrom-ConfigString $t; $top.at = $at; $want = 'colon'
    } elseif ($want -eq 'colon') {
      if ($c -ne ':') { Stop-ConfigParse $text $at "':' was expected after `"$($top.name)`"" }
      $want = 'value'
    } elseif ($want -eq 'next') {
      if ($c -ne ',') { Stop-ConfigParse $text $at "',' or the end of the group was expected" }
      $want = $(if ($top.node.type -eq 'object') { 'name' } else { 'value' })
    } else {
      $n = @{ type = ''; start = $at; end = $pos; raw = ''; value = $null; props = $null; items = $null }
      if ($c -eq '{' -or $c -eq '[') {
        if ($c -eq '{') { $n.type = 'object'; $n.props = New-Object System.Collections.ArrayList; $want = 'key' }
        else { $n.type = 'array'; $n.items = New-Object System.Collections.ArrayList; $want = 'item' }
        if ($open.Count -ge 60) { Stop-ConfigParse $text $at 'nested too deep' }
        $top = @{ node = $n; name = ''; at = 0 }
        $open.Push($top)
        continue
      }
      if ($m.Groups[2].Success) { $n.type = 'string'; $n.raw = $t; $n.value = ConvertFrom-ConfigString $t }
      elseif ($m.Groups[3].Success) { $n.type = 'number'; $n.raw = $t }
      elseif ($m.Groups[4].Success) { $n.type = $(if ($t -eq 'null') { 'null' } else { 'bool' }); $n.raw = $t }
      else { Stop-ConfigParse $text $at 'a value was expected' }
      $done = $n
    }
    if ($done) {
      if (-not $top) { $root = $done }
      else {
        if ($top.node.type -eq 'object') { [void]$top.node.props.Add(@{ name = $top.name; start = $top.at; end = $done.end; node = $done }) }
        else { [void]$top.node.items.Add($done) }
        $want = 'next'
      }
    }
  }
  if ($pos -lt $text.Length) { Stop-ConfigParse $text $pos 'a value was expected' }
  if (-not $root) { Stop-ConfigParse $text $text.Length $(if ($open.Count) { 'the end is missing' } else { 'a value was expected' }) }
  return $root
}

# ---------- writing JSON ----------
function ConvertTo-ConfigString([string]$v) {
  $e = [regex]::Replace($v, '["\\\x00-\x1f]', [Text.RegularExpressions.MatchEvaluator] {
    param($m)
    $c = [int][char]$m.Value
    switch ($c) { 34 { return '\"' } 92 { return '\\' } 8 { return '\b' } 9 { return '\t' } 10 { return '\n' } 12 { return '\f' } 13 { return '\r' } default { return ('\u{0:x4}' -f $c) } }
  })
  return '"' + $e + '"'
}
function New-ConfigScalar([string]$type, [string]$raw, $value = $null) {
  return @{ type = $type; start = 0; end = 0; raw = $raw; value = $value; props = $null; items = $null }
}
function New-ConfigText([string]$value) { return (New-ConfigScalar 'string' (ConvertTo-ConfigString $value) $value) }
function New-ConfigMap { $n = New-ConfigScalar 'object' ''; $n.props = New-Object System.Collections.ArrayList; return $n }
function Add-ConfigProp($map, [string]$name, $node) { [void]$map.props.Add(@{ name = $name; start = 0; end = 0; node = $node }) }
function Find-ConfigProp($node, [string]$name) {
  if (-not $node -or $node.type -ne 'object') { return -1 }
  for ($i = $node.props.Count - 1; $i -ge 0; $i--) { if ($node.props[$i].name -ieq $name) { return $i } }   # last wins, as in 5.1
  return -1
}

function Format-ConfigNodeCompact($n) {
  if ($null -eq $n) { return 'null' }
  switch ($n.type) {
    'object' { return '{' + (@($n.props | ForEach-Object { (ConvertTo-ConfigString $_.name) + ':' + (Format-ConfigNodeCompact $_.node) }) -join ',') + '}' }
    'array'  { return '[' + (@($n.items | ForEach-Object { Format-ConfigNodeCompact $_ }) -join ',') + ']' }
    'string' { return (ConvertTo-ConfigString $n.value) }
    default  { return $n.raw }
  }
}

# A new value as the settings files are written: short groups on one line, longer ones indented by two.
function Format-ConfigNode($n, [string]$indent, [string]$nl) {
  if ($n.type -eq 'string') { return (ConvertTo-ConfigString $n.value) }
  if ($n.type -ne 'object' -and $n.type -ne 'array') { return $n.raw }
  $inner = $indent + '  '
  $map = ($n.type -eq 'object')
  $parts = @()
  $flat = $true
  if ($map) {
    foreach ($p in $n.props) {
      if ($p.node.type -eq 'object' -and $p.node.props.Count -gt 3) { $flat = $false }
      $parts += (ConvertTo-ConfigString $p.name) + ': ' + (Format-ConfigNode $p.node $inner $nl)
    }
  } else {
    foreach ($i in $n.items) {
      if ($i.type -eq 'object' -or $i.type -eq 'array') { $flat = $false }
      $parts += (Format-ConfigNode $i $inner $nl)
    }
  }
  $open = $(if ($map) { '{' } else { '[' }); $close = $(if ($map) { '}' } else { ']' })
  if (-not $parts.Count) { return $open + $close }
  $pad = $(if ($map) { ' ' } else { '' })
  $one = $open + $pad + ($parts -join ', ') + $pad + $close
  if ($flat -and $one.Length -le 120 -and -not $one.Contains("`n")) { return $one }
  return $open + $nl + (@($parts | ForEach-Object { $inner + $_ }) -join ",$nl") + $nl + $indent + $close
}

function Get-ConfigIndent([string]$text, [int]$pos) {
  $ls = 0
  if ($pos -gt 0) { $ls = $text.LastIndexOf([char]10, $pos - 1) + 1 }
  return ([regex]'\G[ \t]*').Match($text, $ls).Value
}

# ---------- changing one value in a file's text ----------
# Walk the segments. @{ found; node; parent; index } or @{ found = $false; parent; at (segment that is missing);
# blocked (the value there is not a group) }. A property whose own name holds dots is found too (longest name first).
# $join: from this segment on only the whole rest is a name (in a role map "tester.recheck" is not "tester" > "recheck").
function Find-ConfigSpot($root, [string[]]$segs, [int]$join = -1) {
  $node = $root; $parent = $null; $index = -1; $i = 0
  while ($i -lt $segs.Count) {
    $s = $segs[$i]
    if ($s -match '^\[(\d+)\]$') {
      $k = [int]$Matches[1]
      if ($node.type -ne 'array') { return @{ found = $false; parent = $node; at = $i; blocked = $true } }
      if ($k -ge $node.items.Count) { return @{ found = $false; parent = $node; at = $i; blocked = $false } }
      $parent = $node; $index = $k; $node = $node.items[$k]; $i++
      continue
    }
    if ($node.type -ne 'object') { return @{ found = $false; parent = $node; at = $i; blocked = $true } }
    $hit = -1; $j = $segs.Count - 1
    $stop = $(if ($join -ge 0 -and $i -ge $join) { $j } else { $i })
    for (; $j -ge $stop; $j--) {
      $hit = Find-ConfigProp $node (@($segs[$i..$j]) -join '.')
      if ($hit -ge 0) { break }
    }
    if ($hit -lt 0) { return @{ found = $false; parent = $node; at = $i; blocked = $false } }
    $parent = $node; $index = $hit; $node = $node.props[$hit].node; $i = $j + 1
  }
  return @{ found = $true; node = $node; parent = $parent; index = $index }
}

# The _help / _doc texts of an object that is replaced as a whole are kept.
function Copy-ConfigHelp($old, $new) {
  if (-not $old -or -not $new -or $old.type -ne 'object' -or $new.type -ne 'object') { return }
  $at = 0
  foreach ($p in $old.props) {
    $i = Find-ConfigProp $new $p.name
    if ($p.name.StartsWith('_') -or $p.name.StartsWith('$')) {
      if ($i -lt 0) { $new.props.Insert($at, @{ name = $p.name; start = 0; end = 0; node = $p.node }); $at++ }
    } elseif ($i -ge 0) { Copy-ConfigHelp $p.node $new.props[$i].node }
  }
}

# Returns the new text. $value $null = remove. $join: from this segment on, the rest is one property name (role maps:
# "tester.recheck"). Throws when the path can't be made. $null = there is nothing to remove.
function Edit-ConfigText([string]$text, [string[]]$segs, $value, [string]$nl, [int]$join = -1) {
  $root = Read-ConfigJsonTree $text
  if ($root.type -ne 'object') { throw 'not valid JSON: the file must be one object' }
  $spot = Find-ConfigSpot $root $segs $join
  if ($null -eq $value) {
    if (-not $spot.found) { return $null }
    $parent = $spot.parent
    if ($parent.type -eq 'object') { $list = $parent.props } else { $list = $parent.items }   # kept as a list, also with one entry
    $i = $spot.index
    if ($list.Count -eq 1) { $from = $parent.start + 1; $to = $parent.end - 1 }
    elseif ($i -lt $list.Count - 1) { $from = $list[$i].start; $to = $list[$i + 1].start }
    else { $from = $list[$i - 1].end; $to = $list[$i].end }
    return $text.Substring(0, $from) + $text.Substring($to)
  }
  if ($spot.found) {
    $old = $spot.node
    Copy-ConfigHelp $old $value
    $new = Format-ConfigNode $value (Get-ConfigIndent $text $old.start) $nl
    return $text.Substring(0, $old.start) + $new + $text.Substring($old.end)
  }
  # "budget": null (or another null on the way) counts as a group that is not there yet.
  if ($spot.blocked) {
    if ($spot.parent.type -eq 'null') {
      $made = New-ConfigNest @($segs | Select-Object -Skip $spot.at) $value $join $spot.at
      return $text.Substring(0, $spot.parent.start) + (Format-ConfigNode $made (Get-ConfigIndent $text $spot.parent.start) $nl) + $text.Substring($spot.parent.end)
    }
    $upto = @($segs | Select-Object -First $spot.at) -join '.'
    throw "'$upto' is not a group in the file: set the whole value of '$upto' instead."
  }
  $rest = @($segs | Select-Object -Skip $spot.at)
  if (@($rest | Where-Object { $_.StartsWith('[') }).Count) { throw "There is no list entry there ($($segs -join '.')): set the whole list instead." }
  $name = $rest[0]; $child = $value
  if ($join -ge 0 -and $spot.at -ge $join) { $name = $rest -join '.' }
  elseif ($rest.Count -gt 1) { $child = New-ConfigNest @($rest | Select-Object -Skip 1) $value $join ($spot.at + 1) }
  $parent = $spot.parent
  if (-not $parent.props.Count) {
    $indent = Get-ConfigIndent $text $parent.start
    $pair = (ConvertTo-ConfigString $name) + ': ' + (Format-ConfigNode $child ($indent + '  ') $nl)
    $body = if ($parent.start -eq $root.start) { "{$nl$indent  $pair$nl$indent}" } else { "{ $pair }" }
    return $text.Substring(0, $parent.start) + $body + $text.Substring($parent.end)
  }
  $last = $parent.props[$parent.props.Count - 1]
  $head = $text.Substring($parent.start, $parent.props[0].start - $parent.start)
  if ($head.Contains("`n")) {
    $indent = Get-ConfigIndent $text $last.start
    $add = ",$nl$indent" + (ConvertTo-ConfigString $name) + ': ' + (Format-ConfigNode $child $indent $nl)
  } else {
    $add = ', ' + (ConvertTo-ConfigString $name) + ': ' + (Format-ConfigNode $child (Get-ConfigIndent $text $last.start) $nl)
  }
  return $text.Substring(0, $last.end) + $add + $text.Substring($last.end)
}

# The groups from the first of these segments down to the value: { s0: { s1: value } }.
function New-ConfigNest([string[]]$rest, $value, [int]$join, [int]$at) {
  if (@($rest | Where-Object { $_.StartsWith('[') }).Count) { throw 'There is no list entry there: set the whole list instead.' }
  $map = New-ConfigMap
  if ($rest.Count -eq 1 -or ($join -ge 0 -and $at -ge $join)) { Add-ConfigProp $map ($rest -join '.') $value }
  else { Add-ConfigProp $map $rest[0] (New-ConfigNest @($rest | Select-Object -Skip 1) $value $join ($at + 1)) }
  return $map
}

# ---------- the typed value ----------
function Read-ConfigJsonValue([string]$text, [string]$key, [string]$want) {
  $hint = "Quotes are often lost on a command line: put the JSON in a file and use -ValueFile <path>."
  try { $n = Read-ConfigJsonTree $text } catch { throw "'$key' takes JSON ($want): $($_.Exception.Message). $hint" }
  $ok = switch ($want) { 'a list' { $n.type -eq 'array' } 'an object' { $n.type -eq 'object' } default { $true } }
  if (-not $ok) { throw "'$key' takes JSON ($want). $hint" }
  return $n
}

# The command line's text as the JSON value the key's type calls for. $type '' = inside a free map: JSON when the text
# is JSON, else a text.
function ConvertTo-ConfigNewNode([string]$type, [string]$text, [string]$key, $values = $null) {
  $t = $text.Trim()
  $isBool = ($t -ieq 'true' -or $t -ieq 'false')
  switch ($type) {
    { $_ -in @('string', 'text', 'date', 'until', 'effortSpec', 'modelSpec') } { return (New-ConfigText $text) }
    'enum' {
      $hit = @($values | Where-Object { $_ -ieq $t })
      return (New-ConfigText $(if ($hit.Count) { $hit[0] } else { $t }))
    }
    'bool' {
      if (-not $isBool) { throw "'$key' takes true or false, not '$text'." }
      return (New-ConfigScalar 'bool' $t.ToLower())
    }
    { $_ -in @('onOff', 'closeDone') } {
      if ($isBool) { return (New-ConfigScalar 'bool' $t.ToLower()) }
      return (New-ConfigText $t)
    }
    'int' {
      $v = [long]0
      if ($t -notmatch '^-?\d+$' -or -not [long]::TryParse($t, [ref]$v)) { throw "'$key' takes a whole number, not '$text'." }
      return (New-ConfigScalar 'number' ([string]$v))
    }
    'number' {
      $m = $script:cfgNum.Match($t)
      if (-not $m.Success -or $m.Length -ne $t.Length) { throw "'$key' takes a number (such as 3 or 1.5), not '$text'." }
      return (New-ConfigScalar 'number' $t)
    }
    'boolOrMap' {
      if ($isBool) { return (New-ConfigScalar 'bool' $t.ToLower()) }
      return (Read-ConfigJsonValue $t $key 'an object')
    }
    'chain' {
      if ($t.StartsWith('[')) { return (Read-ConfigJsonValue $t $key 'a list') }
      return (New-ConfigText $t)
    }
    'deny' {
      if ($t.StartsWith('[') -or $t.StartsWith('{')) { return (Read-ConfigJsonValue $t $key 'a list or an object') }
      return (New-ConfigText $t)
    }
    { $_ -in @('list', 'numberList', 'objects', 'agentList', 'specList', 'planModels', 'roles', 'machines') } { return (Read-ConfigJsonValue $t $key 'a list') }
    { $_ -in @('object', 'teams', 'agentMap', 'profiles', 'kinds', 'riskMap', 'quality', 'planGroups', 'group') } { return (Read-ConfigJsonValue $t $key 'an object') }
    default {
      if ($t.StartsWith('{') -or $t.StartsWith('[')) { return (Read-ConfigJsonValue $t $key 'a list or an object') }
      try { $n = Read-ConfigJsonTree $t; return $n } catch { return (New-ConfigText $text) }
    }
  }
}

# ---------- which file, which key ----------
function Get-ConfigHash([string]$s) {
  $md5 = [Security.Cryptography.MD5]::Create()
  try { return (-join (@($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($s.ToLower())))[0..3] | ForEach-Object { $_.ToString('x2') })) }
  finally { $md5.Dispose() }
}

# @{ kind = defaults|project|plans|team; path; tag; label; name (team); pack }
# -Recover (diff, undo): a pack whose team.json is broken is still a target, so it can be put back.
function New-ConfigTarget($ctx, [string]$kind, [string]$name = '', [switch]$Recover) {
  $t = @{ kind = $kind; path = ''; tag = ''; label = ''; name = $name; pack = $null }
  switch ($kind) {
    'defaults' { $t.path = Get-ConfigPath $ctx 'defaults'; $t.tag = 'relay-defaults'; $t.label = 'relay-defaults.json' }
    'plans'    { $t.path = Get-ConfigPath $ctx 'plans'; $t.tag = 'subscriptions'; $t.label = 'subscriptions.json' }
    'project'  {
      $t.path = Get-ConfigPath $ctx 'project'
      if (-not $t.path) { throw 'Name the project folder with -Folder.' }
      if (-not (Test-Path -LiteralPath (Join-Path $ctx.folder '.ai') -PathType Container)) { throw "$($ctx.folder) is not a project (it has no .ai folder): use -Folder." }
      $leaf = (Split-Path $ctx.folder.TrimEnd('\', '/') -Leaf) -replace '[^A-Za-z0-9._-]', '-'
      $t.tag = "profile-$leaf-$(Get-ConfigHash $t.path)"; $t.label = '.ai/relay-profile.json'
    }
    'team' {
      $pack = Find-TeamPack $name $ctx.folder
      if (-not $pack) { throw "No team pack '$name'. A team that lives in relay-defaults.json is changed with teams.$name.*; see: relay team list" }
      if ($pack.source -eq 'built-in') { throw "'$($pack.name)' is a built-in pack, which is read only: copy it with relay team new $($pack.name) -From $($pack.name), then change your copy." }
      if ($pack.error -and -not $Recover) { throw "$($pack.dir): $($pack.error)" }
      $t.pack = $pack; $t.name = $pack.name; $t.path = Join-Path $pack.dir 'team.json'
      $t.tag = "team-$($pack.name)-$(Get-ConfigHash $t.path)"; $t.label = "$($pack.name)/team.json"
    }
  }
  return $t
}

# What 'diff <what>' and 'undo <what>' mean: nothing = relay-defaults.json.
function Get-ConfigWriteTarget($ctx, [string]$what, [switch]$Project) {
  $w = ([string]$what).Trim()
  if ($Project) {
    if ($w -and $w -notin @('profile', 'project')) { throw 'Give a file or -Project, not both.' }
    return (New-ConfigTarget $ctx 'project')
  }
  if (-not $w) { return (New-ConfigTarget $ctx 'defaults') }
  if ($w -notmatch '[\\/]') {
    switch ($w.ToLower()) {
      { $_ -in @('defaults', 'relay-defaults', 'relay-defaults.json') } { return (New-ConfigTarget $ctx 'defaults') }
      { $_ -in @('plans', 'subscriptions', 'subscriptions.json') } { return (New-ConfigTarget $ctx 'plans') }
      { $_ -in @('profile', 'project', 'relay-profile', 'relay-profile.json') } { return (New-ConfigTarget $ctx 'project') }
    }
    $name = $w -replace '^team[:.]', ''
    if (Find-TeamPack $name $ctx.folder) { return (New-ConfigTarget $ctx 'team' $name -Recover) }
  }
  throw "No settings file called '$w'. Use: defaults, plans, profile (or -Project), or your team pack's name."
}

# May a key with no catalog entry of its own be written? Only inside a map (get's wider rule would take
# overnight.until.hour). Returns 'map', 'item' (one entry of a list, by index) or ''.
function Get-ConfigOpenKind([string]$file, [string[]]$segs) {
  for ($n = $segs.Count - 1; $n -ge 1; $n--) {
    $e = Find-ConfigEntry $file @($segs[0..($n - 1)])
    if (-not $e) { continue }
    if ($e.type -in @('object', 'objects', 'teams', 'agentMap', 'profiles', 'kinds', 'riskMap', 'quality', 'roles', 'deny', 'boolOrMap', 'planGroups')) { return 'map' }
    if ($e.type -in @('list', 'numberList', 'agentList', 'specList', 'planModels', 'chain') -and $segs.Count -eq $n + 1 -and $segs[$n].StartsWith('[')) { return 'item' }
    return ''
  }
  return ''
}

# The key of a set or unset: @{ target; segs (in the file); key; type; values; join; project }
function Get-ConfigWriteSpec($ctx, [string]$key, [switch]$Project) {
  [string[]]$segs = Split-ConfigKey $key
  if (-not $segs.Count) { throw 'Name a key (relay config keys lists them).' }
  $head = $segs[0].ToLower()
  $name = ''
  if ($head -eq 'plans') {
    if ($Project) { throw 'plans.* are for this computer (subscriptions.json): leave -Project out.' }
    $file = 'plans'; [string[]]$rest = @($segs | Select-Object -Skip 1)
  } elseif ($head -eq 'team' -and $segs.Count -gt 1) {
    $file = 'team'; $name = $segs[1].ToLower(); [string[]]$rest = @($segs | Select-Object -Skip 2)
  } else {
    $file = $(if ($Project) { 'project' } else { 'defaults' }); [string[]]$rest = $segs
  }
  if (-not $rest.Count) { throw "Name a setting below '$key' (relay config keys $head)." }
  if (@($rest | Where-Object { $_.StartsWith('_') -or $_.StartsWith('$') }).Count) { throw "'$key': help texts are not settings; they stay as they are." }
  $target = New-ConfigTarget $ctx $file $name   # a built-in pack stops here, with the copy hint

  # The catalog's own spelling for the fixed parts.
  $entry = Find-ConfigEntry $file $rest
  $kids = @(Get-ConfigChildren $file $rest)
  $model = $(if ($entry) { $entry } elseif ($kids.Count) { $kids[0] } else { $null })
  if (-not $model) {
    for ($n = $rest.Count - 1; $n -ge 1 -and -not $model; $n--) { $model = Find-ConfigEntry $file @($rest[0..($n - 1)]) }
  }
  if ($model) {
    for ($i = 0; $i -lt [Math]::Min($rest.Count, $model.segs.Count); $i++) { if (-not $model.segs[$i].StartsWith('<')) { $rest[$i] = $model.segs[$i] } }
  }
  $type = ''; $values = $null
  if ($entry) { $type = $entry.type; $values = $entry.values }
  elseif ($kids.Count) { $type = $(if ($file -eq 'defaults' -and $rest.Count -eq 2 -and $rest[0] -eq 'teams') { '' } else { 'group' }) }

  $open = $(if ($entry -or $kids.Count) { '' } else { Get-ConfigOpenKind $file $rest })
  if ($open -eq 'item') { $type = 'string' }
  $known = $entry -or $kids.Count -or $open
  if ($file -eq 'plans' -and $rest[0] -notin @('claude', 'codex', 'antigravity')) { throw "No vendor '$($rest[0])' (claude, codex or antigravity)." }
  if (-not $known) {
    if ($file -eq 'defaults' -and ((Find-ConfigEntry 'project' $rest) -or @(Get-ConfigChildren 'project' $rest).Count)) { throw "'$key' is a project setting: add -Project." }
    throw "No setting '$key'. See: relay config keys $($segs[0])"
  }

  # A team's own entries: only what the engine reads.
  $at = -1
  if ($file -eq 'defaults' -and $rest[0] -eq 'teams' -and $rest.Count -ge 3) {
    if ($rest[2] -notin @('roles', 'quality')) { throw "No setting '$key'. A team here has roles and quality." }
    $at = 2
  } elseif ($file -eq 'team') { $at = 0 }
  if ($at -ge 0) {
    if ($rest[$at] -ieq 'quality' -and $rest.Count -gt $at + 1 -and $rest[$at + 1] -ieq 'escalate') { throw "'$key' would be ignored: only quality.escalate (relay-defaults.json) is read. Set that one." }
    if ($rest[$at] -ieq 'roles' -and $rest.Count -gt $at + 2 -and $rest[$at + 1].StartsWith('[')) {
      $field = $rest[$at + 2].ToLower()
      if (-not $script:configRoleFields.ContainsKey($field)) { throw "A role has no field '$field' (use $(@($script:configRoleFields.Keys | Sort-Object) -join ', '))." }
      $rest[$at + 2] = $field
      if ($rest.Count -eq $at + 3) { $type = $script:configRoleFields[$field] }
    }
  }
  # Role maps keep a dotted role name ("tester.recheck") as one property.
  $join = -1
  $dotted = $rest -join '.'
  if ($dotted -match '^(selection\.profiles\.|selection\.kinds\.|selection\.risk\.)' -and $file -eq 'defaults') { $join = 3 }
  elseif ($file -eq 'project' -and $rest[0] -eq 'profiles') { $join = 2 }
  elseif ($file -eq 'team' -and $rest[0] -eq 'models') { $join = 1 }

  $shown = $(switch ($file) { 'plans' { "plans.$($rest -join '.')" } 'team' { "team.$name.$($rest -join '.')" } default { $rest -join '.' } })
  $shown = $shown -replace '\.\[', '['
  return @{ target = $target; segs = $rest; key = $shown; type = $type; values = $values; join = $join; project = ($file -eq 'project') }
}

# relay-defaults.json teams.<name> has two forms (a role list, or { roles?, quality? }): where the key is in this one.
# @{ text (maybe rewritten to the object form); segs }
function Resolve-ConfigTeamPath([string]$text, [string[]]$segs, [bool]$removing) {
  $out = @{ text = $text; segs = $segs }
  if ($segs.Count -lt 3 -or $segs[0] -ne 'teams') { return $out }
  $spot = Find-ConfigSpot (Read-ConfigJsonTree $text) @($segs[0], $segs[1])
  $entry = $(if ($spot.found) { $spot.node } else { $null })
  $asList = ($entry -and $entry.type -eq 'array')
  if ($entry -and $entry.type -eq 'object' -and (Find-ConfigProp $entry 'role') -ge 0) { throw "teams.$($segs[1]) is a single role object: write it as a list first (set teams.$($segs[1]) <JSON>)." }
  if ($segs[2] -eq 'roles') {
    if ($asList) { $out.segs = @(@($segs[0], $segs[1]) + @($segs | Select-Object -Skip 3)); return $out }
    $has = ($entry -and (Find-ConfigProp $entry 'roles') -ge 0)
    if (-not $has -and $segs.Count -gt 3 -and -not $removing) {
      $inPack = ("team.$($segs[1])." + (@($segs | Select-Object -Skip 2) -join '.')) -replace '\.\[', '['
      throw "relay-defaults.json teams.$($segs[1]) has no roles of its own (they come from its pack): change the pack ($inPack), or set the whole list first: teams.$($segs[1]).roles <JSON>."
    }
  } elseif ($asList -and -not $removing) {
    # The list moves under "roles" as it is, so a quality map can stand beside it.
    $out.text = $text.Substring(0, $entry.start) + '{ "roles": ' + $text.Substring($entry.start, $entry.end - $entry.start) + ' }' + $text.Substring($entry.end)
  }
  return $out
}

# ---------- the files' bytes ----------
# @{ exists; bytes; text (without BOM); nl }
function Read-ConfigBytes([string]$path) {
  $r = @{ exists = $false; bytes = [byte[]]@(); text = ''; nl = "`r`n" }
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $r }
  $r.exists = $true
  $r.bytes = [IO.File]::ReadAllBytes($path)
  $r.text = ConvertFrom-ConfigBytes $r.bytes $path
  if ($r.text.Contains("`n") -and -not $r.text.Contains("`r`n")) { $r.nl = "`n" }
  return $r
}
function ConvertFrom-ConfigBytes([byte[]]$bytes, [string]$path) {
  if (-not $bytes.Length) { return '' }
  if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { throw "$path is UTF-16: save it as UTF-8 first." }
  $skip = 0
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $skip = 3 }
  $strict = New-Object System.Text.UTF8Encoding($false, $true)
  try { return $strict.GetString($bytes, $skip, $bytes.Length - $skip) }
  catch { throw "$path is not UTF-8: save it as UTF-8 first." }
}
function Test-ConfigSameBytes($a, $b) {
  if ($a.Length -ne $b.Length) { return $false }
  return [Convert]::ToBase64String([byte[]]$a) -ceq [Convert]::ToBase64String([byte[]]$b)
}

# A whole new file or none of it: a temp file beside it, then one replace. Retries while a reader holds the file.
function Write-ConfigBytes([string]$path, [byte[]]$bytes) {
  $tmp = "$path.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
  [IO.File]::WriteAllBytes($tmp, $bytes)
  try {
    for ($i = 0; ; $i++) {
      try {
        if (Test-Path -LiteralPath $path) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
        return
      } catch { if ($i -ge 9) { throw }; Start-Sleep -Milliseconds 200 }
    }
  } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

# ---------- backups and the log ----------
function Get-ConfigBackupDir($ctx) { return (Join-Path $ctx.home 'usage\config-backups') }

# This file's backups, oldest first.
function Get-ConfigBackups($ctx, [string]$tag) {
  $dir = Get-ConfigBackupDir $ctx
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return }
  $re = '^' + [regex]::Escape($tag) + '-(\d{8}-\d{6})(?:-(\d+))?\.json$'
  $rows = foreach ($f in @(Get-ChildItem -LiteralPath $dir -File)) {
    $m = [regex]::Match($f.Name, $re)
    if ($m.Success) { [pscustomobject]@{ path = $f.FullName; stamp = $m.Groups[1].Value; seq = $(if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { 1 }) } }
  }
  @($rows | Sort-Object stamp, seq)
}

function Save-ConfigBackup($ctx, [string]$tag, [byte[]]$bytes) {
  $dir = Get-ConfigBackupDir $ctx
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
  $same = @(Get-ConfigBackups $ctx $tag | Where-Object { $_.stamp -ge $stamp })
  $name = "$tag-$stamp.json"
  # A second write in the same second (or a clock that went back) still sorts after the newest one.
  if ($same.Count) { $name = "$tag-$($same[-1].stamp)-$($same[-1].seq + 1).json" }
  $path = Join-Path $dir $name
  [IO.File]::WriteAllBytes($path, $bytes)
  return $path
}

function Remove-OldConfigBackups($ctx, [string]$tag) {
  $all = @(Get-ConfigBackups $ctx $tag)
  for ($i = 0; $i -lt $all.Count - $script:configKeepBackups; $i++) { Remove-Item -LiteralPath $all[$i].path -Force -ErrorAction SilentlyContinue }
}

function Add-ConfigLog($ctx, $plan, [string]$backup) {
  $fields = @(
    '"time":' + (ConvertTo-ConfigString (Get-Date).ToString('o'))
    '"action":' + (ConvertTo-ConfigString $plan.action)
    '"file":' + (ConvertTo-ConfigString $plan.target.path)
    '"key":' + (ConvertTo-ConfigString $plan.key)
    '"old":' + $(if ($null -eq $plan.old) { 'null' } else { $plan.old })
    '"new":' + $(if ($null -eq $plan.new) { 'null' } else { $plan.new })
    '"backup":' + (ConvertTo-ConfigString $backup)
  )
  $path = Join-Path $ctx.home 'usage\config-log.jsonl'
  [IO.File]::AppendAllText($path, '{' + ($fields -join ',') + "}`n", (New-Object System.Text.UTF8Encoding($false)))
}

# ---------- diff ----------
# Unified-style lines for old -> new, with two lines around each change; unchanged long lines are cut.
function Get-ConfigDiff([string]$old, [string]$new, [string]$label, [string]$oldIs = 'now', [string]$newIs = 'after') {
  $a = @(); $b = @()
  if ($old) { $a = @($old -split "`r?`n"); if ($a[-1] -eq '') { $a = @($a | Select-Object -First ($a.Count - 1)) } }
  if ($new) { $b = @($new -split "`r?`n"); if ($b[-1] -eq '') { $b = @($b | Select-Object -First ($b.Count - 1)) } }
  $p = 0
  while ($p -lt $a.Count -and $p -lt $b.Count -and $a[$p] -ceq $b[$p]) { $p++ }
  $s = 0
  while ($s -lt $a.Count - $p -and $s -lt $b.Count - $p -and $a[$a.Count - 1 - $s] -ceq $b[$b.Count - 1 - $s]) { $s++ }
  $n = $a.Count - $p - $s; $m = $b.Count - $p - $s
  if (-not $n -and -not $m) { return }

  # The middle part, matched line by line (longest common subsequence), unless it is too big to be worth it.
  $ops = New-Object System.Collections.ArrayList
  for ($i = 0; $i -lt $p; $i++) { [void]$ops.Add(@{ t = ' '; s = $a[$i] }) }
  if ([long]$n * $m -le 1000000) {
    $w = $m + 1
    $len = New-Object 'int[]' (($n + 1) * $w)
    for ($i = $n - 1; $i -ge 0; $i--) {
      for ($j = $m - 1; $j -ge 0; $j--) {
        $len[$i * $w + $j] = if ($a[$p + $i] -ceq $b[$p + $j]) { $len[($i + 1) * $w + $j + 1] + 1 } else { [Math]::Max($len[($i + 1) * $w + $j], $len[$i * $w + $j + 1]) }
      }
    }
    $i = 0; $j = 0
    while ($i -lt $n -or $j -lt $m) {
      if ($i -lt $n -and $j -lt $m -and $a[$p + $i] -ceq $b[$p + $j]) { [void]$ops.Add(@{ t = ' '; s = $a[$p + $i] }); $i++; $j++ }
      elseif ($i -lt $n -and ($j -ge $m -or $len[($i + 1) * $w + $j] -ge $len[$i * $w + $j + 1])) { [void]$ops.Add(@{ t = '-'; s = $a[$p + $i] }); $i++ }
      else { [void]$ops.Add(@{ t = '+'; s = $b[$p + $j] }); $j++ }
    }
  } else {
    for ($i = 0; $i -lt $n; $i++) { [void]$ops.Add(@{ t = '-'; s = $a[$p + $i] }) }
    for ($j = 0; $j -lt $m; $j++) { [void]$ops.Add(@{ t = '+'; s = $b[$p + $j] }) }
  }
  for ($i = $a.Count - $s; $i -lt $a.Count; $i++) { [void]$ops.Add(@{ t = ' '; s = $a[$i] }) }

  $out = @("--- $label ($oldIs)", "+++ $label ($newIs)")
  $changed = @(); for ($i = 0; $i -lt $ops.Count; $i++) { if ($ops[$i].t -ne ' ') { $changed += $i } }
  $k = 0
  while ($k -lt $changed.Count) {
    $first = [Math]::Max(0, $changed[$k] - 2)
    while ($k + 1 -lt $changed.Count -and $changed[$k + 1] - $changed[$k] -le 5) { $k++ }
    $last = [Math]::Min($ops.Count - 1, $changed[$k] + 2)
    $k++
    $oldAt = 1; $newAt = 1
    for ($i = 0; $i -lt $first; $i++) { if ($ops[$i].t -ne '+') { $oldAt++ }; if ($ops[$i].t -ne '-') { $newAt++ } }
    $oldN = 0; $newN = 0
    for ($i = $first; $i -le $last; $i++) { if ($ops[$i].t -ne '+') { $oldN++ }; if ($ops[$i].t -ne '-') { $newN++ } }
    $out += "@@ -$oldAt,$oldN +$newAt,$newN @@"
    for ($i = $first; $i -le $last; $i++) {
      $line = [string]$ops[$i].s
      if ($ops[$i].t -eq ' ' -and $line.Length -gt 150) { $line = $line.Substring(0, 150) + ' ...' }
      $out += $ops[$i].t + $line
    }
  }
  return $out
}

# ---------- checking the new file ----------
# The T-038 validators on this text, in a temp folder: @{ errors; warnings; path (the temp copy) ; dir }.
function Test-ConfigCandidate($ctx, $target, [string]$text) {
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('relay-config-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  if ($target.kind -eq 'team') {
    # A pack is checked as a folder: its own name, with the rest of it beside the new team.json.
    $copy = Join-Path $dir $target.name
    Copy-Item -LiteralPath $target.pack.dir -Destination $copy -Recurse
    $file = Join-Path $copy 'team.json'
    [IO.File]::WriteAllText($file, $text, $utf8)
    $r = Test-ConfigPack $copy
    $own = "$($target.name)/team.json:"
    return @{ errors = @($r.errors | Where-Object { $_.StartsWith($own) }); warnings = @($r.warnings | Where-Object { $_.StartsWith($own) }); path = $file; dir = $dir }
  }
  $file = Join-Path $dir (Split-Path $target.path -Leaf)
  [IO.File]::WriteAllText($file, $text, $utf8)
  $r = Test-ConfigFileOf $ctx $target.kind $file
  return @{ errors = @($r.errors); warnings = @($r.warnings); path = $file; dir = $dir }
}

# What the relay would use after the change, when that is worth saying.
function Get-ConfigAfterNotes($ctx, $spec, [string]$tempFile, $newNode) {
  if ($spec.target.kind -eq 'team') {
    $d = (Read-ConfigFile (Get-ConfigPath $ctx 'defaults')).json
    if ((Get-ConfigTeam $ctx $d $spec.target.name).shadowed) { "a relay takes this team's roles from relay-defaults.json (teams.$($spec.target.name)), so it does not use this pack's roles or quality" }
    return
  }
  $after = @{ home = $ctx.home; folder = $ctx.folder; files = @{ $spec.target.kind = $tempFile } }
  try { $r = Get-ConfigValue $after $spec.key -Project:$spec.project } catch { return }
  $scalar = ($newNode -and $newNode.type -in @('string', 'number', 'bool'))
  $want = if (-not $scalar) { $null } elseif ($newNode.type -eq 'string') { $newNode.value } else { $newNode.raw }
  $differs = $scalar -and (Format-ConfigValue $r.value) -ine [string]$want
  if ($differs -and $newNode.type -eq 'number') { $differs = -not ($r.value -is [ValueType] -and [double]$r.value -eq [double]::Parse($want, [Globalization.CultureInfo]::InvariantCulture)) }
  if (-not $newNode -or $differs) {
    $shown = Format-ConfigValue $r.value
    if ($shown.Length -gt 160) { $shown = $shown.Substring(0, 160) + " ... (relay config get $($spec.key)$(if ($spec.project) { ' -Project' }))" }
    "in use after this: $shown (from: $($r.source))"
  }
  foreach ($note in $r.notes) { $note }
}

# ---------- plans: what would be written ----------
# A plan: @{ action; target; key; read (the file as it is); newBytes ($null = remove the file); old; new (JSON text);
# diff; errors; warnings; notes; nothing (why there is nothing to write) }.
function New-ConfigPlan([string]$action, $target, [string]$key) {
  return @{ action = $action; target = $target; key = $key; read = $null; newBytes = $null; old = $null; new = $null; diff = @(); errors = @(); warnings = @(); notes = @(); nothing = '' }
}

# set ($valueText) or unset ($valueText $null).
function Get-ConfigSetPlan($ctx, [string]$key, $valueText, [switch]$Project) {
  $spec = Get-ConfigWriteSpec $ctx $key -Project:$Project
  $removing = ($null -eq $valueText)
  $target = $spec.target
  $plan = New-ConfigPlan $(if ($removing) { 'unset' } else { 'set' }) $target $spec.key
  $read = Read-ConfigBytes $target.path
  $plan.read = $read
  if ($removing -and -not $read.exists) { $plan.nothing = "$($target.label) is not there: '$($spec.key)' is not set."; return $plan }
  $text = $(if ($read.exists) { $read.text } else { "{}$($read.nl)" })
  try { $tree = Read-ConfigJsonTree $text } catch { throw "$($target.label) can't be changed: $($_.Exception.Message). Fix it by hand, or: relay config undo" }

  $value = $null
  if (-not $removing) { $value = ConvertTo-ConfigNewNode $spec.type ([string]$valueText) $spec.key $spec.values }
  [string[]]$segs = $spec.segs
  $join = $spec.join
  if ($target.kind -eq 'defaults') {
    $t = Resolve-ConfigTeamPath $text $segs $removing
    $segs = $t.segs
    if ($t.text -cne $text) { $text = $t.text; $tree = Read-ConfigJsonTree $text }
  }
  $spot = Find-ConfigSpot $tree $segs $join
  if ($spot.found) { $plan.old = Format-ConfigNodeCompact $spot.node }
  if (-not $removing -and $spot.found) { Copy-ConfigHelp $spot.node $value }
  if (-not $removing) { $plan.new = Format-ConfigNodeCompact $value }
  if ($removing -and -not $spot.found) { $plan.nothing = "'$($spec.key)' is not set in $($target.label): nothing to remove."; return $plan }
  if (-not $removing -and $spot.found -and $plan.old -ceq $plan.new) { $plan.nothing = "'$($spec.key)' is already $($plan.new) in $($target.label): nothing to change."; return $plan }

  $newText = Edit-ConfigText $text $segs $value $read.nl $join
  $null = Read-ConfigJsonTree $newText   # never write something that can't be read back
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $plan.newBytes = $utf8.GetBytes($newText)
  $plan.diff = @(Get-ConfigDiff $read.text $newText $target.label)

  $before = @{ errors = @(); warnings = @(); dir = '' }
  if ($read.exists) { $before = Test-ConfigCandidate $ctx $target $read.text }
  $after = Test-ConfigCandidate $ctx $target $newText
  try {
    $plan.errors = @($after.errors)
    $plan.warnings = @($after.warnings | Where-Object { $before.warnings -cnotcontains $_ })
    if (-not $removing) { $plan.errors += @($plan.warnings | Where-Object { $_ -match $script:configIgnoredWarning } | ForEach-Object { "$_ (the relay would ignore it)" }) }
    if ($plan.errors.Count -and -not @($plan.errors | Where-Object { $before.errors -cnotcontains $_ }).Count) {
      $plan.notes += 'these errors were in the file before this change: fix them first (or set the broken value itself)'
    }
    if (-not $plan.errors.Count) { $plan.notes += @(Get-ConfigAfterNotes $ctx $spec $after.path $value) }
    # D-036: say plainly what a yes would allow, whoever is asking.
    if (-not $plan.errors.Count -and $target.kind -eq 'defaults' -and ($spec.key -match '^permissions\b|^overnight(\.skipPermissions)?$')) {
      $plan.notes += 'this setting decides whether agents run WITHOUT permission checks: say yes only if you mean that'
    }
  } finally {
    foreach ($d in @($before.dir, $after.dir)) { if ($d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue } }
  }
  return $plan
}

# The newest backup of a target: @{ path; bytes; text } or $null.
function Get-ConfigNewestBackup($ctx, $target) {
  $all = @(Get-ConfigBackups $ctx $target.tag)
  if (-not $all.Count) { return $null }
  $path = $all[-1].path
  $bytes = [IO.File]::ReadAllBytes($path)
  return @{ path = $path; bytes = $bytes; text = (ConvertFrom-ConfigBytes $bytes $path) }
}

# undo: put the newest backup back.
function Get-ConfigUndoPlan($ctx, [string]$what, [switch]$Project) {
  $target = Get-ConfigWriteTarget $ctx $what -Project:$Project
  $plan = New-ConfigPlan 'undo' $target '(undo)'
  $plan.read = Read-ConfigBytes $target.path
  $b = Get-ConfigNewestBackup $ctx $target
  if (-not $b) { $plan.nothing = "No backup of $($target.label) yet: nothing was changed through relay config."; return $plan }
  $plan.backupUsed = $b.path
  if ($b.bytes.Length) { $plan.newBytes = $b.bytes }   # an empty backup: there was no file then
  if (($plan.read.exists -and $b.bytes.Length -and (Test-ConfigSameBytes $plan.read.bytes $b.bytes)) -or (-not $plan.read.exists -and -not $b.bytes.Length)) {
    $plan.nothing = "$($target.label) is the same as its newest backup: nothing to undo."; return $plan
  }
  $plan.diff = @(Get-ConfigDiff $plan.read.text $b.text $target.label)
  if (-not $plan.diff.Count) { $plan.notes += 'only line endings, a byte order mark or the last newline differ' }
  if (-not $b.bytes.Length) { $plan.notes += "the file did not exist then: it will be removed" }
  else {
    $r = Test-ConfigCandidate $ctx $target $b.text
    $plan.warnings = @($r.errors | ForEach-Object { "the restored file has an error: $_" })
    Remove-Item -LiteralPath $r.dir -Recurse -Force -ErrorAction SilentlyContinue
  }
  return $plan
}

# Back up, write, log, prune. Refuses when the file is no longer what the diff was made from.
function Save-ConfigPlan($ctx, $plan) {
  $path = $plan.target.path
  $mutex = New-Object System.Threading.Mutex($false, 'Local\ai-relay-config-write')
  $held = $false
  try {
    try { $held = $mutex.WaitOne(10000) } catch [System.Threading.AbandonedMutexException] { $held = $true }
    if (-not $held) { throw 'Another relay config change is being written: try again.' }
    $now = Read-ConfigBytes $path
    if ($now.exists -ne $plan.read.exists -or ($now.exists -and -not (Test-ConfigSameBytes $now.bytes $plan.read.bytes))) {
      throw "$($plan.target.label) changed while you were looking at the diff: nothing was written. Run the command again."
    }
    $backup = Save-ConfigBackup $ctx $plan.target.tag $now.bytes
    try {
      if ($null -eq $plan.newBytes) { if ($now.exists) { Remove-Item -LiteralPath $path -Force } }
      else { Write-ConfigBytes $path $plan.newBytes }
    } catch {
      Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue
      throw "Could not write ${path}: $($_.Exception.Message)"
    }
    Add-ConfigLog $ctx $plan $backup
    Remove-OldConfigBackups $ctx $plan.target.tag
    return $backup
  } finally {
    if ($held) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
  }
}

# ---------- the question ----------
# $null = nobody can be asked (input is redirected, or the host has no prompt). Tests set $script:configAsk.
function Read-ConfigAnswer([string]$question) {
  if ($script:configAsk) { return (& $script:configAsk $question) }
  try {
    if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected) { return $null }
    return (Read-Host $question)
  } catch { return $null }
}

function Write-ConfigDiffLines($lines) {
  foreach ($l in $lines) {
    if ($l.StartsWith('+')) { Write-Host $l -ForegroundColor Green }
    elseif ($l.StartsWith('-')) { Write-Host $l -ForegroundColor Red }
    else { Write-Host $l }
  }
}

function Write-ConfigPlanText($plan) {
  Write-Host $plan.target.path
  Write-ConfigDiffLines $plan.diff
  foreach ($w in $plan.warnings) { Write-Host "warn  $w" -ForegroundColor Yellow }
  foreach ($n in $plan.notes) { Write-Host "note: $n" }
}

function ConvertTo-ConfigPlanJson($plan, [bool]$applied, [string]$backup) {
  $value = { param($json) if ($null -eq $json) { return $null }; $o = ('{"v":' + $json + '}') | ConvertFrom-Json; return ,$o.v }
  $o = [ordered]@{
    action = $plan.action; key = $plan.key; file = $plan.target.path
    changed = (-not $plan.nothing); applied = $applied
    old = (& $value $plan.old); new = (& $value $plan.new)
    diff = @($plan.diff); errors = @($plan.errors); warnings = @($plan.warnings); notes = @($plan.notes) + @($plan.nothing | Where-Object { $_ })
    backup = $backup
  }
  return (ConvertTo-ConfigAsciiJson (ConvertTo-Json -InputObject $o -Depth 12 -Compress))
}

# -Json when the command is refused before there is a plan (unknown key, bad value, built-in pack): the caller still
# gets one object on stdout, with the reason in errors (T-009, from the T-039 review).
function ConvertTo-ConfigRefusalJson([string]$action, [string]$key, [string]$why) {
  $o = [ordered]@{
    action = $action; key = $key; file = ''; changed = $false; applied = $false; old = $null; new = $null
    diff = @(); errors = @($why); warnings = @(); notes = @(); backup = ''
  }
  return (ConvertTo-ConfigAsciiJson (ConvertTo-Json -InputObject $o -Depth 4 -Compress))
}

# set | unset | diff | undo. Exit code: 0 written (or nothing to change), 1 refused, 2 not applied (no, or a dry run).
function Invoke-ConfigWriteCommand {
  param($ctx, [string]$verb, [string]$arg, $value, [switch]$Project, [switch]$Yes, [switch]$Json)
  # What the last change did: the newest backup against the file as it is now.
  if ($verb -eq 'diff') {
    $target = Get-ConfigWriteTarget $ctx $arg -Project:$Project
    $b = Get-ConfigNewestBackup $ctx $target
    $lines = @()
    if ($b) { $lines = @(Get-ConfigDiff $b.text (Read-ConfigBytes $target.path).text $target.label 'before' 'now') }
    if ($Json) { [Console]::Out.WriteLine((ConvertTo-ConfigAsciiJson (ConvertTo-Json -InputObject ([ordered]@{ action = 'diff'; file = $target.path; backup = $(if ($b) { $b.path } else { '' }); diff = $lines }) -Compress))); return 0 }
    if (-not $b) { Write-Host "No backup of $($target.label) yet: nothing was changed through relay config."; return 0 }
    if (-not $lines.Count) { Write-Host "No difference between $($target.label) and its newest backup."; return 0 }
    Write-Host "$($target.path)  (since the backup $(Split-Path $b.path -Leaf))"
    Write-ConfigDiffLines $lines
    return 0
  }

  $plan = if ($verb -eq 'undo') { Get-ConfigUndoPlan $ctx $arg -Project:$Project } else { Get-ConfigSetPlan $ctx $arg $value -Project:$Project }
  if ($plan.nothing) {
    if ($Json) { [Console]::Out.WriteLine((ConvertTo-ConfigPlanJson $plan $false '')) } else { Write-Host $plan.nothing }
    return 0
  }
  if ($plan.errors.Count) {
    if ($Json) { $plan.diff = @(); [Console]::Out.WriteLine((ConvertTo-ConfigPlanJson $plan $false '')); return 1 }
    foreach ($e in $plan.errors) { Write-Host "ERROR $e" -ForegroundColor Red }
    foreach ($n in $plan.notes) { Write-Host "note: $n" }
    Write-Host "Nothing was written." -ForegroundColor Red
    return 1
  }
  if (-not $Json) { Write-ConfigPlanText $plan }
  if (-not $Yes) {
    $answer = $null
    if (-not $Json) { $answer = Read-ConfigAnswer 'Apply? y/n' }
    if ($null -eq $answer) {
      if ($Json) { [Console]::Out.WriteLine((ConvertTo-ConfigPlanJson $plan $false '')) }
      else { Write-Host 'Nothing was written: this was a dry run (nobody to ask). Show the diff to the user; after their yes, run it again with -Yes.' -ForegroundColor Yellow }
      return 2
    }
    if (([string]$answer).Trim() -notin @('y', 'yes')) { Write-Host 'Nothing was written.'; return 2 }
  }
  $backup = Save-ConfigPlan $ctx $plan
  if ($Json) { [Console]::Out.WriteLine((ConvertTo-ConfigPlanJson $plan $true $backup)) }
  else {
    Write-Host "Written. Backup: $backup" -ForegroundColor Green
    Write-Host "Take it back with: relay config undo$(switch ($plan.target.kind) { 'plans' { ' plans' } 'project' { ' -Project' } 'team' { " $($plan.target.name)" } default { '' } })"
  }
  return 0
}
