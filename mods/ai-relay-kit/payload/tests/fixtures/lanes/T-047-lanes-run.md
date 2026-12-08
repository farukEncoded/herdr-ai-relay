# T-047 Parallel lanes, part 2: run lanes in git worktrees, merge them one at a time, one writer for STATE/HANDOFF/LOG - status: planned
Labels: kind=logic, size=L, risk=high
Depends: T-042, T-041
Decision: D-077, D-080. Builds on D-025 (one relay per project; lanes run inside it), D-045, D-054, D-039/D-064
(stage cleanup), D-029 (Claude reserve). Read first: T-042's plan functions, the queue loop (relay-queue.ps1,
ai-relay.ps1 Run-Job), Wait-ForStage, T-041 labels/events, `git worktree --help`.

## Files
ai-relay.ps1 (switch, scheduler, worktrees, merge, fold), relay-queue.ps1, relay-config.ps1 (catalog),
relay-report.ps1 (lanes in reports), bin/relay.cmd if a verb is needed, docs/teams.md, docs/config.md,
RELAY-AGENT.md, tests/relay-lanes.tests.ps1 (extend), kit via kit-sync.
Do not touch: AI-PROTOCOL.md (if lanes need a protocol line, propose it in Notes), subscriptions.json,
relay-defaults.json (the user's file; the catalog default is enough), untracked *.html and *.bak files.
