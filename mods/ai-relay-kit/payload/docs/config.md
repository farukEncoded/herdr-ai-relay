# relay config: read, check and change every setting (D-046)

`relay config` answers three questions: which settings exist, what a setting's value is right now and where it comes
from, and whether the settings files are in order. It is also the **one safe way to change a setting**: the change is
checked, shown as a diff, confirmed and backed up, and it can be undone. `keys`, `get`, `validate` and `diff` only
read; `set`, `unset` and `undo` write. None of them starts a relay.

```powershell
relay config keys                     # every setting: key, type, default, what it does, grouped by file
relay config keys quality             # only the ones whose name or help has "quality"
relay config get overnight.until      # the value and where it comes from
relay config get deny -Project        # a setting of this project
relay config validate                 # check the settings files; exit code 1 when something is wrong
relay config set quality.escalate false   # change a setting: shows the diff, asks, backs up
relay config diff                     # what the last change did
relay config undo                     # put it back
```

## Where settings live

| Keys | File | Notes |
|---|---|---|
| (no prefix) | `relay-defaults.json` next to `ai-relay.ps1` | your defaults for this computer |
| (no prefix) with `-Project` | `<project>\.ai\relay-profile.json` | one project; `-Folder X` names it, else the current folder |
| `team.<name>.*` | that team pack's `team.json` | the project's pack, then yours (`~\.agents\teams`), then built in; built-in packs are read only |
| `plans.*` | `subscriptions.json` next to `ai-relay.ps1` | your AI plans (`docs/model-selection.md` 5c) |

A project profile and a team pack are files of their own, so the same short key can mean two things:
`quality.default` is this computer's level, `team.video.quality.default` the video team's.

## Keys

Keys are the names in the JSON, joined with dots: `overnight.until`, `selection.budget.runCapUsd`,
`plans.claude.plan`. A list entry takes an index that starts at 0: `teams.coding.roles[1].agent`. A name that holds a
dot of its own is found too: `selection.profiles.content-site.tester.recheck`.

A key can also name a group (`overnight`, `selection.budget`, `plans`): you get every setting in it, the documented
defaults with your values over them.

## get

```
> relay config get overnight.maxCycles
overnight.maxCycles = 3
  from: relay-defaults.json
  file: C:\Users\you\.agents\protocol\relay-defaults.json
```

`value` is what the relay really uses. `from` says who decides it:

| from | Meaning |
|---|---|
| `built-in default` | no file sets it; `file` is where you would |
| `relay-defaults.json` | your defaults |
| `project profile` | `.ai/relay-profile.json` |
| `team pack` | a team's `team.json` |
| `subscriptions.json` | your plans |

Extra lines appear only when they matter:

- `in the file:` the file holds something else than the value in use. Examples: a Quality level the relay does not
  know (the default is used), or your `relay-defaults.json` team entry winning over the pack's own value.
- `note:` the value has a problem, the key is not in the catalog, the pack is read only, or the value was taken from
  the setting behind it. With `-Project`, an unset `budget.runCapUsd`, `budget.stageCapUsd`, `default` or `fallback`
  shows the computer-wide setting the relay uses instead. So does a value the relay skips: an empty `default` (`""`),
  an empty `fallback` list (`[]`), or a `budget` that is not a group (`null`; `validate` reports that one). A
  `fallback` of `null` or `""` is different: the relay reads it as a list with no agent, so nobody takes a stage over.

`teams.<name>.*` answers for the team as a relay would load it:
- the roles: `relay-defaults.json` `teams.<name>` when it has roles, else the pack's, else (coding) the built-in team.
  The list is shown as the file has it, not filled in: a role without `agent` runs with claude, one without `kind`
  gets the kind its name implies (`docs/teams.md`). Asking for such a field (`teams.coding.roles[1].once`) gives the
  value the relay uses, `from: built-in default`, with a note that the file leaves it out.
- the old top-level `roles` map (role -> agent, coding team only) sets those roles' agents over any of these lists:
  `teams.coding.roles[1].agent` then says `from: relay-defaults.json` with a note. `team.coding.roles...` (the pack
  file) keeps the file's value and notes the map.
- Quality: the pack's `quality` counts only when the relay takes the pack's roles. When `relay-defaults.json` has the
  team's roles, the pack is not used at all: its quality is shown as `in the file:` with a note, and a pack that is
  broken does not stop `get` (a note says so). A pack the relay uses and would refuse gets a note too.
