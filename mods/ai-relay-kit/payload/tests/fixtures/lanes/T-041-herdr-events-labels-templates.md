# T-041 Stage terminals carry labels; waits follow hc events and hc wait instead of polling; nudges judged by hc - status: done
Labels: kind=logic, size=M, risk=medium
Depends: T-044
Decision: D-068, D-080. Read first: `hc --skill`, `hc events --help` (--label, --terminal), `hc label --help`,
`hc wait --help`, `hc send --help` (--wait), `hc interrupt --help`; ai-relay.ps1 Wait-ForStage (~4262),
End-Stage / Close-StageTab / relay cleanup (D-039, D-048, D-064), Send-Nudge (D-042).

## Files
ai-relay.ps1 (labels, waits, Send-Nudge, cleanup lookups), tests/relay-herdr.tests.ps1 (extend; stubbed hc
events/wait/label/send), tests/relay-stop.tests.ps1 if End-Stage lookups change, docs/teams.md (one paragraph),
kit via kit-sync (CHANGELOG line).
Do not touch: AI-PROTOCOL.md, subscriptions.json, untracked *.html and *.bak files.
