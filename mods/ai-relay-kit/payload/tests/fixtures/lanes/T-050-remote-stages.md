# T-050 Remote machines, part 2: run a lane or a tester stage on another machine through hc, and bring the work back - status: planned
Labels: kind=logic, size=L, risk=high
Depends: T-043, T-047, T-044, T-041
Decision: D-077, D-080; D-053 (private footage never leaves the PC). Read first: `hc --skill` (`run --on`,
`exec --on`, `file read|write --on`, `put`, machines), T-043's relay-machines.ps1, T-047's lane runtime and merge,
T-044's resume, T-041's labels/events.

## Files
relay-machines.ps1, ai-relay.ps1 (remote stage start, .done read, status fields), relay-report.ps1 (machine column),
docs/machines.md, RELAY-AGENT.md, tests/relay-machines.tests.ps1 (extend), kit via kit-sync.
Do not touch: AI-PROTOCOL.md, subscriptions.json, the user's SSH config, keys and hc machine list, relay-defaults.json,
untracked *.html and *.bak files.