- `escalate` in a team's `quality` does nothing: only the top-level `quality.escalate` is read. `teams.<name>.quality`
  shows that value, with the team's own as `in the file:` and a note.

`-Json` prints one object: `{ "key", "value", "source", "file" }`, plus `raw` (what the file holds, when it differs),
`notes` and `readOnly` when there is something to say. A key that does not exist exits with code 1.

## validate

```powershell
relay config validate                 # relay-defaults.json, subscriptions.json, this project's profile, every pack
relay config validate defaults        # or: plans, profile, a team's name, or the path of such a file or pack
relay config validate -Project        # only this project's profile
```

Each problem is one line, `file:key: message`:

```
ERROR relay-defaults.json:overnight.until: 'soon': use a time such as 08:00, or done
warn  relay-defaults.json:overnight.untill: not in the catalog
```

**Errors** (exit code 1): the file is not JSON, a value has the wrong type, an unknown Quality level, agent, effort or
plan model, a chain that can't be read, a team whose roles break the rules (`docs/teams.md`), a pack that
`relay team validate` rejects, or a `deny` / `fallback` of the wrong shape.

**Warnings** (exit code stays 0): a key that is not in the catalog (old and newer files keep working; check the
spelling), a team or profile name that nothing defines, an unknown plan vendor or usage window.

A file that is not there is fine: the built-in defaults apply.

## set and unset

```powershell
relay config set maxRounds 2
relay config set overnight.until 08:00
relay config set teams.coding.roles[1].agent codex
relay config set deny.codex true -Project          # this project's .ai/relay-profile.json
relay config set plans.claude.relayCapPercent 80   # subscriptions.json
relay config set fallback.agents -ValueFile list.json
relay config unset overnight.until                 # take it out of the file; the default applies again
```

What happens, in order:

1. The value is read as the key's type (`relay config keys` shows it): true/false, a number, a text, or JSON for lists
   and groups. An unknown key is refused.
2. The change is made in the file's own text. Everything else stays byte for byte: key order, spacing, line endings,
   `_help` and `_doc` texts (also when you replace a whole group). The file is written as UTF-8 without a BOM.
