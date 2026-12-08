# AGENTS.md - contributing to herdr-ai-relay (AI Relay Kit)

For AI agents working on a pull request to this public repository. People: read CONTRIBUTING.md.
**Scope:** this file applies to the public repository. If you were started in the maintainers' own project, where
this folder is `mod/ai-relay-kit` inside a bigger repo that has `.ai/` and its own AGENTS.md, follow that AGENTS.md
and the shared protocol there, not the sign-off and pull-request rules below.

## What this is
Windows tooling around the Herdr app: an AI relay (planner, executor, tester, reviewer agents in Herdr tabs) plus the
mods that show and start it. Engine = PowerShell, mods = JavaScript. No build step.

## Layout
- `mods/ai-relay-kit*/` the Herdr mods (`main.js`, `setup.js`; `lib.js` is shared, edit only `mods/ai-relay-kit/lib.js`).
- `mods/ai-relay-kit/payload/` the engine setup copies to the user's `~/.agents/protocol`: `ai-relay.ps1`, `relay-*.ps1`,
  `AI-PROTOCOL.md`, `relay-defaults.json`, `teams/`, `docs/`, `tests/` (the suites).
- `tools/` checks and helpers. `tests/` setup tests. `rfcs/` design proposals. `.github/` CI, templates.

## Commands (run from the repo root, one at a time)
- `powershell -NoProfile -ExecutionPolicy Bypass -File tools\check-all.ps1` - every check, includes privacy and action pins.
- `... -File tools\ci-suites.ps1 -Isolate` - the engine's suites that need no Herdr or agent; `-Only relay-select` for one.
- After editing `mods/ai-relay-kit/lib.js`: `... -File tools\sync-lib.ps1`.
- One suite: `... -File mods\ai-relay-kit\payload\tests\<name>.tests.ps1`.

## Rules (the full list is in CONTRIBUTING.md)
- Windows PowerShell 5.1 and 7; every `.ps1` is ASCII. `"$x?"` reads a variable named `x?`: write `"$($x)?"`.
- Start programs with `Invoke-Native` / `Quote-Arg`, never `& exe @args` when an argument can hold spaces or quotes.
- The relay never runs as an agent's child process (it relaunches itself in its own Herdr tab).
- Never `.child(null)` in a mod. Setup changes nothing without a click, backs up what it edits, records each change.
- No personal data anywhere: no user names, home paths, e-mail addresses, project names, tokens. Use `C:\Users\you\`,
  `you@example.com`. `tools\check-privacy.ps1` fails the build otherwise.
- Old configs keep working (`relay-defaults.json`, `team.json`, queues, task files). A removal gets one minor release of
  warnings first. A change to `AI-PROTOCOL.md`, the team schema or a config key needs an RFC first (`rfcs/README.md`).
- Every `uses:` in `.github` is pinned by a full commit sha (`tools\check-pins.ps1`).
- Tests: add or change a suite in `mods/ai-relay-kit/payload/tests/` for engine behaviour; list a new suite in
  `tools/ci-suites.txt` (`run` or `skip <reason>`).
- Live Herdr tests only in throwaway tabs (`--focus false`), closed afterwards. Never leave a server or watcher running.

## Pull requests
- Never push to `main`, never force-push, never publish or tag a release; open the pull request from a fork or branch.
- One topic per pull request. Sign off every commit (`git commit -s`; DCO, CONTRIBUTING.md) with the committer's own name.
- Fill in the pull request template. Say it is AI-assisted and which agent. Add a line under "Unreleased" in CHANGELOG.md.
- Do not change `LICENSE`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/CODEOWNERS` or the checks to make a build pass.
