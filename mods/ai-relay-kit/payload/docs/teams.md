# Teams: packs, role kinds and capabilities (D-040, D-051)

Using a team (which one, how to start it, what you do): `docs/using-teams.md` and each pack's `GUIDE.md`.
Reading and checking any team, Quality or other setting: `relay config` (`docs/config.md`).
Asking an agent about the relay, or to make a team: what it does is in [RELAY-AGENT.md](../RELAY-AGENT.md), with
example conversations in [assistant-scripts.md](assistant-scripts.md).

A relay team is a list of roles, in order. Each role has a **job**, an **agent**, an **effort** and a **kind**;
every relay behaviour is keyed on the kind (and the role's `caps`), never on the role's name. That way a team whose
roles are named producer / cutter / editor / qc / director gets every feature the coding team has.

## Team packs

A team is a folder (a "pack") that you can copy, share and put in a project:

```
<name>/
  team.json     roles, optional models, skills, inputs, outputs, human gates
  CHARTER.md    for the agents: purpose, deliverables, rules
  GUIDE.md      for the person: when and how to use the team
  skills/<s>/   optional skills (SKILL.md + files), installed with 'relay team install <name>'
  templates/    optional files the person copies into a project
```

**Lookup, first hit wins:**

1. `relay-defaults.json` `teams.<name>` (your override; `relay team` and `relay explain` warn when it hides a pack)
2. the project's pack `<project>\.ai\teams\<name>\`
3. your pack `~\.agents\teams\<name>\`
4. the built-in pack `<protocol folder>\teams\<name>\`
5. `coding` only: the roles built into `ai-relay.ps1`

Folders starting with `_` or `.` are not teams (`teams\_template` is what `relay team new` copies).

### team.json

| key | | |
|---|---|---|
| `name` | required | the folder's name; lowercase letters, digits, `-` |
| `version` | required | `1.0.0` |
| `description` | required | one line, up to 160 characters |
| `roles` | required | the roles in order (below) |
| `useWhen`, `inputs`, `outputs`, `humanGates` | optional | lists of short texts |
| `models` | optional | role -> chain, e.g. `"editor": "claude:sonnet@high\|claude:opus@high"` |
| `skills` | optional | folder names under `skills\` |
| `studio` | optional | the team's working folder: `folders`, `files` (destination -> file in the pack), `tools` (below) |
| `protocol` | optional | the team protocol it follows: `rtp/1` (the default); a pack for a newer major (`rtp/2`) is refused (`docs/team-protocol.md`) |
| `engines` | optional | `{ "relay": ">=0.6.0" }`: the relay versions that can run it; outside the range the pack is refused (`relay --version`) |
| `license`, `repository`, `homepage`, `authors`, `keywords` | optional | where the pack comes from (`docs/team-authoring.md`, "Versions") |
| `provides`, `accepts`, `needs` | optional | what it does for other teams and what it may ask of them; declared and shown, nothing routes on them yet (`docs/team-protocol.md`, section 7) |
| `requires` | optional | the programs, env names, agents and OS it needs; `relay team check` looks (`docs/team-authoring.md`) |

**Studio.** For a team that works in a folder with its own tools:

```json
"studio": {
  "folders": ["inputs", "exports"],
  "files": { "AGENTS.md": "templates/studio-AGENTS.md" },
  "tools": ["tools/render.ps1"]
}
```

`relay team install <name> -Studio <folder>` makes the folders, copies each of `files` to its destination and each of
`tools` to the same path. Paths are relative (no `..`, nothing under `.git`, never a `.env`), and every named file
must be in the pack. A file there that differs (line endings don't count) is kept unless the person says yes or passes
`-Force`; the old copy goes to `~\.agents\backups\studio`.

Keys starting with `_` or `$` are comments; other unknown keys are a warning (inside `requires`, an error).
`teams\team.schema.json` gives editors completion and hints; the real check is `relay team validate`.

**Pack models.** Keys are a role, its coding-kind name (`planner`, `executor`, `tester`, `reviewer`), `*` or
`<role>.recheck`; values are the chains of `docs/model-selection.md`. They are the **last** selection level: a live
switch, a task's `Relay:` line, the run's choices, the project profile and `relay-defaults.json` all win over them.
They are also registered as the profile `team:<name>` (and as `<name>` when no profile of that name exists), so a
project can say `{"default": "video"}` in `.ai\relay-profile.json`.

**Charter.** For every pack team except `coding`, each stage's first message ends its job with
`Team charter: <path>\CHARTER.md (read it first).` The charter is not pasted into the prompt.

### Commands

```powershell
relay team                      # every team, its source, roles and description (-Json: for programs)
relay team show video           # roles, models, skills (installed?), inputs, gates, documents
relay team validate [name|dir]  # no argument = every pack; exit code 1 on any error
relay team check [name]         # what this computer misses for it (team.json "requires"; -Json)
relay team new demo             # scaffold ~\.agents\teams\demo (-From <pack> to copy one, -Project for this project)
relay team install video        # copy its skills to ~\.agents\skills and ~\.claude\skills
relay team install video -Studio <folder>   # ...and set up its working folder ("studio" above)
```

`validate` checks `team.json` (every message names file and field), the role rules below, that each listed skill has
a `SKILL.md`, that each file `studio` names is in the pack, that `CHARTER.md` has the headings Purpose, Deliverables, Definition of done, Inputs, Outputs, Sign-off
gates, Never without a human, Handoffs to other teams, that `GUIDE.md` has the headings When to use this team, Before
you start, Starting a relay, Your part, The team's part, What happens, step by step, Where you are needed, When to
step in, In the morning, Troubleshooting (in that order; text may follow each), and that no `TODO` is left. A relay
only stops for a pack it can't load (bad JSON, wrong name, broken roles); document problems never block a run.

`install` never deletes files you added to an installed skill. A skill that differs is first copied to
`~\.agents\backups\skills\<skill>-<date-time>\` (outside the skills folders, so it is not loaded as a skill).

**Packs are instructions to agents.** Read a pack you got from someone else (jobs, charter, skills and their
scripts) before you use it, as you would read a script before running it.

## Add your own team in 5 minutes

1. `relay team new newsletter` (add `-From marketing` to start from another pack; add `-Project` to keep it in this
   project and share it through git).
2. Open the folder it prints. In `team.json` name the roles in order and give each a `job`: at least one `build`
   role, exactly one judge. Pick each role's `agent` and `effort`.
3. Fill `CHARTER.md` (rules for the agents) and `GUIDE.md` (for the person). Replace every `TODO`.
4. `relay team validate newsletter` until it says `ok`.
5. `relay explain -Team newsletter` to see who would do what, then `relay -Team newsletter` in the project.

Or ask an agent: "make me a team for <work>". It follows the same steps and shows you the roles before starting.

To share a team, or to say what a computer needs for it: [team-authoring.md](team-authoring.md). What every team
follows: [team-protocol.md](team-protocol.md).

## Roles

The `roles` array in `team.json` and the entries under `relay-defaults.json` `teams` use the same schema:

```json
"teams": {
  "video": [
    { "role": "producer", "agent": "claude", "effort": "high",   "kind": "plan",  "job": "..." },
    { "role": "cutter",   "agent": "codex",  "effort": "high",   "kind": "build", "job": "..." },
    { "role": "editor",   "agent": "claude", "effort": "high",   "kind": "build", "job": "..." },
    { "role": "qc",       "agent": "claude", "effort": "medium", "kind": "check", "job": "...",
      "caps": { "freeModels": false, "trials": false } },
    { "role": "director", "agent": "claude", "effort": "high",   "kind": "judge", "job": "..." }
  ]
}
```

- `role` — lowercase letters, digits and `-`.
- `job` — what the role does; the agent reads it in its first message. Required in a pack.
- `agent` — `claude` | `codex` | `antigravity` | `opencode`; `effort` — `low` | `medium` | `high` | `xhigh` | `max` | `default`.
- `kind` — `plan` | `build` | `check` | `judge`. Optional; see inference below.
- `once` — first pass only (the planner-like role). `kind: plan` defaults `once` to true; an explicit `once: false`
  is allowed. Stays a flag.
- `judge` — approves or asks for changes. `kind: judge` sets `judge = true`; `judge: true` with any other explicit
  kind is an error. Stays a flag. Exactly one role judges.
- `caps` — optional per-cell override of the kind's capabilities (see the table). An unknown cap name prints a
  warning at start (a typo would otherwise do nothing).

### Kind inference when `kind` is missing (old configs keep working)

1. an explicit `kind`, else
2. `judge: true` → `judge`, else
3. `once: true` → `plan`, else
4. the names `planner` → plan, `executor` → build, `tester` → check, `reviewer` → judge, else
5. an error: `Team 'x': role 'y' needs a kind (plan, build, check or judge)`.

### Validation at start

- A role in a team whose kind can't be inferred: error.
- An explicit `kind` that is not plan, build, check or judge (e.g. `chekc`): error naming the team and role.
- Zero judges: the **last** role becomes the judge when it has no explicit kind; if the last role has an explicit
  non-judge kind, it is an error.
- Two or more judges: error.
- No build role: error.

## Role kinds and capabilities

The built-in table lives in `relay-select.ps1` (`Get-RoleKindsDefault`) and may be overridden cell by cell by the
top-level `roleKinds` object in `relay-defaults.json` (optional; the kit's copy carries the same table as
documentation). A missing cell is false/none. A role's `caps` override single cells on top.

| capability | plan | build | check | judge |
|---|---|---|---|---|
| `legacyKey` | planner | executor | tester | reviewer |
| `effortFloor` | – | high | – | – |
| `lowerEffort` | – | – | `{ "floor": "low" }` | `{ "floor": "medium", "fixRoundsOnly": true }` |
| `passFail` (2nd line PASS/FAIL) | – | – | yes | – |
| `escalateOnMiss` | – | – | yes | – |
| `freeModels` (OpenRouter free) | yes | yes | yes | yes |
| `basicModels` (Antigravity gpt-oss) | – | – | yes | – |
| `trials` (scout trial models) | – | – | yes | – |
| `stepDown` (small re-check) | – | – | yes | yes |
| `skipWhenDone` | – | yes | – | – |
| `refinerBefore` (first build only) | – | yes | – | – |
| `commitNudge` | – | yes | – | – |
| `explore` | – | yes | yes | – |
| `planGuide` / `queuePlanner` | yes | – | – | – |

`effortFloor` = the role never runs below this effort (interactive choices and `New-AgentLaunch`). `lowerEffort` =
near a plan limit the role starts one step lower, down to `floor`; `fixRoundsOnly` limits it to fix rounds.
`refinerBefore` = before the **first** build role of a Size L / high-risk task, a refiner stage runs once.
`skipWhenDone` = in the first pass a build role is skipped when the task's work is already committed and nothing was
requested since. It is decided **once per pass**, at the first build role; later build roles follow that decision, so
a cutter's own commit never skips the editor after it. If the first build role runs for any reason (work not done
yet, `relay switch` on it, or its `skipWhenDone` turned off), the later build roles run too.
`freeModels` = the role may run on a free OpenRouter model (only on projects in `opencode.freeModelProjects`). It is
on for every kind, because the relay always allowed free models for every role; turn it off per role with `caps`
(e.g. a qc that must not be free) or per kind with `roleKinds`. A judge right after a free check never gets a free
model either way. (Deviation from the first design, where only check had it: review V3 kept today's behaviour.)
Some capabilities also need an existing config list (`lowerEffortRoles`, `stepDown.roles`, `explore.roles`,
`commitNudgeRoles`): a role qualifies when its cap is on **and** one of its lookup keys is in the list.

## Task labels per team (`selectionLabels`)

`relay-defaults.json` `selectionLabels`: `true`/`false` for every team, or a map `{ "team": true|false }`; default
**on for coding only**. On: the planner guide asks for the project type and `Labels: kind=<kind>, size, risk` with
the code kinds of `selection.kinds` (assets, ui, logic, ...), and the kind matrix picks models. Off (other teams): the
guide asks only `Labels: size=<S|M|L>, risk=<low|medium|high>`; size and risk still drive the refiner, and models
come from each role's kind chains.
A `Kind:` line or `kind=` label in such a team's task file is ignored for model choice, so each role keeps its own
agent (seen in the 3 Dec marketing run: the strategist wrote `Kind: content` and the creative was moved off Codex).

## Quality per team (optional)

A team can carry its own Quality levels (`docs/model-selection.md`, "Quality levels"). A `quality` map lays over
the built-in table and over relay-defaults.json `quality`, cell by cell. Its `default` is the level when neither the
task's `Quality:` line nor `-Quality` names one; it beats the global default and is beaten by `-Quality`.

```json
"quality": {
  "default": "high",
  "levels": {
    "max": {
      "judge": { "secondOpinionSpec": "claude:sonnet@high" }
    }
  }
}
```

- Keys: `default` (standard | high | max). `levels.<standard|high|max>.<plan|build|check|judge>` with `chain` (`inherit`,
  `up`, `down`, or a spec such as `claude:opus|codex:sol`) and `effortShift` (-1, 0 or 1). `judge` also takes
  `secondOpinion` and `secondOpinionSpec`. Each level may set `refiner` (never | auto | always), `stepDown` (true |
  false) and `budgetShare` (a number above 0). Keys starting with `_` are comments.
- `escalate` (turning off the raise after a failed round) is **not** a team key: only relay-defaults.json's top-level
  `quality.escalate` is read. In a team's map it is ignored with a warning.
- The template (`teams/_template/team.json`) has an empty `levels` map. Add only the cells you need.
- `relay team validate <name>` names any wrong field in a team.json map. The cells of a `quality` block in
  relay-defaults.json are not checked: the relay warns at start only about an unknown level name or a block that isn't
  an object, so a mistyped key there is silently ignored.
- A team in relay-defaults.json `teams.<name>` can give `{ "roles": [...], "quality": {...} }`; without `roles` the pack's roles stay.

## org.md: rules for every team

One optional file holds what every team of every project must follow: who owns and approves each team's work, brand
and tone, compliance rules, reporting, and what is never done without a person.

| file | applies to |
|---|---|
| `~\.agents\org.md` | every project on this computer |
| `<project>\.ai\org.md` | this project; read after the computer's file |

Both are optional. Without either, stage messages are exactly as before.

```powershell
relay org init              # create ~\.agents\org.md from the template (-Project: .ai\org.md); never overwrites
relay org show              # the short form each team's stages get, and the files it comes from
```

Headings (the template, `teams\_template\org.md`, has all six):

| heading | content | in the short form |
|---|---|---|
| `## Company` | what you do, for whom | no |
| `## People` | one line per team: `- coding: owner <name>, approves <name>` | this team's approver |
| `## Brand and tone` | how you write | its first line |
| `## Compliance` | laws, contracts, policies | no |
| `## Reporting` | how often, to whom | no |
| `## Never without a human` | a list: publish, send, spend, delete, ... | every item |

Parts still written as `<...>` are ignored, as are HTML comments.

**What a stage gets.** The whole file is never pasted into a prompt. Every stage of every team (coding too, the
refiner and the second opinion too) gets a short form of at most 12 lines, joined into the stage message: the whole
never-without-a-human list, the team's approver, the tone line and the paths of the files. When that doesn't fit,
list items share lines, the tone and then the approver are left out, and the last line says `(more in <paths>)`. The
list is never cut.

**Two files.** The never lists add up (a project can't remove a rule of the computer's file). A project's approver
for a team and its tone line replace the computer's.

**Precedence** is org < team < project < task: the team charter, the project and the task win where they differ,
except for the never-without-a-human list. These are instructions to the agents, not a technical lock.

Keep secrets out of org.md: its path goes to every agent. A project's `.ai\org.md` travels with the project in git.

## Role-keyed lookup order

Every role-keyed setting is looked up, within each layer, for the role's **name**, then its kind's **legacy key**,
then `*` (the name wins over the legacy key over `*`; a more specific layer's legacy key beats a less specific
layer's name). The refiner is not a team role: it looks up only `refiner` and `*`, has no kind and no caps.

## Examples

**Coding** (`teams\coding`): planner(plan) → executor(build) → tester(check) → reviewer(judge).

**Video**: producer(plan) → cutter(build) → editor(build) → qc(check) → director(judge). Both cutter and editor
get the build features (effort floor, commit nudge, skip-when-done, exploration); the refiner runs once before
cutter (the first build), not before editor; qc gets PASS/FAIL, escalation, free/basic models, trials and step-down;
director judges. A project profile or `Relay:` line may still name `cutter` or `executor`; both resolve to the build
chains.

## Several teams in one run

A **queue** run (`-Queue`, or `-Tasks T-001,T-002`) can give each task to its own team. One relay still runs one
task and one agent at a time. A single-task run uses the team you start it with.

### Header lines of a task file

Only the lines **before the first `## ` heading** count, so a Notes section that quotes `Team: video` changes nothing.

```
# T-002 Launch post for the export - status: planned

Labels: size=S, risk=low
Team: marketing           which team does this task; no line = the run's team
Depends: T-001            run only when these are done (every T-id on the line)
Handoff: H-001            set by the relay when the task comes from a handoff
```

- Each task runs with **its own team**: roles, jobs, judge, charter, pack models, label rules and kinds. A task of
  the run's team runs its loop roles as before; a task of another team, or from a handoff, starts with **all** of that
  team's roles (its plan role checks the task and its inputs), then fix rounds with the rest. `-Stages`/`-Loop`
  choices name the run team's roles only; a task's `Relay:` line names its own team's roles.
- **Order and blocking.** `queue.txt` order is the base; a task waits until everything in `Depends:` is done (in this
  queue, or its task file says `status: done`). A dependency that ends any other way, a missing task file, a cycle or
  a task outside the queue that isn't done **blocks** it and whatever depends on it; the queue preview, status.json and
  the night report say why. A task whose team can't be loaded is blocked the same way and the queue goes on.
  Note: `Depends:` / `Depends on:` lines in older task files were ignored before; now they count.
- **Planner.** When two or more teams are installed, the queue's planning stage is given each team's description,
  use cases, inputs and outputs and the rule "one task = one team".

### Handoffs: asking another team for work

An agent that needs another team's work writes `.ai/handoffs/H-xxx.md` (next free number) and commits it:

```
# H-001 Launch post for the export feature - status: open
From: coding (T-012)
To: marketing
Depends: T-012            optional; default = the From task. "Depends: none" starts at once
Due: this run             optional, free text
## What
One post announcing the export, for LinkedIn.
## Inputs
- docs/export.md          paths of the files the receiving team uses; they stay yours
## Acceptance
- [ ] one post, under 150 words
- [ ] names the file formats
```

When the queue loads, and after each task, the relay turns every **committed** handoff with `status: open` into a task
for its `To:` team: `.ai/tasks/T-next-<title>.md` with `Team:`, `Handoff:`, `Depends:`, the What as Goal, the Inputs
and the acceptance list. The handoff becomes `status: queued (T-xxx)`, both files are committed by `ai-relay`
(only those two), and the task joins the queue. When it ends done, the handoff becomes
`status: done (T-xxx, <date>)`. The relay never edits a handoff with uncommitted changes. One stays open, with the
reason in the queue preview and night report, when its team isn't installed, it has no `To:` or `## What`, or it
looks like it holds a secret. `status: rejected` is for a person or the receiving plan role. The receiving team
never edits the sender's deliverables.

**A handoff stuck at `queued (T-xxx)`** means its task never ran or didn't end done (you quit at the preview, what it
depends on failed, the night's time ran out, or it wasn't approved). A later planned queue doesn't pick it up by
itself. Either queue the task by name (`-Tasks T-xxx`, together with the task it depends on if that isn't done), or
start it over: set the handoff back to `status: open`, delete the task file and commit both; the next queue makes a
new task.

**Coding to marketing:** the coding team finishes the export (T-012), writes `H-001` as above (`To: marketing`) and
commits it. Next in the same queue, the relay creates `T-013`, and the `marketing` team (strategist, creative,
director in the examples above) writes and checks the post from `docs/export.md`.

**Video to design:** while making episode 4, the video producer wants thumbnails from a separate `design` team (one
you add with `relay team new design`; a video team with its own designer role doesn't need this):

```
# H-002 Thumbnails for ep04 - status: open
From: video (T-020)
To: design
Depends: none             the script is enough; don't wait for the edit
## What
Three thumbnail options for ep04.
## Inputs
- work/ep04/script.md
- inputs/brand/logo.png
## Acceptance
- [ ] three 1280x720 PNGs in work/ep04/design/
- [ ] readable at 320 px wide
```

## When a stage needs you (blocked)

Any team, queue or not: a stage that can't go on without you (a missing input file, a choice only you can make) marks
its task blocked. Every stage that works on a task file is told this in one sentence; a role's job can say more.

```
# T-005 Cut the episode - status: blocked

Blocked: put the raw footage in inputs/ep05/ (or say there is none).
Labels: size=M, risk=low
```

- **Only the title's `status: blocked` counts.** The text is the `Blocked:` line in the header (before the first
  `## `), else the first line starting `Blocked:` anywhere; with none, the relay says which role blocked it.
- **The relay stops that task.** No later stage, fix round, quality raise or second opinion; it counts as neither
  approved nor "not approved" (`-PauseOnUnapproved` doesn't pause on it, the tuner doesn't count it against a model).
- **It goes on with the queue.** The entry is `blocked` with `needsYou`; tasks that depend on it are blocked as usual.
  A task whose file already says blocked when its turn comes is not started.
- **You are told once:** a notification (`docs/notifications.md`), "Needs you" at the top of the summary and the night
  report, and `needsYou` in status.json. A run that is not a queue ends there. While a queue is paused on it, Herdr
  shows the AI Relay tab as `blocked`.
- **Then:** do what it says and set the status back (e.g. `planned`; delete the `Blocked:` line). While the queue
  still runs, the task is run again before its next task starts. A queue that ends with such a task **pauses**: press
  Resume (or delete `.ai/relay/PAUSE`) to run it; Stop ends the run. Overnight never waits: run it again with
  `-Tasks T-005`. The relay itself never edits task files.

## Carrying on a run that did not finish (T-052, D-099)

A run that stopped, failed or was interrupted leaves tasks undone. `relay resume` carries on with them:

```
relay resume [-Folder X] [-Until 08:00] [-Yes] [-Json]
```

- **It reads the run's checkpoint** (`.ai/relay/run.json`, the same file a reboot resume uses) and builds the plan: the tasks
  still left (unfinished, not approved, not started) **in queue order**, and the options the run had (team, quality, models,
  night limits; `Stages`, `Loop`, `Effort`, `Model` and the timeout only where you had chosen them). A task that needs you is
  named, not started. Tasks whose stage count is already done are not built again (a task in `testing` skips its build).
- **It shows the plan first.** `-Yes` starts it as a new queue run in the AI Relay tab (the same one a normal start opens);
  `-Json` only prints the plan; a running relay in the folder makes it refuse. `-Folder` names the project when you are
  not in it (the checkpoint's own folder is replaced by it: a moved project works). An overnight run keeps its `until` clock time
  (the next time it comes; the plan names that end time); `-Until 08:00` replaces it.
- **Where it is offered:** the summary at the end of a run prints it, the report's "Carry on" section has it, and an agent
  asked "carry on" runs it (dry run first, then `-Yes` when the user agrees; `RELAY-AGENT.md`).
- **It starts nothing by itself** and never edits task files, `relay-defaults.json` or the checkpoint.
- Tests: `tests/relay-carryon.tests.ps1`.

## Reports

Every run that ran at least one stage leaves a short report for the people who work with the agents: finished,
stopped, ended by an error or interrupted (Ctrl+C), overnight or not. Closing the relay's tab or a PC restart kills
the process, so no report is written then. `relay explain`, `switch`, `quality`, `team`, `org` and `cleanup` write none
(`relay report` writes only the roll-up below).

- **Where:** `.ai/reports/<yyyy-MM-dd>-<team>.md` in the project, dated by when the run ended (local time). One file
  per team that has a task in the run (a run with no task file uses the run's team). Further runs that day add a block
  at the end, after a `---` line.
- **Shape of a block:** `## Run <HH:mm>-<HH:mm> <goal>`, then the outcome line, then five sections, each `none` when
  empty.

```
## Run 22:10-23:45 Ship the export

**Outcome:** 1 done, 1 need you, 0 unfinished, 0 not approved, 0 not started

### Needs you
- T-007: put the raw footage in inputs/ep05/

### Done
- T-005 Export as CSV - APPROVED, 0 fix round(s)

### Risks
none

### Cost
- 5 stage(s), 62 min
- models: claude claude-sonnet-5-5 x3, claude claude-opus-5-5 x2
- plan use (start -> end): claude 5h 12% -> 40%, week 30% -> 33%

### Links
- task files: .ai/tasks/T-005-export.md, .ai/tasks/T-007-cut.md
- branch: main, commits 1a2b3c4..5d6e7f8 (4 commit(s))

### Carry on
- in this project's folder: `relay resume` (this run's options again; the tasks still left, in queue order: T-008, T-009; a task in 'testing' skips its build)
- or add `-Tasks "T-008,T-009"` to a run you start yourself
- after you act: T-007 (needs you)
```

  The outcome line adds `; stopped: <why>` or `; error: <message>`.
  **Five words for a task (T-052, D-099):** *done*; *need you* (blocked, or waiting for your approval); *unfinished* (the run ended
  during it, a stage failed or the judge wrote no verdict: the report says how far it got, e.g. "built, not tested");
  *not approved* (only after the judge's CHANGES_REQUESTED); *not started*. The queue's own states are unchanged; the words are
  derived for the report, the roll-up, the morning card, the panel's queue rows (`queueOutcomes` in status.json), the relay's
  question and the night report. Older `runs.jsonl` lines have no `unfinished` and count 0.
  **Carry on** (only when something is left): the exact command to go on with the tasks that did not finish, in queue order:
  `relay resume` in the project's folder, or `-Tasks "T-008,T-009"` on a run you start yourself; tasks that need you are named apart.
  **Needs you:** blocked tasks with their `Blocked:` text, a task the run ended on while it waited for approval, a
  fatal error. **Done:** task, title, verdict, fix rounds. **Risks:** tasks not approved or not started and why,
  quality notes (a skipped second opinion too), stages outside their chain or not finished, files the run left
  uncommitted. **Cost:** stages, minutes, models, plan use at start and end when known, OpenRouter spend. **Links:**
  task files, branch and commit range, the overnight report (which in turn names this one).
- **For programs:** `.ai/reports/runs.jsonl` gets one line per run and team: `date`, `start`, `end`, `project`,
  `team`, `goal`, `counts` (`done`, `needsYou`, `notApproved`, `notStarted`: tasks), `needsYou` (`task`, `why`; a
  fatal error has an empty task), `risks` (how many lines), `minutes` (that team's stage time), `branch`, `report`,
  `done` (the ids of the tasks done in the run; added with the roll-up, so older lines have no `done`); `counts.unfinished` and
  `unfinishedTasks` (`task`, `why`) and `remaining` (the ids a carry-on needs) came with T-052: older lines lack them.
- **Day's roll-up (T-036, D-063):** after a run that wrote its report, `usage/daily/<yyyy-MM-dd>.md` and `.json` (in the
  relay's `usage/` folder, git-ignored) cover every project and team the relay worked on that day: **Needs you** first
  (newest first: project / team / task: why), **Done** (project / team: n done, the ids), **Risks** (the risk lines,
  tasks not approved or not started, links to the reports), **Time** (minutes per project and team). Projects come from
  `usage/relays.json` (a project whose last start is the day before or later); a missing folder or one without
  `.ai/reports/runs.jsonl` is skipped quietly. A broken line (not JSON, a day that doesn't exist, a count or the minutes
  not a number) or a `runs.jsonl` that can't be read is skipped with a note at the end of the .md, and the rest of the
  roll-up goes on; a line dated outside the window is not read further. The JSON is what the panel's morning card reads. It never changes how a run ended: a failure prints one line.
- **`relay report [today|yesterday|yyyy-MM-dd] [-Open]`:** prints that day's roll-up (regenerated from the
  `runs.jsonl` files now), `-Open` opens the .md. Any other argument prints the usage line and exits 1. Tool:
  `tools/daily-rollup.ps1` (`-Days N` gives a window ending on the day, written as `<from>_to_<to>`).
- **Morning card (T-037):** the AI Project panel shows the day's roll-up at the top: today's, or yesterday's while
  today has nothing to say. It appears when something needs you or a task got done: **Needs you (N)** rows (project,
  task, why; a click opens that project's report; at most 5, then "and N more"), "Done: N tasks in M projects", the
  tasks not approved, **Open day page** (the .md) and **Dismiss** (for that date only). A task of a project is listed
  once, with its newest text; one that is also listed as done goes last, marked "(also done)", because the roll-up
  does not say which came later. No roll-up file, or one that isn't valid JSON: no card.
- **Committed:** only the report files, by `ai-relay`, as `[ai-relay] report <date> <team>`. Not a git repository, or
  the commit fails: the files stay and the relay says why. A report never changes how the run ends.
- **Secrets:** if something an agent wrote looks like a secret, the report quotes none of the run's texts.
- **Off:** `"reports": false` in relay-defaults.json (default on).

## Stage terminals: labels, events, nudges

Each new stage terminal is labelled `relay.project=<folder name>`, `relay.stage=<n>`, `relay.role=<role>` and
`relay.task=<T-xxx or ->` (other characters become `-`), so `hc ls --label relay.project=<name>` lists a project's
stage terminals and `relay cleanup` finds them even after a tab was renamed. While a stage runs, the relay follows
`hc events` for that label and looks at a stage as soon as its agent finishes a turn, asks something or ends (otherwise
every 10 s, as before; `stage-N.done` still says the stage is finished). Before it ends or closes a stage terminal it
checks it is the same one it started (same creation time). A message to an agent (a nudge) is sent with `hc send`,
never forced: an agent that asks something gets nothing typed, and a message it does not take is reported to you and
tried again later. Terminals of older runs, without labels, are handled as before.

### Stage tabs at the end of a run (T-051, D-098)

Every end of a run (STOP, the finish, 'q', an error, the overnight cutoff, a lane's end) goes through one end step, once:
finished stage tabs close, and the screen says what was closed and what was kept, with the reason of each kept one and
`relay cleanup` (which closes them once the run is over). A stage still running when the relay ends by an error, 'q' or
a lost run is **listed** (`stage 7 (executor) still runs in terminal t5; 'relay cleanup' ends it.`), never killed, in the
tab and in the run report (a "Still running" section). A tab counts as "you typed into it" for a Claude stage by its
transcript: more real prompts than the relay gave (its first message, its nudges, one continue prompt per restart).
Herdr's own turn counter also counts turns nobody typed (a background task that finishes, an interrupt), so it is used
only for other agents or when no transcript is found.

### Memory (T-051, D-097, D-098)

- **At a start** (the overnight pre-flight's `memory` line, a daytime start, and the output of a relay an agent started)
  the relay warns, without stopping, when another project's relay is running and/or free memory is below
  `memoryWarnGB` (default 6; 0 = no memory warning). `memoryWarnOtherRelays` false turns the other-relay part off.
  Lanes of this run are not other relays. Two relays at once ran this PC out of memory on 5-6 Dec.
- **A stage that ended without its marker** (skipped, abandoned, the agent exited) and shows an out-of-memory signal
  is recorded with `cause: "memory"` (status.json, the tab: `stage 7 (tester) failed: not enough memory (Windows event
  2004 at 21:24)`, the queue task's reason, the overnight report and the run report). Signals: the launcher log's
  out-of-memory exit code, a Windows System event 2004 during the stage, an out-of-memory error on the stage's screen,
  and Claude Code's own memory guard stopping a background command (read from the Claude transcript by structure).
- **A done stage** keeps its verdict. If Windows reported low memory during it or Claude Code stopped one of its
  background commands for low memory, the stage gets a `memoryLow` note (yellow in the tab, in the reports and in the
  panel): a suite it ran may have failed for that.

## Temporary errors (T-064, D-106)

An agent can stop for a reason that is not the task's fault and not a usage limit: the service is overloaded, a 5xx
answer, a lost connection, a timeout, a broken response stream (and 429 for Claude and Codex). The relay sees it in its
once-a-minute look at the stage, waits, and types `continue` into that agent itself.

- **When:** only while the agent is stopped and the error is its latest output (below it only the error's own lines,
  your message, the input box and status lines). An error the agent already got past, by itself or because you typed
  `continue`, is never answered. Never while it works or retries by itself ("Retrying in 5 seconds",
  "Reconnecting... 2/5"), never into a menu or a permission question, never into an agent that ended. A usage-limit or
  credit message is a limit, handled as before. A 400, 401 or 403, "prompt is too long" or an expired login is not
  retried: `continue` can't fix it.
- **How often:** after 1, 2, 5, 10 and 15 minutes, five times in a row. The count starts over only after the agent
  worked 10 minutes without a new error, so an outage can't loop for ever. A message already answered that is still on
  screen is not retried again; a `continue` that ends on the same error again counts as the next failure, also when
  the screen fills with copies of the same message.
- **Meanwhile:** while a retry is due or unanswered the stall watchdog neither nudges nor hands the stage over, so a
  blip does not cost the agent's session.
- **Giving up:** one needs-you notice. The stage is left running; the usual stall rules apply again.
- **Your own session** (a "me" role) gets the notice only; nothing is typed into it. A stage on another machine is not
  watched for this yet.
- **Where you see it:** each retry is a line in the AI Relay tab and in the stage's record (`status.json`
  `stages[].transient`: `tries`, `last`, `gaveUp`, `total`), the run report's Risks and the panel's stage tooltip.
- **Setting:** `transientRetry` in `relay-defaults.json`; the defaults are
  `{ "enabled": true, "delaysMin": [1, 2, 5, 10, 15], "maxTries": 5, "resetAfterMin": 10, "text": "continue" }`. More
  tries than delays repeat the last delay. `relay config set transientRetry.enabled false` turns it off.

## Reboots and restarts

A Windows Update reboot, a crash or a Herdr core restart used to leave a running stage as an empty shell. Claude and
Codex stage terminals now come back **on the same conversation** (herdr-core 0.1.23 or newer).

- **How:** those stages start through `bin/agent-stage.ps1`, which tells herdr-core how to start them again (OSC 7577).
  After a loss it runs `claude --resume <id>` or `codex ... resume <id>` and gives the agent one prompt: you were
  restarted, continue the task in `.ai/relay/stage-N.task.txt`, finish with `stage-N.done`. Nothing is typed into the
  terminal. The agent may show a trust or update question first; answer it and the prompt follows.
- **A stage that had finished** (`stage-N.done` is there) comes back with one line saying so, and no agent starts. A
  stage the relay ended (done, stopped, abandoned, taken over) never comes back.
- **While the relay runs** (a core restart), it notices within about a minute: one note in the stage's record and one
  notification, saying the stage resumed or came back as a shell. Its stall and quota timers start again.
- **Does not come back on its session:** Antigravity and OpenCode stages (they come back as a shell) and stages in
  your own session (`me`). The relay (next part) starts such a stage again.
- **Limits:** Codex names its own session, which the launcher finds in `~/.codex/sessions` (within 90 s); a restart
  before that gives a shell. A Codex or Claude that is only a `.cmd` shim, or a task too long for a command line, is
  started directly, as before, and the relay says so.
- **Off:** `relay config set stageResume false` (default on): every stage then starts exactly as before.
- **Tip:** `restore_screen = true` in `%APPDATA%\herdr-core\config.toml` shows the lost program's last screen above the
  new one. The relay never changes that file.
- **Files** (in `.ai/relay/`): `stage-N.agent.json` (what to start and resume), `stage-N.agent.log`,
  `stage-N.resumes.log` (one line per resume). A new run removes the earlier run's.

### A stage's own temp folder (T-052, D-099)

Claude keeps its scratch files (its scratchpad, test output, and any copy of the project it makes to check something) under
`%TEMP%\claude\...`, shared with every other Claude session, so nobody could tell which were a relay stage's. On 5-6 Dec 296 such
folders had piled up (copies of a project with its `node_modules`). Now:

- **Where:** a Claude stage that starts through `bin/agent-stage.ps1` (so with `stageResume` on) gets
  `CLAUDE_CODE_TMPDIR=%TEMP%\ai-relay-stages\<runId>-<stage>`. Proven on 7 Dec (interactive Claude, one stage-sized run): its scratchpad
  and files go there and nothing new appears under `%TEMP%\claude`. Codex, Antigravity and OpenCode stages are left as they were (Codex's temp
  folder is not changed). A resume uses the same folder (it is in the launcher's settings, `stage-N.agent.json`: `env`, `tempDir`).
- **The marker:** every folder holds `.relay-stage.json`: the project (a lane's folder names the run's project, not its
  worktree) and, once the launcher started the agent, the launcher's and the agent's process ids and start times.
- **When it goes:** right after a stage is done and its tab closed (a moment is given for the agent to quit); when a stage is
  abandoned; at the end of the run (this run's folders; a stage still running keeps its own); by `relay cleanup`; and at the
  start of a new run (the earlier runs' folders of that project, once the run lock is held). A resumed run does not sweep:
  its stages may come back on their folders.
- **What is never removed:** anything outside `%TEMP%\ai-relay-stages`, a folder without the relay's marker or with another
  project's, a link, a folder whose recorded process still runs (checked by id and start time, so a reused id does not
  count), and `%TEMP%\claude` and everything in it. A file a process still holds keeps its folder; the relay says what is left and
  tries again at the next end, `relay cleanup` or start.
- **How it is deleted:** a git worktree registered under the folder is removed with `git worktree remove --force` first (never
  `git worktree prune`: the lanes' worktrees are not touched), then the files; a junction or symlink inside is removed as a
  link and what it points at is never entered or deleted; read-only files and paths over 260 characters are handled.
- **The stage prompt** says (to every stage of every team): never copy the project folder or its `node_modules` to check
  something; use `git worktree add --detach <temp folder>` and `git worktree remove --force` it before you finish.
- **Off:** `relay config set stageTemp false` (default on): Claude's own temp folders again and nothing removed by the relay.
  With `stageResume` false the stage starts without the launcher, so it has no folder of its own either.

### The relay comes back too

The **AI Relay** tab comes back after a reboot or core restart and carries the same run on: same queue and task, same
fix round and overnight cycle, same branch, same stage numbers.

- **The stage that was running:** if its agent is back, the relay waits for it as before (the time down does not count
  against the stage's time limit). If it had finished (`stage-N.done`), the run moves on. If its terminal is gone or
  came back as a shell, the relay commits what it left (the usual WIP commit) and starts that stage again, once.
  A Stop you asked for while the relay was away comes first: that stage is not started again (its work is kept) and
  the run stops; a Pause waits first, then the stage starts again.
- **Task files:** each queued task is read again. One that can't be read now (moved, a `Relay:` line that no longer
  parses) goes on with what the run had read, as in a run that never stopped. The task that was running is never set
  aside for the next one, and it stays in the team it ran in, even if its file now names another.
- **What it asks again:** a queue that waited for your approval, a task that was not approved. It never repeats the
  overnight pre-flight and never makes a second branch.
- **You are told** once (an info notice); the run report and the night report say `resumed at HH:mm after N min down`.
- **When it can't:** the saved state is missing or unreadable, the folder is on another branch than the night's, the
  run's team or options no longer work, the team of the task that was running can't be loaded, or a stage was already
  restarted once this way. The relay then stops that stage (its work kept), ends the run with the reason and sends one
  needs-you notice.
- **One relay per project, still:** if another relay is running there, the one that comes back starts nothing.
- **What does not come back:** a relay whose tab Herdr does not keep (the relay says so at the start; a relay you
  start in the Herdr app is kept), a plain console without Herdr, and a run you ended (finished, Stop, `q`, an error,
  Ctrl+C). It never gives agents more permissions than the run had.
- **Files:** `.ai/relay/run.json` (the run's checkpoint, not committed) and `run.lock` (held while a relay runs).
- **Off:** `relay config set runResume false` (default on).

## Role templates for hc

Our reviewer and tester as `hc` templates (T-046, D-068), so a helper review needs no long prompt:

    relay templates                  our templates and whether each is installed
    relay templates install          dry run: what would be written (nothing is written, exit 2, when nobody can answer)
    relay templates install -Yes     write them (only after you saw the dry run and said yes)
    hc run --bg reviewer "review the diff against .ai/tasks/T-xxx.md; report with hc send <your terminal id>"

- The files are `templates/reviewer.md` and `templates/tester.md` (frontmatter `name`, `description`, `command`; the
  body is the role contract from AI-PROTOCOL.md section 4 plus "read-only unless told otherwise, report with hc send").
  `relay templates install` copies them to `~/.config/herdr-core/templates/`, the folder `hc templates` reads.
- A file that is missing is written; an identical one is skipped; a different one (yours) is copied to
  `<name>.md.bak-<date>` next to it first, and only then replaced. Nothing runs this by itself: not install.ps1, not a
  relay run. No template is started from here.
- The command line in each template is a starting point (`claude --model opus` for the reviewer, `claude --model sonnet`
  for the tester). To use another agent, edit the `command:` line in hc's copy; a Codex command needs `--no-daemon`.
- `hc` cannot be pointed at another folder, so the live `hc templates` listing is the one by-hand check: after
  installing, `hc templates` must show `reviewer` and `tester`.

## Lanes: run them (part 2)

`-Lanes N` (N from 2 to 8) on a **queue run**, or `"lanes": N` in `relay-defaults.json` (`relay config set lanes 2`), runs
up to N queued tasks at once. `-Lanes` on the command line wins; no setting, `-Lanes 1` or a project that is not a git
repository runs one task at a time, exactly as before (no lane code is touched, no `git worktree` call is made). A run
that is not a queue (no `-Queue`, no `-Tasks`) is one job: it says `lanes: queue runs only` once and runs as before.

    relay -Queue -Tasks T-001,T-002,T-003 -Lanes 2

How it works (D-086):

- **A lane is a child relay.** The run relay picks the next task the plan (above) lets share time with the ones already
  running, commits the task files, makes a git worktree `<project>-lane<k>` on its own branch (`relay/lane-<k>-<task>-<date-time>`)
  and starts `ai-relay.ps1 -LaneOf <project> -Lane <k>` in a Herdr tab **AI Relay lane <k>**. The lane relay runs that one
  task's stages (executor, tester, reviewer, fix rounds) in the worktree, asks nothing, writes no report, and ends by
  writing `.ai/relay/lane-result.json` (task, state, verdict, rounds). Its stage terminals carry the run's project label
  plus `relay.lane=<k>`.
- **The run relay merges, one lane at a time.** An approved lane is merged into the run branch with `git merge --no-ff`
  (commit author `ai-relay`), in the order the lanes finished. A task that depends on another, or that overlaps its
  files, starts only after that one has merged. The lane takes the run relay's word for what its task depends on: those
  tasks are not in its one-task queue, and their task files may still say `testing` or `approved`.
- **One writer for the shared files.** The lane's agents are told not to touch `.ai/STATE.md` and `.ai/HANDOFF.md`
  (their handoff goes to `.ai/relay/lanes/<task>.md`); whatever they do to those two never reaches the run branch. The run
  relay writes STATE (a block under `## Status`, between `<!-- relay lanes -->` markers, lists every merged lane) and HANDOFF (the last merge's note, 40 lines at most).
  A lane's own LOG lines are carried over once, with one merge line per lane. Decisions a lane added to `DECISIONS.md`
  are kept and renumbered when two lanes took the same id (`D-090` twice becomes `D-090` and `D-091`; the lane's task
  file names its new id).
- **A conflict gets one fix round, then it is never forced.** If a merge conflicts anywhere except in those four `.ai`
  files, the relay first gives the lane **one fix round** (T-048, D-087): in the lane's worktree it merges the run
  branch's head (`git merge --no-ff --no-commit`), keeps the lane's own version of the four `.ai` files, writes the
  conflicting files to `.ai/relay/lane-fix.json` and restarts the lane relay with `-LaneFix`. That relay skips the first
  pass and runs one pass of its fix-round roles (executor, tester, reviewer) with a note saying what conflicts: the
  executor resolves it and commits (`git add <files>` and `git commit` without paths, as a merge needs). If the lane is
  approved again and the merge then goes through, it is merged as any other lane. A second conflict, a fix pass that is
  not approved or ends in an error, or a merge left unfinished, is the end of it: the merge is aborted, the run branch is
  left as it was, the lane's branch is kept, and the task runs again **alone, in place**, after the others. The relay
  never rebases, resets, stashes, pushes, forces or deletes a branch.
- **A lane that is not approved is not merged.** Its branch stays (and its worktree, when it left files the relay
  could not safely discard, such as an untracked file); the run report's **Lanes** section says so, and a not-approved
  question works as in a plain queue (overnight: it goes on). A lane whose relay ended with an error is told as such
  (`error: <why>`), keeps its branch and counts as not approved, so what depends on it doesn't run.
- **Room.** A new lane waits while Claude's 5-hour use, counting every running lane, would pass the executor's reserve
  (D-029), or while free RAM is under `lanesRamFloorGB` (default 3 GB; `RELAY_LANES_RAM_FLOOR_GB` overrides it for one
  process). The wait is said once. With nothing running, a held task runs in place, so a tight budget slows the queue and
  never stops it.
- **Stop, pause, a reboot.** STOP and PAUSE are forwarded to every running lane's `.ai/relay` (a STOP made while the run
  is paused too; on resume PAUSE is taken away from the lanes again). A lane that is just starting gets them too: its
  relay keeps a STOP or PAUSE it finds at its start and ends or pauses before its first agent starts, and the run relay
  writes them again while it waits. A lane ends when its stage ends (stages are not killed): the run relay says that it
  waits for the lanes, up to 5 minutes, keeping its heartbeat (the panel shows it stopping), then leaves; a lane still
  in its stage then stops by itself when that stage ends, as its STOP stays. After STOP nothing is merged, not even a
  lane that was approved just before (listed `approved, not merged (STOP)`), and the worktrees and branches are kept and listed.
  The run relay that acts on STOP takes `.ai/relay/STOP` (and PAUSE) away itself and says so (T-051); a lane relay (`-LaneOf`)
  never does: its own STOP and PAUSE are the run relay's to send and re-send, and its worktree is kept or removed with the lane.
  `run.json` holds the lanes, so a run that comes back after a reboot (D-085) waits for a lane that is still running,
  merges one that finished meanwhile, and makes no new worktree for it. A lane that died without a result is reported as
  `lost` after a short grace time.

- **Any agent starts in a worktree without a trust question** (T-048 B, D-087). A new worktree is a new folder, and every
  agent asks "do you trust this folder?" once per folder. Before a lane starts the run relay (the only writer) answers it,
  for the agents that are installed and not denied for every role of this project:
  - **Claude Code**: `~/.claude.json` `projects["<repo root>"].hasTrustDialogAccepted = true`, once per repository (Claude
    applies a trusted parent folder to the worktrees below it; the key is only added when neither the root nor a parent is
    trusted, and it is **kept**: your own "yes" would write the same entry). Compared case-insensitively, written with `/`.
  - **Codex**: a `[projects.'<worktree>']` table with `trust_level = "trusted"` in `~/.codex/config.toml`, removed with the worktree.
  - **Antigravity**: the worktree path in `trustedWorkspaces` of `~/.gemini/antigravity-cli/settings.json`, removed with the worktree.
  Every write backs the file up first (once per run, `usage/agent-config-backups`, the newest 10 per agent), edits the text
  in place (every other byte stays), goes through a temp file and `File.Replace`, and is read back. A file that cannot be read
  or written is **said, never fatal**: that lane's agent may then ask its trust question. A worktree that is kept (it left files
  the relay could not discard) keeps its Codex and Antigravity entries, and the outcome says so. The lane relays never write
  these files, and the day-skip check (`permissions.skipProjects`) of a lane is made on the run's folder.
- **Lanes spread across plans** (T-048 C; setting `lanesSpread`, default true). In a lane, when the first member of a stage's
  chain that fits draws on a quota pool (Claude, Codex, `antigravity/<group>`, `opencode/<model>`) that another lane's stage
  is using now, and a **later member of the same chain** on a free pool fits too, that member takes the stage; the stage's
  selection notes say `spread: claude is busy in lane 1, so codex:sol@high (next in the chain) takes this stage`. Only
  members of the chain are ever picked (a deny, a final `!` chain and the fallback rules apply as before). Not moved: a pick
  named at the stage or run level (`relay switch`, `-Model`), planner/refiner-type (once) roles, a chain with one member. With
  one plan only (say Claude-only), nothing moves, and the lanes count against **one reserve**: a lane's Claude check adds the
  typical use of every other lane's running Claude stage to the 5-hour figure before comparing it with the executor's reserve.
  `lanesSpread: false` keeps the chain order. The stage's pool is written to `status.json` (`pool`, and in each `lanes` row's stage).

While lanes run, `.ai/relay/status.json` has a `lanes` list (lane, task, worktree, branch, state, the lane's current stage with its quota
`pool`; a task that is held for room is listed with state `held`) for the panel. A run without lanes has no such key.
The AI Project panel (T-049) reads it: a **Lanes** block under the queue with one row per lane (`L1`, the task, the stage's role and
agent, its state; the tooltip has the pool), the note "2 lanes running" while more than one lane works, and an `L1` mark on the
queue row of a task that runs in a lane. A stage entry that carries a `lane` number shows the same mark. A run without lanes looks as before.
While lanes run, a Stop cannot be taken back (each lane keeps its own STOP and ends its stage): the panel shows "Stop is final"
instead of "Don't stop" (T-047 O6). Without lanes, "Don't stop" works as before.

## Lanes: which tasks could share time (part 1)

Parallel lanes (T-042, T-047, D-077) run up to N tasks at once, each in its own git worktree (part 2, above). This part
**plans** it: `relay explain` shows the plan without starting anything, and the run uses the same plan. Ask for it:

    relay explain -Lanes 2                  the tasks in .ai/relay/queue.txt (else every open task), N = 2 at once
    relay explain T-042,T-043 -Lanes 2      only these tasks
    relay explain -Lanes 2 -Json            the plan as data (rounds, tasks, pairs, pools) and nothing else

Without `-Lanes` (or with `-Lanes 0`) `relay explain` prints exactly what it always did. With it, the plan follows the
usual output, in plain words: the **rounds** (tasks of one round could run at the same time, never more than N) and,
for each task, which earlier task it has to wait for and why. One more line, `Lane plans (first round, ...)`, says what each
lane of the first round would pick for its build-kind stage and from which quota pool, counting the earlier lanes' pools as
busy: `lane 1 T-a executor claude:sonnet@high (claude); lane 2 T-b executor codex:sol@high (codex)`; when both lanes land on
one plan it says what they share: `(claude: both count against Claude's reserve)`, `(codex: both count against Codex's
5-hour limit)`, or for other plans `(antigravity/gemini: same plan as lane 1)`. In `-Json` that is `pools: [{ lane, task, role, pick, pool,
shared }]`; the other fields are unchanged.

Two tasks may share time only when **all** of this holds:

- neither depends on the other, directly or through other tasks (`Depends:`, also through tasks that are not in the plan);
- their `## Files` lists don't overlap: the same path, or one is a folder that holds the other's path (compared
  without regard to case, `\` or `./`); a wildcard such as `src/*.ps1` counts as its folder (`*.ps1` alone = any file);
- neither lists a path that is shared by every lane: `.ai/STATE.md`, `HANDOFF.md`, `LOG.md`, `DECISIONS.md`, a lock file
  (`package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `Cargo.lock`, `poetry.lock`), or anything outside the repo (an
  absolute path, `~`, `$HOME`, `%VAR%`, `..`, Herdr's mods, `usage/`);
- both have a `## Files` list, and neither has the header line `Lane: solo` (a task you want to run alone).

What counts as a file in `## Files`: the paths in the section, with backticks, bullets and `(new)` / `(extend)` notes
left out. Text in (parentheses) and everything after `Do not touch:` is not read. A word alone in the list ("docs")
counts when the project has a folder of that name. `kit via kit-sync` is not a path (the kit copy is made at the end).
The plan reads the task files as they are now; `Lane:` and `Depends:` count only in the header (before the first `##`).

Why a pair is kept apart (the text `explain` prints, and `reason` / `kind` in `-Json`): `depends`, `solo`,
`no Files list`, `shared: <path>`, `overlap: <path>`. If several fit, the first in that order is told. A task with no
rule against it, but placed later because N tasks already share the round, is told `only N at once`.

The plan is greedy and deterministic: tasks in queue order, except that a task's dependencies come first; each goes into
the first round that is after every earlier task it can't share time with and has fewer than N tasks. For this repo
most tasks list `ai-relay.ps1` and so run alone: D-077 says lanes don't suit it. Lanes pay off in a project whose
tasks touch different folders.

Fixes made when part 2 started to use the plan (T-047): `/./` segments are dropped from a path (F1); `..` is resolved
and a path that climbs out of the repo counts as outside it (R1); a folder that holds a shared name (`.ai`) is shared
(R2); a bare word that is an existing file counts as a path, as a folder already did (R3); and `kit-sync` / `kit via
kit-sync` in a Files list now means the kit folder `mod/ai-relay-kit/` (every kit sync edits its CHANGELOG), so two
kit-synced tasks never share time (O1).

## Tests

`tests/relay-lanes.tests.ps1`: the `## Files` reader on this repo's real tasks T-040..T-050 (frozen in
`tests/fixtures/lanes`) and on odd shapes, each reason a pair is kept apart, the plan (rounds, N, order, same input =
same plan) and `relay explain -Lanes N` with and without `-Json`.

`tests/relay-lanesrun.tests.ps1`: lanes running, in throwaway git repos with stubbed lane relays: the one-writer rules for
LOG, DECISIONS, STATE and HANDOFF, which task starts now, `-Lanes 1` = the golden queue run, three disjoint tasks plus
one that overlaps (two at a time, merges in finish order, worktrees and branches gone), an untracked file, a not
approved lane, a real conflict (aborted, task runs alone), the reserve and RAM holds, STOP and PAUSE, a run that comes
back with one live and one finished lane, and the lane relay's own side. One live check in a scratch repo is by hand
(see T-047's test report).

`tests/relay-resume.tests.ps1`: argv with `stageResume` on and off, the launcher's settings and a round trip through
it with a stand-in agent, resume with and without `.done`, finding Codex's session, the OSC 7577 report, noticing a
restart, the task hint and cleanup.

`tests/relay-runresume.tests.ps1`: runs that are never interrupted do what they did before; runs stopped at every stage
and resumed end the same; a stage that is gone, finished or only a shell; one relay per project; states that can't be
resumed; the tab's resume command; task files that can't be read or name another team after the restart; Stop and
Pause asked while the relay was away.

`tests/relay-report.tests.ps1`: the block and the line, a queue in a temp git repo (and its commit), a second run the
same day, several teams, stopped / error / interrupted / paused runs, blocked tasks, no git, `reports: false`.

`tests/relay-rollup.tests.ps1`: the roll-up of two projects on fixture `runs.jsonl` files (order, counts, minutes,
broken and incomplete lines, bad values beside a good project, a `runs.jsonl` held open, a missing and a stale project,
a path spelled in two cases), a two-day window, an empty
day, the `.md` sections, the JSON fields, the command's exit codes, the end-of-run hook (a failure prints one line),
and `relay report` forms through a stub tool in a fake home (an option in the day's place gets the usage line).

`tests/morning-card.tests.mjs` (Node, the relay's own repo): the panel's card model and date pick, what the card shows
and opens, the panel without a roll-up unchanged, and the card fed with the real tool's output.

`tests/relay-blocked.tests.ps1`: the header and title forms, the re-check, queues and single runs with a stub stage
that blocks its task, Resume, status.json, the night report, the notification and the task outcome.

`tests/relay-multiteam.tests.ps1`: header lines, run order and blocking, per-task teams, a queue without the new lines
running exactly as before (`tests/fixtures/queue-golden.json`), handoffs in a temp git repo, the planner's team list,
status.json, outcomes and the night report.

`tests/relay-teams.tests.ps1`: the coding golden (Select-StageModel for the four coding roles, round 0 and 1),
kind inference and validation, capabilities / `caps` / `roleKinds` overrides, the lookup order, video roles that
behave like their coding pairs, two build roles with skip-when-done, free-model caps and the planner guide per team.

`tests/relay-org.tests.ps1`: reading and merging org.md, the 12-line limit, stage messages with and without it,
`relay org show|init` through `relay.cmd`, all under a fake home.

`tests/relay-packs.tests.ps1`: validation (one fault per broken pack), lookup precedence, the built-in packs against
the roles they replaced, pack models, `new`, `install`, the `relay team` command and the charter line.

`tests/relay-templates.tests.ps1`: the template files against hc's format, install into a scratch folder (dry run,
yes, no, identical, differing with backups, invalid source), the script as its own process, `bin\relay.cmd templates`
and its usage lines.
