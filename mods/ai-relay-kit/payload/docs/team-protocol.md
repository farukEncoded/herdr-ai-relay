# The team protocol, rtp/1

What every team follows, so that teams by different authors can work on the same project and be checked by a machine.
It describes what the relay already does; it adds no new behaviour. A pack names it with `"protocol": "rtp/1"` in
`team.json` (no line means rtp/1). To write a team, read `docs/team-authoring.md`.

## 1. Shared memory

Every role follows `AI-PROTOCOL.md`: the project's `.ai/` folder is the only memory the next agent can rely on. A role
reads `STATE.md`, `HANDOFF.md` and the end of `LOG.md` first, and ends its stage by stopping what it started, rewriting
`STATE.md` and `HANDOFF.md`, adding one `LOG.md` line and committing its own files. A pack's charter and jobs add to
these rules; they cannot replace them.

## 2. Roles

A team is an ordered list of roles. Each has one **kind**, which is what the relay acts on, never its name:

| kind | does | rules |
|---|---|---|
| `plan` | writes or sharpens the task file | runs in the first pass only |
| `build` | does the work and records deviations in the task's Notes | at least one per team |
| `check` | tests against the acceptance criteria; reports, does not fix | answers PASS or FAIL |
| `judge` | approves or asks for changes | exactly one per team |

Finer behaviour is a role's **capabilities** (`caps`), listed in `docs/teams.md`, "Role kinds and capabilities". While
the judge asks for changes, the roles that are not first-pass-only run again (fix rounds), up to the run's limit.

## 3. How a stage ends

The relay starts one agent per stage and waits for a marker file, `.ai/relay/stage-<n>.done`, which the agent writes as
its very last action:

- line 1: the agent's signature (`<surface>/<model>`);
- line 2, for the judge: exactly `APPROVED` or `CHANGES_REQUESTED`;
- line 2, for a check role: exactly `PASS` (every acceptance criterion passes) or `FAIL`.

A judge that gets a second opinion also records it in the task file as a heading
`### Second opinion <date time> - <signature> | APPROVED` or `| CHANGES_REQUESTED`.

## 4. Task files

`.ai/tasks/T-<number>-<title>.md`, with the first line `# T-001 <title> - status: <status>` and, below it, Goal,
Approach, Files, Acceptance criteria (checkboxes), Notes, Test report and Review. Statuses: `planned`, `in-progress`,
`testing`, `done`, `blocked`. A role never changes another role's acceptance criteria.

Header lines are read only **before the first `## ` heading**:

| line | meaning |
|---|---|
| `Labels: kind=<k>, size=S\|M\|L, risk=low\|medium\|high` | helps pick models (`docs/model-selection.md`) |
| `Quality: standard\|high\|max` | this task's quality level |
| `Team: <name>` | which team does it (a queue); no line = the run's team |
| `Depends: T-001, T-002` | not before these are done |
| `Relay: role=agent:model@effort, ...` | agents for this task |
| `Blocked: <what the person must do>` | with `status: blocked` in the title: the relay stops the task and tells them |

## 5. Handoffs between teams

A role that needs another team's work writes `.ai/handoffs/H-<number>.md` and commits it; it does not do that work
itself. Format, states and what the relay does with it: `docs/teams.md`, "Handoffs". The receiving team never edits
the sender's deliverables.

## 6. Human gates

No team publishes, deploys, spends money, sends messages or deletes work on a person's behalf. A pack lists where a
person signs off under `humanGates` and in its charter ("Never without a human"). A stage that cannot go on without a
person marks its task blocked (section 4); it does not guess.

## 7. What a team says about itself

Declared in `team.json`, so teams can find each other and a computer can be checked:

- `provides`: capabilities, lowercase names such as `bug-fix` or `ad-copy`;
- `accepts`: the handoff kinds it takes, each `{ "kind": "<capability>", "inputs": ["..."] }`;
- `needs`: capabilities it may ask other teams for;
- `requires`: what a computer needs (`docs/team-authoring.md`). It is data: the relay composes every check itself and
  never runs text from a pack as a command;
- `engines.relay` and `protocol`: which relay can run it. A pack that asks for a newer protocol major, or a relay
  version this one is not, is refused with that reason.

Today `provides`, `accepts` and `needs` are declarations: handoffs are addressed to a team by name.

## 8. Versions and changes

- A relay of protocol rtp/1 runs every rtp/1 pack, whatever its minor (`rtp/1.1`); unknown fields are ignored.
- rtp/1.1 (planned, additive): a handoff addressed to a capability (`To: capability:<name>`), a `## Result` written
  back, and `declined` with a reason.
- This protocol changes only through an RFC (`rfcs/README.md` in the kit). A change that would break a pack needs a
  new major.