3. The whole new file is checked as `validate` checks it. On an error nothing is written and the exit code is 1. So is
   a change the relay would not read (a misspelled key inside a map, a team's own `quality.escalate`). A file that
   already has errors must be set right first: set the broken value itself.
4. The diff is printed. When the value written would not be the one in use (an old `roles` map over a team's agents,
   a project setting), a note says so.
5. `Apply? y/n`. Only `y` or `yes` writes. When nobody can be asked (input is redirected, as for a script or most
   agent tools) it is a **dry run**: nothing is written.
6. The old file is copied to `usage\config-backups\<file>-<yyyyMMdd-HHmmss>.json` (the newest 50 per file are kept),
   the new one replaces it in one step, and a line goes to `usage\config-log.jsonl` (time, action, file, key, old,
   new, backup). If the file changed while you were reading the diff, nothing is written: run the command again.

| Exit code | Meaning |
|---|---|
| 0 | written, or there was nothing to change |
| 1 | refused: unknown key, bad value, validation error |
| 2 | not applied: you answered no, or it was a dry run |

**`-Yes` writes without asking. It is only for after the user has seen that diff and said yes.** An agent first runs
the command without `-Yes`, shows the user the diff it prints, and runs it again with `-Yes` only on their yes. Never
add `-Yes` to a first run, and never treat an earlier yes as covering another change.

Notes:

- A key in a map may be new (`selection.profiles.mine.executor`, `deny.antigravity`): missing groups are made.
- A list entry is changed by index (`teams.coding.roles[1].agent`). To add or remove roles, set the whole list.
- `relay-defaults.json` has two forms for a team. Setting `teams.coding.quality.default` on a list moves the list
  under `"roles"` unchanged and puts `"quality"` beside it.
- `teams.<name>.roles[i].x` needs that list in `relay-defaults.json`. A team whose roles come from its pack is changed
  in the pack (`team.<name>.roles[i].x`; where the pack's `models` name the role, or have `*`, they pick its agent:
  `team.<name>.models.<role>`). Setting the whole list `teams.<name>.roles` instead makes it a relay-defaults team,
  without the pack's `models` and charter.
- Built-in packs are read only: `relay team new <name> -From <name>` makes your copy, which `set` can change. Its
  CHARTER.md and GUIDE.md are TODO templates: copy the built-in's over them (`relay team validate <name>`).
- `-Json` prints one object and never asks (so without `-Yes` it is a dry run): `action`, `key`, `file`, `changed`,
  `applied`, `old`, `new`, `diff` (lines), `errors`, `warnings`, `notes`, `backup`. A command refused before there is a
  diff (unknown key, bad value, built-in pack) prints the same object with the reason in `errors` and exit code 1.
  Every `-Json` output of `config` writes non-ASCII characters as `\uXXXX`, so no code page can garble them.

An agent asked to change a setting follows [RELAY-AGENT.md](../RELAY-AGENT.md).

### Typing values

- Quote a value with spaces or commas: `relay config set effort "planner=high,executor=high"`. From PowerShell use
  `'"planner=high,executor=high"'` when the value has `|`, `&`, `<` or `>` (a model chain): `relay` is a `.cmd` file,
  and cmd reads those characters itself. It also fills in `%NAME%`, even inside quotes, and drops a `^` from an
  unquoted value: pass such a value with `-ValueFile`.
- JSON loses its quotes on a command line. Put it in a file and use `-ValueFile <path>` instead of the value.
- A folder for `-Folder` is written without a closing `\`.

## diff and undo

```powershell
relay config diff                 # relay-defaults.json against its newest backup
relay config diff plans           # defaults | plans | profile | the name of your team pack
relay config undo -Project        # put this project's profile back
```

`diff` shows what the last change did (and any edit made by hand since). `undo` restores the newest backup, byte for
byte, after showing the diff and asking as `set` does (`-Yes` under the same rule). It backs up the file it replaces,
so `undo` again re-applies the change: it is one step back and forth, not a history. Older versions are in
`usage\config-backups`; copy one back by hand if you need it. Undoing the change that made a file removes it.
`undo` also puts back a file that was broken by hand, as long as `relay config` backed it up before.

## What each part does

- `relay-defaults.json`: its `_help` texts, `docs/teams.md` (teams, Quality, reports, `stageResume` and `runResume`:
  what comes back after a reboot; `lanes`, `lanesRamFloorGB` and `lanesSpread`: tasks that run at once in git worktrees, "Lanes";
  `machines`: other computers Herdr can reach, a list set with `relay config set machines -ValueFile F`, read by
  `relay machine list|check`, see `docs/machines.md`; `overnight.reuseBranchHours`: a night run started on this night's
  `relay/overnight-*` branch (made less than that many hours ago, default 12; 0 = always a new branch) stays on it;
  `teamCheck` (`block` by default, `warn`, `off`): before a run starts work, the relay checks that this computer has what
  each team declares in its pack (`requires`, see `docs/team-authoring.md`; try it with `relay team check <team>`). With
  `block`, a plain run asks "Start anyway?", and a queued task of a team that misses something is blocked (by day you are
  asked first); `warn` says so and runs; `off` checks nothing;
  `stageTemp` (default true): a Claude stage's own temp folder, removed when the stage is over, see `docs/teams.md`, "A stage's own temp
  folder";
  `memoryWarnGB` (default 6; 0 = off) and `memoryWarnOtherRelays` (default true): the memory line a relay start prints when free
  memory is short or a relay of another project is running, see `docs/teams.md`, "Memory";
  `transientRetry` (`enabled`, `delaysMin`, `maxTries`, `resetAfterMin`, `text`): a stage whose agent stops on a temporary
  error is told to continue, see `docs/teams.md`, "Temporary errors", e.g.
  `relay config set transientRetry.delaysMin "[2,5,15]"`) and
  `docs/model-selection.md` (selection, fallback, budgets).
- `.ai/relay-profile.json`: `docs/model-selection.md` 0 and 5b.
- `subscriptions.json`: `docs/model-selection.md` 5c.
- `team.json`: `docs/teams.md`.

You can still edit a file by hand; run `relay config validate` after it.

## Tests

`tests/relay-config.tests.ps1`: the catalog against the engine (a setting the code reads must be listed), every
command on copies of the settings files under a fake home (a byte comparison for `set`), `bin\relay.cmd`, and that
the real settings files are never written.
