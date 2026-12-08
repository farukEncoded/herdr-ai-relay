# T-046 Our roles as hc templates: `relay templates install` writes reviewer and tester templates - status: done
Labels: kind=logic, size=S, risk=low
Depends: -
Decision: D-068, D-080. Read first: `hc templates`, `hc --skill` (templates: frontmatter, readiness, `hc run
<template> "<task>"`), AI-PROTOCOL.md section 4 and 8 (read only), RELAY-AGENT.md, bin/relay.cmd verbs.

## Files
templates/reviewer.md, templates/tester.md (new), bin/relay.cmd, ai-relay.ps1 or relay-templates.ps1 (new),
tests/relay-templates.tests.ps1 (new), docs, RELAY-AGENT.md, tools/kit-sync.ps1 if the kit needs the new folder.
Do not touch: AI-PROTOCOL.md, subscriptions.json, the user's existing templates without a backup, untracked files.
