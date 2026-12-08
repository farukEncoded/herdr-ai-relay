# T-042 Parallel lanes, part 1: the lane plan (which queued tasks may run at the same time) and `relay explain -Lanes N` - status: planned
Labels: kind=logic, size=M, risk=medium
Depends: -
Decision: D-077 (user, 5 Dec 20:05: "plan both"; 20:19 details), D-080 (split). Builds on D-054 (Depends:), D-025,
D-045. Read first: relay-queue.ps1 (Read-QueueTask, Depends handling ~150-170), `relay explain` in ai-relay.ps1 /
relay-select.ps1, a few task files' `## Files` sections (this repo's, for real-world shapes).

## Files
relay-queue.ps1 (parse + plan functions), ai-relay.ps1 (explain -Lanes only), relay-select.ps1 only if explain lives
there, docs/teams.md, tests/relay-lanes.tests.ps1 (new; fixtures under tests/fixtures/lanes/), kit via kit-sync.
Do not touch: AI-PROTOCOL.md, subscriptions.json, untracked *.html and *.bak files.
