# T-045 The relay run itself comes back after a reboot or core restart and carries on - status: done
Labels: kind=logic, size=L, risk=high
Depends: T-044, T-041, T-040
Decision: D-068, D-080, D-085 (this plan); builds on D-016, D-025 (one relay per project), D-039, D-062, D-064, D-082..D-084.
Read first: D-085; `hc --skill` (keep, OSC 7577); T-044 Notes "OSC 7577" (format, when the core drops a record) and
deviation d; bin/agent-stage.ps1 (Format-Resume7577, Get-UnixSeconds, the shutdown check); ai-relay.ps1: param block
(81-125), the D-005 relaunch block (Get-LiveRelay 850, relArgs 880-905), start-up cleanup (1144-1160), Reset-JobSel
(2076), Write-Status (2630), Run-Stage (4220; launch ends ~4404, wait loop 4416, result ~4550-4680), Run-Pass (4754),
Run-Job (5041), Run-Queue (5416), Start-Overnight (5576), Initialize-RunReport (5689), main body (5800-5889), trap (4908).

## Files
ai-relay.ps1 (Get-RunArgs, Save-RunCheckpoint, -ResumeRun/-RunId/-ResumeFrom, run.lock, cursor in Run-Job/Run-Pass/
Run-Queue/Invoke-SecondOpinion, $adopt in Run-Stage, Set-RelayResume, pidStarted in status.json + Get-LiveRelay),
relay-config.ps1 (runResume), relay-report.ps1 (resumes), tests/relay-runresume.tests.ps1 (new suite; T-044's
relay-resume suite stays as it is), tests/relay-notify.tests.ps1, docs/teams.md, docs/config.md,
docs/notifications.md, AGENTS.md, kit (via tools/kit-sync.ps1). relay-queue.ps1 only if a helper is needed there.
Do not touch: AI-PROTOCOL.md, subscriptions.json, relay-defaults.json, untracked *.html and *.bak files.
