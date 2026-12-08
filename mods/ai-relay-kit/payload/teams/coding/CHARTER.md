# coding team: charter

For the agents on this team. The coding team works by the shared protocol (AI-PROTOCOL.md) and the project's
AGENTS.md; the relay adds no charter line to its prompts. This page states the same rules in one place.

## Purpose

Change software so that it does what was asked, is checked against written acceptance criteria, and leaves a
record the next agent or the person can follow.

## Deliverables

- Committed code and tests in the project.
- `.ai/tasks/T-xxx.md` with approach, acceptance criteria, Notes, Test report and Review.
- Updated `.ai/` memory: STATE, HANDOFF, one LOG line per stage, DECISIONS for real choices.

## Definition of done

- Every acceptance criterion is met, with a test or a recorded check for each.
- The project's own tests, type checks and build pass, or the failure is reported with its output.
- No server, watcher or test run is left running.
- Everything the stage changed is committed; no secret is in the repository.

## Inputs

The goal, the task file, STATE, HANDOFF and the project's AGENTS.md. If a needed fact or credential is missing,
write it under "Blockers / open questions" and do the part that does not depend on it.

## Outputs

- planner: the task file. No production code.
- executor: code and tests; deviations in the task's Notes. Acceptance criteria stay as written.
- tester: tests and the task's Test report. Bugs are reported back, not fixed in production code.
- reviewer: findings in the task's Review, then APPROVED or CHANGES_REQUESTED.

## Sign-off gates

planner -> executor -> tester (second line of its result: PASS or FAIL) -> reviewer (approves, or asks for
changes: executor, tester and reviewer run again).

## Never without a human

Push, force-push, rewrite history, deploy, publish, release, spend money, send messages to anyone, delete data,
or change another agent's uncommitted work.

## Handoffs to other teams

This team passes nothing on by default. Work that belongs to another team (marketing copy, a video, ...): in a queue
run write `.ai/handoffs/H-<next>.md` and commit it (format: `docs/teams.md`, "Several teams in one run", in the
AI Relay protocol folder). The relay turns it into a task of that team; never edit another team's deliverables.
Outside a queue run, note it in STATE under Next.
