# Teams, role kinds and capabilities (D-040)

A relay team is a list of roles, in order. Each role has a **job**, an **agent**, an **effort** and a **kind**;
every relay behaviour is keyed on the kind (and the role's `caps`), never on the role's name. That way a team whose
roles are named producer / cutter / editor / qc / director gets every feature the coding team has.

`relay-defaults.json` `teams` defines teams; `"coding"` (planner, executor, tester, reviewer) is built in.

## Schema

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

## Role-keyed lookup order

Every role-keyed setting is looked up, within each layer, for the role's **name**, then its kind's **legacy key**,
then `*` (the name wins over the legacy key over `*`; a more specific layer's legacy key beats a less specific
layer's name). The refiner is not a team role: it looks up only `refiner` and `*`, has no kind and no caps.

## Examples

**Coding** (built in): planner(plan) → executor(build) → tester(check) → reviewer(judge).

**Video**: producer(plan) → cutter(build) → editor(build) → qc(check) → director(judge). Both cutter and editor
get the build features (effort floor, commit nudge, skip-when-done, exploration); the refiner runs once before
cutter (the first build), not before editor; qc gets PASS/FAIL, escalation, free/basic models, trials and step-down;
director judges. A project profile or `Relay:` line may still name `cutter` or `executor`; both resolve to the build
chains.

## Tests

`tests/relay-teams.tests.ps1`: the coding golden (Select-StageModel for the four coding roles, round 0 and 1),
kind inference and validation, capabilities / `caps` / `roleKinds` overrides, the lookup order, video roles that
behave like their coding pairs, two build roles with skip-when-done, free-model caps and the planner guide per team.
