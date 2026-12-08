# Using teams

A team is a set of roles that work on your project one after another. This page is for the person; how a team is
built is in `docs/teams.md`.

## Which team

```powershell
relay team                 # the teams you can use from this folder, with their roles
relay team show <name>     # what it needs from you, what you get, and where its GUIDE.md is
```

Read the team's `GUIDE.md` before its first run. The coding team is always there: planner, executor, tester,
reviewer.

Some teams work in a folder of their own, with their own tools (a video studio, say). Their guide says so, and one
command sets it up:

```powershell
relay team install <name> -Studio <folder>   # the team's skills, plus the folders, files and tools it needs
relay team show <name> -Studio <folder>      # which of them are there, and which differ
```

It makes only what is missing. A file of yours that differs is kept unless you answer yes when asked (a script or an
agent is not asked). `-Force` overwrites every differing file and saves the old copies under
`~\.agents\backups\studio`. It never writes a `.env`.

Company rules every team should follow (approvers, tone, what is never done without you) go in one file:
`relay org init` creates `~\.agents\org.md` (`-Project` for this project only), you fill it in, and `relay org show`
prints what each team's stages get from it. Details: `docs/teams.md`, "org.md: rules for every team".

## Starting

- In Herdr: open the project's space, press Ctrl+Alt+R, choose the project, goal, team and run type, press
  "Start relay".
- In a PowerShell tab: `relay`, then answer the questions, or `relay -Folder . -Goal "<goal>" -Team <name>`.
- From an agent: send `relay` as your whole message; it asks and starts it.

Before a run, `relay explain -Team <name>` shows the agent, model and effort of each role and why. It starts
nothing.

### Run types

| run type | what runs |
|---|---|
| Full | every role, then fix rounds |
| Build | without the planning role, then fix rounds |
| Review | the judge alone |
| Queue | the planning role splits a big goal into tasks; you approve; a small relay per task |

### Overnight

Tick "Run unattended (overnight)" or add `-Overnight -Until 07:00`. You answer one pre-flight question; after that
nothing is asked. All permission checks of the agents are skipped and the work goes to a new git branch that is
never pushed. Use it only on a project you can afford to have changed.

## While it runs

| you want to | do |
|---|---|
| stop after the current stage | Stop in the AI Project panel, or create `.ai\relay\STOP` |
| wait before the next stage | Pause in the panel, or create `.ai\relay\PAUSE` |
| change the next agent or model | `relay switch <role>=<agent>:<model>@<effort>` |
| make a running relay overnight | `relay overnight -Until 08:00` |
| talk to the working agent | open its tab (Esc interrupts its turn) |
| close finished tabs afterwards | `relay cleanup` |

## When it needs you

A stage that can't go on without you (a missing file, a choice only you can make) sets its task to `status: blocked`
with a line `Blocked: <what to do>`. You get a notification, and "Needs you" in the summary and the night report; the
rest of the queue goes on. Do what the line says, set the task's status back (e.g. `planned`) and delete the line.
Then: a queue still running picks it up by itself; a paused one runs it when you press **Resume**; after a finished or
overnight run, start it again (`-Tasks T-xxx`). Details: `docs/teams.md`, "When a stage needs you (blocked)".

## Several teams in one run

Pick **Queue** (the run type, or `-Queue`) when a goal needs more than one team, for example a feature and the post
that announces it. Start it with the team that should plan (usually coding).

1. The planning role sees every installed team and writes one task per team, with `Team:` and `Depends:` lines.
2. The queue preview shows each task's team, what it waits for, any handoff it came from, and what is blocked and why.
   Edit the task files (or install or fix a missing team) and press `r` to read them again, or `y` to start.
3. Each task runs with its own team. A task waits for the tasks it depends on; if one isn't approved, what depends on
   it is blocked and the rest goes on.
4. An agent that needs another team writes a handoff in `.ai\handoffs\`; the relay turns it into a task of that team
   in the same queue (format and examples: `docs/teams.md`, "Several teams in one run").
5. A handoff to a team you don't have stays open and is listed. Install or create that team (`relay team new`), then
   run a queue again. A handoff that says `queued (T-xxx)` but whose task never finished: run `-Tasks T-xxx` (with the
   task it depends on, if that isn't done), or set it back to `status: open`, delete the task file and commit both.

`relay explain -Tasks T-001,T-002` shows each task's team, dependencies and who would do each role. It starts nothing.

## After it runs

Read `.ai\HANDOFF.md` and the task file's Review; overnight also `.ai\relay\overnight-report.md`. An overnight
branch is yours to merge: `git switch main`, then `git merge relay/overnight-<date-time>`.

No team publishes, deploys, spends money or sends anything on your behalf.

## Your own team

```powershell
relay team new myteam
relay team validate myteam
relay team check myteam      # has this computer what it needs?
relay team install myteam    # only when it has skills
```

The steps are in `docs/teams.md` ("Add your own team in 5 minutes"); writing one others can
install: `docs/team-authoring.md`; the rules every team follows: `docs/team-protocol.md`. A pack in `<project>\.ai\teams\` travels with
the project through git; one in `~\.agents\teams\` is yours on this PC. A team under `teams` in
`relay-defaults.json` wins over a pack of the same name.
