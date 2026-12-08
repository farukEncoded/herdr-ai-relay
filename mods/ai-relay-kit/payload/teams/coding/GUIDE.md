# coding team: guide

Four agents work on one software project in turn: the planner writes the task, the executor builds it, the tester
checks it and the reviewer approves or sends it back.

## When to use this team

- An app, website, API, script or data model in a git project; a bug fix, refactor, test suite or migration.
- Not for videos (team `video`) or ad creatives and campaign copy (team `marketing`).
- A one-line change does not need a relay: ask one agent.

## Before you start (one-time setup)

1. Herdr, and the agents you want to use installed and signed in (`claude`, `codex`, `agy`, `opencode`).
2. Run `install.cmd` from the protocol folder once (it adds the `relay` command).
3. The project should be a git repository. A new folder is set up by the first agent.
4. Put secrets in the project's `.env` (never in chat or in `.ai/` files).

## Starting a relay (exact clicks and commands)

In Herdr:

1. Open the project's space. Press Ctrl+Alt+R (or "AI: Start relay..." in the commands list).
2. Check "Project", type the "Goal", set "Team" to Coding.
3. Pick "Run type": Full (all four, then fix rounds), Build (no planner), Review (reviewer alone), Queue (the
   planner splits a big goal into tasks).
4. Check "Who does what", "Fix rounds", "Effort" and "Model". Tick "Run unattended (overnight)" if you want that.
5. Press "Start relay".

From a PowerShell tab in the project, type `relay` and answer the questions, or give everything:

```powershell
relay -Folder . -Goal "add CSV export to the report page" -Team coding
relay -Folder . -Goal "continue with the Next list in .ai/STATE.md" -Queue -Overnight -Until 07:00
relay explain -Team coding          # which agent and model each role would get; starts nothing
```

You can also type `relay` as your whole message to an agent: it asks you the questions and starts it.

## Your part

- Say the goal clearly: what should work afterwards, and anything that must not change.
- Provide keys, test accounts and sample data the work needs.
- Answer the few questions the relay asks (see below), and read the Review at the end.
- Merge, push and deploy yourself.

## The team's part (role by role)

- planner: writes `.ai/tasks/T-xxx.md` with goal, approach, files and acceptance criteria. No code.
- executor: builds it and commits; notes any deviation.
- tester: tests against the acceptance criteria and answers PASS or FAIL with a Test report.
- reviewer: reads the changes against the task and the decisions, and approves or asks for changes.

Your own `relay-defaults.json` may give roles different agents than the built-in ones; `relay team show coding`
shows what applies.

## What happens, step by step

1. Each role gets its own Herdr tab. The relay waits until that agent has finished and committed.
2. After a stage, the relay stops what the stage left running and closes its tab.
3. If the reviewer asks for changes, a fix round runs: executor, tester, reviewer (3 rounds at most by default).
4. A queue runs one such small relay per task, each with the agents named in the task's `Relay:` line. A task can
   go to another team (`Team:` line) or hand work to one (`docs/using-teams.md`, "Several teams in one run").
5. The run ends with a summary in the "AI Relay" tab and a notification.

## Where you are needed (inputs, approvals, decisions)

- A queue that is not overnight: one question, to approve the queue (y, r to re-read edited tasks, q to quit).
- "Ask me before each fix round" on: answer y or n before each round.
- Overnight: one pre-flight question before it starts, none after.
- A task still not approved after its fix rounds: choose to go on or stop.
- Permission prompts of an agent in its own tab (unless permissions are skipped for the run).
- Open questions in `.ai/STATE.md` under "Blockers / open questions".

## When to step in

- Stop after the current stage: Stop in the AI Project panel, or create `.ai\relay\STOP`.
- Wait before the next stage: Pause in the panel, or create `.ai\relay\PAUSE` (delete it to go on).
- Change the next agent or model without restarting: `relay switch executor=claude:sonnet@high`.
- Talk to a working agent: open its tab; Esc interrupts its turn.
- Look closer when a stage shows no progress for a long time or the same fix round repeats.

## In the morning

1. Read `.ai\relay\overnight-report.md`: tasks, verdicts, which agent ran each stage and why.
2. Read `.ai\HANDOFF.md` and `.ai\STATE.md`.
3. Look at the branch: `git log <base>..relay/overnight-<date-time>` (the report names both).
4. Try the result yourself.
5. To keep it: `git switch main`, then `git merge relay/overnight-<date-time>`. To drop it, stay on main.
6. `relay cleanup` closes finished relay tabs that are still open.

## Troubleshooting

- "A relay is already running in this project": stop it in the AI Project panel first.
- A stage waits at "Trust this folder?" or a permission question: answer it in that tab.
- A plan limit was hit: the relay waits or hands the stage to another agent; `relay explain` shows the choice.
- "No team 'x'": `relay team` lists the teams the relay can load from this folder.
- The tester passes but the reviewer rejects: read the Review; the relay gives the next test to a stronger tester.
