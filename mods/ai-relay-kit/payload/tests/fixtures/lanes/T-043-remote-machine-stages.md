# T-043 Remote machines, part 1: the `machines` setting, a read-only `relay machine check`, and the VPS setup guide - status: planned
Labels: kind=logic, size=M, risk=low
Depends: -
Decision: D-077, D-080. Herdr core: `hc machine add|ls|login` (`--via`, `--name`, `--session`, `--temp`),
`hc exec --on <m>`, `hc file read --on <m>` (read `hc --skill` and `hc machine --help` first).
Read first: relay-config.ps1 catalog (T-038) and the write path (T-039, D-074), docs/config.md.

## Files
relay-machines.ps1 (new), bin/relay.cmd (`machine` verb), relay-config.ps1 (catalog), docs/machines.md (new),
docs/config.md, RELAY-AGENT.md, tests/relay-machines.tests.ps1 (new; stubbed hc exec), kit via kit-sync.
Do not touch: AI-PROTOCOL.md, subscriptions.json, relay-defaults.json (only through `relay config` by the user), the
user's SSH config or keys, untracked *.html and *.bak files.
