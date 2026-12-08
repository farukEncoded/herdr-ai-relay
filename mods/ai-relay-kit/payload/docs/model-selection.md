# Model selection in the AI relay (D-034, D-035)

The relay picks agent, model and effort **per stage**. The aim: the cheapest choice that still does the job well,
moving seamlessly to another agent or model when one runs out, stalls or gets too expensive.
The code is in `relay-select.ps1` (parsing and merging), `ai-relay.ps1` (`Select-StageModel`, the stage loop) and
`tools/selection-tuner.ps1` (the daily tuner).
To see what any setting named here is right now, and to check the files: `relay config` (`docs/config.md`).

## 0. The planner does the heavy lifting (D-035)

**1. The project, once.** On a project without `.ai/relay-profile.json`, the planner first decides what kind of project it is and writes that file:

```json
{ "projectType": "content-site", "complexity": "M", "risk": "medium", "default": "content-site",
  "budget": { "runCapUsd": 1.0 }, "why": "twelve service pages with claims to check" }
```

- **Project types** (`selection.projectTypes`): landing, brochure, content-site, blog-cms, ecommerce, booking, web-app, pwa, dashboard, api-backend, redesign-migration, bulk-content, brand-assets.
- Each type names the profile that tasks without labels use, the kinds of tasks such projects usually need, and an OpenRouter budget.
- When complexity is L or risk is high, the planner itself thinks at xhigh from then on.

**2. Tasks with one kind of work each, labelled.** Every task file gets:

```
Labels: kind=ui, size=M, risk=low
```

- **Kinds:** ui, content, bulk, assets, logic, backend, data, integration, deploy, bugfix, refactor, tests, docs, research.
- **Size:** S = a small change in a few files; M = one feature or page set; L = many files or a new subsystem.
- **Risk:** high = payments, accounts, personal data, legal claims, or a live site at stake.
- The planner writes a `Relay:` line only to override, with the reason in Notes.
- The planner's prompt also gets a short "what worked in past relays" summary from the tuner.

**3. Labels to models (the kind matrix, `selection.kinds`).** Each kind has chains across all four agents, so the planner doesn't pick models:

| Kind | Executor | Tester | Reviewer |
|---|---|---|---|
| ui | Antigravity Hydrogen, then Sonnet | Sonnet | Opus |
| content | Sonnet | Haiku, then Sonnet | Sonnet |
| bulk | Sonnet, then OpenCode DeepSeek | Haiku, then OpenCode | Sonnet |
| assets | Codex Sol (image generation), then Antigravity | Haiku | Sonnet |
| logic, data, integration, refactor | Sonnet ~ Codex Sol | Sonnet | Opus |
| backend | Sonnet xhigh ~ Codex Sol | Sonnet high | Opus |
| deploy, tests | Codex Sol ~ Sonnet | Sonnet / Haiku | Opus / Sonnet |
| bugfix | Sonnet xhigh, then Codex Sol | Sonnet | Opus |
| docs, research | Sonnet / Opus | Haiku | Sonnet |

- `a ~ b` = equally good: the one whose plan has more quota left starts. Claude's headroom counts against its 75 % reserve.
- **Risk** on top: high â†’ tester Sonnet@high and reviewer Opus@xhigh; low â†’ reviewer Sonnet.
- **Size L** â†’ the executor thinks at xhigh.
- The labels are the task's own level, so they beat a run-wide `-Model`. A `Relay:` line still beats the labels.
- **Aliases (T-052, D-099):** planners also write `kind=test`, `kind=testing` and `kind=fullstack`. They are known: `test` and
  `testing` get the `tests` chains, `fullstack` gets `backend`'s, and the stage records the kind it stands for (so it learns with
  it); `relay explain` shows `kind=tests (written test)`. A kind your `selection.kinds` lists under the written name always wins
  over the alias, and an alias only counts while its target is listed. A name starting with `_` (`_help`) is never a kind. Any
  other kind still prints "unknown kind ..." and uses the other levels, once per task per run (it was once per stage). A project's
  `deny` rule that allows `tests` also allows a `kind=test` task.

