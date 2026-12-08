# Changelog

## 0.6.0 (2026-12-08)

**A team says what it needs, and the relay checks it first.** `team.json` can now name the team protocol it follows
(`rtp/1`, written down in `docs/team-protocol.md`), the relay versions that can run it, what it provides, and what a
computer needs for it: programs, npm and Python packages, key names, agents. `relay team check <team>` says what is
missing and the line that installs it (it installs nothing, reads no key, never runs text from a pack, and starts the
programs it asks in an empty folder of their own, so a project's files can't run or answer for them). Before a
run, a team that misses something is asked about; overnight its queued tasks are blocked and the others run
(`teamCheck`: `block`, `warn`, `off`). `relay team validate` now also refuses programs, keys, links and large files in
a pack. New: `relay --version`, `docs/team-authoring.md`. Old packs work as before.

**Contributing is five minutes, and machines check every pull request.** `CONTRIBUTING.md` now opens with a quick start
(fork, change, `tools\check-all.ps1`, commit with `-s`, pull request) and adds sign-off rules (DCO), versioning (a
removal gets one minor release of warnings first), RFCs for changes that touch every agent (`rfcs/`), AI-assisted
contributions and where teams go. A GitHub Actions workflow runs the checks on Windows PowerShell 5.1 and PowerShell 7
(`tools\check-all.ps1`, then the engine suites that need no Herdr or agent: `tools\ci-suites.ps1`, list in
`tools\ci-suites.txt`), plus `tools\check-privacy.ps1` (secrets, `.env` files, home paths, e-mail addresses),
`tools\check-pins.ps1` (every action pinned by commit sha) and `tools\check-dco.ps1`. `check-all` also runs the privacy
and pin checks now. New: pull request template, CODEOWNERS, `SECURITY.md` (private reporting), `CODE_OF_CONDUCT.md`,
a team issue template, and `AGENTS.md` / `CLAUDE.md` for contributors' agents. Every engine suite now passes under
PowerShell 7 as well as 5.1. One small fix for users: `relay config`, `relay org` and `relay guide` typed in PowerShell 7
with `-Folder "C:\my proj\"` (a space and a last `\`) now pass the same folder as in Windows PowerShell 5.1.

**Starting and stopping is tidier.** `-Tasks` is one comma list however you type it (`T-1,T-2`, `T-1 T-2`, a PowerShell
array) and a task id with no file stops the start before any question (and, for an agent-started relay, before the tab
opens). The overnight branch is made when the first stage, lane or task starts, not at the pre-flight, so a start that
stops early leaves no empty branch; a restart the same night stays on that night's branch (`overnight.reuseBranchHours`,
default 12, 0 = always new). The relay that acts on STOP takes `.ai/relay/STOP` (and PAUSE) away itself and says so; a
new start says when it removes one left by an earlier run; a PAUSE the relay made itself goes when the run ends.

**Nothing of a run is left open, and memory is said.** Every end of a run (STOP, finish, `q`, an error, the overnight
cutoff) closes the finished stage tabs once and lists a stage that is still running (`relay cleanup` ends it); for a
Claude stage "you typed into it" now counts the prompts in its transcript, not Herdr's turn counter. A start warns when
another project's relay is running or free memory is low (`memoryWarnGB`, `memoryWarnOtherRelays`); a stage that ended
without its marker for lack of memory is reported as "failed: not enough memory" (tab, status, reports, panel), and a done
stage whose background commands Claude Code stopped for low memory gets a warning, never a failure. `docs/teams.md`, "Memory".

**Run queued tasks side by side.** `relay -Queue -Lanes 2` (or `relay config set lanes 2`) runs up to N queued tasks
at once, each in its own git worktree and branch with its own relay in an "AI Relay lane" tab. Approved lanes merge back
one at a time (`--no-ff`); the run relay is the only writer of STATE and HANDOFF, a lane's LOG lines are carried over
and its new decisions renumbered. A lane that is not approved, or that conflicts, keeps its branch and the task runs
again alone; the relay never rebases, resets, stashes or force-pushes. A new lane waits while Claude's reserve or free RAM
(`lanesRamFloorGB`, default 3 GB) is short; Stop and Pause reach every lane; a run that comes back after a reboot keeps
its lanes. Without `-Lanes` (or with 1) nothing changes. Needs a git project. `docs/teams.md`, "Lanes".

**Which tasks could share time.** `relay explain -Lanes 2` now plans which queued tasks could run side by side: it
keeps apart tasks that depend on each other, list the same file or folder in `## Files`, touch a shared file (`.ai`
state, a lock file, anything outside the repo), have no Files list or say `Lane: solo`, and says why for each pair
(`-Json` for scripts). `docs/teams.md`, "Lanes".

