# T-040 "Needs you" reaches Herdr and the phone: the AI Relay tab reports its state, every user wait raises one notice - status: done
Labels: kind=logic, size=M, risk=medium
Depends: -
Decision: D-068 (user, 5 Dec 01:20), D-079 (notification kinds), D-080 (this split). Folds in T-012 Review F1.
Read first: `hc --skill` (OSC 7501 and status), bin/opencode-stage.ps1 Format-Report/Send-Report (the pattern to
copy), ai-relay.ps1 Notify-User (~line 3356), Read-Choice (~2759), Wait-ForStage, Wait-QueueApproval,
Wait-QueueNeedsYou, the overnight pre-flight (~5150-5171), docs/notifications.md.

## Files
ai-relay.ps1 (helper + call sites), docs/notifications.md, RELAY-AGENT.md only if it describes waits,
tests/relay-notify.tests.ps1 (extend) or tests/relay-herdr.tests.ps1 (new), mod/ai-relay-kit via tools/kit-sync.ps1.
Do not touch: AI-PROTOCOL.md, subscriptions.json, relay-defaults.json, untracked *.html and *.bak files.
