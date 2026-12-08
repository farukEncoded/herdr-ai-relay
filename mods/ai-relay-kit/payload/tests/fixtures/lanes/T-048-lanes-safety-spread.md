# T-048 Parallel lanes, part 3: a conflict gets one fix round, any agent starts in a worktree without a trust question, lanes spread across plans - status: planned
Labels: kind=logic, size=M, risk=high
Depends: T-047
Decision: D-077 (user, 5 Dec 20:19: "any agent, per-worktree folder trust, spread lanes across plans"), D-080.
Builds on D-036 (daytime permission skip), D-037 (deny/fallback), D-042 (subscriptions.json, quota groups).
Read first: T-047's merge and scheduler; ai-relay.ps1 Codex-Trusts and the overnight/daytime-skip trust path;
relay-select.ps1 chains and quota groups; .ai/relay-profile.json deny/fallback.

## Files
ai-relay.ps1 (fix round on conflict, trust add/remove), relay-select.ps1 (spread preference, explain), docs/teams.md,
docs/model-selection.md, tests/relay-lanes.tests.ps1 (extend), kit via kit-sync.
Do not touch: AI-PROTOCOL.md, subscriptions.json (read only), relay-defaults.json, the user's agent configs outside a
test's scratch HOME, untracked *.html and *.bak files.
