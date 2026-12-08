# Contributing

Thanks for helping. Bug reports, fixes, docs and new teams are all welcome, from people and from their AI agents.
Please open an issue before a large change so we can agree on the approach (a change to the protocol, the team
schema or a saved setting needs an [RFC](#rfcs) first).

## Quick start (5 minutes)

You need Windows, Windows PowerShell 5.1 (it is built in), Node 22 and git. The Herdr app is optional: without it
the render checks are skipped (CI has no Herdr either).

1. **Fork** the repository on GitHub and clone your fork:
   ```powershell
   git clone https://github.com/<you>/herdr-ai-relay.git
   cd herdr-ai-relay
   git switch -c my-change
   ```
2. **Change** what you came to change. Engine code is `mods/ai-relay-kit/payload/*.ps1`; the panel and dialogs are
   the JavaScript mods in `mods/`. [Layout](#layout) says what lives where.
3. **Check** it. `check-all` takes a few minutes; the second command runs every engine suite and takes 20 to 40
   minutes, so start it and carry on (CI runs both again on your pull request). For a small change,
   `-Only <suite>` runs just the suite you touched. Both must end green:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File tools\check-all.ps1
   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ci-suites.ps1 -Isolate
   ```
4. **Commit signed off** (`-s`, see [Sign your commits](#sign-your-commits)) and add one line under "Unreleased" in
   `CHANGELOG.md`:
   ```powershell
   git commit -s -m "Short summary of what and why"
   git push -u origin my-change
   ```
5. **Open the pull request** from your branch and fill in the template. CI runs the same checks on Windows
   PowerShell 5.1 and PowerShell 7, plus privacy, action-pin and sign-off checks. A maintainer reviews once it is green.

Stuck at any step? Open the pull request as a draft and say where.

## Sign your commits

This project uses the [Developer Certificate of Origin](https://developercertificate.org) (DCO): by adding a
`Signed-off-by:` line you say you wrote the change, or have the right to submit it, under the project's MIT licence.
There is no separate agreement to sign. Add the line with `git commit -s`. It must carry the same name and e-mail as the
commit's author (`git config user.name`, `git config user.email`).

Forgot? The `Privacy, pins, DCO` check names the commits and tells you how to fix them:

```powershell
git commit --amend -s --no-edit       # only the last commit
git rebase --signoff origin/main      # every commit of your branch, then push your own branch again with --force-with-lease
```

An AI agent's commits are signed off by the person who sends the pull request: you take responsibility for what you
submit.

## What the machines check

Every pull request runs `.github/workflows/ci.yml` on `windows-latest`:

| Job | What |
|---|---|
| Windows PowerShell 5.1 | `tools/check-all.ps1`, then `tools/ci-suites.ps1` (the suites listed `run` in `tools/ci-suites.txt`) |
| PowerShell 7 | the same under `pwsh` |
| Privacy, pins, DCO | `tools/check-privacy.ps1` (secrets, `.env` files, home paths, e-mail addresses), `tools/check-pins.ps1` (every action pinned by commit sha), `tools/check-dco.ps1` (sign-off) |

The workflow has read-only permissions and uses no secrets. A pull request that changes `.github/` or the checks
themselves is reviewed by a maintainer with extra care (CODEOWNERS). A new suite goes into `tools/ci-suites.txt`
(`run`, or `skip <reason>`): `ci-suites.ps1` fails if a suite file is not named there.

## Layout

```
mods/ai-relay-kit/            the panel + setup screen (main.js, setup.js, lib.js, icons/)
mods/ai-relay-kit/payload/    the engine setup copies to ~/.agents/protocol:
                              ai-relay.ps1, setup.ps1, AI-PROTOCOL.md, RELAY-AGENT.md, relay-defaults.json, bin/
mods/ai-relay-kit-launcher/   Start AI relay dialog
mods/ai-relay-kit-commands/   AI commands list
mods/ai-relay-kit-handoff/    handoff viewer pane
mods/ai-relay-kit-drawer/     optional floating relay drawer
mods/ai-relay-kit-overnight/  Make overnight / Limits box
mods/ai-relay-kit-terminals/  Terminals and their IDs (Ctrl+Alt+T)
mods/ai-relay-kit-guide/      Set up AI Relay: the relay guide's steps as a form
keys.json                     the keys the mods expect (merged into the user's keys.json)
tests/                        test-setup.ps1, check-setup-render.ps1, check-tools.tests.ps1 (tests of the checks)
mods/ai-relay-kit/payload/tests/   the engine's suites (*.tests.ps1)
tools/                        sync-lib.ps1, check-all.ps1 and the checks CI runs: check-privacy.ps1, check-pins.ps1,
                              check-dco.ps1, ci-suites.ps1 (+ ci-suites.txt, the list of suites CI runs)
.github/                      CI workflow, pull request template, issue templates, CODEOWNERS
rfcs/                         design proposals for changes everyone feels (see RFCs, below)
AGENTS.md  CLAUDE.md         the same rules for AI agents working on a pull request
SECURITY.md  CODE_OF_CONDUCT.md
RECIPE.md  preview.png        what herdr.dev shows; RECIPE.md is the brief to rebuild the mods from scratch
```

Mods are Herdr app mods: JavaScript describing native UI (gpui-kit). The reference is `~/.config/herdr-app/AGENTS.md`
plus `herdr.d.ts` and `gpui-kit.d.ts` in the same folder, which Herdr rewrites on every start.

## Working on it

1. Copy the folders in `mods/` into `~/.config/herdr-app/mods/` (or edit them there and copy back). Herdr reloads a
   mod as soon as you save it. `herdr-app status` shows load errors, and `herdr-app shot file.png` saves a
   screenshot of the window.
2. **Shared code lives in `mods/ai-relay-kit/lib.js`.** Mods can't import across folders, so every mod carries a
   copy. Edit only the panel's copy, then run:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File tools\sync-lib.ps1
   ```
3. Run every check before you commit:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File tools\check-all.ps1
   ```
   This runs `node --check` on every `.js` and a parse + ASCII check on every `.ps1`. It also checks the JSON
   files, the doc links, privacy (`tools/check-privacy.ps1`) and action pins (`tools/check-pins.ps1`), confirms the
   lib.js copies are in sync, and runs `herdr-app check` on each mod if Herdr is installed. Then it runs the tests:
   - `tests/test-setup.ps1`: adds the mods to a throwaway Herdr home and runs every setup action (detect,
     install, protocol, PATH, programs, remove) against a throwaway user home. It never touches your real home,
     PATH or Herdr folder.
   - `tests/check-setup-render.ps1`: `herdr-app check` renders only a mod's first state, so this renders the
     setup screen in four states, the project view with awkward relay data, and the dialog with Overnight ticked.
   - `tests/check-tools.tests.ps1`: fixtures for the privacy, DCO and pin checks and the CI list.
4. If you changed the engine (`payload/*.ps1`), run its suites too. These are the ones CI runs; take away any`n   Herdr or agent on your PATH first so you see what CI sees:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ci-suites.ps1 -Isolate
   ```n   (`-Only relay-select` runs one.) Suites that need a live Herdr or agent are left out of CI and listed with the reason in`n   `tools/ci-suites.txt`; run those by hand when you touch what they cover, and say so in the pull request.

## Rules

- **Windows PowerShell 5.1 and ASCII.** Every `.ps1` must run in 5.1 (and 7). 5.1 reads BOM-less files as ANSI,
  so keep scripts ASCII. Watch out for 5.1 quirks: `"$x?"` reads a variable named `x?`, so write `"$($x)?"`.
  Native programs' stderr can turn into terminating errors, so capture output with `Invoke-Native`.
- **Start native programs with `Invoke-Native` / `Quote-Arg`** (in `ai-relay.ps1`), never `& exe @args` when an
  argument can contain spaces or quotes: 5.1 doesn't quote them. Herdr runs argv through the tab's shell, which
  drops inner `"`, so goals use `'`.
- **The relay never runs as an agent's child process.** Agents' tool limits kill long commands. `ai-relay.ps1`
  detects an agent among its parents and relaunches itself in its own Herdr tab.
- **Never pass null or undefined to `.child()`** in a mod: the whole mod fails to render. Use `.when()` or an empty
  `div()`. Keep host calls out of module scope, animate with `.loop()`/`.frames()` (not timers), and never keep a
  `cx` for later.
- **Setup changes nothing without a click**, never downloads or runs a remote installer, backs up every file it
  edits, and records each change so Remove can undo it.
- **No personal data**: no user names, home paths, emails or project names in code, docs or screenshots. Paths come
  from `home()` / `appHome()` (JS) and `USERPROFILE` (PowerShell) at run time. In `RELAY-AGENT.md` the script path is
  the token `{{PROTOCOL_DIR}}`, which setup fills in.
- **The executor always runs at high effort or above.**

## Design decisions

These are the choices the relay is built on. If one has to change, say why in the pull request.

1. **One protocol file**: `AI-PROTOCOL.md` is the single source. Setup puts it between `AI-PROTOCOL:BEGIN/END` markers
   in each agent's global rules; Claude imports it with `@~/.agents/protocol/AI-PROTOCOL.md`.
2. **A new Herdr space only when the old one is gone**: on a `tab.new` failure, the relay checks `herdr-app ls` first.
3. **Herdr app, not the Herdr TUI**: the + menu points at the agents through `programs.json`.
4. **Effort per role for every agent**: Claude and agy get `--effort`, Codex gets `-c model_reasoning_effort=`.
   *Recommended* means each role's own effort.
5. **Model per role**, with short names checked against each stage's agent before the run starts.
6. **Dashboard**: `.ai/relay/status.json` carries stages, queue, waiting questions and plan usage. Claude's usage
   comes from a relay-only status line, Codex's from its session files; Antigravity reports none.
7. **`relay` inside any agent** (`RELAY-AGENT.md`): one setup message with defaults. The agent may take roles
   ("me"): the relay types the task into its terminal only at a normal prompt, then presses Enter again 1.5 s later.
8. **`relay-defaults.json` is the one place for defaults**; anything chosen at start overrides it.
9. **Teams with a judge**: roles in order, each with a job, an agent and an effort; `once` roles run in the first
   pass only. Exactly one `judge` (by default the last role) says APPROVED or CHANGES_REQUESTED.
10. **Queue mode**: the planner splits a big goal into task files, each naming its agents. The user approves the
    queue, and tasks run **one at a time**, because they share the same files and git.
11. **No stage leaves servers or test runs behind**: the protocol's end-of-session step 1 is "Clean up", and
    `Stop-StageLeftovers` stops what a finished stage left anyway. Each stage records what it stopped as `cleaned`.
12. **Survive Herdr restarts and never die silently**: the relay waits up to 20 minutes for Herdr. Any error that
    ends it writes status `stopped` plus `error`.
13. **Codex `--approve-for-me`**: Codex keeps its sandbox, and its auto-reviewer answers its own approval requests.
    The Windows sandbox mode is the `codexWindowsSandbox` option.
14. **Overnight mode**: opt-in per run, with a pre-flight and one "y". It works on its own branch, never pushed,
    and starts every agent with its skip-permission flag. There are no questions, a watchdog handles stalls and
    limits, the PC is kept awake, and a morning report is written.
15. **Make overnight**: a running relay switches when `.ai/relay/OVERNIGHT` appears; the file also carries the
    limits. The relay's questions read keys themselves, so the switch also lands mid-question.
16. **Overnight end per run**: `-Until <time>|done` and `-MaxCycles N` (0 = no limit). Whichever comes first ends
    the night, as does an empty queue.
17. **Packaged as a Herdr-home-shaped folder**: seven mods plus `keys.json`. The engine is the panel's `payload/`, and
    `setup.ps1` does one action per click.

## Pull requests

- One topic per pull request; describe what changed and how you tested it (the end of `tools/check-all.ps1`'s output).
  The pull request template has the checklist: old configs still work, 5.1 tested, docs and CHANGELOG updated, no
  personal data, live Herdr checks listed, AI-assisted (yes/no).
- UI changes: add a screenshot (`herdr-app shot`), cropped to the kit's own UI.
- Update `CHANGELOG.md` under "Unreleased", and `README.md` / `RECIPE.md` when behaviour changes.

## RFCs

A change that decides something for everyone's agents, saved files or teams needs an RFC (a design note reviewed in a
pull request, with a 7-day comment window) before the code: `AI-PROTOCOL.md`, the team schema, removing or changing a
config key or command, or what the relay may do without asking. When, and the steps: [rfcs/README.md](rfcs/README.md).

## Versioning and the CHANGELOG

Versions are `MAJOR.MINOR.PATCH` ([semver](https://semver.org)). While the major version is 0, a minor release may
change things, but **a removal or a changed meaning gets one minor release of warnings first**: the old setting keeps
working and says what replaces it, and the CHANGELOG lists it under the release. Old `relay-defaults.json`,
`team.json`, queue and task files keep loading. Every user-visible change gets a line under "Unreleased" in
`CHANGELOG.md`, written for the user (what they can do now, what they must do), not for the diff.

## AI-assisted contributions

Welcome, under the same checks as everything else. Say so in the pull request (which agent and model). You, the
person sending it, have read and understood the change, run the checks yourself, and signed off the commits. Point
your agent at [AGENTS.md](AGENTS.md): it holds these rules in short. An agent must not push to `main`, tag a release,
or weaken a check to make a build pass.

## Teams

A team (roles, agents, efforts, charter) is a pack: `team.json` + `CHARTER.md` + `GUIDE.md` + skills, checked with
`relay team validate`. Share teams in the teams repository (linked from the README once it is open) rather than here;
this repository holds the pack loader, the schema (`teams/team.schema.json`), the template and the built-in `coding`
team. A change to the schema or loader needs an [RFC](#rfcs).

## Security and conduct

Report a vulnerability privately, never in a public issue: [SECURITY.md](SECURITY.md). Everyone taking part follows
the [Code of Conduct](CODE_OF_CONDUCT.md).

## Releasing

1. Run `tools/check-all.ps1`. Load the mods in a real Herdr window and update `preview.png` if the UI changed.
2. Bump `$KitVersion` in `mods/ai-relay-kit/payload/setup.ps1` (the panel offers an update when it differs) and move
   "Unreleased" in `CHANGELOG.md` to the new version.
3. Tag the release. herdr.dev lists the repo through its `herdr-mod` topic, with `RECIPE.md` and `preview.png`.
