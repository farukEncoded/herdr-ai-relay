# The AI relay, for any agent (Claude Code, Codex, Antigravity, OpenCode)

## 0. When this applies, and the one rule

Use this when the user's whole message is `relay` (or `/relay`, or "start a relay"): go to section 2. Use it too when
they ask about the relay, its teams, Quality, models, plans or reports: answer from the section that fits.

**The rule: read first, and change settings only through `relay ...` commands** (never by editing a JSON file), showing
each change's diff and getting a yes before it is applied (section 4).

- Run commands in the project folder (the one with `.ai/`), or add `-Folder "<project root>"`. They are written for
  PowerShell. In a Bash shell `relay` isn't found: type `relay.cmd`, and quote words with `[`, `|` or `@`.
- Codex: its sandbox blocks the relay (it works outside the project and talks to Herdr), so request approval to run
  `relay` and `ai-relay.ps1` outside the sandbox right away.
- "me" roles (section 2) work in Claude Code, Codex and Antigravity, not in OpenCode.

## 1. Explain (short and plain)

Read `relay team` and `relay config get quality.default` first, so the answer fits this computer. Then, in a few lines:

- **Relay:** a team of agents works on the project one role after another, each in its own Herdr tab, handing over
  through the `.ai/` files and git. The judge approves or asks for changes (fix rounds). Overnight = unattended, on its
  own git branch, never pushed.
- **Team:** roles in order. Each role has an agent and a **kind**: plan (writes the task), build (does the work), check
  (tests it), judge (approves). "coding" = planner, executor, tester, reviewer.
- **Quality:** `standard` cheaper, `high` the default, `max` strongest (may use extra credits).
- **Plans:** the relay knows which models the user's subscriptions include, watches their limits and switches model or
  agent when one runs out.

More: `docs/using-teams.md`, `docs/teams.md`, `docs/model-selection.md` (Quality 1b, plans 5c), `docs/config.md`
(all next to this file).

## 2. Start a relay

You guide the user through the setup in chat, then start `ai-relay.ps1`. The relay runs in its own Herdr tab, not as
your child process. You may also take one or more roles yourself ("me"): the relay then sends that stage's task to
*this* session.

### 2.1 Read, don't change
- `~/.agents/protocol/relay-defaults.json`: the user's defaults (team, teams, maxRounds, askEachRound, timeoutMin,
  effort, model). Show these as the defaults.