**The relay itself comes back after a reboot.** After a Windows Update reboot, a crash or a Herdr core restart the AI
Relay tab carries on the same run: it waits for the stage that was running (or starts it again once when only a shell
came back), keeps the queue, fix round, overnight cycle and branch, and says once how long it was down. A Stop or Pause
you asked for while it was away is honoured before any stage starts again, and a task file that can't be read after the
restart goes on as the run had read it. A run it can't restore ends with the reason and one "needs you" notice. One
relay per project stays: a lock in `.ai/relay/` holds it.
Off: `relay config set runResume false`. `docs/teams.md`, "Reboots and restarts".

**Stage terminals are labelled, watched and nudged through `hc`.** Each new stage terminal carries `relay.project`,
`relay.stage`, `relay.role` and `relay.task` labels, so `hc ls --label` lists them and `relay cleanup` finds them even
in a renamed tab. While a stage runs the relay follows `hc events` and reacts as soon as the agent finishes a turn,
asks something or ends. Before it ends or closes a stage terminal it checks it is still the one it started. A message
to an agent is sent with `hc send`, never forced: an agent that asks something gets nothing typed, and a message it
does not take is reported to you and tried again later. Older stage terminals are handled as before. Needs
herdr-core 0.1.23. `docs/teams.md`.

**Stages come back after a reboot.** A Windows Update reboot, a crash or a Herdr core restart no longer leaves a Claude
or Codex stage as an empty shell: its terminal starts the agent again on the same conversation and tells it once to
carry on (a finished stage starts nothing). Those stages start through the new `bin/agent-stage.ps1`; the relay notes
and tells you when a stage was restarted. Needs herdr-core 0.1.23. Antigravity and OpenCode stages and your own session
do not come back on their conversation. Off: `relay config set stageResume false`. `docs/teams.md`.

**"Needs you" reaches Herdr and your phone.** The AI Relay tab now reports its state: `working` while stages run,
`blocked` whenever the relay waits for you (a time limit or fix-round question, the queue approval, an approval hold or
a blocked task, the overnight pre-flight, a question in your own session), `done` when the run ends. Each of these
waits also gives one notification, and so does an error that stops the relay. `docs/notifications.md`.

**Quieter notifications.** The panel shows a toast for each thing that needs you (a question or menu, a blocked task,
a quota wait nobody can take over, a stuck stage) and for errors; everything else (model switches, takeovers, finished
relays) is collected into one digest, at most every 30 minutes and as soon as a relay or queue finishes. The digest, or
the new list button in the panel's header, opens the last 50 notifications. Settings: `notifications.digestMinutes` and
`notifications.quiet` (`relay config`). The same message about the same thing is written once per run.
`docs/notifications.md`.

**Set up AI Relay in the panel.** While your agents, your plans or a first sample run still need something, the panel
shows "Set up AI Relay (n of 7 done)". **Open** lists the `relay guide` steps with their states; each has one button:
open a page, copy a command, or change a setting (you see the diff first and only **Apply** writes). The sample step
makes the throwaway project and opens the Start dialog filled in; the relay starts only when you press Start there.
If the check fails the card says so and offers **Re-check**; **Dismiss** hides it for good. New mod:
`ai-relay-kit-guide`.

**`relay guide` for a new user.** Seven steps, one at a time: what the relay is, your agents and tools, your plans,
this project, which team its files suggest, Quality, and a 10-minute sample run on a throwaway project. Each says what
is fine, what is missing and the one thing to do. Settings change only through `relay config` (diff, then your yes),
and the sample starts only after a yes. `relay guide -Json` prints the steps for programs and changes nothing.
`docs/guide.md`.

