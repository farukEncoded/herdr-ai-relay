# T-044 Stage terminals come back after a reboot or core restart with their agent session; first message verified - status: done
Labels: kind=logic, size=M, risk=high
Depends: T-040
Decision: D-068, D-080, D-082 (refined approach). herdr-core 0.1.23, herdr-app 0.1.20.
Read first: `hc --skill` ("Status, recovery, and cleanup": keep, OSC 7577, restore_screen; "first_message"),
~/.config/herdr-app/AGENTS.md lines 137-160 (kept panes), ai-relay.ps1 New-AgentLaunch (3443-3500), the stage start
(3995-4040), Start-Takeover (3815-3830), Send-Nudge (3775), End-Stage (3017), bin/opencode-stage.ps1 (the launcher
pattern to copy: JSON config, Quote-Arg, ProcessStartInfo, OSC printing), relay-config.ps1 catalog (line ~80).

## Files
ai-relay.ps1 (New-AgentLaunch, stage start hint, restart check in the minute loop, Test-StageRestart),
bin/agent-stage.ps1 (new), relay-config.ps1 (catalog entry), docs/teams.md (one section), docs/config.md (if it lists
settings), tests/relay-resume.tests.ps1 (new), tools/kit-sync.ps1 or kit-sync-patches.json only if the new bin file
needs listing. Do not touch: AI-PROTOCOL.md, subscriptions.json, relay-defaults.json (the user's), the user's hc/herdr
config and state files, untracked *.html and *.bak files.