**4. The refiner.** A task of Size L or Risk high gets a refiner stage (Opus, else Codex Sol) before its first build. It sharpens the task file (approach, files, testable criteria, test plan, pitfalls) and writes no production code. A task whose work is already committed skips it.

**5. Exploration.** 1 in 10 low-risk tasks (not Size L) tries one model cheaper for the executor and tester, on Claude or Codex only. It never touches the reviewer, paid OpenRouter models, or models named at the stage, task or run level. This is how the relay learns where Haiku is enough.

**6. The daily tuner** (`tools/selection-tuner.ps1`, run by the supervisor with `-Apply`):
- **Score:** for each kind Ã— role Ã— model, a stage counts as good when its round was approved, it didn't stall, and (for a tester) it didn't miss a failure. Only with at least 5 stages (`selection.tuner.minSamples`).
- **Safe changes it applies itself:**
  - demote a model whose stall or miss rate reaches 30 %;
  - put a cheaper model of the same plan agent first when it scored at least as well (Claude: haiku < sonnet < opus < fable; Codex: luna < terra < astra < sol).
- **Proposals for you** (Accept or Dismiss in the panel's *Selection tuner* card): another agent, or a dearer model, that did at least 15 points better. Reviewers are only ever demoted.
- **Where it lives:** changes go into `usage/selection-tuning.json`, an overlay on the kind matrix; `relay-defaults.json` is never edited. Every change is in `usage/selection-ledger.jsonl`; undo one with `tools\selection-tuner.ps1 -Rollback <id>`.
- **Its data:** `usage/model-stats.jsonl` (every stage, now with kind, size, risk, project type, exploration, quota pool), `usage/task-outcomes.jsonl` (every task: approved first time or after how many rounds, fix size, misses, stalls, takeovers, cost, the models used), and `usage/tester-misses.jsonl`.
- **The model report** adds three sections: *Day by day* (tasks approved first time, stalls, cost), *By task kind* (the tuner's scores) and *Selection tuner*. It also estimates the Claude API cost saved by not running everything on Opus.

## 1. Five levels, most specific wins

| Level | Where it comes from | Example |
|---|---|---|
| stage | `relay switch` while a relay runs (`.ai/relay/SWITCH.json`) | `relay switch reviewer=claude:opus@xhigh` |
| task | the task file's `Relay:` line, read again before every stage | `Relay: profile=content, tester=claude:haiku` |
| kind | the task's `Labels:` line through the kind matrix and the tuner's overlay (D-035) | `Labels: kind=ui, size=M, risk=low` |
| run | `-Profile`, `-Stages`/`-Loop`, `-Model`, `-Effort` given at start | `-Profile release` |
| project | `.ai/relay-profile.json`, its `default` profile | `{ "default": "content" }` |
| global | `relay-defaults.json` `selection.profile`, then the team's agents and efforts | `"profile": "team"` |
| pack | the team pack's `models` (D-051), used only for what nothing above names; treated like global | `"editor": "claude:sonnet@high"` |

`-Stages` and `-Loop` count as a run-level choice only where a role's agent differs from the team's. The Start dialog and agents always pass them, so repeating the team's defaults must not beat a task line or the project profile. `-Effort none` means each agent's own default effort for this run.

**Fields merge one at a time:**
- **Agent:** comes from the most specific level that names one.
- **Model:** comes from the most specific level that names one that belongs to that agent. A model for a different agent is ignored, with a note.
- **Effort:** works the same way as the model.

So with `Relay: tester=claude` in the task and `-Model tester=sonnet` for the run, the tester runs `claude:sonnet`. When no level names a model, the agent gets `selection.agentModels` (Claude: planner Opus, executor Sonnet, tester Sonnet, reviewer Opus). Agents not listed there use their own default model.

**Role keys (D-040).** Every role-keyed setting — the kind matrix chains, `profiles`, `agentModels`, `typicalTokens`, `stepDown.roles`, `explore.roles`, `escalate`, `fallback.lowerEffortRoles`, `commitNudgeRoles`, and a task's `Relay:` line — is looked up for the role **name**, then its kind's legacy key (`plan` = planner, `build` = executor, `check` = tester, `judge` = reviewer), then `*`. Within a layer the name beats the legacy key, which beats `*`; a more specific layer's legacy key beats a less specific layer's name. So a video `editor` (kind build) inherits the executor chains until someone gives it its own; the refiner is not a team role and never falls back to the planner (`Role-Keys` returns only `refiner`, `*`).

## 1b. Quality levels: Standard, High, Max (D-043, D-055 to D-058)

One setting for the whole relay: how much model and effort each role gets. It works by the role's **kind** (plan,
build, check, judge; see [docs/teams.md](teams.md)), so every team gets the same three levels. The built-in table is
`Get-QualityDefault` in `relay-select.ps1`; the run-time rules are in `ai-relay.ps1`.

**The three levels**
- **Standard**: cheaper. The planner thinks one effort step lower. The executor takes the next cheaper model on its
  ladder and keeps its effort at high or above. Checks and the judge think one step lower (checks not below low, the
  judge not below medium). No refiner. Step-down stays on. OpenRouter caps: 50 %.
- **High** (default): today's picks. Nothing is added, so existing settings behave as before.
- **Max**: strongest. The planner, executor and judge take the next stronger model on their ladder, and every role
  thinks one effort step higher. The judge gets a second opinion on risky tasks (below). Refiner always, no step-down
  in fix rounds, OpenRouter caps: 150 %. On Claude, one step up from Opus is Fable, which may use extra credits; a
  model not on your plan (`subscriptions.json`, section 5c) is never picked.

**The built-in table** (`inherit` = the choice from the layers below; `down` / `up` = one model step on the agent's
ladder, never below its floor; effort = steps on low < medium < high < xhigh < max. The floors: planner none, checks
low, judge medium, executor high.)

| Kind (roles) | Standard | High (default) | Max |
|---|---|---|---|
| plan (planner) | inherit, effort -1 | inherit, effort 0 | up, effort +1 |
| build (executor) | down, effort 0 (never below high) | inherit, effort 0 | up, effort +1 |
| check (tester) | down, effort -1 | inherit, effort 0 | inherit, effort +1 |
| judge (reviewer) | inherit, effort -1 | inherit, effort 0 | up, effort +1; second opinion on risky tasks |

| Level setting | Standard | High | Max |
|---|---|---|---|
| refiner (sharpens a task before its first build, section 4) | never | auto (Size L or risk high) | always |
| stepDown (fix rounds, section 4) | on | on | off |
| budgetShare (OpenRouter caps per stage) | 0.5 | 1 | 1.5 |

**Which level applies, and which picks it may change (D-055, D-056)**

Which level applies, first one wins: a live `relay quality` (below); the task's `Quality:` line; `-Quality` on the
command line; the team's quality `default`; the global `quality.default` in relay-defaults.json (built in: High).

Which picks a level may change, from the top. A level only changes the picks below its own layer:
1. The task's `Relay:` line and `relay switch`: never changed by a level.
2. The task's `Quality:` line: changes layers 3 to 8.
3. The task's labels (`Labels: kind=...`, through the kind matrix).
4. Run options: `-Model`, `-Effort`, `-Profile`, `-Stages`, `-Loop`.
5. `-Quality` on the command line: changes the project profile and the layers below it. Not labels or run options.
6. The project profile (`.ai/relay-profile.json`).
7. The team's own choices and its quality map (team.json, or relay-defaults.json `teams.<name>`).
8. The global choices in relay-defaults.json.

**While a relay runs (D-057)**
- **Live level:** `relay quality <standard|high|max> [-SwitchScope run]` changes the next stage, or the rest of the run.
  It beats a task's `Quality:` line, its labels and the escalation below, but not run options, `Relay:` lines or
  `relay switch`.
- **Headroom:** Max becomes High for a stage whose first pick has no headroom (the quota planner, section 5c). Only
  that stage. The tab, `status.json` (`qualityNote`) and the summary say so.
- **Escalation:** a failed check, or the judge's CHANGES_REQUESTED, raises the next fix round's build and judge roles
  one level (never above Max). This happens with no Quality set too. Relay switch, `Relay:` lines, `-Model`, `-Effort`
  and `-Profile` still win, and raised roles get no automatic step-down.
- **Turning the raise off: `quality.escalate`** (relay-defaults.json, `true` or `false`, default `true`):

  ```json
  "quality": { "escalate": false }
  ```

  Why you might: it costs. At the default High, a raised executor goes from Sonnet to Opus and a raised reviewer from
  Opus to Fable, which may use extra credits. With `false` a failed round raises nothing: build and judge keep their
  level and their step-down, and the relay says "no raise: quality.escalate is off" once per task. Everything else is
  unchanged: the levels, the Max headroom drop, the second opinion, and the stronger tester after a missed failure
  (`selection.escalate.tester`, section 4, a different rule). Only relay-defaults.json's top-level `quality.escalate`
  is read: in a team's map (team.json or `teams.<name>`) or in `.ai/relay-profile.json` it is ignored with a warning.
  A value that isn't `true` or `false` is warned about and counts as `true`. `relay explain` shows on or off. A relay
  reads relay-defaults.json when it starts, so a running one keeps what it had.

**Second opinion at Max (D-058)**

After a judge stage that ran at Max approves a risky task (`Labels: risk=high`, or the task's own `Quality: max` line),
the relay runs one more judge stage on a different model. Both must approve.
- Its model: `levels.max.judge.secondOpinionSpec` (for example `claude:sonnet@high`). Unset = the next different model
  of the judge's chain. Its chain is used as written.
- No suitable model: the first approval stands, with a note (`qualityNote` in status.json and the summary).
- An unfinished second opinion does not approve: the task is not approved, and the note says so.
- Its verdict is a heading in the task's Review, `### Second opinion <date time> - <signature> | APPROVED` (or `| CHANGES_REQUESTED`), and the section ends with the same word.
- Resume (`-PauseOnUnapproved`) wants `status: done` and the last `Review` or `Second opinion` verdict heading APPROVED; after a second opinion that did not approve, that heading must be added during the pause.
- `relay explain -Quality max` names the second judge (or why none) under the judge's line, for a risky task (no task given: "risky tasks only").
- With the shipped settings the judge's Max chain has one model, so the second opinion is skipped with a note until
  `secondOpinionSpec` is set.
- A second judge named by agent only (`antigravity`) can be switched to the first judge's model by its quota fallback,
  which makes it a repeat. Name the model (`antigravity:opus`) to avoid that.

**How to set it**
- Start: `relay -Quality standard|high|max` (`ai-relay.ps1 -Quality`). `relay` typed in an agent asks Quality first (RELAY-AGENT.md).
- Herdr Start dialog (Ctrl+Alt+R): the **Quality** row, *Default* / *Standard* / *High* / *Max*, remembered per project. *Default* passes no `-Quality`, so the order above decides; its label shows relay-defaults.json `quality.default` (a team's own `default` or a task's line still counts first). The other three pass `-Quality`. Effort and model per role are under **Advanced**, which starts open when either is not the default. What you set there is a run option, so a level doesn't change it, and the summary's Models and Effort text doesn't include what a level changes (`relay explain -Quality max` does).
- A task: a `Quality: max` line in the header lines of its task file (with `Team:`, `Depends:`, `Relay:`, `Labels:`).
- A running relay: `relay quality max [-SwitchScope run]`. The panel's **Make overnight** / **Limits** box has the same **Quality** row: *Default* ("now: <level>") changes nothing; a picked level is `relay quality <level> -SwitchScope run`, sent after the overnight switch.
- Per team: `quality` in the team's team.json, or in relay-defaults.json `teams.<name>` as `{ "roles": [...], "quality": {...} }`. See [docs/teams.md](teams.md), "Quality per team".
- Globally, and your own cells, in relay-defaults.json `"quality"`:

```json
"quality": {
  "default": "high",
  "levels": {
    "max": {
      "judge": { "secondOpinionSpec": "claude:sonnet@high" },
      "budgetShare": 1.0
    }
  }
}
```

A cell you don't name keeps its built-in value. Cells: `chain` and `effortShift` for plan, build, check and judge;
`secondOpinion` and `secondOpinionSpec` for judge; `refiner`, `stepDown` and `budgetShare` per level. Beside
`default` and `levels`: `escalate` (above). Keys starting with `_` are comments.

**Check your spelling:** when the relay starts it warns only about an unknown level name (`default`, or a key under
`levels`), an `escalate` that isn't `true` or `false`, or a `quality` that isn't an object. It does not check the cells in relay-defaults.json: a mistyped key or
kind there is silently ignored, and a wrong number may be applied. `relay team validate <name>` checks a team.json map
and names each wrong field.

**Check it:** `relay explain -Tasks T-xxx` (or `relay explain T-xxx -Quality max` to see the picks at another level)
lists each role's pick after the level, with a `note:` line for what the level did. It starts nothing.

## 2. Spec syntax

```
agent[:model][@effort]   claude:sonnet@high   codex:sol   opencode:deepseek   agy:hydrogen@high
model[@effort]           haiku@low   sonnet-5.5   claude-opus-5-5   z-ai/glm-5.3
@effort                  @xhigh   (effort only)
a|b|c                    a chain, best first: the first candidate that fits right now runs
```

- **Agents:** `claude`, `codex`, `antigravity` (or `agy`), `opencode` (or `oc`), and `here`.
- **Efforts:** `low`, `medium`, `high`, `xhigh`, `max`, `default`. The executor always runs at high or above.
- **Versions:** a short name points at one exact version (`relay-defaults.json` `selection.catalog`):
  - `sonnet` = `claude-sonnet-5-5`, `opus` = `claude-opus-5-5`, `haiku` = `claude-haiku-5-5`, `fable` = `claude-fable-5-2`.
  - An older version can be named (`opus-4.6`, `claude-sonnet-4-6`). One listed in `selection.dominated` runs only when named, and with a warning.

A task line can mix everything:

```
Relay: profile=content, executor=claude:sonnet@high|codex:sol@high, tester=claude:haiku, tester.recheck=haiku@low
```

`role.recheck` is the model for small re-checks in fix rounds (see 4).

## 3. Fits right now

Before each stage, each candidate in the chain is checked:
- **Claude and Codex:** plan quota, Claude's 75 % reserve, and whether the stage will probably fit (D-029).
- **Antigravity:** the model's quota.
- **OpenCode:** the key, the model's listing and tool calling, its quota, and whether free models are allowed. A paid model must also fit the run's OpenRouter budget.

The first candidate that fits runs. If none fits, the first one starts and the fallback rules take over (D-027).

**While a stage runs, it is handed to the next candidate (a "takeover" tab that continues from the repo) when:**
- its quota runs out (as before);
- it stalls: no change on screen for `watchdog.stallMinutes`. That is tester 15, reviewer 20, others 30 minutes, then one nudge. This now applies in the daytime too, but never to your own `here` session, and a permission question on screen doesn't count as a stall;
- a paid OpenCode stage passes `budget.stageCapUsd` ($1.50), or the run passes `budget.runCapUsd` ($3.00).

The PC is kept awake while any relay runs. After a sleep, the timers restart instead of counting the sleep as a stall.

## 4. Spending less without losing quality

- **Step-down on small re-checks.** In a fix round whose code change is at most 120 lines, the tester and the reviewer step one model down the ladder.
  - Claude ladder: fable, opus, sonnet, haiku. Codex ladder: sol, astra, terra, luna.
  - Floors: tester Haiku, reviewer Sonnet. The reviewer is the gate, so it never drops to Haiku.
  - Never stepped down: the executor, the planner, and any model named at the stage, task or run level.
  - A profile's `tester.recheck` replaces the ladder for that role.
- **A free tester is never the only check.**
  - The tester's done file now ends with `PASS` or `FAIL`.
  - If a tester said PASS and the reviewer then asks for changes, it is recorded as a miss in `usage/tester-misses.jsonl`. The next testers of that task are escalated (`selection.escalate.tester`, default `claude:sonnet@high`).
  - The reviewer after a free tester is never free and never steps down.
  - A model with 2 misses in 30 days in a project, or 2 stalls or skips, is left out of automatic picks there. It still runs when a task names it.
- **No executor stage when the work is already done.** It is skipped in round 0 when all of these hold:
  - the task's status is `testing` or `done`;
  - the latest Review isn't `CHANGES_REQUESTED`;
  - git has a commit naming the task that changed files outside `.ai/`.
- **OpenRouter costs are estimated before a model is picked.**
  - The estimate is the model's own median cost for the role. Without that history, it uses typical tokens for the role times the cache-read price where OpenRouter lists one.
  - Coding agents resend about 200K tokens of context on every step. That is why GLM-5.3 as executor cost about $1.80 an hour.
- **Stable prompt prefix.** The stage message starts with the fixed text (role, job, protocol) and ends with what changes (goal, stage, done file), so providers can cache the beginning.

## 5. Change it while it runs

```
relay switch executor=codex:sol@high              next executor stage only (scope next)
relay switch tester=claude:haiku -SwitchScope run  every tester stage from now on
relay switch clear                                 drop earlier switches
relay explain T-037                                show what each role would get, and why (starts nothing)
```

The stage that is running finishes as it is. The task's `Relay:` line and `.ai/relay-profile.json` are read again before every stage, so editing them also changes the next stage. `status.json` shows each stage's cost, tokens and source (`stages[].source`, for example `task/auto`), the run's `spend`, and waiting `switches`. The model report adds three sections: spend per task, latest stages, and testers that missed.

## 5b. Project rules: deny, fallback, final chains, waiting (D-037)

`.ai/relay-profile.json` can restrict which agents a project uses:

```json
{
  "deny": { "codex": "except asset tasks" },
  "fallback": ["claude:sonnet", "agy:hydrogen"]
}
```

- **deny:** a denied agent is never chosen for any stage. That covers task lines, profiles, the project or global fallback, quota switches and takeovers.
  - Forms: `true` (always), `"except asset tasks"`, `{ "except": ["assets"] }`, or a list like `["codex"]`.
  - An exception applies when the task's label is that kind. An older task without labels counts as an asset task when its title is about images, icons, logos and the like.
- **fallback:** when nothing in a stage's chain fits, these are tried in order instead of `relay-defaults.json` `fallback.agents`.
- **Final chain:** a trailing `!` on a task's role means no fallback beyond what is listed, for example `Relay: reviewer=claude:opus|claude:sonnet!`. Antigravity's in-session model switches also stay within the chain.
- **Waiting, never a silent swap:** when no allowed agent is free, the stage waits and the panel says why, for example "Waiting: reviewer of T-013 has no allowed agent free (claude:opus: claude is at 80 % of its 5-hour limit; codex denied by the project)". It starts by itself when one is free, or when you `relay switch`, Pause or Stop.
- **Every choice is explained:** each stage records why its agent was chosen (`stages[].reason`) and whether it ran outside its task's chain (`outsideChain`, with a notification). Both appear in status.json, the stats and the overnight morning report.

**Antigravity's real quota.** `agy -p /usage` gives each model group's 5-hour and weekly quota, with the reset times, without calling a model. The groups are Gemini and Claude/GPT; they reset on different schedules.
- The relay uses it to decide whether Antigravity can take a stage, and the panel shows bars per group. It is cached for 5 minutes in `usage/antigravity.json`.
- When a reset time is not known, no window is guessed: the group is marked "reset unknown" and looked at again after `fallback.unknownResetRecheckMinutes` (10).
- A group's mark is cleared as soon as an Antigravity session works on it again.
- The stage's model label follows the session's status line, so a `/model` switch you make is recorded.
- A quota error at Antigravity's prompt counts as a stall within about a minute. The relay switches back once a group has quota and tells the session to carry on, and the stage shows "Waiting for quota: ..." meanwhile.

**Lost relays.** A relay records its process id. If its process dies (its tab or space was closed, or the PC restarted), the 10-minute refresher (`tools/usage-refresh.ps1`) writes `state: "lost"` with the reason into its `status.json`, so scripts see it as well as the panel.
- A relay started in a Herdr terminal that isn't in any visible tab (for example `hc run --bg`) moves itself into the project's visible "AI Relay" tab.

## 5c. Your plans, and waiting for quota (D-042)

**subscriptions.json** (next to `ai-relay.ps1`; the kit ships `subscriptions.example.json`) says what each of your plans includes:

```json
{
  "claude":      { "plan": "Max",    "confirmed": "2026-12-03" },
  "codex":       { "plan": "Plus",   "confirmed": "2026-12-03" },
  "antigravity": { "plan": "Gemini", "models": ["hydrogen", "flash"], "groups": { "gemini": ["hydrogen", "flash"] }, "confirmed": "2026-12-03" }
}
```

- `models` lists the relay's short names the plan includes; leave it out and every model of that agent counts. `confirmed` is when you last checked. `claude.relayCapPercent` (optional) sets the share of Claude's 5-hour window relay stages may use; without it, `fallback.claudeReservePercent` (75) applies.
- **Detected on top of it:** `agy -p /usage` lists only the quota groups your Antigravity plan has, so a model whose group is missing counts as not on your plan even without the file. Codex's session files name its plan type.
- **A model not on your plan is never picked:** not from a chain, not by the automatic fallback, not by Antigravity's in-session switch.
- **Chains are checked** by `relay explain` and when a queue starts:
  - PLAN ERROR for a member your plan doesn't include (for example `agy:sonnet` on a Gemini-only plan);
  - a warning when every member draws on one quota (`agy:hydrogen|agy:flash` share Gemini's), or a final chain has one member;
  - for a final chain (`!`), a suggestion from another vendor that has quota now.
- **Plan lines.** The relay start, the overnight pre-flight and `relay explain` print one line per vendor, with the age of every number, for example `Claude Max: 5h ?% (no data since 1 Dec 15:14), week 74%` / `Codex Plus: 5h 7%, week 45% (2 h old)` / `Antigravity Gemini: Gemini 5h 26%, week 39% (now); Claude/GPT models: not on this plan`. A number read before its window last reset, or older than the window, shows as `?%` and counts as unknown, never as current.
- **Fresh numbers per stage:** when a stage starts, Antigravity's /usage is read again if over 10 minutes old; Claude's and Codex's files are read again.

**Waiting for quota** (B1-B4 of the 3 Dec report):
- When an agent hits a limit, the next member of the stage's own chain with quota takes over at once, also in a final chain, whose members are its fallbacks. Then an allowed fallback, for a chain that isn't final. A reset due within `fallback.waitMinutes` (20) is waited out first, for up to `maxWaitMinutes` (30).
- While a stage waits, fresh numbers decide, not the old limit text that stays on the agent's screen. A Codex/Claude reading taken after the limit with room left, or the reset time the agent showed having passed, means "carry on". Each minute the chain is tried again, and the relay says exactly why nobody can take over.
- A limit message the relay already acted on is not read again while it stays on screen; a new one is.
- **quotaWaitMaxMinutes** (`fallback.quotaWaitMaxMinutes`, default 60): a stage waits at most this long in all. Overnight it then ends, its work kept as a WIP commit, and the relay goes on. In the daytime it asks: wait more, next stage, or quit. Quota waits don't count against the stage's time limit (`-TimeoutMin`), which counts working time only.
- **No typing into menus:** before any nudge ("carry on", the 75 % commit nudge, a stall nudge) the relay checks the screen for a menu, picker or question. If one is open, it types nothing, notes it in the stage's record and tells you. After a nudge it checks the model in Codex's or Antigravity's status line against the stage's model.
- **STOP during a quota wait** ends the stage at once (its work kept) and the relay stops. Otherwise STOP still acts when the stage finishes.
- A relay whose process is gone is never treated as running, even with a fresh heartbeat. `relay cleanup` marks its `status.json` stopped.
- **Lanes share a pool's reserve** (T-048 C, D-087): in a lane, a Claude (or Codex) stage is checked with the typical use of the other lanes' running stages on the same plan added to the 5-hour figure, so two lanes cannot both pass a check that only one fits. When another lane is using the first fitting chain member's plan and a later member on a free plan fits, that member takes the stage (`lanesSpread`, on by default; the note says `spread: ...`). Chain members only: nothing outside the chain is picked, a stage-level pick (`relay switch`) is never moved. See docs/teams.md, Lanes.
- **WIP commits** take only paths that were clean when the stage started. Files that were already uncommitted stay as they are, and the note says so.

## 6. Recommended profiles by project type

These are in `relay-defaults.json` `selection.profiles`. A project can use one, or extend one in `.ai/relay-profile.json`.

| Profile | Planner | Executor | Tester | Reviewer | Why |
|---|---|---|---|---|---|
| `simple-site` | sonnet@high | sonnet@high \| agy hydrogen | haiku@medium \| opencode | sonnet@high | Small diffs and low risk: Opus planning and review add cost and catch little |
| `content-site` | opus@high | sonnet@high \| agy hydrogen | haiku@medium \| sonnet; re-check haiku@low | sonnet@high \| opus@medium | Structure and claims need a strong plan. Copy is Sonnet work. Checks are mostly links, build and wording, which Haiku does |
| `pwa-app` | opus@high | sonnet@high \| codex sol \| agy hydrogen | sonnet@medium \| codex astra | opus@high | Client state and offline logic go wrong quietly: a real tester and an Opus review |
| `full-app` | opus@xhigh | sonnet@xhigh \| codex sol | sonnet@high | opus@high | The data model, auth and payments are expensive to get wrong; spend on plan and review |
| `bulk-content` | sonnet@medium | sonnet@high \| opencode deepseek | haiku@low \| opencode | sonnet@medium | Many similar items: the pattern is set once, then cheap checks. Paid OpenRouter only within budget |
| `hard-debug` | opus@max | fable@high \| opus@xhigh | sonnet@high | opus@xhigh | Only where normal fixes failed: Fable needs credits, so it is never picked automatically elsewhere |
| `ui-heavy` | opus@high | agy hydrogen@high \| sonnet@high | sonnet@medium | opus@high | Layout and components suit Antigravity's Gemini, with Sonnet as fallback |
| `release` | opus@high | sonnet@high | sonnet@high | opus@xhigh | The last gate before going live: no step-down savings that matter here |

Codex and Antigravity appear as fallbacks in the chains because they use other plan quotas. When Claude's 5-hour window is at the reserve, the chain moves on instead of waiting. The global default stays `"profile": "team"`, which means your team's agents as today, with each agent's model from `agentModels`.

## 7. Migrating existing projects

Nothing breaks. An old `Relay: executor=claude, tester=claude` line reads the same. Without `.ai/relay-profile.json` a project gets what it got before, apart from one change: a Claude executor or tester now gets Sonnet rather than Claude's default (Opus), when relay-defaults.json has `selection.agentModels`. Check any project with `relay explain T-xxx`, then add a `.ai/relay-profile.json` that extends the profile matching the project's type, for example:

```json
{ "default": "content", "profiles": { "content": { "extends": "content-site" }, "release": { "extends": "release" } }, "budget": { "runCapUsd": 2.0 } }
```

Start new relays without `-Model`, so the profile (not a run-wide model) decides.

## 8. Tests

`tests/relay-select.tests.ps1` has 116 checks covering:
- parsing, versions, the five levels and field-by-field merging;
- chains and what fits;
- step-down, free-tester escalation, OpenRouter estimates and budget, learned demotion;
- skipping the executor, on a temp git repo;
- the switch file, queue task reading, and replacement after a stall.

`tests/relay-plans.tests.ps1` (D-042) covers quota waits from fresh numbers and chain handover, the quota-wait cap, menus and the model check after a nudge, STOP during a wait and dead relays, WIP commits without older dirty files, the queue's task, and subscriptions.json (plans, chain checks, stale numbers).

They load the real functions from the scripts and stub only the quota and network checks. Run them with:

```
powershell -ExecutionPolicy Bypass -File tests\relay-select.tests.ps1
```
