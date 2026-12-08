# relay guide: what a new user needs, step by step

```powershell
relay guide                      # in your project folder (or anywhere)
relay guide -Folder <project>    # for another folder
relay guide -Json                # only print the steps, for programs; changes nothing
```

Seven steps, one at a time. Each says what is fine, what is missing and the one thing to do. At each one: Enter =
next, `s` = skip, `q` = quit, `a` = do it. Doing it always asks first. A settings change goes through
[`relay config`](config.md): you see the diff, and only `y` writes. When nobody can answer (an agent's shell,
redirected input), all steps are printed and nothing is done.

## The steps and their states

| id | step | `ok` | `todo` | `info` / `skip` |
|---|---|---|---|---|
| `what` | What the relay is | | | always `info` |
| `agents` | Agents and tools | nothing missing that is needed | Herdr (`herdr-app`, `hc`) or Git is missing; no `claude`, `codex` or `agy`; or an agent your default team or your plans name is missing | |
| `plans` | Your plans | `subscriptions.json` reads and names a plan | no file, errors in it, or no plan in it | |
| `project` | This project | git, `.ai\` and `AGENTS.md` | one of them is missing (the first relay sets them up) | `skip`: no folder, your home, Desktop, Documents and the like, a drive root |
| `team` | Which team | the files fit your default team | the default team can't be loaded | `info`: another team fits better, or nothing to go by |
| `quality` | Quality | `quality.default` is set | it holds no level | `info`: the built-in `high` |
| `sample` | A first run | a relay has run on this PC (`usage\relays.json`) | none has | |

Which team the files suggest: video or audio files point to a team for video, campaign or marketing files and
folders to a marketing team, source code to coding; the team is the one whose `useWhen` fits. The guide looks three
folders deep and reads no file's contents.

A step that can't be checked (a settings file that is not JSON) says why and is `todo`; the others still run.

## The sample run

The `sample` step makes a throwaway project (`~\Projects\relay-sample`, or a name or folder you type) with a
`GOAL.md` (a one-page to-do list) and a `README.md`, shows the command, and starts it only after a `y`:

```powershell
relay -Folder "<sample>" -Goal "<goal>" -Team coding -Quality standard -MaxRounds 1
```

It never writes over a folder that holds something else, and `-Json` never creates or starts anything.

## -Json

One line: an array of the seven steps, always in the order above, non-ASCII characters as `\uXXXX`. The panel reads
it, so the names stay as they are. `ai-relay.ps1 -Guide -Json [-Folder X]` is the same call.

```json
[ { "id": "plans", "title": "Your plans", "state": "todo", "detail": "line\nline",
    "action": { "label": "Set your claude plan", "command": "relay config set plans.claude.plan <name>",
                "kind": "config", "key": "plans.claude.plan" } } ]
```

`state` is `ok`, `todo`, `info` or `skip`. `detail` is plain text, lines split by `\n`. `action` is `null` when there
is nothing to do; else `label`, `command` (what a person would type) and `kind`:

| kind | more fields | what it means |
|---|---|---|
| `open` | `path` | a document to read |
| `link` | `url` | a page to open (install instructions) |
| `copy` | `team`, `folder` (team step only) | a command the person runs; the guide never runs it |
| `check` | `args` | a read-only relay command, as words: `["config","validate","plans"]` or `["team","show","coding"]` |
| `config` | `key`, `choices` (when the values are fixed) | `relay config set <key> <value>`: dry run, show the diff, apply after a yes |
| `sample` | `folder`, `goal`, `team`, `quality` | make the sample project, then start it only after a yes |
