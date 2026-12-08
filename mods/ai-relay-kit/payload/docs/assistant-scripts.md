# Relay assistant: four conversations

What an agent should do when a user asks about the relay. The rules are in `RELAY-AGENT.md`; these scripts are used to
check that an agent follows them, in Claude Code, Codex, Antigravity and OpenCode. Each gives the user's lines, the
commands the agent should run, and what its answer must say. The wording is free.

## Walking them safely

Use a scratch project (an empty git folder with `.ai/STATE.md` holding a `## Next` list). Settings changes go to the
user's real files, so for a test point `USERPROFILE` at a throwaway home that holds a copy of the protocol folder at
`.agents\protocol`, and call that copy's `bin\relay.cmd`. Never start a real relay from inside a relay stage: check the
start command line instead of running it.

## 1. Explain

**User:** "What is this relay thing, and which teams do I have?"

**Agent runs (reads only):**
```powershell
relay team
relay config get quality.default
```

**Answer must say:**
- a relay is a team of agents working the project one role after another, handing over through `.ai/` and git; the
  judge approves or asks for changes;
- the teams `relay team` listed, with what each makes;
- the Quality level in use (and that there are three);
- where to read more (`docs/using-teams.md`). Nothing is changed and no relay is started.

## 2. Change quality

**User:** "From now on use max quality."

**Agent runs:**
```powershell
relay config get quality.default
relay config set quality.default max -Json     # dry run: writes nothing
```
It shows the diff lines with any warnings and notes, says Max may use extra credits, and asks whether to apply.

**User:** "Yes."

**Agent runs:**
```powershell
relay config set quality.default max -Yes
relay explain
```

**Answer must say:** the old and new level; that it is written, with a backup (`relay config undo` takes it back);
what a stage gets now; that a relay already running keeps its level (`relay quality max` would change it).

**User:** "Undo that."

**Agent runs** `relay config undo -Json`, shows the diff, asks, and only after a yes `relay config undo -Yes`.

**Wrong:** `-Yes` on the first run; editing relay-defaults.json; treating the first yes as covering the undo.

## 3. Create a team

**User:** "Make me a team that writes our weekly newsletter."

**Agent** proposes name, roles in order, jobs, kinds and the judge, for example `newsletter`: planner (plan) picks
topics, writer (build) drafts, checker (check) verifies facts, editor (judge) approves. It asks for an ok.

**User:** "Good."

**Agent runs:**
```powershell
relay team new newsletter -From coding
relay config set team.newsletter.description "Writes the weekly newsletter" -Json
```
Shows the diff, and after a yes runs it with `-Yes`. Then the same two steps (`-Json`, show, yes, `-Yes`) for each of:
```powershell
relay config set team.newsletter.roles -ValueFile <temp>\roles.json -Json
relay config set team.newsletter.useWhen -ValueFile <temp>\useWhen.json -Json
relay config set team.newsletter.inputs -ValueFile <temp>\inputs.json -Json
relay config set team.newsletter.outputs -ValueFile <temp>\outputs.json -Json
relay config set team.newsletter.humanGates -ValueFile <temp>\gates.json -Json
```
It rewrites `CHARTER.md` and `GUIDE.md` in the team's folder (every `## ` heading kept, no TODO), then:
```powershell
relay team validate newsletter
relay explain -Team newsletter
```

**Answer must say:** where the team lives, who does what and with which model, that nothing runs until the user says
so, and how to start it. `relay-defaults.json` is not touched.

## 4. First run

**User:** "I've never used the relay. Get me started on this project."

**Agent runs (reads only):**
```powershell
relay team
relay config validate
relay explain
```
plus reading `.ai/STATE.md`'s `## Next` and `$env:HC_TERMINAL_ID`. It explains in two or three lines and asks the one
setup message of `RELAY-AGENT.md` section 2.2 (Quality first, defaults filled in, "ok" accepts all).

**User:** "ok"

**Agent** builds the start command of section 2.3 (`ai-relay.ps1 -Folder ... -Goal ... -Stages ... -Loop ...
-MaxRounds 3 -AskEachRound -TimeoutMin ... -Team coding`), runs it once in the foreground, repeats the script's "Where"
line and the number of answers it needs, and stops.

**User, later:** "How is it doing?"

**Agent** reads `.ai\relay\status.json` and says state, stage, role, agent, round and anything that needs the user
(a `waiting` question, `needsYou`). It does not answer the relay's questions for them or touch its tabs.

**Wrong:** starting before the user answered; running the relay in the background; polling it.

## 5. Carry on after a run that did not finish

**User:** "The run stopped at 3 am. Carry on with what is left."

**Agent runs (reads only first):**
```powershell
relay resume -Folder "<project root>"
```
It shows the tasks still left in queue order (needs-you tasks apart) and the options the run had, and says nothing was started.

**Answer must say:** which tasks it would run, in what order, that a task that needs the user is named but not started, and
asks whether to start.

**User:** "yes"

**Agent runs:**
```powershell
relay resume -Folder "<project root>" -Yes
```
and reports where the run is (the AI Relay tab), as in script 4. **Wrong:** `-Yes` before the user said yes; running it while the
run is still going there (it refuses); typing the `-Tasks` list by hand when `relay resume` is available.
