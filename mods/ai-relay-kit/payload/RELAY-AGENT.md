# Starting an AI relay from inside an agent (Claude Code, Codex, Antigravity)

Use this when the user's whole message is `relay` (or `/relay`, or "start a relay"). You guide the user through
the setup in chat, then start `ai-relay.ps1`. The relay runs in its own Herdr tab, not as your child process.
You may also take one or more roles yourself ("me"): the relay then sends that stage's task to *this* session.

## 1. Read, don't change
- `~/.agents/protocol/relay-defaults.json`: the user's defaults (team, teams, maxRounds, askEachRound, timeoutMin,
  effort, model). Show these as the defaults. A team = roles in order, each with job, agent, effort and a `kind`
  (`plan` | `build` | `check` | `judge`); `once` = first pass only; `judge` = approves or asks for changes (default: the
  last role). The kind decides the behaviour (effort floor, PASS/FAIL, escalation, free models, trials, step-down,
  skip-when-done, refiner, commit nudge, exploration, planner guide, queue planning); a role may override a cell with
  `caps`. When a kind is missing it is inferred from `once`/`judge` and the names planner, executor, tester, reviewer.
  "coding" (planner, executor, tester, reviewer) is built in. If the user wants a new team, write it into "teams" there
  (ask them to confirm the roles, order, jobs, each role's kind and the judge first). See docs/teams.md.
- The project root (the folder with `.ai/`; usually your working folder) and the `## Next` list in `.ai/STATE.md`.
- `$env:HC_TERMINAL_ID` (your Herdr terminal, e.g. `t40`). Empty = you are not inside Herdr, so "me" is not possible;
  say so if the user picks it.

## 2. Ask everything in ONE message, with defaults, so "ok" accepts them all
```
Relay setup for <project>   (reply "ok" for all defaults, or change any line, e.g. "3: executor=me, 6: custom")
0 Team:      coding (planner, executor, tester, reviewer)      other teams: <names from "teams", if any>
1 Goal:      continue with the Next list in .ai/STATE.md      (Next: <first 2-3 items>)
2 Run type:  build      full = every role | build = without the once-roles (planner) | review = the judge alone
                        | queue = big goal: planner splits it into tasks, each naming its own agents; user approves;
                          then one mini-relay per task (good when parts suit different agents, e.g. assets vs code)
3 Roles:     planner=claude  executor=antigravity  tester=opencode  reviewer=claude
             each: claude | codex | antigravity | opencode | me (this <your agent> session; not for OpenCode)
4 Fix rounds: 3, ask before each: yes
5 Effort:    recommended (each role's own effort; coding: planner high, executor high, tester medium, reviewer high)
             or: agent default | custom e.g. planner=xhigh,tester=low   (build roles always run high or above)
6 Models:    smart selection (each task's Relay: line, then .ai/relay-profile.json, then relay-defaults.json
             "selection": Claude planner/reviewer Opus 5.5, executor/tester Sonnet 5.5; OpenCode: the relay's picker)
             or a profile: <names from selection.profiles, e.g. content-site, full-app, release>
             or custom: claude fable|opus|sonnet|haiku, codex sol|astra|terra|luna,
             antigravity hydrogen|flash|sonnet|opus|gpt-oss, opencode glm|deepseek|kimi|nemotron|mimo
7 Stage timeout: 120 min
8 Overnight: no      yes = unattended: no questions, ALL agent permissions skipped, its own git branch.
                     When it ends (first one wins): until <overnight.until> | until done (no time limit),
                     and with queue: <overnight.maxCycles> cycles | N cycles | no limit (0)
```
Fill the lines from relay-defaults.json (roles only for the run type's stages, in the team's order). Leave out line 0
when there is only the coding team. Wait for the answer. Ask again only if an answer is unclear. Never start the
relay before the user answered.

## 3. Build the command
- Stages by run type, in the team's order: full = every role; build = the roles without `once`; review = the judge
  alone (and then `-MaxRounds 0`). Loop = the roles without `once`. Always pass `-Team <name>`.
- Overnight = add `-Overnight -Until <08:00 | done> -MaxCycles <N | 0 = no limit>` (with queue: `-Queue -Overnight ...`).
  The relay asks exactly ONE question: the pre-flight check ("Start the overnight run? y"). An overnight queue starts
  without asking to approve the queue. Never tell the user to answer more than once.
- Queue = full's stages plus `-Queue` (or `-Tasks T-010,T-011` to queue existing task files without planning). Not
  overnight: the relay asks ONE question, to approve the queue ("y").
- A role given to "me" is written `role=here`, plus `-HereTerminal $env:HC_TERMINAL_ID -HereAgent <claude|codex|antigravity>`
  (what you are). Model and effort of "here" roles stay as this session has them.
- Never put double quotes inside -Goal (use ' instead).
- Permissions (D-036): projects listed in relay-defaults.json `permissions.skipProjects` start every agent without
  permission checks in the daytime too (as overnight). Never add a project there yourself: only the user does. For
  one run the user may ask for `-SkipPermissions`; `-KeepPermissions` always keeps the checks.
- Project rules (D-037): `.ai/relay-profile.json` `deny` (e.g. codex except asset tasks) and `fallback` order are the user's;
  don't change them unless asked. With no allowed agent free a stage waits and says why; tell the user rather than
  working around it.
- Tidying up (D-039): never bulk-kill Herdr tabs or terminals yourself. To close a project's finished relay tabs and
  orphaned stage processes, run `powershell -NoProfile -ExecutionPolicy Bypass -File "{{PROTOCOL_DIR}}\ai-relay.ps1" -Cleanup -Folder "<project root>"`;
  it refuses while a relay runs there and prints what it closed.
- Models (D-034, docs/model-selection.md): smart selection = leave out -Model; a profile = `-Profile <name>`; custom =
  `-Model "role=name,..."`. Leave out -Effort when the user kept "recommended". Per stage the relay takes agent, model
  and effort from: a live switch > the task's Relay: line > this run's choices > .ai/relay-profile.json > defaults.
  -Stages/-Loop count as a choice only where a role's agent differs from the team's.
- Plan quota is handled by the relay itself (relay-defaults.json `fallback`, D-027): a limit that resets within
  `waitMinutes` is waited out; otherwise Antigravity switches model inside its session (Gemini -> its Claude models),
  and a Claude or Codex stage is handed to another agent. Near a limit the tester (and the reviewer in fix rounds)
  starts one effort step lower; build roles (the executor) never do. Don't promise the user anything beyond that.
- OpenCode (D-028) runs OpenRouter models: free ones first where relay-defaults.json `opencode.freeModelProjects`
  allows, paid ones within the key's budget. Its cost is measured exactly; `tools/model-report.ps1` shows how every
  agent and model does (usage/model-report.html). OpenCode can't be a "me" role. Its stages show their state in Herdr
  and OpenCode is quit once the stage is done (D-041).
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

## Changing models of a relay that is already running, or checking what it would pick
"Use Sonnet for the next executor", "switch the tester to Haiku for the rest of the run": don't stop or restart the
relay. Run once, in the foreground (the running stage finishes as it is; the next stage of that role takes it):
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "{{PROTOCOL_DIR}}\ai-relay.ps1" -Switch "executor=claude:sonnet@high" `
  -Folder "<project root>"                    # add -SwitchScope run for the rest of the run; -Switch clear undoes
```
"Which models would T-037 get?": `ai-relay.ps1 -Explain -Tasks T-037 -Folder "<project root>"` prints each role's
agent, model, effort and why; it starts nothing and doesn't disturb a running relay.

## Switching a relay that is already running to overnight (or changing its overnight limits)
When the user asks e.g. "make the running relay overnight until 9, 5 cycles" or "let it run until done", don't start
a new relay. Run (once, in the foreground; Codex: request approval to run it outside the sandbox):
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "{{PROTOCOL_DIR}}\ai-relay.ps1" -MakeOvernight `
  -Folder "<project root>" -Until 09:00 -MaxCycles 5        # or -Until done; -MaxCycles 0 = no cycle limit
```
Leave out -Until / -MaxCycles the user didn't mention (then the overnight defaults apply). The running relay switches
within seconds (also while it waits for an answer); on an overnight relay this only changes the limits. Tell the user
the agent already running keeps its own permission mode; the next stages skip all permissions.

## 4. Run it once, in the foreground
It notices it was started by an agent, opens Herdr tab 'AI Relay' in the project's space, prints its terminal and
exits within seconds (D-005). Don't run it in the background, don't wait on or poll it, don't run it twice.
It refuses when a relay already runs for this project: tell the user, don't retry. It prints "Where: space ..., tab
'AI Relay'" and how many answers it needs: repeat those two lines to the user word for word, don't guess them.
Use the full script path above (`$HOME` doesn't expand in every agent's shell); AI Relay Kit's setup wrote it in. Codex: its sandbox blocks the relay
(it writes outside the project and talks to Herdr), so request approval to run it outside the sandbox right away.

## 5. Tell the user, then stop
One short message: where the relay is (space and tab, as the script printed), what the user must answer there (none
or one "y", as the script printed), the stages, who does what, and that the AI Project panel shows progress, models,
effort, tokens and plan usage. If you have a role: end your turn now. The relay pastes your role's task into this
session when your stage comes. That message is your task: follow it exactly (protocol steps, commit, then the
`.ai/relay/stage-N.done` file) and stop. Don't start on your role before that message arrives.