**Ask any agent about the relay.** The guide agents follow (`RELAY-AGENT.md`) now covers more than starting a relay:
explaining it, saying how a running one is doing, changing Quality, models, the team or your plans, making a team and
reading the day's reports. Agents change settings only through `relay config`: dry run, show you the diff, apply after
your yes. A `relay config ... -Json` command that is refused (unknown key, bad value, built-in pack) now prints one
object with the reason in `errors`. Another agent for a role of a team: the guide offers this project first, then goes by
where the team comes from (a pack's `models` pick the agents of the roles they name; a copy of a built-in pack gets the
built-in's CHARTER.md and GUIDE.md) and ends with `relay explain -Team`. Example conversations:
`docs/assistant-scripts.md`; checks that the guide's commands and keys work as written: `tests/relay-assistant.tests.ps1`.

**Change settings safely.** `relay config set <key> <value>` (and `unset`) checks the whole new file, shows the diff,
asks `Apply? y/n`, backs the old file up (`usage/config-backups`, the newest 50 per file) and logs the change;
`relay config diff` shows what the last change did and `relay config undo` puts it back, and again re-applies it. Only
the changed text changes: order, spacing and your help texts stay. `-Project` for a project's profile, `plans.*` for
your plans, `team.<name>.*` for your own packs (built-in ones are read only). Without a person to ask it is a dry run;
`-Yes` is for after you have seen the diff. `get` now also answers for a role field the file leaves out, and no longer
shows a team's `quality.escalate` as in use. `docs/config.md`.

**`relay config`: see and check every setting.** `relay config keys` lists the settings with type, default and help;
`relay config get <key>` shows the value in use and which file (or built-in default) decides it, `-Project` for a
project's profile and `-Json` for programs; `relay config validate` checks the settings files and team packs and names
file and key for each problem. For a team, `get` answers as a relay loads it: your `teams` entry over the pack (a
pack's Quality counts only when its roles do), the old `roles` map over the coding team's agents. All three only read.
`docs/config.md`.

**A morning card in the panel.** When something needs you or a task got done, the panel shows the day's roll-up at the
top (today's, or yesterday's while today has nothing to say): "Needs you (N)" rows that open the project's report, how
many tasks got done in how many projects, how many were not approved, **Open day page** and **Dismiss** (for that date
only). Without a roll-up the panel looks as before. `docs/teams.md`.

**Run reports.** Every run that ran a stage writes `.ai/reports/<date>-<team>.md` in the project (outcome first: done,
need you, not approved, not started; then what needs you, what got done, risks, cost and links) and one line in
`.ai/reports/runs.jsonl`, and commits only those two. `"reports": false` in relay-defaults.json turns it off.
`docs/teams.md`.

**A day's roll-up.** After a run that wrote its report, `usage/daily/<date>.md` and `.json` cover every project and team
the relay worked on that day: needs you first, then what got done, the risks and the time. `relay report [today|yesterday|
yyyy-MM-dd] [-Open]` prints or opens it. A failure prints one line and never changes the run; a bad line in a project's
`runs.jsonl`, or one that can't be read, is noted and skipped, never the whole day. `docs/teams.md`.

**org.md: rules for every team.** One optional file (`~\.agents\org.md`, and `.ai\org.md` for one project) holds
approvers, tone and what is never done without you. Every stage of every team gets a short form of at most 12 lines
and the file's path. `relay org init` creates it from a template, `relay org show` prints what each team gets.
Without the file nothing changes. `docs/teams.md`.

**Quality in the overnight box.** *Make overnight* / *Limits* has the Start dialog's Quality choice. *Default* (it
shows the level the relay runs now) changes nothing; *Standard*, *High* or *Max* apply from the next stage for the
rest of the run (`relay quality <level> -SwitchScope run`). The box now also says why when the relay refuses a change,
instead of closing as if it had worked.

**A team pack can set up its working folder.** `relay team install <name> -Studio <folder>` makes the folders and
copies the files and tools the pack's team.json lists under `studio`. A file of yours that differs is kept unless you
answer yes or pass `-Force` (the old copy is saved); a `.env` is never written. `relay team show <name> -Studio
<folder>` says what is there. `docs/teams.md`.

**A stage can say it needs you (blocked).** A task whose title says `status: blocked`, with a `Blocked:` line, gets no
more stages; the queue goes on and you are told (notification, "Needs you" in the summary and the night report,
`needsYou` in status.json). Set the status back and Resume, or start it again. `docs/teams.md`.
The panel shows it: a "Needs you (N)" line above the panel (click it for the relay card), a "needs you" queue row with
the `Blocked:` text, why a queue paused for it, and "needs you (N)" in the relay drawer's line.

**Quality levels: Standard, High, Max.**
- **One setting for the whole relay.** `relay -Quality standard|high|max`, a task's `Quality:` line, and `relay quality <level>`
  while it runs. Levels work by role kind (plan, build, check, judge), so every team gets them. High (the default) keeps today's picks.
- **Headroom and escalation.** Max drops to High for a stage whose first pick has no headroom. A failed round raises the
  next fix round's build and judge one level, also when no Quality was set. `"quality": { "escalate": false }` in
  relay-defaults.json turns that raise off (default on); a team's or project's `quality.escalate` is ignored with a
  warning, and `relay explain` shows on or off.
- **Cost.** Max, and a raised fix round, can use extra credits (on Claude, one step up from Opus is Fable).
- **Second opinion at Max.** A risky task (`risk=high` or `Quality: max`) approved at Max gets one more judge on a
  different model. An unfinished second opinion does not approve. When no other model is available (with the shipped
  chains the judge has one at Max) it is skipped with a note; set `quality.levels.max.judge.secondOpinionSpec`.
  Its verdict is a heading in the task's Review: Resume after `-PauseOnUnapproved` never takes a rejected or unfinished
  second opinion as approved. `relay explain` names the second judge, or says why there is none.
- **Per team and your own cells.** A team's `quality` map (team.json, or relay-defaults.json `teams.<name>`) and a
  `"quality"` block in relay-defaults.json (shipped as default high). `relay team validate` checks the map.
- **Docs:** `docs/model-selection.md` "Quality levels" and `docs/teams.md` "Quality per team". The agent's relay dialog asks Quality first.
- **Start AI relay dialog:** one *Quality* row (Default / Standard / High / Max). *Default* passes nothing, so a
  dialog you don't touch starts the same relay as before. Effort and Model per role moved under *Advanced*, which
  starts open when you had set either. Both are remembered per project.
- **Added: the level in the panel and drawer.** Each stage row shows a Quality pill (a dot and tooltip when the relay
  noted why) and marks a second opinion; the drawer's stage line names the running stage's level. A narrow panel
  leaves a plain High pill out.
- **Tests:** `relay-quality`.

**Several teams in one run.**
- **Queue tasks pick their team.** A task file's header may say `Team: <name>` and `Depends: T-001`. Each task runs
  with its own team's roles, judge and charter; it waits for what it depends on, and what can't run is shown as
  blocked with the reason.
- **Handoffs.** An agent asks another team for work with `.ai/handoffs/H-001.md`; the queue turns it into a task of
  that team, commits both files and marks the handoff done when the task is.
- **The queue planner** is told every installed team, so a goal can be split across them.
- **Shown everywhere:** `relay explain -Tasks`, the AI Relay panel, `status.json`, the overnight report.
- **Note:** `Depends:` / `Depends on:` lines in older task files were ignored before; a queue now waits for them.
- **Docs:** `docs/teams.md` "Several teams in one run". **Tests:** `relay-multiteam`.

**Team packs: a team is a folder you can copy.**
- **Packs.** `teams/<name>/` holds `team.json` (roles, optional models), `CHARTER.md` (how the team works, named in
  every stage's instructions) and `GUIDE.md` (for you). Looked up in this order: `relay-defaults.json` `teams`, the
  project's `.ai/teams/`, `~/.agents/teams/`, then the built-in `teams/`. The kit ships the coding pack and a template.
- **Commands:** `relay team list | show <name> | validate <name> | new <name> [-From <team>] | install <name>`.
  `-Team <name>` works for any pack; `install` copies a pack's skills for your agents and backs up changed ones.
- **Start AI relay** lists pack teams too. While it is still reading the team you last used, Start waits.
- **Docs:** `docs/using-teams.md` (running a team) and `docs/teams.md` (making one).
- **Old configs keep working.** A team in `relay-defaults.json` wins over a pack of the same name, with a warning.
  The shipped `relay-defaults.json` still has `teams.coding`, so `relay team` and `relay explain` show that warning.
- **Tests:** `relay-packs` (loader, validator, commands) and two install checks.

**Fixed.**
- Start AI relay lists a team written in `relay-defaults.json` as `{ "roles": [...], "quality": {...} }`, with those roles; an entry with only `quality` no longer hides the pack of that name.
- `relay quality` with options but no level (`relay quality -SwitchScope run`) prints the usage line, not a PowerShell error.
- A queue run's header no longer shows the run team's first pass as if every task ran it: it says what is planned, what
  the team's tasks run, and that a task's `Team:` line picks another team.
- `tests/test-setup.ps1` no longer leaves a `Microsoft\` folder (PowerShell's module cache) in the folder it was run from.
- `relay switch executor=claude:sonnet@high[,tester=haiku]` and `relay explain T-001,T-002` typed in PowerShell work:
  cmd cut them apart at `=` and `,`. `relay switch` without a spec prints the usage line.
- Ending an abandoned stage no longer takes an unrelated process for one of the stage's (Windows reuses process ids, so a
  stranger could be force-closed with it), and waits up to 10 s for its processes to go before saying one still runs.
- Panel: a level set with `relay quality` is worded in the tooltip, and stage numbers like 40 stay on one line.
- `relay explain` and `relay resume -Json` work without the Herdr app: they only read and print (runs and clean-up
  still need it). The kit's CI machines have no Herdr, so three suites failed there.
- `tests/test-setup.ps1` no longer needs Claude Code, Codex or agy installed to pass.
- **Setup**: the kit version is 0.6.0.

## 0.5.3 (2026-12-03)

**Less memory: finished tabs close as soon as their work is done.** Every open tab keeps its agent running, and a
finished Claude stage holds about 600 MB.
- **Stage tabs** close right after their stage is done (once the relay has read its result), not when the whole run
  ends, so a fix loop or an overnight queue no longer keeps every finished agent alive. Failed stages, your own session
  and tabs you typed into, or added a pane to, still stay. `relay-defaults.json` `closeDoneTabs`: `"stage"` (default),
  `"run"` (the old behaviour) or `false`.
- **Fix:** a finished relay now really ends. Its summary showed the git history through a pager, so the relay waited at
  the pager's `:` prompt forever. It now prints the last 15 commits.
- **AI Relay tabs:** a new relay closes the project's earlier, finished *AI Relay* tabs. An overnight or queue run
  closes its own tab when it has finished (`closeRelayTab`: `"overnight"`, `"always"` or `"never"`); a daytime run
  keeps it so you can read the summary. An old tab closes only when nothing runs in it: its shell is back at the plain
  `PS C:\...>` prompt. With a custom prompt (oh-my-posh, starship) old tabs stay open; `relay cleanup` closes them.
- **Tests:** `relay-stop` checks when stage and relay tabs close and that the summary never opens a pager.
- **Setup**: the kit version is 0.5.3.

## 0.5.2 (2026-12-03)

- **Fix:** a relay started by an agent with a bad `-Stages`, `-Loop`, `-Effort` or `-Model` now stops at once with
  the error. Before, the agent was told the relay had started, and only the relay's new tab showed the error.
- **Tests:** `relay-modelcheck` (the start-up option checks) now ships with the kit.
- **Setup**: the kit version is 0.5.2.

## 0.5.1 (2026-12-03)

- **Panel stage rows:** a remote relay's tooltip shows the machine-prefixed terminal ID; on a narrow panel the
  token count moves to the tooltip, so the model name fits beside the ID chip; minutes are rounded (`105m`).
- **Terminals:** group headers have a fixed height, so a short list fits exactly and no longer scrolls a little.
- **Setup**: the kit version is 0.5.1.

## 0.5.0 (2026-12-03)

**Any team gets every relay feature.** Behaviour is keyed on what a role does, not what it is called.
- **Role kinds.** Every team role has a kind: `plan`, `build`, `check` or `judge` (guessed from the coding names, `once`
  and `judge` when left out). A video team (producer, cutter, editor, qc, director) or a marketing team now gets the
  effort floor, PASS/FAIL, escalation, step-down, skip-when-done, the refiner, the commit nudge and exploration that
  only the coding names got before. Per-role `caps` turn single features off or on (e.g. a qc that must not use free
  models). See `docs/teams.md`.
- **Two build roles work.** When a cutter commits, the editor after it still runs (skip-when-done is decided once
  per pass).
- **Clear errors.** A misspelled `kind` stops the start with the team and role named; an unknown cap name warns.
- **Panel and Start dialog know kinds.** Build roles of any team show and keep the high-or-above effort; roles take
  their kind's colour; the queue shows each task's build agents. Non-coding planners are asked only for task size
  and risk.

**Terminal IDs where you need them.** The ID `hc` uses (e.g. `t1k6`) was only in tooltips.
- **Ctrl+Alt+T: Terminals.** Every live terminal by space and tab, with its ID, agent and folder, and the relay
  project, role and stage that owns it. Type to filter, Enter goes to it (a terminal with no tab here opens as a
  peek), *copy* copies the ID. It is a mod of its own (`ai-relay-kit-terminals`), so it works in any layout; also
  in the AI commands list. Copy the new folder and add the new key from `keys.json` to yours.
- **Panel and pill.** Each stage row and the relay header show the terminal ID as a chip (click copies it); the
  pill's tooltip names the stage and relay terminals. A remote project's IDs carry its machine (`box/t1k6`).
- **check-all** now really syntax-checks the mods: on Node 22 `node --check` passed ES-module files even with
  syntax errors, so each file is now checked as a module.
- **Fix:** a run without fix rounds (`-MaxRounds 0`) no longer stops at the start because a `-Model` doesn't fit
  an agent that only the fix loop would use.
- **Setup**: the kit version is 0.5.0. Your relay-defaults.json is kept; your own teams' roles get a guessed kind,
  so add `kind` where the guess is wrong (`docs/teams.md`).

## 0.4.1 (2026-12-03)

**The relay knows your plans, waits less, and never loses or mixes up work.** Four rounds of fixes from real
overnight runs (27 Nov - 3 Dec).
- **Knows your plans.** Copy `subscriptions.example.json` to `subscriptions.json` and fill in your Claude, Codex and
  Antigravity plans. A model your plan doesn't include is never picked. `relay explain` and the queue start flag a
  chain that names one (PLAN ERROR), warn when every member of a chain draws on one quota, and suggest another vendor
  that has quota now. Even without the file, the relay reads which quota groups your Antigravity plan has
  (`agy -p /usage`) and Codex's plan type.
- **Plan lines with their age.** The relay start, the overnight pre-flight and `relay explain` show one line per
  vendor. A number older than its window, or read before the window reset, shows as `?%`, never as current.
- **Shorter, smarter quota waits.** When an agent hits a limit, the next member of the stage's own chain takes over
  at once (also in a final `!` chain). While a stage waits, fresh numbers and the reset time the agent showed decide,
  not the old limit text left on screen. New `fallback.quotaWaitMaxMinutes` (60): overnight, a stage that waited
  that long ends with its work kept; in the daytime the relay asks. Waiting time no longer counts against the
  stage's time limit. One notification per wait instead of one a minute.
- **Real Antigravity quota per group**, project `deny`/`fallback` lists in `.ai/relay-profile.json`, and final chains
  (`!`): the relay waits rather than silently swapping in a model you didn't choose, and says why.
- **Stopped means stopped.** A stage the relay gives up on is killed and its work saved as a WIP commit (secrets
  checked; files that were already uncommitted before the stage are left alone). At 75 % of a stage's time the agent
  is asked to commit. Finished tabs close. `relay cleanup` clears dead relays. STOP now also ends a quota wait.
- **Never types into menus.** Before any nudge the relay checks the agent's screen for a menu, picker or question,
  and after a nudge it checks the model is still the right one.
- **OpenCode stages** run through `bin/opencode-stage.ps1`: Herdr shows them working, idle or blocked, and OpenCode
  quits once the stage is done.
- **Fixes:** the panel could not load project data in 0.4.0 (`protoFile` was missing in `lib.js`); credit errors
  are caught; a dead relay is no longer shown as running; queue status names the current task and the right agent.
- **Tests:** the `relay-plans`, `relay-fallback`, `relay-stop` and `relay-opencode` suites now ship with the kit.
- **Setup**: the kit version is 0.4.1. Your relay-defaults.json is kept; `subscriptions.json` is optional.

## 0.4.0 (2026-11-27)

**Smart model selection: the planner does the heavy lifting, the relay picks the model, and it learns every day.**
- **The planner plans the work, not the models.** On a new project it writes `.ai/relay-profile.json`: the project
  type (13 types, from landing page to web app), its complexity and risk, and an OpenRouter budget. It splits the work
  into tasks with one kind of work each and labels them `Labels: kind=ui, size=M, risk=low` (14 kinds).
- **Labels pick the agent and model** for every role, across all four agents. For example: assets go to Codex (image
  generation), UI to Antigravity, copy and logic to Claude Sonnet, review to Opus. Risk and size adjust the tester and
  reviewer. Equally good choices start on the plan with the most quota left.
- **Large or risky tasks get a refiner** that sharpens the task file before it is built.
- **Five levels, most specific wins:** a live switch, the task's `Relay:` line, its labels, the run's options, the
  project profile, then your defaults. `relay switch executor=claude:sonnet@high` changes the next stage without
  stopping the relay; `relay explain T-012` shows what each role would get, and why.
- **Spends less:** after a small fix, testers and reviewers step one model down. A free tester is never the only check,
  and a tester that passed what the reviewer then failed is upgraded. Every relay has an OpenRouter budget per run and
  per stage. The executor is skipped when the work is already committed. The PC stays awake while a relay runs.
- **Learns day by day:** every task's outcome is recorded. `tools/selection-tuner.ps1` scores each kind, role and
  model. It applies only safe changes itself (it demotes models that stall or miss, and moves a cheaper model of the
  same agent first when it did as well); anything else is a proposal you accept in the panel. Every change can be
  rolled back. 1 in 10 low-risk tasks tries a cheaper model so it can learn.
- **Model report:** day by day, by task kind, the tuner's changes, and what was saved compared with running everything
  on Opus.
- **Daytime permissions, opt-in per project:** list a project in `permissions.skipProjects` (or run with
  `-SkipPermissions`) and its agents start without permission checks, as overnight runs do. The list is empty by
  default.
- **Panel and floating pill:** Pause and Stop show at once as "pausing/stopping after this stage", with buttons to undo
  them. A relay that stopped responding stays visible as a grey pill. A new *Selection tuner* card shows proposals.
- **Fixes:** a queue task no longer inherits the previous task's fix-round number.
- **Setup**: the kit version is 0.4.0. Your relay-defaults.json is kept; copy the new `selection` and `permissions`
  blocks from the kit's file to use the matrix and profiles (without them the relay behaves as before).
## 0.3.1 (2026-11-25)

- **The LOG stays complete.** When a stage finishes without writing its line in `.ai/LOG.md` (some OpenCode models
  skip it), the relay writes one for it (signature, role, task) and commits only that file, as `ai-relay`. Other
  uncommitted work is left alone.
- The stats still record that the agent skipped it (`logFilled`), so the protocol score and the model scout stay honest.
- **Setup**: the kit version is 0.3.1.

## 0.3.0 (2026-11-25)

**Model scout: OpenRouter's new models, graded for your relay.**
- `tools/model-scout.mjs` pulls credible data every day: OpenRouter's model list (price, context, tool calling),
  per-provider uptime, the Artificial Analysis Intelligence Index and Vals Index (from OpenRouter's rankings data),
  OpenRouter's coding usage per task (implementation, testing, code review, planning) and Terminal-Bench. Sources
  older than 180 days (today SWE-bench Verified and Aider) are skipped automatically, never guessed.
- It scores each candidate per role. Your own measurements weigh most: `tools/model-bench.ps1` runs small relay
  tasks with a known right answer (tester: find 2 planted bugs; executor: make acceptance tests pass; reviewer:
  catch a planted problem) and checks every protocol step.
- Changes: the tester list updates itself, only on measured evidence; executor, reviewer and planner get proposals
  you Accept or Dismiss in the panel. Paid models are benchmarked only when credible data says it's worth it and
  within a cap; free ones any time. Every change is logged with its reason (`usage/model-ledger.jsonl`).
- Trials: 1 in 5 tester stages may try the scout's trial model (free models, projects that allow them).
- **Signatures**: the relay tells OpenCode its exact signature (`opencode-cli/<model>`), so LOG lines, commits and
  done files always name the model that did the work, also after a switch.
- Needs Node (already there with OpenCode). **Setup**: the kit version is 0.3.0.

## 0.2.1 (2026-11-25)

- **Fix: OpenCode now gets the shared protocol.** Setup step 3 adds it to `~/.config/opencode/AGENTS.md` (OpenCode's
  global rules), next to Claude, Codex and Antigravity. Before, OpenCode stages were told to follow a protocol they
  had never seen, so they skipped the LOG line and signed wrongly. Measured on a tester benchmark (a task with two
  planted bugs): with the protocol, OpenCode on Nemotron 3 Ultra (free) and on DeepSeek V4.1 Flash both found both
  bugs, left the production code alone and kept every protocol step.
- **Protocol**: OpenCode's signature surface is `opencode-cli` (for example `opencode-cli/deepseek-v4.1-flash`).
- **Setup**: the kit version is 0.2.1.

## 0.2.0 (2026-11-25)

**Quota no longer stops a relay.**
- **Fallback when an agent runs out:** a limit that resets within 20 minutes is waited out; otherwise Antigravity
  switches model inside the running session (its Gemini models share one quota, so it moves to its Claude models),
  and a Claude or Codex stage is handed to another agent in a "(takeover)" tab that continues from the repo's state.
  No quota wait lasts longer than 30 minutes. Antigravity's model picker saves its choice as your default; the relay
  puts your default back.
- **Quota planner:** frontier agents first; relay stages use Claude only up to 75 % of its 5-hour limit (the
  reviewer up to 90 %), so your own Claude chats keep working; before each stage the relay skips an agent that
  probably can't finish it (learned from your past stages); near a limit the tester (and the reviewer in fix rounds)
  starts one effort step lower, never the executor.

**OpenCode + OpenRouter as an optional fourth agent.**
- The relay picks an OpenRouter model per role from live data (listed now, tool calling, quota left, within your
  key's budget, paced weekly), uses it as a backup when your plans run out, and measures its exact cost.
- Free models stay off until you allow them per project (`opencode.freeModelProjects` in relay-defaults.json):
  their providers may keep what they're sent. No key, no OpenCode stages.

**Measured, so it can be tuned.**
- Every stage of every agent is recorded (`usage/model-stats.jsonl`): model, minutes, tokens, cost, round outcome,
  quota switches, and whether the agent kept the protocol (LOG line, signature, its own commit).
- `tools/model-report.ps1` writes a report with charts (pass rate, cost, minutes, protocol kept, rounds to
  approval, OpenRouter price history) and suggestions; `-Apply` makes only the safe ones.

**Easier to watch.**
- Panel: plan use with "safe until ~HH:MM", Claude's reserve, Antigravity outages, the OpenRouter week budget, a
  Models card (Open report, Update, Apply safe), a switch mark on stages that fell back.
- Notifications when a stage switches model, another agent takes over, the relay waits for quota, or it finishes.
- The Start dialog shows an estimate from your past stages (minutes, plan use, cost, per fix round).
- The relay tab prints one line per stage; the full task is in `.ai/relay/stage-N.task.txt`.
- Setup: two new steps, "OpenCode + OpenRouter (optional)" and "Live usage and model report" (two Windows tasks).
- A relay never opens in another project's Herdr space; one relay per project (from 0.1.2).

- **Setup**: the kit version is 0.2.0, so the panel offers to update relay files copied by older versions.
- **Setup fixes (found by installing this release on a real machine)**: Remove no longer deletes a relay file that
  was already there with the same text, no longer re-saves programs.json when every entry was already yours, and
  leaves Windows tasks you set up yourself alone. Step 5 shows "Already there" when your + menu has the entries.

## 0.1.2 (2026-11-25)

- **Fix: a relay never lands in another project's space.** Herdr names an unnamed space after its first terminal's
  folder, while its saved folder can belong to a different project. The relay (and the *Start AI relay* dialog) used
  the saved folder, so a relay could open its tabs in the space the sidebar showed as another project. Now a space is
  used only when its running terminals work in this project alone; otherwise the relay opens its own named space
  (with just the *AI Relay* tab).
- **One relay per project**: starting a second relay on a project whose relay is still running is refused with a
  clear message.
- **Clearer start from an agent**: the relay says where it runs ("space …, tab 'AI Relay'") and how many answers it
  needs (overnight: one y for the pre-flight; queue: one y), and shows its tab when it asks right away.
- **Panel**: follows the tab you look at, so it always shows the same project as that tab.
- **Sturdier stage tabs**: when Herdr is slow to acknowledge a new stage tab, the relay finds it by a unique name
  instead of opening a duplicate.
- **New relay options**: `-PauseOnUnapproved` holds a queue when a task is still not approved after its fix rounds
  (approve it in the task file, then Resume); `-KeepPermissions` keeps normal agent permissions in overnight mode.
- **Docs**: a plainer pitch in the README and the herdr.dev gallery text (RECIPE.md).
- **Setup**: the kit version is 0.1.2, so the panel offers to update relay files copied by older versions.

## 0.1.1 (2026-11-24)

- **Panel**: a relay that was started before *Make overnight* existed now shows a greyed **Overnight n/a**
  (its tooltip says to start the relay again) instead of a Make overnight button that could do nothing.
- **README**: install straight from GitHub (`add this mod: github.com/farukEncoded/herdr-ai-relay`), which works
  before the herdr.dev gallery lists the mod; the herdr.dev line now names the real owner.
- **Setup**: the kit version is 0.1.1, so the panel offers to update relay files copied by 0.1.0.

## 0.1.0 (2026-11-24): first public release

- **Relay**: runs a project through a team of agents, each in its own Herdr tab. The built-in coding team is
  planner → executor → tester → reviewer, with fix rounds until the reviewer approves.
- **Teams**: custom teams with a job per role, `once` roles and one judge (`relay-defaults.json`).
- **Run types**: Full, Build, Review, and Queue (plan a big goal into tasks, approve them, then a mini-relay per
  task with agents chosen from each agent's strengths).
- **Start it anywhere**: the *Start AI relay* dialog (Ctrl+Alt+R), `relay` in PowerShell, or `relay` typed in Claude
  Code, Codex or Antigravity, with "me" roles for the calling agent.
- **Effort and model per role** (Recommended, agent default, or custom); the executor always runs at high effort or
  above.
- **AI Relay panel**: the project's Next list, status and recent work; live stages with agent, model, effort,
  minutes, tokens and cost; Claude and Codex plan usage; Pause, Stop and Make overnight.
- **Overnight mode**: unattended runs that skip agent permissions on purpose. They work on their own branch (never
  pushed), run until a time, a number of cycles or until done, and start with a pre-flight. A watchdog handles
  stalls and usage limits, and a morning report is written. Running relays can switch to overnight or change their
  limits.
- **Stage clean-up**: agents stop what they start, and the relay stops servers or test runs a stage left behind.
- **Resilience**: the relay waits out Herdr restarts, and an error that ends a relay is shown in the panel.
- **Codex**: stages start with `--approve-for-me`. The Windows sandbox mode is configurable (`codexWindowsSandbox`).
- **Setup screen**: detects agents and links to their official install pages, copies the engine, and adds the
  shared protocol per agent (with backups). It also adds `relay` to PATH and fills Herdr's + menu. Remove undoes
  everything.
- **Also included**: the handoff viewer (Ctrl+Alt+H), the AI commands list (Ctrl+Alt+A) and an optional floating
  relay drawer.