- The teams: run `relay team -Folder "<project root>"` (or `ai-relay.ps1 -TeamCmd list -Folder ...`). It lists every
  team the relay can load there with its roles and source (relay-defaults.json, the project's, the user's or a
  built-in pack); `relay team show <name>` gives one team's inputs, human gates and GUIDE.md. A team = roles in order,
  each with job, agent, effort and a `kind` (`plan` | `build` | `check` | `judge`); `once` = first pass only; `judge` =
  approves or asks for changes (default: the last role). The kind decides the behaviour (docs/teams.md, "Role kinds and
  capabilities"). "coding" is always there. "Make me a team": section 5.
- The project root (usually your working folder) and the `## Next` list in `.ai/STATE.md`.
- `$env:HC_TERMINAL_ID` (your Herdr terminal, e.g. `t40`). Empty = you are not inside Herdr, so "me" is not possible;
  say so if the user picks it.

### 2.2 Ask everything in ONE message, with defaults, so "ok" accepts them all
```
Relay setup for <project>   (reply "ok" for all defaults, or change any line, e.g. "5: executor=me, 8: custom")
1 Quality:   standard | high | max   (default: relay-defaults.json "quality" default, High unless the user set it)
             standard = cheaper: lower effort for planning, checks and the judge; the executor one model step down
             high     = today's picks
             max      = strongest: planning, executor and judge one model step up, one effort step higher;
                        risky tasks (risk=high or Quality: max) get a second opinion after APPROVED (skipped with
                        a note when no other model can give it). May use extra credits (Claude: Opus -> Fable)
2 Goal:      continue with the Next list in .ai/STATE.md      (Next: <first 2-3 items>)
Advanced choices (say "ok" to keep them):
3 Team:      coding (planner, executor, tester, reviewer)      other teams: <names from 'relay team', if any>
4 Run type:  build      full = every role | build = without the once-roles (planner) | review = the judge alone
                        | queue = big goal: planner splits it into tasks, each naming its own agents; user approves;
                          then one mini-relay per task (good when parts suit different agents, e.g. assets vs code)
5 Roles:     planner=claude  executor=antigravity  tester=opencode  reviewer=claude
             each: claude | codex | antigravity | opencode | me (this <your agent> session; not for OpenCode)
6 Fix rounds: 3, ask before each: yes
7 Effort:    recommended (each role's own effort; coding: planner high, executor high, tester medium, reviewer high)
             or: agent default | custom e.g. planner=xhigh,tester=low   (build roles always run high or above)
8 Models:    smart selection (each task's Relay: line, then .ai/relay-profile.json, then relay-defaults.json
             "selection": Claude planner/reviewer Opus 5.5, executor/tester Sonnet 5.5; OpenCode: the relay's picker)
             or a profile: <names from selection.profiles, e.g. content-site, full-app, release>
             or custom: claude fable|opus|sonnet|haiku, codex sol|astra|terra|luna,
             antigravity hydrogen|flash|sonnet|opus|gpt-oss, opencode glm|deepseek|kimi|nemotron|mimo
9 Stage timeout: 120 min
10 Overnight: no     yes = unattended: no questions, ALL agent permissions skipped, its own git branch.
                     When it ends (first one wins): until <overnight.until> | until done (no time limit),
                     and with queue: <overnight.maxCycles> cycles | N cycles | no limit (0)
```
Fill the lines from relay-defaults.json (roles only for the run type's stages, in the team's order). Ask line 1 (Quality)
first and the advanced choices after it. Leave out line 3 when there is only the coding team. Wait for the answer. Ask
again only if an answer is unclear. Never start the relay before the user answered.

### 2.3 Build the command
- Stages by run type, in the team's order: full = every role; build = the roles without `once`; review = the judge
  alone (and then `-MaxRounds 0`). Loop = the roles without `once`. Always pass `-Team <name>`.
- Overnight = add `-Overnight -Until <08:00 | done> -MaxCycles <N | 0 = no limit>` (with queue: `-Queue -Overnight ...`).
  The relay asks exactly ONE question: the pre-flight check ("Start the overnight run? y"). An overnight queue starts
  without asking to approve the queue. Never tell the user to answer more than once.
- Queue = full's stages plus `-Queue` (or `-Tasks T-010,T-011` to queue existing task files without planning). Not
  overnight: the relay asks ONE question, to approve the queue ("y"). Write several tasks as one comma list;
  `-Tasks T-010 T-011` (a space) and a PowerShell array `-Tasks T-010,T-011` both reach the relay as `T-010,T-011` too.
  A task id with no file in `.ai/tasks` stops the start before any question, with a message naming it: tell the user.
- A start prints a `memory` line (yellow) when another project's relay is running or free memory is low (two relays at
  once have run this PC out of memory); if you started the relay, its output has it as `Memory: ...`: pass it on, and
  suggest one relay at a time. `memoryWarnGB` / `memoryWarnOtherRelays` (`relay config`) tune it. It never stops a start.
- Overnight branch: made when the first stage, lane or task starts, not at the pre-flight. A restart the same night
  (within `overnight.reuseBranchHours`, default 12) stays on that night's `relay/overnight-*` branch.
- STOP: the relay that acts on `.ai/relay/STOP` removes the file (and PAUSE) itself and says so; never leave one behind
  by hand. A PAUSE the relay made itself (approval, needs you) goes when the run ends.
- A queue can involve several teams: tasks say `Team:` and `Depends:`, agents ask another team with
  `.ai/handoffs/H-xxx.md` (docs/teams.md, "Several teams in one run"). Start it with the team that should plan.
- A role given to "me" is written `role=here`, plus `-HereTerminal $env:HC_TERMINAL_ID -HereAgent <claude|codex|antigravity>`
  (what you are). Model and effort of "here" roles stay as this session has them.
- Quality (docs/model-selection.md, "Quality levels"): pass `-Quality standard|high|max` only when the user picked a
  level; leave it out for the default. A running relay: section 4.
- Never put double quotes inside -Goal (use ' instead).
- Models (D-034, docs/model-selection.md): smart selection = leave out -Model; a profile = `-Profile <name>`; custom =
  `-Model "role=name,..."`. Leave out -Effort when the user kept "recommended". Per stage the relay takes agent, model
  and effort from: a live switch > the task's Relay: line > this run's choices > .ai/relay-profile.json > defaults.
  -Stages/-Loop count as a choice only where a role's agent differs from the team's.
- Permissions (D-036): projects listed in relay-defaults.json `permissions.skipProjects` start every agent without
  permission checks in the daytime too (as overnight). Never add a project there yourself: only the user does. For
  one run the user may ask for `-SkipPermissions`; `-KeepPermissions` always keeps the checks.
- Project rules (D-037): `.ai/relay-profile.json` `deny` (e.g. codex except asset tasks) and `fallback` order are the
  user's; don't change them unless asked. With no allowed agent free a stage waits and says why; tell the user rather
  than working around it.
- Tidying up (D-039): never bulk-kill Herdr tabs or terminals yourself. To close a project's finished relay tabs and
  orphaned stage processes, run `relay cleanup -Folder "<project root>"`; it refuses while a relay runs there and
  prints what it closed (and removes the project's leftover stage temp folders under `%TEMP%\ai-relay-stages`, T-052).
- A run that did not finish (T-052): `relay resume -Folder "<project root>"` shows the tasks still left in queue order and the
  options the run had; add `-Yes` only after the user agrees (it starts a queue run in the AI Relay tab). It refuses while a relay
  runs there. The report's "Carry on" section and the end-of-run summary give the same command.
- Plan quota is handled by the relay itself (relay-defaults.json `fallback`, D-027): a limit that resets within
  `waitMinutes` is waited out; otherwise Antigravity switches model inside its session (Gemini -> its Claude models),
  and a Claude or Codex stage is handed to another agent. Near a limit the tester (and the reviewer in fix rounds)
  starts one effort step lower; build roles (the executor) never do. Don't promise the user anything beyond that.
- OpenCode (D-028) runs OpenRouter models: free ones first where relay-defaults.json `opencode.freeModelProjects`
  allows, paid ones within the key's budget. `tools/model-report.ps1` shows how every agent and model does
  (usage/model-report.html). Its stages show their state in Herdr and OpenCode is quit once the stage is done (D-041).
- Quota planner (D-029): frontier agents first (codex > claude > antigravity, then opencode); relay stages use Claude
  only up to 75 % of its 5-hour limit (the reviewer up to 90 %), keeping the rest for the user's own Claude chats; an
  agent that probably can't finish a stage is skipped up front; no quota wait lasts over 30 min; when everything is
  out, free OpenRouter models carry on (flagged). Paid OpenRouter spend is paced weekly.
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "{{PROTOCOL_DIR}}\ai-relay.ps1" -Folder "<project root>" `
  -Goal "<goal>" -Stages "executor=here,tester=codex,reviewer=claude" -Loop "executor=here,tester=codex,reviewer=claude" `
  -MaxRounds 3 -AskEachRound -TimeoutMin 120 -Team coding `
  -HereTerminal $env:HC_TERMINAL_ID -HereAgent antigravity
```
Leave out -AskEachRound when the user said no; leave out -HereTerminal/-HereAgent when nobody is "me".

### 2.4 Run it once, in the foreground
It notices it was started by an agent, opens Herdr tab 'AI Relay' in the project's space, prints its terminal and
exits within seconds (D-005). Don't run it in the background, don't wait on or poll it, don't run it twice.
It refuses when a relay already runs for this project: tell the user, don't retry. It prints "Where: space ..., tab
'AI Relay'" and how many answers it needs: repeat those two lines to the user word for word, don't guess them.
Use the full script path above (`$HOME` doesn't expand in every agent's shell); AI Relay Kit's setup wrote it in.

### 2.5 Tell the user, then stop
One short message: where the relay is (space and tab, as the script printed), what the user must answer there (none
or one "y", as the script printed), the stages, who does what, and that the AI Project panel shows progress, models,
effort, tokens and plan usage. If you have a role: end your turn now. The relay pastes your role's task into this
session when your stage comes. That message is your task: follow it exactly (protocol steps, commit, then the
`.ai/relay/stage-N.done` file) and stop. Don't start on your role before that message arrives.

## 3. Status: "how is the relay doing?"

Read `<project root>\.ai\relay\status.json` (no file = no relay ran here) and answer in plain words.

| Field | Meaning |
|---|---|
| `state` | `running`, `waiting`, `paused`, `finished`, `stopped` (`error` says why), `lost` (its process died) |
| `waiting` | the question it is asking: the user answers in the relay's tab (`relayTerminal`), not you |
| `stage`, `role`, `agent`, `label`, `quality` | the stage running now; `stages[].qualityNote` = what Quality did |
| `round`, `maxRounds`, `verdict` | fix rounds and the judge's last word |
| `currentTask`, `queue` | queue runs: each task's state, verdict and why |
| `needsYou` | tasks waiting for the user (`task`, `why`): say these first (section 6) |
| `overnight`, `until`, `updated` | night limits; when it last wrote |

`running`, `waiting` or `paused` with an old `updated` and no process `pid` means the relay is gone: say so
(`relay cleanup` marks it stopped). `relay explain [T-037] [-Team <name>]` shows which agent, model and effort each role
would get and why; it starts nothing. `relay explain -Lanes 2` also says which of the queued tasks could share time
(plan only; `docs/teams.md`, "Lanes"). `relay -Queue -Lanes 2` (or `relay config set lanes 2`) really runs up to 2 queued
tasks at once, each in its own git worktree with its own relay in an **AI Relay lane** tab; approved lanes merge back one at
a time and the run relay alone writes STATE and HANDOFF. A lane that is not approved or conflicts keeps its branch (the
report says where). Lanes need a git project; `lanes` 1 or unset is one task at a time. Pause and Stop are the user's
buttons in the AI Project panel (they reach every lane).
While the relay waits for the user, Herdr shows its **AI Relay** tab as `blocked` (the Herdr phone app too) and the
user gets one notification: they answer in that tab (`docs/notifications.md`).

## 4. Change things

### A relay that is running: live commands
Don't stop or restart it. Run once, in the foreground, only what the user asked (their request is the yes); the stage
running now finishes as it is.
```powershell
relay switch executor=claude:sonnet@high        # the next executor stage; add -SwitchScope run for the rest of the run
relay switch clear                              # drop earlier switches
relay quality max                               # the next stage; add -SwitchScope run for the rest of the run
relay overnight -Until 09:00 -MaxCycles 5       # make it overnight, or give a night run new limits
```
`relay overnight`: `-Until done` = no time limit, `-MaxCycles 0` = no cycle limit; leave out what the user didn't
mention. The running relay switches within seconds. Tell the user the agent already running keeps its permission mode;
the next stages skip all permissions.

### Settings, from now on: show the diff, get a yes, apply
1. `relay config get <key>`: the value in use and where it comes from (`relay config keys <word>` finds the key).
2. `relay config set <key> <value> -Json`: a dry run that writes nothing and never asks (exit code 2 is normal).
   Always do this run first; without `-Json` a prompt could hang your shell. It prints `diff`, `errors`, `warnings`
   and `notes`.
3. `errors` not empty: tell the user and stop. `changed` false: nothing to change. Otherwise show the user the diff
   lines with every warning and note (a warning such as "no team 'x' here" is often a typo: say so), and ask.
4. Only after their yes to that diff: `relay config set <key> <value> -Yes`.

`unset <key>` and `undo [plans | <team>] [-Project]` go the same way (`-Json`, show, yes, `-Yes`). `relay config diff`
shows the last change. One yes covers one change. A list or group goes in a temporary file outside the project:
`-ValueFile <file>` instead of the value. A value with `| & < > ^ %`: see `docs/config.md`, "Typing values".

| The user wants | Key (use it in steps 1-4) |
|---|---|
| Quality from now on | `quality.default max` (or `standard`, `high`). One team, by its source in `relay team`: user or project pack: `team.<name>.quality.default`; relay-defaults or built-in: `teams.<name>.quality.default` |
| No raise after a failed round | `quality.escalate false` |
| Another default team | `team <name>` |
| A model for a role, this computer | `selection.agentModels.claude.executor opus` (used when nothing more specific names a model) |
| A model for a role, one project | First `relay config get default -Project`. Not `from: project profile`: `profiles.mine.executor claude:opus@high -Project`, then `default mine -Project`. `from: project profile` with another name (e.g. `full-app`): first `profiles.mine.extends full-app -Project` so its other roles stay, then the same two. Already `mine`: only `profiles.mine.executor ... -Project`; never set `extends` then (`extends mine` drops the base) |
| Another agent for a role of a team | The steps below the table |
| Keep an agent out of one project | `deny.codex true -Project` |
| Plans | `plans.claude.plan Max`, `plans.claude.confirmed <yyyy-MM-dd>`, `plans.claude.relayCapPercent 80`, `plans.antigravity.models -ValueFile <file>` |
| Rounds, time limits | `maxRounds`, `timeoutMin`, `overnight.until`, `overnight.maxCycles` |

**Another agent for a role of a team** (`cutter` is `roles[1]` of `video`; the first role is `[0]`):
1. Offer this first, for this project only: the row "A model for a role, one project" with the role's name, e.g.
   `profiles.mine.cutter codex:sol@high -Project`. The team stays as it is.
2. For every project, by the team's source in `relay team`:
   - relay-defaults: `teams.<name>.roles[1].agent codex`.
   - user or project pack: `relay config get team.<name>.models`. Set (any entry, `*` too): the pack's `models` pick
     the agents and `roles[i].agent` changes nothing, so `team.<name>.models.cutter codex:sol@high`. `(not set)`:
     `team.<name>.roles[1].agent codex`.
   - built-in (read only): ask first (the copy hides the built-in from then on, and its later updates don't reach
     the copy). `relay team show <name>`: its folder and `about` line. `relay team new <name> -From <name>` (prints the copy's folder), set the copy's
     `team.<name>.description` (that `about` line will do; until then nothing else is accepted), copy the built-in's
     CHARTER.md and GUIDE.md over the copy's TODO templates (text files, not settings), `relay team validate <name>`
     until ok, then as for a user pack. Not the whole list `teams.<name>.roles`: that makes it a relay-defaults team,
     without the pack's `models` and charter.
3. Then `relay explain -Team <name>`: check that the role's agent really changed (a dry run can be accepted and still
   change nothing), and tell the user.

After a model or Quality change run `relay explain` and say what a stage gets now: a task's `Relay:` or `Labels:` line
beats project and computer settings. A running relay read relay-defaults.json at its start, so use the live commands
for it. Never set `permissions.*` or `overnight.skipPermissions` unless the user asked for exactly that.

## 5. Teams

`relay team` lists them with what each makes (coding: committed code and tests); `relay team show <name>` gives roles,
inputs, outputs, the points where the user must act, and its GUIDE.md. A team with skills:
`relay team install <name>` (its working folder: `-Studio <folder>`); ask first.
`relay team check <name>` says what this computer misses for a team (programs, packages, key names) with the line
that installs it; show it, and install nothing without their ok. `relay --version` prints the relay's version.

**"Make me a team":**
1. Agree with the user: name, roles in order, each role's job and kind, and the one judge.
2. After their ok: `relay team new <name> -From coding` (or the closest pack in `relay team`; add `-Project` to keep it
   in this project). Don't start from the empty template: `relay config` can't fill its many TODOs one at a time.
3. Fill its team.json with section 4's steps. First `team.<name>.description` (until that TODO is gone nothing else is
   accepted), then `team.<name>.roles -ValueFile <file>`, then `.useWhen`, `.inputs`, `.outputs`, `.humanGates` (lists,
   also `-ValueFile`). `unset` what was copied and doesn't fit (a copied `team.<name>.models` too: where it names a
   role, or has `*`, it picks that role's agent, not `roles[i].agent`).
4. CHARTER.md and GUIDE.md are text files: write them for this team in its folder (printed by step 2), keeping every
   `## ` heading, with no TODO left.
5. `relay team validate <name>` until ok, then show `relay explain -Team <name>`. Start only when they say so.

Don't add a new team to relay-defaults.json unless the user asks for an override there.

## 6. Reports and "needs you"

- "What happened last night?": `relay report yesterday` and `relay report` (today): every project, what needs the user
  first, then done, risks and time (`-Open` opens the page). One project: `.ai/reports/<date>-<team>.md`; a night run
  also `.ai/relay/overnight-report.md`. Not approved: the findings are in the task file's Review.
- **Needs you** = a stage marked its task `status: blocked`; the `Blocked:` line says what the user must do. When they
  have done it, set the task's status back (e.g. `planned`) and delete the `Blocked:` line. A queue still running picks
  it up by itself; a paused one waits for **Resume** in the panel (delete `.ai/relay/PAUSE` only if the user asks); a
  finished one needs a new run with `-Tasks T-005` (section 2). Details: `docs/teams.md`, "When a stage needs you".

- **Role templates for hc** (T-046): `relay templates` lists our `reviewer` and `tester` and whether each is in hc's
  templates folder. `relay templates install` shows a dry run (exit 2 = nothing written; never an error). Only after the
  user said yes to that list, run `relay templates install -Yes`; a differing file of theirs is backed up first. Never
  install by yourself. Afterwards `hc run --bg reviewer "<task>"` starts the role with its contract built in.

- **Other machines** (T-043): `relay machine list` shows the `machines` setting and whether Herdr knows each machine; `relay machine check <name> [-Folder X] [-Json]` says whether one is ready for relay work and lists what is missing as numbered steps. Both only read. With the `machines` setting listing a machine, a lane or a stage of a listed role runs its agent there and its commits come back (T-050, `docs/machines.md`: *Stages on a machine*); never start, stop or clean anything on a machine yourself. Exit codes of check: 0 ready, 2 something missing, 3 not added / needs login / no answer. Run it for the user when they ask about their VPS, then read them the steps; never run the steps yourself (installing software or logins on the machine is theirs), and never `hc machine add`. To list a machine, show the diff of `relay config set machines -ValueFile <file>` first (see above). Setup guide: `docs/machines.md`.

## 7. Never

- Edit relay-defaults.json, a team.json or subscriptions.json by hand, or `.ai/relay-profile.json` to change a setting
  (a relay's planner stage still writes a new project's profile as its message says).
- Add `-Yes` before the user saw that diff and said yes.
- Start a relay as your own child process or in the background (D-005), or start one from inside a relay stage.
- Switch off permission checks on your own, bulk-kill tabs, push, publish, or merge the night branch unasked.
